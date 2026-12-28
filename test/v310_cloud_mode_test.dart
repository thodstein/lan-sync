import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/network/relay/cloud_access_token.dart';
import 'package:lan_sync/network/relay/cloud_mode_service.dart';
import 'package:lan_sync/network/relay/relay_tunnel_service.dart';
import 'package:lan_sync/network/transport/peer_lookup.dart';
import 'package:lan_sync/network/transport/secure_connection.dart';
import 'package:lan_sync/sync/device/device_registry_service.dart';
import 'package:web_socket_channel/io.dart';

import '../tool/relay_server.dart';

class _ClockRef {
  DateTime now = DateTime.utc(2026, 12, 29, 10);
}

class _Env {
  final _ClockRef clock = _ClockRef();
  CloudNetworkType network = CloudNetworkType.wifi;
  CloudPowerInfo power = const CloudPowerInfo(
    isCharging: true,
    batteryLevel: 100,
  );
  bool lanAvailable = false;
  int killSwitchCalls = 0;
}

class _FakeCloudTunnel implements CloudTunnel {
  bool running = false;
  String url = '';
  bool failStart = false;
  int startCalls = 0;
  int stopCalls = 0;
  int keepAliveCalls = 0;
  int refreshCalls = 0;
  final List<String> disconnectedPeers = <String>[];
  final List<String> connectedPeerIds = <String>[];
  final List<RelayTunnelStatus> emitted = <RelayTunnelStatus>[];
  final StreamController<RelayTunnelStatus> _controller =
      StreamController<RelayTunnelStatus>.broadcast();

  @override
  RelayTokenProvider? tokenProvider;

  @override
  RelayPeerFilter? allowedPeerFilter;

  @override
  RelayTrafficCallback? onTraffic;

  @override
  bool get isRunning => running;

  @override
  RelayTunnelStatus get status => RelayTunnelStatus(
    running: running,
    url: url,
    activePeers: connectedPeerIds.length,
    connectedPeerIds: List<String>.unmodifiable(connectedPeerIds),
  );

  @override
  Stream<RelayTunnelStatus> get statusStream => _controller.stream;

  void _emit() {
    final snapshot = status;
    emitted.add(snapshot);
    if (!_controller.isClosed) {
      _controller.add(snapshot);
    }
  }

  @override
  Future<void> start(String value) async {
    startCalls++;
    if (failStart) {
      throw StateError('relay недоступен');
    }
    url = value;
    running = true;
    _emit();
  }

  @override
  Future<void> stop() async {
    stopCalls++;
    running = false;
    connectedPeerIds.clear();
    _emit();
  }

  @override
  Future<void> keepAlive() async {
    keepAliveCalls++;
    _emit();
  }

  @override
  Future<void> refreshNow() async {
    refreshCalls++;
  }

  @override
  Future<void> disconnectPeer(String peerId) async {
    disconnectedPeers.add(peerId);
    connectedPeerIds.remove(peerId);
    _emit();
  }

  Future<void> setConnected(List<String> peers) async {
    connectedPeerIds
      ..clear()
      ..addAll(peers);
    _emit();
  }

  Future<void> dispose() async {
    await _controller.close();
  }
}

class _Peer {
  const _Peer(this.deviceId, this.identity);

  final String deviceId;
  final DeviceIdentity identity;
}

class _CloudHarness {
  _CloudHarness._(
    this.db,
    this.crypto,
    this.identity,
    this.registry,
    this.tunnel,
    this.service,
    this.env,
  );

  final AppDatabase db;
  final CryptoService crypto;
  final DeviceIdentity identity;
  final DeviceRegistryService registry;
  final _FakeCloudTunnel tunnel;
  final CloudModeService service;
  final _Env env;

  static Future<_CloudHarness> create() async {
    final env = _Env();
    final db = AppDatabase(NativeDatabase.memory());
    final crypto = CryptoService(secretStore: InMemorySecretStore());
    final identity = await crypto.loadOrCreateIdentity();
    final registry = DeviceRegistryService(db: db, clock: () => env.clock.now);
    final tunnel = _FakeCloudTunnel();
    final service = CloudModeService(
      db: db,
      crypto: crypto,
      tunnel: tunnel,
      registry: registry,
      localDeviceId: identity.deviceId,
      relayUrlOverride: 'wss://relay.example.com/ws',
      networkInfoProvider: () async => CloudNetworkInfo(env.network),
      powerInfoProvider: () async => env.power,
      lanAvailableProvider: () async => env.lanAvailable,
      onKillSwitch: () async {
        env.killSwitchCalls++;
      },
      monitorInterval: Duration.zero,
      clock: () => env.clock.now,
    );
    return _CloudHarness._(
      db,
      crypto,
      identity,
      registry,
      tunnel,
      service,
      env,
    );
  }

  Future<_Peer> addPeer(String name) async {
    final peerCrypto = CryptoService(secretStore: InMemorySecretStore());
    final peerId = await peerCrypto.loadOrCreateIdentity();
    final entry = await registry.upsertDevice(
      name: name,
      platform: 'android',
      publicKey: peerId.ed25519PublicKeyBase64,
      x25519PublicKey: peerId.x25519PublicKeyBase64,
    );
    return _Peer(entry!.deviceId, peerId);
  }

  Future<void> dispose() async {
    await service.dispose();
    await tunnel.dispose();
    await registry.dispose();
    await db.close();
  }
}

class _CapturingRelay {
  _CapturingRelay();

  HttpServer? _server;
  final List<Uint8List> frames = <Uint8List>[];
  final Map<String, List<WebSocket>> _rooms = <String, List<WebSocket>>{};
  final Map<WebSocket, WebSocket> _partners = <WebSocket, WebSocket>{};
  final List<StreamSubscription<dynamic>> _subscriptions =
      <StreamSubscription<dynamic>>[];

  Future<int> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server = server;
    server.listen((request) async {
      if (request.uri.path != '/ws') {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
        return;
      }
      final ws = await WebSocketTransformer.upgrade(request);
      final query = request.uri.queryParameters;
      final self = query['self'] ?? '';
      final peer = query['peer'] ?? '';
      final room = (<String>[self, peer]..sort()).join('|');
      final members = _rooms.putIfAbsent(room, () => <WebSocket>[]);
      if (members.length >= 2) {
        await ws.close(1008, 'room full');
        return;
      }
      members.add(ws);
      if (members.length == 2) {
        _partners[members[0]] = members[1];
        _partners[members[1]] = members[0];
      }
      final sub = ws.listen(
        (data) {
          if (data is String) {
            frames.add(Uint8List.fromList(utf8.encode(data)));
          } else if (data is List<int>) {
            frames.add(Uint8List.fromList(data));
          }
          final partner = _partners[ws];
          if (partner != null && partner.readyState == WebSocket.open) {
            partner.add(data);
          }
        },
        onDone: () {
          _partners.remove(ws);
          members.remove(ws);
        },
      );
      _subscriptions.add(sub);
    });
    return server.port;
  }

  Future<void> stop() async {
    for (final sub in _subscriptions) {
      await sub.cancel();
    }
    _subscriptions.clear();
    _partners.clear();
    _rooms.clear();
    await _server?.close(force: true);
    _server = null;
  }
}

Future<void> _waitUntil(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 10),
  String? reason,
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition() && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
  expect(condition(), isTrue, reason: reason ?? 'условие не выполнено');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('CloudModeService: одно нажатие, согласие и kill switch', () {
    test('без согласия enable -> needsConsent и туннель не стартует', () async {
      final h = await _CloudHarness.create();
      try {
        final status = await h.service.enable();
        expect(status.state, CloudModeState.needsConsent);
        expect(status.enabled, isFalse);
        expect(status.needsConsent, isTrue);
        expect(h.tunnel.startCalls, 0);
        expect(h.tunnel.isRunning, isFalse);
        expect(await h.db.getKv(KvKeys.cloudEnabled), 'false');
        expect(await h.db.getKv(KvKeys.cloudConsentAccepted), isNot('true'));

        // Согласие без enable не запускает трафик.
        final consented = await h.service.acceptConsent();
        expect(consented.settings.consentAccepted, isTrue);
        expect(consented.state, CloudModeState.disabled);
        expect(h.tunnel.startCalls, 0);

        // Теперь одно нажатие включает облако.
        final enabled = await h.service.enable();
        expect(enabled.state, CloudModeState.active);
        expect(enabled.enabled, isTrue);
        expect(enabled.activeRoute, CloudRoute.cloud);
        expect(enabled.tunnelRunning, isTrue);
        expect(enabled.lastConnectedAt, isNotNull);
        expect(h.tunnel.startCalls, 1);
        expect(h.tunnel.url, 'wss://relay.example.com/ws');
        expect(await h.db.getKv(KvKeys.cloudEnabled), 'true');
        expect(h.service.connectionLog.join('\n'), isNot(contains('token')));
      } finally {
        await h.dispose();
      }
    });

    test('kill switch мгновенно останавливает туннель и запрещает enable до сброса', () async {
      final h = await _CloudHarness.create();
      try {
        await h.service.acceptConsent();
        await h.service.enable();
        expect(h.tunnel.isRunning, isTrue);
        final stopBefore = h.tunnel.stopCalls;
        final killed = await h.service.activateKillSwitch();
        expect(killed.state, CloudModeState.killSwitch);
        expect(killed.enabled, isFalse);
        expect(h.tunnel.isRunning, isFalse);
        expect(h.tunnel.stopCalls, stopBefore + 1);
        expect(h.env.killSwitchCalls, 1);
        expect(await h.db.getKv(KvKeys.cloudKillSwitch), 'true');
        expect(killed.reason, contains('Kill switch'));

        final attempted = await h.service.enable();
        expect(attempted.state, CloudModeState.killSwitch);
        expect(h.tunnel.startCalls, 1);

        // Трафик при kill switch не учитывается.
        final traffic = await h.service.recordTraffic(
          peerId: 'peer-1',
          bytes: 1024,
        );
        expect(traffic.usageBytes, 0);

        final reset = await h.service.resetKillSwitch();
        expect(reset.state, CloudModeState.disabled);
        expect(reset.settings.killSwitch, isFalse);
        expect(await h.db.getKv(KvKeys.cloudKillSwitch), 'false');
        final reenabled = await h.service.enable();
        expect(reenabled.state, CloudModeState.active);
        expect(h.tunnel.startCalls, 2);
      } finally {
        await h.dispose();
      }
    });

    test(
      'токен-провайдер подписывает комнату, а фильтр исключает отозванных',
      () async {
        final h = await _CloudHarness.create();
        try {
          final peerA = await h.addPeer('A');
          final peerB = await h.addPeer('B');
          await h.service.acceptConsent();
          await h.service.enable();
          final token = await h.tunnel.tokenProvider!.call(peerA.deviceId);
          expect(token, isNotNull);
          final verified = await CloudAccessToken.verify(
            token: token!,
            crypto: h.crypto,
            publicKey: h.identity.ed25519PublicKey,
            expectedSelf: h.identity.deviceId,
            expectedPeer: peerA.deviceId,
            clock: () => h.env.clock.now,
          );
          expect(
            verified.claims.room,
            CloudAccessToken.roomKeyFor(h.identity.deviceId, peerA.deviceId),
          );
          expect(h.tunnel.allowedPeerFilter!(peerA.deviceId), isTrue);
          expect(h.tunnel.allowedPeerFilter!(peerB.deviceId), isTrue);

          await h.registry.revokeDevice(peerA.deviceId);
          expect(h.tunnel.allowedPeerFilter!(peerA.deviceId), isFalse);
          expect(h.tunnel.allowedPeerFilter!(peerB.deviceId), isTrue);
          expect(h.tunnel.disconnectedPeers, contains(peerA.deviceId));
          // Отзыв не затронул второго пира.
          final devices = await h.registry.listDevices(includeRevoked: false);
          expect(devices.map((d) => d.deviceId), contains(peerB.deviceId));
          expect(
            devices.map((d) => d.deviceId),
            isNot(contains(peerA.deviceId)),
          );

          await h.registry.restoreDevice(peerA.deviceId);
          expect(h.tunnel.allowedPeerFilter!(peerA.deviceId), isTrue);

          // Трафик туннеля попадает в учёт после flushTraffic.
          h.tunnel.onTraffic?.call(peerB.deviceId, 512);
          await h.service.flushTraffic();
          expect(h.service.cachedUsage.bytes, 512);
          final receipts = await h.service.loadReceipts();
          expect(receipts, hasLength(1));
          expect(receipts.first.peerId, peerB.deviceId);
          expect(receipts.first.bytes, 512);
          expect(receipts.first.route, 'cloud');
          expect(receipts.first.period, '2026-12');
          for (final line in h.service.connectionLog) {
            expect(line, isNot(contains(token)));
          }
        } finally {
          await h.dispose();
        }
      },
    );
  });

  group('CloudModeService: сети, лимиты, LAN↔cloud', () {
    test('wifiOnly, роуминг, мобильные данные и сеть offline', () async {
      final h = await _CloudHarness.create();
      try {
        h.env.network = CloudNetworkType.mobile;
        await h.service.acceptConsent(allowMobileData: false);
        final blockedMobile = await h.service.enable();
        expect(blockedMobile.state, CloudModeState.blocked);
        expect(blockedMobile.reason, contains('Мобильные данные'));
        expect(h.tunnel.startCalls, 0);

        final allowedMobile = await h.service.setMobileDataAllowed(true);
        expect(allowedMobile.state, CloudModeState.active);
        expect(allowedMobile.activeRoute, CloudRoute.cloud);
        expect(h.tunnel.startCalls, 1);

        final wifiOnly = await h.service.setWifiOnly(true);
        expect(wifiOnly.state, CloudModeState.blocked);
        expect(wifiOnly.reason, contains('wifiOnly'));
        expect(h.tunnel.isRunning, isFalse);

        h.env.network = CloudNetworkType.wifi;
        final onWifi = await h.service.refreshNow();
        expect(onWifi.state, CloudModeState.active);
        expect(h.tunnel.isRunning, isTrue);

        await h.service.setWifiOnly(false);
        h.env.network = CloudNetworkType.roaming;
        final roamingBlocked = await h.service.refreshNow();
        expect(roamingBlocked.state, CloudModeState.blocked);
        expect(roamingBlocked.reason, contains('Роуминг'));

        final roamingAllowed = await h.service.setRoamingAllowed(true);
        expect(roamingAllowed.state, CloudModeState.active);

        h.env.network = CloudNetworkType.offline;
        final offline = await h.service.refreshNow();
        expect(offline.state, CloudModeState.blocked);
        expect(offline.reason, contains('Нет сети'));
        expect(h.tunnel.isRunning, isFalse);

        h.env.network = CloudNetworkType.mobile;
        final backOnline = await h.service.refreshNow();
        expect(backOnline.state, CloudModeState.active);
      } finally {
        await h.dispose();
      }
    });

    test('экономия заряда приостанавливает фоновые передачи', () async {
      final h = await _CloudHarness.create();
      try {
        await h.service.acceptConsent();
        await h.service.enable();
        expect(h.tunnel.isRunning, isTrue);
        final stopsBefore = h.tunnel.stopCalls;

        h.env.power = const CloudPowerInfo(isCharging: false, batteryLevel: 15);
        final paused = await h.service.refreshNow();
        expect(paused.state, CloudModeState.paused);
        expect(paused.pausedForPowerSave, isTrue);
        expect(h.tunnel.isRunning, isFalse);
        expect(h.tunnel.stopCalls, stopsBefore + 1);

        h.env.power = const CloudPowerInfo(isCharging: true, batteryLevel: 80);
        final resumed = await h.service.refreshNow();
        expect(resumed.state, CloudModeState.active);
        expect(resumed.pausedForPowerSave, isFalse);
        expect(h.tunnel.isRunning, isTrue);
      } finally {
        await h.dispose();
      }
    });

    test('лимит трафика, квитанции и сброс по месяцу', () async {
      final h = await _CloudHarness.create();
      try {
        await h.service.acceptConsent();
        await h.service.setMonthlyLimitMb(1);
        final active = await h.service.enable();
        expect(active.state, CloudModeState.active);

        final first = await h.service.recordTraffic(
          peerId: 'peer-a',
          bytes: 600 * 1024,
        );
        expect(first.state, CloudModeState.active);
        expect(first.usageBytes, 600 * 1024);
        expect(first.remainingBytes, 1024 * 1024 - 600 * 1024);

        final second = await h.service.recordTraffic(
          peerId: 'peer-b',
          bytes: 600 * 1024,
        );
        expect(second.state, CloudModeState.limitReached);
        expect(second.reason, contains('лимит'));
        expect(second.lastError, contains('лимит'));
        expect(h.tunnel.isRunning, isFalse);
        expect(second.usageBytes, 1200 * 1024);
        expect(second.usagePeriod, '2026-12');

        final receipts = await h.service.loadReceipts();
        expect(receipts, hasLength(2));
        expect(
          receipts.map((r) => r.peerId),
          containsAll(<String>['peer-a', 'peer-b']),
        );
        expect(receipts.every((r) => r.route == 'cloud'), isTrue);
        expect(receipts.every((r) => r.period == '2026-12'), isTrue);
        expect(receipts.first.at, isNotNull);

        // LAN-трафик не расходует облачный лимит.
        final lan = await h.service.recordTraffic(
          peerId: 'peer-a',
          bytes: 5000,
          route: 'lan',
        );
        expect(lan.usageBytes, 1200 * 1024);
        expect(await h.service.loadReceipts(), hasLength(3));

        // Новый месяц сбрасывает usage, но сохраняет старые квитанции.
        h.env.clock.now = DateTime.utc(2027, 1, 2, 9);
        final nextMonth = await h.service.refreshNow();
        expect(nextMonth.usagePeriod, '2027-01');
        expect(nextMonth.usageBytes, 0);
        expect(nextMonth.state, CloudModeState.active);
        expect(h.tunnel.isRunning, isTrue);
        final receiptsAfter = await h.service.loadReceipts();
        expect(receiptsAfter, hasLength(3));
        expect(receiptsAfter.any((r) => r.period == '2026-12'), isTrue);

        // Настройка лимита 0 = без лимита.
        final unlimited = await h.service.setMonthlyLimitMb(0);
        expect(unlimited.monthlyLimitMb, 0);
        expect(unlimited.remainingBytes, isNull);
      } finally {
        await h.dispose();
      }
    });

    test(
      'LAN↔облако: LAN предпочтителен, при потере поднимается облако',
      () async {
        final h = await _CloudHarness.create();
        try {
          await h.service.acceptConsent();
          h.env.lanAvailable = false;
          final cloud = await h.service.enable();
          expect(cloud.activeRoute, CloudRoute.cloud);
          expect(h.tunnel.isRunning, isTrue);
          expect(h.tunnel.startCalls, 1);

          h.env.lanAvailable = true;
          final lan = await h.service.refreshNow();
          expect(lan.state, CloudModeState.active);
          expect(lan.activeRoute, CloudRoute.lan);
          expect(lan.reason, contains('LAN'));
          expect(h.tunnel.isRunning, isFalse);
          expect(h.tunnel.stopCalls, 1);

          h.env.lanAvailable = false;
          final backToCloud = await h.service.refreshNow();
          expect(backToCloud.activeRoute, CloudRoute.cloud);
          expect(h.tunnel.isRunning, isTrue);
          expect(h.tunnel.startCalls, 2);
        } finally {
          await h.dispose();
        }
      },
    );

    test(
      'keepCloudWhenLanAvailable оставляет облачный туннель при LAN',
      () async {
        final env = _Env();
        final db = AppDatabase(NativeDatabase.memory());
        final crypto = CryptoService(secretStore: InMemorySecretStore());
        final identity = await crypto.loadOrCreateIdentity();
        final registry = DeviceRegistryService(
          db: db,
          clock: () => env.clock.now,
        );
        final tunnel = _FakeCloudTunnel();
        final service = CloudModeService(
          db: db,
          crypto: crypto,
          tunnel: tunnel,
          registry: registry,
          localDeviceId: identity.deviceId,
          relayUrlOverride: 'wss://relay.example.com/ws',
          networkInfoProvider: () async => CloudNetworkInfo(env.network),
          powerInfoProvider: () async => env.power,
          lanAvailableProvider: () async => env.lanAvailable,
          monitorInterval: Duration.zero,
          keepCloudWhenLanAvailable: true,
          clock: () => env.clock.now,
        );
        try {
          await service.acceptConsent();
          await service.enable();
          expect(tunnel.isRunning, isTrue);
          env.lanAvailable = true;
          final status = await service.refreshNow();
          expect(status.activeRoute, CloudRoute.lan);
          expect(tunnel.isRunning, isTrue);
          expect(tunnel.stopCalls, 0);
        } finally {
          await service.dispose();
          await tunnel.dispose();
          await registry.dispose();
          await db.close();
        }
      },
    );

    test(
      'переподключение, keepalive, ошибка запуска и повторная инициализация',
      () async {
        final h = await _CloudHarness.create();
        try {
          await h.service.acceptConsent();
          await h.service.enable();
          expect(h.tunnel.startCalls, 1);

          // Обрыв туннеля: keepAlive/refresh поднимает его заново.
          h.tunnel.running = false;
          final keepAlive = await h.service.keepAlive();
          expect(h.tunnel.keepAliveCalls, 1);
          expect(keepAlive.state, CloudModeState.active);
          expect(h.tunnel.startCalls, 2);

          // Ошибка запуска -> состояние error и понятная причина.
          await h.service.disable();
          h.tunnel.failStart = true;
          final error = await h.service.enable();
          expect(error.state, CloudModeState.error);
          expect(error.lastError, isNotNull);
          expect(error.reason, isNotNull);
          h.tunnel.failStart = false;
          final recovered = await h.service.keepAlive();
          expect(recovered.state, CloudModeState.active);
          expect(h.tunnel.isRunning, isTrue);
        } finally {
          await h.dispose();
        }
      },
    );

    test('initialize восстанавливает сохранённый включённый режим', () async {
      final h = await _CloudHarness.create();
      final tunnel = _FakeCloudTunnel();
      try {
        await h.service.acceptConsent();
        await h.service.enable();
        final status = await h.service.disable();
        expect(status.state, CloudModeState.disabled);
        expect(await h.db.getKv(KvKeys.cloudEnabled), 'false');
        await h.db.setKv(KvKeys.cloudEnabled, 'true');
        // Второй экземпляр сервиса на том же БД/туннеле восстанавливает режим.
        final restored = CloudModeService(
          db: h.db,
          crypto: h.crypto,
          tunnel: tunnel,
          localDeviceId: h.identity.deviceId,
          relayUrlOverride: 'wss://relay.example.com/ws',
          networkInfoProvider: () async => const CloudNetworkInfo.wifi(),
          powerInfoProvider: () async => const CloudPowerInfo(isCharging: true),
          monitorInterval: Duration.zero,
          clock: () => h.env.clock.now,
        );
        try {
          final initialized = await restored.initialize();
          expect(initialized.state, CloudModeState.active);
          expect(tunnel.isRunning, isTrue);
          expect(tunnel.startCalls, 1);
        } finally {
          await restored.dispose();
        }
      } finally {
        await tunnel.dispose();
        await h.dispose();
      }
    });
  });

  group('Облако: relay не видит открытый текст и реальный relay с токенами', () {
    test('фейковый relay видит только шифрованные WebSocket-кадры', () async {
      final dbA = AppDatabase(NativeDatabase.memory());
      final dbB = AppDatabase(NativeDatabase.memory());
      final cryptoA = CryptoService(secretStore: InMemorySecretStore());
      final cryptoB = CryptoService(secretStore: InMemorySecretStore());
      final idA = await cryptoA.loadOrCreateIdentity();
      final idB = await cryptoB.loadOrCreateIdentity();
      final relay = _CapturingRelay();
      IOWebSocketChannel? wsA;
      IOWebSocketChannel? wsB;
      SecureConnection? connA;
      SecureConnection? connB;
      try {
        await dbA.upsertPairedDevice(
          name: 'Phone',
          platform: 'android',
          publicKey: idB.ed25519PublicKeyBase64,
          x25519PublicKey: idB.x25519PublicKeyBase64,
        );
        await dbB.upsertPairedDevice(
          name: 'PC',
          platform: 'windows',
          publicKey: idA.ed25519PublicKeyBase64,
          x25519PublicKey: idA.x25519PublicKeyBase64,
        );
        final port = await relay.start();
        final base = 'ws://127.0.0.1:$port/ws';
        wsA = IOWebSocketChannel.connect(
          Uri.parse('$base?self=${idA.deviceId}&peer=${idB.deviceId}'),
        );
        wsB = IOWebSocketChannel.connect(
          Uri.parse('$base?self=${idB.deviceId}&peer=${idA.deviceId}'),
        );
        await Future.wait<dynamic>(<Future<dynamic>>[wsA.ready, wsB.ready]);
        connA = SecureConnection(
          channel: wsA,
          crypto: cryptoA,
          localName: 'PC',
          localPlatform: 'windows',
          lookupPairedPeer: (deviceId) => lookupPairedPeer(dbA, deviceId),
          isServer: false,
          expectedDeviceId: idB.deviceId,
        );
        connB = SecureConnection(
          channel: wsB,
          crypto: cryptoB,
          localName: 'Phone',
          localPlatform: 'android',
          lookupPairedPeer: (deviceId) => lookupPairedPeer(dbB, deviceId),
          isServer: true,
        );
        await Future.wait<SecurePeerInfo>(<Future<SecurePeerInfo>>[
          connA.handshakeFuture,
          connB.handshakeFuture,
        ]).timeout(const Duration(seconds: 10));
        const secret = 'совершенно-секретный-текст-42';
        connB.registerMethodHandler('echo', (params) async {
          return <String, dynamic>{'echo': params['value']};
        });
        final response = await connA.request(
          'echo',
          params: <String, dynamic>{'value': secret},
        );
        expect(response['echo'], secret);
        expect(connA.isHandshakeComplete, isTrue);
        expect(connB.isHandshakeComplete, isTrue);
        expect(relay.frames, isNotEmpty);

        final secretBytes = utf8.encode(secret);
        bool containsSecret(Uint8List frame) {
          if (frame.length < secretBytes.length) {
            return false;
          }
          for (var i = 0; i <= frame.length - secretBytes.length; i++) {
            var ok = true;
            for (var j = 0; j < secretBytes.length; j++) {
              if (frame[i + j] != secretBytes[j]) {
                ok = false;
                break;
              }
            }
            if (ok) {
              return true;
            }
          }
          return false;
        }

        expect(relay.frames.any(containsSecret), isFalse);
        // После рукопожатия есть бинарные (зашифрованные) кадры.
        bool isBinaryEncrypted(Uint8List frame) {
          try {
            utf8.decode(frame);
            return false;
          } catch (_) {
            return true;
          }
        }

        expect(relay.frames.any(isBinaryEncrypted), isTrue);
        expect(relay.frames.length, greaterThan(2));
      } finally {
        try {
          await connA?.close();
        } catch (_) {}
        try {
          await connB?.close();
        } catch (_) {}
        try {
          await wsA?.sink.close();
        } catch (_) {}
        try {
          await wsB?.sink.close();
        } catch (_) {}
        await relay.stop();
        await dbA.close();
        await dbB.close();
      }
    });

    test(
      'CloudModeService + RelayTunnelService + RelayServer с Ed25519-токенами',
      () async {
        final envA = _Env();
        final envB = _Env();
        final dbA = AppDatabase(NativeDatabase.memory());
        final dbB = AppDatabase(NativeDatabase.memory());
        final cryptoA = CryptoService(secretStore: InMemorySecretStore());
        final cryptoB = CryptoService(secretStore: InMemorySecretStore());
        final idA = await cryptoA.loadOrCreateIdentity();
        final idB = await cryptoB.loadOrCreateIdentity();
        final registryA = DeviceRegistryService(
          db: dbA,
          clock: () => envA.clock.now,
        );
        await dbA.upsertPairedDevice(
          name: 'Phone',
          platform: 'android',
          publicKey: idB.ed25519PublicKeyBase64,
          x25519PublicKey: idB.x25519PublicKeyBase64,
        );
        await dbB.upsertPairedDevice(
          name: 'PC',
          platform: 'windows',
          publicKey: idA.ed25519PublicKeyBase64,
          x25519PublicKey: idA.x25519PublicKeyBase64,
        );
        final relay = RelayServer(
          host: '127.0.0.1',
          port: 0,
          authPublicKey:
              '${idA.ed25519PublicKeyBase64},${idB.ed25519PublicKeyBase64}',
          pingInterval: Duration.zero,
          clock: () => envA.clock.now,
        );
        await relay.start();
        final url = 'ws://127.0.0.1:${relay.boundPort}/ws';
        final connectionA = Completer<SecureConnection>();
        final connectionB = Completer<SecureConnection>();
        void attachHandlers(SecureConnection conn) {
          conn.registerMethodHandler('echo', (params) async {
            return <String, dynamic>{'echo': params['value']};
          });
        }

        final tunnelA = RelayTunnelService(
          db: dbA,
          crypto: cryptoA,
          lookupPairedPeer: (deviceId) => lookupPairedPeer(dbA, deviceId),
          localName: 'PC',
          localPlatform: 'windows',
          localDeviceId: idA.deviceId,
          onConnection: (conn) {
            attachHandlers(conn);
            if (!connectionA.isCompleted) {
              connectionA.complete(conn);
            }
          },
          minBackoff: const Duration(milliseconds: 100),
          maxBackoff: const Duration(milliseconds: 300),
          refreshInterval: const Duration(seconds: 1),
          pingInterval: Duration.zero,
        );
        final tunnelB = RelayTunnelService(
          db: dbB,
          crypto: cryptoB,
          lookupPairedPeer: (deviceId) => lookupPairedPeer(dbB, deviceId),
          localName: 'Phone',
          localPlatform: 'android',
          localDeviceId: idB.deviceId,
          onConnection: (conn) {
            attachHandlers(conn);
            if (!connectionB.isCompleted) {
              connectionB.complete(conn);
            }
          },
          minBackoff: const Duration(milliseconds: 100),
          maxBackoff: const Duration(milliseconds: 300),
          refreshInterval: const Duration(seconds: 1),
          pingInterval: Duration.zero,
        );
        final serviceA = CloudModeService(
          db: dbA,
          crypto: cryptoA,
          tunnel: tunnelA,
          registry: registryA,
          localDeviceId: idA.deviceId,
          relayUrlOverride: url,
          networkInfoProvider: () async => CloudNetworkInfo(envA.network),
          powerInfoProvider: () async => envA.power,
          lanAvailableProvider: () async => envA.lanAvailable,
          monitorInterval: Duration.zero,
          clock: () => envA.clock.now,
        );
        final serviceB = CloudModeService(
          db: dbB,
          crypto: cryptoB,
          tunnel: tunnelB,
          localDeviceId: idB.deviceId,
          relayUrlOverride: url,
          networkInfoProvider: () async => CloudNetworkInfo(envB.network),
          powerInfoProvider: () async => envB.power,
          lanAvailableProvider: () async => envB.lanAvailable,
          monitorInterval: Duration.zero,
          clock: () => envB.clock.now,
        );
        try {
          await serviceA.acceptConsent();
          await serviceB.acceptConsent();
          final statusA = await serviceA.enable();
          final statusB = await serviceB.enable();
          expect(statusA.state, CloudModeState.active);
          expect(statusB.state, CloudModeState.active);
          final connA = await connectionA.future.timeout(
            const Duration(seconds: 12),
          );
          final connB = await connectionB.future.timeout(
            const Duration(seconds: 12),
          );
          expect(connA.isHandshakeComplete, isTrue);
          expect(connB.isHandshakeComplete, isTrue);
          await _waitUntil(
            () =>
                tunnelA.isPeerConnected(idB.deviceId) &&
                tunnelB.isPeerConnected(idA.deviceId),
            reason: 'туннели должны установиться через relay с токенами',
          );
          final response = await connA.request(
            'echo',
            params: <String, dynamic>{'value': 'привет через облако'},
          );
          expect(response['echo'], 'привет через облако');
          expect(relay.framesForwarded, greaterThan(0));
          expect(serviceA.status.connectedPeerIds, contains(idB.deviceId));
          await serviceA.flushTraffic();
          await serviceB.flushTraffic();
          final health = relay.healthSnapshot;
          expect(health['authRequired'], isTrue);
          expect(health['authFailuresTotal'], 0);

          // Отзыв пира в реестре отключает его туннель и исключает из активных.
          await registryA.revokeDevice(idB.deviceId);
          await _waitUntil(
            () => !tunnelA.isPeerConnected(idB.deviceId),
            timeout: const Duration(seconds: 4),
            reason: 'отозванный пир должен быть отключён',
          );
          expect(
            serviceA.status.connectedPeerIds,
            isNot(contains(idB.deviceId)),
          );
          final activeA = await registryA.listDevices(includeRevoked: false);
          expect(activeA.map((e) => e.deviceId), isNot(contains(idB.deviceId)));
        } finally {
          await serviceA.dispose();
          await serviceB.dispose();
          await tunnelA.dispose();
          await tunnelB.dispose();
          await registryA.dispose();
          await relay.stop();
          await dbA.close();
          await dbB.close();
        }
      },
    );
  });
}
