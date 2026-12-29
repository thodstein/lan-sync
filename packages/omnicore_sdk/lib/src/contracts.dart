/// Контракты OmniCore Module SDK: хосты ядра, питания, VRAM, AI, Telegram,
/// голоса, буфера обмена и ПРО-модулей.
library;

import 'manifest.dart';

/// Событие шины ядра.
class HostEvent {
  const HostEvent({
    required this.type,
    required this.timestampMs,
    this.payload = const <String, Object?>{},
  });

  final String type;
  final int timestampMs;
  final Map<String, Object?> payload;

  Map<String, Object?> toJson() => <String, Object?>{
    'type': type,
    'timestampMs': timestampMs,
    'payload': payload,
  };
}

// ---------------------------------------------------------------------------
// CoreHost
// ---------------------------------------------------------------------------

/// Хранилище, крипто-неймспейс и события ядра OmniCore.
abstract class CoreHost {
  /// Режим хоста (OmniCore или standalone).
  ModuleHostMode get hostMode;

  /// Несекретное значение в неймспейсе модуля.
  Future<String?> readValue(String key);

  Future<void> writeValue(String key, String value);

  Future<void> deleteValue(String key);

  /// Секрет в защищённом хранилище хоста (SecretStore/Keystore).
  Future<String?> readSecret(String key);

  Future<void> writeSecret(String key, String? value);

  Future<void> emitEvent(
    String type, [
    Map<String, Object?> payload = const <String, Object?>{},
  ]);

  Stream<HostEvent> get events;

  /// Ключ модуля, выведенный из мастер-DEK хоста с domain separation.
  Future<List<int>> deriveNamespaceKey(
    String namespace,
    String label, {
    int length = 32,
  });
}

// ---------------------------------------------------------------------------
// PowerHost
// ---------------------------------------------------------------------------

/// Диагностика платформы питания Windows (ACPI/WoWLAN/роль устройства).
class PowerHostCapabilities {
  const PowerHostCapabilities({
    this.platformRole = 'UNKNOWN',
    this.session0ServiceAvailable = false,
    this.ownsSession0Service = false,
    this.hibernateEnabled = false,
    this.rtcWakeConfigured = false,
    this.acpiS0LowPowerIdle = false,
    this.acpiS4Supported = false,
    this.wowLanSupported = false,
  });

  final String platformRole;
  final bool session0ServiceAvailable;
  final bool ownsSession0Service;
  final bool hibernateEnabled;
  final bool rtcWakeConfigured;
  final bool acpiS0LowPowerIdle;
  final bool acpiS4Supported;
  final bool wowLanSupported;

  Map<String, Object?> toJson() => <String, Object?>{
    'platformRole': platformRole,
    'session0ServiceAvailable': session0ServiceAvailable,
    'ownsSession0Service': ownsSession0Service,
    'hibernateEnabled': hibernateEnabled,
    'rtcWakeConfigured': rtcWakeConfigured,
    'acpiS0LowPowerIdle': acpiS0LowPowerIdle,
    'acpiS4Supported': acpiS4Supported,
    'wowLanSupported': wowLanSupported,
  };
}

/// Расписание питания в представлении хоста.
class HostPowerSchedule {
  const HostPowerSchedule({
    required this.id,
    required this.name,
    this.cronExpression,
    this.intervalMinutes,
    this.oneTimeAtMs,
    this.activeDurationMinutes = 30,
    this.policy = 'SMART_SYNC_WITH_CAP',
    this.targetState = 'hibernate',
    this.enabled = true,
  });

  final String id;
  final String name;
  final String? cronExpression;
  final int? intervalMinutes;
  final int? oneTimeAtMs;
  final int activeDurationMinutes;
  final String policy;
  final String targetState;
  final bool enabled;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'name': name,
    if (cronExpression != null) 'cronExpression': cronExpression,
    if (intervalMinutes != null) 'intervalMinutes': intervalMinutes,
    if (oneTimeAtMs != null) 'oneTimeAtMs': oneTimeAtMs,
    'activeDurationMinutes': activeDurationMinutes,
    'policy': policy,
    'targetState': targetState,
    'enabled': enabled,
  };
}

/// Запрос тихого пробуждения (RTCWAKE / ITaskService WakeToRun).
class PowerWakeRequest {
  const PowerWakeRequest({
    required this.scheduleId,
    required this.wakeAtMs,
    required this.targetState,
    this.wakeToRun = true,
    this.allowDisplay = false,
    this.reason = '',
  });

  final String scheduleId;
  final int wakeAtMs;
  final String targetState;
  final bool wakeToRun;
  final bool allowDisplay;
  final String reason;
}

/// Флаги SetThreadExecutionState.
class PowerExecutionState {
  const PowerExecutionState({
    required this.systemRequired,
    required this.displayRequired,
    required this.continuous,
  });

  final bool systemRequired;
  final bool displayRequired;
  final bool continuous;

  Map<String, Object?> toJson() => <String, Object?>{
    'systemRequired': systemRequired,
    'displayRequired': displayRequired,
    'continuous': continuous,
  };
}

/// Действия перехода питания.
enum HostPowerTransition {
  wake('wake'),
  sleep('sleep'),
  hibernate('hibernate'),
  shutdown('shutdown');

  const HostPowerTransition(this.wireName);
  final String wireName;

  static HostPowerTransition parse(String raw) {
    for (final value in values) {
      if (value.wireName == raw) {
        return value;
      }
    }
    throw FormatException('Неизвестный переход питания: $raw');
  }
}

class PowerTransitionRequest {
  const PowerTransitionRequest({
    required this.transition,
    this.scheduleId,
    this.reason = '',
    this.freezeTasks = false,
  });

  final HostPowerTransition transition;
  final String? scheduleId;
  final String reason;
  final bool freezeTasks;
}

/// Снимок состояния питания/активности от хоста.
class PowerHostStatus {
  const PowerHostStatus({
    this.batteryPercent,
    this.onAcPower = true,
    this.lastInputAtMs,
    this.activeConsoleSessionId,
    required this.nowMs,
  });

  final int? batteryPercent;
  final bool onAcPower;
  final int? lastInputAtMs;
  final int? activeConsoleSessionId;
  final int nowMs;
}

class PowerSetupStepResult {
  const PowerSetupStepResult({
    required this.id,
    required this.ok,
    required this.message,
    this.alreadyConfigured = false,
  });

  final String id;
  final bool ok;
  final String message;
  final bool alreadyConfigured;
}

class PowerSetupReport {
  const PowerSetupReport({
    required this.ok,
    required this.steps,
    required this.diagnostics,
    required this.timestampMs,
  });

  final bool ok;
  final List<PowerSetupStepResult> steps;
  final Map<String, Object?> diagnostics;
  final int timestampMs;
}

class PowerSetupRequest {
  const PowerSetupRequest({
    required this.consentGranted,
    this.enableHibernate = true,
    this.configureRtcWake = true,
    this.registerWakeTask = true,
    this.nextWakeAtMs,
    this.taskName = 'LanSyncPowerService',
  });

  final bool consentGranted;
  final bool enableHibernate;
  final bool configureRtcWake;
  final bool registerWakeTask;
  final int? nextWakeAtMs;
  final String taskName;
}

/// Хост питания OmniCore (Session 0 служба/планировщик).
abstract class PowerHost {
  Future<PowerHostCapabilities> capabilities();

  Future<List<HostPowerSchedule>> listSchedules();

  Future<void> upsertSchedule(HostPowerSchedule schedule);

  Future<void> deleteSchedule(String id);

  Future<void> armWake(PowerWakeRequest request);

  Future<void> cancelWake(String scheduleId);

  Future<void> setExecutionState(PowerExecutionState state);

  Future<void> transition(PowerTransitionRequest request);

  Future<PowerHostStatus> status();

  /// Единоразовая настройка силами хоста (без установки второй службы).
  Future<PowerSetupReport> runSetup(PowerSetupRequest request);
}

// ---------------------------------------------------------------------------
// VramOrchestrator
// ---------------------------------------------------------------------------

class VramRequest {
  const VramRequest({
    required this.moduleId,
    required this.slot,
    required this.requestedMb,
    this.exclusive = false,
    this.reason = '',
  });

  final String moduleId;
  final AiSlotRequest slot;
  final int requestedMb;
  final bool exclusive;
  final String reason;
}

class VramLease {
  const VramLease({
    required this.leaseId,
    required this.granted,
    required this.grantedMb,
    required this.exclusive,
    this.preemptedLeaseIds = const <String>[],
    this.reason = '',
  });

  final String leaseId;
  final bool granted;
  final int grantedMb;
  final bool exclusive;
  final List<String> preemptedLeaseIds;
  final String reason;

  Map<String, Object?> toJson() => <String, Object?>{
    'leaseId': leaseId,
    'granted': granted,
    'grantedMb': grantedMb,
    'exclusive': exclusive,
    'preemptedLeaseIds': preemptedLeaseIds,
    'reason': reason,
  };
}

enum VramEventKind {
  leaseGranted('lease_granted'),
  leaseReleased('lease_released'),
  yieldRequested('yield_requested'),
  preempted('preempted');

  const VramEventKind(this.wireName);
  final String wireName;
}

class VramEvent {
  const VramEvent({
    required this.kind,
    required this.timestampMs,
    this.leaseId,
    this.moduleId,
    this.slot,
    this.message = '',
  });

  final VramEventKind kind;
  final int timestampMs;
  final String? leaseId;
  final String? moduleId;
  final AiSlotRequest? slot;
  final String message;
}

/// Оркестратор VRAM: выдача/уступка памяти между фоновыми и foreground-задачами.
abstract class VramOrchestrator {
  Future<VramLease> requestLease(VramRequest request);

  Future<void> releaseLease(String leaseId);

  Future<int> availableMb();

  Stream<VramEvent> get events;
}

// ---------------------------------------------------------------------------
// AiRouter
// ---------------------------------------------------------------------------

class AiProviderInfo {
  const AiProviderInfo({
    required this.id,
    required this.name,
    required this.kind,
    required this.privacyLevel,
    this.supportsVision = false,
    this.supportsStreaming = true,
    this.priority = 100,
    this.enabled = true,
  });

  final String id;
  final String name;

  /// `local`, `cloud` или `telegram_bot`.
  final String kind;
  final PrivacyLevel privacyLevel;
  final bool supportsVision;
  final bool supportsStreaming;
  final int priority;
  final bool enabled;

  bool get isLocal => kind == 'local';

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'name': name,
    'kind': kind,
    'privacyLevel': privacyLevel.wireName,
    'supportsVision': supportsVision,
    'supportsStreaming': supportsStreaming,
    'priority': priority,
    'enabled': enabled,
  };
}

class AiPromptRequest {
  const AiPromptRequest({
    required this.requestId,
    required this.prompt,
    required this.privacyLevel,
    required this.slot,
    this.providerId,
    this.imageRefs = const <String>[],
    this.allowFallback = true,
    this.metadata = const <String, Object?>{},
  });

  final String requestId;
  final String prompt;
  final PrivacyLevel privacyLevel;
  final AiSlotRequest slot;
  final String? providerId;
  final List<String> imageRefs;
  final bool allowFallback;
  final Map<String, Object?> metadata;
}

class AiStreamEvent {
  const AiStreamEvent({
    required this.requestId,
    required this.delta,
    required this.done,
    this.providerId,
    this.error,
    this.latencyMs,
    this.tokenCount,
  });

  final String requestId;
  final String delta;
  final bool done;
  final String? providerId;
  final String? error;
  final int? latencyMs;
  final int? tokenCount;
}

class AiRoutingDecision {
  const AiRoutingDecision({
    required this.providerId,
    required this.privacyLevel,
    required this.reason,
    this.fallbackProviderIds = const <String>[],
  });

  final String providerId;
  final PrivacyLevel privacyLevel;
  final String reason;
  final List<String> fallbackProviderIds;
}

/// Гибридный AI-роутер OmniCore.
abstract class AiRouter {
  Future<List<AiProviderInfo>> providers();

  Future<AiRoutingDecision> route(AiPromptRequest request);

  Stream<AiStreamEvent> stream(AiPromptRequest request);
}

// ---------------------------------------------------------------------------
// TelegramTransport (SDK-уровень)
// ---------------------------------------------------------------------------

class TelegramMessageRef {
  const TelegramMessageRef({
    required this.topic,
    required this.messageId,
    required this.timestampMs,
    this.text = '',
    this.edited = false,
  });

  final String topic;
  final int messageId;
  final int timestampMs;
  final String text;
  final bool edited;
}

class TelegramIncomingMessage {
  const TelegramIncomingMessage({
    required this.topic,
    required this.messageId,
    required this.timestampMs,
    required this.text,
  });

  final String topic;
  final int messageId;
  final int timestampMs;
  final String text;
}

class TelegramChunkRef {
  const TelegramChunkRef({
    required this.topic,
    required this.messageId,
    required this.chunkIndex,
    required this.totalChunks,
    required this.byteLength,
    this.assetId,
  });

  final String topic;
  final int messageId;
  final int chunkIndex;
  final int totalChunks;
  final int byteLength;
  final String? assetId;
}

/// Транспорт MTProto (в standalone — in-memory/loopback, в проде — grammers).
abstract class TelegramTransport {
  Future<void> ensureForumTopics(List<String> topics);

  Future<List<String>> listTopics();

  Future<void> joinTopic(String topic);

  Future<TelegramMessageRef> sendMessage({
    required String topic,
    required String text,
    int? replyToMessageId,
  });

  Future<TelegramMessageRef> editMessage({
    required String topic,
    required int messageId,
    required String text,
  });

  Future<TelegramChunkRef> uploadChunk({
    required String topic,
    required String assetId,
    required int chunkIndex,
    required int totalChunks,
    required List<int> bytes,
  });

  Future<List<int>> downloadChunk(TelegramChunkRef ref);

  Stream<TelegramIncomingMessage> get incoming;

  Future<void> dispose();
}

// ---------------------------------------------------------------------------
// VoiceHost
// ---------------------------------------------------------------------------

enum VoicePushToTalkState { idle, listening, transcribing, thinking, speaking }

class VoiceTranscript {
  const VoiceTranscript({
    required this.text,
    this.language = 'ru',
    this.confidence = 1,
    this.latencyMs = 0,
  });

  final String text;
  final String language;
  final double confidence;
  final int latencyMs;
}

class ScreenCaptureResult {
  const ScreenCaptureResult({
    required this.captured,
    required this.redacted,
    this.width,
    this.height,
    this.windowTitle,
    this.pngBytes,
    this.reason = '',
  });

  final bool captured;
  final bool redacted;
  final int? width;
  final int? height;
  final String? windowTitle;
  final List<int>? pngBytes;
  final String reason;
}

/// Голосовой агент и зрение экрана хоста.
abstract class VoiceHost {
  Stream<VoicePushToTalkState> get stateStream;

  VoicePushToTalkState get state;

  Future<void> pressPushToTalk();

  Future<VoiceTranscript> releasePushToTalk(
    List<int> pcm16, {
    String language = 'ru',
  });

  Future<List<int>> synthesizeSpeech(String text, {String? voice});

  Future<ScreenCaptureResult> captureScreen({
    required bool allowCloud,
    String? windowTitle,
  });

  Future<void> cancel();
}

// ---------------------------------------------------------------------------
// ClipboardHost / ProHost
// ---------------------------------------------------------------------------

class ClipboardEntry {
  const ClipboardEntry({
    required this.text,
    required this.sensitive,
    required this.timestampMs,
    this.expiresAtMs,
  });

  final String text;
  final bool sensitive;
  final int timestampMs;
  final int? expiresAtMs;

  Map<String, Object?> toJson() => <String, Object?>{
    'text': text,
    'sensitive': sensitive,
    'timestampMs': timestampMs,
    if (expiresAtMs != null) 'expiresAtMs': expiresAtMs,
  };
}

abstract class ClipboardHost {
  Future<List<ClipboardEntry>> history();

  Future<ClipboardEntry> putText(String text, {bool sensitive = false});

  Future<ClipboardEntry?> current();

  Future<void> clearSensitive();

  Stream<ClipboardEntry> get changes;
}

class ProModuleInfo {
  const ProModuleInfo({
    required this.id,
    required this.title,
    required this.enabled,
    required this.available,
    this.status = 'idle',
    this.lastError,
  });

  final String id;
  final String title;
  final bool enabled;
  final bool available;
  final String status;
  final String? lastError;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'title': title,
    'enabled': enabled,
    'available': available,
    'status': status,
    if (lastError != null) 'lastError': lastError,
  };
}

/// Экосистема ПРО (Screen Recall, Scribe, KVM, Clipboard, RPA, Trip Guard, Updater).
abstract class ProHost {
  Future<List<ProModuleInfo>> modules();

  Future<ProModuleInfo> setEnabled(String moduleId, bool enabled);

  Future<ProModuleInfo> execute(
    String moduleId, [
    Map<String, Object?> arguments = const <String, Object?>{},
  ]);
}

// ---------------------------------------------------------------------------
// Общий фасад модуля (реализуется адаптером и standalone-хостом)
// ---------------------------------------------------------------------------

/// Единый рантайм модуля, не зависящий от режима хоста.
abstract class ModuleRuntime {
  ModuleManifest get manifest;

  ModuleHostMode get mode;

  Future<void> initialize();

  Future<String?> readValue(String key);

  Future<void> writeValue(String key, String value);

  Future<void> emitEvent(
    String type, [
    Map<String, Object?> payload = const <String, Object?>{},
  ]);

  Stream<HostEvent> get events;

  Future<List<int>> deriveKey(String label, {int length = 32});

  Future<PowerSetupReport> configurePower(PowerSetupRequest request);

  Future<void> armPowerWake(PowerWakeRequest request);

  Future<void> setPowerExecutionState(PowerExecutionState state);

  Future<void> requestPowerTransition(PowerTransitionRequest request);

  Future<VramLease> acquireAiSlot({
    int requestedMb = 0,
    bool exclusive = false,
  });

  Future<void> releaseAiSlot();

  Future<List<AiProviderInfo>> aiProviders();

  Stream<AiStreamEvent> streamAi(AiPromptRequest request);

  Future<void> ensureTelegramTopics();

  Future<TelegramMessageRef> sendTelegramMessage({
    required String topic,
    required String text,
  });

  Future<TelegramChunkRef> uploadTelegramChunk({
    required String topic,
    required String assetId,
    required int chunkIndex,
    required int totalChunks,
    required List<int> bytes,
  });

  Future<List<int>> downloadTelegramChunk(TelegramChunkRef ref);

  Future<VoiceTranscript> pushToTalk(List<int> pcm16, {String language = 'ru'});

  Future<ScreenCaptureResult> captureScreen({
    required bool allowCloud,
    String? windowTitle,
  });

  Future<List<ProModuleInfo>> proModules();

  Future<ClipboardEntry> putClipboard(String text, {bool sensitive = false});

  Future<void> panicLock();
}
