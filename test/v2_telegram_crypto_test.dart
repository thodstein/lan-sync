import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/v2/telegram/bip39_words.dart';
import 'package:lan_sync/v2/telegram/blake3.dart';
import 'package:lan_sync/v2/telegram/telegram_crypto.dart';
import 'package:lan_sync/v2/telegram/telegram_session_store.dart';

void main() {
  final fixedTime = DateTime.utc(2026, 1, 15, 12);
  final masterSecret = List<int>.generate(32, (i) => (i * 7 + 3) & 0xff);
  final key32 = List<int>.generate(32, (i) => (i * 11 + 5) & 0xff);
  final otherKey32 = List<int>.generate(32, (i) => (i * 11 + 6) & 0xff);

  group('BLAKE3', () {
    test('официальные тестовые векторы (32 байта)', () {
      const expected = <int, String>{
        0: 'af1349b9f5f9a1a6a0404dea36dcc9499bcb25c9adc112b7cc9a93cae41f3262',
        1: '2d3adedff11b61f14c886e35afa036736dcd87a74d27b5c1510225d0f592e213',
        63: 'e9bc37a594daad83be9470df7f7b3798297c3d834ce80ba85d6e207627b7db7b',
        64: '4eed7141ea4a5cd4b788606bd23f46e212af9cacebacdc7d1f4c6dc7f2511b98',
        65: 'de1e5fa0be70df6d2be8fffd0e99ceaa8eb6e8c93a63f2d8d1c30ecb6b263dee',
        1024:
            '42214739f095a406f3fc83deb889744ac00df831c10daa55189b5d121c855af7',
        1025:
            'd00278ae47eb27b34faecf67b4fe263f82d5412916c1ffd97c8cb7fb814b8444',
        2048:
            'e776b6028c7cd22a4d0ba182a8bf62205d2ef576467e838ed6f2529b85fba24a',
        2049:
            '5f4d72f40d7a5f82b15ca2b2e44b1de3c2ef86c426c95c1af0b6879522563030',
        4096:
            '015094013f57a5277b59d8475c0501042c0b642e531b0a1c8f58d2163229e969',
        102400:
            'bc3e3d41a1146b069abffad3c0d44860cf664390afce4d9661f7902e7943e085',
      };
      expect(
        blake3Hex('abc'.codeUnits),
        '6437b3ac38465133ffb63b75273a8db548c558465d79db03fd359c6cd5bd9d85',
      );
      for (final entry in expected.entries) {
        final data = List<int>.generate(entry.key, (i) => i % 251);
        expect(blake3Hex(data), entry.value, reason: 'длина ${entry.key}');
        expect(blake3Bytes(data), hasLength(32));
      }
    });

    test('инкрементальное хеширование совпадает с одношаговым', () {
      final data = List<int>.generate(5000, (i) => (i * 7 + 3) & 0xff);
      final oneShot = blake3Hex(data);
      final hasher = Blake3Hasher();
      hasher.update(data.sublist(0, 1000));
      hasher.update(<int>[]);
      hasher.update(data.sublist(1000, 2500));
      hasher.update(data.sublist(2500));
      expect(bytesToHex(hasher.digest()), oneShot);

      final empty = Blake3Hasher();
      expect(bytesToHex(empty.digest()), expectedHashEmpty);
    });

    test('hex-кодеки и границы digest', () {
      expect(bytesToHex(<int>[0, 15, 255]), '000fff');
      expect(hexToBytes('000fff'), <int>[0, 15, 255]);
      expect(() => hexToBytes('0'), throwsFormatException);
      expect(() => hexToBytes('zz'), throwsFormatException);
      final hasher = Blake3Hasher();
      expect(() => hasher.digest(0), throwsArgumentError);
      expect(() => hasher.digest(1025), throwsArgumentError);
    });
  });

  group('BIP-39', () {
    test('словарь 2048 слов и генерация/валидация', () {
      expect(bip39EnglishWords, hasLength(2048));
      expect(bip39EnglishWords, hasLength(bip39WordCount));
      expect(bip39EnglishWords.first, 'abandon');
      expect(bip39EnglishWords.last, 'zoo');
      expect(bip39EnglishWords.toSet(), hasLength(2048));

      for (final count in <int>[12, 15, 18, 21, 24]) {
        final phrase = Bip39.generatePhrase(
          wordCount: count,
          random: Random(count),
        );
        expect(phrase.split(' '), hasLength(count));
        expect(Bip39.validateMnemonic(phrase), isTrue);
        expect(Bip39.parseMnemonic(phrase), hasLength(count));
      }
      expect(() => Bip39.generateMnemonic(wordCount: 13), throwsArgumentError);
      expect(Bip39.validateMnemonic(''), isFalse);
      expect(Bip39.validateMnemonic('abandon ${'abandon ' * 11}'), isFalse);
      expect(
        () => Bip39.parseMnemonic(
          'abandon abandon abandon abandon abandon abandon abandon abandon '
          'abandon abandon abandon notaword',
        ),
        throwsFormatException,
      );
    });

    test('официальный вектор BIP-39: TREZOR', () async {
      final phrase = '${List<String>.filled(11, 'abandon').join(' ')} about';
      expect(Bip39.validateMnemonic(phrase), isTrue);
      expect(Bip39.validateMnemonic(phrase.toUpperCase()), isTrue);
      final seed = await Bip39.mnemonicToSeed(phrase, passphrase: 'TREZOR');
      expect(seed, hasLength(64));
      expect(
        bytesToHex(seed),
        'c55257c360c07c72029aebc1b53c05ed0362ada38ead3e3e9efa3708e5349553'
        '1f09a6987599d18264c1e1c92f2cf141630c7a3c4ab7c81b2f001698e7463b04',
      );
      final other = await Bip39.mnemonicToSeed(phrase);
      expect(bytesToHex(other), isNot(bytesToHex(seed)));
    });
  });

  group('HKDF-SHA256 ключи Telegram', () {
    test('deriveKeySet: детерминированность, домены и соль', () async {
      final set = await TelegramKeyDerivation.deriveKeySet(masterSecret);
      expect(set.kMedia, hasLength(32));
      expect(set.kIndex, hasLength(32));
      expect(set.kControl, hasLength(32));
      expect(set.kAiVault, hasLength(32));
      final unique = <String>{
        bytesToHex(set.kMedia),
        bytesToHex(set.kIndex),
        bytesToHex(set.kControl),
        bytesToHex(set.kAiVault),
      };
      expect(unique, hasLength(4));
      expect(bytesToHex(set.kMedia), isNot(bytesToHex(masterSecret)));

      final again = await TelegramKeyDerivation.deriveKeySet(masterSecret);
      expect(bytesToHex(again.kMedia), bytesToHex(set.kMedia));
      expect(bytesToHex(again.kAiVault), bytesToHex(set.kAiVault));

      for (final domain in TelegramKeyDomain.values) {
        expect(domain.info, startsWith('lansync/tg/v1/'));
        expect(domain.info, contains(domain.label));
        final derived = await TelegramKeyDerivation.deriveKey(
          masterSecret,
          domain,
        );
        expect(bytesToHex(derived), bytesToHex(set.keyFor(domain)));
      }
      expect(
        TelegramKeyDomain.forTopic('#inbox_media'),
        TelegramKeyDomain.media,
      );
      expect(
        TelegramKeyDomain.forTopic('#index_sync'),
        TelegramKeyDomain.indexData,
      );
      expect(TelegramKeyDomain.forTopic('#control'), TelegramKeyDomain.control);
      expect(TelegramKeyDomain.forTopic('#ai_chat'), TelegramKeyDomain.aiVault);
      expect(
        () => TelegramKeyDomain.forTopic('#unknown'),
        throwsFormatException,
      );

      final withSalt = await TelegramKeyDerivation.deriveKeySet(
        masterSecret,
        salt: utf8.encode('custom-salt'),
      );
      expect(bytesToHex(withSalt.kMedia), isNot(bytesToHex(set.kMedia)));
      final otherMaster = await TelegramKeyDerivation.deriveKeySet(
        List<int>.filled(32, 1),
      );
      expect(bytesToHex(otherMaster.kMedia), isNot(bytesToHex(set.kMedia)));
      expect(
        () => TelegramKeyDerivation.deriveKey(<int>[], TelegramKeyDomain.media),
        throwsArgumentError,
      );

      final before = bytesToHex(set.kMedia);
      expect(before, isNotEmpty);
      set.zeroize();
      expect(set.kMedia.every((b) => b == 0), isTrue);
      expect(set.kIndex.every((b) => b == 0), isTrue);
      expect(set.kControl.every((b) => b == 0), isTrue);
      expect(set.kAiVault.every((b) => b == 0), isTrue);
    });

    test('keyId и zeroizeBytes', () {
      final id = telegramKeyId(key32);
      expect(id, inInclusiveRange(0, 255));
      expect(telegramKeyId(key32), id);
      expect(telegramKeyId(otherKey32), isNot(id));
      expect(() => telegramKeyId(<int>[1, 2]), throwsArgumentError);
      final buffer = Uint8List.fromList(<int>[1, 2, 3, 4]);
      zeroizeBytes(buffer);
      expect(buffer, <int>[0, 0, 0, 0]);
    });
  });

  group('Конверт ChaCha20-Poly1305', () {
    late TelegramEnvelopeCodec codec;

    setUp(() {
      codec = TelegramEnvelopeCodec(paddingBlock: 64, random: Random(42));
    });

    test('roundtrip и формат заголовка', () async {
      final plaintext = utf8.encode('секретный чанк данных');
      final envelopeBytes = await codec.encrypt(
        plaintext: plaintext,
        key: key32,
        seq: 7,
        topic: '#inbox_media',
        assetId: 'asset-1',
        chunkIndex: 2,
        totalChunks: 5,
      );
      final envelope = TelegramEnvelope.parse(envelopeBytes);
      expect(envelope.version, TelegramEnvelope.currentVersion);
      expect(envelope.keyId, telegramKeyId(key32));
      expect(envelope.seq, 7);
      expect(envelope.nonce, hasLength(12));
      expect(envelope.mac, hasLength(16));
      expect(envelope.ciphertext.length % 64, 0);
      expect(
        envelope.totalLength,
        TelegramEnvelope.headerLength + envelope.ciphertext.length + 16,
      );
      expect(envelope.nonceHex, hasLength(24));

      final decrypted = await codec.decrypt(
        envelopeBytes: envelopeBytes,
        key: key32,
        topic: '#inbox_media',
        assetId: 'asset-1',
        chunkIndex: 2,
        totalChunks: 5,
      );
      expect(utf8.decode(decrypted), 'секретный чанк данных');
    });

    test('padding скрывает длину: кратно блоку и случайный', () async {
      Future<int> cipherLengthFor(int length, {int seed = 1}) async {
        final localCodec = TelegramEnvelopeCodec(
          paddingBlock: 64,
          random: Random(seed),
        );
        final bytes = await localCodec.encrypt(
          plaintext: List<int>.filled(length, 0x41),
          key: key32,
          seq: 1,
          topic: '#inbox_media',
        );
        return TelegramEnvelope.parse(bytes).ciphertext.length;
      }

      expect(await cipherLengthFor(1), 64);
      expect(await cipherLengthFor(40), 64);
      expect(await cipherLengthFor(59), 64);
      expect(await cipherLengthFor(60), 128);
      expect(await cipherLengthFor(61), 128);

      final a = await TelegramEnvelopeCodec(paddingBlock: 64, random: Random(1))
          .encrypt(
            plaintext: utf8.encode('same'),
            key: key32,
            seq: 1,
            topic: '#inbox_media',
          );
      final b = await TelegramEnvelopeCodec(paddingBlock: 64, random: Random(2))
          .encrypt(
            plaintext: utf8.encode('same'),
            key: key32,
            seq: 1,
            topic: '#inbox_media',
          );
      expect(a, isNot(b));
      expect(a.length, b.length);
    });

    test('пустой plaintext и валидация параметров', () async {
      final bytes = await codec.encrypt(
        plaintext: const <int>[],
        key: key32,
        seq: 0,
        topic: '#control',
      );
      expect(
        await codec.decrypt(
          envelopeBytes: bytes,
          key: key32,
          topic: '#control',
        ),
        isEmpty,
      );
      await expectLater(
        codec.encrypt(
          plaintext: <int>[1],
          key: key32,
          seq: -1,
          topic: '#control',
        ),
        throwsArgumentError,
      );
      await expectLater(
        codec.encrypt(
          plaintext: <int>[1],
          key: key32,
          seq: 1,
          topic: '#control',
          nonce: <int>[1, 2],
        ),
        throwsArgumentError,
      );
      expect(() => TelegramEnvelopeCodec(paddingBlock: 0), throwsArgumentError);
    });

    test('обнаружение подмены: ciphertext, mac, seq, keyId, обрезка', () async {
      final plaintext = utf8.encode('integrity');
      final envelopeBytes = await codec.encrypt(
        plaintext: plaintext,
        key: key32,
        seq: 10,
        topic: '#inbox_media',
        assetId: 'a1',
        chunkIndex: 0,
        totalChunks: 1,
      );

      Future<void> expectTampered(void Function(Uint8List bytes) mutate) async {
        final copy = Uint8List.fromList(envelopeBytes);
        mutate(copy);
        await expectLater(
          codec.decrypt(
            envelopeBytes: copy,
            key: key32,
            topic: '#inbox_media',
            assetId: 'a1',
            chunkIndex: 0,
            totalChunks: 1,
          ),
          throwsA(isA<TelegramDecryptException>()),
        );
      }

      await expectTampered(
        (bytes) => bytes[TelegramEnvelope.headerLength + 3] ^= 0x01,
      );
      await expectTampered((bytes) => bytes[bytes.length - 1] ^= 0x01);
      await expectTampered((bytes) => bytes[5] ^= 0x01);
      await expectTampered((bytes) => bytes[13] ^= 0x01);
      await expectTampered((bytes) => bytes[0] ^= 0x01);
      await expectTampered((bytes) => bytes[4] = 9);

      final truncated = envelopeBytes.sublist(0, envelopeBytes.length - 5);
      await expectLater(
        codec.decrypt(
          envelopeBytes: truncated,
          key: key32,
          topic: '#inbox_media',
          assetId: 'a1',
          chunkIndex: 0,
          totalChunks: 1,
        ),
        throwsA(isA<TelegramDecryptException>()),
      );
    });

    test('неверный ключ и неверный AAD отклоняются', () async {
      final envelopeBytes = await codec.encrypt(
        plaintext: utf8.encode('aad-bound'),
        key: key32,
        seq: 3,
        topic: '#inbox_media',
        assetId: 'asset-A',
        chunkIndex: 1,
        totalChunks: 4,
      );

      Future<void> expectRejected({
        List<int>? key,
        String topic = '#inbox_media',
        String? assetId = 'asset-A',
        int? chunkIndex = 1,
        int? totalChunks = 4,
        int? expectedSeq,
        String context = 'chunk',
      }) async {
        await expectLater(
          codec.decrypt(
            envelopeBytes: envelopeBytes,
            key: key ?? key32,
            topic: topic,
            context: context,
            assetId: assetId,
            chunkIndex: chunkIndex,
            totalChunks: totalChunks,
            expectedSeq: expectedSeq,
          ),
          throwsA(isA<TelegramDecryptException>()),
        );
      }

      await expectRejected(key: otherKey32);
      await expectRejected(topic: '#control');
      await expectRejected(assetId: 'asset-B');
      await expectRejected(assetId: null);
      await expectRejected(chunkIndex: 2);
      await expectRejected(totalChunks: 5);
      await expectRejected(expectedSeq: 4);
      await expectRejected(context: 'packet');

      final ok = await codec.decrypt(
        envelopeBytes: envelopeBytes,
        key: key32,
        topic: '#inbox_media',
        assetId: 'asset-A',
        chunkIndex: 1,
        totalChunks: 4,
        expectedSeq: 3,
      );
      expect(utf8.decode(ok), 'aad-bound');
    });

    test('шифрование метаданных/имён', () async {
      final metadataCipher = TelegramMetadataCipher(
        paddingBlock: 64,
        random: Random(7),
      );
      final metadata = <String, Object?>{
        'name': 'паспорт_секрет.jpg',
        'mime': 'image/jpeg',
        'size': 123456,
        'tags': <String>['личное', 'документы'],
      };
      final encrypted = await metadataCipher.encryptMetadata(
        metadata: metadata,
        key: key32,
        seq: 9,
        topic: '#inbox_media',
        assetId: 'asset-1',
      );
      final latin = latin1.decode(encrypted);
      expect(latin, isNot(contains('паспорт')));
      expect(latin, isNot(contains('image/jpeg')));
      final decrypted = await metadataCipher.decryptMetadata(
        envelopeBytes: encrypted,
        key: key32,
        topic: '#inbox_media',
        assetId: 'asset-1',
        expectedSeq: 9,
      );
      expect(decrypted['name'], 'паспорт_секрет.jpg');
      expect(decrypted['mime'], 'image/jpeg');
      expect(decrypted['size'], 123456);
      expect(decrypted['tags'], <String>['личное', 'документы']);

      await expectLater(
        metadataCipher.decryptMetadata(
          envelopeBytes: encrypted,
          key: key32,
          topic: '#control',
          assetId: 'asset-1',
        ),
        throwsA(isA<TelegramDecryptException>()),
      );
      await expectLater(
        metadataCipher.decryptMetadata(
          envelopeBytes: encrypted,
          key: key32,
          topic: '#inbox_media',
          assetId: 'asset-1',
          expectedSeq: 10,
        ),
        throwsA(isA<TelegramDecryptException>()),
      );
    });

    test('ChunkCipher привязывает assetId, индекс и totalChunks', () async {
      final cipher = TelegramChunkCipher(paddingBlock: 32, random: Random(3));
      final plaintext = utf8.encode('chunk-payload');
      final encrypted = await cipher.encryptChunk(
        plaintext: plaintext,
        key: key32,
        topic: '#on_demand',
        seq: 15,
        assetId: 'asset-Z',
        chunkIndex: 0,
        totalChunks: 3,
      );
      final decrypted = await cipher.decryptChunk(
        envelopeBytes: encrypted,
        key: key32,
        topic: '#on_demand',
        assetId: 'asset-Z',
        chunkIndex: 0,
        totalChunks: 3,
        expectedSeq: 15,
      );
      expect(utf8.decode(decrypted), 'chunk-payload');

      await expectLater(
        cipher.decryptChunk(
          envelopeBytes: encrypted,
          key: key32,
          topic: '#on_demand',
          assetId: 'asset-Y',
          chunkIndex: 0,
          totalChunks: 3,
        ),
        throwsA(isA<TelegramDecryptException>()),
      );
      await expectLater(
        cipher.decryptChunk(
          envelopeBytes: encrypted,
          key: key32,
          topic: '#on_demand',
          assetId: 'asset-Z',
          chunkIndex: 1,
          totalChunks: 3,
        ),
        throwsA(isA<TelegramDecryptException>()),
      );
      await expectLater(
        cipher.decryptChunk(
          envelopeBytes: encrypted,
          key: key32,
          topic: '#on_demand',
          assetId: 'asset-Z',
          chunkIndex: 0,
          totalChunks: 3,
          expectedSeq: 16,
        ),
        throwsA(isA<TelegramDecryptException>()),
      );
    });
  });

  group('TelegramChunker', () {
    test('настраиваемый размер, split и splitStream', () async {
      final chunker = TelegramChunker(chunkSize: 16);
      expect(chunker.chunkCountFor(0), 0);
      expect(chunker.chunkCountFor(1), 1);
      expect(chunker.chunkCountFor(16), 1);
      expect(chunker.chunkCountFor(17), 2);
      expect(chunker.chunkCountFor(40), 3);

      final data = List<int>.generate(40, (i) => i);
      final chunks = chunker.split(data);
      expect(chunks.map((c) => c.length), <int>[16, 16, 8]);
      expect(chunks.expand((c) => c).toList(), data);

      final streamed = await chunker
          .splitStream(
            Stream<List<int>>.fromIterable(<List<int>>[
              data.sublist(0, 5),
              data.sublist(5, 21),
              data.sublist(21),
            ]),
          )
          .toList();
      expect(streamed.map((c) => c.length), <int>[16, 16, 8]);
      expect(streamed.expand((c) => c).toList(), data);

      final emptyStream = await chunker
          .splitStream(const Stream<List<int>>.empty())
          .toList();
      expect(emptyStream, isEmpty);
    });

    test('границы производственного размера 16–32 МиБ', () {
      expect(TelegramChunker.defaultChunkSize, 16 * 1024 * 1024);
      expect(TelegramChunker.maxChunkSize, 32 * 1024 * 1024);
      expect(TelegramChunker.isProductionChunkSize(16 * 1024 * 1024), isTrue);
      expect(TelegramChunker.isProductionChunkSize(32 * 1024 * 1024), isTrue);
      expect(TelegramChunker.isProductionChunkSize(1024), isFalse);
      expect(TelegramChunker.isProductionChunkSize(33 * 1024 * 1024), isFalse);
      expect(() => TelegramChunker(chunkSize: 0), throwsArgumentError);
      expect(
        () => TelegramChunker(chunkSize: 32 * 1024 * 1024 + 1),
        throwsArgumentError,
      );
    });
  });

  group('TelegramSessionStore', () {
    test('ключи из мнемоники только в SecretStore, сессия шифруется', () async {
      final store = InMemorySecretStore();
      final sessionStore = TelegramSessionStore(
        secretStore: store,
        clock: () => fixedTime,
        random: Random(11),
        defaultBackupIterations: 100000,
      );
      expect(await sessionStore.isConfigured, isFalse);
      expect(await sessionStore.readSession(), isNull);
      await expectLater(sessionStore.deriveKeys(), throwsStateError);

      final phrase = Bip39.generatePhrase(wordCount: 24, random: Random(5));
      final firstWord = phrase.split(' ').first;
      await sessionStore.configureFromMnemonic(phrase);
      expect(await sessionStore.isConfigured, isTrue);
      final snapshot = store.snapshot;
      expect(snapshot.containsKey(TelegramSessionStore.seedSecretKey), isTrue);
      expect(snapshot.containsValue(phrase), isFalse);
      expect(
        snapshot.values.any((value) => value.contains(firstWord)),
        isFalse,
      );

      final keys1 = await sessionStore.deriveKeys();
      expect(keys1.kMedia, hasLength(32));
      final keys2 = await sessionStore.deriveKeys();
      expect(bytesToHex(keys1.kMedia), bytesToHex(keys2.kMedia));

      final authKey = base64Encode(List<int>.generate(32, (i) => i + 1));
      final session = TelegramSessionData(
        authKeyBase64: authKey,
        userId: 12345,
        dcId: 2,
        serverSaltBase64: base64Encode(<int>[1, 2, 3, 4]),
        extra: const <String, Object?>{'app': 'lansync'},
      );
      await sessionStore.saveSession(session);
      final storedSession =
          store.snapshot[TelegramSessionStore.sessionSecretKey]!;
      expect(storedSession, isNot(contains(authKey)));
      expect(store.snapshot.values.any((v) => v.contains(authKey)), isFalse);
      final restored = await sessionStore.readSession();
      expect(restored, isNotNull);
      expect(restored!.authKeyBase64, authKey);
      expect(restored.userId, 12345);
      expect(restored.dcId, 2);
      expect(restored.serverSaltBase64, session.serverSaltBase64);
      expect(restored.extra['app'], 'lansync');

      await sessionStore.deleteSession();
      expect(await sessionStore.readSession(), isNull);
    });

    test('зашифрованный бэкап ключей: export/import и ошибки', () async {
      final store = InMemorySecretStore();
      final sessionStore = TelegramSessionStore(
        secretStore: store,
        clock: () => fixedTime,
        random: Random(21),
        defaultBackupIterations: 100000,
      );
      final phrase = Bip39.generatePhrase(wordCount: 12, random: Random(9));
      await sessionStore.configureFromMnemonic(phrase);
      final authKey = base64Encode(List<int>.generate(48, (i) => 255 - i));
      await sessionStore.saveSession(
        TelegramSessionData(authKeyBase64: authKey, userId: 777, dcId: 4),
      );
      final originalKeys = await sessionStore.deriveKeys();

      const passphrase = 'correct horse battery staple';
      final backup = await sessionStore.exportEncryptedBackup(
        passphrase: passphrase,
        iterations: 100000,
      );
      final decoded = jsonDecode(backup) as Map<String, Object?>;
      expect(decoded['format'], TelegramSessionStore.backupFormat);
      expect(decoded['version'], 1);
      expect(decoded['kdf'], 'PBKDF2-HMAC-SHA256');
      expect(decoded['iterations'], 100000);
      expect(base64Decode(decoded['salt']! as String), hasLength(16));
      expect(base64Decode(decoded['nonce']! as String), hasLength(12));
      expect(base64Decode(decoded['mac']! as String), hasLength(16));
      expect(backup, isNot(contains('abandon')));
      expect(backup, isNot(contains(phrase)));
      expect(backup, isNot(contains(authKey)));

      final targetStore = InMemorySecretStore();
      final target = TelegramSessionStore(
        secretStore: targetStore,
        clock: () => fixedTime,
        random: Random(22),
        defaultBackupIterations: 100000,
      );
      await target.importEncryptedBackup(
        backupJson: backup,
        passphrase: passphrase,
      );
      expect(await target.isConfigured, isTrue);
      final importedKeys = await target.deriveKeys();
      expect(bytesToHex(importedKeys.kMedia), bytesToHex(originalKeys.kMedia));
      expect(
        bytesToHex(importedKeys.kAiVault),
        bytesToHex(originalKeys.kAiVault),
      );
      final importedSession = await target.readSession();
      expect(importedSession?.authKeyBase64, authKey);
      expect(importedSession?.userId, 777);
      expect(importedSession?.dcId, 4);

      final wrongStore = InMemorySecretStore();
      final wrongTarget = TelegramSessionStore(
        secretStore: wrongStore,
        clock: () => fixedTime,
        random: Random(23),
        defaultBackupIterations: 100000,
      );
      await expectLater(
        wrongTarget.importEncryptedBackup(
          backupJson: backup,
          passphrase: 'wrong passphrase',
        ),
        throwsA(isA<TelegramBackupException>()),
      );
      expect(await wrongTarget.isConfigured, isFalse);

      final tamperedMap = Map<String, Object?>.from(decoded);
      final mac = base64Decode(decoded['mac']! as String);
      mac[0] ^= 0x01;
      tamperedMap['mac'] = base64Encode(mac);
      await expectLater(
        target.importEncryptedBackup(
          backupJson: jsonEncode(tamperedMap),
          passphrase: passphrase,
        ),
        throwsA(isA<TelegramBackupException>()),
      );

      final weak = Map<String, Object?>.from(decoded)..['iterations'] = 1000;
      await expectLater(
        target.importEncryptedBackup(
          backupJson: jsonEncode(weak),
          passphrase: passphrase,
        ),
        throwsA(isA<TelegramBackupException>()),
      );
      await expectLater(
        target.importEncryptedBackup(
          backupJson: '{broken',
          passphrase: passphrase,
        ),
        throwsA(isA<TelegramBackupException>()),
      );
      await expectLater(
        sessionStore.exportEncryptedBackup(passphrase: 'x', iterations: 100),
        throwsArgumentError,
      );
      await expectLater(
        sessionStore.exportEncryptedBackup(passphrase: ''),
        throwsArgumentError,
      );
    });

    test('битый SessionStore и сессия без ключей', () async {
      final store = InMemorySecretStore(<String, String>{
        TelegramSessionStore.seedSecretKey: 'not-base64!!!',
      });
      final sessionStore = TelegramSessionStore(secretStore: store);
      await expectLater(sessionStore.readMasterSeed(), throwsStateError);
      await expectLater(sessionStore.deriveKeys(), throwsStateError);

      final emptyStore = InMemorySecretStore();
      final noKeys = TelegramSessionStore(secretStore: emptyStore);
      await expectLater(
        noKeys.saveSession(
          TelegramSessionData(authKeyBase64: base64Encode(<int>[1])),
        ),
        throwsStateError,
      );
      await expectLater(
        noKeys.exportEncryptedBackup(passphrase: 'pass'),
        throwsStateError,
      );
      await expectLater(
        noKeys.saveSession(
          TelegramSessionData(authKeyBase64: base64Encode(<int>[1]), dcId: 9),
        ),
        throwsFormatException,
      );
    });

    test('настройка из мастер-секрета (OmniCore DEK)', () async {
      final store = InMemorySecretStore();
      final sessionStore = TelegramSessionStore(
        secretStore: store,
        clock: () => fixedTime,
        random: Random(31),
      );
      await sessionStore.configureFromMasterSecret(masterSecret);
      final keys = await sessionStore.deriveKeys();
      final expected = await TelegramKeyDerivation.deriveKeySet(masterSecret);
      expect(bytesToHex(keys.kMedia), bytesToHex(expected.kMedia));
      await sessionStore.clearAll();
      expect(await sessionStore.isConfigured, isFalse);
      expect(store.snapshot, isEmpty);
    });
  });
}

const String expectedHashEmpty =
    'af1349b9f5f9a1a6a0404dea36dcc9499bcb25c9adc112b7cc9a93cae41f3262';
