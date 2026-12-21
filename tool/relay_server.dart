/// Автономный relay-сервер LAN Sync для удалённого доступа вне LAN.
///
/// Запуск: `dart run tool/relay_server.dart --port 8787`
/// (в продакшене ставьте за TLS-терминатором и используйте wss://).
///
/// Сервер не хранит и не расшифровывает данные: он лишь сводит два
/// WebSocket-соединения в комнату `sorted(self, peer)` и прозрачно передаёт
/// кадры между ними. Шифрование E2EE (X25519 + Ed25519 + AES-256-GCM)
/// выполняется на устройствах.
library;

import 'dart:async';
import 'dart:io';

class _RelayEndpoint {
  _RelayEndpoint({required this.selfId, required this.peerId, required this.socket});

  final String selfId;
  final String peerId;
  final WebSocket socket;
  bool paired = false;
}

class RelayServer {
  RelayServer({this.host = '0.0.0.0', this.port = 8787, this.onLog});

  final String host;
  final int port;
  final void Function(String message)? onLog;

  HttpServer? _server;
  final Map<String, List<_RelayEndpoint>> _rooms = <String, List<_RelayEndpoint>>{};

  int get boundPort => _server?.port ?? port;
  int get activeRoomCount => _rooms.length;

  void _log(String message) {
    onLog?.call(message);
  }

  Future<void> start() async {
    final server = await HttpServer.bind(host, port);
    _server = server;
    _log('LAN Sync relay: ws://$host:${server.port}/ws');
    server.listen((request) {
      unawaited(_handleRequest(request));
    });
  }

  Future<void> _handleRequest(HttpRequest request) async {
    if (request.uri.path != '/ws') {
      request.response.statusCode = HttpStatus.notFound;
      request.response.write('LAN Sync relay: use /ws?self=<id>&peer=<id>');
      await request.response.close();
      return;
    }
    if (!WebSocketTransformer.isUpgradeRequest(request)) {
      request.response.statusCode = HttpStatus.badRequest;
      request.response.write('WebSocket upgrade required');
      await request.response.close();
      return;
    }
    final self = (request.uri.queryParameters['self'] ?? '').trim();
    final peer = (request.uri.queryParameters['peer'] ?? '').trim();
    if (self.isEmpty || peer.isEmpty || self == peer) {
      request.response.statusCode = HttpStatus.badRequest;
      request.response.write('Query parameters self and peer are required');
      await request.response.close();
      return;
    }
    final socket = await WebSocketTransformer.upgrade(request);
    final endpoint = _RelayEndpoint(selfId: self, peerId: peer, socket: socket);
    final roomKey = ([self, peer]..sort()).join('|');
    final room = _rooms.putIfAbsent(roomKey, () => <_RelayEndpoint>[]);
    room.removeWhere((item) => item.socket.readyState != WebSocket.open);
    // Заменяем старое соединение того же устройства в комнате.
    for (final existing in room.where((item) => item.selfId == self).toList()) {
      room.remove(existing);
      try {
        await existing.socket.close(4000, 'replaced');
      } catch (_) {}
    }
    final partner = room.where((item) => item.selfId == peer && !item.paired).firstOrNull;
    if (partner == null) {
      room.add(endpoint);
      _log('relay: $self ожидает $peer (комната $roomKey)');
      return;
    }
    // Сводим пару и прозрачно пересылаем кадры в обе стороны.
    endpoint.paired = true;
    partner.paired = true;
    room.remove(partner);
    _rooms.remove(roomKey);
    _log('relay: соединение $self <-> $peer установлено');
    final subA = endpoint.socket.listen(
      (data) {
        if (partner.socket.readyState == WebSocket.open) {
          partner.socket.add(data);
        }
      },
      onDone: () => _closePair(partner.socket),
      onError: (_) => _closePair(partner.socket),
      cancelOnError: true,
    );
    final subB = partner.socket.listen(
      (data) {
        if (endpoint.socket.readyState == WebSocket.open) {
          endpoint.socket.add(data);
        }
      },
      onDone: () => _closePair(endpoint.socket),
      onError: (_) => _closePair(endpoint.socket),
      cancelOnError: true,
    );
    unawaited(
      endpoint.socket.done.whenComplete(() async {
        await subA.cancel();
        await subB.cancel();
        await _closePair(partner.socket);
      }),
    );
  }

  Future<void> _closePair(WebSocket socket) async {
    try {
      if (socket.readyState == WebSocket.open) {
        await socket.close(1000, 'peer closed');
      }
    } catch (_) {}
  }

  Future<void> stop() async {
    for (final room in _rooms.values) {
      for (final endpoint in room) {
        try {
          await endpoint.socket.close(1001, 'server stopped');
        } catch (_) {}
      }
    }
    _rooms.clear();
    await _server?.close(force: true);
    _server = null;
  }
}

Future<void> main(List<String> args) async {
  var host = '0.0.0.0';
  var port = 8787;
  for (var i = 0; i < args.length; i++) {
    if (args[i] == '--port' && i + 1 < args.length) {
      port = int.tryParse(args[++i]) ?? port;
    } else if (args[i] == '--host' && i + 1 < args.length) {
      host = args[++i];
    }
  }
  final relay = RelayServer(
    host: host,
    port: port,
    onLog: (message) => stdout.writeln(message),
  );
  await relay.start();
  ProcessSignal.sigint.watch().listen((_) async {
    await relay.stop();
    exit(0);
  });
  await Completer<void>().future;
}
