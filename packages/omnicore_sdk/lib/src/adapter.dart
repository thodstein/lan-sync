/// Адаптер модуля к хосту OmniCore.
///
/// В режиме хоста модуль только делегирует операции хостам и не запускает
/// вторую службу Session 0, не захватывает эксклюзивно VRAM, микрофон и экран.
library;

import 'contracts.dart';
import 'manifest.dart';

/// Нарушение инварианта режима OmniCore-хоста.
class OmniHostGuardException implements Exception {
  const OmniHostGuardException(this.message);

  final String message;

  @override
  String toString() => 'OmniHostGuardException: $message';
}

/// Отчёт о соблюдении инвариантов хоста.
class HostGuardReport {
  const HostGuardReport({
    required this.manifestValid,
    required this.hostOwnsPowerService,
    required this.noSecondSession0Service,
    required this.noExclusiveVram,
    required this.noExclusiveMicrophone,
    required this.noExclusiveScreen,
    required this.issues,
  });

  final bool manifestValid;
  final bool hostOwnsPowerService;
  final bool noSecondSession0Service;
  final bool noExclusiveVram;
  final bool noExclusiveMicrophone;
  final bool noExclusiveScreen;
  final List<String> issues;

  bool get ok =>
      manifestValid &&
      hostOwnsPowerService &&
      noSecondSession0Service &&
      noExclusiveVram &&
      noExclusiveMicrophone &&
      noExclusiveScreen &&
      issues.isEmpty;

  Map<String, Object?> toJson() => <String, Object?>{
    'manifestValid': manifestValid,
    'hostOwnsPowerService': hostOwnsPowerService,
    'noSecondSession0Service': noSecondSession0Service,
    'noExclusiveVram': noExclusiveVram,
    'noExclusiveMicrophone': noExclusiveMicrophone,
    'noExclusiveScreen': noExclusiveScreen,
    'issues': issues,
    'ok': ok,
  };
}

/// Реализация [ModuleRuntime] поверх хостов OmniCore.
class OmniCoreModuleAdapter implements ModuleRuntime {
  OmniCoreModuleAdapter({
    required ModuleManifest manifest,
    required CoreHost core,
    required PowerHost power,
    required VramOrchestrator vram,
    required AiRouter ai,
    required TelegramTransport telegram,
    required VoiceHost voice,
    required ClipboardHost clipboard,
    required ProHost pro,
  }) : manifest = manifest,
       _core = core,
       _power = power,
       _vram = vram,
       _ai = ai,
       _telegram = telegram,
       _voice = voice,
       _clipboard = clipboard,
       _pro = pro {
    manifest.ensureValid();
    if (core.hostMode != ModuleHostMode.omniCoreHost) {
      throw ArgumentError.value(
        core.hostMode,
        'core.hostMode',
        'OmniCoreModuleAdapter требует режим omnicore_host',
      );
    }
  }

  @override
  final ModuleManifest manifest;

  final CoreHost _core;
  final PowerHost _power;
  final VramOrchestrator _vram;
  final AiRouter _ai;
  final TelegramTransport _telegram;
  final VoiceHost _voice;
  final ClipboardHost _clipboard;
  final ProHost _pro;

  String? _activeLeaseId;
  bool _activeLeaseExclusive = false;
  final bool _startedOwnService = false;
  final bool _openedMicrophoneDirectly = false;
  final bool _openedScreenDirectly = false;
  int guardBlockedAttempts = 0;

  @override
  ModuleHostMode get mode => ModuleHostMode.omniCoreHost;

  CoreHost get core => _core;
  PowerHost get power => _power;
  VramOrchestrator get vram => _vram;
  AiRouter get ai => _ai;
  TelegramTransport get telegram => _telegram;
  VoiceHost get voice => _voice;
  ClipboardHost get clipboard => _clipboard;
  ProHost get pro => _pro;

  @override
  Future<void> initialize() async {
    // В режиме хоста адаптер не запускает никаких собственных служб.
    await _core.emitEvent('module.initialized', <String, Object?>{
      'moduleId': manifest.moduleId,
      'mode': mode.wireName,
    });
  }

  /// Проверка инвариантов: хост владеет службой питания, модуль ничего не
  /// захватывает эксклюзивно и не поднимает вторую Session 0.
  Future<HostGuardReport> verifyHostInvariants() async {
    final errors = manifest.validate();
    final manifestValid = errors.isEmpty;
    final issues = <String>[...errors];

    final capabilities = await _power.capabilities();
    final hostOwnsPowerService =
        capabilities.session0ServiceAvailable &&
        capabilities.ownsSession0Service;
    if (!hostOwnsPowerService) {
      issues.add(
        'PowerHost не предоставляет службу Session 0 — адаптер не запускает '
        'вторую службу',
      );
    }
    if (_startedOwnService) {
      issues.add('Адаптер не должен запускать собственную службу Session 0');
    }
    if (_activeLeaseExclusive) {
      issues.add('Обнаружен эксклюзивный захват VRAM модулем');
    }
    if (_openedMicrophoneDirectly) {
      issues.add('Обнаружен прямой захват микрофона модулем');
    }
    if (_openedScreenDirectly) {
      issues.add('Обнаружен прямой захват экрана модулем');
    }

    return HostGuardReport(
      manifestValid: manifestValid,
      hostOwnsPowerService: hostOwnsPowerService,
      noSecondSession0Service: !_startedOwnService,
      noExclusiveVram: !_activeLeaseExclusive,
      noExclusiveMicrophone: !_openedMicrophoneDirectly,
      noExclusiveScreen: !_openedScreenDirectly,
      issues: List<String>.unmodifiable(issues),
    );
  }

  /// Запрещённая в режиме хоста операция: запуск своей службы Session 0.
  Future<void> startOwnSession0Service() async {
    guardBlockedAttempts++;
    throw const OmniHostGuardException(
      'В режиме OmniCore модуль не запускает вторую службу Session 0',
    );
  }

  /// Запрещённый в режиме хоста эксклюзивный захват VRAM.
  Future<VramLease> requestExclusiveVram(int requestedMb) async {
    guardBlockedAttempts++;
    throw const OmniHostGuardException(
      'В режиме OmniCore модуль не захватывает VRAM эксклюзивно',
    );
  }

  /// Запрещённый в режиме хоста прямой захват микрофона.
  Future<void> openExclusiveMicrophone() async {
    guardBlockedAttempts++;
    throw const OmniHostGuardException(
      'В режиме OmniCore модуль не захватывает микрофон напрямую',
    );
  }

  /// Запрещённый в режиме хоста прямой захват экрана.
  Future<void> openExclusiveScreen() async {
    guardBlockedAttempts++;
    throw const OmniHostGuardException(
      'В режиме OmniCore модуль не захватывает экран напрямую',
    );
  }

  @override
  Future<String?> readValue(String key) => _core.readValue(key);

  @override
  Future<void> writeValue(String key, String value) =>
      _core.writeValue(key, value);

  @override
  Future<void> emitEvent(
    String type, [
    Map<String, Object?> payload = const <String, Object?>{},
  ]) => _core.emitEvent(type, payload);

  @override
  Stream<HostEvent> get events => _core.events;

  @override
  Future<List<int>> deriveKey(String label, {int length = 32}) =>
      _core.deriveNamespaceKey(manifest.cryptoNamespace, label, length: length);

  @override
  Future<PowerSetupReport> configurePower(PowerSetupRequest request) async {
    final capabilities = await _power.capabilities();
    if (!capabilities.session0ServiceAvailable ||
        !capabilities.ownsSession0Service) {
      guardBlockedAttempts++;
      throw const OmniHostGuardException(
        'PowerHost не предоставляет службу Session 0 — установка второй '
        'службы в режиме OmniCore запрещена',
      );
    }
    return _power.runSetup(request);
  }

  @override
  Future<void> armPowerWake(PowerWakeRequest request) =>
      _power.armWake(request);

  @override
  Future<void> setPowerExecutionState(PowerExecutionState state) =>
      _power.setExecutionState(state);

  @override
  Future<void> requestPowerTransition(PowerTransitionRequest request) =>
      _power.transition(request);

  @override
  Future<VramLease> acquireAiSlot({
    int requestedMb = 0,
    bool exclusive = false,
  }) async {
    if (exclusive) {
      guardBlockedAttempts++;
      throw const OmniHostGuardException(
        'В режиме OmniCore модуль не захватывает VRAM эксклюзивно',
      );
    }
    final existing = _activeLeaseId;
    if (existing != null) {
      await _vram.releaseLease(existing);
      _activeLeaseId = null;
      _activeLeaseExclusive = false;
    }
    final lease = await _vram.requestLease(
      VramRequest(
        moduleId: manifest.moduleId,
        slot: manifest.aiSlotRequest,
        requestedMb: requestedMb,
        exclusive: false,
        reason: 'ai_slot_${manifest.aiSlotRequest.wireName}',
      ),
    );
    if (lease.exclusive) {
      if (lease.granted) {
        await _vram.releaseLease(lease.leaseId);
      }
      guardBlockedAttempts++;
      throw const OmniHostGuardException(
        'Оркестратор выдал эксклюзивную аренду VRAM фоновому модулю',
      );
    }
    if (lease.granted) {
      _activeLeaseId = lease.leaseId;
      _activeLeaseExclusive = false;
    }
    return lease;
  }

  @override
  Future<void> releaseAiSlot() async {
    final existing = _activeLeaseId;
    _activeLeaseId = null;
    _activeLeaseExclusive = false;
    if (existing != null) {
      await _vram.releaseLease(existing);
    }
  }

  @override
  Future<List<AiProviderInfo>> aiProviders() => _ai.providers();

  @override
  Stream<AiStreamEvent> streamAi(AiPromptRequest request) =>
      _ai.stream(request);

  @override
  Future<void> ensureTelegramTopics() =>
      _telegram.ensureForumTopics(manifest.telegramTopics);

  @override
  Future<TelegramMessageRef> sendTelegramMessage({
    required String topic,
    required String text,
  }) => _telegram.sendMessage(topic: topic, text: text);

  @override
  Future<TelegramChunkRef> uploadTelegramChunk({
    required String topic,
    required String assetId,
    required int chunkIndex,
    required int totalChunks,
    required List<int> bytes,
  }) => _telegram.uploadChunk(
    topic: topic,
    assetId: assetId,
    chunkIndex: chunkIndex,
    totalChunks: totalChunks,
    bytes: bytes,
  );

  @override
  Future<List<int>> downloadTelegramChunk(TelegramChunkRef ref) =>
      _telegram.downloadChunk(ref);

  @override
  Future<VoiceTranscript> pushToTalk(
    List<int> pcm16, {
    String language = 'ru',
  }) async {
    // Захват микрофона выполняет только VoiceHost; адаптер не открывает
    // устройство напрямую.
    await _voice.pressPushToTalk();
    return _voice.releasePushToTalk(pcm16, language: language);
  }

  @override
  Future<ScreenCaptureResult> captureScreen({
    required bool allowCloud,
    String? windowTitle,
  }) => _voice.captureScreen(allowCloud: allowCloud, windowTitle: windowTitle);

  @override
  Future<List<ProModuleInfo>> proModules() => _pro.modules();

  @override
  Future<ClipboardEntry> putClipboard(String text, {bool sensitive = false}) =>
      _clipboard.putText(text, sensitive: sensitive);

  @override
  Future<void> panicLock() async {
    await _clipboard.clearSensitive();
    await _invokeScreenRecallPanic();
    await _core.emitEvent('module.panic_lock', <String, Object?>{
      'moduleId': manifest.moduleId,
    });
  }

  Future<void> _invokeScreenRecallPanic() async {
    try {
      await _pro.execute('screen_recall', <String, Object?>{
        'action': 'panic_lock',
      });
    } catch (_) {
      // ПРО-модуль может быть выключен/недоступен в текущем хосте.
    }
  }
}
