/// Чистый движок расписаний и политик питания (без Flutter/Drift/Win32).
///
/// Реализует:
///  * расчёт срабатывания cron/interval/oneTime;
///  * окно с потолком `activeDurationMinutes` (5..960);
///  * `SMART_SYNC_WITH_CAP` (пустая очередь 3 мин → досрочный выход, трафик
///    продлевает до потолка), `FIXED_WINDOW`, `STAY_AWAKE`;
///  * `UserActivityGuard` (ввод за 10 мин отменяет автовыключение, за 60 с до
///    конца — запрос подтверждения, продление на 30 мин сбрасывает таймер);
///  * `BatteryGuard` (<20% АКБ → заморозка задач и принудительный S4);
///  * тихое пробуждение без дисплея (`silentWake`, `allowDisplay=false`);
///  * переопределения энергопрофилей «Дом/Работа/Поездка»;
///  * журнал решений без секретов.
library;

import 'dart:math' as math;

import 'power_models.dart';

/// Результат оценки триггера расписания.
class PowerTriggerEvaluation {
  const PowerTriggerEvaluation({
    required this.due,
    this.scheduledAt,
    this.nextAt,
  });

  final bool due;
  final DateTime? scheduledAt;
  final DateTime? nextAt;
}

/// Движок окна питания для одного расписания (или набора правил).
class PowerScheduleEngine {
  PowerScheduleEngine({
    this.queueEmptyGrace = const Duration(minutes: 3),
    this.userActivityWindow = const Duration(minutes: 10),
    this.confirmationLead = const Duration(seconds: 60),
    this.defaultExtendDuration = const Duration(minutes: 30),
    this.onLog,
  });

  final Duration queueEmptyGrace;
  final Duration userActivityWindow;
  final Duration confirmationLead;
  final Duration defaultExtendDuration;
  final void Function(String message)? onLog;

  final List<String> _log = <String>[];

  PowerScheduleSpec? _schedule;
  bool _active = false;
  DateTime? _windowStart;
  DateTime? _deadline;
  PowerPolicy? _effectivePolicy;
  PowerTargetState? _targetState;
  DateTime? _queueEmptySince;
  DateTime? _lastConfirmationDeadline;
  bool _userCancelled = false;
  bool _extended = false;
  bool _tasksFrozen = false;
  bool _batteryShutdownActive = false;

  bool get windowActive => _active;
  DateTime? get windowStart => _windowStart;
  DateTime? get deadline => _deadline;
  String? get scheduleId => _schedule?.id;
  PowerPolicy? get effectivePolicy => _effectivePolicy;
  PowerTargetState? get targetState => _targetState;
  DateTime? get queueEmptySince => _queueEmptySince;
  bool get userCancelled => _userCancelled;
  bool get tasksFrozen => _tasksFrozen;
  bool get confirmationPending =>
      _active &&
      _lastConfirmationDeadline != null &&
      _lastConfirmationDeadline == _deadline;
  List<String> get log => List<String>.unmodifiable(_log);

  void reset() {
    _schedule = null;
    _active = false;
    _windowStart = null;
    _deadline = null;
    _effectivePolicy = null;
    _targetState = null;
    _queueEmptySince = null;
    _lastConfirmationDeadline = null;
    _userCancelled = false;
    _extended = false;
    _tasksFrozen = false;
    _batteryShutdownActive = false;
  }

  void clearLog() => _log.clear();

  void _emitLog(String message) {
    _log.add(message);
    if (_log.length > 200) {
      _log.removeAt(0);
    }
    onLog?.call(message);
  }

  // -------------------------------------------------------------------------
  // Триггеры
  // -------------------------------------------------------------------------

  /// Оценка срабатывания расписания на момент [now].
  static PowerTriggerEvaluation evaluateTrigger(
    PowerScheduleSpec schedule, {
    required DateTime now,
    int? lastTriggeredAtMs,
  }) {
    if (!schedule.enabled) {
      return const PowerTriggerEvaluation(due: false);
    }
    final lastMs = lastTriggeredAtMs ?? schedule.lastTriggeredAtMs;

    if (schedule.cronExpression != null) {
      final cron = CronSchedule.parse(schedule.cronExpression!);
      if (lastMs != null) {
        final last = DateTime.fromMillisecondsSinceEpoch(
          lastMs,
          isUtc: now.isUtc,
        );
        final next = cron.nextRun(last);
        if (next == null) {
          return const PowerTriggerEvaluation(due: false);
        }
        final due = !now.isBefore(next);
        return PowerTriggerEvaluation(
          due: due,
          scheduledAt: due ? next : null,
          nextAt: due ? cron.nextRun(now) : next,
        );
      }
      if (schedule.createdAtMs > 0) {
        final created = DateTime.fromMillisecondsSinceEpoch(
          schedule.createdAtMs,
          isUtc: now.isUtc,
        );
        final next = cron.nextRun(created);
        if (next == null) {
          return const PowerTriggerEvaluation(due: false);
        }
        final due = !now.isBefore(next);
        return PowerTriggerEvaluation(
          due: due,
          scheduledAt: due ? next : null,
          nextAt: due ? cron.nextRun(now) : next,
        );
      }
      // createdAt не задан — проверяем совпадение текущей минуты.
      if (cron.matches(now)) {
        final scheduled = now.isUtc
            ? DateTime.utc(now.year, now.month, now.day, now.hour, now.minute)
            : DateTime(now.year, now.month, now.day, now.hour, now.minute);
        return PowerTriggerEvaluation(
          due: true,
          scheduledAt: scheduled,
          nextAt: cron.nextRun(now),
        );
      }
      return PowerTriggerEvaluation(due: false, nextAt: cron.nextRun(now));
    }

    if (schedule.intervalMinutes != null) {
      final interval = Duration(minutes: schedule.intervalMinutes!);
      DateTime? base;
      if (lastMs != null) {
        base = DateTime.fromMillisecondsSinceEpoch(lastMs, isUtc: now.isUtc);
      } else if (schedule.createdAtMs > 0) {
        base = DateTime.fromMillisecondsSinceEpoch(
          schedule.createdAtMs,
          isUtc: now.isUtc,
        );
      }
      if (base == null) {
        return PowerTriggerEvaluation(due: false, nextAt: now.add(interval));
      }
      final next = base.add(interval);
      final due = !now.isBefore(next);
      if (!due) {
        return PowerTriggerEvaluation(due: false, nextAt: next);
      }
      var following = next;
      var guard = 0;
      while (!following.isAfter(now) && guard < 100000) {
        following = following.add(interval);
        guard++;
      }
      return PowerTriggerEvaluation(
        due: true,
        scheduledAt: next,
        nextAt: following,
      );
    }

    if (schedule.oneTimeAtMs != null) {
      if (lastMs != null) {
        return const PowerTriggerEvaluation(due: false);
      }
      final target = DateTime.fromMillisecondsSinceEpoch(
        schedule.oneTimeAtMs!,
        isUtc: now.isUtc,
      );
      final due = !now.isBefore(target);
      return PowerTriggerEvaluation(
        due: due,
        scheduledAt: due ? target : null,
        nextAt: due ? null : target,
      );
    }
    return const PowerTriggerEvaluation(due: false);
  }

  /// Срабатывает ли расписание сейчас.
  static bool isDue(
    PowerScheduleSpec schedule, {
    required DateTime now,
    int? lastTriggeredAtMs,
  }) => evaluateTrigger(
    schedule,
    now: now,
    lastTriggeredAtMs: lastTriggeredAtMs,
  ).due;

  /// Ближайшее будущее срабатывание (для RTC wake timer).
  static DateTime? nextTrigger(
    PowerScheduleSpec schedule, {
    required DateTime now,
    int? lastTriggeredAtMs,
  }) {
    final evaluation = evaluateTrigger(
      schedule,
      now: now,
      lastTriggeredAtMs: lastTriggeredAtMs,
    );
    if (evaluation.due) {
      if (schedule.oneTimeAtMs != null) {
        return null;
      }
      return evaluation.nextAt;
    }
    return evaluation.nextAt;
  }

  /// Ближайший триггер среди нескольких расписаний.
  static DateTime? nextTriggerAmong(
    Iterable<PowerScheduleSpec> schedules, {
    required DateTime now,
    Map<String, int?>? lastTriggeredByScheduleId,
  }) {
    DateTime? earliest;
    for (final schedule in schedules) {
      final next = nextTrigger(
        schedule,
        now: now,
        lastTriggeredAtMs: lastTriggeredByScheduleId?[schedule.id],
      );
      if (next != null && (earliest == null || next.isBefore(earliest))) {
        earliest = next;
      }
    }
    return earliest;
  }

  // -------------------------------------------------------------------------
  // Основной тик
  // -------------------------------------------------------------------------

  /// Обрабатывает один шаг времени и возвращает решение.
  PowerDecision tick({
    required PowerScheduleSpec schedule,
    required PowerStateSnapshot snapshot,
    PowerProfileSettings? profile,
  }) {
    final now = snapshot.now;
    final profileSettings =
        profile ?? PowerProfileSettings.defaultsFor(PowerProfile.home);
    final batteryThreshold = profileSettings.batteryGuardPercent;

    // BatteryGuard: <20% (порог профиля) без питания от сети → заморозка + S4.
    final battery = snapshot.batteryPercent;
    if (battery != null && battery < batteryThreshold && !snapshot.onAcPower) {
      if (_batteryShutdownActive) {
        return PowerDecision.none(
          reason: 'Задачи заморожены, ожидается восстановление питания/заряда',
          at: now,
          deadline: _deadline,
        );
      }
      _batteryShutdownActive = true;
      _tasksFrozen = true;
      _active = false;
      _deadline = now;
      _emitLog(
        'BatteryGuard: АКБ $battery% < $batteryThreshold% — заморозка задач и S4',
      );
      return PowerDecision.shutdown(
        reason:
            'АКБ $battery% ниже $batteryThreshold% — задачи заморожены, '
            'принудительная гибернация S4',
        targetState: PowerTargetState.hibernate,
        at: now,
        deadline: now,
        notifyUser: true,
        freezeTasks: true,
      );
    }
    if (_batteryShutdownActive) {
      _batteryShutdownActive = false;
      _tasksFrozen = false;
      _emitLog('BatteryGuard: заряд восстановлен — задачи разморожены');
    }

    // Смена расписания — сбрасываем окно.
    if (_active && _schedule != null && _schedule!.id != schedule.id) {
      _emitLog('Расписание изменено: сброс активного окна');
      reset();
    }

    if (!_active) {
      final evaluation = evaluateTrigger(
        schedule,
        now: now,
        lastTriggeredAtMs: schedule.lastTriggeredAtMs,
      );
      if (!evaluation.due) {
        return PowerDecision.none(
          reason: 'Окно неактивно',
          at: now,
          deadline: null,
        );
      }
      return _startWindow(
        schedule: schedule,
        snapshot: snapshot,
        profile: profileSettings,
      );
    }

    return _tickActive(
      schedule: schedule,
      snapshot: snapshot,
      profile: profileSettings,
    );
  }

  PowerDecision _startWindow({
    required PowerScheduleSpec schedule,
    required PowerStateSnapshot snapshot,
    required PowerProfileSettings profile,
  }) {
    final now = snapshot.now;
    final effectivePolicy = profile.defaultPolicyOverride ?? schedule.policy;
    final capMinutes = math.min(
      schedule.activeDurationMinutes,
      profile.maxActiveDurationMinutes,
    );
    final duration = Duration(minutes: math.max(1, capMinutes));
    _schedule = schedule;
    _active = true;
    _windowStart = now;
    _deadline = now.add(duration);
    _effectivePolicy = effectivePolicy;
    _targetState = schedule.targetState;
    _lastConfirmationDeadline = null;
    _userCancelled = false;
    _extended = false;
    _queueEmptySince =
        (effectivePolicy == PowerPolicy.smartSyncWithCap &&
            !snapshot.hasActiveTransfer)
        ? now
        : null;
    _emitLog(
      'Окно запущено: policy=${effectivePolicy.wireName} '
      'target=${schedule.targetState.wireName} deadline=${_deadline!.toIso8601String()}',
    );
    switch (effectivePolicy) {
      case PowerPolicy.stayAwake:
        return PowerDecision.stayAwake(
          reason: 'Политика STAY_AWAKE — система остаётся активной',
          deadline: _deadline!,
          targetState: schedule.targetState,
          at: now,
        );
      case PowerPolicy.smartSyncWithCap:
        return PowerDecision.wake(
          reason:
              'Пробуждение по расписанию: SMART_SYNC_WITH_CAP '
              '(${duration.inMinutes} мин)',
          deadline: _deadline!,
          targetState: schedule.targetState,
          at: now,
          rtcWakeAllowed: profile.allowRtcWake,
        );
      case PowerPolicy.fixedWindow:
        return PowerDecision.wake(
          reason:
              'Пробуждение по расписанию: FIXED_WINDOW '
              '(${duration.inMinutes} мин)',
          deadline: _deadline!,
          targetState: schedule.targetState,
          at: now,
          rtcWakeAllowed: profile.allowRtcWake,
        );
    }
  }

  PowerDecision _tickActive({
    required PowerScheduleSpec schedule,
    required PowerStateSnapshot snapshot,
    required PowerProfileSettings profile,
  }) {
    final now = snapshot.now;
    final target = _targetState ?? schedule.targetState;
    final policy =
        _effectivePolicy ?? profile.defaultPolicyOverride ?? schedule.policy;

    if (_userCancelled) {
      return PowerDecision.keepAwake(
        reason:
            'Автовыключение отменено пользователем — сессия остаётся активной',
        deadline: _deadline ?? now,
        targetState: target,
        at: now,
      );
    }

    if (policy == PowerPolicy.stayAwake) {
      return PowerDecision.stayAwake(
        reason: 'Политика STAY_AWAKE — система остаётся активной',
        deadline: _deadline ?? now,
        targetState: target,
        at: now,
      );
    }

    var deadline = _deadline!;

    // SMART_SYNC_WITH_CAP: пустая очередь 3 мин → досрочный выход,
    // активный трафик продлевает окно до потолка.
    String? earlyShutdownReason;
    if (policy == PowerPolicy.smartSyncWithCap && !_extended) {
      if (snapshot.hasActiveTransfer) {
        if (_queueEmptySince != null) {
          _queueEmptySince = null;
          _emitLog('Очередь/трафик возобновились — окно работает до потолка');
        }
      } else {
        _queueEmptySince ??= now;
        final emptyFor = now.difference(_queueEmptySince!);
        if (emptyFor >= queueEmptyGrace) {
          earlyShutdownReason =
              'Очередь пуста ${queueEmptyGrace.inMinutes} мин — досрочное '
              'завершение SMART_SYNC_WITH_CAP';
        }
      }
    }

    final deadlineReached = !now.isBefore(deadline);
    if (earlyShutdownReason != null || deadlineReached) {
      // UserActivityGuard: ввод за последние 10 минут отменяет автовыключение.
      if (snapshot.hasRecentUserInput(window: userActivityWindow)) {
        final lastInput = snapshot.lastUserInputAt;
        final base = lastInput ?? now;
        var newDeadline = base.add(userActivityWindow);
        if (!newDeadline.isAfter(now)) {
          newDeadline = now.add(const Duration(minutes: 1));
        }
        _deadline = newDeadline;
        _lastConfirmationDeadline = null;
        _emitLog(
          'UserActivityGuard: ввод за последние ${userActivityWindow.inMinutes} '
          'мин — автовыключение отменено до ${newDeadline.toIso8601String()}',
        );
        return PowerDecision.cancel(
          reason:
              'Ввод пользователя за последние ${userActivityWindow.inMinutes} '
              'мин — автовыключение отменено',
          at: now,
          deadline: newDeadline,
          targetState: target,
        );
      }

      final reason =
          earlyShutdownReason ??
          (policy == PowerPolicy.smartSyncWithCap
              ? 'Окно SMART_SYNC_WITH_CAP завершено по потолку '
                    '${schedule.activeDurationMinutes} мин'
              : 'Окно FIXED_WINDOW завершено');
      _emitLog('Завершение окна: $reason → ${target.wireName}');
      _active = false;
      _deadline = now;
      _queueEmptySince = null;
      _lastConfirmationDeadline = null;
      _extended = false;
      return PowerDecision.shutdown(
        reason: reason,
        targetState: target,
        at: now,
        deadline: now,
        notifyUser: false,
      );
    }

    deadline = _deadline!;
    final remaining = deadline.difference(now);
    if (remaining <= confirmationLead &&
        _lastConfirmationDeadline != deadline) {
      _lastConfirmationDeadline = deadline;
      final seconds = remaining.inSeconds < 0 ? 0 : remaining.inSeconds;
      _emitLog('Запрос подтверждения: до завершения окна $seconds с');
      return PowerDecision.requestConfirmation(
        reason:
            'До завершения окна осталось $seconds с. '
            'Отменить или продлить на ${defaultExtendDuration.inMinutes} мин?',
        deadline: deadline,
        at: now,
        targetState: target,
      );
    }

    final String reason;
    if (policy == PowerPolicy.smartSyncWithCap) {
      reason = snapshot.hasActiveTransfer
          ? 'Активный трафик/очередь — окно продлено до потолка'
          : 'Окно SMART_SYNC_WITH_CAP активно';
    } else {
      reason = 'Окно FIXED_WINDOW активно';
    }
    return PowerDecision.keepAwake(
      reason: reason,
      deadline: deadline,
      targetState: target,
      at: now,
    );
  }

  // -------------------------------------------------------------------------
  // Действия пользователя
  // -------------------------------------------------------------------------

  /// Продлевает окно на [extension] (по умолчанию 30 мин), сбрасывая таймер.
  PowerDecision extendWindow({required DateTime now, Duration? extension}) {
    final active = _active;
    if (!active) {
      return PowerDecision.none(
        reason: 'Нет активного окна для продления',
        at: now,
      );
    }
    final extra = extension ?? defaultExtendDuration;
    if (extra <= Duration.zero) {
      throw ArgumentError.value(extra, 'extension', 'должно быть > 0');
    }
    _deadline = now.add(extra);
    _lastConfirmationDeadline = null;
    _queueEmptySince = null;
    _extended = true;
    _userCancelled = false;
    final target = _targetState ?? PowerTargetState.hibernate;
    _emitLog(
      'Пользователь продлил окно на ${extra.inMinutes} мин до '
      '${_deadline!.toIso8601String()}',
    );
    return PowerDecision.extend(
      extension: extra,
      deadline: _deadline!,
      targetState: target,
      at: now,
    );
  }

  /// Пользователь нажал «Отменить» в запросе подтверждения: автовыключение
  /// отменяется, сессия остаётся активной до следующего действия/расписания.
  PowerDecision cancelAutoShutdown({required DateTime now}) {
    if (!_active) {
      return PowerDecision.none(
        reason: 'Нет активного окна для отмены',
        at: now,
      );
    }
    _userCancelled = true;
    _lastConfirmationDeadline = null;
    _emitLog('Пользователь отменил автовыключение');
    return PowerDecision.cancel(
      reason: 'Пользователь отменил автовыключение — сессия остаётся активной',
      at: now,
      deadline: _deadline,
      targetState: _targetState,
    );
  }
}
