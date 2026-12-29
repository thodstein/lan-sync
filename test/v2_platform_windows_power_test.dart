import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/utils/native_bridge.dart';
import 'package:lan_sync/v2/platform/windows_power_bridge.dart';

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

  tearDown(clearMockChannel);

  group('WindowsPowerBridge: non-Windows', () {
    test('все методы недоступны без обращения к каналу', () async {
      var invocations = 0;
      mockChannel((call) async {
        invocations++;
        return null;
      });
      final bridge = WindowsPowerBridge(windowsOverride: false);
      expect(bridge.isAvailable, isFalse);
      expect(await bridge.getStatus(), isNull);
      expect(await bridge.getLastInputInfo(), isNull);
      expect(await bridge.getPlatformRole(), isNull);

      final state = await bridge.setThreadExecutionState();
      expect(state.ok, isFalse);
      expect(state.error, 'unsupported_platform');
      final transition = await bridge.transition(
        WindowsPowerTransition.sleep,
        confirmed: true,
      );
      expect(transition.ok, isFalse);
      expect(transition.error, 'unsupported_platform');
      final wake = await bridge.applyWakeTimer(const Duration(minutes: 5));
      expect(wake.ok, isFalse);
      expect(wake.error, 'unsupported_platform');
      final cancel = await bridge.cancelWakeTimer();
      expect(cancel.ok, isFalse);
      expect(cancel.error, 'unsupported_platform');
      expect(invocations, 0);
    });
  });

  group('WindowsPowerBridge: чтение состояния', () {
    test('getStatus разбирает карту и считает batteryFraction', () async {
      mockChannel((call) async {
        if (call.method == 'powerGetStatus') {
          return <String, dynamic>{
            'available': true,
            'acLineStatus': 0,
            'acOnline': false,
            'onBattery': true,
            'batteryFlag': 8,
            'batteryPresent': true,
            'charging': true,
            'low': false,
            'critical': false,
            'batteryPercent': 42,
            'batteryLifeSeconds': 3600,
            'batteryFullLifeSeconds': -1,
          };
        }
        return null;
      });

      final bridge = WindowsPowerBridge(windowsOverride: true);
      expect(bridge.isAvailable, isTrue);
      final status = await bridge.getStatus();
      expect(status, isNotNull);
      expect(status!.acOnline, isFalse);
      expect(status.onBattery, isTrue);
      expect(status.batteryPresent, isTrue);
      expect(status.charging, isTrue);
      expect(status.low, isFalse);
      expect(status.critical, isFalse);
      expect(status.batteryPercent, 42);
      expect(status.batteryFraction, closeTo(0.42, 1e-9));
      expect(status.batteryLifeSeconds, 3600);
      expect(status.batteryFullLifeSeconds, -1);
      expect(status.acLineStatus, 0);
      expect(status.batteryFlag, 8);
    });

    test('getStatus: неизвестный процент и ошибки', () async {
      mockChannel((call) async {
        if (call.method == 'powerGetStatus') {
          return <String, dynamic>{
            'acOnline': true,
            'onBattery': false,
            'batteryPercent': -1,
            'batteryLifeSeconds': -1,
          };
        }
        return null;
      });
      final bridge = WindowsPowerBridge(windowsOverride: true);
      final status = await bridge.getStatus();
      expect(status, isNotNull);
      expect(status!.batteryFraction, isNull);
      expect(status.batteryLifeSeconds, -1);

      mockChannel((call) async {
        throw PlatformException(code: 'POWER_STATUS_ERROR');
      });
      expect(await bridge.getStatus(), isNull);

      mockChannel((call) async => 'bad');
      expect(await bridge.getStatus(), isNull);

      clearMockChannel();
      expect(await bridge.getStatus(), isNull);
    });

    test('getLastInputInfo и getPlatformRole', () async {
      var calls = 0;
      mockChannel((call) async {
        calls++;
        switch (call.method) {
          case 'powerGetLastInputMs':
            return <String, dynamic>{
              'available': true,
              'idleMs': 12345,
              'tickCountMs': 99999,
              'lastInputTick': 87654,
            };
          case 'powerGetPlatformRole':
            return <String, dynamic>{
              'available': true,
              'role': 'desktop',
              'roleCode': 1,
              'source': 'ex_v2',
            };
          default:
            return null;
        }
      });

      final bridge = WindowsPowerBridge(windowsOverride: true);
      final input = await bridge.getLastInputInfo();
      expect(input, isNotNull);
      expect(input!.idleMs, 12345);
      expect(input.tickCountMs, 99999);
      expect(input.lastInputTick, 87654);

      final role = await bridge.getPlatformRole();
      expect(role, isNotNull);
      expect(role!.role, WindowsPlatformRole.desktop);
      expect(role.roleCode, 1);
      expect(role.source, 'ex_v2');
      expect(calls, 2);

      // Числовой ответ idleMs допустим; неизвестная роль → unknown.
      mockChannel((call) async {
        if (call.method == 'powerGetLastInputMs') return 500;
        if (call.method == 'powerGetPlatformRole') {
          return <String, dynamic>{'role': 'quantum', 'roleCode': 99};
        }
        return null;
      });
      final numericInput = await bridge.getLastInputInfo();
      expect(numericInput, isNotNull);
      expect(numericInput!.idleMs, 500);
      final unknownRole = await bridge.getPlatformRole();
      expect(unknownRole!.role, WindowsPlatformRole.unknown);

      mockChannel((call) async {
        throw PlatformException(code: 'LAST_INPUT_ERROR');
      });
      expect(await bridge.getLastInputInfo(), isNull);
      expect(await bridge.getPlatformRole(), isNull);
    });
  });

  group('WindowsPowerBridge: действия', () {
    test('setThreadExecutionState: тихий wake, валидация и ошибки', () async {
      MethodCall? captured;
      mockChannel((call) async {
        captured = call;
        if (call.method == 'powerSetThreadExecutionState') {
          return <String, dynamic>{
            'applied': true,
            'flags': kQuietWakeExecutionState,
            'previousState': 0x80000000,
          };
        }
        return null;
      });

      final bridge = WindowsPowerBridge(windowsOverride: true);
      final quiet = await bridge.beginQuietWake();
      expect(quiet.ok, isTrue);
      expect(captured?.method, 'powerSetThreadExecutionState');
      var args = Map<String, dynamic>.from(captured?.arguments as Map);
      expect(
        args['flags'],
        kThreadExecutionStateContinuous | kThreadExecutionStateSystemRequired,
      );
      // ES_DISPLAY_REQUIRED не должен выставляться для тихого wake.
      expect((args['flags'] as int) & kThreadExecutionStateDisplayRequired, 0);
      expect(quiet.flags, kQuietWakeExecutionState);
      expect(quiet.previousState, 0x80000000);

      final allow = await bridge.allowSleep();
      expect(allow.ok, isTrue);
      args = Map<String, dynamic>.from(captured?.arguments as Map);
      expect(args['flags'], kAllowSleepExecutionState);

      // Недопустимый бит и away-mode без continuous — отказ без вызова канала.
      final callsBefore = captured;
      final invalid = await bridge.setThreadExecutionState(flags: 0x8);
      expect(invalid.ok, isFalse);
      expect(invalid.error, 'invalid_flags');
      final away = await bridge.setThreadExecutionState(
        flags: kThreadExecutionStateAwayModeRequired,
      );
      expect(away.ok, isFalse);
      expect(away.error, 'invalid_flags');
      expect(captured, callsBefore);

      // flags=0 → отпускаем удержание (нативно ES_CONTINUOUS).
      mockChannel((call) async {
        captured = call;
        return <String, dynamic>{
          'applied': true,
          'flags': kThreadExecutionStateContinuous,
          'previousState': 0x80000001,
        };
      });
      final release = await bridge.setThreadExecutionState(flags: 0);
      expect(release.ok, isTrue);
      args = Map<String, dynamic>.from(captured?.arguments as Map);
      expect(args['flags'], 0);

      mockChannel((call) async {
        throw PlatformException(code: 'EXECUTION_STATE_ERROR');
      });
      final platformError = await bridge.setThreadExecutionState();
      expect(platformError.ok, isFalse);
      expect(platformError.error, 'EXECUTION_STATE_ERROR');

      mockChannel((call) async => 'bad');
      final bad = await bridge.setThreadExecutionState();
      expect(bad.ok, isFalse);
      expect(bad.error, 'invalid_response');

      clearMockChannel();
      final missing = await bridge.setThreadExecutionState();
      expect(missing.ok, isFalse);
      expect(missing.error, 'missing_plugin');
    });

    test('transition: подтверждение, аргументы, ошибки привилегий', () async {
      MethodCall? captured;
      mockChannel((call) async {
        captured = call;
        if (call.method == 'powerTransition') {
          return <String, dynamic>{
            'initiated': true,
            'state': 'hibernate',
            'privilegeEnabled': true,
          };
        }
        return null;
      });

      final bridge = WindowsPowerBridge(windowsOverride: true);

      // Без подтверждения нативный вызов не выполняется.
      final unconfirmed = await bridge.transition(
        WindowsPowerTransition.hibernate,
      );
      expect(unconfirmed.ok, isFalse);
      expect(unconfirmed.error, 'confirmation_required');
      expect(captured, isNull);

      final invalidTimeout = await bridge.transition(
        WindowsPowerTransition.shutdown,
        confirmed: true,
        timeoutSeconds: 301,
      );
      expect(invalidTimeout.ok, isFalse);
      expect(invalidTimeout.error, 'invalid_timeout');
      expect(captured, isNull);

      final ok = await bridge.transition(
        WindowsPowerTransition.hibernate,
        confirmed: true,
        timeoutSeconds: 30,
      );
      expect(ok.ok, isTrue);
      expect(ok.target, WindowsPowerTransition.hibernate);
      expect(ok.privilegeEnabled, isTrue);
      expect(captured?.method, 'powerTransition');
      final args = Map<String, dynamic>.from(captured?.arguments as Map);
      expect(args['state'], 'hibernate');
      expect(args['confirmed'], isTrue);
      expect(args['timeoutSeconds'], 30);

      expect(WindowsPowerTransition.sleep.wireName, 'sleep');
      expect(WindowsPowerTransition.shutdown.wireName, 'shutdown');

      mockChannel((call) async {
        throw PlatformException(code: 'PRIVILEGE_REQUIRED');
      });
      final denied = await bridge.transition(
        WindowsPowerTransition.shutdown,
        confirmed: true,
      );
      expect(denied.ok, isFalse);
      expect(denied.error, 'PRIVILEGE_REQUIRED');
      expect(denied.target, WindowsPowerTransition.shutdown);

      clearMockChannel();
      final missing = await bridge.transition(
        WindowsPowerTransition.sleep,
        confirmed: true,
      );
      expect(missing.ok, isFalse);
      expect(missing.error, 'missing_plugin');

      mockChannel((call) async => <String, dynamic>{'initiated': false});
      final bad = await bridge.transition(
        WindowsPowerTransition.sleep,
        confirmed: true,
      );
      expect(bad.ok, isFalse);
      expect(bad.error, 'invalid_response');
    });

    test('wake timer: установка, отмена, валидация и ошибки', () async {
      MethodCall? captured;
      mockChannel((call) async {
        captured = call;
        if (call.method == 'powerApplyWakeTimer') {
          return <String, dynamic>{
            'scheduled': true,
            'delaySeconds': 300,
            'active': true,
            'method': 'waitable_timer',
            'rtcWakeConfigured': false,
            'note': 'SetWaitableTimer(fResume=TRUE)',
          };
        }
        if (call.method == 'powerCancelWakeTimer') {
          return <String, dynamic>{'cancelled': true, 'hadActiveTimer': true};
        }
        return null;
      });

      final bridge = WindowsPowerBridge(windowsOverride: true);
      final scheduled = await bridge.applyWakeTimer(const Duration(minutes: 5));
      expect(scheduled.ok, isTrue);
      expect(scheduled.scheduled, isTrue);
      expect(scheduled.active, isTrue);
      expect(scheduled.delaySeconds, 300);
      expect(scheduled.method, 'waitable_timer');
      expect(scheduled.rtcWakeConfigured, isFalse);
      expect(scheduled.note, isNotNull);
      expect(captured?.method, 'powerApplyWakeTimer');
      var args = Map<String, dynamic>.from(captured?.arguments as Map);
      expect(args['delaySeconds'], 300);

      // Валидация диапазона 1 c .. 7 суток — без вызова канала.
      final zero = await bridge.applyWakeTimer(Duration.zero);
      expect(zero.ok, isFalse);
      expect(zero.error, 'invalid_delay');
      final tooLong = await bridge.applyWakeTimer(
        const Duration(seconds: kMaxWakeTimerSeconds + 1),
      );
      expect(tooLong.ok, isFalse);
      expect(tooLong.error, 'invalid_delay');
      expect(captured?.method, 'powerApplyWakeTimer');

      final cancelled = await bridge.cancelWakeTimer();
      expect(cancelled.ok, isTrue);
      expect(cancelled.cancelled, isTrue);
      expect(cancelled.scheduled, isFalse);
      expect(cancelled.active, isFalse);
      expect(cancelled.hadActiveTimer, isTrue);

      mockChannel((call) async {
        throw PlatformException(code: 'WAKE_TIMER_ERROR');
      });
      final failed = await bridge.applyWakeTimer(const Duration(seconds: 60));
      expect(failed.ok, isFalse);
      expect(failed.error, 'WAKE_TIMER_ERROR');
      final failedCancel = await bridge.cancelWakeTimer();
      expect(failedCancel.ok, isFalse);
      expect(failedCancel.error, 'WAKE_TIMER_ERROR');

      clearMockChannel();
      final missing = await bridge.applyWakeTimer(const Duration(seconds: 60));
      expect(missing.ok, isFalse);
      expect(missing.error, 'missing_plugin');

      mockChannel((call) async => 'bad');
      final bad = await bridge.applyWakeTimer(const Duration(seconds: 60));
      expect(bad.ok, isFalse);
      expect(bad.error, 'invalid_response');
      final badCancel = await bridge.cancelWakeTimer();
      expect(badCancel.ok, isFalse);
      expect(badCancel.error, 'invalid_response');
    });
  });
}
