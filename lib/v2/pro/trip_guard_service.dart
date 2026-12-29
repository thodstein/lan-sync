/// Trip Guard: телеметрия ПК, тревога в `#control` при несанкционированном
/// включении/разблокировке, Panic Lock и горячие папки (hot folders) для
/// индексации/OCR/пересылки в DocRadar/SnapVault (Этап 8).
library;

import 'dart:async';

import 'package:flutter/services.dart';

import 'pro_common.dart';

class TripGuardException implements Exception {
  const TripGuardException(this.message);

  final String message;

  @override
  String toString() => 'TripGuardException: $message';
}

// ---------------------------------------------------------------------------
// Телеметрия (sysinfo контракт)
// ---------------------------------------------------------------------------

class StuckProcess {
  const StuckProcess({
    required this.name,
    required this.pid,
    required this.cpuPercent,
    required this.hungMinutes,
  });

  final String name;
  final int pid;
  final double cpuPercent;
  final double hungMinutes;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'name': name,
    'pid': pid,
    'cpuPercent': cpuPercent,
    'hungMinutes': hungMinutes,
  };

  static StuckProcess? tryFromMap(Map<String, dynamic> map) {
    final name = '${map['name'] ?? ''}'.trim();
    final pid = (map['pid'] as num?)?.toInt() ?? 0;
    if (name.isEmpty) {
      return null;
    }
    return StuckProcess(
      name: name,
      pid: pid,
      cpuPercent: (map['cpuPercent'] as num?)?.toDouble() ?? 0,
      hungMinutes: (map['hungMinutes'] as num?)?.toDouble() ?? 0,
    );
  }
}

class TelemetrySnapshot {
  const TelemetrySnapshot({
    required this.timestamp,
    this.cpuTempC,
    this.gpuTempC,
    this.nvmeTempC,
    this.smartHealthy,
    this.memoryUsedPercent,
    this.diskFreePercent,
    this.diskFreeBytes,
    this.batteryPercent,
    this.batteryCharging,
    this.stuckProcesses = const <StuckProcess>[],
  });

  final DateTime timestamp;
  final double? cpuTempC;
  final double? gpuTempC;
  final double? nvmeTempC;
  final bool? smartHealthy;
  final double? memoryUsedPercent;
  final double? diskFreePercent;
  final int? diskFreeBytes;
  final double? batteryPercent;
  final bool? batteryCharging;
  final List<StuckProcess> stuckProcesses;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'timestamp': timestamp.toUtc().millisecondsSinceEpoch,
    'cpuTempC': cpuTempC,
    'gpuTempC': gpuTempC,
    'nvmeTempC': nvmeTempC,
    'smartHealthy': smartHealthy,
    'memoryUsedPercent': memoryUsedPercent,
    'diskFreePercent': diskFreePercent,
    'diskFreeBytes': diskFreeBytes,
    'batteryPercent': batteryPercent,
    'batteryCharging': batteryCharging,
    'stuckProcesses': stuckProcesses
        .map((process) => process.toJson())
        .toList(growable: false),
  };

  static TelemetrySnapshot fromMap(
    Map<String, dynamic> map, {
    required DateTime fallbackTimestamp,
  }) {
    final timestampMs =
        (map['timestamp'] as num?)?.toInt() ??
        (map['timestampMs'] as num?)?.toInt();
    final stuck = <StuckProcess>[];
    final rawStuck = map['stuckProcesses'];
    if (rawStuck is List) {
      for (final item in rawStuck) {
        if (item is Map) {
          final process = StuckProcess.tryFromMap(
            Map<String, dynamic>.from(item),
          );
          if (process != null) {
            stuck.add(process);
          }
        }
      }
    }
    return TelemetrySnapshot(
      timestamp: timestampMs != null && timestampMs > 0
          ? DateTime.fromMillisecondsSinceEpoch(timestampMs, isUtc: true)
          : fallbackTimestamp,
      cpuTempC: _asDouble(map['cpuTempC']),
      gpuTempC: _asDouble(map['gpuTempC']),
      nvmeTempC: _asDouble(map['nvmeTempC']),
      smartHealthy: map['smartHealthy'] is bool
          ? map['smartHealthy'] as bool
          : null,
      memoryUsedPercent: _asDouble(map['memoryUsedPercent']),
      diskFreePercent: _asDouble(map['diskFreePercent']),
      diskFreeBytes: (map['diskFreeBytes'] as num?)?.toInt(),
      batteryPercent: _asDouble(map['batteryPercent']),
      batteryCharging: map['batteryCharging'] is bool
          ? map['batteryCharging'] as bool
          : null,
      stuckProcesses: List<StuckProcess>.unmodifiable(stuck),
    );
  }
}

abstract class TelemetryProvider {
  Future<TelemetrySnapshot> read();
}

/// Нативный sysinfo-адаптер (CPU/GPU температуры, SMART NVMe, память, диск,
/// батарея, зависшие процессы).
class MethodChannelTelemetryProvider implements TelemetryProvider {
  MethodChannelTelemetryProvider({
    MethodChannel? channel,
    DateTime Function()? clock,
  }) : _channel = channel ?? const MethodChannel('lan_sync/pro_telemetry'),
       _clock = clock ?? DateTime.now;

  final MethodChannel _channel;
  final DateTime Function() _clock;

  @override
  Future<TelemetrySnapshot> read() async {
    try {
      final raw = await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'readTelemetry',
      );
      if (raw == null) {
        throw const TripGuardException('Телеметрия недоступна');
      }
      return TelemetrySnapshot.fromMap(
        Map<String, dynamic>.from(raw),
        fallbackTimestamp: _clock().toUtc(),
      );
    } on TripGuardException {
      rethrow;
    } on MissingPluginException {
      throw const TripGuardException('Нативная телеметрия sysinfo недоступна');
    } on PlatformException catch (error) {
      throw TripGuardException(
        'Ошибка чтения телеметрии: ${error.message ?? error.code}',
      );
    }
  }
}

class TelemetryThresholds {
  const TelemetryThresholds({
    this.cpuTempC = 90,
    this.gpuTempC = 88,
    this.nvmeTempC = 75,
    this.memoryUsedPercent = 92,
    this.minDiskFreePercent = 5,
    this.minBatteryPercent = 10,
    this.stuckProcessMinutes = 5,
  });

  final double cpuTempC;
  final double gpuTempC;
  final double nvmeTempC;
  final double memoryUsedPercent;
  final double minDiskFreePercent;
  final double minBatteryPercent;
  final double stuckProcessMinutes;
}

enum AlertSeverity { info, warning, critical }

class TelemetryAlert {
  const TelemetryAlert({
    required this.code,
    required this.severity,
    required this.message,
    required this.metric,
    required this.value,
    required this.threshold,
    required this.timestamp,
  });

  final String code;
  final AlertSeverity severity;
  final String message;
  final String metric;
  final double value;
  final double threshold;
  final DateTime timestamp;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'code': code,
    'severity': severity.name,
    'message': message,
    'metric': metric,
    'value': value,
    'threshold': threshold,
    'timestamp': timestamp.toUtc().millisecondsSinceEpoch,
  };
}

// ---------------------------------------------------------------------------
// События питания/сессии и #control
// ---------------------------------------------------------------------------

enum PowerSessionEventType { powerOn, resume, unlock, login, lock, suspend }

class PowerSessionEvent {
  const PowerSessionEvent({
    required this.type,
    required this.timestamp,
    this.userName = '',
    this.source = '',
  });

  final PowerSessionEventType type;
  final DateTime timestamp;
  final String userName;
  final String source;

  bool get isUnauthorizedCandidate =>
      type == PowerSessionEventType.powerOn ||
      type == PowerSessionEventType.resume ||
      type == PowerSessionEventType.unlock ||
      type == PowerSessionEventType.login;
}

abstract class PowerSessionMonitor {
  Stream<PowerSessionEvent> get events;

  Future<void> start();

  Future<void> stop();
}

/// Мониторинг событий питания/сессии (Win32 WTS/PowerBroadcast + Android).
class MethodChannelPowerSessionMonitor implements PowerSessionMonitor {
  MethodChannelPowerSessionMonitor({
    MethodChannel? methodChannel,
    EventChannel? eventChannel,
    Stream<dynamic>? eventStream,
  }) : _methodChannel =
           methodChannel ?? const MethodChannel('lan_sync/power_session'),
       _eventChannel =
           eventChannel ?? const EventChannel('lan_sync/power_session/events'),
       _eventStream = eventStream;

  final MethodChannel _methodChannel;
  final EventChannel _eventChannel;
  final Stream<dynamic>? _eventStream;
  final StreamController<PowerSessionEvent> _controller =
      StreamController<PowerSessionEvent>.broadcast();
  StreamSubscription<dynamic>? _subscription;

  @override
  Stream<PowerSessionEvent> get events => _controller.stream;

  @override
  Future<void> start() async {
    try {
      await _methodChannel.invokeMethod<void>('startMonitoring');
    } on MissingPluginException {
      throw const TripGuardException(
        'Мониторинг событий питания/сессии недоступен',
      );
    } on PlatformException catch (error) {
      throw TripGuardException(
        'Не удалось запустить мониторинг сессии: ${error.message ?? error.code}',
      );
    }
    await _subscription?.cancel();
    final stream = _eventStream ?? _eventChannel.receiveBroadcastStream();
    _subscription = stream.listen(
      (event) {
        final parsed = _parseEvent(event);
        if (parsed != null && !_controller.isClosed) {
          _controller.add(parsed);
        }
      },
      onError: (_) {
        // Ошибки потока не должны завершать сервис.
      },
    );
  }

  PowerSessionEvent? _parseEvent(dynamic event) {
    if (event is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(event);
    final rawType = '${map['type'] ?? ''}'.trim().toLowerCase().replaceAll(
      '_',
      '',
    );
    PowerSessionEventType? type;
    switch (rawType) {
      case 'poweron':
      case 'startup':
        type = PowerSessionEventType.powerOn;
      case 'resume':
      case 'resumefromsleep':
        type = PowerSessionEventType.resume;
      case 'unlock':
        type = PowerSessionEventType.unlock;
      case 'login':
      case 'logon':
        type = PowerSessionEventType.login;
      case 'lock':
        type = PowerSessionEventType.lock;
      case 'suspend':
      case 'sleep':
        type = PowerSessionEventType.suspend;
    }
    if (type == null) {
      return null;
    }
    final timestampMs = (map['timestampMs'] as num?)?.toInt();
    return PowerSessionEvent(
      type: type,
      timestamp: timestampMs != null && timestampMs > 0
          ? DateTime.fromMillisecondsSinceEpoch(timestampMs, isUtc: true)
          : DateTime.now().toUtc(),
      userName: '${map['userName'] ?? map['user'] ?? ''}',
      source: '${map['source'] ?? ''}',
    );
  }

  @override
  Future<void> stop() async {
    await _subscription?.cancel();
    _subscription = null;
    try {
      await _methodChannel.invokeMethod<void>('stopMonitoring');
    } catch (_) {
      // Канал мог быть уже закрыт.
    }
  }

  Future<void> dispose() async {
    await stop();
    if (!_controller.isClosed) {
      await _controller.close();
    }
  }
}

class ControlAlarm {
  const ControlAlarm({
    required this.type,
    required this.message,
    required this.timestamp,
    this.details = const <String, dynamic>{},
  });

  final String type;
  final String message;
  final DateTime timestamp;
  final Map<String, dynamic> details;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'type': type,
    'message': message,
    'timestamp': timestamp.toUtc().millisecondsSinceEpoch,
    'details': details,
  };
}

abstract class ControlChannelPublisher {
  Future<void> publishAlarm(ControlAlarm alarm);

  Future<void> publishStatus(Map<String, dynamic> status);
}

/// Публикация тревог в Telegram/iroh топик `#control`.
class IrohControlPublisher implements ControlChannelPublisher {
  IrohControlPublisher({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('lan_sync/control_channel');

  final MethodChannel _channel;

  @override
  Future<void> publishAlarm(ControlAlarm alarm) => _publish(alarm.toJson());

  @override
  Future<void> publishStatus(Map<String, dynamic> status) => _publish(status);

  Future<void> _publish(Map<String, dynamic> payload) async {
    try {
      await _channel.invokeMethod<void>('publishToTopic', <String, dynamic>{
        'topic': '#control',
        'payload': payload,
      });
    } on MissingPluginException {
      throw const TripGuardException('Канал #control недоступен');
    } on PlatformException catch (error) {
      throw TripGuardException(
        'Не удалось отправить в #control: ${error.message ?? error.code}',
      );
    }
  }
}

abstract class PanicLockHandler {
  Future<void> execute();
}

/// Аппаратная блокировка рабочей станции/экрана (LockWorkStation/Win+L).
class MethodChannelPanicLockHandler implements PanicLockHandler {
  MethodChannelPanicLockHandler({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('lan_sync/system_control');

  final MethodChannel _channel;

  @override
  Future<void> execute() async {
    try {
      await _channel.invokeMethod<void>('panicLock');
    } on MissingPluginException {
      throw const TripGuardException('Panic Lock недоступен на платформе');
    } on PlatformException catch (error) {
      throw TripGuardException(
        'Ошибка Panic Lock: ${error.message ?? error.code}',
      );
    }
  }
}

// ---------------------------------------------------------------------------
// Горячие папки (notify контракт)
// ---------------------------------------------------------------------------

enum HotFolderAction { indexFile, ocr, forwardDocRadar, forwardSnapVault }

class HotFolderRule {
  const HotFolderRule({
    required this.id,
    required this.path,
    required this.action,
    this.recursive = true,
    this.debounce = const Duration(milliseconds: 800),
    this.allowedExtensions = const <String>{},
    this.maxFileBytes = 100 * 1024 * 1024,
    this.enabled = true,
  });

  final String id;
  final String path;
  final HotFolderAction action;
  final bool recursive;
  final Duration debounce;
  final Set<String> allowedExtensions;
  final int maxFileBytes;
  final bool enabled;
}

class HotFolderEvent {
  const HotFolderEvent({
    required this.ruleId,
    required this.path,
    required this.timestamp,
    this.sizeBytes,
  });

  final String ruleId;
  final String path;
  final DateTime timestamp;
  final int? sizeBytes;
}

class HotFolderEventResult {
  const HotFolderEventResult({
    required this.ruleId,
    required this.path,
    required this.status,
    required this.at,
    this.action,
    this.error,
  });

  final String ruleId;
  final String path;
  final String status;
  final DateTime at;
  final HotFolderAction? action;
  final String? error;

  bool get processed => status == 'processed';

  Map<String, dynamic> toJson() => <String, dynamic>{
    'ruleId': ruleId,
    'path': path,
    'status': status,
    'at': at.toUtc().millisecondsSinceEpoch,
    'action': action?.name,
    'error': error,
  };
}

abstract class HotFolderWatcher {
  Stream<HotFolderEvent> get events;

  Future<void> startWatching(HotFolderRule rule);

  Future<void> stopWatching(String ruleId);

  Future<void> dispose();
}

/// `notify` (Rust) через нативный канал.
class NotifyHotFolderWatcher implements HotFolderWatcher {
  NotifyHotFolderWatcher({
    MethodChannel? methodChannel,
    EventChannel? eventChannel,
    Stream<dynamic>? eventStream,
  }) : _methodChannel =
           methodChannel ?? const MethodChannel('lan_sync/hot_folder_watch'),
       _eventChannel =
           eventChannel ??
           const EventChannel('lan_sync/hot_folder_watch/events'),
       _eventStream = eventStream;

  final MethodChannel _methodChannel;
  final EventChannel _eventChannel;
  final Stream<dynamic>? _eventStream;
  final StreamController<HotFolderEvent> _controller =
      StreamController<HotFolderEvent>.broadcast();
  StreamSubscription<dynamic>? _subscription;

  @override
  Stream<HotFolderEvent> get events => _controller.stream;

  @override
  Future<void> startWatching(HotFolderRule rule) async {
    if (_subscription == null) {
      final stream = _eventStream ?? _eventChannel.receiveBroadcastStream();
      _subscription = stream.listen(
        (event) {
          final parsed = _parseEvent(event);
          if (parsed != null && !_controller.isClosed) {
            _controller.add(parsed);
          }
        },
        onError: (_) {
          // Ошибки потока игнорируются.
        },
      );
    }
    try {
      await _methodChannel.invokeMethod<void>('startWatch', <String, dynamic>{
        'ruleId': rule.id,
        'path': rule.path,
        'recursive': rule.recursive,
      });
    } on MissingPluginException {
      throw const TripGuardException(
        'Наблюдение hot folders (notify) недоступно',
      );
    } on PlatformException catch (error) {
      throw TripGuardException(
        'Не удалось запустить наблюдение: ${error.message ?? error.code}',
      );
    }
  }

  HotFolderEvent? _parseEvent(dynamic event) {
    if (event is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(event);
    final ruleId = '${map['ruleId'] ?? ''}'.trim();
    final path = '${map['path'] ?? ''}'.trim();
    if (ruleId.isEmpty || path.isEmpty) {
      return null;
    }
    final timestampMs = (map['timestampMs'] as num?)?.toInt();
    return HotFolderEvent(
      ruleId: ruleId,
      path: path,
      timestamp: timestampMs != null && timestampMs > 0
          ? DateTime.fromMillisecondsSinceEpoch(timestampMs, isUtc: true)
          : DateTime.now().toUtc(),
      sizeBytes: (map['sizeBytes'] as num?)?.toInt(),
    );
  }

  @override
  Future<void> stopWatching(String ruleId) async {
    try {
      await _methodChannel.invokeMethod<void>('stopWatch', <String, dynamic>{
        'ruleId': ruleId,
      });
    } catch (_) {
      // Правило могло быть уже снято.
    }
  }

  @override
  Future<void> dispose() async {
    await _subscription?.cancel();
    _subscription = null;
    if (!_controller.isClosed) {
      await _controller.close();
    }
  }
}

abstract class HotFolderDispatcher {
  Future<void> dispatch(HotFolderRule rule, String path);
}

/// Диспетчер индексации/OCR/пересылки в DocRadar/SnapVault.
class MethodChannelHotFolderDispatcher implements HotFolderDispatcher {
  MethodChannelHotFolderDispatcher({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('lan_sync/hot_folder');

  final MethodChannel _channel;

  @override
  Future<void> dispatch(HotFolderRule rule, String path) async {
    try {
      await _channel.invokeMethod<void>('processFile', <String, dynamic>{
        'action': rule.action.name,
        'ruleId': rule.id,
        'path': path,
      });
    } on MissingPluginException {
      throw const TripGuardException('Обработчик hot folders недоступен');
    } on PlatformException catch (error) {
      throw TripGuardException(
        'Ошибка обработки файла: ${error.message ?? error.code}',
      );
    }
  }
}

class HotFolderConfig {
  const HotFolderConfig({
    this.maxRules = 50,
    this.maxEventsPerMinutePerRule = 120,
    this.maxAuditEntries = 200,
  });

  final int maxRules;
  final int maxEventsPerMinutePerRule;
  final int maxAuditEntries;
}

class HotFolderService {
  HotFolderService({
    required HotFolderWatcher watcher,
    required HotFolderDispatcher dispatcher,
    this.config = const HotFolderConfig(),
    DateTime Function()? clock,
  }) : _watcher = watcher,
       _dispatcher = dispatcher,
       _clock = clock ?? DateTime.now;

  final HotFolderWatcher _watcher;
  final HotFolderDispatcher _dispatcher;
  final HotFolderConfig config;
  final DateTime Function() _clock;
  final Map<String, HotFolderRule> _rules = <String, HotFolderRule>{};
  final Map<String, DateTime> _lastEventAt = <String, DateTime>{};
  final Map<String, List<DateTime>> _rateWindows = <String, List<DateTime>>{};
  final StreamController<HotFolderEventResult> _resultsController =
      StreamController<HotFolderEventResult>.broadcast();
  final List<HotFolderEventResult> _results = <HotFolderEventResult>[];
  StreamSubscription<HotFolderEvent>? _subscription;
  bool _active = false;
  bool _panicLocked = false;

  Stream<HotFolderEventResult> get results => _resultsController.stream;

  List<HotFolderEventResult> get recentResults =>
      List<HotFolderEventResult>.unmodifiable(_results);

  List<HotFolderRule> get rules =>
      List<HotFolderRule>.unmodifiable(_rules.values);

  bool get isRunning => _active;

  bool get isPanicLocked => _panicLocked;

  Future<void> addRule(HotFolderRule rule) async {
    final id = rule.id.trim();
    if (id.isEmpty) {
      throw const TripGuardException('Пустой id правила hot folder');
    }
    if (rule.path.trim().isEmpty || rule.path.contains('..')) {
      throw const TripGuardException('Некорректный путь горячей папки');
    }
    if (_rules.containsKey(id)) {
      throw TripGuardException('Правило $id уже существует');
    }
    if (_rules.length >= config.maxRules) {
      throw const TripGuardException('Превышен лимит правил hot folders');
    }
    _rules[id] = rule;
    if (_active && rule.enabled && !_panicLocked) {
      await _watcher.startWatching(rule);
    }
  }

  Future<void> removeRule(String ruleId) async {
    final removed = _rules.remove(ruleId);
    if (removed == null) {
      return;
    }
    _lastEventAt.removeWhere((key, _) => key.startsWith('$ruleId|'));
    _rateWindows.remove(ruleId);
    if (_active) {
      try {
        await _watcher.stopWatching(ruleId);
      } catch (_) {
        // Наблюдение могло быть уже снято.
      }
    }
  }

  Future<void> start() async {
    if (_panicLocked) {
      throw const TripGuardException('Hot folders заблокированы Panic Lock');
    }
    if (_active) {
      return;
    }
    _subscription ??= _watcher.events.listen((event) {
      unawaited(handleEvent(event));
    });
    for (final rule in _rules.values) {
      if (!rule.enabled) {
        continue;
      }
      await _watcher.startWatching(rule);
    }
    _active = true;
  }

  Future<void> stop() async {
    _active = false;
    await _subscription?.cancel();
    _subscription = null;
    for (final ruleId in _rules.keys) {
      try {
        await _watcher.stopWatching(ruleId);
      } catch (_) {
        // Правило могло быть уже снято.
      }
    }
  }

  Future<HotFolderEventResult> handleEvent(HotFolderEvent event) async {
    final now = _clock().toUtc();
    final rule = _rules[event.ruleId];
    if (rule == null || !rule.enabled) {
      return _finish(
        HotFolderEventResult(
          ruleId: event.ruleId,
          path: event.path,
          status: 'rule_not_found',
          at: now,
        ),
      );
    }
    if (_panicLocked) {
      return _finish(
        HotFolderEventResult(
          ruleId: event.ruleId,
          path: event.path,
          status: 'panic_locked',
          at: now,
          action: rule.action,
        ),
      );
    }
    final normalizedPath = _normalizePath(event.path);
    if (!_isWithinRoot(rule.path, normalizedPath)) {
      return _finish(
        HotFolderEventResult(
          ruleId: rule.id,
          path: event.path,
          status: 'outside_root',
          at: now,
          action: rule.action,
        ),
      );
    }
    if (_isTempFile(normalizedPath)) {
      return _finish(
        HotFolderEventResult(
          ruleId: rule.id,
          path: event.path,
          status: 'temp_file',
          at: now,
          action: rule.action,
        ),
      );
    }
    if (!_extensionAllowed(rule, normalizedPath)) {
      return _finish(
        HotFolderEventResult(
          ruleId: rule.id,
          path: event.path,
          status: 'extension_blocked',
          at: now,
          action: rule.action,
        ),
      );
    }
    final size = event.sizeBytes;
    if (size != null && size > rule.maxFileBytes) {
      return _finish(
        HotFolderEventResult(
          ruleId: rule.id,
          path: event.path,
          status: 'too_large',
          at: now,
          action: rule.action,
        ),
      );
    }
    final debounceKey = '${rule.id}|$normalizedPath';
    final lastAt = _lastEventAt[debounceKey];
    if (lastAt != null && now.difference(lastAt) < rule.debounce) {
      return _finish(
        HotFolderEventResult(
          ruleId: rule.id,
          path: event.path,
          status: 'debounced',
          at: now,
          action: rule.action,
        ),
      );
    }
    final window = _rateWindows.putIfAbsent(rule.id, () => <DateTime>[]);
    window.removeWhere((at) => now.difference(at) > const Duration(minutes: 1));
    if (window.length >= config.maxEventsPerMinutePerRule) {
      return _finish(
        HotFolderEventResult(
          ruleId: rule.id,
          path: event.path,
          status: 'rate_limited',
          at: now,
          action: rule.action,
        ),
      );
    }
    _lastEventAt[debounceKey] = now;
    window.add(now);
    try {
      await _dispatcher.dispatch(rule, event.path);
      return _finish(
        HotFolderEventResult(
          ruleId: rule.id,
          path: event.path,
          status: 'processed',
          at: now,
          action: rule.action,
        ),
      );
    } catch (error) {
      return _finish(
        HotFolderEventResult(
          ruleId: rule.id,
          path: event.path,
          status: 'error',
          at: now,
          action: rule.action,
          error: '$error',
        ),
      );
    }
  }

  HotFolderEventResult _finish(HotFolderEventResult result) {
    if (result.processed || result.status == 'error') {
      _results.insert(0, result);
      if (_results.length > config.maxAuditEntries) {
        _results.removeRange(config.maxAuditEntries, _results.length);
      }
    }
    if (!_resultsController.isClosed) {
      _resultsController.add(result);
    }
    return result;
  }

  Future<void> panicLock() async {
    _panicLocked = true;
    _lastEventAt.clear();
    _rateWindows.clear();
    await stop();
  }

  Future<void> unlock() async {
    _panicLocked = false;
  }

  Map<String, dynamic> status() => <String, dynamic>{
    'active': _active,
    'panicLocked': _panicLocked,
    'rules': _rules.length,
    'results': _results.length,
  };

  Future<void> dispose() async {
    await stop();
    await _watcher.dispose();
    if (!_resultsController.isClosed) {
      await _resultsController.close();
    }
  }

  static bool _isTempFile(String normalizedPath) {
    final name = normalizedPath.split('/').last;
    return name.startsWith(r'~$') ||
        name.endsWith('.tmp') ||
        name.endsWith('.part') ||
        name.endsWith('.crdownload') ||
        name.endsWith('~');
  }

  static String _normalizePath(String raw) {
    var value = raw.trim().replaceAll('\\', '/');
    value = value.replaceAll(RegExp(r'/+'), '/');
    while (value.length > 3 && value.endsWith('/')) {
      value = value.substring(0, value.length - 1);
    }
    return value.toLowerCase();
  }

  static bool _isWithinRoot(String root, String normalizedPath) {
    final normalizedRoot = _normalizePath(root);
    if (normalizedRoot.isEmpty) {
      return false;
    }
    final segments = normalizedPath.split('/');
    if (segments.contains('..')) {
      return false;
    }
    if (normalizedPath == normalizedRoot) {
      return false;
    }
    return normalizedPath.startsWith('$normalizedRoot/');
  }

  static bool _extensionAllowed(HotFolderRule rule, String normalizedPath) {
    if (rule.allowedExtensions.isEmpty) {
      return true;
    }
    final name = normalizedPath.split('/').last;
    final dot = name.lastIndexOf('.');
    if (dot <= 0 || dot == name.length - 1) {
      return false;
    }
    final extension = name.substring(dot).toLowerCase();
    final allowed = rule.allowedExtensions.map((item) {
      final trimmed = item.trim().toLowerCase();
      return trimmed.startsWith('.') ? trimmed : '.$trimmed';
    }).toSet();
    return allowed.contains(extension);
  }
}

// ---------------------------------------------------------------------------
// Trip Guard
// ---------------------------------------------------------------------------

class TripGuardConfig {
  const TripGuardConfig({
    this.thresholds = const TelemetryThresholds(),
    this.pollInterval = const Duration(seconds: 15),
    this.alertCooldown = const Duration(minutes: 5),
    this.panicLockOnUnauthorized = false,
  });

  final TelemetryThresholds thresholds;
  final Duration pollInterval;
  final Duration alertCooldown;
  final bool panicLockOnUnauthorized;
}

class TripGuardService implements ProModule {
  TripGuardService({
    required TelemetryProvider telemetry,
    PowerSessionMonitor? powerMonitor,
    ControlChannelPublisher? publisher,
    PanicLockHandler? panicLockHandler,
    HotFolderService? hotFolders,
    this.config = const TripGuardConfig(),
    DateTime Function()? clock,
  }) : _telemetry = telemetry,
       _powerMonitor = powerMonitor ?? MethodChannelPowerSessionMonitor(),
       _publisher = publisher ?? IrohControlPublisher(),
       _panicLockHandler = panicLockHandler ?? MethodChannelPanicLockHandler(),
       _hotFolders = hotFolders,
       _clock = clock ?? DateTime.now;

  final TelemetryProvider _telemetry;
  final PowerSessionMonitor _powerMonitor;
  final ControlChannelPublisher _publisher;
  final PanicLockHandler _panicLockHandler;
  final HotFolderService? _hotFolders;
  final TripGuardConfig config;
  final DateTime Function() _clock;

  final StreamController<TelemetryAlert> _alertsController =
      StreamController<TelemetryAlert>.broadcast();
  final StreamController<ControlAlarm> _alarmsController =
      StreamController<ControlAlarm>.broadcast();
  final List<TelemetryAlert> _alerts = <TelemetryAlert>[];
  final List<PowerSessionEvent> _sessionEvents = <PowerSessionEvent>[];
  final List<ControlAlarm> _alarms = <ControlAlarm>[];
  final Map<String, DateTime> _lastAlertAtByCode = <String, DateTime>{};
  StreamSubscription<PowerSessionEvent>? _powerSubscription;
  Timer? _pollTimer;
  TelemetrySnapshot? _lastSnapshot;
  bool _active = false;
  bool _armed = false;
  bool _panicLocked = false;
  DateTime? _expectedWindowEnd;
  String? _lastError;

  @override
  ProModuleId get moduleId => ProModuleId.tripGuard;

  @override
  bool get isRunning => _active;

  bool get isArmed => _armed;

  bool get isPanicLocked => _panicLocked;

  TelemetrySnapshot? get lastSnapshot => _lastSnapshot;

  List<TelemetryAlert> get alerts => List<TelemetryAlert>.unmodifiable(_alerts);

  List<PowerSessionEvent> get sessionEvents =>
      List<PowerSessionEvent>.unmodifiable(_sessionEvents);

  List<ControlAlarm> get controlAlarms =>
      List<ControlAlarm>.unmodifiable(_alarms);

  Stream<TelemetryAlert> get alertStream => _alertsController.stream;

  Stream<ControlAlarm> get alarmStream => _alarmsController.stream;

  HotFolderService? get hotFolders => _hotFolders;

  String? get lastError => _lastError;

  @override
  Future<void> start() async {
    if (_panicLocked) {
      throw const TripGuardException('Trip Guard заблокирован Panic Lock');
    }
    if (_active) {
      return;
    }
    await _powerMonitor.start();
    _powerSubscription ??= _powerMonitor.events.listen((event) {
      unawaited(_handlePowerEvent(event));
    });
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(config.pollInterval, (_) {
      unawaited(poll());
    });
    if (_hotFolders != null) {
      await _hotFolders.start();
    }
    _active = true;
  }

  @override
  Future<void> stop() async {
    _active = false;
    _pollTimer?.cancel();
    _pollTimer = null;
    await _powerSubscription?.cancel();
    _powerSubscription = null;
    try {
      await _powerMonitor.stop();
    } catch (_) {
      // Монитор мог быть не запущен.
    }
    if (_hotFolders != null) {
      await _hotFolders.stop();
    }
  }

  Future<List<TelemetryAlert>> poll() async {
    if (_panicLocked) {
      return const <TelemetryAlert>[];
    }
    TelemetrySnapshot snapshot;
    try {
      snapshot = await _telemetry.read();
    } catch (error) {
      _lastError = '$error';
      return const <TelemetryAlert>[];
    }
    _lastSnapshot = snapshot;
    _lastError = null;
    return evaluate(snapshot);
  }

  List<TelemetryAlert> evaluate(TelemetrySnapshot snapshot) {
    final thresholds = config.thresholds;
    final now = _clock().toUtc();
    final candidates = <TelemetryAlert>[];

    void checkHigh({
      required double? value,
      required double threshold,
      required String code,
      required String message,
      required String metric,
      AlertSeverity severity = AlertSeverity.critical,
    }) {
      if (value != null && value >= threshold) {
        candidates.add(
          TelemetryAlert(
            code: code,
            severity: severity,
            message: message,
            metric: metric,
            value: value,
            threshold: threshold,
            timestamp: now,
          ),
        );
      }
    }

    checkHigh(
      value: snapshot.cpuTempC,
      threshold: thresholds.cpuTempC,
      code: 'cpu_temp',
      message: 'Перегрев CPU: ${snapshot.cpuTempC?.toStringAsFixed(1)} °C',
      metric: 'cpuTempC',
    );
    checkHigh(
      value: snapshot.gpuTempC,
      threshold: thresholds.gpuTempC,
      code: 'gpu_temp',
      message: 'Перегрев GPU: ${snapshot.gpuTempC?.toStringAsFixed(1)} °C',
      metric: 'gpuTempC',
    );
    checkHigh(
      value: snapshot.nvmeTempC,
      threshold: thresholds.nvmeTempC,
      code: 'nvme_temp',
      message: 'Перегрев NVMe: ${snapshot.nvmeTempC?.toStringAsFixed(1)} °C',
      metric: 'nvmeTempC',
    );
    checkHigh(
      value: snapshot.memoryUsedPercent,
      threshold: thresholds.memoryUsedPercent,
      code: 'memory_used',
      message:
          'Высокая загрузка памяти: ${snapshot.memoryUsedPercent?.toStringAsFixed(0)}%',
      metric: 'memoryUsedPercent',
    );
    if (snapshot.smartHealthy == false) {
      candidates.add(
        TelemetryAlert(
          code: 'smart_health',
          severity: AlertSeverity.critical,
          message: 'SMART NVMe сообщает об ошибке накопителя',
          metric: 'smartHealthy',
          value: 0,
          threshold: 1,
          timestamp: now,
        ),
      );
    }
    final diskFree = snapshot.diskFreePercent;
    if (diskFree != null && diskFree < thresholds.minDiskFreePercent) {
      candidates.add(
        TelemetryAlert(
          code: 'disk_free',
          severity: AlertSeverity.critical,
          message: 'Мало свободного места: ${diskFree.toStringAsFixed(1)}%',
          metric: 'diskFreePercent',
          value: diskFree,
          threshold: thresholds.minDiskFreePercent,
          timestamp: now,
        ),
      );
    }
    final battery = snapshot.batteryPercent;
    if (battery != null &&
        battery < thresholds.minBatteryPercent &&
        snapshot.batteryCharging != true) {
      candidates.add(
        TelemetryAlert(
          code: 'battery_low',
          severity: AlertSeverity.warning,
          message: 'Низкий заряд батареи: ${battery.toStringAsFixed(0)}%',
          metric: 'batteryPercent',
          value: battery,
          threshold: thresholds.minBatteryPercent,
          timestamp: now,
        ),
      );
    }
    for (final process in snapshot.stuckProcesses) {
      if (process.hungMinutes >= thresholds.stuckProcessMinutes) {
        candidates.add(
          TelemetryAlert(
            code: 'stuck_process:${process.name}:${process.pid}',
            severity: AlertSeverity.warning,
            message:
                'Зависший процесс ${process.name} (${process.hungMinutes.toStringAsFixed(0)} мин)',
            metric: 'stuckProcess',
            value: process.hungMinutes,
            threshold: thresholds.stuckProcessMinutes,
            timestamp: now,
          ),
        );
      }
    }

    final emitted = <TelemetryAlert>[];
    for (final alert in candidates) {
      final lastAt = _lastAlertAtByCode[alert.code];
      if (lastAt != null && now.difference(lastAt) < config.alertCooldown) {
        continue;
      }
      _lastAlertAtByCode[alert.code] = now;
      _alerts.insert(0, alert);
      if (_alerts.length > 100) {
        _alerts.removeRange(100, _alerts.length);
      }
      emitted.add(alert);
      if (!_alertsController.isClosed) {
        _alertsController.add(alert);
      }
    }
    return emitted;
  }

  void arm({Duration? expectedWindow}) {
    _armed = true;
    _expectedWindowEnd = expectedWindow == null
        ? null
        : _clock().toUtc().add(expectedWindow);
  }

  void disarm() {
    _armed = false;
    _expectedWindowEnd = null;
  }

  Future<void> _handlePowerEvent(PowerSessionEvent event) async {
    _sessionEvents.insert(0, event);
    if (_sessionEvents.length > 50) {
      _sessionEvents.removeRange(50, _sessionEvents.length);
    }
    if (_panicLocked || !_armed || !event.isUnauthorizedCandidate) {
      return;
    }
    final now = _clock().toUtc();
    final expectedEnd = _expectedWindowEnd;
    if (expectedEnd != null && !now.isAfter(expectedEnd)) {
      _expectedWindowEnd = null;
      return;
    }
    final alarm = ControlAlarm(
      type: 'unauthorized_power_event',
      message: 'Несанкционированное событие питания/сессии: ${event.type.name}',
      timestamp: now,
      details: <String, dynamic>{
        'event': event.type.name,
        'user': event.userName,
        'source': event.source,
      },
    );
    await _emitAlarm(alarm);
    if (config.panicLockOnUnauthorized) {
      await triggerPanicLock(reason: 'Несанкционированный доступ');
    }
  }

  Future<void> _emitAlarm(ControlAlarm alarm) async {
    _alarms.insert(0, alarm);
    if (_alarms.length > 100) {
      _alarms.removeRange(100, _alarms.length);
    }
    if (!_alarmsController.isClosed) {
      _alarmsController.add(alarm);
    }
    try {
      await _publisher.publishAlarm(alarm);
    } catch (error) {
      _lastError = '$error';
    }
  }

  Future<void> publishStatus() async {
    try {
      await _publisher.publishStatus(status());
    } catch (error) {
      _lastError = '$error';
    }
  }

  /// Panic Lock: немедленно блокирует ПК и отправляет тревогу в `#control`.
  Future<void> triggerPanicLock({String reason = 'Panic Lock'}) async {
    _panicLocked = true;
    _armed = false;
    try {
      await _panicLockHandler.execute();
    } catch (error) {
      _lastError = '$error';
    }
    await _emitAlarm(
      ControlAlarm(
        type: 'panic_lock',
        message: reason,
        timestamp: _clock().toUtc(),
      ),
    );
    if (_hotFolders != null) {
      await _hotFolders.panicLock();
    }
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  @override
  Future<void> panicLock() async {
    await triggerPanicLock();
  }

  @override
  Future<void> unlock() async {
    _panicLocked = false;
    _lastAlertAtByCode.clear();
    if (_hotFolders != null) {
      await _hotFolders.unlock();
    }
  }

  @override
  Map<String, dynamic> status() => <String, dynamic>{
    'active': _active,
    'armed': _armed,
    'panicLocked': _panicLocked,
    'lastCpuTempC': _lastSnapshot?.cpuTempC,
    'lastGpuTempC': _lastSnapshot?.gpuTempC,
    'lastNvmeTempC': _lastSnapshot?.nvmeTempC,
    'lastMemoryUsedPercent': _lastSnapshot?.memoryUsedPercent,
    'lastDiskFreePercent': _lastSnapshot?.diskFreePercent,
    'lastBatteryPercent': _lastSnapshot?.batteryPercent,
    'alerts': _alerts.length,
    'controlAlarms': _alarms.length,
    'hotFolderRules': _hotFolders?.rules.length ?? 0,
    'lastError': _lastError,
  };

  Future<void> dispose() async {
    await stop();
    if (!_alertsController.isClosed) {
      await _alertsController.close();
    }
    if (!_alarmsController.isClosed) {
      await _alarmsController.close();
    }
  }
}

double? _asDouble(dynamic value) {
  if (value is num) {
    return value.toDouble();
  }
  if (value is String) {
    return double.tryParse(value.trim());
  }
  return null;
}
