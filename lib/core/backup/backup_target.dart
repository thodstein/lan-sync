/// Внешние цели резервного копирования 3-2-1 2.0 (WebDAV, S3 и SFTP):
/// модель конфигурации без секретов, статусы, очередь повторной отправки,
/// ошибки без утечки секретов и константы KV/SecretStore.
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import '../utils/path_sanitizer.dart';

/// KV-ключи для внешних целей резервного копирования.
///
/// Дублируются константами здесь, чтобы слой бэкапов не зависел от правок
/// `app_database.dart`; main-агент добавляет их в `KvKeys` и проверяет, что
/// они НЕ входят в `SettingsBackupService.portableKvKeys`.
const String backupTargetsKvKey = 'backup_targets_v1';
const String backupTargetStatusKvKey = 'backup_targets_status_v1';
const String backupOutboxKvKey = 'backup_outbox_v1';

/// Префикс ключей SecretStore для секретов внешних целей.
const String backupTargetSecretKeyPrefix = 'backup.target.';

/// Ключ секрета цели в SecretStore: `backup.target.<id>.<field>.v1`.
String backupTargetSecretStoreKey(String targetId, String field) =>
    '$backupTargetSecretKeyPrefix$targetId.$field.v1';

/// Поля секретов внешних целей.
class BackupTargetSecretFields {
  BackupTargetSecretFields._();

  static const String password = 'password';
  static const String token = 'token';
  static const String accessKeyId = 'accessKeyId';
  static const String secretAccessKey = 'secretAccessKey';
  static const String sessionToken = 'sessionToken';

  /// Приватный ключ SSH в формате PEM (OpenSSH, PKCS#1 RSA или SEC1 EC).
  static const String privateKey = 'privateKey';

  /// Парольная фраза приватного ключа SSH (необязательна для ключей без шифрования).
  static const String privateKeyPassphrase = 'privateKeyPassphrase';

  static const List<String> all = <String>[
    password,
    token,
    accessKeyId,
    secretAccessKey,
    sessionToken,
    privateKey,
    privateKeyPassphrase,
  ];

  /// Секреты, для которых значимы пробелы и переводы строк (пароли и
  /// парольные фразы): сохраняются и передаются без trim.
  static bool isRaw(String field) {
    if (field == password || field == privateKeyPassphrase) {
      return true;
    }
    final lower = field.toLowerCase();
    return lower.contains('password') || lower.contains('passphrase');
  }
}

/// Тип внешней цели: WebDAV, S3-совместимое хранилище или SFTP (SSH).
enum BackupTargetKind { webdav, s3, sftp }

/// Тип авторизации внешней цели.
///
/// Для WebDAV: [basic] (логин/пароль) и [bearer] (токен). Для SFTP: [basic]
/// (логин/пароль SSH) и [privateKey] (приватный ключ SSH). Для S3 не
/// используется — применяется подпись SigV4.
enum BackupTargetAuthType { basic, bearer, privateKey }

/// Максимальная длина цепочки ProxyJump (число jump-серверов).
const int maxSftpJumpHosts = 5;

/// Имена полей секретов jump-серверов по умолчанию (в SecretStore:
/// `backup.target.<id>.<ref>.v1`). Сами значения в конфигурации не хранятся.
String defaultSftpJumpPasswordSecretRef(int index) => 'jump${index}Password';
String defaultSftpJumpPrivateKeySecretRef(int index) =>
    'jump${index}PrivateKey';
String defaultSftpJumpPassphraseSecretRef(int index) =>
    'jump${index}Passphrase';

/// Один jump-сервер (bastion) цепочки SFTP ProxyJump.
///
/// Содержит только несекретные параметры подключения и ссылки на поля
/// SecretStore; пароли/ключи/парольные фразы в конфигурации и JSON не
/// хранятся. Отпечаток ключа jump-сервера обязателен и проверяется на каждом
/// прыжке.
class SftpJumpHost {
  const SftpJumpHost({
    required this.host,
    this.port = 22,
    required this.username,
    this.authType = BackupTargetAuthType.basic,
    this.hostKeyFingerprint = '',
    this.passwordSecretRef = '',
    this.privateKeySecretRef = '',
    this.passphraseSecretRef = '',
  });

  final String host;
  final int port;
  final String username;
  final BackupTargetAuthType authType;
  final String hostKeyFingerprint;

  /// Ссылки на поля SecretStore (не значения секретов). Пустое значение —
  /// поле по умолчанию `jump<index>Password` и т.п.
  final String passwordSecretRef;
  final String privateKeySecretRef;
  final String passphraseSecretRef;

  String passwordRefAt(int index) {
    final ref = passwordSecretRef.trim();
    return ref.isEmpty ? defaultSftpJumpPasswordSecretRef(index) : ref;
  }

  String privateKeyRefAt(int index) {
    final ref = privateKeySecretRef.trim();
    return ref.isEmpty ? defaultSftpJumpPrivateKeySecretRef(index) : ref;
  }

  String passphraseRefAt(int index) {
    final ref = passphraseSecretRef.trim();
    return ref.isEmpty ? defaultSftpJumpPassphraseSecretRef(index) : ref;
  }

  SftpJumpHost copyWith({
    String? host,
    int? port,
    String? username,
    BackupTargetAuthType? authType,
    String? hostKeyFingerprint,
    String? passwordSecretRef,
    String? privateKeySecretRef,
    String? passphraseSecretRef,
  }) {
    return SftpJumpHost(
      host: host ?? this.host,
      port: port ?? this.port,
      username: username ?? this.username,
      authType: authType ?? this.authType,
      hostKeyFingerprint: hostKeyFingerprint ?? this.hostKeyFingerprint,
      passwordSecretRef: passwordSecretRef ?? this.passwordSecretRef,
      privateKeySecretRef: privateKeySecretRef ?? this.privateKeySecretRef,
      passphraseSecretRef: passphraseSecretRef ?? this.passphraseSecretRef,
    );
  }

  /// JSON только с несекретными полями и ссылками на SecretStore.
  Map<String, dynamic> toJson() => <String, dynamic>{
    'host': host,
    'port': port,
    'username': username,
    'authType': authType.name,
    'hostKeyFingerprint': hostKeyFingerprint,
    if (passwordSecretRef.trim().isNotEmpty)
      'passwordSecretRef': passwordSecretRef.trim(),
    if (privateKeySecretRef.trim().isNotEmpty)
      'privateKeySecretRef': privateKeySecretRef.trim(),
    if (passphraseSecretRef.trim().isNotEmpty)
      'passphraseSecretRef': passphraseSecretRef.trim(),
  };

  factory SftpJumpHost.fromJson(Map<String, dynamic> json) {
    final rawAuth = _asString(json['authType']).toLowerCase();
    var authType = BackupTargetAuthType.basic;
    for (final value in BackupTargetAuthType.values) {
      if (value.name.toLowerCase() == rawAuth) {
        authType = value;
        break;
      }
    }
    final rawPort = json['port'];
    int port;
    if (rawPort == null) {
      port = 22;
    } else if (rawPort is num) {
      port = rawPort.toInt();
    } else {
      port = int.tryParse('$rawPort'.trim()) ?? 0;
    }
    return SftpJumpHost(
      host: _asString(json['host']).trim(),
      port: port,
      username: _asString(json['username']).trim(),
      authType: authType,
      hostKeyFingerprint: _asString(json['hostKeyFingerprint']).trim(),
      passwordSecretRef: _asString(json['passwordSecretRef']).trim(),
      privateKeySecretRef: _asString(json['privateKeySecretRef']).trim(),
      passphraseSecretRef: _asString(json['passphraseSecretRef']).trim(),
    );
  }

  static SftpJumpHost? tryParse(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    try {
      return SftpJumpHost.fromJson(Map<String, dynamic>.from(raw));
    } catch (_) {
      return null;
    }
  }
}

/// Шаблон имени файла резервной копии LAN Sync.
final RegExp backupFileNameRegExp = RegExp(
  r'^lan-sync-backup-\d{8}-\d{6}(-\d+)?\.lsyncbackup$',
);

bool isBackupFileName(String name) => backupFileNameRegExp.hasMatch(name);

/// Регулярное выражение идентификатора цели (16 hex-символов).
final RegExp backupTargetIdRegExp = RegExp(r'^[0-9a-f]{16}$');

/// Максимальное число попыток автоматической отправки из очереди.
const int maxBackupOutboxAttempts = 5;

/// Задержки повторной отправки после неудачных попыток (1 мин, 5 мин,
/// 15 мин, 1 ч). Всего выполняется не более 5 попыток; после 5-й неудачи
/// запись остаётся в очереди с `nextAttemptAt == null` (исчерпала лимит) и
/// ждёт ручного повтора («Повторить отправку»).
const List<Duration> backupOutboxBackoff = <Duration>[
  Duration(minutes: 1),
  Duration(minutes: 5),
  Duration(minutes: 15),
  Duration(hours: 1),
];

/// Вид ошибки внешней цели.
enum BackupTargetErrorKind {
  validation,
  auth,
  notFound,
  conflict,
  rateLimited,
  server,
  network,
  timeout,
  protocol,
  secretStore,
  unknown,
}

/// Ошибка внешней цели без секретов и тела ответа сервера.
class BackupTargetException implements Exception {
  const BackupTargetException(
    this.kind, {
    required this.message,
    this.statusCode,
  });

  final BackupTargetErrorKind kind;
  final String message;
  final int? statusCode;

  @override
  String toString() {
    final code = statusCode == null ? '' : ' [$statusCode]';
    return 'BackupTargetException(${kind.name}$code): $message';
  }
}

/// Очищает текст ошибки от управляющих символов и ограничивает длину.
String sanitizeBackupErrorText(String raw, {int maxLength = 220}) {
  var text = raw
      .replaceAll(RegExp(r'[\x00-\x1F\x7F]+'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (text.length > maxLength) {
    final cut = maxLength <= 1 ? 0 : maxLength - 1;
    text = '${text.substring(0, cut)}…';
  }
  return text;
}

/// Заменяет вхождения секретов на `***`, чтобы они не попали в ошибки/логи.
String redactBackupSecrets(String text, Iterable<String?> secrets) {
  var result = text;
  for (final secret in secrets) {
    if (secret == null || secret.length < 3) {
      continue;
    }
    result = result.replaceAll(secret, '***');
  }
  return result;
}

/// Секреты цели, загруженные из SecretStore (никогда не сериализуются в KV).
class BackupTargetSecrets {
  const BackupTargetSecrets({
    this.password,
    this.token,
    this.accessKeyId,
    this.secretAccessKey,
    this.sessionToken,
    this.privateKey,
    this.privateKeyPassphrase,
    this.jumpSecrets = const <String, String>{},
  });

  final String? password;
  final String? token;
  final String? accessKeyId;
  final String? secretAccessKey;
  final String? sessionToken;
  final String? privateKey;
  final String? privateKeyPassphrase;

  /// Секреты jump-серверов ProxyJump, ключ — ссылка/имя поля из
  /// конфигурации (`jump0Password`, `jump0PrivateKey` и т.п.). Значения
  /// загружаются только из SecretStore и не сериализуются в JSON/KV.
  final Map<String, String> jumpSecrets;

  static const BackupTargetSecrets empty = BackupTargetSecrets();

  bool get isEmpty =>
      (password ?? '').isEmpty &&
      (token ?? '').isEmpty &&
      (accessKeyId ?? '').isEmpty &&
      (secretAccessKey ?? '').isEmpty &&
      (sessionToken ?? '').isEmpty &&
      (privateKey ?? '').isEmpty &&
      (privateKeyPassphrase ?? '').isEmpty &&
      jumpSecrets.values.every((value) => value.isEmpty);

  String? valueOf(String field) {
    switch (field) {
      case BackupTargetSecretFields.password:
        return password;
      case BackupTargetSecretFields.token:
        return token;
      case BackupTargetSecretFields.accessKeyId:
        return accessKeyId;
      case BackupTargetSecretFields.secretAccessKey:
        return secretAccessKey;
      case BackupTargetSecretFields.sessionToken:
        return sessionToken;
      case BackupTargetSecretFields.privateKey:
        return privateKey;
      case BackupTargetSecretFields.privateKeyPassphrase:
        return privateKeyPassphrase;
      default:
        return jumpSecrets[field];
    }
  }

  Map<String, String> toSecretMap({bool omitEmpty = true}) {
    final map = <String, String>{};
    for (final field in BackupTargetSecretFields.all) {
      final value = valueOf(field);
      if (value == null || (omitEmpty && value.isEmpty)) {
        continue;
      }
      map[field] = value;
    }
    jumpSecrets.forEach((field, value) {
      if (omitEmpty && value.isEmpty) {
        return;
      }
      map[field] = value;
    });
    return map;
  }

  List<String?> get secretValues => <String?>[
    password,
    token,
    accessKeyId,
    secretAccessKey,
    sessionToken,
    privateKey,
    privateKeyPassphrase,
    ...jumpSecrets.values,
  ];
}

/// Конфигурация внешней цели. Не содержит секретов (пароль/токен/ключи
/// хранятся только в SecretStore); отпечаток ключа SFTP-сервера не секретен.
class BackupTargetConfig {
  const BackupTargetConfig({
    required this.id,
    required this.kind,
    required this.name,
    this.enabled = true,
    required this.endpoint,
    this.remotePath = '',
    this.username = '',
    this.region = '',
    this.bucket = '',
    this.pathStyle = true,
    this.authType = BackupTargetAuthType.basic,
    this.allowInsecureHttp = false,
    this.hostKeyFingerprint = '',
    this.jumpHosts = const <SftpJumpHost>[],
  });

  /// 16 hex-символов, стабильный идентификатор цели.
  final String id;
  final BackupTargetKind kind;
  final String name;
  final bool enabled;

  /// Базовый URL WebDAV или endpoint S3-совместимого сервиса.
  final String endpoint;

  /// Папка на WebDAV-сервере или префикс ключа в S3 (без ведущих слешей).
  final String remotePath;

  /// Логин WebDAV (Basic). Не секрет; пароль — в SecretStore.
  final String username;

  /// Регион S3 (например, `us-east-1`).
  final String region;

  /// Bucket S3.
  final String bucket;

  /// Path-style адресация S3: `https://host/bucket/key` вместо
  /// `https://bucket.host/key`. По умолчанию включена (MinIO/R2).
  final bool pathStyle;

  /// Тип авторизации WebDAV (для S3 не используется — SigV4).
  final BackupTargetAuthType authType;

  /// Явное разрешение HTTP (небезопасно, только осознанно/для loopback).
  final bool allowInsecureHttp;

  /// Отпечаток ключа SFTP-сервера в формате OpenSSH `SHA256:<base64>`
  /// (не секрет). Обязателен для SFTP и проверяется при каждом подключении.
  final String hostKeyFingerprint;

  /// Цепочка jump-серверов (ProxyJump/bastion) для SFTP, от ближайшего к
  /// клиенту до ближайшего к целевому серверу. Пустой список — прямое
  /// подключение (обратная совместимость).
  final List<SftpJumpHost> jumpHosts;

  bool get hasJumpHosts => jumpHosts.isNotEmpty;

  /// Первый jump-сервер (удобные геттеры для одиночного bastion).
  SftpJumpHost? get jumpHost => jumpHosts.isEmpty ? null : jumpHosts.first;
  String get jumpHostName => jumpHost?.host ?? '';
  int get jumpPort => jumpHost?.port ?? 22;
  String get jumpUsername => jumpHost?.username ?? '';
  BackupTargetAuthType get jumpAuthType =>
      jumpHost?.authType ?? BackupTargetAuthType.basic;
  String get jumpHostKeyFingerprint => jumpHost?.hostKeyFingerprint ?? '';
  String get jumpPasswordSecretRef => jumpHost?.passwordRefAt(0) ?? '';
  String get jumpPrivateKeySecretRef => jumpHost?.privateKeyRefAt(0) ?? '';
  String get jumpPassphraseSecretRef => jumpHost?.passphraseRefAt(0) ?? '';

  /// Все ссылки на секреты jump-серверов (для очистки/чтения SecretStore).
  List<String> get jumpSecretRefs {
    final refs = <String>[];
    for (var i = 0; i < jumpHosts.length; i++) {
      final jump = jumpHosts[i];
      refs.add(jump.passwordRefAt(i));
      refs.add(jump.privateKeyRefAt(i));
      refs.add(jump.passphraseRefAt(i));
    }
    return refs;
  }

  /// Список обязательных секретов для цели.
  static List<String> requiredSecretFields(
    BackupTargetKind kind,
    BackupTargetAuthType authType,
  ) {
    switch (kind) {
      case BackupTargetKind.webdav:
        return authType == BackupTargetAuthType.bearer
            ? const <String>[BackupTargetSecretFields.token]
            : const <String>[BackupTargetSecretFields.password];
      case BackupTargetKind.s3:
        return const <String>[
          BackupTargetSecretFields.accessKeyId,
          BackupTargetSecretFields.secretAccessKey,
        ];
      case BackupTargetKind.sftp:
        return authType == BackupTargetAuthType.privateKey
            ? const <String>[BackupTargetSecretFields.privateKey]
            : const <String>[BackupTargetSecretFields.password];
    }
  }

  List<String> get requiredSecrets {
    final fields = List<String>.from(requiredSecretFields(kind, authType));
    if (kind == BackupTargetKind.sftp) {
      for (var i = 0; i < jumpHosts.length; i++) {
        final jump = jumpHosts[i];
        if (jump.authType == BackupTargetAuthType.basic) {
          fields.add(jump.passwordRefAt(i));
        } else if (jump.authType == BackupTargetAuthType.privateKey) {
          fields.add(jump.privateKeyRefAt(i));
        }
      }
    }
    return fields;
  }

  /// Все секреты, допустимые для цели (обязательные и необязательные).
  /// Используется, чтобы не удалять парольную фразу приватного ключа SSH.
  static List<String> allowedSecretFields(
    BackupTargetKind kind,
    BackupTargetAuthType authType,
  ) {
    switch (kind) {
      case BackupTargetKind.webdav:
        return authType == BackupTargetAuthType.bearer
            ? const <String>[BackupTargetSecretFields.token]
            : const <String>[BackupTargetSecretFields.password];
      case BackupTargetKind.s3:
        return const <String>[
          BackupTargetSecretFields.accessKeyId,
          BackupTargetSecretFields.secretAccessKey,
          BackupTargetSecretFields.sessionToken,
        ];
      case BackupTargetKind.sftp:
        return authType == BackupTargetAuthType.privateKey
            ? const <String>[
                BackupTargetSecretFields.privateKey,
                BackupTargetSecretFields.privateKeyPassphrase,
              ]
            : const <String>[BackupTargetSecretFields.password];
    }
  }

  List<String> get allowedSecrets {
    final fields = List<String>.from(allowedSecretFields(kind, authType));
    if (kind == BackupTargetKind.sftp) {
      for (var i = 0; i < jumpHosts.length; i++) {
        final jump = jumpHosts[i];
        if (jump.authType == BackupTargetAuthType.basic) {
          fields.add(jump.passwordRefAt(i));
        } else if (jump.authType == BackupTargetAuthType.privateKey) {
          fields.add(jump.privateKeyRefAt(i));
          fields.add(jump.passphraseRefAt(i));
        }
      }
    }
    return fields;
  }

  /// Человекочитаемые подписи полей секретов (в винительном падеже для
  /// сообщений «Укажите …»).
  static String secretFieldLabel(String field) {
    switch (field) {
      case BackupTargetSecretFields.password:
        return 'пароль';
      case BackupTargetSecretFields.token:
        return 'токен доступа';
      case BackupTargetSecretFields.accessKeyId:
        return 'Access Key ID';
      case BackupTargetSecretFields.secretAccessKey:
        return 'Secret Access Key';
      case BackupTargetSecretFields.privateKey:
        return 'приватный ключ SSH';
      case BackupTargetSecretFields.privateKeyPassphrase:
        return 'парольную фразу приватного ключа';
      default:
        final lower = field.toLowerCase();
        if (lower.contains('jump')) {
          if (lower.contains('passphrase')) {
            return 'парольную фразу приватного ключа jump-сервера';
          }
          if (lower.contains('privatekey') || lower.contains('private_key')) {
            return 'приватный ключ SSH jump-сервера';
          }
          if (lower.contains('password')) {
            return 'пароль SSH jump-сервера';
          }
        }
        return field;
    }
  }

  /// Генерирует новый стабильный идентификатор (16 hex-символов).
  static String generateId() {
    final random = Random.secure();
    final buffer = StringBuffer();
    for (var i = 0; i < 8; i++) {
      buffer.write(random.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }

  BackupTargetConfig copyWith({
    String? id,
    BackupTargetKind? kind,
    String? name,
    bool? enabled,
    String? endpoint,
    String? remotePath,
    String? username,
    String? region,
    String? bucket,
    bool? pathStyle,
    BackupTargetAuthType? authType,
    bool? allowInsecureHttp,
    String? hostKeyFingerprint,
    List<SftpJumpHost>? jumpHosts,
  }) {
    return BackupTargetConfig(
      id: id ?? this.id,
      kind: kind ?? this.kind,
      name: name ?? this.name,
      enabled: enabled ?? this.enabled,
      endpoint: endpoint ?? this.endpoint,
      remotePath: remotePath ?? this.remotePath,
      username: username ?? this.username,
      region: region ?? this.region,
      bucket: bucket ?? this.bucket,
      pathStyle: pathStyle ?? this.pathStyle,
      authType: authType ?? this.authType,
      allowInsecureHttp: allowInsecureHttp ?? this.allowInsecureHttp,
      hostKeyFingerprint: hostKeyFingerprint ?? this.hostKeyFingerprint,
      jumpHosts: jumpHosts ?? this.jumpHosts,
    );
  }

  /// Толерантная сериализация. Секреты сюда не попадают (только host/port/
  /// username/отпечатки jump-серверов и ссылки на поля SecretStore).
  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'kind': kind.name,
    'name': name,
    'enabled': enabled,
    'endpoint': endpoint,
    'remotePath': remotePath,
    'username': username,
    'region': region,
    'bucket': bucket,
    'pathStyle': pathStyle,
    'authType': authType.name,
    'allowInsecureHttp': allowInsecureHttp,
    'hostKeyFingerprint': hostKeyFingerprint,
    if (jumpHosts.isNotEmpty)
      'jumpHosts': jumpHosts.map((jump) => jump.toJson()).toList(),
  };

  /// Толерантный разбор JSON: неизвестные поля игнорируются, отсутствующие
  /// получают значения по умолчанию. Бросает [FormatException] при
  /// некорректном типе/виде цели — для списков используйте [tryParse].
  factory BackupTargetConfig.fromJson(Map<String, dynamic> json) {
    final rawKind = _asString(json['kind']).toLowerCase();
    BackupTargetKind? kind;
    for (final value in BackupTargetKind.values) {
      if (value.name == rawKind) {
        kind = value;
        break;
      }
    }
    if (kind == null) {
      throw FormatException('Неизвестный тип внешнего хранилища: $rawKind');
    }
    final rawAuth = _asString(json['authType']).toLowerCase();
    var authType = BackupTargetAuthType.basic;
    for (final value in BackupTargetAuthType.values) {
      if (value.name.toLowerCase() == rawAuth) {
        authType = value;
        break;
      }
    }
    final jumps = <SftpJumpHost>[];
    final rawJumpHosts = json['jumpHosts'];
    if (rawJumpHosts is List) {
      for (final item in rawJumpHosts) {
        if (item is Map) {
          jumps.add(SftpJumpHost.fromJson(Map<String, dynamic>.from(item)));
        }
      }
    } else if (json.containsKey('jumpHost')) {
      final legacy = <String, dynamic>{
        'host': json['jumpHost'],
        'port': json['jumpPort'] ?? 22,
        'username': json['jumpUsername'] ?? '',
        'authType': json['jumpAuthType'] ?? 'basic',
        'hostKeyFingerprint': json['jumpHostKeyFingerprint'] ?? '',
        'passwordSecretRef': json['jumpPasswordSecretRef'] ?? '',
        'privateKeySecretRef': json['jumpPrivateKeySecretRef'] ?? '',
        'passphraseSecretRef': json['jumpPassphraseSecretRef'] ?? '',
      };
      if (_asString(legacy['host']).trim().isNotEmpty) {
        jumps.add(SftpJumpHost.fromJson(legacy));
      }
    }
    return BackupTargetConfig(
      id: _asString(json['id']).trim(),
      kind: kind,
      name: _asString(json['name']).trim(),
      enabled: _asBool(json['enabled'], fallback: true),
      endpoint: _asString(json['endpoint']).trim(),
      remotePath: _asString(json['remotePath']).trim(),
      username: _asString(json['username']).trim(),
      region: _asString(json['region']).trim(),
      bucket: _asString(json['bucket']).trim(),
      pathStyle: _asBool(json['pathStyle'], fallback: true),
      authType: authType,
      allowInsecureHttp: _asBool(json['allowInsecureHttp'], fallback: false),
      hostKeyFingerprint: _asString(json['hostKeyFingerprint']).trim(),
      jumpHosts: jumps,
    );
  }

  /// Толерантный разбор элемента списка целей (возвращает null при мусоре).
  static BackupTargetConfig? tryParse(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    try {
      final config = BackupTargetConfig.fromJson(
        Map<String, dynamic>.from(raw),
      );
      if (!backupTargetIdRegExp.hasMatch(config.id)) {
        return null;
      }
      return config;
    } catch (_) {
      return null;
    }
  }
}

String _asString(Object? value) => value is String ? value : '';

bool _asBool(Object? value, {required bool fallback}) {
  if (value is bool) {
    return value;
  }
  if (value is num) {
    return value != 0;
  }
  if (value is String) {
    final normalized = value.trim().toLowerCase();
    if (normalized == 'true' || normalized == '1') {
      return true;
    }
    if (normalized == 'false' || normalized == '0') {
      return false;
    }
  }
  return fallback;
}

/// Нормализует относительный путь папки/префикса.
///
/// Запрещает `..`, абсолютные пути, управляющие символы и слишком длинные
/// значения; остальные сегменты санитайзятся через [PathSanitizer].
String normalizeBackupRemotePath(String raw) {
  final input = raw.trim();
  if (input.isEmpty) {
    return '';
  }
  if (RegExp(r'[\x00-\x1F\x7F]').hasMatch(input)) {
    throw const BackupTargetException(
      BackupTargetErrorKind.validation,
      message: 'Путь папки содержит недопустимые управляющие символы',
    );
  }
  final slashed = input.replaceAll('\\', '/');
  if (slashed.startsWith('/') || RegExp(r'^[A-Za-z]:').hasMatch(slashed)) {
    throw const BackupTargetException(
      BackupTargetErrorKind.validation,
      message:
          'Путь папки должен быть относительным (без ведущего слеша и диска)',
    );
  }
  final rawSegments = slashed.split('/');
  final segments = <String>[];
  for (final rawSegment in rawSegments) {
    final segment = rawSegment.trim();
    if (segment.isEmpty || segment == '.') {
      continue;
    }
    if (segment == '..') {
      throw const BackupTargetException(
        BackupTargetErrorKind.validation,
        message: 'Путь папки не должен содержать «..»',
      );
    }
    segments.add(PathSanitizer.sanitizeFileName(segment));
  }
  if (segments.isEmpty) {
    return '';
  }
  final joined = segments.join('/');
  if (joined.length > 160) {
    throw const BackupTargetException(
      BackupTargetErrorKind.validation,
      message: 'Слишком длинный путь папки (максимум 160 символов)',
    );
  }
  return PathSanitizer.sanitizeRelativePath(
    joined,
    maxLength: 160,
  ).sanitizedPath;
}

final RegExp _controlChars = RegExp(r'[\x00-\x1F\x7F]');
final RegExp _whitespace = RegExp(r'\s');
final RegExp _s3RegionRegExp = RegExp(r'^[a-z0-9][a-z0-9-]{1,30}[a-z0-9]$');
final RegExp _s3BucketRegExp = RegExp(r'^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$');
final RegExp _sftpFingerprintRegExp = RegExp(r'^SHA256:[A-Za-z0-9+/]{43}$');

/// Нормализует отпечаток ключа SFTP-сервера OpenSSH: префикс `SHA256:`
/// в верхнем регистре, без паддинга `=` в конце base64.
String normalizeBackupHostKeyFingerprint(String raw) {
  var value = raw.trim();
  if (value.length >= 7 && value.substring(0, 7).toLowerCase() == 'sha256:') {
    var body = value.substring(7).trim();
    while (body.endsWith('=')) {
      body = body.substring(0, body.length - 1).trimRight();
    }
    value = 'SHA256:$body';
  }
  return value;
}

/// Проверяет формат OpenSSH SHA-256 отпечатка ключа сервера (32 байта base64).
bool isValidBackupHostKeyFingerprint(String raw) {
  final value = normalizeBackupHostKeyFingerprint(raw);
  if (!_sftpFingerprintRegExp.hasMatch(value)) {
    return false;
  }
  try {
    return base64.decode('${value.substring(7)}=').length == 32;
  } catch (_) {
    return false;
  }
}

SftpJumpHost _normalizeSftpJumpHost(SftpJumpHost jump, int index) {
  final passwordRef = jump.passwordRefAt(index);
  final privateKeyRef = jump.privateKeyRefAt(index);
  final passphraseRef = jump.passphraseRefAt(index);
  return jump.copyWith(
    host: jump.host.trim(),
    username: jump.username.trim(),
    hostKeyFingerprint: normalizeBackupHostKeyFingerprint(
      jump.hostKeyFingerprint,
    ),
    passwordSecretRef: passwordRef,
    privateKeySecretRef: privateKeyRef,
    passphraseSecretRef: passphraseRef,
  );
}

/// Нормализует список jump-серверов (trim, отпечатки, ссылки на секреты).
List<SftpJumpHost> normalizeSftpJumpHosts(List<SftpJumpHost> jumpHosts) {
  return <SftpJumpHost>[
    for (var i = 0; i < jumpHosts.length; i++)
      _normalizeSftpJumpHost(jumpHosts[i], i),
  ];
}

/// Нормализует конфигурацию (trim, путь папки, регион в нижнем регистре,
/// префикс/паддинг отпечатка ключа SFTP-сервера и jump-хостов).
BackupTargetConfig normalizeBackupTargetConfig(BackupTargetConfig config) {
  final isSftp = config.kind == BackupTargetKind.sftp;
  final jumpHosts = isSftp
      ? normalizeSftpJumpHosts(config.jumpHosts)
      : const <SftpJumpHost>[];
  return config.copyWith(
    name: config.name.trim(),
    endpoint: config.endpoint.trim(),
    remotePath: normalizeBackupRemotePath(config.remotePath),
    username: config.username.trim(),
    region: config.region.trim().toLowerCase(),
    bucket: config.bucket.trim(),
    hostKeyFingerprint: isSftp
        ? normalizeBackupHostKeyFingerprint(config.hostKeyFingerprint)
        : '',
    jumpHosts: jumpHosts,
  );
}

final RegExp _sftpJumpSecretRefRegExp = RegExp(
  r'^[A-Za-z0-9][A-Za-z0-9.-]{0,63}$',
);

/// Проверяет конфигурацию jump-серверов ProxyJump (без сети).
List<String> validateSftpJumpHosts(List<SftpJumpHost> jumpHosts) {
  final errors = <String>[];
  _validateSftpJumpHostsList(jumpHosts, errors);
  return errors;
}

void _validateSftpJumpHosts(BackupTargetConfig config, List<String> errors) {
  _validateSftpJumpHostsList(config.jumpHosts, errors);
}

void _validateSftpJumpHostsList(List<SftpJumpHost> jumps, List<String> errors) {
  if (jumps.length > maxSftpJumpHosts) {
    errors.add('Слишком много jump-серверов (максимум $maxSftpJumpHosts)');
  }
  final usedRefs = <String>{...BackupTargetSecretFields.all};
  for (var i = 0; i < jumps.length; i++) {
    final jump = jumps[i];
    final label = 'jump-сервера #${i + 1}';
    final host = jump.host.trim();
    if (host.isEmpty) {
      errors.add('Укажите адрес $label');
    } else if (host.length > 253 ||
        _whitespace.hasMatch(host) ||
        _controlChars.hasMatch(host) ||
        host.contains('://') ||
        host.contains('/') ||
        host.contains('@') ||
        host.contains('?') ||
        host.contains('#')) {
      errors.add(
        'Некорректный адрес $label (укажите host или IP без схемы и пути)',
      );
    }
    if (jump.port < 1 || jump.port > 65535) {
      errors.add('Некорректный порт $label (1–65535)');
    }
    final user = jump.username.trim();
    if (user.isEmpty) {
      errors.add('Укажите логин $label');
    } else if (_whitespace.hasMatch(user) || _controlChars.hasMatch(user)) {
      errors.add(
        'Логин $label не должен содержать пробелы и управляющие символы',
      );
    } else if (user.length > 128) {
      errors.add('Логин $label слишком длинный (максимум 128 символов)');
    }
    if (jump.authType == BackupTargetAuthType.bearer) {
      errors.add(
        'Для $label выберите авторизацию по паролю или приватному ключу',
      );
    }
    final fingerprint = normalizeBackupHostKeyFingerprint(
      jump.hostKeyFingerprint,
    );
    if (fingerprint.isEmpty) {
      errors.add(
        'Укажите отпечаток ключа $label (SHA256:... из known_hosts или ssh-keygen -lf)',
      );
    } else if (!isValidBackupHostKeyFingerprint(fingerprint)) {
      errors.add(
        'Некорректный отпечаток ключа $label (ожидается SHA256:... в формате OpenSSH)',
      );
    }
    final refs = <String>[
      jump.passwordRefAt(i),
      jump.privateKeyRefAt(i),
      jump.passphraseRefAt(i),
    ];
    for (final ref in refs) {
      if (!_sftpJumpSecretRefRegExp.hasMatch(ref)) {
        errors.add('Некорректная ссылка на секрет $label: $ref');
      } else if (!usedRefs.add(ref)) {
        errors.add(
          'Ссылки на секреты jump-серверов не должны повторяться: $ref',
        );
      }
    }
  }
}

/// Проверяет конфигурацию цели; возвращает список понятных ошибок.
List<String> validateBackupTargetConfig(BackupTargetConfig config) {
  final errors = <String>[];
  if (!backupTargetIdRegExp.hasMatch(config.id)) {
    errors.add('Некорректный идентификатор внешнего хранилища');
  }
  final name = config.name.trim();
  if (name.isEmpty) {
    errors.add('Укажите название внешнего хранилища');
  } else if (name.length > 80) {
    errors.add('Название внешнего хранилища не должно превышать 80 символов');
  } else if (_controlChars.hasMatch(name)) {
    errors.add('Название содержит недопустимые символы');
  }

  final endpointRaw = config.endpoint.trim();
  if (endpointRaw.isEmpty) {
    errors.add(
      config.kind == BackupTargetKind.sftp
          ? 'Укажите адрес SFTP-сервера'
          : 'Укажите URL сервера',
    );
  } else if (_whitespace.hasMatch(endpointRaw) ||
      _controlChars.hasMatch(endpointRaw)) {
    errors.add('Адрес не должен содержать пробелы и управляющие символы');
  } else if (config.kind == BackupTargetKind.sftp) {
    final uri = Uri.tryParse(endpointRaw);
    if (uri == null || !uri.isAbsolute || uri.host.isEmpty) {
      errors.add('Некорректный адрес SFTP-сервера');
    } else if (uri.scheme.toLowerCase() != 'sftp') {
      errors.add('Адрес SFTP должен начинаться с sftp://');
    } else if (uri.userInfo.isNotEmpty) {
      errors.add(
        'Адрес SFTP не должен содержать логин или пароль — укажите их в отдельных полях',
      );
    } else if (uri.hasQuery || uri.hasFragment) {
      errors.add('Адрес SFTP не должен содержать параметры запроса или якорь');
    } else if (uri.path.isNotEmpty && uri.path != '/') {
      errors.add(
        'Адрес SFTP указывается без пути — папку задайте в поле «Папка на сервере»',
      );
    } else if (uri.hasPort && (uri.port < 1 || uri.port > 65535)) {
      errors.add('Некорректный порт SFTP-сервера (1–65535)');
    }
  } else {
    final uri = Uri.tryParse(endpointRaw);
    if (uri == null || !uri.isAbsolute || uri.host.isEmpty) {
      errors.add('Некорректный URL сервера');
    } else if (uri.userInfo.isNotEmpty) {
      errors.add('URL не должен содержать логин или пароль');
    } else if (uri.scheme != 'https' && uri.scheme != 'http') {
      errors.add(
        'Поддерживаются только адреса https:// (или http:// с явным разрешением)',
      );
    } else if (uri.hasQuery || uri.hasFragment) {
      errors.add('URL сервера не должен содержать параметры запроса или якорь');
    } else if (uri.scheme == 'http' && !config.allowInsecureHttp) {
      errors.add(
        'Используйте HTTPS. HTTP допустим только при явном разрешении небезопасного подключения',
      );
    }
  }

  try {
    normalizeBackupRemotePath(config.remotePath);
  } on BackupTargetException catch (error) {
    errors.add(error.message);
  }

  switch (config.kind) {
    case BackupTargetKind.webdav:
      if (config.authType == BackupTargetAuthType.basic) {
        final user = config.username.trim();
        if (user.isEmpty) {
          errors.add('Укажите логин WebDAV для Basic-авторизации');
        } else if (user.contains(':') || _controlChars.hasMatch(user)) {
          errors.add(
            'Логин WebDAV не должен содержать «:» и управляющие символы',
          );
        }
      }
    case BackupTargetKind.s3:
      final region = config.region.trim().toLowerCase();
      if (region.isEmpty) {
        errors.add('Укажите регион S3 (например, us-east-1)');
      } else if (!_s3RegionRegExp.hasMatch(region)) {
        errors.add('Некорректный регион S3');
      }
      final bucket = config.bucket.trim();
      if (bucket.isEmpty) {
        errors.add('Укажите bucket S3');
      } else if (!_s3BucketRegExp.hasMatch(bucket) ||
          bucket.contains('..') ||
          RegExp(r'^\d+\.\d+\.\d+\.\d+$').hasMatch(bucket)) {
        errors.add(
          'Некорректное имя bucket S3 (строчные буквы, цифры, точка и дефис)',
        );
      }
    case BackupTargetKind.sftp:
      if (config.authType == BackupTargetAuthType.bearer) {
        errors.add(
          'Для SFTP выберите авторизацию по паролю или приватному ключу',
        );
      }
      final user = config.username.trim();
      if (user.isEmpty) {
        errors.add('Укажите логин SFTP');
      } else if (_whitespace.hasMatch(user) || _controlChars.hasMatch(user)) {
        errors.add(
          'Логин SFTP не должен содержать пробелы и управляющие символы',
        );
      } else if (user.length > 128) {
        errors.add('Логин SFTP слишком длинный (максимум 128 символов)');
      }
      final fingerprint = normalizeBackupHostKeyFingerprint(
        config.hostKeyFingerprint,
      );
      if (fingerprint.isEmpty) {
        errors.add(
          'Укажите отпечаток ключа SFTP-сервера (SHA256:... из known_hosts или ssh-keygen -lf)',
        );
      } else if (!isValidBackupHostKeyFingerprint(fingerprint)) {
        errors.add(
          'Некорректный отпечаток ключа SFTP-сервера (ожидается SHA256:... в формате OpenSSH)',
        );
      }
      _validateSftpJumpHosts(config, errors);
  }
  if (config.kind != BackupTargetKind.sftp && config.jumpHosts.isNotEmpty) {
    errors.add('Jump-серверы (ProxyJump) поддерживаются только для SFTP');
  }
  return errors;
}

/// Статус внешней цели (кэшируется в KV, без сетевых запросов).
class BackupTargetStatus {
  const BackupTargetStatus({
    required this.targetId,
    this.enabled = true,
    this.lastAttemptAt,
    this.lastSuccessAt,
    this.lastError,
    this.latestFileName,
    this.latestAt,
    this.remoteCount = 0,
    this.pendingUploads = 0,
    this.probeOk = false,
    this.lastProbeAt,
  });

  final String targetId;

  /// Включена ли цель (берётся из конфигурации при чтении статуса).
  final bool enabled;
  final DateTime? lastAttemptAt;
  final DateTime? lastSuccessAt;

  /// Последняя ошибка (санитизированная, без секретов).
  final String? lastError;
  final String? latestFileName;
  final DateTime? latestAt;
  final int remoteCount;
  final int pendingUploads;
  final bool probeOk;
  final DateTime? lastProbeAt;

  /// Цель здорова для UI: включена, последняя проверка/загрузка успешна и
  /// нет актуальной ошибки.
  bool get healthy => enabled && probeOk && lastError == null;

  static const Object _unset = Object();

  BackupTargetStatus copyWith({
    String? targetId,
    bool? enabled,
    Object? lastAttemptAt = _unset,
    Object? lastSuccessAt = _unset,
    Object? lastError = _unset,
    Object? latestFileName = _unset,
    Object? latestAt = _unset,
    int? remoteCount,
    int? pendingUploads,
    bool? probeOk,
    Object? lastProbeAt = _unset,
  }) {
    return BackupTargetStatus(
      targetId: targetId ?? this.targetId,
      enabled: enabled ?? this.enabled,
      lastAttemptAt: identical(lastAttemptAt, _unset)
          ? this.lastAttemptAt
          : lastAttemptAt as DateTime?,
      lastSuccessAt: identical(lastSuccessAt, _unset)
          ? this.lastSuccessAt
          : lastSuccessAt as DateTime?,
      lastError: identical(lastError, _unset)
          ? this.lastError
          : lastError as String?,
      latestFileName: identical(latestFileName, _unset)
          ? this.latestFileName
          : latestFileName as String?,
      latestAt: identical(latestAt, _unset)
          ? this.latestAt
          : latestAt as DateTime?,
      remoteCount: remoteCount ?? this.remoteCount,
      pendingUploads: pendingUploads ?? this.pendingUploads,
      probeOk: probeOk ?? this.probeOk,
      lastProbeAt: identical(lastProbeAt, _unset)
          ? this.lastProbeAt
          : lastProbeAt as DateTime?,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'targetId': targetId,
    'lastAttemptAt': lastAttemptAt?.toUtc().toIso8601String(),
    'lastSuccessAt': lastSuccessAt?.toUtc().toIso8601String(),
    'lastError': lastError,
    'latestFileName': latestFileName,
    'latestAt': latestAt?.toUtc().toIso8601String(),
    'remoteCount': remoteCount,
    'pendingUploads': pendingUploads,
    'probeOk': probeOk,
    'lastProbeAt': lastProbeAt?.toUtc().toIso8601String(),
  };

  factory BackupTargetStatus.fromJson(Map<String, dynamic> json) {
    return BackupTargetStatus(
      targetId: _asString(json['targetId']),
      lastAttemptAt: _parseDate(json['lastAttemptAt']),
      lastSuccessAt: _parseDate(json['lastSuccessAt']),
      lastError: _nullableString(json['lastError']),
      latestFileName: _nullableString(json['latestFileName']),
      latestAt: _parseDate(json['latestAt']),
      remoteCount: _asInt(json['remoteCount']).clamp(0, 1000000),
      pendingUploads: _asInt(json['pendingUploads']).clamp(0, 1000000),
      probeOk: _asBool(json['probeOk'], fallback: false),
      lastProbeAt: _parseDate(json['lastProbeAt']),
    );
  }

  static BackupTargetStatus? tryParse(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    try {
      final status = BackupTargetStatus.fromJson(
        Map<String, dynamic>.from(raw),
      );
      return status.targetId.isEmpty ? null : status;
    } catch (_) {
      return null;
    }
  }
}

/// Запись очереди повторной отправки резервной копии во внешнюю цель.
class BackupOutboxEntry {
  const BackupOutboxEntry({
    required this.targetId,
    required this.fileName,
    required this.attempts,
    required this.createdAt,
    required this.nextAttemptAt,
    this.lastError,
  });

  final String targetId;
  final String fileName;
  final int attempts;
  final DateTime createdAt;

  /// Время следующей попытки; `null` — лимит попыток исчерпан, требуется
  /// ручной повтор.
  final DateTime? nextAttemptAt;
  final String? lastError;

  String get key => '$targetId/$fileName';

  bool get exhausted => nextAttemptAt == null;

  bool isDue(DateTime nowUtc) {
    final next = nextAttemptAt;
    return next != null && !next.isAfter(nowUtc);
  }

  static const Object _unset = Object();

  BackupOutboxEntry copyWith({
    String? targetId,
    String? fileName,
    int? attempts,
    Object? createdAt = _unset,
    Object? nextAttemptAt = _unset,
    Object? lastError = _unset,
  }) {
    return BackupOutboxEntry(
      targetId: targetId ?? this.targetId,
      fileName: fileName ?? this.fileName,
      attempts: attempts ?? this.attempts,
      createdAt: identical(createdAt, _unset)
          ? this.createdAt
          : createdAt as DateTime,
      nextAttemptAt: identical(nextAttemptAt, _unset)
          ? this.nextAttemptAt
          : nextAttemptAt as DateTime?,
      lastError: identical(lastError, _unset)
          ? this.lastError
          : lastError as String?,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'targetId': targetId,
    'fileName': fileName,
    'attempts': attempts,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'nextAttemptAt': nextAttemptAt?.toUtc().toIso8601String(),
    'lastError': lastError,
  };

  factory BackupOutboxEntry.fromJson(Map<String, dynamic> json) {
    final created = _parseDate(json['createdAt']) ?? DateTime.now().toUtc();
    return BackupOutboxEntry(
      targetId: _asString(json['targetId']),
      fileName: _asString(json['fileName']),
      attempts: _asInt(json['attempts']).clamp(0, 1000000),
      createdAt: created,
      nextAttemptAt: _parseDate(json['nextAttemptAt']),
      lastError: _nullableString(json['lastError']),
    );
  }

  static BackupOutboxEntry? tryParse(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    try {
      final entry = BackupOutboxEntry.fromJson(Map<String, dynamic>.from(raw));
      if (entry.targetId.isEmpty || !isBackupFileName(entry.fileName)) {
        return null;
      }
      return entry;
    } catch (_) {
      return null;
    }
  }
}

/// Результат загрузки резервной копии во внешнюю цель.
class BackupExternalUploadResult {
  const BackupExternalUploadResult({
    required this.targetId,
    required this.ok,
    this.fileName,
    this.error,
    this.queued = false,
    this.exhausted = false,
  });

  final String targetId;
  final bool ok;
  final String? fileName;
  final String? error;
  final bool queued;
  final bool exhausted;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'targetId': targetId,
    'ok': ok,
    'fileName': fileName,
    'error': error,
    'queued': queued,
    'exhausted': exhausted,
  };
}

/// Интерфейс, через который [BackupService] взаимодействует с внешними
/// целями без циклического импорта.
abstract class BackupTargetUploader {
  Future<List<BackupExternalUploadResult>> uploadBackup({
    required String fileName,
    required Uint8List bytes,
    List<String>? onlyTargetIds,
  });

  /// Имена файлов, которые ещё находятся в очереди отправки (их нельзя
  /// удалять из локального хранилища при ротации).
  Future<Set<String>> pendingFileNames();

  /// Статусы внешних целей из KV-кэша (без сетевых запросов).
  Future<List<BackupTargetStatus>> targetStatuses();

  /// Повторная отправка очереди.
  Future<List<BackupExternalUploadResult>> flushOutbox({int maxEntries = 3});
}

DateTime? _parseDate(Object? raw) {
  if (raw is num) {
    return DateTime.fromMillisecondsSinceEpoch(raw.toInt(), isUtc: true);
  }
  final text = _asString(raw).trim();
  if (text.isEmpty) {
    return null;
  }
  final parsed = DateTime.tryParse(text);
  return parsed?.toUtc();
}

String? _nullableString(Object? value) {
  if (value is! String) {
    return null;
  }
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

int _asInt(Object? value) {
  if (value is num) {
    return value.toInt();
  }
  if (value is String) {
    return int.tryParse(value.trim()) ?? 0;
  }
  return 0;
}

/// Декодирует JSON-список целей из KV толерантно к мусору.
List<BackupTargetConfig> decodeBackupTargets(String? raw) {
  if (raw == null || raw.trim().isEmpty) {
    return const <BackupTargetConfig>[];
  }
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! List) {
      return const <BackupTargetConfig>[];
    }
    final result = <BackupTargetConfig>[];
    final seenIds = <String>{};
    for (final item in decoded) {
      final config = BackupTargetConfig.tryParse(item);
      if (config != null && seenIds.add(config.id)) {
        result.add(config);
      }
    }
    return result;
  } catch (_) {
    return const <BackupTargetConfig>[];
  }
}

/// Кодирует список целей в JSON (без секретов).
String encodeBackupTargets(List<BackupTargetConfig> targets) =>
    jsonEncode(targets.map((target) => target.toJson()).toList());

/// Декодирует карту статусов из KV толерантно к мусору.
Map<String, BackupTargetStatus> decodeBackupTargetStatuses(String? raw) {
  if (raw == null || raw.trim().isEmpty) {
    return <String, BackupTargetStatus>{};
  }
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) {
      return <String, BackupTargetStatus>{};
    }
    final result = <String, BackupTargetStatus>{};
    decoded.forEach((key, value) {
      final status = BackupTargetStatus.tryParse(value);
      if (status != null) {
        result[status.targetId] = status;
      }
    });
    return result;
  } catch (_) {
    return <String, BackupTargetStatus>{};
  }
}

String encodeBackupTargetStatuses(Map<String, BackupTargetStatus> statuses) =>
    jsonEncode(<String, dynamic>{
      for (final entry in statuses.entries) entry.key: entry.value.toJson(),
    });

/// Декодирует очередь отправки из KV толерантно к мусору.
List<BackupOutboxEntry> decodeBackupOutbox(String? raw) {
  if (raw == null || raw.trim().isEmpty) {
    return <BackupOutboxEntry>[];
  }
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! List) {
      return <BackupOutboxEntry>[];
    }
    final result = <BackupOutboxEntry>[];
    final seen = <String>{};
    for (final item in decoded) {
      final entry = BackupOutboxEntry.tryParse(item);
      if (entry != null && seen.add(entry.key)) {
        result.add(entry);
      }
    }
    return result;
  } catch (_) {
    return <BackupOutboxEntry>[];
  }
}

String encodeBackupOutbox(List<BackupOutboxEntry> entries) =>
    jsonEncode(entries.map((entry) => entry.toJson()).toList());
