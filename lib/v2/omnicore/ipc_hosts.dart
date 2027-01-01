/// IPC-адаптеры хостов OmniCore поверх named pipe и резолвер режима.
///
/// LAN Sync остаётся самостоятельным продуктом (Standalone — основной режим).
/// В режиме `omnicore_host` адаптеры делегируют хосту только те операции,
/// которые реально есть в Contract Freeze v1.0; отсутствующие методы дают
/// честную [OmniCoreHostUnavailable] без имитации успеха.
library;

import 'dart:async';
import 'dart:io';

import 'package:omnicore_sdk/omnicore_sdk.dart';

import 'omnicore_container.dart';
import 'omnicore_ipc_client.dart';
import 'omnicore_windows_pipe.dart';

/// Диагностика доступности OmniCore-хоста (для раздела «Система» и тестов).
class OmniCoreAvailability {
  const OmniCoreAvailability({
    required this.platformSupported,
    required this.reachable,
    required this.resolvedMode,
    required this.hostSupport,
    required this.reasons,
    this.unlocked,
    this.hostTimestampMs,
    this.probeDurationMs,
    this.error,
    this.pipeName = OmniCoreContractV1.pipeName,
  });

  /// Named pipe доступен только на Windows.
  final bool platformSupported;

  /// Хост ответил на `core.heartbeat`.
  final bool reachable;

  /// Итоговый режим LAN Sync: `standalone` (по умолчанию) или `omnicore_host`.
  final ModuleHostMode resolvedMode;

  /// Полная поддержка 8 хостов LAN Sync SDK через IPC Contract Freeze v1.0.
  final Map<String, bool> hostSupport;

  /// Причины выбора режима / чего не хватает.
  final List<String> reasons;

  final bool? unlocked;
  final int? hostTimestampMs;
  final int? probeDurationMs;
  final String? error;
  final String pipeName;

  bool get isHostMode => resolvedMode == ModuleHostMode.omniCoreHost;

  int get supportedHostCount =>
      hostSupport.values.where((supported) => supported).length;

  Map<String, Object?> toJson() => <String, Object?>{
    'platformSupported': platformSupported,
    'reachable': reachable,
    'resolvedMode': resolvedMode.wireName,
    'hostSupport': hostSupport,
    'reasons': reasons,
    if (unlocked != null) 'unlocked': unlocked,
    if (hostTimestampMs != null) 'hostTimestampMs': hostTimestampMs,
    if (probeDurationMs != null) 'probeDurationMs': probeDurationMs,
    if (error != null) 'error': error,
    'pipeName': pipeName,
  };

  /// Короткая строка для UI-диагностики.
  String get summary {
    if (!platformSupported) {
      return 'OmniCore IPC недоступен на этой платформе; режим Standalone';
    }
    if (!reachable) {
      return 'OmniCore не обнаружен; режим Standalone (полностью автономный)';
    }
    if (isHostMode) {
      return 'OmniCore подключён: режим модуля ($supportedHostCount/8 хостов)';
    }
    return 'OmniCore отвечает, но доступно $supportedHostCount/8 хостов; '
        'режим Standalone';
  }
}

/// Результат probe: диагностика + открытый клиент, если хост доступен.
class OmniCoreProbeResult {
  const OmniCoreProbeResult({required this.availability, this.client});

  final OmniCoreAvailability availability;

  /// Открытый IPC-клиент (только при `reachable == true`); вызывающий обязан
  /// закрыть его после использования.
  final OmniCoreIpcClient? client;
}

/// Хосты LAN Sync SDK, которые проверяются при выборе режима.
class OmniCoreHostNames {
  const OmniCoreHostNames._();

  static const String core = 'core';
  static const String power = 'power';
  static const String vram = 'vram';
  static const String ai = 'ai';
  static const String telegram = 'telegram';
  static const String voice = 'voice';
  static const String clipboard = 'clipboard';
  static const String pro = 'pro';

  static const List<String> all = <String>[
    core,
    power,
    vram,
    ai,
    telegram,
    voice,
    clipboard,
    pro,
  ];
}

/// Резолвер режима: probe named pipe → `omnicore_host` только если доступны
/// все 8 хостов, иначе полноценный Standalone с диагностикой.
class OmniCoreModeResolver {
  OmniCoreModeResolver({
    OmniCoreTransportFactory? transportFactory,
    ModuleManifest? manifest,
    DateTime Function()? clock,
    this.probeTimeout = const Duration(milliseconds: 800),
    this.pipeName = OmniCoreContractV1.pipeName,
  }) : _transportFactory = transportFactory,
       manifest = manifest ?? ModuleManifest.lanSync(),
       _clock = clock ?? DateTime.now;

  final OmniCoreTransportFactory? _transportFactory;
  final ModuleManifest manifest;
  final DateTime Function() _clock;
  final Duration probeTimeout;
  final String pipeName;

  /// Проверяет доступность хоста и возвращает диагностику + открытый клиент.
  Future<OmniCoreProbeResult> probe() async {
    if (!Platform.isWindows) {
      return OmniCoreProbeResult(
        availability: OmniCoreAvailability(
          platformSupported: false,
          reachable: false,
          resolvedMode: ModuleHostMode.standalone,
          hostSupport: <String, bool>{
            for (final name in OmniCoreHostNames.all) name: false,
          },
          reasons: const <String>[
            'Named pipe OmniCoreHostService доступен только на Windows',
          ],
          probeDurationMs: 0,
          pipeName: pipeName,
        ),
      );
    }
    final stopwatch = Stopwatch()..start();
    final factory =
        _transportFactory ?? windowsPipeTransportFactory(pipeName: pipeName);
    final client = OmniCoreIpcClient(
      transportFactory: factory,
      requestTimeout: probeTimeout,
      connectTimeout: probeTimeout,
      clock: _clock,
    );
    try {
      await client.connect();
      final heartbeat = await client.heartbeat();
      // Проверяем VRAM-оркестратор реальным запросом status.
      var vramSupported = false;
      try {
        final result = await client.call(OmniCoreContractV1.methodVramStatus);
        final rawStatus = result['status'];
        if (rawStatus is Map) {
          OmniCoreVramStatus.fromJson(Map<String, Object?>.from(rawStatus));
          vramSupported = true;
        }
      } catch (_) {
        vramSupported = false;
      }
      final support = _computeHostSupport(vramSupported: vramSupported);
      final allSupported = support.values.every((value) => value);
      final reasons = _reasonsFor(support);
      stopwatch.stop();
      final availability = OmniCoreAvailability(
        platformSupported: true,
        reachable: true,
        resolvedMode: allSupported
            ? ModuleHostMode.omniCoreHost
            : ModuleHostMode.standalone,
        hostSupport: Map<String, bool>.unmodifiable(support),
        reasons: allSupported
            ? const <String>[
                'Все 8 хостов OmniCore доступны по IPC Contract Freeze v1.0',
              ]
            : List<String>.unmodifiable(reasons),
        unlocked: heartbeat.unlocked,
        hostTimestampMs: heartbeat.timestampMs,
        probeDurationMs: stopwatch.elapsedMilliseconds,
        pipeName: pipeName,
      );
      // В режиме Standalone клиент не нужен — закрываем сразу.
      if (!availability.isHostMode) {
        await client.close();
        return OmniCoreProbeResult(availability: availability);
      }
      return OmniCoreProbeResult(availability: availability, client: client);
    } catch (error) {
      stopwatch.stop();
      await client.close().catchError((_) {});
      return OmniCoreProbeResult(
        availability: OmniCoreAvailability(
          platformSupported: true,
          reachable: false,
          resolvedMode: ModuleHostMode.standalone,
          hostSupport: <String, bool>{
            for (final name in OmniCoreHostNames.all) name: false,
          },
          reasons: <String>[
            'OmniCoreHostService недоступен: $error',
            'LAN Sync работает в полном автономном режиме Standalone',
          ],
          error: '$error',
          probeDurationMs: stopwatch.elapsedMilliseconds,
          pipeName: pipeName,
        ),
      );
    }
  }

  /// Создаёт контейнер: при всех доступных хостах — адаптер к хосту, иначе
  /// полноценный standalone. Сейчас IPC v1.0 покрывает не все хосты, поэтому
  /// возвращается Standalone; диагностика сохраняется в [OmniCoreStartup].
  Future<OmniCoreStartup> resolveStartup() async {
    final result = await probe();
    final availability = result.availability;
    if (availability.isHostMode && result.client != null) {
      final client = result.client!;
      final core = OmniCoreIpcCoreHost(
        client: client,
        manifest: manifest,
        clock: _clock,
      );
      final vram = OmniCoreIpcVramOrchestrator(client: client, clock: _clock);
      final container = OmniCoreContainer(
        mode: ModuleHostMode.omniCoreHost,
        manifest: manifest,
        coreHost: core,
        powerHost: _UnavailablePowerHost(),
        vramOrchestrator: vram,
        aiRouter: _UnavailableAiRouter(),
        telegramTransport: _UnavailableTelegramTransport(),
        voiceHost: _UnavailableVoiceHost(),
        clipboardHost: _UnavailableClipboardHost(),
        proHost: _UnavailableProHost(),
        clock: _clock,
      );
      container.resolve();
      return OmniCoreStartup(
        container: container,
        availability: availability,
        ipcClient: client,
      );
    }
    final container = OmniCoreContainer(
      mode: ModuleHostMode.standalone,
      manifest: manifest,
      clock: _clock,
    );
    container.resolve();
    return OmniCoreStartup(container: container, availability: availability);
  }

  Map<String, bool> _computeHostSupport({required bool vramSupported}) {
    // OmniCore Host IPC Contract Freeze v1.0 (проверено 01.01.2027):
    //   core — частично: register/heartbeat/panic/events есть, но нет
    //          KV/секретов и ключевого материала (только fingerprint);
    //   vram — да (acquire/release/status);
    //   power/ai/telegram/voice/clipboard/pro — методов IPC нет.
    return <String, bool>{
      OmniCoreHostNames.core: false,
      OmniCoreHostNames.power: false,
      OmniCoreHostNames.vram: vramSupported,
      OmniCoreHostNames.ai: false,
      OmniCoreHostNames.telegram: false,
      OmniCoreHostNames.voice: false,
      OmniCoreHostNames.clipboard: false,
      OmniCoreHostNames.pro: false,
    };
  }

  List<String> _reasonsFor(Map<String, bool> support) {
    final reasons = <String>[];
    if (!support[OmniCoreHostNames.core]!) {
      reasons.add(
        'core: нет core.kv.*/core.secret.* и ключевого материала '
        '(core.requestCryptoKey отдаёт только fingerprint)',
      );
    }
    if (!support[OmniCoreHostNames.vram]!) {
      reasons.add('vram: core.vram.status не ответил корректно');
    }
    if (!support[OmniCoreHostNames.power]!) {
      reasons.add('power: нет core.power.* (capabilities/schedules/wake/...');
    }
    if (!support[OmniCoreHostNames.ai]!) {
      reasons.add('ai: нет core.ai.* (providers/route/stream)');
    }
    if (!support[OmniCoreHostNames.telegram]!) {
      reasons.add('telegram: нет core.telegram.*');
    }
    if (!support[OmniCoreHostNames.voice]!) {
      reasons.add('voice: нет core.voice.*');
    }
    if (!support[OmniCoreHostNames.clipboard]!) {
      reasons.add('clipboard: нет core.clipboard.*');
    }
    if (!support[OmniCoreHostNames.pro]!) {
      reasons.add('pro: нет core.pro.*');
    }
    return reasons;
  }
}

/// Итог запуска: контейнер OmniCore + диагностика доступности хоста.
class OmniCoreStartup {
  const OmniCoreStartup({
    required this.container,
    required this.availability,
    this.ipcClient,
  });

  final OmniCoreContainer container;
  final OmniCoreAvailability availability;

  /// Открытый IPC-клиент (только в режиме `omnicore_host`).
  final OmniCoreIpcClient? ipcClient;

  Future<void> dispose() async {
    await ipcClient?.close();
  }
}

/// `CoreHost` поверх IPC хоста OmniCore (Contract Freeze v1.0).
class OmniCoreIpcCoreHost implements CoreHost {
  OmniCoreIpcCoreHost({
    required this.client,
    required this.manifest,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now {
    _notificationSub = client.notifications.listen((notification) {
      final mapped = OmniCoreHostEventMapper.fromNotification(
        notification.method,
        notification.params,
        nowMs: _clock().millisecondsSinceEpoch,
      );
      if (mapped != null && !_events.isClosed) {
        _events.add(mapped);
      }
    });
  }

  final OmniCoreIpcClient client;
  final ModuleManifest manifest;
  final DateTime Function() _clock;
  final StreamController<HostEvent> _events =
      StreamController<HostEvent>.broadcast();
  StreamSubscription<OmniCoreNotification>? _notificationSub;
  bool _registered = false;

  bool get isRegistered => _registered;

  /// Регистрирует модуль `lansync` в реестре хоста (маппинг манифеста).
  Future<void> register() async {
    final hostManifest = OmniCoreHostManifestMapper.toHostManifest(manifest);
    final result = await client.call(
      OmniCoreContractV1.methodRegisterModule,
      hostManifest,
    );
    final registered = result['registered'];
    if (registered != manifest.moduleId) {
      throw OmniCoreProtocolException(
        'core.registerModule: ожидался module_id "${manifest.moduleId}", '
        'получено "$registered"',
      );
    }
    _registered = true;
  }

  Future<void> unregister() async {
    await client.call(
      OmniCoreContractV1.methodUnregisterModule,
      <String, Object?>{'module_id': manifest.moduleId},
    );
    _registered = false;
  }

  Future<OmniCoreHeartbeat> heartbeat() => client.heartbeat();

  /// Запрашивает fingerprint ключа модуля (ключевой материал хост не отдаёт).
  Future<OmniCoreCryptoKeyInfo> cryptoKeyFingerprint({
    String purpose = 'db',
  }) async {
    final result = await client.call(
      OmniCoreContractV1.methodRequestCryptoKey,
      <String, Object?>{'module_id': manifest.moduleId, 'purpose': purpose},
    );
    return OmniCoreCryptoKeyInfo.fromResult(result);
  }

  /// Глобальный Panic Lock хоста (очистка DEK и ключей, broadcast всем).
  Future<OmniCorePanicReceipt> triggerPanicLock({
    String reason = 'lansync_panic_lock',
  }) async {
    final result = await client.call(
      OmniCoreContractV1.methodPanicLock,
      <String, Object?>{'reason': reason},
    );
    return OmniCorePanicReceipt.fromResult(result);
  }

  @override
  ModuleHostMode get hostMode => ModuleHostMode.omniCoreHost;

  @override
  Future<String?> readValue(String key) async =>
      throw const OmniCoreHostUnavailable(
        'Метод core.kv.get отсутствует в OmniCore Host Contract Freeze v1.0',
        method: 'core.kv.get',
      );

  @override
  Future<void> writeValue(String key, String value) async =>
      throw const OmniCoreHostUnavailable(
        'Метод core.kv.set отсутствует в OmniCore Host Contract Freeze v1.0',
        method: 'core.kv.set',
      );

  @override
  Future<void> deleteValue(String key) async =>
      throw const OmniCoreHostUnavailable(
        'Метод core.kv.delete отсутствует в OmniCore Host Contract Freeze v1.0',
        method: 'core.kv.delete',
      );

  @override
  Future<String?> readSecret(
    String key,
  ) async => throw const OmniCoreHostUnavailable(
    'Метод core.secret.get отсутствует в OmniCore Host Contract Freeze v1.0',
    method: 'core.secret.get',
  );

  @override
  Future<void> writeSecret(
    String key,
    String? value,
  ) async => throw const OmniCoreHostUnavailable(
    'Метод core.secret.set отсутствует в OmniCore Host Contract Freeze v1.0',
    method: 'core.secret.set',
  );

  @override
  Future<List<int>> deriveNamespaceKey(
    String namespace,
    String label, {
    int length = 32,
  }) async => throw const OmniCoreHostUnavailable(
    'Хост не экспортирует ключевой материал: core.requestCryptoKey возвращает '
    'только key_fingerprint (Zero-Knowledge); нужен host-side crypto API',
    method: OmniCoreContractV1.methodRequestCryptoKey,
  );

  @override
  Future<void> emitEvent(
    String type, [
    Map<String, Object?> payload = const <String, Object?>{},
  ]) async {
    if (type == 'module.initialized') {
      // Хост уже опубликовал ModuleRegistered при core.registerModule.
      if (_registered) {
        return;
      }
      throw const OmniCoreHostUnavailable(
        'module.initialized требует предварительной регистрации модуля',
        method: OmniCoreContractV1.methodRegisterModule,
      );
    }
    if (type == 'module.panic_lock') {
      await triggerPanicLock(
        reason: '${payload['reason'] ?? 'module_panic_lock'}',
      );
      return;
    }
    final request = OmniCoreHostEventMapper.toHostEventRequest(
      type: type,
      payload: payload,
      timestampMs: _clock().millisecondsSinceEpoch,
    );
    await client.call(OmniCoreContractV1.methodEventsPublish, request);
  }

  @override
  Stream<HostEvent> get events => _events.stream;

  Future<void> dispose() async {
    await _notificationSub?.cancel();
    _notificationSub = null;
    if (!_events.isClosed) {
      await _events.close();
    }
  }
}

/// `VramOrchestrator` поверх `core.vram.*` хоста OmniCore.
class OmniCoreIpcVramOrchestrator implements VramOrchestrator {
  OmniCoreIpcVramOrchestrator({
    required this.client,
    this.moduleId = OmniCoreContractV1.moduleId,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final OmniCoreIpcClient client;
  final String moduleId;
  final DateTime Function() _clock;
  final StreamController<VramEvent> _events =
      StreamController<VramEvent>.broadcast();

  @override
  Future<VramLease> requestLease(VramRequest request) async {
    if (request.exclusive) {
      return VramLease(
        leaseId: '',
        granted: false,
        grantedMb: 0,
        exclusive: false,
        reason:
            'OmniCore IPC не поддерживает эксклюзивную аренду VRAM '
            '(только приоритетные lease-слоты)',
      );
    }
    final effectiveModule = request.moduleId.trim().isEmpty
        ? moduleId
        : request.moduleId;
    try {
      final result = await client.call(
        OmniCoreContractV1.methodVramAcquireLock,
        <String, Object?>{
          'module_id': effectiveModule,
          'priority': OmniCoreContractV1.hostPriorityFor(request.slot),
          'requested_mb': request.requestedMb,
          'purpose': request.reason.isEmpty
              ? 'ai_slot_${request.slot.wireName.toLowerCase()}'
              : request.reason,
        },
      );
      final rawLease = result['lease'];
      if (rawLease is! Map) {
        throw const OmniCoreProtocolException(
          'core.vram.acquireLock: ответ без объекта lease',
        );
      }
      final hostLease = OmniCoreVramLease.fromJson(
        Map<String, Object?>.from(rawLease),
      );
      final lease = hostLease.toVramLease();
      _emit(
        VramEventKind.leaseGranted,
        leaseId: lease.leaseId,
        moduleId: effectiveModule,
        slot: request.slot,
        message: lease.reason,
      );
      return lease;
    } on OmniCoreRpcException catch (error) {
      // Доменный отказ оркестратора VRAM (-32003) — не исключение, а
      // честный отказ в аренде; транспортные/прочие ошибки пробрасываем.
      if (error.code == -32003) {
        return VramLease(
          leaseId: '',
          granted: false,
          grantedMb: 0,
          exclusive: false,
          reason: error.message,
        );
      }
      rethrow;
    }
  }

  @override
  Future<void> releaseLease(String leaseId) async {
    await client.call(
      OmniCoreContractV1.methodVramReleaseLock,
      <String, Object?>{'lease_id': leaseId},
    );
    _emit(VramEventKind.leaseReleased, leaseId: leaseId);
  }

  @override
  Future<int> availableMb() async {
    final snapshot = await status();
    return snapshot.availableMb;
  }

  /// Полный снимок VRAM (`core.vram.status`).
  Future<OmniCoreVramStatus> status() async {
    final result = await client.call(OmniCoreContractV1.methodVramStatus);
    final rawStatus = result['status'];
    if (rawStatus is! Map) {
      throw const OmniCoreProtocolException(
        'core.vram.status: ответ без объекта status',
      );
    }
    return OmniCoreVramStatus.fromJson(Map<String, Object?>.from(rawStatus));
  }

  @override
  Stream<VramEvent> get events => _events.stream;

  void _emit(
    VramEventKind kind, {
    required String leaseId,
    String? moduleId,
    AiSlotRequest? slot,
    String message = '',
  }) {
    if (_events.isClosed) {
      return;
    }
    _events.add(
      VramEvent(
        kind: kind,
        timestampMs: _clock().millisecondsSinceEpoch,
        leaseId: leaseId,
        moduleId: moduleId,
        slot: slot,
        message: message,
      ),
    );
  }

  Future<void> dispose() async {
    if (!_events.isClosed) {
      await _events.close();
    }
  }
}

/// Заглушки недостающих хостов. Они никогда не должны использоваться для
/// работы: любой вызов даёт честную [OmniCoreHostUnavailable].
class _UnavailablePowerHost implements PowerHost {
  const _UnavailablePowerHost();

  Never _fail(String method) => throw OmniCoreHostUnavailable(
    'Хост питания OmniCore недоступен по IPC Contract Freeze v1.0',
    method: method,
  );

  @override
  Future<PowerHostCapabilities> capabilities() =>
      Future<PowerHostCapabilities>.error(
        OmniCoreHostUnavailable(
          'Хост питания OmniCore недоступен по IPC Contract Freeze v1.0',
          method: 'core.power.capabilities',
        ),
      );

  @override
  Future<List<HostPowerSchedule>> listSchedules() async =>
      _fail('core.power.listSchedules');

  @override
  Future<void> upsertSchedule(HostPowerSchedule schedule) async =>
      _fail('core.power.upsertSchedule');

  @override
  Future<void> deleteSchedule(String id) async =>
      _fail('core.power.deleteSchedule');

  @override
  Future<void> armWake(PowerWakeRequest request) async =>
      _fail('core.power.armWake');

  @override
  Future<void> cancelWake(String scheduleId) async =>
      _fail('core.power.cancelWake');

  @override
  Future<void> setExecutionState(PowerExecutionState state) async =>
      _fail('core.power.setExecutionState');

  @override
  Future<void> transition(PowerTransitionRequest request) async =>
      _fail('core.power.transition');

  @override
  Future<PowerHostStatus> status() async => _fail('core.power.status');

  @override
  Future<PowerSetupReport> runSetup(PowerSetupRequest request) async =>
      _fail('core.power.runSetup');
}

class _UnavailableAiRouter implements AiRouter {
  const _UnavailableAiRouter();

  OmniCoreHostUnavailable _fail(String method) => OmniCoreHostUnavailable(
    'AI-роутер OmniCore недоступен по IPC Contract Freeze v1.0',
    method: method,
  );

  @override
  Future<List<AiProviderInfo>> providers() async =>
      throw _fail('core.ai.providers');

  @override
  Future<AiRoutingDecision> route(AiPromptRequest request) async =>
      throw _fail('core.ai.route');

  @override
  Stream<AiStreamEvent> stream(AiPromptRequest request) =>
      Stream<AiStreamEvent>.error(_fail('core.ai.stream'));
}

class _UnavailableTelegramTransport implements TelegramTransport {
  const _UnavailableTelegramTransport();

  OmniCoreHostUnavailable _fail(String method) => OmniCoreHostUnavailable(
    'Telegram-транспорт OmniCore недоступен по IPC Contract Freeze v1.0',
    method: method,
  );

  @override
  Future<void> ensureForumTopics(List<String> topics) async =>
      throw _fail('core.telegram.ensureForumTopics');

  @override
  Future<List<String>> listTopics() async =>
      throw _fail('core.telegram.listTopics');

  @override
  Future<void> joinTopic(String topic) async =>
      throw _fail('core.telegram.joinTopic');

  @override
  Future<TelegramMessageRef> sendMessage({
    required String topic,
    required String text,
    int? replyToMessageId,
  }) async => throw _fail('core.telegram.sendMessage');

  @override
  Future<TelegramMessageRef> editMessage({
    required String topic,
    required int messageId,
    required String text,
  }) async => throw _fail('core.telegram.editMessage');

  @override
  Future<TelegramChunkRef> uploadChunk({
    required String topic,
    required String assetId,
    required int chunkIndex,
    required int totalChunks,
    required List<int> bytes,
  }) async => throw _fail('core.telegram.uploadChunk');

  @override
  Future<List<int>> downloadChunk(TelegramChunkRef ref) async =>
      throw _fail('core.telegram.downloadChunk');

  @override
  Stream<TelegramIncomingMessage> get incoming =>
      const Stream<TelegramIncomingMessage>.empty();

  @override
  Future<void> dispose() async {}
}

class _UnavailableVoiceHost implements VoiceHost {
  const _UnavailableVoiceHost();

  OmniCoreHostUnavailable _fail(String method) => OmniCoreHostUnavailable(
    'Голосовой/экранный агент OmniCore недоступен по IPC Contract Freeze v1.0',
    method: method,
  );

  @override
  VoicePushToTalkState get state => VoicePushToTalkState.idle;

  @override
  Stream<VoicePushToTalkState> get stateStream =>
      const Stream<VoicePushToTalkState>.empty();

  @override
  Future<void> pressPushToTalk() async =>
      throw _fail('core.voice.pressPushToTalk');

  @override
  Future<VoiceTranscript> releasePushToTalk(
    List<int> pcm16, {
    String language = 'ru',
  }) async => throw _fail('core.voice.releasePushToTalk');

  @override
  Future<List<int>> synthesizeSpeech(String text, {String? voice}) async =>
      throw _fail('core.voice.synthesizeSpeech');

  @override
  Future<ScreenCaptureResult> captureScreen({
    required bool allowCloud,
    String? windowTitle,
  }) async => throw _fail('core.voice.captureScreen');

  @override
  Future<void> cancel() async {}
}

class _UnavailableClipboardHost implements ClipboardHost {
  const _UnavailableClipboardHost();

  OmniCoreHostUnavailable _fail(String method) => OmniCoreHostUnavailable(
    'Clipboard-хост OmniCore недоступен по IPC Contract Freeze v1.0',
    method: method,
  );

  @override
  Future<List<ClipboardEntry>> history() async =>
      throw _fail('core.clipboard.history');

  @override
  Future<ClipboardEntry> putText(String text, {bool sensitive = false}) async =>
      throw _fail('core.clipboard.putText');

  @override
  Future<ClipboardEntry?> current() async =>
      throw _fail('core.clipboard.current');

  @override
  Future<void> clearSensitive() async =>
      throw _fail('core.clipboard.clearSensitive');

  @override
  Stream<ClipboardEntry> get changes => const Stream<ClipboardEntry>.empty();
}

class _UnavailableProHost implements ProHost {
  const _UnavailableProHost();

  OmniCoreHostUnavailable _fail(String method) => OmniCoreHostUnavailable(
    'ПРО-хост OmniCore недоступен по IPC Contract Freeze v1.0',
    method: method,
  );

  @override
  Future<List<ProModuleInfo>> modules() async =>
      throw _fail('core.pro.modules');

  @override
  Future<ProModuleInfo> setEnabled(String moduleId, bool enabled) async =>
      throw _fail('core.pro.setEnabled');

  @override
  Future<ProModuleInfo> execute(
    String moduleId, [
    Map<String, Object?> arguments = const <String, Object?>{},
  ]) async => throw _fail('core.pro.execute');
}
