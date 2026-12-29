/// Интеграция LAN Sync v2.0 с OmniCore Module SDK.
///
/// Содержит фабрику манифеста LAN Sync, строгую проверку манифеста, выбор
/// адаптера к хосту или standalone-хоста по режиму и адаптер PowerHost →
/// PowerPlatformAdapter (без установки второй службы Session 0).
library;

// ignore: depend_on_referenced_packages
import 'package:omnicore_sdk/omnicore_sdk.dart';

import '../power/power_management_service.dart';

/// Фабрика канонического манифеста LAN Sync.
ModuleManifest buildLanSyncManifest({
  String version = LanSyncManifestDefaults.version,
}) {
  return ModuleManifest(
    moduleId: LanSyncManifestDefaults.moduleId,
    cryptoNamespace: LanSyncManifestDefaults.cryptoNamespace,
    telegramTopics: LanSyncManifestDefaults.telegramTopics,
    privacyDefault: LanSyncManifestDefaults.privacyDefault,
    aiSlotRequest: LanSyncManifestDefaults.aiSlotRequest,
    version: version,
    capabilities: LanSyncManifestDefaults.capabilities,
  );
}

/// Строгая проверка манифеста именно для модуля LAN Sync.
List<String> validateLanSyncManifest(ModuleManifest manifest) {
  final errors = <String>[...manifest.validate()];
  if (manifest.moduleId != LanSyncManifestDefaults.moduleId) {
    errors.add('moduleId должен быть "${LanSyncManifestDefaults.moduleId}"');
  }
  if (manifest.cryptoNamespace != LanSyncManifestDefaults.cryptoNamespace) {
    errors.add(
      'cryptoNamespace должен быть '
      '"${LanSyncManifestDefaults.cryptoNamespace}"',
    );
  }
  final expectedTopics = LanSyncManifestDefaults.telegramTopics.toSet();
  final actualTopics = manifest.telegramTopics.toSet();
  final missingTopics = expectedTopics.difference(actualTopics);
  if (missingTopics.isNotEmpty) {
    errors.add('Отсутствуют Telegram-топики: ${missingTopics.join(', ')}');
  }
  final extraTopics = actualTopics.difference(expectedTopics);
  if (extraTopics.isNotEmpty) {
    errors.add(
      'Лишние Telegram-топики для LAN Sync: ${extraTopics.join(', ')}',
    );
  }
  for (final category in LanSyncManifestDefaults.sensitiveCategories) {
    if (manifest.privacyDefault[category] != PrivacyLevel.strictLocal) {
      errors.add('Категория "$category" должна иметь STRICT_LOCAL');
    }
  }
  if (manifest.privacyDefault[LanSyncManifestDefaults.regularPhotoCategory] !=
      PrivacyLevel.sanitizedCloud) {
    errors.add(
      'Категория "${LanSyncManifestDefaults.regularPhotoCategory}" должна '
      'иметь SANITIZED_CLOUD',
    );
  }
  if (manifest.aiSlotRequest != AiSlotRequest.p2Background) {
    errors.add('aiSlotRequest должен быть P2_BACKGROUND');
  }
  final missingCapabilities = LanSyncManifestDefaults.capabilities
      .where((capability) => !manifest.capabilities.contains(capability))
      .toList();
  if (missingCapabilities.isNotEmpty) {
    errors.add(
      'Отсутствуют возможности модуля: ${missingCapabilities.join(', ')}',
    );
  }
  return List<String>.unmodifiable(errors);
}

/// Контейнер OmniCore: выбор режима (адаптер хоста или standalone).
class OmniCoreContainer {
  OmniCoreContainer({
    required this.mode,
    ModuleManifest? manifest,
    this.coreHost,
    this.powerHost,
    this.vramOrchestrator,
    this.aiRouter,
    this.telegramTransport,
    this.voiceHost,
    this.clipboardHost,
    this.proHost,
    this.standaloneHost,
    DateTime Function()? clock,
  }) : manifest = manifest ?? buildLanSyncManifest(),
       clock = clock ?? DateTime.now;

  final ModuleHostMode mode;
  final ModuleManifest manifest;
  final CoreHost? coreHost;
  final PowerHost? powerHost;
  final VramOrchestrator? vramOrchestrator;
  final AiRouter? aiRouter;
  final TelegramTransport? telegramTransport;
  final VoiceHost? voiceHost;
  final ClipboardHost? clipboardHost;
  final ProHost? proHost;
  final StandaloneModuleHost? standaloneHost;
  final DateTime Function() clock;

  ModuleRuntime? _runtime;

  /// Ошибки валидации манифеста LAN Sync (пусто — валиден).
  List<String> validate() => validateLanSyncManifest(manifest);

  /// Создаёт и кеширует рантайм выбранного режима.
  ModuleRuntime resolve() {
    final cached = _runtime;
    if (cached != null) {
      return cached;
    }
    final errors = validate();
    if (errors.isNotEmpty) {
      throw FormatException(
        'Манифест LAN Sync невалиден: ${errors.join('; ')}',
      );
    }
    if (mode == ModuleHostMode.omniCoreHost) {
      final core = coreHost;
      final power = powerHost;
      final vram = vramOrchestrator;
      final ai = aiRouter;
      final telegram = telegramTransport;
      final voice = voiceHost;
      final clipboard = clipboardHost;
      final pro = proHost;
      if (core == null ||
          power == null ||
          vram == null ||
          ai == null ||
          telegram == null ||
          voice == null ||
          clipboard == null ||
          pro == null) {
        throw StateError(
          'Для режима omnicore_host необходимы все хосты OmniCore',
        );
      }
      final adapter = OmniCoreModuleAdapter(
        manifest: manifest,
        core: core,
        power: power,
        vram: vram,
        ai: ai,
        telegram: telegram,
        voice: voice,
        clipboard: clipboard,
        pro: pro,
      );
      _runtime = adapter;
      return adapter;
    }
    final host =
        standaloneHost ??
        StandaloneModuleHost(manifest: manifest, clock: clock);
    _runtime = host;
    return host;
  }

  OmniCoreModuleAdapter? get adapter {
    final runtime = _runtime;
    return runtime is OmniCoreModuleAdapter ? runtime : null;
  }

  StandaloneModuleHost? get standalone {
    final runtime = _runtime;
    return runtime is StandaloneModuleHost ? runtime : null;
  }
}

/// Адаптер OmniCore [PowerHost] к [PowerPlatformAdapter].
///
/// Никогда не устанавливает вторую службу Session 0: в режиме хоста настройка
/// и служба принадлежат OmniCore.
class OmniCorePowerPlatformAdapter implements PowerPlatformAdapter {
  OmniCorePowerPlatformAdapter({required this.host, DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final PowerHost host;
  final DateTime Function() _clock;

  String? _wakeTaskName;
  int? _wakeTaskAtMs;

  @override
  bool get isHostManaged => true;

  @override
  Future<PowerPlatformDiagnostics> getDiagnostics() async {
    final capabilities = await host.capabilities();
    final hostServiceAvailable =
        capabilities.session0ServiceAvailable &&
        capabilities.ownsSession0Service;
    return PowerPlatformDiagnostics(
      platformRole: capabilities.platformRole,
      acpiS0LowPowerIdle: capabilities.acpiS0LowPowerIdle,
      acpiS4Supported: capabilities.acpiS4Supported,
      wowLanSupported: capabilities.wowLanSupported,
      hibernateEnabled: capabilities.hibernateEnabled,
      rtcWakeConfigured: capabilities.rtcWakeConfigured,
      serviceInstalled: hostServiceAvailable,
      serviceRunning: capabilities.session0ServiceAvailable,
      wakeTaskName: _wakeTaskName,
      wakeTaskAtMs: _wakeTaskAtMs,
      methodChannelAvailable: true,
    );
  }

  @override
  Future<PowerPlatformStatus> getStatus() async {
    final status = await host.status();
    return PowerPlatformStatus(
      batteryPercent: status.batteryPercent,
      onAcPower: status.onAcPower,
      lastInputAtMs: status.lastInputAtMs,
      activeConsoleSessionId: status.activeConsoleSessionId,
      nowMs: status.nowMs,
    );
  }

  @override
  Future<void> setExecutionState({
    required bool systemRequired,
    required bool displayRequired,
    required bool continuous,
  }) => host.setExecutionState(
    PowerExecutionState(
      systemRequired: systemRequired,
      displayRequired: displayRequired,
      continuous: continuous,
    ),
  );

  @override
  Future<void> applyWakeTimer({
    required int wakeAtMs,
    required bool wakeToRun,
  }) => host.armWake(
    PowerWakeRequest(
      scheduleId: 'lansync_power_timer',
      wakeAtMs: wakeAtMs,
      targetState: 'hibernate',
      wakeToRun: wakeToRun,
      allowDisplay: false,
      reason: 'power_service',
    ),
  );

  @override
  Future<void> transition(PowerTransitionAction action, {String reason = ''}) =>
      host.transition(
        PowerTransitionRequest(
          transition: HostPowerTransition.parse(action.wireName),
          reason: reason,
        ),
      );

  Future<void> _requireHostService() async {
    final capabilities = await host.capabilities();
    if (!capabilities.session0ServiceAvailable ||
        !capabilities.ownsSession0Service) {
      throw StateError(
        'OmniCore PowerHost не предоставляет службу Session 0 — '
        'адаптер не устанавливает вторую службу',
      );
    }
  }

  Future<void> _runHostSetup(PowerSetupRequest request) async {
    final report = await host.runSetup(request);
    if (!report.ok) {
      final errors = report.steps
          .where((step) => !step.ok)
          .map((step) => step.message)
          .join('; ');
      throw StateError(
        errors.isEmpty ? 'PowerHost не выполнил настройку питания' : errors,
      );
    }
  }

  @override
  Future<void> installAndStartService() => _requireHostService();

  @override
  Future<void> enableHibernate() async {
    final capabilities = await host.capabilities();
    if (capabilities.hibernateEnabled) {
      return;
    }
    await _runHostSetup(
      const PowerSetupRequest(
        consentGranted: true,
        enableHibernate: true,
        configureRtcWake: false,
        registerWakeTask: false,
      ),
    );
  }

  @override
  Future<void> configureRtcWake() async {
    final capabilities = await host.capabilities();
    if (capabilities.rtcWakeConfigured) {
      return;
    }
    await _runHostSetup(
      const PowerSetupRequest(
        consentGranted: true,
        enableHibernate: false,
        configureRtcWake: true,
        registerWakeTask: false,
      ),
    );
  }

  @override
  Future<void> registerWakeTask({
    required String taskName,
    required int wakeAtMs,
  }) async {
    await _runHostSetup(
      PowerSetupRequest(
        consentGranted: true,
        enableHibernate: false,
        configureRtcWake: false,
        registerWakeTask: true,
        nextWakeAtMs: wakeAtMs,
        taskName: taskName,
      ),
    );
    _wakeTaskName = taskName;
    _wakeTaskAtMs = wakeAtMs;
  }

  DateTime get now => _clock();
}
