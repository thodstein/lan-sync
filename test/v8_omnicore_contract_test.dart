import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:omnicore_sdk/omnicore_sdk.dart';

Map<String, Object?> _fixture(String name) {
  final file = File('test/fixtures/omnicore_host_v1/$name');
  final decoded = jsonDecode(file.readAsStringSync());
  return Map<String, Object?>.from(decoded as Map);
}

void main() {
  group('OmniCoreContractV1 mappings', () {
    test('privacy 3 → 4 уровня хоста', () {
      expect(
        OmniCoreContractV1.hostPrivacyFor(PrivacyLevel.strictLocal),
        'StrictLocal',
      );
      expect(
        OmniCoreContractV1.hostPrivacyFor(PrivacyLevel.sanitizedCloud),
        'PiiRedactedCloud',
      );
      expect(
        OmniCoreContractV1.hostPrivacyFor(PrivacyLevel.fullCloud),
        'OpenCloudAllowed',
      );
    });

    test('приоритеты VRAM слот → VramPriority хоста и обратно', () {
      expect(
        OmniCoreContractV1.hostPriorityFor(AiSlotRequest.p0Foreground),
        'P0Critical',
      );
      expect(
        OmniCoreContractV1.hostPriorityFor(AiSlotRequest.p1Interactive),
        'P1Interactive',
      );
      expect(
        OmniCoreContractV1.hostPriorityFor(AiSlotRequest.p2Background),
        'P2Background',
      );
      for (final slot in AiSlotRequest.values) {
        final wire = OmniCoreContractV1.hostPriorityFor(slot);
        expect(OmniCoreContractV1.slotFromHostPriority(wire), slot);
      }
    });

    test('неизвестный приоритет хоста отклоняется', () {
      expect(
        () => OmniCoreContractV1.slotFromHostPriority('P9Unknown'),
        throwsFormatException,
      );
    });
  });

  group('OmniCoreHostManifestMapper', () {
    final manifest = ModuleManifest.lanSync();

    test('маппит LAN Sync манифест в Contract Freeze v1.0 (snake_case)', () {
      final host = OmniCoreHostManifestMapper.toHostManifest(manifest);
      expect(host['module_id'], 'lansync');
      expect(host['display_name'], 'LAN Sync');
      expect(host['version'], '2.0.0');
      expect(host['crypto_namespace'], 'omnicore-mod-lansync');
      expect(host['keymap'], isNull);
      expect(host['hot_folders'], isEmpty);
      expect(host['voice_intents'], isEmpty);
      expect(host['rpa_macros'], isEmpty);
      final topics = host['telegram_topics'] as List<Object?>;
      expect(topics, hasLength(5));
      expect(
        topics.map((t) => (t as Map<String, Object?>)['topic_tag']).toList(),
        <String>[
          '#inbox_media',
          '#index_sync',
          '#on_demand',
          '#control',
          '#ai_chat',
        ],
      );
      for (final topic in topics) {
        final map = topic as Map<String, Object?>;
        expect((map['description'] as String).isNotEmpty, isTrue);
      }
      expect(host['privacy_default'], 'StrictLocal');
      final slot = host['ai_slot_request'] as Map<String, Object?>;
      expect(slot['default_priority'], 'P2Background');
      expect(slot['max_vram_mb'], 512);
      expect(slot['execution_timeout_sec'], 30);
      final tools = host['tools'] as List<Object?>;
      expect(tools, hasLength(1));
      final tool = Map<String, Object?>.from(tools.first as Map);
      expect(tool['tool_id'], 'lansync.sync_status');
      expect(tool['module_id'], 'lansync');
      expect(tool['risk_level'], 'READ_ONLY');
      expect(tool['supports_dry_run'], isTrue);
      expect(tool['requires_hitl'], isFalse);
      expect(tool['allowed_privacy_tiers'], <String>['StrictLocal']);
      expect((tool['description'] as String).isNotEmpty, isTrue);
    });

    test('все enum-поля манифеста входят в допустимые значения хоста', () {
      final host = OmniCoreHostManifestMapper.toHostManifest(manifest);
      expect(
        OmniCoreContractV1.hostPrivacyLevels,
        contains(host['privacy_default']),
      );
      final tool =
          (host['tools'] as List<Object?>).first as Map<String, Object?>;
      expect(OmniCoreContractV1.hostRiskLevels, contains(tool['risk_level']));
      for (final tier in tool['allowed_privacy_tiers'] as List<Object?>) {
        expect(OmniCoreContractV1.hostPrivacyLevels, contains(tier));
      }
      final slot = host['ai_slot_request'] as Map<String, Object?>;
      expect(
        OmniCoreContractV1.hostVramPriorities,
        contains(slot['default_priority']),
      );
    });

    test('JSON манифеста хоста сериализуется без потери типов', () {
      final host = OmniCoreHostManifestMapper.toHostManifest(manifest);
      final decoded = jsonDecode(jsonEncode(host)) as Map<String, dynamic>;
      expect(decoded['module_id'], 'lansync');
      expect(decoded['telegram_topics'], isA<List<dynamic>>());
      expect(decoded['tools'], isA<List<dynamic>>());
    });

    test('отклоняет чужой moduleId', () {
      final other = ModuleManifest(
        moduleId: 'othermod',
        cryptoNamespace: 'othermod',
        telegramTopics: const <String>['#chat'],
        privacyDefault: const <String, PrivacyLevel>{
          'Docs': PrivacyLevel.strictLocal,
        },
        aiSlotRequest: AiSlotRequest.p2Background,
        version: '1.0.0',
        capabilities: const <String>['sync'],
      );
      expect(
        () => OmniCoreHostManifestMapper.toHostManifest(other),
        throwsArgumentError,
      );
    });

    test('самый строгий privacy_default выбирается по категориям', () {
      final sanitizedOnly = ModuleManifest(
        moduleId: 'lansync',
        cryptoNamespace: 'lansync',
        telegramTopics: const <String>['#ai_chat'],
        privacyDefault: const <String, PrivacyLevel>{
          'Photos': PrivacyLevel.sanitizedCloud,
          'Public': PrivacyLevel.fullCloud,
        },
        aiSlotRequest: AiSlotRequest.p2Background,
        version: '2.0.0',
        capabilities: const <String>['media_server'],
      );
      final host = OmniCoreHostManifestMapper.toHostManifest(sanitizedOnly);
      expect(host['privacy_default'], 'PiiRedactedCloud');
    });

    test('переданные tools подменяют набор по умолчанию', () {
      final host = OmniCoreHostManifestMapper.toHostManifest(
        manifest,
        tools: <Map<String, Object?>>[
          <String, Object?>{
            'tool_id': 'lansync.custom',
            'module_id': 'lansync',
            'description': 'custom tool',
            'json_schema': <String, Object?>{'type': 'object'},
            'risk_level': 'MUTATING_LOCAL',
            'supports_dry_run': true,
            'requires_hitl': false,
            'allowed_privacy_tiers': <String>['StrictLocal'],
            'semantic_tags': <String>['custom'],
          },
        ],
      );
      final tools = host['tools'] as List<Object?>;
      expect(tools, hasLength(1));
      expect(
        (tools.first as Map<String, Object?>)['tool_id'],
        'lansync.custom',
      );
    });
  });

  group('Парсеры ответов хоста (golden-фикстуры 01.01.2027)', () {
    test('core.heartbeat', () {
      final hb = OmniCoreHeartbeat.fromResult(
        _fixture('heartbeat_result.json'),
      );
      expect(hb.status, 'alive');
      expect(hb.isAlive, isTrue);
      expect(hb.unlocked, isTrue);
      expect(hb.timestampMs, 1798807952009);
    });

    test('core.vram.acquireLock → VramLease LAN Sync', () {
      final result = _fixture('vram_acquire_result.json');
      final lease = OmniCoreVramLease.fromJson(
        Map<String, Object?>.from(result['lease'] as Map),
      );
      expect(lease.leaseId, 'afec3efa-d975-4295-84e9-46bce16bd06a');
      expect(lease.moduleId, 'lansync');
      expect(lease.priority, 'P2Background');
      expect(lease.allocatedMb, 256);
      expect(lease.purpose, 'lansync_smoke');
      expect(lease.acquiredAtMs, 1798807952079);
      final sdkLease = lease.toVramLease();
      expect(sdkLease.leaseId, lease.leaseId);
      expect(sdkLease.granted, isTrue);
      expect(sdkLease.grantedMb, 256);
      expect(sdkLease.exclusive, isFalse);
      expect(sdkLease.preemptedLeaseIds, isEmpty);
      expect(sdkLease.reason, 'lansync_smoke');
    });

    test('core.vram.status', () {
      final result = _fixture('vram_status_result.json');
      final status = OmniCoreVramStatus.fromJson(
        Map<String, Object?>.from(result['status'] as Map),
      );
      expect(status.totalHardwareMb, 6144);
      expect(status.reservedDwmMb, 820);
      expect(status.workingLimitMb, 5324);
      expect(status.allocatedMb, 256);
      expect(status.availableMb, 5068);
      expect(status.activeLeases, hasLength(1));
      expect(status.activeLeases.first.leaseId, contains('afec3efa'));
    });

    test('core.requestCryptoKey — только fingerprint', () {
      final info = OmniCoreCryptoKeyInfo.fromResult(
        _fixture('request_crypto_key_result.json'),
      );
      expect(info.moduleId, 'lansync');
      expect(info.purpose, 'db');
      expect(info.keyFingerprint, hasLength(64));
      expect(
        info.keyFingerprint,
        '69b9e9b5e57d609788151401956f73e63372d9eb0f7ef0714329b80b399f11e0',
      );
    });

    test('core.panicLock receipt', () {
      final receipt = OmniCorePanicReceipt.fromResult(
        _fixture('panic_lock_result.json'),
      );
      expect(receipt.masterDekCleared, isTrue);
      expect(receipt.reason, 'lansync_smoke');
      expect(receipt.subscribersNotified, 1);
      expect(receipt.zeroizedKeys, 1);
      expect(receipt.elapsedMicros, 16);
    });

    test('битые/неполные ответы отклоняются протокольной ошибкой', () {
      expect(
        () =>
            OmniCoreHeartbeat.fromResult(<String, Object?>{'status': 'alive'}),
        throwsA(isA<OmniCoreProtocolException>()),
      );
      expect(
        () => OmniCorePanicReceipt.fromResult(<String, Object?>{}),
        throwsA(isA<OmniCoreProtocolException>()),
      );
      expect(
        () => OmniCoreVramStatus.fromJson(<String, Object?>{
          'total_hardware_mb': 6144,
        }),
        throwsA(isA<OmniCoreProtocolException>()),
      );
    });

    test('core.registerModule result', () {
      final result = _fixture('register_module_result.json');
      expect(result['registered'], 'lansync');
    });
  });

  group('OmniCoreHostEventMapper', () {
    test('broadcast PANIC_LOCK → HostEvent panic_lock', () {
      final notification = _fixture('notify_panic_broadcast.json');
      final params = Map<String, Object?>.from(notification['params'] as Map);
      final event = OmniCoreHostEventMapper.fromNotification(
        notification['method'] as String,
        params,
        nowMs: 1,
      );
      expect(event, isNotNull);
      expect(event!.type, 'panic_lock');
      expect(event.timestampMs, 1798807952081);
      expect(event.payload['reason'], 'lansync_smoke');
      expect(event.payload['source'], 'omnicore_host');
    });

    test('OmniEvent вида PanicLock → HostEvent panic_lock', () {
      final event = OmniCoreHostEventMapper.fromOmniEvent(<String, Object?>{
        'event_id': 'evt-1',
        'timestamp_utc_ms': 123456,
        'source_module': 'lansync',
        'kind': <String, Object?>{
          'event_type': 'PanicLock',
          'data': <String, Object?>{
            'reason': 'module_panic_lock',
            'initiated_at_ms': 123456,
          },
        },
      });
      expect(event.type, 'panic_lock');
      expect(event.timestampMs, 123456);
      expect(event.payload['event_type'], 'PanicLock');
      expect(event.payload['reason'], 'module_panic_lock');
      expect(event.payload['event_id'], 'evt-1');
    });

    test('неизвестный OmniEventKind → omnicore_event с данными', () {
      final event = OmniCoreHostEventMapper.fromOmniEvent(<String, Object?>{
        'timestamp_utc_ms': 5,
        'source_module': 'docradar',
        'kind': <String, Object?>{
          'event_type': 'DocumentAdded',
          'data': <String, Object?>{'uri': 'omnicore://docradar/doc/1'},
        },
      });
      expect(event.type, 'document_added');
      expect(event.payload['uri'], 'omnicore://docradar/doc/1');
      expect(event.payload['source_module'], 'docradar');
    });

    test('уведомление другого метода игнорируется', () {
      expect(
        OmniCoreHostEventMapper.fromNotification(
          'core.heartbeat',
          const <String, Object?>{},
          nowMs: 1,
        ),
        isNull,
      );
    });

    test('module.panic_lock → OmniEvent PanicLock для core.events.publish', () {
      final request = OmniCoreHostEventMapper.toHostEventRequest(
        type: 'module.panic_lock',
        payload: const <String, Object?>{'reason': 'ui_action'},
        timestampMs: 777,
        eventId: 'fixed-id',
      );
      expect(request['event_id'], 'fixed-id');
      expect(request['timestamp_utc_ms'], 777);
      expect(request['source_module'], 'lansync');
      final kind = request['kind'] as Map<String, Object?>;
      expect(kind['event_type'], 'PanicLock');
      final data = kind['data'] as Map<String, Object?>;
      expect(data['reason'], 'ui_action');
      expect(data['initiated_at_ms'], 777);
    });

    test('неподдерживаемый тип события даёт OmniCoreHostUnavailable', () {
      expect(
        () => OmniCoreHostEventMapper.toHostEventRequest(
          type: 'lansync.custom_event',
          payload: const <String, Object?>{},
          timestampMs: 1,
        ),
        throwsA(isA<OmniCoreHostUnavailable>()),
      );
    });

    test('generateEventId возвращает валидный UUIDv4', () {
      final id = OmniCoreHostEventMapper.generateEventId();
      expect(
        id,
        matches(
          RegExp(
            r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
          ),
        ),
      );
    });
  });

  group('Кадрирование JSON-RPC (big-endian, 16 МиБ)', () {
    const codec = OmniCoreJsonRpcCodec();

    test('encode → decode round-trip', () {
      final frame = codec.encodeFrame(<String, Object?>{
        'jsonrpc': '2.0',
        'id': 7,
        'result': <String, Object?>{'ok': true},
      });
      expect(frame[0], 0);
      expect(frame[1], 0);
      final length = (frame[2] << 8) | frame[3];
      expect(length, frame.length - 4);
      final decoded = codec.createDecoder().addChunk(frame);
      expect(decoded, hasLength(1));
      expect(decoded.first['id'], 7);
    });

    test('частичные чтения по одному байту восстанавливают кадр', () {
      final frame = codec.encodeFrame(<String, Object?>{
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'core.heartbeat',
      });
      final decoder = codec.createDecoder();
      final collected = <Map<String, Object?>>[];
      for (final byte in frame) {
        collected.addAll(decoder.addChunk(<int>[byte]));
      }
      expect(collected, hasLength(1));
      expect(collected.first['method'], 'core.heartbeat');
      expect(decoder.bufferedBytes, 0);
    });

    test('несколько кадров в одном chunk декодируются подряд', () {
      final a = codec.encodeFrame(<String, Object?>{'id': 1, 'result': 1});
      final b = codec.encodeFrame(<String, Object?>{'id': 2, 'result': 2});
      final decoded = codec.createDecoder().addChunk(<int>[...a, ...b]);
      expect(decoded.map((m) => m['id']).toList(), <int>[1, 2]);
    });

    test('нулевая длина кадра отклоняется', () {
      expect(
        () => codec.createDecoder().addChunk(<int>[0, 0, 0, 0]),
        throwsA(isA<OmniCoreProtocolException>()),
      );
    });

    test('длина больше 16 МиБ отклоняется', () {
      final length = OmniCoreContractV1.maxFrameBytes + 1;
      expect(
        () => codec.createDecoder().addChunk(<int>[
          (length >> 24) & 0xff,
          (length >> 16) & 0xff,
          (length >> 8) & 0xff,
          length & 0xff,
        ]),
        throwsA(isA<OmniCoreProtocolException>()),
      );
    });

    test('encode не пропускает кадр больше лимита', () {
      final huge = 'x' * (OmniCoreContractV1.maxFrameBytes + 1);
      expect(
        () => codec.encodeFrame(<String, Object?>{'data': huge}),
        throwsA(isA<OmniCoreProtocolException>()),
      );
    });

    test('невалидный JSON внутри кадра — протокольная ошибка', () {
      final payload = utf8.encode('not-json');
      final frame = <int>[
        0,
        0,
        (payload.length >> 8) & 0xff,
        payload.length & 0xff,
        ...payload,
      ];
      expect(
        () => codec.createDecoder().addChunk(frame),
        throwsA(isA<OmniCoreProtocolException>()),
      );
    });

    test('невалидный UTF-8 — протокольная ошибка', () {
      final frame = <int>[0, 0, 0, 2, 0xff, 0xfe];
      expect(
        () => codec.createDecoder().addChunk(frame),
        throwsA(isA<OmniCoreProtocolException>()),
      );
    });

    test('Uint8List-чанки принимаются наравне с List<int>', () {
      final frame = Uint8List.fromList(
        codec.encodeFrame(<String, Object?>{'id': 9, 'result': 'ok'}),
      );
      final decoded = codec.createDecoder().addChunk(frame);
      expect(decoded.single['result'], 'ok');
    });
  });
}
