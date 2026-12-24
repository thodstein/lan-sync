/// Подпись и каноническое представление манифеста обновлений LAN Sync.
///
/// Манифест `lan-sync-update.json` подписывается Ed25519 ключом в GitHub
/// Actions (секрет `UPDATE_MANIFEST_PRIVATE_KEY`). Приложение проверяет
/// подпись встроенным публичным ключом, поэтому манифест с зеркала нельзя
/// подменить даже при компрометации зеркала. Старые неподписанные манифесты
/// принимаются только напрямую с `github.com` (доверенный HTTPS-источник).
library;

import 'dart:convert';

import 'package:cryptography/cryptography.dart';

/// Публичный ключ Ed25519 (32 байта, base64) для проверки подписи манифеста.
const String updateManifestPublicKeyBase64 =
    'QPXaWMcO/RnQCwGNx0zOujXeaAKQ3HwhaobHn06mdXE=';

/// Идентификатор текущего ключа подписи манифеста (для ротации ключей).
const String updateManifestKeyId = 'v1';

/// Доверенные публичные ключи Ed25519 (32 байта, base64) по keyId.
const Map<String, String> updateManifestPublicKeys = <String, String>{
  updateManifestKeyId: updateManifestPublicKeyBase64,
};

/// Канонический JSON манифеста для подписи: без поля `signature`,
/// с рекурсивно отсортированными ключами объектов и без пробелов.
String canonicalUpdateManifestPayload(Map<String, dynamic> manifest) {
  final copy = Map<String, dynamic>.from(manifest)..remove('signature');
  return jsonEncode(_canonicalize(copy));
}

dynamic _canonicalize(dynamic value) {
  if (value is Map) {
    final keys = value.keys.map((key) => '$key').toList(growable: false)
      ..sort();
    return <String, dynamic>{
      for (final key in keys) key: _canonicalize(value[key]),
    };
  }
  if (value is List) {
    return value.map(_canonicalize).toList(growable: false);
  }
  return value;
}

/// Проверяет Ed25519-подпись манифеста обновления.
///
/// Если [publicKeyBase64] не задан, ключ выбирается по полю `keyId` манифеста
/// (либо используется ключ по умолчанию). Это позволяет ротировать ключи,
/// добавляя новые в [updateManifestPublicKeys].
Future<bool> verifyUpdateManifestSignature(
  Map<String, dynamic> manifest, {
  String? publicKeyBase64,
}) async {
  final rawSignature = manifest['signature'];
  if (rawSignature is! String || rawSignature.trim().isEmpty) {
    return false;
  }
  try {
    final keyId = '${manifest['keyId'] ?? updateManifestKeyId}'.trim();
    final resolvedKey =
        publicKeyBase64 ??
        updateManifestPublicKeys[keyId] ??
        updateManifestPublicKeyBase64;
    final signature = base64Decode(rawSignature.trim());
    final publicKey = base64Decode(resolvedKey.trim());
    if (signature.length != 64 || publicKey.length != 32) {
      return false;
    }
    return await Ed25519().verify(
      utf8.encode(canonicalUpdateManifestPayload(manifest)),
      signature: Signature(
        signature,
        publicKey: SimplePublicKey(publicKey, type: KeyPairType.ed25519),
      ),
    );
  } catch (_) {
    return false;
  }
}
