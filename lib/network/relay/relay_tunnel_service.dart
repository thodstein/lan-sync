/// Туннель удалённого доступа вне LAN через relay-сервер (NAT traversal).
///
/// Оба устройства устанавливают исходящие WebSocket-соединения к relay по
/// схеме `ws(s)://host/ws?self=<deviceId>&peer=<peerDeviceId>` (опционально с
/// короткоживущим `token`). Relay только пересылает кадры между двумя
/// участниками комнаты, не имея ключей: поверх этого канала поднимается
/// обычное E2EE-соединение SecureConnection (X25519 + Ed25519 + AES-256-GCM),
/// поэтому relay не может прочитать трафик.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform, WebSocket;
import 'dart:typed_data';

import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../../core/crypto/crypto_service.dart';
import '../../core/database/app_database.dart';
import '../transport/peer_lookup.dart';
import '../transport/secure_connection.dart';

/// Провайдер короткоживущего токена relay для устройства-получателя.
typedef RelayTokenProvider = Future<String?> Function(String peerId);

/// Фильтр допустимых пиров (например, исключение отозванных устройств).
typedef RelayPeerFilter = FutureOr<bool> Function(String peerId);

/// Колбэк учёта пересланных relay байт (в обе стороны, без раскрытия данных).
typedef RelayTrafficCallback = void Function(String peerId, int bytes);

/// Состояние туннеля для отображения в настройках.
class RelayTunnelStatus {
  const RelayTunnelStatus({
    required this.running,
    required this.url,
    required this.activePeers,
    this.lastError,
    this.connectedPeerIds = const <String>[],
  });

  final bool running;
  final String url;
  final int activePeers;
  final String? lastError;

  /// Идентификаторы устройств с установленным E2EE-туннелем.
  final List<String> connectedPeerIds;
}

/// Абстракция туннеля для CloudModeService (реальный [RelayTunnelService]
/// или фейковая реализация в тестах).
abstract interface class CloudTunnel {
  bool get isRunning;
  RelayTunnelStatus get status;
  Stream<RelayTunnelStatus> get statusStream;

  Future<void> start(String url);
  Future<void> stop();
  Future<void> keepAlive();
  Future<void> refreshNow();
  Future<void> disconnectPeer(String peerId);

  set tokenProvider(RelayTokenProvider? provider);
  set allowedPeerFilter(RelayPeerFilter? filter);
  set onTraffic(RelayTrafficCallback? callback);
}

class RelayTunnelService implements CloudTunnel {
  RelayTunnelService({
    required AppDatabase db,
    required CryptoService crypto,
    required PairedPeerLookup lookupPairedPeer,
    required String localName,
    required String localPlatform,
    required String localDeviceId,
    required void Function(SecureConnection connection) onConnection,
    DateTime Function()? clock,
    Duration minBackoff = const Duration(seconds: 2),
    Duration maxBackoff = const Duration(seconds: 45),
    Duration refreshInterval = const Duration(seconds: 30),
    Duration? pingInterval,
    RelayTokenProvider? tokenProvider,
    RelayPeerFilter? allowedPeerFilter,
    RelayTrafficCallback? onTraffic,
  }) : _db = db,
       _crypto = crypto,
       _lookupPairedPeer = lookupPairedPeer,
       _localName = localName,
       _localPlatform = localPlatform,
       _localDeviceId = localDeviceId,
       _onConnection = onConnection,
       _clock = clock ?? DateTime.now,
       _minBackoff = minBackoff,
       _maxBackoff = maxBackoff,
       _refreshInterval = refreshInterval,
       _pingInterval = pingInterval,
       tokenProvider = tokenProvider,
       allowedPeerFilter = allowedPeerFilter,
       onTraffic = onTraffic;

  final AppDatabase _db;
  final CryptoService _crypto;
  final PairedPeerLookup _lookupPairedPeer;
  final String _localName;
  final String _localPlatform;
  final String _localDeviceId;
  final void Function(SecureConnection connection) _onConnection;
  final DateTime Function() _clock;
  final Duration _minBackoff;
  final Duration _maxBackoff;
  final Duration _refreshInterval;
  final Duration? _pingInterval;

  /// Опциональный провайдер токена доступа relay (добавляется в query).
  RelayTokenProvider? tokenProvider;

  /// Опциональный фильтр пиров (отозванные/запрещённые не подключаются).
  RelayPeerFilter? allowedPeerFilter;

  /// Колбэк учёта relay-трафика (байты WebSocket-кадров в обе стороны).
  RelayTrafficCallback? onTraffic;

  final StreamController<RelayTunnelStatus> _statusController =
      StreamController<RelayTunnelStatus>.broadcast();
  final Map<String, int> _loops = <String, int>{};
  int _generation = 0;
  final Map<SecureConnection, String> _tunnels = <SecureConnection, String>{};
  final Map<String, String> _peerErrors = <String, String>{};

  bool _started = false;
  bool _disposed = false;
  String _url = '';
  Timer? _refreshTimer;

  @override
  Stream<RelayTunnelStatus> get statusStream => _statusController.stream;

  @override
  bool get isRunning => _started;

  /// Устройства с установленным E2EE-туннелем.
  List<String> get connectedPeerIds {
    final ids = <String>{};
    for (final entry in _tunnels.entries) {
      if (!entry.key.isClosed && entry.key.isHandshakeComplete) {
        ids.add(entry.value);
      }
    }
    return ids.toList(growable: false)..sort();
  }

  /// Установлен ли E2EE-туннель с устройством.
  bool isPeerConnected(String peerId) {
    for (final entry in _tunnels.entries) {
      if (entry.value == peerId &&
          !entry.key.isClosed &&
          entry.key.isHandshakeComplete) {
        return true;
      }
    }
    return false;
  }

  Future<String> relayUrl() async =>
      (await _db.getKv(KvKeys.relayUrl, defaultValue: ''))?.trim() ?? '';

  Future<bool> isEnabled() async =>
      (await _db.getKv(KvKeys.relayEnabled, defaultValue: 'false')) == 'true';

  @override
  RelayTunnelStatus get status => RelayTunnelStatus(
    running: _started,
    url: _url,
    activePeers: _tunnels.entries
        .where((entry) => !entry.key.isClosed && entry.key.isHandshakeComplete)
        .length,
    lastError: _peerErrors.isEmpty ? null : _peerErrors.values.first,
    connectedPeerIds: connectedPeerIds,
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

  @override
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
    _refreshTimer = Timer.periodic(_refreshInterval, (_) {
      unawaited(_refreshLoops());
    });
    _emitStatus();
  }

  Future<bool> _isPeerAllowed(String peerId) async {
    final filter = allowedPeerFilter;
    if (filter != null) {
      try {
        if (!await filter(peerId)) {
          return false;
        }
      } catch (_) {
        return false;
      }
    }
    if (await _isRevokedInDb(peerId)) {
      return false;
    }
    return true;
  }

  Future<bool> _isRevokedInDb(String peerId) async {
    try {
      final rows = await _db.getPairedDevices();
      for (final row in rows) {
        if (row.revokedAt == null) {
          continue;
        }
        final raw = row.publicKey.trim();
        if (raw.isEmpty) {
          continue;
        }
        try {
          final bytes = base64Decode(raw);
          if (bytes.length != 32) {
            continue;
          }
          if (CryptoService.deviceIdFromPublicKey(bytes) == peerId) {
            return true;
          }
        } catch (_) {
          // Повреждённый ключ не участвует в проверке отзыва.
        }
      }
    } catch (_) {
      // При ошибке БД не блокируем проверку фильтром.
    }
    return false;
  }

  Future<void> _refreshLoops() async {
    final generation = _generation;
    if (!_started || _disposed) {
      return;
    }
    try {
      final peers = await listPairedPeers(_db);
      final known = <String>{};
      for (final peer in peers) {
        if (await _isPeerAllowed(peer.deviceId)) {
          known.add(peer.deviceId);
        }
      }
      if (!_started || _disposed || generation != _generation) {
        return;
      }
      for (final peerId in known) {
        if (_loops[peerId] != generation) {
          _loops[peerId] = generation;
          unawaited(_runPeerLoop(peerId, generation));
        }
      }
      // Убираем loops для отвязанных/отозванных устройств и закрываем их
      // активные туннели.
      _loops.removeWhere(
        (peerId, gen) => gen == generation && !known.contains(peerId),
      );
      for (final entry in _tunnels.entries.toList(growable: false)) {
        if (!known.contains(entry.value)) {
          unawaited(entry.key.close(reason: 'peer unavailable'));
        }
      }
    } catch (_) {}
  }

  @override
  Future<void> refreshNow() => _refreshLoops();

  Future<void> _runPeerLoop(String peerId, int generation) async {
    var backoff = _minBackoff;
    bool isCurrent() => _started && !_disposed && generation == _generation;
    while (isCurrent()) {
      if (!await _isPeerAllowed(peerId)) {
        break;
      }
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
        final tokenProviderLocal = tokenProvider;
        if (tokenProviderLocal != null) {
          final token = await tokenProviderLocal(peerId);
          if (!isCurrent()) {
            break;
          }
          if (token == null || token.trim().isEmpty) {
            throw StateError('Relay-токен недоступен для устройства');
          }
          query['token'] = token.trim();
        }
        final uri = base.replace(queryParameters: query);
        final trafficCallback = onTraffic;
        channel = _CountingWebSocketChannel(
          WebSocket.connect(uri.toString()).then((socket) {
            final ping = _pingInterval;
            if (ping != null && ping > Duration.zero) {
              socket.pingInterval = ping;
            }
            return socket;
          }),
          (bytes) {
            final callback = onTraffic ?? trafficCallback;
            if (callback != null && bytes > 0) {
              try {
                callback(peerId, bytes);
              } catch (_) {
                // Ошибка учёта трафика не должна рвать туннель.
              }
            }
          },
        );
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
        _tunnels[connection] = peerId;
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
          if (_tunnels.remove(connection) != null) {
            _emitStatus();
          }
        }
      }
      if (!isCurrent()) {
        break;
      }
      // Если после обрыва соединения устройство отвязали или отозвали —
      // выходим из цикла.
      if (!await _isPeerAllowed(peerId) ||
          await _lookupPairedPeer(peerId) == null) {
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

  @override
  Future<void> stop() async {
    _started = false;
    _generation++;
    _refreshTimer?.cancel();
    _refreshTimer = null;
    final active = _tunnels.keys.toList(growable: false);
    _tunnels.clear();
    for (final connection in active) {
      try {
        await connection.close(reason: 'relay stopped');
      } catch (_) {}
    }
    _loops.clear();
    _emitStatus();
  }

  @override
  Future<void> keepAlive() async {
    if (!_started || _disposed) {
      return;
    }
    await _refreshLoops();
    for (final entry in _tunnels.entries.toList(growable: false)) {
      final connection = entry.key;
      if (connection.isClosed || !connection.isHandshakeComplete) {
        continue;
      }
      try {
        await connection.sendNotification('relay_keepalive', <String, dynamic>{
          'ts': _clock().toUtc().millisecondsSinceEpoch,
        });
      } catch (_) {
        // Соединение закроется по done и будет переподключено циклом.
      }
    }
  }

  @override
  Future<void> disconnectPeer(String peerId) async {
    final toClose = <SecureConnection>[];
    for (final entry in _tunnels.entries.toList(growable: false)) {
      if (entry.value == peerId) {
        _tunnels.remove(entry.key);
        toClose.add(entry.key);
      }
    }
    if (toClose.isEmpty) {
      return;
    }
    _emitStatus();
    for (final connection in toClose) {
      try {
        await connection.close(reason: 'peer disconnected');
      } catch (_) {}
    }
  }

  /// Формирует URL комнаты relay (для диагностики/тестов).
  Uri buildTunnelUri(String relayUrl, String peerId, {String? token}) {
    final base = Uri.parse(relayUrl);
    final query = Map<String, String>.of(base.queryParameters);
    query['self'] = _localDeviceId;
    query['peer'] = peerId;
    if (token != null && token.trim().isNotEmpty) {
      query['token'] = token.trim();
    }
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

class _CountingWebSocketSink implements WebSocketSink {
  _CountingWebSocketSink(this._inner, this._onBytes);

  final WebSocketSink _inner;
  final void Function(int bytes) _onBytes;

  void _count(dynamic data) {
    if (data is String) {
      _onBytes(utf8.encode(data).length);
    } else if (data is List<int>) {
      _onBytes(data.length);
    }
  }

  @override
  void add(dynamic data) {
    _count(data);
    _inner.add(data);
  }

  @override
  void addError(Object error, [StackTrace? stackTrace]) {
    _inner.addError(error, stackTrace);
  }

  @override
  Future addStream(Stream stream) {
    return _inner.addStream(
      stream.map((data) {
        _count(data);
        return data;
      }),
    );
  }

  @override
  Future close([int? closeCode, String? closeReason]) =>
      _inner.close(closeCode, closeReason);

  @override
  Future get done => _inner.done;
}

/// Обёртка IOWebSocketChannel, считающая байты входящих и исходящих кадров.
class _CountingWebSocketChannel extends IOWebSocketChannel {
  _CountingWebSocketChannel(super.webSocket, this._onBytes);

  final void Function(int bytes) _onBytes;

  Stream<dynamic>? _stream;

  @override
  Stream<dynamic> get stream => _stream ??= super.stream.map((data) {
    if (data is String) {
      _onBytes(utf8.encode(data).length);
    } else if (data is Uint8List) {
      _onBytes(data.length);
    } else if (data is List<int>) {
      _onBytes(data.length);
    }
    return data;
  });

  WebSocketSink? _sink;

  @override
  WebSocketSink get sink =>
      _sink ??= _CountingWebSocketSink(super.sink, _onBytes);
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
