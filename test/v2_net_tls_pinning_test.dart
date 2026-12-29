import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/v2/net/tls_pinning.dart';

String _hex(List<int> bytes) =>
    bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();

void main() {
  final derA = Uint8List.fromList(utf8.encode('certificate-der-host-a'));
  final derB = Uint8List.fromList(utf8.encode('certificate-der-host-b'));
  final derSpoof = Uint8List.fromList(utf8.encode('captive-portal-cert'));
  final pinA = TlsPin.fromDer(derA);
  final pinB = TlsPin.fromDer(derB);

  group('TlsPin / fingerprints', () {
    test('SHA-256 fingerprint hex/base64 совпадает с crypto', () {
      final digest = crypto.sha256.convert(derA).bytes;
      expect(TlsCertificatePinning.fingerprintDer(derA), digest);
      expect(TlsCertificatePinning.fingerprintHex(derA), _hex(digest));
      expect(
        TlsCertificatePinning.fingerprintBase64(derA),
        base64Encode(digest),
      );
      expect(pinA.hex, _hex(digest));
      expect(pinA.base64, base64Encode(digest));
      expect(pinA.canonical, 'sha256/${base64Encode(digest)}');
    });

    test('TlsPin.parse принимает hex, colon-hex и sha256/base64', () {
      final fromCanonical = TlsPin.parse(pinA.canonical);
      final fromHex = TlsPin.parse(pinA.hex);
      final fromUpperHex = TlsPin.parse(pinA.hex.toUpperCase());
      final colonHex = pinA.hex
          .replaceAllMapped(RegExp(r'.{2}'), (match) => '${match.group(0)}:')
          .replaceAll(RegExp(r':$'), '');
      final fromColonHex = TlsPin.parse(colonHex);
      final fromBareBase64 = TlsPin.parse(pinA.base64);
      for (final pin in <TlsPin>[
        fromCanonical,
        fromHex,
        fromUpperHex,
        fromColonHex,
        fromBareBase64,
      ]) {
        expect(pin.canonical, pinA.canonical);
        expect(pin.bytes, pinA.bytes);
      }
    });

    test('TlsPin.parse отклоняет некорректные пины', () {
      expect(() => TlsPin.parse(''), throwsFormatException);
      expect(() => TlsPin.parse('   '), throwsFormatException);
      expect(() => TlsPin.parse('abc123'), throwsFormatException);
      expect(() => TlsPin.parse('0' * 63), throwsFormatException);
      expect(
        () => TlsPin.parse('sha256/${base64Encode(Uint8List(16))}'),
        throwsFormatException,
      );
      expect(() => TlsPin.parse('sha256/!!!'), throwsFormatException);
      expect(
        () => TlsCertificatePinning.fingerprintDer(const <int>[]),
        throwsArgumentError,
      );
      expect(() => TlsPin.fromDer(const <int>[]), throwsArgumentError);
    });

    test('constantTimeEquals и hamming-независимость', () {
      expect(
        TlsCertificatePinning.constantTimeEquals(
          <int>[1, 2, 3],
          <int>[1, 2, 3],
        ),
        isTrue,
      );
      expect(
        TlsCertificatePinning.constantTimeEquals(
          <int>[1, 2, 3],
          <int>[1, 2, 4],
        ),
        isFalse,
      );
      expect(
        TlsCertificatePinning.constantTimeEquals(<int>[1, 2, 3], <int>[1, 2]),
        isFalse,
      );
      expect(
        TlsCertificatePinning.constantTimeEquals(
          pinA.bytes,
          Uint8List.fromList(pinA.bytes),
        ),
        isTrue,
      );
    });
  });

  group('TlsCertificatePinning allowlist', () {
    test('принимает несколько активных пинов и отклоняет чужие', () {
      final pinning = TlsCertificatePinning(
        pins: <String>[pinA.canonical, pinB.hex],
      );
      final resultA = pinning.verifyCertificateDer(derA);
      expect(resultA.accepted, isTrue);
      expect(resultA.failure, TlsPinFailure.none);
      expect(resultA.matchedPin?.canonical, pinA.canonical);
      expect(resultA.usedRotationPin, isFalse);
      final resultB = pinning.verifyCertificateDer(derB);
      expect(resultB.accepted, isTrue);
      expect(resultB.matchedPin?.canonical, pinB.canonical);
      final spoof = pinning.verifyCertificateDer(derSpoof);
      expect(spoof.accepted, isFalse);
      expect(spoof.failure, TlsPinFailure.pinMismatch);
      expect(spoof.isPossibleCaptivePortalSpoofing, isTrue);
      expect(pinning.isPinned(derA), isTrue);
      expect(pinning.isPinned(derSpoof), isFalse);
    });

    test('пустой allowlist и пустой сертификат отклоняются', () {
      final empty = TlsCertificatePinning(pins: const <String>[]);
      final emptyResult = empty.verifyCertificateDer(derA);
      expect(emptyResult.accepted, isFalse);
      expect(emptyResult.failure, TlsPinFailure.emptyAllowlist);
      final pinning = TlsCertificatePinning(pins: <String>[pinA.canonical]);
      final invalid = pinning.verifyCertificateDer(const <int>[]);
      expect(invalid.accepted, isFalse);
      expect(invalid.failure, TlsPinFailure.invalidCertificate);
    });

    test(
      'ротация: старый пин принимается до завершения, затем отклоняется',
      () {
        final pinning = TlsCertificatePinning(pins: <String>[pinA.canonical]);
        pinning.rotateTo(pinB.canonical);
        expect(pinning.activePins.map((pin) => pin.canonical), <String>[
          pinB.canonical,
        ]);
        expect(pinning.rotationPins.map((pin) => pin.canonical), <String>[
          pinA.canonical,
        ]);
        final oldResult = pinning.verifyCertificateDer(derA);
        expect(oldResult.accepted, isTrue);
        expect(oldResult.usedRotationPin, isTrue);
        expect(oldResult.matchedPin?.canonical, pinA.canonical);
        final newResult = pinning.verifyCertificateDer(derB);
        expect(newResult.accepted, isTrue);
        expect(newResult.usedRotationPin, isFalse);
        pinning.completeRotation();
        expect(pinning.rotationPins, isEmpty);
        final afterRotation = pinning.verifyCertificateDer(derA);
        expect(afterRotation.accepted, isFalse);
        expect(afterRotation.failure, TlsPinFailure.pinMismatch);
        expect(pinning.verifyCertificateDer(derB).accepted, isTrue);
      },
    );

    test('addActivePin/addRotationPin/revokePin работают с allowlist', () {
      final pinning = TlsCertificatePinning(pins: <String>[pinA.canonical]);
      pinning.addRotationPin(pinB.hex);
      expect(pinning.verifyCertificateDer(derB).usedRotationPin, isTrue);
      pinning.addActivePin(pinB.hex);
      expect(pinning.verifyCertificateDer(derB).usedRotationPin, isFalse);
      expect(pinning.rotationPins, isEmpty);
      expect(pinning.revokePin(pinA.canonical), isTrue);
      expect(pinning.revokePin(pinA.canonical), isFalse);
      expect(pinning.verifyCertificateDer(derA).accepted, isFalse);
      expect(pinning.verifyCertificateDer(derB).accepted, isTrue);
      pinning.rotateTo(pinA.canonical, keepOldActiveAsRotation: false);
      expect(pinning.rotationPins, isEmpty);
      expect(pinning.verifyCertificateDer(derB).accepted, isFalse);
      expect(pinning.verifyCertificateDer(derA).accepted, isTrue);
    });
  });

  group('mDNS handshake challenge', () {
    test('успешная проверка nonce + host + pin, JSON roundtrip', () {
      var now = DateTime.utc(2026, 1, 1, 12);
      final pinning = TlsCertificatePinning(
        pins: <String>[pinA.canonical],
        clock: () => now,
        random: math.Random(7),
      );
      final challenge = pinning.createChallenge(host: 'PC.Local.');
      expect(challenge.host, 'pc.local');
      expect(challenge.pin, pinA.canonical);
      expect(base64Decode(challenge.nonceBase64).length, 32);
      expect(challenge.canonicalPayload, contains('lansync-tls-pin-v1'));
      expect(challenge.canonicalPayload, contains('pc.local'));
      expect(challenge.canonicalPayload, contains(pinA.canonical));
      expect(challenge.canonicalPayload, contains(challenge.nonceBase64));
      final challengeCopy = HandshakeChallenge.fromJson(challenge.toJson());
      expect(challengeCopy.host, challenge.host);
      expect(challengeCopy.nonceBase64, challenge.nonceBase64);
      expect(challengeCopy.canonicalPayload, challenge.canonicalPayload);

      final response = TlsHandshakeResponse(
        nonceBase64: challenge.nonceBase64,
        host: 'PC.LOCAL',
        certificateDerBase64: base64Encode(derA),
        pin: pinA.hex,
      );
      final result = pinning.verifyHandshakeResponse(challenge, response);
      expect(result.accepted, isTrue);
      expect(result.failure, HandshakeFailure.none);
      expect(result.matchedPin?.canonical, pinA.canonical);

      final responseCopy = TlsHandshakeResponse.fromJson(response.toJson());
      final challenge2 = pinning.createChallenge(host: 'pc.local');
      final response2 = TlsHandshakeResponse(
        nonceBase64: challenge2.nonceBase64,
        host: responseCopy.host,
        certificateDerBase64: responseCopy.certificateDerBase64,
        pin: responseCopy.pin,
      );
      expect(
        pinning.verifyHandshakeJson(challenge2, response2.toJson()).accepted,
        isTrue,
      );
    });

    test('отклоняет повтор nonce, неверный nonce/host и spoofing', () {
      var now = DateTime.utc(2026, 1, 1, 12);
      final pinning = TlsCertificatePinning(
        pins: <String>[pinA.canonical],
        clock: () => now,
        random: math.Random(3),
      );
      final challenge = pinning.createChallenge(host: 'desktop.lan');
      final good = TlsHandshakeResponse(
        nonceBase64: challenge.nonceBase64,
        host: 'desktop.lan',
        certificateDerBase64: base64Encode(derA),
        pin: pinA.canonical,
      );
      expect(pinning.verifyHandshakeResponse(challenge, good).accepted, isTrue);
      final replay = pinning.verifyHandshakeResponse(challenge, good);
      expect(replay.accepted, isFalse);
      expect(replay.failure, HandshakeFailure.replay);

      final wrongNonceChallenge = pinning.createChallenge(host: 'desktop.lan');
      final wrongNonce = TlsHandshakeResponse(
        nonceBase64: const Base64Encoder().convert(<int>[1, 2, 3, 4]),
        host: 'desktop.lan',
        certificateDerBase64: base64Encode(derA),
        pin: pinA.canonical,
      );
      expect(
        pinning
            .verifyHandshakeResponse(wrongNonceChallenge, wrongNonce)
            .failure,
        HandshakeFailure.nonceMismatch,
      );

      final wrongHostChallenge = pinning.createChallenge(host: 'desktop.lan');
      final wrongHost = TlsHandshakeResponse(
        nonceBase64: wrongHostChallenge.nonceBase64,
        host: 'evil.lan',
        certificateDerBase64: base64Encode(derA),
        pin: pinA.canonical,
      );
      expect(
        pinning.verifyHandshakeResponse(wrongHostChallenge, wrongHost).failure,
        HandshakeFailure.hostMismatch,
      );

      final spoofChallenge = pinning.createChallenge(host: 'desktop.lan');
      final spoofCertOnly = TlsHandshakeResponse(
        nonceBase64: spoofChallenge.nonceBase64,
        host: 'desktop.lan',
        certificateDerBase64: base64Encode(derSpoof),
        pin: pinA.canonical,
      );
      expect(
        pinning.verifyHandshakeResponse(spoofChallenge, spoofCertOnly).failure,
        HandshakeFailure.pinMismatch,
      );

      final spoofChallenge2 = pinning.createChallenge(host: 'desktop.lan');
      final spoofFull = TlsHandshakeResponse(
        nonceBase64: spoofChallenge2.nonceBase64,
        host: 'desktop.lan',
        certificateDerBase64: base64Encode(derSpoof),
        pin: TlsPin.fromDer(derSpoof).canonical,
      );
      expect(
        pinning.verifyHandshakeResponse(spoofChallenge2, spoofFull).failure,
        HandshakeFailure.pinMismatch,
      );
    });

    test('TTL, malformed, неверный allowlist и ротация в handshake', () {
      var now = DateTime.utc(2026, 1, 1, 12);
      final pinning = TlsCertificatePinning(
        pins: <String>[pinA.canonical],
        clock: () => now,
        random: math.Random(5),
        challengeTtl: const Duration(minutes: 2),
      );
      final challenge = pinning.createChallenge(host: 'host.lan');
      now = now.add(const Duration(minutes: 3));
      final expired = pinning.verifyHandshakeResponse(
        challenge,
        TlsHandshakeResponse(
          nonceBase64: challenge.nonceBase64,
          host: 'host.lan',
          certificateDerBase64: base64Encode(derA),
          pin: pinA.canonical,
        ),
      );
      expect(expired.accepted, isFalse);
      expect(expired.failure, HandshakeFailure.expired);

      now = DateTime.utc(2026, 1, 1, 12, 10);
      final malformed = pinning.verifyHandshakeJson(
        challenge,
        <String, dynamic>{'nonce': 123},
      );
      expect(malformed.failure, HandshakeFailure.malformed);

      final rotationChallenge = pinning.createChallenge(host: 'host.lan');
      pinning.rotateTo(pinB.canonical);
      final oldResponse = TlsHandshakeResponse(
        nonceBase64: rotationChallenge.nonceBase64,
        host: 'host.lan',
        certificateDerBase64: base64Encode(derA),
        pin: pinA.canonical,
      );
      final rotatedResult = pinning.verifyHandshakeResponse(
        rotationChallenge,
        oldResponse,
      );
      expect(rotatedResult.accepted, isTrue);
      expect(rotatedResult.usedRotationPin, isTrue);
      pinning.completeRotation();
      final afterRotationChallenge = pinning.createChallenge(
        host: 'host.lan',
        expectedPin: pinB.canonical,
      );
      final oldAfterRotation = TlsHandshakeResponse(
        nonceBase64: afterRotationChallenge.nonceBase64,
        host: 'host.lan',
        certificateDerBase64: base64Encode(derA),
        pin: pinA.canonical,
      );
      expect(
        pinning
            .verifyHandshakeResponse(afterRotationChallenge, oldAfterRotation)
            .failure,
        HandshakeFailure.pinMismatch,
      );
    });

    test('валидация хоста и expectedPin в challenge', () {
      final pinning = TlsCertificatePinning(pins: <String>[pinA.canonical]);
      expect(
        () => pinning.createChallenge(host: 'http://host.lan'),
        throwsArgumentError,
      );
      expect(
        () => pinning.createChallenge(host: 'bad host'),
        throwsArgumentError,
      );
      expect(() => pinning.createChallenge(host: ''), throwsArgumentError);
      expect(
        () => pinning.createChallenge(
          host: 'host.lan',
          expectedPin: pinB.canonical,
        ),
        throwsArgumentError,
      );
      final idle = TlsCertificatePinning(pins: const <String>[]);
      expect(() => idle.createChallenge(host: 'host.lan'), throwsStateError);
    });
  });
}
