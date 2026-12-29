import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/v2/agent/voice_models.dart';
import 'package:lan_sync/v2/pro/pro_modules.dart';

class _FakeAudio implements WasapiLoopbackAdapter {
  final StreamController<AudioChunk> _controller =
      StreamController<AudioChunk>.broadcast();
  int startCount = 0;
  int stopCount = 0;

  @override
  bool get isSupported => true;

  @override
  Stream<AudioChunk> get chunks => _controller.stream;

  @override
  Future<void> start() async {
    startCount++;
  }

  @override
  Future<void> stop() async {
    stopCount++;
  }

  Future<void> dispose() => _controller.close();
}

class _FakeScribeStt implements ScribeSttAdapter {
  final List<ScribeAudioSegment> segments = <ScribeAudioSegment>[];
  Map<ScribeChannel, String> responses = <ScribeChannel, String>{
    ScribeChannel.me: 'Привет, коллеги. Нужно подготовить отчёт до пятницы.',
    ScribeChannel.others:
        'Иван отправит письмо до 15 мая. Обсудили запуск релиза.',
  };

  @override
  String get engineId => 'fake-whisper';

  @override
  Future<String> transcribe(ScribeAudioSegment segment) async {
    segments.add(segment);
    return responses[segment.channel] ?? '';
  }
}

class _FakeExporter implements ProtocolExporter {
  final List<MeetingProtocol> exported = <MeetingProtocol>[];

  @override
  String get target => 'fake-docradar';

  @override
  Future<ExportResult> export(MeetingProtocol protocol) async {
    exported.add(protocol);
    return ExportResult(
      ok: true,
      target: target,
      location: 'docradar://${protocol.id}',
    );
  }
}

class _ThrowingEnhancer implements ProtocolAiEnhancer {
  @override
  Future<MeetingProtocol> enhance(MeetingProtocol draft) async {
    throw StateError('AI недоступен');
  }
}

class _EnhancingEnhancer implements ProtocolAiEnhancer {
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

Uint8List _pcm(int bytes) => Uint8List(bytes);

void main() {
  group('Meeting & Call Scribe', () {
    test('2-канальная расшифровка, таймкоды, протокол и экспорт', () async {
      final kv = InMemoryProKvStore();
      final cipher = AesGcmProCipher(
        List<int>.generate(32, (index) => 100 + index),
      );
      final store = EncryptedScribeStore(kvStore: kv, cipher: cipher);
      final audio = _FakeAudio();
      addTearDown(audio.dispose);
      final stt = _FakeScribeStt();
      final exporter = _FakeExporter();
      var now = DateTime.utc(2026, 3, 10, 9);
      final service = MeetingScribeService(
        audio: audio,
        stt: stt,
        store: store,
        exporter: exporter,
        config: const MeetingScribeConfig(flushInterval: Duration(minutes: 10)),
        clock: () => now,
      );
      addTearDown(service.dispose);

      final meetingId = await service.startMeeting(title: 'Планёрка');
      expect(meetingId, isNotEmpty);
      expect(service.isRecording, isTrue);
      expect(service.isRunning, isTrue);

      final t0 = DateTime.utc(2026, 3, 10, 9);
      await service.ingestChunk(
        AudioChunk(
          channel: ScribeChannel.me,
          pcm16: _pcm(3200),
          timestamp: t0,
          sampleRate: 16000,
        ),
      );
      await service.ingestChunk(
        AudioChunk(
          channel: ScribeChannel.others,
          pcm16: _pcm(3200),
          timestamp: t0.add(const Duration(seconds: 1)),
          sampleRate: 16000,
        ),
      );
      expect(stt.segments, isEmpty);
      now = t0.add(const Duration(seconds: 42));
      final protocol = await service.stopMeeting();
      expect(protocol.title, 'Планёрка');
      expect(protocol.participants, <String>['Я', 'Собеседники']);
      expect(protocol.transcript, hasLength(2));
      expect(protocol.transcript[0].channel, ScribeChannel.me);
      expect(protocol.transcript[0].speaker, 'Я');
      expect(protocol.transcript[0].timecode, '00:00');
      expect(protocol.transcript[1].channel, ScribeChannel.others);
      expect(protocol.transcript[1].speaker, 'Собеседники');
      expect(protocol.transcript[1].timecode, '00:01');
      expect(protocol.transcript[1].text, contains('Иван отправит письмо'));
      expect(stt.segments, hasLength(2));

      expect(
        protocol.theses.any((item) => item.contains('Обсудили запуск релиза')),
        isTrue,
      );
      expect(protocol.tasks, hasLength(2));
      final reportTask = protocol.tasks.firstWhere(
        (task) => task.text.contains('отчёт'),
      );
      expect(reportTask.deadline, contains('пятниц'));
      final letterTask = protocol.tasks.firstWhere(
        (task) => task.text.contains('письмо'),
      );
      expect(letterTask.assignee, 'Иван');
      expect(letterTask.deadline, contains('15 мая'));
      expect(
        protocol.deadlines.any((deadline) => deadline.contains('пятниц')),
        isTrue,
      );
      expect(
        protocol.deadlines.any((deadline) => deadline.contains('15 мая')),
        isTrue,
      );
      expect(protocol.toMarkdown(), contains('## Задачи'));
      expect(service.isRecording, isFalse);

      // Хранение зашифровано: открытого текста в KV нет.
      final rawKv = kv.values.values.join('\n');
      expect(rawKv, isNot(contains('Привет, коллеги')));
      expect(rawKv, isNot(contains('Иван отправит письмо')));
      expect(await service.listMeetings(), hasLength(1));
      final stored = await store.get(meetingId);
      expect(stored, isNotNull);
      expect(stored!.theses, isNotEmpty);

      final export = await service.exportProtocol(meetingId);
      expect(export.ok, isTrue);
      expect(export.target, 'fake-docradar');
      expect(exporter.exported.single.id, meetingId);

      await service.stop();
      expect(audio.stopCount, greaterThanOrEqualTo(1));

      await service.panicLock();
      expect(service.isPanicLocked, isTrue);
      expect(await service.listMeetings(), isEmpty);
      await expectLater(
        service.startMeeting(title: 'Нельзя'),
        throwsA(isA<ScribeException>()),
      );
      await service.unlock();
      expect(service.isPanicLocked, isFalse);
    });

    test(
      'детерминированный протокол, AI-энхансер и резерв при ошибке AI',
      () async {
        final start = DateTime.utc(2026, 5, 1, 10);
        final segments = <TranscriptSegment>[
          TranscriptSegment(
            id: 's1',
            channel: ScribeChannel.me,
            speaker: 'Я',
            startedAt: start,
            endedAt: start.add(const Duration(seconds: 5)),
            timecode: '00:00',
            text: 'Обсудили бюджет. Нужно проверить договор до 20.05.2026.',
          ),
          TranscriptSegment(
            id: 's2',
            channel: ScribeChannel.others,
            speaker: 'Собеседники',
            startedAt: start.add(const Duration(seconds: 65)),
            endedAt: start.add(const Duration(seconds: 70)),
            timecode: '01:05',
            text: 'Мария подготовит презентацию завтра.',
          ),
        ];
        const builder = MeetingProtocolBuilder();
        final deterministic = await builder.build(
          id: 'm1',
          title: 'Совещание',
          createdAt: start,
          startedAt: start,
          endedAt: start.add(const Duration(minutes: 5)),
          segments: segments,
          enhancer: _ThrowingEnhancer(),
        );
        expect(deterministic.tasks, hasLength(2));
        expect(
          deterministic.deadlines,
          containsAll(<String>['20.05.2026', 'завтра']),
        );
        expect(
          deterministic.tasks.any((task) => task.assignee == 'Мария'),
          isTrue,
        );
        expect(
          formatMeetingTimecode(start, start.add(const Duration(seconds: 65))),
          '01:05',
        );
        expect(
          formatMeetingTimecode(start, start.add(const Duration(hours: 1))),
          '01:00:00',
        );

        final enhanced = await builder.build(
          id: 'm2',
          title: 'Совещание 2',
          createdAt: start,
          startedAt: start,
          endedAt: start.add(const Duration(minutes: 5)),
          segments: segments,
          enhancer: _EnhancingEnhancer(),
        );
        expect(enhanced.theses, contains('AI-тезис'));
      },
    );

    test('лимит числа встреч и удаление', () async {
      final kv = InMemoryProKvStore();
      final cipher = AesGcmProCipher(
        List<int>.generate(32, (index) => 7 + index),
      );
      final store = EncryptedScribeStore(kvStore: kv, cipher: cipher);
      final audio = _FakeAudio();
      addTearDown(audio.dispose);
      var now = DateTime.utc(2026, 4, 1, 9);
      final service = MeetingScribeService(
        audio: audio,
        stt: _FakeScribeStt(),
        store: store,
        config: const MeetingScribeConfig(
          maxMeetings: 1,
          flushInterval: Duration(minutes: 10),
        ),
        clock: () => now,
      );
      addTearDown(service.dispose);
      await service.startMeeting(title: 'Первая');
      await service.ingestChunk(
        AudioChunk(channel: ScribeChannel.me, pcm16: _pcm(320), timestamp: now),
      );
      now = now.add(const Duration(minutes: 1));
      final first = await service.stopMeeting();
      now = now.add(const Duration(minutes: 5));
      await service.startMeeting(title: 'Вторая');
      await service.ingestChunk(
        AudioChunk(
          channel: ScribeChannel.others,
          pcm16: _pcm(320),
          timestamp: now,
        ),
      );
      now = now.add(const Duration(minutes: 1));
      final second = await service.stopMeeting();
      final meetings = await service.listMeetings();
      expect(meetings, hasLength(1));
      expect(meetings.single.id, second.id);
      expect(meetings.single.id, isNot(first.id));
      await service.deleteMeeting(second.id);
      expect(await service.listMeetings(), isEmpty);
    });
  });

  group('Zero-Lag KVM', () {
    test('бюджет задержки <150 мс и деградация качества', () async {
      const budget = KvmLatencyBudget();
      final ok = budget.evaluate(
        const KvmLatencyStages(
          captureMs: 10,
          encodeMs: 30,
          networkMs: 35,
          decodeMs: 15,
          renderMs: 20,
        ),
      );
      expect(ok.withinBudget, isTrue);
      expect(ok.totalMs, 110);
      expect(ok.violations, isEmpty);

      final over = budget.evaluate(
        const KvmLatencyStages(
          captureMs: 20,
          encodeMs: 50,
          networkMs: 40,
          decodeMs: 20,
          renderMs: 25,
        ),
      );
      expect(over.withinBudget, isFalse);
      expect(over.totalMs, 155);
      expect(over.violations, contains('total'));

      final harness = _KvmHarness();
      addTearDown(harness.dispose);
      final session = await harness.service.startSession(
        deviceId: 'android-1',
        token: _KvmHarness.token,
      );
      expect(session.deviceId, 'android-1');
      expect(harness.sessions.activeSession, isNotNull);

      final frame = await harness.service.processFrame();
      expect(frame.success, isTrue);
      expect(frame.profile.name, '1080p60');
      expect(frame.evaluation.withinBudget, isTrue);
      expect(frame.stages.totalMs, lessThan(150));
      expect(frame.degraded, isFalse);
      expect(frame.bytesSent, greaterThan(0));
      expect(harness.transport.sentFrames, hasLength(1));

      harness.capture.latencyMs = 20;
      harness.encoder.encodeMs = 50;
      harness.transport.networkMs = 40;
      harness.transport.decodeMs = 20;
      harness.transport.renderMs = 25;
      final degraded = await harness.service.processFrame();
      expect(degraded.evaluation.withinBudget, isFalse);
      expect(degraded.degraded, isTrue);
      expect(degraded.profile.name, '1080p60');
      expect(harness.service.currentProfile.name, '1080p30');
      expect(
        harness.service.auditLog.any((entry) => entry.action == 'degrade'),
        isTrue,
      );

      harness.capture.latencyMs = 8;
      harness.encoder.encodeMs = 30;
      harness.transport.networkMs = 35;
      harness.transport.decodeMs = 15;
      harness.transport.renderMs = 20;
      final next = await harness.service.processFrame();
      expect(next.profile.name, '1080p30');
      expect(next.evaluation.withinBudget, isTrue);
      expect(harness.encoder.profiles.last.name, '1080p30');

      await expectLater(
        harness.service.startSession(
          deviceId: 'android-2',
          token: _KvmHarness.token,
        ),
        throwsA(isA<KvmAuthException>()),
      );
    });

    test('авторизация сессии, истёкший токен и лимиты', () async {
      final harness = _KvmHarness();
      addTearDown(harness.dispose);
      await expectLater(
        harness.service.startSession(
          deviceId: 'unknown',
          token: _KvmHarness.token,
        ),
        throwsA(isA<KvmAuthException>()),
      );
      await expectLater(
        harness.service.startSession(deviceId: 'android-1', token: 'short'),
        throwsA(isA<KvmAuthException>()),
      );
      await harness.service.startSession(
        deviceId: 'android-1',
        token: _KvmHarness.token,
      );
      await expectLater(
        harness.service.startSession(
          deviceId: 'android-1',
          token: _KvmHarness.token,
        ),
        throwsA(isA<KvmAuthException>()),
      );
      await harness.service.stopSession();
      expect(harness.sessions.activeSession, isNull);
      expect(harness.transport.closedCount, 1);
      await expectLater(
        harness.service.processFrame(),
        throwsA(isA<KvmAuthException>()),
      );

      await harness.service.startSession(
        deviceId: 'android-1',
        token: _KvmHarness.token,
      );
      harness.now = harness.now.add(const Duration(minutes: 31));
      await expectLater(
        harness.service.processFrame(),
        throwsA(isA<KvmAuthException>()),
      );
      expect(harness.sessions.activeSession, isNull);
    });

    test('Privacy Curtain: локально, горячей клавишей и удалённо', () async {
      final harness = _KvmHarness();
      addTearDown(harness.dispose);
      await harness.service.startSession(
        deviceId: 'android-1',
        token: _KvmHarness.token,
      );
      await harness.service.togglePrivacyCurtain(source: 'hotkey');
      expect(harness.service.isCurtainEngaged, isTrue);
      expect(harness.curtain.engageCount, 1);
      final frame = await harness.service.processFrame();
      expect(frame.success, isTrue);
      expect(frame.curtainEngaged, isTrue);
      expect(harness.transport.sentFrames, hasLength(1));

      await expectLater(
        harness.service.handleRemoteCommand(
          deviceId: 'android-1',
          sessionToken: 'wrong-token-000000',
          command: 'curtain_toggle',
        ),
        throwsA(isA<KvmAuthException>()),
      );
      expect(harness.service.isCurtainEngaged, isTrue);

      await harness.service.handleRemoteCommand(
        deviceId: 'android-1',
        sessionToken: _KvmHarness.token,
        command: 'curtain_off',
      );
      expect(harness.service.isCurtainEngaged, isFalse);
      expect(harness.curtain.disengageCount, 1);

      await harness.service.handleRemoteCommand(
        deviceId: 'android-1',
        sessionToken: _KvmHarness.token,
        command: 'curtain_on',
      );
      expect(harness.service.isCurtainEngaged, isTrue);
      await harness.service.handleRemoteCommand(
        deviceId: 'android-1',
        sessionToken: _KvmHarness.token,
        command: 'curtain_toggle',
      );
      expect(harness.service.isCurtainEngaged, isFalse);
      await expectLater(
        harness.service.handleRemoteCommand(
          deviceId: 'android-1',
          sessionToken: _KvmHarness.token,
          command: 'reboot',
        ),
        throwsA(isA<KvmException>()),
      );

      await harness.service.togglePrivacyCurtain(source: 'local');
      expect(harness.service.isCurtainEngaged, isTrue);
      await harness.service.stopSession();
      expect(harness.service.isCurtainEngaged, isFalse);
      expect(harness.sessions.activeSession, isNull);
    });

    test('сенсорный ввод Android → enigo с координатами и лимитом', () async {
      final harness = _KvmHarness();
      addTearDown(harness.dispose);
      await harness.service.startSession(
        deviceId: 'android-1',
        token: _KvmHarness.token,
      );
      await expectLater(
        harness.service.handleInput(
          const KvmInputEvent(type: KvmInputType.touchDown, x: 0.5, y: 0.5),
        ),
        throwsA(isA<KvmException>()),
      );
      final frame = await harness.service.processFrame();
      expect(frame.success, isTrue);

      await harness.service.handleInput(
        const KvmInputEvent(type: KvmInputType.touchDown, x: 0.5, y: 0.25),
        sessionToken: _KvmHarness.token,
      );
      await harness.service.handleInput(
        const KvmInputEvent(type: KvmInputType.touchMove, x: 0.25, y: 0.5),
      );
      await harness.service.handleInput(
        const KvmInputEvent(type: KvmInputType.touchUp, x: 0.25, y: 0.5),
      );
      await harness.service.handleInput(
        const KvmInputEvent(
          type: KvmInputType.scroll,
          x: 0.5,
          y: 0.5,
          delta: 3,
        ),
      );
      await harness.service.handleInput(
        const KvmInputEvent(type: KvmInputType.keyTap, key: 'Enter'),
      );
      expect(harness.input.downs, hasLength(1));
      expect(harness.input.downs.single.x, 3200);
      expect(harness.input.downs.single.y, 360);
      expect(harness.input.moves.single.x, 2560);
      expect(harness.input.moves.single.y, 720);
      expect(harness.input.ups.single.x, 2560);
      expect(harness.input.ups.single.y, 720);
      expect(harness.input.scrollDeltas.single, 3);
      expect(harness.input.keys, <String>['Enter']);

      await expectLater(
        harness.service.handleInput(
          const KvmInputEvent(type: KvmInputType.keyTap, key: 'A'),
          sessionToken: 'wrong-token-000000',
        ),
        throwsA(isA<KvmAuthException>()),
      );

      final limited = _KvmHarness(
        config: const KvmConfig(maxInputEventsPerSecond: 2),
      );
      addTearDown(limited.dispose);
      await limited.service.startSession(
        deviceId: 'android-1',
        token: _KvmHarness.token,
      );
      await limited.service.processFrame();
      await limited.service.handleInput(
        const KvmInputEvent(type: KvmInputType.touchMove, x: 0.1, y: 0.1),
      );
      await limited.service.handleInput(
        const KvmInputEvent(type: KvmInputType.touchMove, x: 0.2, y: 0.2),
      );
      await expectLater(
        limited.service.handleInput(
          const KvmInputEvent(type: KvmInputType.touchMove, x: 0.3, y: 0.3),
        ),
        throwsA(isA<KvmException>()),
      );
    });

    test(
      'Panic Lock KVM останавливает сессию и закрывает экран шторой',
      () async {
        final harness = _KvmHarness();
        addTearDown(harness.dispose);
        await harness.service.startSession(
          deviceId: 'android-1',
          token: _KvmHarness.token,
        );
        await harness.service.processFrame();
        await harness.service.panicLock();
        expect(harness.service.isPanicLocked, isTrue);
        expect(harness.sessions.activeSession, isNull);
        expect(harness.service.isCurtainEngaged, isTrue);
        expect(harness.input.releaseAllCount, greaterThanOrEqualTo(1));
        await expectLater(
          harness.service.processFrame(),
          throwsA(isA<KvmException>()),
        );
        await harness.service.unlock();
        expect(harness.service.isPanicLocked, isFalse);
        expect(harness.service.isCurtainEngaged, isFalse);
      },
    );
  });
}

class _FakeKvmCapture implements KvmCaptureSource {
  int latencyMs = 8;
  int calls = 0;

  @override
  Future<CapturedFrame> capture() async {
    calls++;
    return CapturedFrame(
      monitorId: 'm2',
      imageBytes: Uint8List.fromList(<int>[1, 2, 3, 4]),
      width: 1280,
      height: 720,
      screenRect: const ScreenRect(
        left: 1920,
        top: 0,
        width: 2560,
        height: 1440,
      ),
      scaleFactor: 1.5,
      capturedAt: DateTime.utc(2026, 1, 1, 12),
      latencyMs: latencyMs,
    );
  }
}

class _FakeKvmEncoder implements KvmVideoEncoder {
  int encodeMs = 30;
  final List<KvmStreamProfile> profiles = <KvmStreamProfile>[];
  int resetCount = 0;

  @override
  String get backend => 'fake-nvenc';

  @override
  Future<EncodedKvmFrame> encode(
    CapturedFrame frame,
    KvmStreamProfile profile, {
    required int frameId,
  }) async {
    profiles.add(profile);
    return EncodedKvmFrame(
      frameId: frameId,
      bytes: Uint8List.fromList(<int>[9, 8, 7, frameId]),
      codec: profile.codec,
      width: profile.width,
      height: profile.height,
      isKeyFrame: frameId == 1,
      encodeMs: encodeMs,
      profile: profile,
    );
  }

  @override
  Future<void> reset() async {
    resetCount++;
  }
}

class _FakeKvmTransport implements KvmTransport {
  int networkMs = 35;
  int decodeMs = 15;
  int renderMs = 20;
  final List<EncodedKvmFrame> sentFrames = <EncodedKvmFrame>[];
  int connectCount = 0;
  int closedCount = 0;

  @override
  Future<void> connect(String deviceId) async {
    connectCount++;
  }

  @override
  Future<KvmTransportAck> send(
    EncodedKvmFrame frame, {
    required String sessionToken,
  }) async {
    sentFrames.add(frame);
    return KvmTransportAck(
      networkMs: networkMs,
      decodeMs: decodeMs,
      renderMs: renderMs,
    );
  }

  @override
  Future<void> close() async {
    closedCount++;
  }
}

class _FakeCurtain implements PrivacyCurtainController {
  bool _engaged = false;
  int engageCount = 0;
  int disengageCount = 0;

  @override
  bool get isEngaged => _engaged;

  @override
  Future<void> engage() async {
    engageCount++;
    _engaged = true;
  }

  @override
  Future<void> disengage() async {
    disengageCount++;
    _engaged = false;
  }

  @override
  Future<void> toggle() async {
    if (_engaged) {
      await disengage();
    } else {
      await engage();
    }
  }
}

class _FakeKvmInputSink implements KvmInputSink {
  final List<ScreenPoint> downs = <ScreenPoint>[];
  final List<ScreenPoint> moves = <ScreenPoint>[];
  final List<ScreenPoint> ups = <ScreenPoint>[];
  final List<ScreenPoint> scrolls = <ScreenPoint>[];
  final List<double> scrollDeltas = <double>[];
  final List<String> keys = <String>[];
  int releaseAllCount = 0;

  @override
  Future<void> pointerDown(double x, double y, {String button = 'left'}) async {
    downs.add(ScreenPoint(x, y));
  }

  @override
  Future<void> pointerMove(double x, double y) async {
    moves.add(ScreenPoint(x, y));
  }

  @override
  Future<void> pointerUp(double x, double y) async {
    ups.add(ScreenPoint(x, y));
  }

  @override
  Future<void> scroll(double delta, double x, double y) async {
    scrollDeltas.add(delta);
    scrolls.add(ScreenPoint(x, y));
  }

  @override
  Future<void> keyTap(String key) async {
    keys.add(key);
  }

  @override
  Future<void> releaseAll() async {
    releaseAllCount++;
  }
}

class _KvmHarness {
  _KvmHarness({KvmConfig config = const KvmConfig()}) {
    service = KvmService(
      capture: capture,
      encoder: encoder,
      transport: transport,
      sessions: sessions,
      curtain: curtain,
      inputSink: input,
      config: config,
      clock: () => now,
    );
  }

  static const String token = 'secret-token-0123456789';

  DateTime now = DateTime.utc(2026, 1, 1, 12);
  final _FakeKvmCapture capture = _FakeKvmCapture();
  final _FakeKvmEncoder encoder = _FakeKvmEncoder();
  final _FakeKvmTransport transport = _FakeKvmTransport();
  final _FakeCurtain curtain = _FakeCurtain();
  final _FakeKvmInputSink input = _FakeKvmInputSink();
  late final KvmSessionManager sessions = KvmSessionManager(
    authorizedDeviceIds: const <String>{'android-1'},
    clock: () => now,
  );
  late final KvmService service;

  Future<void> dispose() async {
    await service.stopSession();
  }
}
