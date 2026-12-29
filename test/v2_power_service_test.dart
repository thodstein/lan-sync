import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/utils/native_bridge.dart';
import 'package:lan_sync/v2/power/power_management_service.dart';
import 'package:lan_sync/v2/power/power_models.dart';
import 'package:lan_sync/v2/power/power_schedule_engine.dart';

class _Stats {
  int queueDepth = 0;
  int trafficBytes = 0;
  int pendingDownloads = 0;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late FakePowerPlatformAdapter adapter;
  late _Stats stats;
  late DateTime now;
  late List<PowerUserPrompt> prompts;
  late List<PowerJournalEntry> streamingJournal;
  late int freezeCalls;
  late PowerServiceController controller;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    now = DateTime.utc(2026, 1, 15, 10);
    stats = _Stats();
    prompts = <PowerUserPrompt>[];
    streamingJournal = <PowerJournalEntry>[];
    freezeCalls = 0;
    adapter = FakePowerPlatformAdapter(clock: () => now);
    controller = PowerServiceController(
      db: db,
      adapter: adapter,
      clock: () => now,
      statsProvider: () async => PowerRuntimeStats(
        queueDepth: stats.queueDepth,
        trafficBytes: stats.trafficBytes,
        pendingDownloads: stats.pendingDownloads,
      ),
      onUserPrompt: prompts.add,
      freezeBackgroundTasks: () async {
        freezeCalls++;
      },
      onJournal: streamingJournal.add,
    );
  });

  tearDown(() async {
    await db.close();
  });

  group('PowerServiceController: CRUD расписаний', () {
    test('save/update/get/load/delete/watch и флаги KV', () async {
      final saved = await controller.saveSchedule(
        PowerScheduleSpec(
          id: 's1',
          name: 'Ночная',
          cronExpression: '0 3 * * *',
          activeDurationMinutes: 45,
          policy: PowerPolicy.fixedWindow,
          targetState: PowerTargetState.sleep,
        ),
      );
      expect(saved.createdAtMs, now.millisecondsSinceEpoch);
      expect(saved.updatedAtMs, now.millisecondsSinceEpoch);
      expect(saved.validate(), isEmpty);

      now = now.add(const Duration(minutes: 5));
      final updated = await controller.saveSchedule(
        saved.copyWith(name: 'Утренняя', policy: PowerPolicy.stayAwake),
      );
      expect(updated.createdAtMs, saved.createdAtMs);
      expect(updated.updatedAtMs, now.millisecondsSinceEpoch);
      expect(updated.name, 'Утренняя');
      expect(updated.policy, PowerPolicy.stayAwake);

      final loaded = await controller.loadSchedules();
      expect(loaded, hasLength(1));
      expect(loaded.single.name, 'Утренняя');

      final single = await controller.getSchedule('s1');
      expect(single?.id, 's1');
      expect(await controller.getSchedule('missing'), isNull);

      final watched = await controller.watchSchedules().first;
      expect(watched.single.id, 's1');

      await controller.setScheduleEnabled('s1', false);
      expect((await controller.getSchedule('s1'))?.enabled, isFalse);
      await controller.setScheduleEnabled('s1', true);
      expect((await controller.getSchedule('s1'))?.enabled, isTrue);

      await controller.markTriggered('s1', atMs: 123456);
      expect((await controller.getSchedule('s1'))?.lastTriggeredAtMs, 123456);

      await controller.deleteSchedule('s1');
      expect(await controller.loadSchedules(), isEmpty);
    });

    test('миграционная совместимость: старые/некорректные значения не ломают загрузку', () async {
      final legacyNow = now.millisecondsSinceEpoch;
      await db
          .into(db.powerSchedules)
          .insert(
            PowerSchedulesCompanion.insert(
              id: 'legacy',
              name: const Value(''),
              cronExpression: const Value('0 1 * * *'),
              activeDurationMinutes: const Value(999),
              policy: const Value('OLD_POLICY'),
              targetState: const Value('OLD_TARGET'),
              createdAtMs: Value(legacyNow),
              updatedAtMs: Value(legacyNow),
            ),
          );
      await db
          .into(db.powerSchedules)
          .insert(
            PowerSchedulesCompanion.insert(
              id: 'broken',
              name: const Value('Broken'),
              activeDurationMinutes: const Value(30),
              createdAtMs: Value(legacyNow),
              updatedAtMs: Value(legacyNow),
            ),
          );

      final loaded = await controller.loadSchedules();
      expect(loaded, hasLength(1));
      final spec = loaded.single;
      expect(spec.id, 'legacy');
      expect(spec.name, 'legacy');
      expect(spec.activeDurationMinutes, 960);
      expect(spec.policy, PowerPolicy.smartSyncWithCap);
      expect(spec.targetState, PowerTargetState.hibernate);
      expect(spec.validate(), isEmpty);
      expect(
        controller.journal.any((entry) => entry.type == 'schedule_skipped'),
        isTrue,
      );
    });
  });

  group('PowerServiceController: профили и KV', () {
    test('сохранение/загрузка профилей и повреждённый KV', () async {
      expect(await controller.isSetupDone(), isFalse);
      expect(await controller.isServiceInstalled(), isFalse);

      final custom = PowerProfilesConfig(
        activeProfile: PowerProfile.trip,
        settings: <PowerProfile, PowerProfileSettings>{
          PowerProfile.trip: const PowerProfileSettings(
            profile: PowerProfile.trip,
            maxActiveDurationMinutes: 20,
            batteryGuardPercent: 35,
            defaultPolicyOverride: PowerPolicy.fixedWindow,
            allowRtcWake: false,
          ),
        },
      );
      await controller.saveProfiles(custom);
      final loaded = await controller.loadProfiles();
      expect(loaded.activeProfile, PowerProfile.trip);
      expect(
        loaded.effectiveFor(PowerProfile.trip).maxActiveDurationMinutes,
        20,
      );
      expect(await db.getKv(KvKeys.v2PowerActiveProfile), 'trip');
      expect(await db.getKv(KvKeys.v2PowerProfiles), contains('"version":1'));

      final effective = await controller.currentProfileSettings();
      expect(effective.batteryGuardPercent, 35);

      await controller.setActiveProfile(PowerProfile.home);
      expect(
        (await controller.loadProfiles()).activeProfile,
        PowerProfile.home,
      );

      await db.setKv(KvKeys.v2PowerProfiles, '{broken json');
      final fallback = await controller.loadProfiles();
      expect(fallback.activeProfile, PowerProfile.home);
      expect(
        fallback.effectiveFor(PowerProfile.home).maxActiveDurationMinutes,
        480,
      );

      final invalid = PowerProfilesConfig(
        settings: const <PowerProfile, PowerProfileSettings>{
          PowerProfile.home: PowerProfileSettings(
            profile: PowerProfile.home,
            maxActiveDurationMinutes: 2,
            batteryGuardPercent: 20,
          ),
        },
      );
      await expectLater(
        controller.saveProfiles(invalid),
        throwsFormatException,
      );
    });
  });

  group('OneClickPowerSetup', () {
    test('требует подтверждения пользователя', () async {
      final report = await controller.runOneClickSetup(consentGranted: false);
      expect(report.ok, isFalse);
      expect(report.alreadyConfigured, isFalse);
      expect(report.steps.first.id, 'consent');
      expect(report.steps.first.status, 'failed');
      expect(
        adapter.calls.where((call) => call == 'installAndStartService'),
        isEmpty,
      );
      expect(adapter.calls.where((call) => call == 'enableHibernate'), isEmpty);
      expect(
        adapter.calls.where((call) => call == 'configureRtcWake'),
        isEmpty,
      );
      expect(await controller.isSetupDone(), isFalse);
      expect(await controller.isServiceInstalled(), isFalse);
    });

    test('пошаговый сетап идемпотентен и сохраняет KV-флаги', () async {
      final wakeAt = now.add(const Duration(hours: 2)).millisecondsSinceEpoch;
      final first = await controller.runOneClickSetup(
        consentGranted: true,
        nextWakeAtMs: wakeAt,
      );
      expect(first.ok, isTrue);
      expect(first.alreadyConfigured, isFalse);
      expect(
        first.steps.map((step) => step.id),
        containsAll(<String>[
          'consent',
          'diagnostics',
          'service',
          'hibernate',
          'rtc_wake',
          'wake_task',
        ]),
      );
      expect(first.steps.every((step) => step.ok), isTrue);
      expect(first.diagnostics.serviceInstalled, isTrue);
      expect(first.diagnostics.serviceRunning, isTrue);
      expect(first.diagnostics.hibernateEnabled, isTrue);
      expect(first.diagnostics.rtcWakeConfigured, isTrue);
      expect(first.diagnostics.wakeTaskName, 'LanSyncPowerService');
      expect(first.diagnostics.wakeTaskAtMs, wakeAt);
      expect(adapter.wakeTasks.single.wakeAtMs, wakeAt);
      expect(await controller.isSetupDone(), isTrue);
      expect(await controller.isServiceInstalled(), isTrue);
      expect(
        controller.journal.where((entry) => entry.type == 'setup_ok'),
        isNotEmpty,
      );
      expect(streamingJournal, isNotEmpty);

      int countCalls(String method) =>
          adapter.calls.where((call) => call == method).length;
      final installCalls = countCalls('installAndStartService');
      final hibernateCalls = countCalls('enableHibernate');
      final rtcCalls = countCalls('configureRtcWake');
      final taskCalls = countCalls('registerWakeTask');

      final second = await controller.runOneClickSetup(
        consentGranted: true,
        nextWakeAtMs: wakeAt,
      );
      expect(second.ok, isTrue);
      expect(second.alreadyConfigured, isTrue);
      expect(
        second.steps.firstWhere((s) => s.id == 'hibernate').status,
        'already',
      );
      expect(
        second.steps.firstWhere((s) => s.id == 'rtc_wake').status,
        'already',
      );
      expect(
        second.steps.firstWhere((s) => s.id == 'wake_task').status,
        'already',
      );
      expect(countCalls('installAndStartService'), installCalls);
      expect(countCalls('enableHibernate'), hibernateCalls);
      expect(countCalls('configureRtcWake'), rtcCalls);
      expect(countCalls('registerWakeTask'), taskCalls);

      final forced = await controller.runOneClickSetup(
        consentGranted: true,
        nextWakeAtMs: wakeAt,
        force: true,
      );
      expect(forced.ok, isTrue);
      expect(forced.alreadyConfigured, isFalse);
      expect(countCalls('installAndStartService'), installCalls + 1);
      expect(countCalls('enableHibernate'), hibernateCalls + 1);
      expect(countCalls('configureRtcWake'), rtcCalls + 1);
      expect(countCalls('registerWakeTask'), taskCalls + 1);
    });

    test('ошибка шага попадает в отчёт, остальные шаги выполняются', () async {
      adapter.failHibernate = true;
      final report = await controller.runOneClickSetup(
        consentGranted: true,
        nextWakeAtMs: now.millisecondsSinceEpoch + 3600000,
      );
      expect(report.ok, isFalse);
      final hibernateStep = report.steps.firstWhere((s) => s.id == 'hibernate');
      expect(hibernateStep.status, 'failed');
      expect(hibernateStep.message, contains('hibernate'));
      expect(report.steps.firstWhere((s) => s.id == 'rtc_wake').status, 'ok');
      expect(report.steps.firstWhere((s) => s.id == 'wake_task').status, 'ok');
      expect(await controller.isSetupDone(), isFalse);
      expect(adapter.calls.contains('enableHibernate'), isTrue);
    });

    test(
      'OmniCore-режим: адаптер к PowerHost без установки второй службы',
      () async {
        final hostAdapter = FakePowerPlatformAdapter(isHostManaged: true);
        final setup = OneClickPowerSetup(
          adapter: hostAdapter,
          clock: () => now,
        );
        final report = await setup.run(
          consentGranted: true,
          nextWakeAtMs: now.millisecondsSinceEpoch + 600000,
        );
        final serviceStep = report.steps.firstWhere((s) => s.id == 'service');
        expect(serviceStep.status, 'already');
        expect(serviceStep.message, contains('OmniCore PowerHost'));
        expect(serviceStep.message, contains('не устанавливается'));
        expect(hostAdapter.calls.contains('installAndStartService'), isTrue);
      },
    );
  });

  group('PowerServiceController: тик и применение решений', () {
    test('полный цикл: таймер пробуждения, wake, подтверждение, продление, shutdown', () async {
      final target = now.add(const Duration(minutes: 10));
      await controller.saveSchedule(
        PowerScheduleSpec(
          id: 's1',
          name: 'Синхронизация',
          oneTimeAtMs: target.millisecondsSinceEpoch,
          activeDurationMinutes: 30,
        ),
      );
      stats.queueDepth = 1;

      final before = await controller.tick(now);
      expect(before.kind, PowerDecisionKind.none);
      expect(before.deadline, target);
      expect(adapter.wakeTimers, hasLength(1));
      expect(adapter.wakeTimers.single.wakeAtMs, target.millisecondsSinceEpoch);
      expect(adapter.wakeTimers.single.wakeToRun, isTrue);
      expect(
        controller.journal.any((entry) => entry.type == 'wake_timer'),
        isTrue,
      );

      final wake = await controller.tick(target);
      expect(wake.kind, PowerDecisionKind.wake);
      expect(wake.silentWake, isTrue);
      expect(wake.allowDisplay, isFalse);
      expect(adapter.executionStates.last.systemRequired, isTrue);
      expect(adapter.executionStates.last.displayRequired, isFalse);
      expect(adapter.executionStates.last.continuous, isTrue);
      expect(
        (await controller.getSchedule('s1'))?.lastTriggeredAtMs,
        target.millisecondsSinceEpoch,
      );

      final active = await controller.tick(
        target.add(const Duration(minutes: 10)),
      );
      expect(active.kind, PowerDecisionKind.keepAwake);
      expect(active.reason, contains('трафик'));

      final confirm = await controller.tick(
        target.add(const Duration(minutes: 29, seconds: 30)),
      );
      expect(confirm.kind, PowerDecisionKind.requestConfirmation);
      expect(prompts, hasLength(1));
      expect(prompts.single.scheduleId, 's1');
      expect(prompts.single.options, <String>['cancel', 'extend_30']);
      expect(prompts.single.reason, contains('продлить'));

      final extendAt = target.add(const Duration(minutes: 29, seconds: 40));
      final extended = await controller.extendActiveWindow(
        minutes: 30,
        nowOverride: extendAt,
      );
      expect(extended?.kind, PowerDecisionKind.extend);
      expect(extended?.deadline, extendAt.add(const Duration(minutes: 30)));

      final afterExtend = await controller.tick(
        target.add(const Duration(minutes: 50)),
      );
      expect(afterExtend.kind, PowerDecisionKind.keepAwake);

      now = extendAt.add(const Duration(minutes: 30, seconds: 1));
      final shutdown = await controller.tick(now);
      expect(shutdown.kind, PowerDecisionKind.shutdown);
      expect(shutdown.targetState, PowerTargetState.hibernate);
      expect(adapter.transitions, hasLength(1));
      expect(
        adapter.transitions.single.action,
        PowerTransitionAction.hibernate,
      );
      expect(adapter.executionStates.last.systemRequired, isFalse);
      expect(adapter.executionStates.last.displayRequired, isFalse);
      expect(adapter.executionStates.last.continuous, isFalse);
      expect(
        controller.journal.any((entry) => entry.type == 'transition:hibernate'),
        isTrue,
      );
      // Журнал без секретов.
      for (final entry in controller.journal) {
        expect(entry.message, isNot(contains('password')));
      }
    });

    test('BatteryGuard: заморозка фоновых задач и принудительный S4', () async {
      final target = now;
      await controller.saveSchedule(
        PowerScheduleSpec(
          id: 'b1',
          name: 'Батарея',
          oneTimeAtMs: target.millisecondsSinceEpoch,
        ),
      );
      stats.queueDepth = 3;
      adapter.setStatus(
        PowerPlatformStatus(
          batteryPercent: 15,
          onAcPower: false,
          lastInputAtMs: null,
          activeConsoleSessionId: 1,
          nowMs: now.millisecondsSinceEpoch,
        ),
      );
      final decision = await controller.tick(now);
      expect(decision.kind, PowerDecisionKind.shutdown);
      expect(decision.freezeTasks, isTrue);
      expect(decision.targetState, PowerTargetState.hibernate);
      expect(decision.notifyUser, isTrue);
      expect(freezeCalls, 1);
      expect(adapter.transitions, hasLength(1));
      expect(
        adapter.transitions.single.action,
        PowerTransitionAction.hibernate,
      );
      expect(
        controller.journal.any((entry) => entry.type == 'battery_freeze'),
        isTrue,
      );

      now = now.add(const Duration(minutes: 1));
      final again = await controller.tick(now);
      expect(again.kind, PowerDecisionKind.none);
      expect(adapter.transitions, hasLength(1));
      expect(freezeCalls, 1);
    });

    test('энергопрофиль переопределяет политику, потолок и RTC wake', () async {
      await controller.saveProfiles(
        PowerProfilesConfig(
          activeProfile: PowerProfile.trip,
          settings: <PowerProfile, PowerProfileSettings>{
            PowerProfile.trip: const PowerProfileSettings(
              profile: PowerProfile.trip,
              maxActiveDurationMinutes: 10,
              batteryGuardPercent: 25,
              defaultPolicyOverride: PowerPolicy.fixedWindow,
              allowRtcWake: false,
            ),
          },
        ),
      );
      final future = now.add(const Duration(hours: 1));
      await controller.saveSchedule(
        PowerScheduleSpec(
          id: 'future',
          name: 'Будущее',
          oneTimeAtMs: future.millisecondsSinceEpoch,
        ),
      );
      final idle = await controller.tick(now);
      expect(idle.kind, PowerDecisionKind.none);
      expect(adapter.wakeTimers, isEmpty);
      expect(
        controller.journal.any((entry) => entry.type == 'wake_timer_skipped'),
        isTrue,
      );

      await controller.saveSchedule(
        PowerScheduleSpec(
          id: 'p1',
          name: 'Профиль',
          oneTimeAtMs: now.millisecondsSinceEpoch,
          activeDurationMinutes: 60,
          policy: PowerPolicy.smartSyncWithCap,
        ),
      );
      stats.queueDepth = 0;
      final wake = await controller.tick(now);
      expect(wake.kind, PowerDecisionKind.wake);
      expect(wake.reason, contains('FIXED_WINDOW'));
      expect(wake.deadline, now.add(const Duration(minutes: 10)));
      expect(wake.rtcWakeAllowed, isFalse);

      now = now.add(const Duration(minutes: 10));
      final shutdown = await controller.tick(now);
      expect(shutdown.kind, PowerDecisionKind.shutdown);
      expect(adapter.transitions.last.action, PowerTransitionAction.hibernate);
    });

    test('cancelActiveAutoShutdown удерживает сессию активной', () async {
      await controller.saveSchedule(
        PowerScheduleSpec(
          id: 'c1',
          name: 'Отмена',
          oneTimeAtMs: now.millisecondsSinceEpoch,
          activeDurationMinutes: 10,
        ),
      );
      stats.queueDepth = 1;
      await controller.tick(now);
      final cancelled = await controller.cancelActiveAutoShutdown(
        nowOverride: now.add(const Duration(minutes: 9, seconds: 40)),
      );
      expect(cancelled?.kind, PowerDecisionKind.cancel);
      final later = await controller.tick(now.add(const Duration(minutes: 20)));
      expect(later.kind, PowerDecisionKind.keepAwake);
      expect(adapter.transitions, isEmpty);
    });

    test('ошибка статуса питания не роняет тик', () async {
      adapter.failStatus = true;
      final decision = await controller.tick(now);
      expect(decision.kind, PowerDecisionKind.none);
      expect(decision.reason, contains('недоступен'));
      expect(
        controller.journal.any((entry) => entry.type == 'status_error'),
        isTrue,
      );
    });
  });

  group('NativeBridgePowerAdapter', () {
    test('делегирует методы MethodChannel lan_sync/native', () async {
      const channel = MethodChannel('lan_sync/native');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        switch (call.method) {
          case 'powerGetPlatformRole':
            return <String, Object?>{
              'available': true,
              'role': 'LAPTOP',
              'roleCode': 2,
              'source': 'PowerDeterminePlatformRoleEx',
            };
          case 'powerGetStatus':
            return <String, Object?>{
              'available': true,
              'batteryPercent': 77,
              'acLineStatus': 0,
              'acOnline': false,
              'onBattery': true,
              'nowMs': 1000,
            };
          case 'powerGetLastInputMs':
            return <String, Object?>{
              'available': true,
              'idleMs': 500,
              'tickCountMs': 1500,
            };
          default:
            return true;
        }
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final originalRunner = NativeBridge.processRunner;
      final powercfgCalls = <List<String>>[];
      NativeBridge.processRunner = ProcessRunner(
        run: (executable, arguments) async {
          powercfgCalls.add(<String>[executable, ...arguments]);
          return ProcessResult(0, 0, '', '');
        },
      );
      addTearDown(() => NativeBridge.processRunner = originalRunner);

      final delegate = NativeBridgePowerAdapter(channel: channel);
      expect(delegate.isHostManaged, isFalse);

      final diagnostics = await delegate.getDiagnostics();
      expect(diagnostics.platformRole, 'LAPTOP');
      expect(diagnostics.acpiS0LowPowerIdle, isFalse);
      expect(diagnostics.acpiS4Supported, isFalse);
      expect(diagnostics.methodChannelAvailable, isTrue);

      final status = await delegate.getStatus();
      expect(status.batteryPercent, 77);
      expect(status.onAcPower, isFalse);
      expect(status.lastInputAtMs, 500);
      expect(status.nowMs, 1000);
      expect(calls.map((call) => call.method), contains('powerGetLastInputMs'));

      await delegate.setExecutionState(
        systemRequired: true,
        displayRequired: false,
        continuous: true,
      );
      final setStateCall = calls.lastWhere(
        (call) => call.method == 'powerSetThreadExecutionState',
      );
      expect(setStateCall.arguments, <String, Object?>{'flags': 0x80000001});

      await delegate.applyWakeTimer(
        wakeAtMs: DateTime.now().millisecondsSinceEpoch + 60000,
        wakeToRun: true,
      );
      final wakeCall = calls.lastWhere(
        (call) => call.method == 'powerApplyWakeTimer',
      );
      final wakeArgs = Map<String, Object?>.from(wakeCall.arguments as Map);
      expect(wakeArgs['delaySeconds'], inInclusiveRange(1, 61));
      expect(wakeArgs['wakeToRun'], isTrue);
      expect(wakeArgs['allowDisplay'], isFalse);

      await delegate.transition(
        PowerTransitionAction.hibernate,
        reason: 'test',
      );
      final transitionCall = calls.lastWhere(
        (call) => call.method == 'powerTransition',
      );
      expect(transitionCall.arguments, <String, Object?>{
        'state': 'hibernate',
        'confirmed': true,
        'reason': 'test',
        'timeoutSeconds': 0,
      });

      await delegate.installAndStartService();
      await delegate.registerWakeTask(
        taskName: 'LanSyncPowerService',
        wakeAtMs: 123456,
      );
      expect(
        calls.map((call) => call.method),
        containsAll(<String>[
          'powerInstallSession0Service',
          'powerRegisterWakeTask',
        ]),
      );
      final taskCall = calls.lastWhere(
        (call) => call.method == 'powerRegisterWakeTask',
      );
      expect(taskCall.arguments, <String, Object?>{
        'taskName': 'LanSyncPowerService',
        'wakeAtMs': 123456,
      });

      if (NativeBridge.isWindows) {
        await delegate.enableHibernate();
        await delegate.configureRtcWake();
        expect(powercfgCalls.first, <String>[
          'powercfg.exe',
          '/hibernate',
          'on',
        ]);
        expect(
          powercfgCalls.any(
            (call) => call.contains('RTCWAKE') && call.last == '1',
          ),
          isTrue,
        );
      }
    });

    test('отсутствие MethodChannel не роняет диагностику/статус', () async {
      const channel = MethodChannel('lan_sync/native_missing_test');
      final delegate = NativeBridgePowerAdapter(channel: channel);
      final diagnostics = await delegate.getDiagnostics();
      expect(diagnostics.methodChannelAvailable, isFalse);
      final status = await delegate.getStatus();
      expect(status.onAcPower, isTrue);
      expect(status.batteryPercent, isNull);
      await expectLater(
        delegate.setExecutionState(
          systemRequired: true,
          displayRequired: false,
          continuous: true,
        ),
        throwsStateError,
      );
    });
  });

  group('PowerScheduleEngine: дополнительная проверка nextRun', () {
    test('nextTriggerAmong по нескольким расписаниям', () {
      final base = DateTime.utc(2026, 1, 15, 10);
      final a = PowerScheduleSpec(
        id: 'a',
        name: 'A',
        cronExpression: '0 12 * * *',
        createdAtMs: base.millisecondsSinceEpoch,
      );
      final b = PowerScheduleSpec(
        id: 'b',
        name: 'B',
        intervalMinutes: 30,
        createdAtMs: base.millisecondsSinceEpoch,
      );
      expect(
        PowerScheduleEngine.nextTriggerAmong(<PowerScheduleSpec>[
          a,
          b,
        ], now: base),
        base.add(const Duration(minutes: 30)),
      );
    });
  });
}
