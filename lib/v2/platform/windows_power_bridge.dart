/// Мост управления питанием Windows (MethodChannel `lan_sync/native`).
///
/// Нативные обработчики в `windows/runner/flutter_window.cpp`:
/// `powerGetStatus`, `powerGetLastInputMs`, `powerSetThreadExecutionState`,
/// `powerGetPlatformRole`, `powerTransition`, `powerApplyWakeTimer`,
/// `powerCancelWakeTimer`. Вне Windows и при ошибках канала методы
/// возвращают `null`/результат с ошибкой и не бросают исключений.
library;

import 'package:flutter/services.dart';

import '../../core/utils/native_bridge.dart';

/// `ES_CONTINUOUS` — состояние удерживается до следующего вызова.
const int kThreadExecutionStateContinuous = 0x80000000;

/// `ES_SYSTEM_REQUIRED` — не давать системе засыпать.
const int kThreadExecutionStateSystemRequired = 0x00000001;

/// `ES_DISPLAY_REQUIRED` — не выключать дисплей (для тихого wake не нужен).
const int kThreadExecutionStateDisplayRequired = 0x00000002;

/// `ES_AWAYMODE_REQUIRED` — разрешить фоновые задачи в away-mode.
const int kThreadExecutionStateAwayModeRequired = 0x00000040;

/// Тихий wake: система не спит, дисплей может гаснуть.
const int kQuietWakeExecutionState =
    kThreadExecutionStateContinuous | kThreadExecutionStateSystemRequired;

/// Снять удержание (разрешить системе спать).
const int kAllowSleepExecutionState = kThreadExecutionStateContinuous;

/// Максимальная задержка wake-таймера (7 суток).
const int kMaxWakeTimerSeconds = 7 * 24 * 60 * 60;

const int _allowedExecutionStateMask =
    kThreadExecutionStateContinuous |
    kThreadExecutionStateSystemRequired |
    kThreadExecutionStateDisplayRequired |
    kThreadExecutionStateAwayModeRequired;

/// Состояние питания из `GetSystemPowerStatus`.
class WindowsPowerStatus {
  const WindowsPowerStatus({
    required this.acOnline,
    required this.onBattery,
    required this.batteryPresent,
    required this.charging,
    required this.low,
    required this.critical,
    required this.batteryPercent,
    required this.batteryLifeSeconds,
    required this.batteryFullLifeSeconds,
    required this.acLineStatus,
    required this.batteryFlag,
  });

  final bool acOnline;
  final bool onBattery;
  final bool batteryPresent;
  final bool charging;
  final bool low;
  final bool critical;

  /// 0..100 или -1, если неизвестно.
  final int batteryPercent;

  /// Секунды до разрядки/полной зарядки или -1, если неизвестно.
  final int batteryLifeSeconds;
  final int batteryFullLifeSeconds;

  /// Сырые значения Win32 (`ACLineStatus`, `BatteryFlag`).
  final int acLineStatus;
  final int batteryFlag;

  /// Доля заряда 0.0..1.0 или `null`, если процент неизвестен.
  double? get batteryFraction => batteryPercent >= 0 && batteryPercent <= 100
      ? batteryPercent / 100.0
      : null;

  factory WindowsPowerStatus.fromMap(Map<String, dynamic> map) {
    return WindowsPowerStatus(
      acOnline: map['acOnline'] == true,
      onBattery: map['onBattery'] == true,
      batteryPresent: map['batteryPresent'] == true,
      charging: map['charging'] == true,
      low: map['low'] == true,
      critical: map['critical'] == true,
      batteryPercent: _intOf(map['batteryPercent'], -1),
      batteryLifeSeconds: _intOf(map['batteryLifeSeconds'], -1),
      batteryFullLifeSeconds: _intOf(map['batteryFullLifeSeconds'], -1),
      acLineStatus: _intOf(map['acLineStatus'], 255),
      batteryFlag: _intOf(map['batteryFlag'], 255),
    );
  }
}

/// Время последнего ввода пользователя (`GetLastInputInfo` + `GetTickCount`).
class WindowsLastInputInfo {
  const WindowsLastInputInfo({
    required this.idleMs,
    required this.tickCountMs,
    required this.lastInputTick,
  });

  /// Миллисекунды с последнего ввода (клавиатура/мышь).
  final int idleMs;
  final int tickCountMs;
  final int lastInputTick;

  factory WindowsLastInputInfo.fromMap(Map<String, dynamic> map) {
    return WindowsLastInputInfo(
      idleMs: _intOf(map['idleMs'], 0),
      tickCountMs: _intOf(map['tickCountMs'], 0),
      lastInputTick: _intOf(map['lastInputTick'], 0),
    );
  }
}

/// Роль платформы (`POWER_PLATFORM_ROLE`).
enum WindowsPlatformRole {
  unspecified('unspecified'),
  desktop('desktop'),
  mobile('mobile'),
  workstation('workstation'),
  enterpriseServer('enterprise_server'),
  sohoServer('soho_server'),
  appliancePc('appliance_pc'),
  performanceServer('performance_server'),
  slate('slate'),
  unknown('unknown');

  const WindowsPlatformRole(this.wireName);
  final String wireName;

  static WindowsPlatformRole fromWire(String? value) {
    for (final role in WindowsPlatformRole.values) {
      if (role.wireName == value) {
        return role;
      }
    }
    return WindowsPlatformRole.unknown;
  }
}

class WindowsPlatformRoleInfo {
  const WindowsPlatformRoleInfo({
    required this.role,
    required this.roleCode,
    required this.source,
  });

  final WindowsPlatformRole role;
  final int roleCode;

  /// `ex_v2`, `v1_fallback`, `v1` — каким API получена роль.
  final String source;

  factory WindowsPlatformRoleInfo.fromMap(Map<String, dynamic> map) {
    return WindowsPlatformRoleInfo(
      role: WindowsPlatformRole.fromWire('${map['role'] ?? ''}'),
      roleCode: _intOf(map['roleCode'], 0),
      source: '${map['source'] ?? ''}',
    );
  }
}

/// Результат `SetThreadExecutionState`.
class WindowsThreadExecutionStateResult {
  const WindowsThreadExecutionStateResult({
    required this.ok,
    required this.flags,
    this.previousState,
    this.error,
  });

  const WindowsThreadExecutionStateResult.failure(this.error)
    : ok = false,
      flags = 0,
      previousState = null;

  final bool ok;
  final int flags;
  final int? previousState;
  final String? error;
}

/// Результат `powerTransition` (гибернация/сон/выключение).
class WindowsPowerTransitionResult {
  const WindowsPowerTransitionResult({
    required this.ok,
    required this.target,
    this.privilegeEnabled,
    this.error,
  });

  const WindowsPowerTransitionResult.failure(this.target, this.error)
    : ok = false,
      privilegeEnabled = null;

  final bool ok;
  final WindowsPowerTransition target;
  final bool? privilegeEnabled;
  final String? error;
}

/// Целевое состояние перехода питания.
enum WindowsPowerTransition {
  hibernate('hibernate'),
  sleep('sleep'),
  shutdown('shutdown');

  const WindowsPowerTransition(this.wireName);
  final String wireName;
}

/// Результат установки/отмены wake-таймера.
class WindowsWakeTimerResult {
  const WindowsWakeTimerResult({
    required this.ok,
    required this.scheduled,
    required this.cancelled,
    required this.active,
    this.delaySeconds,
    this.method,
    this.rtcWakeConfigured = false,
    this.note,
    this.hadActiveTimer,
    this.error,
  });

  const WindowsWakeTimerResult.failure(this.error)
    : ok = false,
      scheduled = false,
      cancelled = false,
      active = false,
      delaySeconds = null,
      method = null,
      rtcWakeConfigured = false,
      note = null,
      hadActiveTimer = null;

  final bool ok;
  final bool scheduled;
  final bool cancelled;
  final bool active;
  final int? delaySeconds;

  /// Метод пробуждения (`waitable_timer`).
  final String? method;

  /// Настраивался ли RTCWAKE в схеме питания (нативно — `false`, честно).
  final bool rtcWakeConfigured;
  final String? note;
  final bool? hadActiveTimer;
  final String? error;
}

/// Dart-обёртка над Win32-энергоуправлением Windows.
class WindowsPowerBridge {
  WindowsPowerBridge({MethodChannel? channel, bool? windowsOverride})
    : _channel = channel ?? NativeBridge.channel,
      _windowsOverride = windowsOverride;

  final MethodChannel _channel;
  final bool? _windowsOverride;

  bool get _isWindows => _windowsOverride ?? NativeBridge.isWindows;

  /// Доступен ли мост на текущей платформе.
  bool get isAvailable => _isWindows;

  /// Текущее состояние питания (сеть/батарея/зарядка).
  Future<WindowsPowerStatus?> getStatus() async {
    if (!_isWindows) {
      return null;
    }
    try {
      final raw = await _channel.invokeMethod<dynamic>('powerGetStatus');
      if (raw is Map) {
        return WindowsPowerStatus.fromMap(Map<String, dynamic>.from(raw));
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

  /// Миллисекунды с последнего ввода пользователя.
  Future<WindowsLastInputInfo?> getLastInputInfo() async {
    if (!_isWindows) {
      return null;
    }
    try {
      final raw = await _channel.invokeMethod<dynamic>('powerGetLastInputMs');
      if (raw is Map) {
        return WindowsLastInputInfo.fromMap(Map<String, dynamic>.from(raw));
      }
      if (raw is num) {
        return WindowsLastInputInfo(
          idleMs: raw.toInt(),
          tickCountMs: 0,
          lastInputTick: 0,
        );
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

  /// Роль платформы (desktop/mobile/workstation/...).
  Future<WindowsPlatformRoleInfo?> getPlatformRole() async {
    if (!_isWindows) {
      return null;
    }
    try {
      final raw = await _channel.invokeMethod<dynamic>('powerGetPlatformRole');
      if (raw is Map) {
        return WindowsPlatformRoleInfo.fromMap(Map<String, dynamic>.from(raw));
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

  /// Устанавливает состояние `SetThreadExecutionState`.
  ///
  /// По умолчанию [kQuietWakeExecutionState] —
  /// `ES_CONTINUOUS | ES_SYSTEM_REQUIRED` без `ES_DISPLAY_REQUIRED`
  /// (система не засыпает, дисплей может гаснуть). `flags == 0` трактуется
  /// нативно как снятие удержания (`ES_CONTINUOUS`).
  Future<WindowsThreadExecutionStateResult> setThreadExecutionState({
    int flags = kQuietWakeExecutionState,
  }) async {
    if (!_isWindows) {
      return const WindowsThreadExecutionStateResult.failure(
        'unsupported_platform',
      );
    }
    if (flags < 0 ||
        flags > 0xFFFFFFFF ||
        (flags & ~_allowedExecutionStateMask) != 0) {
      return const WindowsThreadExecutionStateResult.failure('invalid_flags');
    }
    if ((flags & kThreadExecutionStateAwayModeRequired) != 0 &&
        (flags & kThreadExecutionStateContinuous) == 0) {
      return const WindowsThreadExecutionStateResult.failure('invalid_flags');
    }
    try {
      final raw = await _channel.invokeMethod<dynamic>(
        'powerSetThreadExecutionState',
        <String, dynamic>{'flags': flags},
      );
      if (raw is Map) {
        final map = Map<String, dynamic>.from(raw);
        final applied = map['applied'] == true;
        if (!applied) {
          return WindowsThreadExecutionStateResult(
            ok: false,
            flags: flags,
            error: '${map['error'] ?? 'failed'}',
          );
        }
        return WindowsThreadExecutionStateResult(
          ok: true,
          flags: _intOf(map['flags'], flags),
          previousState: map['previousState'] is num
              ? (map['previousState'] as num).toInt()
              : null,
        );
      }
      return const WindowsThreadExecutionStateResult.failure(
        'invalid_response',
      );
    } on MissingPluginException {
      return const WindowsThreadExecutionStateResult.failure('missing_plugin');
    } on PlatformException catch (error) {
      return WindowsThreadExecutionStateResult.failure(error.code);
    } catch (_) {
      return const WindowsThreadExecutionStateResult.failure('unavailable');
    }
  }

  /// Включить тихий wake (без удержания дисплея).
  Future<WindowsThreadExecutionStateResult> beginQuietWake() {
    return setThreadExecutionState(flags: kQuietWakeExecutionState);
  }

  /// Снять удержание и разрешить системе спать.
  Future<WindowsThreadExecutionStateResult> allowSleep() {
    return setThreadExecutionState(flags: kAllowSleepExecutionState);
  }

  /// Инициирует гибернацию/сон/выключение.
  ///
  /// Требует явного [confirmed] = true (двойная защита: и в Dart, и в
  /// Native). При отсутствии прав/привилегии возвращает ошибку
  /// (`PRIVILEGE_REQUIRED` / `TRANSITION_FAILED`).
  Future<WindowsPowerTransitionResult> transition(
    WindowsPowerTransition target, {
    bool confirmed = false,
    int timeoutSeconds = 0,
  }) async {
    if (!_isWindows) {
      return WindowsPowerTransitionResult.failure(
        target,
        'unsupported_platform',
      );
    }
    if (!confirmed) {
      return WindowsPowerTransitionResult.failure(
        target,
        'confirmation_required',
      );
    }
    if (timeoutSeconds < 0 || timeoutSeconds > 300) {
      return WindowsPowerTransitionResult.failure(target, 'invalid_timeout');
    }
    try {
      final raw = await _channel.invokeMethod<dynamic>(
        'powerTransition',
        <String, dynamic>{
          'state': target.wireName,
          'confirmed': true,
          'timeoutSeconds': timeoutSeconds,
        },
      );
      if (raw is Map) {
        final map = Map<String, dynamic>.from(raw);
        final initiated = map['initiated'] == true;
        return WindowsPowerTransitionResult(
          ok: initiated,
          target: target,
          privilegeEnabled: map['privilegeEnabled'] is bool
              ? map['privilegeEnabled'] as bool
              : null,
          error: initiated ? null : 'invalid_response',
        );
      }
      return WindowsPowerTransitionResult.failure(target, 'invalid_response');
    } on MissingPluginException {
      return WindowsPowerTransitionResult.failure(target, 'missing_plugin');
    } on PlatformException catch (error) {
      return WindowsPowerTransitionResult.failure(target, error.code);
    } catch (_) {
      return WindowsPowerTransitionResult.failure(target, 'unavailable');
    }
  }

  /// Ставит wake-таймер на [delay] (1 секунда .. 7 суток).
  Future<WindowsWakeTimerResult> applyWakeTimer(Duration delay) async {
    if (!_isWindows) {
      return const WindowsWakeTimerResult.failure('unsupported_platform');
    }
    final delaySeconds = delay.inSeconds;
    if (delaySeconds < 1 || delaySeconds > kMaxWakeTimerSeconds) {
      return const WindowsWakeTimerResult.failure('invalid_delay');
    }
    try {
      final raw = await _channel.invokeMethod<dynamic>(
        'powerApplyWakeTimer',
        <String, dynamic>{'delaySeconds': delaySeconds},
      );
      if (raw is Map) {
        final map = Map<String, dynamic>.from(raw);
        final scheduled = map['scheduled'] == true;
        return WindowsWakeTimerResult(
          ok: scheduled,
          scheduled: scheduled,
          cancelled: map['cancelled'] == true,
          active: map['active'] == true,
          delaySeconds: _intOf(map['delaySeconds'], delaySeconds),
          method: map['method'] is String ? map['method'] as String : null,
          rtcWakeConfigured: map['rtcWakeConfigured'] == true,
          note: map['note'] is String ? map['note'] as String : null,
          error: scheduled ? null : 'invalid_response',
        );
      }
      return const WindowsWakeTimerResult.failure('invalid_response');
    } on MissingPluginException {
      return const WindowsWakeTimerResult.failure('missing_plugin');
    } on PlatformException catch (error) {
      return WindowsWakeTimerResult.failure(error.code);
    } catch (_) {
      return const WindowsWakeTimerResult.failure('unavailable');
    }
  }

  /// Отменяет активный wake-таймер.
  Future<WindowsWakeTimerResult> cancelWakeTimer() async {
    if (!_isWindows) {
      return const WindowsWakeTimerResult.failure('unsupported_platform');
    }
    try {
      final raw = await _channel.invokeMethod<dynamic>('powerCancelWakeTimer');
      if (raw is Map) {
        final map = Map<String, dynamic>.from(raw);
        final cancelled = map['cancelled'] == true;
        return WindowsWakeTimerResult(
          ok: cancelled,
          scheduled: false,
          cancelled: cancelled,
          active: false,
          hadActiveTimer: map['hadActiveTimer'] == true,
          error: cancelled ? null : 'invalid_response',
        );
      }
      return const WindowsWakeTimerResult.failure('invalid_response');
    } on MissingPluginException {
      return const WindowsWakeTimerResult.failure('missing_plugin');
    } on PlatformException catch (error) {
      return WindowsWakeTimerResult.failure(error.code);
    } catch (_) {
      return const WindowsWakeTimerResult.failure('unavailable');
    }
  }
}

int _intOf(dynamic raw, int fallback) {
  if (raw is int) {
    return raw;
  }
  if (raw is num) {
    return raw.toInt();
  }
  return fallback;
}
