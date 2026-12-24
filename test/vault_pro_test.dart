import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/vault/passwords/generator_profiles.dart';
import 'package:lan_sync/vault/passwords/passphrase_generator.dart';
import 'package:lan_sync/vault/passwords/password_generator.dart';
import 'package:lan_sync/vault/passwords/password_vault_service.dart';
import 'package:pointycastle/export.dart' as pc;

class _TestVault {
  _TestVault({
    required this.db,
    required this.store,
    required this.vault,
    required this.crypto,
  });

  final AppDatabase db;
  final InMemorySecretStore store;
  final PasswordVaultService vault;
  final CryptoService crypto;

  Future<void> dispose() async {
    vault.dispose();
    await db.close();
  }
}

_TestVault _newVault({
  DateTime Function()? clock,
  int recoveryIterations = 1000,
}) {
  final db = AppDatabase(NativeDatabase.memory());
  final store = InMemorySecretStore();
  final crypto = CryptoService(secretStore: store);
  final vault = PasswordVaultService(
    db: db,
    crypto: crypto,
    secretStore: store,
    clock: clock,
    recoveryIterations: recoveryIterations,
  );
  return _TestVault(db: db, store: store, vault: vault, crypto: crypto);
}

BigInt _bigIntFrom(List<int> bytes) {
  var result = BigInt.zero;
  for (final byte in bytes) {
    result = (result << 8) | BigInt.from(byte & 0xFF);
  }
  return result;
}

bool _verifyPasskeySignature(
  String publicKeyBase64Url,
  List<int> challenge,
  String signatureB64Url,
) {
  final publicBytes = base64Url.decode(base64Url.normalize(publicKeyBase64Url));
  expect(publicBytes.length, 65);
  expect(publicBytes.first, 0x04);
  final x = _bigIntFrom(publicBytes.sublist(1, 33));
  final y = _bigIntFrom(publicBytes.sublist(33, 65));
  final domain = pc.ECCurve_prime256v1();
  final point = domain.curve.createPoint(x, y);
  final verifier = pc.ECDSASigner(
    pc.SHA256Digest(),
    pc.HMac(pc.SHA256Digest(), 64),
  );
  verifier.init(
    false,
    pc.PublicKeyParameter<pc.ECPublicKey>(pc.ECPublicKey(point, domain)),
  );
  final signatureBytes = base64Url.decode(base64Url.normalize(signatureB64Url));
  expect(signatureBytes.length, 64);
  final signature = pc.ECSignature(
    _bigIntFrom(signatureBytes.sublist(0, 32)),
    _bigIntFrom(signatureBytes.sublist(32, 64)),
  );
  return verifier.verifySignature(Uint8List.fromList(challenge), signature);
}

void main() {
  group('Vault Pro: генератор парольных фраз', () {
    test('список слов уникален и состоит из [a-z]', () {
      final words = PassphraseGenerator.words;
      expect(words.length, PassphraseGenerator.wordListSize);
      expect(words.toSet().length, words.length);
      for (final word in words) {
        expect(word, matches(RegExp(r'^[a-z]{3,}$')));
      }
    });

    test('generate: количество слов, разделители, регистр, число', () {
      final generator = PassphraseGenerator(random: Random(42));
      final options = const PassphraseOptions(
        wordCount: 8,
        separator: '-',
        capitalize: true,
        includeNumber: true,
      );
      final phrase = generator.generate(options);
      final parts = phrase.split('-');
      expect(parts.length, 9);
      for (final word in parts.take(8)) {
        expect(word, matches(RegExp(r'^[A-Z][a-z]+$')));
      }
      expect(parts.last, matches(RegExp(r'^\d{1,2}$')));
      expect(parts.take(8).toSet().length, 8);

      for (final separator in PassphraseOptions.allowedSeparators) {
        final value = generator.generate(
          PassphraseOptions(wordCount: 5, separator: separator),
        );
        expect(value.split(separator).length, 5);
      }
      // Нормализация количества слов 4..16.
      expect(
        generator
            .generate(const PassphraseOptions(wordCount: 1))
            .split('-')
            .length,
        4,
      );
      expect(
        generator
            .generate(const PassphraseOptions(wordCount: 99))
            .split('-')
            .length,
        16,
      );
    });

    test('энтропия и детерминизм с Random(seed)', () {
      const options = PassphraseOptions(wordCount: 10, includeNumber: true);
      final bits = PassphraseGenerator.entropyBits(options);
      expect(bits, greaterThan(80));
      expect(
        PassphraseGenerator.entropyBits(const PassphraseOptions(wordCount: 10)),
        closeTo(80, 0.001),
      );
      final a = PassphraseGenerator(random: Random(7)).generate(options);
      final b = PassphraseGenerator(random: Random(7)).generate(options);
      final c = PassphraseGenerator(random: Random(8)).generate(options);
      expect(a, b);
      expect(a, isNot(c));
    });
  });

  group('Vault Pro: профили генератора', () {
    late AppDatabase db;
    late GeneratorProfilesStore store;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      store = GeneratorProfilesStore(
        db: db,
        clock: () => DateTime.utc(2026, 12, 24, 6),
      );
    });

    tearDown(() async {
      await db.close();
    });

    test('add/load/remove/roundtrip пароль и фраза', () async {
      final password = await store.add(
        name: 'Работа',
        kind: GeneratorProfileKind.password,
        passwordOptions: const PasswordGeneratorOptions(
          length: 32,
          includeSymbols: false,
        ),
      );
      final phrase = await store.add(
        name: '',
        kind: GeneratorProfileKind.passphrase,
        passphraseOptions: const PassphraseOptions(
          wordCount: 12,
          separator: '.',
          capitalize: true,
        ),
      );
      expect(password.name, 'Работа');
      expect(phrase.name, GeneratorProfilesStore.defaultProfileName);
      expect(password.id, isNot(phrase.id));

      final loaded = await store.load();
      expect(loaded.length, 2);
      expect(loaded.first.passwordOptions?.length, 32);
      expect(loaded.first.passwordOptions?.includeSymbols, isFalse);
      expect(loaded.last.passphraseOptions?.wordCount, 12);
      expect(loaded.last.passphraseOptions?.separator, '.');
      expect(loaded.last.kind, GeneratorProfileKind.passphrase);

      await store.remove(password.id);
      final after = await store.load();
      expect(after.length, 1);
      expect(after.single.id, phrase.id);
    });

    test('битый JSON и мусорные записи игнорируются', () async {
      await db.setKv(KvKeys.vaultGeneratorProfiles, '{битый json');
      expect(await store.load(), isEmpty);
      await db.setKv(KvKeys.vaultGeneratorProfiles, '{"a":1}');
      expect(await store.load(), isEmpty);
      await db.setKv(
        KvKeys.vaultGeneratorProfiles,
        jsonEncode(<dynamic>[
          'строка',
          <String, dynamic>{'id': 'p1', 'name': 'Без типа'},
          <String, dynamic>{
            'id': 'p2',
            'name': 'Фраза',
            'kind': 'passphrase',
            'passphraseOptions': <String, dynamic>{
              'wordCount': 1000,
              'separator': '?',
            },
          },
          <String, dynamic>{'id': 'p2', 'name': 'Дубль', 'kind': 'password'},
        ]),
      );
      final loaded = await store.load();
      expect(loaded.length, 2);
      expect(loaded.first.passphraseOptions?.wordCount, 16);
      expect(loaded.first.passphraseOptions?.separator, '-');
      expect(loaded[1].id, isNot(loaded[0].id));
    });

    test('лимит 20 профилей', () async {
      for (var i = 0; i < 22; i++) {
        await store.add(
          name: 'P$i',
          kind: GeneratorProfileKind.password,
          passwordOptions: PasswordGeneratorOptions(length: 12 + (i % 8)),
        );
      }
      final loaded = await store.load();
      expect(loaded.length, GeneratorProfilesStore.maxProfiles);
      expect(loaded.last.name, 'P21');
    });
  });

  group('Vault Pro: шифрованный экспорт/импорт passkeys', () {
    test('roundtrip, подпись после импорта, дубликаты и ошибки', () async {
      final a = _newVault();
      final b = _newVault();
      final c = _newVault();
      try {
        await expectLater(
          a.vault.exportPasskeysEncrypted(passphrase: '12345678'),
          throwsA(isA<VaultException>()),
        );
        await expectLater(
          a.vault.importPasskeysEncrypted('{}', passphrase: '12345678'),
          throwsA(isA<VaultException>()),
        );
        await a.vault.createVault();
        await a.vault.confirmRecoveryKeySaved();
        await b.vault.createVault();
        await b.vault.confirmRecoveryKeySaved();
        await c.vault.createVault();
        await c.vault.confirmRecoveryKeySaved();

        final emptyPayload = await a.vault.exportPasskeysEncrypted(
          passphrase: 'correct-passphrase',
        );
        final emptyResult = await b.vault.importPasskeysEncrypted(
          emptyPayload,
          passphrase: 'correct-passphrase',
        );
        expect(emptyResult.imported, 0);
        expect(emptyResult.total, 0);

        final p1 = await a.vault.createPasskey(
          rpId: 'Example.com',
          rpName: 'Example',
          username: 'alice@example.com',
        );
        final p2 = await a.vault.createPasskey(
          rpId: 'bank.test',
          rpName: 'Bank',
          username: 'bob',
        );
        await expectLater(
          a.vault.exportPasskeysEncrypted(passphrase: 'short'),
          throwsA(isA<VaultException>()),
        );
        final exported = await a.vault.exportPasskeysEncrypted(
          passphrase: 'correct-passphrase',
          deviceName: 'Test-PC',
        );
        final envelope = jsonDecode(exported) as Map<String, dynamic>;
        expect(envelope['format'], 'lsync-passkeys');
        expect(envelope['version'], 1);
        expect(envelope['aad'], 'lansync-passkeys-v1');
        expect(exported, isNot(contains('privatePayload')));
        expect(exported, isNot(contains('"d"')));

        final imported = await b.vault.importPasskeysEncrypted(
          exported,
          passphrase: 'correct-passphrase',
        );
        expect(imported.imported, 2);
        expect(imported.skipped, 0);
        expect(imported.total, 2);
        final passkeysB = await b.vault.listPasskeys();
        expect(passkeysB.length, 2);
        expect(passkeysB.map((p) => p.rpId).toSet(), <String>{
          'example.com',
          'bank.test',
        });

        final importedAlice = passkeysB.firstWhere(
          (p) => p.username == 'alice@example.com',
        );
        final challenge = utf8.encode('imported-passkey-challenge');
        final signature = await b.vault.signPasskeyChallenge(
          importedAlice.id,
          challenge,
        );
        expect(
          _verifyPasskeySignature(
            importedAlice.publicKey,
            challenge,
            signature,
          ),
          isTrue,
        );

        // Повторный импорт пропускает дубликаты по credentialId.
        final repeat = await b.vault.importPasskeysEncrypted(
          exported,
          passphrase: 'correct-passphrase',
        );
        expect(repeat.imported, 0);
        expect(repeat.skipped, 2);
        expect((await b.vault.listPasskeys()).length, 2);

        // Импорт в base64-обёртке работает.
        final wrapped = base64Encode(utf8.encode(exported));
        final importedC = await c.vault.importPasskeysEncrypted(
          wrapped,
          passphrase: 'correct-passphrase',
        );
        expect(importedC.imported, 2);

        await expectLater(
          b.vault.importPasskeysEncrypted(
            exported,
            passphrase: 'wrong-passphrase',
          ),
          throwsA(isA<VaultException>()),
        );
        await expectLater(
          b.vault.importPasskeysEncrypted(exported, passphrase: '123'),
          throwsA(isA<VaultException>()),
        );
        await expectLater(
          b.vault.importPasskeysEncrypted(
            '{not json',
            passphrase: 'correct-passphrase',
          ),
          throwsA(isA<VaultException>()),
        );
        // Подмена ciphertext.
        final cipher = Map<String, dynamic>.from(envelope['cipher'] as Map);
        final rawCipher = base64Decode('${cipher['ciphertext']}');
        rawCipher[0] ^= 0xFF;
        cipher['ciphertext'] = base64Encode(rawCipher);
        final tampered = Map<String, dynamic>.from(envelope)
          ..['cipher'] = cipher;
        await expectLater(
          b.vault.importPasskeysEncrypted(
            jsonEncode(tampered),
            passphrase: 'correct-passphrase',
          ),
          throwsA(isA<VaultException>()),
        );
        // Недопустимо мало итераций PBKDF2.
        final kdf = Map<String, dynamic>.from(envelope['kdf'] as Map);
        kdf['iterations'] = 1000;
        final weak = Map<String, dynamic>.from(envelope)..['kdf'] = kdf;
        await expectLater(
          b.vault.importPasskeysEncrypted(
            jsonEncode(weak),
            passphrase: 'correct-passphrase',
          ),
          throwsA(isA<VaultException>()),
        );
        expect(p1.credentialId, isNot(p2.credentialId));
      } finally {
        await a.dispose();
        await b.dispose();
        await c.dispose();
      }
    });

    test('экспорт без инициализированного Vault и без мастер-ключа', () async {
      final v = _newVault();
      try {
        await expectLater(
          v.vault.exportPasskeysEncrypted(passphrase: 'correct-passphrase'),
          throwsA(isA<VaultException>()),
        );
      } finally {
        await v.dispose();
      }
    });
  });

  group('Vault Pro: мастер Recovery Key', () {
    test('checkRecoveryPhrase: корректная, неверная, битая', () async {
      final v = _newVault();
      try {
        await v.vault.createVault();
        final key = await v.vault.regenerateRecoveryKey();
        final good = key.phrase;
        final ok = await v.vault.checkRecoveryPhrase(good);
        expect(ok.valid, isTrue);
        expect(ok.wordCount, 25);
        expect(ok.checksumValid, isTrue);

        final normalized = good.toUpperCase().replaceAll(' ', '   ');
        expect((await v.vault.checkRecoveryPhrase(normalized)).valid, isTrue);

        final words = good.split(' ');
        final wrongWord = List<String>.of(words)..[0] = 'zzzznotaword';
        final invalidWord = await v.vault.checkRecoveryPhrase(
          wrongWord.join(' '),
        );
        expect(invalidWord.valid, isFalse);
        expect(invalidWord.message, isNotNull);

        final wrongChecksum = List<String>.of(words)
          ..[24] = words[24] == 'apple' ? 'anchor' : 'apple';
        final badSum = await v.vault.checkRecoveryPhrase(
          wrongChecksum.join(' '),
        );
        expect(badSum.valid, isFalse);
        expect(badSum.checksumValid, isFalse);

        final short = await v.vault.checkRecoveryPhrase('one two three');
        expect(short.valid, isFalse);
        expect(short.wordCount, 3);
        expect(short.message, contains('25'));

        // Фраза другого Vault имеет верную контрольную сумму, но не подходит.
        final other = _newVault();
        try {
          await other.vault.createVault();
          final otherKey = await other.vault.regenerateRecoveryKey();
          final foreign = await v.vault.checkRecoveryPhrase(otherKey.phrase);
          expect(foreign.valid, isFalse);
          expect(foreign.checksumValid, isTrue);
        } finally {
          await other.dispose();
        }
      } finally {
        await v.dispose();
      }
    });

    test('checkRecoveryPhrase без настроенного ключа', () async {
      final v = _newVault();
      try {
        final result = await v.vault.checkRecoveryPhrase(
          List<String>.filled(25, 'word').join(' '),
        );
        expect(result.valid, isFalse);
        expect(result.message, isNotNull);
      } finally {
        await v.dispose();
      }
    });
  });

  group('Vault Pro: защита параметров импорта (v3.1)', () {
    test('шаринг записи отклоняет слабый PBKDF2 и короткую фразу', () async {
      final v = _newVault();
      try {
        await v.vault.createVault();
        final saved = await v.vault.saveEntry(
          title: 'Bank',
          username: 'user',
          password: 'P@ssw0rd!Strong',
        );
        final share = await v.vault.exportEntryShare(
          saved.id,
          'share-phrase-123',
        );
        await expectLater(
          v.vault.importEntryShare(share, 'short'),
          throwsA(isA<VaultException>()),
        );
        final wrapper = Map<String, dynamic>.from(
          jsonDecode(utf8.decode(base64Decode(share))) as Map,
        );
        wrapper['iterations'] = 1000;
        final weak = base64Encode(utf8.encode(jsonEncode(wrapper)));
        await expectLater(
          v.vault.importEntryShare(weak, 'share-phrase-123'),
          throwsA(isA<VaultException>()),
        );
        // Оригинальный конверт с 100 000 итераций по-прежнему импортируется.
        final imported = await v.vault.importEntryShare(
          share,
          'share-phrase-123',
        );
        expect(await v.vault.revealPassword(imported.id), 'P@ssw0rd!Strong');
      } finally {
        await v.dispose();
      }
    });

    test(
      'restoreVaultFile использует итерации из файла, а не локальные',
      () async {
        final a = _newVault(recoveryIterations: 3000);
        final b = _newVault(recoveryIterations: 1000);
        try {
          await a.vault.createVault();
          await b.vault.createVault();
          final saved = await a.vault.saveEntry(
            title: 'VaultEntry',
            username: 'user',
            password: 'secret-password',
          );
          final key = await a.vault.regenerateRecoveryKey();
          final exported = await a.vault.exportVaultFile(deviceName: 'A');
          final restored = await b.vault.restoreVaultFile(exported, key.phrase);
          expect(restored.restoredEntries, 1);
          final entries = await b.vault.searchEntries();
          expect(entries.map((entry) => entry.title), contains('VaultEntry'));
          expect(await b.vault.revealPassword(saved.id), 'secret-password');
        } finally {
          await a.dispose();
          await b.dispose();
        }
      },
    );
  });
}
