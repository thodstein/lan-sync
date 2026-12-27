/// Разбор OpenSSH `known_hosts` для импорта и ротации отпечатков SFTP.
///
/// Поддерживаются обычные записи `host[,host2] keytype base64key [comment]`,
/// порты `[host]:port`, хешированные имена `|1|salt|hash` (HMAC-SHA1) и
/// шаблоны `*`/`?` с отрицаниями `!`. Записи `@cert-authority`/`@revoked`
/// пропускаются: импортируется только фактический ключ сервера.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;

import 'backup_target.dart';

/// Найденный в `known_hosts` ключ сервера с SHA-256-отпечатком.
class KnownHostsKey {
  const KnownHostsKey({
    required this.fingerprint,
    required this.keyType,
    required this.hostPattern,
    required this.hashed,
  });

  final String fingerprint;
  final String keyType;
  final String hostPattern;
  final bool hashed;

  @override
  String toString() => 'KnownHostsKey($keyType, $fingerprint)';
}

/// Возвращает уникальные ключи из [content], относящиеся к [host]:[port].
///
/// Битые строки и неподдерживаемые типы пропускаются; результат сортируется
/// по предпочтению алгоритмов (Ed25519 → ECDSA → RSA → остальные).
List<KnownHostsKey> findKnownHostsKeys(
  String content, {
  required String host,
  int port = 22,
}) {
  final normalizedHost = host.trim().toLowerCase();
  if (normalizedHost.isEmpty) {
    return const <KnownHostsKey>[];
  }
  final safePort = port >= 1 && port <= 65535 ? port : 22;
  final candidates = <String>[
    safePort == 22 ? normalizedHost : '[$normalizedHost]:$safePort',
  ];
  final result = <String, KnownHostsKey>{};
  for (final rawLine in content.split(RegExp(r'\r?\n'))) {
    var line = rawLine.trim();
    if (line.isEmpty || line.startsWith('#')) {
      continue;
    }
    if (line.startsWith('\uFEFF')) {
      line = line.substring(1).trim();
      if (line.isEmpty || line.startsWith('#')) {
        continue;
      }
    }
    final tokens = line.split(RegExp(r'\s+'));
    if (tokens.isEmpty || tokens.first.startsWith('@')) {
      // @cert-authority/@revoked не являются обычным ключом сервера.
      continue;
    }
    if (tokens.length < 3) {
      continue;
    }
    final hostField = tokens[0];
    final keyType = tokens[1];
    final keyBase64 = tokens[2];
    if (keyType.isEmpty || keyBase64.isEmpty) {
      continue;
    }
    final List<int> blob;
    try {
      blob = base64.decode(keyBase64);
    } catch (_) {
      continue;
    }
    if (blob.isEmpty) {
      continue;
    }
    final bool matched;
    final bool hashed;
    if (hostField.startsWith('|')) {
      matched = _hashedHostMatches(hostField, candidates);
      hashed = true;
    } else {
      matched = _plainHostMatches(hostField, candidates);
      hashed = false;
    }
    if (!matched) {
      continue;
    }
    final digest = crypto.sha256.convert(blob).bytes;
    final fingerprint = normalizeBackupHostKeyFingerprint(
      'SHA256:${base64.encode(digest).replaceAll('=', '')}',
    );
    if (!isValidBackupHostKeyFingerprint(fingerprint)) {
      continue;
    }
    final dedupeKey = '$keyType|$fingerprint';
    result.putIfAbsent(
      dedupeKey,
      () => KnownHostsKey(
        fingerprint: fingerprint,
        keyType: keyType,
        hostPattern: hostField,
        hashed: hashed,
      ),
    );
  }
  final keys = result.values.toList(growable: false);
  keys.sort((a, b) {
    final p = _keyPriority(a.keyType).compareTo(_keyPriority(b.keyType));
    if (p != 0) {
      return p;
    }
    final f = a.fingerprint.compareTo(b.fingerprint);
    if (f != 0) {
      return f;
    }
    return a.keyType.compareTo(b.keyType);
  });
  return List<KnownHostsKey>.unmodifiable(keys);
}

int _keyPriority(String keyType) {
  final lower = keyType.toLowerCase();
  if (lower.contains('ed25519')) {
    return 0;
  }
  if (lower.contains('ecdsa')) {
    return 1;
  }
  if (lower.contains('rsa')) {
    return 2;
  }
  return 3;
}

bool _plainHostMatches(String hostField, List<String> candidates) {
  final patterns = hostField
      .split(',')
      .map((part) => part.trim().toLowerCase())
      .where((part) => part.isNotEmpty)
      .toList(growable: false);
  if (patterns.isEmpty) {
    return false;
  }
  for (final pattern in patterns) {
    if (pattern.startsWith('!') &&
        candidates.any(
          (candidate) => _globMatch(pattern.substring(1), candidate),
        )) {
      return false;
    }
  }
  for (final pattern in patterns) {
    if (pattern.startsWith('!')) {
      continue;
    }
    if (candidates.any((candidate) => _globMatch(pattern, candidate))) {
      return true;
    }
  }
  return false;
}

bool _globMatch(String pattern, String value) {
  if (pattern.isEmpty) {
    return false;
  }
  final lowerPattern = pattern.toLowerCase();
  final lowerValue = value.toLowerCase();
  var p = 0;
  var v = 0;
  var star = -1;
  var starMatch = 0;
  while (v < lowerValue.length) {
    if (p < lowerPattern.length &&
        (lowerPattern.codeUnitAt(p) == 0x3F /* ? */ ||
            lowerPattern.codeUnitAt(p) == lowerValue.codeUnitAt(v))) {
      p++;
      v++;
    } else if (p < lowerPattern.length &&
        lowerPattern.codeUnitAt(p) == 0x2A /* * */ ) {
      star = p++;
      starMatch = v;
    } else if (star >= 0) {
      p = star + 1;
      v = ++starMatch;
    } else {
      return false;
    }
  }
  while (p < lowerPattern.length && lowerPattern.codeUnitAt(p) == 0x2A) {
    p++;
  }
  return p == lowerPattern.length;
}

bool _hashedHostMatches(String token, List<String> candidates) {
  final parts = token.split('|');
  if (parts.length != 4 || parts[1] != '1') {
    return false;
  }
  try {
    final salt = base64.decode(parts[2]);
    final expected = base64.decode(parts[3]);
    if (salt.isEmpty || expected.isEmpty) {
      return false;
    }
    final hmac = crypto.Hmac(crypto.sha1, salt);
    for (final candidate in candidates) {
      final digest = hmac.convert(utf8.encode(candidate)).bytes;
      if (_constantTimeEquals(digest, expected)) {
        return true;
      }
    }
  } catch (_) {
    return false;
  }
  return false;
}

bool _constantTimeEquals(List<int> a, List<int> b) {
  if (a.length != b.length) {
    return false;
  }
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}
