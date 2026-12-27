/// Локальный сервер LAN Sync: shelf + WebSocket на порту 48720.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_web_socket/shelf_web_socket.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../../core/crypto/crypto_service.dart';
import 'protocol.dart';
import 'rate_limiter.dart';
import 'secure_connection.dart';

/// Обработчик канала сопряжения `/pair`.
typedef PairChannelHandler = Future<void> Function(WebSocketChannel channel);

/// Ошибка запуска сервера.
class TransportStartException implements Exception {
  const TransportStartException(this.message);

  final String message;

  @override
  String toString() => 'TransportStartException($message)';
}

/// Локальный сервер: принимает WebSocket-подключения `/ws` (E2EE) и `/pair`.
class TransportServer {
  TransportServer({
    required CryptoService crypto,
    required String localName,
    required String localPlatform,
    required PairedPeerLookup lookupPairedPeer,
    required PairChannelHandler onPairChannel,
    this.port = LanSyncProtocol.port,
    BandwidthLimiter? bandwidthLimiter,
    this.flowControlEnabled = true,
  }) : _crypto = crypto,
       _localName = localName,
       _localPlatform = localPlatform,
       _lookupPairedPeer = lookupPairedPeer,
       _onPairChannel = onPairChannel,
       _bandwidthLimiter = bandwidthLimiter;

  final CryptoService _crypto;
  final String _localName;
  final String _localPlatform;
  final PairedPeerLookup _lookupPairedPeer;
  final PairChannelHandler _onPairChannel;
  final int port;

  /// Предлагать ли пирам flow-control v2 (ack-окно чанков).
  final bool flowControlEnabled;

  BandwidthLimiter? _bandwidthLimiter;
  HttpServer? _server;
  final Set<SecureConnection> _connections = <SecureConnection>{};
  final StreamController<SecureConnection> _connectionsController =
      StreamController<SecureConnection>.broadcast();

  bool get isRunning => _server != null;
  int get boundPort => _server?.port ?? port;
  bool get isListeningOnDefaultPort => boundPort == LanSyncProtocol.port;

  /// Установленные (или устанавливающиеся) защищённые соединения.
  List<SecureConnection> get activeConnections =>
      List<SecureConnection>.unmodifiable(_connections);

  /// Поток новых соединений после успешного рукопожатия.
  Stream<SecureConnection> get connections => _connectionsController.stream;

  BandwidthLimiter? get bandwidthLimiter => _bandwidthLimiter;
  set bandwidthLimiter(BandwidthLimiter? limiter) {
    _bandwidthLimiter = limiter;
    for (final connection in _connections) {
      connection.bandwidthLimiter = limiter;
    }
  }

  /// Запускает HTTP/WebSocket-сервер на всех IPv4-интерфейсах.
  Future<void> start() async {
    if (isRunning) {
      return;
    }
    final wsHandler = webSocketHandler((
      WebSocketChannel channel,
      String? protocol,
    ) {
      _acceptSecureChannel(channel);
    }, pingInterval: const Duration(seconds: 15));
    final pairHandler = webSocketHandler((
      WebSocketChannel channel,
      String? protocol,
    ) {
      unawaited(_handlePairChannel(channel));
    });

    FutureOr<shelf.Response> handler(shelf.Request request) {
      final path = request.url.path;
      if (path == LanSyncProtocol.wsPath) {
        return wsHandler(request);
      }
      if (path == LanSyncProtocol.pairPath) {
        return pairHandler(request);
      }
      return shelf.Response.ok(
        jsonEncode(<String, dynamic>{
          'service': 'lan_sync',
          'version': LanSyncProtocol.version,
          'pairing': 'enabled',
        }),
        headers: <String, String>{
          'content-type': 'application/json; charset=utf-8',
        },
      );
    }

    try {
      _server = await shelf_io.serve(handler, InternetAddress.anyIPv4, port);
    } catch (error) {
      throw TransportStartException(
        'Не удалось открыть TCP-порт $port: $error. '
        'Проверьте, не занят ли порт другой программой, и разрешите LAN Sync в брандмауэре.',
      );
    }
  }

  /// Останавливает сервер и закрывает активные соединения.
  Future<void> stop() async {
    final active = _connections.toList(growable: false);
    for (final connection in active) {
      try {
        await connection.close(reason: 'Сервер остановлен');
      } catch (_) {
        // Игнорируем ошибки закрытия отдельного соединения.
      }
    }
    _connections.clear();
    final server = _server;
    _server = null;
    if (server != null) {
      await server.close(force: true);
    }
  }

  /// Освобождает поток соединений (после stop).
  Future<void> dispose() async {
    await stop();
    if (!_connectionsController.isClosed) {
      await _connectionsController.close();
    }
  }

  void _acceptSecureChannel(WebSocketChannel channel) {
    final SecureConnection connection;
    try {
      connection = SecureConnection(
        channel: channel,
        crypto: _crypto,
        localName: _localName,
        localPlatform: _localPlatform,
        lookupPairedPeer: _lookupPairedPeer,
        isServer: true,
        bandwidthLimiter: _bandwidthLimiter,
        flowControlEnabled: flowControlEnabled,
      );
    } catch (_) {
      unawaited(channel.sink.close());
      return;
    }
    _connections.add(connection);
    connection.done.whenComplete(() {
      _connections.remove(connection);
    });
    connection.handshakeFuture
        .then((_) {
          if (connection.isClosed) {
            _connections.remove(connection);
            return;
          }
          if (!_connectionsController.isClosed) {
            _connectionsController.add(connection);
          }
        })
        .catchError((Object _) {
          _connections.remove(connection);
          unawaited(connection.close(reason: 'Ошибка рукопожатия'));
        });
  }

  Future<void> _handlePairChannel(WebSocketChannel channel) async {
    try {
      await _onPairChannel(channel);
    } catch (_) {
      try {
        await channel.sink.close();
      } catch (_) {
        // Канал уже закрыт.
      }
    }
  }

  /// Рассылает событие всем установленным соединениям.
  Future<void> broadcastNotification(
    String event,
    Map<String, dynamic> data,
  ) async {
    final active = _connections
        .where((c) => c.isHandshakeComplete && !c.isClosed)
        .toList();
    for (final connection in active) {
      try {
        await connection.sendNotification(event, data);
      } catch (_) {
        // Пропускаем соединение, которое не успело отправить событие.
      }
    }
  }

  /// Закрывает все соединения (например, при отзыве устройства).
  Future<void> disconnectDevice(String deviceId) async {
    final targets = _connections
        .where((c) => c.remoteDeviceId == deviceId)
        .toList(growable: false);
    for (final connection in targets) {
      await connection.close(reason: 'Устройство отозвано');
    }
  }
}
