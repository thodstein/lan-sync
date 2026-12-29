import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/v2/telegram/blake3.dart';
import 'package:lan_sync/v2/telegram/telegram_bridge_service.dart';
import 'package:lan_sync/v2/telegram/telegram_crypto.dart';
import 'package:lan_sync/v2/telegram/telegram_protocol.dart';
import 'package:lan_sync/v2/telegram/telegram_session_store.dart';

class _BridgeEnv {
  _BridgeEnv({
    DateTime? start,
    this.maxAttempts = 5,
    int dailyLimitBytes = 30 * 1024 * 1024 * 1024,
    TelegramEnvelopeCodec? codec,
  }) : now = start ?? DateTime.utc(2026, 1, 15, 12) {
    db = AppDatabase(NativeDatabase.memory());
    store = InMemorySecretStore();
    transport = InMemoryTelegramTransport(clock: () => now);
    bridge = TelegramBridgeService(
      db: db,
      secretStore: store,
      transport: transport,
      clock: () => now,
      random: Random(77),
      sessionStore: TelegramSessionStore(
        secretStore: store,
        clock: () => now,
        random: Random(78),
      ),
      rateLimiter: TelegramRateLimiter(
        readKv: (key) => db.getKv(key),
        writeKv: (key, value) => db.setKv(key, value),
        clock: () => now,
        dailyLimitBytes: dailyLimitBytes,
        bucketCapacity: 1000,
        refillPerSecond: 100,
      ),
      envelopeCodec: codec,
      maxAttempts: maxAttempts,
      sleep: (duration) async {
        sleeps.add(duration);
      },
    );
  }

  final int maxAttempts;
  DateTime now;
  final List<Duration> sleeps = <Duration>[];
  late final AppDatabase db;
  late final InMemorySecretStore store;
  late final InMemoryTelegramTransport transport;
  late final TelegramBridgeService bridge;

  List<int> get defaultSecret =>
      List<int>.generate(32, (i) => (i * 3 + 1) & 0xff);

  String get defaultAuthKeyB64 =>
      base64Encode(List<int>.generate(32, (i) => 200 - i));

  Future<void> configure({
    bool connect = true,
    bool consent = true,
    int chunkSize = 32,
    int dailyLimit = 1000000,
    List<int>? secret,
  }) async {
    if (consent) {
      await bridge.acceptConsent();
    }
    await bridge.saveConfig(
      TelegramConfig(
        chatId: '-1001234567890',
        chunkSizeBytes: chunkSize,
        dailyLimitBytes: dailyLimit,
      ),
    );
    await bridge.configureKeysFromMasterSecret(secret ?? defaultSecret);
    await bridge.saveSession(
      TelegramSessionData(
        authKeyBase64: defaultAuthKeyB64,
        userId: 42,
        dcId: 2,
      ),
    );
    if (connect) {
      await bridge.connect();
    }
  }

  Future<void> waitFor(bool Function() predicate) async {
    for (var i = 0; i < 100; i++) {
      if (predicate()) {
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    fail('Условие не выполнилось за отведённое время');
  }

  Future<void> dispose() async {
    await bridge.dispose();
    await db.close();
  }
}

void main() {
  group('Согласие и preflight', () {
    test('без согласия блокирует сетевые вызовы и пишет аудит', () async {
      final env = _BridgeEnv();
      addTearDown(env.dispose);
      await env.configure(consent: false, connect: false);

      expect(await env.bridge.hasConsent(), isFalse);
      final preflight = await env.bridge.preflight();
      expect(preflight.ready, isFalse);
      expect(preflight.consentGranted, isFalse);
      expect(preflight.configValid, isTrue);
      expect(preflight.keysAvailable, isTrue);
      expect(preflight.sessionAvailable, isTrue);
      expect(preflight.chunkSizeValid, isTrue);
      expect(preflight.dailyLimitValid, isTrue);
      expect(preflight.chunkSizeBytes, 32);
      expect(preflight.dailyLimitBytes, 1000000);
      expect(
        preflight.issues.any((issue) => issue.contains('согласия')),
        isTrue,
      );

      final blocked = <Future<void> Function()>[
        () async {
          await env.bridge.connect();
        },
        () async {
          await env.bridge.ensureForumTopics();
        },
        () async {
          await env.bridge.joinTopic(TelegramTopic.control);
        },
        () async {
          await env.bridge.sendHeartbeat();
        },
        () async {
          await env.bridge.sendControl(kind: 'status');
        },
        () async {
          await env.bridge.sendBatteryStatus(batteryPercent: 50);
        },
        () async {
          await env.bridge.requestOnDemand('asset-1');
        },
        () async {
          await env.bridge.sendIndexSnapshot(snapshotId: 'snap');
        },
        () async {
          await env.bridge.sendAiChatMessage('привет');
        },
        () async {
          await env.bridge.downloadChunk(
            topic: TelegramTopic.inboxMedia,
            messageId: 1,
          );
        },
        () async {
          await env.bridge.uploadFile(
            topic: TelegramTopic.inboxMedia,
            assetId: 'asset-1',
            data: <int>[1, 2, 3],
          );
        },
        () async {
          await env.bridge.processUploadQueue();
        },
        () async {
          await env.bridge.handleIncoming(
            TelegramIncomingUpdate(
              messageId: 1,
              topic: '#control',
              bytes: <int>[1, 2, 3],
              timestampMs: env.now.millisecondsSinceEpoch,
            ),
          );
        },
        () async {
          await env.bridge.startListening();
        },
      ];
      for (final action in blocked) {
        await expectLater(
          action(),
          throwsA(isA<TelegramConsentRequiredException>()),
        );
      }
      expect(env.transport.connectCalls, 0);
      expect(env.transport.uploadCount, 0);
      expect(env.transport.sendCalls, isEmpty);
      expect(env.transport.ensureTopicsCalls, 0);
      expect(env.transport.downloadCalls, isEmpty);
      expect(env.transport.isConnected, isFalse);

      final audits = await env.db.select(env.db.privacyAuditEntries).get();
      expect(audits, isNotEmpty);
      expect(audits.every((a) => a.providerId == 'telegram'), isTrue);
      expect(audits.any((a) => a.decision == 'DENY'), isTrue);
      for (final audit in audits) {
        expect(audit.redactedSummary, isNot(contains('v2.telegram')));
        expect(audit.reason, isNot(contains(env.defaultAuthKeyB64)));
      }

      await env.bridge.acceptConsent();
      expect(await env.bridge.hasConsent(), isTrue);
      await env.bridge.connect();
      final afterConsent = await env.bridge.preflight();
      expect(afterConsent.ready, isTrue);
      expect(afterConsent.consentGranted, isTrue);
      expect(afterConsent.connected, isTrue);
      expect(afterConsent.topicsVerified, isFalse);
      final allowAudits = await env.db.select(env.db.privacyAuditEntries).get();
      expect(
        allowAudits.any(
          (a) => a.action == 'telegram.consent' && a.decision == 'ALLOW',
        ),
        isTrue,
      );

      await env.bridge.revokeConsent();
      expect(await env.bridge.hasConsent(), isFalse);
      expect(env.transport.isConnected, isFalse);
      await expectLater(
        env.bridge.sendHeartbeat(),
        throwsA(isA<TelegramConsentRequiredException>()),
      );

      // Без ключей preflight сообщает о проблеме.
      final noKeys = _BridgeEnv();
      addTearDown(noKeys.dispose);
      await noKeys.bridge.acceptConsent();
      final report = await noKeys.bridge.preflight();
      expect(report.ready, isFalse);
      expect(report.keysAvailable, isFalse);
      expect(report.sessionAvailable, isFalse);
      expect(report.configValid, isFalse);
      expect(report.issues.any((i) => i.contains('Ключи')), isTrue);
      expect(report.issues.any((i) => i.contains('Конфигурация')), isTrue);
    });

    test('конфиг и ключи: KV без секретов, строгая валидация', () async {
      final env = _BridgeEnv();
      addTearDown(env.dispose);
      await env.configure();

      final config = await env.bridge.loadConfig();
      expect(config, isNotNull);
      expect(config!.chatId, '-1001234567890');
      expect(config.chunkSizeBytes, 32);
      expect(config.dailyLimitBytes, 1000000);
      expect(config.enabled, isTrue);
      expect(config.topicsVerified, isFalse);
      expect(config.updatedAtMs, env.now.millisecondsSinceEpoch);
      expect(config.toJson().keys, isNot(contains('seed')));
      expect(config.toJson().keys, isNot(contains('authKey')));

      final kvRows = await env.db.select(env.db.keyValueStore).get();
      final allKv = kvRows.map((row) => '${row.key}=${row.value}').join('\n');
      final seed = await env.bridge.sessionStore.readMasterSeed();
      expect(seed, isNotNull);
      expect(allKv, isNot(contains(base64Encode(seed!))));
      expect(allKv, isNot(contains(env.defaultAuthKeyB64)));
      expect(allKv, isNot(contains(TelegramSessionStore.seedSecretKey)));
      expect(allKv, isNot(contains(TelegramSessionStore.sessionSecretKey)));
      expect(
        env.store.snapshot.containsKey(TelegramSessionStore.seedSecretKey),
        isTrue,
      );
      expect(
        env.store.snapshot.containsKey(TelegramSessionStore.sessionSecretKey),
        isTrue,
      );
      expect(
        env.store.snapshot.keys.every((key) => !key.startsWith('v2Telegram')),
        isTrue,
      );

      // Строгая валидация конфигурации.
      await expectLater(
        env.bridge.saveConfig(
          TelegramConfig(chatId: '', chunkSizeBytes: 32, dailyLimitBytes: 10),
        ),
        throwsFormatException,
      );
      await expectLater(
        env.bridge.saveConfig(
          TelegramConfig(
            chatId: '-100',
            chunkSizeBytes: 33 * 1024 * 1024,
            dailyLimitBytes: 10,
          ),
        ),
        throwsFormatException,
      );
      expect(
        () => TelegramConfig.fromJson(<String, Object?>{
          'chatId': '-100',
          'unknown': 1,
        }),
        throwsFormatException,
      );
      await env.db.setKv(KvKeys.v2TelegramConfig, '{broken');
      expect(await env.bridge.loadConfig(), isNull);

      // Конфиг нельзя сохранить с некорректными типами при декодировании.
      await expectLater(
        env.bridge.configureKeysFromMnemonic('not a valid mnemonic'),
        throwsFormatException,
      );
    });
  });

  group('5 топиков и потоки статуса', () {
    test(
      'ensureForumTopics создаёт/проверяет 5 топиков идемпотентно',
      () async {
        final env = _BridgeEnv();
        addTearDown(env.dispose);
        await env.configure();

        final statuses = <TelegramBridgeStatus>[];
        final sub = env.bridge.statusStream.listen(statuses.add);
        addTearDown(sub.cancel);

        await env.bridge.ensureForumTopics();
        final topics = await env.transport.listTopics();
        expect(topics, <String>[
          '#inbox_media',
          '#index_sync',
          '#on_demand',
          '#control',
          '#ai_chat',
        ]);
        expect(env.transport.ensureTopicsCalls, 1);
        expect((await env.bridge.loadConfig())!.topicsVerified, isTrue);
        await env.waitFor(() => statuses.isNotEmpty);
        expect(statuses.last.topicsVerified, isTrue);

        await env.bridge.ensureForumTopics();
        expect(env.transport.ensureTopicsCalls, 2);
        expect(await env.transport.listTopics(), hasLength(5));

        await env.bridge.joinTopic(TelegramTopic.control);
        expect(await env.transport.listTopics(), hasLength(5));

        final status = await env.bridge.currentStatus();
        expect(status.consentGranted, isTrue);
        expect(status.hasConfig, isTrue);
        expect(status.keysConfigured, isTrue);
        expect(status.sessionAvailable, isTrue);
        expect(status.connected, isTrue);
        expect(status.topicsVerified, isTrue);
        expect(status.pendingUploads, 0);
        expect(status.failedUploads, 0);
        expect(status.completedUploads, 0);
        expect(status.lastError, isNull);
        expect(status.toJson()['consentGranted'], isTrue);
      },
    );
  });

  group('Очередь загрузки и чанки', () {
    test(
      'шифрование, BLAKE3, download и идемпотентность payloadBlake3',
      () async {
        final env = _BridgeEnv();
        addTearDown(env.dispose);
        await env.configure(chunkSize: 32);
        final data = utf8.encode(
          'The quick brown fox jumps over the lazy dog 0123456789',
        );
        expect(data.length, 54);

        final progress = <TelegramTransferProgress>[];
        final progressSub = env.bridge.progressStream.listen(progress.add);
        addTearDown(progressSub.cancel);

        final result = await env.bridge.uploadFile(
          topic: TelegramTopic.inboxMedia,
          assetId: 'asset-1',
          data: data,
        );
        expect(result.queued, 2);
        expect(result.processed, 2);
        expect(result.completed, 2);
        expect(result.failed, 0);
        expect(result.errors, isEmpty);
        expect(env.transport.uploadCount, 2);

        var rows = await env.bridge.queueRows(topic: TelegramTopic.inboxMedia);
        expect(rows, hasLength(2));
        for (final row in rows) {
          expect(row.topic, '#inbox_media');
          expect(row.direction, 'upload');
          expect(row.status, 'COMPLETED');
          expect(row.totalChunks, 2);
          expect(row.payloadBlake3, hasLength(64));
          expect(row.completedAtMs, env.now.millisecondsSinceEpoch);
          expect(row.retryCount, 0);
          expect(row.lastError, isNull);
          expect(row.assetId, 'asset-1');
        }
        final row0 = rows.firstWhere((r) => r.chunkIndex == 0);
        final row1 = rows.firstWhere((r) => r.chunkIndex == 1);
        expect(row0.byteSize, 32);
        expect(row1.byteSize, 22);
        expect(row0.payloadBlake3, blake3Hex(data.sublist(0, 32)));
        expect(row1.payloadBlake3, blake3Hex(data.sublist(32)));

        final msgId0 = env.bridge.uploadedMessageId(
          topic: TelegramTopic.inboxMedia,
          assetId: 'asset-1',
          chunkIndex: 0,
        );
        final msgId1 = env.bridge.uploadedMessageId(
          topic: TelegramTopic.inboxMedia,
          assetId: 'asset-1',
          chunkIndex: 1,
        );
        expect(msgId0, isNotNull);
        expect(msgId1, isNotNull);
        expect(msgId0, isNot(msgId1));
        expect(
          env.transport.uploadCalls.every((c) => c.topic == '#inbox_media'),
          isTrue,
        );
        expect(env.transport.uploadCalls.map((c) => c.seq).toSet().length, 2);

        final stored0 = env.transport.storedBytes(msgId0!)!;
        expect(latin1.decode(stored0), isNot(contains('The quick brown')));
        expect(stored0.length, greaterThan(data.sublist(0, 32).length));

        final downloaded0 = await env.bridge.downloadChunk(
          topic: TelegramTopic.inboxMedia,
          messageId: msgId0,
          expectedBlake3: row0.payloadBlake3,
          assetId: 'asset-1',
          chunkIndex: 0,
          totalChunks: 2,
        );
        expect(downloaded0.plaintext, data.sublist(0, 32));
        expect(downloaded0.blake3Hex, row0.payloadBlake3);
        expect(downloaded0.topic, '#inbox_media');
        expect(downloaded0.messageId, msgId0);
        final downloaded1 = await env.bridge.downloadChunk(
          topic: TelegramTopic.inboxMedia,
          messageId: msgId1!,
          expectedBlake3: row1.payloadBlake3,
          assetId: 'asset-1',
          chunkIndex: 1,
          totalChunks: 2,
        );
        expect(downloaded1.plaintext, data.sublist(32));
        expect(<int>[...downloaded0.plaintext, ...downloaded1.plaintext], data);

        await expectLater(
          env.bridge.downloadChunk(
            topic: TelegramTopic.inboxMedia,
            messageId: msgId0,
            expectedBlake3: '00' * 32,
            assetId: 'asset-1',
            chunkIndex: 0,
            totalChunks: 2,
          ),
          throwsA(isA<TelegramBlake3MismatchException>()),
        );
        await expectLater(
          env.bridge.downloadChunk(
            topic: TelegramTopic.inboxMedia,
            messageId: msgId0,
            assetId: 'other-asset',
            chunkIndex: 0,
            totalChunks: 2,
          ),
          throwsA(isA<TelegramDecryptException>()),
        );

        final tampered = Uint8List.fromList(stored0);
        tampered[tampered.length - 1] ^= 0x01;
        env.transport.replaceStoredBytes(msgId0, tampered);
        await expectLater(
          env.bridge.downloadChunk(
            topic: TelegramTopic.inboxMedia,
            messageId: msgId0,
            expectedBlake3: row0.payloadBlake3,
            assetId: 'asset-1',
            chunkIndex: 0,
            totalChunks: 2,
          ),
          throwsA(isA<TelegramDecryptException>()),
        );

        // Идемпотентность: повторный uploadFile не загружает чанки заново.
        final uploadsBefore = env.transport.uploadCount;
        final repeat = await env.bridge.uploadFile(
          topic: TelegramTopic.inboxMedia,
          assetId: 'asset-1',
          data: data,
        );
        expect(repeat.processed, 0);
        expect(repeat.completed, 0);
        expect(env.transport.uploadCount, uploadsBefore);
        expect(await env.bridge.queueRows(), hasLength(2));
        final enqueuedAgain = await env.bridge.enqueueUpload(
          topic: TelegramTopic.inboxMedia,
          assetId: 'asset-1',
          data: data,
        );
        expect(enqueuedAgain, hasLength(2));
        expect(env.transport.uploadCount, uploadsBefore);

        final watched = await env.bridge
            .watchQueue(topic: TelegramTopic.inboxMedia)
            .first;
        expect(watched, hasLength(2));
        expect(watched.every((row) => row.status == 'COMPLETED'), isTrue);

        // Изменение данных того же ассета обновляет чанки и перезагружает их.
        final modified = <int>[data[0] ^ 0x01, ...data.sublist(1), 33];
        final updated = await env.bridge.uploadFile(
          topic: TelegramTopic.inboxMedia,
          assetId: 'asset-1',
          data: modified,
        );
        expect(updated.completed, 2);
        expect(env.transport.uploadCount, uploadsBefore + 2);
        rows = await env.bridge.queueRows();
        expect(rows, hasLength(2));
        expect(
          rows.firstWhere((r) => r.chunkIndex == 0).payloadBlake3,
          blake3Hex(modified.sublist(0, 32)),
        );

        await env.waitFor(
          () => progress.where((p) => p.status == 'completed').length >= 2,
        );
        expect(progress.any((p) => p.status == 'uploading'), isTrue);
        expect(progress.first.toJson()['status'], isNotNull);
        expect(env.bridge.logs.any((log) => log.contains('загружен')), isTrue);
      },
    );

    test('обрыв связи и resume с чанка без перезагрузки файла', () async {
      final env = _BridgeEnv(maxAttempts: 1);
      addTearDown(env.dispose);
      await env.configure(chunkSize: 32);
      final data = List<int>.generate(100, (i) => i);
      env.transport.simulateDisconnectAfterOperations(1);

      final first = await env.bridge.uploadFile(
        topic: TelegramTopic.inboxMedia,
        assetId: 'asset-r',
        data: data,
      );
      expect(first.completed, 1);
      expect(first.failed, 3);
      expect(env.transport.uploadCount, 1);
      expect(env.transport.isConnected, isFalse);
      expect(env.sleeps, isEmpty);
      expect(
        env.bridge.logs.any((l) => l.contains('Соединение прервано')),
        isTrue,
      );

      var rows = await env.bridge.queueRows(topic: TelegramTopic.inboxMedia);
      expect(rows, hasLength(4));
      rows.sort((a, b) => a.chunkIndex.compareTo(b.chunkIndex));
      expect(rows[0].status, 'COMPLETED');
      expect(rows[0].retryCount, 0);
      for (var i = 1; i < 4; i++) {
        expect(rows[i].status, 'FAILED');
        expect(rows[i].retryCount, 1);
        expect(rows[i].lastError, isNotNull);
      }

      final second = await env.bridge.processUploadQueue();
      expect(second.completed, 3);
      expect(second.failed, 0);
      expect(second.skipped, 1);
      expect(second.processed, 3);
      expect(env.transport.isConnected, isTrue);
      expect(env.transport.connectCalls, 2);
      expect(env.transport.uploadCount, 4);
      rows = await env.bridge.queueRows();
      expect(rows.every((row) => row.status == 'COMPLETED'), isTrue);

      // Чанк 0 не перезагружался, файл собирается из скачанных чанков.
      expect(
        env.transport.uploadCalls
            .where((call) => call.assetId == 'asset-r' && call.chunkIndex == 0)
            .length,
        1,
      );
      final assembled = <int>[];
      for (var i = 0; i < 4; i++) {
        final messageId = env.bridge.uploadedMessageId(
          topic: TelegramTopic.inboxMedia,
          assetId: 'asset-r',
          chunkIndex: i,
        );
        expect(messageId, isNotNull);
        final hash = rows.firstWhere((r) => r.chunkIndex == i).payloadBlake3;
        final downloaded = await env.bridge.downloadChunk(
          topic: TelegramTopic.inboxMedia,
          messageId: messageId!,
          expectedBlake3: hash,
          assetId: 'asset-r',
          chunkIndex: i,
          totalChunks: 4,
        );
        assembled.addAll(downloaded.plaintext);
      }
      expect(assembled, data);

      final status = await env.bridge.currentStatus();
      expect(status.completedUploads, 4);
      expect(status.pendingUploads, 0);
      expect(status.failedUploads, 0);
    });

    test('временная ошибка: retry, backoff и переподключение', () async {
      final env = _BridgeEnv(maxAttempts: 3);
      addTearDown(env.dispose);
      await env.configure(chunkSize: 64);
      final data = List<int>.generate(100, (i) => i);
      env.transport.failNextUploads(1);

      final result = await env.bridge.uploadFile(
        topic: TelegramTopic.inboxMedia,
        assetId: 'asset-t',
        data: data,
      );
      expect(result.completed, 2);
      expect(result.failed, 0);
      expect(env.transport.uploadCount, 2);
      expect(env.transport.connectCalls, 2);
      expect(env.sleeps, isNotEmpty);
      expect(env.sleeps.first, const Duration(seconds: 1));
      final rows = await env.bridge.queueRows();
      expect(rows.every((row) => row.status == 'COMPLETED'), isTrue);
      expect(
        env.bridge.logs.any((l) => l.contains('Ошибка загрузки чанка')),
        isTrue,
      );
    });

    test('FLOOD_WAIT: backoff, лимит попыток и lastError', () async {
      final env = _BridgeEnv(maxAttempts: 3);
      addTearDown(env.dispose);
      await env.configure(chunkSize: 64);
      for (var i = 0; i < 3; i++) {
        env.transport.simulateFloodWait(const Duration(seconds: 30));
      }
      final result = await env.bridge.uploadFile(
        topic: TelegramTopic.inboxMedia,
        assetId: 'asset-f',
        data: List<int>.generate(10, (i) => i),
      );
      expect(result.completed, 0);
      expect(result.failed, 1);
      expect(result.errors.single, contains('FLOOD_WAIT'));
      expect(env.transport.uploadCount, 0);
      expect(env.sleeps, hasLength(2));
      expect(env.sleeps.every((d) => d == const Duration(seconds: 30)), isTrue);
      expect(env.bridge.rateLimiter.floodWaitCount, 3);
      final rows = await env.bridge.queueRows();
      expect(rows.single.status, 'FAILED');
      expect(rows.single.retryCount, 3);
      expect(rows.single.lastError, contains('FLOOD_WAIT'));
      expect(
        env.bridge.logs.any((log) => log.contains('FLOOD_WAIT 30')),
        isTrue,
      );

      // После FLOOD_WAIT успешный повтор возможен.
      final env2 = _BridgeEnv(maxAttempts: 3);
      addTearDown(env2.dispose);
      await env2.configure(chunkSize: 64);
      env2.transport.simulateFloodWait(const Duration(seconds: 5));
      final recovered = await env2.bridge.uploadFile(
        topic: TelegramTopic.inboxMedia,
        assetId: 'asset-fr',
        data: List<int>.generate(10, (i) => i),
      );
      expect(recovered.completed, 1);
      expect(recovered.failed, 0);
      expect(env2.transport.uploadCount, 1);
      expect(env2.sleeps.single, const Duration(seconds: 5));
      final rows2 = await env2.bridge.queueRows();
      expect(rows2.single.status, 'COMPLETED');
      expect(rows2.single.lastError, isNull);
    });

    test('суточный лимит блокирует чанк и сохраняется в KV', () async {
      final env = _BridgeEnv(
        dailyLimitBytes: 100,
        codec: TelegramEnvelopeCodec(paddingBlock: 16, random: Random(5)),
      );
      addTearDown(env.dispose);
      await env.configure(chunkSize: 16);
      final result = await env.bridge.uploadFile(
        topic: TelegramTopic.inboxMedia,
        assetId: 'asset-q',
        data: List<int>.generate(20, (i) => i),
      );
      expect(result.completed, 1);
      expect(result.failed, 1);
      expect(result.errors.single, contains('лимит'));
      expect(env.transport.uploadCount, 1);
      final rows = await env.bridge.queueRows();
      expect(rows, hasLength(2));
      expect(rows.firstWhere((r) => r.chunkIndex == 0).status, 'COMPLETED');
      final failedRow = rows.firstWhere((r) => r.chunkIndex == 1);
      expect(failedRow.status, 'FAILED');
      expect(failedRow.lastError, contains('лимит'));
      final usage = await env.bridge.rateLimiter.dailyUsage(now: env.now);
      expect(usage.usedBytes, greaterThan(0));
      expect(usage.usedBytes, lessThanOrEqualTo(100));
      final raw = await env.db.getKv(KvKeys.v2TelegramDailyBytes);
      expect(raw, isNotNull);
      expect(raw, contains('"bytes":${usage.usedBytes}'));
      expect(env.bridge.logs.any((log) => log.contains('лимит')), isTrue);
    });

    test('отсутствие ключей/сессии даёт понятные ошибки', () async {
      final env = _BridgeEnv();
      addTearDown(env.dispose);
      await env.bridge.acceptConsent();
      await env.bridge.saveConfig(
        TelegramConfig(
          chatId: '-100',
          chunkSizeBytes: 32,
          dailyLimitBytes: 100,
        ),
      );
      await expectLater(
        env.bridge.connect(),
        throwsA(isA<TelegramSessionMissingException>()),
      );
      await env.bridge.configureKeysFromMasterSecret(env.defaultSecret);
      await env.bridge.saveSession(
        TelegramSessionData(
          authKeyBase64: base64Encode(<int>[1, 2, 3]),
          userId: 1,
        ),
      );
      await env.bridge.connect();
      await env.store.delete(TelegramSessionStore.seedSecretKey);
      await expectLater(env.bridge.processUploadQueue(), throwsStateError);
      expect(env.transport.uploadCount, 0);

      // Нет данных чанка при повторной обработке очереди.
      final env2 = _BridgeEnv();
      addTearDown(env2.dispose);
      await env2.configure(connect: false);
      await env2.bridge.acceptConsent();
      await env2.bridge.connect();
      await env2.bridge.enqueueUpload(
        topic: TelegramTopic.inboxMedia,
        assetId: 'asset-missing',
        data: <int>[1, 2, 3],
      );
      // Новый сервис не имеет in-memory буфера чанков — нужен resolver.
      final freshBridge = TelegramBridgeService(
        db: env2.db,
        secretStore: env2.store,
        transport: env2.transport,
        clock: () => env2.now,
        rateLimiter: env2.bridge.rateLimiter,
        sleep: (_) async {},
      );
      addTearDown(freshBridge.dispose);
      final failed = await freshBridge.processUploadQueue();
      expect(failed.failed, 1);
      expect(failed.errors.single, contains('недоступны'));
      final rows = await freshBridge.queueRows();
      expect(rows.single.status, 'FAILED');

      // С resolver чанк обрабатывается.
      final resolved = await freshBridge.processUploadQueue(
        chunkResolver: (row) async => Uint8List.fromList(<int>[1, 2, 3]),
      );
      expect(resolved.completed, 1);
      expect((await freshBridge.queueRows()).single.status, 'COMPLETED');
    });
  });

  group('5 топиков: отправка, приём, anti-replay', () {
    test('control, ai_chat, on_demand, index_sync, inbox_media', () async {
      final env = _BridgeEnv();
      addTearDown(env.dispose);
      await env.configure();
      await env.bridge.ensureForumTopics();

      final controlEvents = <TelegramControlStatus>[];
      final aiEvents = <TelegramAiChatMessage>[];
      final onDemandEvents = <TelegramOnDemandRequest>[];
      final inboundEvents = <TelegramInboundEvent>[];
      final subs = <StreamSubscription<Object?>>[
        env.bridge.controlStream.listen(controlEvents.add),
        env.bridge.aiChatStream.listen(aiEvents.add),
        env.bridge.onDemandStream.listen(onDemandEvents.add),
        env.bridge.inboundStream.listen(inboundEvents.add),
      ];
      addTearDown(() async {
        for (final sub in subs) {
          await sub.cancel();
        }
      });

      // #control heartbeat
      final heartbeat = await env.bridge.sendHeartbeat(
        batteryPercent: 77,
        queueDepth: 2,
      );
      expect(heartbeat.topic, '#control');
      final controlBytes = env.transport.storedBytes(heartbeat.messageId)!;
      final controlUpdate = TelegramIncomingUpdate(
        messageId: 5001,
        topic: '#control',
        bytes: controlBytes,
        timestampMs: env.now.millisecondsSinceEpoch,
      );
      final controlResult = await env.bridge.handleIncoming(controlUpdate);
      expect(controlResult.accepted, isTrue);
      expect(controlResult.event?.type, TelegramMessageType.control);
      await env.waitFor(() => controlEvents.isNotEmpty);
      expect(controlEvents.single.kind, 'heartbeat');
      expect(controlEvents.single.batteryPercent, 77);
      expect(controlEvents.single.queueDepth, 2);

      // Повтор отклоняется anti-replay, событие не дублируется.
      final replay = await env.bridge.handleIncoming(controlUpdate);
      expect(replay.accepted, isFalse);
      expect(replay.rejection, ReplayRejection.duplicateNonce);
      await Future<void>.delayed(Duration.zero);
      expect(controlEvents, hasLength(1));

      // Просроченное сообщение (UTC ±300 сек) отклоняется.
      final heartbeat2 = await env.bridge.sendHeartbeat(batteryPercent: 50);
      final expired = await env.bridge.handleIncoming(
        TelegramIncomingUpdate(
          messageId: 5002,
          topic: '#control',
          bytes: env.transport.storedBytes(heartbeat2.messageId)!,
          timestampMs: env.now.millisecondsSinceEpoch - 301 * 1000,
        ),
      );
      expect(expired.accepted, isFalse);
      expect(expired.rejection, ReplayRejection.clockSkew);
      expect(controlEvents, hasLength(1));

      // #ai_chat
      final aiReceipt = await env.bridge.sendAiChatMessage(
        'Привет, AI',
        messageId: 'm-1',
      );
      final aiResult = await env.bridge.handleIncoming(
        TelegramIncomingUpdate(
          messageId: 5003,
          topic: '#ai_chat',
          bytes: env.transport.storedBytes(aiReceipt.messageId)!,
          timestampMs: env.now.millisecondsSinceEpoch,
        ),
      );
      expect(aiResult.accepted, isTrue);
      await env.waitFor(() => aiEvents.isNotEmpty);
      expect(aiEvents.single.text, 'Привет, AI');
      expect(aiEvents.single.direction, 'out');
      expect(aiEvents.single.messageId, 'm-1');

      // #on_demand
      final onDemandReceipt = await env.bridge.requestOnDemand(
        'asset-42',
        reason: 'cold',
      );
      final onDemandResult = await env.bridge.handleIncoming(
        TelegramIncomingUpdate(
          messageId: 5004,
          topic: '#on_demand',
          bytes: env.transport.storedBytes(onDemandReceipt.messageId)!,
          timestampMs: env.now.millisecondsSinceEpoch,
        ),
      );
      expect(onDemandResult.accepted, isTrue);
      await env.waitFor(() => onDemandEvents.isNotEmpty);
      expect(onDemandEvents.single.assetId, 'asset-42');
      expect(onDemandEvents.single.reason, 'cold');
      expect(onDemandEvents.single.messageId, 5004);

      // #index_sync
      final indexReceipt = await env.bridge.sendIndexSnapshot(
        snapshotId: 'snap-1',
        blake3: 'abc',
        itemCount: 10,
      );
      final indexResult = await env.bridge.handleIncoming(
        TelegramIncomingUpdate(
          messageId: 5005,
          topic: '#index_sync',
          bytes: env.transport.storedBytes(indexReceipt.messageId)!,
          timestampMs: env.now.millisecondsSinceEpoch,
        ),
      );
      expect(indexResult.accepted, isTrue);
      expect(indexResult.event?.type, TelegramMessageType.indexSnapshot);
      expect(indexResult.event?.packet?.payload['snapshotId'], 'snap-1');
      expect(
        await env.db.getKv(KvKeys.v2SyncIndexSnapshotAt),
        '${env.now.millisecondsSinceEpoch}',
      );

      // #inbox_media: сырой зашифрованный чанк с AAD-привязкой.
      final keys = await env.bridge.sessionStore.deriveKeys();
      final rawCodec = TelegramEnvelopeCodec(
        paddingBlock: 32,
        random: Random(4),
      );
      final plainChunk = utf8.encode('incoming-original-chunk');
      final chunkEnvelope = await rawCodec.encrypt(
        plaintext: plainChunk,
        key: keys.keyForTopic('#inbox_media'),
        seq: 9000,
        topic: '#inbox_media',
        context: 'chunk',
        assetId: 'in-1',
        chunkIndex: 0,
        totalChunks: 1,
      );
      final chunkResult = await env.bridge.handleIncoming(
        TelegramIncomingUpdate(
          messageId: 5006,
          topic: '#inbox_media',
          bytes: chunkEnvelope,
          timestampMs: env.now.millisecondsSinceEpoch,
        ),
        assetId: 'in-1',
        chunkIndex: 0,
        totalChunks: 1,
      );
      expect(chunkResult.accepted, isTrue);
      expect(chunkResult.event?.type, TelegramMessageType.chunk);
      expect(chunkResult.event?.bytes, plainChunk);
      expect(chunkResult.event?.blake3Hash, blake3Hex(plainChunk));
      expect(chunkResult.event?.assetId, 'in-1');
      expect(chunkResult.event?.chunkIndex, 0);
      expect(chunkResult.event?.totalChunks, 1);

      // Без метаданных AAD сырой чанк не расшифровать.
      final chunkEnvelope2 = await rawCodec.encrypt(
        plaintext: plainChunk,
        key: keys.keyForTopic('#inbox_media'),
        seq: 9001,
        topic: '#inbox_media',
        context: 'chunk',
        assetId: 'in-1',
        chunkIndex: 1,
        totalChunks: 2,
      );
      await expectLater(
        env.bridge.handleIncoming(
          TelegramIncomingUpdate(
            messageId: 5007,
            topic: '#inbox_media',
            bytes: chunkEnvelope2,
            timestampMs: env.now.millisecondsSinceEpoch,
          ),
        ),
        throwsA(isA<TelegramDecryptException>()),
      );
      keys.zeroize();

      await env.waitFor(() => inboundEvents.length >= 5);
      expect(
        inboundEvents.map((e) => e.topic).toSet(),
        containsAll(<String>[
          '#control',
          '#ai_chat',
          '#on_demand',
          '#index_sync',
          '#inbox_media',
        ]),
      );
    });

    test('startListening обрабатывает поток входящих обновлений', () async {
      final env = _BridgeEnv();
      addTearDown(env.dispose);
      await env.configure();
      final events = <TelegramInboundEvent>[];
      final sub = env.bridge.inboundStream.listen(events.add);
      addTearDown(sub.cancel);

      final heartbeat = await env.bridge.sendHeartbeat(batteryPercent: 66);
      await env.bridge.startListening();
      env.transport.pushIncoming(
        topic: '#control',
        bytes: env.transport.storedBytes(heartbeat.messageId)!,
        messageId: 6001,
      );
      await env.waitFor(() => events.isNotEmpty);
      expect(events.single.type, TelegramMessageType.control);
      expect(events.single.seq, heartbeat.seq);
      await env.bridge.stopListening();

      // После stopListening обновления не обрабатываются.
      final before = events.length;
      final heartbeat2 = await env.bridge.sendHeartbeat(batteryPercent: 55);
      env.transport.pushIncoming(
        topic: '#control',
        bytes: env.transport.storedBytes(heartbeat2.messageId)!,
        messageId: 6002,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(events.length, before);
    });
  });

  group('Логи и секреты', () {
    test('логи не содержат ключей, сессии и открытого текста', () async {
      final env = _BridgeEnv();
      addTearDown(env.dispose);
      await env.configure();
      await env.bridge.ensureForumTopics();
      final plain = utf8.encode('top-secret-file-content-12345');
      await env.bridge.uploadFile(
        topic: TelegramTopic.inboxMedia,
        assetId: 'asset-log',
        data: plain,
      );
      await env.bridge.sendControl(
        kind: 'status',
        payload: const <String, Object?>{'queueDepth': 0},
      );

      final logs = env.bridge.logs.join('\n');
      expect(logs, isNotEmpty);
      expect(logs, isNot(contains('top-secret-file-content')));
      final seed = await env.bridge.sessionStore.readMasterSeed();
      expect(logs, isNot(contains(base64Encode(seed!))));
      expect(logs, isNot(contains(env.defaultAuthKeyB64)));
      expect(logs, isNot(contains(bytesToHex(seed))));
      expect(logs, contains('загружен'));
      expect(
        env.store.snapshot.values.every((value) => !logs.contains(value)),
        isTrue,
      );
    });

    test('сессия из BIP-39: ключи в SecretStore, фраза не в логах', () async {
      final env = _BridgeEnv();
      addTearDown(env.dispose);
      await env.bridge.acceptConsent();
      final phrase = Bip39.generatePhrase(wordCount: 24, random: Random(15));
      await env.bridge.configureKeysFromMnemonic(phrase);
      await env.bridge.saveSession(
        TelegramSessionData(
          authKeyBase64: base64Encode(List<int>.generate(16, (i) => i)),
          userId: 7,
        ),
      );
      expect(await env.bridge.sessionStore.isConfigured, isTrue);
      final keys = await env.bridge.sessionStore.deriveKeys();
      expect(keys.kMedia, hasLength(32));
      keys.zeroize();
      final logs = env.bridge.logs.join('\n');
      for (final word in phrase.split(' ').take(4)) {
        expect(logs, isNot(contains(word)));
      }
      final kvRows = await env.db.select(env.db.keyValueStore).get();
      for (final row in kvRows) {
        expect(row.value, isNot(contains(phrase)));
      }
    });
  });
}
