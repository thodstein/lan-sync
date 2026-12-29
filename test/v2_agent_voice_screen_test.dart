import 'dart:async';
import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lan_sync/v2/agent/kill_switch.dart';
import 'package:lan_sync/v2/agent/screen_privacy.dart';
import 'package:lan_sync/v2/agent/voice_models.dart';
import 'package:lan_sync/v2/agent/voice_screen_agent.dart';

const String _emptyPlan = '{"summary":"Готово","actions":[]}';

String _clickMarkPlan({String summary = 'Нажимаю кнопку'}) =>
    jsonEncode(<String, dynamic>{
      'summary': summary,
      'actions': <dynamic>[
        <String, dynamic>{'type': 'click', 'mark': 1},
      ],
    });

class _FakeRecorder implements AudioRecorderAdapter {
  Uint8List audioBytes = Uint8List.fromList(<int>[1, 2, 3, 4]);
  bool _recording = false;
  int cancelCount = 0;
  int startCount = 0;

  @override
  bool get isRecording => _recording;

  @override
  Future<void> start() async {
    startCount++;
    _recording = true;
  }

  @override
  Future<Uint8List> stop() async {
    _recording = false;
    return audioBytes;
  }

  @override
  Future<void> cancel() async {
    cancelCount++;
    _recording = false;
  }
}

class _FakeStt implements SpeechToTextAdapter {
  String text = 'нажми кнопку ок';
  Object? error;
  Completer<void>? gate;
  int cancelCount = 0;

  @override
  String get engineId => 'fake-stt';

  @override
  bool get isOffline => true;

  @override
  Future<SttResult> transcribe(SttRequest request) async {
    final waitFor = gate;
    if (waitFor != null) {
      await waitFor.future;
    }
    final failure = error;
    if (failure != null) {
      throw failure;
    }
    return SttResult(
      text: text,
      engine: engineId,
      offline: isOffline,
      latencyMs: 3,
    );
  }

  @override
  Future<void> cancel() async {
    cancelCount++;
  }
}

class _FakeTts implements TtsAdapter {
  final List<String> spokenTexts = <String>[];
  int stopCount = 0;

  @override
  String get engineId => 'fake-tts';

  @override
  Future<TtsResult> speak(
    String text, {
    TtsOptions options = const TtsOptions(),
  }) async {
    spokenTexts.add(text);
    return TtsResult(text: text, engine: engineId, latencyMs: 1, spoken: true);
  }

  @override
  Future<void> stop() async {
    stopCount++;
  }
}

class _FakeCapture implements ScreenCaptureAdapter {
  _FakeCapture({required this.monitors, required this.frame});

  final List<MonitorInfo> monitors;
  CapturedFrame frame;
  int captureCount = 0;

  @override
  Future<List<MonitorInfo>> listMonitors() async => monitors;

  @override
  Future<CapturedFrame> capture(MonitorInfo monitor) async {
    captureCount++;
    return frame;
  }
}

class _FakeUia implements UiaTreeAdapter {
  List<UiNode> nodes = <UiNode>[];
  int fetchCount = 0;

  @override
  Future<List<UiNode>> fetchTree({
    String? windowTitle,
    int maxDepth = 6,
    int maxNodes = 200,
  }) async {
    fetchCount++;
    return nodes;
  }
}

class _FakeWindowInfo implements WindowInfoProvider {
  WindowInfo window = const WindowInfo(
    processName: 'notepad.exe',
    title: 'Заметки',
  );

  @override
  Future<WindowInfo> foregroundWindow() async => window;
}

class _FakeInput implements InputExecutor {
  final List<ScreenPoint> clicks = <ScreenPoint>[];
  final List<ScreenPoint> doubleClicks = <ScreenPoint>[];
  final List<ScreenPoint> moves = <ScreenPoint>[];
  final List<String> events = <String>[];
  final List<String> typedTexts = <String>[];
  final List<List<String>> hotkeys = <List<String>>[];
  final List<ScreenPoint> scrolls = <ScreenPoint>[];
  final List<String> focusedWindows = <String>[];
  void Function()? onClick;
  int emergencyStopCount = 0;
  int disposeCount = 0;

  @override
  Future<void> moveMouse(double x, double y) async {
    moves.add(ScreenPoint(x, y));
    events.add('move:${x.round()},${y.round()}');
  }

  @override
  Future<void> click(
    double x,
    double y, {
    MouseButton button = MouseButton.left,
    int count = 1,
  }) async {
    final point = ScreenPoint(x, y);
    clicks.add(point);
    events.add('click:${button.name}:${x.round()},${y.round()}');
    onClick?.call();
  }

  @override
  Future<void> doubleClick(double x, double y) async {
    doubleClicks.add(ScreenPoint(x, y));
    events.add('dblclick:${x.round()},${y.round()}');
  }

  @override
  Future<void> scroll(double dx, double dy) async {
    scrolls.add(ScreenPoint(dx, dy));
    events.add('scroll:${dx.round()},${dy.round()}');
  }

  @override
  Future<void> typeText(String text) async {
    typedTexts.add(text);
    events.add('type:$text');
  }

  @override
  Future<void> pressHotkey(List<String> keys) async {
    hotkeys.add(List<String>.of(keys));
    events.add('hotkey:${keys.join('+')}');
  }

  @override
  Future<void> focusWindow(String titleOrProcess) async {
    focusedWindows.add(titleOrProcess);
    events.add('focus:$titleOrProcess');
  }

  @override
  Future<void> emergencyStop() async {
    emergencyStopCount++;
    events.add('emergencyStop');
  }

  @override
  Future<void> dispose() async {
    disposeCount++;
  }
}

class _FakeBridge implements SystemControlBridge {
  final List<String> calls = <String>[];

  @override
  Future<void> openFolder(String path) async {
    calls.add('openFolder:$path');
  }

  @override
  Future<void> changeVolume(int deltaPercent) async {
    calls.add('changeVolume:$deltaPercent');
  }

  @override
  Future<void> setMute(bool muted) async {
    calls.add('setMute:$muted');
  }

  @override
  Future<void> schedulePowerAction({
    required bool hibernate,
    required int minutes,
  }) async {
    calls.add('power:$hibernate:$minutes');
  }

  @override
  Future<void> lockWorkstation() async {
    calls.add('lock');
  }

  @override
  Future<void> launchProgram(String program, List<String> arguments) async {
    calls.add('launch:$program:${arguments.join(',')}');
  }
}

class _FakeVlm implements ScreenVlmAdapter {
  _FakeVlm({required this.isLocal, required this.modelId});

  @override
  final bool isLocal;

  @override
  final String modelId;

  String responseText = _emptyPlan;
  Object? error;
  final List<VlmRequest> requests = <VlmRequest>[];

  @override
  Future<VlmResponse> analyze(VlmRequest request) async {
    requests.add(request);
    final failure = error;
    if (failure != null) {
      throw failure;
    }
    return VlmResponse(
      text: responseText,
      model: modelId,
      local: isLocal,
      latencyMs: 4,
    );
  }
}

class _FakeConfirmationHandler implements ConfirmationHandler {
  _FakeConfirmationHandler({
    this.decision = const ConfirmationDecision.denied(reason: 'тест'),
  });

  ConfirmationDecision decision;
  void Function()? onConfirm;
  final List<ConfirmationRequest> requests = <ConfirmationRequest>[];

  @override
  Future<ConfirmationDecision> confirm(ConfirmationRequest request) async {
    requests.add(request);
    onConfirm?.call();
    return decision;
  }
}

class _FakeWakeWord implements WakeWordDetector {
  final StreamController<String> _controller =
      StreamController<String>.broadcast();
  bool _running = false;

  @override
  bool get isRunning => _running;

  @override
  Stream<String> get detections => _controller.stream;

  void emit(String word) {
    _controller.add(word);
  }

  @override
  Future<void> start() async {
    _running = true;
  }

  @override
  Future<void> stop() async {
    _running = false;
  }

  Future<void> dispose() => _controller.close();
}

class _FakeRemoteTransport implements RemoteControlTransport {
  final List<MapEntry<String, RemoteControlResult>> sent =
      <MapEntry<String, RemoteControlResult>>[];

  @override
  Future<void> sendResult(String deviceId, RemoteControlResult result) async {
    sent.add(MapEntry<String, RemoteControlResult>(deviceId, result));
  }
}

class _AgentFixture {
  _AgentFixture({
    bool withLocalVlm = true,
    bool withRemoteVlm = true,
    ConfirmationHandler? confirmationHandler,
    WakeWordDetector? wakeWordDetector,
    VoiceAgentConfig? config,
  }) : killSwitch = KillSwitchDetector() {
    final monitor = const MonitorInfo(
      id: 'primary',
      name: 'Primary',
      bounds: ScreenRect(left: 0, top: 0, width: 1920, height: 1080),
      scaleFactor: 1.0,
      isPrimary: true,
    );
    capture = _FakeCapture(
      monitors: <MonitorInfo>[monitor],
      frame: CapturedFrame(
        monitorId: 'primary',
        imageBytes: Uint8List.fromList(utf8.encode('FRAME-PIXELS')),
        width: 1920,
        height: 1080,
        screenRect: monitor.bounds,
        scaleFactor: 1.0,
        capturedAt: DateTime.utc(2026, 1, 1, 12),
        latencyMs: 8,
        mimeType: 'image/png',
      ),
    );
    uia.nodes = <UiNode>[
      const UiNode(
        id: 'node-ok',
        name: 'OK',
        controlType: 'Button',
        bounds: ScreenRect(left: 100, top: 200, width: 120, height: 40),
        automationId: 'btnOk',
        windowTitle: 'Заметки',
        monitorId: 'primary',
      ),
    ];
    remoteVlm = withRemoteVlm
        ? _FakeVlm(isLocal: false, modelId: 'gemini-2.0-flash')
        : null;
    localVlm = withLocalVlm
        ? _FakeVlm(isLocal: true, modelId: 'ui-tars-1.5-7b-q4')
        : null;
    agent = VoiceScreenAgent(
      config:
          config ??
          const VoiceAgentConfig(
            actionStepDelay: Duration.zero,
            minPttDuration: Duration.zero,
            pttMaxDuration: Duration(seconds: 5),
            sttTimeout: Duration(milliseconds: 500),
            ttsTimeout: Duration(milliseconds: 300),
            confirmationTimeout: Duration(milliseconds: 300),
            vlmTimeout: Duration(milliseconds: 500),
            screenCaptureTimeout: Duration(milliseconds: 300),
            setOfMarkRows: 2,
            setOfMarkCols: 2,
          ),
      recorder: recorder,
      stt: stt,
      tts: tts,
      capture: capture,
      uia: uia,
      windowInfo: windowInfo,
      input: input,
      systemCommands: systemCommands,
      remoteVlm: remoteVlm,
      localVlm: localVlm,
      killSwitch: killSwitch,
      confirmationHandler: confirmationHandler,
      wakeWordDetector: wakeWordDetector,
      clock: () => DateTime.utc(2026, 1, 1, 12),
    );
  }

  final KillSwitchDetector killSwitch;
  final _FakeRecorder recorder = _FakeRecorder();
  final _FakeStt stt = _FakeStt();
  final _FakeTts tts = _FakeTts();
  late final _FakeCapture capture;
  final _FakeUia uia = _FakeUia();
  final _FakeWindowInfo windowInfo = _FakeWindowInfo();
  final _FakeInput input = _FakeInput();
  final _FakeBridge bridge = _FakeBridge();
  late final SystemCommandExecutor systemCommands = SystemCommandExecutor(
    bridge: bridge,
  );
  _FakeVlm? remoteVlm;
  _FakeVlm? localVlm;
  late final VoiceScreenAgent agent;

  Future<void> dispose() async {
    await agent.dispose();
    await killSwitch.dispose();
  }
}

void main() {
  group('KillSwitchDetector', () {
    test('Esc×3 за окно, Ctrl+Shift+Esc и резкое движение мыши', () async {
      final detector = KillSwitchDetector();
      addTearDown(detector.dispose);
      final events = <KillSwitchEvent>[];
      final sub = detector.events.listen(events.add);
      addTearDown(sub.cancel);
      final t0 = DateTime.utc(2026, 1, 1, 12);

      detector.onKeyDown('esc', at: t0);
      detector.onKeyDown('esc', at: t0.add(const Duration(milliseconds: 100)));
      expect(events, isEmpty);
      detector.onKeyDown('esc', at: t0.add(const Duration(milliseconds: 200)));
      await Future<void>.delayed(Duration.zero);
      expect(events.single.reason, KillSwitchReason.escTriple);

      detector.onKeyDown(
        'escape',
        modifiers: const <String>{'ctrl', 'shift'},
        at: t0.add(const Duration(seconds: 1)),
      );
      await Future<void>.delayed(Duration.zero);
      expect(events.last.reason, KillSwitchReason.ctrlShiftEsc);

      detector.reset();
      detector.onMouseMove(0, 0, at: t0.add(const Duration(seconds: 2)));
      detector.onMouseMove(
        3000,
        0,
        at: t0.add(const Duration(seconds: 2, milliseconds: 50)),
      );
      await Future<void>.delayed(Duration.zero);
      expect(events.last.reason, KillSwitchReason.mouseBurst);
    });
  });

  group('VoiceScreenAgent PTT и действия', () {
    test(
      'PTT: listening→recognizing→thinking→speaking→idle, клик по UIA',
      () async {
        final fixture = _AgentFixture();
        addTearDown(fixture.dispose);
        fixture.remoteVlm!.responseText = _clickMarkPlan();
        final states = <VoiceAgentState>[];
        final sub = fixture.agent.stateStream.listen(states.add);
        addTearDown(sub.cancel);

        final started = await fixture.agent.startPushToTalk();
        expect(started, isTrue);
        expect(fixture.agent.state, VoiceAgentState.listening);
        expect(fixture.recorder.isRecording, isTrue);
        final report = await fixture.agent.stopPushToTalk();
        await Future<void>.delayed(const Duration(milliseconds: 20));

        expect(report, isNotNull);
        expect(report!.success, isTrue);
        expect(report.state, VoiceAgentState.idle);
        expect(report.usedLocalVlm, isFalse);
        expect(
          states,
          containsAllInOrder(<VoiceAgentState>[
            VoiceAgentState.listening,
            VoiceAgentState.recognizing,
            VoiceAgentState.thinking,
            VoiceAgentState.speaking,
            VoiceAgentState.idle,
          ]),
        );
        expect(fixture.input.clicks, hasLength(1));
        expect(fixture.input.clicks.single.x, 160);
        expect(fixture.input.clicks.single.y, 220);
        expect(fixture.remoteVlm!.requests, hasLength(1));
        final request = fixture.remoteVlm!.requests.single;
        expect(request.prompt, contains('name="OK"'));
        expect(request.prompt, contains('метка 1'));
        expect(report.screenshotBase64, isNotNull);
        expect(fixture.tts.spokenTexts, contains('Нажимаю кнопку'));
        expect(fixture.agent.history.single.redactedText, 'нажми кнопку ок');
      },
    );

    test(
      'кириллица, горячие клавиши, системные команды и запуск программ',
      () async {
        final fixture = _AgentFixture();
        addTearDown(fixture.dispose);
        fixture.remoteVlm!.responseText = jsonEncode(<String, dynamic>{
          'summary': 'Выполняю',
          'actions': <dynamic>[
            <String, dynamic>{'type': 'typeText', 'text': 'Привет, мир! Ёжик'},
            <String, dynamic>{'type': 'pressHotkey', 'hotkey': 'ctrl+shift+s'},
            <String, dynamic>{'type': 'scroll', 'scrollDy': -240},
            <String, dynamic>{
              'type': 'systemCommand',
              'systemCommand': 'volume_up',
            },
            <String, dynamic>{
              'type': 'launchProgram',
              'program': 'notepad.exe',
              'arguments': <String>['C:\\Temp\\note.txt'],
            },
            <String, dynamic>{'type': 'focusWindow', 'windowTitle': 'Заметки'},
          ],
        });

        final report = await fixture.agent.handleUtterance('напечатай привет');
        expect(report.success, isTrue);
        expect(fixture.input.typedTexts, <String>['Привет, мир! Ёжик']);
        expect(fixture.input.hotkeys, <List<String>>[
          <String>['ctrl', 'shift', 's'],
        ]);
        expect(fixture.input.scrolls.single.x, 0);
        expect(fixture.input.scrolls.single.y, -240);
        expect(fixture.input.focusedWindows, <String>['Заметки']);
        expect(fixture.bridge.calls, contains('changeVolume:10'));
        expect(
          fixture.bridge.calls,
          contains('launch:notepad.exe:C:\\Temp\\note.txt'),
        );
      },
    );

    test('история команд не содержит секретов', () async {
      final fixture = _AgentFixture();
      addTearDown(fixture.dispose);
      final redacted = redactVoiceText(
        'мой пароль: SuperSecret123 и карта 4111 1111 1111 1111',
      );
      expect(redacted, isNot(contains('SuperSecret123')));
      expect(redacted, isNot(contains('4111 1111 1111 1111')));
      expect(redacted, contains('[REDACTED]'));
      expect(redacted, contains('[CARD]'));
      final report = await fixture.agent.handleUtterance('нажми ок');
      expect(report.success, isTrue);
      expect(fixture.agent.history.single.redactedText, 'нажми ок');
    });
  });

  group('Kill-Switch в оркестраторе', () {
    test('мгновенно прерывает сценарий и останавливает ввод', () async {
      final fixture = _AgentFixture();
      addTearDown(fixture.dispose);
      fixture.remoteVlm!.responseText = jsonEncode(<String, dynamic>{
        'summary': 'Два клика',
        'actions': <dynamic>[
          <String, dynamic>{'type': 'click', 'mark': 1},
          <String, dynamic>{'type': 'click', 'mark': 1},
        ],
      });
      fixture.input.onClick = () {
        if (fixture.input.clicks.length == 1) {
          fixture.killSwitch.trigger(KillSwitchReason.manual, detail: 'тест');
        }
      };

      final report = await fixture.agent.handleUtterance('нажми дважды');
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(report.success, isFalse);
      expect(report.killSwitchTriggered, isTrue);
      expect(fixture.input.clicks, hasLength(1));
      expect(fixture.input.emergencyStopCount, greaterThanOrEqualTo(1));
      expect(fixture.tts.stopCount, greaterThanOrEqualTo(1));
    });

    test('прерывает ожидание подтверждения опасного действия', () async {
      final handler = _FakeConfirmationHandler(
        decision: ConfirmationDecision.evaluate(voice: true, window: true),
      );
      final fixture = _AgentFixture(confirmationHandler: handler);
      addTearDown(fixture.dispose);
      fixture.remoteVlm!.responseText = _clickMarkPlan();
      handler.onConfirm = () {
        fixture.killSwitch.trigger(KillSwitchReason.manual, detail: 'стоп');
      };

      final report = await fixture.agent.handleUtterance('удали файл');
      expect(report.success, isFalse);
      expect(report.killSwitchTriggered, isTrue);
      expect(handler.requests, hasLength(1));
      expect(fixture.remoteVlm!.requests, isEmpty);
      expect(fixture.input.clicks, isEmpty);
    });

    test('Kill-Switch прерывает зависшее распознавание речи', () async {
      final fixture = _AgentFixture();
      addTearDown(fixture.dispose);
      final gate = Completer<void>();
      fixture.stt.gate = gate;
      await fixture.agent.startPushToTalk();
      final future = fixture.agent.stopPushToTalk();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      fixture.killSwitch.trigger(KillSwitchReason.manual, detail: 'стоп');
      final report = await future.timeout(const Duration(seconds: 2));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(report, isNotNull);
      expect(report!.killSwitchTriggered, isTrue);
      expect(fixture.stt.cancelCount, greaterThanOrEqualTo(1));
      if (!gate.isCompleted) {
        gate.complete();
      }
    });
  });

  group('Privacy Gate и чёрный список окон', () {
    test(
      'KeePassXC: облако запрещено, локальный VLM получает чёрный кадр',
      () async {
        final fixture = _AgentFixture();
        addTearDown(fixture.dispose);
        fixture.windowInfo.window = const WindowInfo(
          processName: 'KeePassXC.exe',
          title: 'KeePassXC - SuperSecretTitle',
        );
        fixture.remoteVlm!.responseText = _clickMarkPlan();
        fixture.localVlm!.responseText = _clickMarkPlan();

        final report = await fixture.agent.handleUtterance('нажми ок');
        expect(report.success, isTrue);
        expect(report.usedLocalVlm, isTrue);
        expect(fixture.remoteVlm!.requests, isEmpty);
        expect(fixture.localVlm!.requests, hasLength(1));
        final request = fixture.localVlm!.requests.single;
        expect(request.cloudAllowed, isFalse);
        expect(request.localOnly, isTrue);
        expect(request.frame.imageBytes.every((byte) => byte == 0), isTrue);
        expect(request.frame.imageBytes.length, 1920 * 1080 * 4);
        expect(fixture.input.clicks.single.x, 160);

        final audit = fixture.agent.privacyGate.auditLog;
        expect(audit, isNotEmpty);
        expect(audit.first.cloudRequested, isTrue);
        expect(audit.first.cloudBlocked, isTrue);
        expect(audit.first.action, 'blackout');
        expect(audit.first.titleHash, hasLength(16));
        expect(
          audit.first.toJson().toString(),
          isNot(contains('SuperSecretTitle')),
        );
      },
    );

    test(
      'STRICT_LOCAL/DocRadar: только локальный VLM, кадр не маскируется',
      () async {
        final fixture = _AgentFixture();
        addTearDown(fixture.dispose);
        fixture.windowInfo.window = const WindowInfo(
          processName: 'DocRadar.exe',
          title: 'Отчёт за декабрь',
        );
        fixture.remoteVlm!.responseText = _clickMarkPlan();
        fixture.localVlm!.responseText = _clickMarkPlan();

        final report = await fixture.agent.handleUtterance('нажми ок');
        expect(report.success, isTrue);
        expect(fixture.remoteVlm!.requests, isEmpty);
        expect(fixture.localVlm!.requests, hasLength(1));
        final request = fixture.localVlm!.requests.single;
        expect(request.cloudAllowed, isFalse);
        expect(request.localOnly, isTrue);
        expect(
          request.frame.imageBytes,
          Uint8List.fromList(utf8.encode('FRAME-PIXELS')),
        );
        expect(
          fixture.agent.privacyGate.auditLog.first.action,
          'blocked_cloud',
        );
      },
    );

    test('без локального VLM чувствительное окно не уходит в облако', () async {
      final fixture = _AgentFixture(withLocalVlm: false);
      addTearDown(fixture.dispose);
      fixture.windowInfo.window = const WindowInfo(
        processName: 'Bitwarden.exe',
        title: 'Bitwarden',
      );
      fixture.remoteVlm!.responseText = _clickMarkPlan();

      final report = await fixture.agent.handleUtterance('нажми ок');
      expect(report.success, isFalse);
      expect(fixture.remoteVlm!.requests, isEmpty);
      expect(fixture.input.clicks, isEmpty);
      expect(report.error, contains('локальный VLM'));
    });

    test('RemoteVlmAdapter отклоняет запрос без разрешения облака', () async {
      var calls = 0;
      final adapter = RemoteVlmAdapter(
        provider: CloudVlmProvider.gemini,
        apiKeyProvider: () async => 'key',
        httpClient: MockClient((request) async {
          calls++;
          return http.Response('{}', 200);
        }),
      );
      final frame = CapturedFrame(
        monitorId: 'primary',
        imageBytes: Uint8List.fromList(<int>[1, 2, 3]),
        width: 10,
        height: 10,
        screenRect: const ScreenRect(left: 0, top: 0, width: 10, height: 10),
        scaleFactor: 1,
        capturedAt: DateTime.utc(2026),
      );
      final marks = const SetOfMarkBuilder().build(
        frame: frame,
        nodes: const <UiNode>[],
        gridRows: 1,
        gridCols: 1,
      );
      final request = VlmRequest(
        prompt: 'test',
        frame: frame,
        marks: marks,
        cloudAllowed: false,
        localOnly: true,
      );
      await expectLater(
        adapter.analyze(request),
        throwsA(isA<VlmPrivacyBlockedException>()),
      );
      expect(calls, 0);
    });
  });

  group('Опасные действия и подтверждение', () {
    test('классификатор опасных действий', () {
      const classifier = DangerClassifier();
      expect(
        classifier.classifyCommand('удали файл').kinds,
        contains(DangerKind.deletion),
      );
      expect(
        classifier.classifyCommand('отправь письмо').kinds,
        contains(DangerKind.sending),
      );
      expect(
        classifier.classifyCommand('покажи пароль от вайфая').kinds,
        contains(DangerKind.passwordAccess),
      );
      expect(
        classifier.classifyCommand('оплати счёт').kinds,
        contains(DangerKind.payment),
      );
      expect(
        classifier.classifyCommand('открой powershell').kinds,
        contains(DangerKind.adminCommand),
      );
      expect(
        classifier.classifyCommand('нажми кнопку ок').isDangerous,
        isFalse,
      );
    });

    test(
      'DualConfirmationHandler требует оба согласия, тайм-аут = отказ',
      () async {
        const assessment = DangerAssessment(
          kinds: <DangerKind>{DangerKind.deletion},
          reasons: <String>['удаление'],
        );
        final request = ConfirmationRequest(
          id: 'req',
          command: 'удали файл',
          assessment: assessment,
          createdAt: DateTime.utc(2026),
          timeout: const Duration(milliseconds: 80),
        );
        final both = DualConfirmationHandler(
          windowConfirm: (_) async => true,
          voiceConfirm: (_) async => true,
        );
        final approved = await both.confirm(request);
        expect(approved.approved, isTrue);
        expect(approved.byVoice, isTrue);
        expect(approved.byWindow, isTrue);

        final onlyWindow = DualConfirmationHandler(
          windowConfirm: (_) async => true,
          voiceConfirm: (_) async => false,
        );
        final partial = await onlyWindow.confirm(request);
        expect(partial.approved, isFalse);
        expect(partial.byWindow, isTrue);
        expect(partial.byVoice, isFalse);

        final never = Completer<bool?>();
        final hanging = DualConfirmationHandler(
          windowConfirm: (_) async => true,
          voiceConfirm: (_) => never.future,
        );
        final timedOut = await hanging.confirm(request);
        expect(timedOut.approved, isFalse);
        expect(timedOut.timedOut, isTrue);

        expect(
          const DenyAllConfirmationHandler()
              .confirm(request)
              .then((decision) => decision.approved),
          completion(isFalse),
        );
        expect(
          VoiceConfirmationAdapter.parseVoiceAnswer('да, подтверждаю'),
          isTrue,
        );
        expect(VoiceConfirmationAdapter.parseVoiceAnswer('нет'), isFalse);
        expect(VoiceConfirmationAdapter.parseVoiceAnswer('не знаю'), isNull);
      },
    );

    test('опасная команда без подтверждения не выполняется, с подтверждением — выполняется', () async {
      final deniedHandler = _FakeConfirmationHandler(
        decision: ConfirmationDecision.evaluate(voice: true, window: false),
      );
      final deniedFixture = _AgentFixture(confirmationHandler: deniedHandler);
      addTearDown(deniedFixture.dispose);
      deniedFixture.remoteVlm!.responseText = _clickMarkPlan();
      final denied = await deniedFixture.agent.handleUtterance('удали файл');
      expect(denied.success, isFalse);
      expect(denied.confirmationDenied, isTrue);
      expect(deniedFixture.input.clicks, isEmpty);
      expect(deniedFixture.remoteVlm!.requests, isEmpty);
      expect(deniedHandler.requests, hasLength(1));
      expect(
        deniedHandler.requests.single.assessment.kinds,
        contains(DangerKind.deletion),
      );
      expect(deniedFixture.tts.spokenTexts, contains('Действие отменено'));

      final approvedHandler = _FakeConfirmationHandler(
        decision: ConfirmationDecision.evaluate(voice: true, window: true),
      );
      final approvedFixture = _AgentFixture(
        confirmationHandler: approvedHandler,
      );
      addTearDown(approvedFixture.dispose);
      approvedFixture.remoteVlm!.responseText = _clickMarkPlan();
      final approved = await approvedFixture.agent.handleUtterance(
        'удали файл',
      );
      expect(approved.success, isTrue);
      expect(approved.confirmationDenied, isFalse);
      expect(approvedFixture.input.clicks, hasLength(1));
    });
  });

  group('Удалённое управление', () {
    test(
      'подписанная команда, отчёт со скриншотом, replay/подпись/срок/лимит',
      () async {
        final keys = await Ed25519().newKeyPair();
        final publicKey = await keys.extractPublicKey();
        final publicKeyBase64 = base64Encode(publicKey.bytes);
        final now = DateTime.utc(2026, 1, 1, 12);

        final fixture = _AgentFixture();
        addTearDown(fixture.dispose);
        fixture.remoteVlm!.responseText = _clickMarkPlan();
        final transport = _FakeRemoteTransport();
        final adapter = RemoteControlAdapter(
          authorizedDevicePublicKeys: <String, String>{
            'android-1': publicKeyBase64,
          },
          executor: (envelope) => fixture.agent.handleUtterance(
            envelope.command,
            origin: PttOrigin.remoteControl,
          ),
          transport: transport,
          clock: () => now,
          config: const VoiceAgentConfig(
            actionStepDelay: Duration.zero,
            minPttDuration: Duration.zero,
            sttTimeout: Duration(milliseconds: 500),
            ttsTimeout: Duration(milliseconds: 300),
            confirmationTimeout: Duration(milliseconds: 300),
            vlmTimeout: Duration(milliseconds: 500),
            screenCaptureTimeout: Duration(milliseconds: 300),
            setOfMarkRows: 2,
            setOfMarkCols: 2,
          ),
        );
        fixture.agent.bindRemoteControl(adapter);

        final envelope = await createSignedRemoteControlEnvelope(
          keyPair: keys,
          deviceId: 'android-1',
          seq: 1,
          nonce: 'nonce-00000001',
          timestamp: now,
          command: 'нажми ок',
        );
        final result = await fixture.agent.handleRemoteEnvelope(envelope);
        expect(result.ok, isTrue);
        expect(result.status, 'completed');
        expect(result.report, isNotNull);
        expect(result.screenshotBase64, isNotNull);
        expect(fixture.input.clicks, hasLength(1));
        expect(transport.sent, hasLength(1));
        expect(transport.sent.single.key, 'android-1');
        expect(transport.sent.single.value.ok, isTrue);

        final replay = await adapter.handleEnvelope(envelope);
        expect(replay.ok, isFalse);
        expect(replay.status, 'rejected:replay');

        final tampered = RemoteControlEnvelope(
          id: envelope.id,
          deviceId: envelope.deviceId,
          seq: 2,
          nonce: 'nonce-00000002',
          timestampMs: envelope.timestampMs,
          command: 'удали всё',
          signatureBase64: envelope.signatureBase64,
        );
        final badSignature = await adapter.handleEnvelope(tampered);
        expect(badSignature.status, 'rejected:signature');

        final unknown = await createSignedRemoteControlEnvelope(
          keyPair: keys,
          deviceId: 'android-unknown',
          seq: 3,
          nonce: 'nonce-00000003',
          timestamp: now,
          command: 'нажми ок',
        );
        final unauthorized = await adapter.handleEnvelope(unknown);
        expect(unauthorized.status, 'rejected:unauthorized_device');

        final expired = await createSignedRemoteControlEnvelope(
          keyPair: keys,
          deviceId: 'android-1',
          seq: 4,
          nonce: 'nonce-00000004',
          timestamp: now.subtract(const Duration(minutes: 10)),
          command: 'нажми ок',
        );
        final expiredResult = await adapter.handleEnvelope(expired);
        expect(expiredResult.status, 'rejected:expired');

        final staleSeq = await createSignedRemoteControlEnvelope(
          keyPair: keys,
          deviceId: 'android-1',
          seq: 1,
          nonce: 'nonce-00000005',
          timestamp: now,
          command: 'нажми ок',
        );
        final staleResult = await adapter.handleEnvelope(staleSeq);
        expect(staleResult.status, 'rejected:replay_seq');

        final invalidJson = await adapter.handleJson(<String, dynamic>{});
        expect(invalidJson.status, 'rejected:invalid');

        final report = AgentReport(
          commandId: 'r',
          command: 'ок',
          success: true,
          state: VoiceAgentState.idle,
          message: 'ok',
          startedAt: now,
          finishedAt: now,
        );
        final rateTransport = _FakeRemoteTransport();
        final rateAdapter = RemoteControlAdapter(
          authorizedDevicePublicKeys: <String, String>{
            'android-1': publicKeyBase64,
          },
          executor: (envelope) async => report,
          transport: rateTransport,
          clock: () => now,
          config: const VoiceAgentConfig(remoteMaxCommandsPerMinute: 1),
        );
        final rate1 = await rateAdapter.handleEnvelope(
          await createSignedRemoteControlEnvelope(
            keyPair: keys,
            deviceId: 'android-1',
            seq: 1,
            nonce: 'rate-nonce-0001',
            timestamp: now,
            command: 'нажми ок',
          ),
        );
        expect(rate1.ok, isTrue);
        final rate2 = await rateAdapter.handleEnvelope(
          await createSignedRemoteControlEnvelope(
            keyPair: keys,
            deviceId: 'android-1',
            seq: 2,
            nonce: 'rate-nonce-0002',
            timestamp: now,
            command: 'нажми ок',
          ),
        );
        expect(rate2.status, 'rejected:rate_limited');
      },
    );
  });

  group('Адаптеры STT/TTS, wake word и Set-of-Mark', () {
    test(
      'CloudSpeechToTextAdapter Groq (русский текст, отмена, тайм-аут)',
      () async {
        final client = MockClient((request) async {
          expect(request.method, 'POST');
          expect(request.url.host, 'api.groq.com');
          expect(
            request.headers.entries.any(
              (entry) =>
                  entry.key.toLowerCase() == 'authorization' &&
                  entry.value == 'Bearer test-key',
            ),
            isTrue,
          );
          expect(
            request.headers.entries.any(
              (entry) =>
                  entry.key.toLowerCase() == 'content-type' &&
                  entry.value.startsWith('multipart/form-data'),
            ),
            isTrue,
          );
          return http.Response.bytes(
            utf8.encode(
              jsonEncode(<String, String>{'text': 'нажми кнопку ок'}),
            ),
            200,
            headers: <String, String>{
              'content-type': 'application/json; charset=utf-8',
            },
          );
        });
        final adapter = CloudSpeechToTextAdapter(
          provider: CloudSttProvider.groq,
          apiKeyProvider: () async => 'test-key',
          httpClient: client,
        );
        final result = await adapter.transcribe(
          SttRequest(
            audioBytes: Uint8List.fromList(<int>[1, 2, 3, 4]),
            timeout: const Duration(seconds: 1),
          ),
        );
        expect(result.text, 'нажми кнопку ок');
        expect(result.offline, isFalse);
        expect(result.engine, 'cloud-groq');

        final started = Completer<void>();
        final response = Completer<http.Response>();
        final cancellingAdapter = CloudSpeechToTextAdapter(
          provider: CloudSttProvider.groq,
          apiKeyProvider: () async => 'test-key',
          httpClient: MockClient((request) {
            if (!started.isCompleted) {
              started.complete();
            }
            return response.future;
          }),
        );
        final pending = cancellingAdapter.transcribe(
          SttRequest(
            audioBytes: Uint8List.fromList(<int>[1, 2, 3]),
            timeout: const Duration(seconds: 2),
          ),
        );
        await started.future;
        await cancellingAdapter.cancel();
        response.complete(http.Response('{"text":"x"}', 200));
        await expectLater(pending, throwsA(isA<SttCancelledException>()));

        final hanging = CloudSpeechToTextAdapter(
          provider: CloudSttProvider.groq,
          apiKeyProvider: () async => 'test-key',
          httpClient: MockClient(
            (request) => Completer<http.Response>().future,
          ),
        );
        await expectLater(
          hanging.transcribe(
            SttRequest(
              audioBytes: Uint8List.fromList(<int>[1, 2, 3]),
              timeout: const Duration(milliseconds: 40),
            ),
          ),
          throwsA(isA<SttTimeoutException>()),
        );
      },
    );

    test('Gemini STT и FallbackSpeechToTextAdapter', () async {
      final gemini = CloudSpeechToTextAdapter(
        provider: CloudSttProvider.gemini,
        apiKeyProvider: () async => 'gemini-key',
        httpClient: MockClient((request) async {
          expect(request.url.queryParameters['key'], 'gemini-key');
          return http.Response.bytes(
            utf8.encode(
              jsonEncode(<String, dynamic>{
                'candidates': <dynamic>[
                  <String, dynamic>{
                    'content': <String, dynamic>{
                      'parts': <dynamic>[
                        <String, dynamic>{'text': 'открой папку'},
                      ],
                    },
                  },
                ],
              }),
            ),
            200,
          );
        }),
      );
      final result = await gemini.transcribe(
        SttRequest(audioBytes: Uint8List.fromList(<int>[9, 8, 7])),
      );
      expect(result.text, 'открой папку');

      final failing = _FakeStt()..error = const SttException('сеть недоступна');
      final fallback = _FakeStt()..text = 'офлайн команда';
      final cascade = FallbackSpeechToTextAdapter(
        primary: failing,
        fallback: fallback,
      );
      final fallbackResult = await cascade.transcribe(
        SttRequest(audioBytes: Uint8List.fromList(<int>[1])),
      );
      expect(fallbackResult.text, 'офлайн команда');
      await cascade.cancel();
      expect(failing.cancelCount, greaterThanOrEqualTo(1));
      expect(fallback.cancelCount, greaterThanOrEqualTo(1));
    });

    test('OpenWakeWordDetector контракт и wake word в агенте', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      const channel = MethodChannel('test/wakeword');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async => null);
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });
      final events = StreamController<dynamic>.broadcast();
      addTearDown(events.close);
      final detector = OpenWakeWordDetector(
        methodChannel: channel,
        eventStream: events.stream,
        modelPath: 'hey.onnx',
      );
      addTearDown(detector.dispose);
      await detector.start();
      expect(detector.isRunning, isTrue);
      final detected = detector.detections.first;
      events.add(<String, dynamic>{'word': 'hey computer'});
      expect(await detected, 'hey computer');
      await detector.stop();
      expect(detector.isRunning, isFalse);

      final fakeWake = _FakeWakeWord();
      addTearDown(fakeWake.dispose);
      final fixture = _AgentFixture(wakeWordDetector: fakeWake);
      addTearDown(fixture.dispose);
      fixture.remoteVlm!.responseText = _clickMarkPlan();
      await fixture.agent.startWakeWord();
      fakeWake.emit('компьютер');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(fixture.agent.state, VoiceAgentState.listening);
      final report = await fixture.agent.stopPushToTalk();
      expect(report, isNotNull);
      expect(report!.success, isTrue);
      await fixture.agent.stopWakeWord();
    });

    test('Set-of-Mark: DPI/мультимонитор, метки и выбор координат', () {
      final frame = CapturedFrame(
        monitorId: 'm2',
        imageBytes: Uint8List.fromList(utf8.encode('IMG')),
        width: 2880,
        height: 1620,
        screenRect: const ScreenRect(
          left: 1920,
          top: 0,
          width: 1920,
          height: 1080,
        ),
        scaleFactor: 1.5,
        capturedAt: DateTime.utc(2026),
      );
      const node = UiNode(
        id: 'n1',
        name: 'Сохранить',
        controlType: 'Button',
        bounds: ScreenRect(left: 2020, top: 200, width: 100, height: 50),
        automationId: 'saveBtn',
        monitorId: 'm2',
      );
      const builder = SetOfMarkBuilder();
      final marks = builder.build(
        frame: frame,
        nodes: const <UiNode>[node],
        gridRows: 2,
        gridCols: 2,
      );
      final first = marks.byIndex(1);
      expect(first, isNotNull);
      expect(first!.uiNodeId, 'n1');
      expect(first.imageRect.left, closeTo(150, 0.001));
      expect(first.imageRect.top, closeTo(300, 0.001));
      expect(first.imageRect.width, closeTo(150, 0.001));
      expect(first.imageRect.height, closeTo(75, 0.001));
      expect(marks.byLabel('g1_1')?.isGridCell, isTrue);
      final resolved = builder.resolveImagePixel(frame, 150, 300);
      expect(resolved.x, closeTo(2020, 0.001));
      expect(resolved.y, closeTo(200, 0.001));
      expect(builder.selectMark(marks, label: '1')?.index, 1);
      expect(
        builder.selectMark(marks, imageX: 160, imageY: 310)?.uiNodeId,
        'n1',
      );
      final pixel = frame.globalToImagePixel(2020, 200);
      expect(pixel.x, closeTo(150, 0.001));
      expect(pixel.y, closeTo(300, 0.001));
    });

    test('SystemCommandPolicy: белый список и защита от инъекций', () async {
      final request = SystemCommandPolicy.parse(
        'open_folder:C:\\Users\\Public\\Documents',
      );
      expect(request.kind, SystemCommandKind.openFolder);
      expect(request.argument, 'C:\\Users\\Public\\Documents');
      expect(
        SystemCommandPolicy.parse('volume_up').kind,
        SystemCommandKind.volumeUp,
      );
      expect(SystemCommandPolicy.parse('sleep_timer:30').minutes, 30);
      expect(
        SystemCommandPolicy.parse('hibernate_timer:15').kind,
        SystemCommandKind.hibernateTimer,
      );

      expect(
        () => SystemCommandPolicy.parse('open_folder:C:\\Temp & calc'),
        throwsA(isA<SystemCommandRejectedException>()),
      );
      expect(
        () => SystemCommandPolicy.parse('open_folder:C:\\Temp\\..\\Windows'),
        throwsA(isA<SystemCommandRejectedException>()),
      );
      expect(
        () => SystemCommandPolicy.parse('open_folder:relative\\path'),
        throwsA(isA<SystemCommandRejectedException>()),
      );
      expect(
        () => SystemCommandPolicy.parse('lock:extra'),
        throwsA(isA<SystemCommandRejectedException>()),
      );
      expect(
        () => SystemCommandPolicy.parse('cmd:/c calc'),
        throwsA(isA<SystemCommandRejectedException>()),
      );
      expect(
        () => SystemCommandPolicy.validateProgram('cmd.exe', const <String>[]),
        throwsA(isA<SystemCommandRejectedException>()),
      );
      expect(
        () => SystemCommandPolicy.validateProgram('calc.exe', const <String>[
          'line1\nline2',
        ]),
        throwsA(isA<SystemCommandRejectedException>()),
      );

      final bridge = _FakeBridge();
      final executor = SystemCommandExecutor(bridge: bridge);
      await executor.execute(SystemCommandPolicy.parse('volume_up'));
      await executor.execute(SystemCommandPolicy.parse('volume_mute'));
      await executor.execute(SystemCommandPolicy.parse('volume_mute'));
      await executor.execute(SystemCommandPolicy.parse('lock'));
      await executor.execute(SystemCommandPolicy.parse('sleep_timer:45'));
      await executor.launchProgram(
        'C:\\Windows\\System32\\notepad.exe',
        const <String>['a.txt'],
      );
      expect(bridge.calls, <String>[
        'changeVolume:10',
        'setMute:true',
        'setMute:false',
        'lock',
        'power:false:45',
        'launch:C:\\Windows\\System32\\notepad.exe:a.txt',
      ]);
      await expectLater(
        executor.launchProgram('cmd.exe', const <String>[]),
        throwsA(isA<SystemCommandRejectedException>()),
      );
    });
  });
}
