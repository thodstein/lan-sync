import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/network/transport/peer_lookup.dart';
import 'package:lan_sync/network/transport/transport_client.dart';
import 'package:lan_sync/network/transport/transport_server.dart';
import 'package:lan_sync/sync/device/device_registry_service.dart';
import 'package:lan_sync/sync/device/transfer_router_service.dart';

class _FakeClock {
  DateTime now = DateTime.utc(2026, 12, 29, 12);
  final List<Duration> sleeps = <Duration>[];

  Future<void> sleep(Duration duration) async {
    sleeps.add(duration);
    now = now.add(duration);
  }
}

class _Peer {
  const _Peer(this.deviceId, this.identity);

  final String deviceId;
  final DeviceIdentity identity;
}

class _RouterHarness {
  _RouterHarness._(
    this.db,
    this.registry,
    this.clock,
    this.lanCalls,
    this.cloudCalls,
  );

  final AppDatabase db;
  final DeviceRegistryService registry;
  final _FakeClock clock;
  final List<({String peerId, RoutedTransferPayload payload})> lanCalls;
  final List<({String peerId, RoutedTransferPayload payload})> cloudCalls;
  late TransferRouterService router;

  TransferNetworkInfo network = const TransferNetworkInfo(
    TransferNetworkType.wifi,
  );
  bool mobileConsent = true;
  bool roamingAllowed = true;
  bool killSwitchActive = false;
  final Set<String> lanAvailable = <String>{};
  final Set<String> cloudConnected = <String>{};
  final Set<String> cloudConnectible = <String>{};
  final Map<String, TransferSendCallback> lanHandlers =
      <String, TransferSendCallback>{};
  final Map<String, TransferSendCallback> cloudHandlers =
      <String, TransferSendCallback>{};
  final List<TransferRouterService> _routers = <TransferRouterService>[];

  static Future<_RouterHarness> create({
    int maxQueuedJobs = 200,
    int defaultMaxAttempts = 3,
  }) async {
    final db = AppDatabase(NativeDatabase.memory());
    final clock = _FakeClock();
    final registry = DeviceRegistryService(db: db, clock: () => clock.now);
    final lanCalls = <({String peerId, RoutedTransferPayload payload})>[];
    final cloudCalls = <({String peerId, RoutedTransferPayload payload})>[];
    final harness = _RouterHarness._(db, registry, clock, lanCalls, cloudCalls);
    harness.router = harness.createRouter(
      maxQueuedJobs: maxQueuedJobs,
      defaultMaxAttempts: defaultMaxAttempts,
    );
    return harness;
  }

  TransferRouterService createRouter({
    int maxQueuedJobs = 200,
    int defaultMaxAttempts = 3,
  }) {
    final router = TransferRouterService(
      db: db,
      registry: registry,
      sendViaLan: _sendLan,
      sendViaCloud: _sendCloud,
      isLanAvailable: (peerId) async => lanAvailable.contains(peerId),
      isCloudConnected: (peerId) async => cloudConnected.contains(peerId),
      ensureCloudConnection: (peerId) async =>
          cloudConnectible.contains(peerId),
      currentNetworkInfo: () async => network,
      mobileDataConsentProvider: () async => mobileConsent,
      roamingAllowedProvider: () async => roamingAllowed,
      killSwitchActiveProvider: () async => killSwitchActive,
      clock: () => clock.now,
      sleep: clock.sleep,
      maxQueuedJobs: maxQueuedJobs,
      defaultMaxAttempts: defaultMaxAttempts,
      retryBackoff: const Duration(milliseconds: 10),
    );
    _routers.add(router);
    return router;
  }

  Future<_Peer> addPeer(
    String name, {
    NetworkPolicy policy = NetworkPolicy.auto,
  }) async {
    final crypto = CryptoService(secretStore: InMemorySecretStore());
    final identity = await crypto.loadOrCreateIdentity();
    final entry = await registry.upsertDevice(
      name: name,
      platform: 'android',
      publicKey: identity.ed25519PublicKeyBase64,
      x25519PublicKey: identity.x25519PublicKeyBase64,
    );
    if (policy != NetworkPolicy.auto) {
      await registry.setNetworkPolicy(entry!.deviceId, policy);
    }
    return _Peer(entry!.deviceId, identity);
  }

  Future<TransferSendResult> _defaultSend(
    String peerId,
    RoutedTransferPayload payload,
    TransferProgressCallback onProgress,
  ) async {
    final total = payload.declaredSizeBytes ?? 100;
    await onProgress(TransferProgress(bytesSent: total, totalBytes: total));
    return TransferSendResult(bytesSent: total, totalBytes: total);
  }

  Future<TransferSendResult> _sendLan(
    String peerId,
    RoutedTransferPayload payload,
    TransferProgressCallback onProgress,
  ) {
    lanCalls.add((peerId: peerId, payload: payload));
    final handler = lanHandlers[peerId];
    return (handler ?? _defaultSend)(peerId, payload, onProgress);
  }

  Future<TransferSendResult> _sendCloud(
    String peerId,
    RoutedTransferPayload payload,
    TransferProgressCallback onProgress,
  ) {
    cloudCalls.add((peerId: peerId, payload: payload));
    final handler = cloudHandlers[peerId];
    return (handler ?? _defaultSend)(peerId, payload, onProgress);
  }

  Future<void> dispose() async {
    for (final router in _routers) {
      await router.dispose();
    }
    await registry.dispose();
    await db.close();
  }
}

Future<void> _waitFor(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
  String? reason,
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition() && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(condition(), isTrue, reason: reason ?? 'условие не выполнено');
}

Future<int> _freePort() async {
  final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = socket.port;
  await socket.close();
  return port;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('DeviceRegistryService (3+ устройства)', () {
    test(
      'список, вычисление deviceId, роли, группы и повреждённые ключи',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        final now = DateTime.utc(2026, 12, 29, 10);
        final registry = DeviceRegistryService(db: db, clock: () => now);
        try {
          final peers = <_Peer>[];
          for (final name in <String>['PC', 'Phone', 'Tablet']) {
            final crypto = CryptoService(secretStore: InMemorySecretStore());
            final identity = await crypto.loadOrCreateIdentity();
            peers.add(_Peer(identity.deviceId, identity));
            await registry.upsertDevice(
              name: name,
              platform: 'test',
              publicKey: identity.ed25519PublicKeyBase64,
              x25519PublicKey: identity.x25519PublicKeyBase64,
              role: name == 'PC' ? DeviceRole.owner : DeviceRole.trusted,
              groupLabel: name == 'Phone' ? 'Семья' : '',
            );
          }
          // Повреждённые ключи в БД не должны ронять список.
          await db.upsertPairedDevice(
            name: 'Broken-1',
            platform: 'x',
            publicKey: 'not-base64!!!',
          );
          await db.upsertPairedDevice(
            name: 'Broken-2',
            platform: 'x',
            publicKey: base64Encode(<int>[1, 2, 3]),
          );

          final entries = await registry.listDevices();
          expect(entries, hasLength(3));
          for (final entry in entries) {
            final expected = peers
                .firstWhere((p) => p.deviceId == entry.deviceId)
                .deviceId;
            expect(entry.deviceId, expected);
            expect(entry.fingerprint, hasLength(64));
            expect(entry.keyId, isNotEmpty);
            expect(entry.x25519PublicKey, isNotEmpty);
            expect(entry.revoked, isFalse);
          }
          final pc = entries.firstWhere((e) => e.name == 'PC');
          expect(pc.role, DeviceRole.owner);
          expect(pc.networkPolicy, NetworkPolicy.auto);
          final phone = entries.firstWhere((e) => e.name == 'Phone');
          expect(phone.groupLabel, 'Семья');

          await registry.setRole(phone.deviceId, DeviceRole.guest);
          await registry.setGroupLabel(phone.deviceId, 'Гости');
          await registry.setNetworkPolicy(
            phone.deviceId,
            NetworkPolicy.wifiOnly,
          );
          final updated = await registry.findDevice(phone.deviceId);
          expect(updated!.role, DeviceRole.guest);
          expect(updated.groupLabel, 'Гости');
          expect(updated.networkPolicy, NetworkPolicy.wifiOnly);
          expect(
            await registry.resolveRecipientPolicy(phone.deviceId),
            NetworkPolicy.wifiOnly,
          );
          expect(
            await registry.resolveRecipientPolicy(
              phone.deviceId,
              override: NetworkPolicy.cloudOnly,
            ),
            NetworkPolicy.cloudOnly,
          );
        } finally {
          await registry.dispose();
          await db.close();
        }
      },
    );

    test(
      'присутствие в БД/KV, события и отсутствие секретов в логах',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        final now = DateTime.utc(2026, 12, 29, 10);
        final logs = <String>[];
        final registry = DeviceRegistryService(
          db: db,
          clock: () => now,
          onLog: logs.add,
        );
        try {
          final crypto = CryptoService(secretStore: InMemorySecretStore());
          final identity = await crypto.loadOrCreateIdentity();
          final entry = await registry.upsertDevice(
            name: 'Phone',
            platform: 'android',
            publicKey: identity.ed25519PublicKeyBase64,
            x25519PublicKey: identity.x25519PublicKeyBase64,
          );
          final events = <DeviceRegistryEvent>[];
          final sub = registry.events.listen(events.add);

          final updated = await registry.updatePresence(
            entry!.deviceId,
            DeviceRoute.lan,
            online: true,
            at: now,
          );
          expect(updated!.lastRoute, DeviceRoute.lan);
          expect(updated.online, isTrue);
          expect(updated.lastSeenAt!.isAtSameMomentAs(now), isTrue);

          final online = await registry.listDevices(
            activePeerIds: <String>{entry.deviceId},
          );
          expect(online.single.online, isTrue);
          expect((await registry.listDevices()).single.online, isTrue);

          await registry.setRole(entry.deviceId, DeviceRole.owner);
          await _waitFor(() => events.length >= 2);
          expect(
            events.map((e) => e.type),
            containsAll(<DeviceRegistryEventType>[
              DeviceRegistryEventType.presence,
              DeviceRegistryEventType.updated,
            ]),
          );
          final rawCache = await db.getKv(KvKeys.devicePresenceCache);
          expect(rawCache, isNotNull);
          final decoded = jsonDecode(rawCache!) as Map<String, dynamic>;
          expect(decoded.containsKey(entry.deviceId), isTrue);
          expect(rawCache, isNot(contains(identity.ed25519PublicKeyBase64)));
          expect(
            logs.any((l) => l.contains(identity.ed25519PublicKeyBase64)),
            isFalse,
          );
          expect(
            logs.any((l) => l.contains(identity.x25519PublicKeyBase64)),
            isFalse,
          );
          await sub.cancel();
        } finally {
          await registry.dispose();
          await db.close();
        }
      },
    );

    test(
      'отзыв не затрагивает другие пиры, восстановление и re-pair',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        final now = DateTime.utc(2026, 12, 29, 10);
        final registry = DeviceRegistryService(db: db, clock: () => now);
        try {
          final identities = <DeviceIdentity>[];
          final ids = <String>[];
          for (final name in <String>['A', 'B', 'C']) {
            final crypto = CryptoService(secretStore: InMemorySecretStore());
            final identity = await crypto.loadOrCreateIdentity();
            identities.add(identity);
            final entry = await registry.upsertDevice(
              name: name,
              platform: 'test',
              publicKey: identity.ed25519PublicKeyBase64,
              x25519PublicKey: identity.x25519PublicKeyBase64,
            );
            ids.add(entry!.deviceId);
          }
          final events = <DeviceRegistryEvent>[];
          final sub = registry.events.listen(events.add);

          final revokeEvent = await registry.revokeDevice(ids[0]);
          expect(revokeEvent, isNotNull);
          expect(revokeEvent!.deviceId, ids[0]);
          expect(revokeEvent.type, DeviceRegistryEventType.revoked);
          expect(revokeEvent.entry!.revoked, isTrue);

          // Запись не удалена, но исключена из активных получателей.
          final all = await registry.listDevices();
          expect(all, hasLength(3));
          expect(
            await registry.activeRecipientIds(),
            containsAll(<String>[ids[1], ids[2]]),
          );
          expect(await registry.activeRecipientIds(), isNot(contains(ids[0])));
          expect(await registry.isRevoked(ids[0]), isTrue);
          expect(await registry.isRevoked(ids[1]), isFalse);

          await expectLater(
            registry.resolveRecipientPolicy(ids[0]),
            throwsA(isA<DeviceRevokedException>()),
          );

          // Присутствие отозванного всегда offline.
          final presence = await registry.updatePresence(
            ids[0],
            DeviceRoute.cloud,
            online: true,
          );
          expect(presence!.lastRoute, DeviceRoute.offline);
          expect(presence.online, isFalse);

          final restored = await registry.restoreDevice(ids[0]);
          expect(restored!.type, DeviceRegistryEventType.restored);
          expect(await registry.isRevoked(ids[0]), isFalse);
          expect(await registry.activeRecipientIds(), contains(ids[0]));

          // Повторный отзыв и re-pair через upsert снимает отзыв.
          await registry.revokeDevice(ids[1]);
          final repaired = await registry.upsertDevice(
            name: 'B-new',
            platform: 'test',
            publicKey: identities[1].ed25519PublicKeyBase64,
            x25519PublicKey: identities[1].x25519PublicKeyBase64,
          );
          expect(repaired!.revoked, isFalse);
          expect(repaired.name, 'B-new');
          await _waitFor(
            () => events.any(
              (e) =>
                  e.type == DeviceRegistryEventType.restored &&
                  e.deviceId == ids[1],
            ),
          );

          // Битый KV-кэш присутствия не ломает список.
          await db.setKv(KvKeys.devicePresenceCache, '{не-json');
          expect(await registry.listDevices(), hasLength(3));
          await db.setKv(
            KvKeys.devicePresenceCache,
            jsonEncode(<String, dynamic>{
              ids[2]: <String, dynamic>{
                'route': 'cloud',
                'online': true,
                'at': now.millisecondsSinceEpoch,
              },
            }),
          );
          final cEntry = (await registry.listDevices()).firstWhere(
            (e) => e.deviceId == ids[2],
          );
          expect(cEntry.online, isTrue);
          expect(cEntry.lastRoute, DeviceRoute.cloud);
          await sub.cancel();
        } finally {
          await registry.dispose();
          await db.close();
        }
      },
    );
  });

  group('TransferRouterService: маршрутизация и очереди', () {
    test('3 получателя: LAN, cloud и offline-очередь; параллельная отправка и отчёт', () async {
      final h = await _RouterHarness.create();
      try {
        final a = await h.addPeer('A');
        final b = await h.addPeer('B');
        final c = await h.addPeer('C');
        h.lanAvailable.add(a.deviceId);
        h.cloudConnectible.add(b.deviceId);

        final gate = Completer<void>();
        var started = 0;
        Future<TransferSendResult> slow(
          String peerId,
          RoutedTransferPayload payload,
          TransferProgressCallback onProgress,
        ) async {
          started++;
          await gate.future;
          final total = payload.declaredSizeBytes ?? 0;
          await onProgress(
            TransferProgress(bytesSent: total, totalBytes: total),
          );
          return TransferSendResult(bytesSent: total, totalBytes: total);
        }

        h.lanHandlers[a.deviceId] = slow;
        h.cloudHandlers[b.deviceId] = slow;

        final sendFuture = h.router.send(
          RoutedTransferRequest(
            id: 'req-1',
            recipients: <String>[a.deviceId, b.deviceId, c.deviceId],
            payload: const RoutedTransferPayload(
              type: TransferPayloadType.text,
              data: <String, dynamic>{'text': 'hello', 'size': 2048},
            ),
            maxAttempts: 1,
          ),
        );
        await _waitFor(
          () => started == 2,
          reason: 'A и B должны стартовать параллельно',
        );
        gate.complete();
        final report = await sendFuture;
        expect(report.requestId, 'req-1');
        expect(report.receipts, hasLength(3));
        final byPeer = <String, RoutedTransferReceipt>{
          for (final receipt in report.receipts) receipt.peerId: receipt,
        };
        expect(byPeer[a.deviceId]!.route, TransferRoute.lan);
        expect(byPeer[a.deviceId]!.status, TransferJobStatus.completed);
        expect(byPeer[a.deviceId]!.reason, contains('LAN'));
        expect(byPeer[b.deviceId]!.route, TransferRoute.cloud);
        expect(byPeer[b.deviceId]!.status, TransferJobStatus.completed);
        expect(byPeer[b.deviceId]!.reason, contains('облако'));
        expect(byPeer[c.deviceId]!.route, TransferRoute.offline);
        expect(byPeer[c.deviceId]!.status, TransferJobStatus.queued);
        expect(byPeer[c.deviceId]!.reason, contains('офлайн'));
        expect(byPeer[a.deviceId]!.bytesSent, 2048);
        expect(report.completedCount, 2);
        expect(report.queuedCount, 1);
        expect(h.lanCalls, hasLength(1));
        expect(h.cloudCalls, hasLength(1));
        expect(h.router.offlineQueueLength, 1);

        // Появление связи: повтор из офлайн-очереди завершает передачу.
        h.cloudConnectible.add(c.deviceId);
        final retried = await h.router.retryQueued();
        expect(retried.receipts, hasLength(1));
        expect(retried.receipts.single.peerId, c.deviceId);
        expect(retried.receipts.single.route, TransferRoute.cloud);
        expect(retried.receipts.single.status, TransferJobStatus.completed);
        expect(h.router.offlineQueueLength, 0);
        final rawQueue = await h.db.getKv(KvKeys.transferRouterQueue);
        final decoded = jsonDecode(rawQueue!) as Map<String, dynamic>;
        expect(decoded['jobs'], isEmpty);
      } finally {
        await h.dispose();
      }
    });

    test('матрица политик: default из реестра, override запроса, lanOnly/cloudOnly/wifiOnly/mobile/roaming', () async {
      final h = await _RouterHarness.create();
      try {
        final lanOnlyPeer = await h.addPeer(
          'lan-only',
          policy: NetworkPolicy.lanOnly,
        );
        final cloudOnlyPeer = await h.addPeer(
          'cloud-only',
          policy: NetworkPolicy.cloudOnly,
        );
        final wifiOnlyPeer = await h.addPeer(
          'wifi-only',
          policy: NetworkPolicy.wifiOnly,
        );
        final mobilePeer = await h.addPeer(
          'mobile',
          policy: NetworkPolicy.mobileAllowed,
        );
        h.cloudConnectible.addAll(<String>[
          lanOnlyPeer.deviceId,
          cloudOnlyPeer.deviceId,
          wifiOnlyPeer.deviceId,
          mobilePeer.deviceId,
        ]);
        h.lanAvailable.addAll(<String>[
          lanOnlyPeer.deviceId,
          cloudOnlyPeer.deviceId,
        ]);

        // lanOnly без LAN -> очередь, облако запрещено; cloudOnly игнорирует LAN.
        h.lanAvailable.remove(lanOnlyPeer.deviceId);
        var report = await h.router.send(
          RoutedTransferRequest(
            recipients: <String>[lanOnlyPeer.deviceId, cloudOnlyPeer.deviceId],
            payload: const RoutedTransferPayload(
              type: TransferPayloadType.files,
              data: <String, dynamic>{'size': 10},
            ),
            maxAttempts: 1,
          ),
        );
        var byPeer = <String, RoutedTransferReceipt>{
          for (final r in report.receipts) r.peerId: r,
        };
        expect(byPeer[lanOnlyPeer.deviceId]!.route, TransferRoute.offline);
        expect(byPeer[lanOnlyPeer.deviceId]!.status, TransferJobStatus.queued);
        expect(byPeer[lanOnlyPeer.deviceId]!.reason, contains('lanOnly'));
        expect(byPeer[cloudOnlyPeer.deviceId]!.route, TransferRoute.cloud);
        expect(
          byPeer[cloudOnlyPeer.deviceId]!.status,
          TransferJobStatus.completed,
        );
        expect(
          h.lanCalls.map((c) => c.peerId),
          isNot(contains(lanOnlyPeer.deviceId)),
        );
        expect(
          h.lanCalls.map((c) => c.peerId),
          isNot(contains(cloudOnlyPeer.deviceId)),
        );

        // Override запроса переопределяет политику устройства в обе стороны.
        report = await h.router.send(
          RoutedTransferRequest(
            recipients: <String>[lanOnlyPeer.deviceId, cloudOnlyPeer.deviceId],
            payload: const RoutedTransferPayload(
              type: TransferPayloadType.files,
              data: <String, dynamic>{'size': 10},
            ),
            networkPreference: NetworkPreference.cloudOnly,
            maxAttempts: 1,
          ),
        );
        byPeer = <String, RoutedTransferReceipt>{
          for (final r in report.receipts) r.peerId: r,
        };
        expect(byPeer[lanOnlyPeer.deviceId]!.route, TransferRoute.cloud);
        expect(
          byPeer[lanOnlyPeer.deviceId]!.status,
          TransferJobStatus.completed,
        );
        expect(
          (await h.registry.findDevice(lanOnlyPeer.deviceId))!.networkPolicy,
          NetworkPolicy.lanOnly,
        );

        report = await h.router.send(
          RoutedTransferRequest(
            recipients: <String>[cloudOnlyPeer.deviceId],
            payload: const RoutedTransferPayload(
              type: TransferPayloadType.files,
              data: <String, dynamic>{'size': 10},
            ),
            networkPreference: NetworkPreference.lanOnly,
            maxAttempts: 1,
          ),
        );
        expect(report.receipts.single.route, TransferRoute.lan);
        expect(report.receipts.single.status, TransferJobStatus.completed);

        // wifiOnly на мобильной сети -> ожидание Wi-Fi с понятной причиной.
        h.network = const TransferNetworkInfo(TransferNetworkType.mobile);
        report = await h.router.send(
          RoutedTransferRequest(
            recipients: <String>[wifiOnlyPeer.deviceId],
            payload: const RoutedTransferPayload(
              type: TransferPayloadType.clipboard,
              data: <String, dynamic>{'bytes': 5},
            ),
            maxAttempts: 1,
          ),
        );
        expect(report.receipts.single.status, TransferJobStatus.queued);
        expect(report.receipts.single.reason, contains('wifiOnly'));

        // Очередь wifiOnly просыпается на Wi-Fi.
        h.network = const TransferNetworkInfo(TransferNetworkType.wifi);
        h.lanAvailable.remove(wifiOnlyPeer.deviceId);
        final wifiRetry = await h.router.retryQueued();
        expect(
          wifiRetry.receipts
              .firstWhere((r) => r.peerId == wifiOnlyPeer.deviceId)
              .route,
          TransferRoute.cloud,
        );

        // Мобильные данные требуют явного согласия; роуминг — отдельного.
        h.network = const TransferNetworkInfo(TransferNetworkType.mobile);
        h.mobileConsent = false;
        report = await h.router.send(
          RoutedTransferRequest(
            recipients: <String>[mobilePeer.deviceId],
            payload: const RoutedTransferPayload(
              type: TransferPayloadType.chat,
              data: <String, dynamic>{'bytes': 5},
            ),
            maxAttempts: 1,
          ),
        );
        expect(report.receipts.single.status, TransferJobStatus.queued);
        expect(report.receipts.single.reason, contains('Мобильные данные'));

        h.mobileConsent = true;
        final mobileRetry = await h.router.retryQueued();
        final mobileReceipt = mobileRetry.receipts.firstWhere(
          (r) => r.peerId == mobilePeer.deviceId,
        );
        expect(mobileReceipt.route, TransferRoute.cloud);
        expect(mobileReceipt.status, TransferJobStatus.completed);

        h.network = const TransferNetworkInfo(TransferNetworkType.roaming);
        h.roamingAllowed = false;
        report = await h.router.send(
          RoutedTransferRequest(
            recipients: <String>[mobilePeer.deviceId],
            payload: const RoutedTransferPayload(
              type: TransferPayloadType.chat,
              data: <String, dynamic>{'bytes': 5},
            ),
            maxAttempts: 1,
          ),
        );
        expect(report.receipts.single.status, TransferJobStatus.queued);
        expect(report.receipts.single.reason, contains('Роуминг'));

        h.roamingAllowed = true;
        final roamingRetry = await h.router.retryQueued();
        final roamingReceipt = roamingRetry.receipts.firstWhere(
          (r) => r.peerId == mobilePeer.deviceId,
        );
        expect(roamingReceipt.route, TransferRoute.cloud);
        expect(roamingReceipt.status, TransferJobStatus.completed);
      } finally {
        await h.dispose();
      }
    });

    test(
      'fallback LAN→cloud при сбое LAN и запрет fallback для lanOnly',
      () async {
        final h = await _RouterHarness.create();
        try {
          final autoPeer = await h.addPeer('auto');
          final lanOnlyPeer = await h.addPeer(
            'lan-only',
            policy: NetworkPolicy.lanOnly,
          );
          h.lanAvailable.addAll(<String>[
            autoPeer.deviceId,
            lanOnlyPeer.deviceId,
          ]);
          h.cloudConnectible.addAll(<String>[
            autoPeer.deviceId,
            lanOnlyPeer.deviceId,
          ]);
          h.lanHandlers[autoPeer.deviceId] = (_, _, _) async {
            throw StateError('LAN оборвался');
          };
          h.lanHandlers[lanOnlyPeer.deviceId] = (_, _, _) async {
            throw StateError('LAN оборвался');
          };

          final report = await h.router.send(
            RoutedTransferRequest(
              recipients: <String>[autoPeer.deviceId, lanOnlyPeer.deviceId],
              payload: const RoutedTransferPayload(
                type: TransferPayloadType.link,
                data: <String, dynamic>{
                  'url': 'https://example.com',
                  'size': 12,
                },
              ),
              maxAttempts: 1,
            ),
          );
          final byPeer = <String, RoutedTransferReceipt>{
            for (final r in report.receipts) r.peerId: r,
          };
          expect(byPeer[autoPeer.deviceId]!.route, TransferRoute.cloud);
          expect(
            byPeer[autoPeer.deviceId]!.status,
            TransferJobStatus.completed,
          );
          expect(byPeer[autoPeer.deviceId]!.reason, contains('резервный'));
          expect(
            h.cloudCalls.map((c) => c.peerId),
            contains(autoPeer.deviceId),
          );
          expect(
            byPeer[lanOnlyPeer.deviceId]!.status,
            TransferJobStatus.failed,
          );
          expect(byPeer[lanOnlyPeer.deviceId]!.route, TransferRoute.lan);
          expect(
            h.cloudCalls.map((c) => c.peerId),
            isNot(contains(lanOnlyPeer.deviceId)),
          );

          // Kill switch запрещает облачный маршрут, но не LAN.
          h.killSwitchActive = true;
          final lanPeer = await h.addPeer('lan-kill');
          h.lanAvailable.add(lanPeer.deviceId);
          final lanReport = await h.router.send(
            RoutedTransferRequest(
              recipients: <String>[lanPeer.deviceId],
              payload: const RoutedTransferPayload(
                type: TransferPayloadType.text,
                data: <String, dynamic>{'size': 1},
              ),
              maxAttempts: 1,
            ),
          );
          expect(lanReport.receipts.single.route, TransferRoute.lan);
          expect(lanReport.receipts.single.status, TransferJobStatus.completed);

          final cloudPeer = await h.addPeer('cloud-kill');
          h.cloudConnectible.add(cloudPeer.deviceId);
          final cloudReport = await h.router.send(
            RoutedTransferRequest(
              recipients: <String>[cloudPeer.deviceId],
              payload: const RoutedTransferPayload(
                type: TransferPayloadType.text,
                data: <String, dynamic>{'size': 1},
              ),
              maxAttempts: 1,
            ),
          );
          expect(cloudReport.receipts.single.status, TransferJobStatus.failed);
          expect(cloudReport.receipts.single.reason, contains('Kill switch'));
        } finally {
          await h.dispose();
        }
      },
    );

    test('офлайн-очередь в KV: redaction секретов, лимит записей, восстановление и повтор', () async {
      final h = await _RouterHarness.create();
      try {
        final a = await h.addPeer('A');
        final b = await h.addPeer('B');
        h.network = const TransferNetworkInfo(TransferNetworkType.offline);
        final result = await h.router.send(
          RoutedTransferRequest(
            id: 'offline-1',
            recipients: <String>[a.deviceId, b.deviceId],
            payload: const RoutedTransferPayload(
              type: TransferPayloadType.clipboard,
              data: <String, dynamic>{
                'path': '/docs/a.txt',
                'password': 'p@ss-secret',
                'token': 'tok-123-secret',
                'nested': <String, dynamic>{
                  'apiKey': 'api-secret-key',
                  'note': 'без секрета',
                },
              },
            ),
            maxAttempts: 1,
          ),
        );
        expect(result.receipts, hasLength(2));
        expect(
          result.receipts.every((r) => r.status == TransferJobStatus.queued),
          isTrue,
        );
        final raw = await h.db.getKv(KvKeys.transferRouterQueue);
        expect(raw, isNotNull);
        expect(raw, isNot(contains('p@ss-secret')));
        expect(raw, isNot(contains('tok-123-secret')));
        expect(raw, isNot(contains('api-secret-key')));
        expect(raw, contains('/docs/a.txt'));
        expect(raw, contains('[скрыто]'));
        final decoded = jsonDecode(raw!) as Map<String, dynamic>;
        expect((decoded['jobs'] as List).length, 2);

        // Новый экземпляр сервиса восстанавливает очередь из KV.
        final restoredRouter = h.createRouter();
        await restoredRouter.initialize();
        expect(restoredRouter.offlineQueueLength, 2);
        h.network = const TransferNetworkInfo(TransferNetworkType.wifi);
        h.cloudConnectible.addAll(<String>[a.deviceId, b.deviceId]);
        final retried = await restoredRouter.retryQueued();
        expect(retried.receipts, hasLength(2));
        expect(
          retried.receipts.every(
            (r) =>
                r.route == TransferRoute.cloud &&
                r.status == TransferJobStatus.completed,
          ),
          isTrue,
        );
        expect(restoredRouter.offlineQueueLength, 0);
        final after = jsonDecode(
          (await h.db.getKv(KvKeys.transferRouterQueue))!,
        ) as Map<String, dynamic>;
        expect(after['jobs'], isEmpty);
      } finally {
        await h.dispose();
      }
    });

    test('лимит записей офлайн-очереди вытесняет старые задания', () async {
      final h = await _RouterHarness.create(maxQueuedJobs: 2);
      try {
        final peers = <_Peer>[];
        for (final name in <String>['A', 'B', 'C']) {
          peers.add(await h.addPeer(name));
        }
        h.network = const TransferNetworkInfo(TransferNetworkType.offline);
        final report = await h.router.send(
          RoutedTransferRequest(
            recipients: peers.map((p) => p.deviceId).toList(),
            payload: const RoutedTransferPayload(
              type: TransferPayloadType.text,
              data: <String, dynamic>{'size': 1},
            ),
            maxAttempts: 1,
          ),
        );
        expect(report.queuedCount, 2);
        expect(report.failedCount, 1);
        expect(
          report.receipts.any((r) => (r.error ?? '').contains('переполнена')),
          isTrue,
        );
        expect(h.router.offlineQueueLength, 2);
        final raw = jsonDecode(
          (await h.db.getKv(KvKeys.transferRouterQueue))!,
        ) as Map<String, dynamic>;
        expect((raw['jobs'] as List), hasLength(2));
      } finally {
        await h.dispose();
      }
    });

    test('пауза, возобновление, отмена и повтор задания', () async {
      final h = await _RouterHarness.create();
      try {
        final peer = await h.addPeer('A');
        h.lanAvailable.add(peer.deviceId);
        final firstProgress = Completer<void>();
        final release = Completer<void>();
        h.lanHandlers[peer.deviceId] = (peerId, payload, onProgress) async {
          await onProgress(
            const TransferProgress(bytesSent: 10, totalBytes: 100),
          );
          if (!firstProgress.isCompleted) {
            firstProgress.complete();
          }
          await release.future;
          await onProgress(
            const TransferProgress(bytesSent: 100, totalBytes: 100),
          );
          return const TransferSendResult(bytesSent: 100, totalBytes: 100);
        };
        final sendFuture = h.router.send(
          RoutedTransferRequest(
            recipients: <String>[peer.deviceId],
            payload: const RoutedTransferPayload(
              type: TransferPayloadType.text,
              data: <String, dynamic>{'size': 100},
            ),
            maxAttempts: 1,
          ),
        );
        await firstProgress.future.timeout(const Duration(seconds: 3));
        final jobId = h.router.jobs.single.id;
        expect(h.router.jobById(jobId)!.status, TransferJobStatus.running);
        await h.router.pauseJob(jobId);
        expect(h.router.jobById(jobId)!.status, TransferJobStatus.paused);
        release.complete();
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(h.router.jobById(jobId)!.status, TransferJobStatus.paused);
        expect(h.router.jobById(jobId)!.bytesSent, 10);
        await h.router.resumeJob(jobId);
        final report = await sendFuture.timeout(const Duration(seconds: 3));
        expect(report.receipts.single.status, TransferJobStatus.completed);
        expect(report.receipts.single.bytesSent, 100);

        // Отмена во время отправки (прогресс-колбэк бросает отмену).
        final started = Completer<void>();
        h.lanHandlers[peer.deviceId] = (peerId, payload, onProgress) async {
          if (!started.isCompleted) {
            started.complete();
          }
          await Future<void>.delayed(const Duration(milliseconds: 30));
          await onProgress(
            const TransferProgress(bytesSent: 50, totalBytes: 100),
          );
          return const TransferSendResult(bytesSent: 100, totalBytes: 100);
        };
        final cancelFuture = h.router.send(
          RoutedTransferRequest(
            recipients: <String>[peer.deviceId],
            payload: const RoutedTransferPayload(
              type: TransferPayloadType.text,
              data: <String, dynamic>{'size': 100},
            ),
            maxAttempts: 1,
          ),
        );
        await started.future.timeout(const Duration(seconds: 3));
        await _waitFor(
          () => h.router.jobs.last.status == TransferJobStatus.running,
        );
        final cancelJobId = h.router.jobs.last.id;
        await h.router.cancelJob(cancelJobId);
        final cancelledReport = await cancelFuture.timeout(
          const Duration(seconds: 3),
        );
        final cancelledReceipt = cancelledReport.receipts.single;
        expect(cancelledReceipt.status, TransferJobStatus.cancelled);
        expect(cancelledReceipt.error, contains('Отменено'));

        // Повтор отменённого задания.
        h.lanHandlers.remove(peer.deviceId);
        final retried = await h.router.retryJob(cancelJobId);
        expect(retried!.status, TransferJobStatus.completed);
        expect(retried.route, TransferRoute.lan);

        // Сбой и повтор failed-задания.
        h.lanHandlers[peer.deviceId] = (_, _, _) async {
          throw StateError('сбой');
        };
        final failedReport = await h.router.send(
          RoutedTransferRequest(
            recipients: <String>[peer.deviceId],
            payload: const RoutedTransferPayload(
              type: TransferPayloadType.text,
              data: <String, dynamic>{'size': 1},
            ),
            maxAttempts: 1,
          ),
        );
        final failedId = failedReport.receipts.single.jobId;
        expect(failedReport.receipts.single.status, TransferJobStatus.failed);
        h.lanHandlers.remove(peer.deviceId);
        final repeated = await h.router.retryJob(failedId);
        expect(repeated!.status, TransferJobStatus.completed);
      } finally {
        await h.dispose();
      }
    });

    test('независимые лимиты скорости на получателя и очереди по peer', () async {
      final h = await _RouterHarness.create();
      try {
        final a = await h.addPeer('A');
        final b = await h.addPeer('B');
        h.lanAvailable.addAll(<String>[a.deviceId, b.deviceId]);
        final endTimes = <String, DateTime>{};
        Future<TransferSendResult> sendWithProgress(
          String peerId,
          RoutedTransferPayload payload,
          TransferProgressCallback onProgress,
        ) async {
          await onProgress(
            const TransferProgress(bytesSent: 6000, totalBytes: 6000),
          );
          endTimes[peerId] = h.clock.now;
          return const TransferSendResult(bytesSent: 6000, totalBytes: 6000);
        }

        h.lanHandlers[a.deviceId] = sendWithProgress;
        h.lanHandlers[b.deviceId] = sendWithProgress;
        final report = await h.router.send(
          RoutedTransferRequest(
            recipients: <String>[a.deviceId, b.deviceId],
            payload: const RoutedTransferPayload(
              type: TransferPayloadType.files,
              data: <String, dynamic>{'size': 6000},
            ),
            speedLimitByPeer: <String, int>{a.deviceId: 1000, b.deviceId: 4000},
            maxAttempts: 1,
          ),
        );
        expect(report.allCompleted, isTrue);
        expect(
          h.clock.sleeps.where((d) => d == const Duration(seconds: 1)).length,
          5,
        );
        expect(
          h.clock.sleeps
              .where((d) => d == const Duration(milliseconds: 500))
              .length,
          1,
        );
        expect(endTimes[b.deviceId]!.isBefore(endTimes[a.deviceId]!), isTrue);
        expect(
          report.receipts
              .firstWhere((r) => r.peerId == a.deviceId)
              .speedLimitBytesPerSecond,
          1000,
        );

        // Постоянный лимит через setPeerSpeedLimit.
        h.router.setPeerSpeedLimit(a.deviceId, 2000);
        expect(h.router.peerSpeedLimit(a.deviceId), 2000);

        // Очередь на одного получателя сериализована, а другой не блокируется.
        final gateA = Completer<void>();
        final startedA = Completer<void>();
        final startedB = Completer<void>();
        final order = <String>[];
        var aCalls = 0;
        h.lanHandlers[a.deviceId] = (peerId, payload, onProgress) async {
          aCalls++;
          order.add('a-$aCalls');
          if (aCalls == 1) {
            if (!startedA.isCompleted) {
              startedA.complete();
            }
            await gateA.future;
          }
          await onProgress(
            const TransferProgress(bytesSent: 10, totalBytes: 10),
          );
          return const TransferSendResult(bytesSent: 10, totalBytes: 10);
        };
        h.lanHandlers[b.deviceId] = (peerId, payload, onProgress) async {
          if (!startedB.isCompleted) {
            startedB.complete();
          }
          await onProgress(
            const TransferProgress(bytesSent: 10, totalBytes: 10),
          );
          return const TransferSendResult(bytesSent: 10, totalBytes: 10);
        };
        final requestA = RoutedTransferRequest(
          recipients: <String>[a.deviceId],
          payload: const RoutedTransferPayload(
            type: TransferPayloadType.text,
            data: <String, dynamic>{'size': 10},
          ),
          maxAttempts: 1,
        );
        final firstA = h.router.send(requestA);
        await startedA.future.timeout(const Duration(seconds: 3));
        final secondA = h.router.send(requestA);
        final sendB = h.router.send(
          RoutedTransferRequest(
            recipients: <String>[b.deviceId],
            payload: const RoutedTransferPayload(
              type: TransferPayloadType.text,
              data: <String, dynamic>{'size': 10},
            ),
            maxAttempts: 1,
          ),
        );
        await startedB.future.timeout(const Duration(seconds: 3));
        await sendB.timeout(const Duration(seconds: 3));
        expect(aCalls, 1);
        gateA.complete();
        await firstA.timeout(const Duration(seconds: 3));
        await secondA.timeout(const Duration(seconds: 3));
        expect(order, <String>['a-1', 'a-2']);
      } finally {
        await h.dispose();
      }
    });
  });

  group('Мультиустройство: реальный loopback 3 узла', () {
    test(
      'узел A отправляет текст узлам B и C через два SecureConnection',
      () async {
        final dbA = AppDatabase(NativeDatabase.memory());
        final dbB = AppDatabase(NativeDatabase.memory());
        final dbC = AppDatabase(NativeDatabase.memory());
        final cryptoA = CryptoService(secretStore: InMemorySecretStore());
        final cryptoB = CryptoService(secretStore: InMemorySecretStore());
        final cryptoC = CryptoService(secretStore: InMemorySecretStore());
        final idA = await cryptoA.loadOrCreateIdentity();
        final idB = await cryptoB.loadOrCreateIdentity();
        final idC = await cryptoC.loadOrCreateIdentity();
        final portB = await _freePort();
        final portC = await _freePort();
        final serverB = TransportServer(
          crypto: cryptoB,
          localName: 'B',
          localPlatform: 'android',
          lookupPairedPeer: (deviceId) => lookupPairedPeer(dbB, deviceId),
          onPairChannel: (_) async {},
          port: portB,
        );
        final serverC = TransportServer(
          crypto: cryptoC,
          localName: 'C',
          localPlatform: 'android',
          lookupPairedPeer: (deviceId) => lookupPairedPeer(dbC, deviceId),
          onPairChannel: (_) async {},
          port: portC,
        );
        try {
          await dbA.upsertPairedDevice(
            name: 'B',
            platform: 'android',
            publicKey: idB.ed25519PublicKeyBase64,
            lastIp: '127.0.0.1',
            port: portB,
          );
          await dbA.upsertPairedDevice(
            name: 'C',
            platform: 'android',
            publicKey: idC.ed25519PublicKeyBase64,
            lastIp: '127.0.0.1',
            port: portC,
          );
          await dbB.upsertPairedDevice(
            name: 'A',
            platform: 'windows',
            publicKey: idA.ed25519PublicKeyBase64,
            lastIp: '127.0.0.1',
          );
          await dbC.upsertPairedDevice(
            name: 'A',
            platform: 'windows',
            publicKey: idA.ed25519PublicKeyBase64,
            lastIp: '127.0.0.1',
          );
          await serverB.start();
          await serverC.start();
          final serverConnBFuture = serverB.connections.first;
          final serverConnCFuture = serverC.connections.first;
          final clientB = TransportClient(
            crypto: cryptoA,
            localName: 'A',
            localPlatform: 'windows',
            lookupPairedPeer: (deviceId) => lookupPairedPeer(dbA, deviceId),
          );
          final clientC = TransportClient(
            crypto: cryptoA,
            localName: 'A',
            localPlatform: 'windows',
            lookupPairedPeer: (deviceId) => lookupPairedPeer(dbA, deviceId),
          );
          final connAB = await clientB.connect(
            host: '127.0.0.1',
            port: portB,
            expectedDeviceId: idB.deviceId,
          );
          final connAC = await clientC.connect(
            host: '127.0.0.1',
            port: portC,
            expectedDeviceId: idC.deviceId,
          );
          final serverConnB = await serverConnBFuture.timeout(
            const Duration(seconds: 5),
          );
          final serverConnC = await serverConnCFuture.timeout(
            const Duration(seconds: 5),
          );
          final receivedB = <String>[];
          final receivedC = <String>[];
          serverConnB.registerMethodHandler('echo', (params) async {
            final text = '${params['text'] ?? ''}';
            receivedB.add(text);
            return <String, dynamic>{'echo': text};
          });
          serverConnC.registerMethodHandler('echo', (params) async {
            final text = '${params['text'] ?? ''}';
            receivedC.add(text);
            return <String, dynamic>{'echo': text};
          });
          final registry = DeviceRegistryService(db: dbA);
          final router = TransferRouterService(
            db: dbA,
            registry: registry,
            sendViaLan: (peerId, payload, onProgress) async {
              final text = '${payload.data['text'] ?? ''}';
              final connection = peerId == idB.deviceId
                  ? connAB
                  : peerId == idC.deviceId
                  ? connAC
                  : null;
              if (connection == null) {
                throw StateError('Нет соединения с $peerId');
              }
              final total = utf8.encode(text).length;
              final response = await connection.request(
                'echo',
                params: <String, dynamic>{'text': text},
              );
              await onProgress(
                TransferProgress(bytesSent: total, totalBytes: total),
              );
              return TransferSendResult(
                bytesSent: total,
                totalBytes: total,
                messageId: '${response['echo']}',
              );
            },
            sendViaCloud: (_, _, _) async =>
                throw StateError('Облако не должно использоваться'),
            isLanAvailable: (_) async => true,
            isCloudConnected: (_) async => false,
            ensureCloudConnection: (_) async => false,
            currentNetworkInfo: () async =>
                const TransferNetworkInfo(TransferNetworkType.wifi),
            defaultMaxAttempts: 1,
          );
          try {
            final report = await router.send(
              RoutedTransferRequest(
                recipients: <String>[idB.deviceId, idC.deviceId],
                payload: const RoutedTransferPayload(
                  type: TransferPayloadType.text,
                  data: <String, dynamic>{'text': 'мультиустройство 3+'},
                ),
                maxAttempts: 1,
              ),
            );
            expect(report.allCompleted, isTrue);
            expect(report.receipts, hasLength(2));
            expect(
              report.receipts.every((r) => r.route == TransferRoute.lan),
              isTrue,
            );
            expect(receivedB, <String>['мультиустройство 3+']);
            expect(receivedC, <String>['мультиустройство 3+']);
          } finally {
            await router.dispose();
            await registry.dispose();
            for (final connection in <dynamic>[
              connAB,
              connAC,
              serverConnB,
              serverConnC,
            ]) {
              try {
                await connection.close();
              } catch (_) {}
            }
          }
        } finally {
          await serverB.dispose();
          await serverC.dispose();
          await dbA.close();
          await dbB.close();
          await dbC.close();
        }
      },
    );
  });
}
