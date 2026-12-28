/// Короткоживущие токены доступа к облачному relay (Ed25519).
///
/// Токен состоит из двух base64url-сегментов без паддинга:
/// `base64url(канонический JSON).base64url(подпись Ed25519)`.
/// Канонический JSON содержит поля `exp`, `iat`, `jti`, `nonce`, `peer`,
/// `room`, `self`, `v` в фиксированном (алфавитном) порядке и подписывается
/// ключом устройства через [CryptoService.sign]. Проверка включает подпись,
/// срок действия, привязку к комнате `sorted(self, peer)` и список отзыва
/// `jti`/deviceId.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../../core/crypto/crypto_service.dart';

/// Код ошибки проверки облачного токена.
class CloudTokenException implements Exception {
  const CloudTokenException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => 'CloudTokenException($code): $message';
}

/// Коды ошибок облачного токена.
class CloudTokenError {
  static const String malformed = 'malformed';
  static const String unsupportedVersion = 'unsupported_version';
  static const String badSignature = 'bad_signature';
  static const String expired = 'expired';
  static const String notYetValid = 'not_yet_valid';
  static const String roomMismatch = 'room_mismatch';
  static const String selfMismatch = 'self_mismatch';
  static const String peerMismatch = 'peer_mismatch';
  static const String revoked = 'revoked';
  static const String invalidKey = 'invalid_key';
}

/// Список отозванных токенов (jti) и устройств (deviceId) в памяти.
class CloudTokenRevocationStore {
  final Set<String> _revokedJti = <String>{};
  final Set<String> _revokedDevices = <String>{};

  /// Отозванные идентификаторы токенов.
  Set<String> get revokedJti => Set<String>.unmodifiable(_revokedJti);

  /// Отозванные идентификаторы устройств.
  Set<String> get revokedDevices => Set<String>.unmodifiable(_revokedDevices);

  void revokeJti(String jti) {
    final normalized = jti.trim();
    if (normalized.isNotEmpty) {
      _revokedJti.add(normalized);
    }
  }

  void revokeDevice(String deviceId) {
    final normalized = deviceId.trim();
    if (normalized.isNotEmpty) {
      _revokedDevices.add(normalized);
    }
  }

  bool isRevoked({required String jti, required String deviceId}) {
    return _revokedJti.contains(jti) || _revokedDevices.contains(deviceId);
  }

  void clear() {
    _revokedJti.clear();
    _revokedDevices.clear();
  }
}

/// Внешний провайдер отзыва (например, поверх хранилища приложения).
typedef CloudTokenRevocationProvider = bool Function(
  String jti,
  String deviceId,
);

/// Полезная нагрузка облачного токена.
class CloudTokenClaims {
  const CloudTokenClaims({
    required this.version,
    required this.selfDeviceId,
    required this.peerDeviceId,
    required this.room,
    required this.issuedAtSeconds,
    required this.expiresAtSeconds,
    required this.nonce,
    required this.jti,
  });

  final int version;
  final String selfDeviceId;
  final String peerDeviceId;
  final String room;
  final int issuedAtSeconds;
  final int expiresAtSeconds;
  final String nonce;
  final String jti;

  DateTime get issuedAt =>
      DateTime.fromMillisecondsSinceEpoch(issuedAtSeconds * 1000, isUtc: true);

  DateTime get expiresAt =>
      DateTime.fromMillisecondsSinceEpoch(expiresAtSeconds * 1000, isUtc: true);

  bool isExpiredAt(DateTime now) {
    return now.toUtc().millisecondsSinceEpoch >= expiresAtSeconds * 1000;
  }

  /// Каноническое JSON-представление (фиксированный порядок ключей).
  String canonicalJson() {
    return jsonEncode(<String, dynamic>{
      'exp': expiresAtSeconds,
      'iat': issuedAtSeconds,
      'jti': jti,
      'nonce': nonce,
      'peer': peerDeviceId,
      'room': room,
      'self': selfDeviceId,
      'v': version,
    });
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'v': version,
    'self': selfDeviceId,
    'peer': peerDeviceId,
    'room': room,
    'iat': issuedAtSeconds,
    'exp': expiresAtSeconds,
    'nonce': nonce,
    'jti': jti,
  };
}

/// Подписанный облачный токен доступа.
class CloudAccessToken {
  const CloudAccessToken({
    required this.claims,
    required this.signature,
    required this.token,
  });

  static const int version = 1;
  static const Duration defaultTtl = Duration(minutes: 5);
  static const Duration defaultMaxClockSkew = Duration(minutes: 5);

  final CloudTokenClaims claims;
  final Uint8List signature;

  /// Готовая строка токена для query-параметра `token` или заголовка.
  final String token;
  String get raw => token;

  /// Канонический ключ комнаты `sorted(self, peer).join('|')`.
  static String roomKeyFor(String self, String peer) {
    return (<String>[self.trim(), peer.trim()]..sort()).join('|');
  }

  /// Выпускает и подписывает токен ключом устройства.
  static Future<CloudAccessToken> issue({
    required CryptoService crypto,
    required String selfDeviceId,
    required String peerDeviceId,
    String? room,
    Duration ttl = defaultTtl,
    String? nonce,
    String? jti,
    DateTime Function()? clock,
  }) async {
    final self = selfDeviceId.trim();
    final peer = peerDeviceId.trim();
    if (self.isEmpty || peer.isEmpty) {
      throw const CloudTokenException(
        CloudTokenError.malformed,
        'self и peer обязательны для облачного токена',
      );
    }
    if (self == peer) {
      throw const CloudTokenException(
        CloudTokenError.malformed,
        'self и peer не должны совпадать',
      );
    }
    if (ttl.inSeconds <= 0) {
      throw ArgumentError.value(ttl, 'ttl', 'должен быть положительным');
    }
    final expectedRoom = roomKeyFor(self, peer);
    final roomValue = (room ?? expectedRoom).trim();
    if (roomValue != expectedRoom) {
      throw ArgumentError.value(
        room,
        'room',
        'комната должна совпадать с sorted(self, peer)',
      );
    }
    final now = (clock?.call() ?? DateTime.now()).toUtc();
    final iat = now.millisecondsSinceEpoch ~/ 1000;
    final exp = iat + ttl.inSeconds;
    final claims = CloudTokenClaims(
      version: version,
      selfDeviceId: self,
      peerDeviceId: peer,
      room: roomValue,
      issuedAtSeconds: iat,
      expiresAtSeconds: exp,
      nonce: (nonce ?? crypto.randomHex(16)).trim(),
      jti: (jti ?? crypto.randomHex(16)).trim(),
    );
    if (claims.nonce.isEmpty || claims.jti.isEmpty) {
      throw const CloudTokenException(
        CloudTokenError.malformed,
        'nonce и jti не должны быть пустыми',
      );
    }
    final canonicalBytes = utf8.encode(claims.canonicalJson());
    final signature = Uint8List.fromList(await crypto.sign(canonicalBytes));
    if (signature.length != 64) {
      throw const CloudTokenException(
        CloudTokenError.badSignature,
        'Ed25519-подпись должна быть 64 байта',
      );
    }
    final payloadSegment = _base64UrlEncode(canonicalBytes);
    final signatureSegment = _base64UrlEncode(signature);
    return CloudAccessToken(
      claims: claims,
      signature: signature,
      token: '$payloadSegment.$signatureSegment',
    );
  }

  /// Проверяет токен: формат, каноничность, подпись, срок, привязку и отзыв.
  static Future<CloudAccessToken> verify({
    required String token,
    required CryptoService crypto,
    required List<int> publicKey,
    String? expectedSelf,
    String? expectedPeer,
    String? expectedRoom,
    DateTime Function()? clock,
    CloudTokenRevocationStore? revocation,
    CloudTokenRevocationProvider? revocationProvider,
    Duration maxFutureSkew = defaultMaxClockSkew,
  }) async {
    if (publicKey.length != 32) {
      throw const CloudTokenException(
        CloudTokenError.invalidKey,
        'Публичный ключ Ed25519 должен быть 32 байта',
      );
    }
    final parts = token.trim().split('.');
    if (parts.length != 2 || parts[0].isEmpty || parts[1].isEmpty) {
      throw const CloudTokenException(
        CloudTokenError.malformed,
        'Токен должен состоять из payload.signature',
      );
    }
    final Uint8List payloadBytes;
    final Uint8List signatureBytes;
    try {
      payloadBytes = _base64UrlDecode(parts[0]);
      signatureBytes = _base64UrlDecode(parts[1]);
    } catch (_) {
      throw const CloudTokenException(
        CloudTokenError.malformed,
        'Некорректное base64url-кодирование токена',
      );
    }
    if (signatureBytes.length != 64) {
      throw const CloudTokenException(
        CloudTokenError.malformed,
        'Подпись токена должна быть 64 байта',
      );
    }
    final Map<String, dynamic> payload;
    try {
      final decoded = jsonDecode(utf8.decode(payloadBytes));
      if (decoded is! Map) {
        throw const FormatException('payload не объект');
      }
      payload = Map<String, dynamic>.from(decoded);
    } catch (_) {
      throw const CloudTokenException(
        CloudTokenError.malformed,
        'Полезная нагрузка токена не является JSON-объектом',
      );
    }
    const allowedKeys = <String>{
      'v',
      'self',
      'peer',
      'room',
      'iat',
      'exp',
      'nonce',
      'jti',
    };
    if (payload.keys.any((key) => !allowedKeys.contains(key)) ||
        payload.length != allowedKeys.length) {
      throw const CloudTokenException(
        CloudTokenError.malformed,
        'Токен содержит неизвестные или отсутствующие поля',
      );
    }
    final v = payload['v'];
    final iat = payload['iat'];
    final exp = payload['exp'];
    if (v is! int || iat is! int || exp is! int) {
      throw const CloudTokenException(
        CloudTokenError.malformed,
        'Поля v/iat/exp должны быть целыми числами',
      );
    }
    if (v != version) {
      throw CloudTokenException(
        CloudTokenError.unsupportedVersion,
        'Неподдерживаемая версия токена: $v',
      );
    }
    String stringField(String key) {
      final value = payload[key];
      if (value is! String || value.trim().isEmpty) {
        throw CloudTokenException(
          CloudTokenError.malformed,
          'Поле $key должно быть непустой строкой',
        );
      }
      return value.trim();
    }

    final CloudTokenClaims claims;
    try {
      claims = CloudTokenClaims(
        version: v,
        selfDeviceId: stringField('self'),
        peerDeviceId: stringField('peer'),
        room: stringField('room'),
        issuedAtSeconds: iat,
        expiresAtSeconds: exp,
        nonce: stringField('nonce'),
        jti: stringField('jti'),
      );
    } on CloudTokenException {
      rethrow;
    } catch (_) {
      throw const CloudTokenException(
        CloudTokenError.malformed,
        'Некорректные поля токена',
      );
    }
    if (claims.expiresAtSeconds <= claims.issuedAtSeconds) {
      throw const CloudTokenException(
        CloudTokenError.malformed,
        'exp должен быть больше iat',
      );
    }
    final canonicalBytes = utf8.encode(claims.canonicalJson());
    if (!_bytesEqual(canonicalBytes, payloadBytes)) {
      throw const CloudTokenException(
        CloudTokenError.malformed,
        'Полезная нагрузка токена не в каноническом виде',
      );
    }
    final signatureValid = await crypto.verifySignature(
      message: canonicalBytes,
      signature: signatureBytes,
      publicKey: publicKey,
    );
    if (!signatureValid) {
      throw const CloudTokenException(
        CloudTokenError.badSignature,
        'Неверная подпись облачного токена',
      );
    }
    final now = (clock?.call() ?? DateTime.now()).toUtc();
    final nowMs = now.millisecondsSinceEpoch;
    if (nowMs >= claims.expiresAtSeconds * 1000) {
      throw const CloudTokenException(
        CloudTokenError.expired,
        'Срок действия облачного токена истёк',
      );
    }
    if (claims.issuedAtSeconds * 1000 > nowMs + maxFutureSkew.inMilliseconds) {
      throw const CloudTokenException(
        CloudTokenError.notYetValid,
        'Облачный токен выпущен в будущем',
      );
    }
    final self = expectedSelf?.trim();
    final peer = expectedPeer?.trim();
    if (self != null && self.isNotEmpty && claims.selfDeviceId != self) {
      throw const CloudTokenException(
        CloudTokenError.selfMismatch,
        'Токен выписан на другое устройство (self)',
      );
    }
    if (peer != null && peer.isNotEmpty && claims.peerDeviceId != peer) {
      throw const CloudTokenException(
        CloudTokenError.peerMismatch,
        'Токен выписан для другого получателя (peer)',
      );
    }
    final roomExpected =
        expectedRoom?.trim() ??
        (self != null && peer != null && self.isNotEmpty && peer.isNotEmpty
            ? roomKeyFor(self, peer)
            : claims.room);
    if (claims.room != roomExpected) {
      throw const CloudTokenException(
        CloudTokenError.roomMismatch,
        'Комната токена не совпадает с ожидаемой',
      );
    }
    final revokedByStore =
        revocation?.isRevoked(jti: claims.jti, deviceId: claims.selfDeviceId) ??
        false;
    final revokedByProvider =
        revocationProvider?.call(claims.jti, claims.selfDeviceId) ?? false;
    if (revokedByStore || revokedByProvider) {
      throw const CloudTokenException(
        CloudTokenError.revoked,
        'Облачный токен или устройство отозваны',
      );
    }
    return CloudAccessToken(
      claims: claims,
      signature: signatureBytes,
      token: token.trim(),
    );
  }

  /// Декодирует base64/base64url публичный ключ Ed25519 (32 байта).
  static Uint8List decodePublicKey(String encoded) {
    final normalized = encoded.trim().replaceAll('-', '+').replaceAll('_', '/');
    final padded = normalized.padRight(
      normalized.length + ((4 - normalized.length % 4) % 4),
      '=',
    );
    try {
      final bytes = Uint8List.fromList(base64Decode(padded));
      if (bytes.length != 32) {
        throw const CloudTokenException(
          CloudTokenError.invalidKey,
          'Публичный ключ Ed25519 должен быть 32 байта',
        );
      }
      return bytes;
    } on CloudTokenException {
      rethrow;
    } catch (_) {
      throw const CloudTokenException(
        CloudTokenError.invalidKey,
        'Публичный ключ Ed25519 не является корректным base64',
      );
    }
  }

  static String _base64UrlEncode(List<int> bytes) =>
      base64Url.encode(bytes).replaceAll('=', '');

  static Uint8List _base64UrlDecode(String input) {
    final normalized = input.replaceAll('-', '+').replaceAll('_', '/');
    final padded = normalized.padRight(
      normalized.length + ((4 - normalized.length % 4) % 4),
      '=',
    );
    return Uint8List.fromList(base64Decode(padded));
  }

  static bool _bytesEqual(List<int> a, List<int> b) {
    if (a.length != b.length) {
      return false;
    }
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }
}
