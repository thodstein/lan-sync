/// Криптография E2EE Telegram-моста LAN Sync v2.0.
///
/// Содержит:
///  * BIP-39 (генерация/валидация 12–24 слов, PBKDF2-HMAC-SHA512 2048 → 64 байта);
///  * HKDF-SHA256 с domain separation для k_media/k_index/k_control/k_ai_vault;
///  * конверт ChaCha20-Poly1305 (magic/version/keyId/seq/nonce/ciphertext+mac);
///  * случайный padding кратно фиксированному блоку;
///  * шифрование имён/метаданных;
///  * настраиваемые чанки (по умолчанию 16 МиБ, максимум 32 МиБ).
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';

import 'bip39_words.dart';
import 'blake3.dart' show bytesToHex, hexToBytes;

/// Исключение расшифровки/проверки конверта (без раскрытия ключей/данных).
class TelegramDecryptException implements Exception {
  const TelegramDecryptException(this.message);

  final String message;

  @override
  String toString() => 'TelegramDecryptException: $message';
}

/// Best-effort затирание чувствительного буфера.
void zeroizeBytes(Uint8List data) {
  data.fillRange(0, data.length, 0);
}

// ---------------------------------------------------------------------------
// BIP-39
// ---------------------------------------------------------------------------

/// BIP-39 (английский словарь 2048 слов).
class Bip39 {
  const Bip39._();

  static const List<int> allowedWordCounts = <int>[12, 15, 18, 21, 24];

  static Map<String, int>? _indexCache;

  static Map<String, int> get _wordIndex {
    final cached = _indexCache;
    if (cached != null) {
      return cached;
    }
    final index = <String, int>{};
    for (var i = 0; i < bip39EnglishWords.length; i++) {
      index[bip39EnglishWords[i]] = i;
    }
    _indexCache = index;
    return index;
  }

  /// Генерирует мнемонику из [wordCount] слов (12/15/18/21/24).
  static List<String> generateMnemonic({int wordCount = 24, Random? random}) {
    if (!allowedWordCounts.contains(wordCount)) {
      throw ArgumentError.value(
        wordCount,
        'wordCount',
        'Допустимо 12, 15, 18, 21 или 24 слова',
      );
    }
    final source = random ?? Random.secure();
    final entropyBits = wordCount * 11 * 32 ~/ 33;
    final entropy = Uint8List(entropyBits ~/ 8);
    for (var i = 0; i < entropy.length; i++) {
      entropy[i] = source.nextInt(256);
    }
    return _entropyToWords(entropy);
  }

  static String generatePhrase({int wordCount = 24, Random? random}) =>
      generateMnemonic(wordCount: wordCount, random: random).join(' ');

  static List<String> _entropyToWords(Uint8List entropy) {
    final entropyBits = entropy.length * 8;
    final checksumBits = entropyBits ~/ 32;
    final totalBits = entropyBits + checksumBits;
    final checksumByte = crypto.sha256.convert(entropy).bytes[0];
    final words = <String>[];
    var bitPos = 0;
    int readBit() {
      if (bitPos < entropyBits) {
        final bit = (entropy[bitPos >> 3] >> (7 - (bitPos & 7))) & 1;
        bitPos++;
        return bit;
      }
      final checksumOffset = bitPos - entropyBits;
      final bit = (checksumByte >> (7 - (checksumOffset & 7))) & 1;
      bitPos++;
      return bit;
    }

    for (var i = 0; i < totalBits ~/ 11; i++) {
      var value = 0;
      for (var b = 0; b < 11; b++) {
        value = (value << 1) | readBit();
      }
      words.add(bip39EnglishWords[value]);
    }
    return words;
  }

  /// Нормализует фразу (нижний регистр, одиночные пробелы).
  static List<String> normalizeWords(String phrase) {
    return phrase
        .trim()
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((word) => word.isNotEmpty)
        .toList(growable: false);
  }

  /// Строгий разбор и проверка контрольной суммы; ошибки без текста фразы.
  static List<String> parseMnemonic(String phrase) {
    final words = normalizeWords(phrase);
    if (!allowedWordCounts.contains(words.length)) {
      throw const FormatException(
        'Некорректное количество слов мнемоники BIP-39',
      );
    }
    final index = _wordIndex;
    final indices = <int>[];
    for (final word in words) {
      final value = index[word];
      if (value == null) {
        throw const FormatException('Слово отсутствует в словаре BIP-39');
      }
      indices.add(value);
    }
    final totalBits = words.length * 11;
    final entropyBits = totalBits * 32 ~/ 33;
    final checksumBits = totalBits - entropyBits;
    int bitAt(int position) {
      final wordIndex = indices[position ~/ 11];
      final bitInWord = position % 11;
      return (wordIndex >> (10 - bitInWord)) & 1;
    }

    final entropy = Uint8List(entropyBits ~/ 8);
    for (var i = 0; i < entropyBits; i++) {
      if (bitAt(i) == 1) {
        entropy[i >> 3] |= 1 << (7 - (i & 7));
      }
    }
    final hashByte = crypto.sha256.convert(entropy).bytes[0];
    for (var i = 0; i < checksumBits; i++) {
      final expected = (hashByte >> (7 - i)) & 1;
      if (bitAt(entropyBits + i) != expected) {
        throw const FormatException('Неверная контрольная сумма BIP-39');
      }
    }
    return words;
  }

  /// Проверка валидности мнемоники.
  static bool validateMnemonic(String phrase) {
    try {
      parseMnemonic(phrase);
      return true;
    } on FormatException {
      return false;
    }
  }

  /// BIP-39 seed: PBKDF2-HMAC-SHA512 (2048 итераций, 64 байта).
  static Future<Uint8List> mnemonicToSeed(
    String phrase, {
    String passphrase = '',
  }) async {
    final words = parseMnemonic(phrase);
    final normalized = words.join(' ');
    final pbkdf2 = Pbkdf2(
      macAlgorithm: Hmac.sha512(),
      iterations: 2048,
      bits: 512,
    );
    final derived = await pbkdf2.deriveKey(
      secretKey: SecretKey(utf8.encode(normalized)),
      nonce: utf8.encode('mnemonic$passphrase'),
    );
    return Uint8List.fromList(await derived.extractBytes());
  }
}

// ---------------------------------------------------------------------------
// HKDF-SHA256 ключи Telegram-моста
// ---------------------------------------------------------------------------

/// Домены ключей Telegram-моста.
enum TelegramKeyDomain {
  media('k_media'),
  indexData('k_index'),
  control('k_control'),
  aiVault('k_ai_vault');

  const TelegramKeyDomain(this.label);

  final String label;

  String get info => 'lansync/tg/v1/$label';

  /// Домен ключа по имени топика.
  static TelegramKeyDomain forTopic(String topic) {
    switch (topic) {
      case '#inbox_media':
      case '#on_demand':
        return TelegramKeyDomain.media;
      case '#index_sync':
        return TelegramKeyDomain.indexData;
      case '#control':
        return TelegramKeyDomain.control;
      case '#ai_chat':
        return TelegramKeyDomain.aiVault;
    }
    throw FormatException('Неизвестный Telegram-топик: $topic');
  }
}

/// Набор производных ключей Telegram-моста.
class TelegramKeySet {
  TelegramKeySet({
    required Uint8List kMedia,
    required Uint8List kIndex,
    required Uint8List kControl,
    required Uint8List kAiVault,
  }) : kMedia = Uint8List.fromList(kMedia),
       kIndex = Uint8List.fromList(kIndex),
       kControl = Uint8List.fromList(kControl),
       kAiVault = Uint8List.fromList(kAiVault);

  final Uint8List kMedia;
  final Uint8List kIndex;
  final Uint8List kControl;
  final Uint8List kAiVault;

  Uint8List keyFor(TelegramKeyDomain domain) {
    switch (domain) {
      case TelegramKeyDomain.media:
        return kMedia;
      case TelegramKeyDomain.indexData:
        return kIndex;
      case TelegramKeyDomain.control:
        return kControl;
      case TelegramKeyDomain.aiVault:
        return kAiVault;
    }
  }

  Uint8List keyForTopic(String topic) =>
      keyFor(TelegramKeyDomain.forTopic(topic));

  void zeroize() {
    zeroizeBytes(kMedia);
    zeroizeBytes(kIndex);
    zeroizeBytes(kControl);
    zeroizeBytes(kAiVault);
  }
}

/// Вывод ключей Telegram-моста из seed/мастер-секрета.
class TelegramKeyDerivation {
  const TelegramKeyDerivation._();

  static const String defaultSalt = 'lansync.telegram.v1';

  static Future<Uint8List> deriveKey(
    List<int> masterSecret,
    TelegramKeyDomain domain, {
    List<int>? salt,
  }) async {
    if (masterSecret.isEmpty) {
      throw ArgumentError.value(masterSecret, 'masterSecret', 'пустой секрет');
    }
    final hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
    final derived = await hkdf.deriveKey(
      secretKey: SecretKey(masterSecret),
      nonce: salt ?? utf8.encode(defaultSalt),
      info: utf8.encode(domain.info),
    );
    return Uint8List.fromList(derived.bytes);
  }

  static Future<TelegramKeySet> deriveKeySet(
    List<int> masterSecret, {
    List<int>? salt,
  }) async {
    final media = await deriveKey(
      masterSecret,
      TelegramKeyDomain.media,
      salt: salt,
    );
    final index = await deriveKey(
      masterSecret,
      TelegramKeyDomain.indexData,
      salt: salt,
    );
    final control = await deriveKey(
      masterSecret,
      TelegramKeyDomain.control,
      salt: salt,
    );
    final aiVault = await deriveKey(
      masterSecret,
      TelegramKeyDomain.aiVault,
      salt: salt,
    );
    return TelegramKeySet(
      kMedia: media,
      kIndex: index,
      kControl: control,
      kAiVault: aiVault,
    );
  }
}

// ---------------------------------------------------------------------------
// Конверт ChaCha20-Poly1305
// ---------------------------------------------------------------------------

/// Идентификатор ключа (1 байт) для быстрого отсева неверного ключа.
int telegramKeyId(List<int> key) {
  if (key.length != 32) {
    throw ArgumentError.value(key.length, 'key', 'ключ должен быть 32 байта');
  }
  return crypto.sha256.convert(key).bytes.first;
}

/// AAD конверта: контекст + топик + seq + keyId + assetId/чанк.
class TelegramAad {
  const TelegramAad._();

  static Uint8List encode({
    required String context,
    required String topic,
    required int seq,
    required int keyId,
    String? assetId,
    int? chunkIndex,
    int? totalChunks,
  }) {
    final payload = jsonEncode(<Object?>[
      'lansync-tg-aad-v1',
      context,
      topic,
      seq,
      keyId,
      assetId,
      chunkIndex,
      totalChunks,
    ]);
    return Uint8List.fromList(utf8.encode(payload));
  }
}

/// Бинарный формат конверта Telegram-моста.
///
/// Заголовок: magic(4) `LTG1`, version(1), keyId(1), seq(8, big-endian),
/// nonce(12); далее ciphertext и MAC(16).
class TelegramEnvelope {
  TelegramEnvelope({
    required this.version,
    required this.keyId,
    required this.seq,
    required Uint8List nonce,
    required Uint8List ciphertext,
    required Uint8List mac,
  }) : nonce = Uint8List.fromList(nonce),
       ciphertext = Uint8List.fromList(ciphertext),
       mac = Uint8List.fromList(mac);

  static const List<int> magic = <int>[0x4C, 0x54, 0x47, 0x31];
  static const int currentVersion = 1;
  static const int nonceLength = 12;
  static const int macLength = 16;
  static const int headerLength = 4 + 1 + 1 + 8 + nonceLength;
  static const int minLength = headerLength + macLength + 1;
  static const int defaultPaddingBlock = 256;

  final int version;
  final int keyId;
  final int seq;
  final Uint8List nonce;
  final Uint8List ciphertext;
  final Uint8List mac;

  int get totalLength => headerLength + ciphertext.length + mac.length;

  String get nonceHex => bytesToHex(nonce);

  Uint8List toBytes() {
    if (seq < 0) {
      throw ArgumentError.value(seq, 'seq', 'не может быть отрицательным');
    }
    if (keyId < 0 || keyId > 255) {
      throw ArgumentError.value(keyId, 'keyId', 'вне диапазона 0..255');
    }
    if (nonce.length != nonceLength) {
      throw ArgumentError.value(nonce.length, 'nonce', 'должен быть 12 байт');
    }
    if (mac.length != macLength) {
      throw ArgumentError.value(mac.length, 'mac', 'должен быть 16 байт');
    }
    final out = Uint8List(headerLength + ciphertext.length + mac.length);
    out.setRange(0, 4, magic);
    out[4] = version & 0xff;
    out[5] = keyId & 0xff;
    final view = ByteData.sublistView(out);
    view.setUint32(6, (seq >> 32) & 0xffffffff, Endian.big);
    view.setUint32(10, seq & 0xffffffff, Endian.big);
    out.setRange(14, 14 + nonceLength, nonce);
    out.setRange(headerLength, headerLength + ciphertext.length, ciphertext);
    out.setRange(headerLength + ciphertext.length, out.length, mac);
    return out;
  }

  factory TelegramEnvelope.parse(List<int> bytes) {
    if (bytes.length < minLength) {
      throw const TelegramDecryptException('Слишком короткий конверт');
    }
    for (var i = 0; i < 4; i++) {
      if (bytes[i] != magic[i]) {
        throw const TelegramDecryptException('Неверная сигнатура конверта');
      }
    }
    final version = bytes[4];
    if (version != currentVersion) {
      throw TelegramDecryptException(
        'Неподдерживаемая версия конверта: $version',
      );
    }
    final keyId = bytes[5];
    final view = ByteData.sublistView(
      bytes is Uint8List ? bytes : Uint8List.fromList(bytes),
    );
    final high = view.getUint32(6, Endian.big);
    final low = view.getUint32(10, Endian.big);
    final seq = (high << 32) | low;
    final nonce = Uint8List.fromList(bytes.sublist(14, 14 + nonceLength));
    final cipherEnd = bytes.length - macLength;
    final ciphertext = Uint8List.fromList(
      bytes.sublist(headerLength, cipherEnd),
    );
    final mac = Uint8List.fromList(bytes.sublist(cipherEnd));
    return TelegramEnvelope(
      version: version,
      keyId: keyId,
      seq: seq,
      nonce: nonce,
      ciphertext: ciphertext,
      mac: mac,
    );
  }
}

/// Шифрование/расшифровка конвертов ChaCha20-Poly1305 с padding.
class TelegramEnvelopeCodec {
  TelegramEnvelopeCodec({
    this.paddingBlock = TelegramEnvelope.defaultPaddingBlock,
    Random? random,
  }) : _random = random ?? Random.secure() {
    if (paddingBlock < 1 || paddingBlock > 65536) {
      throw ArgumentError.value(
        paddingBlock,
        'paddingBlock',
        'допустимо 1..65536',
      );
    }
  }

  final int paddingBlock;
  final Random _random;

  static final Chacha20 _aead = Chacha20.poly1305Aead();

  Uint8List _randomBytes(int length) {
    final bytes = Uint8List(length);
    for (var i = 0; i < length; i++) {
      bytes[i] = _random.nextInt(256);
    }
    return bytes;
  }

  Uint8List _pad(List<int> plaintext) {
    final baseLength = 4 + plaintext.length;
    final remainder = baseLength % paddingBlock;
    final padLength = remainder == 0 ? paddingBlock : paddingBlock - remainder;
    final frame = Uint8List(baseLength + padLength);
    ByteData.sublistView(frame).setUint32(0, plaintext.length, Endian.big);
    frame.setRange(4, 4 + plaintext.length, plaintext);
    final randomPadding = _randomBytes(padLength);
    frame.setRange(baseLength, frame.length, randomPadding);
    return frame;
  }

  Uint8List _unpad(Uint8List frame) {
    if (frame.length < 4) {
      throw const TelegramDecryptException('Повреждённый padding конверта');
    }
    final length = ByteData.sublistView(frame).getUint32(0, Endian.big);
    if (length > frame.length - 4) {
      throw const TelegramDecryptException('Некорректная длина padding');
    }
    return Uint8List.fromList(frame.sublist(4, 4 + length));
  }

  /// Шифрует [plaintext] и возвращает бинарный конверт.
  Future<Uint8List> encrypt({
    required List<int> plaintext,
    required List<int> key,
    required int seq,
    required String topic,
    String context = 'chunk',
    String? assetId,
    int? chunkIndex,
    int? totalChunks,
    List<int>? nonce,
  }) async {
    final keyId = telegramKeyId(key);
    final nonceBytes = nonce != null
        ? Uint8List.fromList(nonce)
        : _randomBytes(TelegramEnvelope.nonceLength);
    if (nonceBytes.length != TelegramEnvelope.nonceLength) {
      throw ArgumentError.value(
        nonceBytes.length,
        'nonce',
        'должен быть 12 байт',
      );
    }
    final padded = _pad(plaintext);
    final aad = TelegramAad.encode(
      context: context,
      topic: topic,
      seq: seq,
      keyId: keyId,
      assetId: assetId,
      chunkIndex: chunkIndex,
      totalChunks: totalChunks,
    );
    try {
      final box = await _aead.encrypt(
        padded,
        secretKey: SecretKey(key),
        nonce: nonceBytes,
        aad: aad,
      );
      final envelope = TelegramEnvelope(
        version: TelegramEnvelope.currentVersion,
        keyId: keyId,
        seq: seq,
        nonce: nonceBytes,
        ciphertext: Uint8List.fromList(box.cipherText),
        mac: Uint8List.fromList(box.mac.bytes),
      );
      return envelope.toBytes();
    } finally {
      zeroizeBytes(padded);
    }
  }

  /// Расшифровывает конверт с проверкой AAD/подмены заголовка.
  Future<Uint8List> decrypt({
    required List<int> envelopeBytes,
    required List<int> key,
    required String topic,
    String context = 'chunk',
    String? assetId,
    int? chunkIndex,
    int? totalChunks,
    int? expectedSeq,
  }) async {
    final expectedKeyId = telegramKeyId(key);
    final envelope = TelegramEnvelope.parse(envelopeBytes);
    if (envelope.keyId != expectedKeyId) {
      throw const TelegramDecryptException('Неверный ключ (keyId не совпал)');
    }
    if (expectedSeq != null && envelope.seq != expectedSeq) {
      throw const TelegramDecryptException('Неверный seq конверта');
    }
    final aad = TelegramAad.encode(
      context: context,
      topic: topic,
      seq: envelope.seq,
      keyId: envelope.keyId,
      assetId: assetId,
      chunkIndex: chunkIndex,
      totalChunks: totalChunks,
    );
    final box = SecretBox(
      envelope.ciphertext,
      nonce: envelope.nonce,
      mac: Mac(envelope.mac),
    );
    List<int> clear;
    try {
      clear = await _aead.decrypt(box, secretKey: SecretKey(key), aad: aad);
    } on SecretBoxAuthenticationError {
      throw const TelegramDecryptException(
        'Ошибка аутентификации конверта (AAD/ключ/подмена)',
      );
    } catch (_) {
      throw const TelegramDecryptException('Не удалось расшифровать конверт');
    }
    final clearBytes = Uint8List.fromList(clear);
    try {
      return _unpad(clearBytes);
    } finally {
      zeroizeBytes(clearBytes);
    }
  }
}

/// Шифрование имён/метаданных (JSON) тем же AEAD-конвертом.
class TelegramMetadataCipher {
  TelegramMetadataCipher({int paddingBlock = 64, Random? random})
    : _codec = TelegramEnvelopeCodec(
        paddingBlock: paddingBlock,
        random: random,
      );

  final TelegramEnvelopeCodec _codec;

  Future<Uint8List> encryptMetadata({
    required Map<String, Object?> metadata,
    required List<int> key,
    required int seq,
    required String topic,
    String context = 'meta',
    String? assetId,
  }) {
    final encoded = utf8.encode(jsonEncode(metadata));
    return _codec.encrypt(
      plaintext: encoded,
      key: key,
      seq: seq,
      topic: topic,
      context: context,
      assetId: assetId,
    );
  }

  Future<Map<String, Object?>> decryptMetadata({
    required List<int> envelopeBytes,
    required List<int> key,
    required String topic,
    String context = 'meta',
    String? assetId,
    int? expectedSeq,
  }) async {
    final clear = await _codec.decrypt(
      envelopeBytes: envelopeBytes,
      key: key,
      topic: topic,
      context: context,
      assetId: assetId,
      expectedSeq: expectedSeq,
    );
    try {
      final decoded = jsonDecode(utf8.decode(clear));
      if (decoded is! Map) {
        throw const TelegramDecryptException(
          'Метаданные должны быть JSON-объектом',
        );
      }
      final result = <String, Object?>{};
      for (final entry in decoded.entries) {
        if (entry.key is! String) {
          throw const TelegramDecryptException(
            'Ключи метаданных должны быть строками',
          );
        }
        result[entry.key as String] = entry.value;
      }
      return result;
    } on FormatException catch (error) {
      throw TelegramDecryptException(
        'Повреждённые метаданные: ${error.message}',
      );
    } finally {
      zeroizeBytes(clear);
    }
  }
}

// ---------------------------------------------------------------------------
// Чанкование файлов
// ---------------------------------------------------------------------------

/// Разбиение файла на чанки 16–32 МиБ (настраиваемо; тесты — малые размеры).
class TelegramChunker {
  TelegramChunker({this.chunkSize = defaultChunkSize}) {
    if (chunkSize < 1 || chunkSize > maxChunkSize) {
      throw ArgumentError.value(
        chunkSize,
        'chunkSize',
        'допустимо 1..$maxChunkSize байт',
      );
    }
  }

  static const int defaultChunkSize = 16 * 1024 * 1024;
  static const int recommendedMinChunkSize = 16 * 1024 * 1024;
  static const int maxChunkSize = 32 * 1024 * 1024;

  final int chunkSize;

  static bool isProductionChunkSize(int size) =>
      size >= recommendedMinChunkSize && size <= maxChunkSize;

  int chunkCountFor(int totalBytes) {
    if (totalBytes < 0) {
      throw ArgumentError.value(totalBytes, 'totalBytes');
    }
    if (totalBytes == 0) {
      return 0;
    }
    return (totalBytes + chunkSize - 1) ~/ chunkSize;
  }

  List<Uint8List> split(List<int> data) {
    final chunks = <Uint8List>[];
    for (var offset = 0; offset < data.length; offset += chunkSize) {
      final end = min(offset + chunkSize, data.length);
      chunks.add(Uint8List.fromList(data.sublist(offset, end)));
    }
    return chunks;
  }

  /// Потоковое разбиение без загрузки всего файла в память.
  Stream<Uint8List> splitStream(Stream<List<int>> source) async* {
    final buffer = BytesBuilder(copy: true);
    await for (final part in source) {
      var offset = 0;
      while (offset < part.length) {
        final need = chunkSize - buffer.length;
        final remaining = part.length - offset;
        final take = need < remaining ? need : remaining;
        buffer.add(part.sublist(offset, offset + take));
        offset += take;
        if (buffer.length == chunkSize) {
          yield buffer.takeBytes();
        }
      }
    }
    if (buffer.length > 0) {
      yield buffer.takeBytes();
    }
  }
}

/// Удобная обёртка шифрования чанков с привязкой к assetId/индексу.
class TelegramChunkCipher {
  TelegramChunkCipher({
    int paddingBlock = TelegramEnvelope.defaultPaddingBlock,
    Random? random,
  }) : codec = TelegramEnvelopeCodec(
         paddingBlock: paddingBlock,
         random: random,
       );

  final TelegramEnvelopeCodec codec;

  Future<Uint8List> encryptChunk({
    required List<int> plaintext,
    required List<int> key,
    required String topic,
    required int seq,
    required String assetId,
    required int chunkIndex,
    required int totalChunks,
  }) {
    return codec.encrypt(
      plaintext: plaintext,
      key: key,
      seq: seq,
      topic: topic,
      context: 'chunk',
      assetId: assetId,
      chunkIndex: chunkIndex,
      totalChunks: totalChunks,
    );
  }

  Future<Uint8List> decryptChunk({
    required List<int> envelopeBytes,
    required List<int> key,
    required String topic,
    required String assetId,
    required int chunkIndex,
    required int totalChunks,
    int? expectedSeq,
  }) {
    return codec.decrypt(
      envelopeBytes: envelopeBytes,
      key: key,
      topic: topic,
      context: 'chunk',
      assetId: assetId,
      chunkIndex: chunkIndex,
      totalChunks: totalChunks,
      expectedSeq: expectedSeq,
    );
  }
}

/// Утилиты для hex-представления (реэкспорт из BLAKE3-модуля).
class TelegramHex {
  const TelegramHex._();

  static String encode(List<int> bytes) => bytesToHex(bytes);

  static Uint8List decode(String hex) => hexToBytes(hex);
}
