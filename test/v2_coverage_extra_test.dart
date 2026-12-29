import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/v2/agent/voice_models.dart';
import 'package:lan_sync/v2/agent/voice_screen_agent.dart';
import 'package:lan_sync/v2/ai/ai_router_engine.dart';
import 'package:lan_sync/v2/pro/pro_modules.dart';
import 'package:lan_sync/v2/telegram/native_telegram_transport.dart';
import 'package:lan_sync/v2/telegram/telegram_bridge_service.dart';
import 'package:lan_sync/v2/telegram/telegram_session_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('NativeTelegramTransport', () {
    const channel = MethodChannel('lan_sync/telegram_test');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    setUp(() => messenger.setMockMethodCallHandler(channel, null));
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    test('весь контракт канала, обновления и ошибки', () async {
      final calls = <MethodCall>[];
      final updates = StreamController<dynamic>.broadcast();
      addTearDown(updates.close);
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        switch (call.method) {
          case 'listTopics':
            return <String>['#inbox_media', '#control'];
          case 'sendMessage':
          case 'editMessage':
          case 'uploadChunk':
            return <String, dynamic>{
              'messageId': 42,
              'topic': '#control',
              'timestampMs': 1700000000000,
            };
          case 'downloadChunk':
          case 'downloadChunkByAsset':
            return base64Encode(<int>[1, 2, 3]);
          default:
            return null;
        }
      });
      final transport = NativeTelegramTransport(
        channel: channel,
        updateStream: updates.stream,
      );
      final session = TelegramSessionData(
        authKeyBase64: base64Encode(List<int>.filled(32, 7)),
        userId: 99,
        dcId: 2,
        serverSaltBase64: base64Encode(<int>[1, 2]),
      );
      await transport.connect(session);
      expect(transport.isConnected, isTrue);
      expect((await transport.listTopics()), <String>[
        '#inbox_media',
        '#control',
      ]);
      await transport.ensureForumTopics(<String>['#control']);
      await transport.joinTopic('#control');
      final msg = await transport.sendMessage(
        topic: '#control',
        text: 'ping',
        replyToMessageId: 5,
      );
      expect(msg.messageId, 42);
      final edited = await transport.editMessage(
        topic: '#control',
        messageId: 42,
        text: 'pong',
      );
      expect(edited.topic, '#control');
      final uploaded = await transport.uploadChunk(
        topic: '#inbox_media',
        bytes: <int>[9, 8],
        seq: 1,
        assetId: 'a1',
        chunkIndex: 0,
        totalChunks: 1,
      );
      expect(uploaded.messageId, 42);
      expect(
        await transport.downloadChunk(topic: '#control', messageId: 42),
        <int>[1, 2, 3],
      );
      expect(
        await transport.downloadChunkByAsset(
          topic: '#inbox_media',
          assetId: 'a1',
          chunkIndex: 0,
        ),
        <int>[1, 2, 3],
      );

      final received = <TelegramIncomingUpdate>[];
      final sub = transport.updates.listen(received.add);
      addTearDown(sub.cancel);
      updates.add(<String, dynamic>{
        'messageId': 7,
        'topic': '#control',
        'bytes': base64Encode(<int>[4, 5]),
        'timestampMs': 1000,
      });
      updates.add(<String, dynamic>{
        'messageId': 8,
        'topic': '#control',
        'bytes': <int>[6],
        'timestampMs': 1001,
      });
      updates.add(<String, dynamic>{
        'messageId': 9,
        'topic': '#control',
        'bytes': <int>[1],
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(received, hasLength(3));
      expect(received.first.bytes, <int>[4, 5]);

      await transport.disconnect();
      expect(transport.isConnected, isFalse);
      await transport.dispose();
      await transport.dispose();
    });

    test('FLOOD_WAIT, сетевые ошибки и отсутствие плагина', () async {
      final transport = NativeTelegramTransport(channel: channel);
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'uploadChunk') {
          throw PlatformException(code: 'FLOOD_WAIT', message: '12');
        }
        if (call.method == 'sendMessage') {
          throw PlatformException(code: 'NETWORK', message: 'offline');
        }
        if (call.method == 'listTopics') {
          throw PlatformException(code: 'OTHER', message: 'boom');
        }
        return null;
      });
      await expectLater(
        transport.uploadChunk(topic: '#control', bytes: <int>[1], seq: 1),
        throwsA(isA<TelegramFloodWaitException>()),
      );
      await expectLater(
        transport.sendMessage(topic: '#control', text: 'x'),
        throwsA(
          isA<TelegramTransportException>().having(
            (e) => e.transient,
            'transient',
            isTrue,
          ),
        ),
      );
      await expectLater(
        transport.listTopics(),
        throwsA(isA<TelegramTransportException>()),
      );
      await expectLater(
        transport.downloadChunk(topic: '#control', messageId: 1),
        throwsA(isA<TelegramTransportException>()),
      );
      messenger.setMockMethodCallHandler(channel, null);
      await expectLater(
        transport.connect(
          TelegramSessionData(
            authKeyBase64: base64Encode(List<int>.filled(32, 1)),
          ),
        ),
        throwsA(isA<TelegramTransportException>()),
      );
      await transport.dispose();
    });
  });

  group('Voice platform adapters', () {
    test('recorder, TTS, WakeWord, VAD, Enigo и системные команды', () async {
      final calls = <MethodCall>[];
      Future<Object?> handler(MethodCall call) async {
        calls.add(call);
        switch (call.method) {
          case 'stopRecording':
            return Uint8List.fromList(<int>[1, 2, 3]);
          case 'speak':
            return <String, dynamic>{
              'cancelled': call.arguments['text'] == 'no',
            };
          case 'detectSpeech':
            return <dynamic>[
              <String, dynamic>{'startMs': 0, 'endMs': 100},
              <String, dynamic>{'startMs': 5, 'endMs': 5},
            ];
          default:
            return null;
        }
      }

      const audioChannel = MethodChannel('lan_sync/voice_audio_t');
      const ttsChannel = MethodChannel('lan_sync/voice_tts_t');
      const wakeChannel = MethodChannel('lan_sync/voice_wakeword_t');
      const vadChannel = MethodChannel('lan_sync/silero_vad_t');
      const inputChannel = MethodChannel('lan_sync/input_t');
      const sysChannel = MethodChannel('lan_sync/system_control_t');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      for (final ch in <String>[
        audioChannel.name,
        ttsChannel.name,
        wakeChannel.name,
        vadChannel.name,
        inputChannel.name,
        sysChannel.name,
      ]) {
        messenger.setMockMethodCallHandler(MethodChannel(ch), handler);
      }
      addTearDown(() {
        for (final ch in <String>[
          audioChannel.name,
          ttsChannel.name,
          wakeChannel.name,
          vadChannel.name,
          inputChannel.name,
          sysChannel.name,
        ]) {
          messenger.setMockMethodCallHandler(MethodChannel(ch), null);
        }
      });

      final recorder = MethodChannelAudioRecorderAdapter(channel: audioChannel);
      await recorder.start();
      expect(recorder.isRecording, isTrue);
      expect(await recorder.stop(), <int>[1, 2, 3]);
      await recorder.cancel();

      final sink = MethodChannelTtsAudioSink(channel: audioChannel);
      await sink.playWav(Uint8List.fromList(<int>[1]));
      await sink.stop();

      final tts = WinRtSpeechSynthesisAdapter(methodChannel: ttsChannel);
      final spoken = await tts.speak('привет');
      expect(spoken.spoken, isTrue);
      final cancelled = await tts.speak('no');
      expect(cancelled.cancelled, isTrue);
      final empty = await tts.speak('   ');
      expect(empty.spoken, isFalse);
      await tts.stop();

      final events = StreamController<dynamic>.broadcast();
      addTearDown(events.close);
      final wake = OpenWakeWordDetector(
        methodChannel: wakeChannel,
        eventStream: events.stream,
      );
      final detected = <String>[];
      final sub = wake.detections.listen(detected.add);
      addTearDown(sub.cancel);
      await wake.start();
      await wake.start();
      expect(wake.isRunning, isTrue);
      events.add('hey_jarvis');
      events.add(<String, dynamic>{'word': 'computer'});
      events.add(123);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(detected, <String>['hey_jarvis', 'computer']);
      await wake.dispose();
      expect(wake.isRunning, isFalse);

      final vad = SileroOnnxVad(channel: vadChannel);
      final segments = await vad.detect(Uint8List(320));
      expect(segments, hasLength(1));
      expect(segments.first.endMs, 100);

      final input = EnigoInputExecutor(channel: inputChannel);
      await input.moveMouse(1, 2);
      await input.click(3, 4, count: 0);
      await input.doubleClick(5, 6);
      await input.scroll(1, -1);
      await input.typeText('кириллица');
      await input.pressHotkey(<String>['ctrl', 'c']);
      await input.focusWindow('Блокнот');
      await input.emergencyStop();
      await input.dispose();
      expect(
        calls.where((c) => c.method == 'typeText').single.arguments['text'],
        'кириллица',
      );

      final bridge = MethodChannelSystemControlBridge(channel: sysChannel);
      await bridge.openFolder('C:/tmp');
      await bridge.changeVolume(10);
      await bridge.setMute(true);
      await bridge.schedulePowerAction(hibernate: true, minutes: 30);
      await bridge.lockWorkstation();
      await bridge.launchProgram('notepad.exe', <String>['a.txt']);
      expect(
        calls
            .where((c) => c.method == 'launchProgram')
            .single
            .arguments['program'],
        'notepad.exe',
      );
    });

    test('ошибки платформенных адаптеров', () async {
      const ch = MethodChannel('lan_sync/missing_v2_test');
      final recorder = MethodChannelAudioRecorderAdapter(channel: ch);
      await expectLater(recorder.start(), throwsA(isA<VoiceAgentException>()));
      await expectLater(recorder.stop(), throwsA(isA<VoiceAgentException>()));
      final tts = WinRtSpeechSynthesisAdapter(methodChannel: ch);
      await expectLater(tts.speak('x'), throwsA(isA<TtsException>()));
      final input = EnigoInputExecutor(channel: ch);
      await expectLater(
        input.typeText('x'),
        throwsA(isA<InputExecutionException>()),
      );
      final bridge = MethodChannelSystemControlBridge(channel: ch);
      await expectLater(
        bridge.openFolder('x'),
        throwsA(isA<SystemCommandException>()),
      );
      final uia = MethodChannelUiaTreeAdapter(channel: ch);
      await expectLater(uia.fetchTree(), throwsA(isA<VoiceAgentException>()));
      final window = MethodChannelWindowInfoProvider(channel: ch);
      await expectLater(
        window.foregroundWindow(),
        throwsA(isA<VoiceAgentException>()),
      );

      const xcapChannel = MethodChannel('lan_sync/screen_capture_test');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(xcapChannel, (call) async {
        if (call.method == 'listMonitors') {
          return <dynamic>[
            <String, dynamic>{
              'id': 'm1',
              'name': 'Main',
              'bounds': <String, dynamic>{
                'left': 0,
                'top': 0,
                'width': 1920,
                'height': 1080,
              },
              'scaleFactor': 1.5,
              'isPrimary': true,
            },
          ];
        }
        if (call.method == 'captureMonitor') {
          return <String, dynamic>{
            'bytes': Uint8List.fromList(<int>[1, 2, 3]),
            'width': 16,
            'height': 16,
            'latencyMs': 5,
            'scaleFactor': 1.5,
            'mimeType': 'image/png',
          };
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(xcapChannel, null));
      final xcap = XcapScreenCaptureAdapter(
        channel: xcapChannel,
        clock: () => DateTime.utc(2026),
      );
      final monitors = await xcap.listMonitors();
      expect(monitors, hasLength(1));
      expect(monitors.first.id, 'm1');
      final frame = await xcap.capture(monitors.first);
      expect(frame.width, 16);
      expect(frame.imagePixelToGlobal(0, 0), const ScreenPoint(0, 0));
      expect(frame.globalToImagePixel(0, 0), const ScreenPoint(0, 0));

      messenger.setMockMethodCallHandler(xcapChannel, (call) async => null);
      await expectLater(
        xcap.capture(monitors.first),
        throwsA(isA<ScreenCaptureException>()),
      );
      final missingXcap = XcapScreenCaptureAdapter(
        channel: const MethodChannel('lan_sync/xcap_missing'),
      );
      await expectLater(
        missingXcap.listMonitors(),
        throwsA(isA<ScreenCaptureException>()),
      );
    });
  });

  group('VLM adapters и подтверждение голосом', () {
    CapturedFrame frame({String mime = 'image/png'}) => CapturedFrame(
      monitorId: 'm1',
      imageBytes: Uint8List.fromList(
        mime == 'image/rgba' ? List<int>.filled(16, 128) : <int>[1, 2, 3, 4],
      ),
      width: 2,
      height: 2,
      screenRect: const ScreenRect(left: 0, top: 0, width: 100, height: 100),
      scaleFactor: 1,
      capturedAt: DateTime.utc(2026),
      mimeType: mime,
    );

    VlmRequest req({bool cloud = true, String mime = 'image/png'}) =>
        VlmRequest(
          prompt: 'click',
          frame: frame(mime: mime),
          marks: SetOfMarkResult(
            frame: frame(mime: mime),
            marks: const <SetOfMark>[],
            rows: 1,
            cols: 1,
          ),
          cloudAllowed: cloud,
          localOnly: false,
        );

    test('RemoteVlm Gemini/OpenRouter/Local с MockClient', () async {
      final gemini = RemoteVlmAdapter(
        provider: CloudVlmProvider.gemini,
        apiKeyProvider: () async => 'key',
        httpClient: MockClient((request) async {
          return http.Response(
            jsonEncode(<String, dynamic>{
              'candidates': <dynamic>[
                <String, dynamic>{
                  'content': <String, dynamic>{
                    'parts': <dynamic>[
                      <String, dynamic>{
                        'text': '{"summary":"ok","actions":[]}',
                      },
                    ],
                  },
                },
              ],
            }),
            200,
          );
        }),
      );
      expect((await gemini.analyze(req())).text, contains('ok'));
      expect(gemini.modelId, isNotEmpty);
      await expectLater(
        gemini.analyze(req(cloud: false)),
        throwsA(isA<VlmPrivacyBlockedException>()),
      );
      await expectLater(
        gemini.analyze(req(mime: 'image/rgba')),
        throwsA(isA<VlmException>()),
      );

      final openRouter = RemoteVlmAdapter(
        provider: CloudVlmProvider.openRouter,
        apiKeyProvider: () async => 'key',
        httpClient: MockClient((request) async {
          return http.Response(
            jsonEncode(<String, dynamic>{
              'choices': <dynamic>[
                <String, dynamic>{
                  'message': <String, dynamic>{'content': 'click mark 1'},
                },
              ],
            }),
            200,
          );
        }),
      );
      expect((await openRouter.analyze(req())).text, contains('click'));
      final noKey = RemoteVlmAdapter(
        provider: CloudVlmProvider.openRouter,
        apiKeyProvider: () async => null,
      );
      await expectLater(noKey.analyze(req()), throwsA(isA<VlmException>()));

      final local = LocalVlmAdapter(
        baseUrl: 'http://127.0.0.1:9/v1/',
        apiKey: 'k',
        httpClient: MockClient((request) async {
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
      expect((await local.analyze(req())).text, 'local ok');
      final localRgba = await local.analyze(req(mime: 'image/rgba'));
      expect(localRgba.local, isTrue);
      final failing = LocalVlmAdapter(
        httpClient: MockClient((request) async => http.Response('', 500)),
      );
      await expectLater(failing.analyze(req()), throwsA(isA<VlmException>()));
    });

    test('VoiceConfirmationAdapter и parseVoiceAnswer', () async {
      expect(
        VoiceConfirmationAdapter.parseVoiceAnswer('да, подтверждаю'),
        isTrue,
      );
      expect(VoiceConfirmationAdapter.parseVoiceAnswer('нет'), isFalse);
      expect(VoiceConfirmationAdapter.parseVoiceAnswer('???'), isNull);
      final recorder = _FakeRecorder(<int>[1, 2]);
      final stt = _FakeStt('да');
      final tts = _FakeTts();
      final adapter = VoiceConfirmationAdapter(
        recorder: recorder,
        stt: stt,
        tts: tts,
      );
      final result = await adapter.confirmByVoice(
        ConfirmationRequest(
          id: 'c1',
          command: 'delete',
          assessment: const DangerAssessment(
            kinds: <DangerKind>{DangerKind.deletion},
            reasons: <String>['delete'],
          ),
          createdAt: DateTime.utc(2026),
          timeout: const Duration(seconds: 1),
        ),
        listenDuration: const Duration(milliseconds: 1),
      );
      expect(result, isTrue);
      expect(tts.spoken, hasLength(1));
      expect(VoiceConfirmationAdapter.parseVoiceAnswer('yes please'), isTrue);
    });
  });

  group('AI discovery и downloader', () {
    test('Ollama/LM Studio discovery: успех, HTTP-ошибка, сеть', () async {
      final discovery = LocalProviderDiscoveryService(
        ollamaEndpoint: 'http://127.0.0.1:11434/',
        lmStudioEndpoint: 'http://127.0.0.1:1234/v1',
        client: MockClient((request) async {
          if (request.url.path.endsWith('/api/tags')) {
            return http.Response(
              jsonEncode(<String, dynamic>{
                'models': <dynamic>[
                  <String, dynamic>{'name': 'qwen3:8b', 'size': 123},
                  <String, dynamic>{'model': 'gemma3:4b'},
                  <String, dynamic>{'name': ''},
                ],
              }),
              200,
            );
          }
          return http.Response(
            jsonEncode(<String, dynamic>{
              'data': <dynamic>[
                <String, dynamic>{'id': 'local-model'},
              ],
            }),
            200,
          );
        }),
      );
      final servers = await discovery.discoverAll();
      expect(servers, hasLength(2));
      expect(servers[0].reachable, isTrue);
      expect(servers[0].models, hasLength(2));
      expect(servers[1].reachable, isTrue);
      expect(servers[1].models.single.name, 'local-model');

      final failing = LocalProviderDiscoveryService(
        client: MockClient((request) async => http.Response('err', 500)),
      );
      expect((await failing.discoverAll()).every((s) => !s.reachable), isTrue);
      final throwing = LocalProviderDiscoveryService(
        client: MockClient((request) async => throw const SocketException('x')),
      );
      final failed = await throwing.discoverAll();
      expect(failed.every((s) => s.error != null), isTrue);
    });

    test('HttpModelDownloader: скачивание, resume 416, ошибки', () async {
      final dir = await Directory.systemTemp.createTemp('lansync_model_dl_');
      addTearDown(() => dir.delete(recursive: true));
      const model = LocalModelInfo(
        id: 'm1',
        displayName: 'M1',
        family: 'test',
        parametersBillions: 1,
        quantization: 'Q4',
        fileSizeBytes: 4,
        vramBytes: 1,
        ramBytes: 1,
        contextLength: 1024,
        supportsVision: false,
        androidFriendly: true,
        downloadUrl: 'https://example.test/model.gguf',
      );
      final downloader = HttpModelDownloader(
        client: MockClient((request) async {
          if (request.headers['range'] == 'bytes=4-') {
            return http.Response('', 416);
          }
          return http.Response.bytes(<int>[1, 2, 3, 4], 200);
        }),
      );
      final target = '${dir.path}/model.gguf';
      final events = await downloader
          .download(model, destinationPath: target)
          .toList();
      expect(events.last.done, isTrue);
      expect(await File(target).readAsBytes(), <int>[1, 2, 3, 4]);

      final part = File('$target.part');
      await part.writeAsBytes(<int>[5, 6, 7, 8]);
      final resumed = await downloader
          .download(model, destinationPath: target)
          .toList();
      expect(resumed.last.resumed, isTrue);
      expect(await File(target).readAsBytes(), <int>[5, 6, 7, 8]);

      await expectLater(
        downloader
            .download(
              const LocalModelInfo(
                id: 'no-url',
                displayName: 'No',
                family: 't',
                parametersBillions: 1,
                quantization: 'Q4',
                fileSizeBytes: 1,
                vramBytes: 1,
                ramBytes: 1,
                contextLength: 1,
                supportsVision: false,
                androidFriendly: true,
              ),
              destinationPath: target,
            )
            .toList(),
        throwsA(
          isA<ModelDownloadException>().having(
            (e) => e.code,
            'code',
            'missing_url',
          ),
        ),
      );
      final httpError = HttpModelDownloader(
        client: MockClient((request) async => http.Response('', 404)),
      );
      await expectLater(
        httpError.download(model, destinationPath: target).toList(),
        throwsA(
          isA<ModelDownloadException>().having(
            (e) => e.code,
            'code',
            'http_404',
          ),
        ),
      );
      final limited = HttpModelDownloader(
        client: MockClient(
          (request) async => http.Response.bytes(<int>[1, 2, 3], 200),
        ),
      );
      await expectLater(
        limited.download(model, destinationPath: target, maxBytes: 2).toList(),
        throwsA(
          isA<ModelDownloadException>().having(
            (e) => e.code,
            'code',
            'limit_exceeded',
          ),
        ),
      );
    });

    test('AiRouter CRUD/экспорт/реордер/ключи', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final store = InMemorySecretStore();
      addTearDown(db.close);
      final router = AiRouterEngine(db: db, secretStore: store);
      final p1 = await router.saveProvider(
        const AiProviderConfig(
          id: 'p1',
          kind: AiProviderKind.gemini,
          name: 'G',
          priority: 50,
        ),
        apiKey: 'secret-1',
      );
      final p2 = await router.saveProvider(
        const AiProviderConfig(
          id: 'p2',
          kind: AiProviderKind.groq,
          name: 'Q',
          priority: 60,
        ),
        apiKey: 'secret-2',
      );
      expect(p1.apiKeySecretRef, isNotNull);
      expect(await router.readProviderApiKey('p1'), 'secret-1');
      final exported = await router.exportProvidersJson();
      expect(exported, isNot(contains('secret-1')));
      expect(exported, contains('gemini'));
      await router.reorderProviders(<String>['p2', 'p1']);
      final providers = await router.listProviders();
      expect(providers.first.id, 'p2');
      expect(providers[1].id, 'p1');
      await router.setActiveProvider('p1');
      expect(await router.activeProviderId(), 'p1');
      await router.deleteProviderApiKey('p1');
      expect(await store.read(p1.apiKeySecretRef!), isNull);
      await router.deleteProvider('p2');
      expect(await router.listProviders(), hasLength(1));
      final imported = await router.importProvidersJson(
        jsonEncode(<dynamic>[
          <String, dynamic>{
            'id': 'imp',
            'kind': 'ollama',
            'name': 'Local',
            'modelId': 'qwen',
          },
        ]),
      );
      expect(imported, 1);
      expect(await router.readProviderApiKey(p2.apiKeySecretRef!), isNull);
    });
  });

  group('Pro platform adapters', () {
    test('Continuity clipboard канал/события/ошибки', () async {
      const ch = MethodChannel('lan_sync/clipboard_cov');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final events = StreamController<dynamic>.broadcast();
      addTearDown(events.close);
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(ch, (call) async {
        calls.add(call);
        switch (call.method) {
          case 'readText':
            return 'hello';
          case 'readImage':
            return Uint8List.fromList(<int>[1, 2]);
          default:
            return null;
        }
      });
      addTearDown(() => messenger.setMockMethodCallHandler(ch, null));
      final adapter = MethodChannelContinuityClipboardAdapter(
        platformName: 'test',
        channelName: ch.name,
        eventChannelName: 'unused',
        methodChannel: ch,
        eventStream: events.stream,
      );
      final changes = <ClipboardChange>[];
      final sub = adapter.changes.listen(changes.add);
      addTearDown(sub.cancel);
      await adapter.startListening();
      await adapter.startListening();
      events.add('text');
      events.add(<String, dynamic>{
        'image': Uint8List.fromList(<int>[1, 2, 3]),
        'width': 2,
        'height': 3,
        'timestampMs': 1700000000000,
      });
      events.add(<String, dynamic>{'text': 'map text'});
      events.add(42);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(changes.length, 3);
      expect(changes[0].toPayload()?.text, 'text');
      expect(changes[1].imageBytes, isNotNull);
      expect(changes[2].toPayload()?.text, 'map text');
      expect(await adapter.readText(), 'hello');
      expect(await adapter.readImage(), <int>[1, 2]);
      await adapter.writeText('x');
      await adapter.writeImage(Uint8List.fromList(<int>[1]));
      await adapter.clear();
      await adapter.stopListening();
      await adapter.dispose();
      expect(calls.any((c) => c.method == 'writeText'), isTrue);

      final missing = MethodChannelContinuityClipboardAdapter(
        platformName: 'missing',
        channelName: 'lan_sync/clipboard_missing_cov',
        eventChannelName: 'unused',
      );
      await expectLater(
        missing.startListening(),
        throwsA(isA<ContinuityClipboardException>()),
      );
      await expectLater(
        missing.readText(),
        throwsA(isA<ContinuityClipboardException>()),
      );
      await expectLater(
        missing.clear(),
        throwsA(isA<ContinuityClipboardException>()),
      );
    });

    test('Trip Guard каналы телеметрии, #control и Panic Lock', () async {
      const telemetryCh = MethodChannel('lan_sync/pro_telemetry_cov');
      const controlCh = MethodChannel('lan_sync/control_channel_cov');
      const panicCh = MethodChannel('lan_sync/panic_cov');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(telemetryCh, (call) async {
        return <String, dynamic>{
          'cpuPercent': 12.5,
          'cpuTempC': 55.0,
          'memoryUsedPercent': 40.0,
          'diskFreeBytes': 1000000000,
          'batteryPercent': 80,
          'stuckProcesses': const <dynamic>[],
        };
      });
      messenger.setMockMethodCallHandler(controlCh, (call) async => null);
      messenger.setMockMethodCallHandler(panicCh, (call) async => null);
      addTearDown(() {
        messenger.setMockMethodCallHandler(telemetryCh, null);
        messenger.setMockMethodCallHandler(controlCh, null);
        messenger.setMockMethodCallHandler(panicCh, null);
      });

      final telemetry = MethodChannelTelemetryProvider(
        channel: telemetryCh,
        clock: () => DateTime.utc(2026),
      );
      final snapshot = await telemetry.read();
      expect(snapshot.cpuTempC, closeTo(55.0, 0.01));
      expect(snapshot.batteryPercent, 80);
      expect(snapshot.memoryUsedPercent, 40);

      final publisher = IrohControlPublisher(channel: controlCh);
      await publisher.publishStatus(<String, dynamic>{'ok': true});
      await publisher.publishAlarm(
        ControlAlarm(
          type: 'test',
          message: 'alarm',
          timestamp: DateTime.utc(2026),
        ),
      );
      final panic = MethodChannelPanicLockHandler(channel: panicCh);
      await panic.execute();

      final missingTelemetry = MethodChannelTelemetryProvider(
        channel: const MethodChannel('lan_sync/missing_telemetry_cov'),
      );
      await expectLater(
        missingTelemetry.read(),
        throwsA(isA<TripGuardException>()),
      );
      await expectLater(
        IrohControlPublisher(
          channel: const MethodChannel('lan_sync/missing_control_cov'),
        ).publishStatus(const <String, dynamic>{}),
        throwsA(isA<TripGuardException>()),
      );
      await expectLater(
        MethodChannelPanicLockHandler(
          channel: const MethodChannel('lan_sync/missing_panic_cov'),
        ).execute(),
        throwsA(isA<TripGuardException>()),
      );
    });

    test('KVM и Screen Recall платформенные адаптеры', () async {
      const encCh = MethodChannel('lan_sync/kvm_encoder_cov');
      const decCh = MethodChannel('lan_sync/kvm_decoder_cov');
      const kvmCh = MethodChannel('lan_sync/kvm_cov');
      const irohCh = MethodChannel('lan_sync/iroh_cov');
      const recallCh = MethodChannel('lan_sync/recall_cov');
      const ocrCh = MethodChannel('lan_sync/ocr_cov');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(encCh, (call) async {
        return <String, dynamic>{
          'bytes': Uint8List.fromList(<int>[1, 2, 3]),
          'width': 1920,
          'height': 1080,
          'keyFrame': true,
          'encodeMs': 4,
        };
      });
      messenger.setMockMethodCallHandler(decCh, (call) async {
        return Uint8List.fromList(<int>[4, 5]);
      });
      messenger.setMockMethodCallHandler(kvmCh, (call) async => null);
      messenger.setMockMethodCallHandler(irohCh, (call) async {
        if (call.method == 'sendFrame') {
          return <String, dynamic>{
            'networkMs': 2,
            'decodeMs': 3,
            'renderMs': 1,
          };
        }
        return null;
      });
      messenger.setMockMethodCallHandler(recallCh, (call) async {
        return <String, dynamic>{
          'rgba': Uint8List(16),
          'width': 2,
          'height': 2,
          'monitorId': 'm1',
          'window': <String, dynamic>{
            'processName': 'notepad.exe',
            'title': 'Test',
          },
        };
      });
      messenger.setMockMethodCallHandler(ocrCh, (call) async {
        return <String, dynamic>{
          'text': 'распознанный текст',
          'confidence': 0.9,
          'engine': 'native-ocr',
        };
      });
      addTearDown(() {
        for (final ch in <MethodChannel>[
          encCh,
          decCh,
          kvmCh,
          irohCh,
          recallCh,
          ocrCh,
        ]) {
          messenger.setMockMethodCallHandler(ch, null);
        }
      });

      final profile = KvmStreamProfile.ladder.first;
      final encoder = NvencMediaFoundationEncoder(channel: encCh);
      expect(encoder.backend, isNotEmpty);
      final frame = CapturedFrame(
        monitorId: 'm1',
        imageBytes: Uint8List.fromList(<int>[1, 2, 3, 4]),
        width: 1920,
        height: 1080,
        screenRect: const ScreenRect(
          left: 0,
          top: 0,
          width: 1920,
          height: 1080,
        ),
        scaleFactor: 1,
        capturedAt: DateTime.utc(2026),
      );
      final encoded = await encoder.encode(frame, profile, frameId: 7);
      expect(encoded.frameId, 7);
      expect(encoded.isKeyFrame, isTrue);
      await encoder.reset();

      final decoder = AndroidMediaCodecKvmDecoder(channel: decCh);
      expect(await decoder.decode(encoded), <int>[4, 5]);

      final transport = IrohQuicKvmTransport(channel: irohCh);
      await transport.connect('android-1');
      final ack = await transport.send(encoded, sessionToken: 'token');
      expect(ack.networkMs, 2);
      expect(ack.decodeMs, 3);
      expect(ack.renderMs, 1);
      await transport.close();

      final curtain = PlatformPrivacyCurtain(channel: kvmCh);
      await curtain.engage();
      expect(curtain.isEngaged, isTrue);
      await curtain.toggle();
      expect(curtain.isEngaged, isFalse);
      await curtain.disengage();

      final recall = MethodChannelRecallCaptureSource(channel: recallCh);
      final captured = await recall.capture();
      expect(captured?.width, 2);
      expect(captured?.window.processName, 'notepad.exe');
      final ocr = MethodChannelOcrAdapter(channel: ocrCh);
      final result = await ocr.recognize(
        Uint8List.fromList(<int>[1]),
        mimeType: 'image/png',
      );
      expect(result.text, contains('текст'));
      expect(result.confidence, 0.9);

      final missingKvm = PlatformPrivacyCurtain(
        channel: const MethodChannel('lan_sync/kvm_missing_cov'),
      );
      await expectLater(missingKvm.engage(), throwsA(isA<KvmException>()));
      await expectLater(
        IrohQuicKvmTransport(
          channel: const MethodChannel('lan_sync/iroh_missing_cov'),
        ).connect('x'),
        throwsA(isA<KvmException>()),
      );
      await expectLater(
        MethodChannelRecallCaptureSource(
          channel: const MethodChannel('lan_sync/recall_missing_cov'),
        ).capture(),
        throwsA(isA<RecallCaptureException>()),
      );
      await expectLater(
        MethodChannelOcrAdapter(
          channel: const MethodChannel('lan_sync/ocr_missing_cov'),
        ).recognize(Uint8List(1), mimeType: 'image/png'),
        throwsA(isA<RecallOcrException>()),
      );
    });

    test('HttpGitHubReleaseClient: stable/beta/ошибки/downloadAsset', () async {
      Map<String, dynamic> releaseJson({
        bool draft = false,
        bool prerelease = false,
        bool withAssets = true,
      }) => <String, dynamic>{
        'tag_name': 'v5.0.0',
        'draft': draft,
        'prerelease': prerelease,
        'assets': withAssets
            ? <dynamic>[
                <String, dynamic>{
                  'name': 'lan-sync-update.json',
                  'browser_download_url': 'https://github.com/x/y/releases/download/v5/lan-sync-update.json',
                  'size': 10,
                },
                <String, dynamic>{
                  'name': 'http-asset.bin',
                  'browser_download_url': 'http://insecure.example/a',
                },
              ]
            : const <dynamic>[],
      };

      final client = HttpGitHubReleaseClient(
        httpClient: MockClient((request) async {
          if (request.url.path.contains('/releases/latest')) {
            return http.Response(jsonEncode(releaseJson()), 200);
          }
          if (request.url.path.endsWith('/releases')) {
            return http.Response(
              jsonEncode(<dynamic>[
                releaseJson(draft: true),
                releaseJson(prerelease: true),
                releaseJson(),
              ]),
              200,
            );
          }
          if (request.url.path.contains('notfound')) {
            return http.Response('', 404);
          }
          if (request.url.path.contains('download')) {
            return http.Response.bytes(<int>[1, 2, 3], 200);
          }
          return http.Response('', 500);
        }),
      );
      final stable = await client.fetchLatest(
        repository: 'thodstein/lan-sync',
        channel: SelfUpdateChannel.stable,
      );
      expect(stable.tagName, 'v5.0.0');
      expect(stable.assets, hasLength(1));
      final beta = await client.fetchLatest(
        repository: 'thodstein/lan-sync',
        channel: SelfUpdateChannel.beta,
      );
      expect(beta.tagName, 'v5.0.0');

      final asset = stable.assets.values.single;
      expect(await client.downloadAsset(asset, maxBytes: 10), <int>[1, 2, 3]);
      await expectLater(
        client.downloadAsset(asset, maxBytes: 2),
        throwsA(isA<SelfUpdateException>()),
      );
      await expectLater(
        client.downloadAsset(
          const RemoteReleaseAsset(
            name: 'x',
            downloadUrl: 'http://insecure.example/a',
            size: 1,
          ),
          maxBytes: 10,
        ),
        throwsA(isA<SelfUpdateException>()),
      );

      final badStable = HttpGitHubReleaseClient(
        httpClient: MockClient(
          (request) async =>
              http.Response(jsonEncode(releaseJson(prerelease: true)), 200),
        ),
      );
      await expectLater(
        badStable.fetchLatest(
          repository: 'thodstein/lan-sync',
          channel: SelfUpdateChannel.stable,
        ),
        throwsA(isA<SelfUpdateException>()),
      );
      final badBeta = HttpGitHubReleaseClient(
        httpClient: MockClient(
          (request) async => http.Response(
            jsonEncode(<dynamic>[releaseJson(draft: true)]),
            200,
          ),
        ),
      );
      await expectLater(
        badBeta.fetchLatest(
          repository: 'thodstein/lan-sync',
          channel: SelfUpdateChannel.beta,
        ),
        throwsA(isA<SelfUpdateException>()),
      );
      final notFound = HttpGitHubReleaseClient(
        httpClient: MockClient((request) async => http.Response('', 404)),
      );
      await expectLater(
        notFound.fetchLatest(
          repository: 'thodstein/lan-sync',
          channel: SelfUpdateChannel.stable,
        ),
        throwsA(isA<SelfUpdateException>()),
      );
      final serverError = HttpGitHubReleaseClient(
        httpClient: MockClient((request) async => http.Response('', 503)),
      );
      await expectLater(
        serverError.fetchLatest(
          repository: 'thodstein/lan-sync',
          channel: SelfUpdateChannel.stable,
        ),
        throwsA(isA<SelfUpdateException>()),
      );
    });
  });

  group('ProCommon', () {
    test('шифрование/расшифровка и ошибки конверта', () async {
      final cipher = AesGcmProCipher(List<int>.generate(32, (i) => i));
      final encrypted = await cipher.encrypt(<int>[1, 2, 3], aad: <int>[4, 5]);
      expect(await cipher.decrypt(encrypted, aad: <int>[4, 5]), <int>[1, 2, 3]);
      await expectLater(
        cipher.decrypt(encrypted, aad: <int>[9]),
        throwsA(isA<ProCryptoException>()),
      );
      await expectLater(
        cipher.decrypt(<int>[1, 2]),
        throwsA(isA<ProCryptoException>()),
      );
      final text = await cipher.encryptString('привет');
      expect(await cipher.decryptString(text), 'привет');
      expect(decodeJsonMap('{"a":1}'), <String, dynamic>{'a': 1});
      expect(decodeJsonMap('bad'), isNull);
      expect(randomHexId(4), hasLength(8));
      final wav = encodePcm16Wav(<int>[1, 2, 3, 4]);
      expect(String.fromCharCodes(wav.sublist(0, 4)), 'RIFF');
      expect(() => AesGcmProCipher(<int>[1, 2]), throwsArgumentError);
    });
  });
}

class _FakeRecorder implements AudioRecorderAdapter {
  _FakeRecorder(this.bytes);
  final List<int> bytes;
  bool _recording = false;
  @override
  bool get isRecording => _recording;
  @override
  Future<void> start() async => _recording = true;
  @override
  Future<Uint8List> stop() async {
    _recording = false;
    return Uint8List.fromList(bytes);
  }

  @override
  Future<void> cancel() async => _recording = false;
}

class _FakeStt implements SpeechToTextAdapter {
  _FakeStt(this.text);
  final String text;
  @override
  String get engineId => 'fake';
  @override
  bool get isOffline => true;
  @override
  Future<SttResult> transcribe(SttRequest request) async =>
      SttResult(text: text, engine: 'fake', offline: true, latencyMs: 1);
  @override
  Future<void> cancel() async {}
}

class _FakeTts implements TtsAdapter {
  final List<String> spoken = <String>[];
  @override
  String get engineId => 'fake-tts';
  @override
  Future<TtsResult> speak(
    String text, {
    TtsOptions options = const TtsOptions(),
  }) async {
    spoken.add(text);
    return TtsResult(text: text, engine: engineId, latencyMs: 1, spoken: true);
  }

  @override
  Future<void> stop() async {}
}
