/// Экспорт журнала диагностики с обязательной редакцией секретов и
/// понятными кодами ошибок (v3.9.x / v4.0.0).
library;

import 'dart:convert';

import '../database/app_database.dart';

/// Одна запись журнала после редакции.
class RedactedLogEntry {
  const RedactedLogEntry({
    required this.timestamp,
    required this.category,
    required this.fileName,
    required this.direction,
    required this.status,
    required this.message,
    this.errorCode,
  });

  final DateTime timestamp;
  final String category;
  final String fileName;
  final String direction;
  final String status;
  final String message;
  final String? errorCode;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'timestamp': timestamp.toUtc().toIso8601String(),
    'category': category,
    'fileName': fileName,
    'direction': direction,
    'status': status,
    'message': message,
    if (errorCode != null) 'errorCode': errorCode,
  };
}

/// Понятный код ошибки и рекомендация по исправлению.
class DiagnosticErrorInfo {
  const DiagnosticErrorInfo({
    required this.code,
    required this.title,
    required this.recommendation,
  });

  final String code;
  final String title;
  final String recommendation;
}

/// Каталог типовых ошибок LAN Sync: сопоставляет текст журнала с кодом и
/// инструкцией по исправлению. Не содержит секретов.
class DiagnosticErrorCatalog {
  DiagnosticErrorCatalog._();

  static const Map<String, DiagnosticErrorInfo> _catalog =
      <String, DiagnosticErrorInfo>{
        'NETWORK_UNREACHABLE': DiagnosticErrorInfo(
          code: 'NETWORK_UNREACHABLE',
          title: 'Устройство недоступно по сети',
          recommendation: 'Проверьте, что оба устройства в одной доверенной Wi-Fi сети, брандмауэр разрешает TCP 48720 и при необходимости включите облачный режим.',
        ),
        'AUTH_HOST_KEY': DiagnosticErrorInfo(
          code: 'AUTH_HOST_KEY',
          title: 'Отпечаток ключа сервера не совпадает',
          recommendation: 'Сверьте SHA256-отпечаток ключа на сервере и обновите его вручную только если вы уверены в смене ключа. Не отключайте проверку отпечатка.',
        ),
        'AUTH_FAILED': DiagnosticErrorInfo(
          code: 'AUTH_FAILED',
          title: 'Ошибка авторизации',
          recommendation: 'Проверьте логин, пароль/приватный ключ и парольную фразу. Секреты хранятся в защищённом хранилище ОС — при сомнении введите их заново.',
        ),
        'DISK_FULL': DiagnosticErrorInfo(
          code: 'DISK_FULL',
          title: 'Недостаточно места на диске',
          recommendation: 'Освободите место или измените порог свободного места в настройках; очистите корзину и временные .part-файлы.',
        ),
        'PERMISSION_DENIED': DiagnosticErrorInfo(
          code: 'PERMISSION_DENIED',
          title: 'Нет доступа к файлу или разрешения',
          recommendation: 'Выдайте приложению доступ к папке/уведомлениям/камере и проверьте разрешения Android или права Windows.',
        ),
        'TIMEOUT': DiagnosticErrorInfo(
          code: 'TIMEOUT',
          title: 'Превышено время ожидания',
          recommendation: 'Проверьте стабильность сети/relay и повторите операцию. Большие файлы можно докачать — .part сохраняется при обрыве.',
        ),
        'CHECKSUM_MISMATCH': DiagnosticErrorInfo(
          code: 'CHECKSUM_MISMATCH',
          title: 'Контрольная сумма не совпадает',
          recommendation: 'Файл повреждён или подменён при передаче — повторите передачу. Не отключайте проверку SHA-256; проверьте сеть/relay.',
        ),
        'UPDATE_SIGNATURE': DiagnosticErrorInfo(
          code: 'UPDATE_SIGNATURE',
          title: 'Подпись обновления недействительна',
          recommendation: 'Не устанавливайте обновление. Скачайте релиз с официального GitHub Releases; проверьте дату/системное время и зеркало.',
        ),
        'DB_ENCRYPTION': DiagnosticErrorInfo(
          code: 'DB_ENCRYPTION',
          title: 'База данных не зашифрована',
          recommendation: 'Проверьте SQLCipher/native assets и защищённое хранилище ОС; сделайте резервную копию перед миграцией.',
        ),
        'CLOUD_CONSENT': DiagnosticErrorInfo(
          code: 'CLOUD_CONSENT',
          title: 'Нет согласия на облако/мобильные данные',
          recommendation: 'Откройте тумблер «Облако» и подтвердите согласие на мобильные данные либо включите Wi-Fi-only.',
        ),
        'CLOUD_LIMIT': DiagnosticErrorInfo(
          code: 'CLOUD_LIMIT',
          title: 'Исчерпан лимит облачного трафика',
          recommendation: 'Увеличьте месячный лимит в настройках облака или дождитесь нового периода; локальная LAN-синхронизация продолжит работать.',
        ),
        'PAIRING_REJECTED': DiagnosticErrorInfo(
          code: 'PAIRING_REJECTED',
          title: 'Сопряжение отклонено или код неверен',
          recommendation: 'Создайте новый QR/6-значный код на ПК и повторите; проверьте системное время на устройствах.',
        ),
        'CALL_FAILED': DiagnosticErrorInfo(
          code: 'CALL_FAILED',
          title: 'Не удалось установить звонок',
          recommendation: 'Проверьте разрешения камеры/микрофона, сеть и доступность TURN/relay; для LAN убедитесь, что устройства в одной сети.',
        ),
        'PATH_BLOCKED': DiagnosticErrorInfo(
          code: 'PATH_BLOCKED',
          title: 'Операция с путём заблокирована',
          recommendation: 'Удалённый путь содержит недопустимые элементы или выходит за корневую папку. Это защита от path traversal — повторите с корректным путём.',
        ),
      };

  /// Определяет код ошибки по тексту сообщения/статусу.
  static DiagnosticErrorInfo? classify(String message, {String? status}) {
    final text = message.toLowerCase();
    final st = (status ?? '').toLowerCase();
    bool has(List<String> needles) => needles.any(text.contains);
    if (has(<String>['host key', 'отпечаток', 'fingerprint', 'mitm'])) {
      return _catalog['AUTH_HOST_KEY'];
    }
    if (has(<String>['sha-256', 'sha256', 'контрольная сумма', 'checksum'])) {
      return _catalog['CHECKSUM_MISMATCH'];
    }
    if (has(<String>[
      'no space',
      'enospc',
      'недостаточно места',
      'диск заполнен',
      'disk full',
    ])) {
      return _catalog['DISK_FULL'];
    }
    if (has(<String>[
      'permission denied',
      'eacces',
      'нет доступа',
      'разрешение',
      'permission',
    ])) {
      return _catalog['PERMISSION_DENIED'];
    }
    if (has(<String>['timeout', 'тайм-аут', 'таймаут', 'timed out'])) {
      return _catalog['TIMEOUT'];
    }
    if (has(<String>['signature', 'подпись обновлен', 'manifest signed'])) {
      return _catalog['UPDATE_SIGNATURE'];
    }
    if (has(<String>['sqlcipher', 'db encryption', 'шифрование бд'])) {
      return _catalog['DB_ENCRYPTION'];
    }
    if (has(<String>[
      'cloud_consent',
      'согласие на мобильные',
      'mobile consent',
    ])) {
      return _catalog['CLOUD_CONSENT'];
    }
    if (has(<String>['cloud_limit', 'лимит облач', 'monthly limit'])) {
      return _catalog['CLOUD_LIMIT'];
    }
    if (has(<String>['pair', 'сопряжен', 'pairing'])) {
      return _catalog['PAIRING_REJECTED'];
    }
    if (has(<String>['call_', 'звонок', 'webrtc'])) {
      return _catalog['CALL_FAILED'];
    }
    if (has(<String>[
      'path traversal',
      'недопустимый путь',
      'за пределами корня',
    ])) {
      return _catalog['PATH_BLOCKED'];
    }
    if (has(<String>['auth', 'авторизац', 'пароль', 'неверн'])) {
      return _catalog['AUTH_FAILED'];
    }
    if (has(<String>[
      'socket',
      'сеть',
      'network',
      'unreachable',
      'econn',
      'relay',
    ])) {
      return _catalog['NETWORK_UNREACHABLE'];
    }
    if (st == 'error' || st == 'failed') {
      return const DiagnosticErrorInfo(
        code: 'UNKNOWN_ERROR',
        title: 'Неизвестная ошибка',
        recommendation: 'Экспортируйте журнал и проверьте диагностику сети/хранилищ; повторите операцию после перезапуска приложения.',
      );
    }
    return null;
  }
}

/// Редактор секретов в строках журнала и произвольных текстах.
class LogSecretRedactor {
  LogSecretRedactor._();

  static const String mask = '***';

  static final List<RegExp> _patterns = <RegExp>[
    // Bearer/Basic — до общего key=value, чтобы не оставить токен после
    // «Authorization: Bearer …».
    RegExp(r'''(\b(?:Bearer|Basic)\s+)([A-Za-z0-9._~+/\-]+=*)'''),
    // JSON-поля секретов.
    RegExp(
      r'''("(?:password|passwd|passphrase|token|secret|api[_-]?key|access[_-]?token|refresh[_-]?token|private[_-]?key|authorization|cookie|pin|cvv)"\s*:\s*")([^"\\]*(?:\\.[^"\\]*)*)(")''',
      caseSensitive: false,
    ),
    // key=value / key: value.
    RegExp(
      r'''(\b(?:password|passwd|passphrase|token|secret|api[_-]?key|access[_-]?token|refresh[_-]?token|private[_-]?key|authorization|pin|cvv)\b\s*[:=]\s*)([^\s,;'"&]+)''',
      caseSensitive: false,
    ),
    // JWT (three base64url segments).
    RegExp(
      r'''\beyJ[A-Za-z0-9_-]{6,}\.[A-Za-z0-9_-]{6,}\.[A-Za-z0-9_-]{6,}\b''',
    ),
    // URL userinfo.
    RegExp(r'''([a-zA-Z][a-zA-Z0-9+.-]*://[^/\s:@]+:)([^@\s/]+)(@)'''),
    // Query token parameters in URLs.
    RegExp(
      r'''([?&](?:token|access_token|password|passphrase|key|secret|api_key)=)([^&\s#]+)''',
      caseSensitive: false,
    ),
    // PEM private key blocks.
    RegExp(
      r'-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z ]*PRIVATE KEY-----',
    ),
    // Recovery phrases (25 words) are hard to detect safely; mask after labels.
    RegExp(
      r'''((?:recovery|восстановительн\w*|seed|mnemonic|фраз\w*)\s*(?:key|phrase|код|фраза)?\s*[:=]\s*)([^\r\n]+)''',
      caseSensitive: false,
    ),
  ];

  /// Маскирует секреты в одной строке.
  static String redactLine(String input) {
    if (input.isEmpty) {
      return input;
    }
    var result = input.replaceAll('\r', ' ').replaceAll('\n', ' ');
    for (final pattern in _patterns) {
      result = result.replaceAllMapped(pattern, (match) {
        // Три группы — JSON-поле ("key":"value") или URL userinfo
        // (scheme://user:pass@): сохраняем закрывающую кавычку/@.
        if (match.groupCount >= 3 &&
            match.group(1) != null &&
            match.group(3) != null) {
          return '${match.group(1)}$mask${match.group(3)}';
        }
        if (match.groupCount >= 2 && match.group(2) != null) {
          return '${match.group(1)}$mask';
        }
        return mask;
      });
    }
    return result;
  }

  /// Маскирует многострочный текст.
  static String redact(String input) {
    if (input.isEmpty) {
      return input;
    }
    return input.split(RegExp(r'\r?\n')).map(redactLine).join('\n');
  }

  /// Проверяет, что строка не содержит очевидных секретов после редакции.
  static bool looksRedacted(String input) => redact(input) == input;
}

/// Снимок диагностики для экспорта.
class DiagnosticExport {
  const DiagnosticExport({
    required this.generatedAt,
    required this.appVersion,
    required this.deviceName,
    required this.entries,
    required this.issues,
    this.extra = const <String, dynamic>{},
  });

  final DateTime generatedAt;
  final String appVersion;
  final String deviceName;
  final List<RedactedLogEntry> entries;
  final List<Map<String, dynamic>> issues;
  final Map<String, dynamic> extra;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'format': 'lansync-diagnostics',
    'version': 1,
    'generatedAt': generatedAt.toUtc().toIso8601String(),
    'appVersion': appVersion,
    'deviceName': deviceName,
    'entries': entries.map((e) => e.toJson()).toList(growable: false),
    'issues': issues,
    if (extra.isNotEmpty) 'extra': extra,
  };

  String toPrettyJson() => const JsonEncoder.withIndent('  ').convert(toJson());
}

/// Сервис формирования экспорта журнала без секретов.
class LogExportService {
  LogExportService({
    required AppDatabase db,
    required String appVersion,
    required String deviceName,
    DateTime Function()? clock,
    int maxEntries = 1000,
  }) : _db = db,
       _appVersion = appVersion,
       _deviceName = deviceName,
       _clock = clock ?? DateTime.now,
       maxEntries = maxEntries < 1 ? 1 : maxEntries;

  final AppDatabase _db;
  final String _appVersion;
  final String _deviceName;
  final DateTime Function() _clock;
  final int maxEntries;

  /// Собирает экспорт: читает журнал, редактирует секреты, классифицирует
  /// ошибки и добавляет сводку по кодам.
  Future<DiagnosticExport> buildExport({
    Map<String, dynamic> extra = const <String, dynamic>{},
  }) async {
    List<SyncLogEntry> logs;
    try {
      logs = await _db.getLogs(limit: maxEntries);
    } catch (_) {
      logs = const <SyncLogEntry>[];
    }
    final redacted = <RedactedLogEntry>[];
    final issueCounts = <String, int>{};
    for (final row in logs) {
      final message = LogSecretRedactor.redactLine(row.message);
      final fileName = LogSecretRedactor.redactLine(row.fileName);
      final info = DiagnosticErrorCatalog.classify(
        row.message,
        status: row.status,
      );
      final code = info?.code;
      if (code != null) {
        issueCounts[code] = (issueCounts[code] ?? 0) + 1;
      }
      redacted.add(
        RedactedLogEntry(
          timestamp: row.timestamp,
          category: LogSecretRedactor.redactLine(row.category),
          fileName: fileName,
          direction: row.direction,
          status: row.status,
          message: message,
          errorCode: code,
        ),
      );
    }
    final issues =
        issueCounts.entries
            .map((entry) {
              final info =
                  DiagnosticErrorCatalog.classify(entry.key) ??
                  _catalogForCode(entry.key);
              return <String, dynamic>{
                'code': entry.key,
                'count': entry.value,
                if (info != null) 'title': info.title,
                if (info != null) 'recommendation': info.recommendation,
              };
            })
            .toList(growable: false)
          ..sort((a, b) => (b['count'] as int).compareTo(a['count'] as int));
    final safeExtra = Map<String, dynamic>.from(extra);
    return DiagnosticExport(
      generatedAt: _clock().toUtc(),
      appVersion: _appVersion,
      deviceName: LogSecretRedactor.redactLine(_deviceName),
      entries: List<RedactedLogEntry>.unmodifiable(redacted),
      issues: List<Map<String, dynamic>>.unmodifiable(issues),
      extra: _sanitizeExtra(safeExtra),
    );
  }

  static DiagnosticErrorInfo? _catalogForCode(String code) {
    // Ищем по коду напрямую через классификацию служебной строки.
    switch (code) {
      case 'NETWORK_UNREACHABLE':
        return DiagnosticErrorCatalog.classify('network');
      case 'AUTH_HOST_KEY':
        return DiagnosticErrorCatalog.classify('host key');
      case 'AUTH_FAILED':
        return DiagnosticErrorCatalog.classify('auth');
      case 'DISK_FULL':
        return DiagnosticErrorCatalog.classify('no space');
      case 'PERMISSION_DENIED':
        return DiagnosticErrorCatalog.classify('permission');
      case 'TIMEOUT':
        return DiagnosticErrorCatalog.classify('timeout');
      case 'CHECKSUM_MISMATCH':
        return DiagnosticErrorCatalog.classify('sha256');
      case 'UPDATE_SIGNATURE':
        return DiagnosticErrorCatalog.classify('signature');
      case 'DB_ENCRYPTION':
        return DiagnosticErrorCatalog.classify('sqlcipher');
      case 'CLOUD_CONSENT':
        return DiagnosticErrorCatalog.classify('cloud_consent');
      case 'CLOUD_LIMIT':
        return DiagnosticErrorCatalog.classify('cloud_limit');
      case 'PAIRING_REJECTED':
        return DiagnosticErrorCatalog.classify('pairing');
      case 'CALL_FAILED':
        return DiagnosticErrorCatalog.classify('call_');
      case 'PATH_BLOCKED':
        return DiagnosticErrorCatalog.classify('недопустимый путь');
    }
    return null;
  }

  static final RegExp _secretExtraKey = RegExp(
    r'(password|passwd|passphrase|secret|token|api[_-]?key|private[_-]?key|authorization|cookie|recovery|seed|mnemonic)',
    caseSensitive: false,
  );

  Map<String, dynamic> _sanitizeExtra(Map<String, dynamic> extra) {
    final result = <String, dynamic>{};
    for (final entry in extra.entries) {
      final value = entry.value;
      if (_secretExtraKey.hasMatch(entry.key)) {
        result[entry.key] = LogSecretRedactor.mask;
        continue;
      }
      if (value is String) {
        result[entry.key] = LogSecretRedactor.redactLine(value);
      } else if (value is num || value is bool || value == null) {
        result[entry.key] = value;
      } else if (value is Map) {
        result[entry.key] = _sanitizeExtra(Map<String, dynamic>.from(value));
      } else if (value is List) {
        result[entry.key] = value
            .map(
              (item) =>
                  item is String ? LogSecretRedactor.redactLine(item) : item,
            )
            .toList(growable: false);
      }
    }
    return result;
  }
}
