/// TLS certificate pinning для LAN Sync v2.0.
///
/// Проверяет SHA-256 fingerprint сертификата (DER) по allowlist-у пинов с
/// поддержкой нескольких активных пинов и ротации (старые пины временно
/// остаются в `rotationPins`). Сравнение отпечатков выполняется за
/// постоянное время. Несовпадение пина отклоняет подключение — это защищает
/// от captive-portal spoofing, когда портал подменяет TLS-сертификат хоста.
///
/// Для mDNS-handshake формируется challenge `(nonce + host + pin)` и
/// проверяется ответ: хост, одноразовый nonce, срок действия, отпечаток
/// сертификата, соответствие challenge-пину и allowlist-у; повтор nonce
/// отклоняется.
library;

import 'dart:collection';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

/// Нормализованный SHA-256 пин сертификата.
class TlsPin {
  const TlsPin._(this.bytes);

  /// 32 байта SHA-256 отпечатка DER-сертификата.
  final Uint8List bytes;

  /// Каноническая запись `sha256/<base64>`.
  String get canonical => 'sha256/${base64Encode(bytes)}';

  /// Hex-отпечаток в нижнем регистре (64 символа).
  String get hex {
    final buffer = StringBuffer();
    for (final byte in bytes) {
      buffer.write(byte.toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }

  /// Base64-отпечаток.
  String get base64 => base64Encode(bytes);

  /// Разбирает пин в формате `sha256/<base64>`, `<base64>` или hex
  /// (с `:`/пробелами/дефисами или без них).
  static TlsPin parse(String raw) {
    var value = raw.trim();
    if (value.isEmpty) {
      throw const FormatException('Пустой TLS-пин');
    }
    final lower = value.toLowerCase();
    if (lower.startsWith('sha256/') || lower.startsWith('sha256:')) {
      value = value.substring(7).trim();
      return TlsPin._(_decodeBase64Pin(value));
    }
    final compactHex = value.replaceAll(RegExp(r'[\s:\-]'), '');
    if (RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(compactHex)) {
      final bytes = Uint8List(32);
      for (var i = 0; i < 32; i++) {
        bytes[i] = int.parse(compactHex.substring(i * 2, i * 2 + 2), radix: 16);
      }
      return TlsPin._(bytes);
    }
    return TlsPin._(_decodeBase64Pin(value));
  }

  /// Создаёт пин из DER-сертификата.
  static TlsPin fromDer(List<int> derBytes) {
    if (derBytes.isEmpty) {
      throw ArgumentError.value(derBytes, 'derBytes', 'Пустой DER-сертификат');
    }
    return TlsPin._(Uint8List.fromList(crypto.sha256.convert(derBytes).bytes));
  }

  static Uint8List _decodeBase64Pin(String value) {
    var candidate = value.trim();
    final remainder = candidate.length % 4;
    if (remainder != 0) {
      candidate = candidate.padRight(candidate.length + (4 - remainder), '=');
    }
    List<int> decoded;
    try {
      decoded = base64Decode(candidate);
    } catch (_) {
      throw const FormatException('Некорректный base64 TLS-пина');
    }
    if (decoded.length != 32) {
      throw FormatException(
        'SHA-256 пин должен быть 32 байта, получено ${decoded.length}',
      );
    }
    return Uint8List.fromList(decoded);
  }

  @override
  String toString() => canonical;
}

/// Итог проверки сертификата по allowlist-у пинов.
enum TlsPinFailure { none, emptyAllowlist, invalidCertificate, pinMismatch }

/// Результат проверки сертификата.
class PinVerificationResult {
  const PinVerificationResult({
    required this.accepted,
    required this.failure,
    this.matchedPin,
    this.usedRotationPin = false,
  });

  final bool accepted;
  final TlsPinFailure failure;
  final TlsPin? matchedPin;
  final bool usedRotationPin;

  /// Несовпадение может означать captive-portal spoofing.
  bool get isPossibleCaptivePortalSpoofing =>
      failure == TlsPinFailure.pinMismatch;
}

/// Отпечаток и allowlist пинов сертификатов TLS.
class TlsCertificatePinning {
  TlsCertificatePinning({
    required Iterable<String> pins,
    Iterable<String> rotationPins = const <String>[],
    DateTime Function()? clock,
    this.challengeTtl = const Duration(minutes: 2),
    this.maxRememberedNonces = 1024,
    math.Random? random,
  }) : _clock = clock ?? DateTime.now,
       _random = random ?? math.Random.secure() {
    if (challengeTtl <= Duration.zero) {
      throw ArgumentError.value(
        challengeTtl,
        'challengeTtl',
        'TTL challenge должен быть > 0',
      );
    }
    if (maxRememberedNonces < 1) {
      throw ArgumentError.value(
        maxRememberedNonces,
        'maxRememberedNonces',
        'Должно быть >= 1',
      );
    }
    for (final raw in pins) {
      final pin = TlsPin.parse(raw);
      if (!_containsPin(_active, pin)) {
        _active.add(pin);
      }
    }
    for (final raw in rotationPins) {
      final pin = TlsPin.parse(raw);
      if (!_containsPin(_active, pin) && !_containsPin(_rotation, pin)) {
        _rotation.add(pin);
      }
    }
  }

  final DateTime Function() _clock;
  final math.Random _random;
  final Duration challengeTtl;
  final int maxRememberedNonces;

  final List<TlsPin> _active = <TlsPin>[];
  final List<TlsPin> _rotation = <TlsPin>[];
  final LinkedHashMap<String, int> _usedNonces = LinkedHashMap<String, int>();

  /// Активные пины (принимаются).
  List<TlsPin> get activePins => List<TlsPin>.unmodifiable(_active);

  /// Пины в процессе ротации (ещё принимаются до завершения ротации).
  List<TlsPin> get rotationPins => List<TlsPin>.unmodifiable(_rotation);

  /// Все принимаемые сейчас пины.
  List<TlsPin> get allPins =>
      List<TlsPin>.unmodifiable(<TlsPin>[..._active, ..._rotation]);

  int _nowMs() => _clock().toUtc().millisecondsSinceEpoch;

  /// SHA-256 отпечаток DER-сертификата (32 байта).
  static Uint8List fingerprintDer(List<int> derBytes) {
    if (derBytes.isEmpty) {
      throw ArgumentError.value(derBytes, 'derBytes', 'Пустой DER-сертификат');
    }
    return Uint8List.fromList(crypto.sha256.convert(derBytes).bytes);
  }

  /// SHA-256 отпечаток DER-сертификата в hex (64 символа).
  static String fingerprintHex(List<int> derBytes) {
    final bytes = fingerprintDer(derBytes);
    final buffer = StringBuffer();
    for (final byte in bytes) {
      buffer.write(byte.toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }

  /// SHA-256 отпечаток DER-сертификата в base64.
  static String fingerprintBase64(List<int> derBytes) =>
      base64Encode(fingerprintDer(derBytes));

  /// Сравнение байтов за постоянное время (без раннего выхода по содержимому).
  static bool constantTimeEquals(List<int> a, List<int> b) {
    final maxLength = math.max(a.length, b.length);
    var diff = a.length ^ b.length;
    for (var i = 0; i < maxLength; i++) {
      final left = i < a.length ? a[i] : 0;
      final right = i < b.length ? b[i] : 0;
      diff |= (left ^ right) & 0xFF;
    }
    return diff == 0;
  }

  /// Проверяет DER-сертификат по allowlist-у (active + rotation).
  PinVerificationResult verifyCertificateDer(List<int> derBytes) {
    if (derBytes.isEmpty) {
      return const PinVerificationResult(
        accepted: false,
        failure: TlsPinFailure.invalidCertificate,
      );
    }
    if (_active.isEmpty && _rotation.isEmpty) {
      return const PinVerificationResult(
        accepted: false,
        failure: TlsPinFailure.emptyAllowlist,
      );
    }
    final fingerprint = fingerprintDer(derBytes);
    for (final pin in _active) {
      if (constantTimeEquals(pin.bytes, fingerprint)) {
        return PinVerificationResult(
          accepted: true,
          failure: TlsPinFailure.none,
          matchedPin: pin,
        );
      }
    }
    for (final pin in _rotation) {
      if (constantTimeEquals(pin.bytes, fingerprint)) {
        return PinVerificationResult(
          accepted: true,
          failure: TlsPinFailure.none,
          matchedPin: pin,
          usedRotationPin: true,
        );
      }
    }
    return const PinVerificationResult(
      accepted: false,
      failure: TlsPinFailure.pinMismatch,
    );
  }

  /// Удобная проверка: совпадает ли сертификат с allowlist-ом.
  bool isPinned(List<int> derBytes) => verifyCertificateDer(derBytes).accepted;

  /// Добавляет активный пин (несколько активных допускаются).
  void addActivePin(String rawPin) {
    final pin = TlsPin.parse(rawPin);
    _rotation.removeWhere((item) => constantTimeEquals(item.bytes, pin.bytes));
    if (!_containsPin(_active, pin)) {
      _active.add(pin);
    }
  }

  /// Добавляет резервный пин на время ротации.
  void addRotationPin(String rawPin) {
    final pin = TlsPin.parse(rawPin);
    if (!_containsPin(_active, pin) && !_containsPin(_rotation, pin)) {
      _rotation.add(pin);
    }
  }

  /// Запускает ротацию: [newPin] становится единственным активным, прежние
  /// активные пины (если [keepOldActiveAsRotation]) временно остаются в
  /// rotation-allowlist и принимаются до [completeRotation].
  void rotateTo(String newPin, {bool keepOldActiveAsRotation = true}) {
    final parsed = TlsPin.parse(newPin);
    final previous = List<TlsPin>.from(_active);
    _active
      ..clear()
      ..add(parsed);
    _rotation.removeWhere(
      (item) => constantTimeEquals(item.bytes, parsed.bytes),
    );
    if (keepOldActiveAsRotation) {
      for (final old in previous) {
        if (!constantTimeEquals(old.bytes, parsed.bytes) &&
            !_containsPin(_rotation, old)) {
          _rotation.add(old);
        }
      }
    }
  }

  /// Завершает ротацию: старые rotation-пины перестают приниматься.
  void completeRotation() {
    _rotation.clear();
  }

  /// Отзывает пин из active и rotation; возвращает `true`, если он был найден.
  bool revokePin(String rawPin) {
    final pin = TlsPin.parse(rawPin);
    final before = _active.length + _rotation.length;
    _active.removeWhere((item) => constantTimeEquals(item.bytes, pin.bytes));
    _rotation.removeWhere((item) => constantTimeEquals(item.bytes, pin.bytes));
    return _active.length + _rotation.length != before;
  }

  bool _containsPin(List<TlsPin> list, TlsPin pin) {
    for (final item in list) {
      if (constantTimeEquals(item.bytes, pin.bytes)) {
        return true;
      }
    }
    return false;
  }

  // -------------------------------------------------------------------------
  // mDNS handshake challenge
  // -------------------------------------------------------------------------

  /// Создаёт challenge `(nonce + host + pin)` для mDNS-handshake.
  HandshakeChallenge createChallenge({
    required String host,
    String? expectedPin,
  }) {
    final normalizedHost = _normalizeHost(host);
    final TlsPin pin;
    if (expectedPin != null && expectedPin.trim().isNotEmpty) {
      pin = TlsPin.parse(expectedPin);
      if (!_containsPin(_active, pin) && !_containsPin(_rotation, pin)) {
        throw ArgumentError.value(
          expectedPin,
          'expectedPin',
          'Пин отсутствует в allowlist',
        );
      }
    } else {
      if (_active.isEmpty) {
        throw StateError('Нет активных пинов для challenge');
      }
      pin = _active.first;
    }
    final nonceBytes = Uint8List(32);
    for (var i = 0; i < nonceBytes.length; i++) {
      nonceBytes[i] = _random.nextInt(256);
    }
    final nonceBase64 = base64Encode(nonceBytes);
    final createdAtMs = _nowMs();
    return HandshakeChallenge(
      host: normalizedHost,
      nonceBase64: nonceBase64,
      pin: pin.canonical,
      createdAtMs: createdAtMs,
      canonicalPayload: buildChallengePayload(
        host: normalizedHost,
        nonceBase64: nonceBase64,
        pin: pin.canonical,
      ),
    );
  }

  /// Канонический payload challenge (подписывается/проверяется вызывающей
  /// стороной вместе с TLS-отпечатком).
  static String buildChallengePayload({
    required String host,
    required String nonceBase64,
    required String pin,
  }) => 'lansync-tls-pin-v1\n$host\n$pin\n$nonceBase64';

  /// Проверяет ответ на challenge: nonce, host, pin, DER-сертификат, TTL,
  /// allowlist (с учётом ротации) и защиту от повтора nonce.
  HandshakeVerificationResult verifyHandshakeResponse(
    HandshakeChallenge challenge,
    TlsHandshakeResponse response,
  ) {
    final now = _nowMs();
    if (now - challenge.createdAtMs > challengeTtl.inMilliseconds ||
        challenge.createdAtMs > now + 30000) {
      return const HandshakeVerificationResult(
        accepted: false,
        failure: HandshakeFailure.expired,
      );
    }
    String normalizedHost;
    try {
      normalizedHost = _normalizeHost(response.host);
    } catch (_) {
      return const HandshakeVerificationResult(
        accepted: false,
        failure: HandshakeFailure.hostMismatch,
      );
    }
    if (normalizedHost != challenge.host) {
      return const HandshakeVerificationResult(
        accepted: false,
        failure: HandshakeFailure.hostMismatch,
      );
    }
    final challengeNonce = _decodeBase64Loose(challenge.nonceBase64);
    final responseNonce = _decodeBase64Loose(response.nonceBase64);
    if (challengeNonce == null ||
        responseNonce == null ||
        !constantTimeEquals(challengeNonce, responseNonce)) {
      return const HandshakeVerificationResult(
        accepted: false,
        failure: HandshakeFailure.nonceMismatch,
      );
    }
    final nonceKey = base64Encode(challengeNonce);
    if (_usedNonces.containsKey(nonceKey)) {
      return const HandshakeVerificationResult(
        accepted: false,
        failure: HandshakeFailure.replay,
      );
    }
    List<int> certificateDer;
    try {
      certificateDer = base64Decode(response.certificateDerBase64.trim());
    } catch (_) {
      return const HandshakeVerificationResult(
        accepted: false,
        failure: HandshakeFailure.invalidCertificate,
      );
    }
    if (certificateDer.isEmpty) {
      return const HandshakeVerificationResult(
        accepted: false,
        failure: HandshakeFailure.invalidCertificate,
      );
    }
    final certificatePin = TlsPin.fromDer(certificateDer);
    TlsPin responsePin;
    TlsPin challengePin;
    try {
      responsePin = TlsPin.parse(response.pin);
      challengePin = TlsPin.parse(challenge.pin);
    } catch (_) {
      return const HandshakeVerificationResult(
        accepted: false,
        failure: HandshakeFailure.pinMismatch,
      );
    }
    if (!constantTimeEquals(responsePin.bytes, certificatePin.bytes) ||
        !constantTimeEquals(challengePin.bytes, certificatePin.bytes)) {
      return const HandshakeVerificationResult(
        accepted: false,
        failure: HandshakeFailure.pinMismatch,
      );
    }
    final pinCheck = verifyCertificateDer(certificateDer);
    if (!pinCheck.accepted) {
      return HandshakeVerificationResult(
        accepted: false,
        failure: switch (pinCheck.failure) {
          TlsPinFailure.pinMismatch => HandshakeFailure.pinMismatch,
          TlsPinFailure.emptyAllowlist => HandshakeFailure.pinMismatch,
          TlsPinFailure.invalidCertificate =>
            HandshakeFailure.invalidCertificate,
          TlsPinFailure.none => HandshakeFailure.none,
        },
      );
    }
    _rememberNonce(nonceKey, now);
    return HandshakeVerificationResult(
      accepted: true,
      failure: HandshakeFailure.none,
      matchedPin: pinCheck.matchedPin,
      usedRotationPin: pinCheck.usedRotationPin,
    );
  }

  /// Проверяет ответ, переданный как JSON-объект.
  HandshakeVerificationResult verifyHandshakeJson(
    HandshakeChallenge challenge,
    Map<String, dynamic> json,
  ) {
    try {
      return verifyHandshakeResponse(
        challenge,
        TlsHandshakeResponse.fromJson(json),
      );
    } on FormatException {
      return const HandshakeVerificationResult(
        accepted: false,
        failure: HandshakeFailure.malformed,
      );
    }
  }

  void _rememberNonce(String nonceKey, int nowMs) {
    _usedNonces[nonceKey] = nowMs;
    while (_usedNonces.length > maxRememberedNonces) {
      _usedNonces.remove(_usedNonces.keys.first);
    }
  }

  static String _normalizeHost(String raw) {
    final trimmed = raw.trim().toLowerCase();
    if (trimmed.isEmpty || trimmed.length > 253) {
      throw ArgumentError.value(raw, 'host', 'Некорректный хост');
    }
    if (trimmed.contains('://') ||
        trimmed.contains('/') ||
        trimmed.contains('@') ||
        trimmed.contains(' ') ||
        RegExp(r'[\x00-\x1F\x7F]').hasMatch(trimmed)) {
      throw ArgumentError.value(
        raw,
        'host',
        'Хост содержит недопустимые символы',
      );
    }
    final withoutDot = trimmed.endsWith('.')
        ? trimmed.substring(0, trimmed.length - 1)
        : trimmed;
    if (withoutDot.isEmpty) {
      throw ArgumentError.value(raw, 'host', 'Некорректный хост');
    }
    return withoutDot;
  }

  static Uint8List? _decodeBase64Loose(String raw) {
    var candidate = raw.trim();
    if (candidate.isEmpty) {
      return null;
    }
    final remainder = candidate.length % 4;
    if (remainder != 0) {
      candidate = candidate.padRight(candidate.length + (4 - remainder), '=');
    }
    try {
      return Uint8List.fromList(base64Decode(candidate));
    } catch (_) {
      return null;
    }
  }
}

/// Challenge mDNS-handshake: nonce + host + pin.
class HandshakeChallenge {
  const HandshakeChallenge({
    required this.host,
    required this.nonceBase64,
    required this.pin,
    required this.createdAtMs,
    required this.canonicalPayload,
  });

  final String host;
  final String nonceBase64;
  final String pin;
  final int createdAtMs;
  final String canonicalPayload;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'version': 1,
    'host': host,
    'nonce': nonceBase64,
    'pin': pin,
    'createdAtMs': createdAtMs,
  };

  static HandshakeChallenge fromJson(Map<String, dynamic> json) {
    final version = json['version'];
    final host = json['host'];
    final nonce = json['nonce'];
    final pin = json['pin'];
    final createdAtMs = json['createdAtMs'];
    if (version != 1 ||
        host is! String ||
        nonce is! String ||
        pin is! String ||
        createdAtMs is! int) {
      throw const FormatException('Повреждённый challenge');
    }
    return HandshakeChallenge(
      host: host,
      nonceBase64: nonce,
      pin: pin,
      createdAtMs: createdAtMs,
      canonicalPayload: TlsCertificatePinning.buildChallengePayload(
        host: host,
        nonceBase64: nonce,
        pin: pin,
      ),
    );
  }
}

/// Ответ на mDNS-handshake с сертификатом хоста.
class TlsHandshakeResponse {
  const TlsHandshakeResponse({
    required this.nonceBase64,
    required this.host,
    required this.certificateDerBase64,
    required this.pin,
  });

  final String nonceBase64;
  final String host;
  final String certificateDerBase64;
  final String pin;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'nonce': nonceBase64,
    'host': host,
    'certificateDerBase64': certificateDerBase64,
    'pin': pin,
  };

  static TlsHandshakeResponse fromJson(Map<String, dynamic> json) {
    final nonce = json['nonce'];
    final host = json['host'];
    final certificate = json['certificateDerBase64'];
    final pin = json['pin'];
    if (nonce is! String ||
        host is! String ||
        certificate is! String ||
        pin is! String) {
      throw const FormatException('Повреждённый ответ handshake');
    }
    return TlsHandshakeResponse(
      nonceBase64: nonce,
      host: host,
      certificateDerBase64: certificate,
      pin: pin,
    );
  }
}

/// Причины отказа mDNS-handshake.
enum HandshakeFailure {
  none,
  malformed,
  expired,
  hostMismatch,
  nonceMismatch,
  pinMismatch,
  replay,
  invalidCertificate,
}

/// Результат проверки ответа handshake.
class HandshakeVerificationResult {
  const HandshakeVerificationResult({
    required this.accepted,
    required this.failure,
    this.matchedPin,
    this.usedRotationPin = false,
  });

  final bool accepted;
  final HandshakeFailure failure;
  final TlsPin? matchedPin;
  final bool usedRotationPin;
}
