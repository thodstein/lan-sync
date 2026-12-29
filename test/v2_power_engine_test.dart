import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/v2/power/power_models.dart';
import 'package:lan_sync/v2/power/power_schedule_engine.dart';

void main() {
  final base = DateTime.utc(2026, 1, 15, 10);

  PowerScheduleSpec schedule({
    String id = 'sched',
    String name = 'Ночная синхронизация',
    String? cron,
    int? intervalMinutes,
    int? oneTimeAtMs,
    int activeDurationMinutes = 30,
    PowerPolicy policy = PowerPolicy.smartSyncWithCap,
    PowerTargetState targetState = PowerTargetState.hibernate,
    bool enabled = true,
    int createdAtMs = 0,
    int? lastTriggeredAtMs,
  }) {
    return PowerScheduleSpec(
      id: id,
      name: name,
      cronExpression: cron,
      intervalMinutes: intervalMinutes,
      oneTimeAtMs: oneTimeAtMs,
      activeDurationMinutes: activeDurationMinutes,
      policy: policy,
      targetState: targetState,
      enabled: enabled,
      createdAtMs: createdAtMs,
      lastTriggeredAtMs: lastTriggeredAtMs,
    );
  }

  PowerStateSnapshot snapshot(
    DateTime now, {
    int? battery = 90,
    bool onAc = true,
    bool activeInput = false,
    DateTime? lastInputAt,
    int queueDepth = 1,
    int trafficBytes = 0,
    int pendingDownloads = 0,
  }) {
    return PowerStateSnapshot(
      now: now,
      batteryPercent: battery,
      onAcPower: onAc,
      activeUserInput: activeInput,
      lastUserInputAt: lastInputAt,
      queueDepth: queueDepth,
      trafficBytes: trafficBytes,
      pendingDownloads: pendingDownloads,
    );
  }

  group('CronSchedule', () {
    test('поддерживает *, списки, диапазоны и шаги', () {
      final cron = CronSchedule.parse('*/15 9-17 * * 1-5');
      expect(cron.minutes, <int>{0, 15, 30, 45});
      expect(cron.hours.length, 9);
      expect(cron.hours.first, 9);
      expect(cron.hours.last, 17);
      expect(cron.daysOfWeek, <int>{1, 2, 3, 4, 5});
      expect(cron.matches(DateTime.utc(2026, 1, 19, 10, 30)), isTrue);
      expect(cron.matches(DateTime.utc(2026, 1, 19, 10, 31)), isFalse);
      expect(cron.matches(DateTime.utc(2026, 1, 17, 10, 30)), isFalse);

      final list = CronSchedule.parse('1,3,5-7,*/20 * * * *');
      expect(list.minutes, containsAll(<int>[0, 1, 3, 5, 6, 7, 20, 40]));
      expect(list.minutes, isNot(contains(2)));

      final stepRange = CronSchedule.parse('5-25/10 * * * *');
      expect(stepRange.minutes, <int>{5, 15, 25});

      final stepStart = CronSchedule.parse('50/5 * * * *');
      expect(stepStart.minutes, <int>{50, 55});

      final sunday = CronSchedule.parse('0 12 * * 7');
      expect(sunday.daysOfWeek, <int>{0});
      expect(sunday.matches(DateTime.utc(2026, 1, 18, 12)), isTrue);
    });

    test('nextRun находит ближайшее срабатывание строго после after', () {
      final workdays = CronSchedule.parse('*/15 9-17 * * 1-5');
      // Пятница 17:50 → понедельник 09:00.
      final next = workdays.nextRun(DateTime.utc(2026, 1, 16, 17, 50));
      expect(next, DateTime.utc(2026, 1, 19, 9, 0));

      final exact = workdays.nextRun(DateTime.utc(2026, 1, 19, 9, 0));
      expect(exact, DateTime.utc(2026, 1, 19, 9, 15));

      final leap = CronSchedule.parse('0 0 29 2 *')
          .nextRun(DateTime.utc(2026, 3, 1));
      expect(leap, DateTime.utc(2028, 2, 29));

      final impossible = CronSchedule.parse('0 0 31 2 *')
          .nextRun(DateTime.utc(2026, 1, 1));
      expect(impossible, isNull);

      // DOM/DOW: при обоих ограниченных полях совпадение по любому (OR).
      final orCron = CronSchedule.parse('0 0 13 * 5');
      expect(
        orCron.nextRun(DateTime.utc(2026, 2, 1)),
        DateTime.utc(2026, 2, 6),
      );
      expect(
        orCron.nextRun(DateTime.utc(2026, 2, 7)),
        DateTime.utc(2026, 2, 13),
      );

      final domOrSunday = CronSchedule.parse('0 0 1 * 7');
      expect(
        domOrSunday.nextRun(DateTime.utc(2026, 3, 2)),
        DateTime.utc(2026, 3, 8),
      );

      final oneShot = CronSchedule.parse('0 10 * * *');
      final local = oneShot.nextRun(DateTime(2026, 1, 15, 9, 59));
      expect(local, DateTime(2026, 1, 15, 10, 0));
    });

    test('отклоняет некорректные cron-выражения', () {
      final invalid = <String>[
        '',
        '* * * *',
        '60 * * * *',
        '* 24 * * *',
        '* * 0 * *',
        '* * * 13 *',
        '* * * * 8',
        '*/0 * * * *',
        '5-1 * * * *',
        '1,,2 * * * *',
        'a * * * *',
        '1-5/0 * * * *',
        '5-1/2 * * * *',
        '*/61 * * * *',
        '1/2/3 * * * *',
      ];
      for (final expression in invalid) {
        expect(
          () => CronSchedule.parse(expression),
          throwsFormatException,
          reason: expression,
        );
      }
    });
  });

  group('PowerScheduleSpec и профили', () {
    test('валидация и JSON roundtrip расписания', () {
      final spec = schedule(
        cron: '0 3 * * *',
        activeDurationMinutes: 45,
        policy: PowerPolicy.fixedWindow,
        targetState: PowerTargetState.sleep,
        createdAtMs: 1000,
        lastTriggeredAtMs: 2000,
      );
      expect(spec.validate(), isEmpty);
      final restored = PowerScheduleSpec.fromJson(spec.toJson());
      expect(restored.toJson(), spec.toJson());

      final minimal = PowerScheduleSpec.fromJson(<String, Object?>{
        'id': 'a',
        'name': 'b',
        'intervalMinutes': 30,
      });
      expect(minimal.activeDurationMinutes, 30);
      expect(minimal.policy, PowerPolicy.smartSyncWithCap);
      expect(minimal.targetState, PowerTargetState.hibernate);
      expect(minimal.enabled, isTrue);

      final invalidSpecs = <PowerScheduleSpec>[
        schedule(cron: '* * * *', activeDurationMinutes: 30),
        schedule(cron: '0 3 * * *', activeDurationMinutes: 4),
        schedule(cron: '0 3 * * *', activeDurationMinutes: 961),
        schedule(cron: '0 3 * * *', intervalMinutes: 10),
        schedule(activeDurationMinutes: 30),
        schedule(intervalMinutes: 0, activeDurationMinutes: 30),
        schedule(oneTimeAtMs: 0, activeDurationMinutes: 30),
        schedule(cron: '0 3 * * *', id: ''),
        schedule(cron: '0 3 * * *', name: ' '),
      ];
      for (final item in invalidSpecs) {
        expect(item.validate(), isNotEmpty);
        expect(() => item.ensureValid(), throwsFormatException);
      }

      expect(
        () => PowerScheduleSpec.fromJson(<String, Object?>{
          'id': 'a',
          'name': 'b',
          'cronExpression': '0 3 * * *',
          'unknown': 1,
        }),
        throwsFormatException,
      );
      expect(
        () => PowerScheduleSpec.fromJson(<String, Object?>{
          'id': 'a',
          'name': 'b',
          'cronExpression': '0 3 * * *',
          'policy': 'NOPE',
        }),
        throwsFormatException,
      );
      expect(
        () => PowerScheduleSpec.fromJson(<String, Object?>{
          'id': 'a',
          'name': 'b',
          'cronExpression': '0 3 * * *',
          'targetState': 'NOPE',
        }),
        throwsFormatException,
      );
      expect(
        () => PowerScheduleSpec.fromJson(<String, Object?>{
          'id': 'a',
          'name': 'b',
          'cronExpression': '0 3 * * *',
          'activeDurationMinutes': '30',
        }),
        throwsFormatException,
      );
    });

    test('энергопрофили Дом/Работа/Поездка: defaults и JSON', () {
      final defaults = PowerProfilesConfig.defaults();
      expect(
        defaults.effectiveFor(PowerProfile.home).maxActiveDurationMinutes,
        480,
      );
      expect(
        defaults.effectiveFor(PowerProfile.work).maxActiveDurationMinutes,
        240,
      );
      final trip = defaults.effectiveFor(PowerProfile.trip);
      expect(trip.maxActiveDurationMinutes, 120);
      expect(trip.batteryGuardPercent, 30);

      final custom = PowerProfilesConfig(
        activeProfile: PowerProfile.trip,
        settings: <PowerProfile, PowerProfileSettings>{
          PowerProfile.trip: const PowerProfileSettings(
            profile: PowerProfile.trip,
            maxActiveDurationMinutes: 15,
            batteryGuardPercent: 35,
            defaultPolicyOverride: PowerPolicy.fixedWindow,
            allowRtcWake: false,
          ),
        },
      );
      final decoded = PowerProfilesConfig.decode(custom.encode());
      expect(decoded.activeProfile, PowerProfile.trip);
      final decodedTrip = decoded.effectiveFor(PowerProfile.trip);
      expect(decodedTrip.maxActiveDurationMinutes, 15);
      expect(decodedTrip.batteryGuardPercent, 35);
      expect(decodedTrip.defaultPolicyOverride, PowerPolicy.fixedWindow);
      expect(decodedTrip.allowRtcWake, isFalse);
      expect(
        decoded.effectiveFor(PowerProfile.home).maxActiveDurationMinutes,
        480,
      );

      expect(
        () => PowerProfileSettings.fromJson(<String, Object?>{
          'profile': 'trip',
          'maxActiveDurationMinutes': 4,
          'batteryGuardPercent': 20,
        }),
        throwsFormatException,
      );
      expect(
        () => PowerProfilesConfig.decode('{"version":2}'),
        throwsFormatException,
      );
      expect(
        () => PowerProfilesConfig.fromJson(<String, Object?>{
          'version': 1,
          'activeProfile': 'trip',
          'profiles': <String, Object?>{'unknown': <String, Object?>{}},
        }),
        throwsFormatException,
      );
    });
  });

  group('Триггеры расписаний', () {
    test('интервал и разовое окно', () {
      final interval = schedule(
        intervalMinutes: 60,
        createdAtMs: base.millisecondsSinceEpoch,
      );
      final before = PowerScheduleEngine.evaluateTrigger(
        interval,
        now: base.add(const Duration(minutes: 59)),
      );
      expect(before.due, isFalse);
      expect(before.nextAt, base.add(const Duration(minutes: 60)));

      final due = PowerScheduleEngine.evaluateTrigger(
        interval,
        now: base.add(const Duration(minutes: 60)),
      );
      expect(due.due, isTrue);
      expect(due.scheduledAt, base.add(const Duration(minutes: 60)));
      expect(due.nextAt, base.add(const Duration(minutes: 120)));

      final late = PowerScheduleEngine.evaluateTrigger(
        interval,
        now: base.add(const Duration(minutes: 130)),
      );
      expect(late.due, isTrue);
      expect(late.nextAt, base.add(const Duration(minutes: 180)));

      final fromLast = PowerScheduleEngine.evaluateTrigger(
        interval,
        now: base.add(const Duration(minutes: 119)),
        lastTriggeredAtMs: base
            .add(const Duration(minutes: 60))
            .millisecondsSinceEpoch,
      );
      expect(fromLast.due, isFalse);

      final target = base.add(const Duration(hours: 1));
      final oneTime = schedule(oneTimeAtMs: target.millisecondsSinceEpoch);
      expect(PowerScheduleEngine.isDue(oneTime, now: base), isFalse);
      expect(PowerScheduleEngine.nextTrigger(oneTime, now: base), target);
      expect(PowerScheduleEngine.isDue(oneTime, now: target), isTrue);
      expect(
        PowerScheduleEngine.isDue(
          oneTime,
          now: target,
          lastTriggeredAtMs: target.millisecondsSinceEpoch,
        ),
        isFalse,
      );
      expect(
        PowerScheduleEngine.nextTrigger(
          oneTime,
          now: target,
          lastTriggeredAtMs: target.millisecondsSinceEpoch,
        ),
        isNull,
      );
    });

    test('cron с createdAt и совпадением текущей минуты', () {
      final cron = schedule(
        cron: '0 11 * * *',
        createdAtMs: base.millisecondsSinceEpoch,
      );
      final at1059 = base.add(const Duration(minutes: 59));
      expect(
        PowerScheduleEngine.evaluateTrigger(cron, now: at1059).due,
        isFalse,
      );
      expect(
        PowerScheduleEngine.evaluateTrigger(cron, now: at1059).nextAt,
        base.add(const Duration(hours: 1)),
      );
      final due = PowerScheduleEngine.evaluateTrigger(
        cron,
        now: base.add(const Duration(hours: 1)),
      );
      expect(due.due, isTrue);
      expect(due.scheduledAt, base.add(const Duration(hours: 1)));

      final noCreatedAt = schedule(cron: '0 11 * * *');
      expect(
        PowerScheduleEngine.isDue(
          noCreatedAt,
          now: base.add(const Duration(hours: 1, seconds: 30)),
        ),
        isTrue,
      );
      expect(
        PowerScheduleEngine.isDue(
          noCreatedAt,
          now: base.add(const Duration(hours: 1, minutes: 1)),
        ),
        isFalse,
      );
      expect(
        PowerScheduleEngine.nextTrigger(
          noCreatedAt,
          now: base.add(const Duration(hours: 1, seconds: 30)),
        ),
        base.add(const Duration(days: 1, hours: 1)),
      );
    });

    test('выключенное расписание и выбор ближайшего среди нескольких', () {
      final disabled = schedule(
        intervalMinutes: 10,
        createdAtMs: base.millisecondsSinceEpoch,
        enabled: false,
      );
      expect(
        PowerScheduleEngine.evaluateTrigger(
          disabled,
          now: base.add(const Duration(hours: 1)),
        ).due,
        isFalse,
      );
      expect(PowerScheduleEngine.nextTrigger(disabled, now: base), isNull);

      final s1 = schedule(
        id: 's1',
        cron: '0 12 * * *',
        createdAtMs: base.millisecondsSinceEpoch,
      );
      final s2 = schedule(
        id: 's2',
        intervalMinutes: 30,
        createdAtMs: base.millisecondsSinceEpoch,
      );
      expect(
        PowerScheduleEngine.nextTriggerAmong(<PowerScheduleSpec>[
          s1,
          s2,
        ], now: base),
        base.add(const Duration(minutes: 30)),
      );
    });
  });

  group('PowerScheduleEngine: SMART_SYNC_WITH_CAP и тихий wake', () {
    test('wake без дисплея и активный трафик до потолка', () {
      final engine = PowerScheduleEngine();
      final s = schedule(
        oneTimeAtMs: base.millisecondsSinceEpoch,
        activeDurationMinutes: 30,
      );
      final wake = engine.tick(
        schedule: s,
        snapshot: snapshot(base, queueDepth: 1),
      );
      expect(wake.kind, PowerDecisionKind.wake);
      expect(wake.silentWake, isTrue);
      expect(wake.allowDisplay, isFalse);
      expect(wake.notifyUser, isFalse);
      expect(wake.targetState, PowerTargetState.hibernate);
      expect(wake.deadline, base.add(const Duration(minutes: 30)));
      expect(wake.reason, contains('SMART_SYNC_WITH_CAP'));
      expect(engine.windowActive, isTrue);

      final active = engine.tick(
        schedule: s,
        snapshot: snapshot(
          base.add(const Duration(minutes: 20)),
          queueDepth: 2,
          trafficBytes: 4096,
        ),
      );
      expect(active.kind, PowerDecisionKind.keepAwake);
      expect(active.deadline, base.add(const Duration(minutes: 30)));
      expect(active.reason, contains('трафик'));

      final capped = engine.tick(
        schedule: s,
        snapshot: snapshot(
          base.add(const Duration(minutes: 30)),
          queueDepth: 0,
        ),
      );
      expect(capped.kind, PowerDecisionKind.shutdown);
      expect(capped.targetState, PowerTargetState.hibernate);
      expect(capped.reason, contains('потолку'));
      expect(engine.windowActive, isFalse);
    });

    test('пустая очередь 3 минуты → досрочный выход', () {
      final engine = PowerScheduleEngine();
      final s = schedule(
        oneTimeAtMs: base.millisecondsSinceEpoch,
        activeDurationMinutes: 60,
        targetState: PowerTargetState.sleep,
      );
      engine.tick(schedule: s, snapshot: snapshot(base, queueDepth: 1));

      final empty1 = engine.tick(
        schedule: s,
        snapshot: snapshot(base.add(const Duration(minutes: 1)), queueDepth: 0),
      );
      expect(empty1.kind, PowerDecisionKind.keepAwake);
      expect(engine.queueEmptySince, base.add(const Duration(minutes: 1)));

      final stillPending = engine.tick(
        schedule: s,
        snapshot: snapshot(
          base.add(const Duration(minutes: 3, seconds: 59)),
          queueDepth: 0,
        ),
      );
      expect(stillPending.kind, PowerDecisionKind.keepAwake);

      final early = engine.tick(
        schedule: s,
        snapshot: snapshot(
          base.add(const Duration(minutes: 4, seconds: 1)),
          queueDepth: 0,
        ),
      );
      expect(early.kind, PowerDecisionKind.shutdown);
      expect(early.targetState, PowerTargetState.sleep);
      expect(early.reason, contains('Очередь пуста'));
      expect(early.reason, contains('3 мин'));
      expect(engine.windowActive, isFalse);
    });

    test('возврат трафика сбрасывает grace-таймер', () {
      final engine = PowerScheduleEngine();
      final s = schedule(
        oneTimeAtMs: base.millisecondsSinceEpoch,
        activeDurationMinutes: 60,
      );
      engine.tick(schedule: s, snapshot: snapshot(base, queueDepth: 1));
      engine.tick(
        schedule: s,
        snapshot: snapshot(base.add(const Duration(minutes: 1)), queueDepth: 0),
      );
      expect(engine.queueEmptySince, isNotNull);

      final resumed = engine.tick(
        schedule: s,
        snapshot: snapshot(
          base.add(const Duration(minutes: 2)),
          trafficBytes: 1024,
        ),
      );
      expect(resumed.kind, PowerDecisionKind.keepAwake);
      expect(engine.queueEmptySince, isNull);

      engine.tick(
        schedule: s,
        snapshot: snapshot(
          base.add(const Duration(minutes: 3, seconds: 30)),
          queueDepth: 0,
        ),
      );
      expect(
        engine.queueEmptySince,
        base.add(const Duration(minutes: 3, seconds: 30)),
      );
      final beforeGrace = engine.tick(
        schedule: s,
        snapshot: snapshot(base.add(const Duration(minutes: 6)), queueDepth: 0),
      );
      expect(beforeGrace.kind, PowerDecisionKind.keepAwake);
      final afterGrace = engine.tick(
        schedule: s,
        snapshot: snapshot(
          base.add(const Duration(minutes: 6, seconds: 31)),
          queueDepth: 0,
        ),
      );
      expect(afterGrace.kind, PowerDecisionKind.shutdown);
    });

    test('пустая очередь с самого старта окна', () {
      final engine = PowerScheduleEngine();
      final s = schedule(
        oneTimeAtMs: base.millisecondsSinceEpoch,
        activeDurationMinutes: 30,
      );
      final wake = engine.tick(
        schedule: s,
        snapshot: snapshot(base, queueDepth: 0),
      );
      expect(wake.kind, PowerDecisionKind.wake);
      expect(engine.queueEmptySince, base);
      final before = engine.tick(
        schedule: s,
        snapshot: snapshot(
          base.add(const Duration(minutes: 2, seconds: 59)),
          queueDepth: 0,
        ),
      );
      expect(before.kind, PowerDecisionKind.keepAwake);
      final exit = engine.tick(
        schedule: s,
        snapshot: snapshot(base.add(const Duration(minutes: 3)), queueDepth: 0),
      );
      expect(exit.kind, PowerDecisionKind.shutdown);
      expect(exit.reason, contains('досрочное'));
    });
  });

  group('PowerScheduleEngine: UserActivityGuard и подтверждения', () {
    test('запрос подтверждения за 60 секунд и отмена при вводе', () {
      final engine = PowerScheduleEngine();
      final s = schedule(
        oneTimeAtMs: base.millisecondsSinceEpoch,
        activeDurationMinutes: 30,
      );
      engine.tick(schedule: s, snapshot: snapshot(base, queueDepth: 1));

      final early = engine.tick(
        schedule: s,
        snapshot: snapshot(
          base.add(const Duration(minutes: 28)),
          queueDepth: 1,
        ),
      );
      expect(early.kind, PowerDecisionKind.keepAwake);

      final confirm = engine.tick(
        schedule: s,
        snapshot: snapshot(
          base.add(const Duration(minutes: 29, seconds: 30)),
          queueDepth: 1,
        ),
      );
      expect(confirm.kind, PowerDecisionKind.requestConfirmation);
      expect(confirm.notifyUser, isTrue);
      expect(confirm.reason, contains('продлить'));
      expect(confirm.deadline, base.add(const Duration(minutes: 30)));
      expect(engine.confirmationPending, isTrue);

      final repeated = engine.tick(
        schedule: s,
        snapshot: snapshot(
          base.add(const Duration(minutes: 29, seconds: 45)),
          queueDepth: 1,
        ),
      );
      expect(repeated.kind, PowerDecisionKind.keepAwake);

      final lastInput = base.add(const Duration(minutes: 28));
      final cancelled = engine.tick(
        schedule: s,
        snapshot: snapshot(
          base.add(const Duration(minutes: 30)),
          queueDepth: 0,
          lastInputAt: lastInput,
        ),
      );
      expect(cancelled.kind, PowerDecisionKind.cancel);
      expect(cancelled.reason, contains('Ввод пользователя'));
      expect(cancelled.deadline, lastInput.add(const Duration(minutes: 10)));
      expect(engine.windowActive, isTrue);

      // Пока ввод в пределах 10 минут — автовыключение отменяется.
      final stillProtected = engine.tick(
        schedule: s,
        snapshot: snapshot(
          base.add(const Duration(minutes: 37)),
          queueDepth: 0,
          lastInputAt: lastInput,
        ),
      );
      expect(stillProtected.kind, PowerDecisionKind.cancel);

      final shutdown = engine.tick(
        schedule: s,
        snapshot: snapshot(
          base.add(const Duration(minutes: 38, seconds: 1)),
          queueDepth: 0,
          lastInputAt: lastInput,
        ),
      );
      expect(shutdown.kind, PowerDecisionKind.shutdown);
      expect(shutdown.targetState, PowerTargetState.hibernate);
    });

    test('activeUserInput без времени также отменяет выключение', () {
      final engine = PowerScheduleEngine();
      final s = schedule(oneTimeAtMs: base.millisecondsSinceEpoch);
      engine.tick(schedule: s, snapshot: snapshot(base));
      final atDeadline = base.add(const Duration(minutes: 30));
      final cancelled = engine.tick(
        schedule: s,
        snapshot: snapshot(atDeadline, queueDepth: 0, activeInput: true),
      );
      expect(cancelled.kind, PowerDecisionKind.cancel);
      expect(cancelled.deadline, atDeadline.add(const Duration(minutes: 10)));
      final shutdown = engine.tick(
        schedule: s,
        snapshot: snapshot(
          atDeadline.add(const Duration(minutes: 10, seconds: 1)),
          queueDepth: 0,
        ),
      );
      expect(shutdown.kind, PowerDecisionKind.shutdown);
    });

    test('продление на 30 минут сбрасывает таймер и подтверждение', () {
      final engine = PowerScheduleEngine();
      final s = schedule(
        oneTimeAtMs: base.millisecondsSinceEpoch,
        activeDurationMinutes: 30,
      );
      engine.tick(schedule: s, snapshot: snapshot(base, queueDepth: 1));
      engine.tick(
        schedule: s,
        snapshot: snapshot(
          base.add(const Duration(minutes: 29, seconds: 30)),
          queueDepth: 1,
        ),
      );
      expect(engine.confirmationPending, isTrue);

      final extendAt = base.add(const Duration(minutes: 29, seconds: 40));
      final extended = engine.extendWindow(now: extendAt);
      expect(extended.kind, PowerDecisionKind.extend);
      expect(extended.extension, const Duration(minutes: 30));
      expect(extended.deadline, extendAt.add(const Duration(minutes: 30)));
      expect(engine.confirmationPending, isFalse);

      // Пустая очередь после продления не приводит к досрочному выходу.
      final keep = engine.tick(
        schedule: s,
        snapshot: snapshot(
          base.add(const Duration(minutes: 40)),
          queueDepth: 0,
        ),
      );
      expect(keep.kind, PowerDecisionKind.keepAwake);
      expect(keep.deadline, extendAt.add(const Duration(minutes: 30)));

      final confirmAgain = engine.tick(
        schedule: s,
        snapshot: snapshot(
          extendAt.add(const Duration(minutes: 29, seconds: 30)),
          queueDepth: 0,
        ),
      );
      expect(confirmAgain.kind, PowerDecisionKind.requestConfirmation);

      final shutdown = engine.tick(
        schedule: s,
        snapshot: snapshot(
          extendAt.add(const Duration(minutes: 30)),
          queueDepth: 0,
        ),
      );
      expect(shutdown.kind, PowerDecisionKind.shutdown);

      final inactive = PowerScheduleEngine();
      expect(inactive.extendWindow(now: base).kind, PowerDecisionKind.none);
      expect(
        inactive.cancelAutoShutdown(now: base).kind,
        PowerDecisionKind.none,
      );
    });

    test('cancelAutoShutdown оставляет систему активной', () {
      final engine = PowerScheduleEngine();
      final s = schedule(oneTimeAtMs: base.millisecondsSinceEpoch);
      engine.tick(schedule: s, snapshot: snapshot(base));
      final cancelled = engine.cancelAutoShutdown(
        now: base.add(const Duration(minutes: 29, seconds: 40)),
      );
      expect(cancelled.kind, PowerDecisionKind.cancel);
      expect(engine.userCancelled, isTrue);
      final later = engine.tick(
        schedule: s,
        snapshot: snapshot(base.add(const Duration(hours: 2)), queueDepth: 0),
      );
      expect(later.kind, PowerDecisionKind.keepAwake);
      expect(later.reason, contains('отменено'));
    });
  });

  group('PowerScheduleEngine: FIXED_WINDOW, STAY_AWAKE, BatteryGuard, профили', () {
    test('FIXED_WINDOW не выходит досрочно при пустой очереди', () {
      final engine = PowerScheduleEngine();
      final s = schedule(
        oneTimeAtMs: base.millisecondsSinceEpoch,
        policy: PowerPolicy.fixedWindow,
        activeDurationMinutes: 30,
      );
      final wake = engine.tick(
        schedule: s,
        snapshot: snapshot(base, queueDepth: 0),
      );
      expect(wake.kind, PowerDecisionKind.wake);
      expect(wake.reason, contains('FIXED_WINDOW'));
      expect(wake.deadline, base.add(const Duration(minutes: 30)));

      final still = engine.tick(
        schedule: s,
        snapshot: snapshot(
          base.add(const Duration(minutes: 10)),
          queueDepth: 0,
        ),
      );
      expect(still.kind, PowerDecisionKind.keepAwake);
      expect(still.reason, contains('FIXED_WINDOW'));

      final confirm = engine.tick(
        schedule: s,
        snapshot: snapshot(
          base.add(const Duration(minutes: 29, seconds: 20)),
          queueDepth: 0,
        ),
      );
      expect(confirm.kind, PowerDecisionKind.requestConfirmation);

      final end = engine.tick(
        schedule: s,
        snapshot: snapshot(
          base.add(const Duration(minutes: 30)),
          queueDepth: 0,
        ),
      );
      expect(end.kind, PowerDecisionKind.shutdown);
      expect(end.reason, contains('FIXED_WINDOW'));
    });

    test('STAY_AWAKE остаётся активным без автовыключения', () {
      final engine = PowerScheduleEngine();
      final s = schedule(
        oneTimeAtMs: base.millisecondsSinceEpoch,
        policy: PowerPolicy.stayAwake,
        activeDurationMinutes: 30,
      );
      final first = engine.tick(schedule: s, snapshot: snapshot(base));
      expect(first.kind, PowerDecisionKind.stayAwake);
      final later = engine.tick(
        schedule: s,
        snapshot: snapshot(base.add(const Duration(hours: 5)), queueDepth: 0),
      );
      expect(later.kind, PowerDecisionKind.stayAwake);
      expect(engine.windowActive, isTrue);
    });

    test('BatteryGuard <20% без сети: заморозка задач и принудительный S4', () {
      final engine = PowerScheduleEngine();
      final s = schedule(oneTimeAtMs: base.millisecondsSinceEpoch);
      engine.tick(schedule: s, snapshot: snapshot(base));
      final low = engine.tick(
        schedule: s,
        snapshot: snapshot(
          base.add(const Duration(minutes: 2)),
          battery: 15,
          onAc: false,
        ),
      );
      expect(low.kind, PowerDecisionKind.shutdown);
      expect(low.targetState, PowerTargetState.hibernate);
      expect(low.freezeTasks, isTrue);
      expect(low.notifyUser, isTrue);
      expect(low.reason, contains('15%'));
      expect(low.reason, contains('S4'));
      expect(engine.tasksFrozen, isTrue);
      expect(engine.windowActive, isFalse);

      final repeat = engine.tick(
        schedule: s,
        snapshot: snapshot(
          base.add(const Duration(minutes: 3)),
          battery: 14,
          onAc: false,
        ),
      );
      expect(repeat.kind, PowerDecisionKind.none);
      expect(engine.tasksFrozen, isTrue);

      // На питании от сети и при восстановлении заряда guard не срабатывает.
      final recovered = engine.tick(
        schedule: s,
        snapshot: snapshot(
          base.add(const Duration(minutes: 4)),
          battery: 60,
          onAc: true,
        ),
      );
      expect(recovered.kind, isNot(PowerDecisionKind.shutdown));
      expect(engine.tasksFrozen, isFalse);
    });

    test('BatteryGuard не срабатывает на AC и учитывает порог профиля', () {
      final engine = PowerScheduleEngine();
      final s = schedule(
        oneTimeAtMs: base.millisecondsSinceEpoch,
        activeDurationMinutes: 120,
      );
      engine.tick(schedule: s, snapshot: snapshot(base));
      final onAc = engine.tick(
        schedule: s,
        snapshot: snapshot(
          base.add(const Duration(minutes: 1)),
          battery: 10,
          onAc: true,
        ),
      );
      expect(onAc.kind, PowerDecisionKind.keepAwake);

      final engineTrip = PowerScheduleEngine();
      const tripProfile = PowerProfileSettings(
        profile: PowerProfile.trip,
        maxActiveDurationMinutes: 60,
        batteryGuardPercent: 30,
        defaultPolicyOverride: PowerPolicy.fixedWindow,
        allowRtcWake: false,
      );
      final start = engineTrip.tick(
        schedule: s,
        snapshot: snapshot(base),
        profile: tripProfile,
      );
      expect(start.kind, PowerDecisionKind.wake);
      expect(start.reason, contains('FIXED_WINDOW'));
      expect(start.deadline, base.add(const Duration(minutes: 60)));
      expect(start.rtcWakeAllowed, isFalse);

      final low = engineTrip.tick(
        schedule: s,
        snapshot: snapshot(
          base.add(const Duration(minutes: 5)),
          battery: 25,
          onAc: false,
        ),
        profile: tripProfile,
      );
      expect(low.kind, PowerDecisionKind.shutdown);
      expect(low.freezeTasks, isTrue);
      expect(low.targetState, PowerTargetState.hibernate);
    });

    test('профиль ограничивает потолок active_duration_minutes', () {
      final engine = PowerScheduleEngine();
      final s = schedule(
        oneTimeAtMs: base.millisecondsSinceEpoch,
        activeDurationMinutes: 120,
      );
      const profile = PowerProfileSettings(
        profile: PowerProfile.work,
        maxActiveDurationMinutes: 10,
        batteryGuardPercent: 20,
      );
      final wake = engine.tick(
        schedule: s,
        snapshot: snapshot(base),
        profile: profile,
      );
      expect(wake.deadline, base.add(const Duration(minutes: 10)));
      final end = engine.tick(
        schedule: s,
        snapshot: snapshot(base.add(const Duration(minutes: 10))),
        profile: profile,
      );
      expect(end.kind, PowerDecisionKind.shutdown);
    });

    test('журнал решений не содержит секретов', () {
      final engine = PowerScheduleEngine();
      final s = schedule(oneTimeAtMs: base.millisecondsSinceEpoch);
      engine.tick(schedule: s, snapshot: snapshot(base));
      engine.tick(
        schedule: s,
        snapshot: snapshot(base.add(const Duration(minutes: 30))),
      );
      expect(engine.log, isNotEmpty);
      for (final line in engine.log) {
        expect(line, isNot(contains('password')));
        expect(line, isNot(contains('BIP')));
        expect(line, isNot(contains('key')));
      }
    });
  });
}
