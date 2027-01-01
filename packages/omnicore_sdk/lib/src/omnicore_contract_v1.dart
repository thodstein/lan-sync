/// OmniCore Contract Freeze v1.0: проводной контракт `OmniCoreHostService`.
///
/// Named pipe `\\.\pipe\OmniCoreHost_v1`, JSON-RPC 2.0 поверх 4-байтной
/// big-endian длины кадра (лимит 16 МиБ). Проверено живым прогоном 01.01.2027
/// против `thodstein/OmniCore` (`c254551`): `core.heartbeat`,
/// `core.registerModule` (`crypto_namespace = omnicore-mod-<module>`),
/// `core.requestCryptoKey` (только `key_fingerprint`), `core.vram.acquireLock` /
/// `releaseLock` / `status`, `core.panicLock` + broadcast
/// `core.notify.broadcast`, `core.unregisterModule`, `core.keymap.list`.
///
/// Модуль LAN Sync остаётся самостоятельным (Standalone); этот контракт нужен
/// только для опционального режима `omnicore_host`.
library;

import 'dart:convert';
import 'dart:math';

import 'contracts.dart';
import 'manifest.dart';

/// RPC-ошибка хоста OmniCore (JSON-RPC error object) или ошибка протокола.
class OmniCoreRpcException implements Exception {
  const OmniCoreRpcException({
    required this.code,
    required this.message,
    this.method,
    this.data,
  });

  /// Код JSON-RPC (`-32601` — метод не найден, `-32602` — неверные параметры,
  /// `-32001…-32004` — доменные ошибки `OmniCoreHostService`).
  final int code;
  final String message;
  final String? method;
  final Object? data;

  bool get isMethodNotFound => code == -32601;
  bool get isInvalidParams => code == -32602;

  @override
  String toString() =>
      'OmniCoreRpcException($code${method == null ? '' : ' $method'}): $message';
}

/// Метод/возможность хоста недоступна в текущем Contract Freeze v1.0.
///
/// Честная деградация: адаптер не имитирует успех и не подменяет данные.
class OmniCoreHostUnavailable implements Exception {
  const OmniCoreHostUnavailable(this.message, {this.method});

  final String message;
  final String? method;

  @override
  String toString() =>
      'OmniCoreHostUnavailable${method == null ? '' : '($method)'}: $message';
}

/// Нарушение кадрирования/JSON протокола named pipe.
class OmniCoreProtocolException implements Exception {
  const OmniCoreProtocolException(this.message);

  final String message;

  @override
  String toString() => 'OmniCoreProtocolException: $message';
}

/// Константы и маппинги Contract Freeze v1.0.
class OmniCoreContractV1 {
  const OmniCoreContractV1._();

  static const String version = '1.0.0';
  static const String pipeName = r'\\.\pipe\OmniCoreHost_v1';
  static const int frameLengthBytes = 4;
  static const int maxFrameBytes = 16 * 1024 * 1024;

  /// Идентификатор модуля LAN Sync в реестре хоста.
  static const String moduleId = 'lansync';

  /// Канонический крипто-неймспейс хоста для модуля `lansync`
  /// (`omnicore-mod-{module_id}`, проверяется `ModuleManifest::validate`).
  static const String hostCryptoNamespace = 'omnicore-mod-lansync';

  static const String displayName = 'LAN Sync';
  static const int aiSlotMaxVramMb = 512;
  static const int aiSlotExecutionTimeoutSec = 30;

  // Методы JSON-RPC.
  static const String methodHeartbeat = 'core.heartbeat';
  static const String methodRegisterModule = 'core.registerModule';
  static const String methodUnregisterModule = 'core.unregisterModule';
  static const String methodListModules = 'core.listModules';
  static const String methodRequestCryptoKey = 'core.requestCryptoKey';
  static const String methodVramAcquireLock = 'core.vram.acquireLock';
  static const String methodVramReleaseLock = 'core.vram.releaseLock';
  static const String methodVramStatus = 'core.vram.status';
  static const String methodEventsPublish = 'core.events.publish';
  static const String methodPanicLock = 'core.panicLock';
  static const String methodKeymapList = 'core.keymap.list';
  static const String methodNotifyBroadcast = 'core.notify.broadcast';

  /// Все методы, доступные на хосте в Contract Freeze v1.0.
  static const List<String> knownHostMethods = <String>[
    methodHeartbeat,
    methodRegisterModule,
    methodUnregisterModule,
    methodListModules,
    methodRequestCryptoKey,
    methodVramAcquireLock,
    methodVramReleaseLock,
    methodVramStatus,
    methodEventsPublish,
    methodPanicLock,
    methodKeymapList,
    methodNotifyBroadcast,
  ];

  /// Уровни приватности хоста (`PrivacyLevel` в `omnicore_ipc`).
  static const List<String> hostPrivacyLevels = <String>[
    'AirgappedLocalOnly',
    'StrictLocal',
    'PiiRedactedCloud',
    'OpenCloudAllowed',
  ];

  /// Классы риска `ToolSpec` (serde SCREAMING_SNAKE).
  static const List<String> hostRiskLevels = <String>[
    'READ_ONLY',
    'MUTATING_LOCAL',
    'EXTERNAL_SIDE_EFFECT',
    'DESTRUCTIVE',
  ];

  /// Уровни VRAM-приоритета хоста (`VramPriority`).
  static const List<String> hostVramPriorities = <String>[
    'P0Critical',
    'P1Interactive',
    'P2Background',
  ];

  static const Map<PrivacyLevel, String> _privacyToHost =
      <PrivacyLevel, String>{
        PrivacyLevel.strictLocal: 'StrictLocal',
        PrivacyLevel.sanitizedCloud: 'PiiRedactedCloud',
        PrivacyLevel.fullCloud: 'OpenCloudAllowed',
      };

  /// Маппинг 3 уровней LAN Sync → 4 уровня хоста.
  ///
  /// `AirgappedLocalOnly` не используется по умолчанию: он требует отдельного
  /// согласования на стороне хоста (см. docs/OMNICORE_INTEGRATION.md).
  static String hostPrivacyFor(PrivacyLevel level) => _privacyToHost[level]!;

  static const Map<AiSlotRequest, String> _priorityToHost =
      <AiSlotRequest, String>{
        AiSlotRequest.p0Foreground: 'P0Critical',
        AiSlotRequest.p1Interactive: 'P1Interactive',
        AiSlotRequest.p2Background: 'P2Background',
      };

  /// Маппинг слотов AI LAN Sync → `VramPriority` хоста.
  static String hostPriorityFor(AiSlotRequest slot) => _priorityToHost[slot]!;

  /// Обратный маппинг `VramPriority` хоста → слот LAN Sync.
  static AiSlotRequest slotFromHostPriority(String hostPriority) {
    for (final entry in _priorityToHost.entries) {
      if (entry.value == hostPriority) {
        return entry.key;
      }
    }
    throw FormatException('Неизвестный VramPriority хоста: $hostPriority');
  }
}

/// Маппер манифеста LAN Sync в `ModuleManifest` Contract Freeze v1.0.
class OmniCoreHostManifestMapper {
  const OmniCoreHostManifestMapper._();

  /// Собирает JSON-объект `module_id/...` (snake_case), проходящий
  /// `ModuleManifest::validate` хоста.
  ///
  /// Единственный `privacy_default` хоста выбирается по самому строгому
  /// уровню среди категорий манифеста LAN Sync (per-category политика
  /// продолжает действовать на стороне модуля).
  static Map<String, Object?> toHostManifest(
    ModuleManifest manifest, {
    String displayName = OmniCoreContractV1.displayName,
    List<Map<String, Object?>>? tools,
  }) {
    manifest.ensureValid();
    if (manifest.moduleId != OmniCoreContractV1.moduleId) {
      throw ArgumentError.value(
        manifest.moduleId,
        'manifest.moduleId',
        'Ожидается модуль ${OmniCoreContractV1.moduleId}',
      );
    }
    final hostTools =
        tools ??
        <Map<String, Object?>>[
          <String, Object?>{
            'tool_id': 'lansync.sync_status',
            'module_id': manifest.moduleId,
            'description': 'Возвращает состояние синхронизации и подключённых устройств LAN Sync',
            'json_schema': <String, Object?>{
              'type': 'object',
              'properties': <String, Object?>{},
            },
            'risk_level': 'READ_ONLY',
            'supports_dry_run': true,
            'requires_hitl': false,
            'allowed_privacy_tiers': <String>[
              OmniCoreContractV1.hostPrivacyFor(PrivacyLevel.strictLocal),
            ],
            'semantic_tags': <String>['sync', 'status', 'lansync'],
          },
        ];
    return <String, Object?>{
      'module_id': manifest.moduleId,
      'display_name': displayName,
      'version': manifest.version,
      'crypto_namespace': OmniCoreContractV1.hostCryptoNamespace,
      'telegram_topics': <Map<String, Object?>>[
        for (final topic in manifest.telegramTopics)
          <String, Object?>{
            'topic_tag': topic,
            'description': 'LAN Sync channel $topic',
          },
      ],
      'hot_folders': const <Object?>[],
      'voice_intents': const <Object?>[],
      'rpa_macros': const <Object?>[],
      'keymap': null,
      'tools': hostTools,
      'privacy_default': _strictestHostPrivacy(manifest.privacyDefault),
      'ai_slot_request': <String, Object?>{
        'default_priority': OmniCoreContractV1.hostPriorityFor(
          manifest.aiSlotRequest,
        ),
        'max_vram_mb': OmniCoreContractV1.aiSlotMaxVramMb,
        'execution_timeout_sec': OmniCoreContractV1.aiSlotExecutionTimeoutSec,
      },
    };
  }

  static String _strictestHostPrivacy(Map<String, PrivacyLevel> categories) {
    String? result;
    for (final level in categories.values) {
      final host = OmniCoreContractV1.hostPrivacyFor(level);
      if (result == null) {
        result = host;
        continue;
      }
      if (OmniCoreContractV1.hostPrivacyLevels.indexOf(host) <
          OmniCoreContractV1.hostPrivacyLevels.indexOf(result)) {
        result = host;
      }
    }
    return result ??
        OmniCoreContractV1.hostPrivacyFor(PrivacyLevel.strictLocal);
  }
}

/// Ответ `core.heartbeat`.
class OmniCoreHeartbeat {
  const OmniCoreHeartbeat({
    required this.status,
    required this.timestampMs,
    required this.unlocked,
  });

  final String status;
  final int timestampMs;
  final bool unlocked;

  bool get isAlive => status == 'alive';

  factory OmniCoreHeartbeat.fromResult(Map<String, Object?> result) {
    final status = result['status'];
    final timestamp = result['timestamp_ms'];
    final unlocked = result['unlocked'];
    if (status is! String || timestamp is! int || unlocked is! bool) {
      throw const OmniCoreProtocolException(
        'core.heartbeat: ожидались status/timestamp_ms/unlocked',
      );
    }
    return OmniCoreHeartbeat(
      status: status,
      timestampMs: timestamp,
      unlocked: unlocked,
    );
  }
}

/// Аренда VRAM хоста (`core.vram.acquireLock` → `lease`).
class OmniCoreVramLease {
  const OmniCoreVramLease({
    required this.leaseId,
    required this.moduleId,
    required this.priority,
    required this.allocatedMb,
    required this.purpose,
    required this.acquiredAtMs,
    required this.lastUsedAtMs,
  });

  final String leaseId;
  final String moduleId;
  final String priority;
  final int allocatedMb;
  final String purpose;
  final int acquiredAtMs;
  final int lastUsedAtMs;

  /// Приводит аренду хоста к модели LAN Sync SDK.
  ///
  /// Эксклюзивность не поддерживается IPC-методом хоста — всегда `false`.
  VramLease toVramLease() => VramLease(
    leaseId: leaseId,
    granted: true,
    grantedMb: allocatedMb,
    exclusive: false,
    reason: purpose,
  );

  factory OmniCoreVramLease.fromJson(Map<String, Object?> json) {
    final leaseId = json['lease_id'];
    final moduleId = json['module_id'];
    final priority = json['priority'];
    final allocated = json['allocated_mb'];
    final purpose = json['purpose'];
    final acquired = json['acquired_at_ms'];
    final lastUsed = json['last_used_at_ms'];
    if (leaseId is! String ||
        moduleId is! String ||
        priority is! String ||
        allocated is! int ||
        purpose is! String ||
        acquired is! int ||
        lastUsed is! int) {
      throw const OmniCoreProtocolException(
        'core.vram.acquireLock: неполный объект lease',
      );
    }
    return OmniCoreVramLease(
      leaseId: leaseId,
      moduleId: moduleId,
      priority: priority,
      allocatedMb: allocated,
      purpose: purpose,
      acquiredAtMs: acquired,
      lastUsedAtMs: lastUsed,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'lease_id': leaseId,
    'module_id': moduleId,
    'priority': priority,
    'allocated_mb': allocatedMb,
    'purpose': purpose,
    'acquired_at_ms': acquiredAtMs,
    'last_used_at_ms': lastUsedAtMs,
  };
}

/// Снимок VRAM (`core.vram.status` → `status`).
class OmniCoreVramStatus {
  const OmniCoreVramStatus({
    required this.totalHardwareMb,
    required this.reservedDwmMb,
    required this.workingLimitMb,
    required this.allocatedMb,
    required this.availableMb,
    required this.activeLeases,
  });

  final int totalHardwareMb;
  final int reservedDwmMb;
  final int workingLimitMb;
  final int allocatedMb;
  final int availableMb;
  final List<OmniCoreVramLease> activeLeases;

  factory OmniCoreVramStatus.fromJson(Map<String, Object?> json) {
    int readInt(String key) {
      final value = json[key];
      if (value is! int) {
        throw OmniCoreProtocolException(
          'core.vram.status: поле $key должно быть целым',
        );
      }
      return value;
    }

    final rawLeases = json['active_leases'];
    final leases = <OmniCoreVramLease>[];
    if (rawLeases is List) {
      for (final item in rawLeases) {
        if (item is Map) {
          leases.add(
            OmniCoreVramLease.fromJson(Map<String, Object?>.from(item)),
          );
        }
      }
    }
    return OmniCoreVramStatus(
      totalHardwareMb: readInt('total_hardware_mb'),
      reservedDwmMb: readInt('reserved_dwm_mb'),
      workingLimitMb: readInt('working_limit_mb'),
      allocatedMb: readInt('allocated_mb'),
      availableMb: readInt('available_mb'),
      activeLeases: List<OmniCoreVramLease>.unmodifiable(leases),
    );
  }
}

/// Ответ `core.requestCryptoKey` (ключевой материал хост не раскрывает).
class OmniCoreCryptoKeyInfo {
  const OmniCoreCryptoKeyInfo({
    required this.moduleId,
    required this.purpose,
    required this.keyFingerprint,
  });

  final String moduleId;
  final String purpose;
  final String keyFingerprint;

  factory OmniCoreCryptoKeyInfo.fromResult(Map<String, Object?> result) {
    final moduleId = result['module_id'];
    final purpose = result['purpose'];
    final fingerprint = result['key_fingerprint'];
    if (moduleId is! String || purpose is! String || fingerprint is! String) {
      throw const OmniCoreProtocolException(
        'core.requestCryptoKey: ожидались module_id/purpose/key_fingerprint',
      );
    }
    return OmniCoreCryptoKeyInfo(
      moduleId: moduleId,
      purpose: purpose,
      keyFingerprint: fingerprint,
    );
  }
}

/// Квитанция `core.panicLock`.
class OmniCorePanicReceipt {
  const OmniCorePanicReceipt({
    required this.elapsedMicros,
    required this.masterDekCleared,
    required this.reason,
    required this.subscribersNotified,
    required this.zeroizedKeys,
  });

  final int elapsedMicros;
  final bool masterDekCleared;
  final String reason;
  final int subscribersNotified;
  final int zeroizedKeys;

  factory OmniCorePanicReceipt.fromResult(Map<String, Object?> result) {
    final receipt = result['receipt'];
    if (receipt is! Map) {
      throw const OmniCoreProtocolException('core.panicLock: нет receipt');
    }
    final map = Map<String, Object?>.from(receipt);
    final elapsed = map['elapsed_micros'];
    final cleared = map['master_dek_cleared'];
    final reason = map['reason'];
    final subscribers = map['subscribers_notified'];
    final zeroized = map['zeroized_keys'];
    if (elapsed is! int ||
        cleared is! bool ||
        reason is! String ||
        subscribers is! int ||
        zeroized is! int) {
      throw const OmniCoreProtocolException(
        'core.panicLock: неполная квитанция',
      );
    }
    return OmniCorePanicReceipt(
      elapsedMicros: elapsed,
      masterDekCleared: cleared,
      reason: reason,
      subscribersNotified: subscribers,
      zeroizedKeys: zeroized,
    );
  }
}

/// Маппер уведомлений и событий хоста ↔ `HostEvent` LAN Sync SDK.
class OmniCoreHostEventMapper {
  const OmniCoreHostEventMapper._();

  static const Map<String, String> _kindToType = <String, String>{
    'PanicLock': 'panic_lock',
    'ModuleRegistered': 'module_registered',
    'ModuleUnregistered': 'module_unregistered',
    'ContextProfileChanged': 'context_profile_changed',
    'DocumentAdded': 'document_added',
    'DeadlineChanged': 'deadline_changed',
    'MeetingFinished': 'meeting_finished',
    'UserCorrectedAi': 'user_corrected',
    'FileCaptured': 'file_captured',
    'BackupRequested': 'backup_requested',
  };

  /// `core.notify.broadcast` → [HostEvent]; `null`, если уведомление не
  /// относится к известным broadcast-типам.
  static HostEvent? fromNotification(
    String method,
    Map<String, Object?> params, {
    required int nowMs,
  }) {
    if (method != OmniCoreContractV1.methodNotifyBroadcast) {
      return null;
    }
    final alert = params['alert'];
    if (alert == 'PANIC_LOCK') {
      final triggered = params['triggered_at_ms'];
      return HostEvent(
        type: 'panic_lock',
        timestampMs: triggered is int ? triggered : nowMs,
        payload: <String, Object?>{
          'reason': params['reason'] ?? '',
          'source': 'omnicore_host',
        },
      );
    }
    final rawEvent = params['event'];
    if (rawEvent is Map) {
      return fromOmniEvent(Map<String, Object?>.from(rawEvent));
    }
    return null;
  }

  /// `OmniEvent` хоста → [HostEvent].
  static HostEvent fromOmniEvent(Map<String, Object?> event) {
    final timestamp = event['timestamp_utc_ms'];
    final timestampMs = timestamp is int ? timestamp : 0;
    final source = event['source_module'];
    final rawKind = event['kind'];
    if (rawKind is Map) {
      final kind = Map<String, Object?>.from(rawKind);
      final eventType = kind['event_type'];
      if (eventType is String) {
        final mappedType = _kindToType[eventType];
        final data = kind['data'];
        final payload = <String, Object?>{
          'event_type': eventType,
          'source_module': source ?? '',
          if (event['event_id'] != null) 'event_id': event['event_id'],
          if (data is Map)
            for (final entry in data.entries) '${entry.key}': entry.value,
        };
        return HostEvent(
          type: mappedType ?? 'omnicore_event',
          timestampMs: timestampMs,
          payload: payload,
        );
      }
    }
    return HostEvent(
      type: 'omnicore_event',
      timestampMs: timestampMs,
      payload: <String, Object?>{
        'source_module': source ?? '',
        if (event['event_id'] != null) 'event_id': event['event_id'],
      },
    );
  }

  /// LAN Sync `emitEvent(type, payload)` → `OmniEvent` JSON для
  /// `core.events.publish`.
  ///
  /// В Contract Freeze v1.0 хост принимает только типизированные
  /// `OmniEventKind`; неподдерживаемые типы дают
  /// [OmniCoreHostUnavailable] (без имитации успеха).
  static Map<String, Object?> toHostEventRequest({
    required String type,
    required Map<String, Object?> payload,
    required int timestampMs,
    String? eventId,
    String sourceModule = OmniCoreContractV1.moduleId,
  }) {
    Map<String, Object?>? kind;
    if (type == 'module.panic_lock') {
      kind = <String, Object?>{
        'event_type': 'PanicLock',
        'data': <String, Object?>{
          'reason': payload['reason'] ?? 'module_panic_lock',
          'initiated_at_ms': timestampMs,
        },
      };
    } else if (type == 'module.backup_requested') {
      kind = <String, Object?>{
        'event_type': 'BackupRequested',
        'data': <String, Object?>{
          'snapshot_id': '${payload['snapshot_id'] ?? ''}',
          'target': '${payload['target'] ?? ''}',
        },
      };
    } else if (type == 'module.file_captured') {
      kind = <String, Object?>{
        'event_type': 'FileCaptured',
        'data': <String, Object?>{
          'uri': '${payload['uri'] ?? ''}',
          'path': '${payload['path'] ?? ''}',
        },
      };
    }
    if (kind == null) {
      throw OmniCoreHostUnavailable(
        'Событие "$type" не входит в OmniEventKind Contract Freeze v1.0',
        method: OmniCoreContractV1.methodEventsPublish,
      );
    }
    return <String, Object?>{
      'event_id': eventId ?? generateEventId(),
      'timestamp_utc_ms': timestampMs,
      'source_module': sourceModule,
      'kind': kind,
    };
  }

  /// Детерминированно-валидный UUIDv4-подобный идентификатор события.
  static String generateEventId([Random? random]) {
    final rng = random ?? Random.secure();
    final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    String hex(int from, int to) => bytes
        .sublist(from, to)
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    return '${hex(0, 4)}-${hex(4, 6)}-${hex(6, 8)}-${hex(8, 10)}-${hex(10, 16)}';
  }
}

/// Кодек кадров named pipe: 4-байтная big-endian длина + UTF-8 JSON.
///
/// Лимит кадра — [OmniCoreContractV1.maxFrameBytes]; нулевая длина и
/// превышение лимита отклоняются.
class OmniCoreJsonRpcCodec {
  const OmniCoreJsonRpcCodec();

  /// Кодирует JSON-объект в кадр (длина big-endian).
  List<int> encodeFrame(Object? message) {
    final payload = utf8.encode(jsonEncode(message));
    if (payload.isEmpty || payload.length > OmniCoreContractV1.maxFrameBytes) {
      throw OmniCoreProtocolException(
        'Недопустимый размер кадра: ${payload.length} байт',
      );
    }
    final frame = List<int>.filled(
      OmniCoreContractV1.frameLengthBytes + payload.length,
      0,
    );
    frame[0] = (payload.length >> 24) & 0xff;
    frame[1] = (payload.length >> 16) & 0xff;
    frame[2] = (payload.length >> 8) & 0xff;
    frame[3] = payload.length & 0xff;
    frame.setRange(OmniCoreContractV1.frameLengthBytes, frame.length, payload);
    return frame;
  }

  /// Создаёт потоковый декодер кадров.
  OmniCoreFrameDecoder createDecoder() =>
      OmniCoreFrameDecoder(maxFrameBytes: OmniCoreContractV1.maxFrameBytes);
}

/// Потоковый декодер кадров: принимает произвольные куски байт.
class OmniCoreFrameDecoder {
  OmniCoreFrameDecoder({this.maxFrameBytes = OmniCoreContractV1.maxFrameBytes});

  final int maxFrameBytes;
  final List<int> _buffer = <int>[];

  /// Добавляет порцию байт и возвращает все полностью декодированные кадры.
  ///
  /// Бросает [OmniCoreProtocolException] на нулевой/слишком большой длине,
  /// невалидном UTF-8 или JSON.
  List<Map<String, Object?>> addChunk(List<int> chunk) {
    if (chunk.isNotEmpty) {
      _buffer.addAll(chunk);
    }
    final frames = <Map<String, Object?>>[];
    while (_buffer.length >= OmniCoreContractV1.frameLengthBytes) {
      final length =
          (_buffer[0] << 24) |
          (_buffer[1] << 16) |
          (_buffer[2] << 8) |
          _buffer[3];
      if (length <= 0 || length > maxFrameBytes) {
        throw OmniCoreProtocolException(
          'Некорректная длина кадра: $length (лимит $maxFrameBytes)',
        );
      }
      final total = OmniCoreContractV1.frameLengthBytes + length;
      if (_buffer.length < total) {
        break;
      }
      final payload = _buffer.sublist(
        OmniCoreContractV1.frameLengthBytes,
        total,
      );
      _buffer.removeRange(0, total);
      try {
        final text = utf8.decode(payload);
        final decoded = jsonDecode(text);
        if (decoded is! Map) {
          throw const OmniCoreProtocolException(
            'Кадр JSON-RPC должен быть объектом',
          );
        }
        frames.add(Map<String, Object?>.from(decoded));
      } on OmniCoreProtocolException {
        rethrow;
      } catch (error) {
        throw OmniCoreProtocolException('Некорректный кадр JSON-RPC: $error');
      }
    }
    return frames;
  }

  /// Сколько байт ожидает следующего фрагмента (для диагностики/тестов).
  int get bufferedBytes => _buffer.length;
}
