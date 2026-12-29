/// Visual RPA: запись и воспроизведение сценариев без LLM (Этап 8).
///
/// Запись: rdev (ввод) + uiautomation-rs (ID элементов, окно, координаты,
/// действие, задержка) → версионируемый JSON. Воспроизведение: enigo по
/// кнопке/голосу, таймауты/повторы/условия ожидания элемента, скорость
/// ~2 секунды на шаг, 0 токенов LLM, отмена и интеграция с Kill-Switch.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';

import '../agent/kill_switch.dart';
import '../agent/voice_models.dart' show ScreenRect;
import '../agent/voice_screen_agent.dart' show InputExecutor, MouseButton;
import 'pro_common.dart';

class RpaException implements Exception {
  const RpaException(this.message);

  final String message;

  @override
  String toString() => 'RpaException: $message';
}

class RpaValidationException extends RpaException {
  RpaValidationException(this.errors)
    : super('Сценарий не прошёл валидацию: ${errors.join('; ')}');

  final List<String> errors;
}

// ---------------------------------------------------------------------------
// Модель сценария и версионирование JSON
// ---------------------------------------------------------------------------

enum RpaStepType {
  click,
  doubleClick,
  rightClick,
  typeText,
  pressHotkey,
  scroll,
  wait,
  waitForElement,
  focusWindow,
}

class RpaStep {
  const RpaStep({
    required this.id,
    required this.type,
    this.x,
    this.y,
    this.text = '',
    this.keys = const <String>[],
    this.scrollDeltaX = 0,
    this.scrollDeltaY = 0,
    this.delayMs = 0,
    this.timeoutMs = 2000,
    this.retries = 0,
    this.automationId = '',
    this.elementName = '',
    this.controlType = '',
    this.windowTitle = '',
    this.processName = '',
  });

  final String id;
  final RpaStepType type;
  final double? x;
  final double? y;
  final String text;
  final List<String> keys;
  final double scrollDeltaX;
  final double scrollDeltaY;
  final int delayMs;
  final int timeoutMs;
  final int retries;
  final String automationId;
  final String elementName;
  final String controlType;
  final String windowTitle;
  final String processName;

  bool get hasElementLocator =>
      automationId.trim().isNotEmpty || elementName.trim().isNotEmpty;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'type': type.name,
    if (x != null) 'x': x,
    if (y != null) 'y': y,
    if (text.isNotEmpty) 'text': text,
    if (keys.isNotEmpty) 'keys': keys,
    if (scrollDeltaX != 0) 'scrollDeltaX': scrollDeltaX,
    if (scrollDeltaY != 0) 'scrollDeltaY': scrollDeltaY,
    'delayMs': delayMs,
    'timeoutMs': timeoutMs,
    'retries': retries,
    if (automationId.isNotEmpty) 'automationId': automationId,
    if (elementName.isNotEmpty) 'elementName': elementName,
    if (controlType.isNotEmpty) 'controlType': controlType,
    if (windowTitle.isNotEmpty) 'windowTitle': windowTitle,
    if (processName.isNotEmpty) 'processName': processName,
  };

  static RpaStep? tryFromJson(Map<String, dynamic> json) {
    final id = '${json['id'] ?? ''}'.trim();
    final rawType = '${json['type'] ?? ''}'.trim();
    RpaStepType? type;
    for (final value in RpaStepType.values) {
      if (value.name == rawType) {
        type = value;
        break;
      }
    }
    if (id.isEmpty || type == null) {
      return null;
    }
    final rawKeys = json['keys'];
    final keys = <String>[];
    if (rawKeys is List) {
      for (final item in rawKeys) {
        final key = '$item'.trim();
        if (key.isNotEmpty) {
          keys.add(key);
        }
      }
    }
    return RpaStep(
      id: id,
      type: type,
      x: (json['x'] as num?)?.toDouble(),
      y: (json['y'] as num?)?.toDouble(),
      text: '${json['text'] ?? ''}',
      keys: List<String>.unmodifiable(keys),
      scrollDeltaX: (json['scrollDeltaX'] as num?)?.toDouble() ?? 0,
      scrollDeltaY: (json['scrollDeltaY'] as num?)?.toDouble() ?? 0,
      delayMs: (json['delayMs'] as num?)?.toInt() ?? 0,
      timeoutMs: (json['timeoutMs'] as num?)?.toInt() ?? 2000,
      retries: (json['retries'] as num?)?.toInt() ?? 0,
      automationId: '${json['automationId'] ?? ''}',
      elementName: '${json['elementName'] ?? ''}',
      controlType: '${json['controlType'] ?? ''}',
      windowTitle: '${json['windowTitle'] ?? ''}',
      processName: '${json['processName'] ?? ''}',
    );
  }
}

class RpaScenario {
  const RpaScenario({
    required this.id,
    required this.name,
    required this.createdAt,
    this.schemaVersion = RpaScenarioCodec.currentVersion,
    required this.steps,
  });

  final String id;
  final String name;
  final DateTime createdAt;
  final int schemaVersion;
  final List<RpaStep> steps;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'schemaVersion': schemaVersion,
    'id': id,
    'name': name,
    'createdAt': createdAt.toUtc().millisecondsSinceEpoch,
    'steps': steps.map((step) => step.toJson()).toList(growable: false),
  };
}

class RpaScenarioCodec {
  const RpaScenarioCodec._();

  static const int currentVersion = 1;
  static const int maxSteps = 500;
  static const int maxStepDelayMs = 10000;
  static const int maxTimeoutMs = 10000;
  static const int maxRetries = 3;

  static String encode(RpaScenario scenario) {
    final errors = validate(scenario);
    if (errors.isNotEmpty) {
      throw RpaValidationException(errors);
    }
    return jsonEncode(scenario.toJson());
  }

  static RpaScenario decode(String raw) {
    dynamic decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      throw RpaValidationException(<String>['Некорректный JSON сценария']);
    }
    if (decoded is! Map) {
      throw RpaValidationException(<String>['Ожидался JSON-объект']);
    }
    return fromMap(Map<String, dynamic>.from(decoded));
  }

  static RpaScenario fromMap(Map<String, dynamic> map) {
    final errors = <String>[];
    final version = (map['schemaVersion'] as num?)?.toInt();
    if (version != currentVersion) {
      errors.add(
        'Неподдерживаемая версия сценария: ${version ?? 'нет'} '
        '(ожидается $currentVersion)',
      );
    }
    final id = '${map['id'] ?? ''}'.trim();
    if (id.isEmpty) {
      errors.add('Не указан id сценария');
    }
    final name = '${map['name'] ?? ''}'.trim();
    final rawCreatedAt = (map['createdAt'] as num?)?.toInt() ?? 0;
    final rawSteps = map['steps'];
    final steps = <RpaStep>[];
    if (rawSteps is! List) {
      errors.add('Список шагов отсутствует');
    } else {
      for (var i = 0; i < rawSteps.length; i++) {
        final item = rawSteps[i];
        if (item is! Map) {
          errors.add('Шаг $i: ожидался объект');
          continue;
        }
        final step = RpaStep.tryFromJson(Map<String, dynamic>.from(item));
        if (step == null) {
          errors.add('Шаг $i: неизвестный тип или пустой id');
          continue;
        }
        steps.add(step);
      }
    }
    if (errors.isNotEmpty) {
      throw RpaValidationException(errors);
    }
    final scenario = RpaScenario(
      id: id,
      name: name,
      createdAt: DateTime.fromMillisecondsSinceEpoch(
        rawCreatedAt > 0 ? rawCreatedAt : 0,
        isUtc: true,
      ),
      schemaVersion: version!,
      steps: List<RpaStep>.unmodifiable(steps),
    );
    final validationErrors = validate(scenario);
    if (validationErrors.isNotEmpty) {
      throw RpaValidationException(validationErrors);
    }
    return scenario;
  }

  static List<String> validate(RpaScenario scenario) {
    final errors = <String>[];
    if (scenario.schemaVersion != currentVersion) {
      errors.add('Неподдерживаемая версия сценария: ${scenario.schemaVersion}');
    }
    if (scenario.id.trim().isEmpty) {
      errors.add('Не указан id сценария');
    }
    if (scenario.name.length > 200) {
      errors.add('Слишком длинное имя сценария');
    }
    if (scenario.steps.isEmpty) {
      errors.add('Сценарий не содержит шагов');
    }
    if (scenario.steps.length > maxSteps) {
      errors.add('Превышен лимит шагов ($maxSteps)');
    }
    final ids = <String>{};
    for (var i = 0; i < scenario.steps.length; i++) {
      final step = scenario.steps[i];
      final prefix = 'Шаг ${i + 1}';
      if (step.id.trim().isEmpty || !ids.add(step.id)) {
        errors.add('$prefix: пустой или повторяющийся id');
      }
      if (step.delayMs < 0 || step.delayMs > maxStepDelayMs) {
        errors.add('$prefix: задержка вне диапазона 0..$maxStepDelayMs мс');
      }
      if (step.timeoutMs < 100 || step.timeoutMs > maxTimeoutMs) {
        errors.add('$prefix: тайм-аут вне диапазона 100..$maxTimeoutMs мс');
      }
      if (step.retries < 0 || step.retries > maxRetries) {
        errors.add('$prefix: число повторов вне диапазона 0..$maxRetries');
      }
      switch (step.type) {
        case RpaStepType.click:
        case RpaStepType.doubleClick:
        case RpaStepType.rightClick:
          if (step.x == null ||
              step.y == null ||
              !step.x!.isFinite ||
              !step.y!.isFinite) {
            errors.add('$prefix: не заданы конечные координаты клика');
          }
        case RpaStepType.typeText:
          if (step.text.isEmpty || step.text.length > 2000) {
            errors.add('$prefix: некорректный текст ввода');
          }
        case RpaStepType.pressHotkey:
          if (step.keys.isEmpty || step.keys.length > 8) {
            errors.add('$prefix: некорректная горячая клавиша');
          }
        case RpaStepType.scroll:
          if (!step.scrollDeltaX.isFinite || !step.scrollDeltaY.isFinite) {
            errors.add('$prefix: некорректная величина прокрутки');
          }
        case RpaStepType.wait:
          if (step.delayMs > maxStepDelayMs) {
            errors.add('$prefix: слишком длинное ожидание');
          }
        case RpaStepType.waitForElement:
          if (!step.hasElementLocator) {
            errors.add('$prefix: не задан элемент для ожидания');
          }
        case RpaStepType.focusWindow:
          if (step.windowTitle.trim().isEmpty) {
            errors.add('$prefix: не задано окно');
          }
      }
    }
    return errors;
  }
}

// ---------------------------------------------------------------------------
// Запись: rdev + uiautomation-rs
// ---------------------------------------------------------------------------

class RpaRawEvent {
  const RpaRawEvent({
    required this.type,
    required this.timestamp,
    this.x = 0,
    this.y = 0,
    this.text = '',
    this.keys = const <String>[],
    this.scrollDeltaX = 0,
    this.scrollDeltaY = 0,
    this.windowTitle = '',
    this.processName = '',
    this.waitMs = 0,
  });

  final String type;
  final DateTime timestamp;
  final double x;
  final double y;
  final String text;
  final List<String> keys;
  final double scrollDeltaX;
  final double scrollDeltaY;
  final String windowTitle;
  final String processName;
  final int waitMs;
}

class RpaElementInfo {
  const RpaElementInfo({
    required this.automationId,
    required this.name,
    required this.controlType,
    required this.bounds,
    this.windowTitle = '',
    this.processName = '',
  });

  final String automationId;
  final String name;
  final String controlType;
  final ScreenRect bounds;
  final String windowTitle;
  final String processName;

  static RpaElementInfo? tryFromJson(Map<String, dynamic> json) {
    final rawBounds = json['bounds'];
    ScreenRect? bounds;
    if (rawBounds is Map) {
      final map = Map<String, dynamic>.from(rawBounds);
      final left = (map['left'] as num?)?.toDouble();
      final top = (map['top'] as num?)?.toDouble();
      final width = (map['width'] as num?)?.toDouble();
      final height = (map['height'] as num?)?.toDouble();
      if (left != null && top != null && width != null && height != null) {
        bounds = ScreenRect(left: left, top: top, width: width, height: height);
      }
    }
    if (bounds == null) {
      return null;
    }
    return RpaElementInfo(
      automationId: '${json['automationId'] ?? ''}',
      name: '${json['name'] ?? ''}',
      controlType: '${json['controlType'] ?? ''}',
      bounds: bounds,
      windowTitle: '${json['windowTitle'] ?? ''}',
      processName: '${json['processName'] ?? ''}',
    );
  }
}

class RpaElementQuery {
  const RpaElementQuery({
    this.automationId = '',
    this.name = '',
    this.controlType = '',
    this.windowTitle = '',
  });

  final String automationId;
  final String name;
  final String controlType;
  final String windowTitle;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'automationId': automationId,
    'name': name,
    'controlType': controlType,
    'windowTitle': windowTitle,
  };
}

abstract class RpaEventSource {
  Stream<RpaRawEvent> get events;

  Future<void> startRecording();

  Future<void> stopRecording();
}

/// rdev + uiautomation-rs через нативный канал.
class MethodChannelRpaEventSource implements RpaEventSource {
  MethodChannelRpaEventSource({
    MethodChannel? methodChannel,
    EventChannel? eventChannel,
    Stream<dynamic>? eventStream,
  }) : _methodChannel =
           methodChannel ?? const MethodChannel('lan_sync/rpa_record'),
       _eventChannel =
           eventChannel ?? const EventChannel('lan_sync/rpa_record/events'),
       _eventStream = eventStream;

  final MethodChannel _methodChannel;
  final EventChannel _eventChannel;
  final Stream<dynamic>? _eventStream;
  final StreamController<RpaRawEvent> _controller =
      StreamController<RpaRawEvent>.broadcast();
  StreamSubscription<dynamic>? _subscription;

  @override
  Stream<RpaRawEvent> get events => _controller.stream;

  @override
  Future<void> startRecording() async {
    try {
      await _methodChannel.invokeMethod<void>('startRecording');
    } on MissingPluginException {
      throw const RpaException('Запись rdev/uiautomation-rs недоступна');
    } on PlatformException catch (error) {
      throw RpaException(
        'Не удалось начать запись: ${error.message ?? error.code}',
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
        // Ошибки потока не завершают запись.
      },
    );
  }

  RpaRawEvent? _parseEvent(dynamic event) {
    if (event is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(event);
    final type = '${map['type'] ?? ''}'.trim();
    if (type.isEmpty) {
      return null;
    }
    final timestampMs = (map['timestampMs'] as num?)?.toInt();
    final rawKeys = map['keys'];
    final keys = <String>[];
    if (rawKeys is List) {
      for (final item in rawKeys) {
        final key = '$item'.trim();
        if (key.isNotEmpty) {
          keys.add(key);
        }
      }
    }
    return RpaRawEvent(
      type: type,
      timestamp: timestampMs != null && timestampMs > 0
          ? DateTime.fromMillisecondsSinceEpoch(timestampMs, isUtc: true)
          : DateTime.now().toUtc(),
      x: (map['x'] as num?)?.toDouble() ?? 0,
      y: (map['y'] as num?)?.toDouble() ?? 0,
      text: '${map['text'] ?? ''}',
      keys: keys,
      scrollDeltaX: (map['scrollDeltaX'] as num?)?.toDouble() ?? 0,
      scrollDeltaY: (map['scrollDeltaY'] as num?)?.toDouble() ?? 0,
      windowTitle: '${map['windowTitle'] ?? ''}',
      processName: '${map['processName'] ?? ''}',
      waitMs: (map['waitMs'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  Future<void> stopRecording() async {
    await _subscription?.cancel();
    _subscription = null;
    try {
      await _methodChannel.invokeMethod<void>('stopRecording');
    } catch (_) {
      // Канал мог быть уже закрыт.
    }
  }

  Future<void> dispose() async {
    await stopRecording();
    if (!_controller.isClosed) {
      await _controller.close();
    }
  }
}

abstract class RpaWindowLookup {
  Future<RpaElementInfo?> elementAt(double x, double y);

  Future<RpaElementInfo?> findByQuery(RpaElementQuery query);
}

/// uiautomation-rs через нативный канал.
class MethodChannelRpaWindowLookup implements RpaWindowLookup {
  MethodChannelRpaWindowLookup({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('lan_sync/uia');

  final MethodChannel _channel;

  @override
  Future<RpaElementInfo?> elementAt(double x, double y) async {
    try {
      final raw = await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'elementAt',
        <String, dynamic>{'x': x, 'y': y},
      );
      return raw == null
          ? null
          : RpaElementInfo.tryFromJson(Map<String, dynamic>.from(raw));
    } on MissingPluginException {
      throw const RpaException('uiautomation-rs недоступен на платформе');
    } on PlatformException catch (error) {
      throw RpaException(
        'Ошибка поиска элемента: ${error.message ?? error.code}',
      );
    }
  }

  @override
  Future<RpaElementInfo?> findByQuery(RpaElementQuery query) async {
    try {
      final raw = await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'findElement',
        query.toJson(),
      );
      return raw == null
          ? null
          : RpaElementInfo.tryFromJson(Map<String, dynamic>.from(raw));
    } on MissingPluginException {
      throw const RpaException('uiautomation-rs недоступен на платформе');
    } on PlatformException catch (error) {
      throw RpaException(
        'Ошибка ожидания элемента: ${error.message ?? error.code}',
      );
    }
  }
}

class RpaRecordingConfig {
  const RpaRecordingConfig({
    this.maxSteps = 500,
    this.maxDelayMs = RpaScenarioCodec.maxStepDelayMs,
    this.mergeTextThresholdMs = 1200,
    this.defaultTimeoutMs = 2000,
    this.defaultRetries = 0,
  });

  final int maxSteps;
  final int maxDelayMs;
  final int mergeTextThresholdMs;
  final int defaultTimeoutMs;
  final int defaultRetries;
}

class VisualRpaRecorder {
  VisualRpaRecorder({
    required RpaEventSource source,
    RpaWindowLookup? lookup,
    this.config = const RpaRecordingConfig(),
    DateTime Function()? clock,
  }) : _source = source,
       _lookup = lookup,
       _clock = clock ?? DateTime.now;

  final RpaEventSource _source;
  final RpaWindowLookup? _lookup;
  final RpaRecordingConfig config;
  final DateTime Function() _clock;

  final List<RpaStep> _steps = <RpaStep>[];
  StreamSubscription<RpaRawEvent>? _subscription;
  Future<void> _eventChain = Future<void>.value();
  DateTime? _lastEventAt;
  bool _recording = false;

  bool get isRecording => _recording;

  List<RpaStep> get recordedSteps => List<RpaStep>.unmodifiable(_steps);

  Future<void> start() async {
    if (_recording) {
      throw const RpaException('Запись уже идёт');
    }
    _steps.clear();
    _lastEventAt = null;
    _eventChain = Future<void>.value();
    await _source.startRecording();
    _recording = true;
    _subscription = _source.events.listen((event) {
      _eventChain = _eventChain.then((_) async {
        try {
          await _handleEvent(event);
        } catch (_) {
          // Ошибка обработки одного события не должна ломать запись.
        }
      });
    });
  }

  Future<RpaScenario> stop({String name = ''}) async {
    if (!_recording) {
      throw const RpaException('Запись не активна');
    }
    // Даём уже поставленным в поток событиям дойти до очереди обработки.
    await Future<void>.delayed(Duration.zero);
    await _eventChain;
    _recording = false;
    await _subscription?.cancel();
    _subscription = null;
    try {
      await _source.stopRecording();
    } catch (_) {
      // Остановка источника не должна терять записанные шаги.
    }
    final now = _clock().toUtc();
    final effectiveName = name.trim().isEmpty
        ? 'Сценарий ${now.toIso8601String().substring(0, 16).replaceAll('T', ' ')}'
        : name.trim();
    return RpaScenario(
      id: 'rpa-${now.millisecondsSinceEpoch.toRadixString(36)}-${randomHexId(4)}',
      name: effectiveName,
      createdAt: now,
      steps: List<RpaStep>.unmodifiable(_steps),
    );
  }

  Future<void> cancel() async {
    if (!_recording) {
      return;
    }
    _recording = false;
    await _subscription?.cancel();
    _subscription = null;
    _steps.clear();
    try {
      await _source.stopRecording();
    } catch (_) {
      // Источник мог быть уже остановлен.
    }
  }

  Future<void> _handleEvent(RpaRawEvent event) async {
    if (!_recording || _steps.length >= config.maxSteps) {
      return;
    }
    var delayMs = 0;
    final last = _lastEventAt;
    if (last != null) {
      final rawDelay = event.timestamp.difference(last).inMilliseconds;
      delayMs = rawDelay.clamp(0, config.maxDelayMs);
    }
    _lastEventAt = event.timestamp;
    final normalizedType = event.type.trim().toLowerCase().replaceAll('_', '');
    switch (normalizedType) {
      case 'click':
      case 'doubleclick':
      case 'rightclick':
        final step = await _buildClickStep(event, delayMs, normalizedType);
        _steps.add(step);
      case 'typetext':
      case 'text':
      case 'keytext':
        _appendText(event.text, delayMs, event);
      case 'hotkey':
      case 'presshotkey':
        if (event.keys.isEmpty) {
          return;
        }
        _steps.add(
          RpaStep(
            id: _nextStepId(),
            type: RpaStepType.pressHotkey,
            keys: List<String>.unmodifiable(
              event.keys.map((key) => key.trim().toLowerCase()),
            ),
            delayMs: delayMs,
            timeoutMs: config.defaultTimeoutMs,
            retries: config.defaultRetries,
            windowTitle: event.windowTitle,
            processName: event.processName,
          ),
        );
      case 'scroll':
        _steps.add(
          RpaStep(
            id: _nextStepId(),
            type: RpaStepType.scroll,
            scrollDeltaX: event.scrollDeltaX,
            scrollDeltaY: event.scrollDeltaY,
            delayMs: delayMs,
            timeoutMs: config.defaultTimeoutMs,
            retries: config.defaultRetries,
            windowTitle: event.windowTitle,
            processName: event.processName,
          ),
        );
      case 'focuswindow':
      case 'windowfocus':
        if (event.windowTitle.trim().isEmpty) {
          return;
        }
        _steps.add(
          RpaStep(
            id: _nextStepId(),
            type: RpaStepType.focusWindow,
            windowTitle: event.windowTitle.trim(),
            processName: event.processName,
            delayMs: delayMs,
            timeoutMs: config.defaultTimeoutMs,
            retries: config.defaultRetries,
          ),
        );
      case 'wait':
        final ms = event.waitMs.clamp(0, config.maxDelayMs);
        if (ms <= 0) {
          return;
        }
        _steps.add(
          RpaStep(
            id: _nextStepId(),
            type: RpaStepType.wait,
            delayMs: ms,
            timeoutMs: config.defaultTimeoutMs,
            retries: config.defaultRetries,
          ),
        );
      default:
        // Перемещения мыши и неизвестные события не записываются.
        break;
    }
  }

  Future<RpaStep> _buildClickStep(
    RpaRawEvent event,
    int delayMs,
    String normalizedType,
  ) async {
    final type = normalizedType == 'doubleclick'
        ? RpaStepType.doubleClick
        : (normalizedType == 'rightclick'
              ? RpaStepType.rightClick
              : RpaStepType.click);
    RpaElementInfo? element;
    final lookup = _lookup;
    if (lookup != null) {
      try {
        element = await lookup.elementAt(event.x, event.y);
      } catch (_) {
        element = null;
      }
    }
    return RpaStep(
      id: _nextStepId(),
      type: type,
      x: event.x,
      y: event.y,
      delayMs: delayMs,
      timeoutMs: config.defaultTimeoutMs,
      retries: config.defaultRetries,
      automationId: element?.automationId ?? '',
      elementName: element?.name ?? '',
      controlType: element?.controlType ?? '',
      windowTitle: event.windowTitle.isNotEmpty
          ? event.windowTitle
          : (element?.windowTitle ?? ''),
      processName: event.processName.isNotEmpty
          ? event.processName
          : (element?.processName ?? ''),
    );
  }

  void _appendText(String text, int delayMs, RpaRawEvent event) {
    final trimmed = text;
    if (trimmed.isEmpty) {
      return;
    }
    if (_steps.isNotEmpty) {
      final last = _steps.last;
      if (last.type == RpaStepType.typeText &&
          delayMs <= config.mergeTextThresholdMs &&
          (event.windowTitle.isEmpty ||
              last.windowTitle.isEmpty ||
              last.windowTitle == event.windowTitle)) {
        final merged = '${last.text}$trimmed';
        if (merged.length <= 2000) {
          _steps[_steps.length - 1] = RpaStep(
            id: last.id,
            type: RpaStepType.typeText,
            text: merged,
            delayMs: last.delayMs,
            timeoutMs: last.timeoutMs,
            retries: last.retries,
            windowTitle: last.windowTitle.isNotEmpty
                ? last.windowTitle
                : event.windowTitle,
            processName: last.processName.isNotEmpty
                ? last.processName
                : event.processName,
          );
          return;
        }
      }
    }
    _steps.add(
      RpaStep(
        id: _nextStepId(),
        type: RpaStepType.typeText,
        text: trimmed.length > 2000 ? trimmed.substring(0, 2000) : trimmed,
        delayMs: delayMs,
        timeoutMs: config.defaultTimeoutMs,
        retries: config.defaultRetries,
        windowTitle: event.windowTitle,
        processName: event.processName,
      ),
    );
  }

  String _nextStepId() => 'step-${_steps.length + 1}';
}

// ---------------------------------------------------------------------------
// Воспроизведение
// ---------------------------------------------------------------------------

class RpaPlaybackConfig {
  const RpaPlaybackConfig({
    this.maxStepDuration = const Duration(seconds: 2),
    this.pollInterval = const Duration(milliseconds: 50),
    this.retryDelay = const Duration(milliseconds: 150),
  });

  final Duration maxStepDuration;
  final Duration pollInterval;
  final Duration retryDelay;
}

class RpaPlaybackResult {
  const RpaPlaybackResult({
    required this.success,
    required this.scenarioId,
    required this.stepsTotal,
    required this.stepsExecuted,
    required this.durationMs,
    required this.averageStepMs,
    required this.llmTokensUsed,
    required this.cancelled,
    required this.killSwitchTriggered,
    this.failedStepId,
    this.error,
  });

  final bool success;
  final String scenarioId;
  final int stepsTotal;
  final int stepsExecuted;
  final int durationMs;
  final int averageStepMs;
  final int llmTokensUsed;
  final bool cancelled;
  final bool killSwitchTriggered;
  final String? failedStepId;
  final String? error;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'success': success,
    'scenarioId': scenarioId,
    'stepsTotal': stepsTotal,
    'stepsExecuted': stepsExecuted,
    'durationMs': durationMs,
    'averageStepMs': averageStepMs,
    'llmTokensUsed': llmTokensUsed,
    'cancelled': cancelled,
    'killSwitchTriggered': killSwitchTriggered,
    'failedStepId': failedStepId,
    'error': error,
  };
}

class _RpaStepFailure implements Exception {
  const _RpaStepFailure(this.message);

  final String message;

  @override
  String toString() => message;
}

class _RpaCancelled implements Exception {
  const _RpaCancelled(this.killSwitch);

  final bool killSwitch;
}

typedef RpaSleeper = Future<void> Function(Duration duration);

class VisualRpaService implements ProModule {
  VisualRpaService({
    required InputExecutor input,
    RpaWindowLookup? lookup,
    RpaEventSource? eventSource,
    KillSwitchDetector? killSwitch,
    this.playbackConfig = const RpaPlaybackConfig(),
    RpaRecordingConfig recordingConfig = const RpaRecordingConfig(),
    RpaSleeper? sleeper,
    bool inputOwned = false,
    DateTime Function()? clock,
  }) : _input = input,
       _inputOwned = inputOwned,
       _lookup = lookup,
       _killSwitch = killSwitch ?? KillSwitchDetector(),
       _ownsKillSwitch = killSwitch == null,
       _sleeper = sleeper ?? ((duration) => Future<void>.delayed(duration)),
       _clock = clock ?? DateTime.now {
    if (eventSource != null) {
      _recorder = VisualRpaRecorder(
        source: eventSource,
        lookup: lookup,
        config: recordingConfig,
        clock: _clock,
      );
    }
  }

  final InputExecutor _input;
  final bool _inputOwned;
  final RpaWindowLookup? _lookup;
  final KillSwitchDetector _killSwitch;
  final bool _ownsKillSwitch;
  final RpaSleeper _sleeper;
  final DateTime Function() _clock;
  final RpaPlaybackConfig playbackConfig;
  VisualRpaRecorder? _recorder;

  int _playGeneration = 0;
  bool _active = false;
  bool _playing = false;
  bool _cancelRequested = false;
  bool _killTriggered = false;
  bool _panicLocked = false;
  RpaPlaybackResult? _lastResult;
  RpaScenario? _lastRecordedScenario;
  final int _llmTokensUsed = 0;

  @override
  ProModuleId get moduleId => ProModuleId.visualRpa;

  @override
  bool get isRunning => _active;

  bool get isPanicLocked => _panicLocked;

  bool get isPlaying => _playing;

  bool get isRecording => _recorder?.isRecording ?? false;

  RpaPlaybackResult? get lastResult => _lastResult;

  RpaScenario? get lastRecordedScenario => _lastRecordedScenario;

  /// Visual RPA принципиально не вызывает LLM: счётчик всегда 0.
  int get llmTokensUsed => _llmTokensUsed;

  @override
  Future<void> start() async {
    if (_panicLocked) {
      throw const RpaException('Visual RPA заблокирован Panic Lock');
    }
    _active = true;
  }

  @override
  Future<void> stop() async {
    await cancel();
    await _recorder?.cancel();
    _active = false;
  }

  Future<void> startRecording() async {
    if (_panicLocked) {
      throw const RpaException('Visual RPA заблокирован Panic Lock');
    }
    final recorder = _recorder;
    if (recorder == null) {
      throw const RpaException('Источник записи событий не настроен');
    }
    if (_playing) {
      throw const RpaException('Нельзя записывать во время воспроизведения');
    }
    await recorder.start();
  }

  Future<RpaScenario> stopRecording({String name = ''}) async {
    final recorder = _recorder;
    if (recorder == null) {
      throw const RpaException('Источник записи событий не настроен');
    }
    final scenario = await recorder.stop(name: name);
    _lastRecordedScenario = scenario;
    return scenario;
  }

  Future<RpaPlaybackResult> playJson(
    String rawJson, {
    double speedFactor = 1.0,
  }) {
    final scenario = RpaScenarioCodec.decode(rawJson);
    return play(scenario, speedFactor: speedFactor);
  }

  Future<RpaPlaybackResult> play(
    RpaScenario scenario, {
    double speedFactor = 1.0,
  }) async {
    if (_panicLocked) {
      throw const RpaException('Visual RPA заблокирован Panic Lock');
    }
    if (_playing) {
      throw const RpaException('Воспроизведение уже идёт');
    }
    if (_recorder?.isRecording ?? false) {
      throw const RpaException('Остановите запись перед воспроизведением');
    }
    final errors = RpaScenarioCodec.validate(scenario);
    if (errors.isNotEmpty) {
      throw RpaValidationException(errors);
    }
    _playing = true;
    _cancelRequested = false;
    _killTriggered = false;
    final generation = ++_playGeneration;
    final startedAt = _clock();
    var stepsExecuted = 0;
    String? failedStepId;
    String? error;
    var cancelled = false;
    var killSwitchTriggered = false;
    var success = false;
    void onKillSwitch(KillSwitchEvent event) {
      if (generation != _playGeneration) {
        return;
      }
      _killTriggered = true;
      _cancelRequested = true;
      unawaited(_input.emergencyStop());
    }

    _killSwitch.addListener(onKillSwitch);
    try {
      for (final step in scenario.steps) {
        _throwIfCancelled();
        var executed = false;
        Object? lastError;
        for (var attempt = 0; attempt <= step.retries; attempt++) {
          _throwIfCancelled();
          try {
            await _executeStep(step, speedFactor, generation);
            executed = true;
            break;
          } on _RpaCancelled {
            rethrow;
          } catch (stepError) {
            lastError = stepError;
            if (attempt < step.retries) {
              await _sleep(playbackConfig.retryDelay, speedFactor, generation);
            }
          }
        }
        if (!executed) {
          failedStepId = step.id;
          error = '$lastError';
          break;
        }
        stepsExecuted++;
        _throwIfCancelled();
      }
      success = failedStepId == null;
    } on _RpaCancelled catch (cancelledError) {
      cancelled = true;
      killSwitchTriggered = _killTriggered;
      error = cancelledError.killSwitch
          ? 'Остановлено Kill-Switch'
          : 'Воспроизведение отменено';
    } catch (unexpected) {
      error = '$unexpected';
    } finally {
      _killSwitch.removeListener(onKillSwitch);
      _playing = false;
    }
    final durationMs = _clock().difference(startedAt).inMilliseconds;
    final average = stepsExecuted == 0
        ? 0
        : (durationMs / stepsExecuted).round();
    final result = RpaPlaybackResult(
      success: success,
      scenarioId: scenario.id,
      stepsTotal: scenario.steps.length,
      stepsExecuted: stepsExecuted,
      durationMs: durationMs < 0 ? 0 : durationMs,
      averageStepMs: average,
      llmTokensUsed: _llmTokensUsed,
      cancelled: cancelled || killSwitchTriggered,
      killSwitchTriggered: killSwitchTriggered,
      failedStepId: failedStepId,
      error: error,
    );
    _lastResult = result;
    return result;
  }

  Future<void> _executeStep(
    RpaStep step,
    double speedFactor,
    int generation,
  ) async {
    _throwIfCancelled(generation);
    if (step.type != RpaStepType.wait) {
      final delay = Duration(
        milliseconds: step.delayMs.clamp(
          0,
          playbackConfig.maxStepDuration.inMilliseconds,
        ),
      );
      if (delay > Duration.zero) {
        await _sleep(delay, speedFactor, generation);
      }
    }
    _throwIfCancelled(generation);
    switch (step.type) {
      case RpaStepType.click:
      case RpaStepType.doubleClick:
      case RpaStepType.rightClick:
        final point = await _resolveClickPoint(step);
        switch (step.type) {
          case RpaStepType.doubleClick:
            await _input.doubleClick(point.$1, point.$2);
          case RpaStepType.rightClick:
            await _input.click(point.$1, point.$2, button: MouseButton.right);
          default:
            await _input.click(point.$1, point.$2);
        }
      case RpaStepType.typeText:
        if (step.text.isEmpty) {
          throw const _RpaStepFailure('Пустой текст ввода');
        }
        await _input.typeText(step.text);
      case RpaStepType.pressHotkey:
        if (step.keys.isEmpty) {
          throw const _RpaStepFailure('Пустая горячая клавиша');
        }
        await _input.pressHotkey(step.keys);
      case RpaStepType.scroll:
        await _input.scroll(step.scrollDeltaX, step.scrollDeltaY);
      case RpaStepType.wait:
        final waitMs = step.delayMs.clamp(
          0,
          playbackConfig.maxStepDuration.inMilliseconds,
        );
        if (waitMs > 0) {
          await _sleep(Duration(milliseconds: waitMs), speedFactor, generation);
        }
      case RpaStepType.waitForElement:
        await _waitForElement(step, speedFactor, generation);
      case RpaStepType.focusWindow:
        if (step.windowTitle.trim().isEmpty) {
          throw const _RpaStepFailure('Не указано окно');
        }
        await _input.focusWindow(step.windowTitle.trim());
    }
    _throwIfCancelled(generation);
  }

  Future<(double, double)> _resolveClickPoint(RpaStep step) async {
    if (step.hasElementLocator) {
      final lookup = _lookup;
      if (lookup != null) {
        try {
          final element = await lookup.findByQuery(
            RpaElementQuery(
              automationId: step.automationId,
              name: step.elementName,
              controlType: step.controlType,
              windowTitle: step.windowTitle,
            ),
          );
          if (element != null && !element.bounds.isEmpty) {
            final center = element.bounds.center;
            return (center.x, center.y);
          }
        } catch (_) {
          // Элемент не найден — используем записанные координаты.
        }
      }
    }
    final x = step.x;
    final y = step.y;
    if (x == null || y == null) {
      throw const _RpaStepFailure('Не заданы координаты клика');
    }
    return (x, y);
  }

  Future<void> _waitForElement(
    RpaStep step,
    double speedFactor,
    int generation,
  ) async {
    final lookup = _lookup;
    if (lookup == null) {
      throw const _RpaStepFailure(
        'Поиск элемента UIA не настроен для ожидания',
      );
    }
    final pollMs = playbackConfig.pollInterval.inMilliseconds <= 0
        ? 50
        : playbackConfig.pollInterval.inMilliseconds;
    final attempts = (step.timeoutMs / pollMs).ceil();
    final query = RpaElementQuery(
      automationId: step.automationId,
      name: step.elementName,
      controlType: step.controlType,
      windowTitle: step.windowTitle,
    );
    for (var attempt = 0; attempt < attempts; attempt++) {
      _throwIfCancelled(generation);
      try {
        final element = await lookup.findByQuery(query);
        if (element != null) {
          return;
        }
      } catch (_) {
        // Ошибка UIA во время ожидания — пробуем снова.
      }
      if (attempt + 1 < attempts) {
        await _sleep(playbackConfig.pollInterval, speedFactor, generation);
      }
    }
    throw _RpaStepFailure('Элемент не появился за ${step.timeoutMs} мс');
  }

  Future<void> _sleep(
    Duration duration,
    double speedFactor,
    int generation,
  ) async {
    var effective = speedFactor > 1
        ? Duration(
            microseconds: (duration.inMicroseconds / speedFactor).round(),
          )
        : duration;
    if (effective > playbackConfig.maxStepDuration) {
      effective = playbackConfig.maxStepDuration;
    }
    if (effective > Duration.zero) {
      await _sleeper(effective);
    }
    _throwIfCancelled(generation);
  }

  void _throwIfCancelled([int? generation]) {
    if (generation != null && generation != _playGeneration) {
      throw _RpaCancelled(_killTriggered);
    }
    if (_cancelRequested || _killTriggered) {
      throw _RpaCancelled(_killTriggered);
    }
  }

  Future<void> cancel() async {
    _cancelRequested = true;
    _playGeneration++;
    try {
      await _input.emergencyStop();
    } catch (_) {
      // Аварийный останов не должен падать.
    }
  }

  @override
  Future<void> panicLock() async {
    _panicLocked = true;
    await cancel();
    await _recorder?.cancel();
    _active = false;
  }

  @override
  Future<void> unlock() async {
    _panicLocked = false;
  }

  @override
  Map<String, dynamic> status() => <String, dynamic>{
    'active': _active,
    'panicLocked': _panicLocked,
    'playing': _playing,
    'recording': isRecording,
    'llmTokensUsed': _llmTokensUsed,
    'lastSuccess': _lastResult?.success,
    'lastAverageStepMs': _lastResult?.averageStepMs,
  };

  Future<void> dispose() async {
    await stop();
    if (_ownsKillSwitch) {
      await _killSwitch.dispose();
    }
    if (_inputOwned) {
      await _input.dispose();
    }
  }
}
