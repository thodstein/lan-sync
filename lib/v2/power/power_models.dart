/// Модели автономного управления питанием ПК LAN Sync v2.0.
///
/// Чистый Dart без зависимостей от Flutter/Drift: cron-парсер, расписания,
/// снимок состояния, решения движка и энергопрофили.
library;

import 'dart:convert';

/// Политика окна активности.
enum PowerPolicy {
  smartSyncWithCap('SMART_SYNC_WITH_CAP'),
  fixedWindow('FIXED_WINDOW'),
  stayAwake('STAY_AWAKE');

  const PowerPolicy(this.wireName);

  final String wireName;

  static PowerPolicy parse(String raw) {
    for (final value in values) {
      if (value.wireName == raw) {
        return value;
      }
    }
    throw FormatException('Неизвестная политика питания: $raw');
  }
}

/// Целевое состояние питания после окна.
enum PowerTargetState {
  hibernate('hibernate', 'S4'),
  sleep('sleep', 'S0/S3'),
  shutdown('shutdown', 'S5');

  const PowerTargetState(this.wireName, this.acpiState);

  final String wireName;
  final String acpiState;

  static PowerTargetState parse(String raw) {
    for (final value in values) {
      if (value.wireName == raw) {
        return value;
      }
    }
    throw FormatException('Неизвестное целевое состояние питания: $raw');
  }
}

/// Энергопрофиль.
enum PowerProfile {
  home('home', 'Дом'),
  work('work', 'Работа'),
  trip('trip', 'Поездка');

  const PowerProfile(this.wireName, this.label);

  final String wireName;
  final String label;

  static PowerProfile parse(String raw) {
    for (final value in values) {
      if (value.wireName == raw) {
        return value;
      }
    }
    throw FormatException('Неизвестный энергопрофиль: $raw');
  }
}

/// Переопределения политик/лимитов для энергопрофиля.
class PowerProfileSettings {
  const PowerProfileSettings({
    required this.profile,
    required this.maxActiveDurationMinutes,
    required this.batteryGuardPercent,
    this.defaultPolicyOverride,
    this.allowRtcWake = true,
  });

  final PowerProfile profile;
  final int maxActiveDurationMinutes;
  final int batteryGuardPercent;
  final PowerPolicy? defaultPolicyOverride;
  final bool allowRtcWake;

  static PowerProfileSettings defaultsFor(PowerProfile profile) {
    switch (profile) {
      case PowerProfile.home:
        return const PowerProfileSettings(
          profile: PowerProfile.home,
          maxActiveDurationMinutes: 480,
          batteryGuardPercent: 20,
        );
      case PowerProfile.work:
        return const PowerProfileSettings(
          profile: PowerProfile.work,
          maxActiveDurationMinutes: 240,
          batteryGuardPercent: 20,
        );
      case PowerProfile.trip:
        return const PowerProfileSettings(
          profile: PowerProfile.trip,
          maxActiveDurationMinutes: 120,
          batteryGuardPercent: 30,
        );
    }
  }

  List<String> validate() {
    final errors = <String>[];
    if (maxActiveDurationMinutes < 5 || maxActiveDurationMinutes > 960) {
      errors.add('maxActiveDurationMinutes должен быть в диапазоне 5..960');
    }
    if (batteryGuardPercent < 5 || batteryGuardPercent > 50) {
      errors.add('batteryGuardPercent должен быть в диапазоне 5..50');
    }
    return errors;
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'profile': profile.wireName,
    'maxActiveDurationMinutes': maxActiveDurationMinutes,
    'batteryGuardPercent': batteryGuardPercent,
    'defaultPolicyOverride': defaultPolicyOverride?.wireName,
    'allowRtcWake': allowRtcWake,
  };

  factory PowerProfileSettings.fromJson(Map<String, Object?> json) {
    const allowed = <String>{
      'profile',
      'maxActiveDurationMinutes',
      'batteryGuardPercent',
      'defaultPolicyOverride',
      'allowRtcWake',
    };
    final keys = json.keys.toSet();
    final unknown = keys.difference(allowed);
    if (unknown.isNotEmpty) {
      throw FormatException(
        'Неизвестные поля PowerProfileSettings: ${unknown.join(', ')}',
      );
    }
    final profileRaw = json['profile'];
    if (profileRaw is! String) {
      throw const FormatException('profile должен быть строкой');
    }
    final maxDuration = json['maxActiveDurationMinutes'];
    if (maxDuration is! int) {
      throw const FormatException('maxActiveDurationMinutes должен быть int');
    }
    final battery = json['batteryGuardPercent'];
    if (battery is! int) {
      throw const FormatException('batteryGuardPercent должен быть int');
    }
    final policyRaw = json['defaultPolicyOverride'];
    PowerPolicy? policy;
    if (policyRaw != null) {
      if (policyRaw is! String) {
        throw const FormatException(
          'defaultPolicyOverride должен быть строкой',
        );
      }
      policy = PowerPolicy.parse(policyRaw);
    }
    final allowRtcRaw = json['allowRtcWake'];
    if (allowRtcRaw != null && allowRtcRaw is! bool) {
      throw const FormatException('allowRtcWake должен быть bool');
    }
    final allowRtc = allowRtcRaw is bool ? allowRtcRaw : true;
    final settings = PowerProfileSettings(
      profile: PowerProfile.parse(profileRaw),
      maxActiveDurationMinutes: maxDuration,
      batteryGuardPercent: battery,
      defaultPolicyOverride: policy,
      allowRtcWake: allowRtc,
    );
    final errors = settings.validate();
    if (errors.isNotEmpty) {
      throw FormatException(errors.join('; '));
    }
    return settings;
  }
}

/// Набор энергопрофилей и активный профиль (KV `v2PowerProfiles`).
class PowerProfilesConfig {
  PowerProfilesConfig({
    Map<PowerProfile, PowerProfileSettings>? settings,
    this.activeProfile = PowerProfile.home,
  }) : settings = Map<PowerProfile, PowerProfileSettings>.unmodifiable(
         <PowerProfile, PowerProfileSettings>{
           for (final profile in PowerProfile.values)
             profile:
                 settings?[profile] ??
                 PowerProfileSettings.defaultsFor(profile),
         },
       );

  factory PowerProfilesConfig.defaults() => PowerProfilesConfig();

  final Map<PowerProfile, PowerProfileSettings> settings;
  final PowerProfile activeProfile;

  PowerProfileSettings effectiveFor(PowerProfile profile) {
    return settings[profile] ?? PowerProfileSettings.defaultsFor(profile);
  }

  PowerProfilesConfig copyWith({
    Map<PowerProfile, PowerProfileSettings>? settings,
    PowerProfile? activeProfile,
  }) {
    return PowerProfilesConfig(
      settings: settings ?? this.settings,
      activeProfile: activeProfile ?? this.activeProfile,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'version': 1,
    'activeProfile': activeProfile.wireName,
    'profiles': <String, Object?>{
      for (final entry in settings.entries)
        entry.key.wireName: entry.value.toJson(),
    },
  };

  String encode() => jsonEncode(toJson());

  factory PowerProfilesConfig.fromJson(Map<String, Object?> json) {
    const allowed = <String>{'version', 'activeProfile', 'profiles'};
    final unknown = json.keys.toSet().difference(allowed);
    if (unknown.isNotEmpty) {
      throw FormatException(
        'Неизвестные поля PowerProfilesConfig: ${unknown.join(', ')}',
      );
    }
    final version = json['version'];
    if (version != 1) {
      throw FormatException(
        'Неподдерживаемая версия PowerProfilesConfig: $version',
      );
    }
    final activeRaw = json['activeProfile'];
    if (activeRaw is! String) {
      throw const FormatException('activeProfile должен быть строкой');
    }
    final profilesRaw = json['profiles'];
    if (profilesRaw is! Map) {
      throw const FormatException('profiles должен быть объектом');
    }
    final parsed = <PowerProfile, PowerProfileSettings>{};
    for (final entry in profilesRaw.entries) {
      final key = entry.key;
      if (key is! String) {
        throw const FormatException('Ключи profiles должны быть строками');
      }
      final profile = PowerProfile.parse(key);
      final value = entry.value;
      if (value is! Map) {
        throw FormatException('Профиль $key должен быть объектом');
      }
      final map = <String, Object?>{};
      for (final item in value.entries) {
        if (item.key is! String) {
          throw const FormatException('Ключи профиля должны быть строками');
        }
        map[item.key as String] = item.value;
      }
      final settings = PowerProfileSettings.fromJson(map);
      if (settings.profile != profile) {
        throw FormatException('Профиль $key содержит другое имя профиля');
      }
      parsed[profile] = settings;
    }
    return PowerProfilesConfig(
      settings: parsed,
      activeProfile: PowerProfile.parse(activeRaw),
    );
  }

  factory PowerProfilesConfig.decode(String raw) {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) {
      throw const FormatException('PowerProfilesConfig должен быть объектом');
    }
    return PowerProfilesConfig.fromJson(Map<String, Object?>.from(decoded));
  }
}

/// Спецификация расписания питания (5..960 минут активного окна).
class PowerScheduleSpec {
  const PowerScheduleSpec({
    required this.id,
    required this.name,
    this.cronExpression,
    this.intervalMinutes,
    this.oneTimeAtMs,
    this.activeDurationMinutes = 30,
    this.policy = PowerPolicy.smartSyncWithCap,
    this.targetState = PowerTargetState.hibernate,
    this.enabled = true,
    this.createdAtMs = 0,
    this.updatedAtMs = 0,
    this.lastTriggeredAtMs,
  });

  static const int minActiveDurationMinutes = 5;
  static const int maxActiveDurationMinutes = 960;

  final String id;
  final String name;
  final String? cronExpression;
  final int? intervalMinutes;
  final int? oneTimeAtMs;
  final int activeDurationMinutes;
  final PowerPolicy policy;
  final PowerTargetState targetState;
  final bool enabled;
  final int createdAtMs;
  final int updatedAtMs;
  final int? lastTriggeredAtMs;

  List<String> validate() {
    final errors = <String>[];
    if (id.trim().isEmpty || id.length > 128) {
      errors.add('id расписания должен быть непустым (до 128 символов)');
    }
    if (name.trim().isEmpty || name.length > 160) {
      errors.add('name расписания должен быть непустым (до 160 символов)');
    }
    final triggerCount = <bool>[
      cronExpression != null,
      intervalMinutes != null,
      oneTimeAtMs != null,
    ].where((value) => value).length;
    if (triggerCount != 1) {
      errors.add(
        'Должен быть задан ровно один триггер: cron, interval или oneTime',
      );
    }
    if (cronExpression != null) {
      try {
        CronSchedule.parse(cronExpression!);
      } on FormatException catch (error) {
        errors.add('Некорректный cron: ${error.message}');
      }
    }
    if (intervalMinutes != null &&
        (intervalMinutes! < 1 || intervalMinutes! > 10080)) {
      errors.add('intervalMinutes должен быть в диапазоне 1..10080');
    }
    if (oneTimeAtMs != null && oneTimeAtMs! <= 0) {
      errors.add('oneTimeAtMs должен быть положительным');
    }
    if (activeDurationMinutes < minActiveDurationMinutes ||
        activeDurationMinutes > maxActiveDurationMinutes) {
      errors.add(
        'activeDurationMinutes должен быть в диапазоне '
        '$minActiveDurationMinutes..$maxActiveDurationMinutes',
      );
    }
    if (createdAtMs < 0 || updatedAtMs < 0) {
      errors.add('Метки времени не могут быть отрицательными');
    }
    if (lastTriggeredAtMs != null && lastTriggeredAtMs! < 0) {
      errors.add('lastTriggeredAtMs не может быть отрицательным');
    }
    return errors;
  }

  void ensureValid() {
    final errors = validate();
    if (errors.isNotEmpty) {
      throw FormatException(
        'Невалидное расписание питания: ${errors.join('; ')}',
      );
    }
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'name': name,
    if (cronExpression != null) 'cronExpression': cronExpression,
    if (intervalMinutes != null) 'intervalMinutes': intervalMinutes,
    if (oneTimeAtMs != null) 'oneTimeAtMs': oneTimeAtMs,
    'activeDurationMinutes': activeDurationMinutes,
    'policy': policy.wireName,
    'targetState': targetState.wireName,
    'enabled': enabled,
    'createdAtMs': createdAtMs,
    'updatedAtMs': updatedAtMs,
    if (lastTriggeredAtMs != null) 'lastTriggeredAtMs': lastTriggeredAtMs,
  };

  factory PowerScheduleSpec.fromJson(Map<String, Object?> json) {
    const allowed = <String>{
      'id',
      'name',
      'cronExpression',
      'intervalMinutes',
      'oneTimeAtMs',
      'activeDurationMinutes',
      'policy',
      'targetState',
      'enabled',
      'createdAtMs',
      'updatedAtMs',
      'lastTriggeredAtMs',
    };
    final unknown = json.keys.toSet().difference(allowed);
    if (unknown.isNotEmpty) {
      throw FormatException(
        'Неизвестные поля PowerScheduleSpec: ${unknown.join(', ')}',
      );
    }
    final id = json['id'];
    final name = json['name'];
    if (id is! String || name is! String) {
      throw const FormatException('id и name расписания должны быть строками');
    }
    final cron = json['cronExpression'];
    if (cron != null && cron is! String) {
      throw const FormatException('cronExpression должен быть строкой');
    }
    final interval = json['intervalMinutes'];
    if (interval != null && interval is! int) {
      throw const FormatException('intervalMinutes должен быть int');
    }
    final oneTime = json['oneTimeAtMs'];
    if (oneTime != null && oneTime is! int) {
      throw const FormatException('oneTimeAtMs должен быть int');
    }
    final durationRaw = json['activeDurationMinutes'];
    if (durationRaw != null && durationRaw is! int) {
      throw const FormatException('activeDurationMinutes должен быть int');
    }
    final duration = durationRaw is int ? durationRaw : 30;
    final policyRaw = json['policy'];
    if (policyRaw != null && policyRaw is! String) {
      throw const FormatException('policy должен быть строкой');
    }
    final policy = policyRaw is String
        ? PowerPolicy.parse(policyRaw)
        : PowerPolicy.smartSyncWithCap;
    final targetRaw = json['targetState'];
    if (targetRaw != null && targetRaw is! String) {
      throw const FormatException('targetState должен быть строкой');
    }
    final target = targetRaw is String
        ? PowerTargetState.parse(targetRaw)
        : PowerTargetState.hibernate;
    final enabledRaw = json['enabled'];
    final createdAt = json['createdAtMs'];
    final updatedAt = json['updatedAtMs'];
    final lastTriggered = json['lastTriggeredAtMs'];
    if (enabledRaw != null && enabledRaw is! bool) {
      throw const FormatException('enabled должен быть bool');
    }
    if (createdAt != null && createdAt is! int) {
      throw const FormatException('createdAtMs должен быть int');
    }
    if (updatedAt != null && updatedAt is! int) {
      throw const FormatException('updatedAtMs должен быть int');
    }
    if (lastTriggered != null && lastTriggered is! int) {
      throw const FormatException('lastTriggeredAtMs должен быть int');
    }
    final spec = PowerScheduleSpec(
      id: id,
      name: name,
      cronExpression: cron as String?,
      intervalMinutes: interval as int?,
      oneTimeAtMs: oneTime as int?,
      activeDurationMinutes: duration,
      policy: policy,
      targetState: target,
      enabled: enabledRaw is bool ? enabledRaw : true,
      createdAtMs: createdAt is int ? createdAt : 0,
      updatedAtMs: updatedAt is int ? updatedAt : 0,
      lastTriggeredAtMs: lastTriggered as int?,
    );
    spec.ensureValid();
    return spec;
  }

  PowerScheduleSpec copyWith({
    String? id,
    String? name,
    String? cronExpression,
    int? intervalMinutes,
    int? oneTimeAtMs,
    int? activeDurationMinutes,
    PowerPolicy? policy,
    PowerTargetState? targetState,
    bool? enabled,
    int? createdAtMs,
    int? updatedAtMs,
    int? lastTriggeredAtMs,
    bool clearLastTriggered = false,
  }) {
    return PowerScheduleSpec(
      id: id ?? this.id,
      name: name ?? this.name,
      cronExpression: cronExpression ?? this.cronExpression,
      intervalMinutes: intervalMinutes ?? this.intervalMinutes,
      oneTimeAtMs: oneTimeAtMs ?? this.oneTimeAtMs,
      activeDurationMinutes:
          activeDurationMinutes ?? this.activeDurationMinutes,
      policy: policy ?? this.policy,
      targetState: targetState ?? this.targetState,
      enabled: enabled ?? this.enabled,
      createdAtMs: createdAtMs ?? this.createdAtMs,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
      lastTriggeredAtMs: clearLastTriggered
          ? null
          : (lastTriggeredAtMs ?? this.lastTriggeredAtMs),
    );
  }
}

/// Снимок состояния системы для движка питания.
class PowerStateSnapshot {
  const PowerStateSnapshot({
    required this.now,
    this.batteryPercent,
    this.onAcPower = true,
    this.activeUserInput = false,
    this.lastUserInputAt,
    this.trafficBytes = 0,
    this.queueDepth = 0,
    this.pendingDownloads = 0,
  });

  final DateTime now;

  /// Заряд АКБ в процентах; `null` — батарея отсутствует/неизвестна.
  final int? batteryPercent;
  final bool onAcPower;

  /// Есть ли ввод прямо сейчас.
  final bool activeUserInput;

  /// Время последнего ввода пользователя (для UserActivityGuard).
  final DateTime? lastUserInputAt;

  /// Трафик за последнее окно наблюдения (байт).
  final int trafficBytes;

  /// Глубина очереди синхронизации.
  final int queueDepth;

  /// Количество ожидающих загрузок.
  final int pendingDownloads;

  bool get hasActiveTransfer =>
      trafficBytes > 0 || queueDepth > 0 || pendingDownloads > 0;

  bool get hasPendingWork => queueDepth > 0 || pendingDownloads > 0;

  /// Был ли ввод пользователя за последние [window] (по умолчанию 10 минут).
  bool hasRecentUserInput({Duration window = const Duration(minutes: 10)}) {
    final last = lastUserInputAt;
    if (last != null) {
      final diff = now.difference(last);
      if (diff.isNegative || diff <= window) {
        return true;
      }
    }
    return activeUserInput;
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'nowMs': now.millisecondsSinceEpoch,
    if (batteryPercent != null) 'batteryPercent': batteryPercent,
    'onAcPower': onAcPower,
    'activeUserInput': activeUserInput,
    if (lastUserInputAt != null)
      'lastUserInputAtMs': lastUserInputAt!.millisecondsSinceEpoch,
    'trafficBytes': trafficBytes,
    'queueDepth': queueDepth,
    'pendingDownloads': pendingDownloads,
  };
}

/// Вид решения движка питания.
enum PowerDecisionKind {
  none('none'),
  wake('wake'),
  keepAwake('keep_awake'),
  stayAwake('stay_awake'),
  extend('extend'),
  requestConfirmation('request_confirmation'),
  cancel('cancel'),
  shutdown('shutdown');

  const PowerDecisionKind(this.wireName);
  final String wireName;
}

/// Решение движка питания с причиной, дедлайном и флагами уведомления.
class PowerDecision {
  const PowerDecision({
    required this.kind,
    required this.reason,
    this.at,
    this.deadline,
    this.notifyUser = false,
    this.targetState,
    this.extension,
    this.freezeTasks = false,
    this.silentWake = false,
    this.allowDisplay = false,
    this.rtcWakeAllowed = true,
  });

  final PowerDecisionKind kind;
  final String reason;
  final DateTime? at;
  final DateTime? deadline;
  final bool notifyUser;
  final PowerTargetState? targetState;
  final Duration? extension;
  final bool freezeTasks;
  final bool silentWake;
  final bool allowDisplay;
  final bool rtcWakeAllowed;

  bool get isPowerAction =>
      kind == PowerDecisionKind.shutdown ||
      kind == PowerDecisionKind.wake ||
      kind == PowerDecisionKind.keepAwake ||
      kind == PowerDecisionKind.stayAwake ||
      kind == PowerDecisionKind.extend;

  factory PowerDecision.none({
    required String reason,
    DateTime? at,
    DateTime? deadline,
  }) => PowerDecision(
    kind: PowerDecisionKind.none,
    reason: reason,
    at: at,
    deadline: deadline,
  );

  factory PowerDecision.wake({
    required String reason,
    required DateTime deadline,
    required PowerTargetState targetState,
    DateTime? at,
    bool notifyUser = false,
    bool rtcWakeAllowed = true,
  }) => PowerDecision(
    kind: PowerDecisionKind.wake,
    reason: reason,
    at: at,
    deadline: deadline,
    notifyUser: notifyUser,
    targetState: targetState,
    silentWake: true,
    allowDisplay: false,
    rtcWakeAllowed: rtcWakeAllowed,
  );

  factory PowerDecision.keepAwake({
    required String reason,
    required DateTime deadline,
    required PowerTargetState targetState,
    DateTime? at,
  }) => PowerDecision(
    kind: PowerDecisionKind.keepAwake,
    reason: reason,
    at: at,
    deadline: deadline,
    targetState: targetState,
    silentWake: true,
    allowDisplay: false,
  );

  factory PowerDecision.stayAwake({
    required String reason,
    required DateTime deadline,
    required PowerTargetState targetState,
    DateTime? at,
  }) => PowerDecision(
    kind: PowerDecisionKind.stayAwake,
    reason: reason,
    at: at,
    deadline: deadline,
    targetState: targetState,
    silentWake: true,
    allowDisplay: false,
  );

  factory PowerDecision.extend({
    required Duration extension,
    required DateTime deadline,
    required PowerTargetState targetState,
    DateTime? at,
    String reason = 'Окно продлено пользователем — таймер сброшен',
  }) => PowerDecision(
    kind: PowerDecisionKind.extend,
    reason: reason,
    at: at,
    deadline: deadline,
    targetState: targetState,
    extension: extension,
    silentWake: true,
    allowDisplay: false,
  );

  factory PowerDecision.requestConfirmation({
    required String reason,
    required DateTime deadline,
    DateTime? at,
    PowerTargetState? targetState,
  }) => PowerDecision(
    kind: PowerDecisionKind.requestConfirmation,
    reason: reason,
    at: at,
    deadline: deadline,
    notifyUser: true,
    targetState: targetState,
  );

  factory PowerDecision.cancel({
    required String reason,
    DateTime? at,
    DateTime? deadline,
    PowerTargetState? targetState,
    bool notifyUser = false,
  }) => PowerDecision(
    kind: PowerDecisionKind.cancel,
    reason: reason,
    at: at,
    deadline: deadline,
    notifyUser: notifyUser,
    targetState: targetState,
  );

  factory PowerDecision.shutdown({
    required String reason,
    required PowerTargetState targetState,
    DateTime? at,
    DateTime? deadline,
    bool notifyUser = false,
    bool freezeTasks = false,
  }) => PowerDecision(
    kind: PowerDecisionKind.shutdown,
    reason: reason,
    at: at,
    deadline: deadline,
    notifyUser: notifyUser,
    targetState: targetState,
    freezeTasks: freezeTasks,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'kind': kind.wireName,
    'reason': reason,
    if (at != null) 'atMs': at!.millisecondsSinceEpoch,
    if (deadline != null) 'deadlineMs': deadline!.millisecondsSinceEpoch,
    'notifyUser': notifyUser,
    if (targetState != null) 'targetState': targetState!.wireName,
    if (extension != null) 'extensionMinutes': extension!.inMinutes,
    'freezeTasks': freezeTasks,
    'silentWake': silentWake,
    'allowDisplay': allowDisplay,
    'rtcWakeAllowed': rtcWakeAllowed,
  };

  @override
  String toString() => 'PowerDecision(${kind.wireName}: $reason)';
}

/// Cron-выражение из 5 полей: минута, час, день месяца, месяц, день недели.
///
/// Поддержка: `*`, списки `a,b`, диапазоны `a-b`, шаги `*/n`, `a-b/n`, `a/n`.
/// День недели: 0/7 — воскресенье, 1 — понедельник, ... 6 — суббота.
class CronSchedule {
  CronSchedule._({
    required this.expression,
    required Set<int> minutes,
    required Set<int> hours,
    required Set<int> daysOfMonth,
    required Set<int> months,
    required Set<int> daysOfWeek,
    required bool domRestricted,
    required bool dowRestricted,
  }) : _minutes = Set<int>.unmodifiable(minutes),
       _hours = Set<int>.unmodifiable(hours),
       _daysOfMonth = Set<int>.unmodifiable(daysOfMonth),
       _months = Set<int>.unmodifiable(months),
       _daysOfWeek = Set<int>.unmodifiable(daysOfWeek),
       _domRestricted = domRestricted,
       _dowRestricted = dowRestricted;

  final String expression;
  final Set<int> _minutes;
  final Set<int> _hours;
  final Set<int> _daysOfMonth;
  final Set<int> _months;
  final Set<int> _daysOfWeek;
  final bool _domRestricted;
  final bool _dowRestricted;

  Set<int> get minutes => _minutes;
  Set<int> get hours => _hours;
  Set<int> get daysOfMonth => _daysOfMonth;
  Set<int> get months => _months;
  Set<int> get daysOfWeek => _daysOfWeek;

  factory CronSchedule.parse(String expression) {
    final fields = expression
        .trim()
        .split(RegExp(r'\s+'))
        .where((part) => part.isNotEmpty)
        .toList();
    if (fields.length != 5) {
      throw FormatException(
        'Cron должен содержать 5 полей, получено ${fields.length}',
      );
    }
    final minutes = _parseField(fields[0], 0, 59, 'минута');
    final hours = _parseField(fields[1], 0, 23, 'час');
    final daysOfMonth = _parseField(fields[2], 1, 31, 'день месяца');
    final months = _parseField(fields[3], 1, 12, 'месяц');
    final dowRaw = _parseField(fields[4], 0, 7, 'день недели');
    final daysOfWeek = <int>{
      for (final value in dowRaw) value == 7 ? 0 : value,
    };
    return CronSchedule._(
      expression: fields.join(' '),
      minutes: minutes,
      hours: hours,
      daysOfMonth: daysOfMonth,
      months: months,
      daysOfWeek: daysOfWeek,
      domRestricted: fields[2] != '*',
      dowRestricted: fields[4] != '*',
    );
  }

  static Set<int> _parseField(
    String raw,
    int minValue,
    int maxValue,
    String fieldName,
  ) {
    if (raw.isEmpty) {
      throw FormatException('Пустое поле cron: $fieldName');
    }
    final values = <int>{};
    for (final part in raw.split(',')) {
      if (part.isEmpty) {
        throw FormatException('Пустой элемент списка в поле $fieldName: $raw');
      }
      final slashParts = part.split('/');
      if (slashParts.length > 2) {
        throw FormatException('Некорректный шаг в поле $fieldName: $part');
      }
      final base = slashParts[0];
      final step = slashParts.length == 2
          ? _parsePositiveInt(slashParts[1], fieldName, 'шаг')
          : 1;
      int start;
      int end;
      if (base == '*') {
        start = minValue;
        end = maxValue;
      } else if (base.contains('-')) {
        final rangeParts = base.split('-');
        if (rangeParts.length != 2) {
          throw FormatException(
            'Некорректный диапазон в поле $fieldName: $base',
          );
        }
        start = _parsePositiveInt(rangeParts[0], fieldName, 'граница');
        end = _parsePositiveInt(rangeParts[1], fieldName, 'граница');
        if (slashParts.length == 1 && start > end) {
          throw FormatException(
            'Начало диапазона больше конца в поле $fieldName: $base',
          );
        }
        if (slashParts.length == 2) {
          // Для диапазона с шагом начало не может быть больше конца.
          if (start > end) {
            throw FormatException(
              'Начало диапазона больше конца в поле $fieldName: $base',
            );
          }
        }
        if (start < minValue || end > maxValue) {
          throw FormatException(
            'Диапазон $base вне границ $minValue..$maxValue в поле $fieldName',
          );
        }
      } else {
        start = _parsePositiveInt(base, fieldName, 'значение');
        if (start < minValue || start > maxValue) {
          throw FormatException(
            'Значение $start вне границ $minValue..$maxValue в поле $fieldName',
          );
        }
        end = slashParts.length == 2 ? maxValue : start;
      }
      if (slashParts.length == 2 && base == '*') {
        // end уже maxValue.
      }
      final maxStep = maxValue - minValue + 1;
      if (step < 1 || step > maxStep) {
        throw FormatException(
          'Шаг $step вне диапазона 1..$maxStep в поле $fieldName',
        );
      }
      for (var value = start; value <= end; value += step) {
        values.add(value);
      }
    }
    if (values.isEmpty) {
      throw FormatException('Поле $fieldName не содержит значений: $raw');
    }
    return values;
  }

  static int _parsePositiveInt(String raw, String fieldName, String what) {
    if (raw.isEmpty || !RegExp(r'^\d+$').hasMatch(raw)) {
      throw FormatException('Некорректный $what "$raw" в поле $fieldName');
    }
    final value = int.tryParse(raw);
    if (value == null) {
      throw FormatException('Слишком большое число "$raw" в поле $fieldName');
    }
    return value;
  }

  bool _dayMatches(DateTime day) {
    final dom = _daysOfMonth.contains(day.day);
    final dow = _daysOfWeek.contains(day.weekday % 7);
    if (_domRestricted && _dowRestricted) {
      return dom || dow;
    }
    return dom && dow;
  }

  /// Совпадает ли время (с точностью до минуты) с расписанием.
  bool matches(DateTime time) {
    if (!_months.contains(time.month)) {
      return false;
    }
    if (!_hours.contains(time.hour)) {
      return false;
    }
    if (!_minutes.contains(time.minute)) {
      return false;
    }
    return _dayMatches(time);
  }

  /// Ближайшее срабатывание строго после [after].
  ///
  /// Возвращает `null`, если в пределах [maxSearchDays] дат нет совпадений
  /// (например, `0 0 31 2 *`).
  DateTime? nextRun(DateTime after, {int maxSearchDays = 366 * 8}) {
    final isUtc = after.isUtc;
    final baseMinute = _buildDateTime(
      after.year,
      after.month,
      after.day,
      after.hour,
      after.minute,
      second: after.second,
      millisecond: after.millisecond,
      microsecond: after.microsecond,
      isUtc: isUtc,
    );
    final startMinute = baseMinute.add(const Duration(minutes: 1));
    final startDay = _buildDateTime(
      startMinute.year,
      startMinute.month,
      startMinute.day,
      0,
      0,
      isUtc: isUtc,
    );
    final sortedHours = _hours.toList()..sort();
    final sortedMinutes = _minutes.toList()..sort();
    for (var offset = 0; offset <= maxSearchDays; offset++) {
      final day = _buildDateTime(
        startDay.year,
        startDay.month,
        startDay.day + offset,
        0,
        0,
        isUtc: isUtc,
      );
      if (!_months.contains(day.month)) {
        continue;
      }
      if (!_dayMatches(day)) {
        continue;
      }
      for (final hour in sortedHours) {
        for (final minute in sortedMinutes) {
          final candidate = _buildDateTime(
            day.year,
            day.month,
            day.day,
            hour,
            minute,
            isUtc: isUtc,
          );
          if (candidate.isAfter(after)) {
            return candidate;
          }
        }
      }
    }
    return null;
  }

  @override
  String toString() => expression;
}

DateTime _buildDateTime(
  int year,
  int month,
  int day,
  int hour,
  int minute, {
  int second = 0,
  int millisecond = 0,
  int microsecond = 0,
  bool isUtc = false,
}) {
  return isUtc
      ? DateTime.utc(
          year,
          month,
          day,
          hour,
          minute,
          second,
          millisecond,
          microsecond,
        )
      : DateTime(
          year,
          month,
          day,
          hour,
          minute,
          second,
          millisecond,
          microsecond,
        );
}
