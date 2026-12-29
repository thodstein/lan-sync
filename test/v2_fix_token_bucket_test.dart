import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/sync/device/device_registry_service.dart';
import 'package:lan_sync/sync/device/transfer_router_service.dart';

class _BucketHarness {
  _BucketHarness._(this.db, this.registry, this.peerId);

  final AppDatabase db;
  final DeviceRegistryService registry;
  final String peerId;

  late TransferRouterService router;
  DateTime now = DateTime.utc(2026, 12, 30, 12);
  bool advanceClockOnSleep = true;
  final List<Duration> sleeps = <Duration>[];

  Future<void> sleep(Duration duration) async {
    sleeps.add(duration);
    if (advanceClockOnSleep) {
      now = now.add(duration);
    }
  }

  static Future<_BucketHarness> create() async {
    final db = AppDatabase(NativeDatabase.memory());
    final registry = DeviceRegistryService(
      db: db,
      clock: () => DateTime.utc(2026),
    );
    final crypto = CryptoService(secretStore: InMemorySecretStore());
    final identity = await crypto.loadOrCreateIdentity();
    final peer = await registry.upsertDevice(
      name: 'Peer',
      platform: 'android',
      publicKey: identity.ed25519PublicKeyBase64,
      x25519PublicKey: identity.x25519PublicKeyBase64,
    );
    final harness = _BucketHarness._(db, registry, peer!.deviceId);
    harness.router = harness._buildRouter();
    return harness;
  }

  TransferRouterService _buildRouter() {
    return TransferRouterService(
      db: db,
      registry: registry,
      sendViaLan: (peerId, payload, onProgress) async {
        final total = payload.declaredSizeBytes ?? 100;
        await onProgress(TransferProgress(bytesSent: total, totalBytes: total));
        return TransferSendResult(bytesSent: total, totalBytes: total);
      },
      sendViaCloud: (peerId, payload, onProgress) async =>
          const TransferSendResult(),
      isLanAvailable: (peerId) async => true,
      isCloudConnected: (peerId) async => false,
      ensureCloudConnection: (peerId) async => false,
      currentNetworkInfo: () async =>
          const TransferNetworkInfo(TransferNetworkType.wifi),
      clock: () => now,
      sleep: sleep,
      defaultMaxAttempts: 1,
      retryBackoff: const Duration(milliseconds: 1),
    );
  }

  Future<RoutedTransferReport> send(int bytes, {required int speed}) {
    return router.send(
      RoutedTransferRequest(
        recipients: <String>[peerId],
        payload: RoutedTransferPayload(
          type: TransferPayloadType.files,
          data: <String, dynamic>{'size': bytes},
        ),
        speedLimitByPeer: <String, int>{peerId: speed},
        maxAttempts: 1,
      ),
    );
  }

  Future<void> dispose() async {
    await router.dispose();
    await registry.dispose();
    await db.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('frozen clock + instant sleep: rate limiter finishes bounded and transfer completes', () async {
    final h = await _BucketHarness.create();
    try {
      h.advanceClockOnSleep = false;
      final report = await h.send(5000, speed: 1000);
      expect(report.allCompleted, isTrue);
      // 5000 байт при лимите 1000 байт/с: 1000 сразу + 4 ожидания по 1 с.
      expect(h.sleeps, hasLength(4));
      expect(h.sleeps.every((d) => d == const Duration(seconds: 1)), isTrue);
    } finally {
      await h.dispose();
    }
  });

  test('frozen clock: iteration cap stops pathological wait loop', () async {
    final h = await _BucketHarness.create();
    try {
      h.advanceClockOnSleep = false;
      final stopwatch = Stopwatch()..start();
      final report = await h.send(12000, speed: 1);
      stopwatch.stop();
      expect(report.allCompleted, isTrue);
      expect(h.sleeps.length, lessThanOrEqualTo(10000));
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 5)));
    } finally {
      await h.dispose();
    }
  });

  test('advancing clock: normal rate limiting preserves waits', () async {
    final h = await _BucketHarness.create();
    try {
      h.advanceClockOnSleep = true;
      final startedAt = h.now;
      final report = await h.send(5000, speed: 1000);
      expect(report.allCompleted, isTrue);
      expect(h.sleeps, hasLength(4));
      expect(h.now.difference(startedAt), const Duration(seconds: 4));
    } finally {
      await h.dispose();
    }
  });
}
