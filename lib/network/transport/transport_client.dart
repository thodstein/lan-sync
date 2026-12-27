/// Клиент защищённого транспорта LAN Sync.
library;

import 'dart:async';

import 'package:web_socket_channel/web_socket_channel.dart';

import '../../core/crypto/crypto_service.dart';
import 'protocol.dart';
import 'rate_limiter.dart';
import 'secure_connection.dart';

/// Ошибка подключения к удалённому устройству.
class TransportConnectException implements Exception {
  const TransportConnectException(this.message);

  final String message;

  @override
  String toString() => 'TransportConnectException($message)';
}

/// Устанавливает WebSocket-соединение и выполняет E2EE-рукопожатие.
class TransportClient {
  TransportClient({
    required CryptoService crypto,
    required String localName,
    required String localPlatform,
    required PairedPeerLookup lookupPairedPeer,
    BandwidthLimiter? bandwidthLimiter,
    this.flowControlEnabled = true,
  }) : _crypto = crypto,
       _localName = localName,
       _localPlatform = localPlatform,
       _lookupPairedPeer = lookupPairedPeer,
       _bandwidthLimiter = bandwidthLimiter;

  final CryptoService _crypto;
  final String _localName;
  final String _localPlatform;
  final PairedPeerLookup _lookupPairedPeer;

  /// Предлагать ли пирам flow-control v2 (ack-окно чанков).
  final bool flowControlEnabled;

  BandwidthLimiter? _bandwidthLimiter;
  set bandwidthLimiter(BandwidthLimiter? limiter) =>
      _bandwidthLimiter = limiter;
  BandwidthLimiter? get bandwidthLimiter => _bandwidthLimiter;

  /// Подключается к `host:port/ws` и проходит взаимное рукопожатие.
  ///
  /// [expectedDeviceId] — если известен (например, из mDNS), сервер обязан
  /// предъявить именно этот идентификатор.
  Future<SecureConnection> connect({
    required String host,
    required int port,
    String? expectedDeviceId,
    Duration timeout = const Duration(seconds: 8),
  }) async {
    final uri = Uri(
      scheme: 'ws',
      host: host,
      port: port,
      path: '/${LanSyncProtocol.wsPath}',
    );
    WebSocketChannel channel;
    try {
      channel = WebSocketChannel.connect(uri);
      await channel.ready.timeout(timeout);
    } on TimeoutException {
      throw TransportConnectException(
        'Тайм-аут подключения к $host:$port. Проверьте Wi-Fi и доступность устройства.',
      );
    } catch (error) {
      throw TransportConnectException(
        'Не удалось подключиться к $host:$port: $error. '
        'Проверьте брандмауэр Windows (TCP ${LanSyncProtocol.port}) и настройки роутера.',
      );
    }

    final SecureConnection connection;
    try {
      connection = SecureConnection(
        channel: channel,
        crypto: _crypto,
        localName: _localName,
        localPlatform: _localPlatform,
        lookupPairedPeer: _lookupPairedPeer,
        isServer: false,
        expectedDeviceId: expectedDeviceId,
        bandwidthLimiter: _bandwidthLimiter,
        flowControlEnabled: flowControlEnabled,
      );
    } catch (error) {
      try {
        await channel.sink.close();
      } catch (_) {}
      throw TransportConnectException(
        'Ошибка инициализации соединения: $error',
      );
    }

    try {
      await connection.handshakeFuture.timeout(
        timeout + const Duration(seconds: 6),
        onTimeout: () =>
            throw const LanHandshakeException('Тайм-аут рукопожатия'),
      );
      return connection;
    } catch (error) {
      await connection.close(reason: 'Ошибка рукопожатия');
      rethrow;
    }
  }
}
