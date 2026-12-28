import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/network/relay/cloud_access_token.dart';

import '../tool/relay_server.dart';

Future<({int status, String body})> _httpGet(int port, String path) async {
  final client = HttpClient();
  try {
    final request = await client.getUrl(
      Uri.parse('http://127.0.0.1:$port$path'),
    );
    final response = await request.close();
    final body = await response.transform(utf8.decoder).join();
    return (status: response.statusCode, body: body);
  } finally {
    client.close(force: true);
  }
}

int? _wsErrorStatus(Object error) {
  if (error is WebSocketException) {
    return error.httpStatusCode;
  }
  return null;
}

Future<int?> _connectStatus(String url, {Map<String, dynamic>? headers}) async {
  try {
    final socket = await WebSocket.connect(url, headers: headers);
    await socket.close();
    return 101;
  } catch (error) {
    return _wsErrorStatus(error);
  }
}

Uint8List _hex(String value) {
  final result = Uint8List(value.length ~/ 2);
  for (var i = 0; i < result.length; i++) {
    result[i] = int.parse(value.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return result;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  HttpOverrides? previousOverrides;
  setUp(() {
    previousOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
  });
  tearDown(() {
    HttpOverrides.global = previousOverrides;
  });

  group('CloudAccessToken', () {
    test('выпуск и проверка валидного токена, поля и каноничность', () async {
      final crypto = CryptoService(secretStore: InMemorySecretStore());
      final id = await crypto.loadOrCreateIdentity();
      final now = DateTime.utc(2026, 12, 29, 10, 0, 0);
      final issued = await CloudAccessToken.issue(
        crypto: crypto,
        selfDeviceId: id.deviceId,
        peerDeviceId: 'peer-b',
        ttl: const Duration(minutes: 5),
        clock: () => now,
      );
      expect(issued.token.split('.'), hasLength(2));
      expect(issued.token, isNot(contains('=')));
      expect(issued.claims.version, CloudAccessToken.version);
      expect(issued.claims.selfDeviceId, id.deviceId);
      expect(issued.claims.peerDeviceId, 'peer-b');
      expect(
        issued.claims.room,
        CloudAccessToken.roomKeyFor(id.deviceId, 'peer-b'),
      );
      expect(issued.claims.issuedAtSeconds, now.millisecondsSinceEpoch ~/ 1000);
      expect(
        issued.claims.expiresAtSeconds - issued.claims.issuedAtSeconds,
        300,
      );
      expect(issued.claims.nonce, isNotEmpty);
      expect(issued.claims.jti, isNotEmpty);

      final verified = await CloudAccessToken.verify(
        token: issued.token,
        crypto: crypto,
        publicKey: id.ed25519PublicKey,
        expectedSelf: id.deviceId,
        expectedPeer: 'peer-b',
        clock: () => now.add(const Duration(minutes: 1)),
      );
      expect(verified.claims.jti, issued.claims.jti);
      expect(verified.claims.nonce, issued.claims.nonce);
      expect(verified.claims.room, issued.claims.room);

      // room можно передать явно, но только канонический.
      final explicitRoom = await CloudAccessToken.issue(
        crypto: crypto,
        selfDeviceId: id.deviceId,
        peerDeviceId: 'peer-b',
        room: CloudAccessToken.roomKeyFor(id.deviceId, 'peer-b'),
        clock: () => now,
        nonce: 'nonce-1',
        jti: 'jti-1',
      );
      expect(explicitRoom.claims.nonce, 'nonce-1');
      await expectLater(
        CloudAccessToken.issue(
          crypto: crypto,
          selfDeviceId: id.deviceId,
          peerDeviceId: 'peer-b',
          room: 'другая-комната',
          clock: () => now,
        ),
        throwsArgumentError,
      );
      await expectLater(
        CloudAccessToken.issue(
          crypto: crypto,
          selfDeviceId: id.deviceId,
          peerDeviceId: id.deviceId,
          clock: () => now,
        ),
        throwsA(isA<CloudTokenException>()),
      );
      await expectLater(
        CloudAccessToken.issue(
          crypto: crypto,
          selfDeviceId: id.deviceId,
          peerDeviceId: 'peer-b',
          ttl: Duration.zero,
          clock: () => now,
        ),
        throwsArgumentError,
      );
    });

    test(
      'отклоняет просроченный, подменённый, чужой room и неверный ключ',
      () async {
        final crypto = CryptoService(secretStore: InMemorySecretStore());
        final other = CryptoService(secretStore: InMemorySecretStore());
        final id = await crypto.loadOrCreateIdentity();
        final otherId = await other.loadOrCreateIdentity();
        final now = DateTime.utc(2026, 12, 29, 10, 0, 0);
        final issued = await CloudAccessToken.issue(
          crypto: crypto,
          selfDeviceId: id.deviceId,
          peerDeviceId: 'peer-b',
          ttl: const Duration(minutes: 5),
          clock: () => now,
        );

        Future<CloudTokenException> expectFailure(
          Future<CloudAccessToken> future,
        ) async {
          try {
            await future;
            fail('Ожидалась ошибка CloudTokenException');
          } on CloudTokenException catch (error) {
            return error;
          }
        }

        var error = await expectFailure(
          CloudAccessToken.verify(
            token: issued.token,
            crypto: crypto,
            publicKey: id.ed25519PublicKey,
            expectedSelf: id.deviceId,
            expectedPeer: 'peer-b',
            clock: () => now.add(const Duration(minutes: 5)),
          ),
        );
        expect(error.code, CloudTokenError.expired);

        error = await expectFailure(
          CloudAccessToken.verify(
            token: issued.token,
            crypto: crypto,
            publicKey: id.ed25519PublicKey,
            expectedSelf: id.deviceId,
            expectedPeer: 'peer-c',
            clock: () => now,
          ),
        );
        expect(error.code, CloudTokenError.peerMismatch);

        error = await expectFailure(
          CloudAccessToken.verify(
            token: issued.token,
            crypto: crypto,
            publicKey: id.ed25519PublicKey,
            expectedSelf: 'другой-self',
            expectedPeer: 'peer-b',
            clock: () => now,
          ),
        );
        expect(error.code, CloudTokenError.selfMismatch);

        error = await expectFailure(
          CloudAccessToken.verify(
            token: issued.token,
            crypto: crypto,
            publicKey: id.ed25519PublicKey,
            expectedRoom: 'другая|комната',
            clock: () => now,
          ),
        );
        expect(error.code, CloudTokenError.roomMismatch);

        error = await expectFailure(
          CloudAccessToken.verify(
            token: issued.token,
            crypto: crypto,
            publicKey: otherId.ed25519PublicKey,
            clock: () => now,
          ),
        );
        expect(error.code, CloudTokenError.badSignature);

        // Подмена payload (exp) с сохранением старой подписи.
        final parts = issued.token.split('.');
        final payload = Map<String, dynamic>.from(
          jsonDecode(
            utf8.decode(base64Url.decode(base64Url.normalize(parts[0]))),
          ) as Map,
        )..['exp'] = issued.claims.expiresAtSeconds + 3600;
        final forgedPayload = base64Url
            .encode(
              utf8.encode(
                jsonEncode(<String, dynamic>{
                  'exp': payload['exp'],
                  'iat': payload['iat'],
                  'jti': payload['jti'],
                  'nonce': payload['nonce'],
                  'peer': payload['peer'],
                  'room': payload['room'],
                  'self': payload['self'],
                  'v': payload['v'],
                }),
              ),
            )
            .replaceAll('=', '');
        error = await expectFailure(
          CloudAccessToken.verify(
            token: '$forgedPayload.${parts[1]}',
            crypto: crypto,
            publicKey: id.ed25519PublicKey,
            clock: () => now,
          ),
        );
        expect(error.code, CloudTokenError.badSignature);

        // Неканонический JSON (с пробелами) с той же подписью.
        final decoded = Map<String, dynamic>.from(
          jsonDecode(
            utf8.decode(base64Url.decode(base64Url.normalize(parts[0]))),
          ) as Map,
        );
        final nonCanonical = base64Url
            .encode(utf8.encode(jsonEncode(decoded).replaceAll(',', ', ')))
            .replaceAll('=', '');
        error = await expectFailure(
          CloudAccessToken.verify(
            token: '$nonCanonical.${parts[1]}',
            crypto: crypto,
            publicKey: id.ed25519PublicKey,
            clock: () => now,
          ),
        );
        expect(error.code, CloudTokenError.malformed);

        error = await expectFailure(
          CloudAccessToken.verify(
            token: 'not-a-token',
            crypto: crypto,
            publicKey: id.ed25519PublicKey,
            clock: () => now,
          ),
        );
        expect(error.code, CloudTokenError.malformed);

        error = await expectFailure(
          CloudAccessToken.verify(
            token: issued.token,
            crypto: crypto,
            publicKey: Uint8List(16),
            clock: () => now,
          ),
        );
        expect(error.code, CloudTokenError.invalidKey);

        // Токен из будущего отклоняется.
        error = await expectFailure(
          CloudAccessToken.verify(
            token: issued.token,
            crypto: crypto,
            publicKey: id.ed25519PublicKey,
            clock: () => now.subtract(const Duration(hours: 2)),
          ),
        );
        expect(error.code, CloudTokenError.notYetValid);
      },
    );

    test('отзыв по jti/deviceId через хранилище и провайдер', () async {
      final crypto = CryptoService(secretStore: InMemorySecretStore());
      final id = await crypto.loadOrCreateIdentity();
      final now = DateTime.utc(2026, 12, 29, 10);
      final issued = await CloudAccessToken.issue(
        crypto: crypto,
        selfDeviceId: id.deviceId,
        peerDeviceId: 'peer-b',
        clock: () => now,
      );
      final store = CloudTokenRevocationStore();
      await CloudAccessToken.verify(
        token: issued.token,
        crypto: crypto,
        publicKey: id.ed25519PublicKey,
        clock: () => now,
        revocation: store,
      );
      store.revokeJti(issued.claims.jti);
      await expectLater(
        CloudAccessToken.verify(
          token: issued.token,
          crypto: crypto,
          publicKey: id.ed25519PublicKey,
          clock: () => now,
          revocation: store,
        ),
        throwsA(
          isA<CloudTokenException>().having(
            (e) => e.code,
            'code',
            CloudTokenError.revoked,
          ),
        ),
      );
      store.clear();
      store.revokeDevice(id.deviceId);
      await expectLater(
        CloudAccessToken.verify(
          token: issued.token,
          crypto: crypto,
          publicKey: id.ed25519PublicKey,
          clock: () => now,
          revocation: store,
        ),
        throwsA(isA<CloudTokenException>()),
      );
      await expectLater(
        CloudAccessToken.verify(
          token: issued.token,
          crypto: crypto,
          publicKey: id.ed25519PublicKey,
          clock: () => now,
          revocationProvider: (jti, deviceId) => jti == issued.claims.jti,
        ),
        throwsA(
          isA<CloudTokenException>().having(
            (e) => e.code,
            'code',
            CloudTokenError.revoked,
          ),
        ),
      );
    });

    test(
      'decodePublicKey принимает base64/base64url и проверяет длину',
      () async {
        final crypto = CryptoService(secretStore: InMemorySecretStore());
        final id = await crypto.loadOrCreateIdentity();
        final decoded = CloudAccessToken.decodePublicKey(
          id.ed25519PublicKeyBase64,
        );
        expect(decoded, equals(id.ed25519PublicKey));
        final url = base64Url.encode(id.ed25519PublicKey).replaceAll('=', '');
        expect(
          CloudAccessToken.decodePublicKey(url),
          equals(id.ed25519PublicKey),
        );
        await expectLater(
          Future<void>.sync(() => CloudAccessToken.decodePublicKey('AAAA')),
          throwsA(isA<CloudTokenException>()),
        );
      },
    );
  });

  group('RelayServer: проверка CloudAccessToken', () {
    test('конфигурация authPublicKey: env, CLI, ошибки и совместимость', () async {
      final crypto = CryptoService(secretStore: InMemorySecretStore());
      final id = await crypto.loadOrCreateIdentity();
      final pub = id.ed25519PublicKeyBase64;

      final defaults = parseRelayConfig();
      expect(defaults.hasError, isFalse);
      expect(defaults.config!.authPublicKey, isNull);

      final fromEnv = parseRelayConfig(
        environment: <String, String>{'LAN_SYNC_RELAY_AUTH_PUBLIC_KEY': pub},
      );
      expect(fromEnv.hasError, isFalse, reason: fromEnv.error);
      expect(fromEnv.config!.authPublicKey, pub);

      final secondCrypto = CryptoService(secretStore: InMemorySecretStore());
      final second = await secondCrypto.loadOrCreateIdentity();
      final fromCli = parseRelayConfig(
        environment: <String, String>{'LAN_SYNC_RELAY_AUTH_PUBLIC_KEY': pub},
        args: <String>['--auth-public-key=${second.ed25519PublicKeyBase64}'],
      );
      expect(fromCli.hasError, isFalse, reason: fromCli.error);
      expect(fromCli.config!.authPublicKey, second.ed25519PublicKeyBase64);

      final invalidEnv = parseRelayConfig(
        environment: const <String, String>{
          'LAN_SYNC_RELAY_AUTH_PUBLIC_KEY': 'not-base64',
        },
      );
      expect(invalidEnv.hasError, isTrue);
      final invalidCli = parseRelayConfig(
        args: const <String>['--auth-public-key', 'AAAA'],
      );
      expect(invalidCli.hasError, isTrue);
      expect(
        () => RelayServer(authPublicKey: 'not-base64'),
        throwsA(isA<ArgumentError>()),
      );

      final disabled = RelayServer();
      expect(disabled.authRequired, isFalse);
      final enabled = RelayServer.fromConfig(fromEnv.config!);
      expect(enabled.authRequired, isTrue);
      expect(enabled.healthSnapshot['authRequired'], isTrue);

      // RFC 8032 test vector (пустое сообщение) для чистого Dart-верификатора.
      final signature = _hex(
        'e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb'
        '8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b',
      );
      final publicKey = _hex(
        'd75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a',
      );
      expect(
        verifyEd25519Signature(
          message: const <int>[],
          signature: signature,
          publicKey: publicKey,
        ),
        isTrue,
      );
      final tampered = Uint8List.fromList(signature)..[0] ^= 1;
      expect(
        verifyEd25519Signature(
          message: const <int>[],
          signature: tampered,
          publicKey: publicKey,
        ),
        isFalse,
      );
    });

    test('отклоняет отсутствующий/просроченный/подменённый токен и чужую комнату', () async {
      final issuerCrypto = CryptoService(secretStore: InMemorySecretStore());
      final issuer = await issuerCrypto.loadOrCreateIdentity();
      final otherCrypto = CryptoService(secretStore: InMemorySecretStore());
      final now = DateTime.utc(2026, 12, 29, 12, 0, 0);
      final logs = <String>[];
      final relay = RelayServer(
        host: '127.0.0.1',
        port: 0,
        authPublicKey: issuer.ed25519PublicKeyBase64,
        clock: () => now,
        onLog: logs.add,
        pingInterval: Duration.zero,
      );
      await relay.start();
      final port = relay.boundPort;
      try {
        final base = 'ws://127.0.0.1:$port/ws';
        // Без токена.
        expect(await _connectStatus('$base?self=dev-a&peer=dev-b'), 401);
        // Некорректный токен.
        expect(
          await _connectStatus('$base?self=dev-a&peer=dev-b&token=abc.def'),
          401,
        );
        // Валидная подпись, но комната не совпадает с self|peer -> 403.
        final wrongPeer = await CloudAccessToken.issue(
          crypto: issuerCrypto,
          selfDeviceId: 'dev-a',
          peerDeviceId: 'dev-c',
          clock: () => now,
        );
        expect(
          await _connectStatus(
            '$base?self=dev-a&peer=dev-b&token=${Uri.encodeQueryComponent(wrongPeer.token)}',
          ),
          403,
        );
        final roomPayload = jsonEncode(<String, dynamic>{
          'exp': now.millisecondsSinceEpoch ~/ 1000 + 300,
          'iat': now.millisecondsSinceEpoch ~/ 1000,
          'jti': 'room-jti',
          'nonce': 'room-nonce',
          'peer': 'dev-b',
          'room': 'dev-a|dev-c',
          'self': 'dev-a',
          'v': 1,
        });
        final roomPayloadBytes = utf8.encode(roomPayload);
        final roomSignature = await issuerCrypto.sign(roomPayloadBytes);
        final roomToken =
            '${base64Url.encode(roomPayloadBytes).replaceAll('=', '')}.'
            '${base64Url.encode(roomSignature).replaceAll('=', '')}';
        expect(
          await _connectStatus(
            '$base?self=dev-a&peer=dev-b&token=${Uri.encodeQueryComponent(roomToken)}',
          ),
          403,
        );
        // Токен выписан на другое устройство -> 403.
        final wrongDevice = await CloudAccessToken.issue(
          crypto: issuerCrypto,
          selfDeviceId: 'dev-x',
          peerDeviceId: 'dev-b',
          clock: () => now,
        );
        expect(
          await _connectStatus(
            '$base?self=dev-a&peer=dev-b&token=${Uri.encodeQueryComponent(wrongDevice.token)}',
          ),
          403,
        );
        // Подпись чужим ключом -> 401.
        final badSig = await CloudAccessToken.issue(
          crypto: otherCrypto,
          selfDeviceId: 'dev-a',
          peerDeviceId: 'dev-b',
          clock: () => now,
        );
        expect(
          await _connectStatus(
            '$base?self=dev-a&peer=dev-b&token=${Uri.encodeQueryComponent(badSig.token)}',
          ),
          401,
        );
        // Просроченный токен -> 401.
        final expired = await CloudAccessToken.issue(
          crypto: issuerCrypto,
          selfDeviceId: 'dev-a',
          peerDeviceId: 'dev-b',
          ttl: const Duration(seconds: 1),
          clock: () => now.subtract(const Duration(minutes: 1)),
        );
        expect(
          await _connectStatus(
            '$base?self=dev-a&peer=dev-b&token=${Uri.encodeQueryComponent(expired.token)}',
          ),
          401,
        );
        // Неверная схема Authorization -> 401.
        expect(
          await _connectStatus(
            '$base?self=dev-a&peer=dev-b',
            headers: <String, dynamic>{'Authorization': 'Basic abc'},
          ),
          401,
        );

        final health = jsonDecode(
          (await _httpGet(port, '/health')).body,
        ) as Map<String, dynamic>;
        expect(health['authRequired'], isTrue);
        expect(health['authFailuresTotal'], 8);
        final metrics = await _httpGet(port, '/metrics');
        expect(metrics.body, contains('lansync_relay_auth_required 1'));
        expect(
          metrics.body,
          contains('lansync_relay_auth_failures_total{reason="missing"} 1'),
        );
        expect(
          metrics.body,
          contains(
            'lansync_relay_auth_failures_total{reason="bad_signature"} 1',
          ),
        );
        expect(
          metrics.body,
          contains('lansync_relay_auth_failures_total{reason="expired"} 1'),
        );
        expect(
          metrics.body,
          contains(
            'lansync_relay_auth_failures_total{reason="room_mismatch"} 1',
          ),
        );
        expect(
          metrics.body,
          contains(
            'lansync_relay_auth_failures_total{reason="device_mismatch"} 2',
          ),
        );
        expect(
          metrics.body,
          contains('lansync_relay_auth_failures_total{reason="malformed"} 2'),
        );
        expect(
          metrics.body,
          contains('lansync_relay_rejected_total{reason="auth_failed"} 8'),
        );
        for (final requiredToken in <String>[
          wrongPeer.token,
          wrongDevice.token,
          roomToken,
          badSig.token,
          expired.token,
        ]) {
          expect(logs.any((line) => line.contains(requiredToken)), isFalse);
        }
        expect(
          logs.any((line) => line.contains(issuer.ed25519PublicKeyBase64)),
          isFalse,
        );
        expect(logs.any((line) => line.contains('dev-a')), isFalse);
      } finally {
        await relay.stop();
      }
    });

    test('принимает валидные токены (query и Bearer), пересылает кадры и учитывает несколько ключей', () async {
      final issuerCrypto = CryptoService(secretStore: InMemorySecretStore());
      final issuer = await issuerCrypto.loadOrCreateIdentity();
      final secondCrypto = CryptoService(secretStore: InMemorySecretStore());
      final second = await secondCrypto.loadOrCreateIdentity();
      final now = DateTime.utc(2026, 12, 29, 12, 0, 0);
      final relay = RelayServer(
        host: '127.0.0.1',
        port: 0,
        authPublicKey:
            '${issuer.ed25519PublicKeyBase64},${second.ed25519PublicKeyBase64}',
        clock: () => now,
        pingInterval: Duration.zero,
      );
      await relay.start();
      final port = relay.boundPort;
      WebSocket? a;
      WebSocket? b;
      try {
        final tokenAb = await CloudAccessToken.issue(
          crypto: issuerCrypto,
          selfDeviceId: 'dev-a',
          peerDeviceId: 'dev-b',
          clock: () => now,
        );
        final tokenBa = await CloudAccessToken.issue(
          crypto: secondCrypto,
          selfDeviceId: 'dev-b',
          peerDeviceId: 'dev-a',
          clock: () => now,
        );
        a = await WebSocket.connect(
          'ws://127.0.0.1:$port/ws?self=dev-a&peer=dev-b'
          '&token=${Uri.encodeQueryComponent(tokenAb.token)}',
        );
        b = await WebSocket.connect(
          'ws://127.0.0.1:$port/ws?self=dev-b&peer=dev-a',
          headers: <String, dynamic>{
            'Authorization': 'Bearer ${tokenBa.token}',
          },
        );
        final aMessages = <Object?>[];
        final bMessages = <Object?>[];
        final aSub = a.listen(aMessages.add);
        final bSub = b.listen(bMessages.add);
        a.add('hello-from-a');
        b.add(utf8.encode('hello-from-b'));
        final deadline = DateTime.now().add(const Duration(seconds: 4));
        while ((aMessages.isEmpty || bMessages.isEmpty) &&
            DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        expect(bMessages, contains('hello-from-a'));
        expect(aMessages.single, equals(utf8.encode('hello-from-b')));
        expect(relay.framesForwarded, 2);
        await aSub.cancel();
        await bSub.cancel();
        await a.close(1000, 'done');
        await b.close(1000, 'done');
        a = null;
        b = null;
        final metrics = await _httpGet(port, '/metrics');
        expect(metrics.body, contains('lansync_relay_auth_required 1'));
        expect(relay.framesForwarded, 2);
        final health = jsonDecode(
          (await _httpGet(port, '/health')).body,
        ) as Map<String, dynamic>;
        expect(health['authFailuresTotal'], 0);
      } finally {
        try {
          await a?.close();
        } catch (_) {}
        try {
          await b?.close();
        } catch (_) {}
        await relay.stop();
      }
    });
  });
}
