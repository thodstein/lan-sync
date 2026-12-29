/// Kill-Switch голосового агента: Esc×3, Ctrl+Shift+Esc и резкое движение мыши.
library;

import 'dart:async';
import 'dart:math' as math;

/// Причина срабатывания Kill-Switch.
enum KillSwitchReason { escTriple, ctrlShiftEsc, mouseBurst, manual, remote }

/// Событие срабатывания аварийной остановки.
class KillSwitchEvent {
  const KillSwitchEvent({
    required this.reason,
    required this.at,
    required this.detail,
  });

  final KillSwitchReason reason;
  final DateTime at;
  final String detail;

  @override
  String toString() => 'KillSwitchEvent(${reason.name}: $detail)';
}

/// Пороги детектора Kill-Switch.
class KillSwitchConfig {
  const KillSwitchConfig({
    this.escPressCount = 3,
    this.escWindow = const Duration(milliseconds: 800),
    this.mouseSpeedThresholdPxPerSec = 2600,
    this.mouseAccelerationThresholdPxPerSec2 = 60000,
    this.minMouseSampleInterval = const Duration(milliseconds: 8),
    this.mouseTriggerCooldown = const Duration(milliseconds: 600),
  });

  final int escPressCount;
  final Duration escWindow;
  final double mouseSpeedThresholdPxPerSec;
  final double mouseAccelerationThresholdPxPerSec2;
  final Duration minMouseSampleInterval;
  final Duration mouseTriggerCooldown;
}

/// Детерминированный детектор Kill-Switch.
///
/// Платформенный адаптер (low-level keyboard/mouse hook) передаёт сюда
/// клавиши и координаты мыши; детектор не зависит от Win32 и полностью
/// тестируется.
class KillSwitchDetector {
  KillSwitchDetector({
    KillSwitchConfig config = const KillSwitchConfig(),
    DateTime Function()? clock,
  }) : _config = config,
       _clock = clock ?? DateTime.now;

  final KillSwitchConfig _config;
  final DateTime Function() _clock;
  final StreamController<KillSwitchEvent> _controller =
      StreamController<KillSwitchEvent>.broadcast();
  final List<void Function(KillSwitchEvent)> _listeners =
      <void Function(KillSwitchEvent)>[];
  final List<DateTime> _escPresses = <DateTime>[];

  DateTime? _lastMouseAt;
  double? _lastMouseX;
  double? _lastMouseY;
  double? _lastSpeed;
  DateTime? _lastTriggerAt;
  KillSwitchEvent? _lastEvent;
  bool _disposed = false;

  Stream<KillSwitchEvent> get events => _controller.stream;

  KillSwitchEvent? get lastEvent => _lastEvent;

  bool get isTripped => _lastEvent != null;

  void addListener(void Function(KillSwitchEvent) listener) {
    if (!_listeners.contains(listener)) {
      _listeners.add(listener);
    }
  }

  void removeListener(void Function(KillSwitchEvent) listener) {
    _listeners.remove(listener);
  }

  /// Обработка нажатия клавиши. [modifiers] — нормализованные имена
  /// (`control`, `shift`, `alt`, `meta`).
  void onKeyDown(
    String key, {
    Set<String> modifiers = const <String>{},
    DateTime? at,
  }) {
    if (_disposed) {
      return;
    }
    final now = at ?? _clock();
    final normalizedKey = _normalizeKey(key);
    final normalizedModifiers = modifiers.map(_normalizeKey).toSet();
    if (normalizedKey != 'escape') {
      return;
    }
    final hasCtrl = normalizedModifiers.contains('control');
    final hasShift = normalizedModifiers.contains('shift');
    if (hasCtrl && hasShift) {
      _trigger(
        KillSwitchReason.ctrlShiftEsc,
        now,
        'Нажата комбинация Ctrl+Shift+Esc',
      );
      return;
    }
    if (normalizedModifiers.any(
      (modifier) =>
          modifier == 'control' || modifier == 'alt' || modifier == 'meta',
    )) {
      // Esc с модификатором (кроме Ctrl+Shift) не считается тройным Esc.
      return;
    }
    _escPresses.removeWhere(
      (pressedAt) => now.difference(pressedAt) > _config.escWindow,
    );
    _escPresses.add(now);
    if (_escPresses.length >= _config.escPressCount) {
      _escPresses.clear();
      _trigger(
        KillSwitchReason.escTriple,
        now,
        'Esc нажат ${_config.escPressCount} раза за ${_config.escWindow.inMilliseconds} мс',
      );
    }
  }

  /// Обработка движения мыши (координаты в пикселях экрана).
  void onMouseMove(double x, double y, {DateTime? at}) {
    if (_disposed) {
      return;
    }
    final now = at ?? _clock();
    final lastAt = _lastMouseAt;
    final lastX = _lastMouseX;
    final lastY = _lastMouseY;
    _lastMouseAt = now;
    _lastMouseX = x;
    _lastMouseY = y;
    if (lastAt == null || lastX == null || lastY == null) {
      return;
    }
    final elapsedMs = now.difference(lastAt).inMicroseconds / 1000.0;
    if (elapsedMs < _config.minMouseSampleInterval.inMilliseconds) {
      return;
    }
    if (elapsedMs <= 0) {
      return;
    }
    final dx = x - lastX;
    final dy = y - lastY;
    final distance = _hypot(dx, dy);
    final seconds = elapsedMs / 1000.0;
    final speed = distance / seconds;
    final acceleration = _lastSpeed == null
        ? 0.0
        : (speed - _lastSpeed!).abs() / seconds;
    _lastSpeed = speed;
    final lastTrigger = _lastTriggerAt;
    final coolingDown =
        lastTrigger != null &&
        now.difference(lastTrigger) < _config.mouseTriggerCooldown;
    if (coolingDown) {
      return;
    }
    if (speed >= _config.mouseSpeedThresholdPxPerSec) {
      _trigger(
        KillSwitchReason.mouseBurst,
        now,
        'Резкое движение мыши: ${speed.toStringAsFixed(0)} px/s',
      );
      return;
    }
    if (acceleration >= _config.mouseAccelerationThresholdPxPerSec2) {
      _trigger(
        KillSwitchReason.mouseBurst,
        now,
        'Резкое ускорение мыши: ${acceleration.toStringAsFixed(0)} px/s²',
      );
    }
  }

  /// Ручное/удалённое срабатывание (например, кнопка Panic или команда с Android).
  void trigger(
    KillSwitchReason reason, {
    String detail = 'Аварийная остановка',
    DateTime? at,
  }) {
    if (_disposed) {
      return;
    }
    _trigger(reason, at ?? _clock(), detail);
  }

  void _trigger(KillSwitchReason reason, DateTime at, String detail) {
    final event = KillSwitchEvent(reason: reason, at: at, detail: detail);
    _lastEvent = event;
    _lastTriggerAt = at;
    _lastSpeed = null;
    for (final listener in List<void Function(KillSwitchEvent)>.of(
      _listeners,
    )) {
      try {
        listener(event);
      } catch (_) {
        // Слушатель не должен ломать детектор.
      }
    }
    if (!_controller.isClosed) {
      _controller.add(event);
    }
  }

  /// Сбрасывает накопленное состояние (не снимает событие [lastEvent]).
  void reset() {
    _escPresses.clear();
    _lastMouseAt = null;
    _lastMouseX = null;
    _lastMouseY = null;
    _lastSpeed = null;
  }

  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _listeners.clear();
    await _controller.close();
  }

  static String _normalizeKey(String key) {
    final lower = key.trim().toLowerCase();
    switch (lower) {
      case 'esc':
      case 'escape':
        return 'escape';
      case 'ctrl':
      case 'control':
      case 'leftctrl':
      case 'rightctrl':
        return 'control';
      case 'shift':
      case 'leftshift':
      case 'rightshift':
        return 'shift';
      case 'alt':
      case 'leftalt':
      case 'rightalt':
        return 'alt';
      case 'win':
      case 'meta':
      case 'super':
      case 'cmd':
        return 'meta';
      default:
        return lower;
    }
  }

  static double _hypot(double dx, double dy) {
    return math.sqrt(dx * dx + dy * dy);
  }
}
