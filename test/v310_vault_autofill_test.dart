import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/vault/passwords/password_vault_service.dart';
import 'package:lan_sync/vault/passwords/totp.dart';
import 'package:lan_sync/vault/vault_bridge_service.dart';
import 'package:pointycastle/export.dart' as pc;

class _HttpResult {
  const _HttpResult({
    required this.status,
    required this.body,
    required this.headers,
  });

  final int status;
  final String body;
  final Map<String, String> headers;

  Map<String, dynamic> get json => jsonDecode(body) as Map<String, dynamic>;
}

class _TestEnv {
  _TestEnv({
    required this.db,
    required this.vault,
    required this.bridge,
    required this.client,
    required this.token,
    required this.login,
    required this.otherLogin,
    required this.userInfoLogin,
    required this.totp,
    required this.cardNote,
    required this.addressNote,
    required this.passkey,
    required this.otherPasskey,
    required this.fixedNow,
  });

  final AppDatabase db;
  final PasswordVaultService vault;
  final VaultBridgeService bridge;
  final HttpClient client;
  final String token;
  final PasswordEntry login;
  final PasswordEntry otherLogin;
  final PasswordEntry userInfoLogin;
  final TotpItem totp;
  final VaultNote cardNote;
  final VaultNote addressNote;
  final PasskeyEntry passkey;
  final PasskeyEntry otherPasskey;
  final DateTime fixedNow;

  String get base => 'http://127.0.0.1:${bridge.boundPort}';
}

Future<_HttpResult> _request(
  HttpClient client,
  String method,
  String url, {
  Map<String, String>? headers,
  String? body,
}) async {
  final request = method == 'POST'
      ? await client.postUrl(Uri.parse(url))
      : await client.getUrl(Uri.parse(url));
  if (headers != null) {
    headers.forEach(request.headers.set);
  }
  if (body != null) {
    request.headers.contentType = ContentType.json;
    request.write(body);
  }
  final response = await request.close();
  final text = await response.transform(utf8.decoder).join();
  final headerMap = <String, String>{};
  response.headers.forEach((name, values) {
    headerMap[name.toLowerCase()] = values.join(', ');
  });
  return _HttpResult(
    status: response.statusCode,
    body: text,
    headers: headerMap,
  );
}

Future<_TestEnv> _createEnv({
  int maxFailedAuthPerMinute = 10,
  int maxBodyBytes = 64 * 1024,
  int maxQueryLength = 2048,
}) async {
  final db = AppDatabase(NativeDatabase.memory());
  final store = InMemorySecretStore();
  final vault = PasswordVaultService(
    db: db,
    crypto: CryptoService(secretStore: store),
    secretStore: store,
    recoveryIterations: 1000,
  );
  final fixedNow = DateTime.utc(2026, 1, 1, 12, 0, 0);
  final bridge = VaultBridgeService(
    db: db,
    vault: vault,
    bindAddress: InternetAddress.loopbackIPv4,
    portOverride: 0,
    clock: () => fixedNow,
    maxFailedAuthPerMinute: maxFailedAuthPerMinute,
    maxBodyBytes: maxBodyBytes,
    maxQueryLength: maxQueryLength,
  );
  await vault.createVault();
  await vault.confirmRecoveryKeySaved();
  final login = await vault.saveEntry(
    title: 'Example',
    username: 'alice',
    password: 'super-secret-password-123',
    url: 'https://example.com/login',
  );
  final otherLogin = await vault.saveEntry(
    title: 'Other',
    username: 'bob',
    password: 'other-password-456',
    url: 'https://other.test/login',
  );
  final userInfoLogin = await vault.saveEntry(
    title: 'Userinfo trap',
    username: 'trap',
    password: 'trap-password-789',
    url: 'https://example.com@evil.com/login',
  );
  final totp = await vault.saveTotpItem(
    issuer: 'Example',
    account: 'alice',
    secret: 'JBSWY3DPEHPK3PXP',
  );
  final cardNote = await vault.saveNote(
    title: 'Банковская карта',
    content:
        'Банк: Тест Банк\n'
        'Номер карты: 4111 1111 1111 1111\n'
        'Срок действия: 12/29\n'
        'Владелец: IVAN PETROV\n'
        'CVV: 321\n'
        'PIN: 9999',
  );
  final addressNote = await vault.saveNote(
    title: 'Адрес',
    content:
        'ФИО: Иван Иванов\n'
        'Адрес: г. Москва, ул. Тестовая, д. 1\n'
        'Город: Москва\n'
        'Индекс: 123456\n'
        'Телефон: +7 999 123-45-67\n'
        'Email: ivan@example.com',
  );
  final passkey = await vault.createPasskey(
    rpId: 'example.com',
    rpName: 'Example',
    username: 'alice',
    userId: 'user-1',
  );
  final otherPasskey = await vault.createPasskey(
    rpId: 'other.test',
    rpName: 'Other',
    username: 'bob',
  );
  final token = await bridge.setEnabled(true);
  final client = HttpClient();
  return _TestEnv(
    db: db,
    vault: vault,
    bridge: bridge,
    client: client,
    token: token,
    login: login,
    otherLogin: otherLogin,
    userInfoLogin: userInfoLogin,
    totp: totp,
    cardNote: cardNote,
    addressNote: addressNote,
    passkey: passkey,
    otherPasskey: otherPasskey,
    fixedNow: fixedNow,
  );
}

Future<void> _disposeEnv(_TestEnv env) async {
  env.client.close(force: true);
  await env.bridge.dispose();
  env.vault.dispose();
  await env.db.close();
}

Uint8List _decodeB64Url(String raw) {
  return Uint8List.fromList(base64Url.decode(base64Url.normalize(raw)));
}

(BigInt, BigInt) _parseDerSignature(Uint8List der) {
  expect(der[0], 0x30);
  expect(der[1], der.length - 2);
  var offset = 2;
  BigInt readInt() {
    expect(der[offset], 0x02);
    final length = der[offset + 1];
    final bytes = der.sublist(offset + 2, offset + 2 + length);
    offset += 2 + length;
    var value = BigInt.zero;
    for (final byte in bytes) {
      value = (value << 8) | BigInt.from(byte);
    }
    return value;
  }

  final r = readInt();
  final s = readInt();
  expect(offset, der.length);
  return (r, s);
}

bool _verifyEs256(
  Uint8List publicKeyBytes,
  Uint8List message,
  Uint8List derSignature,
) {
  final curve = pc.ECCurve_prime256v1();
  final point = curve.curve.decodePoint(publicKeyBytes);
  final publicKey = pc.ECPublicKey(point, curve);
  final verifier = pc.ECDSASigner(
    pc.SHA256Digest(),
    pc.HMac(pc.SHA256Digest(), 64),
  );
  verifier.init(false, pc.PublicKeyParameter<pc.ECPublicKey>(publicKey));
  final (r, s) = _parseDerSignature(derSignature);
  return verifier.verifySignature(message, pc.ECSignature(r, s));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('VaultBridgeService v2', () {
    late HttpOverrides? previousHttpOverrides;
    late _TestEnv env;

    setUp(() async {
      previousHttpOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      env = await _createEnv();
    });

    tearDown(() async {
      await _disposeEnv(env);
      HttpOverrides.global = previousHttpOverrides;
    });

    test('ping: API v2, capabilities и security-заголовки', () async {
      final result = await _request(
        env.client,
        'GET',
        '${env.base}/api/ping?token=${env.token}',
        headers: <String, String>{'origin': 'chrome-extension://abcdef'},
      );
      expect(result.status, 200);
      expect(result.json['ok'], isTrue);
      expect(result.json['version'], 2);
      expect(result.json['apiVersion'], 2);
      expect(result.json['initialized'], isTrue);
      final capabilities = result.json['capabilities'] as Map<String, dynamic>;
      expect(capabilities['login'], isTrue);
      expect(capabilities['totp'], isTrue);
      expect(capabilities['card'], isTrue);
      expect(capabilities['address'], isTrue);
      expect(capabilities['passkey'], isTrue);
      expect(capabilities['notes'], isTrue);
      expect(
        result.headers['access-control-allow-origin'],
        'chrome-extension://abcdef',
      );
      expect(result.headers['cache-control'], 'no-store');
      expect(result.headers['x-content-type-options'], 'nosniff');
      expect(result.headers['referrer-policy'], 'no-referrer');
      expect(result.headers['x-frame-options'], 'DENY');
      expect(
        result.headers['content-security-policy'],
        contains("default-src 'none'"),
      );

      // Сторонний origin и неверный токен отклоняются.
      final evilOrigin = await _request(
        env.client,
        'GET',
        '${env.base}/api/ping?token=${env.token}',
        headers: <String, String>{'origin': 'https://evil.example'},
      );
      expect(evilOrigin.status, 403);
      expect(evilOrigin.headers['access-control-allow-origin'], isNull);
      final badToken = await _request(
        env.client,
        'GET',
        '${env.base}/api/ping?token=wrong-token',
      );
      expect(badToken.status, 403);
    });

    test('entries: маскирование, фильтр домена и отсутствие секретов', () async {
      final result = await _request(
        env.client,
        'GET',
        '${env.base}/api/entries?token=${env.token}&domain=example.com',
      );
      expect(result.status, 200);
      expect(result.json['ok'], isTrue);
      final entries = (result.json['entries'] as List<dynamic>)
          .cast<Map<String, dynamic>>();
      final loginEntry = entries.firstWhere(
        (item) => item['id'] == env.login.id,
      );
      expect(loginEntry['kind'], 'login');
      expect(loginEntry['title'], 'Example');
      expect(loginEntry['hasTotp'], isTrue);
      expect(loginEntry['hasPasskey'], isTrue);
      expect(loginEntry.containsKey('password'), isFalse);

      final cardEntry = entries.firstWhere(
        (item) => item['id'] == env.cardNote.id,
      );
      expect(cardEntry['kind'], 'card');
      final card = cardEntry['card'] as Map<String, dynamic>;
      expect(card['maskedNumber'], '•••• •••• •••• 1111');
      expect(card['hasCvv'], isTrue);
      expect(card['maskedHolder'], isNot(contains('IVAN PETROV')));

      final addressEntry = entries.firstWhere(
        (item) => item['id'] == env.addressNote.id,
      );
      expect(addressEntry['kind'], 'address');
      final address = addressEntry['address'] as Map<String, dynamic>;
      expect(address['maskedEmail'], 'i•••@example.com');
      expect(address['maskedPhone'], '•••4567');
      expect(address['maskedName'], isNot(contains('Иван Иванов')));

      final passkeyEntry = entries.firstWhere(
        (item) => item['id'] == env.passkey.id,
      );
      expect(passkeyEntry['kind'], 'passkey');
      expect(passkeyEntry['hasPasskey'], isTrue);
      expect(entries.any((item) => item['id'] == env.otherLogin.id), isFalse);
      expect(entries.any((item) => item['id'] == env.otherPasskey.id), isFalse);
      expect(
        entries.any((item) => item['id'] == env.userInfoLogin.id),
        isFalse,
      );

      // В ответе нет паролей, TOTP-секрета, CVV/PIN и приватных ключей.
      final raw = result.body;
      expect(raw, isNot(contains('super-secret-password-123')));
      expect(raw, isNot(contains('other-password-456')));
      expect(raw, isNot(contains('JBSWY3DPEHPK3PXP')));
      expect(raw, isNot(contains('4111 1111 1111 1111')));
      expect(raw, isNot(contains('4111111111111111')));
      expect(raw, isNot(contains('"cvv"')));
      expect(raw, isNot(contains('"pin"')));
      expect(card.containsKey('cvv'), isFalse);
      expect(card.containsKey('pin'), isFalse);
      expect(raw, isNot(contains(env.passkey.encryptedPrivateKey)));
      expect(raw, isNot(contains('encryptedPrivateKey')));

      // Без домена логины и passkeys не раскрываются.
      final noDomain = await _request(
        env.client,
        'GET',
        '${env.base}/api/entries?token=${env.token}',
      );
      expect(noDomain.status, 200);
      final noDomainEntries = (noDomain.json['entries'] as List<dynamic>)
          .cast<Map<String, dynamic>>();
      expect(noDomainEntries.any((item) => item['kind'] == 'login'), isFalse);
      expect(noDomainEntries.any((item) => item['kind'] == 'passkey'), isFalse);
      expect(noDomainEntries.any((item) => item['kind'] == 'card'), isTrue);

      // Поиск q.
      final search = await _request(
        env.client,
        'GET',
        '${env.base}/api/entries?token=${env.token}&domain=example.com&q=example',
      );
      expect(search.status, 200);
      final searchEntries = (search.json['entries'] as List<dynamic>)
          .cast<Map<String, dynamic>>();
      expect(searchEntries.any((item) => item['id'] == env.login.id), isTrue);
      expect(
        searchEntries.any((item) => item['id'] == env.otherLogin.id),
        isFalse,
      );

      // Некорректный домен.
      final badDomain = await _request(
        env.client,
        'GET',
        '${env.base}/api/entries?token=${env.token}&domain=${Uri.encodeQueryComponent('https://example.com')}',
      );
      expect(badDomain.status, 400);
    });

    test('password: origin binding, поддомены, userinfo и IDN', () async {
      Future<_HttpResult> getPassword(
        String id,
        String domain, {
        String? token,
      }) {
        final encoded = Uri.encodeQueryComponent(domain);
        return _request(
          env.client,
          'GET',
          '${env.base}/api/password?token=${token ?? env.token}&id=${Uri.encodeQueryComponent(id)}&domain=$encoded',
        );
      }

      final own = await getPassword(env.login.id, 'example.com');
      expect(own.status, 200);
      expect(own.json['password'], 'super-secret-password-123');
      expect(own.json['username'], 'alice');

      final sub = await getPassword(env.login.id, 'login.example.com');
      expect(sub.status, 200);

      expect((await getPassword(env.login.id, 'evil.com')).status, 403);
      expect((await getPassword(env.login.id, 'notexample.com')).status, 403);
      expect((await getPassword(env.login.id, 'evil-example.com')).status, 403);
      expect((await getPassword(env.login.id, '')).status, 400);
      expect(
        (await getPassword(env.login.id, 'example.com@evil.com')).status,
        400,
      );
      expect(
        (await getPassword(env.login.id, 'https://example.com')).status,
        400,
      );
      expect(
        (await getPassword(
          env.login.id,
          'https://example.com@evil.com',
        )).status,
        400,
      );
      expect((await getPassword(env.login.id, 'exаmple.com')).status, 400);
      expect((await getPassword(env.login.id, 'пример.рф')).status, 400);
      expect(
        (await getPassword(env.login.id, 'xn--e1afmkfd.xn--p1ai')).status,
        403,
      );
      expect(
        (await getPassword(
          env.login.id,
          'example.com',
          token: 'bad-token',
        )).status,
        403,
      );
      // Запись с userinfo в URL не привязана к домену.
      expect((await getPassword(env.userInfoLogin.id, 'evil.com')).status, 403);
      // Карта и passkey не отдают пароль.
      expect((await getPassword(env.cardNote.id, 'example.com')).status, 403);
      expect((await getPassword(env.passkey.id, 'example.com')).status, 403);
      expect((await getPassword('missing-id', 'example.com')).status, 404);
    });

    test('totp: код для своего домена, чужой домен отклоняется', () async {
      final result = await _request(
        env.client,
        'GET',
        '${env.base}/api/totp?token=${env.token}&id=${env.login.id}&domain=example.com',
      );
      expect(result.status, 200);
      expect(result.json['ok'], isTrue);
      final expected = TotpGenerator.current(
        env.totp.secret,
        now: env.fixedNow,
        algorithm: env.totp.algorithm,
        digits: env.totp.digits,
        period: env.totp.period,
      );
      expect(result.json['code'], expected.code);
      expect(result.json['remainingSeconds'], expected.remainingSeconds);
      expect(result.json['period'], 30);
      expect(result.body, isNot(contains('JBSWY3DPEHPK3PXP')));

      final sub = await _request(
        env.client,
        'GET',
        '${env.base}/api/totp?token=${env.token}&id=${env.login.id}&domain=login.example.com',
      );
      expect(sub.status, 200);

      final wrongDomain = await _request(
        env.client,
        'GET',
        '${env.base}/api/totp?token=${env.token}&id=${env.login.id}&domain=evil.com',
      );
      expect(wrongDomain.status, 403);
      final emptyDomain = await _request(
        env.client,
        'GET',
        '${env.base}/api/totp?token=${env.token}&id=${env.login.id}',
      );
      expect(emptyDomain.status, 400);
      final card = await _request(
        env.client,
        'GET',
        '${env.base}/api/totp?token=${env.token}&id=${env.cardNote.id}&domain=example.com',
      );
      expect(card.status, 403);
      final missing = await _request(
        env.client,
        'GET',
        '${env.base}/api/totp?token=${env.token}&id=missing&domain=example.com',
      );
      expect(missing.status, 404);

      // Прямой id TOTP-записи с совпадающим issuer.
      final direct = await _request(
        env.client,
        'GET',
        '${env.base}/api/totp?token=${env.token}&id=${env.totp.id}&domain=example.com',
      );
      expect(direct.status, 200);
      expect(direct.json['code'], expected.code);
      final directWrong = await _request(
        env.client,
        'GET',
        '${env.base}/api/totp?token=${env.token}&id=${env.totp.id}&domain=evil.com',
      );
      expect(directWrong.status, 403);
    });

    test('card и address из защищённых заметок; CVV только по revealCvv=1', () async {
      final card = await _request(
        env.client,
        'GET',
        '${env.base}/api/card?token=${env.token}&id=${env.cardNote.id}&domain=example.com',
      );
      expect(card.status, 200);
      expect(card.json['number'], '4111 1111 1111 1111');
      expect(card.json['expiry'], '12/29');
      expect(card.json['holder'], 'IVAN PETROV');
      expect(card.json['bank'], 'Тест Банк');
      expect(card.json['hasCvv'], isTrue);
      expect(card.json.containsKey('cvv'), isFalse);
      expect(card.body, isNot(contains('9999')));

      final cardWithCvv = await _request(
        env.client,
        'GET',
        '${env.base}/api/card?token=${env.token}&id=${env.cardNote.id}&domain=example.com&revealCvv=1',
      );
      expect(cardWithCvv.status, 200);
      expect(cardWithCvv.json['cvv'], '321');
      expect(cardWithCvv.body, isNot(contains('9999')));

      final cardWrongKind = await _request(
        env.client,
        'GET',
        '${env.base}/api/card?token=${env.token}&id=${env.login.id}&domain=example.com',
      );
      expect(cardWrongKind.status, 403);
      final cardBadDomain = await _request(
        env.client,
        'GET',
        '${env.base}/api/card?token=${env.token}&id=${env.cardNote.id}&domain=evil@example.com',
      );
      expect(cardBadDomain.status, 400);

      final address = await _request(
        env.client,
        'GET',
        '${env.base}/api/address?token=${env.token}&id=${env.addressNote.id}&domain=example.com',
      );
      expect(address.status, 200);
      expect(address.json['fullName'], 'Иван Иванов');
      expect(address.json['address'], 'г. Москва, ул. Тестовая, д. 1');
      expect(address.json['city'], 'Москва');
      expect(address.json['postalCode'], '123456');
      expect(address.json['phone'], '+7 999 123-45-67');
      expect(address.json['email'], 'ivan@example.com');

      final addressWrongKind = await _request(
        env.client,
        'GET',
        '${env.base}/api/address?token=${env.token}&id=${env.cardNote.id}&domain=example.com',
      );
      expect(addressWrongKind.status, 403);
      final addressEmptyDomain = await _request(
        env.client,
        'GET',
        '${env.base}/api/address?token=${env.token}&id=${env.addressNote.id}',
      );
      expect(addressEmptyDomain.status, 400);
    });

    test('passkeys: список только для своего rpId/домена, без приватного ключа', () async {
      final result = await _request(
        env.client,
        'GET',
        '${env.base}/api/passkeys?token=${env.token}&rpId=example.com&domain=login.example.com',
      );
      expect(result.status, 200);
      final passkeys = (result.json['passkeys'] as List<dynamic>)
          .cast<Map<String, dynamic>>();
      expect(passkeys.length, 1);
      final item = passkeys.single;
      expect(item['credentialId'], env.passkey.credentialId);
      expect(item['rpId'], 'example.com');
      expect(item['username'], 'alice');
      expect(item['publicKey'], env.passkey.publicKey);
      expect(item['algorithm'], 'ES256');
      expect(item['signCount'], 0);
      expect(item.containsKey('encryptedPrivateKey'), isFalse);
      expect(result.body, isNot(contains(env.passkey.encryptedPrivateKey)));
      expect(result.body, isNot(contains('privatePayload')));

      final wrongRpId = await _request(
        env.client,
        'GET',
        '${env.base}/api/passkeys?token=${env.token}&rpId=other.test&domain=example.com',
      );
      expect(wrongRpId.status, 403);
      final invalidRpId = await _request(
        env.client,
        'GET',
        '${env.base}/api/passkeys?token=${env.token}&rpId=com&domain=example.com',
      );
      expect(invalidRpId.status, 400);
      final missing = await _request(
        env.client,
        'GET',
        '${env.base}/api/passkeys?token=${env.token}&domain=example.com',
      );
      expect(missing.status, 400);

      final other = await _request(
        env.client,
        'GET',
        '${env.base}/api/passkeys?token=${env.token}&rpId=other.test&domain=other.test',
      );
      expect(other.status, 200);
      final otherList = (other.json['passkeys'] as List<dynamic>)
          .cast<Map<String, dynamic>>();
      expect(otherList.single['credentialId'], env.otherPasskey.credentialId);
    });

    test('passkey assertion: подпись ES256 DER, rpIdHash, flags, signCount++ и отказы', () async {
      final challengeBytes = Uint8List.fromList(
        List<int>.generate(32, (index) => index + 1),
      );
      final challenge = base64UrlEncode(challengeBytes).replaceAll('=', '');
      final body = jsonEncode(<String, dynamic>{
        'id': env.passkey.id,
        'rpId': 'example.com',
        'domain': 'example.com',
        'challenge': challenge,
        'origin': 'https://example.com',
      });
      final result = await _request(
        env.client,
        'POST',
        '${env.base}/api/passkey/assertion?token=${env.token}',
        headers: <String, String>{'origin': 'chrome-extension://abcdef'},
        body: body,
      );
      expect(result.status, 200);
      expect(result.json['ok'], isTrue);
      expect(result.json['credentialId'], env.passkey.credentialId);
      expect(result.json['rpId'], 'example.com');
      expect(result.json['signCount'], 1);
      expect(result.json['algorithm'], 'ES256');
      expect(result.headers['cache-control'], 'no-store');

      final authData = _decodeB64Url(
        result.json['authenticatorData'] as String,
      );
      final clientDataBytes = _decodeB64Url(
        result.json['clientDataJSON'] as String,
      );
      final signature = _decodeB64Url(result.json['signature'] as String);
      expect(authData.length, 37);
      expect(
        authData.sublist(0, 32),
        crypto.sha256.convert(utf8.encode('example.com')).bytes,
      );
      expect(authData[32], 0x05);
      expect(
        (authData[33] << 24) |
            (authData[34] << 16) |
            (authData[35] << 8) |
            authData[36],
        1,
      );
      final clientData =
          jsonDecode(utf8.decode(clientDataBytes)) as Map<String, dynamic>;
      expect(clientData['type'], 'webauthn.get');
      expect(clientData['challenge'], challenge);
      expect(clientData['origin'], 'https://example.com');
      expect(clientData['crossOrigin'], isFalse);

      final clientDataHash = crypto.sha256.convert(clientDataBytes).bytes;
      final signed = Uint8List.fromList(<int>[...authData, ...clientDataHash]);
      final publicKeyBytes = _decodeB64Url(env.passkey.publicKey);
      expect(publicKeyBytes.length, 65);
      expect(publicKeyBytes[0], 0x04);
      expect(_verifyEs256(publicKeyBytes, signed, signature), isTrue);
      // Подпись должна быть DER (начинается с 0x30).
      expect(signature[0], 0x30);
      expect(signature.length, greaterThan(64));

      // Счётчик подписей обновлён в БД.
      final updated = await env.db.getPasskeyEntry(env.passkey.id);
      expect(updated?.signCount, 1);

      // Вторая подпись увеличивает signCount до 2.
      final second = await _request(
        env.client,
        'POST',
        '${env.base}/api/passkey/assertion?token=${env.token}',
        body: body,
      );
      expect(second.status, 200);
      expect(second.json['signCount'], 2);
      expect((await env.db.getPasskeyEntry(env.passkey.id))?.signCount, 2);

      // Чужой rpId/домен/origin.
      final wrongRp = await _request(
        env.client,
        'POST',
        '${env.base}/api/passkey/assertion?token=${env.token}',
        body: jsonEncode(<String, dynamic>{
          'id': env.passkey.id,
          'rpId': 'other.test',
          'domain': 'example.com',
          'challenge': challenge,
          'origin': 'https://example.com',
        }),
      );
      expect(wrongRp.status, 403);
      final wrongDomain = await _request(
        env.client,
        'POST',
        '${env.base}/api/passkey/assertion?token=${env.token}',
        body: jsonEncode(<String, dynamic>{
          'id': env.passkey.id,
          'rpId': 'example.com',
          'domain': 'evil.com',
          'challenge': challenge,
          'origin': 'https://evil.com',
        }),
      );
      expect(wrongDomain.status, 403);
      final wrongOrigin = await _request(
        env.client,
        'POST',
        '${env.base}/api/passkey/assertion?token=${env.token}',
        body: jsonEncode(<String, dynamic>{
          'id': env.passkey.id,
          'rpId': 'example.com',
          'domain': 'example.com',
          'challenge': challenge,
          'origin': 'https://evil.com',
        }),
      );
      expect(wrongOrigin.status, 403);
      final passkeyOfOtherRp = await _request(
        env.client,
        'POST',
        '${env.base}/api/passkey/assertion?token=${env.token}',
        body: jsonEncode(<String, dynamic>{
          'id': env.otherPasskey.id,
          'rpId': 'example.com',
          'domain': 'example.com',
          'challenge': challenge,
          'origin': 'https://example.com',
        }),
      );
      expect(passkeyOfOtherRp.status, 403);

      // Короткий challenge, неверный clientDataJSON, неизвестный passkey.
      final shortChallenge = base64UrlEncode(List<int>.filled(8, 1))
          .replaceAll('=', '');
      final short = await _request(
        env.client,
        'POST',
        '${env.base}/api/passkey/assertion?token=${env.token}',
        body: jsonEncode(<String, dynamic>{
          'id': env.passkey.id,
          'rpId': 'example.com',
          'domain': 'example.com',
          'challenge': shortChallenge,
          'origin': 'https://example.com',
        }),
      );
      expect(short.status, 400);
      final badClientData = await _request(
        env.client,
        'POST',
        '${env.base}/api/passkey/assertion?token=${env.token}',
        body: jsonEncode(<String, dynamic>{
          'id': env.passkey.id,
          'rpId': 'example.com',
          'domain': 'example.com',
          'challenge': challenge,
          'origin': 'https://example.com',
          'clientDataJSON': base64UrlEncode(
            utf8.encode(
              jsonEncode(<String, dynamic>{
                'type': 'webauthn.get',
                'challenge': shortChallenge,
                'origin': 'https://example.com',
              }),
            ),
          ).replaceAll('=', ''),
        }),
      );
      expect(badClientData.status, 400);
      final unknown = await _request(
        env.client,
        'POST',
        '${env.base}/api/passkey/assertion?token=${env.token}',
        body: jsonEncode(<String, dynamic>{
          'id': 'missing-passkey',
          'rpId': 'example.com',
          'domain': 'example.com',
          'challenge': challenge,
          'origin': 'https://example.com',
        }),
      );
      expect(unknown.status, 404);
      final malformed = await _request(
        env.client,
        'POST',
        '${env.base}/api/passkey/assertion?token=${env.token}',
        body: 'not-json',
      );
      expect(malformed.status, 400);
      final badToken = await _request(
        env.client,
        'POST',
        '${env.base}/api/passkey/assertion?token=wrong',
        body: body,
      );
      expect(badToken.status, 403);
    });

    test('лимиты длины запроса и тела, ошибки без секретов', () async {
      final longQuery = 'a' * 2100;
      final tooLong = await _request(
        env.client,
        'GET',
        '${env.base}/api/entries?token=${env.token}&q=$longQuery',
      );
      expect(tooLong.status, 414);

      final bigBody = jsonEncode(<String, dynamic>{'data': 'x' * 70000});
      final tooBig = await _request(
        env.client,
        'POST',
        '${env.base}/api/passkey/assertion?token=${env.token}',
        body: bigBody,
      );
      expect(tooBig.status, 413);
      expect(tooBig.body, isNot(contains('super-secret')));

      final logs = await env.db.getLogs();
      final joined = logs.map((row) => row.message).join('\n');
      expect(joined, isNot(contains('super-secret-password-123')));
      expect(joined, isNot(contains('other-password-456')));
      expect(joined, isNot(contains('JBSWY3DPEHPK3PXP')));
      expect(joined, isNot(contains(env.passkey.encryptedPrivateKey)));
    });

    test('rate-limit неверных токенов и OPTIONS CORS', () async {
      final env2 = await _createEnv(maxFailedAuthPerMinute: 3);
      try {
        final options = await env2.client.openUrl(
          'OPTIONS',
          Uri.parse('${env2.base}/api/ping'),
        );
        options.headers.set('origin', 'chrome-extension://abcdef');
        options.headers.set('access-control-request-method', 'GET');
        final optionsResponse = await options.close();
        await optionsResponse.drain<void>();
        expect(optionsResponse.statusCode, 200);
        expect(
          optionsResponse.headers.value('access-control-allow-origin'),
          'chrome-extension://abcdef',
        );
        expect(
          optionsResponse.headers.value('access-control-allow-methods'),
          contains('POST'),
        );

        for (var i = 0; i < 3; i++) {
          final bad = await _request(
            env2.client,
            'GET',
            '${env2.base}/api/ping?token=wrong-$i',
          );
          expect(bad.status, 403);
        }
        final blocked = await _request(
          env2.client,
          'GET',
          '${env2.base}/api/ping?token=wrong-again',
        );
        expect(blocked.status, 429);
        // Даже корректный токен временно блокируется с этого IP.
        final blockedValid = await _request(
          env2.client,
          'GET',
          '${env2.base}/api/ping?token=${env2.token}',
        );
        expect(blockedValid.status, 429);
      } finally {
        await _disposeEnv(env2);
      }
    });
  });
}
