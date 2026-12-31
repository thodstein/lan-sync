import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lan_sync/v2/agent/kill_switch.dart';
import 'package:lan_sync/v2/agent/voice_models.dart';
import 'package:lan_sync/v2/agent/voice_screen_agent.dart'
    show InputExecutor, MouseButton;
import 'package:lan_sync/v2/pro/meeting_scribe_service.dart';
import 'package:lan_sync/v2/pro/pro_common.dart';
import 'package:lan_sync/v2/pro/visual_rpa_service.dart';

class _FakeInput implements InputExecutor {
  final List<String> events = <String>[];
  int emergencyStopCount = 0;
  int disposeCount = 0;
  bool throwOnClick = false;

  @override
  Future<void> moveMouse(double x, double y) async {
    events.add('move:$x:$y');
  }

  @override
  Future<void> click(
    double x,
    double y, {
    MouseButton button = MouseButton.left,
    int count = 1,
  }) async {
    events.add('click:${button.name}:$count:$x:$y');
    if (throwOnClick) {
      throw StateError('click failed');
    }
  }

  @override
  Future<void> doubleClick(double x, double y) async {
    events.add('double:$x:$y');
  }

  @override
  Future<void> scroll(double dx, double dy) async {
    events.add('scroll:$dx:$dy');
  }

  @override
  Future<void> typeText(String text) async {
    events.add('type:$text');
  }

  @override
  Future<void> pressHotkey(List<String> keys) async {
    events.add('hotkey:${keys.join('+')}');
  }

  @override
  Future<void> focusWindow(String titleOrProcess) async {
    events.add('focus:$titleOrProcess');
  }

  @override
  Future<void> emergencyStop() async {
    emergencyStopCount++;
    events.add('emergency');
  }

  @override
  Future<void> dispose() async {
    disposeCount++;
  }
}

class _FakeSource implements RpaEventSource {
  final StreamController<RpaRawEvent> controller =
      StreamController<RpaRawEvent>.broadcast();
  int startCount = 0;
  int stopCount = 0;
  bool failStart = false;
  bool failStop = false;

  @override
  Stream<RpaRawEvent> get events => controller.stream;

  @override
  Future<void> startRecording() async {
    startCount++;
    if (failStart) {
      throw const RpaException('start failed');
    }
  }

  @override
  Future<void> stopRecording() async {
    stopCount++;
    if (failStop) {
      throw const RpaException('stop failed');
    }
  }

  Future<void> dispose() => controller.close();
}

class _FakeLookup implements RpaWindowLookup {
  Future<RpaElementInfo?> Function(double x, double y)? onElementAt;
  Future<RpaElementInfo?> Function(RpaElementQuery query)? onFind;
  final List<RpaElementQuery> queries = <RpaElementQuery>[];

  @override
  Future<RpaElementInfo?> elementAt(double x, double y) async {
    if (onElementAt != null) {
      return onElementAt!(x, y);
    }
    return null;
  }

  @override
  Future<RpaElementInfo?> findByQuery(RpaElementQuery query) async {
    queries.add(query);
    if (onFind != null) {
      return onFind!(query);
    }
    return null;
  }
}

class _FakeAudio implements WasapiLoopbackAdapter {
  final StreamController<AudioChunk> controller =
      StreamController<AudioChunk>.broadcast();
  int startCount = 0;
  int stopCount = 0;
  Object? startError;
  Object? stopError;
  bool supported = true;

  @override
  bool get isSupported => supported;

  @override
  Stream<AudioChunk> get chunks => controller.stream;

  @override
  Future<void> start() async {
    startCount++;
    if (startError != null) {
      throw startError!;
    }
  }

  @override
  Future<void> stop() async {
    stopCount++;
    if (stopError != null) {
      throw stopError!;
    }
  }

  Future<void> dispose() => controller.close();
}

class _FakeScribeStt implements ScribeSttAdapter {
  final List<ScribeAudioSegment> segments = <ScribeAudioSegment>[];
  Map<ScribeChannel, String> responses = <ScribeChannel, String>{
    ScribeChannel.me: 'Привет',
    ScribeChannel.others: 'Ответ',
  };
  Object? error;

  @override
  String get engineId => 'fake-stt';

  @override
  Future<String> transcribe(ScribeAudioSegment segment) async {
    segments.add(segment);
    if (error != null) {
      throw error!;
    }
    return responses[segment.channel] ?? '';
  }
}

Uint8List _pcm(int bytes) => Uint8List(bytes);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Visual RPA v6: модель, запись и платформенные адаптеры', () {
    test('RpaStep/ScenarioCodec: JSON, валидация и исключения', () {
      expect(const RpaException('boom').toString(), contains('boom'));
      final step = RpaStep(
        id: 's1',
        type: RpaStepType.click,
        x: 1,
        y: 2,
        text: 'txt',
        keys: const <String>['ctrl', 'c'],
        scrollDeltaX: 3,
        scrollDeltaY: 4,
        delayMs: 5,
        timeoutMs: 600,
        retries: 2,
        automationId: 'id',
        elementName: 'name',
        controlType: 'Button',
        windowTitle: 'W',
        processName: 'P',
      );
      final json = step.toJson();
      expect(json['x'], 1.0);
      expect(json['keys'], <String>['ctrl', 'c']);
      expect(step.hasElementLocator, isTrue);
      final parsed = RpaStep.tryFromJson(<String, dynamic>{
        ...json,
        'keys': <dynamic>[' ctrl ', '', 1],
      });
      expect(parsed, isNotNull);
      expect(parsed!.keys, <String>['ctrl', '1']);
      expect(parsed.scrollDeltaX, 3);
      expect(parsed.windowTitle, 'W');
      expect(
        RpaStep.tryFromJson(<String, dynamic>{'id': '', 'type': 'click'}),
        isNull,
      );
      expect(
        RpaStep.tryFromJson(<String, dynamic>{'id': 'a', 'type': 'nope'}),
        isNull,
      );
      final minimal = RpaStep.tryFromJson(<String, dynamic>{
        'id': 'a',
        'type': 'wait',
        'keys': 'not-list',
      });
      expect(minimal!.keys, isEmpty);
      expect(minimal.timeoutMs, 2000);

      final scenario = RpaScenario(
        id: 'sc',
        name: 'name',
        createdAt: DateTime.utc(2026, 1, 1),
        steps: <RpaStep>[
          const RpaStep(id: 'c', type: RpaStepType.click, x: 1, y: 2),
          const RpaStep(id: 't', type: RpaStepType.typeText, text: 'hi'),
        ],
      );
      final encoded = RpaScenarioCodec.encode(scenario);
      final decoded = RpaScenarioCodec.decode(encoded);
      expect(decoded.steps, hasLength(2));
      expect(decoded.toJson()['steps'], hasLength(2));

      expect(
        () => RpaScenarioCodec.decode('not json'),
        throwsA(
          isA<RpaValidationException>().having(
            (e) => e.errors.join(),
            'errors',
            contains('Некорректный JSON'),
          ),
        ),
      );
      expect(
        () => RpaScenarioCodec.decode('[1]'),
        throwsA(
          isA<RpaValidationException>().having(
            (e) => e.errors.join(),
            'errors',
            contains('Ожидался JSON-объект'),
          ),
        ),
      );
      expect(
        () => RpaScenarioCodec.fromMap(<String, dynamic>{
          'schemaVersion': 99,
          'id': '',
          'steps': 'bad',
        }),
        throwsA(
          isA<RpaValidationException>().having(
            (e) => e.errors.length,
            'errors.length',
            greaterThanOrEqualTo(3),
          ),
        ),
      );
      expect(
        () => RpaScenarioCodec.fromMap(<String, dynamic>{
          'schemaVersion': 1,
          'id': 'x',
          'steps': <dynamic>[
            'bad',
            <String, dynamic>{'id': 'x', 'type': 'bad'},
            <String, dynamic>{'id': 'k', 'type': 'click', 'x': 1, 'y': 2},
          ],
        }),
        throwsA(isA<RpaValidationException>()),
      );

      final errors = RpaScenarioCodec.validate(
        RpaScenario(
          id: ' ',
          name: 'n' * 201,
          createdAt: DateTime.utc(2026),
          schemaVersion: 2,
          steps: const <RpaStep>[],
        ),
      );
      expect(errors, contains(contains('версия')));
      expect(errors, contains(contains('id сценария')));
      expect(errors, contains(contains('длинное имя')));
      expect(errors, contains(contains('не содержит шагов')));

      final manySteps = List<RpaStep>.generate(
        501,
        (i) => RpaStep(id: 's$i', type: RpaStepType.wait, delayMs: 1),
      );
      expect(
        RpaScenarioCodec.validate(
          RpaScenario(
            id: 'id',
            name: 'n',
            createdAt: DateTime.utc(2026),
            steps: manySteps,
          ),
        ),
        contains(contains('лимит шагов')),
      );

      final invalidSteps = <RpaStep>[
        const RpaStep(id: 'dup', type: RpaStepType.click, x: 1, y: 2),
        const RpaStep(id: 'dup', type: RpaStepType.click, x: double.nan, y: 2),
        const RpaStep(
          id: '',
          type: RpaStepType.click,
          delayMs: -1,
          timeoutMs: 50,
          retries: 4,
        ),
        const RpaStep(id: 'tt', type: RpaStepType.typeText, text: ''),
        const RpaStep(id: 'th', type: RpaStepType.typeText, text: 'x'),
        const RpaStep(id: 'hk', type: RpaStepType.pressHotkey),
        const RpaStep(
          id: 'hk2',
          type: RpaStepType.pressHotkey,
          keys: <String>['a', 'b', 'c', 'd', 'e', 'f', 'g', 'h', 'i'],
        ),
        const RpaStep(
          id: 'scr',
          type: RpaStepType.scroll,
          scrollDeltaX: double.infinity,
        ),
        const RpaStep(
          id: 'wait',
          type: RpaStepType.wait,
          delayMs: 10001,
          timeoutMs: 10001,
        ),
        const RpaStep(id: 'wfe', type: RpaStepType.waitForElement),
        const RpaStep(id: 'fw', type: RpaStepType.focusWindow),
        RpaStep(
          id: 'long',
          type: RpaStepType.typeText,
          text: List<String>.filled(2001, 'x').join(),
        ),
        const RpaStep(id: 'badclick', type: RpaStepType.click, x: null, y: 1),
      ];
      final stepErrors = RpaScenarioCodec.validate(
        RpaScenario(
          id: 'id',
          name: 'n',
          createdAt: DateTime.utc(2026),
          steps: invalidSteps,
        ),
      );
      expect(stepErrors.length, greaterThanOrEqualTo(10));
      expect(
        () => RpaScenarioCodec.encode(
          RpaScenario(
            id: 'id',
            name: 'n',
            createdAt: DateTime.utc(2026),
            steps: const <RpaStep>[],
          ),
        ),
        throwsA(isA<RpaValidationException>()),
      );
    });

    test('RpaElementInfo/Query и MethodChannel адаптеры', () async {
      final info = RpaElementInfo.tryFromJson(<String, dynamic>{
        'automationId': 'a',
        'name': 'n',
        'controlType': 'Button',
        'windowTitle': 'W',
        'processName': 'P',
        'bounds': <dynamic, dynamic>{
          'left': 1,
          'top': 2,
          'width': 3,
          'height': 4,
        },
      });
      expect(info!.bounds.center.x, 2.5);
      expect(info.bounds.center.y, 4);
      expect(RpaElementInfo.tryFromJson(<String, dynamic>{}), isNull);
      expect(
        RpaElementInfo.tryFromJson(<String, dynamic>{
          'bounds': <String, dynamic>{'left': 1, 'top': 2, 'width': 3},
        }),
        isNull,
      );
      expect(
        RpaElementInfo.tryFromJson(<String, dynamic>{'bounds': 'bad'}),
        isNull,
      );
      final query = const RpaElementQuery(
        automationId: 'a',
        name: 'n',
        controlType: 'c',
        windowTitle: 'w',
      );
      expect(query.toJson()['automationId'], 'a');

      const eventChannel = MethodChannel('lan_sync/v6_rpa_events');
      const uiaChannel = MethodChannel('lan_sync/v6_rpa_uia');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(eventChannel, (call) async {
        calls.add(call);
        return null;
      });
      messenger.setMockMethodCallHandler(uiaChannel, (call) async {
        calls.add(call);
        if (call.method == 'elementAt') {
          return <String, dynamic>{
            'name': 'OK',
            'bounds': <String, dynamic>{
              'left': 0,
              'top': 0,
              'width': 10,
              'height': 10,
            },
          };
        }
        if (call.method == 'findElement') {
          if (call.arguments['name'] == 'null') {
            return null;
          }
          if (call.arguments['name'] == 'bad') {
            return <String, dynamic>{};
          }
          return <String, dynamic>{
            'automationId': 'btn',
            'bounds': <String, dynamic>{
              'left': 0,
              'top': 0,
              'width': 20,
              'height': 10,
            },
          };
        }
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(eventChannel, null);
        messenger.setMockMethodCallHandler(uiaChannel, null);
      });

      final rawEvents = StreamController<dynamic>.broadcast();
      addTearDown(rawEvents.close);
      final source = MethodChannelRpaEventSource(
        methodChannel: eventChannel,
        eventStream: rawEvents.stream,
      );
      final parsed = <RpaRawEvent>[];
      final sub = source.events.listen(parsed.add);
      addTearDown(sub.cancel);
      await source.startRecording();
      rawEvents.add('bad');
      rawEvents.add(<String, dynamic>{'type': ' '});
      rawEvents.add(<String, dynamic>{
        'type': 'click',
        'timestampMs': 5000,
        'x': 10,
        'y': 20,
        'keys': <dynamic>['ctrl', ' '],
        'text': 't',
        'scrollDeltaX': 1,
        'scrollDeltaY': 2,
        'windowTitle': 'W',
        'processName': 'P',
        'waitMs': 7,
      });
      rawEvents.add(<String, dynamic>{'type': 'move'});
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(parsed, hasLength(2));
      expect(parsed.first.type, 'click');
      expect(parsed.first.keys, <String>['ctrl']);
      expect(
        parsed.first.timestamp,
        DateTime.fromMillisecondsSinceEpoch(5000, isUtc: true),
      );
      expect(parsed.first.waitMs, 7);
      await source.stopRecording();
      await source.dispose();
      expect(source.events, isA<Stream<RpaRawEvent>>());

      messenger.setMockMethodCallHandler(
        eventChannel,
        (call) async => throw PlatformException(code: 'E', message: 'rec boom'),
      );
      await expectLater(source.startRecording(), throwsA(isA<RpaException>()));
      final missingSource = MethodChannelRpaEventSource(
        methodChannel: const MethodChannel('lan_sync/v6_missing_rpa'),
      );
      await expectLater(
        missingSource.startRecording(),
        throwsA(isA<RpaException>()),
      );
      await missingSource.dispose();

      final lookup = MethodChannelRpaWindowLookup(channel: uiaChannel);
      expect((await lookup.elementAt(1, 2))!.name, 'OK');
      expect((await lookup.findByQuery(query))!.automationId, 'btn');
      expect(
        await lookup.findByQuery(const RpaElementQuery(name: 'null')),
        isNull,
      );
      expect(
        await lookup.findByQuery(const RpaElementQuery(name: 'bad')),
        isNull,
      );
      messenger.setMockMethodCallHandler(
        uiaChannel,
        (call) async => throw PlatformException(code: 'E', message: 'uia boom'),
      );
      await expectLater(lookup.elementAt(1, 2), throwsA(isA<RpaException>()));
      await expectLater(
        lookup.findByQuery(query),
        throwsA(isA<RpaException>()),
      );
      final missingLookup = MethodChannelRpaWindowLookup(
        channel: const MethodChannel('lan_sync/v6_missing_uia'),
      );
      await expectLater(
        missingLookup.elementAt(1, 2),
        throwsA(isA<RpaException>()),
      );
      await expectLater(
        missingLookup.findByQuery(query),
        throwsA(isA<RpaException>()),
      );
      messenger.setMockMethodCallHandler(eventChannel, null);
      messenger.setMockMethodCallHandler(uiaChannel, null);
    });

    test(
      'VisualRpaRecorder: события, слияние текста, лимиты и отмена',
      () async {
        final source = _FakeSource();
        addTearDown(source.dispose);
        final lookup = _FakeLookup();
        var now = DateTime.utc(2026, 1, 1, 12);
        final recorder = VisualRpaRecorder(
          source: source,
          lookup: lookup,
          config: const RpaRecordingConfig(
            maxSteps: 20,
            maxDelayMs: 500,
            mergeTextThresholdMs: 1000,
            defaultTimeoutMs: 1500,
            defaultRetries: 1,
          ),
          clock: () => now,
        );
        expect(recorder.isRecording, isFalse);
        expect(recorder.recordedSteps, isEmpty);
        await expectLater(recorder.stop(), throwsA(isA<RpaException>()));
        await recorder.start();
        expect(recorder.isRecording, isTrue);
        expect(source.startCount, 1);
        await expectLater(recorder.start(), throwsA(isA<RpaException>()));

        lookup.onElementAt = (x, y) async => const RpaElementInfo(
          automationId: 'btn',
          name: 'OK',
          controlType: 'Button',
          bounds: ScreenRect(left: 0, top: 0, width: 10, height: 10),
          windowTitle: 'ElemWindow',
          processName: 'elem.exe',
        );
        final t0 = DateTime.utc(2026, 1, 1, 12);
        source.controller.add(
          RpaRawEvent(type: 'click', timestamp: t0, x: 5, y: 6),
        );
        source.controller.add(
          RpaRawEvent(
            type: 'double_click',
            timestamp: t0.add(const Duration(milliseconds: 1000)),
            x: 7,
            y: 8,
            windowTitle: 'Win',
            processName: 'proc.exe',
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 5));
        lookup.onElementAt = (x, y) async => throw StateError('lookup failed');
        source.controller.add(
          RpaRawEvent(
            type: 'rightclick',
            timestamp: t0.add(const Duration(seconds: 5)),
            x: 9,
            y: 10,
          ),
        );
        source.controller.add(
          RpaRawEvent(
            type: 'type_text',
            timestamp: t0.add(const Duration(seconds: 6)),
            text: 'Hello ',
            windowTitle: 'W1',
          ),
        );
        source.controller.add(
          RpaRawEvent(
            type: 'text',
            timestamp: t0.add(const Duration(seconds: 6, milliseconds: 100)),
            text: 'world',
            windowTitle: 'W1',
          ),
        );
        source.controller.add(
          RpaRawEvent(
            type: 'key_text',
            timestamp: t0.add(const Duration(seconds: 8)),
            text: 'New',
            windowTitle: 'W2',
          ),
        );
        source.controller.add(
          RpaRawEvent(
            type: 'text',
            timestamp: t0.add(const Duration(seconds: 9)),
            text: '',
          ),
        );
        source.controller.add(
          RpaRawEvent(
            type: 'text',
            timestamp: t0.add(const Duration(seconds: 10)),
            text: 'x' * 2001,
          ),
        );
        source.controller.add(
          RpaRawEvent(
            type: 'hotkey',
            timestamp: t0.add(const Duration(seconds: 11)),
            keys: const <String>['Ctrl', ' C '],
            windowTitle: 'W',
            processName: 'P',
          ),
        );
        source.controller.add(
          RpaRawEvent(
            type: 'hotkey',
            timestamp: t0.add(const Duration(seconds: 12)),
            keys: const <String>[],
          ),
        );
        source.controller.add(
          RpaRawEvent(
            type: 'scroll',
            timestamp: t0.add(const Duration(seconds: 13)),
            scrollDeltaX: 1,
            scrollDeltaY: -2,
          ),
        );
        source.controller.add(
          RpaRawEvent(
            type: 'focus_window',
            timestamp: t0.add(const Duration(seconds: 14)),
            windowTitle: ' Target ',
          ),
        );
        source.controller.add(
          RpaRawEvent(
            type: 'focuswindow',
            timestamp: t0.add(const Duration(seconds: 15)),
            windowTitle: ' ',
          ),
        );
        source.controller.add(
          RpaRawEvent(
            type: 'wait',
            timestamp: t0.add(const Duration(seconds: 16)),
            waitMs: 300,
          ),
        );
        source.controller.add(
          RpaRawEvent(
            type: 'wait',
            timestamp: t0.add(const Duration(seconds: 17)),
            waitMs: 0,
          ),
        );
        source.controller.add(
          RpaRawEvent(
            type: 'mousemove',
            timestamp: t0.add(const Duration(seconds: 18)),
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        now = DateTime.utc(2026, 1, 1, 12, 1);
        source.failStop = true;
        final scenario = await recorder.stop(name: '  ');
        expect(recorder.isRecording, isFalse);
        expect(scenario.name, startsWith('Сценарий '));
        expect(source.stopCount, 1);
        final steps = scenario.steps;
        expect(steps.any((s) => s.type == RpaStepType.click), isTrue);
        final click = steps.firstWhere((s) => s.type == RpaStepType.click);
        expect(click.automationId, 'btn');
        expect(click.windowTitle, 'ElemWindow');
        expect(click.processName, 'elem.exe');
        final dbl = steps.firstWhere((s) => s.type == RpaStepType.doubleClick);
        expect(dbl.windowTitle, 'Win');
        expect(dbl.delayMs, 500);
        final right = steps.firstWhere((s) => s.type == RpaStepType.rightClick);
        expect(right.automationId, isEmpty);
        final merged = steps
            .where((s) => s.type == RpaStepType.typeText)
            .toList();
        expect(merged.any((s) => s.text == 'Hello world'), isTrue);
        expect(merged.any((s) => s.text == 'New'), isTrue);
        expect(merged.any((s) => s.text.length == 2000), isTrue);
        final hotkey = steps.firstWhere(
          (s) => s.type == RpaStepType.pressHotkey,
        );
        expect(hotkey.keys, <String>['ctrl', 'c']);
        expect(hotkey.retries, 1);
        expect(steps.any((s) => s.type == RpaStepType.scroll), isTrue);
        final focus = steps.firstWhere(
          (s) => s.type == RpaStepType.focusWindow,
        );
        expect(focus.windowTitle, 'Target');
        final wait = steps.firstWhere((s) => s.type == RpaStepType.wait);
        expect(wait.delayMs, 300);

        // Отмена очищает шаги; повторный cancel безопасен.
        source.failStop = false;
        await recorder.start();
        source.controller.add(
          RpaRawEvent(type: 'click', timestamp: t0, x: 1, y: 1),
        );
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await recorder.cancel();
        expect(recorder.isRecording, isFalse);
        expect(recorder.recordedSteps, isEmpty);
        await recorder.cancel();

        // Лимит maxSteps.
        final limited = VisualRpaRecorder(
          source: source,
          config: const RpaRecordingConfig(maxSteps: 1),
          clock: () => now,
        );
        await limited.start();
        source.controller.add(
          RpaRawEvent(type: 'click', timestamp: t0, x: 1, y: 2),
        );
        source.controller.add(
          RpaRawEvent(type: 'click', timestamp: t0, x: 3, y: 4),
        );
        await Future<void>.delayed(const Duration(milliseconds: 10));
        final limitedScenario = await limited.stop(name: 'Limit');
        expect(limitedScenario.name, 'Limit');
        expect(limitedScenario.steps, hasLength(1));
        await source.dispose();
      },
    );

    test(
      'VisualRpaService: воспроизведение всех шагов, повторы и отмена',
      () async {
        final input = _FakeInput();
        final lookup = _FakeLookup();
        final source = _FakeSource();
        addTearDown(source.dispose);
        final sleeps = <Duration>[];
        final killSwitch = KillSwitchDetector();
        addTearDown(killSwitch.dispose);
        final service = VisualRpaService(
          input: input,
          lookup: lookup,
          eventSource: source,
          killSwitch: killSwitch,
          playbackConfig: const RpaPlaybackConfig(
            maxStepDuration: Duration(seconds: 2),
            pollInterval: Duration(milliseconds: 10),
            retryDelay: Duration(milliseconds: 20),
          ),
          sleeper: (duration) async {
            sleeps.add(duration);
          },
          inputOwned: true,
        );
        addTearDown(service.dispose);
        expect(service.moduleId, ProModuleId.visualRpa);
        expect(service.isRunning, isFalse);
        expect(service.isPanicLocked, isFalse);
        expect(service.isPlaying, isFalse);
        expect(service.isRecording, isFalse);
        expect(service.llmTokensUsed, 0);
        expect(service.lastResult, isNull);
        expect(service.lastRecordedScenario, isNull);

        await service.start();
        expect(service.isRunning, isTrue);
        expect(service.status()['active'], isTrue);

        // startRecording без источника у сервиса без recorder.
        final noRecorder = VisualRpaService(input: input);
        addTearDown(noRecorder.dispose);
        await expectLater(
          noRecorder.startRecording(),
          throwsA(isA<RpaException>()),
        );
        await expectLater(
          noRecorder.stopRecording(),
          throwsA(isA<RpaException>()),
        );

        // Паника блокирует старт/запись/воспроизведение.
        await service.panicLock();
        expect(service.isPanicLocked, isTrue);
        await expectLater(service.start(), throwsA(isA<RpaException>()));
        await expectLater(
          service.startRecording(),
          throwsA(isA<RpaException>()),
        );
        await expectLater(
          service.play(
            RpaScenario(
              id: 'x',
              name: 'x',
              createdAt: _epoch,
              steps: <RpaStep>[
                RpaStep(
                  id: 'w',
                  type: RpaStepType.wait,
                  delayMs: 100,
                  timeoutMs: 100,
                ),
              ],
            ),
          ),
          throwsA(isA<RpaException>()),
        );
        await service.unlock();
        expect(service.isPanicLocked, isFalse);

        // Валидация playJson и play.
        expect(
          () => service.playJson('bad'),
          throwsA(isA<RpaValidationException>()),
        );
        await expectLater(
          service.play(
            RpaScenario(
              id: 'bad',
              name: 'bad',
              createdAt: _epoch,
              steps: <RpaStep>[],
            ),
          ),
          throwsA(isA<RpaValidationException>()),
        );

        // Запись через сервис.
        await service.startRecording();
        expect(isRecording(service), isTrue);
        source.controller.add(
          RpaRawEvent(
            type: 'click',
            timestamp: DateTime.utc(2026, 1, 1),
            x: 1,
            y: 2,
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 10));
        final recorded = await service.stopRecording(name: 'Recorded');
        expect(recorded.name, 'Recorded');
        expect(service.lastRecordedScenario, isNotNull);
        expect(service.isRecording, isFalse);

        // Воспроизведение всех типов шагов.
        final scenario = RpaScenario(
          id: 'full',
          name: 'full',
          createdAt: _epoch,
          steps: const <RpaStep>[
            RpaStep(
              id: 's1',
              type: RpaStepType.click,
              x: 10,
              y: 20,
              delayMs: 100,
              timeoutMs: 500,
            ),
            RpaStep(id: 's2', type: RpaStepType.doubleClick, x: 11, y: 21),
            RpaStep(id: 's3', type: RpaStepType.rightClick, x: 12, y: 22),
            RpaStep(id: 's4', type: RpaStepType.typeText, text: 'hello'),
            RpaStep(
              id: 's5',
              type: RpaStepType.pressHotkey,
              keys: <String>['ctrl', 'v'],
            ),
            RpaStep(
              id: 's6',
              type: RpaStepType.scroll,
              scrollDeltaX: 1,
              scrollDeltaY: -1,
            ),
            RpaStep(
              id: 's7',
              type: RpaStepType.wait,
              delayMs: 300,
              timeoutMs: 500,
            ),
            RpaStep(
              id: 's8',
              type: RpaStepType.focusWindow,
              windowTitle: ' Notepad ',
            ),
            RpaStep(
              id: 's9',
              type: RpaStepType.click,
              x: 1,
              y: 2,
              automationId: 'btn',
              timeoutMs: 500,
            ),
            RpaStep(id: 's10', type: RpaStepType.click, x: 1, y: 1),
          ],
        );
        lookup.onFind = (q) async => const RpaElementInfo(
          automationId: 'btn',
          name: 'OK',
          controlType: 'Button',
          bounds: ScreenRect(left: 0, top: 0, width: 100, height: 50),
        );
        final result = await service.play(scenario, speedFactor: 2);
        expect(result.success, isTrue);
        expect(result.stepsExecuted, 10);
        expect(result.stepsTotal, 10);
        expect(result.llmTokensUsed, 0);
        expect(result.toJson()['success'], isTrue);
        expect(
          input.events,
          containsAll(<String>[
            'click:left:1:10.0:20.0',
            'double:11.0:21.0',
            'click:right:1:12.0:22.0',
            'type:hello',
            'hotkey:ctrl+v',
            'scroll:1.0:-1.0',
            'focus:Notepad',
            'click:left:1:50.0:25.0',
          ]),
        );
        // wait 300ms при speedFactor=2 → 150ms; delay 100ms → 50ms.
        expect(sleeps, contains(const Duration(milliseconds: 150)));
        expect(sleeps, contains(const Duration(milliseconds: 50)));

        // Повтор при ошибке и последующий успех.
        lookup.onFind = (q) async => throw StateError('uia');
        var attempts = 0;
        lookup.onFind = (q) async {
          attempts++;
          if (attempts == 1) {
            throw StateError('temporary');
          }
          return const RpaElementInfo(
            automationId: 'btn',
            name: 'OK',
            controlType: 'Button',
            bounds: ScreenRect(left: 0, top: 0, width: 10, height: 10),
          );
        };
        final waitScenario = RpaScenario(
          id: 'wait',
          name: 'wait',
          createdAt: _epoch,
          steps: const <RpaStep>[
            RpaStep(
              id: 'w',
              type: RpaStepType.waitForElement,
              automationId: 'btn',
              timeoutMs: 100,
              retries: 1,
            ),
          ],
        );
        final waitResult = await service.play(waitScenario);
        expect(waitResult.success, isTrue);
        expect(waitResult.stepsExecuted, 1);

        // Таймаут ожидания элемента с исчерпанием повторов.
        lookup.onFind = (q) async => null;
        final timeoutResult = await service.play(waitScenario);
        expect(timeoutResult.success, isFalse);
        expect(timeoutResult.failedStepId, 'w');
        expect(timeoutResult.error, contains('не появился'));

        // Клик без координат не проходит валидацию.
        await expectLater(
          service.play(
            RpaScenario(
              id: 'badclick',
              name: 'badclick',
              createdAt: _epoch,
              steps: const <RpaStep>[
                RpaStep(id: 'b', type: RpaStepType.click, timeoutMs: 100),
              ],
            ),
          ),
          throwsA(isA<RpaValidationException>()),
        );

        // Клик по UIA без lookup-результата падает на записанные координаты.
        lookup.onFind = (q) async => null;
        final locatorClick = await service.play(
          RpaScenario(
            id: 'loc',
            name: 'loc',
            createdAt: _epoch,
            steps: const <RpaStep>[
              RpaStep(
                id: 'l',
                type: RpaStepType.click,
                x: 2,
                y: 3,
                automationId: 'x',
                timeoutMs: 100,
              ),
            ],
          ),
        );
        expect(locatorClick.success, isTrue);
        expect(input.events, contains('click:left:1:2.0:3.0'));

        // Время выполнения некорректно (часы назад) → durationMs=0.
        final backwardClock = VisualRpaService(
          input: input,
          clock: () => DateTime.utc(2020),
          sleeper: (d) async {},
        );
        addTearDown(backwardClock.dispose);
        final zeroDuration = await backwardClock.play(
          RpaScenario(
            id: 'z',
            name: 'z',
            createdAt: _epoch,
            steps: <RpaStep>[
              RpaStep(
                id: 'w',
                type: RpaStepType.wait,
                delayMs: 10,
                timeoutMs: 100,
              ),
            ],
          ),
        );
        expect(zeroDuration.durationMs, 0);

        // Отмена во время шага.
        late final VisualRpaService cancelService;
        cancelService = VisualRpaService(
          input: input,
          sleeper: (d) async {
            await cancelService.cancel();
          },
        );
        addTearDown(cancelService.dispose);
        final cancelled = await cancelService.play(
          RpaScenario(
            id: 'cancel',
            name: 'cancel',
            createdAt: _epoch,
            steps: <RpaStep>[
              RpaStep(
                id: 'w',
                type: RpaStepType.wait,
                delayMs: 10,
                timeoutMs: 100,
              ),
            ],
          ),
        );
        expect(cancelled.cancelled, isTrue);
        expect(cancelled.killSwitchTriggered, isFalse);
        expect(cancelled.error, contains('отменено'));

        // Kill-switch через событие.
        final ks = KillSwitchDetector();
        addTearDown(ks.dispose);
        final ksInput = _FakeInput();
        final ksService = VisualRpaService(
          input: ksInput,
          killSwitch: ks,
          sleeper: (d) async {
            ks.trigger(KillSwitchReason.escTriple, detail: 'test');
          },
        );
        addTearDown(ksService.dispose);
        final killed = await ksService.play(
          RpaScenario(
            id: 'kill',
            name: 'kill',
            createdAt: _epoch,
            steps: <RpaStep>[
              RpaStep(
                id: 'w',
                type: RpaStepType.wait,
                delayMs: 10,
                timeoutMs: 100,
              ),
            ],
          ),
        );
        expect(killed.killSwitchTriggered, isTrue);
        expect(killed.cancelled, isTrue);
        expect(ksInput.emergencyStopCount, greaterThanOrEqualTo(1));

        await service.stop();
        expect(service.isRunning, isFalse);
        expect(service.isPlaying, isFalse);
        await service.dispose();
        expect(input.disposeCount, greaterThanOrEqualTo(1));
        expect(service.status()['llmTokensUsed'], 0);
      },
    );
  });

  group('Meeting & Call Scribe v6: модели, адаптеры, хранилище и сервис', () {
    final epoch = DateTime.utc(2026, 1, 1, 10);

    test('модели, форматирование и детерминированный протокол', () async {
      expect(const ScribeException('boom').toString(), contains('boom'));
      expect(ScribeChannel.tryParse(' ME '), ScribeChannel.me);
      expect(ScribeChannel.tryParse('собеседники'), ScribeChannel.others);
      expect(ScribeChannel.tryParse('nope'), isNull);
      expect(ScribeChannel.me.wireName, 'me');
      final chunk = AudioChunk(
        channel: ScribeChannel.me,
        pcm16: Uint8List(3200),
        timestamp: epoch,
        sampleRate: 16000,
      );
      expect(chunk.duration, const Duration(milliseconds: 100));
      expect(
        AudioChunk(
          channel: ScribeChannel.me,
          pcm16: Uint8List(10),
          timestamp: epoch,
          sampleRate: 0,
        ).duration,
        Duration.zero,
      );
      final segment = TranscriptSegment(
        id: 's1',
        channel: ScribeChannel.me,
        speaker: 'Я',
        startedAt: epoch,
        endedAt: epoch.add(const Duration(seconds: 2)),
        timecode: '00:00',
        text: ' text ',
      );
      final segmentJson = segment.toJson();
      expect(TranscriptSegment.tryFromJson(segmentJson)!.text, 'text');
      expect(
        TranscriptSegment.tryFromJson(<String, dynamic>{'channel': 'bad'}),
        isNull,
      );
      final defaultedSegment = TranscriptSegment.tryFromJson(<String, dynamic>{
        'channel': 'me',
        'text': 'x',
        'startedAt': 1000,
      });
      expect(defaultedSegment!.speaker, 'Я');
      expect(defaultedSegment.endedAt, defaultedSegment.startedAt);
      expect(defaultedSegment.timecode, '00:00');

      const task = ProtocolTask(text: 'do', assignee: 'A', deadline: 'today');
      expect(ProtocolTask.tryFromJson(task.toJson())!.assignee, 'A');
      expect(ProtocolTask.tryFromJson(<String, dynamic>{'text': ' '}), isNull);
      expect(
        ProtocolTask.tryFromJson(<String, dynamic>{
          'text': 'x',
          'assignee': '  ',
          'deadline': null,
        })!.assignee,
        isNull,
      );
      final protocol = MeetingProtocol(
        id: 'm1',
        title: 'T',
        createdAt: epoch,
        startedAt: epoch,
        endedAt: epoch.add(const Duration(seconds: 5)),
        participants: const <String>['Я'],
        theses: const <String>['t1'],
        tasks: const <ProtocolTask>[task],
        deadlines: const <String>['today'],
        transcript: <TranscriptSegment>[segment],
      );
      expect(protocol.durationMs, 5000);
      final parsed = MeetingProtocol.tryFromJson(protocol.toJson())!;
      expect(parsed.participants, <String>['Я']);
      expect(parsed.tasks.single.deadline, 'today');
      expect(parsed.toMarkdown(), contains('## Тезисы'));
      expect(parsed.toMarkdown(), contains('(A)'));
      expect(parsed.toMarkdown(), contains('— срок: today'));
      var minimalProtocol = MeetingProtocol.tryFromJson(<String, dynamic>{
        'id': 'm2',
        'title': 'Min',
        'participants': 'bad',
        'theses': <dynamic>['', 'ok'],
        'tasks': <dynamic>[
          'bad',
          <String, dynamic>{'text': ''},
        ],
        'deadlines': <dynamic>[null, 'd'],
        'transcript': <dynamic>['bad'],
      })!;
      expect(minimalProtocol.participants, isEmpty);
      expect(minimalProtocol.theses, <String>['ok']);
      expect(minimalProtocol.tasks, isEmpty);
      expect(minimalProtocol.transcript, isEmpty);
      final md = minimalProtocol.toMarkdown();
      expect(md, contains('Участники: —'));
      expect(md, isNot(contains('## Расшифровка')));
      expect(MeetingProtocol.tryFromJson(<String, dynamic>{'id': ' '}), isNull);
      minimalProtocol = MeetingProtocol(
        id: 'm3',
        title: 'T',
        createdAt: epoch,
        startedAt: epoch,
        endedAt: epoch,
        participants: const <String>[],
        theses: const <String>[],
        tasks: const <ProtocolTask>[ProtocolTask(text: 'no assignee')],
        deadlines: const <String>[],
        transcript: const <TranscriptSegment>[],
      );
      expect(minimalProtocol.toMarkdown(), contains('- no assignee'));
      expect(
        formatMeetingTimecode(
          epoch,
          epoch.subtract(const Duration(seconds: 5)),
        ),
        '00:00',
      );
      expect(
        formatMeetingTimecode(
          epoch,
          epoch.add(const Duration(hours: 2, minutes: 3, seconds: 4)),
        ),
        '02:03:04',
      );

      // Builder: предложения, дедлайны, исполнители, дубликаты и лимиты.
      final segments = <TranscriptSegment>[
        TranscriptSegment(
          id: 'b',
          channel: ScribeChannel.others,
          speaker: 'Б',
          startedAt: epoch.add(const Duration(seconds: 2)),
          endedAt: epoch.add(const Duration(seconds: 3)),
          timecode: '00:02',
          text: 'Привет',
        ),
        TranscriptSegment(
          id: 'a',
          channel: ScribeChannel.me,
          speaker: 'А',
          startedAt: epoch,
          endedAt: epoch.add(const Duration(seconds: 1)),
          timecode: '00:00',
          text:
              'Итого 12.50 рублей. Нужно позвонить Ивану завтра! '
              'Ответственный: Пётр отправит отчёт до 20.05.2026; '
              'Нужно позвонить Ивану завтра. Коротко. '
              'Обсудили план на следующей неделе и бюджет. '
              'и ещё одна фраза без маркера.',
        ),
      ];
      final built = await const MeetingProtocolBuilder().build(
        id: 'm',
        title: 'Meeting',
        createdAt: epoch,
        startedAt: epoch,
        endedAt: epoch.add(const Duration(minutes: 1)),
        segments: segments,
      );
      expect(built.participants, <String>['А', 'Б']);
      expect(built.transcript.first.speaker, 'А');
      expect(built.deadlines, contains('завтра'));
      expect(built.deadlines, contains('20.05.2026'));
      expect(built.deadlines, contains('на следующей неделе'));
      expect(built.tasks, isNotEmpty);
      final explicit = built.tasks.firstWhere(
        (t) => t.text.contains('Ответственный'),
      );
      expect(explicit.assignee, 'Пётр');
      expect(explicit.deadline, contains('20.05.2026'));
      expect(
        built.tasks.any((t) => t.text.contains('Ивану') && t.assignee == null),
        isTrue,
      );
      expect(built.theses, isNotEmpty);
      // Дубликаты предложений не размножаются.
      final builtDuplicates = await const MeetingProtocolBuilder().build(
        id: 'm-dup',
        title: 'Dup',
        createdAt: epoch,
        startedAt: epoch,
        endedAt: epoch,
        segments: <TranscriptSegment>[
          TranscriptSegment(
            id: 'x',
            channel: ScribeChannel.me,
            speaker: 'Я',
            startedAt: epoch,
            endedAt: epoch,
            timecode: '00:00',
            text: 'Обсудили план. Обсудили план. Нужно сделать отчёт. Нужно сделать отчёт.',
          ),
        ],
      );
      expect(
        builtDuplicates.theses.where((t) => t.contains('план')),
        hasLength(1),
      );
      expect(
        builtDuplicates.tasks.where((t) => t.text.contains('отчёт')),
        hasLength(1),
      );
      // Усечение тезисов/задач до лимитов.
      final longText = List<String>.generate(
        20,
        (i) => 'Обсудили тему номер $i подробно',
      ).join('. ');
      final limited = await const MeetingProtocolBuilder().build(
        id: 'm-limit',
        title: 'Limit',
        createdAt: epoch,
        startedAt: epoch,
        endedAt: epoch,
        segments: <TranscriptSegment>[
          TranscriptSegment(
            id: 'x',
            channel: ScribeChannel.me,
            speaker: 'Я',
            startedAt: epoch,
            endedAt: epoch,
            timecode: '00:00',
            text: longText,
          ),
        ],
      );
      expect(limited.theses.length, lessThanOrEqualTo(12));
      expect(limited.tasks, isEmpty);
    });

    test('WasapiLoopback адаптер и облачный/локальный STT', () async {
      const channel = MethodChannel('lan_sync/v6_wasapi');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final events = StreamController<dynamic>.broadcast();
      addTearDown(events.close);
      final adapter = WasapiLoopbackMethodChannelAdapter(
        methodChannel: channel,
        eventStream: events.stream,
        sampleRate: 16000,
        isSupportedOverride: false,
      );
      expect(adapter.isSupported, isFalse);
      expect(
        WasapiLoopbackMethodChannelAdapter(isSupportedOverride: true)
            .isSupported,
        isTrue,
      );
      final chunks = <AudioChunk>[];
      final sub = adapter.chunks.listen(chunks.add);
      addTearDown(sub.cancel);
      await adapter.start();
      await adapter.start();
      events.add('bad');
      events.add(<String, dynamic>{'channel': 'bad', 'pcm16': Uint8List(2)});
      events.add(<String, dynamic>{
        'channel': 'me',
        'pcm16': <int>[1, 2],
      });
      events.add(<String, dynamic>{'channel': 'me', 'pcm16': Uint8List(0)});
      events.add(<String, dynamic>{
        'channel': 'others',
        'bytes': Uint8List.fromList(<int>[1, 2, 3]),
        'timestampMs': 5000,
        'sampleRate': 8000,
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(chunks, hasLength(1));
      expect(chunks.single.channel, ScribeChannel.others);
      expect(
        chunks.single.timestamp,
        DateTime.fromMillisecondsSinceEpoch(5000, isUtc: true),
      );
      expect(chunks.single.sampleRate, 8000);
      await adapter.stop();
      await adapter.dispose();
      expect(adapter.chunks, isA<Stream<AudioChunk>>());

      messenger.setMockMethodCallHandler(
        channel,
        (call) async => throw PlatformException(code: 'E', message: 'wasapi'),
      );
      await expectLater(adapter.start(), throwsA(isA<ScribeException>()));
      final missing = WasapiLoopbackMethodChannelAdapter(
        methodChannel: const MethodChannel('lan_sync/v6_missing_wasapi'),
      );
      await expectLater(missing.start(), throwsA(isA<ScribeException>()));
      await missing.stop();
      await missing.dispose();
      messenger.setMockMethodCallHandler(channel, null);

      // Облачный STT.
      String? seenAuth;
      String? seenBody;
      var mode = 'ok';
      final cloud = OpenAiCompatibleScribeSttAdapter(
        apiKeyProvider: () async => 'key-1',
        endpoint: 'https://example.test/stt',
        timeout: const Duration(milliseconds: 80),
        httpClient: MockClient((request) async {
          seenAuth = request.headers['authorization'];
          seenBody = utf8.decode(request.bodyBytes, allowMalformed: true);
          if (mode == 'error') {
            return http.Response('fail', 500);
          }
          if (mode == 'nonmap') {
            return http.Response('[1]', 200);
          }
          if (mode == 'timeout') {
            await Future<void>.delayed(const Duration(milliseconds: 200));
            return http.Response('{"text":"late"}', 200);
          }
          return http.Response.bytes(
            utf8.encode(jsonEncode(<String, dynamic>{'text': ' Привет '})),
            200,
          );
        }),
      );
      expect(cloud.engineId, 'cloud-whisper');
      final seg = ScribeAudioSegment(
        channel: ScribeChannel.me,
        pcm16: Uint8List(64),
        startedAt: epoch,
        endedAt: epoch.add(const Duration(seconds: 1)),
      );
      expect(
        await cloud.transcribe(
          ScribeAudioSegment(
            channel: ScribeChannel.me,
            pcm16: Uint8List(0),
            startedAt: epoch,
            endedAt: epoch,
          ),
        ),
        isEmpty,
      );
      expect(await cloud.transcribe(seg), 'Привет');
      expect(seenAuth, 'Bearer key-1');
      expect(seenBody, contains('name="model"'));
      expect(seenBody, contains('name="language"'));
      expect(seenBody, contains('segment.wav'));

      mode = 'error';
      await expectLater(cloud.transcribe(seg), throwsA(isA<ScribeException>()));
      mode = 'nonmap';
      await expectLater(cloud.transcribe(seg), throwsA(isA<ScribeException>()));
      mode = 'timeout';
      await expectLater(cloud.transcribe(seg), throwsA(isA<ScribeException>()));
      final noKey = OpenAiCompatibleScribeSttAdapter(
        apiKeyProvider: () async => null,
        endpoint: 'https://example.test/stt',
      );
      await expectLater(noKey.transcribe(seg), throwsA(isA<ScribeException>()));
      final localNoKey = OpenAiCompatibleScribeSttAdapter(
        apiKeyProvider: () async => null,
        endpoint: 'http://127.0.0.1:9/stt',
        httpClient: MockClient(
          (_) async => http.Response('{"text":"local"}', 200),
        ),
      );
      expect(await localNoKey.transcribe(seg), 'local');

      // Локальный Process STT: пустой сегмент и отсутствующий бинарник.
      final processStt = ProcessScribeSttAdapter(
        executablePath: 'definitely_missing_v6_stt_binary',
        modelPath: 'model.bin',
      );
      expect(processStt.engineId, 'whisper-rs');
      expect(
        await processStt.transcribe(
          ScribeAudioSegment(
            channel: ScribeChannel.me,
            pcm16: Uint8List(0),
            startedAt: epoch,
            endedAt: epoch,
          ),
        ),
        isEmpty,
      );
      await expectLater(
        processStt.transcribe(seg),
        throwsA(isA<ScribeException>()),
      );
      await processStt.cancel();
    });

    test('EncryptedScribeStore и DocRadarExporter', () async {
      final kv = InMemoryProKvStore();
      final cipher = AesGcmProCipher(List<int>.generate(32, (i) => 10 + i));
      final store = EncryptedScribeStore(kvStore: kv, cipher: cipher);
      final protocol = MeetingProtocol(
        id: 'm-1',
        title: 'T',
        createdAt: epoch,
        startedAt: epoch,
        endedAt: epoch.add(const Duration(minutes: 1)),
        participants: const <String>['Я'],
        theses: const <String>['t'],
        tasks: const <ProtocolTask>[],
        deadlines: const <String>[],
        transcript: const <TranscriptSegment>[],
      );
      await expectLater(
        store.save(
          MeetingProtocol(
            id: 'bad id!',
            title: 'T',
            createdAt: epoch,
            startedAt: epoch,
            endedAt: epoch,
            participants: const <String>[],
            theses: const <String>[],
            tasks: const <ProtocolTask>[],
            deadlines: const <String>[],
            transcript: const <TranscriptSegment>[],
          ),
        ),
        throwsArgumentError,
      );
      expect(await store.get('bad id!'), isNull);
      expect(await store.get('missing'), isNull);
      await store.save(protocol);
      await store.save(protocol);
      expect((await store.get('m-1'))!.title, 'T');
      expect(await store.list(), hasLength(1));
      // Повреждённые ids/записи игнорируются.
      kv.values['v2_pro_scribe_ids_v1'] = 'not-json';
      expect(await store.list(), isEmpty);
      kv.values['v2_pro_scribe_ids_v1'] = jsonEncode(<dynamic>[
        'ok',
        'bad id',
        5,
      ]);
      kv.values['v2_pro_scribe_record_v1_ok'] = '';
      expect(await store.list(), isEmpty);
      final encryptedNotMap = await cipher.encryptString(
        '[]',
        aad: utf8.encode('scribe:notmap'),
      );
      kv.values['v2_pro_scribe_record_v1_notmap'] = encryptedNotMap;
      kv.values['v2_pro_scribe_ids_v1'] = jsonEncode(<String>['notmap']);
      expect(await store.list(), isEmpty);
      kv.values['v2_pro_scribe_record_v1_broken'] = 'broken-cipher';
      kv.values['v2_pro_scribe_ids_v1'] = jsonEncode(<String>['broken', 'm-1']);
      await store.delete('bad id!');
      await store.delete('broken');
      expect(await store.list(), hasLength(1));
      await store.clear();
      expect(await store.list(), isEmpty);

      // DocRadarExporter.
      const channel = MethodChannel('lan_sync/v6_docradar');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var response = <dynamic, dynamic>{'location': 'docradar://m-1'};
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'exportProtocol');
        return response;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final exporter = DocRadarExporter(channel: channel);
      expect(exporter.target, 'docradar');
      final ok = await exporter.export(protocol);
      expect(ok.ok, isTrue);
      expect(ok.location, 'docradar://m-1');
      response = <dynamic, dynamic>{};
      final noLoc = await exporter.export(protocol);
      expect(noLoc.ok, isTrue);
      expect(noLoc.location, isNull);
      messenger.setMockMethodCallHandler(channel, (call) async => null);
      final nullRes = await exporter.export(protocol);
      expect(nullRes.ok, isTrue);
      expect(nullRes.location, isNull);
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => throw PlatformException(code: 'E', message: 'exp'),
      );
      final platformErr = await exporter.export(protocol);
      expect(platformErr.ok, isFalse);
      expect(platformErr.error, contains('exp'));
      final missing = DocRadarExporter(
        channel: const MethodChannel('lan_sync/v6_missing_docradar'),
      );
      final missingRes = await missing.export(protocol);
      expect(missingRes.ok, isFalse);
      expect(missingRes.error, contains('недоступна'));
      messenger.setMockMethodCallHandler(channel, null);
    });

    test('MeetingScribeService: ошибки, лимиты, STT-сбои и экспорт', () async {
      final kv = InMemoryProKvStore();
      final cipher = AesGcmProCipher(List<int>.generate(32, (i) => 50 + i));
      final store = EncryptedScribeStore(kvStore: kv, cipher: cipher);
      final audio = _FakeAudio();
      addTearDown(audio.dispose);
      final stt = _FakeScribeStt();
      var now = DateTime.utc(2026, 2, 1, 10);
      final service = MeetingScribeService(
        audio: audio,
        stt: stt,
        store: store,
        config: const MeetingScribeConfig(
          flushInterval: Duration(minutes: 10),
          segmentDuration: Duration(milliseconds: 50),
          maxRecordingDuration: Duration(hours: 1),
          maxTranscriptChars: 20,
          maxMeetings: 1,
          titleMaxLength: 10,
        ),
        clock: () => now,
      );
      addTearDown(service.dispose);
      expect(service.moduleId, ProModuleId.meetingScribe);
      expect(service.sttEngineId, 'fake-stt');
      expect(service.savedMeetingsCount, 0);
      expect(service.limitReached, isFalse);
      expect(service.status()['recording'], isFalse);

      // start: ошибка адаптера оборачивается, ScribeException пробрасывается.
      audio.startError = StateError('no audio');
      await expectLater(service.start(), throwsA(isA<ScribeException>()));
      audio.startError = const ScribeException('no mic');
      await expectLater(service.start(), throwsA(isA<ScribeException>()));
      audio.startError = null;
      await service.start();
      await service.start();
      expect(service.isRunning, isTrue);
      expect(audio.startCount, 3);

      // ingest без записи игнорируется.
      await service.ingestChunk(
        AudioChunk(channel: ScribeChannel.me, pcm16: _pcm(20), timestamp: now),
      );
      expect(stt.segments, isEmpty);

      // startMeeting: пустой заголовок и обрезка длинного.
      final id = await service.startMeeting(title: '  ');
      expect(id, isNotEmpty);
      expect(service.isRecording, isTrue);
      expect(service.isRunning, isTrue);
      await expectLater(
        service.startMeeting(),
        throwsA(isA<ScribeException>()),
      );
      await service.stopMeeting();

      await service.startMeeting(title: 'Очень длинное название');
      expect(service.status()['recording'], isTrue);

      // ingest: пустой чанк и превышение длительности.
      await service.ingestChunk(
        AudioChunk(channel: ScribeChannel.me, pcm16: _pcm(0), timestamp: now),
      );
      await service.ingestChunk(
        AudioChunk(
          channel: ScribeChannel.me,
          pcm16: _pcm(20),
          timestamp: now.add(const Duration(hours: 2)),
        ),
      );
      expect(service.limitReached, isTrue);

      // Новый stopMeeting сбрасывает лимит, а flush с ошибкой STT не теряет данные.
      await service.stopMeeting();
      now = DateTime.utc(2026, 2, 1, 12);
      await service.startMeeting(title: 'Встреча');
      stt.error = StateError('stt fail');
      await service.ingestChunk(
        AudioChunk(channel: ScribeChannel.me, pcm16: _pcm(320), timestamp: now),
      );
      await service.flushPending();
      expect(stt.segments, hasLength(1));
      stt.error = null;
      stt.responses = <ScribeChannel, String>{
        ScribeChannel.me: 'x' * 15,
        ScribeChannel.others: 'y' * 15,
      };
      await service.ingestChunk(
        AudioChunk(
          channel: ScribeChannel.me,
          pcm16: _pcm(320),
          timestamp: now.add(const Duration(seconds: 1)),
        ),
      );
      await service.ingestChunk(
        AudioChunk(
          channel: ScribeChannel.others,
          pcm16: _pcm(320),
          timestamp: now.add(const Duration(seconds: 2)),
        ),
      );
      final flushed = await service.flushPending();
      expect(flushed, hasLength(2));
      final proto = await service.stopMeeting();
      // maxTranscriptChars=20 оставляет только первый сегмент (15 символов).
      expect(proto.transcript, hasLength(1));
      expect(service.savedMeetingsCount, greaterThanOrEqualTo(1));
      expect(await service.listMeetings(), hasLength(1));

      // Экспорт отсутствующего протокола.
      await expectLater(
        service.exportProtocol('missing'),
        throwsA(isA<ScribeException>()),
      );
      // После stopMeeting запись неактивна.
      await expectLater(service.stopMeeting(), throwsA(isA<ScribeException>()));

      // Повторный startMeeting с активной записью невозможен.
      await service.stop();
      expect(service.isRunning, isFalse);

      // stop во время активной записи отменяет состояние.
      await service.startMeeting(title: 'Active');
      await service.stop();
      expect(service.isRecording, isFalse);

      // stopMeeting: flush бросает исключение, но протокол сохраняется.
      now = DateTime.utc(2026, 2, 1, 13);
      await service.startMeeting(title: 'FlushFail');
      final failingStore = _ThrowingListStore();
      final service2 = MeetingScribeService(
        audio: audio,
        stt: stt,
        store: failingStore,
        config: const MeetingScribeConfig(flushInterval: Duration(minutes: 10)),
        clock: () => now,
      );
      addTearDown(service2.dispose);
      await service2.startMeeting(title: 'X');
      await expectLater(service2.stopMeeting(), throwsA(isA<StateError>()));
      expect(service.isRecording, isTrue);

      // Panic lock.
      await service.panicLock();
      expect(service.isPanicLocked, isTrue);
      await expectLater(
        service.startMeeting(),
        throwsA(isA<ScribeException>()),
      );
      await expectLater(service.start(), throwsA(isA<ScribeException>()));
      await service.unlock();
      expect(service.isPanicLocked, isFalse);

      // Экспорт с инъектированным экспортёром.
      await service.startMeeting(title: 'Export');
      final exported = await service.stopMeeting();
      final custom = _FixedExporter();
      final res = await service.exportProtocol(exported.id, exporter: custom);
      expect(res.ok, isTrue);
      expect(custom.protocols.single.id, exported.id);

      // Сбой stop адаптера не ломает остановку.
      audio.stopError = StateError('stop fail');
      await service.stop();
      audio.stopError = null;
      await service.dispose();
    });

    test('ProtocolAiEnhancer и усечение сегментов', () async {
      final kv = InMemoryProKvStore();
      final store = EncryptedScribeStore(
        kvStore: kv,
        cipher: AesGcmProCipher(List<int>.generate(32, (i) => 80 + i)),
      );
      final audio = _FakeAudio();
      addTearDown(audio.dispose);
      final stt = _FakeScribeStt();
      final service = MeetingScribeService(
        audio: audio,
        stt: stt,
        store: store,
        aiEnhancer: _Enhancer(),
        config: const MeetingScribeConfig(flushInterval: Duration(minutes: 10)),
        clock: () => epoch,
      );
      addTearDown(service.dispose);
      await service.startMeeting(title: 'AI');
      await service.ingestChunk(
        AudioChunk(
          channel: ScribeChannel.me,
          pcm16: _pcm(320),
          timestamp: epoch,
        ),
      );
      final protocol = await service.stopMeeting();
      expect(protocol.theses, contains('AI-тезис'));
      await service.deleteMeeting(protocol.id);
      expect(await service.listMeetings(), isEmpty);
    });
  });
}

final DateTime _epoch = DateTime.utc(2026, 1, 1);

bool isRecording(VisualRpaService service) => service.isRecording;

class _ThrowingListStore implements ScribeStore {
  @override
  Future<void> save(MeetingProtocol protocol) async {}

  @override
  Future<MeetingProtocol?> get(String id) async => null;

  @override
  Future<List<MeetingProtocol>> list() async {
    throw StateError('list failed');
  }

  @override
  Future<void> delete(String id) async {}

  @override
  Future<void> clear() async {}
}

class _FixedExporter implements ProtocolExporter {
  final List<MeetingProtocol> protocols = <MeetingProtocol>[];

  @override
  String get target => 'fixed';

  @override
  Future<ExportResult> export(MeetingProtocol protocol) async {
    protocols.add(protocol);
    return const ExportResult(ok: true, target: 'fixed', location: 'x');
  }
}

class _Enhancer implements ProtocolAiEnhancer {
  @override
  Future<MeetingProtocol> enhance(MeetingProtocol draft) async {
    return MeetingProtocol(
      id: draft.id,
      title: draft.title,
      createdAt: draft.createdAt,
      startedAt: draft.startedAt,
      endedAt: draft.endedAt,
      participants: draft.participants,
      theses: <String>[...draft.theses, 'AI-тезис'],
      tasks: draft.tasks,
      deadlines: draft.deadlines,
      transcript: draft.transcript,
    );
  }
}
