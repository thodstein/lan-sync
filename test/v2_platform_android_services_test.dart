import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/utils/native_bridge.dart';
import 'package:lan_sync/v2/platform/android_call_foreground_service.dart';
import 'package:lan_sync/v2/platform/android_launcher_icon.dart';
import 'package:lan_sync/v2/platform/oem_background_service.dart';
import 'package:lan_sync/v2/platform/platform_v2_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  void mockChannel(Future<Object?> Function(MethodCall call) handler) {
    messenger.setMockMethodCallHandler(NativeBridge.channel, handler);
  }

  void clearMockChannel() {
    messenger.setMockMethodCallHandler(NativeBridge.channel, null);
  }

  tearDown(() {
    clearMockChannel();
    PlatformV2Bridge.resetSharedForTesting();
  });

  group('AndroidCallForegroundService', () {
    test('start передаёт аргументы и разбирает ответ native', () async {
      MethodCall? captured;
      mockChannel((call) async {
        captured = call;
        if (call.method == 'startCallForegroundService') {
          return <String, dynamic>{
            'started': true,
            'running': true,
            'camera': true,
            'microphone': false,
            'reason': null,
          };
        }
        return null;
      });

      final service = AndroidCallForegroundService(androidOverride: true);
      final result = await service.start(
        title: 'Звонок',
        body: 'Идёт звонок',
        camera: true,
        microphone: true,
      );

      expect(result.ok, isTrue);
      expect(result.started, isTrue);
      expect(result.running, isTrue);
      expect(result.camera, isTrue);
      expect(result.microphone, isFalse);
      expect(result.reason, isNull);
      expect(captured?.method, 'startCallForegroundService');
      final args = Map<String, dynamic>.from(captured?.arguments as Map);
      expect(args['title'], 'Звонок');
      expect(args['body'], 'Идёт звонок');
      expect(args['camera'], isTrue);
      expect(args['microphone'], isTrue);
    });

    test(
      'start: permission_denied, невалидные аргументы, ошибки канала',
      () async {
        var invocations = 0;
        mockChannel((call) async {
          invocations++;
          if (call.method == 'startCallForegroundService') {
            return <String, dynamic>{
              'started': false,
              'running': false,
              'camera': false,
              'microphone': false,
              'reason': 'permission_denied',
            };
          }
          return null;
        });

        final service = AndroidCallForegroundService(androidOverride: true);
        final denied = await service.start(camera: true, microphone: true);
        expect(denied.ok, isFalse);
        expect(denied.reason, 'permission_denied');
        expect(invocations, 1);

        // Оба типа выключены — отказ без обращения к каналу.
        final invalid = await service.start(camera: false, microphone: false);
        expect(invalid.ok, isFalse);
        expect(invalid.reason, 'invalid_arguments');
        expect(invocations, 1);

        // Некорректный ответ канала.
        mockChannel((call) async => 'bad');
        final badResponse = await service.start();
        expect(badResponse.reason, 'invalid_response');

        mockChannel((call) async {
          throw PlatformException(code: 'BOOM', message: 'fail');
        });
        final platformError = await service.start();
        expect(platformError.ok, isFalse);
        expect(platformError.reason, 'platform_error:BOOM');

        // Без обработчика — MissingPluginException.
        clearMockChannel();
        final missing = await service.start();
        expect(missing.reason, 'missing_plugin');

        // Не-Android — no-op с причиной.
        final notAndroid = AndroidCallForegroundService(androidOverride: false);
        final unsupported = await notAndroid.start();
        expect(unsupported.ok, isFalse);
        expect(unsupported.reason, 'unsupported_platform');
      },
    );

    test('stop и isRunning: успех, ошибки, не-Android', () async {
      var invocations = 0;
      mockChannel((call) async {
        invocations++;
        switch (call.method) {
          case 'stopCallForegroundService':
            return true;
          case 'isCallForegroundServiceRunning':
            return true;
          default:
            return null;
        }
      });

      final service = AndroidCallForegroundService(androidOverride: true);
      expect(await service.stop(), isTrue);
      expect(await service.isRunning(), isTrue);
      expect(invocations, 2);

      mockChannel((call) async {
        throw PlatformException(code: 'ERR');
      });
      expect(await service.stop(), isFalse);
      expect(await service.isRunning(), isFalse);

      clearMockChannel();
      expect(await service.stop(), isFalse);
      expect(await service.isRunning(), isFalse);

      final notAndroid = AndroidCallForegroundService(androidOverride: false);
      expect(await notAndroid.stop(), isFalse);
      expect(await notAndroid.isRunning(), isFalse);
      expect(invocations, 2);
    });
  });

  group('AndroidLauncherIcon', () {
    test('getStyle/setStyle: белый список стилей и аргументы', () async {
      final calls = <String>[];
      String nextGet = 'teal';
      String? nextSet;
      mockChannel((call) async {
        calls.add(call.method);
        if (call.method == 'getLauncherIconStyle') {
          return nextGet;
        }
        if (call.method == 'setLauncherIconStyle') {
          final args = Map<String, dynamic>.from(call.arguments as Map);
          nextSet = '${args['style']}';
          return nextSet;
        }
        return null;
      });

      final icon = AndroidLauncherIcon(androidOverride: true);
      final got = await icon.getStyle();
      expect(got.ok, isTrue);
      expect(got.style, LauncherIconStyle.teal);

      final set = await icon.setStyle(LauncherIconStyle.dark);
      expect(set.ok, isTrue);
      expect(set.style, LauncherIconStyle.dark);
      expect(set.style.wireName, 'dark');
      expect(nextSet, 'dark');

      // Неизвестный ответ → invalid_response.
      nextGet = 'neon';
      final invalid = await icon.getStyle();
      expect(invalid.ok, isFalse);
      expect(invalid.error, 'invalid_response');
      expect(invalid.style, LauncherIconStyle.classic);
      expect(calls, <String>[
        'getLauncherIconStyle',
        'setLauncherIconStyle',
        'getLauncherIconStyle',
      ]);
    });

    test('setStyle разбирает белый список enum', () {
      expect(LauncherIconStyle.fromWire('classic'), LauncherIconStyle.classic);
      expect(LauncherIconStyle.fromWire('teal'), LauncherIconStyle.teal);
      expect(LauncherIconStyle.fromWire('dark'), LauncherIconStyle.dark);
      expect(LauncherIconStyle.fromWire('unknown'), isNull);
      expect(LauncherIconStyle.fromWire(null), isNull);
    });

    test('ошибки платформы, MissingPlugin и не-Android', () async {
      mockChannel((call) async {
        if (call.method == 'getLauncherIconStyle') {
          throw PlatformException(code: 'UNSUPPORTED');
        }
        throw PlatformException(code: 'LAUNCHER_ICON_ERROR');
      });

      final icon = AndroidLauncherIcon(androidOverride: true);
      final unsupported = await icon.getStyle();
      expect(unsupported.ok, isFalse);
      expect(unsupported.error, 'unsupported');
      final failed = await icon.setStyle(LauncherIconStyle.teal);
      expect(failed.ok, isFalse);
      expect(failed.error, 'platform_error:LAUNCHER_ICON_ERROR');
      expect(failed.style, LauncherIconStyle.teal);

      clearMockChannel();
      final missing = await icon.getStyle();
      expect(missing.error, 'missing_plugin');

      var channelCalls = 0;
      mockChannel((call) async {
        channelCalls++;
        return 'classic';
      });
      final notAndroid = AndroidLauncherIcon(androidOverride: false);
      final plat = await notAndroid.getStyle();
      expect(plat.ok, isFalse);
      expect(plat.error, 'unsupported_platform');
      final setPlat = await notAndroid.setStyle(LauncherIconStyle.dark);
      expect(setPlat.ok, isFalse);
      expect(setPlat.error, 'unsupported_platform');
      expect(setPlat.style, LauncherIconStyle.dark);
      expect(channelCalls, 0);
    });
  });

  group('OemBackgroundService', () {
    test('resolveOemBrand и локальные подсказки по брендам', () {
      expect(resolveOemBrand('Xiaomi Redmi Note'), 'xiaomi');
      expect(resolveOemBrand('POCO F6'), 'xiaomi');
      expect(resolveOemBrand('HUAWEI P60'), 'huawei');
      expect(resolveOemBrand('HONOR Magic'), 'huawei');
      expect(resolveOemBrand('samsung SM-S918'), 'samsung');
      expect(resolveOemBrand('OnePlus 12'), 'oneplus');
      expect(resolveOemBrand('OPPO Find X'), 'oppo');
      expect(resolveOemBrand('realme GT'), 'oppo');
      expect(resolveOemBrand('vivo X100'), 'vivo');
      expect(resolveOemBrand('iQOO 12'), 'vivo');
      expect(resolveOemBrand('Google Pixel'), 'generic');
      expect(resolveOemBrand(null), 'generic');

      for (final brand in <String>[
        'xiaomi',
        'huawei',
        'samsung',
        'oneplus',
        'oppo',
        'vivo',
        'generic',
      ]) {
        final steps = buildOemHintsForBrand(brand);
        final ids = steps.map((step) => step.id).toList();
        expect(ids, <String>[
          'autostart',
          'battery_unrestricted',
          'recent_apps',
          'exact_alarms',
        ], reason: brand);
        expect(steps.every((step) => step.title.isNotEmpty), isTrue);
        expect(steps.every((step) => step.description.isNotEmpty), isTrue);
      }

      final local = buildLocalOemHints(brandRaw: 'Redmi Note 13');
      expect(local.brand, 'xiaomi');
      expect(local.brandRaw, 'Redmi Note 13');
      expect(local.exactAlarmsRecommended, isTrue);
      expect(local.steps, hasLength(4));
    });

    test('schedule: валидация 15..1440, аргументы и ошибки', () async {
      var invocations = 0;
      MethodCall? captured;
      var nextResult = true;
      mockChannel((call) async {
        invocations++;
        captured = call;
        if (call.method == 'scheduleOemBackground') {
          return nextResult;
        }
        return null;
      });

      final service = OemBackgroundService(androidOverride: true);
      final tooShort = await service.schedule(intervalMinutes: 14);
      expect(tooShort.scheduled, isFalse);
      expect(tooShort.reason, 'invalid_interval');
      final tooLong = await service.schedule(intervalMinutes: 1441);
      expect(tooLong.scheduled, isFalse);
      expect(tooLong.reason, 'invalid_interval');
      expect(invocations, 0);

      final ok = await service.schedule(
        intervalMinutes: 30,
        requireCharging: true,
        requireUnmetered: true,
      );
      expect(ok.ok, isTrue);
      expect(captured?.method, 'scheduleOemBackground');
      final args = Map<String, dynamic>.from(captured?.arguments as Map);
      expect(args['intervalMinutes'], 30);
      expect(args['requireCharging'], isTrue);
      expect(args['requireUnmetered'], isTrue);
      expect(args['requireNetwork'], isFalse);

      // Границы диапазона допустимы.
      expect((await service.schedule(intervalMinutes: 15)).scheduled, isTrue);
      expect((await service.schedule(intervalMinutes: 1440)).scheduled, isTrue);

      nextResult = false;
      final rejected = await service.schedule(intervalMinutes: 60);
      expect(rejected.scheduled, isFalse);
      expect(rejected.reason, 'rejected');

      mockChannel((call) async {
        throw PlatformException(code: 'INVALID_ARGUMENT');
      });
      final platformError = await service.schedule(intervalMinutes: 60);
      expect(platformError.reason, 'platform_error:INVALID_ARGUMENT');

      clearMockChannel();
      final missing = await service.schedule(intervalMinutes: 60);
      expect(missing.reason, 'missing_plugin');

      final notAndroid = OemBackgroundService(androidOverride: false);
      final unsupported = await notAndroid.schedule(intervalMinutes: 60);
      expect(unsupported.reason, 'unsupported_platform');
    });

    test('cancel, getStatus и настройки', () async {
      final methods = <String>[];
      mockChannel((call) async {
        methods.add(call.method);
        switch (call.method) {
          case 'cancelOemBackground':
            return true;
          case 'getOemBackgroundStatus':
            return <String, dynamic>{
              'scheduled': true,
              'intervalMinutes': 45,
              'requireCharging': true,
              'requireUnmetered': false,
              'requireNetwork': true,
              'lastRunMs': 1700000000000,
              'lastScheduleMs': 1699999000000,
              'jobId': 48730,
            };
          case 'openOemAutostartSettings':
          case 'openBatteryOptimizationSettings':
          case 'requestIgnoreBatteryOptimization':
            return true;
          default:
            return null;
        }
      });

      final service = OemBackgroundService(androidOverride: true);
      expect(await service.cancel(), isTrue);
      final status = await service.getStatus();
      expect(status, isNotNull);
      expect(status!.scheduled, isTrue);
      expect(status.intervalMinutes, 45);
      expect(status.requireCharging, isTrue);
      expect(status.requireUnmetered, isFalse);
      expect(status.requireNetwork, isTrue);
      expect(status.jobId, 48730);
      expect(status.lastRun, isNotNull);
      expect(status.lastSchedule, isNotNull);

      expect(await service.openOemAutostartSettings(), isTrue);
      expect(await service.openBatteryOptimizationSettings(), isTrue);
      expect(await service.requestIgnoreBatteryOptimization(), isTrue);
      expect(methods, <String>[
        'cancelOemBackground',
        'getOemBackgroundStatus',
        'openOemAutostartSettings',
        'openBatteryOptimizationSettings',
        'requestIgnoreBatteryOptimization',
      ]);

      mockChannel((call) async {
        throw PlatformException(code: 'ERR');
      });
      expect(await service.cancel(), isFalse);
      expect(await service.getStatus(), isNull);
      expect(await service.openOemAutostartSettings(), isFalse);
      expect(await service.openBatteryOptimizationSettings(), isFalse);
      expect(await service.requestIgnoreBatteryOptimization(), isFalse);

      clearMockChannel();
      expect(await service.cancel(), isFalse);
      expect(await service.getStatus(), isNull);

      final notAndroid = OemBackgroundService(androidOverride: false);
      expect(await notAndroid.cancel(), isFalse);
      expect(await notAndroid.getStatus(), isNull);
      expect(await notAndroid.openOemAutostartSettings(), isFalse);
      expect(await notAndroid.openBatteryOptimizationSettings(), isFalse);
      expect(await notAndroid.requestIgnoreBatteryOptimization(), isFalse);
    });

    test('getHints: нативный ответ и fallback через brandProvider', () async {
      mockChannel((call) async {
        if (call.method == 'getOemBackgroundHints') {
          return <String, dynamic>{
            'brand': 'samsung',
            'brandRaw': 'samsung',
            'manufacturer': 'samsung',
            'model': 'SM-S918',
            'exactAlarmsRecommended': true,
            'steps': <Map<String, String>>[
              <String, String>{
                'id': 'autostart',
                'title': 'Автозапуск и сон приложений',
                'description': 'Настройки → Обслуживание устройства',
              },
              <String, String>{
                'id': 'battery_unrestricted',
                'title': 'Батарея без ограничений',
                'description': 'Без ограничений',
              },
            ],
          };
        }
        return null;
      });

      final service = OemBackgroundService(androidOverride: true);
      final nativeHints = await service.getHints();
      expect(nativeHints.brand, 'samsung');
      expect(nativeHints.model, 'SM-S918');
      expect(nativeHints.steps, hasLength(2));
      expect(nativeHints.steps.first.id, 'autostart');

      // Нативный канал недоступен — используются инъектированные подсказки.
      clearMockChannel();
      final fallbackService = OemBackgroundService(
        androidOverride: true,
        brandProvider: () async => 'Xiaomi Redmi',
      );
      final fallback = await fallbackService.getHints();
      expect(fallback.brand, 'xiaomi');
      expect(fallback.steps, hasLength(4));
      expect(fallback.steps.first.id, 'autostart');

      // Не-Android: канал не вызывается, но провайдер бренда работает.
      var invocations = 0;
      mockChannel((call) async {
        invocations++;
        return null;
      });
      final notAndroid = OemBackgroundService(
        androidOverride: false,
        brandProvider: () async => 'HUAWEI',
      );
      final local = await notAndroid.getHints();
      expect(local.brand, 'huawei');
      expect(local.steps, hasLength(4));
      expect(invocations, 0);

      final throwing = OemBackgroundService(
        androidOverride: false,
        brandProvider: () async => throw StateError('no brand'),
      );
      final generic = await throwing.getHints();
      expect(generic.brand, 'generic');
      expect(generic.steps, hasLength(4));
    });
  });

  group('PlatformV2Bridge', () {
    test('фасад создаёт компоненты и shared сбрасывается', () async {
      final bridge = PlatformV2Bridge(
        androidOverride: true,
        windowsOverride: false,
        brandProvider: () async => 'vivo',
      );
      expect(bridge.callForegroundService, isA<AndroidCallForegroundService>());
      expect(bridge.launcherIcon, isA<AndroidLauncherIcon>());
      expect(bridge.oemBackground, isA<OemBackgroundService>());
      expect(bridge.windowsPower.isAvailable, isFalse);
      final hints = await bridge.oemBackground.getHints();
      expect(hints.brand, 'vivo');
      final first = PlatformV2Bridge.shared;
      final second = PlatformV2Bridge.shared;
      expect(identical(first, second), isTrue);
      PlatformV2Bridge.resetSharedForTesting();
      expect(identical(PlatformV2Bridge.shared, first), isFalse);
    });
  });
}
