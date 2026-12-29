import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/database/app_database.dart' show KvKeys;
import 'package:lan_sync/v2/telegram/telegram_crypto.dart';
import 'package:lan_sync/v2/telegram/telegram_protocol.dart';

void main() {
  group('TelegramTopic и TelegramPacket', () {
    test('5 топиков и домены ключей', () {
      expect(TelegramTopic.values.map((t) => t.wireName), <String>[
        '#inbox_media',
        '#index_sync',
        '#on_demand',
        '#control',
        '#ai_chat',
      ]);
      expect(TelegramTopic.parse('#control'), TelegramTopic.control);
      expect(() => TelegramTopic.parse('#unknown'), throwsFormatException);
      expect(TelegramTopic.inboxMedia.keyDomain, TelegramKeyDomain.media);
      expect(TelegramTopic.onDemand.keyDomain, TelegramKeyDomain.media);
      expect(TelegramTopic.indexSync.keyDomain, TelegramKeyDomain.indexData);
      expect(TelegramTopic.control.keyDomain, TelegramKeyDomain.control);
      expect(TelegramTopic.aiChat.keyDomain, TelegramKeyDomain.aiVault);
    });

    test('строгая сериализация пакета', () {
      final packet = TelegramPacket(
        type: TelegramMessageType.control,
        sentAtMs: 1768478400000,
        assetId: 'asset-1',
        payload: const <String, Object?>{'kind': 'heartbeat', 'battery': 80},
      );
      final decoded = TelegramPacket.decode(packet.encode());
      expect(decoded.type, TelegramMessageType.control);
      expect(decoded.sentAtMs, 1768478400000);
      expect(decoded.assetId, 'asset-1');
      expect(decoded.payload['battery'], 80);

      expect(
        () => TelegramPacket.fromJson(<String, Object?>{
          'type': 'control',
          'sentAtMs': 1,
          'payload': <String, Object?>{},
          'extra': true,
        }),
        throwsFormatException,
      );
      expect(
        () => TelegramPacket.fromJson(<String, Object?>{
          'type': 'unknown_type',
          'sentAtMs': 1,
          'payload': <String, Object?>{},
        }),
        throwsFormatException,
      );
      expect(
        () => TelegramPacket.fromJson(<String, Object?>{
          'type': 'control',
          'sentAtMs': 0,
          'payload': <String, Object?>{},
        }),
        throwsFormatException,
      );
      expect(
        () => TelegramPacket.fromJson(<String, Object?>{
          'type': 'control',
          'sentAtMs': 1,
          'payload': 'nope',
        }),
        throwsFormatException,
      );
      expect(
        () => TelegramPacket.fromJson(<String, Object?>{
          'type': 'control',
          'sentAtMs': '1',
          'payload': <String, Object?>{},
        }),
        throwsFormatException,
      );
      expect(
        () => TelegramPacket(
          type: TelegramMessageType.control,
          sentAtMs: 1,
          payload: const <String, Object?>{'bad': Object()},
        ).validate(),
        throwsFormatException,
      );
    });
  });

  group('ReplayGuard', () {
    final now = DateTime.utc(2026, 1, 15, 12);
    final nowMs = now.millisecondsSinceEpoch;

    test('принимает валидное и отклоняет повторы/старые/просроченные', () {
      final guard = ReplayGuard(clock: () => now);

      final ok = guard.checkAndRecord(
        topic: '#control',
        seq: 1,
        nonce: 'nonce-1',
        sentAtMs: nowMs,
        now: now,
      );
      expect(ok.accepted, isTrue);
      expect(ok.reason, 'ok');
      expect(guard.lastSeqFor('#control'), 1);
      expect(guard.trackedTopics, 1);
      expect(guard.trackedNonces, 1);

      final staleSeq = guard.check(
        topic: '#control',
        seq: 1,
        nonce: 'nonce-2',
        sentAtMs: nowMs,
        now: now,
      );
      expect(staleSeq.accepted, isFalse);
      expect(staleSeq.rejection, ReplayRejection.staleSequence);

      final duplicateNonce = guard.check(
        topic: '#control',
        seq: 2,
        nonce: 'nonce-1',
        sentAtMs: nowMs,
        now: now,
      );
      expect(duplicateNonce.accepted, isFalse);
      expect(duplicateNonce.rejection, ReplayRejection.duplicateNonce);

      final expired = guard.check(
        topic: '#control',
        seq: 2,
        nonce: 'nonce-3',
        sentAtMs: nowMs - 301 * 1000,
        now: now,
      );
      expect(expired.accepted, isFalse);
      expect(expired.rejection, ReplayRejection.clockSkew);

      final future = guard.check(
        topic: '#control',
        seq: 2,
        nonce: 'nonce-4',
        sentAtMs: nowMs + 301 * 1000,
        now: now,
      );
      expect(future.accepted, isFalse);
      expect(future.rejection, ReplayRejection.clockSkew);

      // Границы ±300 сек принимаются.
      final boundaryPast = guard.check(
        topic: '#control',
        seq: 2,
        nonce: 'nonce-5',
        sentAtMs: nowMs - 300 * 1000,
        now: now,
      );
      expect(boundaryPast.accepted, isTrue);
      final boundaryFuture = guard.check(
        topic: '#control',
        seq: 3,
        nonce: 'nonce-6',
        sentAtMs: nowMs + 300 * 1000,
        now: now,
      );
      expect(boundaryFuture.accepted, isTrue);

      final invalid = guard.check(
        topic: '',
        seq: 4,
        nonce: 'nonce-7',
        sentAtMs: nowMs,
        now: now,
      );
      expect(invalid.rejection, ReplayRejection.invalidInput);
      expect(
        guard
            .check(
              topic: '#control',
              seq: -1,
              nonce: 'nonce-8',
              sentAtMs: nowMs,
              now: now,
            )
            .rejection,
        ReplayRejection.invalidInput,
      );
      expect(
        guard
            .check(
              topic: '#control',
              seq: 4,
              nonce: '',
              sentAtMs: nowMs,
              now: now,
            )
            .rejection,
        ReplayRejection.invalidInput,
      );
      expect(guard.acceptedCount, 3);
      expect(guard.rejectedCount, greaterThanOrEqualTo(4));
    });

    test('отклонённые сообщения не отравляют состояние', () {
      final guard = ReplayGuard(clock: () => now);
      final rejected = guard.checkAndRecord(
        topic: '#ai_chat',
        seq: 5,
        nonce: 'old',
        sentAtMs: nowMs - 400 * 1000,
        now: now,
      );
      expect(rejected.accepted, isFalse);
      expect(guard.lastSeqFor('#ai_chat'), isNull);
      expect(guard.trackedNonces, 0);

      final accepted = guard.checkAndRecord(
        topic: '#ai_chat',
        seq: 5,
        nonce: 'old',
        sentAtMs: nowMs,
        now: now,
      );
      expect(accepted.accepted, isTrue);
      expect(guard.lastSeqFor('#ai_chat'), 5);
    });

    test('seq независим по топикам и очистка старого окна работает', () {
      final guard = ReplayGuard(clock: () => now);
      expect(
        guard
            .checkAndRecord(
              topic: '#control',
              seq: 10,
              nonce: 'a',
              sentAtMs: nowMs,
              now: now,
            )
            .accepted,
        isTrue,
      );
      expect(
        guard
            .checkAndRecord(
              topic: '#ai_chat',
              seq: 1,
              nonce: 'b',
              sentAtMs: nowMs,
              now: now,
            )
            .accepted,
        isTrue,
      );
      expect(
        guard
            .checkAndRecord(
              topic: '#control',
              seq: 9,
              nonce: 'c',
              sentAtMs: nowMs,
              now: now,
            )
            .rejection,
        ReplayRejection.staleSequence,
      );
      expect(guard.trackedTopics, 2);
      expect(guard.trackedNonces, 2);

      final later = now.add(const Duration(seconds: 400));
      final laterMs = later.millisecondsSinceEpoch;
      expect(
        guard
            .checkAndRecord(
              topic: '#control',
              seq: 11,
              nonce: 'd',
              sentAtMs: laterMs,
              now: later,
            )
            .accepted,
        isTrue,
      );
      expect(guard.trackedNonces, 1);
      guard.reset();
      expect(guard.trackedTopics, 0);
      expect(guard.trackedNonces, 0);
    });

    test('валидация окна', () {
      expect(() => ReplayGuard(window: Duration.zero), throwsArgumentError);
    });
  });

  group('TelegramRateLimiter', () {
    test('token bucket: расход, ожидание и пополнение', () {
      var now = DateTime.utc(2026, 1, 15, 12);
      final limiter = TelegramRateLimiter(
        clock: () => now,
        bucketCapacity: 2,
        refillPerSecond: 1,
      );
      expect(limiter.tokensAvailable(), closeTo(2, 0.0001));
      expect(limiter.tryConsumeToken(), isTrue);
      expect(limiter.tryConsumeToken(), isTrue);
      expect(limiter.tryConsumeToken(), isFalse);
      expect(limiter.tokenWait(), const Duration(seconds: 1));
      expect(
        () => limiter.consumeTokenOrThrow(),
        throwsA(isA<TelegramTokenBucketException>()),
      );
      expect(limiter.tryConsumeToken(), isFalse);
      now = now.add(const Duration(seconds: 1));
      expect(limiter.tryConsumeToken(), isTrue);
      now = now.add(const Duration(seconds: 10));
      expect(limiter.tokensAvailable(), closeTo(2, 0.0001));
      limiter.resetTokenBucket(now: now);
      expect(limiter.tokensAvailable(now: now), closeTo(2, 0.0001));
    });

    test('FLOOD_WAIT и экспоненциальный backoff с потолком', () {
      var now = DateTime.utc(2026, 1, 15, 12);
      final limiter = TelegramRateLimiter(
        clock: () => now,
        baseBackoff: const Duration(seconds: 1),
        maxBackoff: const Duration(seconds: 8),
      );
      limiter.registerFloodWait(const Duration(seconds: 30), now: now);
      expect(limiter.floodWaitCount, 1);
      expect(limiter.floodWaitRemaining(now: now), const Duration(seconds: 30));
      now = now.add(const Duration(seconds: 10));
      expect(limiter.floodWaitRemaining(now: now), const Duration(seconds: 20));
      limiter.registerFloodWait(const Duration(seconds: 5), now: now);
      expect(limiter.floodWaitRemaining(now: now), const Duration(seconds: 20));
      expect(limiter.floodWaitCount, 2);
      now = now.add(const Duration(seconds: 21));
      expect(limiter.floodWaitRemaining(now: now), isNull);

      expect(limiter.retryBackoff(0), Duration.zero);
      expect(limiter.retryBackoff(1), const Duration(seconds: 1));
      expect(limiter.retryBackoff(2), const Duration(seconds: 2));
      expect(limiter.retryBackoff(3), const Duration(seconds: 4));
      expect(limiter.retryBackoff(4), const Duration(seconds: 8));
      expect(limiter.retryBackoff(10), const Duration(seconds: 8));
      expect(
        limiter.nextRetryDelay(
          1,
          floodWait: const Duration(seconds: 45),
          now: now,
        ),
        const Duration(seconds: 45),
      );
      limiter.resetFloodWait();
      expect(limiter.floodWaitCount, 0);
      expect(limiter.floodWaitRemaining(now: now), isNull);
    });

    test(
      'суточный лимит: резервирование/возврат/подтверждение и персист KV',
      () async {
        var now = DateTime.utc(2026, 1, 15, 23, 0);
        final kv = <String, String>{};
        TelegramRateLimiter create() => TelegramRateLimiter(
          readKv: (key) async => kv[key],
          writeKv: (key, value) async {
            kv[key] = value;
          },
          clock: () => now,
          dailyLimitBytes: 1000,
        );
        final limiter = create();

        final first = await limiter.reserveDailyBytes(600, now: now);
        expect(first.bytes, 600);
        expect(first.day, '2026-01-15');
        expect(kv[KvKeys.v2TelegramDailyBytes], contains('"day":"2026-01-15"'));
        expect(kv[KvKeys.v2TelegramDailyBytes], contains('"reserved":600'));
        expect(KvKeys.v2TelegramDailyBytes, 'v2_telegram_daily_bytes_v1');

        await expectLater(
          limiter.reserveDailyBytes(500, now: now),
          throwsA(
            isA<TelegramQuotaExceededException>()
                .having((e) => e.requestedBytes, 'requestedBytes', 500)
                .having((e) => e.limitBytes, 'limitBytes', 1000)
                .having((e) => e.usedBytes, 'usedBytes', 0)
                .having((e) => e.reservedBytes, 'reservedBytes', 600),
          ),
        );
        var usage = await limiter.dailyUsage(now: now);
        expect(usage.usedBytes, 0);
        expect(usage.reservedBytes, 600);
        expect(usage.availableBytes, 400);

        // Подтверждение с фактическим объёмом возвращает остаток.
        await limiter.commitDailyReservation(
          first.id,
          actualBytes: 400,
          now: now,
        );
        usage = await limiter.dailyUsage(now: now);
        expect(usage.usedBytes, 400);
        expect(usage.reservedBytes, 0);
        expect(usage.availableBytes, 600);
        // Повторное подтверждение идемпотентно.
        await limiter.commitDailyReservation(
          first.id,
          actualBytes: 400,
          now: now,
        );
        expect((await limiter.dailyUsage(now: now)).usedBytes, 400);

        final second = await limiter.reserveDailyBytes(500, now: now);
        await limiter.refundDailyReservation(second.id, now: now);
        usage = await limiter.dailyUsage(now: now);
        expect(usage.reservedBytes, 0);
        expect(usage.usedBytes, 400);
        await limiter.refundDailyReservation(second.id, now: now);
        expect((await limiter.dailyUsage(now: now)).reservedBytes, 0);

        await expectLater(
          limiter.reserveDailyBytes(700, now: now),
          throwsA(isA<TelegramQuotaExceededException>()),
        );
        final third = await limiter.reserveDailyBytes(600, now: now);
        expect(third.bytes, 600);

        // Новый экземпляр читает персистентный счётчик из KV.
        final restarted = create();
        usage = await restarted.dailyUsage(now: now);
        expect(usage.usedBytes, 400);
        expect(usage.reservedBytes, 600);
        expect(kv[KvKeys.v2TelegramDailyBytes], contains('"bytes":400'));

        // Смена UTC-дня сбрасывает суточный счётчик.
        now = DateTime.utc(2026, 1, 16, 0, 1);
        usage = await restarted.dailyUsage(now: now);
        expect(usage.day, '2026-01-16');
        expect(usage.usedBytes, 0);
        expect(usage.reservedBytes, 0);
        // Подтверждение вчерашнего резерва не портит новый день.
        await restarted.commitDailyReservation(
          third.id,
          actualBytes: 600,
          now: now,
        );
        expect((await restarted.dailyUsage(now: now)).usedBytes, 0);
        final fresh = await restarted.reserveDailyBytes(1000, now: now);
        expect(fresh.day, '2026-01-16');
        await restarted.resetDailyCounter(now: now);
        expect((await restarted.dailyUsage(now: now)).reservedBytes, 0);
      },
    );

    test('атомарное резервирование при конкурентных запросах', () async {
      final now = DateTime.utc(2026, 1, 15, 12);
      final kv = <String, String>{};
      final limiter = TelegramRateLimiter(
        readKv: (key) async => kv[key],
        writeKv: (key, value) async {
          kv[key] = value;
        },
        clock: () => now,
        dailyLimitBytes: 1000,
      );
      final futures = <Future<bool>>[
        for (var i = 0; i < 4; i++)
          limiter
              .reserveDailyBytes(300, now: now)
              .then((_) => true)
              .catchError((Object _) => false),
      ];
      final results = await Future.wait(futures);
      expect(results.where((ok) => ok).length, 3);
      expect(results.where((ok) => !ok).length, 1);
      final usage = await limiter.dailyUsage(now: now);
      expect(usage.reservedBytes, 900);
      expect(usage.usedBytes, 0);
    });

    test('валидация параметров и ошибок резервирования', () async {
      final limiter = TelegramRateLimiter(
        clock: () => DateTime.utc(2026, 1, 15),
        dailyLimitBytes: 100,
      );
      expect(() => limiter.reserveDailyBytes(-1), throwsArgumentError);
      final reservation = await limiter.reserveDailyBytes(50);
      await expectLater(
        limiter.commitDailyReservation(reservation.id, actualBytes: 51),
        throwsArgumentError,
      );
      expect(
        () => TelegramRateLimiter(dailyLimitBytes: 0),
        throwsArgumentError,
      );
      expect(() => TelegramRateLimiter(bucketCapacity: 0), throwsArgumentError);
      expect(
        () => TelegramRateLimiter(refillPerSecond: 0),
        throwsArgumentError,
      );
    });
  });
}
