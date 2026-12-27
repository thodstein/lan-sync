import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';

void main() {
  group('CryptoService', () {
    test('создаёт и переиспользует идентичность устройства', () async {
      final store = InMemorySecretStore();
      final service = CryptoService(secretStore: store);
      final first = await service.loadOrCreateIdentity();
      final second = await CryptoService(secretStore: store)
          .loadOrCreateIdentity();
      expect(first.deviceId, second.deviceId);
      expect(first.ed25519PublicKey.length, 32);
      expect(first.x25519PublicKey.length, 32);
      expect(first.deviceId.length, 32);
    });

    test('подпись Ed25519 проверяется и отклоняет подделку', () async {
      final service = CryptoService(secretStore: InMemorySecretStore());
      final identity = await service.loadOrCreateIdentity();
      final message = utf8.encode('challenge-response');
      final signature = await service.sign(message);
      expect(
        await service.verifySignature(
          message: message,
          signature: signature,
          publicKey: identity.ed25519PublicKey,
        ),
        isTrue,
      );
      expect(
        await service.verifySignature(
          message: utf8.encode('other'),
          signature: signature,
          publicKey: identity.ed25519PublicKey,
        ),
        isFalse,
      );
    });

    test('обе стороны вычисляют одинаковый сессионный ключ', () async {
      final a = CryptoService(secretStore: InMemorySecretStore());
      final b = CryptoService(secretStore: InMemorySecretStore());
      final idA = await a.loadOrCreateIdentity();
      final idB = await b.loadOrCreateIdentity();
      final ephA = await a.generateEphemeralX25519();
      final ephB = await b.generateEphemeralX25519();
      final ephAPub = await a.x25519PublicKeyOf(ephA);
      final ephBPub = await b.x25519PublicKeyOf(ephB);
      final salt = utf8.encode('nonces');
      final info = utf8.encode('lansync-session-v1');
      final keyA = await a.deriveSessionKey(
        localEphemeral: ephA,
        remoteEphemeralPublic: ephBPub,
        localIdentityX25519: idA.x25519KeyPair,
        remoteIdentityX25519Public: idB.x25519PublicKey,
        salt: salt,
        info: info,
      );
      final keyB = await b.deriveSessionKey(
        localEphemeral: ephB,
        remoteEphemeralPublic: ephAPub,
        localIdentityX25519: idB.x25519KeyPair,
        remoteIdentityX25519Public: idA.x25519PublicKey,
        salt: salt,
        info: info,
      );
      expect(keyA, equals(keyB));
      expect(keyA.length, 32);
    });

    test('AES-256-GCM шифрует сообщения и чанки, ловит подмену', () async {
      final service = CryptoService(secretStore: InMemorySecretStore());
      final key = service.randomBytes(32);
      final encrypted = await service.encryptMessage('привет', key);
      expect(await service.decryptMessage(encrypted, key), 'привет');
      await expectLater(
        service.decryptMessage(encrypted, service.randomBytes(32)),
        throwsA(anything),
      );
      final chunk = Uint8List.fromList(
        List<int>.generate(1024, (i) => i % 251),
      );
      final encChunk = await service.encryptChunk(chunk, key, chunkIndex: 3);
      expect(
        await service.decryptChunk(encChunk, key, chunkIndex: 3),
        equals(chunk),
      );
      await expectLater(
        service.decryptChunk(encChunk, key, chunkIndex: 4),
        throwsA(anything),
      );
    });

    test(
      'PIN: Argon2id и PBKDF2, экспоненциальная задержка после 5 попыток',
      () async {
        var now = DateTime.utc(2026, 12, 21, 5);
        final service = CryptoService(
          secretStore: InMemorySecretStore(),
          clock: () => now,
        );
        final argonRecord = await service.hashPin('1234');
        expect(argonRecord.algorithm, 'argon2id');
        expect(await service.verifyPin('1234', argonRecord), isTrue);
        expect(await service.verifyPin('0000', argonRecord), isFalse);

        final pbkdfRecord = await service.hashPin(
          '4321',
          algorithm: 'pbkdf2-sha256',
        );
        expect(await service.verifyPin('4321', pbkdfRecord), isTrue);

        for (var i = 1; i <= 4; i++) {
          final failure = await service.verifyPinWithLockout(
            pin: '0000',
            record: argonRecord,
          );
          expect(failure.success, isFalse);
          expect(failure.locked, isFalse);
        }
        final fifth = await service.verifyPinWithLockout(
          pin: '0000',
          record: argonRecord,
        );
        expect(fifth.locked, isTrue);
        expect(fifth.lockoutRemaining, const Duration(seconds: 30));
        final whileLocked = await service.verifyPinWithLockout(
          pin: '1234',
          record: argonRecord,
        );
        expect(whileLocked.success, isFalse);
        expect(whileLocked.locked, isTrue);
        now = now.add(const Duration(seconds: 31));
        final sixth = await service.verifyPinWithLockout(
          pin: '0000',
          record: argonRecord,
        );
        expect(sixth.locked, isTrue);
        expect(sixth.lockoutRemaining, const Duration(seconds: 60));
        now = now.add(const Duration(seconds: 61));
        final success = await service.verifyPinWithLockout(
          pin: '1234',
          record: argonRecord,
        );
        expect(success.success, isTrue);
        expect((await service.readPinAttemptState()).failures, 0);
      },
    );

    test('Recovery Key: генерация, проверка, обёртка мастер-ключа', () async {
      final service = CryptoService(secretStore: InMemorySecretStore());
      expect(CryptoService.recoveryWords.length, 256);
      expect(CryptoService.recoveryWords.toSet().length, 256);
      final key = service.generateRecoveryKey();
      expect(key.words.length, 25);
      expect(service.verifyRecoveryKey(key.phrase), isTrue);
      expect(
        service.verifyRecoveryKey(key.phrase, expectedVerifier: key.verifier),
        isTrue,
      );
      final parsed = service.parseRecoveryKey(key.printableKey);
      expect(parsed.phrase, key.phrase);
      final words = List<String>.from(key.words);
      // Подбираем заведомо неверное первое слово: при 8-битной контрольной
      // сумме единичная замена может случайно дать тот же байт (1/256).
      var mutatedRejected = false;
      for (final word in CryptoService.recoveryWords) {
        if (word == words[0]) {
          continue;
        }
        final mutated = List<String>.from(words)..[0] = word;
        if (!service.verifyRecoveryKey(mutated.join(' '))) {
          mutatedRejected = true;
          break;
        }
      }
      expect(mutatedRejected, isTrue);

      final master = service.randomBytes(32);
      final salt = service.randomBytes(16);
      final wrapped = await service.wrapWithRecoveryKey(
        masterKey: master,
        recoveryKey: key,
        salt: salt,
        iterations: 1000,
      );
      final unwrapped = await service.unwrapWithRecoveryKey(
        wrapped: wrapped,
        recoveryKey: parsed,
        salt: salt,
        iterations: 1000,
      );
      expect(unwrapped, equals(master));
    });

    test('потоковый SHA-256 совпадает с crypto.sha256', () async {
      final service = CryptoService(secretStore: InMemorySecretStore());
      final dir = await Directory.systemTemp.createTemp('lansync_hash_');
      final file = File('${dir.path}/sample.bin');
      final bytes = Uint8List.fromList(
        List<int>.generate(300000, (i) => (i * 7) % 256),
      );
      await file.writeAsBytes(bytes);
      final expected = crypto.sha256.convert(bytes).toString();
      expect(await service.sha256File(file.path), expected);
      await dir.delete(recursive: true);
    });
  });
}
