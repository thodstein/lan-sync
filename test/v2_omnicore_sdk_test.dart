import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/v2/omnicore/omnicore_container.dart';
import 'package:lan_sync/v2/power/power_management_service.dart'
    show PowerTransitionAction;
// ignore: depend_on_referenced_packages
import 'package:omnicore_sdk/omnicore_sdk.dart';

/// Тестовый CoreHost в режиме OmniCore (в памяти).
class _HostCore implements CoreHost {
  final Map<String, String> _values = <String, String>{};
  final Map<String, String> _secrets = <String, String>{};
  final StreamController<HostEvent> _events =
      StreamController<HostEvent>.broadcast();
  final DateTime Function() _clock;

  _HostCore(this._clock);

  @override
  ModuleHostMode get hostMode => ModuleHostMode.omniCoreHost;

  @override
  Future<String?> readValue(String key) async => _values[key];

  @override
  Future<void> writeValue(String key, String value) async {
    _values[key] = value;
  }

  @override
  Future<void> deleteValue(String key) async {
    _values.remove(key);
  }

  @override
  Future<String?> readSecret(String key) async => _secrets[key];

  @override
  Future<void> writeSecret(String key, String? value) async {
    if (value == null) {
      _secrets.remove(key);
    } else {
      _secrets[key] = value;
    }
  }

  @override
  Future<void> emitEvent(
    String type, [
    Map<String, Object?> payload = const <String, Object?>{},
  ]) async {
    _events.add(
      HostEvent(
        type: type,
        timestampMs: _clock().millisecondsSinceEpoch,
        payload: payload,
      ),
    );
  }

  @override
  Stream<HostEvent> get events => _events.stream;

  @override
  Future<List<int>> deriveNamespaceKey(
    String namespace,
    String label, {
    int length = 32,
  }) async {
    final seed = utf8.encode('$namespace|$label');
    return List<int>.generate(
      length,
      (index) => (seed[index % seed.length] + index) & 0xff,
    );
  }

  Future<void> dispose() => _events.close();
}

void main() {
  final fixedTime = DateTime.utc(2026, 1, 15, 12);

  group('ModuleManifest', () {
    test('канонический манифест LAN Sync валиден', () {
      final manifest = buildLanSyncManifest();
      expect(validateLanSyncManifest(manifest), isEmpty);
      expect(manifest.moduleId, 'lansync');
      expect(manifest.cryptoNamespace, 'lansync');
      expect(manifest.telegramTopics, <String>[
        '#inbox_media',
        '#index_sync',
        '#on_demand',
        '#control',
        '#ai_chat',
      ]);
      expect(manifest.privacyDefault['Документы'], PrivacyLevel.strictLocal);
      expect(manifest.privacyDefault['Личное'], PrivacyLevel.strictLocal);
      expect(manifest.privacyDefault['Семья'], PrivacyLevel.strictLocal);
      expect(
        manifest.privacyDefault['Обычные фото'],
        PrivacyLevel.sanitizedCloud,
      );
      expect(manifest.aiSlotRequest, AiSlotRequest.p2Background);
    });

    test('строгая JSON-сериализация roundtrip', () {
      final manifest = ModuleManifest.lanSync();
      final json = manifest.toJson();
      final restored = ModuleManifest.fromJson(json);
      expect(restored, manifest);
      final restoredString = ModuleManifest.fromJsonString(
        manifest.toJsonString(),
      );
      expect(restoredString, manifest);
      expect(
        ModuleManifest.lanSync(),
        isA<ModuleManifest>().having((m) => m.isValid, 'isValid', isTrue),
      );
    });

    test('отклоняет неизвестные/пропущенные поля и невалидные значения', () {
      final base = ModuleManifest.lanSync().toJson();

      final withUnknown = Map<String, Object?>.from(base)
        ..['secretBackdoor'] = true;
      expect(() => ModuleManifest.fromJson(withUnknown), throwsFormatException);

      final missing = Map<String, Object?>.from(base)..remove('capabilities');
      expect(() => ModuleManifest.fromJson(missing), throwsFormatException);

      final badEnum = Map<String, Object?>.from(base)
        ..['aiSlotRequest'] = 'P0_SUPER';
      expect(() => ModuleManifest.fromJson(badEnum), throwsFormatException);

      final badPrivacy = Map<String, Object?>.from(base)
        ..['privacyDefault'] = <String, Object?>{'Документы': 'NOT_A_LEVEL'};
      expect(() => ModuleManifest.fromJson(badPrivacy), throwsFormatException);

      final badTopics = Map<String, Object?>.from(base)
        ..['telegramTopics'] = <String>['#inbox_media', '#inbox_media'];
      expect(() => ModuleManifest.fromJson(badTopics), throwsFormatException);

      final badModuleId = Map<String, Object?>.from(base)
        ..['moduleId'] = 'Bad-ID';
      expect(() => ModuleManifest.fromJson(badModuleId), throwsFormatException);

      final badVersion = Map<String, Object?>.from(base)
        ..['version'] = 'version-two';
      expect(() => ModuleManifest.fromJson(badVersion), throwsFormatException);

      expect(
        () => ModuleManifest.fromJsonString('{not json'),
        throwsFormatException,
      );
      expect(() => ModuleManifest.fromJsonString('[]'), throwsFormatException);
    });

    test('контейнер отклоняет манифест с нарушениями LAN Sync', () {
      final manifest = buildLanSyncManifest();
      final broken = ModuleManifest(
        moduleId: manifest.moduleId,
        cryptoNamespace: 'other',
        telegramTopics: const <String>['#inbox_media', '#control', '#extra'],
        privacyDefault: const <String, PrivacyLevel>{
          'Документы': PrivacyLevel.fullCloud,
          'Личное': PrivacyLevel.strictLocal,
          'Семья': PrivacyLevel.strictLocal,
          'Обычные фото': PrivacyLevel.fullCloud,
        },
        aiSlotRequest: AiSlotRequest.p0Foreground,
        version: manifest.version,
        capabilities: const <String>['offline_cache'],
      );
      final errors = validateLanSyncManifest(broken);
      expect(errors.any((e) => e.contains('cryptoNamespace')), isTrue);
      expect(errors.any((e) => e.contains('#index_sync')), isTrue);
      expect(errors.any((e) => e.contains('#extra')), isTrue);
      expect(errors.any((e) => e.contains('Документы')), isTrue);
      expect(errors.any((e) => e.contains('Обычные фото')), isTrue);
      expect(errors.any((e) => e.contains('P2_BACKGROUND')), isTrue);
      expect(errors.any((e) => e.contains('telegram_bridge')), isTrue);

      final container = OmniCoreContainer(
        mode: ModuleHostMode.standalone,
        manifest: broken,
      );
      expect(container.validate(), isNotEmpty);
      expect(() => container.resolve(), throwsFormatException);
    });
  });

  group('OmniCoreContainer: режим хоста', () {
    late _HostCore core;
    late InMemoryPowerHost power;
    late InMemoryVramOrchestrator vram;
    late InMemoryAiRouter ai;
    late InMemoryTelegramTransport telegram;
    late InMemoryVoiceHost voice;
    late InMemoryClipboardHost clipboard;
    late InMemoryProHost pro;
    late OmniCoreContainer container;
    late OmniCoreModuleAdapter adapter;

    setUp(() {
      core = _HostCore(() => fixedTime);
      power = InMemoryPowerHost(clock: () => fixedTime);
      vram = InMemoryVramOrchestrator(totalMb: 4096, clock: () => fixedTime);
      ai = InMemoryAiRouter(clock: () => fixedTime);
      telegram = InMemoryTelegramTransport(clock: () => fixedTime);
      voice = InMemoryVoiceHost(clock: () => fixedTime);
      clipboard = InMemoryClipboardHost(clock: () => fixedTime);
      pro = InMemoryProHost(clock: () => fixedTime);
      container = OmniCoreContainer(
        mode: ModuleHostMode.omniCoreHost,
        manifest: buildLanSyncManifest(),
        coreHost: core,
        powerHost: power,
        vramOrchestrator: vram,
        aiRouter: ai,
        telegramTransport: telegram,
        voiceHost: voice,
        clipboardHost: clipboard,
        proHost: pro,
        clock: () => fixedTime,
      );
      adapter = container.resolve() as OmniCoreModuleAdapter;
    });

    tearDown(() async {
      await core.dispose();
      await vram.dispose();
      await telegram.dispose();
      await voice.dispose();
      await clipboard.dispose();
    });

    test('resolve возвращает адаптер и делегирует хостам', () async {
      expect(container.mode, ModuleHostMode.omniCoreHost);
      expect(adapter.mode, ModuleHostMode.omniCoreHost);
      expect(identical(container.resolve(), adapter), isTrue);

      final events = <HostEvent>[];
      final sub = adapter.events.listen(events.add);
      await adapter.initialize();
      await Future<void>.delayed(Duration.zero);
      expect(events.single.type, 'module.initialized');
      expect(events.single.payload['mode'], 'omnicore_host');
      await sub.cancel();

      await adapter.writeValue('k', 'v');
      expect(await adapter.readValue('k'), 'v');
      final key1 = await adapter.deriveKey('label');
      final key2 = await core.deriveNamespaceKey('lansync', 'label');
      expect(key1, key2);

      final report = await adapter.configurePower(
        const PowerSetupRequest(
          consentGranted: true,
          nextWakeAtMs: 1234567890000,
        ),
      );
      expect(report.ok, isTrue);
      expect(power.setupRequests, hasLength(1));
      expect(power.hibernateEnabled, isTrue);
      expect(power.rtcWakeConfigured, isTrue);
      expect(power.wakeTaskName, 'LanSyncPowerService');

      final lease = await adapter.acquireAiSlot(requestedMb: 512);
      expect(lease.granted, isTrue);
      expect(lease.exclusive, isFalse);
      expect(lease.grantedMb, 512);
      await adapter.releaseAiSlot();

      await adapter.setPowerExecutionState(
        const PowerExecutionState(
          systemRequired: true,
          displayRequired: false,
          continuous: true,
        ),
      );
      expect(power.lastExecutionState?.displayRequired, isFalse);

      await adapter.ensureTelegramTopics();
      expect(
        await telegram.listTopics(),
        containsAll(LanSyncManifestDefaults.telegramTopics),
      );
      final sent = await adapter.sendTelegramMessage(
        topic: '#control',
        text: 'ping',
      );
      expect(sent.topic, '#control');
      final upload = await adapter.uploadTelegramChunk(
        topic: '#inbox_media',
        assetId: 'asset-1',
        chunkIndex: 0,
        totalChunks: 1,
        bytes: <int>[1, 2, 3],
      );
      expect(await adapter.downloadTelegramChunk(upload), <int>[1, 2, 3]);

      final transcript = await adapter.pushToTalk(<int>[
        1,
        2,
        3,
        4,
      ], language: 'ru');
      expect(transcript.text, isNotEmpty);
      final screen = await adapter.captureScreen(
        allowCloud: true,
        windowTitle: 'Блокнот',
      );
      expect(screen.captured, isFalse);
      expect(screen.redacted, isTrue);

      final clip = await adapter.putClipboard(
        'password=hunter2',
        sensitive: true,
      );
      expect(clip.sensitive, isTrue);
      expect(clip.text, isNot(contains('hunter2')));
      await adapter.panicLock();
      expect(await clipboard.current(), isNull);

      expect(await adapter.proModules(), hasLength(7));
    });

    test(
      'гарды: не запускает вторую Session 0 и не захватывает эксклюзивно',
      () async {
        final before = await adapter.verifyHostInvariants();
        expect(before.ok, isTrue);
        expect(before.hostOwnsPowerService, isTrue);
        expect(before.noSecondSession0Service, isTrue);
        expect(before.noExclusiveVram, isTrue);
        expect(before.noExclusiveMicrophone, isTrue);
        expect(before.noExclusiveScreen, isTrue);

        await expectLater(
          adapter.startOwnSession0Service(),
          throwsA(isA<OmniHostGuardException>()),
        );
        await expectLater(
          adapter.requestExclusiveVram(1024),
          throwsA(isA<OmniHostGuardException>()),
        );
        await expectLater(
          adapter.acquireAiSlot(requestedMb: 1024, exclusive: true),
          throwsA(isA<OmniHostGuardException>()),
        );
        await expectLater(
          adapter.openExclusiveMicrophone(),
          throwsA(isA<OmniHostGuardException>()),
        );
        await expectLater(
          adapter.openExclusiveScreen(),
          throwsA(isA<OmniHostGuardException>()),
        );
        expect(adapter.guardBlockedAttempts, 5);
        expect(power.setupRequests, isEmpty);

        final after = await adapter.verifyHostInvariants();
        expect(after.ok, isTrue);
        expect(after.noSecondSession0Service, isTrue);
        expect(after.noExclusiveVram, isTrue);
        expect(after.noExclusiveMicrophone, isTrue);
        expect(after.noExclusiveScreen, isTrue);
        expect(after.issues, isEmpty);
      },
    );

    test(
      'гард: при отсутствии службы у PowerHost адаптер не поднимает свою',
      () async {
        power.session0ServiceInstalled = false;
        power.session0ServiceRunning = false;
        final report = await adapter.verifyHostInvariants();
        expect(report.ok, isFalse);
        expect(report.hostOwnsPowerService, isFalse);
        expect(report.noSecondSession0Service, isTrue);
        expect(report.issues, isNotEmpty);
        await expectLater(
          adapter.configurePower(const PowerSetupRequest(consentGranted: true)),
          throwsA(isA<OmniHostGuardException>()),
        );
        expect(adapter.guardBlockedAttempts, 1);
        expect(power.setupRequests, isEmpty);
      },
    );

    test('resolve в режиме хоста без хостов бросает StateError', () {
      final incomplete = OmniCoreContainer(
        mode: ModuleHostMode.omniCoreHost,
        manifest: buildLanSyncManifest(),
      );
      expect(() => incomplete.resolve(), throwsStateError);
    });
  });

  group('StandaloneModuleHost', () {
    test('контейнер выбирает standalone и слои работают', () async {
      final container = OmniCoreContainer(
        mode: ModuleHostMode.standalone,
        manifest: buildLanSyncManifest(),
        clock: () => fixedTime,
      );
      final host = container.resolve() as StandaloneModuleHost;
      expect(host.mode, ModuleHostMode.standalone);
      expect(identical(container.resolve(), host), isTrue);

      final events = <HostEvent>[];
      final sub = host.events.listen(events.add);
      await host.initialize();
      await Future<void>.delayed(Duration.zero);
      expect(events.single.type, 'module.initialized');
      expect(events.single.payload['mode'], 'standalone');
      await sub.cancel();

      final keyA = await host.deriveKey('alpha', length: 16);
      final keyB = await host.deriveKey('alpha', length: 16);
      final keyC = await host.deriveKey('beta', length: 16);
      expect(keyA, hasLength(16));
      expect(keyA, keyB);
      expect(keyA, isNot(keyC));

      await host.writeValue('x', '1');
      expect(await host.readValue('x'), '1');

      final denied = await host.configurePower(
        const PowerSetupRequest(consentGranted: false),
      );
      expect(denied.ok, isFalse);
      final first = await host.configurePower(
        const PowerSetupRequest(
          consentGranted: true,
          nextWakeAtMs: 1768478400000,
        ),
      );
      expect(first.ok, isTrue);
      expect(
        first.steps.firstWhere((s) => s.id == 'hibernate').alreadyConfigured,
        isFalse,
      );
      final second = await host.configurePower(
        const PowerSetupRequest(
          consentGranted: true,
          nextWakeAtMs: 1768478400000,
        ),
      );
      expect(second.ok, isTrue);
      expect(
        second.steps.firstWhere((s) => s.id == 'hibernate').alreadyConfigured,
        isTrue,
      );
      expect(
        second.steps.firstWhere((s) => s.id == 'rtc_wake').alreadyConfigured,
        isTrue,
      );
      expect(
        second.steps.firstWhere((s) => s.id == 'wake_task').alreadyConfigured,
        isTrue,
      );
      expect(host.power.hibernateEnabled, isTrue);
      expect(host.power.rtcWakeConfigured, isTrue);

      await host.setPowerExecutionState(
        const PowerExecutionState(
          systemRequired: true,
          displayRequired: false,
          continuous: true,
        ),
      );
      expect(host.power.lastExecutionState?.displayRequired, isFalse);
      await host.armPowerWake(
        const PowerWakeRequest(
          scheduleId: 's1',
          wakeAtMs: 1768478400000,
          targetState: 'hibernate',
        ),
      );
      expect(host.power.wakeRequests['s1']?.wakeAtMs, 1768478400000);
      await host.requestPowerTransition(
        const PowerTransitionRequest(
          transition: HostPowerTransition.hibernate,
          reason: 'test',
        ),
      );
      expect(
        host.power.transitions.single.transition,
        HostPowerTransition.hibernate,
      );
    });

    test(
      'AI Privacy Gate: STRICT_LOCAL не вызывает облако, fallback работает',
      () async {
        var localCalls = 0;
        var cloudCalls = 0;
        var failLocal = false;
        final router = InMemoryAiRouter(
          providers: const <AiProviderInfo>[
            AiProviderInfo(
              id: 'local',
              name: 'Local',
              kind: 'local',
              privacyLevel: PrivacyLevel.strictLocal,
              priority: 1,
            ),
            AiProviderInfo(
              id: 'cloud',
              name: 'Cloud',
              kind: 'cloud',
              privacyLevel: PrivacyLevel.sanitizedCloud,
              priority: 2,
            ),
          ],
          handlers: <String, AiHandler>{
            'local': (request) {
              localCalls++;
              if (failLocal) {
                throw StateError('local down');
              }
              return 'LOCAL:${request.prompt}';
            },
            'cloud': (request) {
              cloudCalls++;
              return 'CLOUD:${request.prompt}';
            },
          },
          clock: () => fixedTime,
          chunkChars: 4,
        );

        final strictEvents = await router
            .stream(
              const AiPromptRequest(
                requestId: 'r1',
                prompt: 'secret doc',
                privacyLevel: PrivacyLevel.strictLocal,
                slot: AiSlotRequest.p2Background,
              ),
            )
            .toList();
        expect(cloudCalls, 0);
        expect(localCalls, 1);
        expect(strictEvents.map((e) => e.delta).join(), 'LOCAL:secret doc');
        expect(strictEvents.last.done, isTrue);
        expect(strictEvents.last.providerId, 'local');

        final decision = await router.route(
          const AiPromptRequest(
            requestId: 'r2',
            prompt: 'x',
            privacyLevel: PrivacyLevel.sanitizedCloud,
            slot: AiSlotRequest.p2Background,
          ),
        );
        expect(decision.providerId, 'local');
        expect(decision.fallbackProviderIds, <String>['cloud']);

        final routeStrict = await router.route(
          const AiPromptRequest(
            requestId: 'r3',
            prompt: 'x',
            privacyLevel: PrivacyLevel.strictLocal,
            slot: AiSlotRequest.p2Background,
          ),
        );
        expect(routeStrict.fallbackProviderIds, isEmpty);

        await expectLater(
          router.route(
            const AiPromptRequest(
              requestId: 'r4',
              prompt: 'x',
              privacyLevel: PrivacyLevel.strictLocal,
              slot: AiSlotRequest.p2Background,
              providerId: 'cloud',
            ),
          ),
          throwsA(isA<AiRoutingException>()),
        );

        failLocal = true;
        final fallbackEvents = await router
            .stream(
              const AiPromptRequest(
                requestId: 'r5',
                prompt: 'photo',
                privacyLevel: PrivacyLevel.sanitizedCloud,
                slot: AiSlotRequest.p2Background,
              ),
            )
            .toList();
        expect(cloudCalls, 1);
        expect(fallbackEvents.map((e) => e.delta).join(), 'CLOUD:photo');
        expect(fallbackEvents.last.providerId, 'cloud');

        // Без локального провайдера STRICT_LOCAL возвращает ошибку без вызова облака.
        final cloudOnly = InMemoryAiRouter(
          providers: const <AiProviderInfo>[
            AiProviderInfo(
              id: 'cloud',
              name: 'Cloud',
              kind: 'cloud',
              privacyLevel: PrivacyLevel.sanitizedCloud,
            ),
          ],
          handlers: <String, AiHandler>{
            'cloud': (request) {
              cloudCalls++;
              return 'CLOUD';
            },
          },
          clock: () => fixedTime,
        );
        final callsBefore = cloudCalls;
        final errorEvents = await cloudOnly
            .stream(
              const AiPromptRequest(
                requestId: 'r6',
                prompt: 'secret',
                privacyLevel: PrivacyLevel.strictLocal,
                slot: AiSlotRequest.p2Background,
              ),
            )
            .toList();
        expect(callsBefore, cloudCalls);
        expect(errorEvents.single.done, isTrue);
        expect(errorEvents.single.error, isNotNull);

        // Fallback-цепочка не вызывается при allowFallback=false.
        failLocal = true;
        final noFallback = await router
            .stream(
              const AiPromptRequest(
                requestId: 'r7',
                prompt: 'photo',
                privacyLevel: PrivacyLevel.sanitizedCloud,
                slot: AiSlotRequest.p2Background,
                allowFallback: false,
              ),
            )
            .toList();
        expect(noFallback.last.error, isNotNull);
      },
    );

    test(
      'VRAM: фоновая аренда уступает foreground (P0) и вытесняется',
      () async {
        final vram = InMemoryVramOrchestrator(
          totalMb: 4096,
          clock: () => fixedTime,
        );
        final events = <VramEvent>[];
        final sub = vram.events.listen(events.add);
        final background = await vram.requestLease(
          const VramRequest(
            moduleId: 'lansync',
            slot: AiSlotRequest.p2Background,
            requestedMb: 512,
          ),
        );
        expect(background.granted, isTrue);
        expect(background.exclusive, isFalse);
        expect(await vram.availableMb(), 3584);

        final exclusiveBackground = await vram.requestLease(
          const VramRequest(
            moduleId: 'lansync',
            slot: AiSlotRequest.p2Background,
            requestedMb: 512,
            exclusive: true,
          ),
        );
        expect(exclusiveBackground.granted, isFalse);

        final foreground = await vram.requestLease(
          const VramRequest(
            moduleId: 'kvm',
            slot: AiSlotRequest.p0Foreground,
            requestedMb: 2048,
            exclusive: true,
          ),
        );
        expect(foreground.granted, isTrue);
        expect(foreground.exclusive, isTrue);
        expect(foreground.preemptedLeaseIds, contains(background.leaseId));
        expect(await vram.availableMb(), 2048);
        await Future<void>.delayed(Duration.zero);
        expect(
          events.any((e) => e.kind == VramEventKind.yieldRequested),
          isTrue,
        );
        expect(events.any((e) => e.kind == VramEventKind.preempted), isTrue);

        final yielded = await vram.requestLease(
          const VramRequest(
            moduleId: 'lansync',
            slot: AiSlotRequest.p2Background,
            requestedMb: 128,
          ),
        );
        expect(yielded.granted, isFalse);
        expect(yielded.reason, 'yield_to_foreground');

        await vram.releaseLease(foreground.leaseId);
        expect(await vram.availableMb(), 4096);
        final again = await vram.requestLease(
          const VramRequest(
            moduleId: 'lansync',
            slot: AiSlotRequest.p2Background,
            requestedMb: 512,
          ),
        );
        expect(again.granted, isTrue);
        await vram.releaseLease(again.leaseId);
        await Future<void>.delayed(Duration.zero);
        await sub.cancel();
        await vram.dispose();
      },
    );

    test('адаптер модуля уступает VRAM при foreground-запросе', () async {
      final core = _HostCore(() => fixedTime);
      final vram = InMemoryVramOrchestrator(
        totalMb: 4096,
        clock: () => fixedTime,
      );
      final adapter = OmniCoreModuleAdapter(
        manifest: buildLanSyncManifest(),
        core: core,
        power: InMemoryPowerHost(clock: () => fixedTime),
        vram: vram,
        ai: InMemoryAiRouter(clock: () => fixedTime),
        telegram: InMemoryTelegramTransport(clock: () => fixedTime),
        voice: InMemoryVoiceHost(clock: () => fixedTime),
        clipboard: InMemoryClipboardHost(clock: () => fixedTime),
        pro: InMemoryProHost(clock: () => fixedTime),
      );
      final lease = await adapter.acquireAiSlot(requestedMb: 512);
      expect(lease.granted, isTrue);
      expect(lease.exclusive, isFalse);
      final foreground = await vram.requestLease(
        const VramRequest(
          moduleId: 'voice-agent',
          slot: AiSlotRequest.p0Foreground,
          requestedMb: 1024,
        ),
      );
      expect(foreground.preemptedLeaseIds, contains(lease.leaseId));
      final yielded = await adapter.acquireAiSlot(requestedMb: 256);
      expect(yielded.granted, isFalse);
      expect(yielded.reason, 'yield_to_foreground');
      await vram.releaseLease(foreground.leaseId);
      await adapter.releaseAiSlot();
      final restored = await adapter.acquireAiSlot(requestedMb: 256);
      expect(restored.granted, isTrue);
      await adapter.releaseAiSlot();
      await vram.dispose();
      await core.dispose();
    });

    test('Telegram standalone loopback и голосовой агент', () async {
      final host = StandaloneModuleHost(
        manifest: buildLanSyncManifest(),
        clock: () => fixedTime,
      );
      await host.ensureTelegramTopics();
      expect(
        await host.telegram.listTopics(),
        containsAll(LanSyncManifestDefaults.telegramTopics),
      );
      final msg = await host.sendTelegramMessage(
        topic: '#ai_chat',
        text: 'привет',
      );
      expect(msg.messageId, greaterThan(0));
      final edited = await host.telegram.editMessage(
        topic: '#ai_chat',
        messageId: msg.messageId,
        text: 'исправлено',
      );
      expect(edited.edited, isTrue);
      final chunk = await host.uploadTelegramChunk(
        topic: '#inbox_media',
        assetId: 'a1',
        chunkIndex: 0,
        totalChunks: 2,
        bytes: <int>[9, 8, 7],
      );
      expect(chunk.byteLength, 3);
      expect(await host.downloadTelegramChunk(chunk), <int>[9, 8, 7]);

      final incoming = <TelegramIncomingMessage>[];
      final sub = host.telegram.incoming.listen(incoming.add);
      await host.telegram.pushIncoming(topic: '#control', text: 'hb');
      await Future<void>.delayed(Duration.zero);
      expect(incoming.single.text, 'hb');
      await sub.cancel();
      await host.telegram.dispose();

      // Голосовой агент: PTT/STT/TTS/экран с Privacy Gate.
      final states = <VoicePushToTalkState>[];
      final voiceSub = host.voice.stateStream.listen(states.add);
      final transcript = await host.pushToTalk(<int>[1, 2, 3], language: 'ru');
      expect(transcript.text, contains('3'));
      await Future<void>.delayed(Duration.zero);
      expect(states, contains(VoicePushToTalkState.listening));
      expect(states, contains(VoicePushToTalkState.transcribing));
      expect(states.last, VoicePushToTalkState.idle);
      expect(host.voice.state, VoicePushToTalkState.idle);
      await voiceSub.cancel();
      final speech = await host.voice.synthesizeSpeech('привет');
      expect(speech, isNotEmpty);

      final blockedCloud = await host.captureScreen(
        allowCloud: true,
        windowTitle: 'Браузер',
      );
      expect(blockedCloud.captured, isFalse);
      expect(blockedCloud.redacted, isTrue);
      final blockedWindow = await host.captureScreen(
        allowCloud: false,
        windowTitle: '1Password — Vault',
      );
      expect(blockedWindow.captured, isFalse);
      expect(blockedWindow.redacted, isTrue);
      final allowed = await host.captureScreen(
        allowCloud: false,
        windowTitle: 'Терминал',
      );
      expect(allowed.captured, isTrue);
      expect(allowed.pngBytes, isNotNull);
      expect(host.voice.cloudCaptureBlocked, 1);
      expect(host.voice.sensitiveWindowBlocked, 1);
      await host.voice.dispose();
    });

    test(
      'ClipboardHost фильтрует секреты и затирает через 30 секунд',
      () async {
        var now = fixedTime;
        final clipboard = InMemoryClipboardHost(clock: () => now);
        final normal = await clipboard.putText('обычный текст');
        expect(normal.sensitive, isFalse);
        expect((await clipboard.current())?.text, 'обычный текст');
        expect(await clipboard.history(), hasLength(1));

        final secret = await clipboard.putText('password=SuperSecret123');
        expect(secret.sensitive, isTrue);
        expect(secret.text, isNot(contains('SuperSecret')));
        expect(secret.expiresAtMs, isNotNull);
        expect(await clipboard.history(), hasLength(1));
        final currentSensitive = await clipboard.current();
        expect(currentSensitive?.text, isNot(contains('SuperSecret')));

        now = now.add(const Duration(seconds: 31));
        expect(await clipboard.current(), isNull);
        await clipboard.clearSensitive();
        expect(await clipboard.history(), hasLength(1));
        await clipboard.dispose();
      },
    );

    test('ProHost: 7 модулей, включение/выключение и действия', () async {
      final host = StandaloneModuleHost(
        manifest: buildLanSyncManifest(),
        clock: () => fixedTime,
      );
      final modules = await host.proModules();
      expect(modules, hasLength(7));
      expect(
        modules.map((m) => m.id),
        containsAll(<String>[
          'screen_recall',
          'meeting_scribe',
          'zero_lag_kvm',
          'continuity_clipboard',
          'visual_rpa',
          'trip_guard',
          'self_updater',
        ]),
      );
      final kvm = await host.pro.execute(
        'zero_lag_kvm',
        const <String, Object?>{'action': 'privacy_curtain'},
      );
      expect(kvm.status, 'curtain_on');
      final disabled = await host.pro.setEnabled('visual_rpa', false);
      expect(disabled.enabled, isFalse);
      await expectLater(host.pro.execute('visual_rpa'), throwsStateError);
      await expectLater(
        host.pro.setEnabled('unknown', true),
        throwsArgumentError,
      );
      final rpa = await host.pro.setEnabled('visual_rpa', true);
      expect(rpa.enabled, isTrue);

      await host.putClipboard('password=12345', sensitive: true);
      await host.panicLock();
      expect(await host.clipboard.current(), isNull);
      expect((await host.pro.modules()).first.status, 'locked');
      await host.clipboard.dispose();
    });
  });

  group('OmniCorePowerPlatformAdapter', () {
    test('делегирует PowerHost без установки второй службы', () async {
      final host = InMemoryPowerHost(clock: () => fixedTime);
      final adapter = OmniCorePowerPlatformAdapter(
        host: host,
        clock: () => fixedTime,
      );
      expect(adapter.isHostManaged, isTrue);
      final diagnostics = await adapter.getDiagnostics();
      expect(diagnostics.serviceInstalled, isTrue);
      expect(diagnostics.serviceRunning, isTrue);
      expect(diagnostics.platformRole, 'STANDALONE');
      expect(diagnostics.hibernateEnabled, isFalse);

      await adapter.installAndStartService();
      expect(host.setupRequests, isEmpty);
      expect(host.session0ServiceInstalled, isTrue);

      await adapter.enableHibernate();
      expect(host.hibernateEnabled, isTrue);
      await adapter.configureRtcWake();
      expect(host.rtcWakeConfigured, isTrue);

      await adapter.registerWakeTask(
        taskName: 'LanSyncTask',
        wakeAtMs: 1768478400000,
      );
      expect(host.wakeTaskName, 'LanSyncTask');
      final afterSetup = await adapter.getDiagnostics();
      expect(afterSetup.wakeTaskName, 'LanSyncTask');
      expect(afterSetup.wakeTaskAtMs, 1768478400000);
      expect(afterSetup.hibernateEnabled, isTrue);
      expect(afterSetup.rtcWakeConfigured, isTrue);

      await adapter.setExecutionState(
        systemRequired: true,
        displayRequired: false,
        continuous: true,
      );
      expect(host.lastExecutionState?.systemRequired, isTrue);
      expect(host.lastExecutionState?.displayRequired, isFalse);

      await adapter.applyWakeTimer(wakeAtMs: 1768479999000, wakeToRun: true);
      final wake = host.wakeRequests['lansync_power_timer'];
      expect(wake?.wakeAtMs, 1768479999000);
      expect(wake?.allowDisplay, isFalse);

      await adapter.transition(PowerTransitionAction.hibernate, reason: 'test');
      expect(host.transitions.last.transition, HostPowerTransition.hibernate);

      final status = await adapter.getStatus();
      expect(status.onAcPower, isTrue);
      expect(status.nowMs, fixedTime.millisecondsSinceEpoch);
    });

    test(
      'не устанавливает службу, если PowerHost её не предоставляет',
      () async {
        final host = InMemoryPowerHost(clock: () => fixedTime)
          ..session0ServiceInstalled = false
          ..session0ServiceRunning = false;
        final adapter = OmniCorePowerPlatformAdapter(host: host);
        await expectLater(adapter.installAndStartService(), throwsStateError);
        final diagnostics = await adapter.getDiagnostics();
        expect(diagnostics.serviceInstalled, isFalse);
        expect(host.setupRequests, isEmpty);
      },
    );
  });
}
