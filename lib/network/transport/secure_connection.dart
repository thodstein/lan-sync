/// Защищённое WebSocket-соединение (E2EE: X25519 + Ed25519 + AES-256-GCM).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart' show SimpleKeyPair;
import 'package:web_socket_channel/web_socket_channel.dart';

import '../../core/crypto/crypto_service.dart';
import 'protocol.dart';
import 'rate_limiter.dart';

/// Поиск сопряжённого устройства по deviceId.
typedef PairedPeerLookup = Future<PairedPeer?> Function(String deviceId);

/// Обработчик входящего RPC-метода.
typedef MethodHandler = FutureOr<Map<String, dynamic>> Function(
  Map<String, dynamic> params,
);

/// Минимальный сигнал отмены передачи, который транспорт проверяет во время
/// ожидания слива буфера сокета (реализуется [TransferControl]).
abstract interface class TransferCancelSignal {
  bool get isCancelled;
  String get cancellationMessage;
  Future<void> get whenCancelled;
  void throwIfCancelled();
}

/// Информация об удалённой стороне установленного соединения.
class SecurePeerInfo {
  const SecurePeerInfo({
    required this.deviceId,
    required this.name,
    required this.platform,
    required this.ed25519PublicKey,
    this.dbId,
  });

  final String deviceId;
  final String name;
  final String platform;
  final Uint8List ed25519PublicKey;
  final int? dbId;
}

/// Расшифрованное защищённое соединение поверх WebSocket.
///
/// После рукопожатия весь трафик (JSON-управление и бинарные чанки)
/// шифруется AES-256-GCM с уникальным nonce на каждый кадр.
class SecureConnection {
  SecureConnection({
    required WebSocketChannel channel,
    required CryptoService crypto,
    required String localName,
    required String localPlatform,
    required PairedPeerLookup lookupPairedPeer,
    required bool isServer,
    String? expectedDeviceId,
    BandwidthLimiter? bandwidthLimiter,
    Duration handshakeTimeout = LanSyncProtocol.handshakeTimeout,
    int Function()? bufferedAmountProvider,
    int maxBufferedBytes = defaultMaxBufferedBytes,
    Duration backpressurePollInterval = const Duration(milliseconds: 25),
    Duration backpressureTimeout = const Duration(seconds: 60),
    this.flowControlEnabled = true,
    this.maxInFlightChunkBytes = defaultMaxInFlightChunkBytes,
  }) : _channel = channel,
       _crypto = crypto,
       _localName = localName,
       _localPlatform = localPlatform,
       _lookupPairedPeer = lookupPairedPeer,
       _isServer = isServer,
       _expectedDeviceId = expectedDeviceId,
       _bandwidthLimiter = bandwidthLimiter,
       _handshakeTimeout = handshakeTimeout,
       _bufferedAmountProvider = bufferedAmountProvider,
       maxBufferedBytes = maxBufferedBytes,
       backpressurePollInterval = backpressurePollInterval,
       backpressureTimeout = backpressureTimeout {
    _handshakeTimer = Timer(_handshakeTimeout, () {
      _failHandshake('Тайм-аут рукопожатия');
    });
    unawaited(_runReadLoop());
    if (!_isServer) {
      unawaited(_startClientHandshake());
    }
  }

  /// Порог исходящего буфера по умолчанию (16 МиБ), после которого отправка
  /// кадра чанка ждёт слива сокета, чтобы не копить данные в памяти.
  static const int defaultMaxBufferedBytes = 16 * 1024 * 1024;

  /// Размер окна неподтверждённых чанков по умолчанию (16 МиБ).
  static const int defaultMaxInFlightChunkBytes = 16 * 1024 * 1024;

  /// Разрешено ли предлагать пиру flow-control v2 (ack-окно).
  ///
  /// Возможность включается только если обе стороны прислали `flow >= 1` в
  /// рукопожатии; со старыми пирами обмен идёт в прежнем режиме без ожидания
  /// подтверждений.
  final bool flowControlEnabled;

  /// Максимальный объём чанков «в пути» (байт), ожидающих подтверждения
  /// получателя. 0 или отрицательное значение отключает ожидание окна.
  int maxInFlightChunkBytes;

  /// Порог исходящего буфера (байт). 0 или отрицательное значение отключает
  /// ожидание backpressure.
  int maxBufferedBytes;

  /// Интервал опроса буфера сокета во время ожидания.
  Duration backpressurePollInterval;

  /// Максимальное время ожидания слива буфера; по истечении бросается
  /// [FileTransferException] с понятной причиной.
  Duration backpressureTimeout;

  int Function()? _bufferedAmountProvider;

  /// Провайдер фактического объёма буфера исходящих данных WebSocket.
  ///
  /// `WebSocketChannel` из `web_socket_channel` 3.x не предоставляет
  /// `bufferedAmount` (он доступен только у `dart:io` `WebSocket`), поэтому
  /// транспорт принимает провайдер извне. Пока провайдер не задан, считается,
  /// что буфер пуст (loopback/небольшие передачи не тормозятся искусственно).
  int Function()? get bufferedAmountProvider => _bufferedAmountProvider;
  set bufferedAmountProvider(int Function()? provider) {
    _bufferedAmountProvider = provider;
  }

  /// Текущее значение буфера исходящих данных в байтах (0, если неизвестно).
  int get bufferedAmount {
    final provider = _bufferedAmountProvider;
    if (provider == null) {
      return 0;
    }
    try {
      final value = provider();
      return value > 0 ? value : 0;
    } catch (_) {
      return 0;
    }
  }

  final WebSocketChannel _channel;
  final CryptoService _crypto;
  final String _localName;
  final String _localPlatform;
  final PairedPeerLookup _lookupPairedPeer;
  final bool _isServer;
  final String? _expectedDeviceId;
  final Duration _handshakeTimeout;

  BandwidthLimiter? _bandwidthLimiter;

  final Completer<SecurePeerInfo> _handshakeCompleter =
      Completer<SecurePeerInfo>();
  final Completer<void> _doneCompleter = Completer<void>();
  final Map<int, Completer<Map<String, dynamic>>> _pending =
      <int, Completer<Map<String, dynamic>>>{};
  final Map<String, MethodHandler> _methodHandlers = <String, MethodHandler>{};
  final StreamController<Map<String, dynamic>> _notificationsController =
      StreamController<Map<String, dynamic>>.broadcast();
  final StreamController<ChunkFrame> _incomingChunksController =
      StreamController<ChunkFrame>.broadcast(sync: true);

  Timer? _handshakeTimer;
  Uint8List? _sessionKey;
  SecurePeerInfo? _peer;
  int _nextRequestId = 1;
  bool _closed = false;

  bool _peerOfferedFlowControl = false;
  bool _flowControlNegotiated = false;
  int _sentChunkBytes = 0;
  int _ackedChunkBytes = 0;
  int _receivedChunkBytes = 0;
  int _flowControlPausedTotal = 0;
  int _flowControlResumedTotal = 0;
  final List<Completer<void>> _flowWaiters = <Completer<void>>[];

  /// Согласовано ли с пиром окно подтверждений чанков (flow-control v2).
  bool get flowControlNegotiated => _flowControlNegotiated;

  /// Текущий объём отправленных, но ещё не подтверждённых чанков (байт).
  int get inFlightChunkBytes => _sentChunkBytes > _ackedChunkBytes
      ? _sentChunkBytes - _ackedChunkBytes
      : 0;

  /// Всего отправлено байт чанков (для диагностики/тестов).
  int get sentChunkBytes => _sentChunkBytes;

  /// Всего подтверждено получателем байт чанков.
  int get acknowledgedChunkBytes => _ackedChunkBytes;

  /// Всего принято и обработано байт чанков (по подтверждениям этой стороны).
  int get receivedChunkBytes => _receivedChunkBytes;

  /// Сколько раз отправка ждала освобождения окна подтверждений.
  int get flowControlPausedTotal => _flowControlPausedTotal;

  /// Сколько раз ожидание окна подтверждений завершилось.
  int get flowControlResumedTotal => _flowControlResumedTotal;

  /// Метрики flow-control для диагностики/health-снимков.
  Map<String, dynamic> get flowControlMetrics => <String, dynamic>{
    'negotiated': _flowControlNegotiated,
    'maxInFlightBytes': maxInFlightChunkBytes,
    'inFlightBytes': inFlightChunkBytes,
    'sentBytes': _sentChunkBytes,
    'ackedBytes': _ackedChunkBytes,
    'receivedBytes': _receivedChunkBytes,
    'paused': _flowControlPausedTotal,
    'resumed': _flowControlResumedTotal,
  };

  // Данные клиентской стороны рукопожатия.
  DeviceIdentity? _identity;
  SimpleKeyPair? _ephemeralKeyPair;
  Uint8List? _clientNonce;
  String? _clientNonceBase64;
  String? _clientEphPubBase64;
  String? _clientIdentityX25519Base64;

  /// Будущее установления зашифрованной сессии.
  Future<SecurePeerInfo> get handshakeFuture => _handshakeCompleter.future;

  /// Будущее полного закрытия соединения.
  Future<void> get done => _doneCompleter.future;

  bool get isClosed => _closed;
  bool get isHandshakeComplete => _sessionKey != null;
  bool get isServer => _isServer;
  SecurePeerInfo? get peer => _peer;
  String? get remoteDeviceId => _peer?.deviceId;

  /// Поток входящих зашифрованных событий (`event` + `data`).
  Stream<Map<String, dynamic>> get notifications =>
      _notificationsController.stream;

  /// Поток входящих расшифрованных чанков (синхронная доставка).
  Stream<ChunkFrame> get incomingChunks => _incomingChunksController.stream;

  set bandwidthLimiter(BandwidthLimiter? limiter) =>
      _bandwidthLimiter = limiter;
  BandwidthLimiter? get bandwidthLimiter => _bandwidthLimiter;

  /// Регистрирует обработчик RPC-метода.
  void registerMethodHandler(String method, MethodHandler handler) {
    _methodHandlers[method] = handler;
  }

  // ---------------------------------------------------------------------------
  // Чтение кадров (строго последовательное)
  // ---------------------------------------------------------------------------

  Future<void> _runReadLoop() async {
    try {
      await for (final raw in _channel.stream) {
        if (_closed) {
          break;
        }
        if (_sessionKey == null) {
          await _handleHandshakeFrame(raw);
        } else {
          await _handleEncryptedFrame(raw);
        }
      }
    } catch (error) {
      if (!_closed) {
        if (!_handshakeCompleter.isCompleted) {
          _failHandshake('Ошибка соединения: $error');
        } else {
          _shutdown(error: error);
        }
      }
    } finally {
      _shutdown(error: const LanHandshakeException('Соединение закрыто'));
    }
  }

  Future<void> _handleEncryptedFrame(dynamic raw) async {
    final key = _sessionKey;
    if (key == null) {
      return;
    }
    if (raw is! List<int>) {
      _shutdown(
        error: const LanHandshakeException(
          'Получен незашифрованный кадр после рукопожатия',
        ),
      );
      return;
    }
    final Uint8List envelope = raw is Uint8List ? raw : Uint8List.fromList(raw);
    List<int> plaintext;
    try {
      plaintext = await _crypto.decryptBytes(envelope, key);
    } catch (_) {
      _shutdown(
        error: const LanHandshakeException(
          'Не удалось расшифровать кадр (неверный ключ или повреждение)',
        ),
      );
      return;
    }
    if (plaintext.isEmpty) {
      return;
    }
    final frameType = plaintext[0];
    if (frameType == LanSyncProtocol.frameJson) {
      final decoded = LanSyncProtocol.decodeJsonFrame(plaintext);
      if (decoded != null) {
        _handleControlFrame(decoded);
      }
      return;
    }
    if (frameType == LanSyncProtocol.frameChunk) {
      final chunk = LanSyncProtocol.decodeChunkFrame(plaintext);
      if (chunk != null && !_incomingChunksController.isClosed) {
        _incomingChunksController.add(chunk);
      }
    }
  }

  void _handleControlFrame(Map<String, dynamic> message) {
    if (message.containsKey('chunk_ack')) {
      final ack = (message['chunk_ack'] as num?)?.toInt();
      if (ack != null && ack > _ackedChunkBytes) {
        _ackedChunkBytes = ack > _sentChunkBytes ? _sentChunkBytes : ack;
        _wakeFlowWaiters();
      }
      return;
    }
    if (message.containsKey('re')) {
      final id = (message['re'] as num?)?.toInt();
      if (id == null) {
        return;
      }
      final completer = _pending.remove(id);
      if (completer == null || completer.isCompleted) {
        return;
      }
      if (message.containsKey('error')) {
        completer.completeError(
          RemoteCallException(
            '${message['error']}',
            code: message['code']?.toString(),
          ),
        );
      } else {
        final result = message['result'];
        completer.complete(
          result is Map
              ? Map<String, dynamic>.from(result)
              : <String, dynamic>{},
        );
      }
      return;
    }
    if (message.containsKey('id') && message.containsKey('method')) {
      unawaited(_dispatchRequest(message));
      return;
    }
    if (message.containsKey('event')) {
      final dataRaw = message['data'];
      final event = <String, dynamic>{
        'event': '${message['event']}',
        'data': dataRaw is Map
            ? Map<String, dynamic>.from(dataRaw)
            : <String, dynamic>{},
      };
      if (!_notificationsController.isClosed) {
        _notificationsController.add(event);
      }
    }
  }

  Future<void> _dispatchRequest(Map<String, dynamic> message) async {
    final id = (message['id'] as num?)?.toInt();
    if (id == null) {
      return;
    }
    final method = '${message['method']}';
    final paramsRaw = message['params'];
    final params = paramsRaw is Map
        ? Map<String, dynamic>.from(paramsRaw)
        : <String, dynamic>{};
    Map<String, dynamic> reply;
    try {
      final handler = _methodHandlers[method];
      if (handler == null) {
        reply = <String, dynamic>{
          're': id,
          'error': 'Неизвестный метод: $method',
          'code': 'unknown_method',
        };
      } else {
        final result = await handler(params);
        reply = <String, dynamic>{'re': id, 'result': result};
      }
    } catch (error) {
      reply = <String, dynamic>{
        're': id,
        'error': '$error',
        'code': 'handler_error',
      };
    }
    try {
      await _sendEncryptedControl(reply);
    } catch (_) {
      // Соединение закрылось во время выполнения обработчика.
    }
  }

  // ---------------------------------------------------------------------------
  // Рукопожатие
  // ---------------------------------------------------------------------------

  Future<void> _handleHandshakeFrame(dynamic raw) async {
    if (raw is! String) {
      _failHandshake('Ожидался текстовый кадр рукопожатия');
      return;
    }
    Map<String, dynamic> message;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        _failHandshake('Некорректный формат рукопожатия');
        return;
      }
      message = Map<String, dynamic>.from(decoded);
    } catch (_) {
      _failHandshake('Не удалось разобрать JSON рукопожатия');
      return;
    }
    if (_isServer) {
      await _serverHandleHello(message);
    } else {
      await _clientHandleAck(message);
    }
  }

  Future<void> _startClientHandshake() async {
    try {
      final identity = await _crypto.loadOrCreateIdentity();
      _identity = identity;
      final ephemeral = await _crypto.generateEphemeralX25519();
      _ephemeralKeyPair = ephemeral;
      final ephPub = await _crypto.x25519PublicKeyOf(ephemeral);
      final nonce = _crypto.randomBytes(16);
      _clientNonce = nonce;
      _clientEphPubBase64 = base64Encode(ephPub);
      _clientNonceBase64 = base64Encode(nonce);
      _clientIdentityX25519Base64 = identity.x25519PublicKeyBase64;
      final signBytes = LanSyncProtocol.helloSignBytes(
        deviceId: identity.deviceId,
        ephPubBase64: _clientEphPubBase64!,
        idX25519PubBase64: _clientIdentityX25519Base64!,
        nonceBase64: _clientNonceBase64!,
      );
      final signature = await _crypto.sign(signBytes);
      final hello = <String, dynamic>{
        'type': 'hello',
        'v': LanSyncProtocol.version,
        'deviceId': identity.deviceId,
        'name': _localName,
        'platform': _localPlatform,
        'ephPub': _clientEphPubBase64,
        'idX25519Pub': _clientIdentityX25519Base64,
        'nonce': _clientNonceBase64,
        'sig': base64Encode(signature),
        if (flowControlEnabled) 'flow': LanSyncProtocol.flowControlVersion,
      };
      _sendPlaintext(hello);
    } catch (error) {
      _failHandshake('Не удалось начать рукопожатие: $error');
    }
  }

  Future<void> _serverHandleHello(Map<String, dynamic> hello) async {
    try {
      if (hello['type'] != 'hello') {
        _rejectHandshake('Ожидался кадр hello');
        return;
      }
      if ((hello['v'] as num?)?.toInt() != LanSyncProtocol.version) {
        _rejectHandshake('Неподдерживаемая версия протокола');
        return;
      }
      final deviceId = _requireString(hello, 'deviceId');
      _requireString(hello, 'name');
      _requireString(hello, 'platform');
      final ephPubB64 = _requireString(hello, 'ephPub');
      final idX25519B64 = _requireString(hello, 'idX25519Pub');
      final nonceB64 = _requireString(hello, 'nonce');
      final sigB64 = _requireString(hello, 'sig');
      _peerOfferedFlowControl =
          ((hello['flow'] as num?)?.toInt() ?? 0) >=
          LanSyncProtocol.flowControlVersion;

      final ephPub = _decodeBase64(ephPubB64, 32, 'ephPub');
      final idX25519Pub = _decodeBase64(idX25519B64, 32, 'idX25519Pub');
      final clientNonce = _decodeBase64(nonceB64, 16, 'nonce');
      final signature = _decodeBase64(sigB64, 64, 'sig');

      final peer = await _lookupPairedPeer(deviceId);
      if (peer == null) {
        _rejectHandshake('Устройство не сопряжено');
        return;
      }
      final signBytes = LanSyncProtocol.helloSignBytes(
        deviceId: deviceId,
        ephPubBase64: ephPubB64,
        idX25519PubBase64: idX25519B64,
        nonceBase64: nonceB64,
      );
      final validSignature = await _crypto.verifySignature(
        message: signBytes,
        signature: signature,
        publicKey: peer.ed25519PublicKey,
      );
      if (!validSignature) {
        _rejectHandshake('Неверная подпись устройства');
        return;
      }

      final identity = await _crypto.loadOrCreateIdentity();
      _identity = identity;
      final ephemeral = await _crypto.generateEphemeralX25519();
      _ephemeralKeyPair = ephemeral;
      final ephPubLocal = await _crypto.x25519PublicKeyOf(ephemeral);
      final serverNonce = _crypto.randomBytes(16);
      final ephPubLocalB64 = base64Encode(ephPubLocal);
      final serverNonceB64 = base64Encode(serverNonce);
      final idX25519B64Local = identity.x25519PublicKeyBase64;

      final sessionKey = await _crypto.deriveSessionKey(
        localEphemeral: ephemeral,
        remoteEphemeralPublic: ephPub,
        localIdentityX25519: identity.x25519KeyPair,
        remoteIdentityX25519Public: idX25519Pub,
        salt: LanSyncProtocol.sessionSalt(clientNonce, serverNonce),
        info: LanSyncProtocol.sessionInfo(
          clientDeviceId: deviceId,
          serverDeviceId: identity.deviceId,
        ),
      );

      final ackSign = LanSyncProtocol.ackSignBytes(
        clientNonceBase64: nonceB64,
        deviceId: identity.deviceId,
        ephPubBase64: ephPubLocalB64,
        idX25519PubBase64: idX25519B64Local,
        nonceBase64: serverNonceB64,
      );
      final ackSignature = await _crypto.sign(ackSign);
      final ack = <String, dynamic>{
        'type': 'hello_ack',
        'v': LanSyncProtocol.version,
        'deviceId': identity.deviceId,
        'name': _localName,
        'platform': _localPlatform,
        'ephPub': ephPubLocalB64,
        'idX25519Pub': idX25519B64Local,
        'nonce': serverNonceB64,
        'sig': base64Encode(ackSignature),
        if (flowControlEnabled) 'flow': LanSyncProtocol.flowControlVersion,
      };
      // Ack отправляется в открытом виде (ключ ещё не установлен), но содержит
      // подпись Ed25519, привязанную к nonce клиента (challenge-response).
      _sendPlaintext(ack);
      _completeHandshake(
        SecurePeerInfo(
          deviceId: peer.deviceId,
          name: peer.name,
          platform: peer.platform,
          ed25519PublicKey: Uint8List.fromList(peer.ed25519PublicKey),
          dbId: peer.dbId,
        ),
        sessionKey,
      );
    } on LanHandshakeException catch (error) {
      _rejectHandshake(error.message);
    } catch (error) {
      _rejectHandshake('Ошибка рукопожатия: $error');
    }
  }

  Future<void> _clientHandleAck(Map<String, dynamic> ack) async {
    try {
      if (ack['type'] == 'hello_reject') {
        _failHandshake(
          'Сервер отклонил подключение: ${ack['reason'] ?? 'причина не указана'}',
        );
        return;
      }
      if (ack['type'] != 'hello_ack') {
        _failHandshake('Ожидался кадр hello_ack');
        return;
      }
      if ((ack['v'] as num?)?.toInt() != LanSyncProtocol.version) {
        _failHandshake('Неподдерживаемая версия протокола');
        return;
      }
      final deviceId = _requireString(ack, 'deviceId');
      _requireString(ack, 'name');
      _requireString(ack, 'platform');
      final ephPubB64 = _requireString(ack, 'ephPub');
      final idX25519B64 = _requireString(ack, 'idX25519Pub');
      final nonceB64 = _requireString(ack, 'nonce');
      final sigB64 = _requireString(ack, 'sig');
      _peerOfferedFlowControl =
          ((ack['flow'] as num?)?.toInt() ?? 0) >=
          LanSyncProtocol.flowControlVersion;
      final ephPub = _decodeBase64(ephPubB64, 32, 'ephPub');
      final idX25519Pub = _decodeBase64(idX25519B64, 32, 'idX25519Pub');
      final serverNonce = _decodeBase64(nonceB64, 16, 'nonce');
      final signature = _decodeBase64(sigB64, 64, 'sig');

      if (_expectedDeviceId != null && _expectedDeviceId != deviceId) {
        _failHandshake('Идентификатор сервера не совпадает с ожидаемым');
        return;
      }
      final peer = await _lookupPairedPeer(deviceId);
      if (peer == null) {
        _failHandshake('Сервер не найден среди сопряжённых устройств');
        return;
      }
      final signBytes = LanSyncProtocol.ackSignBytes(
        clientNonceBase64: _clientNonceBase64!,
        deviceId: deviceId,
        ephPubBase64: ephPubB64,
        idX25519PubBase64: idX25519B64,
        nonceBase64: nonceB64,
      );
      final validSignature = await _crypto.verifySignature(
        message: signBytes,
        signature: signature,
        publicKey: peer.ed25519PublicKey,
      );
      if (!validSignature) {
        _failHandshake('Неверная подпись сервера');
        return;
      }

      final identity = _identity!;
      final sessionKey = await _crypto.deriveSessionKey(
        localEphemeral: _ephemeralKeyPair!,
        remoteEphemeralPublic: ephPub,
        localIdentityX25519: identity.x25519KeyPair,
        remoteIdentityX25519Public: idX25519Pub,
        salt: LanSyncProtocol.sessionSalt(_clientNonce!, serverNonce),
        info: LanSyncProtocol.sessionInfo(
          clientDeviceId: identity.deviceId,
          serverDeviceId: deviceId,
        ),
      );
      _completeHandshake(
        SecurePeerInfo(
          deviceId: peer.deviceId,
          name: peer.name,
          platform: peer.platform,
          ed25519PublicKey: Uint8List.fromList(peer.ed25519PublicKey),
          dbId: peer.dbId,
        ),
        sessionKey,
      );
    } on LanHandshakeException catch (error) {
      _failHandshake(error.message);
    } catch (error) {
      _failHandshake('Ошибка проверки рукопожатия: $error');
    }
  }

  void _completeHandshake(SecurePeerInfo peer, Uint8List sessionKey) {
    if (_closed || _handshakeCompleter.isCompleted) {
      return;
    }
    _peer = peer;
    _sessionKey = sessionKey;
    _flowControlNegotiated =
        flowControlEnabled &&
        _peerOfferedFlowControl &&
        maxInFlightChunkBytes > 0;
    _sentChunkBytes = 0;
    _ackedChunkBytes = 0;
    _receivedChunkBytes = 0;
    _handshakeTimer?.cancel();
    _handshakeTimer = null;
    _handshakeCompleter.complete(peer);
  }

  String _requireString(Map<String, dynamic> map, String key) {
    final value = map[key];
    if (value is! String || value.isEmpty) {
      throw LanHandshakeException('Отсутствует поле рукопожатия: $key');
    }
    return value;
  }

  Uint8List _decodeBase64(String value, int expectedLength, String field) {
    try {
      final bytes = base64Decode(value);
      if (bytes.length != expectedLength) {
        throw LanHandshakeException('Неверная длина поля $field');
      }
      return Uint8List.fromList(bytes);
    } on FormatException {
      throw LanHandshakeException('Некорректный base64 в поле $field');
    }
  }

  void _sendPlaintext(Map<String, dynamic> message) {
    if (_closed) {
      return;
    }
    try {
      _channel.sink.add(jsonEncode(message));
    } catch (_) {
      // Сокет уже закрыт.
    }
  }

  void _rejectHandshake(String reason) {
    _sendPlaintext(<String, dynamic>{'type': 'hello_reject', 'reason': reason});
    _failHandshake(reason);
  }

  void _failHandshake(String reason) {
    if (!_handshakeCompleter.isCompleted) {
      _handshakeCompleter.completeError(LanHandshakeException(reason));
    }
    _shutdown(error: LanHandshakeException(reason));
    unawaited(_closeSink());
  }

  Future<void> _closeSink() async {
    try {
      await _channel.sink.close();
    } catch (_) {
      // Игнорируем ошибки закрытия сокета.
    }
  }

  // ---------------------------------------------------------------------------
  // Отправка зашифрованных кадров и RPC
  // ---------------------------------------------------------------------------

  Future<void> _sendEncryptedControl(Map<String, dynamic> message) async {
    final key = _sessionKey;
    if (key == null || _closed) {
      throw const LanHandshakeException('Соединение не установлено');
    }
    final plaintext = LanSyncProtocol.encodeJsonFrame(message);
    final envelope = await _crypto.encryptBytes(plaintext, key);
    if (_closed) {
      throw const LanHandshakeException('Соединение закрыто');
    }
    _channel.sink.add(envelope);
  }

  /// Отправляет событие (без ожидания ответа).
  Future<void> sendNotification(String event, Map<String, dynamic> data) async {
    if (!_handshakeCompleter.isCompleted) {
      await handshakeFuture;
    }
    await _sendEncryptedControl(<String, dynamic>{
      'event': event,
      'data': data,
    });
  }

  /// Отправляет RPC-запрос и ждёт результат.
  Future<Map<String, dynamic>> request(
    String method, {
    Map<String, dynamic> params = const <String, dynamic>{},
    Duration? timeout = LanSyncProtocol.defaultRequestTimeout,
  }) async {
    if (!_handshakeCompleter.isCompleted) {
      await handshakeFuture;
    }
    if (_closed) {
      throw const LanHandshakeException('Соединение закрыто');
    }
    final id = _nextRequestId++;
    final completer = Completer<Map<String, dynamic>>();
    _pending[id] = completer;
    final future = completer.future;
    try {
      await _sendEncryptedControl(<String, dynamic>{
        'id': id,
        'method': method,
        'params': params,
      });
      if (timeout == null) {
        return await future;
      }
      return await future.timeout(timeout);
    } on TimeoutException {
      _pending.remove(id);
      rethrow;
    } catch (_) {
      _pending.remove(id);
      rethrow;
    }
  }

  /// Ждёт, пока получатель подтвердит обработку предыдущих чанков и окно
  /// неподтверждённых данных освободится.
  ///
  /// Окно действует только при согласованной возможности `flow` с обеих сторон.
  /// Пока данных в окне больше [maxInFlightChunkBytes], новый чанк не
  /// шифруется и не добавляется в sink; проверяются отмена, закрытие
  /// соединения и таймаут [backpressureTimeout].
  Future<void> _waitForChunkWindow(
    int chunkBytes,
    TransferCancelSignal? control,
  ) async {
    if (!_flowControlNegotiated || maxInFlightChunkBytes <= 0) {
      return;
    }
    bool blocked() =>
        inFlightChunkBytes > 0 &&
        inFlightChunkBytes + chunkBytes > maxInFlightChunkBytes;
    if (!blocked()) {
      return;
    }
    _flowControlPausedTotal++;
    final watch = Stopwatch()..start();
    try {
      while (blocked()) {
        if (_closed) {
          throw const LanHandshakeException('Соединение закрыто');
        }
        control?.throwIfCancelled();
        if (backpressureTimeout > Duration.zero &&
            watch.elapsed >= backpressureTimeout) {
          throw FileTransferException(
            'Таймаут отправки: окно подтверждений переполнено '
            '($inFlightChunkBytes байт в пути при окне '
            '$maxInFlightChunkBytes)',
          );
        }
        final waiter = Completer<void>();
        _flowWaiters.add(waiter);
        Timer? timer;
        if (backpressureTimeout > Duration.zero) {
          final remaining = backpressureTimeout - watch.elapsed;
          timer = Timer(
            remaining > Duration.zero ? remaining : Duration.zero,
            () {
              if (!waiter.isCompleted) {
                waiter.complete();
              }
            },
          );
        }
        try {
          await Future.any<void>(<Future<void>>[
            waiter.future,
            _doneCompleter.future,
            if (control != null) control.whenCancelled,
          ]);
        } finally {
          timer?.cancel();
          _flowWaiters.remove(waiter);
        }
        if (_closed) {
          throw const LanHandshakeException('Соединение закрыто');
        }
        control?.throwIfCancelled();
        if (backpressureTimeout > Duration.zero &&
            watch.elapsed >= backpressureTimeout &&
            blocked()) {
          throw FileTransferException(
            'Таймаут отправки: окно подтверждений переполнено '
            '($inFlightChunkBytes байт в пути при окне '
            '$maxInFlightChunkBytes)',
          );
        }
      }
    } finally {
      _flowControlResumedTotal++;
    }
  }

  void _wakeFlowWaiters() {
    final waiters = List<Completer<void>>.from(_flowWaiters);
    _flowWaiters.clear();
    for (final waiter in waiters) {
      if (!waiter.isCompleted) {
        waiter.complete();
      }
    }
  }

  /// Подтверждает получателю обработку [bytes] байт чанка (flow-control v2).
  ///
  /// Вызывается приёмниками файлов после успешной записи/распаковки чанка;
  /// кумулятивный счётчик отправляется одним зашифрованным control-кадром.
  Future<void> acknowledgeChunkFrame(int bytes) async {
    if (!_flowControlNegotiated || bytes <= 0 || _closed) {
      return;
    }
    _receivedChunkBytes += bytes;
    try {
      await _sendEncryptedControl(<String, dynamic>{
        'chunk_ack': _receivedChunkBytes,
      });
    } catch (_) {
      // Соединение закрылось во время отправки подтверждения.
    }
  }

  /// Ждёт, пока объём исходящего буфера сокета опустится до допустимого.
  ///
  /// Пока данных в буфере больше [maxBufferedBytes], кадр не шифруется и не
  /// добавляется в sink. Во время ожидания проверяются отмена передачи,
  /// закрытие соединения и таймаут [backpressureTimeout].
  Future<void> _waitForSendBuffer(TransferCancelSignal? control) async {
    final provider = _bufferedAmountProvider;
    if (provider == null || maxBufferedBytes <= 0) {
      return;
    }
    int current() {
      try {
        final value = provider();
        return value > 0 ? value : 0;
      } catch (_) {
        return 0;
      }
    }

    if (current() <= maxBufferedBytes) {
      return;
    }
    final watch = Stopwatch()..start();
    final poll = backpressurePollInterval > Duration.zero
        ? backpressurePollInterval
        : const Duration(milliseconds: 10);
    while (current() > maxBufferedBytes) {
      if (_closed) {
        throw const LanHandshakeException('Соединение закрыто');
      }
      control?.throwIfCancelled();
      if (backpressureTimeout > Duration.zero &&
          watch.elapsed >= backpressureTimeout) {
        throw FileTransferException(
          'Таймаут отправки: буфер сокета переполнен '
          '(${current()} байт при пороге $maxBufferedBytes)',
        );
      }
      await Future.any<void>(<Future<void>>[
        Future<void>.delayed(poll),
        _doneCompleter.future,
        if (control != null) control.whenCancelled,
      ]);
    }
    if (_closed) {
      throw const LanHandshakeException('Соединение закрыто');
    }
    control?.throwIfCancelled();
  }

  /// Шифрует и отправляет чанк файла (с учётом Token Bucket лимита и
  /// backpressure исходящего буфера сокета).
  Future<void> sendChunkFrame(
    Map<String, dynamic> header,
    List<int> data, {
    TransferCancelSignal? control,
  }) async {
    if (!_handshakeCompleter.isCompleted) {
      await handshakeFuture;
    }
    final key = _sessionKey;
    if (key == null || _closed) {
      throw const LanHandshakeException('Соединение закрыто');
    }
    await _waitForChunkWindow(data.length, control);
    if (_closed) {
      throw const LanHandshakeException('Соединение закрыто');
    }
    control?.throwIfCancelled();
    final limiter = _bandwidthLimiter;
    if (limiter != null) {
      await limiter.consume(data.length + 128);
    }
    final plaintext = LanSyncProtocol.encodeChunkFrame(header, data);
    final envelope = await _crypto.encryptBytes(plaintext, key);
    if (_closed) {
      throw const LanHandshakeException('Соединение закрыто');
    }
    await _waitForSendBuffer(control);
    if (_closed) {
      throw const LanHandshakeException('Соединение закрыто');
    }
    control?.throwIfCancelled();
    _channel.sink.add(envelope);
    if (_flowControlNegotiated) {
      _sentChunkBytes += data.length;
    }
  }

  /// Закрывает соединение и освобождает ресурсы.
  Future<void> close({String? reason}) async {
    _shutdown(error: LanHandshakeException(reason ?? 'Соединение закрыто'));
    await _closeSink();
  }

  void _shutdown({Object? error}) {
    if (_closed) {
      return;
    }
    _closed = true;
    _handshakeTimer?.cancel();
    _handshakeTimer = null;
    _wakeFlowWaiters();
    final failure = error ?? const LanHandshakeException('Соединение закрыто');
    if (!_handshakeCompleter.isCompleted) {
      _handshakeCompleter.completeError(failure);
    }
    final pending = _pending.values.toList();
    _pending.clear();
    for (final completer in pending) {
      if (!completer.isCompleted) {
        completer.completeError(failure);
      }
    }
    if (!_notificationsController.isClosed) {
      unawaited(_notificationsController.close());
    }
    if (!_incomingChunksController.isClosed) {
      unawaited(_incomingChunksController.close());
    }
    if (!_doneCompleter.isCompleted) {
      _doneCompleter.complete();
    }
  }
}
