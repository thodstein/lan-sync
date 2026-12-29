/// Автономный (standalone) хост модуля LAN Sync: in-memory/инъектируемые
/// реализации слоёв питания, VRAM/AI-роутера, Telegram-транспорта, голосового
/// агента и ПРО-модулей.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'contracts.dart';
import 'manifest.dart';

// ---------------------------------------------------------------------------
// Минимальный SHA-256 (без внешних зависимостей)
// ---------------------------------------------------------------------------

class _Sha256 {
  const _Sha256._();

  static const List<int> _k = <int>[
    0x428a2f98,
    0x71374491,
    0xb5c0fbcf,
    0xe9b5dba5,
    0x3956c25b,
    0x59f111f1,
    0x923f82a4,
    0xab1c5ed5,
    0xd807aa98,
    0x12835b01,
    0x243185be,
    0x550c7dc3,
    0x72be5d74,
    0x80deb1fe,
    0x9bdc06a7,
    0xc19bf174,
    0xe49b69c1,
    0xefbe4786,
    0x0fc19dc6,
    0x240ca1cc,
    0x2de92c6f,
    0x4a7484aa,
    0x5cb0a9dc,
    0x76f988da,
    0x983e5152,
    0xa831c66d,
    0xb00327c8,
    0xbf597fc7,
    0xc6e00bf3,
    0xd5a79147,
    0x06ca6351,
    0x14292967,
    0x27b70a85,
    0x2e1b2138,
    0x4d2c6dfc,
    0x53380d13,
    0x650a7354,
    0x766a0abb,
    0x81c2c92e,
    0x92722c85,
    0xa2bfe8a1,
    0xa81a664b,
    0xc24b8b70,
    0xc76c51a3,
    0xd192e819,
    0xd6990624,
    0xf40e3585,
    0x106aa070,
    0x19a4c116,
    0x1e376c08,
    0x2748774c,
    0x34b0bcb5,
    0x391c0cb3,
    0x4ed8aa4a,
    0x5b9cca4f,
    0x682e6ff3,
    0x748f82ee,
    0x78a5636f,
    0x84c87814,
    0x8cc70208,
    0x90befffa,
    0xa4506ceb,
    0xbef9a3f7,
    0xc67178f2,
  ];

  static Uint8List hash(List<int> data) {
    var h0 = 0x6a09e667;
    var h1 = 0xbb67ae85;
    var h2 = 0x3c6ef372;
    var h3 = 0xa54ff53a;
    var h4 = 0x510e527f;
    var h5 = 0x9b05688c;
    var h6 = 0x1f83d9ab;
    var h7 = 0x5be0cd19;

    final bitLength = data.length * 8;
    final paddedLength = ((data.length + 9 + 63) ~/ 64) * 64;
    final message = Uint8List(paddedLength);
    message.setRange(0, data.length, data);
    message[data.length] = 0x80;
    final view = ByteData.sublistView(message);
    view.setUint32(paddedLength - 8, (bitLength ~/ 0x100000000) & 0xffffffff);
    view.setUint32(paddedLength - 4, bitLength & 0xffffffff);

    final w = Uint32List(64);
    for (var offset = 0; offset < paddedLength; offset += 64) {
      for (var i = 0; i < 16; i++) {
        w[i] = view.getUint32(offset + i * 4);
      }
      for (var i = 16; i < 64; i++) {
        final s0 =
            _rotr(w[i - 15], 7) ^ _rotr(w[i - 15], 18) ^ (w[i - 15] >> 3);
        final s1 = _rotr(w[i - 2], 17) ^ _rotr(w[i - 2], 19) ^ (w[i - 2] >> 10);
        w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & 0xffffffff;
      }

      var a = h0;
      var b = h1;
      var c = h2;
      var d = h3;
      var e = h4;
      var f = h5;
      var g = h6;
      var h = h7;
      for (var i = 0; i < 64; i++) {
        final s1 = _rotr(e, 6) ^ _rotr(e, 11) ^ _rotr(e, 25);
        final ch = (e & f) ^ ((~e & 0xffffffff) & g);
        final temp1 = (h + s1 + ch + _k[i] + w[i]) & 0xffffffff;
        final s0 = _rotr(a, 2) ^ _rotr(a, 13) ^ _rotr(a, 22);
        final maj = (a & b) ^ (a & c) ^ (b & c);
        final temp2 = (s0 + maj) & 0xffffffff;
        h = g;
        g = f;
        f = e;
        e = (d + temp1) & 0xffffffff;
        d = c;
        c = b;
        b = a;
        a = (temp1 + temp2) & 0xffffffff;
      }
      h0 = (h0 + a) & 0xffffffff;
      h1 = (h1 + b) & 0xffffffff;
      h2 = (h2 + c) & 0xffffffff;
      h3 = (h3 + d) & 0xffffffff;
      h4 = (h4 + e) & 0xffffffff;
      h5 = (h5 + f) & 0xffffffff;
      h6 = (h6 + g) & 0xffffffff;
      h7 = (h7 + h) & 0xffffffff;
    }

    final out = Uint8List(32);
    final outView = ByteData.sublistView(out);
    outView.setUint32(0, h0);
    outView.setUint32(4, h1);
    outView.setUint32(8, h2);
    outView.setUint32(12, h3);
    outView.setUint32(16, h4);
    outView.setUint32(20, h5);
    outView.setUint32(24, h6);
    outView.setUint32(28, h7);
    return out;
  }

  static int _rotr(int value, int shift) =>
      ((value >> shift) | (value << (32 - shift))) & 0xffffffff;
}

Uint8List _randomBytes(int length) {
  final random = Random.secure();
  return Uint8List.fromList(
    List<int>.generate(length, (_) => random.nextInt(256)),
  );
}

// ---------------------------------------------------------------------------
// CoreHost
// ---------------------------------------------------------------------------

/// In-memory ядро standalone-хоста: KV, секреты, события и вывод ключей.
class InMemoryCoreHost implements CoreHost {
  InMemoryCoreHost({
    DateTime Function()? clock,
    List<int>? masterSecret,
    Map<String, String>? initialValues,
    Map<String, String>? initialSecrets,
  }) : _clock = clock ?? DateTime.now,
       _values = <String, String>{...?initialValues},
       _secrets = <String, String>{...?initialSecrets},
       _masterSecret = masterSecret != null
           ? Uint8List.fromList(masterSecret)
           : _randomBytes(32);

  final DateTime Function() _clock;
  final Map<String, String> _values;
  final Map<String, String> _secrets;
  final Uint8List _masterSecret;
  final StreamController<HostEvent> _events =
      StreamController<HostEvent>.broadcast();

  @override
  ModuleHostMode get hostMode => ModuleHostMode.standalone;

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
    if (_events.isClosed) {
      return;
    }
    _events.add(
      HostEvent(
        type: type,
        timestampMs: _clock().millisecondsSinceEpoch,
        payload: Map<String, Object?>.unmodifiable(payload),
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
    if (length < 1 || length > 64) {
      throw ArgumentError.value(length, 'length', 'допустимо 1..64');
    }
    final out = <int>[];
    var counter = 0;
    while (out.length < length) {
      final input = <int>[
        ..._masterSecret,
        0,
        ...utf8.encode(namespace),
        0,
        ...utf8.encode(label),
        0,
        ...utf8.encode('$counter'),
      ];
      out.addAll(_Sha256.hash(input));
      counter++;
    }
    return Uint8List.fromList(out.sublist(0, length));
  }

  /// Значения KV для проверки в тестах (только несекретные).
  Map<String, String> get values => Map<String, String>.unmodifiable(_values);

  Future<void> dispose() => _events.close();
}

// ---------------------------------------------------------------------------
// PowerHost
// ---------------------------------------------------------------------------

/// Автономный in-memory хост питания (имитация встроенной службы Session 0).
class InMemoryPowerHost implements PowerHost {
  InMemoryPowerHost({DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;
  final Map<String, HostPowerSchedule> _schedules =
      <String, HostPowerSchedule>{};
  final Map<String, PowerWakeRequest> wakeRequests =
      <String, PowerWakeRequest>{};
  final List<PowerExecutionState> executionStates = <PowerExecutionState>[];
  final List<PowerTransitionRequest> transitions = <PowerTransitionRequest>[];
  final List<PowerSetupRequest> setupRequests = <PowerSetupRequest>[];

  bool hibernateEnabled = false;
  bool rtcWakeConfigured = false;
  bool session0ServiceInstalled = true;
  bool session0ServiceRunning = true;
  String? wakeTaskName;
  int? wakeTaskAtMs;
  int? batteryPercent;
  bool onAcPower = true;
  int? lastInputAtMs;
  int? activeConsoleSessionId = 1;

  PowerExecutionState? get lastExecutionState =>
      executionStates.isEmpty ? null : executionStates.last;

  @override
  Future<PowerHostCapabilities> capabilities() async => PowerHostCapabilities(
    platformRole: 'STANDALONE',
    session0ServiceAvailable:
        session0ServiceInstalled && session0ServiceRunning,
    ownsSession0Service: session0ServiceInstalled,
    hibernateEnabled: hibernateEnabled,
    rtcWakeConfigured: rtcWakeConfigured,
    acpiS0LowPowerIdle: true,
    acpiS4Supported: true,
    wowLanSupported: false,
  );

  @override
  Future<List<HostPowerSchedule>> listSchedules() async =>
      List<HostPowerSchedule>.unmodifiable(_schedules.values);

  @override
  Future<void> upsertSchedule(HostPowerSchedule schedule) async {
    _schedules[schedule.id] = schedule;
  }

  @override
  Future<void> deleteSchedule(String id) async {
    _schedules.remove(id);
    wakeRequests.remove(id);
  }

  @override
  Future<void> armWake(PowerWakeRequest request) async {
    wakeRequests[request.scheduleId] = request;
    wakeTaskName = request.scheduleId;
    wakeTaskAtMs = request.wakeAtMs;
  }

  @override
  Future<void> cancelWake(String scheduleId) async {
    wakeRequests.remove(scheduleId);
    if (wakeTaskName == scheduleId) {
      wakeTaskName = null;
      wakeTaskAtMs = null;
    }
  }

  @override
  Future<void> setExecutionState(PowerExecutionState state) async {
    executionStates.add(state);
  }

  @override
  Future<void> transition(PowerTransitionRequest request) async {
    transitions.add(request);
  }

  @override
  Future<PowerHostStatus> status() async => PowerHostStatus(
    batteryPercent: batteryPercent,
    onAcPower: onAcPower,
    lastInputAtMs: lastInputAtMs,
    activeConsoleSessionId: activeConsoleSessionId,
    nowMs: _clock().millisecondsSinceEpoch,
  );

  @override
  Future<PowerSetupReport> runSetup(PowerSetupRequest request) async {
    setupRequests.add(request);
    final nowMs = _clock().millisecondsSinceEpoch;
    final steps = <PowerSetupStepResult>[];
    if (!request.consentGranted) {
      steps.add(
        const PowerSetupStepResult(
          id: 'consent',
          ok: false,
          message: 'Требуется явное подтверждение пользователя',
        ),
      );
      return PowerSetupReport(
        ok: false,
        steps: List<PowerSetupStepResult>.unmodifiable(steps),
        diagnostics: (await capabilities()).toJson(),
        timestampMs: nowMs,
      );
    }
    steps.add(
      const PowerSetupStepResult(
        id: 'consent',
        ok: true,
        message: 'Согласие пользователя подтверждено',
      ),
    );
    steps.add(
      const PowerSetupStepResult(
        id: 'service',
        ok: true,
        alreadyConfigured: true,
        message: 'Встроенная standalone-служба Session 0 активна',
      ),
    );
    if (request.enableHibernate) {
      if (hibernateEnabled) {
        steps.add(
          const PowerSetupStepResult(
            id: 'hibernate',
            ok: true,
            alreadyConfigured: true,
            message: 'Гибернация уже включена',
          ),
        );
      } else {
        hibernateEnabled = true;
        steps.add(
          const PowerSetupStepResult(
            id: 'hibernate',
            ok: true,
            message: 'Гибернация S4 включена',
          ),
        );
      }
    }
    if (request.configureRtcWake) {
      if (rtcWakeConfigured) {
        steps.add(
          const PowerSetupStepResult(
            id: 'rtc_wake',
            ok: true,
            alreadyConfigured: true,
            message: 'RTCWAKE уже настроен',
          ),
        );
      } else {
        rtcWakeConfigured = true;
        steps.add(
          const PowerSetupStepResult(
            id: 'rtc_wake',
            ok: true,
            message: 'RTCWAKE настроен',
          ),
        );
      }
    }
    if (request.registerWakeTask) {
      final targetMs = request.nextWakeAtMs;
      if (targetMs != null) {
        final already =
            wakeTaskName == request.taskName &&
            wakeTaskAtMs == targetMs &&
            wakeRequests[request.taskName] != null;
        if (already) {
          steps.add(
            PowerSetupStepResult(
              id: 'wake_task',
              ok: true,
              alreadyConfigured: true,
              message: 'Задача WakeToRun уже зарегистрирована',
            ),
          );
        } else {
          wakeTaskName = request.taskName;
          wakeTaskAtMs = targetMs;
          wakeRequests[request.taskName] = PowerWakeRequest(
            scheduleId: request.taskName,
            wakeAtMs: targetMs,
            targetState: 'hibernate',
            wakeToRun: true,
            allowDisplay: false,
            reason: 'one_click_setup',
          );
          steps.add(
            const PowerSetupStepResult(
              id: 'wake_task',
              ok: true,
              message: 'Задача ITaskService WakeToRun зарегистрирована',
            ),
          );
        }
      } else {
        steps.add(
          const PowerSetupStepResult(
            id: 'wake_task',
            ok: true,
            message:
                'Задача WakeToRun будет применена при ближайшем расписании',
          ),
        );
      }
    }
    return PowerSetupReport(
      ok: true,
      steps: List<PowerSetupStepResult>.unmodifiable(steps),
      diagnostics: (await capabilities()).toJson(),
      timestampMs: nowMs,
    );
  }
}

// ---------------------------------------------------------------------------
// VramOrchestrator
// ---------------------------------------------------------------------------

/// In-memory оркестратор VRAM с вытеснением фоновых (P2) аренд.
class InMemoryVramOrchestrator implements VramOrchestrator {
  InMemoryVramOrchestrator({this.totalMb = 6144, DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final int totalMb;
  final DateTime Function() _clock;
  final Map<String, VramRequest> _active = <String, VramRequest>{};
  final Map<String, int> _activeMb = <String, int>{};
  final StreamController<VramEvent> _events =
      StreamController<VramEvent>.broadcast();
  int _leaseCounter = 0;

  @override
  Stream<VramEvent> get events => _events.stream;

  bool get _hasForegroundLease => _active.entries.any(
    (entry) =>
        entry.value.slot == AiSlotRequest.p0Foreground ||
        entry.value.slot == AiSlotRequest.p1Interactive,
  );

  int get _usedMb => _activeMb.values.fold(0, (sum, value) => sum + value);

  @override
  Future<int> availableMb() async {
    final available = totalMb - _usedMb;
    return available < 0 ? 0 : available;
  }

  @override
  Future<VramLease> requestLease(VramRequest request) async {
    if (request.requestedMb < 0) {
      throw ArgumentError.value(request.requestedMb, 'requestedMb');
    }
    if (request.exclusive && request.slot != AiSlotRequest.p0Foreground) {
      return VramLease(
        leaseId: '',
        granted: false,
        grantedMb: 0,
        exclusive: false,
        reason: 'Эксклюзивный VRAM разрешён только слоту P0_FOREGROUND',
      );
    }
    if (request.slot == AiSlotRequest.p2Background && _hasForegroundLease) {
      return const VramLease(
        leaseId: '',
        granted: false,
        grantedMb: 0,
        exclusive: false,
        reason: 'yield_to_foreground',
      );
    }

    final preempted = <String>[];
    final nowMs = _clock().millisecondsSinceEpoch;
    if (request.slot.priority <= AiSlotRequest.p1Interactive.priority) {
      final victims = _active.entries
          .where((entry) => entry.value.slot == AiSlotRequest.p2Background)
          .map((entry) => entry.key)
          .toList();
      for (final victim in victims) {
        final victimRequest = _active[victim]!;
        _emit(
          VramEvent(
            kind: VramEventKind.yieldRequested,
            timestampMs: nowMs,
            leaseId: victim,
            moduleId: victimRequest.moduleId,
            slot: victimRequest.slot,
            message: 'Уступить VRAM foreground-задаче',
          ),
        );
        _active.remove(victim);
        _activeMb.remove(victim);
        preempted.add(victim);
        _emit(
          VramEvent(
            kind: VramEventKind.preempted,
            timestampMs: nowMs,
            leaseId: victim,
            moduleId: victimRequest.moduleId,
            slot: victimRequest.slot,
            message: 'Фоновая аренда вытеснена',
          ),
        );
      }
    }

    final available = totalMb - _usedMb;
    if (request.exclusive && _active.isNotEmpty) {
      return VramLease(
        leaseId: '',
        granted: false,
        grantedMb: 0,
        exclusive: false,
        preemptedLeaseIds: List<String>.unmodifiable(preempted),
        reason: 'vram_busy',
      );
    }
    if (request.requestedMb > available) {
      return VramLease(
        leaseId: '',
        granted: false,
        grantedMb: 0,
        exclusive: false,
        preemptedLeaseIds: List<String>.unmodifiable(preempted),
        reason: 'insufficient_vram',
      );
    }

    _leaseCounter++;
    final leaseId = 'vram-${request.moduleId}-$_leaseCounter';
    _active[leaseId] = request;
    _activeMb[leaseId] = request.requestedMb;
    _emit(
      VramEvent(
        kind: VramEventKind.leaseGranted,
        timestampMs: nowMs,
        leaseId: leaseId,
        moduleId: request.moduleId,
        slot: request.slot,
        message: request.exclusive
            ? 'Эксклюзивная аренда'
            : 'Раздельная аренда',
      ),
    );
    return VramLease(
      leaseId: leaseId,
      granted: true,
      grantedMb: request.requestedMb,
      exclusive: request.exclusive,
      preemptedLeaseIds: List<String>.unmodifiable(preempted),
    );
  }

  @override
  Future<void> releaseLease(String leaseId) async {
    final removed = _active.remove(leaseId);
    _activeMb.remove(leaseId);
    if (removed != null) {
      _emit(
        VramEvent(
          kind: VramEventKind.leaseReleased,
          timestampMs: _clock().millisecondsSinceEpoch,
          leaseId: leaseId,
          moduleId: removed.moduleId,
          slot: removed.slot,
        ),
      );
    }
  }

  void _emit(VramEvent event) {
    if (!_events.isClosed) {
      _events.add(event);
    }
  }

  Future<void> dispose() => _events.close();
}

// ---------------------------------------------------------------------------
// AiRouter
// ---------------------------------------------------------------------------

/// Ошибка маршрутизации AI (например, запрет облака в STRICT_LOCAL).
class AiRoutingException implements Exception {
  const AiRoutingException(this.message);
  final String message;

  @override
  String toString() => 'AiRoutingException: $message';
}

typedef AiHandler = FutureOr<String> Function(AiPromptRequest request);

/// In-memory гибридный AI-роутер с Privacy Gate и fallback-цепочкой.
class InMemoryAiRouter implements AiRouter {
  InMemoryAiRouter({
    List<AiProviderInfo>? providers,
    Map<String, AiHandler>? handlers,
    DateTime Function()? clock,
    this.chunkChars = 24,
  }) : _clock = clock ?? DateTime.now,
       _providers = List<AiProviderInfo>.from(
         providers ??
             const <AiProviderInfo>[
               AiProviderInfo(
                 id: 'local-llm',
                 name: 'Локальная модель',
                 kind: 'local',
                 privacyLevel: PrivacyLevel.strictLocal,
                 supportsVision: true,
                 priority: 10,
               ),
               AiProviderInfo(
                 id: 'gemini-flash',
                 name: 'Gemini Flash',
                 kind: 'cloud',
                 privacyLevel: PrivacyLevel.sanitizedCloud,
                 supportsVision: true,
                 priority: 20,
               ),
               AiProviderInfo(
                 id: 'openrouter-free',
                 name: 'OpenRouter Free',
                 kind: 'cloud',
                 privacyLevel: PrivacyLevel.sanitizedCloud,
                 priority: 30,
               ),
               AiProviderInfo(
                 id: 'telegram-bot',
                 name: 'Telegram AI-бот',
                 kind: 'telegram_bot',
                 privacyLevel: PrivacyLevel.sanitizedCloud,
                 priority: 40,
               ),
             ],
       ),
       _handlers = <String, AiHandler>{...?handlers} {
    _handlers.putIfAbsent(
      'local-llm',
      () =>
          (request) => 'локальный ответ: ${request.prompt}',
    );
    _handlers.putIfAbsent(
      'gemini-flash',
      () =>
          (request) => 'облачный ответ: ${request.prompt}',
    );
    _handlers.putIfAbsent(
      'openrouter-free',
      () =>
          (request) => 'резервный облачный ответ: ${request.prompt}',
    );
    _handlers.putIfAbsent(
      'telegram-bot',
      () =>
          (request) => 'ответ Telegram-бота: ${request.prompt}',
    );
  }

  final DateTime Function() _clock;
  final int chunkChars;
  final List<AiProviderInfo> _providers;
  final Map<String, AiHandler> _handlers;

  /// Счётчик фактических вызовов обработчиков по id провайдера (для тестов).
  final Map<String, int> callCounts = <String, int>{};

  @override
  Future<List<AiProviderInfo>> providers() async =>
      List<AiProviderInfo>.unmodifiable(_providers);

  bool _allowed(AiPromptRequest request, AiProviderInfo provider) {
    if (!provider.enabled) {
      return false;
    }
    switch (request.privacyLevel) {
      case PrivacyLevel.strictLocal:
        return provider.isLocal &&
            provider.privacyLevel == PrivacyLevel.strictLocal;
      case PrivacyLevel.sanitizedCloud:
        return provider.isLocal ||
            (provider.kind == 'cloud' &&
                provider.privacyLevel == PrivacyLevel.sanitizedCloud);
      case PrivacyLevel.fullCloud:
        return provider.isLocal ||
            provider.privacyLevel != PrivacyLevel.strictLocal;
    }
  }

  @override
  Future<AiRoutingDecision> route(AiPromptRequest request) async {
    final allowed = _providers.where((p) => _allowed(request, p)).toList()
      ..sort((a, b) => a.priority.compareTo(b.priority));
    if (allowed.isEmpty) {
      throw AiRoutingException(
        'Нет разрешённого AI-провайдера для ${request.privacyLevel.wireName}',
      );
    }
    if (request.providerId != null) {
      final requested = allowed.where((p) => p.id == request.providerId);
      if (requested.isEmpty) {
        throw AiRoutingException(
          'Провайдер ${request.providerId} запрещён для '
          '${request.privacyLevel.wireName}',
        );
      }
      final first = requested.first;
      final fallbacks = allowed
          .where((p) => p.id != first.id)
          .map((p) => p.id)
          .toList();
      return AiRoutingDecision(
        providerId: first.id,
        privacyLevel: request.privacyLevel,
        reason: _routeReason(request.privacyLevel),
        fallbackProviderIds: List<String>.unmodifiable(fallbacks),
      );
    }
    final ordered = allowed.map((p) => p.id).toList();
    return AiRoutingDecision(
      providerId: ordered.first,
      privacyLevel: request.privacyLevel,
      reason: _routeReason(request.privacyLevel),
      fallbackProviderIds: List<String>.unmodifiable(ordered.skip(1)),
    );
  }

  String _routeReason(PrivacyLevel level) {
    switch (level) {
      case PrivacyLevel.strictLocal:
        return 'STRICT_LOCAL: облако и боты запрещены, только локальный провайдер';
      case PrivacyLevel.sanitizedCloud:
        return 'SANITIZED_CLOUD: облако разрешено после очистки, локальный в приоритете';
      case PrivacyLevel.fullCloud:
        return 'FULL_CLOUD: явное разрешение пользователя';
    }
  }

  @override
  Stream<AiStreamEvent> stream(AiPromptRequest request) async* {
    final startedMs = _clock().millisecondsSinceEpoch;
    final candidates = <String>[];
    try {
      final decision = await route(request);
      candidates.add(decision.providerId);
      if (request.allowFallback) {
        candidates.addAll(decision.fallbackProviderIds);
      }
    } on AiRoutingException catch (error) {
      yield AiStreamEvent(
        requestId: request.requestId,
        delta: '',
        done: true,
        error: error.message,
        latencyMs: 0,
      );
      return;
    }

    Object? lastError;
    for (final providerId in candidates) {
      final handler = _handlers[providerId];
      if (handler == null) {
        lastError = StateError('Нет обработчика провайдера $providerId');
        continue;
      }
      callCounts[providerId] = (callCounts[providerId] ?? 0) + 1;
      try {
        final text = await handler(request);
        final pieces = _split(text);
        for (final piece in pieces) {
          yield AiStreamEvent(
            requestId: request.requestId,
            delta: piece,
            done: false,
            providerId: providerId,
          );
        }
        yield AiStreamEvent(
          requestId: request.requestId,
          delta: '',
          done: true,
          providerId: providerId,
          latencyMs: _clock().millisecondsSinceEpoch - startedMs,
          tokenCount: pieces.length,
        );
        return;
      } catch (error) {
        lastError = error;
      }
    }
    yield AiStreamEvent(
      requestId: request.requestId,
      delta: '',
      done: true,
      providerId: candidates.isEmpty ? null : candidates.last,
      error: 'Все AI-провайдеры недоступны: ${_safeError(lastError)}',
      latencyMs: _clock().millisecondsSinceEpoch - startedMs,
    );
  }

  List<String> _split(String text) {
    if (text.isEmpty) {
      return const <String>[''];
    }
    final size = chunkChars < 1 ? 1 : chunkChars;
    final pieces = <String>[];
    for (var start = 0; start < text.length; start += size) {
      final end = min(start + size, text.length);
      pieces.add(text.substring(start, end));
    }
    return pieces;
  }

  String _safeError(Object? error) {
    if (error == null) {
      return 'неизвестная ошибка';
    }
    final message = error is StateError ? error.message : '$error';
    return message.length > 120 ? '${message.substring(0, 120)}…' : message;
  }
}

// ---------------------------------------------------------------------------
// TelegramTransport (SDK)
// ---------------------------------------------------------------------------

/// In-memory loopback-транспорт Telegram для standalone-режима.
class InMemoryTelegramTransport implements TelegramTransport {
  InMemoryTelegramTransport({DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;
  final Set<String> _topics = <String>{};
  final Map<int, TelegramMessageRef> _messages = <int, TelegramMessageRef>{};
  final Map<int, _StoredChunk> _chunks = <int, _StoredChunk>{};
  final StreamController<TelegramIncomingMessage> _incoming =
      StreamController<TelegramIncomingMessage>.broadcast();
  int _nextMessageId = 100;

  @override
  Stream<TelegramIncomingMessage> get incoming => _incoming.stream;

  @override
  Future<void> ensureForumTopics(List<String> topics) async {
    for (final topic in topics) {
      if (!topic.startsWith('#')) {
        throw FormatException('Некорректный топик: $topic');
      }
      _topics.add(topic);
    }
  }

  @override
  Future<List<String>> listTopics() async => List<String>.from(_topics);

  @override
  Future<void> joinTopic(String topic) async {
    _topics.add(topic);
  }

  @override
  Future<TelegramMessageRef> sendMessage({
    required String topic,
    required String text,
    int? replyToMessageId,
  }) async {
    final id = _nextMessageId++;
    final ref = TelegramMessageRef(
      topic: topic,
      messageId: id,
      timestampMs: _clock().millisecondsSinceEpoch,
      text: text,
    );
    _messages[id] = ref;
    return ref;
  }

  @override
  Future<TelegramMessageRef> editMessage({
    required String topic,
    required int messageId,
    required String text,
  }) async {
    final existing = _messages[messageId];
    if (existing == null) {
      throw StateError('Сообщение $messageId не найдено');
    }
    final updated = TelegramMessageRef(
      topic: topic,
      messageId: messageId,
      timestampMs: existing.timestampMs,
      text: text,
      edited: true,
    );
    _messages[messageId] = updated;
    return updated;
  }

  @override
  Future<TelegramChunkRef> uploadChunk({
    required String topic,
    required String assetId,
    required int chunkIndex,
    required int totalChunks,
    required List<int> bytes,
  }) async {
    final id = _nextMessageId++;
    _topics.add(topic);
    final copy = Uint8List.fromList(bytes);
    _chunks[id] = _StoredChunk(
      assetId: assetId,
      chunkIndex: chunkIndex,
      totalChunks: totalChunks,
      bytes: copy,
    );
    return TelegramChunkRef(
      topic: topic,
      messageId: id,
      chunkIndex: chunkIndex,
      totalChunks: totalChunks,
      byteLength: copy.length,
      assetId: assetId,
    );
  }

  @override
  Future<List<int>> downloadChunk(TelegramChunkRef ref) async {
    final stored = _chunks[ref.messageId];
    if (stored == null) {
      throw StateError('Чанк ${ref.messageId} не найден');
    }
    return Uint8List.fromList(stored.bytes);
  }

  /// Сохраняет сообщение и отдаёт его текстовые данные (для loopback-тестов).
  TelegramMessageRef? message(int messageId) => _messages[messageId];

  Future<void> pushIncoming({
    required String topic,
    required String text,
  }) async {
    final id = _nextMessageId++;
    if (!_incoming.isClosed) {
      _incoming.add(
        TelegramIncomingMessage(
          topic: topic,
          messageId: id,
          timestampMs: _clock().millisecondsSinceEpoch,
          text: text,
        ),
      );
    }
  }

  @override
  Future<void> dispose() => _incoming.close();
}

class _StoredChunk {
  const _StoredChunk({
    required this.assetId,
    required this.chunkIndex,
    required this.totalChunks,
    required this.bytes,
  });

  final String assetId;
  final int chunkIndex;
  final int totalChunks;
  final Uint8List bytes;
}

// ---------------------------------------------------------------------------
// VoiceHost
// ---------------------------------------------------------------------------

typedef SttHandler = Future<String> Function(List<int> pcm16, String language);
typedef TtsHandler = List<int> Function(String text, String? voice);

/// In-memory голосовой агент и зрение экрана с Privacy Gate.
class InMemoryVoiceHost implements VoiceHost {
  InMemoryVoiceHost({
    DateTime Function()? clock,
    SttHandler? stt,
    TtsHandler? tts,
    List<int>? screenFrame,
    Set<String>? blockedWindowKeywords,
  }) : _clock = clock ?? DateTime.now,
       _stt = stt,
       _tts = tts,
       _screenFrame = screenFrame,
       _blockedWindowKeywords = <String>{...?blockedWindowKeywords} {
    _blockedWindowKeywords.addAll(<String>[
      'password',
      '1password',
      'keepass',
      'bitwarden',
      'bank',
      'пароль',
      'банк',
    ]);
  }

  final DateTime Function() _clock;
  final SttHandler? _stt;
  final TtsHandler? _tts;
  final List<int>? _screenFrame;
  final Set<String> _blockedWindowKeywords;
  final StreamController<VoicePushToTalkState> _stateController =
      StreamController<VoicePushToTalkState>.broadcast();
  VoicePushToTalkState _state = VoicePushToTalkState.idle;

  final List<List<int>> synthesizedRequests = <List<int>>[];
  int screenCaptureAttempts = 0;
  int cloudCaptureBlocked = 0;
  int sensitiveWindowBlocked = 0;

  @override
  Stream<VoicePushToTalkState> get stateStream => _stateController.stream;

  @override
  VoicePushToTalkState get state => _state;

  void _setState(VoicePushToTalkState state) {
    _state = state;
    if (!_stateController.isClosed) {
      _stateController.add(state);
    }
  }

  @override
  Future<void> pressPushToTalk() async {
    _setState(VoicePushToTalkState.listening);
  }

  @override
  Future<VoiceTranscript> releasePushToTalk(
    List<int> pcm16, {
    String language = 'ru',
  }) async {
    final started = _clock();
    _setState(VoicePushToTalkState.transcribing);
    final text = _stt != null
        ? await _stt(List<int>.unmodifiable(pcm16), language)
        : (pcm16.isEmpty ? '' : '[голос: ${pcm16.length} байт]');
    final latency = _clock().difference(started).inMilliseconds;
    _setState(VoicePushToTalkState.idle);
    return VoiceTranscript(
      text: text,
      language: language,
      confidence: 1,
      latencyMs: latency < 0 ? 0 : latency,
    );
  }

  @override
  Future<List<int>> synthesizeSpeech(String text, {String? voice}) async {
    _setState(VoicePushToTalkState.speaking);
    final bytes = _tts != null
        ? _tts(text, voice)
        : <int>[
            for (final unit in text.codeUnits) ...<int>[
              unit & 0xff,
              (unit >> 8) & 0xff,
            ],
          ];
    synthesizedRequests.add(List<int>.from(bytes));
    _setState(VoicePushToTalkState.idle);
    return bytes;
  }

  @override
  Future<ScreenCaptureResult> captureScreen({
    required bool allowCloud,
    String? windowTitle,
  }) async {
    screenCaptureAttempts++;
    if (allowCloud) {
      cloudCaptureBlocked++;
      return ScreenCaptureResult(
        captured: false,
        redacted: true,
        windowTitle: windowTitle,
        reason: 'Облачная передача экрана запрещена — только локальный VLM',
      );
    }
    if (windowTitle != null) {
      final lower = windowTitle.toLowerCase();
      for (final keyword in _blockedWindowKeywords) {
        if (lower.contains(keyword)) {
          sensitiveWindowBlocked++;
          return ScreenCaptureResult(
            captured: false,
            redacted: true,
            windowTitle: windowTitle,
            reason: 'Окно в чёрном списке приватности',
          );
        }
      }
    }
    return ScreenCaptureResult(
      captured: true,
      redacted: false,
      width: 1920,
      height: 1080,
      windowTitle: windowTitle,
      pngBytes: List<int>.from(
        _screenFrame ??
            const <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A],
      ),
    );
  }

  @override
  Future<void> cancel() async {
    _setState(VoicePushToTalkState.idle);
  }

  Future<void> dispose() => _stateController.close();
}

// ---------------------------------------------------------------------------
// ClipboardHost
// ---------------------------------------------------------------------------

/// In-memory буфер обмена с фильтром паролей/карт и авто-затиранием 30 сек.
class InMemoryClipboardHost implements ClipboardHost {
  InMemoryClipboardHost({
    DateTime Function()? clock,
    this.sensitiveTtl = const Duration(seconds: 30),
    this.maxHistory = 200,
  }) : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;
  final Duration sensitiveTtl;
  final int maxHistory;
  final List<ClipboardEntry> _history = <ClipboardEntry>[];
  final StreamController<ClipboardEntry> _changes =
      StreamController<ClipboardEntry>.broadcast();
  ClipboardEntry? _current;

  static final RegExp _sensitivePattern = RegExp(
    r'(password|passwd|пароль|пин[- ]?код|cvv|cvc|\b\d{13,19}\b|'
    r'\b\d{4}[ -]\d{4}[ -]\d{4}[ -]\d{4}\b)',
    caseSensitive: false,
  );

  /// Признак чувствительного содержимого (пароль/карта/код).
  static bool looksSensitive(String text) => _sensitivePattern.hasMatch(text);

  @override
  Stream<ClipboardEntry> get changes => _changes.stream;

  @override
  Future<List<ClipboardEntry>> history() async {
    _purgeExpired();
    return List<ClipboardEntry>.unmodifiable(_history);
  }

  @override
  Future<ClipboardEntry?> current() async {
    _purgeExpired();
    return _current;
  }

  @override
  Future<ClipboardEntry> putText(String text, {bool sensitive = false}) async {
    final nowMs = _clock().millisecondsSinceEpoch;
    final isSensitive = sensitive || looksSensitive(text);
    final entry = isSensitive
        ? ClipboardEntry(
            text: '••••••••',
            sensitive: true,
            timestampMs: nowMs,
            expiresAtMs: nowMs + sensitiveTtl.inMilliseconds,
          )
        : ClipboardEntry(text: text, sensitive: false, timestampMs: nowMs);
    _current = entry;
    if (!isSensitive) {
      _history.add(entry);
      if (_history.length > maxHistory) {
        _history.removeRange(0, _history.length - maxHistory);
      }
    }
    if (!_changes.isClosed) {
      _changes.add(entry);
    }
    return entry;
  }

  @override
  Future<void> clearSensitive() async {
    if (_current?.sensitive == true) {
      _current = null;
    }
    _history.removeWhere((entry) => entry.sensitive);
  }

  void _purgeExpired() {
    final nowMs = _clock().millisecondsSinceEpoch;
    final current = _current;
    if (current != null &&
        current.expiresAtMs != null &&
        nowMs >= current.expiresAtMs!) {
      _current = null;
    }
  }

  Future<void> clearAll() async {
    _current = null;
    _history.clear();
  }

  Future<void> dispose() => _changes.close();
}

// ---------------------------------------------------------------------------
// ProHost
// ---------------------------------------------------------------------------

/// In-memory реестр ПРО-модулей (7 модулей экосистемы).
class InMemoryProHost implements ProHost {
  InMemoryProHost({DateTime Function()? clock})
    : _clock = clock ?? DateTime.now {
    for (final definition in _definitions) {
      _modules[definition.id] = ProModuleInfo(
        id: definition.id,
        title: definition.title,
        enabled: true,
        available: true,
      );
    }
  }

  static const List<({String id, String title})> _definitions =
      <({String id, String title})>[
        (id: 'screen_recall', title: 'Local Screen Recall'),
        (id: 'meeting_scribe', title: 'Meeting & Call Scribe'),
        (id: 'zero_lag_kvm', title: 'Zero-Lag KVM'),
        (id: 'continuity_clipboard', title: 'Continuity Clipboard'),
        (id: 'visual_rpa', title: 'Visual RPA'),
        (id: 'trip_guard', title: 'Trip Guard'),
        (id: 'self_updater', title: 'Self-Updater'),
      ];

  final DateTime Function() _clock;
  final Map<String, ProModuleInfo> _modules = <String, ProModuleInfo>{};
  final List<({String moduleId, String action, int timestampMs})> activity =
      <({String moduleId, String action, int timestampMs})>[];

  @override
  Future<List<ProModuleInfo>> modules() async =>
      List<ProModuleInfo>.unmodifiable(
        _definitions.map((definition) => _modules[definition.id]!),
      );

  @override
  Future<ProModuleInfo> setEnabled(String moduleId, bool enabled) async {
    final existing = _modules[moduleId];
    if (existing == null) {
      throw ArgumentError.value(moduleId, 'moduleId', 'Неизвестный ПРО-модуль');
    }
    final updated = ProModuleInfo(
      id: existing.id,
      title: existing.title,
      enabled: enabled,
      available: existing.available,
      status: enabled ? 'idle' : 'disabled',
    );
    _modules[moduleId] = updated;
    return updated;
  }

  @override
  Future<ProModuleInfo> execute(
    String moduleId, [
    Map<String, Object?> arguments = const <String, Object?>{},
  ]) async {
    final existing = _modules[moduleId];
    if (existing == null) {
      throw ArgumentError.value(moduleId, 'moduleId', 'Неизвестный ПРО-модуль');
    }
    if (!existing.enabled) {
      throw StateError('ПРО-модуль $moduleId выключен');
    }
    final action = '${arguments['action'] ?? 'status'}';
    activity.add((
      moduleId: moduleId,
      action: action,
      timestampMs: _clock().millisecondsSinceEpoch,
    ));
    final status = _statusFor(moduleId, action);
    final updated = ProModuleInfo(
      id: existing.id,
      title: existing.title,
      enabled: existing.enabled,
      available: existing.available,
      status: status,
    );
    _modules[moduleId] = updated;
    return updated;
  }

  String _statusFor(String moduleId, String action) {
    switch (moduleId) {
      case 'screen_recall':
        return action == 'panic_lock' ? 'locked' : 'recording';
      case 'meeting_scribe':
        return action == 'stop' ? 'idle' : 'recording';
      case 'zero_lag_kvm':
        if (action == 'privacy_curtain') {
          return 'curtain_on';
        }
        if (action == 'stop') {
          return 'idle';
        }
        return 'streaming';
      case 'continuity_clipboard':
        return 'synced';
      case 'visual_rpa':
        return 'replayed';
      case 'trip_guard':
        return action == 'panic_lock' ? 'locked' : 'alert_sent';
      case 'self_updater':
        return action == 'update' ? 'updated' : 'up_to_date';
      default:
        return 'executed';
    }
  }
}

// ---------------------------------------------------------------------------
// StandaloneModuleHost
// ---------------------------------------------------------------------------

/// Автономный хост модуля: встраивает реализации слоёв 3–6.6 без OmniCore.
class StandaloneModuleHost implements ModuleRuntime {
  StandaloneModuleHost({
    ModuleManifest? manifest,
    InMemoryCoreHost? coreHost,
    InMemoryPowerHost? powerHost,
    InMemoryVramOrchestrator? vramOrchestrator,
    InMemoryAiRouter? aiRouter,
    InMemoryTelegramTransport? telegramTransport,
    InMemoryVoiceHost? voiceHost,
    InMemoryClipboardHost? clipboardHost,
    InMemoryProHost? proHost,
    DateTime Function()? clock,
  }) : manifest = manifest ?? ModuleManifest.lanSync(),
       _clock = clock ?? DateTime.now {
    this.manifest.ensureValid();
    core = coreHost ?? InMemoryCoreHost(clock: _clock);
    power = powerHost ?? InMemoryPowerHost(clock: _clock);
    vram = vramOrchestrator ?? InMemoryVramOrchestrator(clock: _clock);
    ai = aiRouter ?? InMemoryAiRouter(clock: _clock);
    telegram = telegramTransport ?? InMemoryTelegramTransport(clock: _clock);
    voice = voiceHost ?? InMemoryVoiceHost(clock: _clock);
    clipboard = clipboardHost ?? InMemoryClipboardHost(clock: _clock);
    pro = proHost ?? InMemoryProHost(clock: _clock);
  }

  @override
  final ModuleManifest manifest;
  final DateTime Function() _clock;

  late final InMemoryCoreHost core;
  late final InMemoryPowerHost power;
  late final InMemoryVramOrchestrator vram;
  late final InMemoryAiRouter ai;
  late final InMemoryTelegramTransport telegram;
  late final InMemoryVoiceHost voice;
  late final InMemoryClipboardHost clipboard;
  late final InMemoryProHost pro;

  String? _activeLeaseId;

  @override
  ModuleHostMode get mode => ModuleHostMode.standalone;

  @override
  Future<void> initialize() async {
    await core.emitEvent('module.initialized', <String, Object?>{
      'moduleId': manifest.moduleId,
      'mode': mode.wireName,
    });
  }

  @override
  Future<String?> readValue(String key) => core.readValue(key);

  @override
  Future<void> writeValue(String key, String value) =>
      core.writeValue(key, value);

  @override
  Future<void> emitEvent(
    String type, [
    Map<String, Object?> payload = const <String, Object?>{},
  ]) => core.emitEvent(type, payload);

  @override
  Stream<HostEvent> get events => core.events;

  @override
  Future<List<int>> deriveKey(String label, {int length = 32}) =>
      core.deriveNamespaceKey(manifest.cryptoNamespace, label, length: length);

  @override
  Future<PowerSetupReport> configurePower(PowerSetupRequest request) =>
      power.runSetup(request);

  @override
  Future<void> armPowerWake(PowerWakeRequest request) => power.armWake(request);

  @override
  Future<void> setPowerExecutionState(PowerExecutionState state) =>
      power.setExecutionState(state);

  @override
  Future<void> requestPowerTransition(PowerTransitionRequest request) =>
      power.transition(request);

  @override
  Future<VramLease> acquireAiSlot({
    int requestedMb = 0,
    bool exclusive = false,
  }) async {
    if (exclusive) {
      throw StateError('Модуль не захватывает VRAM эксклюзивно');
    }
    final existing = _activeLeaseId;
    if (existing != null) {
      await vram.releaseLease(existing);
      _activeLeaseId = null;
    }
    final lease = await vram.requestLease(
      VramRequest(
        moduleId: manifest.moduleId,
        slot: manifest.aiSlotRequest,
        requestedMb: requestedMb,
        exclusive: false,
        reason: 'standalone_ai_slot',
      ),
    );
    if (lease.granted) {
      _activeLeaseId = lease.leaseId;
    }
    return lease;
  }

  @override
  Future<void> releaseAiSlot() async {
    final existing = _activeLeaseId;
    _activeLeaseId = null;
    if (existing != null) {
      await vram.releaseLease(existing);
    }
  }

  @override
  Future<List<AiProviderInfo>> aiProviders() => ai.providers();

  @override
  Stream<AiStreamEvent> streamAi(AiPromptRequest request) => ai.stream(request);

  @override
  Future<void> ensureTelegramTopics() =>
      telegram.ensureForumTopics(manifest.telegramTopics);

  @override
  Future<TelegramMessageRef> sendTelegramMessage({
    required String topic,
    required String text,
  }) => telegram.sendMessage(topic: topic, text: text);

  @override
  Future<TelegramChunkRef> uploadTelegramChunk({
    required String topic,
    required String assetId,
    required int chunkIndex,
    required int totalChunks,
    required List<int> bytes,
  }) => telegram.uploadChunk(
    topic: topic,
    assetId: assetId,
    chunkIndex: chunkIndex,
    totalChunks: totalChunks,
    bytes: bytes,
  );

  @override
  Future<List<int>> downloadTelegramChunk(TelegramChunkRef ref) =>
      telegram.downloadChunk(ref);

  @override
  Future<VoiceTranscript> pushToTalk(
    List<int> pcm16, {
    String language = 'ru',
  }) async {
    await voice.pressPushToTalk();
    return voice.releasePushToTalk(pcm16, language: language);
  }

  @override
  Future<ScreenCaptureResult> captureScreen({
    required bool allowCloud,
    String? windowTitle,
  }) => voice.captureScreen(allowCloud: allowCloud, windowTitle: windowTitle);

  @override
  Future<List<ProModuleInfo>> proModules() => pro.modules();

  @override
  Future<ClipboardEntry> putClipboard(String text, {bool sensitive = false}) =>
      clipboard.putText(text, sensitive: sensitive);

  @override
  Future<void> panicLock() async {
    await clipboard.clearSensitive();
    try {
      await pro.execute('screen_recall', <String, Object?>{
        'action': 'panic_lock',
      });
    } catch (_) {
      // ПРО-модуль может быть выключен.
    }
    await core.emitEvent('module.panic_lock', <String, Object?>{
      'moduleId': manifest.moduleId,
      'timestampMs': _clock().millisecondsSinceEpoch,
    });
  }
}
