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

  group('PairedDevicesService', () {
    test(
      'deviceIdFor вычисляет deviceId и выдерживает повреждённый ключ',
      () async {
        final valid = await db.upsertPairedDevice(
          name: 'Телефон',
          platform: DevicePlatform.android.name,
          publicKey: idB.ed25519PublicKeyBase64,
        );
        final brokenBase64 = await db.upsertPairedDevice(
          name: 'Битый Base64',
          platform: DevicePlatform.unknown.name,
          publicKey: '%%% не base64 %%%',
        );
        final wrongLength = await db.upsertPairedDevice(
          name: 'Короткий ключ',
          platform: DevicePlatform.unknown.name,
          publicKey: 'AAAA',
        );
        final emptyKey = await db.upsertPairedDevice(
          name: 'Пустой ключ',
          platform: DevicePlatform.windows.name,
          publicKey: '',
        );
        final service = PairedDevicesService(db: db);

        expect(await service.deviceIdFor(valid), idB.deviceId);
        expect(await service.deviceIdFor(brokenBase64), '');
        expect(await service.deviceIdFor(wrongLength), '');
        expect(await service.deviceIdFor(emptyKey), '');
      },
    );

    test(
      'listDevices: online по activePeerIds, lastSyncAt из модели',
      () async {
        final deviceB = await db.upsertPairedDevice(
          name: 'Телефон',
          platform: DevicePlatform.android.name,
          publicKey: idB.ed25519PublicKeyBase64,
          lastIp: '192.168.1.5',
          port: 48720,
        );
        final deviceA = await db.upsertPairedDevice(
          name: 'Ноутбук',
          platform: DevicePlatform.windows.name,
          publicKey: idA.ed25519PublicKeyBase64,
          lastIp: '192.168.1.7',
          port: 48721,
        );
        final broken = await db.upsertPairedDevice(
          name: 'Повреждённая запись',
          platform: DevicePlatform.unknown.name,
          publicKey: '!!!повреждённый ключ!!!',
        );
        final syncAt = DateTime.utc(2026, 12, 23, 10, 30);
        await db.setPairedDeviceLastSync(deviceB.id, syncAt);
        final service = PairedDevicesService(db: db);

        final views = await service.listDevices(
          activePeerIds: <String>{idA.deviceId},
        );

        expect(views, hasLength(3));
        final viewA = views.firstWhere((v) => v.device.id == deviceA.id);
        final viewB = views.firstWhere((v) => v.device.id == deviceB.id);
        final viewBroken = views.firstWhere((v) => v.device.id == broken.id);

        expect(viewA.deviceId, idA.deviceId);
        expect(viewA.online, isTrue);
        expect(viewA.device.lastSyncAt, isNull);

        expect(viewB.deviceId, idB.deviceId);
        expect(viewB.online, isFalse);
        expect(viewB.device.lastSyncAt?.toUtc(), syncAt);
        expect(viewB.device.lastIp, '192.168.1.5');

        expect(viewBroken.deviceId, '');
        expect(viewBroken.online, isFalse);
        expect(viewBroken.hasValidId, isFalse);
      },
    );

    test(
      'listDevices использует activePeerIdsProvider и переживает его ошибку',
      () async {
        await db.upsertPairedDevice(
          name: 'Телефон',
          platform: DevicePlatform.android.name,
          publicKey: idB.ed25519PublicKeyBase64,
        );
        var providerCalls = 0;
        final service = PairedDevicesService(
          db: db,
          activePeerIdsProvider: () async {
            providerCalls++;
            return <String>[idB.deviceId];
          },
        );

        final onlineViews = await service.listDevices();
        expect(providerCalls, 1);
        expect(onlineViews.single.online, isTrue);

        final failing = PairedDevicesService(
          db: db,
          activePeerIdsProvider: () async => throw StateError('offline'),
        );
        final offlineViews = await failing.listDevices();
        expect(offlineViews.single.online, isFalse);
      },
    );

    test(
      'rename: сохраняет корректное имя и отклоняет пустые/длинные',
      () async {
        final device = await db.upsertPairedDevice(
          name: 'Старое имя',
          platform: DevicePlatform.android.name,
          publicKey: idB.ed25519PublicKeyBase64,
        );
        final service = PairedDevicesService(db: db);

        expect(await service.rename(device.id, '  Новое имя  '), isTrue);
        var rows = await db.getPairedDevices();
        expect(rows.single.name, 'Новое имя');

        expect(await service.rename(device.id, ''), isFalse);
        expect(await service.rename(device.id, '   '), isFalse);
        expect(
          await service.rename(
            device.id,
            'x' * (PairedDevicesService.maxNameLength + 1),
          ),
          isFalse,
        );
        rows = await db.getPairedDevices();
        expect(rows.single.name, 'Новое имя');

        final maxName = 'я' * PairedDevicesService.maxNameLength;
        expect(await service.rename(device.id, maxName), isTrue);
        rows = await db.getPairedDevices();
        expect(rows.single.name, maxName);
      },
    );

    test('unpair: удаляет запись, отключает peer и пишет в журнал', () async {
      final device = await db.upsertPairedDevice(
        name: 'Pixel 8',
        platform: DevicePlatform.android.name,
        publicKey: idB.ed25519PublicKeyBase64,
      );
      final disconnected = <String>[];
      final service = PairedDevicesService(
        db: db,
        disconnectDevice: (deviceId) async {
          disconnected.add(deviceId);
        },
      );

      expect(await service.unpair(device.id), isTrue);
      expect(await db.getPairedDevices(), isEmpty);
      expect(disconnected, <String>[idB.deviceId]);

      final logs = await db.getLogs();
      expect(logs, hasLength(1));
      expect(logs.single.category, 'system');
      expect(logs.single.direction, 'local');
      expect(logs.single.status, SyncLogStatus.success.name);
      expect(logs.single.fileName, 'Pixel 8');
      expect(logs.single.message, 'Доступ устройства «Pixel 8» отозван.');

      expect(await service.unpair(device.id), isFalse);
      expect(await service.unpair(999999), isFalse);
      expect(disconnected, hasLength(1));
      expect(await db.getLogs(), hasLength(1));
    });

    test(
      'unpair: ошибка disconnectDevice не мешает удалению и журналу',
      () async {
        final device = await db.upsertPairedDevice(
          name: 'ПК',
          platform: DevicePlatform.windows.name,
          publicKey: idA.ed25519PublicKeyBase64,
        );
        final service = PairedDevicesService(
          db: db,
          disconnectDevice: (deviceId) async {
            throw StateError('соединение уже закрыто');
          },
        );

        expect(await service.unpair(device.id), isTrue);
        expect(await db.getPairedDevices(), isEmpty);
        final logs = await db.getLogs();
        expect(logs, hasLength(1));
        expect(logs.single.message, contains('ПК'));
      },
    );

    test(
      'unpair: повреждённый ключ удаляется без вызова disconnectDevice',
      () async {
        final device = await db.upsertPairedDevice(
          name: 'Битое устройство',
          platform: DevicePlatform.unknown.name,
          publicKey: '%%%',
        );
        final disconnected = <String>[];
        final service = PairedDevicesService(
          db: db,
          disconnectDevice: (deviceId) async {
            disconnected.add(deviceId);
          },
        );

        expect(await service.unpair(device.id), isTrue);
        expect(await db.getPairedDevices(), isEmpty);
        expect(disconnected, isEmpty);
        expect(await db.getLogs(), hasLength(1));
      },
    );

    test('fetchStatus и ring без deviceControl возвращают null', () async {
      final service = PairedDevicesService(db: db);
      expect(await service.fetchStatus(idB.deviceId), isNull);
      expect(await service.fetchStatus(''), isNull);
      expect(await service.ring(idB.deviceId), isNull);
      expect(await service.ring(''), isNull);
    });

    test('fetchStatus и ring делегируют в DeviceControlService', () async {
      final control = DeviceControlService(
        db: db,
        deviceName: 'Тест',
        localPlatform: 'android',
        stopRingCallback: () async => true,
      );
      final service = PairedDevicesService(db: db, deviceControl: control);

      // Без установленного соединения статус недоступен, а команда возвращает
      // корректный результат с ошибкой «Нет соединения с устройством».
      expect(await service.fetchStatus(idB.deviceId), isNull);
      final result = await service.ring(idB.deviceId);
      expect(result, isNotNull);
      expect(result!.ok, isFalse);
      expect(result.error, isNotEmpty);
      control.dispose();
    });
  });
}
