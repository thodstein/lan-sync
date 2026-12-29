import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/rules/device_geofence_provider.dart';

class _FakeClock {
  _FakeClock(this.now);

  DateTime now;

  DateTime call() => now;

  void advance(Duration duration) {
    now = now.add(duration);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(geofenceNativeChannel, null);
  });

  group('DeviceGeofenceProvider: согласие', () {
    test(
      'по умолчанию согласия нет: false с причиной, мост не вызывается',
      () async {
        final bridge = FakeGeofenceBridge()..setInside('home', true);
        final provider = DeviceGeofenceProvider(bridge: bridge);
        final result = await provider.checkZone('home');
        expect(result.inside, isFalse);
        expect(result.failure, GeofenceFailureKind.consentRequired);
        expect(result.reason, contains('Нет согласия'));
        expect(await provider.isInsideZone('home'), isFalse);
        expect(bridge.callCount, 0);
        expect(
          provider.lastResult?.failure,
          GeofenceFailureKind.consentRequired,
        );
      },
    );

    test('инъектируемый consentProvider управляет доступом', () async {
      var consent = false;
      final bridge = FakeGeofenceBridge()..setInside('home', true);
      final provider = DeviceGeofenceProvider(
        bridge: bridge,
        consentProvider: () async => consent,
      );
      expect(await provider.hasConsent(), isFalse);
      expect(await provider.isInsideZone('home'), isFalse);
      expect(bridge.callCount, 0);

      consent = true;
      expect(await provider.hasConsent(), isTrue);
      expect(await provider.isInsideZone('home'), isTrue);
      expect(bridge.callCount, 1);

      consent = false;
      final result = await provider.checkZone('home');
      expect(result.failure, GeofenceFailureKind.consentRequired);
      expect(bridge.callCount, 1);
    });

    test(
      'исключение consentProvider трактуется как отсутствие согласия',
      () async {
        final bridge = FakeGeofenceBridge()..setInside('home', true);
        final provider = DeviceGeofenceProvider(
          bridge: bridge,
          consentProvider: () async => throw StateError('consent store'),
        );
        expect(await provider.hasConsent(), isFalse);
        expect(await provider.isInsideZone('home'), isFalse);
        expect(bridge.callCount, 0);
      },
    );

    test('согласие хранится в KV (по умолчанию выключено)', () async {
      final db = AppDatabase(NativeDatabase.memory());
      try {
        final bridge = FakeGeofenceBridge()..setInside('home', true);
        final provider = DeviceGeofenceProvider(bridge: bridge, db: db);
        expect(await provider.hasConsent(), isFalse);
        expect(await provider.isInsideZone('home'), isFalse);
        expect(bridge.callCount, 0);

        await provider.setConsent(true);
        expect(await provider.hasConsent(), isTrue);
        expect(await provider.isInsideZone('home'), isTrue);
        expect(await db.getKv('geofence_consent_v1'), 'true');

        final reopened = DeviceGeofenceProvider(bridge: bridge, db: db);
        expect(await reopened.hasConsent(), isTrue);

        await reopened.setConsent(false);
        expect(await reopened.hasConsent(), isFalse);
        expect(await reopened.isInsideZone('home'), isFalse);
        expect(await reopened.checkZone('home'), isA<GeofenceCheckResult>());
        expect(bridge.callCount, 1);
      } finally {
        await db.close();
      }
    });
  });

  group('DeviceGeofenceProvider: вход/выход, кэш и частота', () {
    test('вход и выход из зоны с обновлением после TTL', () async {
      final clock = _FakeClock(DateTime.utc(2026, 12, 30, 12));
      final bridge = FakeGeofenceBridge()..setInside('home', true);
      final provider = DeviceGeofenceProvider(
        bridge: bridge,
        consentProvider: () async => true,
        clock: clock.call,
        cacheTtl: const Duration(seconds: 10),
        minCheckInterval: const Duration(seconds: 2),
      );

      final entered = await provider.checkZone('home');
      expect(entered.inside, isTrue);
      expect(entered.ok, isTrue);
      expect(entered.fromCache, isFalse);
      expect(bridge.checkedZones, <String>['home']);

      // Повтор в пределах TTL — из кэша без обращения к мосту.
      final cached = await provider.checkZone('home');
      expect(cached.inside, isTrue);
      expect(cached.fromCache, isTrue);
      expect(bridge.callCount, 1);

      // Вышли из зоны; после TTL мост опрашивается снова.
      bridge.setInside('home', false);
      clock.advance(const Duration(seconds: 11));
      final exited = await provider.checkZone('home');
      expect(exited.inside, isFalse);
      expect(exited.fromCache, isFalse);
      expect(bridge.callCount, 2);
      expect(await provider.isInsideZone('home'), isFalse);
      expect(bridge.callCount, 2);
    });

    test('лимит частоты: запрос раньше minCheckInterval отклоняется', () async {
      final clock = _FakeClock(DateTime.utc(2026, 12, 30, 12));
      final bridge = FakeGeofenceBridge()..setInside('home', true);
      final provider = DeviceGeofenceProvider(
        bridge: bridge,
        consentProvider: () async => true,
        clock: clock.call,
        cacheTtl: const Duration(seconds: 1),
        minCheckInterval: const Duration(seconds: 5),
      );
      expect((await provider.checkZone('home')).inside, isTrue);
      expect(bridge.callCount, 1);

      clock.advance(const Duration(seconds: 2));
      final limited = await provider.checkZone('home');
      expect(limited.inside, isFalse);
      expect(limited.failure, GeofenceFailureKind.rateLimited);
      expect(limited.reason, contains('слишком часто'));
      expect(bridge.callCount, 1);

      // Другая зона не блокируется лимитом частоты первой.
      bridge.setInside('work', true);
      expect((await provider.checkZone('work')).inside, isTrue);
      expect(bridge.callCount, 2);

      clock.advance(const Duration(seconds: 4));
      expect((await provider.checkZone('home')).inside, isTrue);
      expect(bridge.callCount, 3);
    });

    test('лимит размера кэша (LRU) и очистка', () async {
      final clock = _FakeClock(DateTime.utc(2026, 12, 30, 12));
      final bridge = FakeGeofenceBridge()
        ..setInside('a', true)
        ..setInside('b', true)
        ..setInside('c', true);
      final provider = DeviceGeofenceProvider(
        bridge: bridge,
        consentProvider: () async => true,
        clock: clock.call,
        cacheTtl: const Duration(minutes: 1),
        minCheckInterval: const Duration(seconds: 1),
        maxCacheEntries: 2,
      );
      expect(await provider.isInsideZone('a'), isTrue);
      clock.advance(const Duration(seconds: 2));
      expect(await provider.isInsideZone('b'), isTrue);
      clock.advance(const Duration(seconds: 2));
      expect(await provider.isInsideZone('c'), isTrue);
      expect(provider.cachedZoneCount, 2);
      expect(bridge.callCount, 3);

      // 'a' вытеснена — повторный запрос идёт к мосту, а не из кэша.
      clock.advance(const Duration(seconds: 2));
      expect(await provider.isInsideZone('a'), isTrue);
      expect(bridge.callCount, 4);

      provider.clearCache();
      expect(provider.cachedZoneCount, 0);
    });
  });

  group('DeviceGeofenceProvider: ошибки и валидация', () {
    test('некорректный zoneId отклоняется без обращения к мосту', () async {
      final bridge = FakeGeofenceBridge();
      final provider = DeviceGeofenceProvider(
        bridge: bridge,
        consentProvider: () async => true,
      );
      for (final bad in <String>['', '   ', 'bad zone', 'x' * 129, '../x']) {
        final result = await provider.checkZone(bad);
        expect(result.inside, isFalse);
        expect(result.failure, GeofenceFailureKind.invalidZone);
        expect(result.reason, isNotNull);
      }
      expect(bridge.callCount, 0);
    });

    test('нет разрешения/исключение/таймаут → false с причиной', () async {
      final bridge = FakeGeofenceBridge()
        ..error = const GeofencePlatformException(
          GeofenceFailureKind.permissionDenied,
          'Нет разрешения на доступ к геозонам',
        );
      final provider = DeviceGeofenceProvider(
        bridge: bridge,
        consentProvider: () async => true,
        cacheTtl: Duration.zero,
        minCheckInterval: Duration.zero,
      );
      final denied = await provider.checkZone('home');
      expect(denied.inside, isFalse);
      expect(denied.failure, GeofenceFailureKind.permissionDenied);
      expect(denied.reason, contains('Нет разрешения'));

      bridge.error = StateError('native crash');
      final crash = await provider.checkZone('home');
      expect(crash.inside, isFalse);
      expect(crash.failure, GeofenceFailureKind.platformError);
      expect(crash.reason, contains('Не удалось проверить геозону'));

      bridge.error = null;
      bridge.delay = const Duration(milliseconds: 80);
      final slow = DeviceGeofenceProvider(
        bridge: bridge,
        consentProvider: () async => true,
        checkTimeout: const Duration(milliseconds: 10),
        cacheTtl: Duration.zero,
        minCheckInterval: Duration.zero,
      );
      final timedOut = await slow.checkZone('home');
      expect(timedOut.inside, isFalse);
      expect(timedOut.failure, GeofenceFailureKind.timeout);
      expect(timedOut.reason, contains('Превышено время ожидания'));
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });

    test('MethodChannel: checkGeofence с zoneId и маппинг ошибок', () async {
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(geofenceNativeChannel, (call) async {
            calls.add(call);
            if (call.method != 'checkGeofence') {
              return null;
            }
            final args = Map<String, dynamic>.from(call.arguments as Map);
            if (args['zoneId'] == 'home') {
              return true;
            }
            if (args['zoneId'] == 'denied') {
              throw PlatformException(
                code: 'PERMISSION_DENIED',
                message: 'location permission required',
              );
            }
            if (args['zoneId'] == 'crash') {
              throw PlatformException(code: 'ERROR', message: 'boom');
            }
            return false;
          });

      final bridge = MethodChannelGeofenceBridge(
        isPlatformSupported: () => true,
      );
      expect(await bridge.checkGeofence('home'), isTrue);
      expect(await bridge.checkGeofence('work'), isFalse);
      expect(calls, hasLength(2));
      expect(calls.first.method, 'checkGeofence');
      expect(
        Map<String, dynamic>.from(calls.first.arguments as Map),
        <String, dynamic>{'zoneId': 'home'},
      );

      await expectLater(
        bridge.checkGeofence('denied'),
        throwsA(
          isA<GeofencePlatformException>().having(
            (e) => e.kind,
            'kind',
            GeofenceFailureKind.permissionDenied,
          ),
        ),
      );
      await expectLater(
        bridge.checkGeofence('crash'),
        throwsA(
          isA<GeofencePlatformException>().having(
            (e) => e.kind,
            'kind',
            GeofenceFailureKind.platformError,
          ),
        ),
      );

      // Нет плагина — unsupportedPlatform.
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(geofenceNativeChannel, null);
      await expectLater(
        bridge.checkGeofence('home'),
        throwsA(
          isA<GeofencePlatformException>().having(
            (e) => e.kind,
            'kind',
            GeofenceFailureKind.unsupportedPlatform,
          ),
        ),
      );
    });

    test(
      'MethodChannel: неподдерживаемая платформа не вызывает канал',
      () async {
        var channelCalls = 0;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(geofenceNativeChannel, (call) async {
              channelCalls++;
              return true;
            });
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        const bridge = MethodChannelGeofenceBridge();
        await expectLater(
          bridge.checkGeofence('home'),
          throwsA(
            isA<GeofencePlatformException>().having(
              (e) => e.kind,
              'kind',
              GeofenceFailureKind.unsupportedPlatform,
            ),
          ),
        );
        expect(channelCalls, 0);

        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        expect(await bridge.checkGeofence('home'), isTrue);
        expect(channelCalls, 1);

        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        expect(await bridge.checkGeofence('home'), isTrue);
        expect(channelCalls, 2);
      },
    );
  });
}
