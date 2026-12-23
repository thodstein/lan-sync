// Тесты v2.3.1: кэш статусов устройств в PairedDevicesService.
// Проверяют чтение/запись KV-кэша, перезапись, очистку, лимит размера и
// устойчивость к повреждённым данным.
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/models/enums.dart';
import 'package:lan_sync/sync/device/device_control_service.dart';
import 'package:lan_sync/sync/device/paired_devices_service.dart';

Future<DeviceIdentity> _newIdentity() async {
  final crypto = CryptoService(secretStore: InMemorySecretStore());
  return crypto.loadOrCreateIdentity();
}

DeviceStatus _status({
  String deviceName = 'Телефон',
  int? batteryLevel = 80,
  bool? isCharging = true,
  int? freeStorageBytes = 1024 * 1024,
  DateTime? timestamp,
}) {
  return DeviceStatus(
    deviceName: deviceName,
    platform: DevicePlatform.android.name,
    appVersion: '2.3.1',
    batteryLevel: batteryLevel,
    isCharging: isCharging,
    freeStorageBytes: freeStorageBytes,
    timestamp: timestamp ?? DateTime.utc(2026, 12, 23, 10),
  );
}

class _FakeDeviceControl extends DeviceControlService {
  _FakeDeviceControl({required super.db, this.status})
    : super(deviceName: 'Тест', localPlatform: 'android');

  DeviceStatus? status;
  final List<String?> requestedPeers = <String?>[];

  @override
  Future<DeviceStatus?> fetchRemoteStatus({
    Duration timeout = const Duration(seconds: 8),
    String? peerId,
  }) async {
    requestedPeers.add(peerId);
    return status;
  }
}

void main() {
  late AppDatabase db;
  late DeviceIdentity idA;
  late DeviceIdentity idB;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    idA = await _newIdentity();
    idB = await _newIdentity();
  });

  tearDown(() async {
    await db.close();
  });

  group('PairedDevicesService: кэш статусов устройств', () {
    test('cacheStatus сохраняет статус, listDevices отдаёт cachedStatus/cachedStatusAt', () async {
      final deviceB = await db.upsertPairedDevice(
        name: 'Телефон B',
        platform: DevicePlatform.android.name,
        publicKey: idB.ed25519PublicKeyBase64,
      );
      final deviceA = await db.upsertPairedDevice(
        name: 'ПК A',
        platform: DevicePlatform.windows.name,
        publicKey: idA.ed25519PublicKeyBase64,
      );
      final broken = await db.upsertPairedDevice(
        name: 'Повреждённый ключ',
        platform: DevicePlatform.unknown.name,
        publicKey: '%%% не base64 %%%',
      );
      final now = DateTime.utc(2026, 12, 23, 10, 15);
      final service = PairedDevicesService(db: db, clock: () => now);

      await service.cacheStatus(
        idB.deviceId,
        _status(deviceName: 'Телефон B', batteryLevel: 75),
      );

      final views = await service.listDevices(activePeerIds: const <String>{});
      expect(views, hasLength(3));
      final viewB = views.firstWhere((v) => v.device.id == deviceB.id);
      final viewA = views.firstWhere((v) => v.device.id == deviceA.id);
      final viewBroken = views.firstWhere((v) => v.device.id == broken.id);

      expect(viewB.cachedStatus, isNotNull);
      expect(viewB.cachedStatus!.deviceName, 'Телефон B');
      expect(viewB.cachedStatus!.batteryLevel, 75);
      expect(viewB.cachedStatus!.isCharging, isTrue);
      expect(viewB.cachedStatusAt, now.toUtc());

      expect(viewA.cachedStatus, isNull);
      expect(viewA.cachedStatusAt, isNull);
      expect(viewBroken.cachedStatus, isNull);
      expect(viewBroken.cachedStatusAt, isNull);

      final cached = await service.cachedStatusFor(idB.deviceId);
      expect(cached, isNotNull);
      expect(cached!.batteryLevel, 75);
      expect(await service.cachedStatusFor(idA.deviceId), isNull);
      expect(await service.cachedStatusFor(''), isNull);
      expect(await service.cachedStatusFor('неизвестное'), isNull);
    });

    test(
      'cacheStatus перезаписывает статус и мержит записи разных устройств',
      () async {
        final firstAt = DateTime.utc(2026, 12, 23, 10);
        var now = firstAt;
        final service = PairedDevicesService(db: db, clock: () => now);

        await service.cacheStatus(idB.deviceId, _status(batteryLevel: 90));
        now = DateTime.utc(2026, 12, 23, 10, 5);
        await service.cacheStatus(
          idA.deviceId,
          _status(deviceName: 'ПК A', batteryLevel: null, isCharging: null),
        );
        now = DateTime.utc(2026, 12, 23, 10, 10);
        await service.cacheStatus(
          idB.deviceId,
          _status(deviceName: 'Телефон B (новый)', batteryLevel: 40),
        );

        final raw = await db.getKv(KvKeys.deviceStatusCache);
        expect(raw, isNotNull);
        final decoded = jsonDecode(raw!) as Map<String, dynamic>;
        expect(decoded.keys, containsAll(<String>[idB.deviceId, idA.deviceId]));

        final entryB = decoded[idB.deviceId] as Map<String, dynamic>;
        expect(
          entryB['savedAt'],
          DateTime.utc(2026, 12, 23, 10, 10).millisecondsSinceEpoch,
        );

        final cachedB = await service.cachedStatusFor(idB.deviceId);
        expect(cachedB, isNotNull);
        expect(cachedB!.batteryLevel, 40);
        expect(cachedB.deviceName, 'Телефон B (новый)');

        final cachedA = await service.cachedStatusFor(idA.deviceId);
        expect(cachedA, isNotNull);
        expect(cachedA!.deviceName, 'ПК A');
        expect(cachedA.batteryLevel, isNull);
      },
    );

    test(
      'битый JSON и повреждённые записи кэша не роняют listDevices',
      () async {
        final deviceB = await db.upsertPairedDevice(
          name: 'Телефон B',
          platform: DevicePlatform.android.name,
          publicKey: idB.ed25519PublicKeyBase64,
        );
        final now = DateTime.utc(2026, 12, 23, 11);
        final service = PairedDevicesService(db: db, clock: () => now);

        await db.setKv(KvKeys.deviceStatusCache, '{это не json');
        final brokenViews = await service.listDevices(
          activePeerIds: const <String>{},
        );
        expect(brokenViews, hasLength(1));
        expect(brokenViews.single.cachedStatus, isNull);
        expect(brokenViews.single.cachedStatusAt, isNull);
        expect(await service.cachedStatusFor(idB.deviceId), isNull);

        // После повреждённого значения кэш снова можно записывать.
        await service.cacheStatus(
          idB.deviceId,
          _status(deviceName: 'Телефон B', batteryLevel: 55),
        );
        expect((await service.cachedStatusFor(idB.deviceId))?.batteryLevel, 55);

        // Частично повреждённая карта: валидная запись читается, остальные игнорируются.
        final good = _status(deviceName: 'Телефон B', batteryLevel: 42);
        await db.setKv(
          KvKeys.deviceStatusCache,
          jsonEncode(<String, dynamic>{
            idB.deviceId: <String, dynamic>{
              'status': good.toJson(),
              'savedAt': DateTime.utc(
                2026,
                12,
                23,
                11,
                30,
              ).millisecondsSinceEpoch,
            },
            'peer-строка': 'не карта',
            'peer-без-статуса': <String, dynamic>{'savedAt': 1},
            'peer-статус-строка': <String, dynamic>{
              'status': 'нет',
              'savedAt': 1,
            },
            'peer-битое-время': <String, dynamic>{
              'status': good.toJson(),
              'savedAt': 'abc',
            },
            'peer-пустой-статус': <String, dynamic>{
              'status': <String, dynamic>{},
              'savedAt': 1,
            },
            '': <String, dynamic>{'status': good.toJson(), 'savedAt': 1},
          }),
        );

        final mixedViews = await service.listDevices(
          activePeerIds: const <String>{},
        );
        final viewB = mixedViews.firstWhere((v) => v.device.id == deviceB.id);
        expect(viewB.cachedStatus, isNotNull);
        expect(viewB.cachedStatus!.batteryLevel, 42);
        expect(viewB.cachedStatusAt, DateTime.utc(2026, 12, 23, 11, 30));
        expect(await service.cachedStatusFor('peer-без-статуса'), isNull);
        expect(await service.cachedStatusFor('peer-битое-время'), isNull);
        expect(await service.cachedStatusFor('peer-пустой-статус'), isNull);
      },
    );

    test('clearStatusCache очищает кэш', () async {
      await db.upsertPairedDevice(
        name: 'Телефон B',
        platform: DevicePlatform.android.name,
        publicKey: idB.ed25519PublicKeyBase64,
      );
      final service = PairedDevicesService(
        db: db,
        clock: () => DateTime.utc(2026, 12, 23, 12),
      );
      await service.cacheStatus(idB.deviceId, _status(batteryLevel: 66));
      expect(await db.getKv(KvKeys.deviceStatusCache), isNotNull);

      await service.clearStatusCache();

      expect(await db.getKv(KvKeys.deviceStatusCache), isNull);
      expect(await service.cachedStatusFor(idB.deviceId), isNull);
      final views = await service.listDevices(activePeerIds: const <String>{});
      expect(views.single.cachedStatus, isNull);
      expect(views.single.cachedStatusAt, isNull);
    });

    test('кэш ограничивается и удаляет самые старые записи', () async {
      var now = DateTime.utc(2026, 1, 1);
      final service = PairedDevicesService(db: db, clock: () => now);
      final total = PairedDevicesService.maxCachedStatuses + 5;
      for (var i = 0; i < total; i++) {
        now = now.add(const Duration(seconds: 1));
        await service.cacheStatus(
          'peer-$i',
          _status(deviceName: 'Устройство $i', batteryLevel: i % 100),
        );
      }

      final raw = await db.getKv(KvKeys.deviceStatusCache);
      expect(raw, isNotNull);
      final decoded = jsonDecode(raw!) as Map<String, dynamic>;
      expect(decoded.length, PairedDevicesService.maxCachedStatuses);
      expect(decoded.containsKey('peer-0'), isFalse);
      expect(decoded.containsKey('peer-4'), isFalse);
      expect(decoded.containsKey('peer-5'), isTrue);
      expect(decoded.containsKey('peer-${total - 1}'), isTrue);

      expect(await service.cachedStatusFor('peer-0'), isNull);
      final newest = await service.cachedStatusFor('peer-${total - 1}');
      expect(newest, isNotNull);
      expect(newest!.deviceName, 'Устройство ${total - 1}');
    });

    test('fetchStatus кэширует успешный статус и не кэширует null', () async {
      final deviceB = await db.upsertPairedDevice(
        name: 'Телефон B',
        platform: DevicePlatform.android.name,
        publicKey: idB.ed25519PublicKeyBase64,
      );
      final deviceA = await db.upsertPairedDevice(
        name: 'ПК A',
        platform: DevicePlatform.windows.name,
        publicKey: idA.ed25519PublicKeyBase64,
      );
      final now = DateTime.utc(2026, 12, 23, 12, 30);
      final fake = _FakeDeviceControl(
        db: db,
        status: _status(deviceName: 'Удалённый телефон', batteryLevel: 88),
      );
      final service = PairedDevicesService(
        db: db,
        deviceControl: fake,
        clock: () => now,
      );

      final fetched = await service.fetchStatus(idB.deviceId);
      expect(fetched, isNotNull);
      expect(fetched!.batteryLevel, 88);
      expect(fake.requestedPeers, <String?>[idB.deviceId]);

      final cached = await service.cachedStatusFor(idB.deviceId);
      expect(cached, isNotNull);
      expect(cached!.batteryLevel, 88);
      final views = await service.listDevices(activePeerIds: const <String>{});
      final viewB = views.firstWhere((v) => v.device.id == deviceB.id);
      expect(viewB.cachedStatus?.batteryLevel, 88);
      expect(viewB.cachedStatusAt, now.toUtc());

      fake.status = null;
      expect(await service.fetchStatus(idA.deviceId), isNull);
      expect(await service.cachedStatusFor(idA.deviceId), isNull);
      final viewA = views.firstWhere((v) => v.device.id == deviceA.id);
      expect(viewA.cachedStatus, isNull);
    });

    test(
      'PairedDeviceView.copyWith сохраняет и сбрасывает поля кэша',
      () async {
        final device = await db.upsertPairedDevice(
          name: 'Телефон B',
          platform: DevicePlatform.android.name,
          publicKey: idB.ed25519PublicKeyBase64,
        );
        final status = _status(deviceName: 'Телефон B', batteryLevel: 51);
        final savedAt = DateTime.utc(2026, 12, 23, 13);
        final view = PairedDeviceView(
          device: device,
          deviceId: idB.deviceId,
          online: false,
          cachedStatus: status,
          cachedStatusAt: savedAt,
        );

        final online = view.copyWith(online: true);
        expect(online.online, isTrue);
        expect(online.cachedStatus, same(status));
        expect(online.cachedStatusAt, savedAt);

        final cleared = view.copyWith(cachedStatus: null, cachedStatusAt: null);
        expect(cleared.cachedStatus, isNull);
        expect(cleared.cachedStatusAt, isNull);
        expect(cleared.online, isFalse);
      },
    );
  });
}
