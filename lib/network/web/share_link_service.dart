/// Временные одноразовые ссылки для безопасного скачивания файлов из индекса.
///
/// Ссылка хранится в KeyValueStore (`KvKeys.shareLinks`) как JSON-список и
/// открывает доступ к файлу по адресу `/s/<token>` без постоянного токена
/// веб-доступа. Токен генерируется криптографически стойким генератором
/// (16 байт → 32 hex-символа), сравнение выполняется за постоянное время.
///
/// Share Links 2.0 добавляет защиту паролем: в JSON сохраняется только
/// `PinHashRecord` (Argon2id/PBKDF2, соль и хеш; открытый пароль нигде не
/// хранится и не логируется), журнал доступа (кольцо до 20 записей) и
/// причину отзыва/истечения. Старые JSON без новых полей читаются безопасно.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../../core/crypto/crypto_service.dart';
import '../../core/database/app_database.dart';
import '../../core/models/enums.dart';
import '../../core/utils/path_sanitizer.dart';

/// Ошибка работы с временными ссылками (валидация, лимиты, отсутствие файла).
class ShareLinkException implements Exception {
  const ShareLinkException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Допустимые причины отзыва/деактивации ссылки.
class ShareLinkRevokeReason {
  ShareLinkRevokeReason._();

  static const String manual = 'manual';
  static const String limit = 'limit';
  static const String expired = 'expired';
  static const String locked = 'locked';
  static const String replaced = 'replaced';

  static const Set<String> values = <String>{
    manual,
    limit,
    expired,
    locked,
    replaced,
  };

  static bool isValid(String value) => values.contains(value);
}

/// Допустимые события журнала доступа к ссылке.
class ShareLinkAccessEvent {
  ShareLinkAccessEvent._();

  static const String unlocked = 'unlocked';
  static const String download = 'download';
  static const String denied = 'denied';
  static const String locked = 'locked';
  static const String revoked = 'revoked';
  static const String expired = 'expired';

  static const Set<String> values = <String>{
    unlocked,
    download,
    denied,
    locked,
    revoked,
    expired,
  };

  static bool isValid(String value) => values.contains(value);
}

/// Запись журнала доступа временной ссылки (без секретов и паролей).
class ShareLinkAccessLogEntry {
  const ShareLinkAccessLogEntry({
    required this.at,
    required this.event,
    this.ip,
  });

  final DateTime at;
  final String event;
  final String? ip;

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'at': at.toUtc().toIso8601String(),
      'event': event,
      if (ip != null && ip!.isNotEmpty) 'ip': ip,
    };
  }

  /// Безопасно разбирает запись журнала; некорректные типы игнорируются.
  static ShareLinkAccessLogEntry? tryParse(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final Map<dynamic, dynamic> map = raw;
    final at = _parseUtcDate(map['at']);
    final eventRaw = map['event'];
    if (at == null || eventRaw is! String) {
      return null;
    }
    final event = eventRaw.trim();
    if (event.isEmpty || !ShareLinkAccessEvent.isValid(event)) {
      return null;
    }
    final ipRaw = map['ip'];
    final ip = ipRaw is String && ipRaw.trim().isNotEmpty ? ipRaw.trim() : null;
    return ShareLinkAccessLogEntry(at: at, event: event, ip: ip);
  }
}

const Object _shareLinkUnset = Object();

DateTime? _parseUtcDate(Object? raw) {
  if (raw is String && raw.trim().isNotEmpty) {
    try {
      return DateTime.parse(raw.trim()).toUtc();
    } catch (_) {
      return null;
    }
  }
  if (raw is int) {
    try {
      return DateTime.fromMillisecondsSinceEpoch(raw, isUtc: true);
    } catch (_) {
      return null;
    }
  }
  return null;
}

int? _parseIntValue(Object? raw) {
  if (raw is int) {
    return raw;
  }
  if (raw is num && raw == raw.roundToDouble()) {
    return raw.toInt();
  }
  if (raw is String) {
    return int.tryParse(raw.trim());
  }
  return null;
}

bool _parseBoolValue(Object? raw, {bool fallback = false}) {
  if (raw is bool) {
    return raw;
  }
  if (raw is num) {
    return raw != 0;
  }
  if (raw is String) {
    final normalized = raw.trim().toLowerCase();
    if (normalized == 'true' || normalized == '1') {
      return true;
    }
    if (normalized == 'false' || normalized == '0') {
      return false;
    }
  }
  return fallback;
}

String _parseStringValue(Object? raw, {String fallback = ''}) {
  return raw is String ? raw : fallback;
}

/// Временная ссылка на файл из индекса синхронизации.
class ShareLink {
  const ShareLink({
    required this.id,
    required this.token,
    required this.relativePath,
    required this.category,
    required this.fileName,
    required this.sizeBytes,
    required this.createdAt,
    required this.expiresAt,
    this.maxDownloads = 0,
    this.downloadCount = 0,
    this.revoked = false,
    this.lastDownloadedAt,
    this.password,
    this.passwordSetAt,
    this.sessionTtlMinutes = ShareLinkService.defaultSessionTtlMinutes,
    this.revokedAt,
    this.revokedReason,
    this.lastAccessAt,
    this.lastAccessIp,
    this.unlockCount = 0,
    this.failedUnlockCount = 0,
    this.accessLog = const <ShareLinkAccessLogEntry>[],
    this.passwordBroken = false,
  });

  final String id;
  final String token;
  final String relativePath;
  final String category;
  final String fileName;
  final int sizeBytes;
  final DateTime createdAt;
  final DateTime expiresAt;

  /// Максимальное число скачиваний; 0 — без ограничения.
  final int maxDownloads;
  final int downloadCount;
  final bool revoked;
  final DateTime? lastDownloadedAt;

  /// Хеш пароля в формате [PinHashRecord] (Argon2id/PBKDF2 + уникальная соль).
  /// Открытый пароль не хранится; поле `password` в JSON — только этот объект.
  final PinHashRecord? password;
  final DateTime? passwordSetAt;

  /// Время жизни серверной сессии после ввода пароля в минутах;
  /// 0 — до конца действия ссылки.
  final int sessionTtlMinutes;

  final DateTime? revokedAt;

  /// Причина деактивации: manual|limit|expired|locked|replaced.
  final String? revokedReason;

  final DateTime? lastAccessAt;
  final String? lastAccessIp;
  final int unlockCount;
  final int failedUnlockCount;

  /// Журнал последних событий (не более 20 записей).
  final List<ShareLinkAccessLogEntry> accessLog;

  /// В JSON был непустой, но повреждённый `password` (не Map, нет
  /// salt/hash/algorithm или ошибка разбора). Такая ссылка блокируется
  /// fail-closed: [isActive] возвращает false, доступ без пароля невозможен.
  final bool passwordBroken;

  /// Защищена ли ссылка паролем (включая повреждённую запись пароля —
  /// она не должна считаться ссылкой без пароля).
  bool get hasPassword => password != null || passwordBroken;

  /// Путь ссылки на встроенном HTTP-сервере веб-доступа.
  String get urlPath => '/s/$token';

  /// Без ограничения по числу скачиваний.
  bool get isUnlimited => maxDownloads <= 0;

  /// Осталось скачиваний или null, если лимит не задан.
  int? get remainingDownloads {
    if (isUnlimited) {
      return null;
    }
    final left = maxDownloads - downloadCount;
    return left < 0 ? 0 : left;
  }

  bool isExpired(DateTime now) => !now.toUtc().isBefore(expiresAt.toUtc());

  bool isActive(DateTime now) {
    if (revoked || passwordBroken || isExpired(now)) {
      return false;
    }
    if (!isUnlimited && downloadCount >= maxDownloads) {
      return false;
    }
    return true;
  }

  /// Возвращает копию с изменёнными полями.
  ///
  /// Nullable-поля ([lastDownloadedAt], [password], [passwordSetAt],
  /// [revokedAt], [revokedReason], [lastAccessAt], [lastAccessIp]) можно как
  /// установить, так и сбросить в `null` (используется внутренний sentinel).
  ShareLink copyWith({
    int? downloadCount,
    bool? revoked,
    Object? lastDownloadedAt = _shareLinkUnset,
    Object? password = _shareLinkUnset,
    Object? passwordSetAt = _shareLinkUnset,
    int? sessionTtlMinutes,
    Object? revokedAt = _shareLinkUnset,
    Object? revokedReason = _shareLinkUnset,
    Object? lastAccessAt = _shareLinkUnset,
    Object? lastAccessIp = _shareLinkUnset,
    int? unlockCount,
    int? failedUnlockCount,
    List<ShareLinkAccessLogEntry>? accessLog,
    bool? passwordBroken,
  }) {
    return ShareLink(
      id: id,
      token: token,
      relativePath: relativePath,
      category: category,
      fileName: fileName,
      sizeBytes: sizeBytes,
      createdAt: createdAt,
      expiresAt: expiresAt,
      maxDownloads: maxDownloads,
      downloadCount: downloadCount ?? this.downloadCount,
      revoked: revoked ?? this.revoked,
      lastDownloadedAt: identical(lastDownloadedAt, _shareLinkUnset)
          ? this.lastDownloadedAt
          : lastDownloadedAt as DateTime?,
      password: identical(password, _shareLinkUnset)
          ? this.password
          : password as PinHashRecord?,
      passwordSetAt: identical(passwordSetAt, _shareLinkUnset)
          ? this.passwordSetAt
          : passwordSetAt as DateTime?,
      sessionTtlMinutes: sessionTtlMinutes ?? this.sessionTtlMinutes,
      revokedAt: identical(revokedAt, _shareLinkUnset)
          ? this.revokedAt
          : revokedAt as DateTime?,
      revokedReason: identical(revokedReason, _shareLinkUnset)
          ? this.revokedReason
          : revokedReason as String?,
      lastAccessAt: identical(lastAccessAt, _shareLinkUnset)
          ? this.lastAccessAt
          : lastAccessAt as DateTime?,
      lastAccessIp: identical(lastAccessIp, _shareLinkUnset)
          ? this.lastAccessIp
          : lastAccessIp as String?,
      unlockCount: unlockCount ?? this.unlockCount,
      failedUnlockCount: failedUnlockCount ?? this.failedUnlockCount,
      accessLog: accessLog ?? this.accessLog,
      passwordBroken: passwordBroken ?? this.passwordBroken,
    );
  }

  /// Добавляет запись в журнал, сохраняя не более 20 последних записей.
  ShareLink withLogEntry(String event, DateTime at, {String? ip}) {
    final entry = ShareLinkAccessLogEntry(
      at: at.toUtc(),
      event: event,
      ip: ip == null || ip.trim().isEmpty ? null : ip.trim(),
    );
    final next = <ShareLinkAccessLogEntry>[...accessLog, entry];
    if (next.length > ShareLinkService.maxAccessLogEntries) {
      next.removeRange(0, next.length - ShareLinkService.maxAccessLogEntries);
    }
    return copyWith(
      accessLog: List<ShareLinkAccessLogEntry>.unmodifiable(next),
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'token': token,
      'relativePath': relativePath,
      'category': category,
      'fileName': fileName,
      'sizeBytes': sizeBytes,
      'createdAt': createdAt.toUtc().toIso8601String(),
      'expiresAt': expiresAt.toUtc().toIso8601String(),
      'maxDownloads': maxDownloads,
      'downloadCount': downloadCount,
      'revoked': revoked,
      'lastDownloadedAt': lastDownloadedAt?.toUtc().toIso8601String(),
      // Повреждённый пароль сохраняем как невалидный маркер + флаг, чтобы
      // fail-closed состояние не потерялось при следующей записи KV.
      'password': passwordBroken
          ? const <String, dynamic>{'invalid': true}
          : password?.toJson(),
      if (passwordBroken) 'passwordBroken': true,
      'passwordSetAt': passwordSetAt?.toUtc().toIso8601String(),
      'sessionTtlMinutes': sessionTtlMinutes,
      'revokedAt': revokedAt?.toUtc().toIso8601String(),
      'revokedReason': revokedReason,
      'lastAccessAt': lastAccessAt?.toUtc().toIso8601String(),
      'lastAccessIp': lastAccessIp,
      'unlockCount': unlockCount,
      'failedUnlockCount': failedUnlockCount,
      'accessLog': accessLog.map((entry) => entry.toJson()).toList(),
    };
  }

  factory ShareLink.fromJson(Map<String, dynamic> json) {
    final createdAt =
        _parseUtcDate(json['createdAt']) ??
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    final expiresAt = _parseUtcDate(json['expiresAt']) ?? createdAt;

    PinHashRecord? password;
    // Fail-closed: если поле password присутствует и не null, но не является
    // корректной записью (не Map / нет salt, hash, algorithm / ошибка
    // разбора), ссылка помечается passwordBroken и не может открыться без
    // пароля. Отсутствие поля или null — обычная ссылка без пароля.
    var passwordBroken = _parseBoolValue(json['passwordBroken']);
    final rawPassword = json['password'];
    if (rawPassword != null) {
      if (rawPassword is Map) {
        try {
          final map = rawPassword is Map<String, dynamic>
              ? rawPassword
              : Map<String, dynamic>.from(rawPassword);
          final algorithmRaw = map['algorithm'];
          final saltRaw = map['salt'];
          final hashRaw = map['hash'];
          if (algorithmRaw is String &&
              algorithmRaw.trim().isNotEmpty &&
              saltRaw is String &&
              saltRaw.trim().isNotEmpty &&
              hashRaw is String &&
              hashRaw.trim().isNotEmpty) {
            final record = PinHashRecord.fromJson(map);
            final saltBytes = base64Decode(record.saltBase64);
            final hashBytes = base64Decode(record.hashBase64);
            if (record.algorithm.trim().isNotEmpty &&
                saltBytes.isNotEmpty &&
                hashBytes.isNotEmpty) {
              password = record;
            } else {
              passwordBroken = true;
            }
          } else {
            passwordBroken = true;
          }
        } catch (_) {
          passwordBroken = true;
        }
      } else {
        passwordBroken = true;
      }
    }

    final log = <ShareLinkAccessLogEntry>[];
    final rawLog = json['accessLog'];
    if (rawLog is List) {
      for (final item in rawLog) {
        final entry = ShareLinkAccessLogEntry.tryParse(item);
        if (entry != null) {
          log.add(entry);
        }
      }
      if (log.length > ShareLinkService.maxAccessLogEntries) {
        log.removeRange(0, log.length - ShareLinkService.maxAccessLogEntries);
      }
    }

    var sessionTtl =
        _parseIntValue(json['sessionTtlMinutes']) ??
        ShareLinkService.defaultSessionTtlMinutes;
    if (sessionTtl < 0) {
      sessionTtl = ShareLinkService.defaultSessionTtlMinutes;
    }
    if (sessionTtl > ShareLinkService.maxSessionTtlMinutes) {
      sessionTtl = ShareLinkService.maxSessionTtlMinutes;
    }

    final revokedReasonRaw = json['revokedReason'];
    final revokedReason =
        revokedReasonRaw is String &&
            ShareLinkRevokeReason.isValid(revokedReasonRaw)
        ? revokedReasonRaw
        : null;
    final lastAccessIpRaw = json['lastAccessIp'];
    final lastAccessIp =
        lastAccessIpRaw is String && lastAccessIpRaw.trim().isNotEmpty
        ? lastAccessIpRaw.trim()
        : null;
    final lastDownloadedAt = _parseUtcDate(json['lastDownloadedAt']);
    // Без валидной записи пароля (в т.ч. повреждённой) время установки
    // пароля не сохраняем — ссылка заблокирована fail-closed.
    final passwordSetAt = password == null
        ? null
        : _parseUtcDate(json['passwordSetAt']);
    final revokedAt = _parseUtcDate(json['revokedAt']);
    final lastAccessAt = _parseUtcDate(json['lastAccessAt']);

    var maxDownloads = _parseIntValue(json['maxDownloads']) ?? 0;
    if (maxDownloads < 0) {
      maxDownloads = 0;
    }
    var downloadCount = _parseIntValue(json['downloadCount']) ?? 0;
    if (downloadCount < 0) {
      downloadCount = 0;
    }
    var unlockCount = _parseIntValue(json['unlockCount']) ?? 0;
    if (unlockCount < 0) {
      unlockCount = 0;
    }
    var failedUnlockCount = _parseIntValue(json['failedUnlockCount']) ?? 0;
    if (failedUnlockCount < 0) {
      failedUnlockCount = 0;
    }
    var sizeBytes = _parseIntValue(json['sizeBytes']) ?? 0;
    if (sizeBytes < 0) {
      sizeBytes = 0;
    }

    return ShareLink(
      id: _parseStringValue(json['id']),
      token: _parseStringValue(json['token']),
      relativePath: _parseStringValue(json['relativePath']),
      category: _parseStringValue(json['category']),
      fileName: _parseStringValue(json['fileName']),
      sizeBytes: sizeBytes,
      createdAt: createdAt,
      expiresAt: expiresAt,
      maxDownloads: maxDownloads,
      downloadCount: downloadCount,
      revoked: _parseBoolValue(json['revoked']),
      lastDownloadedAt: lastDownloadedAt,
      password: password,
      passwordSetAt: passwordSetAt,
      sessionTtlMinutes: sessionTtl,
      revokedAt: revokedAt,
      revokedReason: revokedReason,
      lastAccessAt: lastAccessAt,
      lastAccessIp: lastAccessIp,
      unlockCount: unlockCount,
      failedUnlockCount: failedUnlockCount,
      accessLog: log.isEmpty
          ? const <ShareLinkAccessLogEntry>[]
          : List<ShareLinkAccessLogEntry>.unmodifiable(log),
      passwordBroken: passwordBroken,
    );
  }
}

/// Результат проверки токена временной ссылки.
enum ShareLinkAccessStatus {
  ok,
  notFound,
  expired,
  revoked,

  /// Повреждённая запись пароля в JSON: доступ заблокирован (fail-closed),
  /// ссылка не считается ссылкой без пароля.
  invalidPassword,
  downloadLimitReached,
  fileMissing,
}

/// Результат авторизации по токену ссылки.
class ShareLinkAccess {
  const ShareLinkAccess({
    required this.status,
    this.link,
    this.absolutePath = '',
    this.fileName = '',
    this.sizeBytes = 0,
  });

  final ShareLinkAccessStatus status;
  final ShareLink? link;
  final String absolutePath;
  final String fileName;
  final int sizeBytes;

  bool get isOk => status == ShareLinkAccessStatus.ok;
}

/// Сервис временных одноразовых ссылок на файлы из индекса синхронизации.
class ShareLinkService {
  ShareLinkService({
    required AppDatabase db,
    CryptoService? crypto,
    DateTime Function()? clock,
  }) : _db = db,
       _crypto = crypto,
       _clock = clock ?? DateTime.now;

  static const int maxActiveLinks = 50;
  static const Duration maxTtl = Duration(days: 30);
  static const Duration minTtl = Duration(minutes: 1);
  static const int maxDownloadsLimit = 100;
  static const int tokenLength = 32;

  /// Пароль: от 8 до 128 символов, не пустой и не из одних пробелов.
  static const int minPasswordLength = 8;
  static const int maxPasswordLength = 128;

  /// Время жизни серверной сессии после ввода пароля (минуты).
  static const int defaultSessionTtlMinutes = 30;
  static const int maxSessionTtlMinutes = 30 * 24 * 60;

  static const int maxAccessLogEntries = 20;

  /// Порог последовательных неверных паролей для временной блокировки.
  static const int maxConsecutiveFailedUnlocks = 10;

  static final RegExp _tokenPattern = RegExp(r'^[0-9a-f]{32}$');

  final AppDatabase _db;
  final CryptoService? _crypto;
  final DateTime Function() _clock;
  final Random _random = Random.secure();

  /// Очередь последовательных операций чтения-изменения-записи KV.
  Future<void> _tail = Future<void>.value();

  /// Доступно ли хеширование/проверка паролей (подключён ли CryptoService).
  bool get supportsPasswords => _crypto != null;

  /// Проверяет формат токена: ровно 32 hex-символа в нижнем регистре.
  static bool isWellFormedToken(String token) => _tokenPattern.hasMatch(token);

  /// Валидация пароля ссылки. `null` означает «без пароля» и допустим.
  ///
  /// Возвращает текст ошибки или `null`, если пароль корректен.
  static String? passwordValidationError(String? password) {
    if (password == null) {
      return null;
    }
    if (password.isEmpty || password.trim().isEmpty) {
      return 'Пароль не может быть пустым или состоять из одних пробелов.';
    }
    if (password.length < minPasswordLength ||
        password.length > maxPasswordLength) {
      return 'Пароль должен содержать от $minPasswordLength до '
          '$maxPasswordLength символов.';
    }
    return null;
  }

  /// Валидация времени жизни сессии (0 — до конца действия ссылки).
  static String? sessionTtlValidationError(int minutes) {
    if (minutes < 0 || minutes > maxSessionTtlMinutes) {
      return 'Время сессии должно быть от 0 до $maxSessionTtlMinutes минут '
          '(0 — до конца действия ссылки).';
    }
    return null;
  }

  static String? _normalizeIp(String? ip) {
    if (ip == null) {
      return null;
    }
    final trimmed = ip.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  Future<T> _synchronized<T>(Future<T> Function() action) async {
    final previous = _tail;
    final gate = Completer<void>();
    _tail = gate.future;
    await previous;
    try {
      return await action();
    } finally {
      gate.complete();
    }
  }

  String _randomHex(int bytes) {
    final buffer = StringBuffer();
    for (var i = 0; i < bytes; i++) {
      buffer.write(_random.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }

  Future<List<ShareLink>> _loadLinks() async {
    final raw = await _db.getKv(KvKeys.shareLinks);
    if (raw == null || raw.trim().isEmpty) {
      return <ShareLink>[];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        return <ShareLink>[];
      }
      final result = <ShareLink>[];
      for (final item in decoded) {
        try {
          if (item is Map<String, dynamic>) {
            result.add(ShareLink.fromJson(item));
          } else if (item is Map) {
            result.add(ShareLink.fromJson(Map<String, dynamic>.from(item)));
          }
        } catch (_) {
          // Повреждённую запись пропускаем, остальные ссылки сохраняем.
        }
      }
      return result;
    } catch (_) {
      // Битый JSON — считаем список пустым.
      return <ShareLink>[];
    }
  }

  Future<void> _saveLinks(List<ShareLink> links) {
    final payload = jsonEncode(
      links.map((link) => link.toJson()).toList(growable: false),
    );
    return _db.setKv(KvKeys.shareLinks, payload);
  }

  List<ShareLink> _pruned(List<ShareLink> links, DateTime now, Duration grace) {
    return links.where((link) {
      if (link.isActive(now)) {
        return true;
      }
      // Неактивную ссылку удаляем, когда expiresAt + grace < now.
      return !link.expiresAt.add(grace).isBefore(now);
    }).toList();
  }

  /// Проставляет причину истечения/лимита неактивным ссылкам (не меняя
  /// активные). Не помечает ссылки с `revoked = true` — у них своя причина.
  ({List<ShareLink> links, bool changed}) _annotateInactive(
    List<ShareLink> links,
    DateTime now,
  ) {
    var changed = false;
    final result = <ShareLink>[];
    for (final link in links) {
      if (link.revoked) {
        result.add(link);
        continue;
      }
      if (link.isExpired(now)) {
        if (link.revokedReason == ShareLinkRevokeReason.expired &&
            link.revokedAt != null) {
          result.add(link);
          continue;
        }
        changed = true;
        result.add(
          link.copyWith(
            revokedReason: ShareLinkRevokeReason.expired,
            revokedAt: link.revokedAt ?? link.expiresAt.toUtc(),
          ),
        );
        continue;
      }
      if (!link.isUnlimited && link.downloadCount >= link.maxDownloads) {
        if (link.revokedReason == ShareLinkRevokeReason.limit &&
            link.revokedAt != null) {
          result.add(link);
          continue;
        }
        changed = true;
        result.add(
          link.copyWith(
            revokedReason: ShareLinkRevokeReason.limit,
            revokedAt: link.revokedAt ?? now,
          ),
        );
        continue;
      }
      result.add(link);
    }
    return (links: result, changed: changed);
  }

  bool _isActiveEntry(FileIndexEntry entry) {
    return entry.syncState != SyncFileState.deleted.name &&
        entry.syncState != SyncFileState.failed.name;
  }

  Future<FileIndexEntry?> _findActiveEntry(
    String relativePath,
    String category,
  ) async {
    if (category.isNotEmpty) {
      final row = await _db.findIndexEntry(relativePath, category);
      if (row != null && _isActiveEntry(row)) {
        return row;
      }
      return null;
    }
    final rows = await _db.getAllIndexEntries();
    for (final row in rows) {
      if (row.relativePath == relativePath && _isActiveEntry(row)) {
        return row;
      }
    }
    return null;
  }

  /// Ищет активную запись индекса для ссылки (используется веб-слоем для
  /// продолжения Range-загрузки после исчерпания лимита).
  Future<FileIndexEntry?> findActiveEntry(
    String relativePath,
    String category,
  ) {
    return _findActiveEntry(relativePath, category);
  }

  /// Создаёт временную ссылку на файл из индекса синхронизации.
  ///
  /// [password] — необязательный пароль 8..128 символов; хранится только как
  /// хеш [PinHashRecord] (для этого в сервис должен быть передан [CryptoService]).
  /// [sessionTtlMinutes] — время жизни сессии после ввода пароля (0 — до
  /// конца действия ссылки).
  Future<ShareLink> create({
    required String relativePath,
    String category = '',
    Duration ttl = const Duration(hours: 24),
    int maxDownloads = 0,
    String? password,
    int sessionTtlMinutes = defaultSessionTtlMinutes,
  }) async {
    if (ttl < minTtl || ttl > maxTtl) {
      throw const ShareLinkException(
        'Срок действия ссылки должен быть от 1 минуты до 30 дней.',
      );
    }
    if (maxDownloads < 0 || maxDownloads > maxDownloadsLimit) {
      throw const ShareLinkException(
        'Лимит скачиваний должен быть от 0 до 100 (0 — без ограничения).',
      );
    }
    final sessionError = sessionTtlValidationError(sessionTtlMinutes);
    if (sessionError != null) {
      throw ShareLinkException(sessionError);
    }
    final passwordError = passwordValidationError(password);
    if (passwordError != null) {
      throw ShareLinkException(passwordError);
    }
    final crypto = _crypto;
    if (password != null && crypto == null) {
      throw const ShareLinkException(
        'Не удалось защитить ссылку паролем: не подключён CryptoService.',
      );
    }
    final entry = await _findActiveEntry(relativePath, category);
    if (entry == null) {
      throw const ShareLinkException('Файл не найден в индексе синхронизации');
    }
    final file = File(entry.absolutePath);
    if (!await file.exists()) {
      throw const ShareLinkException('Файл недоступен на диске');
    }
    // Дорогой Argon2id выполняем вне очереди блокировки KV.
    PinHashRecord? passwordRecord;
    if (password != null) {
      passwordRecord = await crypto!.hashPin(password);
    }
    return _synchronized(() async {
      final now = _clock().toUtc();
      final links = await _loadLinks();
      final kept = _pruned(links, now, const Duration(hours: 24));
      final annotated = _annotateInactive(kept, now);
      final activeCount = annotated.links
          .where((link) => link.isActive(now))
          .length;
      if (activeCount >= maxActiveLinks) {
        throw ShareLinkException(
          'Достигнут лимит активных ссылок ($maxActiveLinks) — отзовите старые.',
        );
      }
      final id = 'link-${_randomHex(8)}';
      final token = _randomHex(16);
      final fileName = PathSanitizer.fileNameOf(entry.relativePath);
      final sizeBytes = entry.size > 0 ? entry.size : await file.length();
      final link = ShareLink(
        id: id,
        token: token,
        relativePath: entry.relativePath,
        category: entry.category,
        fileName: fileName.isEmpty ? entry.relativePath : fileName,
        sizeBytes: sizeBytes,
        createdAt: now,
        expiresAt: now.add(ttl),
        maxDownloads: maxDownloads,
        password: passwordRecord,
        passwordSetAt: passwordRecord != null ? now : null,
        sessionTtlMinutes: sessionTtlMinutes,
      );
      annotated.links.add(link);
      await _saveLinks(annotated.links);
      return link;
    });
  }

  /// Список ссылок: по умолчанию только активные; сначала активные, затем
  /// по времени создания (новые выше).
  Future<List<ShareLink>> list({bool includeInactive = false}) async {
    final now = _clock().toUtc();
    final links = await _loadLinks();
    final filtered = includeInactive
        ? links
        : links.where((link) => link.isActive(now)).toList();
    filtered.sort((a, b) {
      final aActive = a.isActive(now);
      final bActive = b.isActive(now);
      if (aActive != bActive) {
        return aActive ? -1 : 1;
      }
      return b.createdAt.compareTo(a.createdAt);
    });
    return filtered;
  }

  /// Отзывает ссылку по id. Возвращает true, если ссылка найдена и была активна.
  Future<bool> revoke(
    String id, {
    String reason = ShareLinkRevokeReason.manual,
  }) async {
    if (!ShareLinkRevokeReason.isValid(reason)) {
      throw ArgumentError.value(reason, 'reason', 'Неизвестная причина отзыва');
    }
    return _synchronized(() async {
      final now = _clock().toUtc();
      final links = await _loadLinks();
      final index = links.indexWhere((link) => link.id == id);
      if (index < 0) {
        return false;
      }
      final link = links[index];
      final wasActive = link.isActive(now);
      if (!link.revoked) {
        links[index] = link
            .copyWith(revoked: true, revokedAt: now, revokedReason: reason)
            .withLogEntry(ShareLinkAccessEvent.revoked, now);
        await _saveLinks(links);
      }
      return wasActive;
    });
  }

  /// Отзывает все активные ссылки; возвращает количество отозванных.
  Future<int> revokeAll({String reason = ShareLinkRevokeReason.manual}) async {
    if (!ShareLinkRevokeReason.isValid(reason)) {
      throw ArgumentError.value(reason, 'reason', 'Неизвестная причина отзыва');
    }
    return _synchronized(() async {
      final now = _clock().toUtc();
      final links = await _loadLinks();
      var count = 0;
      final updated = <ShareLink>[];
      for (final link in links) {
        if (link.isActive(now)) {
          updated.add(
            link
                .copyWith(revoked: true, revokedAt: now, revokedReason: reason)
                .withLogEntry(ShareLinkAccessEvent.revoked, now),
          );
          count++;
        } else {
          updated.add(link);
        }
      }
      if (count > 0) {
        await _saveLinks(updated);
      }
      return count;
    });
  }

  /// Удаляет неактивные ссылки, у которых `expiresAt + grace < now`.
  /// Активные ссылки не затрагиваются; неактивным проставляется причина.
  Future<void> prune({Duration grace = const Duration(hours: 24)}) {
    return _synchronized(() async {
      final now = _clock().toUtc();
      final links = await _loadLinks();
      final kept = _pruned(links, now, grace);
      final annotated = _annotateInactive(kept, now);
      if (annotated.links.length != links.length || annotated.changed) {
        await _saveLinks(annotated.links);
      }
    });
  }

  bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) {
      return false;
    }
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }

  /// Проверяет пароль ссылки без мутации KV и без счётчиков/блокировок.
  ///
  /// Возвращает `false` для несуществующей, неактивной ссылки, ссылки без
  /// пароля и неверного пароля. Если у ссылки есть пароль, но сервис создан
  /// без [CryptoService], бросает [ShareLinkException].
  ///
  /// Rate-limit и учёт попыток — обязанность вызывающего слоя
  /// ([recordUnlockAttempt]).
  Future<bool> verifyPassword(String token, String password) async {
    if (!isWellFormedToken(token)) {
      return false;
    }
    if (password.isEmpty ||
        password.length < minPasswordLength ||
        password.length > maxPasswordLength ||
        password.trim().isEmpty) {
      return false;
    }
    final links = await _loadLinks();
    ShareLink? match;
    for (final link in links) {
      if (_constantTimeEquals(link.token, token)) {
        match = link;
      }
    }
    if (match == null) {
      return false;
    }
    final record = match.password;
    if (record == null) {
      return false;
    }
    final now = _clock().toUtc();
    if (!match.isActive(now)) {
      return false;
    }
    final crypto = _crypto;
    if (crypto == null) {
      throw const ShareLinkException(
        'Проверка пароля недоступна: не подключён CryptoService.',
      );
    }
    try {
      return await crypto.verifyPin(password, record);
    } catch (_) {
      // Повреждённая запись хеша не должна ронять сервер.
      return false;
    }
  }

  /// Проверяет токен и доступность файла, не увеличивая счётчик скачиваний.
  /// Метод только читает KV (без записи и без изменения счётчиков).
  Future<ShareLinkAccess> authorize(String token) async {
    if (!isWellFormedToken(token)) {
      return const ShareLinkAccess(status: ShareLinkAccessStatus.notFound);
    }
    final now = _clock().toUtc();
    final links = await _loadLinks();
    ShareLink? match;
    for (final link in links) {
      if (_constantTimeEquals(link.token, token)) {
        match = link;
      }
    }
    if (match == null) {
      return const ShareLinkAccess(status: ShareLinkAccessStatus.notFound);
    }
    if (match.revoked) {
      return ShareLinkAccess(
        status: ShareLinkAccessStatus.revoked,
        link: match,
        fileName: match.fileName,
      );
    }
    if (match.passwordBroken) {
      return ShareLinkAccess(
        status: ShareLinkAccessStatus.invalidPassword,
        link: match,
        fileName: match.fileName,
      );
    }
    if (match.isExpired(now)) {
      return ShareLinkAccess(
        status: ShareLinkAccessStatus.expired,
        link: match,
        fileName: match.fileName,
      );
    }
    if (!match.isUnlimited && match.downloadCount >= match.maxDownloads) {
      return ShareLinkAccess(
        status: ShareLinkAccessStatus.downloadLimitReached,
        link: match,
        fileName: match.fileName,
      );
    }
    final entry = await _findActiveEntry(match.relativePath, match.category);
    if (entry == null) {
      return ShareLinkAccess(
        status: ShareLinkAccessStatus.fileMissing,
        link: match,
        fileName: match.fileName,
      );
    }
    final file = File(entry.absolutePath);
    if (!await file.exists()) {
      return ShareLinkAccess(
        status: ShareLinkAccessStatus.fileMissing,
        link: match,
        fileName: match.fileName,
      );
    }
    final length = await file.length();
    final sizeBytes = entry.size > 0 ? entry.size : length;
    final entryName = PathSanitizer.fileNameOf(entry.relativePath);
    return ShareLinkAccess(
      status: ShareLinkAccessStatus.ok,
      link: match,
      absolutePath: entry.absolutePath,
      fileName: entryName.isEmpty ? match.fileName : entryName,
      sizeBytes: sizeBytes,
    );
  }

  /// Учитывает попытку разблокировки ссылки паролем.
  ///
  /// [ok] == true: увеличивает `unlockCount`, сбрасывает `failedUnlockCount`,
  /// обновляет последний доступ и пишет событие `unlocked`.
  /// [ok] == false: увеличивает `failedUnlockCount` и пишет событие `denied`.
  /// История ограничена 20 последними записями.
  Future<ShareLink?> recordUnlockAttempt(
    String id,
    bool ok, [
    String? ip,
    DateTime? now,
  ]) {
    return _synchronized(() async {
      final at = (now ?? _clock()).toUtc();
      final normalizedIp = _normalizeIp(ip);
      final links = await _loadLinks();
      final index = links.indexWhere((link) => link.id == id);
      if (index < 0) {
        return null;
      }
      final link = links[index];
      ShareLink updated;
      if (ok) {
        updated = link.copyWith(
          unlockCount: link.unlockCount + 1,
          failedUnlockCount: 0,
          lastAccessAt: at,
          lastAccessIp: normalizedIp ?? link.lastAccessIp,
        );
        updated = updated.withLogEntry(
          ShareLinkAccessEvent.unlocked,
          at,
          ip: normalizedIp,
        );
      } else {
        updated = link.copyWith(failedUnlockCount: link.failedUnlockCount + 1);
        updated = updated.withLogEntry(
          ShareLinkAccessEvent.denied,
          at,
          ip: normalizedIp,
        );
      }
      links[index] = updated;
      await _saveLinks(links);
      return updated;
    });
  }

  /// Добавляет событие в журнал ссылки (с обновлением последнего доступа для
  /// `unlocked`/`download` и простановкой причины `expired`/`limit`).
  Future<ShareLink?> recordAccess(
    String id,
    String event, {
    String? ip,
    DateTime? at,
  }) async {
    if (!ShareLinkAccessEvent.isValid(event)) {
      throw ArgumentError.value(event, 'event', 'Неизвестное событие журнала');
    }
    return _synchronized(() async {
      final now = (at ?? _clock()).toUtc();
      final normalizedIp = _normalizeIp(ip);
      final links = await _loadLinks();
      final index = links.indexWhere((link) => link.id == id);
      if (index < 0) {
        return null;
      }
      var link = links[index];
      if (event == ShareLinkAccessEvent.unlocked ||
          event == ShareLinkAccessEvent.download) {
        link = link.copyWith(
          lastAccessAt: now,
          lastAccessIp: normalizedIp ?? link.lastAccessIp,
        );
      }
      if (!link.revoked && link.revokedReason == null) {
        if (link.isExpired(now)) {
          link = link.copyWith(
            revokedReason: ShareLinkRevokeReason.expired,
            revokedAt: link.revokedAt ?? link.expiresAt.toUtc(),
          );
        } else if (!link.isUnlimited &&
            link.downloadCount >= link.maxDownloads) {
          link = link.copyWith(
            revokedReason: ShareLinkRevokeReason.limit,
            revokedAt: link.revokedAt ?? now,
          );
        }
      }
      link = link.withLogEntry(event, now, ip: normalizedIp);
      links[index] = link;
      await _saveLinks(links);
      return link;
    });
  }

  /// Учитывает скачивание, если ссылка активна до инкремента; иначе null.
  /// При достижении лимита проставляет `revokedReason = 'limit'` и `revokedAt`.
  Future<ShareLink?> recordDownload(String id, {String? ip}) {
    return _synchronized(() async {
      final now = _clock().toUtc();
      final normalizedIp = _normalizeIp(ip);
      final links = await _loadLinks();
      final index = links.indexWhere((link) => link.id == id);
      if (index < 0) {
        return null;
      }
      final link = links[index];
      if (link.revoked || link.passwordBroken) {
        return null;
      }
      if (link.isExpired(now)) {
        if (link.revokedReason == null) {
          links[index] = link.copyWith(
            revokedReason: ShareLinkRevokeReason.expired,
            revokedAt: link.revokedAt ?? link.expiresAt.toUtc(),
          );
          await _saveLinks(links);
        }
        return null;
      }
      if (!link.isUnlimited && link.downloadCount >= link.maxDownloads) {
        if (link.revokedReason == null) {
          links[index] = link.copyWith(
            revokedReason: ShareLinkRevokeReason.limit,
            revokedAt: link.revokedAt ?? now,
          );
          await _saveLinks(links);
        }
        return null;
      }
      final newCount = link.downloadCount + 1;
      final reachedLimit = !link.isUnlimited && newCount >= link.maxDownloads;
      var updated = link.copyWith(
        downloadCount: newCount,
        lastDownloadedAt: now,
        lastAccessAt: now,
        lastAccessIp: normalizedIp ?? link.lastAccessIp,
        revokedReason: reachedLimit
            ? ShareLinkRevokeReason.limit
            : link.revokedReason,
        revokedAt: reachedLimit ? (link.revokedAt ?? now) : link.revokedAt,
      );
      updated = updated.withLogEntry(
        ShareLinkAccessEvent.download,
        now,
        ip: normalizedIp,
      );
      links[index] = updated;
      await _saveLinks(links);
      return updated;
    });
  }

  /// Есть ли хотя бы одна активная ссылка (без проверки файла на диске).
  Future<bool> hasActiveLinks() async {
    final now = _clock().toUtc();
    final links = await _loadLinks();
    return links.any((link) => link.isActive(now));
  }
}
