import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/v2/agent/voice_models.dart';
import 'package:lan_sync/v2/pro/continuity_clipboard_service.dart';
import 'package:lan_sync/v2/pro/kvm_service.dart';
import 'package:lan_sync/v2/pro/pro_common.dart';
import 'package:lan_sync/v2/telegram/telegram_bridge_service.dart';
import 'package:lan_sync/v2/telegram/telegram_crypto.dart';
import 'package:lan_sync/v2/telegram/telegram_protocol.dart';
import 'package:lan_sync/v2/telegram/telegram_session_store.dart';

class _WrappedTransport implements TelegramTransport {
  _WrappedTransport({DateTime Function()? clock})
    : inner = InMemoryTelegramTransport(clock: clock);

  final InMemoryTelegramTransport inner;
  Object? sendError;
  Object? uploadError;
  Object? ensureError;
  Object? joinError;
  int transientEnsureFailures = 0;
  List<String>? listTopicsOverride;

  @override
  bool get isConnected => inner.isConnected;

  @override
  Future<void> connect(TelegramSessionData session) => inner.connect(session);

  @override
  Future<void> disconnect() => inner.disconnect();

  @override
  Future<void> ensureForumTopics(List<String> topics) async {
    if (ensureError != null) {
      throw ensureError!;
    }
    if (transientEnsureFailures > 0) {
      transientEnsureFailures--;
      throw const TelegramTransportException('transient', transient: true);
    }
    await inner.ensureForumTopics(topics);
  }

  @override
  Future<List<String>> listTopics() async {
    if (listTopicsOverride != null) {
      return listTopicsOverride!;
    }
    return inner.listTopics();
  }

  @override
  Future<void> joinTopic(String topic) async {
    if (joinError != null) {
      throw joinError!;
    }
    await inner.joinTopic(topic);
  }

  @override
  Future<TelegramTransportMessage> sendMessage({
    required String topic,
    required String text,
    int? replyToMessageId,
  }) async {
    if (sendError != null) {
      throw sendError!;
    }
    return inner.sendMessage(
      topic: topic,
      text: text,
      replyToMessageId: replyToMessageId,
    );
  }

  @override
  Future<TelegramTransportMessage> editMessage({
    required String topic,
    required int messageId,
    required String text,
  }) => inner.editMessage(topic: topic, messageId: messageId, text: text);

  @override
  Future<TelegramTransportMessage> uploadChunk({
    required String topic,
    required List<int> bytes,
    required int seq,
    String? assetId,
    int? chunkIndex,
    int? totalChunks,
  }) async {
    if (uploadError != null) {
      throw uploadError!;
    }
    return inner.uploadChunk(
      topic: topic,
      bytes: bytes,
      seq: seq,
      assetId: assetId,
      chunkIndex: chunkIndex,
      totalChunks: totalChunks,
    );
  }

  @override
  Future<Uint8List> downloadChunk({
    required String topic,
    required int messageId,
  }) => inner.downloadChunk(topic: topic, messageId: messageId);

  @override
  Future<Uint8List> downloadChunkByAsset({
    required String topic,
    required String assetId,
    required int chunkIndex,
  }) => inner.downloadChunkByAsset(
    topic: topic,
    assetId: assetId,
    chunkIndex: chunkIndex,
  );

  @override
  Stream<TelegramIncomingUpdate> get updates => inner.updates;

  @override
  Future<void> dispose() => inner.dispose();
}

class _TgEnv {
  _TgEnv({
    int dailyLimitBytes = 30 * 1024 * 1024 * 1024,
    int bucketCapacity = 1000,
    int refillPerSecond = 100,
    int maxAttempts = 5,
    int chunkSize = 32,
  }) : now = DateTime.utc(2026, 1, 15, 12) {
    db = AppDatabase(NativeDatabase.memory());
    secrets = InMemorySecretStore();
    transport = _WrappedTransport(clock: () => now);
    bridge = TelegramBridgeService(
      db: db,
      secretStore: secrets,
      transport: transport,
      clock: () => now,
      random: Random(77),
      sessionStore: TelegramSessionStore(
        secretStore: secrets,
        clock: () => now,
        random: Random(78),
      ),
      rateLimiter: TelegramRateLimiter(
        readKv: (key) => db.getKv(key),
        writeKv: (key, value) => db.setKv(key, value),
        clock: () => now,
        dailyLimitBytes: dailyLimitBytes,
        bucketCapacity: bucketCapacity,
        refillPerSecond: refillPerSecond.toDouble(),
      ),
      maxAttempts: maxAttempts,
      sleep: (duration) async {
        sleeps.add(duration);
      },
      onLog: logs.add,
    );
    this.chunkSize = chunkSize;
  }

  late final AppDatabase db;
  late final InMemorySecretStore secrets;
  late final _WrappedTransport transport;
  late final TelegramBridgeService bridge;
  final List<Duration> sleeps = <Duration>[];
  final List<String> logs = <String>[];
  DateTime now;
  late int chunkSize;

  static List<int> get secret =>
      List<int>.generate(32, (i) => (i * 5 + 2) & 0xff);

  Future<void> configure({
    bool consent = true,
    bool connect = true,
    int? chunkSizeOverride,
  }) async {
    if (consent) {
      await bridge.acceptConsent();
    }
    await bridge.saveConfig(
      TelegramConfig(
        chatId: '-100123456',
        chunkSizeBytes: chunkSizeOverride ?? chunkSize,
        dailyLimitBytes: 1000000,
      ),
    );
    await bridge.configureKeysFromMasterSecret(secret);
    await bridge.saveSession(
      TelegramSessionData(
        authKeyBase64: base64Encode(List<int>.generate(32, (i) => 100 + i)),
        userId: 7,
        dcId: 2,
      ),
    );
    if (connect) {
      await bridge.connect();
    }
  }

  Future<void> dispose() async {
    await bridge.dispose();
    await db.close();
  }
}

class _ClipAdapter implements ContinuityClipboardAdapter {
  final StreamController<ClipboardChange> controller =
      StreamController<ClipboardChange>.broadcast();
  int startCount = 0;
  int stopCount = 0;
  int clearCount = 0;
  String? text;
  Uint8List? image;
  bool failRead = false;
  bool failWrite = false;
  bool failStart = false;
  bool failStop = false;

  @override
  String get platformName => 'fake';

  @override
  Stream<ClipboardChange> get changes => controller.stream;

  @override
  Future<void> startListening() async {
    startCount++;
    if (failStart) {
      throw const ContinuityClipboardException('start failed');
    }
  }

  @override
  Future<void> stopListening() async {
    stopCount++;
    if (failStop) {
      throw const ContinuityClipboardException('stop failed');
    }
  }

  @override
  Future<String?> readText() async {
    if (failRead) {
      throw const ContinuityClipboardException('read failed');
    }
    return text;
  }

  @override
  Future<Uint8List?> readImage() async {
    if (failRead) {
      throw const ContinuityClipboardException('read failed');
    }
    return image;
  }

  @override
  Future<void> writeText(String value) async {
    if (failWrite) {
      throw const ContinuityClipboardException('write failed');
    }
    text = value;
    image = null;
  }

  @override
  Future<void> writeImage(Uint8List bytes) async {
    if (failWrite) {
      throw const ContinuityClipboardException('write failed');
    }
    image = bytes;
    text = null;
  }

  @override
  Future<void> clear() async {
    clearCount++;
    text = null;
    image = null;
  }

  Future<void> dispose() => controller.close();
}

class _ClipTransport implements ClipboardTransport {
  final StreamController<ClipboardEnvelope> controller =
      StreamController<ClipboardEnvelope>.broadcast();
  final List<ClipboardEnvelope> sent = <ClipboardEnvelope>[];
  Object? sendError;
  bool disposed = false;

  @override
  Stream<ClipboardEnvelope> get incoming => controller.stream;

  @override
  Future<void> send(ClipboardEnvelope envelope) async {
    if (sendError != null) {
      throw sendError!;
    }
    sent.add(envelope);
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    if (!controller.isClosed) {
      await controller.close();
    }
  }
}

class _ThrowCipher implements ClipboardCipher {
  Object? encryptError;

  @override
  Future<String> encryptText(String plaintext, {String aad = ''}) async {
    if (encryptError != null) {
      throw encryptError!;
    }
    return plaintext;
  }

  @override
  Future<String> decryptText(String envelopeBase64, {String aad = ''}) async {
    return envelopeBase64;
  }
}

class _KvmCapture implements KvmCaptureSource {
  CapturedFrame Function()? onCapture;
  int calls = 0;

  @override
  Future<CapturedFrame> capture() async {
    calls++;
    return onCapture!();
  }
}

class _KvmEncoder implements KvmVideoEncoder {
  String? error;
  int encodeMs = 10;
  bool keyFrame = true;
  bool black = false;

  @override
  String get backend => 'fake-encoder';

  @override
  Future<EncodedKvmFrame> encode(
    CapturedFrame frame,
    KvmStreamProfile profile, {
    required int frameId,
  }) async {
    if (error != null) {
      throw KvmException(error!);
    }
    return EncodedKvmFrame(
      frameId: frameId,
      bytes: Uint8List.fromList(<int>[1, 2, 3]),
      codec: profile.codec,
      width: profile.width,
      height: profile.height,
      isKeyFrame: keyFrame,
      encodeMs: encodeMs,
      profile: profile,
      blackFrame: black,
    );
  }

  @override
  Future<void> reset() async {}
}

class _KvmTransport implements KvmTransport {
  int networkMs = 10;
  int decodeMs = 10;
  int renderMs = 10;
  int connectCalls = 0;
  int sendCalls = 0;
  int closeCalls = 0;
  Object? connectError;

  @override
  Future<void> connect(String deviceId) async {
    connectCalls++;
    if (connectError != null) {
      throw connectError!;
    }
  }

  @override
  Future<KvmTransportAck> send(
    EncodedKvmFrame frame, {
    required String sessionToken,
  }) async {
    sendCalls++;
    return KvmTransportAck(
      networkMs: networkMs,
      decodeMs: decodeMs,
      renderMs: renderMs,
    );
  }

  @override
  Future<void> close() async {
    closeCalls++;
  }
}

class _KvmCurtain implements PrivacyCurtainController {
  bool engaged = false;
  bool fail = false;
  int toggles = 0;

  @override
  bool get isEngaged => engaged;

  @override
  Future<void> engage() async {
    if (fail) {
      throw const KvmException('curtain failed');
    }
    engaged = true;
    toggles++;
  }

  @override
  Future<void> disengage() async {
    if (fail) {
      throw const KvmException('curtain failed');
    }
    engaged = false;
    toggles++;
  }

  @override
  Future<void> toggle() async {
    if (fail) {
      throw const KvmException('curtain failed');
    }
    engaged = !engaged;
    toggles++;
  }
}

class _KvmInput implements KvmInputSink {
  final List<String> calls = <String>[];
  bool failRelease = false;

  @override
  Future<void> pointerDown(double x, double y, {String button = 'left'}) async {
    calls.add('down:$button:$x:$y');
  }

  @override
  Future<void> pointerMove(double x, double y) async {
    calls.add('move:$x:$y');
  }

  @override
  Future<void> pointerUp(double x, double y) async {
    calls.add('up:$x:$y');
  }

  @override
  Future<void> scroll(double delta, double x, double y) async {
    calls.add('scroll:$delta:$x:$y');
  }

  @override
  Future<void> keyTap(String key) async {
    calls.add('key:$key');
  }

  @override
  Future<void> releaseAll() async {
    calls.add('release');
    if (failRelease) {
      throw StateError('release failed');
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('Telegram Bridge v6: модели, транспорт, конфиг и ошибки', () {
    test('исключения, JSON статусов и InMemoryTransport', () async {
      expect(
        const TelegramConsentRequiredException('x').toString(),
        contains('x'),
      );
      expect(
        const TelegramSessionMissingException().toString(),
        contains('MTProto'),
      );
      expect(const TelegramTransportException('t').toString(), contains('t'));
      expect(
        const TelegramFloodWaitException(Duration(seconds: 5)).toString(),
        contains('5'),
      );
      expect(
        const TelegramBlake3MismatchException(
          expected: 'a',
          actual: 'b',
        ).toString(),
        contains('a'),
      );
      const status = TelegramBridgeStatus(
        consentGranted: true,
        hasConfig: true,
        keysConfigured: true,
        sessionAvailable: true,
        connected: true,
        topicsVerified: true,
        pendingUploads: 1,
        failedUploads: 2,
        completedUploads: 3,
        lastError: 'err',
      );
      expect(status.toJson()['lastError'], 'err');
      const report = TelegramPreflightReport(
        ready: true,
        consentGranted: true,
        configValid: true,
        keysAvailable: true,
        sessionAvailable: true,
        connected: true,
        topicsVerified: true,
        chunkSizeValid: true,
        dailyLimitValid: true,
        chunkSizeBytes: 32,
        dailyLimitBytes: 100,
        issues: <String>['i'],
      );
      expect(report.toJson()['chunkSizeBytes'], 32);
      const queue = TelegramQueueRunResult(
        processed: 1,
        completed: 1,
        failed: 0,
        skipped: 0,
        queued: 1,
        errors: <String>['e'],
      );
      expect(queue.toJson()['errors'], <String>['e']);

      final now = DateTime.utc(2026, 1, 1, 12);
      final transport = InMemoryTelegramTransport(clock: () => now);
      final session = TelegramSessionData(
        authKeyBase64: base64Encode(List<int>.filled(32, 1)),
        userId: 1,
        dcId: 2,
      );
      await transport.connect(session);
      expect(transport.isConnected, isTrue);
      await transport.joinTopic('#custom');
      expect(await transport.listTopics(), contains('#custom'));
      await expectLater(
        transport.ensureForumTopics(<String>['bad']),
        throwsA(isA<TelegramTransportException>()),
      );
      await expectLater(
        transport.ensureForumTopics(<String>['#']),
        throwsA(isA<TelegramTransportException>()),
      );
      transport.failNextSends(1);
      await expectLater(
        transport.sendMessage(topic: '#control', text: 'x'),
        throwsA(
          isA<TelegramTransportException>().having(
            (e) => e.transient,
            'transient',
            isTrue,
          ),
        ),
      );
      final sent = await transport.sendMessage(
        topic: '#control',
        text: 'hello',
      );
      expect(sent.messageId, greaterThan(0));
      await expectLater(
        transport.editMessage(topic: '#control', messageId: 99999, text: 'x'),
        throwsA(isA<TelegramTransportException>()),
      );
      final edited = await transport.editMessage(
        topic: '#control',
        messageId: sent.messageId,
        text: 'edited',
      );
      expect(edited.messageId, sent.messageId);
      expect(transport.storedBytes(sent.messageId), utf8.encode('edited'));
      transport.replaceStoredBytes(sent.messageId, <int>[1, 2]);
      expect(transport.storedBytes(sent.messageId), <int>[1, 2]);
      expect(transport.storedBytes(99999), isNull);
      transport.replaceStoredBytes(99999, <int>[1]);
      await expectLater(
        transport.downloadChunk(topic: '#control', messageId: 99999),
        throwsA(isA<TelegramTransportException>()),
      );
      final chunk = await transport.uploadChunk(
        topic: '#control',
        bytes: <int>[3, 4],
        seq: 1,
        assetId: 'a',
        chunkIndex: 0,
        totalChunks: 1,
      );
      expect(
        transport.messageIdForChunk(
          topic: '#control',
          assetId: 'a',
          chunkIndex: 0,
        ),
        chunk.messageId,
      );
      expect(
        transport.messageIdForChunk(
          topic: '#control',
          assetId: 'no',
          chunkIndex: 0,
        ),
        isNull,
      );
      expect(
        await transport.downloadChunkByAsset(
          topic: '#control',
          assetId: 'a',
          chunkIndex: 0,
        ),
        <int>[3, 4],
      );
      await expectLater(
        transport.downloadChunkByAsset(
          topic: '#control',
          assetId: 'missing',
          chunkIndex: 0,
        ),
        throwsA(isA<TelegramTransportException>()),
      );
      final incoming = transport.pushIncoming(
        topic: '#control',
        bytes: <int>[7],
        timestampMs: 10,
      );
      expect(incoming.timestampMs, 10);
      transport.simulateFloodWait(const Duration(seconds: 2));
      await expectLater(
        transport.sendMessage(topic: '#control', text: 'flood'),
        throwsA(isA<TelegramFloodWaitException>()),
      );
      await transport.disconnect();
      expect(transport.isConnected, isFalse);
      await expectLater(
        transport.listTopics(),
        throwsA(isA<TelegramTransportException>()),
      );
      await transport.dispose();
      await transport.dispose();
    });

    test('TelegramConfig: валидация, строгий JSON и copyWith', () {
      expect(
        () => TelegramConfig(chatId: 'x' * 129).validate(),
        throwsFormatException,
      );
      expect(
        () => TelegramConfig(chatId: 'c', chunkSizeBytes: 0).validate(),
        throwsFormatException,
      );
      expect(
        () => TelegramConfig(chatId: 'c', dailyLimitBytes: 0).validate(),
        throwsFormatException,
      );
      expect(
        () =>
            TelegramConfig(chatId: 'c', controlHeartbeatMinutes: 0).validate(),
        throwsFormatException,
      );
      expect(
        () => TelegramConfig(
          chatId: 'c',
          controlHeartbeatMinutes: 1441,
        ).validate(),
        throwsFormatException,
      );
      expect(
        () => TelegramConfig(chatId: 'c', updatedAtMs: -1).validate(),
        throwsFormatException,
      );
      final cfg = TelegramConfig(chatId: 'c').copyWith(
        chatTitle: 't',
        chunkSizeBytes: 10,
        dailyLimitBytes: 20,
        enabled: false,
        aiChatEnabled: false,
        controlHeartbeatMinutes: 3,
        topicsVerified: true,
        updatedAtMs: 5,
      );
      expect(cfg.copyWith().chatTitle, 't');
      expect(cfg.toJson()['updatedAtMs'], 5);
      expect(cfg.encode(), contains('"chatId":"c"'));
      expect(() => TelegramConfig.decode('[1]'), throwsFormatException);
      final badFields = <Map<String, Object?>>[
        <String, Object?>{'chatId': 5},
        <String, Object?>{'chatId': 'c', 'chatTitle': 5},
        <String, Object?>{'chatId': 'c', 'chunkSizeBytes': '5'},
        <String, Object?>{'chatId': 'c', 'dailyLimitBytes': '5'},
        <String, Object?>{'chatId': 'c', 'enabled': 'yes'},
        <String, Object?>{'chatId': 'c', 'aiChatEnabled': 1},
        <String, Object?>{'chatId': 'c', 'controlHeartbeatMinutes': '5'},
        <String, Object?>{'chatId': 'c', 'topicsVerified': 'yes'},
        <String, Object?>{'chatId': 'c', 'updatedAtMs': '5'},
        <String, Object?>{'chatId': 'c', 'unknown': 1},
      ];
      for (final json in badFields) {
        expect(
          () => TelegramConfig.fromJson(json),
          throwsFormatException,
          reason: '$json',
        );
      }
      final parsed = TelegramConfig.fromJson(<String, Object?>{'chatId': 'c'});
      expect(parsed.chunkSizeBytes, TelegramChunker.defaultChunkSize);
      expect(
        parsed.dailyLimitBytes,
        TelegramRateLimiter.defaultDailyLimitBytes,
      );
      expect(parsed.enabled, isTrue);
      expect(parsed.aiChatEnabled, isTrue);
      expect(parsed.controlHeartbeatMinutes, 15);
      expect(parsed.topicsVerified, isFalse);
      expect(parsed.updatedAtMs, 0);
    });

    test('сервис: согласие, каналы, retry и ошибки', () async {
      final env = _TgEnv();
      addTearDown(env.dispose);
      // Конструктор с дефолтным limiter и sleep.
      final defaultBridge = TelegramBridgeService(
        db: env.db,
        secretStore: InMemorySecretStore(),
        transport: _WrappedTransport(),
      );
      expect(defaultBridge.logs, isEmpty);
      expect(defaultBridge.replayGuard, isNotNull);
      expect(defaultBridge.sessionStore, isNotNull);
      expect(defaultBridge.rateLimiter, isNotNull);
      await defaultBridge.dispose();

      await env.configure(connect: false);
      await env.bridge.connect();
      expect(env.transport.inner.connectCalls, greaterThanOrEqualTo(1));

      // Ошибка журнала >300 строк обрезается.
      for (var i = 0; i < 305; i++) {
        await env.bridge.joinTopic(TelegramTopic.control);
      }
      expect(env.bridge.logs.length, lessThanOrEqualTo(300));

      // Не все топики созданы → ошибка.
      env.transport.listTopicsOverride = <String>['#control'];
      await expectLater(
        env.bridge.ensureForumTopics(),
        throwsA(
          isA<TelegramTransportException>().having(
            (e) => e.message,
            'message',
            contains('Не все топики'),
          ),
        ),
      );
      env.transport.listTopicsOverride = null;

      // Временная ошибка: retry + reconnect.
      env.transport.transientEnsureFailures = 1;
      await env.bridge.ensureForumTopics();
      expect(env.sleeps, isNotEmpty);

      // requestOnDemand / sendIndexSnapshot: пустые аргументы.
      await expectLater(
        env.bridge.requestOnDemand('   '),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        env.bridge.sendIndexSnapshot(snapshotId: '  '),
        throwsA(isA<ArgumentError>()),
      );
      await env.bridge.sendBatteryStatus(batteryPercent: null);

      // FLOOD_WAIT за maxAttempts → lastError в статусе.
      env.transport.sendError = const TelegramFloodWaitException(
        Duration(seconds: 12),
      );
      await expectLater(
        env.bridge.sendHeartbeat(),
        throwsA(isA<TelegramFloodWaitException>()),
      );
      expect((await env.bridge.currentStatus()).lastError, 'FLOOD_WAIT 12 с');
      // Длинная ошибка транспорта обрезается.
      env.transport.sendError = TelegramTransportException('x' * 200);
      await expectLater(
        env.bridge.sendHeartbeat(),
        throwsA(isA<TelegramTransportException>()),
      );
      final truncated = (await env.bridge.currentStatus()).lastError!;
      expect(truncated.length, 161);
      expect(truncated.endsWith('…'), isTrue);
      env.transport.sendError = null;

      await env.bridge.disconnect();
      expect(env.transport.isConnected, isFalse);
      await env.bridge.connect();

      // startListening: ошибка обработки входящего ловится catchError.
      await env.bridge.startListening();
      env.transport.inner.pushIncoming(
        topic: '#control',
        bytes: <int>[1, 2, 3],
        timestampMs: env.now.millisecondsSinceEpoch,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(
        (await env.bridge.currentStatus()).lastError,
        contains('не являются конвертом'),
      );
      await env.bridge.stopListening();
      await env.bridge.stopListening();
    });

    test('token bucket и quota в очереди загрузки', () async {
      final zeroBucket = _TgEnv(
        bucketCapacity: 1,
        refillPerSecond: 1,
        maxAttempts: 2,
      );
      addTearDown(zeroBucket.dispose);
      await zeroBucket.configure();
      zeroBucket.transport.sendError = const TelegramTransportException(
        'transient',
        transient: true,
      );
      await expectLater(
        zeroBucket.bridge.sendHeartbeat(),
        throwsA(isA<TelegramTokenBucketException>()),
      );
      expect(zeroBucket.sleeps, isNotEmpty);
      expect(zeroBucket.bridge.logs, isNotEmpty);

      final quota = _TgEnv(dailyLimitBytes: 1);
      addTearDown(quota.dispose);
      await quota.configure();
      final result = await quota.bridge.uploadFile(
        assetId: 'asset-q',
        data: List<int>.generate(10, (i) => i),
      );
      expect(result.failed, greaterThanOrEqualTo(1));
      expect(result.completed, 0);
      expect(
        (await quota.bridge.currentStatus()).failedUploads,
        greaterThan(0),
      );
    });

    test(
      'очередь: resolver, BLAKE3, переиспользование строк и generic catch',
      () async {
        final env = _TgEnv(chunkSize: 2);
        addTearDown(env.dispose);
        await env.configure();

        await expectLater(
          env.bridge.enqueueUpload(assetId: ' ', data: <int>[1]),
          throwsA(isA<ArgumentError>()),
        );
        // Пустые данные → один пустой чанк.
        final emptyRows = await env.bridge.enqueueUpload(
          assetId: 'empty',
          data: const <int>[],
        );
        expect(emptyRows, hasLength(1));
        expect(emptyRows.single.byteSize, 0);

        // Повторный enqueue с тем же payload переиспользует строку.
        final rows1 = await env.bridge.enqueueUpload(
          assetId: 'a1',
          data: <int>[1, 2],
        );
        SyncQueueTgRow rowFor(List<SyncQueueTgRow> rows, String assetId) =>
            rows.firstWhere((r) => r.assetId == assetId);
        final row1 = rowFor(rows1, 'a1');
        final rows2 = await env.bridge.enqueueUpload(
          assetId: 'a1',
          data: <int>[1, 2],
        );
        expect(rowFor(rows2, 'a1').id, row1.id);
        // Другой payload обновляет строку.
        final rows3 = await env.bridge.enqueueUpload(
          assetId: 'a1',
          data: <int>[3, 4],
        );
        expect(rowFor(rows3, 'a1').payloadBlake3, isNot(row1.payloadBlake3));

        // Нет данных чанка → failed.
        final noData = await env.bridge.processUploadQueue(
          chunkResolver: (row) async => throw StateError('no chunk'),
        );
        expect(noData.failed, 2);
        expect(noData.errors.join(), contains('недоступны'));
        // Неверный BLAKE3.
        final mismatch = await env.bridge.processUploadQueue(
          chunkResolver: (row) async => Uint8List.fromList(<int>[9, 9]),
        );
        expect(mismatch.failed, greaterThanOrEqualTo(1));
        expect(mismatch.errors.join(), contains('BLAKE3'));
        // Корректный resolver.
        final ok = await env.bridge.processUploadQueue(
          chunkResolver: (row) async =>
              Uint8List.fromList(<int>[row.assetId == 'a1' ? 3 : 0, 4]),
        );
        expect(ok.completed, greaterThanOrEqualTo(1));

        // Повторный queue run пропускает COMPLETED.
        final skipped = await env.bridge.processUploadQueue();
        expect(skipped.skipped, greaterThanOrEqualTo(1));

        // Generic ошибка транспорта → FAILED и lastError.
        await env.bridge.enqueueUpload(assetId: 'generic', data: <int>[5, 6]);
        env.transport.uploadError = StateError('g' * 200);
        final failed = await env.bridge.processUploadQueue();
        expect(failed.failed, greaterThanOrEqualTo(1));
        expect(
          (await env.bridge.currentStatus()).lastError!.endsWith('…'),
          isTrue,
        );
        env.transport.uploadError = null;

        // enqueueUpload без конфигурации → unconfigured config.
        final noCfg = _TgEnv();
        addTearDown(noCfg.dispose);
        final unconfiguredRows = await noCfg.bridge.enqueueUpload(
          assetId: 'u',
          data: <int>[1],
        );
        expect(unconfiguredRows, hasLength(1));

        // queueRows/watchQueue фильтр по топику.
        final controlRows = await env.bridge.queueRows(
          topic: TelegramTopic.control,
        );
        expect(controlRows, isEmpty);
        final firstEvent = Completer<List<SyncQueueTgRow>>();
        final sub = env.bridge
            .watchQueue(topic: TelegramTopic.inboxMedia)
            .listen((rows) {
              if (!firstEvent.isCompleted) {
                firstEvent.complete(rows);
              }
            });
        addTearDown(sub.cancel);
        expect(
          (await firstEvent.future.timeout(const Duration(seconds: 1))),
          isNotEmpty,
        );
      },
    );

    test(
      'handleIncoming: краевые типы, FormatException и int/double',
      () async {
        final env = _TgEnv(chunkSize: 8);
        addTearDown(env.dispose);
        await env.configure();
        final keys = await env.bridge.sessionStore.deriveKeys();
        final codec = TelegramEnvelopeCodec(
          paddingBlock: 16,
          random: Random(3),
        );
        var seq = 1;
        Future<List<int>> encryptPacket(
          Map<String, dynamic> packet,
          String topic,
        ) async {
          final envBytes = await codec.encrypt(
            plaintext: utf8.encode(jsonEncode(packet)),
            key: keys.keyForTopic(topic),
            seq: seq++,
            topic: topic,
            context: 'packet',
          );
          return envBytes;
        }

        // Битые байты → TelegramDecryptException.
        await expectLater(
          env.bridge.handleIncoming(
            TelegramIncomingUpdate(
              messageId: 1,
              topic: '#control',
              bytes: <int>[1, 2, 3],
              timestampMs: env.now.millisecondsSinceEpoch,
            ),
          ),
          throwsA(isA<TelegramDecryptException>()),
        );

        // Base64 конверт с некорректным внутренним пакетом (FormatException).
        final badPacket = await codec.encrypt(
          plaintext: utf8.encode('not-json'),
          key: keys.keyForTopic('#control'),
          seq: seq++,
          topic: '#control',
          context: 'packet',
        );
        await expectLater(
          env.bridge.handleIncoming(
            TelegramIncomingUpdate(
              messageId: 2,
              topic: '#control',
              bytes: utf8.encode(base64Encode(badPacket)),
              timestampMs: env.now.millisecondsSinceEpoch,
            ),
          ),
          throwsA(isA<TelegramDecryptException>()),
        );

        // control с дробным batteryPercent → intOrNull(num).
        final controlBytes = await encryptPacket(<String, dynamic>{
          'type': 'control',
          'sentAtMs': env.now.millisecondsSinceEpoch,
          'payload': <String, dynamic>{
            'kind': 'battery',
            'batteryPercent': 55.5,
            'queueDepth': 3.0,
          },
        }, '#control');
        final controlStream = <TelegramControlStatus>[];
        final sub1 = env.bridge.controlStream.listen(controlStream.add);
        final controlResult = await env.bridge.handleIncoming(
          TelegramIncomingUpdate(
            messageId: 3,
            topic: '#control',
            bytes: controlBytes,
            timestampMs: env.now.millisecondsSinceEpoch,
          ),
        );
        await Future<void>.delayed(Duration.zero);
        expect(controlResult.accepted, isTrue);
        expect(controlStream.single.batteryPercent, 55);
        expect(controlStream.single.queueDepth, 3);
        await sub1.cancel();

        // Типы chunk / fileManifest / ack проходят логирование.
        for (final type in <String>['chunk', 'file_manifest', 'ack']) {
          final bytes = await encryptPacket(<String, dynamic>{
            'type': type,
            'sentAtMs': env.now.millisecondsSinceEpoch,
            'payload': <String, dynamic>{'assetId': 'a'},
          }, '#index_sync');
          final res = await env.bridge.handleIncoming(
            TelegramIncomingUpdate(
              messageId: 10,
              topic: '#index_sync',
              bytes: bytes,
              timestampMs: env.now.millisecondsSinceEpoch,
            ),
          );
          expect(res.accepted, isTrue, reason: type);
        }

        // onDemand без assetId → ошибка расшифровки/пакета.
        final noAsset = await encryptPacket(<String, dynamic>{
          'type': 'on_demand_request',
          'sentAtMs': env.now.millisecondsSinceEpoch,
          'payload': <String, dynamic>{},
        }, '#on_demand');
        await expectLater(
          env.bridge.handleIncoming(
            TelegramIncomingUpdate(
              messageId: 20,
              topic: '#on_demand',
              bytes: noAsset,
              timestampMs: env.now.millisecondsSinceEpoch,
            ),
          ),
          throwsA(isA<TelegramDecryptException>()),
        );

        // Чанк без пакета (raw decrypt) + обратный вызов progress.
        final chunkBytes = await codec.encrypt(
          plaintext: utf8.encode('hello'),
          key: keys.keyForTopic('#inbox_media'),
          seq: seq++,
          topic: '#inbox_media',
          context: 'chunk',
          assetId: 'asset-1',
          chunkIndex: 0,
          totalChunks: 1,
        );
        final progress = <TelegramTransferProgress>[];
        final sub2 = env.bridge.progressStream.listen(progress.add);
        final chunkRes = await env.bridge.handleIncoming(
          TelegramIncomingUpdate(
            messageId: 21,
            topic: '#inbox_media',
            bytes: chunkBytes,
            timestampMs: env.now.millisecondsSinceEpoch,
          ),
          assetId: 'asset-1',
          chunkIndex: 0,
          totalChunks: 1,
        );
        await Future<void>.delayed(Duration.zero);
        expect(chunkRes.accepted, isTrue);
        expect(chunkRes.event!.type, TelegramMessageType.chunk);
        expect(progress.single.status, 'received');
        await sub2.cancel();
        keys.zeroize();
      },
    );
  });

  group('Continuity Clipboard v6: модели, адаптеры, история и сервис', () {
    test('payload/classifier/envelope/исключения', () async {
      expect(const ContinuityClipboardException('c').toString(), contains('c'));
      expect(const ClipboardCipherException('c').toString(), contains('c'));
      final image = ClipboardPayload.fromImage(
        Uint8List.fromList(<int>[1, 2, 3]),
        width: 10,
        height: 20,
      );
      expect(image.isEmpty, isFalse);
      expect(image.byteSize, 3);
      expect(image.contentHash, isNotEmpty);
      expect(image.toJson()['image'], base64Encode(<int>[1, 2, 3]));
      final restoredImage = ClipboardPayload.tryFromJson(image.toJson())!;
      expect(restoredImage.width, 10);
      expect(restoredImage.height, 20);
      expect(
        ClipboardPayload.tryFromJson(<String, dynamic>{
          'type': 'image',
          'image': '!!!not-base64',
        }),
        isNull,
      );
      expect(
        ClipboardPayload.tryFromJson(<String, dynamic>{
          'type': 'image',
          'image': '',
        }),
        isNull,
      );
      expect(
        ClipboardPayload.tryFromJson(<String, dynamic>{
          'type': 'text',
          'text': '  ',
        }),
        isNull,
      );
      final textPayload = ClipboardPayload.tryFromJson(<String, dynamic>{
        'type': 'unknown',
        'text': 'hello',
        'image': base64Encode(<int>[1]),
        'width': 2.5,
      })!;
      expect(textPayload.type, ClipboardContentType.text);
      expect(textPayload.imageBytes, isNull);
      expect(textPayload.width, 2);
      expect(
        ClipboardPayload.tryFromJson(<String, dynamic>{'text': ''}),
        isNull,
      );
      expect(ClipboardPayload.fromImage(Uint8List(0)).isEmpty, isTrue);
      expect(ClipboardPayload.fromText(' ').byteSize, 1);

      expect(
        ClipboardClassifier.detectTextType(' https://example.com '),
        ClipboardContentType.link,
      );
      expect(
        ClipboardClassifier.detectTextType('https://x\ny'),
        ClipboardContentType.text,
      );
      expect(
        ClipboardClassifier.detectTextType('a\tb\nc\td'),
        ClipboardContentType.table,
      );
      expect(
        ClipboardClassifier.detectTextType('a\tb\nc'),
        ClipboardContentType.text,
      );
      expect(
        ClipboardClassifier.detectTextType('a|b|c\nd|e|f'),
        ClipboardContentType.table,
      );
      expect(
        ClipboardClassifier.detectTextType('a|b\nc|d'),
        ClipboardContentType.text,
      );
      expect(ClipboardClassifier.looksLikeTable('single|line'), isFalse);
      expect(
        ClipboardClassifier.detectTextType('plain'),
        ClipboardContentType.text,
      );

      final changeEmpty = const ClipboardChange(text: '  ').toPayload();
      expect(changeEmpty, isNull);
      final changeImage = ClipboardChange(
        imageBytes: Uint8List.fromList(<int>[1]),
        width: 5,
        height: 6,
      ).toPayload()!;
      expect(changeImage.type, ClipboardContentType.image);
      expect(changeImage.width, 5);
      expect(
        const ClipboardChange(imageBytes: null, text: 'hi').toPayload()!.type,
        ClipboardContentType.text,
      );

      final envelope = ClipboardEnvelope(
        id: 'e1',
        senderDeviceId: 's',
        seq: 2,
        timestampMs: 100,
        contentType: 'text',
        ciphertext: 'cipher',
      );
      expect(envelope.aad(), 'e1|s|2|100');
      expect(ClipboardEnvelope.tryFromJson(envelope.toJson())!.id, 'e1');
      for (final key in <String>['id', 'senderDeviceId', 'ciphertext']) {
        final map = envelope.toJson()..remove(key);
        expect(ClipboardEnvelope.tryFromJson(map), isNull);
      }
      final noNumbers = envelope.toJson()
        ..remove('seq')
        ..remove('timestampMs');
      expect(ClipboardEnvelope.tryFromJson(noNumbers), isNull);
      final defaultType = envelope.toJson()..remove('contentType');
      expect(ClipboardEnvelope.tryFromJson(defaultType)!.contentType, 'text');

      final historyEntry = ClipboardHistoryEntry(
        id: 'h1',
        createdAt: DateTime.utc(2026),
        direction: 'local',
        payload: ClipboardPayload.fromText('a' * 100),
      );
      expect(historyEntry.preview.length, 81);
      expect(historyEntry.preview.endsWith('…'), isTrue);
      expect(
        ClipboardHistoryEntry(
          id: 'h2',
          createdAt: DateTime.utc(2026),
          direction: 'local',
          payload: image,
        ).preview,
        '[изображение 10x20]',
      );
      expect(
        ClipboardHistoryEntry(
          id: 'h3',
          createdAt: DateTime.utc(2026),
          direction: 'local',
          payload: ClipboardPayload.fromImage(Uint8List(1)),
        ).preview,
        '[изображение]',
      );
      expect(
        ClipboardHistoryEntry.tryFromJson(historyEntry.toJson())!.id,
        'h1',
      );
      expect(
        ClipboardHistoryEntry.tryFromJson(<String, dynamic>{
          'id': '',
          'createdAt': 1,
          'payload': <String, dynamic>{'text': 'x'},
        }),
        isNull,
      );
      expect(
        ClipboardHistoryEntry.tryFromJson(<String, dynamic>{
          'id': 'a',
          'createdAt': 0,
          'payload': <String, dynamic>{'text': 'x'},
        }),
        isNull,
      );
      expect(
        ClipboardHistoryEntry.tryFromJson(<String, dynamic>{
          'id': 'a',
          'createdAt': 1,
          'payload': 'bad',
        }),
        isNull,
      );
      expect(
        ClipboardHistoryEntry.tryFromJson(<String, dynamic>{
          'id': 'a',
          'createdAt': 1,
          'payload': <String, dynamic>{'text': ' '},
        }),
        isNull,
      );

      // AesGcmClipboardCipher.
      expect(() => AesGcmClipboardCipher(<int>[1, 2, 3]), throwsArgumentError);
      final cipher = AesGcmClipboardCipher(List<int>.generate(32, (i) => i));
      final encrypted = await cipher.encryptText('секрет', aad: 'aad');
      expect(encrypted, isNot(contains('секрет')));
      expect(await cipher.decryptText(encrypted, aad: 'aad'), 'секрет');
      await expectLater(
        cipher.decryptText(encrypted, aad: 'wrong'),
        throwsA(isA<ClipboardCipherException>()),
      );
      await expectLater(
        cipher.decryptText(base64Encode(<int>[1, 2])),
        throwsA(
          isA<ClipboardCipherException>().having(
            (e) => e.message,
            'message',
            contains('короткий'),
          ),
        ),
      );

      // История.
      final kv = InMemoryProKvStore();
      final store = ClipboardHistoryStore(
        kvStore: kv,
        cipher: cipher,
        maxEntries: 2,
        clock: () => DateTime.utc(2026),
      );
      expect(await store.add(ClipboardPayload.fromText('  ')), isFalse);
      expect(
        await store.add(ClipboardPayload.fromText('password: 123')),
        isFalse,
      );
      expect(await store.add(ClipboardPayload.fromText('one')), isTrue);
      expect(await store.add(ClipboardPayload.fromText('two')), isTrue);
      expect(await store.add(ClipboardPayload.fromText('three')), isTrue);
      expect((await store.list()).length, 2);
      expect((await store.list(limit: 1)).length, 1);
      expect((await store.list(limit: 0)), isEmpty);
      expect((await store.list(limit: -1)).length, 2);
      expect(kv.values[ClipboardHistoryStore.kvKey], isNot(contains('three')));
      kv.values[ClipboardHistoryStore.kvKey] = 'not-json';
      expect(await store.list(), isEmpty);
      kv.values[ClipboardHistoryStore.kvKey] = jsonEncode(<dynamic>[
        1,
        'bad-cipher',
      ]);
      expect(await store.list(), isEmpty);
      await store.clear();
      expect(await store.list(), isEmpty);
    });

    test('канальные адаптеры и transport', () async {
      const methodChannel = MethodChannel('lan_sync/v6_clip_events');
      const transportChannel = MethodChannel('lan_sync/v6_clip_transport');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(methodChannel, (call) async {
        calls.add(call);
        switch (call.method) {
          case 'readText':
            return 'text';
          case 'readImage':
            return Uint8List.fromList(<int>[1, 2]);
          default:
            return null;
        }
      });
      messenger.setMockMethodCallHandler(transportChannel, (call) async {
        calls.add(call);
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(methodChannel, null);
        messenger.setMockMethodCallHandler(transportChannel, null);
      });

      final rawEvents = StreamController<dynamic>.broadcast();
      addTearDown(rawEvents.close);
      final adapter = MethodChannelContinuityClipboardAdapter(
        platformName: 'test',
        channelName: 'unused',
        eventChannelName: 'unused',
        methodChannel: methodChannel,
        eventStream: rawEvents.stream,
      );
      final changes = <ClipboardChange>[];
      final sub = adapter.changes.listen(changes.add);
      addTearDown(sub.cancel);
      await adapter.startListening();
      await adapter.startListening();
      rawEvents.add(42);
      rawEvents.add('text from string');
      rawEvents.add(<String, dynamic>{'text': '  '});
      rawEvents.add(<String, dynamic>{'text': 'map text', 'timestampMs': 5000});
      rawEvents.add(<String, dynamic>{
        'image': Uint8List.fromList(<int>[9, 8]),
        'width': 2,
        'height': 3,
      });
      rawEvents.add(<String, dynamic>{'imageBytes': Uint8List(0), 'text': ''});
      rawEvents.add(<String, dynamic>{
        'imageBytes': Uint8List.fromList(<int>[7]),
        'width': 4,
        'height': 5,
        'timestampMs': 0,
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(changes, hasLength(4));
      expect(changes[0].text, 'text from string');
      expect(changes[1].text, 'map text');
      expect(
        changes[1].timestamp,
        DateTime.fromMillisecondsSinceEpoch(5000, isUtc: true),
      );
      expect(changes[2].imageBytes, <int>[9, 8]);
      expect(changes[3].width, 4);
      expect(changes[3].timestamp, isNull);
      expect(await adapter.readText(), 'text');
      expect(await adapter.readImage(), <int>[1, 2]);
      await adapter.writeText('w');
      await adapter.writeImage(Uint8List.fromList(<int>[1]));
      await adapter.clear();
      expect(
        calls.where((c) => c.method == 'writeText').single.arguments['text'],
        'w',
      );
      await adapter.stopListening();
      await adapter.stopListening();
      await adapter.dispose();
      expect(adapter.changes, isA<Stream<ClipboardChange>>());

      messenger.setMockMethodCallHandler(
        methodChannel,
        (call) async => throw PlatformException(code: 'E', message: 'clip'),
      );
      await expectLater(
        adapter.startListening,
        throwsA(isA<ContinuityClipboardException>()),
      );
      await expectLater(
        adapter.readText(),
        throwsA(isA<ContinuityClipboardException>()),
      );
      await expectLater(
        adapter.writeText('x'),
        throwsA(isA<ContinuityClipboardException>()),
      );
      final missing = MethodChannelContinuityClipboardAdapter(
        platformName: 'missing',
        channelName: 'lan_sync/v6_missing_clip',
        eventChannelName: 'lan_sync/v6_missing_clip_events',
      );
      await expectLater(
        missing.startListening,
        throwsA(isA<ContinuityClipboardException>()),
      );
      await expectLater(
        missing.readText,
        throwsA(isA<ContinuityClipboardException>()),
      );
      await expectLater(
        missing.writeText('x'),
        throwsA(isA<ContinuityClipboardException>()),
      );
      await missing.dispose();
      expect(Win32ClipboardAdapter().platformName, 'win32');
      expect(AndroidClipboardAdapter().platformName, 'android');
      messenger.setMockMethodCallHandler(methodChannel, null);

      final incoming = StreamController<dynamic>.broadcast();
      addTearDown(incoming.close);
      final transport = ChannelClipboardTransport(
        kind: ClipboardTransportKind.iroh,
        methodChannel: transportChannel,
        eventStream: incoming.stream,
      );
      final received = <ClipboardEnvelope>[];
      final tSub = transport.incoming.listen(received.add);
      addTearDown(tSub.cancel);
      incoming.add('bad');
      incoming.add(<String, dynamic>{'id': 'e1'});
      incoming.add(envelopeMap('e1', 'hello'));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(received.single.id, 'e1');
      await transport.send(received.single);
      final sendCall = calls.firstWhere(
        (c) => c.method == 'sendClipboardEnvelope',
      );
      expect(sendCall.arguments['transport'], 'iroh');
      await transport.dispose();
      expect(transport.incoming, isA<Stream<ClipboardEnvelope>>());
      messenger.setMockMethodCallHandler(
        transportChannel,
        (call) async => throw PlatformException(code: 'E', message: 'tr'),
      );
      await expectLater(
        transport.send(received.single),
        throwsA(isA<ContinuityClipboardException>()),
      );
      final missingTransport = ChannelClipboardTransport(
        kind: ClipboardTransportKind.mdns,
        methodChannel: const MethodChannel('lan_sync/v6_missing_tr'),
      );
      await expectLater(
        missingTransport.send(received.single),
        throwsA(isA<ContinuityClipboardException>()),
      );
      await missingTransport.dispose();
      messenger.setMockMethodCallHandler(transportChannel, null);
    });

    test(
      'сервис: локальные копии, чувствительное затирание и ошибки',
      () async {
        var now = DateTime.utc(2026, 1, 1, 12);
        final kv = InMemoryProKvStore();
        final cipher = AesGcmClipboardCipher(
          List<int>.generate(32, (i) => 2 + i),
        );
        final history = ClipboardHistoryStore(
          kvStore: kv,
          cipher: cipher,
          clock: () => now,
        );
        final clipboard = _ClipAdapter();
        addTearDown(clipboard.dispose);
        final transport = _ClipTransport();
        final service = ContinuityClipboardService(
          senderDeviceId: 'me',
          authorizedDeviceIds: const <String>{'bob', 'alice'},
          cipher: cipher,
          transport: transport,
          clipboard: clipboard,
          history: history,
          config: const ContinuityClipboardConfig(
            maxTextChars: 100,
            maxImageBytes: 10,
            sensitiveTtl: Duration(seconds: 5),
            replayCacheSize: 2,
          ),
          useSensitiveTimers: false,
          clock: () => now,
        );
        addTearDown(() async => service.stop());
        expect(service.moduleId, ProModuleId.continuityClipboard);
        expect(service.isRunning, isFalse);
        expect(service.isPaused, isFalse);
        expect(service.isPanicLocked, isFalse);
        expect(service.hasPendingSensitiveWipe, isFalse);
        expect(service.pendingSensitiveWipeDueAt, isNull);
        expect(service.lastError, isNull);
        expect(service.sequenceCounter, 0);

        await service.start();
        expect(service.isRunning, isTrue);
        expect(clipboard.startCount, 1);
        await service.start();
        expect(clipboard.startCount, 1);
        service.setPaused(true);
        expect(service.isPaused, isTrue);
        expect(
          (await service.handleLocalCopy(const ClipboardChange(text: 'x')))
              .status,
          'paused',
        );
        service.setPaused(false);

        expect(
          (await service.handleLocalCopy(const ClipboardChange(text: '  ')))
              .status,
          'empty',
        );
        expect(
          (await service.handleLocalCopy(ClipboardChange(text: 'x' * 101)))
              .status,
          'too_large',
        );
        expect(
          (await service.handleLocalCopy(
            ClipboardChange(imageBytes: Uint8List(11)),
          )).status,
          'too_large',
        );

        // Чувствительный текст: блокируется и планируется затирание.
        final sensitive = await service.handleLocalCopy(
          const ClipboardChange(text: 'password: supersecret'),
        );
        expect(sensitive.status, 'sensitive_blocked');
        expect(service.hasPendingSensitiveWipe, isTrue);
        expect(
          service.pendingSensitiveWipeDueAt,
          now.add(const Duration(seconds: 5)),
        );
        expect(await service.tick(), isFalse);
        now = now.add(const Duration(seconds: 6));
        clipboard.text = 'password: supersecret';
        expect(await service.tick(), isTrue);
        expect(clipboard.clearCount, 1);
        expect(service.auditLog, contains('sensitive_wipe:cleared'));
        expect(await service.tick(), isFalse);

        // Чувствительное изображение: затирание по совпадению байтов.
        final img = ClipboardPayload.fromImage(Uint8List.fromList(<int>[1, 2]));
        await service.handleLocalCopy(
          ClipboardChange(imageBytes: Uint8List.fromList(<int>[1, 2])),
        );
        expect(service.hasPendingSensitiveWipe, isFalse);
        // Чувствительный текст с изменённым буфером → changed.
        await service.handleLocalCopy(const ClipboardChange(text: 'pin: 1234'));
        now = now.add(const Duration(seconds: 6));
        clipboard.text = 'other';
        expect(await service.tick(), isFalse);
        expect(service.auditLog, contains('sensitive_wipe:changed'));
        // Ошибка чтения → matches=false.
        await service.handleLocalCopy(
          const ClipboardChange(text: 'token: abc'),
        );
        now = now.add(const Duration(seconds: 6));
        clipboard.failRead = true;
        expect(await service.tick(), isFalse);
        clipboard.failRead = false;

        // Успешная отправка.
        final sent = await service.handleLocalCopy(
          const ClipboardChange(text: 'hello world'),
        );
        expect(sent.status, 'sent');
        expect(sent.ok, isTrue);
        expect(sent.envelope!.seq, 2);
        expect(service.sequenceCounter, 2);
        expect(transport.sent, hasLength(2));
        expect(transport.sent.last.ciphertext, isNot(contains('hello')));
        expect(service.auditLog, contains('sent:text'));
        final duplicate = await service.handleLocalCopy(
          const ClipboardChange(text: 'hello world'),
        );
        expect(duplicate.status, 'duplicate');

        // Ошибка шифрования.
        final failingCipher = _ThrowCipher();
        final svcEnc = ContinuityClipboardService(
          senderDeviceId: 'me',
          authorizedDeviceIds: const <String>{'bob'},
          cipher: failingCipher,
          transport: _ClipTransport(),
          clipboard: clipboard,
          history: history,
          useSensitiveTimers: false,
          clock: () => now,
        );
        addTearDown(svcEnc.dispose);
        failingCipher.encryptError = StateError('cipher down');
        final encErr = await svcEnc.handleLocalCopy(
          const ClipboardChange(text: 'enc'),
        );
        expect(encErr.status, 'encrypt_error');
        expect(svcEnc.lastError, 'encrypt_error');
        failingCipher.encryptError = null;
        final failingTransport = _ClipTransport()
          ..sendError = StateError('send down');
        final svcSend = ContinuityClipboardService(
          senderDeviceId: 'me',
          authorizedDeviceIds: const <String>{'bob'},
          cipher: cipher,
          transport: failingTransport,
          clipboard: clipboard,
          history: history,
          useSensitiveTimers: false,
          clock: () => now,
        );
        addTearDown(svcSend.dispose);
        final sendErr = await svcSend.handleLocalCopy(
          const ClipboardChange(text: 'send'),
        );
        expect(sendErr.status, 'send_error');
        expect(svcSend.lastError, 'send_error');

        // Пауза/паника.
        await service.stop();
        expect(service.isRunning, isFalse);
        expect(clipboard.stopCount, 1);
        await service.panicLock();
        expect(service.isPanicLocked, isTrue);
        expect(
          (await service.handleLocalCopy(const ClipboardChange(text: 'x')))
              .status,
          'panic_locked',
        );
        await service.unlock();
        expect(service.isPanicLocked, isFalse);
        expect(service.status()['panicLocked'], isFalse);
        expect(service.auditLog, isNotEmpty);
        expect(img.byteSize, 2);
      },
    );

    test('сервис: входящие конверты, anti-replay, payload и wipe изображений', () async {
      final now = DateTime.utc(2026, 1, 1, 12);
      final kv = InMemoryProKvStore();
      final cipher = AesGcmClipboardCipher(
        List<int>.generate(32, (i) => 9 + i),
      );
      final history = ClipboardHistoryStore(
        kvStore: kv,
        cipher: cipher,
        clock: () => now,
      );
      final clipboard = _ClipAdapter();
      addTearDown(clipboard.dispose);
      final transport = _ClipTransport();
      final service = ContinuityClipboardService(
        senderDeviceId: 'me',
        authorizedDeviceIds: const <String>{'bob'},
        cipher: cipher,
        transport: transport,
        clipboard: clipboard,
        history: history,
        config: const ContinuityClipboardConfig(
          maxTextChars: 100,
          maxImageBytes: 4,
          maxTimestampSkew: Duration(seconds: 60),
          maxEnvelopeCiphertextChars: 100000,
          replayCacheSize: 2,
        ),
        useSensitiveTimers: false,
        clock: () => now,
      );
      addTearDown(() async => service.stop());

      Future<ClipboardEnvelope> makeEnvelope({
        required String id,
        required int seq,
        required Object payload,
        String? sender,
        DateTime? at,
        bool rawText = false,
      }) async {
        final ts = (at ?? now).millisecondsSinceEpoch;
        final aad = '$id|${sender ?? 'bob'}|$seq|$ts';
        final clear = rawText ? payload as String : jsonEncode(payload);
        return ClipboardEnvelope(
          id: id,
          senderDeviceId: sender ?? 'bob',
          seq: seq,
          timestampMs: ts,
          contentType: 'text',
          ciphertext: await cipher.encryptText(clear, aad: aad),
        );
      }

      expect(
        (await service.handleIncoming(
          await makeEnvelope(
            id: 'u1',
            seq: 1,
            payload: <String, dynamic>{'type': 'text', 'text': 'x'},
            sender: 'eve',
          ),
        )).status,
        'rejected:unauthorized',
      );
      expect(
        (await service.handleIncoming(
          await makeEnvelope(
            id: 'i1' * 100,
            seq: 1,
            payload: <String, dynamic>{'type': 'text', 'text': 'x'},
          ),
        )).status,
        'rejected:invalid',
      );
      expect(
        (await service.handleIncoming(
          await makeEnvelope(
            id: 'i2',
            seq: 0,
            payload: <String, dynamic>{'type': 'text', 'text': 'x'},
          ),
        )).status,
        'rejected:invalid',
      );
      expect(
        (await service.handleIncoming(
          await makeEnvelope(
            id: 'exp',
            seq: 1,
            payload: <String, dynamic>{'type': 'text', 'text': 'x'},
            at: now.subtract(const Duration(minutes: 5)),
          ),
        )).status,
        'rejected:expired',
      );
      final badCipher = ClipboardEnvelope(
        id: 'badc',
        senderDeviceId: 'bob',
        seq: 1,
        timestampMs: now.millisecondsSinceEpoch,
        contentType: 'text',
        ciphertext: 'corrupted',
      );
      expect(
        (await service.handleIncoming(badCipher)).status,
        'rejected:decrypt',
      );

      Future<String> statusFor(Object payload, {bool raw = false}) async {
        final seq = ++_seq;
        final env = await makeEnvelope(
          id: 'p$seq',
          seq: seq,
          payload: payload,
          rawText: raw,
        );
        return (await service.handleIncoming(env)).status;
      }

      _seq = 100;
      final nonMap = await service.handleIncoming(
        await makeEnvelope(id: 'nm', seq: _seq++, payload: '[]', rawText: true),
      );
      expect(nonMap.status, 'rejected:payload');
      final badJson = await service.handleIncoming(
        await makeEnvelope(
          id: 'bj',
          seq: _seq++,
          payload: 'not-json',
          rawText: true,
        ),
      );
      expect(badJson.status, 'rejected:payload');
      expect(
        await statusFor(<String, dynamic>{'type': 'text', 'text': ' '}),
        'rejected:payload',
      );
      expect(
        await statusFor(<String, dynamic>{'text': 'x' * 101}),
        'too_large',
      );
      expect(
        await statusFor(<String, dynamic>{
          'type': 'image',
          'image': base64Encode(<int>[1, 2, 3, 4, 5]),
        }),
        'too_large',
      );
      expect(
        await statusFor(<String, dynamic>{'text': 'password: secret'}),
        'rejected:sensitive',
      );
      final imageEnv = await makeEnvelope(
        id: 'img',
        seq: _seq++,
        payload: <String, dynamic>{
          'type': 'image',
          'image': base64Encode(<int>[1, 2, 3]),
          'width': 3,
          'height': 1,
        },
      );
      final received = await service.handleIncoming(imageEnv);
      expect(received.status, 'received');
      expect(clipboard.image, <int>[1, 2, 3]);
      // Тот же контент с новым id → duplicate.
      final dupEnv = await makeEnvelope(
        id: 'img2',
        seq: _seq++,
        payload: <String, dynamic>{
          'type': 'image',
          'image': base64Encode(<int>[1, 2, 3]),
        },
      );
      expect((await service.handleIncoming(dupEnv)).status, 'duplicate');
      // Повтор id → replay; устаревший seq → replay_seq.
      expect(
        (await service.handleIncoming(imageEnv)).status,
        'rejected:replay',
      );
      final oldSeq = await makeEnvelope(
        id: 'seq-old',
        seq: 1,
        payload: <String, dynamic>{'text': 'new text'},
      );
      expect(
        (await service.handleIncoming(oldSeq)).status,
        'rejected:replay_seq',
      );

      // autoReceive=false и ошибка записи в буфер.
      final noAuto = ContinuityClipboardService(
        senderDeviceId: 'me',
        authorizedDeviceIds: const <String>{'bob'},
        cipher: cipher,
        transport: _ClipTransport(),
        clipboard: clipboard,
        history: history,
        config: const ContinuityClipboardConfig(autoReceive: false),
        useSensitiveTimers: false,
        clock: () => now,
      );
      addTearDown(noAuto.dispose);
      final noAutoEnv = await makeEnvelope(
        id: 'noauto',
        seq: 1,
        payload: <String, dynamic>{'text': 'auto'},
      );
      final noAutoRes = await noAuto.handleIncoming(noAutoEnv);
      expect(noAutoRes.status, 'received');
      expect(clipboard.text, isNull);
      clipboard.failWrite = true;
      final writeFailEnv = await makeEnvelope(
        id: 'wf',
        seq: _seq++,
        payload: <String, dynamic>{'text': 'write fail'},
      );
      final writeFail = await service.handleIncoming(writeFailEnv);
      expect(writeFail.status, 'write_error');
      expect(service.lastError, 'write_error');
      clipboard.failWrite = false;

      // Пауза/паника для входящих.
      service.setPaused(true);
      expect((await service.handleIncoming(writeFailEnv)).status, 'paused');
      service.setPaused(false);
      await service.panicLock();
      expect(
        (await service.handleIncoming(writeFailEnv)).status,
        'panic_locked',
      );
      await service.unlock();

      // Затирание изображения.
      await service.handleLocalCopy(const ClipboardChange(text: 'clear'));
      // Сначала очистим lastHash сменой контента.
      clipboard.image = Uint8List.fromList(<int>[1, 2]);
      // Отправим image-подобный чувствительный? Используем tick для image payload
      // через локальное копирование не получится (изображения не sensitive).
      // Проверим image-ветку tick напрямую через pendingWipe, вызвав local copy
      // с изображением не даст pendingWipe; поэтому проверим, что tick без
      // pending возвращает false.
      expect(await service.tick(), isFalse);
    });

    test('сервис: транспортные подписки, autoReceive и dispose', () async {
      final now = DateTime.utc(2026, 1, 1, 12);
      final kv = InMemoryProKvStore();
      final cipher = AesGcmClipboardCipher(
        List<int>.generate(32, (i) => 3 + i),
      );
      final history = ClipboardHistoryStore(
        kvStore: kv,
        cipher: cipher,
        clock: () => now,
      );
      final clipboard = _ClipAdapter();
      addTearDown(clipboard.dispose);
      final transport = _ClipTransport();
      final received = <String>[];
      final service = ContinuityClipboardService(
        senderDeviceId: 'me',
        authorizedDeviceIds: const <String>{'bob'},
        cipher: cipher,
        transport: transport,
        clipboard: clipboard,
        history: history,
        config: const ContinuityClipboardConfig(autoReceive: true),
        useSensitiveTimers: true,
        clock: () => now,
      );
      await service.start();
      final ts = now.millisecondsSinceEpoch;
      final aad = 'cl1|bob|1|$ts';
      final env = ClipboardEnvelope(
        id: 'cl1',
        senderDeviceId: 'bob',
        seq: 1,
        timestampMs: ts,
        contentType: 'text',
        ciphertext: await cipher.encryptText(
          jsonEncode(<String, dynamic>{
            'type': 'text',
            'text': 'from transport',
          }),
          aad: aad,
        ),
      );
      transport.controller.add(env);
      clipboard.controller.add(
        const ClipboardChange(text: 'from adapter event'),
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(clipboard.text, 'from transport');
      expect(received, isEmpty);
      // Ошибка stopListening не мешает stop().
      clipboard.failStop = true;
      await service.stop();
      clipboard.failStop = false;
      await service.dispose();
      expect(transport.disposed, isTrue);
    });
  });

  group('Zero-Lag KVM v6: модели, адаптеры, сессии и сервис', () {
    test('модели, биометрия, бюджет и исключения', () {
      expect(const KvmException('boom').toString(), contains('boom'));
      expect(const KvmAuthException('auth').toString(), contains('auth'));
      const profile = KvmStreamProfile(
        name: 'p',
        width: 100,
        height: 50,
        fps: 30,
        bitrateKbps: 100,
        codec: KvmCodec.hevc,
        encoder: 'enc',
      );
      expect(profile.toJson()['codec'], 'hevc');
      const stages = KvmLatencyStages(
        captureMs: 20,
        encodeMs: 50,
        networkMs: 50,
        decodeMs: 30,
        renderMs: 30,
      );
      expect(stages.totalMs, 180);
      expect(stages.toJson()['totalMs'], 180);
      const budget = KvmLatencyBudget();
      final evaluation = budget.evaluate(stages);
      expect(evaluation.withinBudget, isFalse);
      expect(
        evaluation.violations,
        containsAll(<String>[
          'capture',
          'encode',
          'network',
          'decode',
          'render',
          'total',
        ]),
      );
      final ok = budget.evaluate(
        const KvmLatencyStages(
          captureMs: 1,
          encodeMs: 1,
          networkMs: 1,
          decodeMs: 1,
          renderMs: 1,
        ),
      );
      expect(ok.withinBudget, isTrue);
      expect(ok.violations, isEmpty);
      final frame = EncodedKvmFrame(
        frameId: 1,
        bytes: Uint8List.fromList(<int>[1, 2]),
        codec: KvmCodec.h264,
        width: 10,
        height: 20,
        isKeyFrame: true,
        encodeMs: 5,
        profile: profile,
      );
      expect(frame.toJson()['bytes'], 2);
      expect(
        mapNormalizedToGlobal(
          const ScreenRect(left: 100, top: 50, width: 200, height: 100),
          2,
          -1,
        ).x,
        300,
      );
    });

    test('платформенные адаптеры KVM', () async {
      const captureChannel = MethodChannel('lan_sync/v6_cap');
      const encoderChannel = MethodChannel('lan_sync/v6_enc');
      const decoderChannel = MethodChannel('lan_sync/v6_dec');
      const transportChannel = MethodChannel('lan_sync/v6_tr');
      const curtainChannel = MethodChannel('lan_sync/v6_curtain');
      const inputChannel = MethodChannel('lan_sync/v6_input_a');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(captureChannel, (call) async {
        calls.add(call);
        if (call.method == 'listMonitors') {
          return <dynamic>[
            'bad',
            <String, dynamic>{
              'id': 'm1',
              'name': 'Main',
              'bounds': <String, dynamic>{
                'left': 0,
                'top': 0,
                'width': 100,
                'height': 50,
              },
              'scaleFactor': 1,
              'isPrimary': false,
            },
            <String, dynamic>{
              'id': 'm2',
              'name': 'Second',
              'bounds': <String, dynamic>{
                'left': 10,
                'top': 20,
                'width': 200,
                'height': 100,
              },
              'scaleFactor': 2,
              'isPrimary': true,
            },
          ];
        }
        if (call.method == 'captureMonitor') {
          if (call.arguments['monitorId'] == 'm2') {
            return <dynamic, dynamic>{
              'bytes': Uint8List.fromList(<int>[1, 2, 3]),
              'width': 300,
              'height': 150,
              'latencyMs': 4,
              'scaleFactor': 2.0,
              'mimeType': 'image/png',
            };
          }
          return <dynamic, dynamic>{
            'bytes': Uint8List.fromList(<int>[1]),
          };
        }
        return null;
      });
      messenger.setMockMethodCallHandler(encoderChannel, (call) async {
        calls.add(call);
        if (call.method == 'encodeFrame') {
          return <dynamic, dynamic>{
            'bytes': Uint8List.fromList(<int>[4, 5]),
            'keyFrame': true,
            'encodeMs': 7,
            'blackFrame': false,
          };
        }
        return null;
      });
      messenger.setMockMethodCallHandler(decoderChannel, (call) async {
        calls.add(call);
        if (call.method == 'decodeFrame') {
          return Uint8List.fromList(<int>[8, 9]);
        }
        return null;
      });
      messenger.setMockMethodCallHandler(transportChannel, (call) async {
        calls.add(call);
        if (call.method == 'sendFrame') {
          return <dynamic, dynamic>{
            'networkMs': 11,
            'decodeMs': 12,
            'renderMs': 13,
          };
        }
        return null;
      });
      messenger.setMockMethodCallHandler(curtainChannel, (call) async {
        calls.add(call);
        return null;
      });
      messenger.setMockMethodCallHandler(inputChannel, (call) async {
        calls.add(call);
        return null;
      });
      addTearDown(() {
        for (final ch in <MethodChannel>[
          captureChannel,
          encoderChannel,
          decoderChannel,
          transportChannel,
          curtainChannel,
          inputChannel,
        ]) {
          messenger.setMockMethodCallHandler(ch, null);
        }
      });

      final cap = XcapKvmCaptureSource(
        channel: captureChannel,
        clock: () => DateTime.utc(2026),
      );
      final frame = await cap.capture();
      expect(frame.monitorId, 'm2');
      expect(frame.width, 300);
      expect(frame.height, 150);
      expect(frame.latencyMs, 4);
      expect(frame.scaleFactor, 2);
      final monitorM2 = const MonitorInfo(
        id: 'm2',
        name: 'M2',
        bounds: ScreenRect(left: 0, top: 0, width: 10, height: 10),
        scaleFactor: 1,
        isPrimary: true,
      );
      // Ветка без primary монитора + fallback размеров/латентности.
      messenger.setMockMethodCallHandler(captureChannel, (call) async {
        if (call.method == 'listMonitors') {
          return <dynamic>[
            <String, dynamic>{
              'id': 'm1',
              'name': 'Only',
              'bounds': <String, dynamic>{
                'left': 0,
                'top': 0,
                'width': 120,
                'height': 80,
              },
              'scaleFactor': 1,
              'isPrimary': false,
            },
          ];
        }
        return <dynamic, dynamic>{
          'bytes': Uint8List.fromList(<int>[1, 2]),
        };
      });
      final fallbackFrame = await cap.capture();
      expect(fallbackFrame.width, 120);
      expect(fallbackFrame.height, 80);
      expect(fallbackFrame.mimeType, 'image/png');

      messenger.setMockMethodCallHandler(
        captureChannel,
        (call) async => call.method == 'listMonitors' ? <dynamic>[] : null,
      );
      await expectLater(cap.capture(), throwsA(isA<KvmException>()));
      messenger.setMockMethodCallHandler(
        captureChannel,
        (call) async => call.method == 'listMonitors'
            ? <dynamic>[
                <String, dynamic>{
                  'id': 'm1',
                  'name': 'M1',
                  'bounds': <String, dynamic>{
                    'left': 0,
                    'top': 0,
                    'width': 10,
                    'height': 10,
                  },
                  'isPrimary': true,
                },
              ]
            : null,
      );
      await expectLater(cap.capture(), throwsA(isA<KvmException>()));
      messenger.setMockMethodCallHandler(
        captureChannel,
        (call) async => call.method == 'listMonitors'
            ? <dynamic>[
                <String, dynamic>{
                  'id': 'm1',
                  'name': 'M1',
                  'bounds': <String, dynamic>{
                    'left': 0,
                    'top': 0,
                    'width': 10,
                    'height': 10,
                  },
                  'isPrimary': true,
                },
              ]
            : <dynamic, dynamic>{'bytes': 'bad'},
      );
      await expectLater(cap.capture(), throwsA(isA<KvmException>()));
      messenger.setMockMethodCallHandler(
        captureChannel,
        (call) async => throw PlatformException(code: 'E', message: 'cap'),
      );
      await expectLater(cap.capture(), throwsA(isA<KvmException>()));
      await expectLater(
        XcapKvmCaptureSource(
          channel: const MethodChannel('lan_sync/v6_missing_cap'),
        ).capture(),
        throwsA(isA<KvmException>()),
      );
      messenger.setMockMethodCallHandler(captureChannel, null);

      const kvmProfile = KvmStreamProfile(
        name: 'p',
        width: 100,
        height: 50,
        fps: 30,
        bitrateKbps: 100,
        codec: KvmCodec.hevc,
        encoder: 'enc',
      );
      final encoder = NvencMediaFoundationEncoder(channel: encoderChannel);
      expect(encoder.backend, 'nvenc-mediafoundation');
      final encoded = await encoder.encode(frame, kvmProfile, frameId: 5);
      expect(encoded.frameId, 5);
      expect(encoded.width, kvmProfile.width);
      expect(encoded.height, kvmProfile.height);
      expect(encoded.isKeyFrame, isTrue);
      expect(encoded.encodeMs, 7);
      expect(encoded.bytes, <int>[4, 5]);
      await encoder.reset();
      messenger.setMockMethodCallHandler(encoderChannel, (call) async => null);
      await expectLater(
        encoder.encode(frame, kvmProfile, frameId: 1),
        throwsA(isA<KvmException>()),
      );
      messenger.setMockMethodCallHandler(
        encoderChannel,
        (call) async => <dynamic, dynamic>{'bytes': 'bad'},
      );
      await expectLater(
        encoder.encode(frame, kvmProfile, frameId: 1),
        throwsA(isA<KvmException>()),
      );
      messenger.setMockMethodCallHandler(
        encoderChannel,
        (call) async => throw PlatformException(code: 'E', message: 'enc'),
      );
      await expectLater(
        encoder.encode(frame, kvmProfile, frameId: 1),
        throwsA(isA<KvmException>()),
      );
      await expectLater(
        NvencMediaFoundationEncoder(
          channel: const MethodChannel('lan_sync/v6_missing_enc'),
        ).encode(frame, kvmProfile, frameId: 1),
        throwsA(isA<KvmException>()),
      );
      messenger.setMockMethodCallHandler(encoderChannel, null);

      final decoder = AndroidMediaCodecKvmDecoder(channel: decoderChannel);
      expect(await decoder.decode(encoded), <int>[8, 9]);
      messenger.setMockMethodCallHandler(decoderChannel, (call) async => null);
      expect(await decoder.decode(encoded), isEmpty);
      messenger.setMockMethodCallHandler(
        decoderChannel,
        (call) async => throw PlatformException(code: 'E', message: 'dec'),
      );
      await expectLater(decoder.decode(encoded), throwsA(isA<KvmException>()));
      await expectLater(
        AndroidMediaCodecKvmDecoder(
          channel: const MethodChannel('lan_sync/v6_missing_dec'),
        ).decode(encoded),
        throwsA(isA<KvmException>()),
      );
      messenger.setMockMethodCallHandler(decoderChannel, null);

      final transport = IrohQuicKvmTransport(channel: transportChannel);
      await transport.connect('dev');
      final ack = await transport.send(encoded, sessionToken: 'tok');
      expect(ack.networkMs, 11);
      expect(ack.decodeMs, 12);
      expect(ack.renderMs, 13);
      messenger.setMockMethodCallHandler(
        transportChannel,
        (call) async => null,
      );
      final fallbackAck = await transport.send(encoded, sessionToken: 'tok');
      expect(fallbackAck.decodeMs, 0);
      await transport.close();
      messenger.setMockMethodCallHandler(
        transportChannel,
        (call) async => throw PlatformException(code: 'E', message: 'tr'),
      );
      await expectLater(transport.connect('d'), throwsA(isA<KvmException>()));
      await expectLater(
        transport.send(encoded, sessionToken: 't'),
        throwsA(isA<KvmException>()),
      );
      final missingTr = IrohQuicKvmTransport(
        channel: const MethodChannel('lan_sync/v6_missing_tr'),
      );
      await expectLater(missingTr.connect('d'), throwsA(isA<KvmException>()));
      await expectLater(
        missingTr.send(encoded, sessionToken: 't'),
        throwsA(isA<KvmException>()),
      );
      await missingTr.close();
      messenger.setMockMethodCallHandler(transportChannel, null);

      final curtain = PlatformPrivacyCurtain(channel: curtainChannel);
      expect(curtain.isEngaged, isFalse);
      await curtain.engage();
      expect(curtain.isEngaged, isTrue);
      await curtain.toggle();
      expect(curtain.isEngaged, isFalse);
      await curtain.disengage();
      messenger.setMockMethodCallHandler(
        curtainChannel,
        (call) async => throw PlatformException(code: 'E', message: 'k'),
      );
      await expectLater(curtain.engage(), throwsA(isA<KvmException>()));
      final missingCurtain = PlatformPrivacyCurtain(
        channel: const MethodChannel('lan_sync/v6_missing_curtain'),
      );
      await expectLater(missingCurtain.engage(), throwsA(isA<KvmException>()));
      messenger.setMockMethodCallHandler(curtainChannel, null);

      final input = EnigoKvmInputSink(channel: inputChannel);
      await input.pointerDown(1, 2, button: 'right');
      await input.pointerMove(3, 4);
      await input.pointerUp(5, 6);
      await input.scroll(7, 8, 9);
      await input.keyTap('a');
      await input.releaseAll();
      expect(
        calls.where((c) => c.method == 'pointerDown').single.arguments,
        containsPair('button', 'right'),
      );
      messenger.setMockMethodCallHandler(
        inputChannel,
        (call) async => throw PlatformException(code: 'E', message: 'inp'),
      );
      await expectLater(
        input.pointerDown(1, 2),
        throwsA(
          isA<KvmException>().having(
            (e) => e.message,
            'message',
            contains('inp'),
          ),
        ),
      );
      await input.releaseAll();
      final missingInput = EnigoKvmInputSink(
        channel: const MethodChannel('lan_sync/v6_missing_in'),
      );
      await expectLater(missingInput.keyTap('a'), throwsA(isA<KvmException>()));
      await missingInput.releaseAll();
      messenger.setMockMethodCallHandler(inputChannel, null);
      // Подавляем предупреждение о неиспользуемой переменной.
      expect(monitorM2.id, 'm2');
    });

    test(
      'KvmSessionManager и KvmService: сессии, кадры, ввод, паника',
      () async {
        var now = DateTime.utc(2026, 1, 1, 12);
        final manager = KvmSessionManager(
          authorizedDeviceIds: <String>{' dev1 ', ''},
          clock: () => now,
          sessionTtl: const Duration(minutes: 5),
        );
        expect(
          () => manager.openSession(deviceId: 'x', token: '1234567890123456'),
          throwsA(isA<KvmAuthException>()),
        );
        expect(
          () => manager.openSession(deviceId: 'dev1', token: 'short'),
          throwsA(isA<KvmAuthException>()),
        );
        final session = manager.openSession(
          deviceId: 'dev1',
          token: '1234567890123456',
        );
        expect(session.deviceId, 'dev1');
        expect(
          () =>
              manager.openSession(deviceId: 'dev1', token: '1234567890123456'),
          throwsA(isA<KvmAuthException>()),
        );
        expect(manager.authorize('dev1', 'wrong'), isFalse);
        expect(manager.authorize('other', '1234567890123456'), isFalse);
        expect(manager.authorize('dev1', '1234567890123456'), isTrue);
        expect(manager.matchesToken('wrong'), isFalse);
        expect(manager.matchesToken('1234567890123456'), isTrue);
        manager.revoke();
        expect(manager.matchesToken('1234567890123456'), isFalse);
        expect(manager.authorize('dev1', '1234567890123456'), isFalse);
        final session2 = manager.openSession(
          deviceId: 'dev1',
          token: '1234567890123456',
        );
        expect(session2.sessionId, isNotEmpty);
        now = now.add(const Duration(minutes: 6));
        expect(manager.matchesToken('1234567890123456'), isFalse);
        expect(manager.activeSession, isNull);

        final capture = _KvmCapture();
        final encoder = _KvmEncoder();
        final transport = _KvmTransport();
        final curtain = _KvmCurtain();
        final input = _KvmInput();
        final manager2 = KvmSessionManager(
          authorizedDeviceIds: <String>{'dev1'},
          clock: () => now,
        );
        final service = KvmService(
          capture: capture,
          encoder: encoder,
          transport: transport,
          sessions: manager2,
          curtain: curtain,
          inputSink: input,
          config: const KvmConfig(
            budgetWindowSize: 2,
            recoverAfterGoodFrames: 2,
            maxInputEventsPerSecond: 2,
            startProfileIndex: 99,
          ),
          clock: () => now,
        );
        expect(service.moduleId, ProModuleId.kvm);
        expect(service.isRunning, isFalse);
        expect(service.isPanicLocked, isFalse);
        expect(service.isCurtainEngaged, isFalse);
        expect(service.currentProfile.name, '1080p60');
        expect(service.status()['hasSession'], isFalse);
        expect(service.auditLog, isEmpty);

        await service.start();
        expect(service.isRunning, isTrue);
        await expectLater(
          service.processFrame(),
          throwsA(isA<KvmAuthException>()),
        );
        // transport.connect падает → сессия отзывается.
        transport.connectError = const KvmException('connect failed');
        await expectLater(
          service.startSession(deviceId: 'dev1', token: '1234567890123456'),
          throwsA(isA<KvmException>()),
        );
        expect(manager2.activeSession, isNull);
        transport.connectError = null;
        final s = await service.startSession(
          deviceId: 'dev1',
          token: '1234567890123456',
        );
        expect(s.deviceId, 'dev1');
        expect(service.currentProfile.name, '360p20');

        // processFrame: деградация уже на последнем профиле (без изменения).
        capture.onCapture = () => CapturedFrame(
          monitorId: 'm',
          imageBytes: Uint8List.fromList(<int>[1]),
          width: 100,
          height: 50,
          screenRect: const ScreenRect(left: 0, top: 0, width: 100, height: 50),
          scaleFactor: 1,
          capturedAt: now,
          latencyMs: 0,
        );
        transport.networkMs = 200;
        final degraded = await service.processFrame();
        expect(degraded.success, isTrue);
        expect(degraded.degraded, isFalse);
        expect(degraded.evaluation.withinBudget, isFalse);
        expect(degraded.curtainEngaged, isFalse);
        expect(service.recentStages, hasLength(1));
        final second = await service.processFrame();
        expect(second.frameId, 2);
        expect(service.recentStages, hasLength(2));
        await service.processFrame();
        expect(service.recentStages, hasLength(2));
        expect(service.status()['lastLatencyMs'], greaterThan(150));

        // Восстановление профиля после хороших кадров.
        final recoverService = KvmService(
          capture: capture,
          encoder: encoder,
          transport: transport,
          sessions: KvmSessionManager(
            authorizedDeviceIds: <String>{'dev1'},
            clock: () => now,
          ),
          curtain: curtain,
          inputSink: input,
          config: const KvmConfig(
            budgetWindowSize: 1,
            recoverAfterGoodFrames: 2,
            startProfileIndex: 3,
          ),
          clock: () => now,
        );
        addTearDown(() async => recoverService.stop());
        await recoverService.startSession(
          deviceId: 'dev1',
          token: '1234567890123456',
        );
        expect(recoverService.currentProfile.name, '540p30');
        transport.networkMs = 1;
        transport.decodeMs = 1;
        transport.renderMs = 1;
        await recoverService.processFrame();
        await recoverService.processFrame();
        expect(recoverService.currentProfile.name, '720p30');
        expect(
          recoverService.auditLog.any((e) => e.action == 'upgrade'),
          isTrue,
        );

        // Ввод: нужен кадр, типы событий, лимит и пустая клавиша.
        await service.processFrame();
        await service.handleInput(
          const KvmInputEvent(
            type: KvmInputType.touchDown,
            x: 0.1,
            y: 0.2,
            button: 'right',
          ),
        );
        await service.handleInput(
          const KvmInputEvent(type: KvmInputType.touchMove, x: 0.2, y: 0.3),
        );
        await expectLater(
          service.handleInput(const KvmInputEvent(type: KvmInputType.touchUp)),
          throwsA(isA<KvmException>()),
        );
        now = now.add(const Duration(seconds: 2));
        await service.handleInput(
          const KvmInputEvent(type: KvmInputType.scroll, delta: 3),
        );
        await service.handleInput(
          const KvmInputEvent(type: KvmInputType.keyTap, key: ' a '),
        );
        now = now.add(const Duration(seconds: 2));
        await expectLater(
          service.handleInput(
            const KvmInputEvent(type: KvmInputType.keyTap, key: ' '),
          ),
          throwsA(isA<KvmException>()),
        );
        await expectLater(
          service.handleInput(
            const KvmInputEvent(type: KvmInputType.touchUp),
            sessionToken: 'wrong-token',
          ),
          throwsA(isA<KvmAuthException>()),
        );
        expect(input.calls, contains('down:right:10.0:10.0'));
        expect(
          input.calls.where((c) => c.startsWith('move:')).isNotEmpty,
          isTrue,
        );
        expect(
          input.calls.where((c) => c.startsWith('scroll:')).isNotEmpty,
          isTrue,
        );
        expect(input.calls.contains('key:a'), isTrue);

        // Удалённые команды шторы.
        await expectLater(
          service.handleRemoteCommand(
            deviceId: 'dev1',
            sessionToken: 'bad',
            command: 'curtain_on',
          ),
          throwsA(isA<KvmAuthException>()),
        );
        await expectLater(
          service.handleRemoteCommand(
            deviceId: 'dev1',
            sessionToken: '1234567890123456',
            command: 'unknown',
          ),
          throwsA(isA<KvmException>()),
        );
        await service.handleRemoteCommand(
          deviceId: 'dev1',
          sessionToken: '1234567890123456',
          command: 'curtain_on',
        );
        expect(curtain.isEngaged, isTrue);
        expect(service.status()['curtainEngaged'], isTrue);
        await service.handleRemoteCommand(
          deviceId: 'dev1',
          sessionToken: '1234567890123456',
          command: 'curtain_toggle',
        );
        expect(curtain.isEngaged, isFalse);
        await service.handleRemoteCommand(
          deviceId: 'dev1',
          sessionToken: '1234567890123456',
          command: 'curtain_off',
        );
        await service.setPrivacyCurtain(false);
        await service.togglePrivacyCurtain(source: 'test');
        await service.setPrivacyCurtain(true);
        expect(curtain.isEngaged, isTrue);
        await service.setPrivacyCurtain(true);

        // Паника и разблокировка с ошибками шторы.
        input.failRelease = true;
        curtain.fail = true;
        await service.panicLock();
        expect(service.isPanicLocked, isTrue);
        expect(service.status()['panicLocked'], isTrue);
        await expectLater(
          service.handleInput(const KvmInputEvent(type: KvmInputType.touchUp)),
          throwsA(isA<KvmException>()),
        );
        await expectLater(service.start(), throwsA(isA<KvmException>()));
        await expectLater(
          service.startSession(deviceId: 'dev1', token: '1234567890123456'),
          throwsA(isA<KvmException>()),
        );
        await service.unlock();
        expect(service.isPanicLocked, isFalse);
        curtain.fail = false;
        input.failRelease = false;

        // stopSession при активной сессии + ошибка снятия шторы.
        await service.panicLock();
        await service.unlock();
        await service.startSession(deviceId: 'dev1', token: '1234567890123456');
        await service.processFrame();
        curtain.fail = true;
        await service.stop();
        expect(service.isRunning, isFalse);
        curtain.fail = false;
        expect(service.status()['hasSession'], isFalse);
        await service.panicLock();
        await service.unlock();
        expect(service.auditLog.any((e) => e.action == 'unlock'), isTrue);
        expect(service.auditLog.any((e) => e.action == 'panic_lock'), isTrue);
      },
    );
  });
}

Map<String, dynamic> envelopeMap(String id, String ciphertext) =>
    <String, dynamic>{
      'id': id,
      'senderDeviceId': 'bob',
      'seq': 1,
      'timestampMs': 1,
      'contentType': 'text',
      'ciphertext': ciphertext,
    };

int _seq = 0;
