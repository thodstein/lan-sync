import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/v2/omnicore/omnicore_ipc_client.dart';
// ignore: depend_on_referenced_packages
import 'package:omnicore_sdk/omnicore_sdk.dart';

import 'v8_omnicore_fake_host.dart';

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

void main() {
  group('OmniCoreIpcClient', () {
    late FakeOmniHost host;
    late OmniCoreIpcClient client;

    setUp(() {
      host = FakeOmniHost();
      host.handlers['core.heartbeat'] = (params) => <String, Object?>{
        'status': 'alive',
        'timestamp_ms': 123,
        'unlocked': true,
      };
      client = OmniCoreIpcClient(
        transportFactory: host.createTransport,
        requestTimeout: const Duration(milliseconds: 300),
        connectTimeout: const Duration(milliseconds: 300),
      );
    });

    tearDown(() async {
      await client.close();
    });

    test('heartbeat: запрос/ответ с корреляцией id', () async {
      final hb = await client.heartbeat();
      expect(hb.status, 'alive');
      expect(hb.unlocked, isTrue);
      expect(hb.timestampMs, 123);
      expect(host.calls, hasLength(1));
      expect(host.calls.single['method'], 'core.heartbeat');
      expect(host.calls.single['jsonrpc'], '2.0');
      expect(host.calls.single['id'], isA<int>());
    });

    test('уведомления доставляются в поток notifications', () async {
      await client.connect();
      final received = <OmniCoreNotification>[];
      final sub = client.notifications.listen(received.add);
      host.pushNotification('core.notify.broadcast', <String, Object?>{
        'alert': 'PANIC_LOCK',
        'reason': 'test',
        'triggered_at_ms': 55,
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(received, hasLength(1));
      expect(received.first.method, 'core.notify.broadcast');
      expect(received.first.params['alert'], 'PANIC_LOCK');
      await sub.cancel();
    });

    test('ответы сопоставляются по id даже после уведомлений', () async {
      await client.connect();
      final hbFuture = client.heartbeat();
      host.pushNotification('core.notify.broadcast', <String, Object?>{
        'alert': 'PANIC_LOCK',
        'reason': 'interleave',
        'triggered_at_ms': 1,
      });
      final hb = await hbFuture;
      expect(hb.status, 'alive');
    });

    test(
      'неизвестный id ответа игнорируется, следующие вызовы работают',
      () async {
        await client.connect();
        host.transports.first.inject(
          encodeOmniCoreJsonFrame(<String, Object?>{
            'jsonrpc': '2.0',
            'id': 99999,
            'result': <String, Object?>{'status': 'alive'},
          }),
        );
        await Future<void>.delayed(const Duration(milliseconds: 10));
        final hb = await client.heartbeat();
        expect(hb.status, 'alive');
      },
    );

    test('JSON-RPC ошибка хоста → OmniCoreRpcException с кодом', () async {
      host.handlers['core.registerModule'] = (params) => const HostRpcError(
        -32001,
        'invalid ModuleManifest: crypto_namespace mismatch',
      );
      await expectLater(
        client.call('core.registerModule', <String, Object?>{
          'module_id': 'lansync',
        }),
        throwsA(
          isA<OmniCoreRpcException>()
              .having((e) => e.code, 'code', -32001)
              .having(
                (e) => e.message,
                'message',
                contains('crypto_namespace'),
              ),
        ),
      );
    });

    test('неизвестный метод → -32601 (isMethodNotFound)', () async {
      await expectLater(
        client.call('core.unknown'),
        throwsA(
          isA<OmniCoreRpcException>()
              .having((e) => e.code, 'code', -32601)
              .having((e) => e.isMethodNotFound, 'isMethodNotFound', isTrue),
        ),
      );
    });

    test('таймаут запроса → TimeoutException', () async {
      host.handlers['core.slow'] = (params) => silentResult;
      await expectLater(
        client.call('core.slow'),
        throwsA(isA<TimeoutException>()),
      );
    });

    test(
      'обрыв соединения во время запроса → OmniCoreIpcDisconnected',
      () async {
        await client.connect();
        host.handlers['core.slow'] = (params) => silentResult;
        final future = client.call('core.slow');
        await Future<void>.delayed(const Duration(milliseconds: 10));
        host.transports.first.dropConnection();
        await expectLater(future, throwsA(isA<OmniCoreIpcDisconnected>()));
        expect(client.isConnected, isFalse);
      },
    );

    test(
      'после обрыва следующий вызов переподключается на новом транспорте',
      () async {
        await client.connect();
        host.transports.first.dropConnection();
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(client.isConnected, isFalse);
        final hb = await client.heartbeat();
        expect(hb.status, 'alive');
        expect(host.transports, hasLength(2));
        expect(client.isConnected, isTrue);
      },
    );

    test('reconnect создаёт новое соединение принудительно', () async {
      await client.connect();
      expect(host.transports, hasLength(1));
      await client.reconnect();
      expect(host.transports, hasLength(2));
      expect(client.isConnected, isTrue);
      await client.heartbeat();
    });

    test('ошибка подключения пробрасывается', () async {
      final failing = OmniCoreIpcClient(
        transportFactory: _FailingTransport.new,
        connectTimeout: const Duration(milliseconds: 200),
      );
      await expectLater(
        failing.connect(),
        throwsA(isA<OmniCoreTransportException>()),
      );
      await failing.close();
    });

    test('нарушение протокола (нулевая длина кадра) завершает ожидающие вызовы ошибкой', () async {
      await client.connect();
      host.handlers['core.slow'] = (params) => silentResult;
      final future = client.call('core.slow');
      await Future<void>.delayed(const Duration(milliseconds: 10));
      host.pushRaw(<int>[0, 0, 0, 0]);
      await expectLater(future, throwsA(isA<OmniCoreProtocolException>()));
    });

    test('close завершает ожидающие вызовы и запрещает новые', () async {
      await client.connect();
      host.handlers['core.slow'] = (params) => silentResult;
      final expectation = expectLater(
        client.call('core.slow'),
        throwsA(isA<OmniCoreIpcDisconnected>()),
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await client.close();
      await expectation;
      await expectLater(
        client.call('core.heartbeat'),
        throwsA(isA<StateError>()),
      );
      // Повторный close безопасен.
      await client.close();
    });

    test('openOmniCoreIpcClient устанавливает соединение', () async {
      final opened = await openOmniCoreIpcClient(
        transportFactory: host.createTransport,
        requestTimeout: const Duration(milliseconds: 300),
        connectTimeout: const Duration(milliseconds: 300),
      );
      expect(opened.isConnected, isTrue);
      await opened.close();
    });

    test(
      'LoopbackTransport: close идемпотентен, send после close — ошибка',
      () async {
        final transport = OmniCoreLoopbackTransport();
        await transport.connect();
        expect(transport.isConnected, isTrue);
        await transport.close();
        await transport.close();
        expect(transport.isConnected, isFalse);
        await expectLater(
          transport.send(<int>[1, 2, 3]),
          throwsA(isA<OmniCoreTransportException>()),
        );
      },
    );

    test('хелперы кадров: decode payload и tryDecode битого кадра', () {
      final frame = encodeOmniCoreJsonFrame(<String, Object?>{'id': 1});
      expect(decodeOmniCoreFramePayload(frame), contains('"id"'));
      expect(tryDecodeOmniCoreFrame(<int>[0, 0, 0, 0]), isNull);
      expect(tryDecodeOmniCoreFrame(frame)?['id'], 1);
      expect(tryDecodeOmniCoreFrame(<int>[0, 0]), isNull);
    });
  });

  group('Имена и ошибки клиента', () {
    test('исключения имеют осмысленный toString', () {
      expect(
        const OmniCoreTransportException('x').toString(),
        contains('OmniCoreTransportException: x'),
      );
      expect(
        const OmniCoreIpcDisconnected().toString(),
        contains('OmniCoreIpcDisconnected'),
      );
    });
  });
}
