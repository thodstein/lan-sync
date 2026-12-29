/// E2EE Telegram-мост LAN Sync v2.0: согласие, конфиг, ключи/сессия в
/// SecretStore, 5 топиков, очередь `sync_queue_tg`, BLAKE3, ретраи/backoff,
/// anti-replay и UI-независимые потоки статуса/прогресса/событий.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;

import '../../core/crypto/secret_store.dart';
import '../../core/database/app_database.dart';
import 'blake3.dart';
import 'telegram_crypto.dart';
import 'telegram_protocol.dart';
import 'telegram_session_store.dart';

// ---------------------------------------------------------------------------
// Исключения и транспорт
// ---------------------------------------------------------------------------

class TelegramConsentRequiredException implements Exception {
  const TelegramConsentRequiredException([
    this.message = 'Нет согласия на Telegram-мост',
  ]);

  final String message;

  @override
  String toString() => 'TelegramConsentRequiredException: $message';
}

class TelegramSessionMissingException implements Exception {
  const TelegramSessionMissingException();

  @override
  String toString() =>
      'TelegramSessionMissingException: MTProto-сессия не сохранена';
}

class TelegramTransportException implements Exception {
  const TelegramTransportException(this.message, {this.transient = false});

  final String message;
  final bool transient;

  @override
  String toString() => 'TelegramTransportException: $message';
}

class TelegramFloodWaitException implements Exception {
  const TelegramFloodWaitException(this.wait);

  final Duration wait;

  @override
  String toString() => 'TelegramFloodWaitException: ${wait.inSeconds} с';
}

class TelegramBlake3MismatchException implements Exception {
  const TelegramBlake3MismatchException({
    required this.expected,
    required this.actual,
  });

  final String expected;
  final String actual;

  @override
  String toString() =>
      'TelegramBlake3MismatchException: ожидался $expected, получен $actual';
}

class TelegramTransportMessage {
  const TelegramTransportMessage({
    required this.messageId,
    required this.topic,
    required this.timestampMs,
  });

  final int messageId;
  final String topic;
  final int timestampMs;
}

class TelegramIncomingUpdate {
  TelegramIncomingUpdate({
    required this.messageId,
    required this.topic,
    required List<int> bytes,
    required this.timestampMs,
  }) : bytes = Uint8List.fromList(bytes);

  final int messageId;
  final String topic;
  final Uint8List bytes;
  final int timestampMs;
}

/// Контракт MTProto-транспорта (продакшн — адаптер к grammers в Rust-крейте;
/// в тестах/loopback — [InMemoryTelegramTransport]).
abstract class TelegramTransport {
  bool get isConnected;

  Future<void> connect(TelegramSessionData session);

  Future<void> disconnect();

  Future<void> ensureForumTopics(List<String> topics);

  Future<List<String>> listTopics();

  Future<void> joinTopic(String topic);

  Future<TelegramTransportMessage> sendMessage({
    required String topic,
    required String text,
    int? replyToMessageId,
  });

  Future<TelegramTransportMessage> editMessage({
    required String topic,
    required int messageId,
    required String text,
  });

  Future<TelegramTransportMessage> uploadChunk({
    required String topic,
    required List<int> bytes,
    required int seq,
    String? assetId,
    int? chunkIndex,
    int? totalChunks,
  });

  Future<Uint8List> downloadChunk({
    required String topic,
    required int messageId,
  });

  Future<Uint8List> downloadChunkByAsset({
    required String topic,
    required String assetId,
    required int chunkIndex,
  });

  Stream<TelegramIncomingUpdate> get updates;

  Future<void> dispose();
}

class TelegramUploadCall {
  const TelegramUploadCall({
    required this.topic,
    required this.seq,
    required this.byteLength,
    this.assetId,
    this.chunkIndex,
    this.totalChunks,
  });

  final String topic;
  final int seq;
  final int byteLength;
  final String? assetId;
  final int? chunkIndex;
  final int? totalChunks;
}

class _StoredMessage {
  _StoredMessage({
    required this.topic,
    required this.bytes,
    required this.timestampMs,
    required this.isChunk,
    this.assetId,
    this.chunkIndex,
    this.totalChunks,
    this.seq,
    this.text,
  });

  final String topic;
  Uint8List bytes;
  int timestampMs;
  final bool isChunk;
  final String? assetId;
  final int? chunkIndex;
  final int? totalChunks;
  final int? seq;
  String? text;
}

/// In-memory loopback-транспорт Telegram с имитацией FLOOD_WAIT и обрывов.
class InMemoryTelegramTransport implements TelegramTransport {
  InMemoryTelegramTransport({DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;
  final StreamController<TelegramIncomingUpdate> _updates =
      StreamController<TelegramIncomingUpdate>.broadcast();
  final List<String> _topics = <String>[];
  final Map<int, _StoredMessage> _messages = <int, _StoredMessage>{};
  final List<TelegramUploadCall> uploadCalls = <TelegramUploadCall>[];
  final List<({String topic, String text})> sendCalls =
      <({String topic, String text})>[];
  final List<({String topic, int messageId})> downloadCalls =
      <({String topic, int messageId})>[];
  final List<Duration> _floodWaitQueue = <Duration>[];
  int _nextMessageId = 1;
  int connectCalls = 0;
  int disconnectCalls = 0;
  int ensureTopicsCalls = 0;
  bool _connected = false;
  int _failUploadsRemaining = 0;
  int _failSendsRemaining = 0;
  int? _disconnectAfterOps;
  int _opsSinceSim = 0;
  bool _disposed = false;

  @override
  bool get isConnected => _connected;

  /// Имитирует FLOOD_WAIT для следующей сетевой операции.
  void simulateFloodWait(Duration wait) {
    _floodWaitQueue.add(wait);
  }

  /// Следующие [count] загрузок завершатся временной ошибкой.
  void failNextUploads(int count) {
    _failUploadsRemaining = count;
  }

  /// Следующие [count] отправок сообщений завершатся временной ошибкой.
  void failNextSends(int count) {
    _failSendsRemaining = count;
  }

  /// Имитирует обрыв соединения после [operations] успешных операций.
  void simulateDisconnectAfterOperations(int operations) {
    _disconnectAfterOps = operations;
    _opsSinceSim = 0;
  }

  void _guardConnected() {
    if (!_connected) {
      throw const TelegramTransportException(
        'Нет соединения с Telegram',
        transient: true,
      );
    }
    final limit = _disconnectAfterOps;
    if (limit != null && _opsSinceSim >= limit) {
      _disconnectAfterOps = null;
      _connected = false;
      throw const TelegramTransportException(
        'Соединение прервано',
        transient: true,
      );
    }
  }

  void _markOperation() {
    if (_disconnectAfterOps != null) {
      _opsSinceSim++;
    }
  }

  void _maybeFloodWait() {
    if (_floodWaitQueue.isNotEmpty) {
      throw TelegramFloodWaitException(_floodWaitQueue.removeAt(0));
    }
  }

  @override
  Future<void> connect(TelegramSessionData session) async {
    session.validate();
    connectCalls++;
    _connected = true;
    _opsSinceSim = 0;
  }

  @override
  Future<void> disconnect() async {
    disconnectCalls++;
    _connected = false;
  }

  @override
  Future<void> ensureForumTopics(List<String> topics) async {
    _guardConnected();
    ensureTopicsCalls++;
    for (final topic in topics) {
      if (!topic.startsWith('#') || topic.length < 2) {
        throw TelegramTransportException(
          'Некорректный топик: $topic',
          transient: false,
        );
      }
      if (!_topics.contains(topic)) {
        _topics.add(topic);
      }
    }
    _markOperation();
  }

  @override
  Future<List<String>> listTopics() async {
    _guardConnected();
    return List<String>.unmodifiable(_topics);
  }

  @override
  Future<void> joinTopic(String topic) async {
    _guardConnected();
    if (!_topics.contains(topic)) {
      _topics.add(topic);
    }
  }

  @override
  Future<TelegramTransportMessage> sendMessage({
    required String topic,
    required String text,
    int? replyToMessageId,
  }) async {
    _guardConnected();
    if (_failSendsRemaining > 0) {
      _failSendsRemaining--;
      throw const TelegramTransportException(
        'Временная ошибка отправки сообщения',
        transient: true,
      );
    }
    _maybeFloodWait();
    final id = _nextMessageId++;
    final nowMs = _clock().millisecondsSinceEpoch;
    final bytes = Uint8List.fromList(utf8.encode(text));
    _messages[id] = _StoredMessage(
      topic: topic,
      bytes: bytes,
      timestampMs: nowMs,
      isChunk: false,
      text: text,
    );
    sendCalls.add((topic: topic, text: text));
    _markOperation();
    return TelegramTransportMessage(
      messageId: id,
      topic: topic,
      timestampMs: nowMs,
    );
  }

  @override
  Future<TelegramTransportMessage> editMessage({
    required String topic,
    required int messageId,
    required String text,
  }) async {
    _guardConnected();
    final existing = _messages[messageId];
    if (existing == null) {
      throw TelegramTransportException(
        'Сообщение $messageId не найдено',
        transient: false,
      );
    }
    existing.text = text;
    existing.bytes = Uint8List.fromList(utf8.encode(text));
    existing.timestampMs = _clock().millisecondsSinceEpoch;
    _markOperation();
    return TelegramTransportMessage(
      messageId: messageId,
      topic: existing.topic,
      timestampMs: existing.timestampMs,
    );
  }

  @override
  Future<TelegramTransportMessage> uploadChunk({
    required String topic,
    required List<int> bytes,
    required int seq,
    String? assetId,
    int? chunkIndex,
    int? totalChunks,
  }) async {
    _guardConnected();
    if (_failUploadsRemaining > 0) {
      _failUploadsRemaining--;
      throw const TelegramTransportException(
        'Временная ошибка загрузки чанка',
        transient: true,
      );
    }
    _maybeFloodWait();
    final id = _nextMessageId++;
    final nowMs = _clock().millisecondsSinceEpoch;
    final data = Uint8List.fromList(bytes);
    _messages[id] = _StoredMessage(
      topic: topic,
      bytes: data,
      timestampMs: nowMs,
      isChunk: true,
      assetId: assetId,
      chunkIndex: chunkIndex,
      totalChunks: totalChunks,
      seq: seq,
    );
    uploadCalls.add(
      TelegramUploadCall(
        topic: topic,
        seq: seq,
        byteLength: data.length,
        assetId: assetId,
        chunkIndex: chunkIndex,
        totalChunks: totalChunks,
      ),
    );
    if (!_topics.contains(topic)) {
      _topics.add(topic);
    }
    _markOperation();
    return TelegramTransportMessage(
      messageId: id,
      topic: topic,
      timestampMs: nowMs,
    );
  }

  @override
  Future<Uint8List> downloadChunk({
    required String topic,
    required int messageId,
  }) async {
    _guardConnected();
    final stored = _messages[messageId];
    if (stored == null) {
      throw TelegramTransportException(
        'Сообщение $messageId не найдено',
        transient: false,
      );
    }
    downloadCalls.add((topic: topic, messageId: messageId));
    _markOperation();
    return Uint8List.fromList(stored.bytes);
  }

  @override
  Future<Uint8List> downloadChunkByAsset({
    required String topic,
    required String assetId,
    required int chunkIndex,
  }) async {
    for (final entry in _messages.entries) {
      final value = entry.value;
      if (value.isChunk &&
          value.topic == topic &&
          value.assetId == assetId &&
          value.chunkIndex == chunkIndex) {
        return downloadChunk(topic: topic, messageId: entry.key);
      }
    }
    throw TelegramTransportException(
      'Чанк $chunkIndex ассета $assetId не найден',
      transient: false,
    );
  }

  @override
  Stream<TelegramIncomingUpdate> get updates => _updates.stream;

  /// Отправляет входящее обновление в поток (loopback-имитация).
  TelegramIncomingUpdate pushIncoming({
    required String topic,
    required List<int> bytes,
    int? timestampMs,
    int? messageId,
  }) {
    final update = TelegramIncomingUpdate(
      messageId: messageId ?? _nextMessageId++,
      topic: topic,
      bytes: bytes,
      timestampMs: timestampMs ?? _clock().millisecondsSinceEpoch,
    );
    if (!_updates.isClosed) {
      _updates.add(update);
    }
    return update;
  }

  /// Возвращает сохранённые байты сообщения (для loopback-проверок).
  Uint8List? storedBytes(int messageId) {
    final stored = _messages[messageId];
    return stored == null ? null : Uint8List.fromList(stored.bytes);
  }

  /// Подменяет сохранённые байты (негативные тесты целостности).
  void replaceStoredBytes(int messageId, List<int> bytes) {
    final stored = _messages[messageId];
    if (stored != null) {
      stored.bytes = Uint8List.fromList(bytes);
    }
  }

  int? messageIdForChunk({
    required String topic,
    required String assetId,
    required int chunkIndex,
  }) {
    int? found;
    for (final entry in _messages.entries) {
      final value = entry.value;
      if (value.isChunk &&
          value.topic == topic &&
          value.assetId == assetId &&
          value.chunkIndex == chunkIndex) {
        found = entry.key;
      }
    }
    return found;
  }

  int get uploadCount => uploadCalls.length;

  @override
  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _connected = false;
    await _updates.close();
  }
}

// ---------------------------------------------------------------------------
// Конфигурация, статусы, события
// ---------------------------------------------------------------------------

/// Несекретная конфигурация моста (KV `v2TelegramConfig`).
class TelegramConfig {
  TelegramConfig({
    required this.chatId,
    this.chatTitle = '',
    this.chunkSizeBytes = TelegramChunker.defaultChunkSize,
    this.dailyLimitBytes = TelegramRateLimiter.defaultDailyLimitBytes,
    this.enabled = true,
    this.aiChatEnabled = true,
    this.controlHeartbeatMinutes = 15,
    this.topicsVerified = false,
    this.updatedAtMs = 0,
  });

  final String chatId;
  final String chatTitle;
  final int chunkSizeBytes;
  final int dailyLimitBytes;
  final bool enabled;
  final bool aiChatEnabled;
  final int controlHeartbeatMinutes;
  final bool topicsVerified;
  final int updatedAtMs;

  static const Set<String> _allowedKeys = <String>{
    'chatId',
    'chatTitle',
    'chunkSizeBytes',
    'dailyLimitBytes',
    'enabled',
    'aiChatEnabled',
    'controlHeartbeatMinutes',
    'topicsVerified',
    'updatedAtMs',
  };

  void validate() {
    if (chatId.trim().isEmpty || chatId.length > 128) {
      throw const FormatException('chatId должен быть непустым (до 128)');
    }
    if (chunkSizeBytes < 1 || chunkSizeBytes > TelegramChunker.maxChunkSize) {
      throw FormatException(
        'chunkSizeBytes должен быть в диапазоне 1..${TelegramChunker.maxChunkSize}',
      );
    }
    if (dailyLimitBytes <= 0) {
      throw const FormatException('dailyLimitBytes должен быть > 0');
    }
    if (controlHeartbeatMinutes < 1 || controlHeartbeatMinutes > 1440) {
      throw const FormatException(
        'controlHeartbeatMinutes должен быть в диапазоне 1..1440',
      );
    }
    if (updatedAtMs < 0) {
      throw const FormatException('updatedAtMs не может быть отрицательным');
    }
  }

  Map<String, Object?> toJson() {
    validate();
    return <String, Object?>{
      'chatId': chatId,
      'chatTitle': chatTitle,
      'chunkSizeBytes': chunkSizeBytes,
      'dailyLimitBytes': dailyLimitBytes,
      'enabled': enabled,
      'aiChatEnabled': aiChatEnabled,
      'controlHeartbeatMinutes': controlHeartbeatMinutes,
      'topicsVerified': topicsVerified,
      'updatedAtMs': updatedAtMs,
    };
  }

  String encode() => jsonEncode(toJson());

  factory TelegramConfig.fromJson(Map<String, Object?> json) {
    final unknown = json.keys.toSet().difference(_allowedKeys);
    if (unknown.isNotEmpty) {
      throw FormatException(
        'Неизвестные поля TelegramConfig: ${unknown.join(', ')}',
      );
    }
    final chatId = json['chatId'];
    if (chatId is! String) {
      throw const FormatException('chatId должен быть строкой');
    }
    final chatTitleRaw = json['chatTitle'];
    final chunkRaw = json['chunkSizeBytes'];
    final limitRaw = json['dailyLimitBytes'];
    final enabledRaw = json['enabled'];
    final aiRaw = json['aiChatEnabled'];
    final heartbeatRaw = json['controlHeartbeatMinutes'];
    final verifiedRaw = json['topicsVerified'];
    final updatedRaw = json['updatedAtMs'];
    if (chatTitleRaw != null && chatTitleRaw is! String) {
      throw const FormatException('chatTitle должен быть строкой');
    }
    if (chunkRaw != null && chunkRaw is! int) {
      throw const FormatException('chunkSizeBytes должен быть int');
    }
    if (limitRaw != null && limitRaw is! int) {
      throw const FormatException('dailyLimitBytes должен быть int');
    }
    if (enabledRaw != null && enabledRaw is! bool) {
      throw const FormatException('enabled должен быть bool');
    }
    if (aiRaw != null && aiRaw is! bool) {
      throw const FormatException('aiChatEnabled должен быть bool');
    }
    if (heartbeatRaw != null && heartbeatRaw is! int) {
      throw const FormatException('controlHeartbeatMinutes должен быть int');
    }
    if (verifiedRaw != null && verifiedRaw is! bool) {
      throw const FormatException('topicsVerified должен быть bool');
    }
    if (updatedRaw != null && updatedRaw is! int) {
      throw const FormatException('updatedAtMs должен быть int');
    }
    final config = TelegramConfig(
      chatId: chatId,
      chatTitle: chatTitleRaw is String ? chatTitleRaw : '',
      chunkSizeBytes: chunkRaw is int
          ? chunkRaw
          : TelegramChunker.defaultChunkSize,
      dailyLimitBytes: limitRaw is int
          ? limitRaw
          : TelegramRateLimiter.defaultDailyLimitBytes,
      enabled: enabledRaw is bool ? enabledRaw : true,
      aiChatEnabled: aiRaw is bool ? aiRaw : true,
      controlHeartbeatMinutes: heartbeatRaw is int ? heartbeatRaw : 15,
      topicsVerified: verifiedRaw is bool ? verifiedRaw : false,
      updatedAtMs: updatedRaw is int ? updatedRaw : 0,
    );
    config.validate();
    return config;
  }

  factory TelegramConfig.decode(String raw) {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) {
      throw const FormatException('TelegramConfig должен быть объектом');
    }
    return TelegramConfig.fromJson(Map<String, Object?>.from(decoded));
  }

  TelegramConfig copyWith({
    String? chatId,
    String? chatTitle,
    int? chunkSizeBytes,
    int? dailyLimitBytes,
    bool? enabled,
    bool? aiChatEnabled,
    int? controlHeartbeatMinutes,
    bool? topicsVerified,
    int? updatedAtMs,
  }) {
    return TelegramConfig(
      chatId: chatId ?? this.chatId,
      chatTitle: chatTitle ?? this.chatTitle,
      chunkSizeBytes: chunkSizeBytes ?? this.chunkSizeBytes,
      dailyLimitBytes: dailyLimitBytes ?? this.dailyLimitBytes,
      enabled: enabled ?? this.enabled,
      aiChatEnabled: aiChatEnabled ?? this.aiChatEnabled,
      controlHeartbeatMinutes:
          controlHeartbeatMinutes ?? this.controlHeartbeatMinutes,
      topicsVerified: topicsVerified ?? this.topicsVerified,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
    );
  }
}

class TelegramBridgeStatus {
  const TelegramBridgeStatus({
    required this.consentGranted,
    required this.hasConfig,
    required this.keysConfigured,
    required this.sessionAvailable,
    required this.connected,
    required this.topicsVerified,
    required this.pendingUploads,
    required this.failedUploads,
    required this.completedUploads,
    this.lastError,
  });

  final bool consentGranted;
  final bool hasConfig;
  final bool keysConfigured;
  final bool sessionAvailable;
  final bool connected;
  final bool topicsVerified;
  final int pendingUploads;
  final int failedUploads;
  final int completedUploads;
  final String? lastError;

  Map<String, Object?> toJson() => <String, Object?>{
    'consentGranted': consentGranted,
    'hasConfig': hasConfig,
    'keysConfigured': keysConfigured,
    'sessionAvailable': sessionAvailable,
    'connected': connected,
    'topicsVerified': topicsVerified,
    'pendingUploads': pendingUploads,
    'failedUploads': failedUploads,
    'completedUploads': completedUploads,
    if (lastError != null) 'lastError': lastError,
  };
}

class TelegramPreflightReport {
  const TelegramPreflightReport({
    required this.ready,
    required this.consentGranted,
    required this.configValid,
    required this.keysAvailable,
    required this.sessionAvailable,
    required this.connected,
    required this.topicsVerified,
    required this.chunkSizeValid,
    required this.dailyLimitValid,
    this.chunkSizeBytes,
    this.dailyLimitBytes,
    this.issues = const <String>[],
  });

  final bool ready;
  final bool consentGranted;
  final bool configValid;
  final bool keysAvailable;
  final bool sessionAvailable;
  final bool connected;
  final bool topicsVerified;
  final bool chunkSizeValid;
  final bool dailyLimitValid;
  final int? chunkSizeBytes;
  final int? dailyLimitBytes;
  final List<String> issues;

  Map<String, Object?> toJson() => <String, Object?>{
    'ready': ready,
    'consentGranted': consentGranted,
    'configValid': configValid,
    'keysAvailable': keysAvailable,
    'sessionAvailable': sessionAvailable,
    'connected': connected,
    'topicsVerified': topicsVerified,
    'chunkSizeValid': chunkSizeValid,
    'dailyLimitValid': dailyLimitValid,
    'chunkSizeBytes': chunkSizeBytes,
    'dailyLimitBytes': dailyLimitBytes,
    'issues': issues,
  };
}

class TelegramQueueRunResult {
  const TelegramQueueRunResult({
    required this.processed,
    required this.completed,
    required this.failed,
    required this.skipped,
    required this.queued,
    this.errors = const <String>[],
  });

  final int processed;
  final int completed;
  final int failed;
  final int skipped;
  final int queued;
  final List<String> errors;

  Map<String, Object?> toJson() => <String, Object?>{
    'processed': processed,
    'completed': completed,
    'failed': failed,
    'skipped': skipped,
    'queued': queued,
    'errors': errors,
  };
}

class TelegramDownloadedChunk {
  TelegramDownloadedChunk({
    required this.topic,
    required this.messageId,
    required List<int> plaintext,
    required this.blake3Hex,
  }) : plaintext = Uint8List.fromList(plaintext);

  final String topic;
  final int messageId;
  final Uint8List plaintext;
  final String blake3Hex;
}

class TelegramSendReceipt {
  const TelegramSendReceipt({
    required this.messageId,
    required this.topic,
    required this.seq,
  });

  final int messageId;
  final String topic;
  final int seq;
}

class TelegramTransferProgress {
  const TelegramTransferProgress({
    required this.topic,
    required this.chunkIndex,
    required this.totalChunks,
    required this.bytes,
    required this.attempt,
    required this.status,
    this.assetId,
    this.error,
  });

  final String topic;
  final int chunkIndex;
  final int totalChunks;
  final int bytes;
  final int attempt;
  final String status;
  final String? assetId;
  final String? error;

  Map<String, Object?> toJson() => <String, Object?>{
    'topic': topic,
    'chunkIndex': chunkIndex,
    'totalChunks': totalChunks,
    'bytes': bytes,
    'attempt': attempt,
    'status': status,
    if (assetId != null) 'assetId': assetId,
    if (error != null) 'error': error,
  };
}

class TelegramInboundEvent {
  TelegramInboundEvent({
    required this.messageId,
    required this.topic,
    required this.type,
    required this.seq,
    required List<int> bytes,
    required this.timestampMs,
    this.assetId,
    this.chunkIndex,
    this.totalChunks,
    this.blake3Hash,
    this.packet,
  }) : bytes = Uint8List.fromList(bytes);

  final int messageId;
  final String topic;
  final TelegramMessageType type;
  final int seq;
  final Uint8List bytes;
  final int timestampMs;
  final String? assetId;
  final int? chunkIndex;
  final int? totalChunks;
  final String? blake3Hash;
  final TelegramPacket? packet;
}

class TelegramInboundResult {
  const TelegramInboundResult._({
    required this.accepted,
    this.event,
    this.reason,
    this.rejection,
  });

  const TelegramInboundResult.accepted(TelegramInboundEvent event)
    : this._(accepted: true, event: event);

  const TelegramInboundResult.rejected(
    String reason,
    ReplayRejection? rejection,
  ) : this._(accepted: false, reason: reason, rejection: rejection);

  final bool accepted;
  final TelegramInboundEvent? event;
  final String? reason;
  final ReplayRejection? rejection;
}

class TelegramControlStatus {
  const TelegramControlStatus({
    required this.kind,
    required this.payload,
    required this.timestampMs,
    this.batteryPercent,
    this.queueDepth,
  });

  final String kind;
  final Map<String, Object?> payload;
  final int timestampMs;
  final int? batteryPercent;
  final int? queueDepth;
}

class TelegramOnDemandRequest {
  const TelegramOnDemandRequest({
    required this.assetId,
    required this.timestampMs,
    this.reason,
    this.messageId,
  });

  final String assetId;
  final int timestampMs;
  final String? reason;
  final int? messageId;
}

class TelegramAiChatMessage {
  const TelegramAiChatMessage({
    required this.text,
    required this.direction,
    required this.timestampMs,
    this.messageId,
  });

  final String text;
  final String direction;
  final int timestampMs;
  final String? messageId;
}

// ---------------------------------------------------------------------------
// TelegramBridgeService
// ---------------------------------------------------------------------------

/// E2EE Telegram-мост: согласие, ключи/сессия в SecretStore, очередь и
/// фоновые операции по 5 топикам.
class TelegramBridgeService {
  TelegramBridgeService({
    required AppDatabase db,
    required SecretStore secretStore,
    required TelegramTransport transport,
    DateTime Function()? clock,
    Random? random,
    TelegramSessionStore? sessionStore,
    TelegramRateLimiter? rateLimiter,
    TelegramEnvelopeCodec? envelopeCodec,
    int maxAttempts = 5,
    Future<void> Function(Duration)? sleep,
    this.onLog,
  }) : _db = db,
       _transport = transport,
       _clock = clock ?? DateTime.now,
       _random = random ?? Random.secure(),
       _maxAttempts = maxAttempts < 1 ? 1 : maxAttempts,
       _sleepFn = sleep,
       _envelopeCodec = envelopeCodec ?? TelegramEnvelopeCodec(random: random) {
    _sessionStore =
        sessionStore ??
        TelegramSessionStore(
          secretStore: secretStore,
          clock: _clock,
          random: _random,
        );
    _limiter =
        rateLimiter ??
        TelegramRateLimiter(
          readKv: (key) => _db.getKv(key),
          writeKv: (key, value) => _db.setKv(key, value),
          clock: _clock,
          bucketCapacity: 100,
          refillPerSecond: 50,
        );
    _replayGuard = ReplayGuard(clock: _clock);
  }

  static const String outSeqKvKey = 'v2_telegram_out_seq_v1';
  static const String statusUpload = 'upload';

  final AppDatabase _db;
  final TelegramTransport _transport;
  final DateTime Function() _clock;
  final Random _random;
  final int _maxAttempts;
  final Future<void> Function(Duration)? _sleepFn;
  final TelegramEnvelopeCodec _envelopeCodec;
  final void Function(String message)? onLog;

  late final TelegramSessionStore _sessionStore;
  late final TelegramRateLimiter _limiter;
  late final ReplayGuard _replayGuard;

  final StreamController<TelegramBridgeStatus> _statusController =
      StreamController<TelegramBridgeStatus>.broadcast();
  final StreamController<TelegramTransferProgress> _progressController =
      StreamController<TelegramTransferProgress>.broadcast();
  final StreamController<TelegramInboundEvent> _inboundController =
      StreamController<TelegramInboundEvent>.broadcast();
  final StreamController<TelegramControlStatus> _controlController =
      StreamController<TelegramControlStatus>.broadcast();
  final StreamController<TelegramOnDemandRequest> _onDemandController =
      StreamController<TelegramOnDemandRequest>.broadcast();
  final StreamController<TelegramAiChatMessage> _aiChatController =
      StreamController<TelegramAiChatMessage>.broadcast();

  final Map<String, Uint8List> _pendingUploads = <String, Uint8List>{};
  final Map<String, int> _uploadedMessageIds = <String, int>{};
  final List<String> _logs = <String>[];
  Future<void> _seqChain = Future<void>.value();
  StreamSubscription<TelegramIncomingUpdate>? _updatesSub;
  int _auditCounter = 0;
  String? _lastError;
  bool _disposed = false;

  TelegramSessionStore get sessionStore => _sessionStore;
  TelegramRateLimiter get rateLimiter => _limiter;
  ReplayGuard get replayGuard => _replayGuard;
  List<String> get logs => List<String>.unmodifiable(_logs);

  Stream<TelegramBridgeStatus> get statusStream => _statusController.stream;
  Stream<TelegramTransferProgress> get progressStream =>
      _progressController.stream;
  Stream<TelegramInboundEvent> get inboundStream => _inboundController.stream;
  Stream<TelegramControlStatus> get controlStream => _controlController.stream;
  Stream<TelegramOnDemandRequest> get onDemandStream =>
      _onDemandController.stream;
  Stream<TelegramAiChatMessage> get aiChatStream => _aiChatController.stream;

  void _log(String message) {
    _logs.add(message);
    if (_logs.length > 300) {
      _logs.removeAt(0);
    }
    onLog?.call(message);
  }

  String _safeError(Object error) {
    if (error is TelegramFloodWaitException) {
      return 'FLOOD_WAIT ${error.wait.inSeconds} с';
    }
    if (error is TelegramQuotaExceededException) {
      return 'Превышен суточный лимит Telegram';
    }
    if (error is TelegramTokenBucketException) {
      return 'Локальный rate-limit';
    }
    if (error is TelegramTransportException) {
      return error.message.length > 160
          ? '${error.message.substring(0, 160)}…'
          : error.message;
    }
    if (error is TelegramConsentRequiredException) {
      return error.message;
    }
    if (error is TelegramBlake3MismatchException) {
      return 'Ошибка целостности BLAKE3';
    }
    if (error is TelegramDecryptException) {
      return error.message;
    }
    final text = '$error';
    return text.length > 160 ? '${text.substring(0, 160)}…' : text;
  }

  Future<void> _sleep(Duration duration) {
    final sleepFn = _sleepFn;
    if (sleepFn != null) {
      return sleepFn(duration);
    }
    if (duration <= Duration.zero) {
      return Future<void>.value();
    }
    return Future<void>.delayed(duration);
  }

  Future<void> _audit({
    required String action,
    required String decision,
    required String reason,
    String summary = '',
  }) async {
    final nowMs = _clock().millisecondsSinceEpoch;
    _auditCounter++;
    try {
      await _db
          .into(_db.privacyAuditEntries)
          .insert(
            PrivacyAuditEntriesCompanion.insert(
              id: 'tg_${nowMs}_$_auditCounter',
              timestampMs: nowMs,
              action: action,
              providerId: const Value<String?>('telegram'),
              decision: decision,
              reason: Value<String>(reason),
              redactedSummary: Value<String>(summary),
            ),
          );
    } catch (_) {
      // Аудит не должен ломать основной сценарий.
    }
  }

  // -------------------------------------------------------------------------
  // Согласие, конфиг, ключи, сессия
  // -------------------------------------------------------------------------

  Future<bool> hasConsent() async =>
      (await _db.getKv(KvKeys.v2TelegramConsent)) == 'true';

  Future<void> acceptConsent() async {
    await _db.setKv(KvKeys.v2TelegramConsent, 'true');
    await _audit(
      action: 'telegram.consent',
      decision: 'ALLOW',
      reason: 'Пользователь дал явное согласие на Telegram-мост',
    );
    _log('Согласие на Telegram-мост подтверждено');
    await emitStatus();
  }

  Future<void> revokeConsent() async {
    await _db.removeKv(KvKeys.v2TelegramConsent);
    await _audit(
      action: 'telegram.consent',
      decision: 'REVOKE',
      reason: 'Согласие на Telegram-мост отозвано',
    );
    try {
      await _transport.disconnect();
    } catch (_) {
      // Транспорт может быть уже отключён.
    }
    _log('Согласие на Telegram-мост отозвано');
    await emitStatus();
  }

  Future<void> _requireConsent({String action = 'telegram.operation'}) async {
    if (await hasConsent()) {
      return;
    }
    await _audit(
      action: action,
      decision: 'DENY',
      reason: 'Нет явного согласия на Telegram-мост',
    );
    throw const TelegramConsentRequiredException();
  }

  Future<TelegramConfig?> loadConfig() async {
    final raw = await _db.getKv(KvKeys.v2TelegramConfig);
    if (raw == null || raw.isEmpty) {
      return null;
    }
    try {
      return TelegramConfig.decode(raw);
    } catch (_) {
      _log('Повреждённая конфигурация Telegram — игнорируется');
      return null;
    }
  }

  Future<void> saveConfig(TelegramConfig config) async {
    config.validate();
    final saved = config.copyWith(
      updatedAtMs: config.updatedAtMs > 0
          ? config.updatedAtMs
          : _clock().millisecondsSinceEpoch,
    );
    await _db.setKv(KvKeys.v2TelegramConfig, saved.encode());
    _log(
      'Конфигурация Telegram сохранена: чат ${saved.chatId}, чанк '
      '${saved.chunkSizeBytes} байт, лимит ${saved.dailyLimitBytes} байт/сутки',
    );
    await emitStatus();
  }

  Future<void> configureKeysFromMnemonic(
    String phrase, {
    String passphrase = '',
  }) async {
    await _sessionStore.configureFromMnemonic(phrase, passphrase: passphrase);
    _log('Ключи Telegram настроены из BIP-39 мнемоники (слова не логируются)');
    await emitStatus();
  }

  Future<void> configureKeysFromMasterSecret(List<int> masterSecret) async {
    await _sessionStore.configureFromMasterSecret(masterSecret);
    _log('Ключи Telegram настроены из мастер-секрета');
    await emitStatus();
  }

  Future<void> saveSession(TelegramSessionData session) async {
    await _sessionStore.saveSession(session);
    _log('MTProto-сессия сохранена в SecretStore');
    await emitStatus();
  }

  Future<bool> _keysAvailable() async {
    try {
      if (!await _sessionStore.isConfigured) {
        return false;
      }
      final keys = await _sessionStore.deriveKeys();
      keys.zeroize();
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> _sessionAvailable() async {
    try {
      return await _sessionStore.readSession() != null;
    } catch (_) {
      return false;
    }
  }

  Future<void> connect() async {
    await _requireConsent(action: 'telegram.connect');
    final session = await _sessionStore.readSession();
    if (session == null) {
      throw const TelegramSessionMissingException();
    }
    await _transport.connect(session);
    _log('Транспорт Telegram подключён');
    await emitStatus();
  }

  Future<void> _ensureConnected() async {
    if (_transport.isConnected) {
      return;
    }
    final session = await _sessionStore.readSession();
    if (session == null) {
      throw const TelegramSessionMissingException();
    }
    await _transport.connect(session);
  }

  Future<void> _reconnect() async {
    final session = await _sessionStore.readSession();
    if (session == null) {
      throw const TelegramSessionMissingException();
    }
    await _transport.connect(session);
  }

  Future<void> disconnect() async {
    await _transport.disconnect();
    _log('Транспорт Telegram отключён');
    await emitStatus();
  }

  Future<TelegramPreflightReport> preflight() async {
    final consent = await hasConsent();
    final config = await loadConfig();
    final keys = await _keysAvailable();
    final sessionAvailable = keys && await _sessionAvailable();
    final issues = <String>[];
    var configValid = config != null;
    if (config == null) {
      issues.add('Конфигурация Telegram не задана');
    } else {
      try {
        config.validate();
      } catch (error) {
        configValid = false;
        issues.add('Некорректная конфигурация: ${_safeError(error)}');
      }
    }
    if (!consent) {
      issues.add('Нет согласия на Telegram-мост');
    }
    if (!keys) {
      issues.add('Ключи Telegram не настроены');
    }
    if (!sessionAvailable) {
      issues.add('MTProto-сессия не сохранена');
    }
    final chunkSizeValid =
        config != null &&
        config.chunkSizeBytes >= 1 &&
        config.chunkSizeBytes <= TelegramChunker.maxChunkSize;
    final dailyLimitValid = config != null && config.dailyLimitBytes > 0;
    if (config != null && !chunkSizeValid) {
      issues.add('Некорректный размер чанка');
    }
    if (config != null && !dailyLimitValid) {
      issues.add('Некорректный суточный лимит');
    }
    final connected = _transport.isConnected;
    if (consent && !connected) {
      issues.add('Транспорт не подключён');
    }
    final ready =
        consent &&
        configValid &&
        keys &&
        sessionAvailable &&
        chunkSizeValid &&
        dailyLimitValid;
    return TelegramPreflightReport(
      ready: ready,
      consentGranted: consent,
      configValid: configValid,
      keysAvailable: keys,
      sessionAvailable: sessionAvailable,
      connected: connected,
      topicsVerified: config?.topicsVerified ?? false,
      chunkSizeValid: chunkSizeValid,
      dailyLimitValid: dailyLimitValid,
      chunkSizeBytes: config?.chunkSizeBytes,
      dailyLimitBytes: config?.dailyLimitBytes,
      issues: List<String>.unmodifiable(issues),
    );
  }

  Future<TelegramBridgeStatus> currentStatus() async {
    final consent = await hasConsent();
    final config = await loadConfig();
    final keys = await _keysAvailable();
    final sessionAvailable = keys && await _sessionAvailable();
    final rows = await _db.select(_db.syncQueueTg).get();
    var pending = 0;
    var failed = 0;
    var completed = 0;
    for (final row in rows) {
      switch (row.status) {
        case 'PENDING':
        case 'UPLOADING':
          pending++;
        case 'FAILED':
          failed++;
        case 'COMPLETED':
          completed++;
      }
    }
    return TelegramBridgeStatus(
      consentGranted: consent,
      hasConfig: config != null,
      keysConfigured: keys,
      sessionAvailable: sessionAvailable,
      connected: _transport.isConnected,
      topicsVerified: config?.topicsVerified ?? false,
      pendingUploads: pending,
      failedUploads: failed,
      completedUploads: completed,
      lastError: _lastError,
    );
  }

  Future<void> emitStatus() async {
    if (_disposed) {
      return;
    }
    final status = await currentStatus();
    if (!_statusController.isClosed) {
      _statusController.add(status);
    }
  }

  Future<void> _emitProgress(TelegramTransferProgress progress) async {
    if (!_disposed && !_progressController.isClosed) {
      _progressController.add(progress);
    }
  }

  // -------------------------------------------------------------------------
  // 5 топиков
  // -------------------------------------------------------------------------

  Future<void> ensureForumTopics() async {
    await _requireConsent(action: 'telegram.topics');
    await _ensureConnected();
    await _runWithRetries(
      () => _transport.ensureForumTopics(TelegramTopic.wireNames),
      operation: 'ensureForumTopics',
    );
    final topics = await _runWithRetries(
      _transport.listTopics,
      operation: 'listTopics',
    );
    final missing = TelegramTopic.wireNames
        .where((topic) => !topics.contains(topic))
        .toList();
    if (missing.isNotEmpty) {
      throw TelegramTransportException(
        'Не все топики созданы: ${missing.join(', ')}',
        transient: false,
      );
    }
    final config = await loadConfig();
    if (config != null && !config.topicsVerified) {
      await saveConfig(config.copyWith(topicsVerified: true));
    }
    _log('Проверены 5 топиков Telegram: ${TelegramTopic.wireNames.join(', ')}');
    await emitStatus();
  }

  Future<void> joinTopic(TelegramTopic topic) async {
    await _requireConsent(action: 'telegram.join');
    await _ensureConnected();
    await _runWithRetries(
      () => _transport.joinTopic(topic.wireName),
      operation: 'joinTopic',
    );
    _log('Присоединение к топику ${topic.wireName} выполнено');
  }

  Future<void> ensureTopic(TelegramTopic topic) => joinTopic(topic);

  // -------------------------------------------------------------------------
  // Сетевые обёртки / anti-replay / rate limit
  // -------------------------------------------------------------------------

  Future<T> _runWithRetries<T>(
    Future<T> Function() action, {
    required String operation,
  }) async {
    var attempt = 0;
    while (true) {
      attempt++;
      try {
        if (!_limiter.tryConsumeToken(now: _clock())) {
          throw TelegramTokenBucketException(_limiter.tokenWait(now: _clock()));
        }
        return await action();
      } on TelegramFloodWaitException catch (error) {
        _limiter.registerFloodWait(error.wait, now: _clock());
        final delay = _limiter.nextRetryDelay(
          attempt,
          floodWait: error.wait,
          now: _clock(),
        );
        _log(
          '$operation: FLOOD_WAIT ${error.wait.inSeconds} с, backoff '
          '${delay.inMilliseconds} мс (попытка $attempt)',
        );
        if (attempt >= _maxAttempts) {
          _lastError = 'FLOOD_WAIT ${error.wait.inSeconds} с';
          rethrow;
        }
        await _sleep(delay);
      } on TelegramTokenBucketException catch (error) {
        final delay = _limiter.nextRetryDelay(
          attempt,
          floodWait: error.retryAfter,
          now: _clock(),
        );
        if (attempt >= _maxAttempts) {
          rethrow;
        }
        await _sleep(delay);
      } on TelegramTransportException catch (error) {
        if (!error.transient || attempt >= _maxAttempts) {
          _lastError = _safeError(error);
          rethrow;
        }
        final delay = _limiter.retryBackoff(attempt);
        _log(
          '$operation: временная ошибка (${error.message}), повтор через '
          '${delay.inMilliseconds} мс',
        );
        await _sleep(delay);
        try {
          await _reconnect();
        } catch (_) {
          // Повторная попытка подключения произойдёт на следующем шаге.
        }
      }
    }
  }

  Future<int> _nextSeq() {
    final completer = Completer<int>();
    _seqChain = _seqChain.then((_) async {
      try {
        final raw = await _db.getKv(outSeqKvKey);
        final current = int.tryParse(raw ?? '') ?? 0;
        final next = current + 1;
        await _db.setKv(outSeqKvKey, '$next');
        completer.complete(next);
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }

  Uint8List _extractEnvelopeBytes(List<int> raw) {
    if (raw.length >= 4 &&
        raw[0] == TelegramEnvelope.magic[0] &&
        raw[1] == TelegramEnvelope.magic[1] &&
        raw[2] == TelegramEnvelope.magic[2] &&
        raw[3] == TelegramEnvelope.magic[3]) {
      return Uint8List.fromList(raw);
    }
    try {
      final text = utf8.decode(raw).trim();
      final decoded = Uint8List.fromList(base64Decode(text));
      if (decoded.length >= 4 && decoded[0] == TelegramEnvelope.magic[0]) {
        return decoded;
      }
    } catch (_) {
      // Ниже вернём единое исключение.
    }
    throw const TelegramDecryptException(
      'Входящие данные не являются конвертом Telegram',
    );
  }

  // -------------------------------------------------------------------------
  // Пакеты (control, ai_chat, on_demand, index_sync)
  // -------------------------------------------------------------------------

  Future<TelegramSendReceipt> _sendPacket({
    required TelegramTopic topic,
    required TelegramMessageType type,
    Map<String, Object?> payload = const <String, Object?>{},
    String? assetId,
  }) async {
    final keys = await _sessionStore.deriveKeys();
    try {
      final packet = TelegramPacket(
        type: type,
        sentAtMs: _clock().millisecondsSinceEpoch,
        assetId: assetId,
        payload: payload,
      );
      packet.validate();
      final seq = await _nextSeq();
      final envelope = await _envelopeCodec.encrypt(
        plaintext: utf8.encode(packet.encode()),
        key: keys.keyForTopic(topic.wireName),
        seq: seq,
        topic: topic.wireName,
        context: 'packet',
      );
      final reservation = await _limiter.reserveDailyBytes(
        envelope.length,
        now: _clock(),
      );
      try {
        final text = base64Encode(envelope);
        final message = await _runWithRetries(
          () => _transport.sendMessage(topic: topic.wireName, text: text),
          operation: 'send:${type.wireName}',
        );
        await _limiter.commitDailyReservation(
          reservation.id,
          actualBytes: envelope.length,
          now: _clock(),
        );
        _log(
          'Отправлен пакет ${type.wireName} в ${topic.wireName} '
          '(${envelope.length} байт, seq=$seq)',
        );
        return TelegramSendReceipt(
          messageId: message.messageId,
          topic: topic.wireName,
          seq: seq,
        );
      } catch (_) {
        await _limiter.refundDailyReservation(reservation.id, now: _clock());
        rethrow;
      }
    } finally {
      keys.zeroize();
    }
  }

  Future<TelegramSendReceipt> sendControl({
    required String kind,
    Map<String, Object?> payload = const <String, Object?>{},
  }) async {
    await _requireConsent(action: 'telegram.control');
    await _ensureConnected();
    return _sendPacket(
      topic: TelegramTopic.control,
      type: TelegramMessageType.control,
      payload: <String, Object?>{'kind': kind, ...payload},
    );
  }

  Future<TelegramSendReceipt> sendHeartbeat({
    int? batteryPercent,
    int? queueDepth,
  }) => sendControl(
    kind: 'heartbeat',
    payload: <String, Object?>{
      'batteryPercent': ?batteryPercent,
      'queueDepth': ?queueDepth,
      'sentAtMs': _clock().millisecondsSinceEpoch,
    },
  );

  Future<TelegramSendReceipt> sendBatteryStatus({
    required int? batteryPercent,
    bool? onAcPower,
  }) => sendControl(
    kind: 'battery',
    payload: <String, Object?>{
      'batteryPercent': ?batteryPercent,
      'onAcPower': ?onAcPower,
    },
  );

  Future<TelegramSendReceipt> requestOnDemand(
    String assetId, {
    String? reason,
  }) async {
    if (assetId.trim().isEmpty) {
      throw ArgumentError.value(assetId, 'assetId', 'не может быть пустым');
    }
    await _requireConsent(action: 'telegram.on_demand');
    await _ensureConnected();
    return _sendPacket(
      topic: TelegramTopic.onDemand,
      type: TelegramMessageType.onDemandRequest,
      assetId: assetId,
      payload: <String, Object?>{'reason': ?reason},
    );
  }

  Future<TelegramSendReceipt> sendIndexSnapshot({
    required String snapshotId,
    String? blake3,
    int? itemCount,
    Map<String, Object?> extra = const <String, Object?>{},
  }) async {
    if (snapshotId.trim().isEmpty) {
      throw ArgumentError.value(snapshotId, 'snapshotId');
    }
    await _requireConsent(action: 'telegram.index_sync');
    await _ensureConnected();
    return _sendPacket(
      topic: TelegramTopic.indexSync,
      type: TelegramMessageType.indexSnapshot,
      payload: <String, Object?>{
        'snapshotId': snapshotId,
        'blake3': ?blake3,
        'itemCount': ?itemCount,
        ...extra,
      },
    );
  }

  Future<TelegramSendReceipt> sendAiChatMessage(
    String text, {
    String? messageId,
    String direction = 'out',
  }) async {
    await _requireConsent(action: 'telegram.ai_chat');
    await _ensureConnected();
    return _sendPacket(
      topic: TelegramTopic.aiChat,
      type: TelegramMessageType.aiChat,
      payload: <String, Object?>{
        'text': text,
        'direction': direction,
        'messageId': ?messageId,
        'sentAtMs': _clock().millisecondsSinceEpoch,
      },
    );
  }

  // -------------------------------------------------------------------------
  // Очередь sync_queue_tg и загрузка/скачивание чанков
  // -------------------------------------------------------------------------

  Future<List<SyncQueueTgRow>> _loadQueueRows() async {
    final rows = await _db.select(_db.syncQueueTg).get();
    rows.sort((a, b) {
      final byCreated = a.createdAtMs.compareTo(b.createdAtMs);
      if (byCreated != 0) {
        return byCreated;
      }
      return a.chunkIndex.compareTo(b.chunkIndex);
    });
    return rows;
  }

  Future<List<SyncQueueTgRow>> queueRows({TelegramTopic? topic}) async {
    final rows = await _loadQueueRows();
    if (topic != null) {
      return rows.where((row) => row.topic == topic.wireName).toList();
    }
    return rows;
  }

  Stream<List<SyncQueueTgRow>> watchQueue({TelegramTopic? topic}) {
    return _db.select(_db.syncQueueTg).watch().map((rows) {
      final list =
          rows.where((row) {
            if (topic != null && row.topic != topic.wireName) {
              return false;
            }
            return true;
          }).toList()..sort((a, b) {
            final byCreated = a.createdAtMs.compareTo(b.createdAtMs);
            if (byCreated != 0) {
              return byCreated;
            }
            return a.chunkIndex.compareTo(b.chunkIndex);
          });
      return List<SyncQueueTgRow>.unmodifiable(list);
    });
  }

  String queueRowId(TelegramTopic topic, String assetId, int chunkIndex) =>
      '${topic.wireName}|$assetId|$chunkIndex';

  int? uploadedMessageId({
    required TelegramTopic topic,
    required String assetId,
    int chunkIndex = 0,
  }) => _uploadedMessageIds['${topic.wireName}|$assetId|$chunkIndex'];

  Future<TelegramConfig> _effectiveConfig() async {
    final config = await loadConfig();
    if (config != null) {
      return config;
    }
    return TelegramConfig(chatId: 'unconfigured');
  }

  /// Ставит чанки файла в очередь (идемпотентно по payloadBlake3).
  ///
  /// Сетевых вызовов не выполняет; для отправки вызовите [processUploadQueue].
  Future<List<SyncQueueTgRow>> enqueueUpload({
    TelegramTopic topic = TelegramTopic.inboxMedia,
    required String assetId,
    required List<int> data,
  }) async {
    if (assetId.trim().isEmpty) {
      throw ArgumentError.value(assetId, 'assetId', 'не может быть пустым');
    }
    final config = await _effectiveConfig();
    final chunker = TelegramChunker(chunkSize: config.chunkSizeBytes);
    final chunks = data.isEmpty
        ? <Uint8List>[Uint8List(0)]
        : chunker.split(data);
    final totalChunks = chunks.length;
    final nowMs = _clock().millisecondsSinceEpoch;
    final existingRows = await _loadQueueRows();
    final existingById = <String, SyncQueueTgRow>{
      for (final row in existingRows) row.id: row,
    };

    for (var index = 0; index < totalChunks; index++) {
      final chunk = chunks[index];
      final hash = blake3Hex(chunk);
      final rowId = queueRowId(topic, assetId, index);
      final existing = existingById[rowId];
      if (existing != null &&
          existing.direction == statusUpload &&
          existing.payloadBlake3 == hash &&
          existing.status == 'COMPLETED') {
        // Идемпотентность: этот чанк уже успешно загружен.
        continue;
      }
      if (existing != null && existing.payloadBlake3 == hash) {
        // Чанк уже в очереди/FAILED — переиспользуем строку.
        _pendingUploads[rowId] = Uint8List.fromList(chunk);
        continue;
      }
      if (existing != null) {
        await (_db.update(
          _db.syncQueueTg,
        )..where((t) => t.id.equals(rowId))).write(
          SyncQueueTgCompanion(
            assetId: Value<String?>(assetId),
            chunkIndex: Value<int>(index),
            totalChunks: Value<int>(totalChunks),
            topic: Value<String>(topic.wireName),
            direction: const Value<String>(statusUpload),
            status: const Value<String>('PENDING'),
            retryCount: const Value<int>(0),
            lastError: const Value<String?>(null),
            payloadBlake3: Value<String?>(hash),
            byteSize: Value<int>(chunk.length),
            updatedAtMs: Value<int>(nowMs),
            completedAtMs: const Value<int?>(null),
          ),
        );
      } else {
        await _db
            .into(_db.syncQueueTg)
            .insert(
              SyncQueueTgCompanion(
                id: Value<String>(rowId),
                assetId: Value<String?>(assetId),
                chunkIndex: Value<int>(index),
                totalChunks: Value<int>(totalChunks),
                topic: Value<String>(topic.wireName),
                direction: const Value<String>(statusUpload),
                status: const Value<String>('PENDING'),
                retryCount: const Value<int>(0),
                lastError: const Value<String?>(null),
                payloadBlake3: Value<String?>(hash),
                byteSize: Value<int>(chunk.length),
                createdAtMs: Value<int>(nowMs),
                updatedAtMs: Value<int>(nowMs),
                completedAtMs: const Value<int?>(null),
              ),
            );
      }
      _pendingUploads[rowId] = Uint8List.fromList(chunk);
    }
    return queueRows(topic: topic);
  }

  /// Загружает файл в топик: ставит чанки в очередь и прогоняет очередь.
  Future<TelegramQueueRunResult> uploadFile({
    TelegramTopic topic = TelegramTopic.inboxMedia,
    required String assetId,
    required List<int> data,
    Future<Uint8List> Function(SyncQueueTgRow row)? chunkResolver,
  }) async {
    await _requireConsent(action: 'telegram.upload');
    final rows = await enqueueUpload(
      topic: topic,
      assetId: assetId,
      data: data,
    );
    final pending = rows
        .where(
          (row) => row.topic == topic.wireName && row.status != 'COMPLETED',
        )
        .length;
    if (pending == 0) {
      return TelegramQueueRunResult(
        processed: 0,
        completed: 0,
        failed: 0,
        skipped: 0,
        queued: rows.length,
      );
    }
    return processUploadQueue(chunkResolver: chunkResolver);
  }

  Future<void> _updateQueueRow(
    String id, {
    String? status,
    int? retryCount,
    String? lastError,
    bool clearError = false,
    int? updatedAtMs,
    int? completedAtMs,
    bool clearCompletedAt = false,
  }) async {
    final companion = SyncQueueTgCompanion(
      status: status == null ? const Value.absent() : Value<String>(status),
      retryCount: retryCount == null
          ? const Value.absent()
          : Value<int>(retryCount),
      lastError: clearError
          ? const Value<String?>(null)
          : (lastError == null
                ? const Value.absent()
                : Value<String?>(lastError)),
      updatedAtMs: updatedAtMs == null
          ? const Value.absent()
          : Value<int>(updatedAtMs),
      completedAtMs: clearCompletedAt
          ? const Value<int?>(null)
          : (completedAtMs == null
                ? const Value.absent()
                : Value<int?>(completedAtMs)),
    );
    await (_db.update(
      _db.syncQueueTg,
    )..where((t) => t.id.equals(id))).write(companion);
  }

  /// Обрабатывает очередь загрузок (PENDING/UPLOADING/FAILED) с ретраями.
  Future<TelegramQueueRunResult> processUploadQueue({
    Future<Uint8List> Function(SyncQueueTgRow row)? chunkResolver,
  }) async {
    await _requireConsent(action: 'telegram.queue');
    await _ensureConnected();
    TelegramKeySet keys;
    try {
      keys = await _sessionStore.deriveKeys();
    } catch (_) {
      throw StateError('Ключи Telegram не настроены');
    }

    final errors = <String>[];
    var processed = 0;
    var completed = 0;
    var failed = 0;
    var skipped = 0;
    final candidates = <SyncQueueTgRow>[];
    try {
      final rows = await _loadQueueRows();
      for (final row in rows) {
        if (row.direction != statusUpload) {
          continue;
        }
        if (row.status == 'PENDING' ||
            row.status == 'UPLOADING' ||
            row.status == 'FAILED') {
          candidates.add(row);
        } else if (row.status == 'COMPLETED') {
          skipped++;
        }
      }

      for (final row in candidates) {
        final topic = TelegramTopic.parse(row.topic);
        Uint8List? plain;
        try {
          plain = chunkResolver != null
              ? await chunkResolver(row)
              : _pendingUploads[row.id];
        } catch (_) {
          plain = null;
        }
        if (plain == null) {
          failed++;
          processed++;
          const message = 'Исходные данные чанка недоступны';
          await _updateQueueRow(
            row.id,
            status: 'FAILED',
            lastError: message,
            updatedAtMs: _clock().millisecondsSinceEpoch,
          );
          errors.add(message);
          await _emitProgress(
            TelegramTransferProgress(
              topic: topic.wireName,
              chunkIndex: row.chunkIndex,
              totalChunks: row.totalChunks,
              bytes: row.byteSize,
              attempt: row.retryCount + 1,
              status: 'failed',
              assetId: row.assetId,
              error: message,
            ),
          );
          continue;
        }
        final actualHash = blake3Hex(plain);
        if (row.payloadBlake3 != null && row.payloadBlake3 != actualHash) {
          failed++;
          processed++;
          const message = 'Контрольная сумма BLAKE3 чанка не совпадает';
          await _updateQueueRow(
            row.id,
            status: 'FAILED',
            lastError: message,
            updatedAtMs: _clock().millisecondsSinceEpoch,
          );
          errors.add(message);
          await _emitProgress(
            TelegramTransferProgress(
              topic: topic.wireName,
              chunkIndex: row.chunkIndex,
              totalChunks: row.totalChunks,
              bytes: plain.length,
              attempt: row.retryCount + 1,
              status: 'failed',
              assetId: row.assetId,
              error: message,
            ),
          );
          continue;
        }

        final key = keys.keyFor(topic.keyDomain);
        var retryCount = row.retryCount;
        var attemptsThisRun = 0;
        var success = false;
        String? lastError;
        while (attemptsThisRun < _maxAttempts) {
          attemptsThisRun++;
          await _updateQueueRow(
            row.id,
            status: 'UPLOADING',
            updatedAtMs: _clock().millisecondsSinceEpoch,
            clearError: true,
          );
          await _emitProgress(
            TelegramTransferProgress(
              topic: topic.wireName,
              chunkIndex: row.chunkIndex,
              totalChunks: row.totalChunks,
              bytes: plain.length,
              attempt: retryCount + 1,
              status: 'uploading',
              assetId: row.assetId,
            ),
          );
          TelegramQuotaReservation? reservation;
          try {
            if (!_limiter.tryConsumeToken(now: _clock())) {
              throw TelegramTokenBucketException(
                _limiter.tokenWait(now: _clock()),
              );
            }
            final seq = await _nextSeq();
            final envelope = await _envelopeCodec.encrypt(
              plaintext: plain,
              key: key,
              seq: seq,
              topic: topic.wireName,
              context: 'chunk',
              assetId: row.assetId,
              chunkIndex: row.chunkIndex,
              totalChunks: row.totalChunks,
            );
            reservation = await _limiter.reserveDailyBytes(
              envelope.length,
              now: _clock(),
            );
            final message = await _transport.uploadChunk(
              topic: topic.wireName,
              bytes: envelope,
              seq: seq,
              assetId: row.assetId,
              chunkIndex: row.chunkIndex,
              totalChunks: row.totalChunks,
            );
            await _limiter.commitDailyReservation(
              reservation.id,
              actualBytes: envelope.length,
              now: _clock(),
            );
            reservation = null;
            final completedMs = _clock().millisecondsSinceEpoch;
            await _updateQueueRow(
              row.id,
              status: 'COMPLETED',
              retryCount: retryCount,
              updatedAtMs: completedMs,
              completedAtMs: completedMs,
              clearError: true,
            );
            _pendingUploads.remove(row.id);
            _uploadedMessageIds['${topic.wireName}|${row.assetId}|${row.chunkIndex}'] =
                message.messageId;
            success = true;
            _log(
              'Чанк ${row.chunkIndex + 1}/${row.totalChunks} '
              '${topic.wireName} загружен (${plain.length} байт, '
              'BLAKE3 ${actualHash.substring(0, 8)}…)',
            );
            break;
          } on TelegramFloodWaitException catch (error) {
            if (reservation != null) {
              await _limiter.refundDailyReservation(
                reservation.id,
                now: _clock(),
              );
              reservation = null;
            }
            retryCount++;
            lastError = 'FLOOD_WAIT ${error.wait.inSeconds} с';
            _limiter.registerFloodWait(error.wait, now: _clock());
            final delay = _limiter.nextRetryDelay(
              retryCount,
              floodWait: error.wait,
              now: _clock(),
            );
            await _updateQueueRow(
              row.id,
              status: 'FAILED',
              retryCount: retryCount,
              lastError: lastError,
              updatedAtMs: _clock().millisecondsSinceEpoch,
            );
            await _emitProgress(
              TelegramTransferProgress(
                topic: topic.wireName,
                chunkIndex: row.chunkIndex,
                totalChunks: row.totalChunks,
                bytes: plain.length,
                attempt: retryCount,
                status: 'retry',
                assetId: row.assetId,
                error: lastError,
              ),
            );
            _log(
              'FLOOD_WAIT ${error.wait.inSeconds} с на ${topic.wireName} '
              'чанк ${row.chunkIndex}; backoff ${delay.inMilliseconds} мс',
            );
            if (attemptsThisRun >= _maxAttempts) {
              break;
            }
            await _sleep(delay);
          } on TelegramTokenBucketException catch (error) {
            if (reservation != null) {
              await _limiter.refundDailyReservation(
                reservation.id,
                now: _clock(),
              );
              reservation = null;
            }
            retryCount++;
            lastError = 'Локальный rate-limit';
            final delay = _limiter.nextRetryDelay(
              retryCount,
              floodWait: error.retryAfter,
              now: _clock(),
            );
            await _updateQueueRow(
              row.id,
              status: 'FAILED',
              retryCount: retryCount,
              lastError: lastError,
              updatedAtMs: _clock().millisecondsSinceEpoch,
            );
            if (attemptsThisRun >= _maxAttempts) {
              break;
            }
            await _sleep(delay);
          } on TelegramQuotaExceededException {
            if (reservation != null) {
              await _limiter.refundDailyReservation(
                reservation.id,
                now: _clock(),
              );
              reservation = null;
            }
            lastError = 'Превышен суточный лимит Telegram';
            await _updateQueueRow(
              row.id,
              status: 'FAILED',
              retryCount: retryCount,
              lastError: lastError,
              updatedAtMs: _clock().millisecondsSinceEpoch,
            );
            _log(
              'Суточный лимит Telegram превышен — чанк ${row.chunkIndex} '
              'не отправлен',
            );
            break;
          } on TelegramTransportException catch (error) {
            if (reservation != null) {
              await _limiter.refundDailyReservation(
                reservation.id,
                now: _clock(),
              );
              reservation = null;
            }
            retryCount++;
            lastError = _safeError(error);
            final delay = _limiter.retryBackoff(retryCount);
            await _updateQueueRow(
              row.id,
              status: 'FAILED',
              retryCount: retryCount,
              lastError: lastError,
              updatedAtMs: _clock().millisecondsSinceEpoch,
            );
            await _emitProgress(
              TelegramTransferProgress(
                topic: topic.wireName,
                chunkIndex: row.chunkIndex,
                totalChunks: row.totalChunks,
                bytes: plain.length,
                attempt: retryCount,
                status: 'retry',
                assetId: row.assetId,
                error: lastError,
              ),
            );
            _log(
              'Ошибка загрузки чанка ${row.chunkIndex} (${topic.wireName}): '
              '$lastError; попытка $retryCount',
            );
            if (!error.transient || attemptsThisRun >= _maxAttempts) {
              break;
            }
            await _sleep(delay);
            try {
              await _reconnect();
            } catch (_) {
              // Следующая попытка снова попробует подключиться.
            }
          } catch (error) {
            if (reservation != null) {
              await _limiter.refundDailyReservation(
                reservation.id,
                now: _clock(),
              );
              reservation = null;
            }
            lastError = _safeError(error);
            await _updateQueueRow(
              row.id,
              status: 'FAILED',
              retryCount: retryCount,
              lastError: lastError,
              updatedAtMs: _clock().millisecondsSinceEpoch,
            );
            break;
          }
        }

        processed++;
        if (success) {
          completed++;
          _lastError = null;
          await _emitProgress(
            TelegramTransferProgress(
              topic: topic.wireName,
              chunkIndex: row.chunkIndex,
              totalChunks: row.totalChunks,
              bytes: plain.length,
              attempt: retryCount + 1,
              status: 'completed',
              assetId: row.assetId,
            ),
          );
        } else {
          failed++;
          final errorText = lastError ?? 'Не удалось загрузить чанк';
          errors.add(errorText);
          _lastError = errorText;
          await _emitProgress(
            TelegramTransferProgress(
              topic: topic.wireName,
              chunkIndex: row.chunkIndex,
              totalChunks: row.totalChunks,
              bytes: plain.length,
              attempt: retryCount < 1 ? 1 : retryCount,
              status: 'failed',
              assetId: row.assetId,
              error: errorText,
            ),
          );
        }
      }
    } finally {
      keys.zeroize();
      await emitStatus();
    }
    return TelegramQueueRunResult(
      processed: processed,
      completed: completed,
      failed: failed,
      skipped: skipped,
      queued: candidates.length,
      errors: List<String>.unmodifiable(errors),
    );
  }

  /// Скачивает чанк по messageId, расшифровывает и проверяет BLAKE3.
  Future<TelegramDownloadedChunk> downloadChunk({
    required TelegramTopic topic,
    required int messageId,
    String? expectedBlake3,
    String? assetId,
    int? chunkIndex,
    int? totalChunks,
  }) async {
    await _requireConsent(action: 'telegram.download');
    await _ensureConnected();
    final keys = await _sessionStore.deriveKeys();
    try {
      final bytes = await _runWithRetries(
        () => _transport.downloadChunk(
          topic: topic.wireName,
          messageId: messageId,
        ),
        operation: 'downloadChunk',
      );
      // Учитываем входящий трафик в суточном лимите.
      final downloadQuota = await _limiter.reserveDailyBytes(
        bytes.length,
        now: _clock(),
      );
      await _limiter.commitDailyReservation(
        downloadQuota.id,
        actualBytes: bytes.length,
        now: _clock(),
      );
      final plain = await _envelopeCodec.decrypt(
        envelopeBytes: bytes,
        key: keys.keyFor(topic.keyDomain),
        topic: topic.wireName,
        context: 'chunk',
        assetId: assetId,
        chunkIndex: chunkIndex,
        totalChunks: totalChunks,
      );
      final hash = blake3Hex(plain);
      if (expectedBlake3 != null && expectedBlake3 != hash) {
        throw TelegramBlake3MismatchException(
          expected: expectedBlake3,
          actual: hash,
        );
      }
      _log(
        'Чанк сообщения $messageId из ${topic.wireName} расшифрован '
        '(${plain.length} байт, BLAKE3 ${hash.substring(0, 8)}…)',
      );
      await _emitProgress(
        TelegramTransferProgress(
          topic: topic.wireName,
          chunkIndex: chunkIndex ?? 0,
          totalChunks: totalChunks ?? 1,
          bytes: plain.length,
          attempt: 1,
          status: 'downloaded',
          assetId: assetId,
        ),
      );
      return TelegramDownloadedChunk(
        topic: topic.wireName,
        messageId: messageId,
        plaintext: plain,
        blake3Hex: hash,
      );
    } finally {
      keys.zeroize();
    }
  }

  // -------------------------------------------------------------------------
  // Входящие сообщения по 5 топикам
  // -------------------------------------------------------------------------

  Future<void> startListening() async {
    await _requireConsent(action: 'telegram.listen');
    await _ensureConnected();
    await _updatesSub?.cancel();
    _updatesSub = _transport.updates.listen((update) {
      handleIncoming(update).catchError((Object error) {
        _lastError = _safeError(error);
        _log('Ошибка обработки входящего: ${_safeError(error)}');
        return const TelegramInboundResult.rejected('Ошибка обработки', null);
      });
    });
    _log('Подписка на входящие обновления Telegram активна');
  }

  Future<void> stopListening() async {
    await _updatesSub?.cancel();
    _updatesSub = null;
  }

  /// Обрабатывает входящее обновление: anti-replay, расшифровка, маршрутизация.
  Future<TelegramInboundResult> handleIncoming(
    TelegramIncomingUpdate update, {
    String? assetId,
    int? chunkIndex,
    int? totalChunks,
  }) async {
    await _requireConsent(action: 'telegram.inbound');
    final topic = TelegramTopic.parse(update.topic);
    final keys = await _sessionStore.deriveKeys();
    try {
      final envelopeBytes = _extractEnvelopeBytes(update.bytes);
      final TelegramEnvelope envelope;
      try {
        envelope = TelegramEnvelope.parse(envelopeBytes);
      } on TelegramDecryptException {
        rethrow;
      }
      Uint8List? clearBytes;
      TelegramPacket? packet;
      var isChunk = false;
      TelegramDecryptException? packetError;
      try {
        final clear = await _envelopeCodec.decrypt(
          envelopeBytes: envelopeBytes,
          key: keys.keyForTopic(topic.wireName),
          topic: topic.wireName,
          context: 'packet',
        );
        final text = utf8.decode(clear);
        packet = TelegramPacket.decode(text);
        clearBytes = Uint8List.fromList(utf8.encode(packet.encode()));
      } on TelegramDecryptException catch (error) {
        packetError = error;
      } on FormatException {
        packetError = const TelegramDecryptException(
          'Повреждённый пакет внутри конверта',
        );
      }
      if (packet == null) {
        if (assetId != null && chunkIndex != null && totalChunks != null) {
          clearBytes = await _envelopeCodec.decrypt(
            envelopeBytes: envelopeBytes,
            key: keys.keyForTopic(topic.wireName),
            topic: topic.wireName,
            context: 'chunk',
            assetId: assetId,
            chunkIndex: chunkIndex,
            totalChunks: totalChunks,
          );
          isChunk = true;
        } else {
          throw packetError ??
              const TelegramDecryptException(
                'Не удалось расшифровать входящий конверт',
              );
        }
      }

      final now = _clock();
      final nowMs = now.millisecondsSinceEpoch;
      if (update.timestampMs > 0) {
        final skew = nowMs - update.timestampMs;
        final absSkew = skew < 0 ? -skew : skew;
        if (absSkew > _replayGuard.window.inMilliseconds) {
          final reason =
              'Сообщение вне окна UTC ±${_replayGuard.window.inSeconds} с';
          _log('Входящее ${topic.wireName} отклонено: $reason');
          return TelegramInboundResult.rejected(
            reason,
            ReplayRejection.clockSkew,
          );
        }
      }
      final sentAtMs = packet?.sentAtMs ?? update.timestampMs;
      final replay = _replayGuard.checkAndRecord(
        topic: topic.wireName,
        seq: envelope.seq,
        nonce: envelope.nonceHex,
        sentAtMs: sentAtMs,
        now: now,
      );
      if (!replay.accepted) {
        _log(
          'Входящее ${topic.wireName} отклонено anti-replay: ${replay.reason}',
        );
        await _audit(
          action: 'telegram.inbound',
          decision: 'REJECT',
          reason: replay.reason,
          summary: 'topic=${topic.wireName}',
        );
        return TelegramInboundResult.rejected(replay.reason, replay.rejection);
      }

      final eventTime = update.timestampMs > 0 ? update.timestampMs : nowMs;
      final bytes = clearBytes!;
      if (isChunk || packet == null) {
        final hash = blake3Hex(bytes);
        final event = TelegramInboundEvent(
          messageId: update.messageId,
          topic: topic.wireName,
          type: TelegramMessageType.chunk,
          seq: envelope.seq,
          bytes: bytes,
          timestampMs: eventTime,
          assetId: assetId,
          chunkIndex: chunkIndex,
          totalChunks: totalChunks,
          blake3Hash: hash,
        );
        _emitInbound(event);
        _log(
          'Получен чанк ${chunkIndex ?? '?'} ${topic.wireName} '
          '(${bytes.length} байт, BLAKE3 ${hash.substring(0, 8)}…)',
        );
        await _emitProgress(
          TelegramTransferProgress(
            topic: topic.wireName,
            chunkIndex: chunkIndex ?? 0,
            totalChunks: totalChunks ?? 1,
            bytes: bytes.length,
            attempt: 1,
            status: 'received',
            assetId: assetId,
          ),
        );
        await emitStatus();
        return TelegramInboundResult.accepted(event);
      }

      final payload = packet.payload;
      final effectiveAssetId =
          packet.assetId ?? _stringOrNull(payload['assetId']);
      final event = TelegramInboundEvent(
        messageId: update.messageId,
        topic: topic.wireName,
        type: packet.type,
        seq: envelope.seq,
        bytes: bytes,
        timestampMs: eventTime,
        assetId: effectiveAssetId,
        packet: packet,
      );
      switch (packet.type) {
        case TelegramMessageType.indexSnapshot:
          final snapshotId = _stringOrNull(payload['snapshotId']) ?? '';
          await _db.setKv(KvKeys.v2SyncIndexSnapshotAt, '$nowMs');
          _log(
            'Получен снапшот индекса ${snapshotId.isEmpty ? '?' : snapshotId} '
            '(${bytes.length} байт)',
          );
        case TelegramMessageType.onDemandRequest:
          if (effectiveAssetId == null || effectiveAssetId.isEmpty) {
            throw const TelegramDecryptException(
              'В запросе on_demand отсутствует assetId',
            );
          }
          final request = TelegramOnDemandRequest(
            assetId: effectiveAssetId,
            timestampMs: eventTime,
            reason: _stringOrNull(payload['reason']),
            messageId: update.messageId,
          );
          if (!_onDemandController.isClosed) {
            _onDemandController.add(request);
          }
          _log('Запрос оригинала #on_demand: $effectiveAssetId');
        case TelegramMessageType.control:
          final kind = _stringOrNull(payload['kind']) ?? 'heartbeat';
          final status = TelegramControlStatus(
            kind: kind,
            payload: payload,
            timestampMs: eventTime,
            batteryPercent: _intOrNull(payload['batteryPercent']),
            queueDepth: _intOrNull(payload['queueDepth']),
          );
          if (!_controlController.isClosed) {
            _controlController.add(status);
          }
          _log('Control-статус Telegram: $kind');
        case TelegramMessageType.aiChat:
          final text = _stringOrNull(payload['text']) ?? '';
          final direction = _stringOrNull(payload['direction']) ?? 'in';
          final message = TelegramAiChatMessage(
            text: text,
            direction: direction,
            timestampMs: eventTime,
            messageId:
                _stringOrNull(payload['messageId']) ?? '${update.messageId}',
          );
          if (!_aiChatController.isClosed) {
            _aiChatController.add(message);
          }
          _log('AI-чат Telegram: входящее сообщение (${text.length} симв.)');
        case TelegramMessageType.chunk:
        case TelegramMessageType.fileManifest:
        case TelegramMessageType.ack:
          _log('Получен пакет ${packet.type.wireName} в ${topic.wireName}');
      }
      _emitInbound(event);
      await _emitProgress(
        TelegramTransferProgress(
          topic: topic.wireName,
          chunkIndex: 0,
          totalChunks: 1,
          bytes: bytes.length,
          attempt: 1,
          status: 'received',
          assetId: effectiveAssetId,
        ),
      );
      await emitStatus();
      return TelegramInboundResult.accepted(event);
    } finally {
      keys.zeroize();
    }
  }

  void _emitInbound(TelegramInboundEvent event) {
    if (!_disposed && !_inboundController.isClosed) {
      _inboundController.add(event);
    }
  }

  String? _stringOrNull(Object? value) => value is String ? value : null;

  int? _intOrNull(Object? value) {
    if (value is int) {
      return value;
    }
    if (value is num) {
      return value.toInt();
    }
    return null;
  }

  Future<void> dispose({bool disposeTransport = true}) async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    await _updatesSub?.cancel();
    _updatesSub = null;
    if (disposeTransport) {
      try {
        await _transport.dispose();
      } catch (_) {
        // Игнорируем ошибку закрытия транспорта.
      }
    }
    await _statusController.close();
    await _progressController.close();
    await _inboundController.close();
    await _controlController.close();
    await _onDemandController.close();
    await _aiChatController.close();
  }
}
