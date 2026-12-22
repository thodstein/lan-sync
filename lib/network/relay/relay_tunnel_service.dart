/// Туннель удалённого доступа вне LAN через relay-сервер (NAT traversal).
///
/// Оба устройства устанавливают исходящие WebSocket-соединения к relay по
/// схеме `ws(s)://host/ws?self=<deviceId>&peer=<peerDeviceId>`. Relay только
/// пересылает кадры между двумя участниками комнаты, не имея ключей: поверх
/// этого канала поднимается обычное E2EE-соединение SecureConnection
/// (X25519 + Ed25519 + AES-256-GCM), поэтому relay не может прочитать трафик.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../../core/crypto/crypto_service.dart';
import '../../core/database/app_database.dart';
import '../transport/peer_lookup.dart';
import '../transport/secure_connection.dart';

/// Состояние туннеля для отображения в настройках.
class RelayTunnelStatus {
  const RelayTunnelStatus({
    required this.running,
    required this.url,
    required this.activePeers,
    this.lastError,
  });

  final bool running;
  final String url;
  final int activePeers;
  final String? lastError;
}

class RelayTunnelService {
  RelayTunnelService({
    required AppDatabase db,
    required CryptoService crypto,
    required PairedPeerLookup lookupPairedPeer,
    required String localName,
    required String localPlatform,
    required String localDeviceId,
    required void Function(SecureConnection connection) onConnection,
    DateTime Function()? clock,
  }) : _db = db,
       _crypto = crypto,
       _lookupPairedPeer = lookupPairedPeer,
       _localName = localName,
       _localPlatform = localPlatform,
       _localDeviceId = localDeviceId,
       _onConnection = onConnection,
       _clock = clock ?? DateTime.now;

  static const Duration _minBackoff = Duration(seconds: 2);
  static const Duration _maxBackoff = Duration(seconds: 45);

  final AppDatabase _db;
  final CryptoService _crypto;
  final PairedPeerLookup _lookupPairedPeer;
  final String _localName;
  final String _localPlatform;
  final String _localDeviceId;
  final void Function(SecureConnection connection) _onConnection;
  final DateTime Function() _clock;

  final StreamController<RelayTunnelStatus> _statusController =
      StreamController<RelayTunnelStatus>.broadcast();
  final Map<String, int> _loops = <String, int>{};
  int _generation = 0;
  final Set<SecureConnection> _tunnels = <SecureConnection>{};
  final Map<String, String> _peerErrors = <String, String>{};

  bool _started = false;
  bool _disposed = false;
  String _url = '';
  Timer? _refreshTimer;

  Stream<RelayTunnelStatus> get statusStream => _statusController.stream;

  bool get isRunning => _started;

  Future<String> relayUrl() async =>
      (await _db.getKv(KvKeys.relayUrl, defaultValue: ''))?.trim() ?? '';

  Future<bool> isEnabled() async =>
      (await _db.getKv(KvKeys.relayEnabled, defaultValue: 'false')) == 'true';

  RelayTunnelStatus get status => RelayTunnelStatus(
    running: _started,
    url: _url,
    activePeers: _tunnels
        .where((c) => !c.isClosed && c.isHandshakeComplete)
        .length,
    lastError: _peerErrors.isEmpty ? null : _peerErrors.values.first,
  );

  void _emitStatus() {
    if (!_disposed && !_statusController.isClosed) {
      _statusController.add(status);
    }
  }

  /// Запускает туннели, если удалённый доступ включён в настройках.
  Future<void> initialize() async {
    if (!await isEnabled()) {
      return;
    }
    final url = await relayUrl();
    if (url.isEmpty) {
      return;
    }
    await start(url);
  }

  /// Включает/выключает туннель и сохраняет настройки.
  Future<void> configure({required bool enabled, String? url}) async {
    final candidate = (url ?? await relayUrl()).trim();
    if (enabled) {
      final parsed = Uri.tryParse(candidate);
      if (candidate.isEmpty ||
          parsed == null ||
          !(parsed.scheme == 'ws' || parsed.scheme == 'wss') ||
          parsed.host.isEmpty) {
        throw ArgumentError(
          'URL relay должен начинаться с ws:// или wss:// и содержать хост',
        );
      }
    }
    if (url != null) {
      await _db.setKv(KvKeys.relayUrl, candidate);
    }
    await _db.setKv(KvKeys.relayEnabled, enabled ? 'true' : 'false');
    if (enabled) {
      await restart(candidate);
    } else {
      await stop();
    }
  }

  Future<void> restart(String url) async {
    await stop();
    await start(url);
  }

  Future<void> start(String url) async {
    if (_disposed) {
      return;
    }
    final normalized = url.trim();
    if (normalized.isEmpty) {
      return;
    }
    final parsed = Uri.tryParse(normalized);
    if (parsed == null || !(parsed.scheme == 'ws' || parsed.scheme == 'wss')) {
      _peerErrors['_config'] = 'URL relay должен начинаться с ws:// или wss://';
      _emitStatus();
      return;
    }
    _url = normalized;
    _started = true;
    _generation++;
    _loops.clear();
    _peerErrors.remove('_config');
    await _refreshLoops();
    _refreshTimer?.cancel();
    _refreshTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      unawaited(_refreshLoops());
    });
    _emitStatus();
  }

  Future<void> _refreshLoops() async {
    final generation = _generation;
    if (!_started || _disposed) {
      return;
    }
    try {
      final peers = await listPairedPeers(_db);
      if (!_started || _disposed || generation != _generation) {
        return;
      }
      final known = peers.map((peer) => peer.deviceId).toSet();
      for (final peerId in known) {
        if (_loops[peerId] != generation) {
          _loops[peerId] = generation;
          unawaited(_runPeerLoop(peerId, generation));
        }
      }
      // Убираем loops для отвязанных устройств (сами завершатся по проверке).
      _loops.removeWhere(
        (peerId, gen) => gen == generation && !known.contains(peerId),
      );
    } catch (_) {}
  }

  Future<void> _runPeerLoop(String peerId, int generation) async {
    var backoff = _minBackoff;
    bool isCurrent() => _started && !_disposed && generation == _generation;
    while (isCurrent()) {
      final paired = await _lookupPairedPeer(peerId);
      if (paired == null || !isCurrent()) {
        break;
      }
      WebSocketChannel? channel;
      SecureConnection? connection;
      try {
        final base = Uri.parse(_url);
        final query = Map<String, String>.of(base.queryParameters);
        query['self'] = _localDeviceId;
        query['peer'] = peerId;
        final uri = base.replace(queryParameters: query);
        channel = IOWebSocketChannel.connect(uri);
        await channel.ready.timeout(const Duration(seconds: 15));
        if (!isCurrent()) {
          await channel.sink.close();
          break;
        }
        final isServer = _localDeviceId.compareTo(peerId) > 0;
        connection = SecureConnection(
          channel: channel,
          crypto: _crypto,
          localName: _localName,
          localPlatform: _localPlatform,
          lookupPairedPeer: _lookupPairedPeer,
          isServer: isServer,
          expectedDeviceId: isServer ? null : peerId,
        );
        await connection.handshakeFuture.timeout(const Duration(seconds: 25));
        if (!isCurrent()) {
          await connection.close(reason: 'relay stopped');
          break;
        }
        _tunnels.add(connection);
        _peerErrors.remove(peerId);
        _emitStatus();
        _onConnection(connection);
        backoff = _minBackoff;
        await connection.done;
      } catch (error) {
        final message = '$error';
        if (generation == _generation) {
          _peerErrors[peerId] = message;
          _emitStatus();
        }
        try {
          if (connection != null) {
            await connection.close(reason: 'relay error');
          } else {
            await channel?.sink.close();
          }
        } catch (_) {}
      } finally {
        if (connection != null) {
          _tunnels.remove(connection);
          _emitStatus();
        }
      }
      if (!isCurrent()) {
        break;
      }
      // Если после обрыва соединения устройство отвязали — выходим из цикла.
      if (await _lookupPairedPeer(peerId) == null) {
        break;
      }
      try {
        await Future<void>.delayed(backoff);
      } catch (_) {}
      if (!isCurrent()) {
        break;
      }
      backoff = backoff * 2 > _maxBackoff ? _maxBackoff : backoff * 2;
    }
    if (_loops[peerId] == generation) {
      _loops.remove(peerId);
    }
  }

  Future<void> stop() async {
    _started = false;
    _generation++;
    _refreshTimer?.cancel();
    _refreshTimer = null;
    final active = _tunnels.toList(growable: false);
    _tunnels.clear();
    for (final connection in active) {
      try {
        await connection.close(reason: 'relay stopped');
      } catch (_) {}
    }
    _loops.clear();
    _emitStatus();
  }

  /// Формирует URL комнаты relay (для диагностики/тестов).
  Uri buildTunnelUri(String relayUrl, String peerId) {
    final base = Uri.parse(relayUrl);
    final query = Map<String, String>.of(base.queryParameters);
    query['self'] = _localDeviceId;
    query['peer'] = peerId;
    return base.replace(queryParameters: query);
  }

  /// Человекочитаемое время последнего обновления статуса (для UI).
  DateTime now() => _clock();

  Future<void> dispose() async {
    _disposed = true;
    await stop();
    if (!_statusController.isClosed) {
      await _statusController.close();
    }
  }
}

/// Разбирает список relay-адресов из строки (через запятую/перенос строки).
List<String> parseRelayUrls(String raw) {
  return raw
      .split(RegExp(r'[,\n;]'))
      .map((item) => item.trim())
      .where((item) => item.isNotEmpty)
      .toList(growable: false);
}

/// Кодирует/декодирует relay-сообщение management-уровня (не используется
/// в E2EE-канале, оставлено для диагностических утилит).
String encodeRelayProbe(Map<String, dynamic> probe) => jsonEncode(probe);

/// Платформа по умолчанию (для подсказок в UI настроек relay).
String defaultRelayPlatformLabel() => Platform.operatingSystem;
