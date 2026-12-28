/// QR/PIN-сопряжение устройств с взаимной проверкой подписи (challenge-response).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:network_info_plus/network_info_plus.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../../core/crypto/crypto_service.dart';
import '../../core/database/app_database.dart';
import '../transport/protocol.dart';

/// Ошибка сопряжения.
class PairingException implements Exception {
  const PairingException(this.message);

  final String message;

  @override
  String toString() => 'PairingException($message)';
}

/// Временное предложение сопряжения на ПК (QR + 6-значный код, срок 2 минуты).
class PairingOffer {
  const PairingOffer({
    required this.token,
    required this.code,
    required this.ip,
    required this.port,
    required this.deviceId,
    required this.name,
    required this.platform,
    required this.publicKey,
    required this.x25519PublicKey,
    required this.createdAt,
    required this.expiresAt,
  });

  final String token;
  final String code;
  final String ip;
  final int port;
  final String deviceId;
  final String name;
  final String platform;

  /// Публичный ключ Ed25519 (base64).
  final String publicKey;

  /// Публичный ключ X25519 (base64).
  final String x25519PublicKey;
  final DateTime createdAt;
  final DateTime expiresAt;

  bool isExpiredAt(DateTime now) => !expiresAt.isAfter(now);

  Duration remainingAt(DateTime now) {
    final diff = expiresAt.difference(now);
    return diff.isNegative ? Duration.zero : diff;
  }

  Map<String, dynamic> toQrPayload() => <String, dynamic>{
    'v': LanSyncProtocol.version,
    'type': LanSyncProtocol.pairQrType,
    'token': token,
    'code': code,
    'ip': ip,
    'port': port,
    'deviceId': deviceId,
    'name': name,
    'platform': platform,
    'publicKey': publicKey,
    'x25519PublicKey': x25519PublicKey,
    'expiresAt': expiresAt.toUtc().millisecondsSinceEpoch,
  };

  String get qrData => jsonEncode(toQrPayload());

  factory PairingOffer.fromQrPayload(String raw) {
    try {
      final decoded = jsonDecode(raw.trim());
      if (decoded is! Map) {
        throw const PairingException('QR-код не содержит JSON-объект');
      }
      final map = Map<String, dynamic>.from(decoded);
      if (map['type'] != LanSyncProtocol.pairQrType) {
        throw const PairingException('Это не QR-код сопряжения LAN Sync');
      }
      final expiresRaw = map['expiresAt'];
      final expiresAt = expiresRaw is int
          ? DateTime.fromMillisecondsSinceEpoch(expiresRaw, isUtc: true)
          : DateTime.parse('${map['expiresAt']}');
      final port = (map['port'] as num?)?.toInt() ?? LanSyncProtocol.port;
      final offer = PairingOffer(
        token: _qrString(map, 'token'),
        code: _qrString(map, 'code'),
        ip: _qrString(map, 'ip'),
        port: port,
        deviceId: _qrString(map, 'deviceId'),
        name: _qrString(map, 'name'),
        platform: _qrString(map, 'platform'),
        publicKey: _qrString(map, 'publicKey'),
        x25519PublicKey: _qrString(map, 'x25519PublicKey'),
        createdAt: DateTime.now().toUtc(),
        expiresAt: expiresAt,
      );
      if (offer.code.length != 6 || int.tryParse(offer.code) == null) {
        throw const PairingException('Некорректный 6-значный код в QR');
      }
      return offer;
    } on PairingException {
      rethrow;
    } catch (error) {
      throw PairingException('Не удалось разобрать QR-код: $error');
    }
  }

  static String _qrString(Map<String, dynamic> map, String key) {
    final value = map[key];
    if (value is! String || value.isEmpty) {
      throw PairingException('В QR-коде отсутствует поле $key');
    }
    return value;
  }
}

/// Результат успешного сопряжения.
class PairingResult {
  const PairingResult({
    required this.deviceId,
    required this.name,
    required this.platform,
    required this.publicKey,
    required this.ip,
    required this.port,
  });

  final String deviceId;
  final String name;
  final String platform;
  final String publicKey;
  final String ip;
  final int port;
}

/// Сервис сопряжения: генерация предложения на ПК, обработка `/pair` на сервере
/// и подключение со стороны смартфона по QR или 6-значному коду.
class PairingService {
  PairingService({
    required AppDatabase db,
    required CryptoService crypto,
    required String localName,
    required String localPlatform,
    this.port = LanSyncProtocol.port,
    Future<String?> Function()? localIpResolver,
    DateTime Function()? clock,
    Random? random,
  }) : _db = db,
       _crypto = crypto,
       _localName = localName,
       _localPlatform = localPlatform,
       _localIpResolver = localIpResolver,
       _clock = clock ?? DateTime.now,
       _random = random ?? Random.secure();

  final AppDatabase _db;
  final CryptoService _crypto;
  final String _localName;
  final String _localPlatform;
  final int port;
  final Future<String?> Function()? _localIpResolver;
  final DateTime Function() _clock;
  final Random _random;

  final Map<String, PairingOffer> _offers = <String, PairingOffer>{};

  /// Активные (неистёкшие) предложения сопряжения.
  List<PairingOffer> get activeOffers {
    _pruneExpired();
    return _offers.values.toList(growable: false);
  }

  /// Последнее активное предложение (для отображения QR на ПК).
  PairingOffer? get currentOffer {
    _pruneExpired();
    final offers = _offers.values.toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return offers.isEmpty ? null : offers.first;
  }

  void _pruneExpired() {
    final now = _clock();
    _offers.removeWhere((_, offer) => offer.isExpiredAt(now));
  }

  /// Резервный 6-значный код текущего предложения.
  String? get fallbackCode => currentOffer?.code;

  /// Создаёт новое предложение сопряжения на ПК (QR + 6-значный код, 2 минуты).
  Future<PairingOffer> createOffer({
    String? ipOverride,
    String? fixedCode,
  }) async {
    final identity = await _crypto.loadOrCreateIdentity();
    final ip = ipOverride ?? await _resolveLocalIp();
    final code = fixedCode ?? (100000 + _random.nextInt(900000)).toString();
    final token = _crypto.randomHex(16);
    final now = _clock();
    final offer = PairingOffer(
      token: token,
      code: code,
      ip: ip,
      port: port,
      deviceId: identity.deviceId,
      name: _localName,
      platform: _localPlatform,
      publicKey: identity.ed25519PublicKeyBase64,
      x25519PublicKey: identity.x25519PublicKeyBase64,
      createdAt: now,
      expiresAt: now.add(LanSyncProtocol.pairingOfferTtl),
    );
    _offers[token] = offer;
    return offer;
  }

  /// Отменяет все активные предложения.
  void clearOffers() => _offers.clear();

  Future<String> _resolveLocalIp() async {
    if (_localIpResolver != null) {
      try {
        final provided = await _localIpResolver();
        if (provided != null && provided.isNotEmpty) {
          return provided;
        }
      } catch (_) {
        // Переходим к автоматическому определению.
      }
    }
    try {
      final wifiIp = await NetworkInfo().getWifiIP();
      if (wifiIp != null && wifiIp.isNotEmpty) {
        return wifiIp;
      }
    } catch (_) {
      // network_info_plus может быть недоступен (например, на ПК без Wi-Fi).
    }
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final interface in interfaces) {
        for (final address in interface.addresses) {
          final ip = address.address;
          if (ip.startsWith('169.254.') || ip.startsWith('127.')) {
            continue;
          }
          return ip;
        }
      }
    } catch (_) {
      // Остаётся loopback.
    }
    return '127.0.0.1';
  }

  // ---------------------------------------------------------------------------
  // Серверная сторона: обработка WebSocket-канала /pair
  // ---------------------------------------------------------------------------

  /// Обрабатывает входящее подключение к `/pair` (вызывается TransportServer).
  Future<void> handlePairChannel(WebSocketChannel channel) async {
    StreamIterator<dynamic>? iterator;
    try {
      iterator = StreamIterator<dynamic>(
        channel.stream.timeout(const Duration(seconds: 30)),
      );
      if (!await iterator.moveNext()) {
        return;
      }
      final firstRaw = iterator.current;
      if (firstRaw is! String) {
        await _sendPairError(channel, 'Ожидался текстовый JSON-кадр');
        return;
      }
      final decoded = jsonDecode(firstRaw);
      if (decoded is! Map) {
        await _sendPairError(channel, 'Некорректный JSON');
        return;
      }
      final request = Map<String, dynamic>.from(decoded);
      if (request['type'] != 'pair_request') {
        await _sendPairError(channel, 'Ожидался pair_request');
        return;
      }
      if ((request['v'] as num?)?.toInt() != LanSyncProtocol.version) {
        await _sendPairError(channel, 'Неподдерживаемая версия протокола');
        return;
      }

      final tokenRaw = request['token'];
      final token = tokenRaw is String && tokenRaw.isNotEmpty ? tokenRaw : null;
      final code = _reqString(request, 'code');
      final clientDeviceId = _reqString(request, 'deviceId');
      final clientName = _reqString(request, 'name');
      final clientPlatform = _reqString(request, 'platform');
      final clientEdB64 = _reqString(request, 'ed25519PublicKey');
      final clientXB64 = _reqString(request, 'x25519PublicKey');
      final clientNonceB64 = _reqString(request, 'nonce');
      final clientSigB64 = _reqString(request, 'sig');

      _pruneExpired();
      PairingOffer? offer;
      if (token != null) {
        offer = _offers[token];
      }
      if (offer == null) {
        for (final candidate in _offers.values) {
          if (candidate.code == code) {
            offer = candidate;
            break;
          }
        }
      }
      if (offer == null) {
        await _sendPairError(
          channel,
          'Код сопряжения не найден или уже использован',
        );
        return;
      }
      final now = _clock();
      if (offer.isExpiredAt(now)) {
        _offers.remove(offer.token);
        await _sendPairError(
          channel,
          'Срок действия кода истёк (2 минуты). Создайте новый QR на ПК.',
        );
        return;
      }
      if (request['code'] != offer.code) {
        await _sendPairError(channel, 'Неверный 6-значный код');
        return;
      }
      final tokenOrCode = token ?? code;

      final Uint8List clientEd;
      final Uint8List clientSig;
      try {
        clientEd = _decodeB64(clientEdB64, 32, 'ed25519PublicKey');
        _decodeB64(clientXB64, 32, 'x25519PublicKey');
        _decodeB64(clientNonceB64, 16, 'nonce');
        clientSig = _decodeB64(clientSigB64, 64, 'sig');
      } on PairingException catch (error) {
        await _sendPairError(channel, error.message);
        return;
      }
      final localIdentity = await _crypto.loadOrCreateIdentity();
      if (clientDeviceId == localIdentity.deviceId) {
        await _sendPairError(
          channel,
          'Нельзя сопрячь устройство с самим собой',
        );
        return;
      }
      if (CryptoService.deviceIdFromPublicKey(clientEd) != clientDeviceId) {
        await _sendPairError(
          channel,
          'deviceId не соответствует публичному ключу',
        );
        return;
      }
      final requestSign = LanSyncProtocol.pairRequestSignBytes(
        tokenOrCode: tokenOrCode,
        deviceId: clientDeviceId,
        name: clientName,
        platform: clientPlatform,
        ed25519PublicKeyBase64: clientEdB64,
        x25519PublicKeyBase64: clientXB64,
        nonceBase64: clientNonceB64,
      );
      final requestValid = await _crypto.verifySignature(
        message: requestSign,
        signature: clientSig,
        publicKey: clientEd,
      );
      if (!requestValid) {
        await _sendPairError(channel, 'Неверная подпись запроса сопряжения');
        return;
      }

      // Ответ-вызов: подписываем clientNonce + собственные данные.
      final serverNonce = _crypto.randomBytes(16);
      final serverNonceB64 = base64Encode(serverNonce);
      final responseSign = LanSyncProtocol.pairResponseSignBytes(
        clientNonceBase64: clientNonceB64,
        token: offer.token,
        deviceId: localIdentity.deviceId,
        name: _localName,
        platform: _localPlatform,
        ed25519PublicKeyBase64: localIdentity.ed25519PublicKeyBase64,
        x25519PublicKeyBase64: localIdentity.x25519PublicKeyBase64,
        serverNonceBase64: serverNonceB64,
      );
      final responseSignature = await _crypto.sign(responseSign);
      channel.sink.add(
        jsonEncode(<String, dynamic>{
          'type': 'pair_challenge',
          'v': LanSyncProtocol.version,
          'accepted': true,
          'token': offer.token,
          'code': offer.code,
          'deviceId': localIdentity.deviceId,
          'name': _localName,
          'platform': _localPlatform,
          'ed25519PublicKey': localIdentity.ed25519PublicKeyBase64,
          'x25519PublicKey': localIdentity.x25519PublicKeyBase64,
          'nonce': serverNonceB64,
          'sig': base64Encode(responseSignature),
        }),
      );

      if (!await iterator.moveNext()) {
        return;
      }
      final confirmRaw = iterator.current;
      if (confirmRaw is! String) {
        await _sendPairError(channel, 'Ожидался pair_confirm');
        return;
      }
      final confirmDecoded = jsonDecode(confirmRaw);
      if (confirmDecoded is! Map || confirmDecoded['type'] != 'pair_confirm') {
        await _sendPairError(channel, 'Ожидался pair_confirm');
        return;
      }
      final confirmSigB64 = _reqString(
        Map<String, dynamic>.from(confirmDecoded),
        'sig',
      );
      final Uint8List confirmSig;
      try {
        confirmSig = _decodeB64(confirmSigB64, 64, 'sig');
      } on PairingException catch (error) {
        await _sendPairError(channel, error.message);
        return;
      }
      final confirmSign = LanSyncProtocol.pairConfirmSignBytes(
        serverNonceBase64: serverNonceB64,
        clientDeviceId: clientDeviceId,
        token: offer.token,
      );
      final confirmValid = await _crypto.verifySignature(
        message: confirmSign,
        signature: confirmSig,
        publicKey: clientEd,
      );
      if (!confirmValid) {
        await _sendPairError(channel, 'Неверное подтверждение сопряжения');
        return;
      }

      // Успех: сохраняем телефон в PairedDevices на ПК и тратим предложение.
      await _db.upsertPairedDevice(
        name: clientName,
        platform: clientPlatform,
        publicKey: clientEdB64,
        x25519PublicKey: _reqString(request, 'x25519PublicKey'),
        lastIp: '',
        port: LanSyncProtocol.port,
        pairedAt: now,
      );
      _offers.remove(offer.token);
      channel.sink.add(
        jsonEncode(<String, dynamic>{
          'type': 'pair_ok',
          'v': LanSyncProtocol.version,
          'deviceId': localIdentity.deviceId,
          'name': _localName,
          'platform': _localPlatform,
        }),
      );
      // Важно: даём WebSocket-кадру pair_ok уйти до закрытия канала. Раньше
      // finally сразу отменял подписку и закрывал sink — телефон мог не
      // получить подтверждение, хотя устройство на ПК уже сохранялось.
      await Future<void>.delayed(const Duration(milliseconds: 120));
      try {
        await channel.sink.close();
      } catch (_) {}
    } catch (error) {
      try {
        await _sendPairError(channel, 'Ошибка сопряжения: $error');
      } catch (_) {
        // Канал уже закрыт.
      }
    } finally {
      try {
        await channel.sink.close();
      } catch (_) {}
      try {
        await iterator?.cancel();
      } catch (_) {}
    }
  }

  Future<void> _sendPairError(WebSocketChannel channel, String message) async {
    try {
      channel.sink.add(
        jsonEncode(<String, dynamic>{
          'type': 'pair_error',
          'v': LanSyncProtocol.version,
          'reason': message,
        }),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
    } catch (_) {
      // Игнорируем ошибки отправки.
    }
  }

  String _reqString(Map<String, dynamic> map, String key) {
    final value = map[key];
    if (value is! String || value.isEmpty) {
      throw PairingException('Отсутствует поле $key');
    }
    return value;
  }

  Uint8List _decodeB64(String value, int expectedLength, String field) {
    try {
      final bytes = base64Decode(value);
      if (bytes.length != expectedLength) {
        throw PairingException('Неверная длина поля $field');
      }
      return Uint8List.fromList(bytes);
    } on FormatException {
      throw PairingException('Некорректный base64 в поле $field');
    }
  }

  // ---------------------------------------------------------------------------
  // Клиентская сторона (смартфон): сканирование QR или ввод 6-значного кода
  // ---------------------------------------------------------------------------

  /// Сопряжение по данным отсканированного QR-кода (со стороны телефона).
  Future<PairingResult> pairWithQr(
    String qrData, {
    String? expectedDeviceId,
  }) async {
    final offer = PairingOffer.fromQrPayload(qrData);
    if (offer.isExpiredAt(_clock())) {
      throw const PairingException(
        'Срок действия QR-кода истёк (2 минуты). Обновите QR на ПК.',
      );
    }
    return _performPairing(
      host: offer.ip,
      port: offer.port,
      token: offer.token,
      code: offer.code,
      expectedDeviceId: expectedDeviceId ?? offer.deviceId,
      expectedPublicKey: offer.publicKey,
    );
  }

  /// Сопряжение по ручному вводу IP, порта и 6-значного кода с экрана ПК.
  Future<PairingResult> pairWithCode({
    required String host,
    required int port,
    required String code,
    String? expectedDeviceId,
  }) async {
    final normalizedCode = code.trim();
    if (normalizedCode.length != 6 || int.tryParse(normalizedCode) == null) {
      throw const PairingException('Код должен состоять из 6 цифр');
    }
    return _performPairing(
      host: host.trim(),
      port: port,
      token: null,
      code: normalizedCode,
      expectedDeviceId: expectedDeviceId,
      expectedPublicKey: null,
    );
  }

  Future<PairingResult> _performPairing({
    required String host,
    required int port,
    required String? token,
    required String code,
    String? expectedDeviceId,
    String? expectedPublicKey,
  }) async {
    final identity = await _crypto.loadOrCreateIdentity();
    final nonce = _crypto.randomBytes(16);
    final nonceB64 = base64Encode(nonce);
    final tokenOrCode = token ?? code;
    final requestSign = LanSyncProtocol.pairRequestSignBytes(
      tokenOrCode: tokenOrCode,
      deviceId: identity.deviceId,
      name: _localName,
      platform: _localPlatform,
      ed25519PublicKeyBase64: identity.ed25519PublicKeyBase64,
      x25519PublicKeyBase64: identity.x25519PublicKeyBase64,
      nonceBase64: nonceB64,
    );
    final requestSignature = await _crypto.sign(requestSign);

    final uri = Uri.parse('ws://$host:$port/${LanSyncProtocol.pairPath}');
    final channel = WebSocketChannel.connect(uri);
    try {
      await channel.ready.timeout(const Duration(seconds: 8));
    } catch (error) {
      throw PairingException(
        'Не удалось подключиться к ПК $host:$port. Проверьте Wi-Fi и брандмауэр: $error',
      );
    }
    final iterator = StreamIterator<dynamic>(
      channel.stream.timeout(const Duration(seconds: 15)),
    );
    try {
      channel.sink.add(
        jsonEncode(<String, dynamic>{
          'type': 'pair_request',
          'v': LanSyncProtocol.version,
          'token': token,
          'code': code,
          'deviceId': identity.deviceId,
          'name': _localName,
          'platform': _localPlatform,
          'ed25519PublicKey': identity.ed25519PublicKeyBase64,
          'x25519PublicKey': identity.x25519PublicKeyBase64,
          'nonce': nonceB64,
          'sig': base64Encode(requestSignature),
        }),
      );
      if (!await iterator.moveNext()) {
        throw const PairingException(
          'ПК закрыл соединение во время сопряжения',
        );
      }
      final responseRaw = iterator.current;
      if (responseRaw is! String) {
        throw const PairingException('Некорректный ответ сервера');
      }
      final response = Map<String, dynamic>.from(
        jsonDecode(responseRaw) as Map,
      );
      if (response['type'] == 'pair_error') {
        throw PairingException(
          '${response['reason'] ?? 'ПК отклонил сопряжение'}',
        );
      }
      if (response['type'] != 'pair_challenge') {
        final responseType = response['type'];
        throw PairingException('Неожиданный ответ сервера: $responseType');
      }
      final serverDeviceId = _reqString(response, 'deviceId');
      final serverName = _reqString(response, 'name');
      final serverPlatform = _reqString(response, 'platform');
      final serverEdB64 = _reqString(response, 'ed25519PublicKey');
      final serverXB64 = _reqString(response, 'x25519PublicKey');
      final serverNonceB64 = _reqString(response, 'nonce');
      final serverSigB64 = _reqString(response, 'sig');
      final responseToken = _reqString(response, 'token');
      final responseCode = _reqString(response, 'code');
      if (response['accepted'] != true) {
        throw const PairingException('ПК не принял запрос сопряжения');
      }
      if (token != null && responseToken != token) {
        throw const PairingException(
          'Токен сопряжения не совпадает с QR-кодом',
        );
      }
      if (responseCode != code) {
        throw const PairingException('Код сопряжения не совпадает');
      }
      final Uint8List serverEd;
      final Uint8List serverSig;
      try {
        serverEd = _decodeB64(serverEdB64, 32, 'ed25519PublicKey');
        _decodeB64(serverXB64, 32, 'x25519PublicKey');
        _decodeB64(serverNonceB64, 16, 'nonce');
        serverSig = _decodeB64(serverSigB64, 64, 'sig');
      } on PairingException {
        rethrow;
      }
      if (CryptoService.deviceIdFromPublicKey(serverEd) != serverDeviceId) {
        throw const PairingException(
          'Идентификатор ПК не соответствует его публичному ключу',
        );
      }
      if (expectedDeviceId != null && serverDeviceId != expectedDeviceId) {
        throw const PairingException(
          'DeviceId ПК не совпадает с ожидаемым (возможна подмена)',
        );
      }
      if (expectedPublicKey != null && expectedPublicKey != serverEdB64) {
        throw const PairingException(
          'Публичный ключ ПК не совпадает с ключом из QR-кода',
        );
      }
      final responseSign = LanSyncProtocol.pairResponseSignBytes(
        clientNonceBase64: nonceB64,
        token: responseToken,
        deviceId: serverDeviceId,
        name: serverName,
        platform: serverPlatform,
        ed25519PublicKeyBase64: serverEdB64,
        x25519PublicKeyBase64: serverXB64,
        serverNonceBase64: serverNonceB64,
      );
      final responseValid = await _crypto.verifySignature(
        message: responseSign,
        signature: serverSig,
        publicKey: serverEd,
      );
      if (!responseValid) {
        throw const PairingException('Неверная подпись ПК в ответе сопряжения');
      }

      // Подтверждаем владение ключом: подпись serverNonce нашим Ed25519.
      final confirmSign = LanSyncProtocol.pairConfirmSignBytes(
        serverNonceBase64: serverNonceB64,
        clientDeviceId: identity.deviceId,
        token: responseToken,
      );
      final confirmSignature = await _crypto.sign(confirmSign);
      channel.sink.add(
        jsonEncode(<String, dynamic>{
          'type': 'pair_confirm',
          'v': LanSyncProtocol.version,
          'sig': base64Encode(confirmSignature),
        }),
      );

      if (!await iterator.moveNext()) {
        throw const PairingException('ПК не подтвердил сопряжение');
      }
      final okRaw = iterator.current;
      if (okRaw is! String) {
        throw const PairingException('Некорректное подтверждение сервера');
      }
      final ok = Map<String, dynamic>.from(jsonDecode(okRaw) as Map);
      if (ok['type'] == 'pair_error') {
        throw PairingException('${ok['reason'] ?? 'ПК отклонил сопряжение'}');
      }
      if (ok['type'] != 'pair_ok') {
        throw PairingException('Неожиданный ответ сервера: ${ok['type']}');
      }

      // TOFU: сохраняем публичный ключ ПК в PairedDevices.
      await _db.upsertPairedDevice(
        name: serverName,
        platform: serverPlatform,
        publicKey: serverEdB64,
        x25519PublicKey: serverXB64,
        lastIp: host,
        port: port,
        pairedAt: _clock(),
      );
      return PairingResult(
        deviceId: serverDeviceId,
        name: serverName,
        platform: serverPlatform,
        publicKey: serverEdB64,
        ip: host,
        port: port,
      );
    } on PairingException {
      rethrow;
    } on TimeoutException {
      throw const PairingException('Истекло время ожидания ответа ПК');
    } catch (error) {
      throw PairingException('Ошибка сопряжения: $error');
    } finally {
      try {
        await iterator.cancel();
      } catch (_) {}
      try {
        await channel.sink.close();
      } catch (_) {}
    }
  }
}
