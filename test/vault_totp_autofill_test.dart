import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/vault/passwords/password_vault_service.dart';
import 'package:lan_sync/vault/passwords/totp.dart';

void main() {
  group('Автозаполнение Android: buildAutofillPayload', () {
    late AppDatabase db;
    late InMemorySecretStore store;
    late DateTime now;
    late PasswordVaultService vault;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      store = InMemorySecretStore();
      now = DateTime.utc(2025, 1, 1, 12);
      vault = PasswordVaultService(
        db: db,
        crypto: CryptoService(secretStore: store),
        secretStore: store,
        clock: () => now,
        recoveryIterations: 1000,
      );
      await vault.createVault();
      await vault.confirmRecoveryKeySaved();
      await vault.setAutofillEnabled(true);
    });

    tearDown(() async {
      vault.dispose();
      await db.close();
    });

    test('добавляет актуальный TOTP к подходящей записи', () async {
      final entry = await vault.saveEntry(
        title: 'Example',
        username: 'alice',
        password: 'secret',
        url: 'https://example.com/login',
      );
      final totp = await vault.importOtpAuthUri(
        'otpauth://totp/Example:alice?secret=JBSWY3DPEHPK3PXP&issuer=Example',
      );

      final payload = await vault.buildAutofillPayload();
      expect(payload.length, 1);
      final item = payload.single;
      expect(item['title'], entry.title);
      expect(item['username'], 'alice');
      expect(item['password'], 'secret');
      expect(item['url'], 'https://example.com/login');
      expect(item['totp'], matches(RegExp(r'^\d{6}$')));
      final expected = TotpGenerator.current(
        totp.secret,
        now: now,
        algorithm: totp.algorithm,
        digits: totp.digits,
        period: totp.period,
      ).code;
      expect(item['totp'], expected);
    });

    test(
      'TOTP с другим issuer/account не привязывается к чужой записи',
      () async {
        await vault.saveEntry(
          title: 'Example',
          username: 'alice',
          password: 'secret',
          url: 'https://example.com/login',
        );
        await vault.importOtpAuthUri(
          'otpauth://totp/Other:bob?secret=JBSWY3DPEHPK3PXP&issuer=Other',
        );

        final payload = await vault.buildAutofillPayload();
        expect(payload.length, 1);
        expect(payload.single.containsKey('totp'), isFalse);
      },
    );

    test('запись без подходящего TOTP не содержит поле totp', () async {
      await vault.saveEntry(
        title: 'Other',
        username: 'bob',
        password: 'secret2',
        url: 'https://other.test',
      );
      await vault.importOtpAuthUri(
        'otpauth://totp/Example:alice?secret=JBSWY3DPEHPK3PXP&issuer=Example',
      );

      final payload = await vault.buildAutofillPayload();
      expect(payload.length, 1);
      expect(payload.single['title'], 'Other');
      expect(payload.single.containsKey('totp'), isFalse);
    });

    test('при выключенном автозаполнении возвращает пустой список', () async {
      await vault.saveEntry(
        title: 'Example',
        username: 'alice',
        password: 'secret',
        url: 'https://example.com/login',
      );
      await vault.importOtpAuthUri(
        'otpauth://totp/Example:alice?secret=JBSWY3DPEHPK3PXP&issuer=Example',
      );
      expect((await vault.buildAutofillPayload()).length, 1);

      await vault.setAutofillEnabled(false);
      expect(await vault.buildAutofillPayload(), isEmpty);
    });

    test('без мастер-ключа возвращает пустой список', () async {
      final localDb = AppDatabase(NativeDatabase.memory());
      final localStore = InMemorySecretStore();
      final localVault = PasswordVaultService(
        db: localDb,
        crypto: CryptoService(secretStore: localStore),
        secretStore: localStore,
        clock: () => now,
        recoveryIterations: 1000,
      );
      try {
        await localDb.setKv(KvKeys.autofillEnabled, 'true');
        expect(await localVault.buildAutofillPayload(), isEmpty);
      } finally {
        localVault.dispose();
        await localDb.close();
      }
    });

    test(
      'повреждённая запись пропускается, maxEntries ограничивает выдачу',
      () async {
        await db.upsertPasswordEntry(
          PasswordEntriesCompanion.insert(
            id: 'broken',
            title: const Value('Aaa Broken'),
            username: const Value('broken'),
            encryptedPassword: const Value('!!!not-base64!!!'),
            url: const Value('https://broken.test'),
            updatedAt: now,
          ),
        );
        await vault.saveEntry(
          title: 'Alpha',
          username: 'a',
          password: 'pa',
          url: 'https://a.test',
        );
        await vault.saveEntry(
          title: 'Beta',
          username: 'b',
          password: 'pb',
          url: 'https://b.test',
        );
        await vault.saveEntry(title: 'Empty', username: 'e', password: '');

        final all = await vault.buildAutofillPayload();
        expect(all.map((item) => item['title']), <String>['Alpha', 'Beta']);
        expect(all.any((item) => item['title'] == 'Aaa Broken'), isFalse);
        expect(all.any((item) => item['title'] == 'Empty'), isFalse);

        final limited = await vault.buildAutofillPayload(maxEntries: 1);
        expect(limited.length, 1);
        expect(limited.single['title'], 'Alpha');
      },
    );

    test(
      'сопоставляет TOTP без учёта регистра/пробелов по host и username',
      () async {
        await vault.saveEntry(
          title: 'My Example Account',
          username: 'alice@example.com',
          password: 'secret',
          url: 'https://www.Example.com/login',
        );
        final totp = await vault.saveTotpItem(
          issuer: ' Example ',
          account: ' alice ',
          secret: 'jbsw y3dp ehpk 3pxp',
          digits: 6,
          period: 30,
        );

        final payload = await vault.buildAutofillPayload();
        expect(payload.length, 1);
        final expected = TotpGenerator.current(
          totp.secret,
          now: now,
          digits: totp.digits,
          period: totp.period,
        ).code;
        expect(payload.single['totp'], expected);
      },
    );

    test('удалённая TOTP-запись не используется', () async {
      await vault.saveEntry(
        title: 'Example',
        username: 'alice',
        password: 'secret',
        url: 'https://example.com/login',
      );
      final totp = await vault.importOtpAuthUri(
        'otpauth://totp/Example:alice?secret=JBSWY3DPEHPK3PXP&issuer=Example',
      );
      await vault.deleteTotpItem(totp.id);

      final payload = await vault.buildAutofillPayload();
      expect(payload.length, 1);
      expect(payload.single.containsKey('totp'), isFalse);
    });
  });

  group('HIBP: последние находки для карточки здоровья Vault', () {
    late AppDatabase db;
    late InMemorySecretStore store;
    late DateTime now;
    late PasswordVaultService vault;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      store = InMemorySecretStore();
      now = DateTime.utc(2025, 1, 1, 12);
      vault = PasswordVaultService(
        db: db,
        crypto: CryptoService(secretStore: store),
        secretStore: store,
        clock: () => now,
        recoveryIterations: 1000,
      );
      await vault.createVault();
      await vault.confirmRecoveryKeySaved();
    });

    tearDown(() async {
      vault.dispose();
      await db.close();
    });

    test(
      'lastBreachFindings разбирает JSON и игнорирует повреждённые данные',
      () async {
        await db.setKv(
          KvKeys.breachLastFindings,
          jsonEncode(<dynamic>[
            <String, dynamic>{
              'entryId': 'e1',
              'title': 'Example',
              'username': 'alice',
              'count': 42,
            },
            <String, dynamic>{
              'entryId': 'e2',
              'title': 'Bank',
              'username': 'bob',
              'count': 3,
            },
            'не map',
          ]),
        );
        final findings = await vault.lastBreachFindings();
        expect(findings.length, 2);
        expect(findings[0].entryId, 'e1');
        expect(findings[0].title, 'Example');
        expect(findings[0].username, 'alice');
        expect(findings[0].count, 42);
        expect(findings[1].entryId, 'e2');
        expect(findings[1].title, 'Bank');
        expect(findings[1].username, 'bob');
        expect(findings[1].count, 3);

        await db.setKv(KvKeys.breachLastFindings, '{не json');
        expect(await vault.lastBreachFindings(), isEmpty);

        await db.setKv(KvKeys.breachLastFindings, '{"entryId":"e1"}');
        expect(await vault.lastBreachFindings(), isEmpty);

        await db.setKv(KvKeys.breachLastFindings, '');
        expect(await vault.lastBreachFindings(), isEmpty);
      },
    );

    test('runBackgroundBreachCheck сохраняет находки и время проверки', () async {
      await vault.saveEntry(
        title: 'Example',
        username: 'alice',
        password: 'secret',
        url: 'https://example.com/login',
      );
      final sha1 = crypto.sha1
          .convert(utf8.encode('secret'))
          .toString()
          .toUpperCase();
      final prefix = sha1.substring(0, 5);
      final suffix = sha1.substring(5);
      var requestedPath = '';
      final client = MockClient((request) async {
        requestedPath = request.url.path;
        return http.Response(
          '${suffix.toLowerCase()}:42\r\nFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF:1\r\n',
          200,
        );
      });

      final findings = await vault.runBackgroundBreachCheck(client: client);
      expect(requestedPath, '/range/$prefix');
      expect(findings.length, 1);
      expect(findings.single.title, 'Example');
      expect(findings.single.username, 'alice');
      expect(findings.single.count, 42);

      expect(await vault.lastBreachCheckAt(), now);
      final stored = await vault.lastBreachFindings();
      expect(stored.length, 1);
      expect(stored.single.entryId, findings.single.entryId);
      expect(stored.single.title, 'Example');
      expect(stored.single.username, 'alice');
      expect(stored.single.count, 42);
    });
  });
}
