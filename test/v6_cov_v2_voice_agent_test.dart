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

final _t0 = DateTime.utc(2026, 1, 1, 12);

CapturedFrame _frame({
  String mime = 'image/png',
  Uint8List? bytes,
  int width = 10,
  int height = 10,
  int screenWidth = 100,
  int screenHeight = 100,
}) {
  return CapturedFrame(
    monitorId: 'm1',
    imageBytes: bytes ?? Uint8List.fromList(<int>[1, 2, 3, 4]),
    width: width,
    height: height,
    screenRect: ScreenRect(
      left: 0,
      top: 0,
      width: screenWidth.toDouble(),
      height: screenHeight.toDouble(),
    ),
    scaleFactor: 1,
    capturedAt: _t0,
    mimeType: mime,
  );
}

class _FakeRecorder implements AudioRecorderAdapter {
  Uint8List audio = Uint8List.fromList(<int>[1, 2, 3]);
  bool recording = false;
  Object? startError;
  Object? stopError;
  int cancelCount = 0;

  @override
  bool get isRecording => recording;

  @override
  Future<void> start() async {
    if (startError != null) {
      throw startError!;
    }
    recording = true;
  }

  @override
  Future<Uint8List> stop() async {
    recording = false;
    if (stopError != null) {
      throw stopError!;
    }
    return audio;
  }

  @override
  Future<void> cancel() async {
    cancelCount++;
    recording = false;
  }
}

class _FakeStt implements SpeechToTextAdapter {
  String text = 'нажми ок';
  Object? error;
  int cancelCount = 0;

  @override
  String get engineId => 'fake-stt';

  @override
  bool get isOffline => true;

  @override
  Future<SttResult> transcribe(SttRequest request) async {
    if (error != null) {
      throw error!;
    }
    return SttResult(text: text, engine: engineId, offline: true, latencyMs: 1);
  }

  @override
  Future<void> cancel() async {
    cancelCount++;
  }
}

class _FakeTts implements TtsAdapter {
  final List<String> spoken = <String>[];
  int stopCount = 0;
  Object? error;

  @override
  String get engineId => 'fake-tts';

  @override
  Future<TtsResult> speak(
    String text, {
    TtsOptions options = const TtsOptions(),
  }) async {
    spoken.add(text);
    if (error != null) {
      throw error!;
    }
    return TtsResult(text: text, engine: engineId, latencyMs: 1, spoken: true);
  }

  @override
  Future<void> stop() async {
    stopCount++;
  }
}

class _FakeCapture implements ScreenCaptureAdapter {
  List<MonitorInfo> monitors = const <MonitorInfo>[
    MonitorInfo(
      id: 'm1',
      name: 'Main',
      bounds: ScreenRect(left: 0, top: 0, width: 100, height: 100),
      scaleFactor: 1,
      isPrimary: true,
    ),
  ];
  Object? listError;
  Object? captureError;
  CapturedFrame? frame;

  @override
  Future<List<MonitorInfo>> listMonitors() async {
    if (listError != null) {
      throw listError!;
    }
    return monitors;
  }

  @override
  Future<CapturedFrame> capture(MonitorInfo monitor) async {
    if (captureError != null) {
      throw captureError!;
    }
    return frame ?? _frame();
  }
}

class _FakeUia implements UiaTreeAdapter {
  List<UiNode> nodes = const <UiNode>[];
  Object? error;

  @override
  Future<List<UiNode>> fetchTree({
    String? windowTitle,
    int maxDepth = 6,
    int maxNodes = 200,
  }) async {
    if (error != null) {
      throw error!;
    }
    return nodes;
  }
}

class _FakeWindow implements WindowInfoProvider {
  WindowInfo window = const WindowInfo(processName: 'notepad.exe', title: 'W');
  Object? error;

  @override
  Future<WindowInfo> foregroundWindow() async {
    if (error != null) {
      throw error!;
    }
    return window;
  }
}

class _FakeInput implements InputExecutor {
  final List<String> events = <String>[];
  int emergency = 0;
  int disposed = 0;
  bool failClick = false;

  @override
  Future<void> moveMouse(double x, double y) async => events.add('move:$x:$y');

  @override
  Future<void> click(
    double x,
    double y, {
    MouseButton button = MouseButton.left,
    int count = 1,
  }) async {
    if (failClick) {
      throw StateError('click failed');
    }
    events.add('click:${button.name}:$count:$x:$y');
  }

  @override
  Future<void> doubleClick(double x, double y) async => events.add('dbl:$x:$y');

  @override
  Future<void> scroll(double dx, double dy) async =>
      events.add('scroll:$dx:$dy');

  @override
  Future<void> typeText(String text) async => events.add('type:$text');

  @override
  Future<void> pressHotkey(List<String> keys) async =>
      events.add('hotkey:${keys.join('+')}');

  @override
  Future<void> focusWindow(String titleOrProcess) async =>
      events.add('focus:$titleOrProcess');

  @override
  Future<void> emergencyStop() async => emergency++;

  @override
  Future<void> dispose() async => disposed++;
}

class _FakeBridge implements SystemControlBridge {
  final List<String> calls = <String>[];
  Object? error;
  Object? launchError;

  @override
  Future<void> openFolder(String path) async {
    if (error != null) throw error!;
    calls.add('open:$path');
  }

  @override
  Future<void> changeVolume(int deltaPercent) async {
    if (error != null) throw error!;
    calls.add('vol:$deltaPercent');
  }

  @override
  Future<void> setMute(bool muted) async {
    if (error != null) throw error!;
    calls.add('mute:$muted');
  }

  @override
  Future<void> schedulePowerAction({
    required bool hibernate,
    required int minutes,
  }) async {
    if (error != null) throw error!;
    calls.add('power:$hibernate:$minutes');
  }

  @override
  Future<void> lockWorkstation() async {
    if (error != null) throw error!;
    calls.add('lock');
  }

  @override
  Future<void> launchProgram(String program, List<String> arguments) async {
    if (launchError != null) throw launchError!;
    calls.add('launch:$program:${arguments.join(',')}');
  }
}

class _FakeVlm implements ScreenVlmAdapter {
  _FakeVlm({required this.isLocal});

  @override
  final bool isLocal;
  String text = '{"summary":"ok","actions":[]}';
  Object? error;
  final List<VlmRequest> requests = <VlmRequest>[];

  @override
  String get modelId => 'vlm-model';

  @override
  Future<VlmResponse> analyze(VlmRequest request) async {
    requests.add(request);
    if (error != null) {
      throw error!;
    }
    return VlmResponse(
      text: text,
      model: modelId,
      local: isLocal,
      latencyMs: 1,
    );
  }
}

class _FakeVad implements SileroVad {
  List<VadSegment> segments = const <VadSegment>[];
  Object? error;

  @override
  Future<List<VadSegment>> detect(
    Uint8List pcm16, {
    int sampleRate = 16000,
  }) async {
    if (error != null) {
      throw error!;
    }
    return segments;
  }
}

class _FakeSink implements TtsAudioSink {
  final List<Uint8List> played = <Uint8List>[];
  int stops = 0;
  Object? error;

  @override
  Future<void> playWav(Uint8List wavBytes) async {
    if (error != null) throw error!;
    played.add(wavBytes);
  }

  @override
  Future<void> stop() async {
    stops++;
    if (error != null) throw error!;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Voice v6: исключения и платформенные адаптеры', () {
    test('toString исключений и аудио/ wake word / VAD', () async {
      expect(const VoiceAgentException('a').toString(), contains('a'));
      expect(const SttException('a').toString(), contains('a'));
      expect(const SttCancelledException().message, contains('отменено'));
      expect(const TtsException('a').toString(), contains('a'));
      expect(const ScreenCaptureException('a').toString(), contains('a'));
      expect(const VlmException('a').toString(), contains('a'));
      expect(const InputExecutionException('a').toString(), contains('a'));
      expect(
        const SystemCommandRejectedException('a').toString(),
        contains('a'),
      );
      expect(const SystemCommandException('a').toString(), contains('a'));
      expect(
        const RemoteControlRejectedException('st', 'msg').toString(),
        contains('st'),
      );

      const audioChannel = MethodChannel('lan_sync/v6_audio');
      const wakeChannel = MethodChannel('lan_sync/v6_wake');
      const vadChannel = MethodChannel('lan_sync/v6_vad');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(audioChannel, (call) async {
        if (call.method == 'stopRecording') {
          return null;
        }
        return null;
      });
      messenger.setMockMethodCallHandler(wakeChannel, (call) async => null);
      var vadMode = 'missing';
      messenger.setMockMethodCallHandler(vadChannel, (call) async {
        if (vadMode == 'platform') {
          throw PlatformException(code: 'E', message: 'vad');
        }
        return <dynamic>[
          'bad',
          <String, dynamic>{'startMs': '0', 'endMs': 100},
          <String, dynamic>{'startMs': 5, 'endMs': 5},
          <String, dynamic>{'startMs': 10, 'endMs': 20},
        ];
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(audioChannel, null);
        messenger.setMockMethodCallHandler(wakeChannel, null);
        messenger.setMockMethodCallHandler(vadChannel, null);
      });

      final recorder = MethodChannelAudioRecorderAdapter(
        channel: audioChannel,
        sampleRate: 8000,
        channels: 2,
      );
      await recorder.start();
      expect(recorder.isRecording, isTrue);
      expect(await recorder.stop(), isEmpty);
      expect(recorder.isRecording, isFalse);
      await recorder.cancel();
      await recorder.cancel();

      messenger.setMockMethodCallHandler(
        audioChannel,
        (call) async => throw PlatformException(code: 'DENIED', message: 'mic'),
      );
      await expectLater(
        recorder.start(),
        throwsA(
          isA<VoiceAgentException>().having(
            (e) => e.message,
            'message',
            contains('mic'),
          ),
        ),
      );
      await expectLater(recorder.stop(), throwsA(isA<VoiceAgentException>()));

      final wakeEvents = StreamController<dynamic>.broadcast();
      addTearDown(wakeEvents.close);
      final wake = OpenWakeWordDetector(
        methodChannel: wakeChannel,
        eventStream: wakeEvents.stream,
      );
      final detected = <String>[];
      final wakeSub = wake.detections.listen(detected.add);
      addTearDown(wakeSub.cancel);
      await wake.start();
      wakeEvents.add('');
      wakeEvents.add(<String, dynamic>{'model': 'computer'});
      wakeEvents.add(<String, dynamic>{'word': ''});
      wakeEvents.add(<String, dynamic>{'word': 'hey_jarvis'});
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(detected, <String>['computer', 'hey_jarvis']);
      await wake.stop();
      await wake.dispose();
      messenger.setMockMethodCallHandler(
        wakeChannel,
        (call) async => throw PlatformException(code: 'E', message: 'wake'),
      );
      await expectLater(wake.start(), throwsA(isA<VoiceAgentException>()));
      await wake.dispose();
      await expectLater(
        OpenWakeWordDetector(
          methodChannel: const MethodChannel('lan_sync/v6_missing_wake'),
          eventStream: wakeEvents.stream,
        ).start(),
        throwsA(isA<VoiceAgentException>()),
      );
      messenger.setMockMethodCallHandler(wakeChannel, null);

      final vad = SileroOnnxVad(channel: vadChannel);
      vadMode = 'list';
      final segments = await vad.detect(Uint8List(320));
      expect(segments, hasLength(2));
      expect(segments.first.startMs, 0);
      expect(segments.last.endMs, 20);
      vadMode = 'platform';
      expect(await vad.detect(Uint8List(320)), isEmpty);
      final missingVad = SileroOnnxVad(
        channel: const MethodChannel('lan_sync/v6_missing_vad'),
      );
      final fallback = await missingVad.detect(Uint8List(320));
      expect(fallback.single.endMs, 10);
      messenger.setMockMethodCallHandler(vadChannel, null);
    });

    test('CloudSpeechToTextAdapter: Groq/Gemini, ошибки, таймаут и отмена', () async {
      var groqMode = 'ok';
      final groq = CloudSpeechToTextAdapter(
        provider: CloudSttProvider.groq,
        apiKeyProvider: () async => 'key',
        httpClient: MockClient((request) async {
          expect(request.headers['authorization'], 'Bearer key');
          expect(
            utf8.decode(request.bodyBytes, allowMalformed: true),
            contains('name="language"'),
          );
          if (groqMode == 'error') {
            return http.Response('err', 500);
          }
          if (groqMode == 'nonmap') {
            return http.Response('[1]', 200);
          }
          return http.Response.bytes(utf8.encode('{"text":" привет "}'), 200);
        }),
      );
      final request = SttRequest(
        audioBytes: Uint8List.fromList(<int>[1, 2, 3]),
      );
      expect(groq.engineId, 'cloud-groq');
      expect(groq.isOffline, isFalse);
      expect(groq.now(), isA<DateTime>());
      await expectLater(
        groq.transcribe(SttRequest(audioBytes: Uint8List(0))),
        throwsA(isA<SttException>()),
      );
      expect((await groq.transcribe(request)).text, 'привет');
      groqMode = 'error';
      await expectLater(groq.transcribe(request), throwsA(isA<SttException>()));
      groqMode = 'nonmap';
      await expectLater(groq.transcribe(request), throwsA(isA<SttException>()));

      final noKey = CloudSpeechToTextAdapter(
        provider: CloudSttProvider.groq,
        apiKeyProvider: () async => null,
      );
      await expectLater(
        noKey.transcribe(request),
        throwsA(isA<SttException>()),
      );

      // Таймаут Groq.
      final timeoutGroq = CloudSpeechToTextAdapter(
        provider: CloudSttProvider.groq,
        apiKeyProvider: () async => 'k',
        httpClient: MockClient((_) async {
          await Future<void>.delayed(const Duration(milliseconds: 200));
          return http.Response('{"text":"late"}', 200);
        }),
      );
      await expectLater(
        timeoutGroq.transcribe(
          SttRequest(
            audioBytes: Uint8List.fromList(<int>[1]),
            timeout: Duration(milliseconds: 30),
          ),
        ),
        throwsA(isA<SttTimeoutException>()),
      );

      // Отмена во время запроса.
      final gate = Completer<http.Response>();
      final cancelling = CloudSpeechToTextAdapter(
        provider: CloudSttProvider.groq,
        apiKeyProvider: () async => 'k',
        httpClient: MockClient((_) => gate.future),
      );
      final future = cancelling.transcribe(request);
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await cancelling.cancel();
      gate.complete(http.Response('{"text":"x"}', 200));
      await expectLater(future, throwsA(isA<SttCancelledException>()));

      // Gemini.
      var geminiMode = 'ok';
      final gemini = CloudSpeechToTextAdapter(
        provider: CloudSttProvider.gemini,
        apiKeyProvider: () async => 'gkey',
        geminiEndpoint: 'https://example.test/models',
        httpClient: MockClient((request) async {
          expect(request.url.queryParameters['key'], 'gkey');
          if (geminiMode == 'error') {
            return http.Response('err', 502);
          }
          if (geminiMode == 'nonmap') {
            return http.Response('[]', 200);
          }
          if (geminiMode == 'empty') {
            return http.Response('{"candidates":[]}', 200);
          }
          if (geminiMode == 'nocontent') {
            return http.Response(
              '{"candidates":[{"content":"bad"},{"content":{"parts":"bad"}}]}',
              200,
            );
          }
          return http.Response.bytes(
            utf8.encode(
              jsonEncode(<String, dynamic>{
                'candidates': <dynamic>[
                  <String, dynamic>{
                    'content': <String, dynamic>{
                      'parts': <dynamic>[
                        <String, dynamic>{'text': 'Ответ '},
                        <String, dynamic>{'text': 5},
                        <String, dynamic>{'text': 'модели'},
                      ],
                    },
                  },
                ],
              }),
            ),
            200,
            headers: const <String, String>{'content-type': 'application/json'},
          );
        }),
      );
      expect((await gemini.transcribe(request)).text, 'Ответ модели');
      geminiMode = 'error';
      await expectLater(
        gemini.transcribe(request),
        throwsA(isA<SttException>()),
      );
      geminiMode = 'nonmap';
      await expectLater(
        gemini.transcribe(request),
        throwsA(isA<SttException>()),
      );
      geminiMode = 'empty';
      expect((await gemini.transcribe(request)).text, isEmpty);
      geminiMode = 'nocontent';
      expect((await gemini.transcribe(request)).text, isEmpty);

      // Исключение сети в Groq → SttException.
      final network = CloudSpeechToTextAdapter(
        provider: CloudSttProvider.groq,
        apiKeyProvider: () async => 'k',
        httpClient: MockClient((_) async => throw StateError('net')),
      );
      await expectLater(
        network.transcribe(request),
        throwsA(isA<SttException>()),
      );
    });

    test('LocalWhisper, Fallback STT и TTS адаптеры', () async {
      final vad = _FakeVad();
      final local = LocalWhisperSttAdapter(
        executablePath: 'missing_v6_stt',
        modelPath: 'm',
        vad: vad,
        clock: () => _t0,
      );
      expect(local.engineId, 'whisper-rs');
      expect(local.isOffline, isTrue);
      expect(local.now(), _t0);
      await expectLater(
        local.transcribe(SttRequest(audioBytes: Uint8List(0))),
        throwsA(isA<SttException>()),
      );
      final emptyResult = await local.transcribe(
        SttRequest(audioBytes: Uint8List.fromList(<int>[1])),
      );
      expect(emptyResult.text, isEmpty);
      expect(emptyResult.offline, isTrue);
      vad.segments = <VadSegment>[const VadSegment(startMs: 0, endMs: 100)];
      await expectLater(
        local.transcribe(SttRequest(audioBytes: Uint8List.fromList(<int>[1]))),
        throwsA(isA<SttException>()),
      );
      await local.cancel();
      vad.error = StateError('vad fail');
      await expectLater(
        local.transcribe(SttRequest(audioBytes: Uint8List.fromList(<int>[1]))),
        throwsA(isA<SttException>()),
      );

      final primary = _FakeStt();
      final fallback = _FallbackStt();
      final cascade = FallbackSpeechToTextAdapter(
        primary: primary,
        fallback: fallback,
      );
      expect(cascade.engineId, 'fake-stt+fallback');
      expect(cascade.isOffline, isTrue);
      expect(
        (await cascade.transcribe(
          SttRequest(audioBytes: Uint8List.fromList(<int>[1])),
        )).text,
        'нажми ок',
      );
      primary.error = const SttCancelledException();
      await expectLater(
        cascade.transcribe(
          SttRequest(audioBytes: Uint8List.fromList(<int>[1])),
        ),
        throwsA(isA<SttCancelledException>()),
      );
      primary.error = const SttException('primary');
      fallback.text = 'fallback';
      expect(
        (await cascade.transcribe(
          SttRequest(audioBytes: Uint8List.fromList(<int>[1])),
        )).text,
        'fallback',
      );
      fallback.error = const SttCancelledException();
      await expectLater(
        cascade.transcribe(
          SttRequest(audioBytes: Uint8List.fromList(<int>[1])),
        ),
        throwsA(isA<SttCancelledException>()),
      );
      fallback.error = const SttException('fallback');
      await expectLater(
        cascade.transcribe(
          SttRequest(audioBytes: Uint8List.fromList(<int>[1])),
        ),
        throwsA(
          isA<SttException>().having(
            (e) => e.message,
            'message',
            contains('primary'),
          ),
        ),
      );
      primary.error = null;
      await cascade.cancel();
      expect(primary.cancelCount, 1);
      expect(fallback.cancelCount, 1);

      // Piper TTS: пустой текст и отсутствующий бинарник.
      final sink = _FakeSink();
      final piper = PiperTtsAdapter(
        modelPath: 'model.onnx',
        executablePath: 'missing_v6_piper',
        sink: sink,
      );
      expect(piper.engineId, 'piper-onnx');
      final emptyTts = await piper.speak('   ');
      expect(emptyTts.spoken, isFalse);
      await expectLater(piper.speak('привет'), throwsA(isA<TtsException>()));
      await piper.stop();
      expect(sink.stops, 1);

      // WinRT TTS.
      const ttsChannel = MethodChannel('lan_sync/v6_tts');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var mode = 'ok';
      Completer<void>? gate;
      messenger.setMockMethodCallHandler(ttsChannel, (call) async {
        if (call.method == 'stop') {
          return null;
        }
        if (mode == 'error') {
          throw PlatformException(code: 'E', message: 'tts err');
        }
        if (mode == 'timeout') {
          await Future<void>.delayed(const Duration(milliseconds: 200));
          return <String, dynamic>{'cancelled': false};
        }
        if (mode == 'gate') {
          await gate!.future;
          return <String, dynamic>{'cancelled': false};
        }
        return <String, dynamic>{'cancelled': call.arguments['text'] == 'no'};
      });
      addTearDown(() => messenger.setMockMethodCallHandler(ttsChannel, null));
      final winrt = WinRtSpeechSynthesisAdapter(methodChannel: ttsChannel);
      expect(winrt.engineId, 'winrt-sapi-onecore');
      expect((await winrt.speak('да')).spoken, isTrue);
      expect((await winrt.speak('no')).cancelled, isTrue);
      expect((await winrt.speak('   ')).spoken, isFalse);
      mode = 'error';
      await expectLater(winrt.speak('x'), throwsA(isA<TtsException>()));
      mode = 'timeout';
      await expectLater(
        winrt.speak(
          'x',
          options: const TtsOptions(timeout: Duration(milliseconds: 30)),
        ),
        throwsA(isA<TtsException>()),
      );
      mode = 'gate';
      gate = Completer<void>();
      final cancelledFuture = winrt.speak('x');
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await winrt.stop();
      gate.complete();
      expect((await cancelledFuture).cancelled, isTrue);
      await winrt.stop();
      final missingTts = WinRtSpeechSynthesisAdapter(
        methodChannel: const MethodChannel('lan_sync/v6_missing_tts'),
      );
      await expectLater(missingTts.speak('x'), throwsA(isA<TtsException>()));
      await missingTts.stop();
    });

    test('Screen/UIA/Window и VLM адаптеры', () async {
      const xcapChannel = MethodChannel('lan_sync/v6_xcap');
      const uiaChannel = MethodChannel('lan_sync/v6_uia2');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var xcapMode = 'ok';
      messenger.setMockMethodCallHandler(xcapChannel, (call) async {
        if (call.method == 'listMonitors') {
          if (xcapMode == 'platform') {
            throw PlatformException(code: 'E', message: 'xcap');
          }
          return <dynamic>[
            'bad',
            <String, dynamic>{
              'id': 'm1',
              'name': 'M',
              'bounds': <String, dynamic>{
                'left': 0,
                'top': 0,
                'width': 100,
                'height': 100,
              },
              'scaleFactor': 2,
              'isPrimary': true,
            },
          ];
        }
        switch (xcapMode) {
          case 'null':
            return null;
          case 'badbytes':
            return <String, dynamic>{'bytes': 'bad', 'width': 10, 'height': 10};
          case 'emptybytes':
            return <String, dynamic>{
              'bytes': Uint8List(0),
              'width': 10,
              'height': 10,
            };
          case 'big':
            return <String, dynamic>{
              'bytes': Uint8List(10),
              'width': 10,
              'height': 10,
            };
          case 'badsize':
            return <String, dynamic>{
              'bytes': Uint8List.fromList(<int>[1]),
              'width': '0',
              'height': 10,
            };
          case 'platform':
            throw PlatformException(code: 'E', message: 'cap');
          default:
            return <String, dynamic>{
              'bytes': Uint8List.fromList(<int>[1, 2]),
              'width': '10',
              'height': 20,
              'scaleFactor': '1.5',
              'latencyMs': '7',
              'mimeType': 'image/bmp',
            };
        }
      });
      addTearDown(() => messenger.setMockMethodCallHandler(xcapChannel, null));
      final xcap = XcapScreenCaptureAdapter(
        channel: xcapChannel,
        clock: () => _t0,
        maxFrameBytes: 5,
      );
      final monitors = await xcap.listMonitors();
      expect(monitors.single.id, 'm1');
      final frame = await xcap.capture(monitors.single);
      expect(frame.width, 10);
      expect(frame.height, 20);
      expect(frame.scaleFactor, 1.5);
      expect(frame.latencyMs, 7);
      expect(frame.mimeType, 'image/bmp');
      for (final entry in <String, String>{
        'null': 'Пустой',
        'badbytes': 'пуст',
        'emptybytes': 'пуст',
        'big': 'превышает',
        'badsize': 'размер',
        'platform': 'cap',
      }.entries) {
        xcapMode = entry.key;
        await expectLater(
          xcap.capture(monitors.single),
          throwsA(
            isA<ScreenCaptureException>().having(
              (e) => e.message,
              'message',
              entry.key == 'platform' ? contains('cap') : contains(entry.value),
            ),
          ),
          reason: entry.key,
        );
      }
      xcapMode = 'platform';
      await expectLater(
        xcap.listMonitors(),
        throwsA(isA<ScreenCaptureException>()),
      );
      await expectLater(
        XcapScreenCaptureAdapter(
          channel: const MethodChannel('lan_sync/v6_missing_xcap'),
        ).listMonitors(),
        throwsA(isA<ScreenCaptureException>()),
      );
      await expectLater(
        XcapScreenCaptureAdapter(
          channel: const MethodChannel('lan_sync/v6_missing_xcap'),
        ).capture(monitors.single),
        throwsA(isA<ScreenCaptureException>()),
      );
      messenger.setMockMethodCallHandler(xcapChannel, null);

      var uiaMode = 'ok';
      messenger.setMockMethodCallHandler(uiaChannel, (call) async {
        if (call.method == 'fetchTree') {
          if (uiaMode == 'error') {
            throw PlatformException(code: 'E', message: 'uia err');
          }
          return <dynamic>[
            'bad',
            <String, dynamic>{
              'id': 'n1',
              'name': 'OK',
              'controlType': 'Button',
              'bounds': <String, dynamic>{
                'left': 0,
                'top': 0,
                'width': 10,
                'height': 10,
              },
              'passwordFieldFocused': true,
            },
          ];
        }
        if (call.method == 'foregroundWindow') {
          if (uiaMode == 'nullwin') {
            return null;
          }
          if (uiaMode == 'error') {
            throw PlatformException(code: 'E', message: 'win err');
          }
          return <dynamic, dynamic>{
            'process': 'app.exe',
            'title': 'Title',
            'passwordFieldFocused': true,
            'monitorId': 'm1',
          };
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(uiaChannel, null));
      final uia = MethodChannelUiaTreeAdapter(channel: uiaChannel);
      final nodes = await uia.fetchTree(
        windowTitle: 'T',
        maxDepth: 2,
        maxNodes: 3,
      );
      expect(nodes.single.id, 'n1');
      final windowProvider = MethodChannelWindowInfoProvider(
        channel: uiaChannel,
      );
      final win = await windowProvider.foregroundWindow();
      expect(win.processName, 'app.exe');
      expect(win.passwordFieldFocused, isTrue);
      expect(win.monitorId, 'm1');
      uiaMode = 'nullwin';
      expect((await windowProvider.foregroundWindow()).processName, 'unknown');
      uiaMode = 'error';
      await expectLater(uia.fetchTree(), throwsA(isA<VoiceAgentException>()));
      await expectLater(
        windowProvider.foregroundWindow(),
        throwsA(isA<VoiceAgentException>()),
      );
      uiaMode = 'ok';
      await expectLater(
        MethodChannelUiaTreeAdapter(
          channel: const MethodChannel('lan_sync/v6_missing_uia'),
        ).fetchTree(),
        throwsA(isA<VoiceAgentException>()),
      );
      await expectLater(
        MethodChannelWindowInfoProvider(
          channel: const MethodChannel('lan_sync/v6_missing_uia'),
        ).foregroundWindow(),
        throwsA(isA<VoiceAgentException>()),
      );
      messenger.setMockMethodCallHandler(uiaChannel, null);

      // Remote VLM.
      VlmRequest req({
        bool cloud = true,
        CapturedFrame? frame,
        String prompt = 'p',
      }) {
        final f = frame ?? _frame();
        return VlmRequest(
          prompt: prompt,
          frame: f,
          marks: SetOfMarkResult(
            frame: f,
            marks: const <SetOfMark>[],
            rows: 1,
            cols: 1,
          ),
          cloudAllowed: cloud,
          localOnly: false,
        );
      }

      var vlmMode = 'ok';
      final remote = RemoteVlmAdapter(
        provider: CloudVlmProvider.gemini,
        apiKeyProvider: () async => 'key',
        httpClient: MockClient((request) async {
          if (vlmMode == 'error') {
            return http.Response('err', 500);
          }
          if (vlmMode == 'empty') {
            return http.Response('{"candidates":[]}', 200);
          }
          if (vlmMode == 'timeout') {
            await Future<void>.delayed(const Duration(milliseconds: 200));
            return http.Response('{}', 200);
          }
          if (vlmMode == 'throw') {
            throw StateError('net');
          }
          return http.Response(
            jsonEncode(<String, dynamic>{
              'candidates': <dynamic>[
                <String, dynamic>{
                  'content': <String, dynamic>{
                    'parts': <dynamic>[
                      <String, dynamic>{'text': 'remote ok'},
                    ],
                  },
                },
              ],
            }),
            200,
          );
        }),
      );
      expect(remote.modelId, contains('gemini'));
      expect(remote.isLocal, isFalse);
      await expectLater(
        remote.analyze(req(cloud: false)),
        throwsA(isA<VlmPrivacyBlockedException>()),
      );
      expect((await remote.analyze(req())).text, 'remote ok');
      vlmMode = 'error';
      await expectLater(remote.analyze(req()), throwsA(isA<VlmException>()));
      vlmMode = 'empty';
      await expectLater(remote.analyze(req()), throwsA(isA<VlmException>()));
      vlmMode = 'throw';
      await expectLater(remote.analyze(req()), throwsA(isA<VlmException>()));
      vlmMode = 'timeout';
      await expectLater(
        remote.analyze(
          VlmRequest(
            prompt: 'p',
            frame: _frame(),
            marks: SetOfMarkResult(
              frame: _frame(),
              marks: const <SetOfMark>[],
              rows: 1,
              cols: 1,
            ),
            cloudAllowed: true,
            localOnly: false,
            timeout: const Duration(milliseconds: 30),
          ),
        ),
        throwsA(isA<VlmException>()),
      );
      final noKey = RemoteVlmAdapter(
        provider: CloudVlmProvider.openRouter,
        apiKeyProvider: () async => null,
      );
      await expectLater(noKey.analyze(req()), throwsA(isA<VlmException>()));

      var orMode = 'ok';
      final openRouter = RemoteVlmAdapter(
        provider: CloudVlmProvider.openRouter,
        apiKeyProvider: () async => 'k',
        httpClient: MockClient((request) async {
          if (orMode == 'error') {
            return http.Response('err', 429);
          }
          if (orMode == 'empty') {
            return http.Response('{"choices":[]}', 200);
          }
          return http.Response(
            jsonEncode(<String, dynamic>{
              'choices': <dynamic>[
                <String, dynamic>{
                  'message': <String, dynamic>{
                    'content': <dynamic>[
                      <String, dynamic>{'text': 'part1 '},
                      <String, dynamic>{'text': 'part2'},
                    ],
                  },
                },
              ],
            }),
            200,
          );
        }),
      );
      expect((await openRouter.analyze(req())).text, 'part1 part2');
      orMode = 'error';
      await expectLater(
        openRouter.analyze(req()),
        throwsA(isA<VlmException>()),
      );
      orMode = 'empty';
      await expectLater(
        openRouter.analyze(req()),
        throwsA(isA<VlmException>()),
      );

      // Local VLM.
      var localMode = 'ok';
      String? localAuth;
      final local = LocalVlmAdapter(
        baseUrl: 'http://127.0.0.1:9/v1/',
        apiKey: 'k',
        httpClient: MockClient((request) async {
          localAuth = request.headers['authorization'];
          if (localMode == 'error') {
            return http.Response('err', 500);
          }
          if (localMode == 'empty') {
            return http.Response(
              '{"choices":[{"message":{"content":[]}}]}',
              200,
            );
          }
          if (localMode == 'timeout') {
            await Future<void>.delayed(const Duration(milliseconds: 200));
            return http.Response('{}', 200);
          }
          return http.Response(
            jsonEncode(<String, dynamic>{
              'choices': <dynamic>[
                <String, dynamic>{
                  'message': <String, dynamic>{'content': 'local ok'},
                },
              ],
            }),
            200,
          );
        }),
      );
      expect(local.isLocal, isTrue);
      expect(local.modelId, isNotEmpty);
      expect((await local.analyze(req())).text, 'local ok');
      expect(localAuth, 'Bearer k');
      // Валидный RGBA-кадр кодируется в PNG.
      final rgba = _frame(
        mime: 'image/rgba',
        bytes: Uint8List.fromList(List<int>.filled(16, 100)),
        width: 2,
        height: 2,
      );
      expect((await local.analyze(req(frame: rgba))).text, 'local ok');
      await expectLater(
        local.analyze(
          req(
            frame: _frame(
              mime: 'image/rgba',
              bytes: Uint8List.fromList(<int>[1]),
              width: 2,
              height: 2,
            ),
          ),
        ),
        throwsA(isA<VlmException>()),
      );
      localMode = 'error';
      await expectLater(local.analyze(req()), throwsA(isA<VlmException>()));
      localMode = 'empty';
      await expectLater(local.analyze(req()), throwsA(isA<VlmException>()));
      localMode = 'timeout';
      final slowReq = VlmRequest(
        prompt: 'p',
        frame: _frame(),
        marks: SetOfMarkResult(
          frame: _frame(),
          marks: const <SetOfMark>[],
          rows: 1,
          cols: 1,
        ),
        cloudAllowed: true,
        localOnly: false,
        timeout: const Duration(milliseconds: 30),
      );
      await expectLater(local.analyze(slowReq), throwsA(isA<VlmException>()));
    });
  });

  group('Voice v6: команды, подтверждения, Set-of-Mark, план и remote', () {
    test('Enigo, SystemCommandPolicy и Executor', () async {
      const inputChannel = MethodChannel('lan_sync/v6_enigo');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(inputChannel, (call) async {
        calls.add(call);
        if (call.arguments is Map && call.arguments['x'] == 99) {
          throw PlatformException(code: 'E', message: 'input boom');
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(inputChannel, null));
      final enigo = EnigoInputExecutor(channel: inputChannel);
      await enigo.moveMouse(1, 2);
      await enigo.click(3, 4, count: 0);
      await enigo.doubleClick(5, 6);
      await enigo.scroll(1, -1);
      await enigo.typeText('текст');
      await enigo.pressHotkey(<String>['ctrl', 'c']);
      await enigo.focusWindow('W');
      await enigo.emergencyStop();
      await enigo.dispose();
      expect(
        calls.where((c) => c.method == 'click').first.arguments['count'],
        1,
      );
      await expectLater(
        enigo.moveMouse(99, 2),
        throwsA(
          isA<InputExecutionException>().having(
            (e) => e.message,
            'message',
            contains('moveMouse'),
          ),
        ),
      );
      final missingEnigo = EnigoInputExecutor(
        channel: const MethodChannel('lan_sync/v6_missing_enigo'),
      );
      await expectLater(
        missingEnigo.typeText('x'),
        throwsA(isA<InputExecutionException>()),
      );
      await missingEnigo.emergencyStop();
      await missingEnigo.dispose();
      messenger.setMockMethodCallHandler(inputChannel, null);

      // Policy.
      expect(
        () => SystemCommandPolicy.parse('  '),
        throwsA(isA<SystemCommandRejectedException>()),
      );
      expect(
        () => SystemCommandPolicy.parse('x' * 321),
        throwsA(isA<SystemCommandRejectedException>()),
      );
      expect(
        () => SystemCommandPolicy.parse('open_folder:C:/x & calc'),
        throwsA(isA<SystemCommandRejectedException>()),
      );
      expect(SystemCommandPolicy.parse('volume-up').canonical, 'volume_up');
      expect(
        SystemCommandPolicy.parse('folder:C:\\Docs').canonical,
        'open_folder:C:\\Docs',
      );
      expect(
        SystemCommandPolicy.parse('sleep-timer:30').canonical,
        'sleep_timer:30',
      );
      expect(
        SystemCommandPolicy.parse('hibernate_timer: 60').canonical,
        'hibernate_timer:60',
      );
      expect(SystemCommandPolicy.parse('lock_workstation').canonical, 'lock');
      expect(
        SystemCommandPolicy.parse('volume_down').kind,
        SystemCommandKind.volumeDown,
      );
      expect(
        SystemCommandPolicy.parse('volume_mute').kind,
        SystemCommandKind.volumeMute,
      );
      for (final raw in <String>[
        'volume_up:1',
        'volume_down:1',
        'volume_mute:1',
        'lock:1',
        'lock_workstation:1',
        'unknown',
        'sleep_timer:0',
        'sleep_timer:1441',
        'sleep_timer:abc',
        'hibernate_timer:0',
        'open_folder:',
        'open_folder:relative/path',
        'open_folder:C:/a/../b',
        'open_folder:C:/${'x' * 300}',
        'open_folder:C:/a|b',
      ]) {
        expect(
          () => SystemCommandPolicy.parse(raw),
          throwsA(isA<SystemCommandRejectedException>()),
          reason: raw,
        );
      }
      SystemCommandPolicy.validateProgram(
        'C:\\Windows\\System32\\notepad.exe',
        <String>['a.txt'],
      );
      for (final args in <(String, List<String>)>[
        ('', <String>[]),
        ('bad.exe', <String>[]),
        ('notepad.exe..', <String>[]),
        ('notepad.exe & calc', <String>[]),
        ('notepad.exe', List<String>.filled(17, 'x')),
        ('notepad.exe', <String>['a\nb']),
        ('notepad.exe', <String>['x' * 300]),
      ]) {
        expect(
          () => SystemCommandPolicy.validateProgram(args.$1, args.$2),
          throwsA(isA<SystemCommandRejectedException>()),
          reason: args.$1,
        );
      }
      // Executor.
      final bridge = _FakeBridge();
      final executor = SystemCommandExecutor(
        bridge: bridge,
        allowedPrograms: const <String>{'notepad.exe'},
      );
      for (final raw in <String>[
        'open_folder:C:/Docs',
        'volume_up',
        'volume_down',
        'volume_mute',
        'volume_mute',
        'sleep_timer:10',
        'hibernate_timer:20',
        'lock',
      ]) {
        await executor.execute(SystemCommandPolicy.parse(raw));
      }
      await executor.launchProgram('notepad.exe', <String>['a.txt']);
      expect(
        bridge.calls,
        containsAll(<String>[
          'open:C:/Docs',
          'vol:10',
          'vol:-10',
          'mute:true',
          'mute:false',
          'power:false:10',
          'power:true:20',
          'lock',
          'launch:notepad.exe:a.txt',
        ]),
      );
      await expectLater(
        executor.launchProgram('calc.exe', <String>[]),
        throwsA(isA<SystemCommandRejectedException>()),
      );
      bridge.error = StateError('bridge fail');
      await expectLater(
        executor.execute(SystemCommandPolicy.parse('lock')),
        throwsA(isA<SystemCommandException>()),
      );
      bridge.error = const SystemCommandException('native');
      await expectLater(
        executor.execute(SystemCommandPolicy.parse('lock')),
        throwsA(isA<SystemCommandException>()),
      );
      bridge.error = null;
      bridge.launchError = StateError('launch fail');
      await expectLater(
        executor.launchProgram('notepad.exe', <String>[]),
        throwsA(isA<SystemCommandException>()),
      );
      bridge.launchError = const SystemCommandException('native launch');
      await expectLater(
        executor.launchProgram('notepad.exe', <String>[]),
        throwsA(isA<SystemCommandException>()),
      );
    });

    test('DangerClassifier, подтверждения и окно', () async {
      const classifier = DangerClassifier();
      expect(classifier.classifyCommand('открой блокнот').isDangerous, isFalse);
      final all = classifier.classifyCommand(
        'удали файл, отправь письмо, пароль из vault, оплати счёт, запусти powershell',
      );
      expect(
        all.kinds,
        containsAll(<DangerKind>[
          DangerKind.deletion,
          DangerKind.sending,
          DangerKind.passwordAccess,
          DangerKind.payment,
          DangerKind.adminCommand,
        ]),
      );
      expect(all.summary, isNotEmpty);
      expect(all.reasons, isNotEmpty);

      final confirmRequest = ConfirmationRequest(
        id: 'c1',
        command: 'delete',
        assessment: DangerAssessment(
          kinds: <DangerKind>{DangerKind.deletion},
          reasons: <String>['delete'],
        ),
        createdAt: _epoch,
        timeout: Duration(milliseconds: 100),
      );

      const channel = MethodChannel('lan_sync/v6_confirm');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var confirmMode = 'true';
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (confirmMode == 'true') return true;
        if (confirmMode == 'false') return false;
        if (confirmMode == 'null') return null;
        if (confirmMode == 'platform') {
          throw PlatformException(code: 'E', message: 'err');
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final window = WindowConfirmationAdapter(channel: channel);
      expect(await window.confirmInWindow(confirmRequest), isTrue);
      confirmMode = 'false';
      expect(await window.confirmInWindow(confirmRequest), isFalse);
      confirmMode = 'null';
      expect(await window.confirmInWindow(confirmRequest), isNull);
      confirmMode = 'platform';
      expect(await window.confirmInWindow(confirmRequest), isNull);
      final missingWindow = WindowConfirmationAdapter(
        channel: const MethodChannel('lan_sync/v6_missing_confirm'),
      );
      expect(await missingWindow.confirmInWindow(confirmRequest), isNull);

      expect(VoiceConfirmationAdapter.parseVoiceAnswer(''), isNull);
      expect(
        VoiceConfirmationAdapter.parseVoiceAnswer('Да, подтверждаю'),
        isTrue,
      );
      expect(VoiceConfirmationAdapter.parseVoiceAnswer('ну да'), isTrue);
      expect(VoiceConfirmationAdapter.parseVoiceAnswer('нет, отмена'), isFalse);
      expect(VoiceConfirmationAdapter.parseVoiceAnswer('ну нет'), isFalse);
      expect(VoiceConfirmationAdapter.parseVoiceAnswer('maybe'), isNull);

      final recorder = _FakeRecorder();
      final stt = _FakeStt();
      final tts = _FakeTts();
      final voice = VoiceConfirmationAdapter(
        recorder: recorder,
        stt: stt,
        tts: tts,
      );
      stt.text = 'да';
      expect(
        await voice.confirmByVoice(
          confirmRequest,
          listenDuration: const Duration(milliseconds: 1),
        ),
        isTrue,
      );
      stt.text = 'нет';
      expect(
        await voice.confirmByVoice(
          confirmRequest,
          listenDuration: const Duration(milliseconds: 1),
        ),
        isFalse,
      );
      recorder.audio = Uint8List(0);
      expect(
        await voice.confirmByVoice(
          confirmRequest,
          listenDuration: const Duration(milliseconds: 1),
        ),
        isNull,
      );
      recorder.audio = Uint8List.fromList(<int>[1]);
      stt.error = StateError('stt');
      expect(
        await voice.confirmByVoice(
          confirmRequest,
          listenDuration: const Duration(milliseconds: 1),
        ),
        isNull,
      );
      expect(recorder.cancelCount, greaterThanOrEqualTo(1));

      final bothTrue = DualConfirmationHandler(
        windowConfirm: (_) async => true,
        voiceConfirm: (_) async => true,
      );
      expect((await bothTrue.confirm(confirmRequest)).approved, isTrue);
      final mixed = DualConfirmationHandler(
        windowConfirm: (_) async => true,
        voiceConfirm: (_) async => false,
      );
      expect((await mixed.confirm(confirmRequest)).approved, isFalse);
      final timedOut = DualConfirmationHandler(
        windowConfirm: (_) async {
          await Future<void>.delayed(const Duration(milliseconds: 200));
          return true;
        },
        voiceConfirm: (_) async => throw StateError('voice'),
      );
      final timedOutDecision = await timedOut.confirm(
        ConfirmationRequest(
          id: 'c2',
          command: 'x',
          assessment: confirmRequest.assessment,
          createdAt: _t0,
          timeout: const Duration(milliseconds: 20),
        ),
      );
      expect(timedOutDecision.approved, isFalse);
      expect(timedOutDecision.timedOut, isTrue);
      final denyAll = const DenyAllConfirmationHandler();
      expect((await denyAll.confirm(confirmRequest)).approved, isFalse);
      final factory = DualConfirmationHandler.adapters(
        windowAdapter: window,
        voiceAdapter: voice,
        voiceListenDuration: const Duration(milliseconds: 1),
      );
      confirmMode = 'true';
      stt.error = null;
      stt.text = 'да';
      recorder.audio = Uint8List.fromList(<int>[1]);
      expect(
        (await factory.confirm(
          ConfirmationRequest(
            id: 'c3',
            command: 'x',
            assessment: confirmRequest.assessment,
            createdAt: _t0,
            timeout: const Duration(milliseconds: 500),
          ),
        )).approved,
        isTrue,
      );
    });

    test('SetOfMarkBuilder и AgentPlanParser', () {
      final frame = _frame(
        screenWidth: 200,
        screenHeight: 100,
        width: 100,
        height: 50,
      );
      final nodes = <UiNode>[
        const UiNode(
          id: 'n1',
          name: 'OK',
          controlType: 'Button',
          bounds: ScreenRect(left: 10, top: 10, width: 20, height: 10),
          automationId: 'btnOk',
        ),
        const UiNode(
          id: 'disabled',
          name: 'D',
          controlType: 'Button',
          bounds: ScreenRect(left: 0, top: 0, width: 10, height: 10),
          enabled: false,
        ),
        const UiNode(
          id: 'pwd',
          name: 'P',
          controlType: 'Edit',
          bounds: ScreenRect(left: 0, top: 0, width: 10, height: 10),
          isPasswordField: true,
        ),
        const UiNode(
          id: 'empty',
          name: 'E',
          controlType: 'Text',
          bounds: ScreenRect(left: 0, top: 0, width: 0, height: 0),
        ),
        const UiNode(
          id: 'outside',
          name: 'O',
          controlType: 'Text',
          bounds: ScreenRect(left: 500, top: 500, width: 10, height: 10),
        ),
        const UiNode(
          id: 'dup',
          name: 'Dup',
          controlType: 'Button',
          bounds: ScreenRect(left: 50, top: 10, width: 10, height: 10),
          automationId: 'btnOk',
        ),
        const UiNode(
          id: 'n2',
          name: 'Save',
          controlType: 'Button',
          bounds: ScreenRect(left: 80, top: 20, width: 20, height: 10),
        ),
      ];
      const builder = SetOfMarkBuilder();
      final marks = builder.build(
        frame: frame,
        nodes: nodes,
        gridRows: 0,
        gridCols: 0,
      );
      expect(marks.rows, 1);
      expect(marks.cols, 1);
      expect(marks.marks.where((m) => !m.isGridCell), hasLength(2));
      expect(marks.marks.last.isGridCell, isTrue);
      expect(
        builder
            .globalRectToImageRect(
              frame,
              const ScreenRect(left: 0, top: 0, width: 200, height: 100),
            )
            .width,
        100,
      );
      expect(builder.resolveImagePixel(frame, 0, 0).x, 0);
      expect(builder.selectMark(marks, index: 1)!.uiNodeId, 'n1');
      expect(builder.selectMark(marks, label: 'g1_1')!.isGridCell, isTrue);
      expect(builder.selectMark(marks, imageX: 5, imageY: 5)!.uiNodeId, 'n1');
      expect(builder.selectMark(marks), isNull);
      expect(builder.selectMark(marks, index: 999), isNull);
      final singleNodeResult = builder.build(
        frame: frame,
        nodes: <UiNode>[nodes.last],
        gridRows: 1,
        gridCols: 1,
      );
      // Повторная сборка с тем же узлом не дублирует метку.
      expect(
        builder
            .build(
              frame: frame,
              nodes: <UiNode>[nodes.last, nodes.last],
              gridRows: 1,
              gridCols: 1,
            )
            .marks
            .where((m) => !m.isGridCell)
            .length,
        1,
      );

      const parser = AgentPlanParser();
      SetOfMarkResult marksWith(SetOfMark mark) => SetOfMarkResult(
        frame: frame,
        marks: <SetOfMark>[mark],
        rows: 1,
        cols: 1,
      );
      final mark = const SetOfMark(
        index: 1,
        label: '1',
        globalRect: ScreenRect(left: 10, top: 20, width: 100, height: 50),
        imageRect: ScreenRect(left: 5, top: 10, width: 50, height: 25),
        uiNodeId: 'n1',
      );
      final parserMarks = marksWith(mark);
      expect(
        () => parser.parse(
          rawResponse: 'not json',
          marks: parserMarks,
          nodes: nodes,
          usedLocalModel: true,
        ),
        throwsA(isA<VoiceAgentException>()),
      );
      expect(
        () => parser.parse(
          rawResponse: '{"summary":"s","actions":"bad"}',
          marks: parserMarks,
          nodes: nodes,
          usedLocalModel: true,
        ),
        throwsA(isA<VoiceAgentException>()),
      );
      expect(
        () => parser.parse(
          rawResponse: '{"summary":"s","actions":[{"type":"bad"}]}',
          marks: parserMarks,
          nodes: nodes,
          usedLocalModel: true,
        ),
        throwsA(isA<VoiceAgentException>()),
      );
      expect(
        () => parser.parse(
          rawResponse:
              '{"summary":"s","actions":[{"type":"typeText","text":""}]}',
          marks: parserMarks,
          nodes: nodes,
          usedLocalModel: true,
        ),
        throwsA(isA<VoiceAgentException>()),
      );
      expect(
        () => parser.parse(
          rawResponse: jsonEncode(<String, dynamic>{
            'summary': 's',
            'actions': <dynamic>[
              <String, dynamic>{'type': 'typeText', 'text': 'x' * 2001},
            ],
          }),
          marks: parserMarks,
          nodes: nodes,
          usedLocalModel: true,
        ),
        throwsA(isA<VoiceAgentException>()),
      );
      expect(
        () => parser.parse(
          rawResponse:
              '{"summary":"s","actions":[{"type":"pressHotkey","keys":[]}]}',
          marks: parserMarks,
          nodes: nodes,
          usedLocalModel: true,
        ),
        throwsA(isA<VoiceAgentException>()),
      );
      expect(
        () => parser.parse(
          rawResponse:
              '{"summary":"s","actions":[{"type":"focusWindow","title":" "}]}',
          marks: parserMarks,
          nodes: nodes,
          usedLocalModel: true,
        ),
        throwsA(isA<VoiceAgentException>()),
      );
      expect(
        () => parser.parse(
          rawResponse: '{"summary":"s","actions":[{"type":"click","target":"uia:none"}]}',
          marks: parserMarks,
          nodes: nodes,
          usedLocalModel: true,
        ),
        throwsA(isA<VoiceAgentException>()),
      );
      expect(
        () => parser.parse(
          rawResponse: '{"summary":"s","actions":[{"type":"click"}]}',
          marks: parserMarks,
          nodes: nodes,
          usedLocalModel: true,
        ),
        throwsA(isA<VoiceAgentException>()),
      );
      final plan = parser
          .parse(
            rawResponse: jsonEncode(<String, dynamic>{
              'summary': 's',
              'actions': <dynamic>[
                <String, dynamic>{
                  'type': 'click',
                  'mark': '#1',
                  'comment': ' c ',
                },
                <String, dynamic>{'type': 'double_click', 'target': 'btnOk'},
                <String, dynamic>{'type': 'rightClick', 'target': 'uia:Save'},
                <String, dynamic>{'type': 'moveMouse', 'x': 5, 'y': 6},
                <String, dynamic>{'type': 'click', 'imageX': 5, 'imageY': 10},
                <String, dynamic>{'type': 'click', 'target': 'mark: 1'},
                <String, dynamic>{'type': 'click', 'marker': 'mark 1'},
                <String, dynamic>{
                  'type': 'typing',
                  'value': 'ignored-by-invalid-type',
                },
              ],
            }),
            marks: parserMarks,
            nodes: nodes,
            usedLocalModel: false,
            model: 'm',
            maxActions: 3,
          )
          .let((p) => p);
      expect(plan.actions, hasLength(3));
      expect(plan.summary, 's');
      expect(plan.usedLocalModel, isFalse);

      final full = parser.parse(
        rawResponse: jsonEncode(<String, dynamic>{
          'summary': 'full',
          'actions': <dynamic>[
            <String, dynamic>{'type': 'click', 'mark': 1, 'comment': ' c '},
            <String, dynamic>{'type': 'double-click', 'target': 'btnOk'},
            <String, dynamic>{'type': 'contextclick', 'target': 'uia:Save'},
            <String, dynamic>{'type': 'move', 'target': '#1'},
            <String, dynamic>{'type': 'move', 'imageX': 5, 'imageY': 10},
            <String, dynamic>{'type': 'type', 'value': 'hello'},
            <String, dynamic>{'type': 'hotkey', 'hotkey': 'Ctrl + C'},
            <String, dynamic>{'type': 'scroll', 'dx': 1, 'scrollY': -2},
            <String, dynamic>{
              'type': 'launch',
              'exe': 'notepad.exe',
              'args': <dynamic>['a.txt', 1],
            },
            <String, dynamic>{'type': 'window', 'window': 'Title'},
            <String, dynamic>{'type': 'system', 'command': 'volume_up'},
            <String, dynamic>{'type': 'sleep', 'ms': '99999'},
            <String, dynamic>{'type': 'finish', 'summary': 'done'},
            <String, dynamic>{'type': 'click', 'mark': 1},
          ],
        }),
        marks: parserMarks,
        nodes: nodes,
        usedLocalModel: true,
        maxActions: 20,
      );
      expect(full.actions.length, 13);
      expect(full.actions[0].x, 60);
      expect(full.actions[0].comment, 'c');
      expect(full.actions[1].type, AgentActionType.doubleClick);
      expect(full.actions[2].type, AgentActionType.rightClick);
      expect(full.actions[2].uiNodeId, 'n2');
      expect(full.actions[3].x, 60);
      expect(full.actions[4].x, 10);
      expect(full.actions[5].text, 'hello');
      expect(full.actions[6].keys, <String>['ctrl', 'c']);
      expect(full.actions[7].scrollDx, 1);
      expect(full.actions[7].scrollDy, -2);
      expect(full.actions[8].program, 'notepad.exe');
      expect(full.actions[8].arguments, <String>['a.txt', '1']);
      expect(full.actions[9].windowTitle, 'Title');
      expect(full.actions[10].systemCommand, 'volume_up');
      expect(full.actions[11].waitMs, 5000);
      expect(full.actions[12].type, AgentActionType.finish);
      expect(singleNodeResult.marks.where((m) => !m.isGridCell).length, 1);
      expect(
        parser
            .parse(
              rawResponse: '{"summary":"","actions":[]}',
              marks: parserMarks,
              nodes: nodes,
              usedLocalModel: true,
            )
            .actions,
        isEmpty,
      );
    });

    test('RemoteControlAdapter, подписи и Iroh транспорт', () async {
      final keyPair = await Ed25519().newKeyPair();
      final publicKey = base64Encode((await keyPair.extractPublicKey()).bytes);
      final otherKeyPair = await Ed25519().newKeyPair();
      final otherPublicKey = base64Encode(
        (await otherKeyPair.extractPublicKey()).bytes,
      );
      var now = DateTime.utc(2026, 1, 1, 12);
      final sent = <RemoteControlResult>[];
      final transport = _RemoteTransport(sent);
      var executions = 0;
      Object? executeError;
      final adapter = RemoteControlAdapter(
        authorizedDevicePublicKeys: <String, String>{
          'dev1': publicKey,
          'badkey': 'not-base64',
          'shortkey': base64Encode(<int>[1, 2]),
          'other': otherPublicKey,
        },
        transport: transport,
        clock: () => now,
        config: const VoiceAgentConfig(remoteMaxCommandsPerMinute: 2),
        maxSeenNonces: 2,
        executor: (envelope) async {
          executions++;
          if (executeError != null) {
            throw executeError;
          }
          return AgentReport(
            commandId: 'id',
            command: envelope.command,
            success: envelope.command != 'fail',
            state: VoiceAgentState.idle,
            message: 'msg',
            startedAt: now,
            finishedAt: now,
            error: envelope.command == 'fail' ? 'failed' : null,
          );
        },
      );
      expect(adapter.audit, isEmpty);
      final invalidJson = await adapter.handleJson(<String, dynamic>{});
      expect(invalidJson.status, 'rejected:invalid');

      Future<RemoteControlEnvelope> signed({
        String device = 'dev1',
        String id = 'id1',
        String command = 'do',
        int seq = 1,
        String nonce = 'nonce-12345',
        DateTime? at,
        SimpleKeyPair? pair,
        String? overrideSignature,
      }) async {
        final envelope = await createSignedRemoteControlEnvelope(
          keyPair: pair ?? keyPair,
          deviceId: device,
          seq: seq,
          nonce: nonce,
          timestamp: at ?? now,
          command: command,
          id: id,
        );
        if (overrideSignature == null) {
          return envelope;
        }
        return RemoteControlEnvelope(
          id: envelope.id,
          deviceId: envelope.deviceId,
          seq: envelope.seq,
          nonce: envelope.nonce,
          timestampMs: envelope.timestampMs,
          command: envelope.command,
          signatureBase64: overrideSignature,
        );
      }

      expect(
        (await adapter.handleEnvelope(await signed(command: '   '))).status,
        'rejected:invalid',
      );
      expect(
        (await adapter.handleEnvelope(await signed(nonce: 'short'))).status,
        'rejected:invalid',
      );
      expect(
        (await adapter.handleEnvelope(await signed(seq: 0))).status,
        'rejected:invalid',
      );
      expect(
        (await adapter.handleEnvelope(await signed(device: 'unknown'))).status,
        'rejected:unauthorized_device',
      );
      expect(
        (await adapter.handleEnvelope(await signed(pair: otherKeyPair))).status,
        'rejected:signature',
      );
      expect(
        (await adapter.handleEnvelope(
          await signed(overrideSignature: 'not-base64'),
        )).status,
        'rejected:signature',
      );
      expect(
        (await adapter.handleEnvelope(
          await signed(overrideSignature: base64Encode(<int>[1, 2])),
        )).status,
        'rejected:signature',
      );
      expect(
        (await adapter.handleEnvelope(await signed(device: 'badkey'))).status,
        'rejected:signature',
      );
      expect(
        (await adapter.handleEnvelope(await signed(device: 'shortkey'))).status,
        'rejected:signature',
      );
      expect(
        (await adapter.handleEnvelope(
          await signed(at: now.subtract(const Duration(minutes: 10))),
        )).status,
        'rejected:expired',
      );
      // Успешная команда + повтор nonce.
      final ok1 = await adapter.handleEnvelope(
        await signed(id: 'c1', seq: 1, nonce: 'nonce-00001'),
      );
      expect(ok1.ok, isTrue);
      expect(ok1.status, 'completed');
      expect(sent.single.status, 'completed');
      final replay = await adapter.handleEnvelope(
        await signed(id: 'c2', seq: 2, nonce: 'nonce-00001'),
      );
      expect(replay.status, 'rejected:replay');
      final replaySeq = await adapter.handleEnvelope(
        await signed(id: 'c3', seq: 1, nonce: 'nonce-00002'),
      );
      expect(replaySeq.status, 'rejected:replay_seq');
      // Лимит частоты: 2 команды в минуту.
      final ok2 = await adapter.handleEnvelope(
        await signed(id: 'c4', seq: 2, nonce: 'nonce-00003'),
      );
      expect(ok2.ok, isTrue);
      final rate = await adapter.handleEnvelope(
        await signed(id: 'c5', seq: 3, nonce: 'nonce-00004'),
      );
      expect(rate.status, 'rejected:rate_limited');
      // Окно частоты сбрасывается через минуту.
      now = now.add(const Duration(minutes: 2));
      executeError = StateError('exec failed');
      final failedExec = await adapter.handleEnvelope(
        await signed(id: 'c6', seq: 3, nonce: 'nonce-00005', at: now),
      );
      expect(failedExec.ok, isFalse);
      expect(failedExec.status, 'error');
      expect(failedExec.error, contains('exec failed'));
      executeError = null;
      final failedReport = await adapter.handleEnvelope(
        await signed(
          id: 'c7',
          seq: 4,
          nonce: 'nonce-00006',
          command: 'fail',
          at: now,
        ),
      );
      expect(failedReport.status, 'failed');
      expect(failedReport.error, 'failed');
      expect(executions, greaterThanOrEqualTo(4));
      // Транспорт с ошибкой не ломает команду.
      transport.error = StateError('transport');
      now = now.add(const Duration(minutes: 2));
      final okWithBrokenTransport = await adapter.handleEnvelope(
        await signed(id: 'c8', seq: 5, nonce: 'nonce-00007', at: now),
      );
      expect(okWithBrokenTransport.ok, isTrue);
      transport.error = null;
      // Прунинг nonce и аудит.
      for (var i = 0; i < 105; i++) {
        await adapter.handleEnvelope(
          await signed(
            id: 'x$i',
            seq: 10 + i,
            nonce: 'nonce-bad-$i',
            command: ' ',
            at: now,
          ),
        );
      }
      expect(adapter.audit.length, 100);

      // IrohRemoteControlTransport.
      const channel = MethodChannel('lan_sync/v6_remote');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method != 'sendControlReport') {
          throw PlatformException(code: 'E', message: 'boom');
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final iroh = IrohRemoteControlTransport(channel: channel);
      await iroh.sendResult(
        'dev',
        RemoteControlResult(ok: true, status: 'completed', report: null),
      );
      expect(calls.single.arguments['topic'], '#control');
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => throw PlatformException(code: 'E', message: 'send'),
      );
      await expectLater(
        iroh.sendResult(
          'dev',
          const RemoteControlResult(ok: false, status: 'x'),
        ),
        throwsA(
          isA<RemoteControlRejectedException>().having(
            (e) => e.message,
            'message',
            contains('send'),
          ),
        ),
      );
      final missingIroh = IrohRemoteControlTransport(
        channel: const MethodChannel('lan_sync/v6_missing_remote'),
      );
      await expectLater(
        missingIroh.sendResult(
          'dev',
          const RemoteControlResult(ok: false, status: 'x'),
        ),
        throwsA(
          isA<RemoteControlRejectedException>().having(
            (e) => e.status,
            'status',
            'transport_unavailable',
          ),
        ),
      );
      messenger.setMockMethodCallHandler(channel, null);
    });

    test(
      'VoiceScreenAgent: состояния, PTT, отмена и опасные команды',
      () async {
        final recorder = _FakeRecorder();
        final stt = _FakeStt();
        final tts = _FakeTts();
        final capture = _FakeCapture();
        final uia = _FakeUia();
        final window = _FakeWindow();
        final input = _FakeInput();
        final bridge = _FakeBridge();
        final systemCommands = SystemCommandExecutor(bridge: bridge);
        final localVlm = _FakeVlm(isLocal: true);
        final remoteVlm = _FakeVlm(isLocal: false);
        final confirmation = _FakeConfirmation();
        final killSwitch = KillSwitchDetector();
        addTearDown(killSwitch.dispose);
        final agent = VoiceScreenAgent(
          recorder: recorder,
          stt: stt,
          tts: tts,
          capture: capture,
          uia: uia,
          windowInfo: window,
          input: input,
          systemCommands: systemCommands,
          localVlm: localVlm,
          remoteVlm: remoteVlm,
          killSwitch: killSwitch,
          confirmationHandler: confirmation,
          clock: () => _t0,
          config: const VoiceAgentConfig(
            actionStepDelay: Duration.zero,
            minPttDuration: Duration.zero,
            preferLocalVlm: true,
            sttTimeout: Duration(milliseconds: 200),
            ttsTimeout: Duration(milliseconds: 200),
            confirmationTimeout: Duration(milliseconds: 200),
            vlmTimeout: Duration(milliseconds: 200),
            screenCaptureTimeout: Duration(milliseconds: 200),
          ),
        );
        expect(agent.state, VoiceAgentState.idle);
        expect(agent.isPushToTalkActive, isFalse);
        expect(agent.isCommandRunning, isFalse);
        expect(agent.remoteControl, isNull);
        expect(
          (await agent.handleRemoteEnvelope(
            await createSignedRemoteControlEnvelope(
              keyPair: await Ed25519().newKeyPair(),
              deviceId: 'd',
              seq: 1,
              nonce: 'nonce-12345',
              timestamp: _t0,
              command: 'x',
            ),
          )).status,
          'rejected:not_configured',
        );

        // PTT: ошибка рекордера, успешный запуск, повторный запуск, отмена.
        recorder.startError = const VoiceAgentException('no mic');
        expect(await agent.startPushToTalk(), isFalse);
        expect(agent.state, VoiceAgentState.error);
        recorder.startError = null;
        agent.stateStream.listen((_) {});
        expect(
          await agent.startPushToTalk(origin: PttOrigin.androidButton),
          isTrue,
        );
        expect(agent.isPushToTalkActive, isTrue);
        expect(await agent.startPushToTalk(), isFalse);
        await agent.cancel();
        expect(agent.isPushToTalkActive, isFalse);
        expect(agent.state, VoiceAgentState.idle);
        expect(await agent.stopPushToTalk(), isNull);

        // PTT с ошибкой stop рекордера.
        expect(await agent.startPushToTalk(), isTrue);
        recorder.stopError = StateError('stop fail');
        final failedStop = await agent.stopPushToTalk();
        expect(failedStop!.success, isFalse);
        expect(failedStop.error, contains('stop fail'));
        recorder.stopError = null;

        // PTT с пустым аудио → ошибка.
        expect(await agent.startPushToTalk(), isTrue);
        recorder.audio = Uint8List(0);
        final emptyAudio = await agent.stopPushToTalk();
        expect(emptyAudio!.success, isFalse);
        expect(emptyAudio.message, contains('короткая'));
        recorder.audio = Uint8List.fromList(<int>[1, 2, 3]);

        // handleUtterance: пустая команда и слишком длинная.
        final emptyCommand = await agent.handleUtterance('   ');
        expect(emptyCommand.success, isFalse);
        expect(emptyCommand.message, isNotEmpty);
        final longCommand = await agent.handleUtterance('a' * 10000);
        expect(longCommand.success, isFalse);

        // Опасная команда: отказ подтверждения.
        confirmation.decision = const ConfirmationDecision.denied(
          reason: 'нельзя',
        );
        final denied = await agent.handleUtterance('удали файл');
        expect(denied.success, isFalse);
        expect(denied.confirmationDenied, isTrue);
        expect(tts.spoken, isNotEmpty);
        expect(confirmation.requests, isNotEmpty);

        // Опасная команда с подтверждением и пустым планом.
        confirmation.decision = const ConfirmationDecision(
          approved: true,
          byVoice: true,
          byWindow: true,
          reason: 'ok',
        );
        final done = await agent.handleUtterance('удали файл');
        expect(done.success, isTrue);
        expect(done.usedLocalVlm, isTrue);
        expect(done.screenshotBase64, isNotNull);
        expect(done.planSummary, 'ok');
        expect(done.actions, isEmpty);

        // Команда с действиями всех типов.
        localVlm.text = jsonEncode(<String, dynamic>{
          'summary': 'план',
          'actions': <dynamic>[
            <String, dynamic>{
              'type': 'moveMouse',
              'x': 1,
              'y': 2,
              'comment': 'm',
            },
            <String, dynamic>{'type': 'doubleClick', 'x': 3, 'y': 4},
            <String, dynamic>{'type': 'rightClick', 'x': 5, 'y': 6},
            <String, dynamic>{'type': 'typeText', 'text': 'hello'},
            <String, dynamic>{
              'type': 'pressHotkey',
              'keys': ['ctrl', 'c'],
            },
            <String, dynamic>{'type': 'scroll', 'dx': 1, 'dy': -1},
            <String, dynamic>{
              'type': 'launchProgram',
              'program': 'notepad.exe',
              'arguments': ['a.txt'],
            },
            <String, dynamic>{'type': 'focusWindow', 'windowTitle': 'W'},
            <String, dynamic>{
              'type': 'systemCommand',
              'systemCommand': 'volume_up',
            },
            <String, dynamic>{'type': 'wait', 'waitMs': 1},
            <String, dynamic>{'type': 'finish', 'summary': 'done'},
          ],
        });
        final planned = await agent.handleUtterance('сделай план');
        expect(planned.success, isTrue);
        expect(planned.actions.length, 10);
        expect(input.events, contains('move:1.0:2.0'));
        expect(input.events, contains('dbl:3.0:4.0'));
        expect(input.events, contains('click:right:1:5.0:6.0'));
        expect(input.events, contains('type:hello'));
        expect(input.events, contains('hotkey:ctrl+c'));
        expect(input.events, contains('scroll:1.0:-1.0'));
        expect(bridge.calls, contains('launch:notepad.exe:a.txt'));
        expect(bridge.calls, contains('vol:10'));
        expect(input.events, contains('focus:W'));

        // Ошибка выполнения действия.
        localVlm.text = jsonEncode(<String, dynamic>{
          'summary': 'bad',
          'actions': <dynamic>[
            <String, dynamic>{'type': 'click', 'x': 1, 'y': 1},
          ],
        });
        input.failClick = true;
        final failedAction = await agent.handleUtterance('плохой план');
        input.failClick = false;
        expect(failedAction.success, isFalse);
        expect(failedAction.actions.single.success, isFalse);
        expect(failedAction.error, contains('Ошибка действия click'));

        // Ошибка облачного VLM и fallback на локальный.
        remoteVlm.error = StateError('cloud down');
        final cloudAgent = VoiceScreenAgent(
          recorder: recorder,
          stt: stt,
          tts: tts,
          capture: capture,
          uia: uia,
          windowInfo: window,
          input: input,
          systemCommands: systemCommands,
          localVlm: localVlm,
          remoteVlm: remoteVlm,
          killSwitch: killSwitch,
          clock: () => _t0,
          config: const VoiceAgentConfig(
            actionStepDelay: Duration.zero,
            minPttDuration: Duration.zero,
            sttTimeout: Duration(milliseconds: 200),
            ttsTimeout: Duration(milliseconds: 200),
            confirmationTimeout: Duration(milliseconds: 200),
            vlmTimeout: Duration(milliseconds: 200),
            screenCaptureTimeout: Duration(milliseconds: 200),
          ),
        );
        final fallback = await cloudAgent.handleUtterance('используй облако');
        expect(fallback.success, isTrue);
        expect(fallback.usedLocalVlm, isTrue);
        await cloudAgent.dispose();
        remoteVlm.error = null;

        // Нет локального и удалённый не разрешён/ошибка.
        final noVlmAgent = VoiceScreenAgent(
          recorder: recorder,
          stt: stt,
          tts: tts,
          capture: capture,
          uia: uia,
          windowInfo: window,
          input: input,
          systemCommands: systemCommands,
          killSwitch: killSwitch,
          clock: () => _t0,
          config: const VoiceAgentConfig(
            minPttDuration: Duration.zero,
            screenCaptureTimeout: Duration(milliseconds: 200),
          ),
        );
        addTearDown(noVlmAgent.dispose);
        final noVlm = await noVlmAgent.handleUtterance('просто команда');
        expect(noVlm.success, isFalse);
        expect(noVlm.error, contains('VLM'));

        // Нет мониторов и ошибка захвата.
        capture.monitors = const <MonitorInfo>[];
        final noMonitor = await agent.handleUtterance('нет экрана');
        expect(noMonitor.success, isFalse);
        expect(noMonitor.error, contains('монитор'));
        capture.monitors = const <MonitorInfo>[
          MonitorInfo(
            id: 'm1',
            name: 'M',
            bounds: ScreenRect(left: 0, top: 0, width: 100, height: 100),
            scaleFactor: 1,
            isPrimary: true,
          ),
        ];
        capture.captureError = StateError('capture failed');
        localVlm.text = '{"summary":"ok","actions":[]}';
        final captureErr = await agent.handleUtterance('ошибка захвата');
        expect(captureErr.success, isFalse);
        expect(captureErr.error, contains('захватить'));
        capture.captureError = null;

        // Ошибка подтверждения голосом/окном обрабатывается как отказ.
        confirmation.decision = null;
        confirmation.throwError = StateError('confirm crashed');
        final confirmErr = await agent.handleUtterance('удали всё');
        expect(confirmErr.success, isFalse);
        expect(confirmErr.confirmationDenied, isTrue);
        confirmation.throwError = null;

        // Wake word.
        await expectLater(
          agent.startWakeWord(),
          throwsA(isA<VoiceAgentException>()),
        );
        await agent.stopWakeWord();

        // Kill-switch.
        await agent.dispose();
        expect(await agent.startPushToTalk(), isFalse);
        final afterDispose = await agent.handleUtterance('x');
        expect(afterDispose.success, isFalse);
        expect(afterDispose.message, contains('остановлен'));
      },
    );
  });
}

final DateTime _epoch = DateTime.utc(2026, 1, 1);

class _FallbackStt implements SpeechToTextAdapter {
  String text = 'fallback';
  Object? error;
  int cancelCount = 0;

  @override
  String get engineId => 'fallback';

  @override
  bool get isOffline => true;

  @override
  Future<SttResult> transcribe(SttRequest request) async {
    if (error != null) {
      throw error!;
    }
    return SttResult(text: text, engine: engineId, offline: true, latencyMs: 1);
  }

  @override
  Future<void> cancel() async {
    cancelCount++;
  }
}

class _RemoteTransport implements RemoteControlTransport {
  _RemoteTransport(this.sent);
  final List<RemoteControlResult> sent;
  Object? error;

  @override
  Future<void> sendResult(String deviceId, RemoteControlResult result) async {
    if (error != null) {
      throw error!;
    }
    sent.add(result);
  }
}

class _FakeConfirmation implements ConfirmationHandler {
  ConfirmationDecision? decision = const ConfirmationDecision(
    approved: true,
    byVoice: true,
    byWindow: true,
    reason: 'ok',
  );
  Object? throwError;
  final List<ConfirmationRequest> requests = <ConfirmationRequest>[];

  @override
  Future<ConfirmationDecision> confirm(ConfirmationRequest request) async {
    requests.add(request);
    if (throwError != null) {
      throw throwError!;
    }
    return decision!;
  }
}

extension _Let<T> on T {
  R let<R>(R Function(T value) block) => block(this);
}
