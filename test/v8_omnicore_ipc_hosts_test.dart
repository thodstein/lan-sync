import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/v2/omnicore/ipc_hosts.dart';
import 'package:lan_sync/v2/omnicore/omnicore_ipc_client.dart';
// ignore: depend_on_referenced_packages
import 'package:omnicore_sdk/omnicore_sdk.dart';

import 'v8_omnicore_fake_host.dart';

Map<String, Object?> _fixture(String name) {
  final file = File('test/fixtures/omnicore_host_v1/$name');
  final decoded = jsonDecode(file.readAsStringSync());
  return Map<String, Object?>.from(decoded as Map);
}

FakeOmniHost _standardHost() {
  final host = FakeOmniHost();
  host.handlers['core.heartbeat'] = (params) =>
      _fixture('heartbeat_result.json');
  host.handlers['core.registerModule'] = (params) => <String, Object?>{
    'registered': params['module_id'],
  };
  host.handlers['core.unregisterModule'] = (params) => <String, Object?>{
    'unregistered': params['module_id'],
  };
  host.handlers['core.requestCryptoKey'] = (params) =>
      _fixture('request_crypto_key_result.json');
  host.handlers['core.panicLock'] = (params) =>
      _fixture('panic_lock_result.json');
  host.handlers['core.vram.acquireLock'] = (params) =>
      _fixture('vram_acquire_result.json');
  host.handlers['core.vram.releaseLock'] = (params) => <String, Object?>{
    'released': <String, Object?>{'lease_id': params['lease_id']},
  };
  host.handlers['core.vram.status'] = (params) =>
      _fixture('vram_status_result.json');
  host.handlers['core.events.publish'] = (params) => <String, Object?>{
    'delivered': 1,
  };
  return host;
}

OmniCoreIpcClient _clientFor(FakeOmniHost host) => OmniCoreIpcClient(
  transportFactory: host.createTransport,
  requestTimeout: const Duration(milliseconds: 300),
  connectTimeout: const Duration(milliseconds: 300),
);

void main() {
  group('OmniCoreIpcCoreHost', () {
    late FakeOmniHost host;
    late OmniCoreIpcClient client;
    late OmniCoreIpcCoreHost core;
    final manifest = ModuleManifest.lanSync();

    setUp(() async {
      host = _standardHost();
      client = _clientFor(host);
      core = OmniCoreIpcCoreHost(client: client, manifest: manifest);
    });

    tearDown(() async {
      await core.dispose();
      await client.close();
    });

    test('register: отправляет маппированный манифест хоста и фиксирует регистрацию', () async {
      await core.register();
      expect(core.isRegistered, isTrue);
      final call = host.callsOf('core.registerModule').single;
      final params = Map<String, Object?>.from(call['params'] as Map);
      expect(params, OmniCoreHostManifestMapper.toHostManifest(manifest));
      expect(params['crypto_namespace'], 'omnicore-mod-lansync');
      expect(params['module_id'], 'lansync');
    });

    test(
      'register: неожиданный ответ хоста → OmniCoreProtocolException',
      () async {
        host.handlers['core.registerModule'] = (params) => <String, Object?>{
          'registered': 'someone_else',
        };
        await expectLater(
          core.register(),
          throwsA(isA<OmniCoreProtocolException>()),
        );
        expect(core.isRegistered, isFalse);
      },
    );

    test(
      'register: ошибка хоста пробрасывается как OmniCoreRpcException',
      () async {
        host.handlers['core.registerModule'] = (params) =>
            const HostRpcError(-32001, 'module is already registered');
        await expectLater(
          core.register(),
          throwsA(
            isA<OmniCoreRpcException>().having(
              (e) => e.message,
              'message',
              contains('already registered'),
            ),
          ),
        );
      },
    );

    test('unregister: снимает регистрацию модуля', () async {
      await core.register();
      await core.unregister();
      expect(core.isRegistered, isFalse);
      expect(
        (host.callsOf('core.unregisterModule').single['params']
            as Map)['module_id'],
        'lansync',
      );
    });

    test('heartbeat и fingerprint', () async {
      final hb = await core.heartbeat();
      expect(hb.status, 'alive');
      final info = await core.cryptoKeyFingerprint(purpose: 'db');
      expect(info.keyFingerprint, hasLength(64));
      final call = host.callsOf('core.requestCryptoKey').single;
      final params = call['params'] as Map;
      expect(params['module_id'], 'lansync');
      expect(params['purpose'], 'db');
    });

    test('triggerPanicLock возвращает квитанцию', () async {
      final receipt = await core.triggerPanicLock(reason: 'lansync_smoke');
      expect(receipt.masterDekCleared, isTrue);
      expect(receipt.subscribersNotified, 1);
      expect(
        (host.callsOf('core.panicLock').single['params'] as Map)['reason'],
        'lansync_smoke',
      );
    });

    test('KV/секреты и ключевой материал честно недоступны', () async {
      await expectLater(
        core.readValue('k'),
        throwsA(isA<OmniCoreHostUnavailable>()),
      );
      await expectLater(
        core.writeValue('k', 'v'),
        throwsA(isA<OmniCoreHostUnavailable>()),
      );
      await expectLater(
        core.deleteValue('k'),
        throwsA(isA<OmniCoreHostUnavailable>()),
      );
      await expectLater(
        core.readSecret('s'),
        throwsA(isA<OmniCoreHostUnavailable>()),
      );
      await expectLater(
        core.writeSecret('s', 'v'),
        throwsA(isA<OmniCoreHostUnavailable>()),
      );
      await expectLater(
        core.deriveNamespaceKey('lansync', 'db'),
        throwsA(
          isA<OmniCoreHostUnavailable>().having(
            (e) => e.method,
            'method',
            'core.requestCryptoKey',
          ),
        ),
      );
    });

    test('emitEvent: module.initialized только после регистрации', () async {
      await expectLater(
        core.emitEvent('module.initialized'),
        throwsA(isA<OmniCoreHostUnavailable>()),
      );
      await core.register();
      await core.emitEvent('module.initialized');
      // Повторная публикация события не выполняется: хост уже опубликовал
      // ModuleRegistered при регистрации.
      expect(host.callsOf('core.events.publish'), isEmpty);
    });

    test('emitEvent: module.panic_lock вызывает core.panicLock', () async {
      await core.emitEvent('module.panic_lock', <String, Object?>{
        'reason': 'ui_panic',
      });
      expect(host.callsOf('core.panicLock'), hasLength(1));
      expect(host.callsOf('core.events.publish'), isEmpty);
    });

    test(
      'emitEvent: module.backup_requested уходит как OmniEvent BackupRequested',
      () async {
        await core.emitEvent('module.backup_requested', <String, Object?>{
          'snapshot_id': 'snap-42',
          'target': 'nas',
        });
        final call = host.callsOf('core.events.publish').single;
        final params = Map<String, Object?>.from(call['params'] as Map);
        expect(params['source_module'], 'lansync');
        expect(params['event_id'], isA<String>());
        final kind = params['kind'] as Map<String, Object?>;
        expect(kind['event_type'], 'BackupRequested');
        final data = kind['data'] as Map<String, Object?>;
        expect(data['snapshot_id'], 'snap-42');
        expect(data['target'], 'nas');
      },
    );

    test('emitEvent: неизвестный тип → OmniCoreHostUnavailable', () async {
      await expectLater(
        core.emitEvent('lansync.unknown_event'),
        throwsA(isA<OmniCoreHostUnavailable>()),
      );
    });

    test('события хоста маппятся в поток events (PANIC_LOCK)', () async {
      await client.connect();
      final events = <HostEvent>[];
      final sub = core.events.listen(events.add);
      host.pushNotification('core.notify.broadcast', <String, Object?>{
        'alert': 'PANIC_LOCK',
        'reason': 'lansync_smoke',
        'triggered_at_ms': 1798807952081,
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(events, hasLength(1));
      expect(events.first.type, 'panic_lock');
      expect(events.first.timestampMs, 1798807952081);
      expect(events.first.payload['reason'], 'lansync_smoke');
      await sub.cancel();
    });

    test('OmniEvent-уведомление маппится в events', () async {
      await client.connect();
      final events = <HostEvent>[];
      final sub = core.events.listen(events.add);
      host.pushNotification('core.notify.broadcast', <String, Object?>{
        'event': <String, Object?>{
          'event_id': 'evt-9',
          'timestamp_utc_ms': 4242,
          'source_module': 'docradar',
          'kind': <String, Object?>{
            'event_type': 'DocumentAdded',
            'data': <String, Object?>{'uri': 'omnicore://docradar/doc/1'},
          },
        },
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(events, hasLength(1));
      expect(events.first.type, 'document_added');
      expect(events.first.timestampMs, 4242);
      await sub.cancel();
    });
  });

  group('OmniCoreIpcVramOrchestrator', () {
    late FakeOmniHost host;
    late OmniCoreIpcClient client;
    late OmniCoreIpcVramOrchestrator vram;

    setUp(() async {
      host = _standardHost();
      client = _clientFor(host);
      vram = OmniCoreIpcVramOrchestrator(client: client);
    });

    tearDown(() async {
      await vram.dispose();
      await client.close();
    });

    test(
      'requestLease: маппит слот/приоритет/размер и возвращает аренду',
      () async {
        final lease = await vram.requestLease(
          const VramRequest(
            moduleId: 'lansync',
            slot: AiSlotRequest.p2Background,
            requestedMb: 256,
            exclusive: false,
            reason: 'lansync_smoke',
          ),
        );
        expect(lease.granted, isTrue);
        expect(lease.grantedMb, 256);
        expect(lease.leaseId, 'afec3efa-d975-4295-84e9-46bce16bd06a');
        expect(lease.exclusive, isFalse);
        expect(lease.reason, 'lansync_smoke');
        final call = host.callsOf('core.vram.acquireLock').single;
        final params = Map<String, Object?>.from(call['params'] as Map);
        expect(params['module_id'], 'lansync');
        expect(params['priority'], 'P2Background');
        expect(params['requested_mb'], 256);
        expect(params['purpose'], 'lansync_smoke');
      },
    );

    test('requestLease: пустой moduleId заменяется на lansync, пустой reason — на ai_slot_*', () async {
      await vram.requestLease(
        const VramRequest(
          moduleId: '',
          slot: AiSlotRequest.p1Interactive,
          requestedMb: 64,
        ),
      );
      final params =
          host.callsOf('core.vram.acquireLock').single['params'] as Map;
      expect(params['module_id'], 'lansync');
      expect(params['priority'], 'P1Interactive');
      expect(params['purpose'], 'ai_slot_p1_interactive');
    });

    test('requestLease: эксклюзивная аренда отклоняется без RPC', () async {
      final lease = await vram.requestLease(
        const VramRequest(
          moduleId: 'lansync',
          slot: AiSlotRequest.p0Foreground,
          requestedMb: 1024,
          exclusive: true,
        ),
      );
      expect(lease.granted, isFalse);
      expect(lease.exclusive, isFalse);
      expect(host.callsOf('core.vram.acquireLock'), isEmpty);
      expect(lease.reason, contains('эксклюзив'));
    });

    test(
      'requestLease: доменный отказ -32003 → granted=false с причиной',
      () async {
        host.handlers['core.vram.acquireLock'] = (params) => const HostRpcError(
          -32003,
          'VRAM limit exceeded: only 5068 MB free',
        );
        final lease = await vram.requestLease(
          const VramRequest(
            moduleId: 'lansync',
            slot: AiSlotRequest.p2Background,
            requestedMb: 8000,
          ),
        );
        expect(lease.granted, isFalse);
        expect(lease.grantedMb, 0);
        expect(lease.reason, contains('VRAM limit exceeded'));
      },
    );

    test('requestLease: прочие RPC-ошибки пробрасываются', () async {
      host.handlers['core.vram.acquireLock'] = (params) =>
          const HostRpcError(-32602, 'invalid params');
      await expectLater(
        vram.requestLease(
          const VramRequest(
            moduleId: 'lansync',
            slot: AiSlotRequest.p2Background,
            requestedMb: 1,
          ),
        ),
        throwsA(isA<OmniCoreRpcException>()),
      );
    });

    test(
      'lease_granted и lease_released события эмитятся в поток events',
      () async {
        final events = <VramEvent>[];
        final sub = vram.events.listen(events.add);
        final lease = await vram.requestLease(
          const VramRequest(
            moduleId: 'lansync',
            slot: AiSlotRequest.p2Background,
            requestedMb: 128,
          ),
        );
        await vram.releaseLease(lease.leaseId);
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(events.map((e) => e.kind).toList(), <VramEventKind>[
          VramEventKind.leaseGranted,
          VramEventKind.leaseReleased,
        ]);
        expect(events.first.leaseId, lease.leaseId);
        expect(
          (host.callsOf('core.vram.releaseLock').single['params']
              as Map)['lease_id'],
          lease.leaseId,
        );
        await sub.cancel();
      },
    );

    test('availableMb и status возвращают данные core.vram.status', () async {
      expect(await vram.availableMb(), 5068);
      final status = await vram.status();
      expect(status.workingLimitMb, 5324);
      expect(status.reservedDwmMb, 820);
      expect(status.activeLeases, hasLength(1));
    });

    test('status: ответ без status → OmniCoreProtocolException', () async {
      host.handlers['core.vram.status'] = (params) => <String, Object?>{
        'unexpected': true,
      };
      await expectLater(
        vram.status(),
        throwsA(isA<OmniCoreProtocolException>()),
      );
    });
  });

  group('OmniCoreModeResolver', () {
    test('недоступный хост → Standalone с диагностикой', () async {
      final resolver = OmniCoreModeResolver(
        transportFactory: _FailingTransport.new,
        probeTimeout: const Duration(milliseconds: 200),
      );
      final result = await resolver.probe();
      final availability = result.availability;
      expect(result.client, isNull);
      expect(availability.reachable, isFalse);
      expect(availability.resolvedMode, ModuleHostMode.standalone);
      expect(availability.error, contains('pipe missing'));
      expect(availability.hostSupport.values.every((v) => v == false), isTrue);
      expect(availability.summary, contains('Standalone'));
    }, skip: !Platform.isWindows ? 'Windows-only probe' : false);

    test(
      'живой хост без остальных IPC-методов → Standalone, vram поддержан',
      () async {
        final host = _standardHost();
        final resolver = OmniCoreModeResolver(
          transportFactory: host.createTransport,
          probeTimeout: const Duration(milliseconds: 300),
        );
        final result = await resolver.probe();
        final availability = result.availability;
        expect(
          result.client,
          isNull,
          reason: 'в Standalone клиент закрывается',
        );
        expect(availability.platformSupported, isTrue);
        expect(availability.reachable, isTrue);
        expect(availability.unlocked, isTrue);
        expect(availability.hostTimestampMs, 1798807952009);
        expect(availability.resolvedMode, ModuleHostMode.standalone);
        expect(availability.hostSupport[OmniCoreHostNames.vram], isTrue);
        expect(availability.hostSupport[OmniCoreHostNames.core], isFalse);
        expect(availability.hostSupport[OmniCoreHostNames.power], isFalse);
        expect(availability.hostSupport[OmniCoreHostNames.ai], isFalse);
        expect(availability.hostSupport[OmniCoreHostNames.telegram], isFalse);
        expect(availability.hostSupport[OmniCoreHostNames.voice], isFalse);
        expect(availability.hostSupport[OmniCoreHostNames.clipboard], isFalse);
        expect(availability.hostSupport[OmniCoreHostNames.pro], isFalse);
        expect(availability.supportedHostCount, 1);
        expect(availability.reasons.length, 7);
        expect(availability.reasons.join('\n'), contains('core.kv'));
        expect(availability.reasons.join('\n'), contains('core.power.*'));
        expect(availability.summary, contains('Standalone'));
        expect(availability.toJson()['resolvedMode'], 'standalone');
        expect(availability.probeDurationMs, isNotNull);
        // probe закрыл клиент — открытых соединений не остаётся.
        expect(host.transports.single.isConnected, isFalse);
      },
      skip: !Platform.isWindows ? 'Windows-only probe' : false,
    );

    test(
      'хост отвечает на heartbeat, но core.vram.status не поддерживается',
      () async {
        final host = _standardHost();
        host.handlers.remove('core.vram.status');
        final resolver = OmniCoreModeResolver(
          transportFactory: host.createTransport,
          probeTimeout: const Duration(milliseconds: 300),
        );
        final availability = (await resolver.probe()).availability;
        expect(availability.reachable, isTrue);
        expect(availability.hostSupport[OmniCoreHostNames.vram], isFalse);
        expect(availability.supportedHostCount, 0);
        expect(availability.reasons.join('\n'), contains('vram:'));
        expect(availability.resolvedMode, ModuleHostMode.standalone);
      },
      skip: !Platform.isWindows ? 'Windows-only probe' : false,
    );

    test('resolveStartup: контейнер Standalone остаётся полноценным', () async {
      final host = _standardHost();
      final resolver = OmniCoreModeResolver(
        transportFactory: host.createTransport,
        probeTimeout: const Duration(milliseconds: 300),
      );
      final startup = await resolver.resolveStartup();
      expect(startup.container.mode, ModuleHostMode.standalone);
      expect(startup.container.manifest.moduleId, 'lansync');
      expect(startup.container.resolve(), isA<StandaloneModuleHost>());
      expect(startup.ipcClient, isNull);
      expect(startup.availability.resolvedMode, ModuleHostMode.standalone);
      await startup.dispose();
    }, skip: !Platform.isWindows ? 'Windows-only probe' : false);

    test(
      'resolveStartup при недоступном хосте не бросает исключение',
      () async {
        final resolver = OmniCoreModeResolver(
          transportFactory: _FailingTransport.new,
          probeTimeout: const Duration(milliseconds: 200),
        );
        final startup = await resolver.resolveStartup();
        expect(startup.container.mode, ModuleHostMode.standalone);
        expect(startup.availability.reachable, isFalse);
        await startup.dispose();
      },
      skip: !Platform.isWindows ? 'Windows-only probe' : false,
    );

    test('на не-Windows probe возвращает platformSupported=false', () async {
      final resolver = OmniCoreModeResolver(
        transportFactory: _FailingTransport.new,
        probeTimeout: const Duration(milliseconds: 100),
      );
      final availability = (await resolver.probe()).availability;
      expect(availability.platformSupported, isFalse);
      expect(availability.reachable, isFalse);
      expect(availability.resolvedMode, ModuleHostMode.standalone);
      expect(availability.summary, contains('недоступен на этой платформе'));
    }, skip: Platform.isWindows ? 'Non-Windows check' : false);

    test('summary и toJson для режима модуля', () {
      const availability = OmniCoreAvailability(
        platformSupported: true,
        reachable: true,
        resolvedMode: ModuleHostMode.omniCoreHost,
        hostSupport: <String, bool>{
          'core': true,
          'power': true,
          'vram': true,
          'ai': true,
          'telegram': true,
          'voice': true,
          'clipboard': true,
          'pro': true,
        },
        reasons: <String>['ok'],
      );
      expect(availability.isHostMode, isTrue);
      expect(availability.supportedHostCount, 8);
      expect(availability.summary, contains('режим модуля'));
      expect(availability.toJson()['resolvedMode'], 'omnicore_host');
    });
  });
}

class _FailingTransport implements OmniCoreIpcTransport {
  @override
  Future<void> connect() async {
    throw const OmniCoreTransportException('pipe missing');
  }

  @override
  Future<void> send(List<int> frame) async {
    throw const OmniCoreTransportException('pipe missing');
  }

  @override
  Stream<List<int>> get incoming => const Stream<List<int>>.empty();

  @override
  Future<void> close() async {}

  @override
  bool get isConnected => false;
}
