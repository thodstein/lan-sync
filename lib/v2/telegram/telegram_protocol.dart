/// Протокол Telegram-моста LAN Sync v2.0: топики, пакеты, anti-replay,
/// token bucket / FLOOD_WAIT и суточный лимит трафика с персистом в KV.
library;

import 'dart:async';
import 'dart:convert';

import '../../core/database/app_database.dart' show KvKeys;
import 'telegram_crypto.dart';

/// Топики закрытой супергруппы-форума LAN Sync.
enum TelegramTopic {
  inboxMedia('#inbox_media'),
  indexSync('#index_sync'),
  onDemand('#on_demand'),
  control('#control'),
  aiChat('#ai_chat');

  const TelegramTopic(this.wireName);

  final String wireName;

  TelegramKeyDomain get keyDomain => TelegramKeyDomain.forTopic(wireName);

  static TelegramTopic parse(String raw) {
    for (final value in values) {
      if (value.wireName == raw) {
        return value;
      }
    }
    throw FormatException('Неизвестный Telegram-топик: $raw');
  }

  static List<String> get wireNames =>
      values.map((topic) => topic.wireName).toList(growable: false);
}

/// Тип зашифрованного пакета (конверта).
enum TelegramMessageType {
  chunk('chunk'),
  fileManifest('file_manifest'),
  indexSnapshot('index_snapshot'),
  onDemandRequest('on_demand_request'),
  control('control'),
  aiChat('ai_chat'),
  ack('ack');

  const TelegramMessageType(this.wireName);

  final String wireName;

  static TelegramMessageType parse(String raw) {
    for (final value in values) {
      if (value.wireName == raw) {
        return value;
      }
    }
    throw FormatException('Неизвестный тип Telegram-пакета: $raw');
  }
}

/// Внутренний JSON-пакет, шифруемый в конверте (без секретов).
class TelegramPacket {
  TelegramPacket({
    required this.type,
    required this.sentAtMs,
    this.assetId,
    Map<String, Object?> payload = const <String, Object?>{},
  }) : payload = Map<String, Object?>.unmodifiable(payload);

  final TelegramMessageType type;
  final int sentAtMs;
  final String? assetId;
  final Map<String, Object?> payload;

  static const Set<String> _allowedKeys = <String>{
    'type',
    'sentAtMs',
    'assetId',
    'payload',
  };

  void validate() {
    if (sentAtMs <= 0) {
      throw const FormatException('sentAtMs должен быть положительным');
    }
    final asset = assetId;
    if (asset != null && (asset.isEmpty || asset.length > 256)) {
      throw const FormatException('Некорректный assetId');
    }
    // Проверяем JSON-сериализуемость payload.
    try {
      jsonEncode(payload);
    } catch (_) {
      throw const FormatException('payload не сериализуется в JSON');
    }
  }

  Map<String, Object?> toJson() {
    validate();
    return <String, Object?>{
      'type': type.wireName,
      'sentAtMs': sentAtMs,
      if (assetId != null) 'assetId': assetId,
      'payload': payload,
    };
  }

  String encode() => jsonEncode(toJson());

  factory TelegramPacket.fromJson(Map<String, Object?> json) {
    final unknown = json.keys.toSet().difference(_allowedKeys);
    if (unknown.isNotEmpty) {
      throw FormatException(
        'Неизвестные поля TelegramPacket: ${unknown.join(', ')}',
      );
    }
    final typeRaw = json['type'];
    final sentRaw = json['sentAtMs'];
    if (typeRaw is! String) {
      throw const FormatException('type должен быть строкой');
    }
    if (sentRaw is! int) {
      throw const FormatException('sentAtMs должен быть int');
    }
    final assetRaw = json['assetId'];
    if (assetRaw != null && assetRaw is! String) {
      throw const FormatException('assetId должен быть строкой');
    }
    final payloadRaw = json['payload'];
    if (payloadRaw is! Map) {
      throw const FormatException('payload должен быть объектом');
    }
    final payload = <String, Object?>{};
    for (final entry in payloadRaw.entries) {
      if (entry.key is! String) {
        throw const FormatException('Ключи payload должны быть строками');
      }
      payload[entry.key as String] = entry.value;
    }
    final packet = TelegramPacket(
      type: TelegramMessageType.parse(typeRaw),
      sentAtMs: sentRaw,
      assetId: assetRaw as String?,
      payload: payload,
    );
    packet.validate();
    return packet;
  }

  factory TelegramPacket.decode(String raw) {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) {
      throw const FormatException('TelegramPacket должен быть объектом');
    }
    return TelegramPacket.fromJson(Map<String, Object?>.from(decoded));
  }
}

// ---------------------------------------------------------------------------
// Anti-replay
// ---------------------------------------------------------------------------

enum ReplayRejection {
  invalidInput('invalid_input'),
  clockSkew('clock_skew'),
  duplicateNonce('duplicate_nonce'),
  staleSequence('stale_sequence');

  const ReplayRejection(this.wireName);
  final String wireName;
}

class ReplayCheckResult {
  const ReplayCheckResult({
    required this.accepted,
    this.rejection,
    required this.reason,
  });

  const ReplayCheckResult.accepted()
    : accepted = true,
      rejection = null,
      reason = 'ok';

  const ReplayCheckResult.rejected(ReplayRejection rejection, String reason)
    : this(accepted: false, rejection: rejection, reason: reason);

  final bool accepted;
  final ReplayRejection? rejection;
  final String reason;
}

/// Защита от повторов/просроченных команд: seq_no, nonce, UTC ±300 сек.
///
/// Проверка и фиксация состояния выполняются синхронно (атомарно в рамках
/// изолята): между проверкой и записью нет await. Старые nonce очищаются.
class ReplayGuard {
  ReplayGuard({
    this.window = const Duration(seconds: 300),
    DateTime Function()? clock,
    this.maxNonces = 20000,
  }) : _clock = clock ?? DateTime.now {
    if (window <= Duration.zero) {
      throw ArgumentError.value(window, 'window', 'должно быть > 0');
    }
  }

  final Duration window;
  final DateTime Function() _clock;
  final int maxNonces;

  final Map<String, int> _lastSeqByTopic = <String, int>{};
  final Map<String, int> _nonceSentAtMs = <String, int>{};
  int _acceptedCount = 0;
  int _rejectedCount = 0;
  int _maxSeqByTopic = 0;

  int get trackedNonces => _nonceSentAtMs.length;
  int get trackedTopics => _lastSeqByTopic.length;
  int get acceptedCount => _acceptedCount;
  int get rejectedCount => _rejectedCount;
  int get maxNonceEntries => _maxSeqByTopic;

  void reset() {
    _lastSeqByTopic.clear();
    _nonceSentAtMs.clear();
    _acceptedCount = 0;
    _rejectedCount = 0;
    _maxSeqByTopic = 0;
  }

  void _cleanup(int nowMs) {
    final cutoff = nowMs - window.inMilliseconds;
    _nonceSentAtMs.removeWhere((_, sentAtMs) => sentAtMs < cutoff);
    if (_nonceSentAtMs.length > maxNonces) {
      final entries = _nonceSentAtMs.entries.toList()
        ..sort((a, b) => a.value.compareTo(b.value));
      final removeCount = _nonceSentAtMs.length - maxNonces;
      for (var i = 0; i < removeCount; i++) {
        _nonceSentAtMs.remove(entries[i].key);
      }
    }
    if (_nonceSentAtMs.length > _maxSeqByTopic) {
      _maxSeqByTopic = _nonceSentAtMs.length;
    }
  }

  /// Синхронная атомарная проверка с фиксацией принятого сообщения.
  ReplayCheckResult checkAndRecord({
    required String topic,
    required int seq,
    required String nonce,
    required int sentAtMs,
    DateTime? now,
  }) {
    final nowMs = (now ?? _clock()).millisecondsSinceEpoch;
    _cleanup(nowMs);
    final result = _evaluate(
      topic: topic,
      seq: seq,
      nonce: nonce,
      sentAtMs: sentAtMs,
      nowMs: nowMs,
    );
    if (result.accepted) {
      _lastSeqByTopic[topic] = seq;
      _nonceSentAtMs[nonce] = sentAtMs;
      _acceptedCount++;
    } else {
      _rejectedCount++;
    }
    return result;
  }

  /// Псевдоним [checkAndRecord] (для читаемости вызовов).
  ReplayCheckResult check({
    required String topic,
    required int seq,
    required String nonce,
    required int sentAtMs,
    DateTime? now,
  }) => checkAndRecord(
    topic: topic,
    seq: seq,
    nonce: nonce,
    sentAtMs: sentAtMs,
    now: now,
  );

  ReplayCheckResult _evaluate({
    required String topic,
    required int seq,
    required String nonce,
    required int sentAtMs,
    required int nowMs,
  }) {
    if (topic.isEmpty || seq < 0 || sentAtMs <= 0) {
      return const ReplayCheckResult.rejected(
        ReplayRejection.invalidInput,
        'Некорректные параметры сообщения',
      );
    }
    if (nonce.isEmpty || nonce.length > 128) {
      return const ReplayCheckResult.rejected(
        ReplayRejection.invalidInput,
        'Некорректный nonce',
      );
    }
    final skew = nowMs - sentAtMs;
    final absSkew = skew < 0 ? -skew : skew;
    if (absSkew > window.inMilliseconds) {
      return ReplayCheckResult.rejected(
        ReplayRejection.clockSkew,
        'Сообщение вне окна UTC ±${window.inSeconds} с',
      );
    }
    if (_nonceSentAtMs.containsKey(nonce)) {
      return const ReplayCheckResult.rejected(
        ReplayRejection.duplicateNonce,
        'Повторный nonce',
      );
    }
    final lastSeq = _lastSeqByTopic[topic];
    if (lastSeq != null && seq <= lastSeq) {
      return ReplayCheckResult.rejected(
        ReplayRejection.staleSequence,
        'Старый или повторный seq_no (ожидается > $lastSeq)',
      );
    }
    return const ReplayCheckResult.accepted();
  }

  /// Последний принятый seq для топика (для диагностики).
  int? lastSeqFor(String topic) => _lastSeqByTopic[topic];
}

// ---------------------------------------------------------------------------
// Rate limiter / quota
// ---------------------------------------------------------------------------

class TelegramQuotaExceededException implements Exception {
  const TelegramQuotaExceededException({
    required this.limitBytes,
    required this.usedBytes,
    required this.reservedBytes,
    required this.requestedBytes,
  });

  final int limitBytes;
  final int usedBytes;
  final int reservedBytes;
  final int requestedBytes;

  @override
  String toString() =>
      'TelegramQuotaExceededException: суточный лимит $limitBytes байт '
      'превышен (использовано $usedBytes, зарезервировано $reservedBytes, '
      'запрошено $requestedBytes)';
}

class TelegramTokenBucketException implements Exception {
  const TelegramTokenBucketException(this.retryAfter);

  final Duration retryAfter;

  @override
  String toString() =>
      'TelegramTokenBucketException: повторите через ${retryAfter.inMilliseconds} мс';
}

class TelegramQuotaReservation {
  const TelegramQuotaReservation({
    required this.id,
    required this.bytes,
    required this.day,
  });

  final String id;
  final int bytes;

  /// UTC-день `YYYY-MM-DD`.
  final String day;
}

class TelegramDailyUsage {
  const TelegramDailyUsage({
    required this.day,
    required this.usedBytes,
    required this.reservedBytes,
    required this.limitBytes,
  });

  final String day;
  final int usedBytes;
  final int reservedBytes;
  final int limitBytes;

  int get availableBytes {
    final remaining = limitBytes - usedBytes - reservedBytes;
    return remaining < 0 ? 0 : remaining;
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'day': day,
    'usedBytes': usedBytes,
    'reservedBytes': reservedBytes,
    'limitBytes': limitBytes,
  };
}

class _DailyState {
  _DailyState({required this.day, this.bytes = 0, this.reserved = 0});

  final String day;
  int bytes;
  int reserved;

  Map<String, Object?> toJson() => <String, Object?>{
    'day': day,
    'bytes': bytes,
    'reserved': reserved,
  };
}

class _ReservationRecord {
  const _ReservationRecord({required this.day, required this.bytes});
  final String day;
  final int bytes;
}

typedef TelegramKvReader = Future<String?> Function(String key);
typedef TelegramKvWriter = Future<void> Function(String key, String value);

/// Token bucket + FLOOD_WAIT backoff + суточный лимит 30 ГБ (настраиваемый).
class TelegramRateLimiter {
  TelegramRateLimiter({
    TelegramKvReader? readKv,
    TelegramKvWriter? writeKv,
    DateTime Function()? clock,
    this.dailyLimitBytes = defaultDailyLimitBytes,
    this.bucketCapacity = 10,
    this.refillPerSecond = 2,
    this.baseBackoff = const Duration(seconds: 1),
    this.maxBackoff = const Duration(minutes: 15),
  }) : _readKv = readKv,
       _writeKv = writeKv,
       _clock = clock ?? DateTime.now {
    if (dailyLimitBytes <= 0) {
      throw ArgumentError.value(dailyLimitBytes, 'dailyLimitBytes');
    }
    if (bucketCapacity < 1) {
      throw ArgumentError.value(bucketCapacity, 'bucketCapacity');
    }
    if (refillPerSecond <= 0) {
      throw ArgumentError.value(refillPerSecond, 'refillPerSecond');
    }
    _tokens = bucketCapacity.toDouble();
  }

  static const int defaultDailyLimitBytes = 30 * 1024 * 1024 * 1024;
  static const String dailyKvKey = KvKeys.v2TelegramDailyBytes;

  final TelegramKvReader? _readKv;
  final TelegramKvWriter? _writeKv;
  final DateTime Function() _clock;

  final int dailyLimitBytes;
  final int bucketCapacity;
  final double refillPerSecond;
  final Duration baseBackoff;
  final Duration maxBackoff;

  final Map<String, String> _memoryKv = <String, String>{};

  late double _tokens;
  DateTime? _lastRefillAt;
  DateTime? _floodWaitUntil;
  int _floodWaitCount = 0;
  int _reservationCounter = 0;
  final Map<String, _ReservationRecord> _reservations =
      <String, _ReservationRecord>{};
  Future<void> _queue = Future<void>.value();

  // ---- Token bucket --------------------------------------------------------

  void _refill(DateTime now) {
    final last = _lastRefillAt;
    if (last == null) {
      _lastRefillAt = now;
      return;
    }
    final elapsedMs = now.difference(last).inMilliseconds;
    if (elapsedMs <= 0) {
      return;
    }
    final added = elapsedMs / 1000 * refillPerSecond;
    _tokens = (_tokens + added).clamp(0, bucketCapacity.toDouble());
    _lastRefillAt = now;
  }

  double tokensAvailable({DateTime? now}) {
    _refill(now ?? _clock());
    return _tokens;
  }

  /// Сколько ждать до следующего токена (нуль — можно расходовать).
  Duration tokenWait({DateTime? now}) {
    final at = now ?? _clock();
    _refill(at);
    if (_tokens >= 1) {
      return Duration.zero;
    }
    final missing = 1 - _tokens;
    final ms = (missing / refillPerSecond * 1000).ceil();
    return Duration(milliseconds: ms < 1 ? 1 : ms);
  }

  /// Пытается списать один токен без ожидания.
  bool tryConsumeToken({DateTime? now}) {
    final at = now ?? _clock();
    _refill(at);
    if (_tokens >= 1) {
      _tokens -= 1;
      return true;
    }
    return false;
  }

  /// Списывает токен или бросает [TelegramTokenBucketException] с задержкой.
  void consumeTokenOrThrow({DateTime? now}) {
    if (!tryConsumeToken(now: now)) {
      throw TelegramTokenBucketException(tokenWait(now: now));
    }
  }

  void resetTokenBucket({DateTime? now}) {
    _tokens = bucketCapacity.toDouble();
    _lastRefillAt = now ?? _clock();
  }

  // ---- FLOOD_WAIT / backoff ------------------------------------------------

  void registerFloodWait(Duration wait, {DateTime? now}) {
    if (wait <= Duration.zero) {
      return;
    }
    final at = now ?? _clock();
    final until = at.add(wait);
    final existing = _floodWaitUntil;
    if (existing == null || until.isAfter(existing)) {
      _floodWaitUntil = until;
    }
    _floodWaitCount++;
  }

  int get floodWaitCount => _floodWaitCount;

  Duration? floodWaitRemaining({DateTime? now}) {
    final until = _floodWaitUntil;
    if (until == null) {
      return null;
    }
    final remaining = until.difference(now ?? _clock());
    if (remaining <= Duration.zero) {
      _floodWaitUntil = null;
      return null;
    }
    return remaining;
  }

  void resetFloodWait() {
    _floodWaitUntil = null;
    _floodWaitCount = 0;
  }

  /// Экспоненциальный backoff для попытки [attempt] (1, 2, 3, ...).
  Duration retryBackoff(int attempt) {
    if (attempt <= 0) {
      return Duration.zero;
    }
    final shift = attempt - 1 > 30 ? 30 : attempt - 1;
    final micros = baseBackoff.inMicroseconds * (1 << shift);
    final maxMicros = maxBackoff.inMicroseconds;
    if (micros >= maxMicros) {
      return maxBackoff;
    }
    return Duration(microseconds: micros);
  }

  /// Итоговая задержка перед повтором: max(backoff, FLOOD_WAIT, [floodWait]).
  Duration nextRetryDelay(int attempt, {Duration? floodWait, DateTime? now}) {
    var delay = retryBackoff(attempt);
    final remaining = floodWaitRemaining(now: now);
    if (remaining != null && remaining > delay) {
      delay = remaining;
    }
    if (floodWait != null && floodWait > delay) {
      delay = floodWait;
    }
    return delay;
  }

  // ---- Суточный лимит / KV -------------------------------------------------

  Future<String?> _kvRead(String key) {
    final reader = _readKv;
    if (reader != null) {
      return reader(key);
    }
    return Future<String?>.value(_memoryKv[key]);
  }

  Future<void> _kvWrite(String key, String value) {
    final writer = _writeKv;
    if (writer != null) {
      return writer(key, value);
    }
    _memoryKv[key] = value;
    return Future<void>.value();
  }

  String _dayKey(DateTime now) {
    final utc = now.toUtc();
    final year = utc.year.toString().padLeft(4, '0');
    final month = utc.month.toString().padLeft(2, '0');
    final day = utc.day.toString().padLeft(2, '0');
    return '$year-$month-$day';
  }

  Future<_DailyState> _loadState(DateTime now) async {
    final today = _dayKey(now);
    final raw = await _kvRead(dailyKvKey);
    if (raw == null || raw.isEmpty) {
      return _DailyState(day: today);
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return _DailyState(day: today);
      }
      if (decoded['day'] != today) {
        return _DailyState(day: today);
      }
      final bytes = decoded['bytes'];
      final reserved = decoded['reserved'];
      if (bytes is! int || reserved is! int || bytes < 0 || reserved < 0) {
        return _DailyState(day: today);
      }
      return _DailyState(day: today, bytes: bytes, reserved: reserved);
    } catch (_) {
      return _DailyState(day: today);
    }
  }

  Future<void> _persist(_DailyState state) {
    return _kvWrite(dailyKvKey, jsonEncode(state.toJson()));
  }

  Future<T> _serialize<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _queue = _queue.then((_) async {
      try {
        completer.complete(await action());
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }

  /// Текущее использование за сутки (UTC).
  Future<TelegramDailyUsage> dailyUsage({DateTime? now}) {
    final at = now ?? _clock();
    return _serialize(() async {
      final state = await _loadState(at);
      return TelegramDailyUsage(
        day: state.day,
        usedBytes: state.bytes,
        reservedBytes: state.reserved,
        limitBytes: dailyLimitBytes,
      );
    });
  }

  /// Резервирует байты из суточного лимита.
  Future<TelegramQuotaReservation> reserveDailyBytes(
    int bytes, {
    DateTime? now,
  }) {
    if (bytes < 0) {
      throw ArgumentError.value(bytes, 'bytes', 'не может быть отрицательным');
    }
    final at = now ?? _clock();
    return _serialize(() async {
      final state = await _loadState(at);
      if (state.bytes + state.reserved + bytes > dailyLimitBytes) {
        throw TelegramQuotaExceededException(
          limitBytes: dailyLimitBytes,
          usedBytes: state.bytes,
          reservedBytes: state.reserved,
          requestedBytes: bytes,
        );
      }
      state.reserved += bytes;
      await _persist(state);
      _reservationCounter++;
      final id = 'r$_reservationCounter-${at.microsecondsSinceEpoch}';
      _reservations[id] = _ReservationRecord(day: state.day, bytes: bytes);
      return TelegramQuotaReservation(id: id, bytes: bytes, day: state.day);
    });
  }

  /// Подтверждает резервирование: списывает [actualBytes] (по умолчанию все),
  /// остаток возвращается в лимит. Идемпотентно.
  Future<void> commitDailyReservation(
    String reservationId, {
    int? actualBytes,
    DateTime? now,
  }) {
    final at = now ?? _clock();
    return _serialize(() async {
      final record = _reservations.remove(reservationId);
      if (record == null) {
        return;
      }
      final actual = actualBytes ?? record.bytes;
      if (actual < 0 || actual > record.bytes) {
        throw ArgumentError.value(
          actual,
          'actualBytes',
          'допустимо 0..${record.bytes}',
        );
      }
      final state = await _loadState(at);
      if (state.day != record.day) {
        return;
      }
      state.reserved = state.reserved - record.bytes;
      if (state.reserved < 0) {
        state.reserved = 0;
      }
      state.bytes += actual;
      await _persist(state);
    });
  }

  /// Возвращает зарезервированные байты (например, при обрыве до отправки).
  /// Идемпотентно.
  Future<void> refundDailyReservation(String reservationId, {DateTime? now}) {
    final at = now ?? _clock();
    return _serialize(() async {
      final record = _reservations.remove(reservationId);
      if (record == null) {
        return;
      }
      final state = await _loadState(at);
      if (state.day != record.day) {
        return;
      }
      state.reserved = state.reserved - record.bytes;
      if (state.reserved < 0) {
        state.reserved = 0;
      }
      await _persist(state);
    });
  }

  /// Сброс суточного счётчика (для тестов/диагностики).
  Future<void> resetDailyCounter({DateTime? now}) {
    final at = now ?? _clock();
    return _serialize(() async {
      final today = _dayKey(at);
      _reservations.clear();
      await _persist(_DailyState(day: today));
    });
  }
}
