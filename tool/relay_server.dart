/// Автономный relay-сервер LAN Sync для удалённого доступа вне LAN.
///
/// Запуск: `dart run tool/relay_server.dart --port 8787`
/// (в продакшене ставьте за TLS-терминатором и используйте wss://).
///
/// Сервер не хранит и не расшифровывает данные: он лишь сводит два
/// WebSocket-соединения в комнату `sorted(self, peer)` и прозрачно передаёт
/// кадры между ними. Шифрование E2EE (X25519 + Ed25519 + AES-256-GCM)
/// выполняется на устройствах.
///
/// Служебные HTTP-эндпоинты (без раскрытия идентификаторов устройств):
///  * `GET /health` — JSON-сводка состояния для балансировщиков/мониторинга;
///  * `GET /metrics` — метрики в формате Prometheus.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

class _RelayEndpoint {
  _RelayEndpoint({
    required this.selfId,
    required this.peerId,
    required this.socket,
  });

  final String selfId;
  final String peerId;
  final WebSocket socket;
  _RelayEndpoint? peer;
  bool paired = false;
  void Function()? onPairFinished;
}

class RelayServer {
  RelayServer({
    this.host = '0.0.0.0',
    this.port = 8787,
    this.onLog,
    this.maxFrameBytes = 16 * 1024 * 1024,
    this.maxRooms = 4096,
    this.maxEndpointIdLength = 128,
  }) : assert(maxFrameBytes > 0),
       assert(maxRooms > 0),
       assert(maxEndpointIdLength > 0);

  final String host;
  final int port;
  final void Function(String message)? onLog;

  /// Максимальный размер одного кадра (байт), защита от переполнения памяти.
  final int maxFrameBytes;

  /// Максимум одновременно ожидающих комнат (пар).
  final int maxRooms;

  /// Максимальная длина идентификатора устройства в query-параметрах.
  final int maxEndpointIdLength;

  HttpServer? _server;
  final Map<String, List<_RelayEndpoint>> _rooms =
      <String, List<_RelayEndpoint>>{};
  final Map<String, int> _rejected = <String, int>{};

  DateTime? _startedAt;
  int _connectionsTotal = 0;
  int _activeConnections = 0;
  int _activePairs = 0;
  int _framesForwarded = 0;
  int _bytesForwarded = 0;

  int get boundPort => _server?.port ?? port;
  int get activeRoomCount => _rooms.length;
  int get activeConnections => _activeConnections;
  int get activePairs => _activePairs;
  int get connectionsTotal => _connectionsTotal;
  int get framesForwarded => _framesForwarded;
  int get bytesForwarded => _bytesForwarded;

  int get waitingEndpointCount =>
      _rooms.values.fold<int>(0, (sum, endpoints) => sum + endpoints.length);

  void _log(String message) {
    onLog?.call(message);
  }

  static final RegExp _endpointIdPattern = RegExp(r'^[A-Za-z0-9._:-]+$');

  bool _validEndpointId(String value) {
    return value.isNotEmpty &&
        value.length <= maxEndpointIdLength &&
        _endpointIdPattern.hasMatch(value);
  }

  Future<void> start() async {
    final server = await HttpServer.bind(host, port);
    _server = server;
    _startedAt = DateTime.now().toUtc();
    _log('LAN Sync relay: ws://$host:${server.port}/ws');
    server.listen((request) {
      unawaited(_handleRequest(request));
    });
  }

  Future<void> _jsonResponse(
    HttpResponse response,
    Object body, {
    int statusCode = HttpStatus.ok,
  }) async {
    response.statusCode = statusCode;
    response.headers.contentType = ContentType.json;
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    response.write(jsonEncode(body));
    await response.close();
  }

  Future<void> _textResponse(
    HttpResponse response,
    String body, {
    int statusCode = HttpStatus.ok,
    ContentType? contentType,
  }) async {
    response.statusCode = statusCode;
    response.headers.contentType = contentType ?? ContentType.text;
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    response.write(body);
    await response.close();
  }

  void _reject(String reason) {
    _rejected[reason] = (_rejected[reason] ?? 0) + 1;
  }

  String _metricsText() {
    final started = _startedAt;
    final uptime = started == null
        ? 0
        : DateTime.now().toUtc().difference(started).inSeconds;
    final buffer = StringBuffer()
      ..writeln('# HELP lansync_relay_rooms Ожидающие комнаты (пары).')
      ..writeln('# TYPE lansync_relay_rooms gauge')
      ..writeln('lansync_relay_rooms ${_rooms.length}')
      ..writeln(
        '# HELP lansync_relay_waiting_endpoints Устройства, ожидающие партнёра.',
      )
      ..writeln('# TYPE lansync_relay_waiting_endpoints gauge')
      ..writeln('lansync_relay_waiting_endpoints $waitingEndpointCount')
      ..writeln(
        '# HELP lansync_relay_active_connections Активные WebSocket-соединения.',
      )
      ..writeln('# TYPE lansync_relay_active_connections gauge')
      ..writeln('lansync_relay_active_connections $_activeConnections')
      ..writeln(
        '# HELP lansync_relay_active_pairs Установленные пары (сессии).',
      )
      ..writeln('# TYPE lansync_relay_active_pairs gauge')
      ..writeln('lansync_relay_active_pairs $_activePairs')
      ..writeln(
        '# HELP lansync_relay_connections_total Всего WebSocket-подключений.',
      )
      ..writeln('# TYPE lansync_relay_connections_total counter')
      ..writeln('lansync_relay_connections_total $_connectionsTotal')
      ..writeln('# HELP lansync_relay_frames_forwarded_total Переслано кадров.')
      ..writeln('# TYPE lansync_relay_frames_forwarded_total counter')
      ..writeln('lansync_relay_frames_forwarded_total $_framesForwarded')
      ..writeln(
        '# HELP lansync_relay_bytes_forwarded_total Переслано байт (payload).',
      )
      ..writeln('# TYPE lansync_relay_bytes_forwarded_total counter')
      ..writeln('lansync_relay_bytes_forwarded_total $_bytesForwarded')
      ..writeln('# HELP lansync_relay_uptime_seconds Время работы сервера.')
      ..writeln('# TYPE lansync_relay_uptime_seconds gauge')
      ..writeln('lansync_relay_uptime_seconds $uptime')
      ..writeln(
        '# HELP lansync_relay_rejected_total Отклонённые запросы по причине.',
      )
      ..writeln('# TYPE lansync_relay_rejected_total counter');
    final keys = _rejected.keys.toList(growable: false)..sort();
    for (final reason in keys) {
      buffer.writeln(
        'lansync_relay_rejected_total{reason="$reason"} ${_rejected[reason]}',
      );
    }
    return buffer.toString();
  }

  Map<String, Object> _healthJson() {
    final started = _startedAt;
    final uptime = started == null
        ? 0
        : DateTime.now().toUtc().difference(started).inSeconds;
    return <String, Object>{
      'status': 'ok',
      'uptimeSeconds': uptime,
      'rooms': _rooms.length,
      'waitingEndpoints': waitingEndpointCount,
      'activeConnections': _activeConnections,
      'activePairs': _activePairs,
      'connectionsTotal': _connectionsTotal,
      'framesForwarded': _framesForwarded,
      'bytesForwarded': _bytesForwarded,
      'maxFrameBytes': maxFrameBytes,
      'maxRooms': maxRooms,
    };
  }

  Future<void> _handleRequest(HttpRequest request) async {
    final path = request.uri.path;
    if (request.method == 'GET' && path == '/health') {
      await _jsonResponse(request.response, _healthJson());
      return;
    }
    if (request.method == 'GET' && path == '/metrics') {
      await _textResponse(
        request.response,
        _metricsText(),
        contentType: ContentType('text', 'plain', charset: 'utf-8'),
      );
      return;
    }
    if (path != '/ws') {
      _reject('not_found');
      await _textResponse(
        request.response,
        'LAN Sync relay: /ws?self=<id>&peer=<id>, /health, /metrics',
        statusCode: HttpStatus.notFound,
      );
      return;
    }
    if (!WebSocketTransformer.isUpgradeRequest(request)) {
      _reject('upgrade_required');
      await _textResponse(
        request.response,
        'WebSocket upgrade required',
        statusCode: HttpStatus.badRequest,
      );
      return;
    }
    final self = (request.uri.queryParameters['self'] ?? '').trim();
    final peer = (request.uri.queryParameters['peer'] ?? '').trim();
    if (self.isEmpty || peer.isEmpty || self == peer) {
      _reject('invalid_peer');
      await _textResponse(
        request.response,
        'Query parameters self and peer are required and must differ',
        statusCode: HttpStatus.badRequest,
      );
      return;
    }
    if (!_validEndpointId(self) || !_validEndpointId(peer)) {
      _reject('invalid_id');
      await _textResponse(
        request.response,
        'self and peer must be 1..$maxEndpointIdLength chars of [A-Za-z0-9._:-]',
        statusCode: HttpStatus.badRequest,
      );
      return;
    }
    final roomKey = ([self, peer]..sort()).join('|');
    final existingRoom = _rooms[roomKey];
    final isNewRoom = existingRoom == null || existingRoom.isEmpty;
    if (isNewRoom && _rooms.length >= maxRooms) {
      _reject('too_many_rooms');
      await _textResponse(
        request.response,
        'Relay is busy: too many waiting rooms',
        statusCode: HttpStatus.serviceUnavailable,
      );
      return;
    }

    final WebSocket socket;
    try {
      socket = await WebSocketTransformer.upgrade(request);
    } catch (_) {
      _reject('upgrade_failed');
      return;
    }
    _connectionsTotal++;
    _activeConnections++;
    final room = _rooms.putIfAbsent(roomKey, () => <_RelayEndpoint>[]);
    room.removeWhere((item) => item.socket.readyState != WebSocket.open);
    final endpoint = _RelayEndpoint(selfId: self, peerId: peer, socket: socket);
    var closed = false;
    void markClosed() {
      if (closed) {
        return;
      }
      closed = true;
      if (_activeConnections > 0) {
        _activeConnections--;
      }
    }

    var pairFinished = false;
    void finishPair() {
      if (pairFinished) {
        return;
      }
      pairFinished = true;
      if (_activePairs > 0) {
        _activePairs--;
      }
    }

    void forward(dynamic data, WebSocket target, WebSocket source) {
      final length = switch (data) {
        List<int>() => data.length,
        String() => utf8.encode(data).length,
        _ => 0,
      };
      if (length > maxFrameBytes) {
        _reject('frame_too_large');
        unawaited(_closePair(target, code: 1009, reason: 'frame too large'));
        unawaited(_closePair(source, code: 1009, reason: 'frame too large'));
        return;
      }
      if (target.readyState == WebSocket.open) {
        target.add(data);
        _framesForwarded++;
        _bytesForwarded += length;
      }
    }

    void onSocketClosed() {
      markClosed();
      finishPair();
      final partner = endpoint.peer;
      if (partner != null) {
        unawaited(_closePair(partner.socket));
      } else {
        room.remove(endpoint);
        if (room.isEmpty) {
          _rooms.remove(roomKey);
        }
      }
    }

    // Подписка создаётся сразу при подключении: так сервер корректно замечает
    // обрыв ожидающего сокета и не теряет close-кадры после образования пары.
    socket.listen(
      (data) {
        final partner = endpoint.peer;
        if (partner == null) {
          return;
        }
        forward(data, partner.socket, socket);
      },
      onDone: onSocketClosed,
      onError: (_) => onSocketClosed(),
      cancelOnError: true,
    );
    endpoint.onPairFinished = finishPair;
    unawaited(socket.done.whenComplete(markClosed));

    // Заменяем старое соединение того же устройства в комнате.
    for (final existing in room.where((item) => item.selfId == self).toList()) {
      room.remove(existing);
      try {
        await existing.socket.close(4000, 'replaced');
      } catch (_) {}
    }
    final partner = room
        .where((item) => item.selfId == peer && !item.paired)
        .firstOrNull;
    if (partner == null) {
      room.add(endpoint);
      _log('relay: $self ожидает $peer (комната $roomKey)');
      return;
    }
    // Сводим пару и прозрачно пересылаем кадры в обе стороны.
    endpoint.paired = true;
    partner.paired = true;
    endpoint.peer = partner;
    partner.peer = endpoint;
    partner.onPairFinished = finishPair;
    room.remove(partner);
    _rooms.remove(roomKey);
    _activePairs++;
    _log('relay: соединение $self <-> $peer установлено');
  }

  Future<void> _closePair(
    WebSocket socket, {
    int code = 1000,
    String reason = 'peer closed',
  }) async {
    try {
      if (socket.readyState == WebSocket.open) {
        await socket.close(code, reason);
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
    _startedAt = null;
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
