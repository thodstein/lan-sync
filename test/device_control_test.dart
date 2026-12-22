import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/utils/device_conditions.dart';
import 'package:lan_sync/network/transport/peer_lookup.dart';
import 'package:lan_sync/network/transport/secure_connection.dart';
import 'package:lan_sync/network/transport/transport_client.dart';
import 'package:lan_sync/network/transport/transport_server.dart';
import 'package:lan_sync/sync/device/device_control_service.dart';
import 'package:web_socket_channel/io.dart';

class _FakePower implements PowerInfoProvider {
  _FakePower({this.level = 42, this.charging = true, this.fail = false});

  int level;
  bool charging;
  bool fail;

  @override
  Future<int> batteryLevel() async {
    if (fail) {
      throw StateError('battery unavailable');
    }
    return level;
  }

  @override
  Future<bool> isCharging() async {
    if (fail) {
      throw StateError('power unavailable');
    }
    return charging;
  }
}

Future<int> _freePort() async {
  final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = socket.port;
  await socket.close();
  return port;
}

class _Loopback {
  _Loopback({
    required this.dbA,
    required this.dbB,
    required this.idA,
    required this.idB,
    required this.server,
    required this.clientConn,
    required this.serverConn,
  });

  final AppDatabase dbA;
  final AppDatabase dbB;
  final DeviceIdentity idA;
  final DeviceIdentity idB;
  final TransportServer server;
  final SecureConnection clientConn;
  final SecureConnection serverConn;

  Future<void> close() async {
    try {
      await clientConn.close();
    } catch (_) {}
    try {
      await serverConn.close();
    } catch (_) {}
    await server.dispose();
    await dbA.close();
    await dbB.close();
  }
}

Future<_Loopback> _openLoopback() async {
  final dbA = AppDatabase(NativeDatabase.memory());
  final dbB = AppDatabase(NativeDatabase.memory());
  final cryptoA = CryptoService(secretStore: InMemorySecretStore());
  final cryptoB = CryptoService(secretStore: InMemorySecretStore());
  final idA = await cryptoA.loadOrCreateIdentity();
  final idB = await cryptoB.loadOrCreateIdentity();
  final port = await _freePort();
  final server = TransportServer(
    crypto: cryptoB,
    localName: 'Phone',
    localPlatform: 'android',
    lookupPairedPeer: (deviceId) => lookupPairedPeer(dbB, deviceId),
    onPairChannel: (_) async {},
    port: port,
  );
  try {
    await dbA.upsertPairedDevice(
      name: 'Phone',
      platform: 'android',
      publicKey: idB.ed25519PublicKeyBase64,
      lastIp: '127.0.0.1',
      port: port,
    );
    await dbB.upsertPairedDevice(
      name: 'PC',
      platform: 'windows',
      publicKey: idA.ed25519PublicKeyBase64,
      lastIp: '127.0.0.1',
      port: port,
    );
    await server.start();
    final serverConnFuture = server.connections.first;
    final client = TransportClient(
      crypto: cryptoA,
      localName: 'PC',
      localPlatform: 'windows',
      lookupPairedPeer: (deviceId) => lookupPairedPeer(dbA, deviceId),
    );
    final clientConn = await client.connect(
      host: '127.0.0.1',
      port: port,
      expectedDeviceId: idB.deviceId,
    );
    final serverConn = await serverConnFuture.timeout(
      const Duration(seconds: 5),
    );
    return _Loopback(
      dbA: dbA,
      dbB: dbB,
      idA: idA,
      idB: idB,
      server: server,
      clientConn: clientConn,
      serverConn: serverConn,
    );
  } catch (error) {
    await server.dispose();
    await dbA.close();
    await dbB.close();
    rethrow;
  }
}

/// Соединение без завершённого рукопожатия: `remoteDeviceId == null`.
Future<SecureConnection> _openNoPeerConnection() async {
  final httpServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final sockets = <WebSocket>[];
  httpServer.listen((request) async {
    try {
      final socket = await WebSocketTransformer.upgrade(request);
      sockets.add(socket);
    } catch (_) {
      // Соединение закрылось до обновления протокола.
    }
  });
  final channel = IOWebSocketChannel.connect(
    Uri.parse('ws://127.0.0.1:${httpServer.port}'),
  );
  await channel.ready.timeout(const Duration(seconds: 5));
  final crypto = CryptoService(secretStore: InMemorySecretStore());
  final connection = SecureConnection(
    channel: channel,
    crypto: crypto,
    localName: 'PC',
    localPlatform: 'windows',
    lookupPairedPeer: (_) async => null,
    isServer: false,
  );
  unawaited(
    connection.handshakeFuture.then<void>((_) {}, onError: (Object _) {}),
  );
  addTearDown(() async {
    try {
      await connection.close();
    } catch (_) {}
    for (final socket in sockets) {
      try {
        await socket.close();
      } catch (_) {}
    }
    await httpServer.close(force: true);
  });
  return connection;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
  });

  group('Статус устройства', () {
    test('localStatus() собирает статус устройства из провайдеров', () async {
      final clock = DateTime.utc(2026, 12, 22, 10, 30);
      final service = DeviceControlService(
        db: db,
        deviceName: 'Pixel 9',
        localPlatform: 'android',
        appVersion: '2.2.0',
        power: _FakePower(level: 42, charging: true),
        diskSpace: DiskSpaceService(
          freeSpaceProvider: ({String? path}) async => 123456789,
        ),
        clock: () => clock,
        ringCallback: () async => true,
        stopRingCallback: () async => true,
      );
      try {
        final status = await service.localStatus();
        expect(status.deviceName, 'Pixel 9');
        expect(status.platform, 'android');
        expect(status.appVersion, '2.2.0');
        expect(status.batteryLevel, 42);
        expect(status.isCharging, isTrue);
        expect(status.freeStorageBytes, 123456789);
        expect(status.totalStorageBytes, isNull);
        expect(status.hasBattery, isTrue);
        expect(status.timestamp.isUtc, isTrue);
        expect(status.timestamp, clock);
      } finally {
        service.dispose();
      }
    });

    test(
      'localStatus() устойчив к ошибкам провайдеров и зажимает 0..100',
      () async {
        final failing = DeviceControlService(
          db: db,
          deviceName: 'PC',
          localPlatform: 'windows',
          appVersion: '2.2.0',
          power: _FakePower(fail: true),
          diskSpace: DiskSpaceService(
            freeSpaceProvider: ({String? path}) =>
                Future<int?>.error(StateError('disk unavailable')),
          ),
          clock: () => DateTime.utc(2026, 12, 22),
          ringCallback: () async => true,
          stopRingCallback: () async => true,
        );
        try {
          final status = await failing.localStatus();
          expect(status.deviceName, 'PC');
          expect(status.platform, 'windows');
          expect(status.batteryLevel, isNull);
          expect(status.isCharging, isNull);
          expect(status.freeStorageBytes, isNull);
          expect(status.hasBattery, isFalse);
        } finally {
          failing.dispose();
        }

        final emptyDisk = DiskSpaceService(
          freeSpaceProvider: ({String? path}) async => null,
        );
        final high = DeviceControlService(
          db: db,
          deviceName: 'Phone',
          localPlatform: 'android',
          appVersion: '2.2.0',
          power: _FakePower(level: 150, charging: false),
          diskSpace: emptyDisk,
          clock: () => DateTime.utc(2026, 12, 22),
          ringCallback: () async => true,
          stopRingCallback: () async => true,
        );
        try {
          final status = await high.localStatus();
          expect(status.batteryLevel, 100);
          expect(status.isCharging, isFalse);
          expect(status.freeStorageBytes, isNull);
        } finally {
          high.dispose();
        }

        final low = DeviceControlService(
          db: db,
          deviceName: 'Phone',
          localPlatform: 'android',
          appVersion: '2.2.0',
          power: _FakePower(level: -7, charging: true),
          diskSpace: emptyDisk,
          clock: () => DateTime.utc(2026, 12, 22),
          ringCallback: () async => true,
          stopRingCallback: () async => true,
        );
        try {
          expect((await low.localStatus()).batteryLevel, 0);
        } finally {
          low.dispose();
        }
      },
    );

    test('DeviceStatus.toJson/fromJson устойчивы к типам и пропускам', () {
      final status = DeviceStatus(
        deviceName: 'Phone',
        platform: 'android',
        appVersion: '2.2.0',
        batteryLevel: 42,
        isCharging: true,
        freeStorageBytes: 123456789,
        totalStorageBytes: 500000000,
        timestamp: DateTime.utc(2026, 12, 22, 10),
      );
      final restored = DeviceStatus.fromJson(status.toJson());
      expect(restored.deviceName, 'Phone');
      expect(restored.platform, 'android');
      expect(restored.appVersion, '2.2.0');
      expect(restored.batteryLevel, 42);
      expect(restored.isCharging, isTrue);
      expect(restored.freeStorageBytes, 123456789);
      expect(restored.totalStorageBytes, 500000000);
      expect(restored.timestamp, DateTime.utc(2026, 12, 22, 10));

      final tolerant = DeviceStatus.fromJson(<String, dynamic>{
        'deviceName': 'PC',
        'platform': 'windows',
        'appVersion': 220,
        'batteryLevel': '77',
        'isCharging': 'true',
        'freeStorageBytes': 1234.0,
        'timestamp': '2026-12-22T10:00:00Z',
      });
      expect(tolerant.deviceName, 'PC');
      expect(tolerant.platform, 'windows');
      expect(tolerant.appVersion, '220');
      expect(tolerant.batteryLevel, 77);
      expect(tolerant.isCharging, isTrue);
      expect(tolerant.freeStorageBytes, 1234);
      expect(tolerant.totalStorageBytes, isNull);
      expect(tolerant.timestamp, DateTime.utc(2026, 12, 22, 10));

      final empty = DeviceStatus.fromJson(const <String, dynamic>{});
      expect(empty.deviceName, '');
      expect(empty.platform, '');
      expect(empty.appVersion, '');
      expect(empty.batteryLevel, isNull);
      expect(empty.isCharging, isNull);
      expect(empty.freeStorageBytes, isNull);
      expect(empty.hasBattery, isFalse);

      final cleared = status.copyWith(batteryLevel: null, isCharging: false);
      expect(cleared.batteryLevel, isNull);
      expect(cleared.isCharging, isFalse);
      expect(cleared.deviceName, 'Phone');
      expect(cleared.freeStorageBytes, 123456789);
    });

    test(
      'handleStatusRequest возвращает публичный статус с нужными ключами',
      () async {
        final service = DeviceControlService(
          db: db,
          deviceName: 'PC',
          localPlatform: 'windows',
          appVersion: '2.2.0',
          power: _FakePower(level: 42, charging: true),
          diskSpace: DiskSpaceService(
            freeSpaceProvider: ({String? path}) async => 123456789,
          ),
          clock: () => DateTime.utc(2026, 12, 22, 10),
          ringCallback: () async => true,
          stopRingCallback: () async => true,
        );
        try {
          final map = await service.handleStatusRequest(
            const <String, dynamic>{},
          );
          expect(map['deviceName'], 'PC');
          expect(map['platform'], 'windows');
          expect(map['appVersion'], '2.2.0');
          expect(map['batteryLevel'], 42);
          expect(map['isCharging'], isTrue);
          expect(map['freeStorageBytes'], 123456789);
          expect(map.containsKey('totalStorageBytes'), isTrue);
          expect(map.containsKey('timestamp'), isTrue);
          expect(map.containsKey('ok'), isFalse);
        } finally {
          service.dispose();
        }
      },
    );
  });

  group('Команда «Найти устройство»', () {
    test(
      'handleFindRequest: идентификация, cooldown, stop и длительность',
      () async {
        final link = await _openLoopback();
        var now = DateTime.utc(2026, 12, 22, 12);
        var ringCalls = 0;
        var stopCalls = 0;
        final service = DeviceControlService(
          db: link.dbB,
          deviceName: 'Phone',
          localPlatform: 'android',
          appVersion: '2.2.0',
          clock: () => now,
          ringCallback: () async {
            ringCalls++;
            return true;
          },
          stopRingCallback: () async {
            stopCalls++;
            return true;
          },
        );
        try {
          // Без идентификатора удалённой стороны сигнал запрещён.
          final anon = await _openNoPeerConnection();
          expect(anon.remoteDeviceId, isNull);
          final anonResult = await service.handleFindRequest(
            anon,
            <String, dynamic>{'action': 'ring'},
          );
          expect(anonResult['ok'], isFalse);
          expect(anonResult['error'], 'Устройство не идентифицировано');
          expect(ringCalls, 0);

          // Неизвестное действие.
          final unknown = await service.handleFindRequest(
            link.serverConn,
            <String, dynamic>{'action': 'explode'},
          );
          expect(unknown['ok'], isFalse);
          expect(unknown['error'], 'Неизвестное действие');

          // ring: длительность зажимается в 3..30; 999 → 30.
          final tooLong = await service.handleFindRequest(
            link.serverConn,
            <String, dynamic>{'action': 'ring', 'durationSeconds': 999},
          );
          expect(tooLong['ok'], isTrue);
          expect(tooLong['durationSeconds'], 30);
          expect(tooLong['startedAt'], now.millisecondsSinceEpoch);
          expect(ringCalls, 1);

          // Повтор в пределах cooldown (15 с) отклоняется.
          now = now.add(const Duration(seconds: 5));
          final tooSoon = await service.handleFindRequest(
            link.serverConn,
            <String, dynamic>{'action': 'ring', 'durationSeconds': 0},
          );
          expect(tooSoon['ok'], isFalse);
          expect(tooSoon['error'], 'Слишком часто — повторите позже');
          expect(tooSoon['retryAfterSeconds'], 10);
          expect(ringCalls, 1);

          // stop без cooldown.
          final stopped = await service.handleFindRequest(
            link.serverConn,
            <String, dynamic>{'action': 'stop'},
          );
          expect(stopped['ok'], isTrue);
          expect(stopCalls, 1);

          // После истечения cooldown снова можно; 0 → 3.
          now = now.add(const Duration(seconds: 11));
          final shortRing = await service.handleFindRequest(
            link.serverConn,
            <String, dynamic>{'durationSeconds': 0},
          );
          expect(shortRing['ok'], isTrue);
          expect(shortRing['durationSeconds'], 3);
          expect(ringCalls, 2);
        } finally {
          service.dispose();
          await link.close();
        }
      },
    );

    test('handleFindRequest: ошибка запуска не ставит cooldown', () async {
      final link = await _openLoopback();
      var now = DateTime.utc(2026, 12, 22, 12);
      var ringCalls = 0;
      var ringSucceeds = false;
      final service = DeviceControlService(
        db: link.dbB,
        deviceName: 'Phone',
        localPlatform: 'android',
        appVersion: '2.2.0',
        clock: () => now,
        ringCallback: () async {
          ringCalls++;
          return ringSucceeds;
        },
        stopRingCallback: () async => true,
      );
      try {
        final failed = await service.handleFindRequest(
          link.serverConn,
          <String, dynamic>{'action': 'ring'},
        );
        expect(failed['ok'], isFalse);
        expect(
          failed['error'],
          'Не удалось запустить сигнал на этом устройстве',
        );
        expect(ringCalls, 1);

        // Неудачная попытка не должна включать cooldown: сразу повторяем.
        ringSucceeds = true;
        final retry = await service.handleFindRequest(
          link.serverConn,
          <String, dynamic>{'action': 'ring', 'durationSeconds': 'abc'},
        );
        expect(retry['ok'], isTrue);
        expect(retry['durationSeconds'], 10);
        expect(ringCalls, 2);
      } finally {
        service.dispose();
        await link.close();
      }
    });

    test('fetchRemoteStatus и ringRemote работают по E2EE-каналу (loopback)', () async {
      final link = await _openLoopback();
      final now = DateTime.utc(2026, 12, 22, 12);
      var serverRingCalls = 0;
      var serverStopCalls = 0;
      var clientStopCalls = 0;
      final serverService = DeviceControlService(
        db: link.dbB,
        deviceName: 'Phone',
        localPlatform: 'android',
        appVersion: '2.2.0',
        power: _FakePower(level: 77, charging: false),
        diskSpace: DiskSpaceService(
          freeSpaceProvider: ({String? path}) async => 123456789,
        ),
        clock: () => now,
        ringCallback: () async {
          serverRingCalls++;
          return true;
        },
        stopRingCallback: () async {
          serverStopCalls++;
          return true;
        },
      );
      final clientService = DeviceControlService(
        db: link.dbA,
        deviceName: 'PC',
        localPlatform: 'windows',
        appVersion: '2.2.0',
        power: _FakePower(level: 42, charging: true),
        diskSpace: DiskSpaceService(
          freeSpaceProvider: ({String? path}) async => 987654321,
        ),
        clock: () => now,
        ringCallback: () async => true,
        stopRingCallback: () async {
          clientStopCalls++;
          return true;
        },
      );
      try {
        // Без соединения удалённые запросы не бросают исключения.
        expect(await clientService.fetchRemoteStatus(), isNull);
        final offline = await clientService.ringRemote();
        expect(offline.ok, isFalse);
        expect(offline.error, 'Нет соединения с устройством');

        link.serverConn.registerMethodHandler(
          'device_status',
          (params) => serverService.handleStatusRequest(params),
        );
        link.serverConn.registerMethodHandler(
          'device_find',
          (params) => serverService.handleFindRequest(link.serverConn, params),
        );
        link.clientConn.registerMethodHandler(
          'device_status',
          (params) => clientService.handleStatusRequest(params),
        );
        link.clientConn.registerMethodHandler(
          'device_find',
          (params) => clientService.handleFindRequest(link.clientConn, params),
        );

        // Прямой RPC-запрос статуса (клиент → телефон).
        final rawStatus = await link.clientConn.request('device_status');
        expect(rawStatus['deviceName'], 'Phone');
        expect(rawStatus['platform'], 'android');
        expect(rawStatus['batteryLevel'], 77);
        expect(rawStatus['isCharging'], isFalse);
        expect(rawStatus['freeStorageBytes'], 123456789);

        clientService.attachConnectionProvider(() async => link.clientConn);

        // Статус через сервис.
        final remoteStatus = await clientService.fetchRemoteStatus();
        expect(remoteStatus, isNotNull);
        expect(remoteStatus!.deviceName, 'Phone');
        expect(remoteStatus.platform, 'android');
        expect(remoteStatus.appVersion, '2.2.0');
        expect(remoteStatus.batteryLevel, 77);
        expect(remoteStatus.isCharging, isFalse);
        expect(remoteStatus.freeStorageBytes, 123456789);
        expect(clientService.cachedRemoteStatus?.deviceName, 'Phone');

        // Статус по явному peerId существующего устройства и чужого.
        final byPeer = await clientService.fetchRemoteStatus(
          peerId: link.idB.deviceId,
        );
        expect(byPeer?.deviceName, 'Phone');
        expect(
          await clientService.fetchRemoteStatus(peerId: 'unknown-peer'),
          isNull,
        );

        // Прямой RPC-запрос «Найти устройство».
        final rawFind = await link.clientConn.request(
          'device_find',
          params: <String, dynamic>{'action': 'ring', 'durationSeconds': 10},
        );
        expect(rawFind['ok'], isTrue);
        expect(rawFind['durationSeconds'], 10);
        expect(serverRingCalls, 1);

        // Повторный вызов попадает под cooldown телефона.
        final second = await clientService.ringRemote(durationSeconds: 10);
        expect(second.ok, isFalse);
        expect(second.error, contains('Слишком часто'));
        expect(serverRingCalls, 1);

        // Остановка сигнала проходит без cooldown.
        final stopped = await clientService.ringRemote(stop: true);
        expect(stopped.ok, isTrue);
        expect(serverStopCalls, 1);

        // После dispose сервис не использует соединение и останавливает сигнал.
        clientService.dispose();
        await Future<void>.delayed(Duration.zero);
        expect(clientStopCalls, 1);
        expect(await clientService.fetchRemoteStatus(), isNull);
        final afterDispose = await clientService.ringRemote();
        expect(afterDispose.ok, isFalse);
        expect(afterDispose.error, 'Нет соединения с устройством');
      } finally {
        clientService.dispose();
        serverService.dispose();
        await link.close();
      }
    });
  });
}
