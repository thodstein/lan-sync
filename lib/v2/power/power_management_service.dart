/// Сервис управления питанием ПК LAN Sync v2.0 (Windows Session 0 / OmniCore).
library;

import 'dart:async';

import 'package:drift/drift.dart' show OrderingTerm, Value;
import 'package:flutter/services.dart';

import '../../core/database/app_database.dart';
import '../../core/utils/native_bridge.dart';
import 'power_models.dart';
import 'power_schedule_engine.dart';

/// Действие перехода питания, выполняемое платформенным адаптером.
enum PowerTransitionAction {
  wake('wake'),
  sleep('sleep'),
  hibernate('hibernate'),
  shutdown('shutdown');

  const PowerTransitionAction(this.wireName);

  final String wireName;

  static PowerTransitionAction parse(String raw) {
    for (final value in values) {
      if (value.wireName == raw) {
        return value;
      }
    }
    throw FormatException('Неизвестное действие питания: $raw');
  }

  static PowerTransitionAction fromTarget(PowerTargetState target) {
    switch (target) {
      case PowerTargetState.hibernate:
        return PowerTransitionAction.hibernate;
      case PowerTargetState.sleep:
        return PowerTransitionAction.sleep;
      case PowerTargetState.shutdown:
        return PowerTransitionAction.shutdown;
    }
  }
}

/// Диагностика платформы питания (PowerPlatformRole/ACPI S0/S4/WoWLAN).
class PowerPlatformDiagnostics {
  const PowerPlatformDiagnostics({
    this.platformRole = 'UNKNOWN',
    this.acpiS0LowPowerIdle = false,
    this.acpiS4Supported = false,
    this.wowLanSupported = false,
    this.hibernateEnabled = false,
    this.rtcWakeConfigured = false,
    this.serviceInstalled = false,
    this.serviceRunning = false,
    this.wakeTaskName,
    this.wakeTaskAtMs,
    this.methodChannelAvailable = true,
  });

  final String platformRole;
  final bool acpiS0LowPowerIdle;
  final bool acpiS4Supported;
  final bool wowLanSupported;
  final bool hibernateEnabled;
  final bool rtcWakeConfigured;
  final bool serviceInstalled;
  final bool serviceRunning;
  final String? wakeTaskName;
  final int? wakeTaskAtMs;
  final bool methodChannelAvailable;

  Map<String, Object?> toJson() => <String, Object?>{
    'platformRole': platformRole,
    'acpiS0LowPowerIdle': acpiS0LowPowerIdle,
    'acpiS4Supported': acpiS4Supported,
    'wowLanSupported': wowLanSupported,
    'hibernateEnabled': hibernateEnabled,
    'rtcWakeConfigured': rtcWakeConfigured,
    'serviceInstalled': serviceInstalled,
    'serviceRunning': serviceRunning,
    if (wakeTaskName != null) 'wakeTaskName': wakeTaskName,
    if (wakeTaskAtMs != null) 'wakeTaskAtMs': wakeTaskAtMs,
    'methodChannelAvailable': methodChannelAvailable,
  };
}

/// Снимок питания/ввода от платформы (GetSystemPowerStatus/GetLastInputInfo).
class PowerPlatformStatus {
  const PowerPlatformStatus({
    this.batteryPercent,
    this.onAcPower = true,
    this.lastInputAtMs,
    this.activeConsoleSessionId,
    this.nowMs,
  });

  final int? batteryPercent;
  final bool onAcPower;
  final int? lastInputAtMs;
  final int? activeConsoleSessionId;
  final int? nowMs;
}

/// Статистика фоновых задач для движка питания.
class PowerRuntimeStats {
  const PowerRuntimeStats({
    this.queueDepth = 0,
    this.trafficBytes = 0,
    this.pendingDownloads = 0,
  });

  final int queueDepth;
  final int trafficBytes;
  final int pendingDownloads;
}

typedef PowerRuntimeStatsProvider = Future<PowerRuntimeStats> Function();

/// Абстракция платформенного слоя питания (Session 0, Win32/PowrProf/ITaskService).
abstract class PowerPlatformAdapter {
  /// `true` — службой/настройкой владеет OmniCore PowerHost (вторая Session 0
  /// не устанавливается).
  bool get isHostManaged;

  Future<PowerPlatformDiagnostics> getDiagnostics();

  Future<PowerPlatformStatus> getStatus();

  Future<void> setExecutionState({
    required bool systemRequired,
    required bool displayRequired,
    required bool continuous,
  });

  Future<void> applyWakeTimer({required int wakeAtMs, required bool wakeToRun});

  Future<void> transition(PowerTransitionAction action, {String reason = ''});

  Future<void> installAndStartService();

  Future<void> enableHibernate();

  Future<void> configureRtcWake();

  Future<void> registerWakeTask({
    required String taskName,
    required int wakeAtMs,
  });
}

/// Адаптер к MethodChannel `lan_sync/native` (Windows-нативный слой).
class NativeBridgePowerAdapter implements PowerPlatformAdapter {
  NativeBridgePowerAdapter({MethodChannel? channel})
    : _channel = channel ?? NativeBridge.channel;

  final MethodChannel _channel;

  @override
  bool get isHostManaged => false;

  Future<Map<String, dynamic>?> _invokeMap(
    String method, [
    Map<String, dynamic>? arguments,
  ]) async {
    try {
      final result = await _channel.invokeMethod<dynamic>(method, arguments);
      if (result is Map) {
        return Map<String, dynamic>.from(result);
      }
      return null;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<void> _invokeRequired(
    String method, [
    Map<String, dynamic>? arguments,
  ]) async {
    try {
      await _channel.invokeMethod<dynamic>(method, arguments);
    } on MissingPluginException {
      throw StateError('Нативный канал $method недоступен');
    } on PlatformException catch (error) {
      throw StateError(
        'Нативный вызов $method завершился ошибкой: ${error.code}',
      );
    }
  }

  @override
  Future<PowerPlatformDiagnostics> getDiagnostics() async {
    // Windows-раннер возвращает {available, role, roleCode, source};
    // совместимые поля diagnostics принимаются от OmniCore/других хостов.
    final map = await _invokeMap('powerGetPlatformRole');
    if (map == null) {
      return const PowerPlatformDiagnostics(methodChannelAvailable: false);
    }
    final nested = map['diagnostics'];
    final source = nested is Map ? Map<String, dynamic>.from(nested) : map;
    bool flag(String key) => source[key] == true || source[key] == 1;
    int? intOrNull(String key) {
      final raw = source[key];
      if (raw is int) {
        return raw;
      }
      if (raw is num) {
        return raw.toInt();
      }
      return null;
    }

    final roleRaw =
        source['platformRole'] ??
        source['role'] ??
        source['roleCode'] ??
        'UNKNOWN';
    return PowerPlatformDiagnostics(
      platformRole: '$roleRaw',
      acpiS0LowPowerIdle: flag('acpiS0LowPowerIdle') || flag('acpiS0'),
      acpiS4Supported: flag('acpiS4Supported') || flag('acpiS4'),
      wowLanSupported: flag('wowLanSupported') || flag('wowLan'),
      hibernateEnabled: flag('hibernateEnabled'),
      rtcWakeConfigured: flag('rtcWakeConfigured'),
      serviceInstalled: flag('serviceInstalled'),
      serviceRunning: flag('serviceRunning'),
      wakeTaskName: source['wakeTaskName'] as String?,
      wakeTaskAtMs: intOrNull('wakeTaskAtMs'),
    );
  }

  @override
  Future<PowerPlatformStatus> getStatus() async {
    final map = await _invokeMap('powerGetStatus');
    if (map == null) {
      return const PowerPlatformStatus();
    }
    int? intOrNull(Map<String, dynamic> source, String key) {
      final raw = source[key];
      if (raw is int) {
        return raw;
      }
      if (raw is num) {
        return raw.toInt();
      }
      return null;
    }

    final nowMs = intOrNull(map, 'nowMs');
    final onAcRaw =
        map['onAcPower'] ??
        map['acOnline'] ??
        map['acLineStatus'] ??
        map['onAc'];
    final onAc = onAcRaw is bool
        ? onAcRaw
        : (onAcRaw is num ? onAcRaw != 0 : true);
    final battery = intOrNull(map, 'batteryPercent');
    var lastInputAtMs = intOrNull(map, 'lastInputAtMs');
    if (lastInputAtMs == null) {
      final idle = await _invokeMap('powerGetLastInputMs');
      final idleMs = idle == null ? null : intOrNull(idle, 'idleMs');
      if (idleMs != null) {
        final effectiveNow = nowMs ?? DateTime.now().millisecondsSinceEpoch;
        lastInputAtMs = effectiveNow - idleMs;
      }
    }
    return PowerPlatformStatus(
      batteryPercent: battery == null || battery < 0 ? null : battery,
      onAcPower: onAc,
      lastInputAtMs: lastInputAtMs,
      activeConsoleSessionId: intOrNull(map, 'activeConsoleSessionId'),
      nowMs: nowMs,
    );
  }

  @override
  Future<void> setExecutionState({
    required bool systemRequired,
    required bool displayRequired,
    required bool continuous,
  }) {
    // Win32-флаги SetThreadExecutionState (ES_CONTINUOUS=0x80000000,
    // ES_SYSTEM_REQUIRED=0x1, ES_DISPLAY_REQUIRED=0x2).
    const int esContinuous = 0x80000000;
    const int esSystemRequired = 0x00000001;
    const int esDisplayRequired = 0x00000002;
    var flags = 0;
    if (continuous) {
      flags |= esContinuous;
    }
    if (systemRequired) {
      flags |= esSystemRequired;
    }
    if (displayRequired) {
      flags |= esDisplayRequired;
    }
    return _invokeRequired('powerSetThreadExecutionState', <String, dynamic>{
      'flags': flags,
    });
  }

  @override
  Future<void> applyWakeTimer({
    required int wakeAtMs,
    required bool wakeToRun,
  }) {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final delaySeconds = ((wakeAtMs - nowMs) / 1000).ceil().clamp(1, 604800);
    return _invokeRequired('powerApplyWakeTimer', <String, dynamic>{
      'delaySeconds': delaySeconds,
      'wakeToRun': wakeToRun,
      'allowDisplay': false,
    });
  }

  @override
  Future<void> transition(PowerTransitionAction action, {String reason = ''}) {
    if (action == PowerTransitionAction.wake) {
      // Пробуждение выполняет RTC/таймер, а не переход состояния.
      return Future<void>.value();
    }
    return _invokeRequired('powerTransition', <String, dynamic>{
      'state': action.wireName,
      'confirmed': true,
      'reason': reason,
      'timeoutSeconds': 0,
    });
  }

  @override
  Future<void> installAndStartService() =>
      _invokeRequired('powerInstallSession0Service');

  @override
  Future<void> enableHibernate() async {
    // Нативный системный инструмент Windows; без shell-интерполяции.
    if (!NativeBridge.isWindows) {
      throw StateError('Служба питания доступна только в Windows');
    }
    final result = await NativeBridge.processRunner.run(
      'powercfg.exe',
      <String>['/hibernate', 'on'],
    );
    if (result.exitCode != 0) {
      throw StateError(
        'powercfg /hibernate on завершился с кодом ${result.exitCode}',
      );
    }
  }

  @override
  Future<void> configureRtcWake() async {
    if (!NativeBridge.isWindows) {
      throw StateError('Служба питания доступна только в Windows');
    }
    // RTCWAKE=1 для активной схемы электропитания (SUB_SLEEP).
    const args = <List<String>>[
      <String>[
        '/setacvalueindex',
        'SCHEME_CURRENT',
        'SUB_SLEEP',
        'RTCWAKE',
        '1',
      ],
      <String>[
        '/setdcvalueindex',
        'SCHEME_CURRENT',
        'SUB_SLEEP',
        'RTCWAKE',
        '1',
      ],
      <String>['/setactive', 'SCHEME_CURRENT'],
    ];
    for (final cmd in args) {
      final result = await NativeBridge.processRunner.run('powercfg.exe', cmd);
      if (result.exitCode != 0) {
        throw StateError(
          'powercfg ${cmd.join(' ')} завершился с кодом ${result.exitCode}',
        );
      }
    }
  }

  @override
  Future<void> registerWakeTask({
    required String taskName,
    required int wakeAtMs,
  }) => _invokeRequired('powerRegisterWakeTask', <String, dynamic>{
    'taskName': taskName,
    'wakeAtMs': wakeAtMs,
  });
}

/// Фейковый платформенный адаптер для тестов и локальных сценариев.
class FakePowerPlatformAdapter implements PowerPlatformAdapter {
  FakePowerPlatformAdapter({
    this.isHostManaged = false,
    DateTime Function()? clock,
    PowerPlatformDiagnostics? diagnostics,
    PowerPlatformStatus? status,
    this.failInstallService = false,
    this.failHibernate = false,
    this.failRtcWake = false,
    this.failWakeTask = false,
    this.failStatus = false,
  }) : _clock = clock ?? DateTime.now,
       _diagnostics =
           diagnostics ??
           const PowerPlatformDiagnostics(
             platformRole: 'LAPTOP',
             acpiS0LowPowerIdle: true,
             acpiS4Supported: true,
             wowLanSupported: true,
           ),
       _status =
           status ??
           const PowerPlatformStatus(
             batteryPercent: 85,
             onAcPower: true,
             activeConsoleSessionId: 1,
           );

  @override
  final bool isHostManaged;
  final DateTime Function() _clock;

  PowerPlatformDiagnostics _diagnostics;
  PowerPlatformStatus _status;

  bool failInstallService;
  bool failHibernate;
  bool failRtcWake;
  bool failWakeTask;
  bool failStatus;

  final List<String> calls = <String>[];
  final List<({bool systemRequired, bool displayRequired, bool continuous})>
  executionStates =
      <({bool systemRequired, bool displayRequired, bool continuous})>[];
  final List<({int wakeAtMs, bool wakeToRun})> wakeTimers =
      <({int wakeAtMs, bool wakeToRun})>[];
  final List<({PowerTransitionAction action, String reason})> transitions =
      <({PowerTransitionAction action, String reason})>[];
  final List<({String taskName, int wakeAtMs})> wakeTasks =
      <({String taskName, int wakeAtMs})>[];

  @override
  Future<PowerPlatformDiagnostics> getDiagnostics() async {
    calls.add('getDiagnostics');
    return _diagnostics;
  }

  @override
  Future<PowerPlatformStatus> getStatus() async {
    calls.add('getStatus');
    if (failStatus) {
      throw StateError('Не удалось получить статус питания');
    }
    return _status;
  }

  void setStatus(PowerPlatformStatus status) {
    _status = status;
  }

  void setDiagnostics(PowerPlatformDiagnostics diagnostics) {
    _diagnostics = diagnostics;
  }

  @override
  Future<void> setExecutionState({
    required bool systemRequired,
    required bool displayRequired,
    required bool continuous,
  }) async {
    calls.add('setExecutionState');
    executionStates.add((
      systemRequired: systemRequired,
      displayRequired: displayRequired,
      continuous: continuous,
    ));
  }

  @override
  Future<void> applyWakeTimer({
    required int wakeAtMs,
    required bool wakeToRun,
  }) async {
    calls.add('applyWakeTimer');
    wakeTimers.add((wakeAtMs: wakeAtMs, wakeToRun: wakeToRun));
  }

  @override
  Future<void> transition(
    PowerTransitionAction action, {
    String reason = '',
  }) async {
    calls.add('transition:${action.wireName}');
    transitions.add((action: action, reason: reason));
  }

  @override
  Future<void> installAndStartService() async {
    calls.add('installAndStartService');
    if (failInstallService) {
      throw StateError('Не удалось установить службу Session 0');
    }
    _diagnostics = PowerPlatformDiagnostics(
      platformRole: _diagnostics.platformRole,
      acpiS0LowPowerIdle: _diagnostics.acpiS0LowPowerIdle,
      acpiS4Supported: _diagnostics.acpiS4Supported,
      wowLanSupported: _diagnostics.wowLanSupported,
      hibernateEnabled: _diagnostics.hibernateEnabled,
      rtcWakeConfigured: _diagnostics.rtcWakeConfigured,
      serviceInstalled: true,
      serviceRunning: true,
      wakeTaskName: _diagnostics.wakeTaskName,
      wakeTaskAtMs: _diagnostics.wakeTaskAtMs,
      methodChannelAvailable: _diagnostics.methodChannelAvailable,
    );
  }

  @override
  Future<void> enableHibernate() async {
    calls.add('enableHibernate');
    if (failHibernate) {
      throw StateError('powercfg /hibernate on завершился ошибкой');
    }
    _diagnostics = PowerPlatformDiagnostics(
      platformRole: _diagnostics.platformRole,
      acpiS0LowPowerIdle: _diagnostics.acpiS0LowPowerIdle,
      acpiS4Supported: _diagnostics.acpiS4Supported,
      wowLanSupported: _diagnostics.wowLanSupported,
      hibernateEnabled: true,
      rtcWakeConfigured: _diagnostics.rtcWakeConfigured,
      serviceInstalled: _diagnostics.serviceInstalled,
      serviceRunning: _diagnostics.serviceRunning,
      wakeTaskName: _diagnostics.wakeTaskName,
      wakeTaskAtMs: _diagnostics.wakeTaskAtMs,
      methodChannelAvailable: _diagnostics.methodChannelAvailable,
    );
  }

  @override
  Future<void> configureRtcWake() async {
    calls.add('configureRtcWake');
    if (failRtcWake) {
      throw StateError('PowrProf RTCWAKE завершился ошибкой');
    }
    _diagnostics = PowerPlatformDiagnostics(
      platformRole: _diagnostics.platformRole,
      acpiS0LowPowerIdle: _diagnostics.acpiS0LowPowerIdle,
      acpiS4Supported: _diagnostics.acpiS4Supported,
      wowLanSupported: _diagnostics.wowLanSupported,
      hibernateEnabled: _diagnostics.hibernateEnabled,
      rtcWakeConfigured: true,
      serviceInstalled: _diagnostics.serviceInstalled,
      serviceRunning: _diagnostics.serviceRunning,
      wakeTaskName: _diagnostics.wakeTaskName,
      wakeTaskAtMs: _diagnostics.wakeTaskAtMs,
      methodChannelAvailable: _diagnostics.methodChannelAvailable,
    );
  }

  @override
  Future<void> registerWakeTask({
    required String taskName,
    required int wakeAtMs,
  }) async {
    calls.add('registerWakeTask');
    if (failWakeTask) {
      throw StateError('ITaskService WakeToRun завершился ошибкой');
    }
    wakeTasks.add((taskName: taskName, wakeAtMs: wakeAtMs));
    _diagnostics = PowerPlatformDiagnostics(
      platformRole: _diagnostics.platformRole,
      acpiS0LowPowerIdle: _diagnostics.acpiS0LowPowerIdle,
      acpiS4Supported: _diagnostics.acpiS4Supported,
      wowLanSupported: _diagnostics.wowLanSupported,
      hibernateEnabled: _diagnostics.hibernateEnabled,
      rtcWakeConfigured: _diagnostics.rtcWakeConfigured,
      serviceInstalled: _diagnostics.serviceInstalled,
      serviceRunning: _diagnostics.serviceRunning,
      wakeTaskName: taskName,
      wakeTaskAtMs: wakeAtMs,
      methodChannelAvailable: _diagnostics.methodChannelAvailable,
    );
  }

  /// Текущее время платформы (для тестовых снимков).
  int get nowMs => _clock().millisecondsSinceEpoch;
}

// ---------------------------------------------------------------------------
// OneClickPowerSetup
// ---------------------------------------------------------------------------

class PowerSetupStep {
  const PowerSetupStep({
    required this.id,
    required this.title,
    required this.status,
    required this.message,
  });

  final String id;
  final String title;

  /// `ok`, `already`, `failed`, `skipped`.
  final String status;
  final String message;

  bool get ok => status == 'ok' || status == 'already' || status == 'skipped';
  bool get alreadyConfigured => status == 'already';

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'title': title,
    'status': status,
    'message': message,
  };
}

class OneClickPowerSetupReport {
  const OneClickPowerSetupReport({
    required this.ok,
    required this.alreadyConfigured,
    required this.steps,
    required this.diagnostics,
    required this.timestampMs,
  });

  final bool ok;
  final bool alreadyConfigured;
  final List<PowerSetupStep> steps;
  final PowerPlatformDiagnostics diagnostics;
  final int timestampMs;

  Map<String, Object?> toJson() => <String, Object?>{
    'ok': ok,
    'alreadyConfigured': alreadyConfigured,
    'steps': steps.map((step) => step.toJson()).toList(growable: false),
    'diagnostics': diagnostics.toJson(),
    'timestampMs': timestampMs,
  };
}

/// Пошаговый идемпотентный сетап питания с подтверждением пользователя.
class OneClickPowerSetup {
  OneClickPowerSetup({required this.adapter, DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final PowerPlatformAdapter adapter;
  final DateTime Function() _clock;

  Future<OneClickPowerSetupReport> run({
    required bool consentGranted,
    bool enableHibernate = true,
    bool configureRtcWake = true,
    bool registerWakeTask = true,
    int? nextWakeAtMs,
    String taskName = 'LanSyncPowerService',
    bool force = false,
  }) async {
    final steps = <PowerSetupStep>[];
    var diagnostics = await _safeDiagnostics();

    if (!consentGranted) {
      steps.add(
        const PowerSetupStep(
          id: 'consent',
          title: 'Согласие пользователя',
          status: 'failed',
          message: 'Требуется явное подтверждение пользователя на управление питанием',
        ),
      );
      return OneClickPowerSetupReport(
        ok: false,
        alreadyConfigured: false,
        steps: List<PowerSetupStep>.unmodifiable(steps),
        diagnostics: diagnostics,
        timestampMs: _clock().millisecondsSinceEpoch,
      );
    }
    steps.add(
      const PowerSetupStep(
        id: 'consent',
        title: 'Согласие пользователя',
        status: 'ok',
        message: 'Согласие подтверждено',
      ),
    );
    steps.add(
      PowerSetupStep(
        id: 'diagnostics',
        title: 'Диагностика платформы',
        status: 'ok',
        message:
            'Роль: ${diagnostics.platformRole}; ACPI S0 Low Power Idle: '
            '${diagnostics.acpiS0LowPowerIdle ? 'да' : 'нет'}; S4: '
            '${diagnostics.acpiS4Supported ? 'да' : 'нет'}; WoWLAN: '
            '${diagnostics.wowLanSupported ? 'да' : 'нет'}',
      ),
    );

    var allAlready = true;
    var anyFailed = false;

    // Шаг 1: служба Session 0 / PowerHost.
    if (adapter.isHostManaged) {
      try {
        await adapter.installAndStartService();
        steps.add(
          const PowerSetupStep(
            id: 'service',
            title: 'Служба питания',
            status: 'already',
            message:
                'Используется служба OmniCore PowerHost — вторая служба '
                'Session 0 не устанавливается',
          ),
        );
      } catch (error) {
        anyFailed = true;
        allAlready = false;
        steps.add(
          PowerSetupStep(
            id: 'service',
            title: 'Служба питания',
            status: 'failed',
            message: _safeError(error),
          ),
        );
      }
    } else if (!force &&
        diagnostics.serviceInstalled &&
        diagnostics.serviceRunning) {
      steps.add(
        const PowerSetupStep(
          id: 'service',
          title: 'Служба питания',
          status: 'already',
          message: 'Служба Session 0 уже установлена и запущена',
        ),
      );
    } else {
      allAlready = false;
      try {
        await adapter.installAndStartService();
        steps.add(
          const PowerSetupStep(
            id: 'service',
            title: 'Служба питания',
            status: 'ok',
            message: 'Служба Session 0 установлена и запущена',
          ),
        );
      } catch (error) {
        anyFailed = true;
        steps.add(
          PowerSetupStep(
            id: 'service',
            title: 'Служба питания',
            status: 'failed',
            message: _safeError(error),
          ),
        );
      }
    }

    // Шаг 2: гибернация S4.
    if (!enableHibernate) {
      steps.add(
        const PowerSetupStep(
          id: 'hibernate',
          title: 'Гибернация S4',
          status: 'skipped',
          message: 'Отключено пользователем',
        ),
      );
    } else if (!force && diagnostics.hibernateEnabled) {
      steps.add(
        const PowerSetupStep(
          id: 'hibernate',
          title: 'Гибернация S4',
          status: 'already',
          message: 'Гибернация уже включена',
        ),
      );
    } else {
      allAlready = false;
      try {
        await adapter.enableHibernate();
        steps.add(
          const PowerSetupStep(
            id: 'hibernate',
            title: 'Гибернация S4',
            status: 'ok',
            message: 'Гибернация включена (powercfg /hibernate on)',
          ),
        );
      } catch (error) {
        anyFailed = true;
        steps.add(
          PowerSetupStep(
            id: 'hibernate',
            title: 'Гибернация S4',
            status: 'failed',
            message: _safeError(error),
          ),
        );
      }
    }

    // Шаг 3: RTCWAKE через PowrProf.
    if (!configureRtcWake) {
      steps.add(
        const PowerSetupStep(
          id: 'rtc_wake',
          title: 'RTCWAKE',
          status: 'skipped',
          message: 'Отключено пользователем',
        ),
      );
    } else if (!force && diagnostics.rtcWakeConfigured) {
      steps.add(
        const PowerSetupStep(
          id: 'rtc_wake',
          title: 'RTCWAKE',
          status: 'already',
          message: 'RTCWAKE уже настроен',
        ),
      );
    } else {
      allAlready = false;
      try {
        await adapter.configureRtcWake();
        steps.add(
          const PowerSetupStep(
            id: 'rtc_wake',
            title: 'RTCWAKE',
            status: 'ok',
            message: 'RTCWAKE=1 настроен через PowrProf (SUB_SLEEP)',
          ),
        );
      } catch (error) {
        anyFailed = true;
        steps.add(
          PowerSetupStep(
            id: 'rtc_wake',
            title: 'RTCWAKE',
            status: 'failed',
            message: _safeError(error),
          ),
        );
      }
    }

    // Шаг 4: ITaskService WakeToRun.
    if (!registerWakeTask) {
      steps.add(
        const PowerSetupStep(
          id: 'wake_task',
          title: 'WakeToRun',
          status: 'skipped',
          message: 'Отключено пользователем',
        ),
      );
    } else if (nextWakeAtMs == null) {
      steps.add(
        const PowerSetupStep(
          id: 'wake_task',
          title: 'WakeToRun',
          status: 'ok',
          message:
              'Ближайшее расписание не задано — WakeToRun будет применён '
              'при первом планировании',
        ),
      );
    } else if (!force &&
        diagnostics.wakeTaskName == taskName &&
        diagnostics.wakeTaskAtMs == nextWakeAtMs) {
      steps.add(
        const PowerSetupStep(
          id: 'wake_task',
          title: 'WakeToRun',
          status: 'already',
          message: 'Задача WakeToRun уже зарегистрирована',
        ),
      );
    } else {
      allAlready = false;
      try {
        await adapter.registerWakeTask(
          taskName: taskName,
          wakeAtMs: nextWakeAtMs,
        );
        steps.add(
          const PowerSetupStep(
            id: 'wake_task',
            title: 'WakeToRun',
            status: 'ok',
            message: 'Задача ITaskService WakeToRun зарегистрирована',
          ),
        );
      } catch (error) {
        anyFailed = true;
        steps.add(
          PowerSetupStep(
            id: 'wake_task',
            title: 'WakeToRun',
            status: 'failed',
            message: _safeError(error),
          ),
        );
      }
    }

    diagnostics = await _safeDiagnostics();
    final ok = !anyFailed;
    return OneClickPowerSetupReport(
      ok: ok,
      alreadyConfigured: ok && allAlready,
      steps: List<PowerSetupStep>.unmodifiable(steps),
      diagnostics: diagnostics,
      timestampMs: _clock().millisecondsSinceEpoch,
    );
  }

  Future<PowerPlatformDiagnostics> _safeDiagnostics() async {
    try {
      return await adapter.getDiagnostics();
    } catch (_) {
      return const PowerPlatformDiagnostics(methodChannelAvailable: false);
    }
  }

  String _safeError(Object error) {
    final text = '$error';
    return text.length > 160 ? '${text.substring(0, 160)}…' : text;
  }
}

// ---------------------------------------------------------------------------
// PowerServiceController
// ---------------------------------------------------------------------------

class PowerJournalEntry {
  const PowerJournalEntry({
    required this.timestampMs,
    required this.type,
    required this.message,
  });

  final int timestampMs;
  final String type;
  final String message;

  Map<String, Object?> toJson() => <String, Object?>{
    'timestampMs': timestampMs,
    'type': type,
    'message': message,
  };
}

class PowerUserPrompt {
  const PowerUserPrompt({
    required this.scheduleId,
    required this.reason,
    required this.deadlineMs,
    required this.options,
  });

  final String scheduleId;
  final String reason;
  final int deadlineMs;
  final List<String> options;
}

/// Контроллер службы питания: расписания из БД, тик, применение решений, KV.
class PowerServiceController {
  PowerServiceController({
    required AppDatabase db,
    required PowerPlatformAdapter adapter,
    PowerRuntimeStatsProvider? statsProvider,
    this.onUserPrompt,
    this.freezeBackgroundTasks,
    DateTime Function()? clock,
    OneClickPowerSetup? setup,
    this.onJournal,
  }) : _db = db,
       _adapter = adapter,
       _statsProvider = statsProvider,
       _clock = clock ?? DateTime.now,
       setup =
           setup ??
           OneClickPowerSetup(adapter: adapter, clock: clock ?? DateTime.now);

  final AppDatabase _db;
  final PowerPlatformAdapter _adapter;
  final PowerRuntimeStatsProvider? _statsProvider;
  final void Function(PowerUserPrompt prompt)? onUserPrompt;
  final Future<void> Function()? freezeBackgroundTasks;
  final DateTime Function() _clock;
  final OneClickPowerSetup setup;
  final void Function(PowerJournalEntry entry)? onJournal;

  final Map<String, PowerScheduleEngine> _engines =
      <String, PowerScheduleEngine>{};
  final List<PowerJournalEntry> _journal = <PowerJournalEntry>[];
  int? _lastArmedWakeAtMs;

  List<PowerJournalEntry> get journal =>
      List<PowerJournalEntry>.unmodifiable(_journal);

  PowerPlatformAdapter get adapter => _adapter;

  DateTime get now => _clock();

  void _journalAdd(String type, String message) {
    final entry = PowerJournalEntry(
      timestampMs: _clock().millisecondsSinceEpoch,
      type: type,
      message: message,
    );
    _journal.add(entry);
    if (_journal.length > 300) {
      _journal.removeAt(0);
    }
    onJournal?.call(entry);
  }

  // -------------------------------------------------------------------------
  // CRUD расписаний (Drift)
  // -------------------------------------------------------------------------

  static PowerScheduleSpec specFromRow(PowerSchedule row) {
    final duration = row.activeDurationMinutes.clamp(
      PowerScheduleSpec.minActiveDurationMinutes,
      PowerScheduleSpec.maxActiveDurationMinutes,
    );
    PowerPolicy policy;
    try {
      policy = PowerPolicy.parse(row.policy);
    } on FormatException {
      policy = PowerPolicy.smartSyncWithCap;
    }
    PowerTargetState target;
    try {
      target = PowerTargetState.parse(row.targetState);
    } on FormatException {
      target = PowerTargetState.hibernate;
    }
    return PowerScheduleSpec(
      id: row.id,
      name: row.name.trim().isEmpty ? row.id : row.name,
      cronExpression: row.cronExpression,
      intervalMinutes: row.intervalMinutes,
      oneTimeAtMs: row.oneTimeAtMs,
      activeDurationMinutes: duration,
      policy: policy,
      targetState: target,
      enabled: row.enabled,
      createdAtMs: row.createdAtMs,
      updatedAtMs: row.updatedAtMs,
      lastTriggeredAtMs: row.lastTriggeredAtMs,
    );
  }

  PowerSchedulesCompanion _toCompanion(PowerScheduleSpec spec) {
    return PowerSchedulesCompanion(
      id: Value(spec.id),
      name: Value(spec.name),
      cronExpression: Value(spec.cronExpression),
      intervalMinutes: Value(spec.intervalMinutes),
      oneTimeAtMs: Value(spec.oneTimeAtMs),
      activeDurationMinutes: Value(spec.activeDurationMinutes),
      policy: Value(spec.policy.wireName),
      targetState: Value(spec.targetState.wireName),
      enabled: Value(spec.enabled),
      createdAtMs: Value(spec.createdAtMs),
      updatedAtMs: Value(spec.updatedAtMs),
      lastTriggeredAtMs: Value(spec.lastTriggeredAtMs),
    );
  }

  Future<PowerScheduleSpec> saveSchedule(PowerScheduleSpec spec) async {
    spec.ensureValid();
    final nowMs = _clock().millisecondsSinceEpoch;
    final existing = await (_db.select(
      _db.powerSchedules,
    )..where((table) => table.id.equals(spec.id))).getSingleOrNull();
    final saved = spec.copyWith(
      createdAtMs:
          existing?.createdAtMs ??
          (spec.createdAtMs > 0 ? spec.createdAtMs : nowMs),
      updatedAtMs: nowMs,
      lastTriggeredAtMs: spec.lastTriggeredAtMs ?? existing?.lastTriggeredAtMs,
      clearLastTriggered:
          spec.lastTriggeredAtMs == null && existing?.lastTriggeredAtMs == null,
    );
    await _db
        .into(_db.powerSchedules)
        .insertOnConflictUpdate(_toCompanion(saved));
    return saved;
  }

  Future<void> deleteSchedule(String id) async {
    await (_db.delete(
      _db.powerSchedules,
    )..where((table) => table.id.equals(id))).go();
    _engines.remove(id)?.reset();
  }

  Future<PowerScheduleSpec?> getSchedule(String id) async {
    final row = await (_db.select(
      _db.powerSchedules,
    )..where((table) => table.id.equals(id))).getSingleOrNull();
    return row == null ? null : specFromRow(row);
  }

  Future<List<PowerScheduleSpec>> loadSchedules() async {
    final rows = await (_db.select(
      _db.powerSchedules,
    )..orderBy([(table) => OrderingTerm(expression: table.createdAtMs)])).get();
    final result = <PowerScheduleSpec>[];
    for (final row in rows) {
      final spec = specFromRow(row);
      if (spec.validate().isEmpty) {
        result.add(spec);
      } else {
        _journalAdd(
          'schedule_skipped',
          'Расписание ${row.id} пропущено: некорректные параметры',
        );
      }
    }
    return result;
  }

  Stream<List<PowerScheduleSpec>> watchSchedules() {
    return _db.select(_db.powerSchedules).watch().map((rows) {
      final result = <PowerScheduleSpec>[];
      for (final row in rows) {
        final spec = specFromRow(row);
        if (spec.validate().isEmpty) {
          result.add(spec);
        }
      }
      return result;
    });
  }

  Future<void> setScheduleEnabled(String id, bool enabled) async {
    final nowMs = _clock().millisecondsSinceEpoch;
    await (_db.update(_db.powerSchedules)..where((t) => t.id.equals(id))).write(
      PowerSchedulesCompanion(
        enabled: Value(enabled),
        updatedAtMs: Value(nowMs),
      ),
    );
  }

  Future<void> markTriggered(String id, {int? atMs}) async {
    final nowMs = atMs ?? _clock().millisecondsSinceEpoch;
    await (_db.update(_db.powerSchedules)..where((t) => t.id.equals(id))).write(
      PowerSchedulesCompanion(
        lastTriggeredAtMs: Value(nowMs),
        updatedAtMs: Value(nowMs),
      ),
    );
  }

  // -------------------------------------------------------------------------
  // Профили и KV
  // -------------------------------------------------------------------------

  Future<PowerProfilesConfig> loadProfiles() async {
    var config = PowerProfilesConfig.defaults();
    final raw = await _db.getKv(KvKeys.v2PowerProfiles);
    if (raw != null && raw.isNotEmpty) {
      try {
        config = PowerProfilesConfig.decode(raw);
      } catch (_) {
        _journalAdd(
          'profiles',
          'Повреждённые профили питания — используются значения по умолчанию',
        );
        config = PowerProfilesConfig.defaults();
      }
    }
    final activeRaw = await _db.getKv(KvKeys.v2PowerActiveProfile);
    if (activeRaw != null && activeRaw.isNotEmpty) {
      try {
        final profile = PowerProfile.parse(activeRaw);
        if (profile != config.activeProfile) {
          config = config.copyWith(activeProfile: profile);
        }
      } catch (_) {
        // Игнорируем повреждённое значение активного профиля.
      }
    }
    return config;
  }

  Future<void> saveProfiles(PowerProfilesConfig config) async {
    for (final settings in config.settings.values) {
      final errors = settings.validate();
      if (errors.isNotEmpty) {
        throw FormatException(
          'Невалидный профиль питания: ${errors.join('; ')}',
        );
      }
    }
    await _db.setKv(KvKeys.v2PowerProfiles, config.encode());
    await _db.setKv(KvKeys.v2PowerActiveProfile, config.activeProfile.wireName);
  }

  Future<void> setActiveProfile(PowerProfile profile) async {
    final config = await loadProfiles();
    await saveProfiles(config.copyWith(activeProfile: profile));
    _journalAdd('profile', 'Активный энергопрофиль: ${profile.label}');
  }

  Future<PowerProfileSettings> currentProfileSettings() async {
    final config = await loadProfiles();
    return config.effectiveFor(config.activeProfile);
  }

  Future<bool> isSetupDone() async =>
      (await _db.getKv(KvKeys.v2PowerSetupDone)) == 'true';

  Future<bool> isServiceInstalled() async =>
      (await _db.getKv(KvKeys.v2PowerServiceInstalled)) == 'true';

  // -------------------------------------------------------------------------
  // OneClickPowerSetup
  // -------------------------------------------------------------------------

  Future<OneClickPowerSetupReport> runOneClickSetup({
    required bool consentGranted,
    int? nextWakeAtMs,
    bool enableHibernate = true,
    bool configureRtcWake = true,
    bool registerWakeTask = true,
    bool force = false,
  }) async {
    final report = await setup.run(
      consentGranted: consentGranted,
      nextWakeAtMs: nextWakeAtMs,
      enableHibernate: enableHibernate,
      configureRtcWake: configureRtcWake,
      registerWakeTask: registerWakeTask,
      force: force,
    );
    for (final step in report.steps) {
      _journalAdd('setup_${step.status}', '${step.title}: ${step.message}');
    }
    if (report.ok) {
      await _db.setKv(KvKeys.v2PowerSetupDone, 'true');
      if (report.diagnostics.serviceInstalled || _adapter.isHostManaged) {
        await _db.setKv(KvKeys.v2PowerServiceInstalled, 'true');
      }
    }
    return report;
  }

  // -------------------------------------------------------------------------
  // Тик и применение решений
  // -------------------------------------------------------------------------

  PowerStateSnapshot _buildSnapshot({
    required DateTime now,
    required PowerPlatformStatus status,
    required PowerRuntimeStats stats,
  }) {
    DateTime? lastInput;
    if (status.lastInputAtMs != null) {
      lastInput = DateTime.fromMillisecondsSinceEpoch(
        status.lastInputAtMs!,
        isUtc: now.isUtc,
      );
    }
    var activeInput = false;
    if (lastInput != null) {
      final diff = now.difference(lastInput);
      activeInput = !diff.isNegative && diff <= const Duration(seconds: 10);
    }
    return PowerStateSnapshot(
      now: now,
      batteryPercent: status.batteryPercent,
      onAcPower: status.onAcPower,
      activeUserInput: activeInput,
      lastUserInputAt: lastInput,
      trafficBytes: stats.trafficBytes,
      queueDepth: stats.queueDepth,
      pendingDownloads: stats.pendingDownloads,
    );
  }

  /// Один шаг планировщика: загрузка расписаний, движок и применение решения.
  Future<PowerDecision> tick([DateTime? nowOverride]) async {
    final now = nowOverride ?? _clock();
    final schedules = await loadSchedules();
    final config = await loadProfiles();
    final profile = config.effectiveFor(config.activeProfile);

    PowerPlatformStatus status;
    try {
      status = await _adapter.getStatus();
    } catch (_) {
      status = PowerPlatformStatus(
        onAcPower: true,
        nowMs: now.millisecondsSinceEpoch,
      );
      _journalAdd(
        'status_error',
        'Не удалось получить статус питания — пропуск тика',
      );
      return PowerDecision.none(reason: 'Статус питания недоступен', at: now);
    }
    final stats = await _statsProvider?.call() ?? const PowerRuntimeStats();
    final snapshot = _buildSnapshot(now: now, status: status, stats: stats);

    // Удаляем движки для исчезнувших расписаний.
    final scheduleIds = schedules.map((s) => s.id).toSet();
    final vanished = _engines.keys
        .where((id) => !scheduleIds.contains(id))
        .toList();
    for (final id in vanished) {
      _engines.remove(id)?.reset();
    }

    // Продолжение активного окна.
    for (final entry in _engines.entries) {
      if (!entry.value.windowActive) {
        continue;
      }
      PowerScheduleSpec? schedule;
      for (final item in schedules) {
        if (item.id == entry.key) {
          schedule = item;
          break;
        }
      }
      if (schedule == null) {
        entry.value.reset();
        continue;
      }
      final decision = entry.value.tick(
        schedule: schedule,
        snapshot: snapshot,
        profile: profile,
      );
      await _applyDecision(entry.value, schedule, decision, now);
      return decision;
    }

    // Поиск сработавшего расписания.
    for (final schedule in schedules) {
      if (!schedule.enabled) {
        continue;
      }
      final engine = _engines.putIfAbsent(
        schedule.id,
        () => PowerScheduleEngine(
          onLog: (message) {
            _journalAdd('engine:${schedule.id}', message);
          },
        ),
      );
      final evaluation = PowerScheduleEngine.evaluateTrigger(
        schedule,
        now: now,
        lastTriggeredAtMs: schedule.lastTriggeredAtMs,
      );
      if (!evaluation.due) {
        continue;
      }
      final decision = engine.tick(
        schedule: schedule,
        snapshot: snapshot,
        profile: profile,
      );
      if (decision.kind == PowerDecisionKind.none) {
        continue;
      }
      await markTriggered(schedule.id, atMs: now.millisecondsSinceEpoch);
      await _applyDecision(engine, schedule, decision, now);
      return decision;
    }

    // Ничего не сработало — вооружаем RTC-таймер на ближайший триггер.
    final enabled = schedules.where((s) => s.enabled).toList();
    final next = PowerScheduleEngine.nextTriggerAmong(
      enabled,
      now: now,
      lastTriggeredByScheduleId: <String, int?>{
        for (final schedule in enabled) schedule.id: schedule.lastTriggeredAtMs,
      },
    );
    if (next != null && next.millisecondsSinceEpoch != _lastArmedWakeAtMs) {
      if (profile.allowRtcWake) {
        try {
          await _adapter.applyWakeTimer(
            wakeAtMs: next.millisecondsSinceEpoch,
            wakeToRun: true,
          );
          _lastArmedWakeAtMs = next.millisecondsSinceEpoch;
          _journalAdd(
            'wake_timer',
            'Таймер пробуждения установлен на ${next.toIso8601String()}',
          );
        } catch (error) {
          _journalAdd(
            'wake_timer_error',
            'Не удалось установить таймер: $error',
          );
        }
      } else {
        _lastArmedWakeAtMs = next.millisecondsSinceEpoch;
        _journalAdd(
          'wake_timer_skipped',
          'Профиль ${profile.profile.label} запрещает RTC-пробуждение',
        );
      }
    }
    return PowerDecision.none(
      reason: 'Нет сработавших расписаний',
      at: now,
      deadline: next,
    );
  }

  Future<void> _applyDecision(
    PowerScheduleEngine engine,
    PowerScheduleSpec schedule,
    PowerDecision decision,
    DateTime now,
  ) async {
    switch (decision.kind) {
      case PowerDecisionKind.none:
        return;
      case PowerDecisionKind.wake:
      case PowerDecisionKind.keepAwake:
      case PowerDecisionKind.stayAwake:
        await _adapter.setExecutionState(
          systemRequired: true,
          displayRequired: false,
          continuous: true,
        );
        _journalAdd(
          'decision:${decision.kind.wireName}',
          '${schedule.id}: ${decision.reason}',
        );
        return;
      case PowerDecisionKind.extend:
        await _adapter.setExecutionState(
          systemRequired: true,
          displayRequired: false,
          continuous: true,
        );
        _journalAdd(
          'decision:extend',
          '${schedule.id}: ${decision.reason} до '
              '${decision.deadline?.toIso8601String() ?? '?'}',
        );
        return;
      case PowerDecisionKind.cancel:
        _journalAdd('decision:cancel', '${schedule.id}: ${decision.reason}');
        return;
      case PowerDecisionKind.requestConfirmation:
        await _adapter.setExecutionState(
          systemRequired: true,
          displayRequired: false,
          continuous: true,
        );
        _journalAdd('decision:confirm', '${schedule.id}: ${decision.reason}');
        onUserPrompt?.call(
          PowerUserPrompt(
            scheduleId: schedule.id,
            reason: decision.reason,
            deadlineMs:
                decision.deadline?.millisecondsSinceEpoch ??
                now.millisecondsSinceEpoch,
            options: const <String>['cancel', 'extend_30'],
          ),
        );
        return;
      case PowerDecisionKind.shutdown:
        final target = decision.targetState ?? schedule.targetState;
        if (decision.freezeTasks) {
          _journalAdd(
            'battery_freeze',
            '${schedule.id}: задачи заморожены (${decision.reason})',
          );
          try {
            await freezeBackgroundTasks?.call();
          } catch (error) {
            _journalAdd('freeze_error', 'Ошибка заморозки задач: $error');
          }
        }
        _journalAdd(
          'decision:shutdown',
          '${schedule.id}: ${decision.reason} → ${target.wireName}',
        );
        try {
          await _adapter.setExecutionState(
            systemRequired: false,
            displayRequired: false,
            continuous: false,
          );
          await _adapter.transition(
            PowerTransitionAction.fromTarget(target),
            reason: decision.reason,
          );
          _journalAdd(
            'transition:${target.wireName}',
            'Выполнен переход ${target.wireName} (${target.acpiState})',
          );
        } catch (error) {
          _journalAdd('transition_error', 'Ошибка перехода питания: $error');
        }
        _lastArmedWakeAtMs = null;
        // Движок уже сбросил активное состояние после shutdown;
        // для cancel/ошибок оставляем окно как есть.
        return;
    }
  }

  /// Пользователь продлил активное окно на [minutes] (по умолчанию 30).
  Future<PowerDecision?> extendActiveWindow({
    int minutes = 30,
    DateTime? nowOverride,
  }) async {
    final now = nowOverride ?? _clock();
    for (final entry in _engines.entries) {
      if (!entry.value.windowActive) {
        continue;
      }
      final schedule = await getSchedule(entry.key);
      if (schedule == null) {
        continue;
      }
      final decision = entry.value.extendWindow(
        now: now,
        extension: Duration(minutes: minutes),
      );
      await _applyDecision(entry.value, schedule, decision, now);
      return decision;
    }
    return null;
  }

  /// Пользователь нажал «Отменить» в запросе подтверждения.
  Future<PowerDecision?> cancelActiveAutoShutdown({
    DateTime? nowOverride,
  }) async {
    final now = nowOverride ?? _clock();
    for (final entry in _engines.entries) {
      if (!entry.value.windowActive) {
        continue;
      }
      final schedule = await getSchedule(entry.key);
      if (schedule == null) {
        continue;
      }
      final decision = entry.value.cancelAutoShutdown(now: now);
      await _applyDecision(entry.value, schedule, decision, now);
      return decision;
    }
    return null;
  }

  void resetEngines() {
    for (final engine in _engines.values) {
      engine.reset();
    }
    _engines.clear();
    _lastArmedWakeAtMs = null;
  }
}
