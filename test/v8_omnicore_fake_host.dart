import 'package:lan_sync/v2/omnicore/omnicore_ipc_client.dart';

/// Сентинел: обработчик не отвечает (для тестов таймаута/обрыва).
const Object silentResult = Object();

typedef HostHandler = Object? Function(Map<String, Object?> params);

/// Доменная RPC-ошибка хоста для эмуляции отказов.
class HostRpcError {
  const HostRpcError(this.code, this.message);

  final int code;
  final String message;
}

/// Эмулятор JSON-RPC сервера OmniCore поверх loopback-транспорта.
class FakeOmniHost {
  final List<OmniCoreLoopbackTransport> transports =
      <OmniCoreLoopbackTransport>[];
  final List<Map<String, Object?>> calls = <Map<String, Object?>>[];
  final Map<String, HostHandler> handlers = <String, HostHandler>{};

  OmniCoreLoopbackTransport createTransport() {
    final transport = OmniCoreLoopbackTransport();
    transport.onSend = (frame) => _onFrame(transport, frame);
    transports.add(transport);
    return transport;
  }

  void _onFrame(OmniCoreLoopbackTransport transport, List<int> frame) {
    final message = tryDecodeOmniCoreFrame(frame);
    if (message == null) {
      return;
    }
    calls.add(message);
    final id = message['id'];
    final method = message['method'];
    if (id is! int || method is! String) {
      return;
    }
    final rawParams = message['params'];
    final params = rawParams is Map
        ? Map<String, Object?>.from(rawParams)
        : <String, Object?>{};
    final handler = handlers[method];
    if (handler == null) {
      _send(transport, <String, Object?>{
        'jsonrpc': '2.0',
        'id': id,
        'error': <String, Object?>{
          'code': -32601,
          'message': 'Method not found: $method',
        },
      });
      return;
    }
    final result = handler(params);
    if (identical(result, silentResult)) {
      return;
    }
    if (result is HostRpcError) {
      _send(transport, <String, Object?>{
        'jsonrpc': '2.0',
        'id': id,
        'error': <String, Object?>{
          'code': result.code,
          'message': result.message,
        },
      });
      return;
    }
    _send(transport, <String, Object?>{
      'jsonrpc': '2.0',
      'id': id,
      'result': result,
    });
  }

  void _send(
    OmniCoreLoopbackTransport transport,
    Map<String, Object?> message,
  ) {
    transport.inject(encodeOmniCoreJsonFrame(message));
  }

  void pushNotification(
    String method,
    Map<String, Object?> params, {
    int transportIndex = 0,
  }) {
    _send(transports[transportIndex], <String, Object?>{
      'jsonrpc': '2.0',
      'method': method,
      'params': params,
    });
  }

  void pushRaw(List<int> bytes, {int transportIndex = 0}) {
    transports[transportIndex].inject(bytes);
  }

  List<Map<String, Object?>> callsOf(String method) =>
      calls.where((call) => call['method'] == method).toList(growable: false);
}
