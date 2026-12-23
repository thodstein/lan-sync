/// Криптографический модуль LAN Sync.
///
/// Содержит:
///  * генерацию и хранение ключевой пары устройства (Ed25519 + X25519);
///  * вычисление общего сессионного ключа (X25519 + HKDF-SHA256);
///  * AES-256-GCM для сообщений и чанков;
///  * хеширование PIN (Argon2id / PBKDF2-HMAC-SHA256) и защиту от перебора;
///  * генерацию и проверку Recovery Key (25 слов) для Vault;
///  * потоковый расчёт SHA-256 без загрузки файла в ОЗУ.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';

import '../models/file_models.dart' show ByteUtils;
import '../utils/background_tasks.dart';
import 'secret_store.dart';

/// Ключи и идентификатор устройства.
class DeviceIdentity {
  DeviceIdentity({
    required this.deviceId,
    required this.seed,
    required this.ed25519KeyPair,
    required this.x25519KeyPair,
    required this.ed25519PublicKey,
    required this.x25519PublicKey,
  });

  final String deviceId;
  final Uint8List seed;
  final SimpleKeyPair ed25519KeyPair;
  final SimpleKeyPair x25519KeyPair;
  final Uint8List ed25519PublicKey;
  final Uint8List x25519PublicKey;

  String get ed25519PublicKeyBase64 => base64Encode(ed25519PublicKey);
  String get x25519PublicKeyBase64 => base64Encode(x25519PublicKey);
}

/// Зашифрованный конверт AES-256-GCM: nonce (12) + ciphertext + mac (16).
class EncryptedEnvelope {
  const EncryptedEnvelope(this.bytes);

  final Uint8List bytes;

  String toBase64() => base64Encode(bytes);

  static EncryptedEnvelope fromBase64(String value) {
    return EncryptedEnvelope(Uint8List.fromList(base64Decode(value)));
  }
}

/// Сохранённый хеш PIN-кода.
class PinHashRecord {
  const PinHashRecord({
    required this.algorithm,
    required this.saltBase64,
    required this.hashBase64,
    required this.iterations,
    required this.memoryKb,
    required this.parallelism,
    required this.hashLength,
  });

  final String algorithm;
  final String saltBase64;
  final String hashBase64;
  final int iterations;
  final int memoryKb;
  final int parallelism;
  final int hashLength;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'algorithm': algorithm,
    'salt': saltBase64,
    'hash': hashBase64,
    'iterations': iterations,
    'memoryKb': memoryKb,
    'parallelism': parallelism,
    'hashLength': hashLength,
  };

  factory PinHashRecord.fromJson(Map<String, dynamic> json) {
    return PinHashRecord(
      algorithm: '${json['algorithm'] ?? 'argon2id'}',
      saltBase64: '${json['salt'] ?? ''}',
      hashBase64: '${json['hash'] ?? ''}',
      iterations: (json['iterations'] as num?)?.toInt() ?? 2,
      memoryKb: (json['memoryKb'] as num?)?.toInt() ?? 19456,
      parallelism: (json['parallelism'] as num?)?.toInt() ?? 1,
      hashLength: (json['hashLength'] as num?)?.toInt() ?? 32,
    );
  }

  String encode() => jsonEncode(toJson());

  factory PinHashRecord.decode(String raw) {
    return PinHashRecord.fromJson(
      Map<String, dynamic>.from(jsonDecode(raw) as Map),
    );
  }
}

/// Состояние счётчика неверных попыток PIN.
class PinAttemptState {
  const PinAttemptState({this.failures = 0, this.lockedUntil});

  final int failures;
  final DateTime? lockedUntil;

  bool isLockedAt(DateTime now) =>
      lockedUntil != null && lockedUntil!.isAfter(now);

  Duration remainingAt(DateTime now) {
    if (lockedUntil == null) {
      return Duration.zero;
    }
    final diff = lockedUntil!.difference(now);
    return diff.isNegative ? Duration.zero : diff;
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'failures': failures,
    if (lockedUntil != null)
      'lockedUntil': lockedUntil!.toUtc().millisecondsSinceEpoch,
  };

  factory PinAttemptState.fromJson(Map<String, dynamic> json) {
    final lockedRaw = json['lockedUntil'];
    return PinAttemptState(
      failures: (json['failures'] as num?)?.toInt() ?? 0,
      lockedUntil: lockedRaw is int
          ? DateTime.fromMillisecondsSinceEpoch(lockedRaw, isUtc: true)
          : null,
    );
  }
}

/// Результат проверки PIN с учётом блокировки.
class PinAttemptResult {
  const PinAttemptResult({
    required this.success,
    required this.locked,
    required this.failedAttempts,
    required this.lockoutRemaining,
    this.message,
  });

  final bool success;
  final bool locked;
  final int failedAttempts;
  final Duration lockoutRemaining;
  final String? message;
}

/// Политика экспоненциальной задержки после неверных попыток PIN.
class PinLockoutPolicy {
  const PinLockoutPolicy({
    this.freeAttempts = 5,
    this.baseDelay = const Duration(seconds: 30),
    this.maxDelay = const Duration(hours: 1),
    this.maxExponent = 12,
  });

  /// После какого по счёту неверного ввода включается задержка.
  final int freeAttempts;

  /// Задержка после [freeAttempts]-й неверной попытки.
  final Duration baseDelay;

  /// Максимальная задержка.
  final Duration maxDelay;

  final int maxExponent;

  /// Задержка для общего числа неверных попыток [failures].
  Duration delayForFailures(int failures) {
    if (failures < freeAttempts) {
      return Duration.zero;
    }
    final exponent = (failures - freeAttempts).clamp(0, maxExponent);
    final multiplier = 1 << exponent;
    final micros = baseDelay.inMicroseconds * multiplier;
    if (micros >= maxDelay.inMicroseconds) {
      return maxDelay;
    }
    return Duration(microseconds: micros);
  }
}

/// Мнемонический ключ восстановления Vault (24 слова + контрольное слово).
class RecoveryKey {
  const RecoveryKey({required this.words, required this.entropy});

  final List<String> words;
  final Uint8List entropy;

  String get phrase => words.join(' ');

  /// Печатная форма: группы по 5 слов.
  String get printableKey {
    final buffer = StringBuffer();
    for (var i = 0; i < words.length; i++) {
      buffer.write(words[i].toUpperCase());
      if (i != words.length - 1) {
        buffer.write((i + 1) % 5 == 0 ? '\n' : '  ');
      }
    }
    return buffer.toString();
  }

  /// Отпечаток фразы для проверки без раскрытия ключа.
  String get verifier => ByteUtilsHex.sha256Hex(utf8.encode(phrase));
}

class ByteUtilsHex {
  static String sha256Hex(List<int> bytes) =>
      crypto.sha256.convert(bytes).toString();

  static Uint8List sha256Bytes(List<int> bytes) =>
      Uint8List.fromList(crypto.sha256.convert(bytes).bytes);

  static bool constantTimeEquals(List<int> a, List<int> b) {
    if (a.length != b.length) {
      return false;
    }
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= (a[i] ^ b[i]);
    }
    return diff == 0;
  }
}

class _DigestSink implements Sink<crypto.Digest> {
  crypto.Digest? _value;

  crypto.Digest get value {
    final digest = _value;
    if (digest == null) {
      throw StateError('Поток хеширования не был завершён');
    }
    return digest;
  }

  @override
  void add(crypto.Digest data) {
    _value = data;
  }

  @override
  void close() {}
}

/// Основной сервис криптографии.
class CryptoService {
  CryptoService({
    required SecretStore secretStore,
    Random? random,
    DateTime Function()? clock,
    this.lockoutPolicy = const PinLockoutPolicy(),
    this.chunkSize = defaultChunkSize,
  }) : _store = secretStore,
       _random = random ?? Random.secure(),
       _clock = clock ?? DateTime.now;

  static const int defaultChunkSize = 2 * 1024 * 1024;
  static const int nonceLength = 12;
  static const int macLength = 16;

  static const String _seedKey = 'device.seed.v1';
  static const String _pinAttemptsKey = 'pin.attempts.v1';

  final SecretStore _store;
  final Random _random;
  final DateTime Function() _clock;
  final PinLockoutPolicy lockoutPolicy;
  final int chunkSize;

  final Ed25519 _ed25519 = Ed25519();
  final X25519 _x25519 = X25519();
  final AesGcm _aesGcm = AesGcm.with256bits();

  DeviceIdentity? _identity;
  Future<DeviceIdentity>? _identityFuture;

  // ---------------------------------------------------------------------------
  // Случайные данные и хеширование
  // ---------------------------------------------------------------------------

  Uint8List randomBytes(int length) {
    final bytes = Uint8List(length);
    for (var i = 0; i < length; i++) {
      bytes[i] = _random.nextInt(256);
    }
    return bytes;
  }

  String randomHex(int byteLength) {
    final bytes = randomBytes(byteLength);
    final buffer = StringBuffer();
    for (final byte in bytes) {
      buffer.write(byte.toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }

  /// Потоковый SHA-256 файла: файл читается порциями по 64 КБ.
  /// Для файлов от 512 КБ расчёт выносится в фоновый изолят.
  Future<String> sha256File(String path, {int bufferSize = 64 * 1024}) async {
    final file = File(path);
    try {
      final length = await file.length();
      if (length >= backgroundShaFileThreshold) {
        return await sha256FileInBackground(path);
      }
    } catch (_) {
      // Не удалось определить размер/выполнить фоновый расчёт — считаем потоково.
    }
    return sha256Stream(file.openRead());
  }

  /// Потоковый SHA-256 произвольного потока байтов.
  Future<String> sha256Stream(Stream<List<int>> stream) async {
    final output = _DigestSink();
    final input = crypto.sha256.startChunkedConversion(output);
    await for (final chunk in stream) {
      input.add(chunk);
    }
    input.close();
    return output.value.toString();
  }

  /// SHA-256 байтового массива в hex.
  String sha256Bytes(List<int> data) => crypto.sha256.convert(data).toString();

  /// SHA-256 байтового массива (сырые 32 байта).
  Uint8List sha256Digest(List<int> data) =>
      Uint8List.fromList(crypto.sha256.convert(data).bytes);

  // ---------------------------------------------------------------------------
  // Идентичность устройства (Ed25519 + X25519)
  // ---------------------------------------------------------------------------

  /// Идентификатор устройства, выводимый из публичного ключа Ed25519.
  static String deviceIdFromPublicKey(List<int> ed25519PublicKey) {
    final digest = crypto.sha256.convert(ed25519PublicKey).bytes;
    return ByteUtils.toHex(digest.sublist(0, 16));
  }

  /// Загружает ключевую пару устройства или создаёт новую (seed = 32 байта).
  Future<DeviceIdentity> loadOrCreateIdentity() {
    final cached = _identity;
    if (cached != null) {
      return Future<DeviceIdentity>.value(cached);
    }
    final pending = _identityFuture;
    if (pending != null) {
      return pending;
    }
    final future = _loadOrCreateIdentityInternal();
    _identityFuture = future;
    future.whenComplete(() => _identityFuture = null);
    return future;
  }

  Future<DeviceIdentity> _loadOrCreateIdentityInternal() async {
    final stored = await _store.read(_seedKey);
    Uint8List seed;
    if (stored != null && stored.isNotEmpty) {
      seed = Uint8List.fromList(base64Decode(stored));
      if (seed.length != 32) {
        seed = randomBytes(32);
        await _store.write(_seedKey, base64Encode(seed));
      }
    } else {
      seed = randomBytes(32);
      await _store.write(_seedKey, base64Encode(seed));
    }
    final edPair = await _ed25519.newKeyPairFromSeed(seed);
    final xPair = await _x25519.newKeyPairFromSeed(seed);
    final edData = await edPair.extract();
    final xData = await xPair.extract();
    final edPublic = Uint8List.fromList(edData.publicKey.bytes);
    final xPublic = Uint8List.fromList(xData.publicKey.bytes);
    final identity = DeviceIdentity(
      deviceId: deviceIdFromPublicKey(edPublic),
      seed: seed,
      ed25519KeyPair: edPair,
      x25519KeyPair: xPair,
      ed25519PublicKey: edPublic,
      x25519PublicKey: xPublic,
    );
    _identity = identity;
    return identity;
  }

  /// Текущая идентичность (создаёт при первом обращении).
  Future<DeviceIdentity> get identity => loadOrCreateIdentity();

  /// Подпись сообщения ключом Ed25519 устройства.
  Future<Uint8List> sign(List<int> message) async {
    final id = await loadOrCreateIdentity();
    final signature = await _ed25519.sign(message, keyPair: id.ed25519KeyPair);
    return Uint8List.fromList(signature.bytes);
  }

  /// Проверка подписи Ed25519 по публичному ключу (сырые 32 байта).
  Future<bool> verifySignature({
    required List<int> message,
    required List<int> signature,
    required List<int> publicKey,
  }) async {
    try {
      return await _ed25519.verify(
        message,
        signature: Signature(
          signature,
          publicKey: SimplePublicKey(publicKey, type: KeyPairType.ed25519),
        ),
      );
    } catch (_) {
      return false;
    }
  }

  // ---------------------------------------------------------------------------
  // Обмен ключами и сессионный ключ
  // ---------------------------------------------------------------------------

  /// Генерирует эфемерную пару X25519 для рукопожатия.
  Future<SimpleKeyPair> generateEphemeralX25519() => _x25519.newKeyPair();

  /// Извлекает публичный ключ X25519 из пары.
  Future<Uint8List> x25519PublicKeyOf(SimpleKeyPair pair) async {
    final data = await pair.extract();
    return Uint8List.fromList(data.publicKey.bytes);
  }

  /// «Сырой» общий секрет X25519.
  Future<Uint8List> computeSharedSecret({
    required SimpleKeyPair localKeyPair,
    required List<int> remotePublicKey,
  }) async {
    final secret = await _x25519.sharedSecretKey(
      keyPair: localKeyPair,
      remotePublicKey: SimplePublicKey(
        remotePublicKey,
        type: KeyPairType.x25519,
      ),
    );
    return Uint8List.fromList(await secret.extractBytes());
  }

  /// Сессионный ключ: X25519(ephemeral, ephemeral) + X25519(static, static),
  /// смешанные через HKDF-SHA256 с солью из nonce'ов и info-транскриптом.
  Future<Uint8List> deriveSessionKey({
    required SimpleKeyPair localEphemeral,
    required List<int> remoteEphemeralPublic,
    required SimpleKeyPair localIdentityX25519,
    required List<int> remoteIdentityX25519Public,
    required List<int> salt,
    required List<int> info,
  }) async {
    final ephSecret = await computeSharedSecret(
      localKeyPair: localEphemeral,
      remotePublicKey: remoteEphemeralPublic,
    );
    final staticSecret = await computeSharedSecret(
      localKeyPair: localIdentityX25519,
      remotePublicKey: remoteIdentityX25519Public,
    );
    final ikm = Uint8List(ephSecret.length + staticSecret.length)
      ..setRange(0, ephSecret.length, ephSecret)
      ..setRange(
        ephSecret.length,
        ephSecret.length + staticSecret.length,
        staticSecret,
      );
    final hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
    final derived = await hkdf.deriveKey(
      secretKey: SecretKey(ikm),
      nonce: salt,
      info: info,
    );
    return Uint8List.fromList(derived.bytes);
  }

  // ---------------------------------------------------------------------------
  // AES-256-GCM: сообщения и чанки
  // ---------------------------------------------------------------------------

  Future<SecretKey> importAesKey(List<int> keyBytes) async {
    if (keyBytes.length != 32) {
      throw ArgumentError('Ключ AES-256 должен быть длиной 32 байта');
    }
    return SecretKey(keyBytes);
  }

  /// Шифрует байты и возвращает конверт nonce || ciphertext || mac.
  Future<Uint8List> encryptBytes(
    List<int> plaintext,
    List<int> key, {
    List<int> aad = const <int>[],
    List<int>? nonce,
  }) async {
    final secretKey = await importAesKey(key);
    final box = await _aesGcm.encrypt(
      plaintext,
      secretKey: secretKey,
      nonce: nonce ?? randomBytes(nonceLength),
      aad: aad,
    );
    return Uint8List.fromList(box.concatenation());
  }

  /// Расшифровывает конверт nonce || ciphertext || mac.
  Future<Uint8List> decryptBytes(
    List<int> envelope,
    List<int> key, {
    List<int> aad = const <int>[],
  }) async {
    final secretKey = await importAesKey(key);
    if (envelope.length < nonceLength + macLength) {
      throw const FormatException('Слишком короткий зашифрованный конверт');
    }
    final box = SecretBox.fromConcatenation(
      envelope,
      nonceLength: nonceLength,
      macLength: macLength,
    );
    final clear = await _aesGcm.decrypt(box, secretKey: secretKey, aad: aad);
    return Uint8List.fromList(clear);
  }

  /// Шифрует текстовое сообщение и возвращает base64-конверт.
  Future<String> encryptMessage(
    String message,
    List<int> key, {
    List<int> aad = const <int>[],
  }) async {
    final encrypted = await encryptBytes(utf8.encode(message), key, aad: aad);
    return base64Encode(encrypted);
  }

  /// Расшифровывает base64-сообщение.
  Future<String> decryptMessage(
    String envelopeBase64,
    List<int> key, {
    List<int> aad = const <int>[],
  }) async {
    final clear = await decryptBytes(
      base64Decode(envelopeBase64),
      key,
      aad: aad,
    );
    return utf8.decode(clear);
  }

  /// Шифрует чанк файла (по умолчанию до 2 МБ) с привязкой к индексу.
  Future<Uint8List> encryptChunk(
    List<int> chunk,
    List<int> key, {
    required int chunkIndex,
    List<int> aad = const <int>[],
  }) {
    final chunkAad = <int>[...aad, ...utf8.encode('|chunk:$chunkIndex')];
    return encryptBytes(chunk, key, aad: chunkAad);
  }

  /// Расшифровывает чанк файла.
  Future<Uint8List> decryptChunk(
    List<int> envelope,
    List<int> key, {
    required int chunkIndex,
    List<int> aad = const <int>[],
  }) {
    final chunkAad = <int>[...aad, ...utf8.encode('|chunk:$chunkIndex')];
    return decryptBytes(envelope, key, aad: chunkAad);
  }

  // ---------------------------------------------------------------------------
  // PIN: хеширование и защита от перебора
  // ---------------------------------------------------------------------------

  /// Хеширует PIN. По умолчанию используется Argon2id (RFC 9106).
  Future<PinHashRecord> hashPin(
    String pin, {
    String algorithm = 'argon2id',
    Uint8List? salt,
  }) async {
    if (pin.isEmpty) {
      throw ArgumentError('PIN не может быть пустым');
    }
    final saltBytes = salt ?? randomBytes(16);
    if (algorithm == 'pbkdf2-sha256') {
      final derived = await _derivePbkdf2(
        utf8.encode(pin),
        saltBytes,
        iterations: 210000,
        length: 32,
      );
      return PinHashRecord(
        algorithm: 'pbkdf2-sha256',
        saltBase64: base64Encode(saltBytes),
        hashBase64: base64Encode(derived),
        iterations: 210000,
        memoryKb: 0,
        parallelism: 1,
        hashLength: 32,
      );
    }
    const memoryKb = 19456;
    const iterations = 2;
    const parallelism = 1;
    final argon = Argon2id(
      parallelism: parallelism,
      memory: memoryKb,
      iterations: iterations,
      hashLength: 32,
    );
    final derived = await argon.deriveKey(
      secretKey: SecretKey(utf8.encode(pin)),
      nonce: saltBytes,
    );
    final bytes = await derived.extractBytes();
    return PinHashRecord(
      algorithm: 'argon2id',
      saltBase64: base64Encode(saltBytes),
      hashBase64: base64Encode(bytes),
      iterations: iterations,
      memoryKb: memoryKb,
      parallelism: parallelism,
      hashLength: 32,
    );
  }

  /// Проверяет PIN по сохранённому хешу (без учёта блокировки).
  Future<bool> verifyPin(String pin, PinHashRecord record) async {
    final salt = base64Decode(record.saltBase64);
    final expected = base64Decode(record.hashBase64);
    List<int> actual;
    if (record.algorithm == 'pbkdf2-sha256') {
      actual = await _derivePbkdf2(
        utf8.encode(pin),
        salt,
        iterations: record.iterations,
        length: record.hashLength,
      );
    } else {
      final argon = Argon2id(
        parallelism: record.parallelism,
        memory: record.memoryKb,
        iterations: record.iterations,
        hashLength: record.hashLength,
      );
      final derived = await argon.deriveKey(
        secretKey: SecretKey(utf8.encode(pin)),
        nonce: salt,
      );
      actual = await derived.extractBytes();
    }
    return ByteUtilsHex.constantTimeEquals(actual, expected);
  }

  /// Публичный вывод ключа из парольной фразы (PBKDF2-HMAC-SHA256, 256 бит)
  /// для шифрованных пакетов шаринга записей Vault.
  Future<Uint8List> derivePasswordKey(
    String password,
    List<int> salt, {
    int iterations = 100000,
  }) {
    return _derivePbkdf2(
      utf8.encode(password),
      salt,
      iterations: iterations,
      length: 32,
    );
  }

  Future<Uint8List> _derivePbkdf2(
    List<int> password,
    List<int> salt, {
    required int iterations,
    required int length,
  }) async {
    final pbkdf2 = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: iterations,
      bits: length * 8,
    );
    final derived = await pbkdf2.deriveKey(
      secretKey: SecretKey(password),
      nonce: salt,
    );
    return Uint8List.fromList(await derived.extractBytes());
  }

  /// Текущее состояние счётчика неверных попыток PIN.
  Future<PinAttemptState> readPinAttemptState() async {
    final raw = await _store.read(_pinAttemptsKey);
    if (raw == null || raw.isEmpty) {
      return const PinAttemptState();
    }
    try {
      return PinAttemptState.fromJson(
        Map<String, dynamic>.from(jsonDecode(raw) as Map),
      );
    } catch (_) {
      return const PinAttemptState();
    }
  }

  Future<void> _writePinAttemptState(PinAttemptState state) async {
    await _store.write(_pinAttemptsKey, jsonEncode(state.toJson()));
  }

  /// Сбрасывает счётчик неверных попыток (например, после успешного входа).
  Future<void> resetPinAttempts() =>
      _writePinAttemptState(const PinAttemptState());

  /// Оставшееся время блокировки на текущий момент.
  Future<Duration> pinLockoutRemaining() async {
    final state = await readPinAttemptState();
    return state.remainingAt(_clock());
  }

  /// Проверка PIN с экспоненциальной задержкой после 5 неверных попыток.
  Future<PinAttemptResult> verifyPinWithLockout({
    required String pin,
    required PinHashRecord record,
  }) async {
    final now = _clock();
    var state = await readPinAttemptState();
    if (state.isLockedAt(now)) {
      final remaining = state.remainingAt(now);
      return PinAttemptResult(
        success: false,
        locked: true,
        failedAttempts: state.failures,
        lockoutRemaining: remaining,
        message:
            'Слишком много неверных попыток. Повторите через ${remaining.inSeconds + 1} с.',
      );
    }
    // Если срок блокировки истёк — снимаем метку, сохраняя счётчик.
    if (state.lockedUntil != null) {
      state = PinAttemptState(failures: state.failures);
    }
    final ok = await verifyPin(pin, record);
    if (ok) {
      await resetPinAttempts();
      return const PinAttemptResult(
        success: true,
        locked: false,
        failedAttempts: 0,
        lockoutRemaining: Duration.zero,
      );
    }
    final failures = state.failures + 1;
    final delay = lockoutPolicy.delayForFailures(failures);
    final lockedUntil = delay > Duration.zero ? now.add(delay) : null;
    await _writePinAttemptState(
      PinAttemptState(failures: failures, lockedUntil: lockedUntil),
    );
    if (lockedUntil != null) {
      return PinAttemptResult(
        success: false,
        locked: true,
        failedAttempts: failures,
        lockoutRemaining: delay,
        message:
            'Неверный PIN. Блокировка на ${delay.inSeconds} с (попытка №$failures).',
      );
    }
    final left = lockoutPolicy.freeAttempts - failures;
    return PinAttemptResult(
      success: false,
      locked: false,
      failedAttempts: failures,
      lockoutRemaining: Duration.zero,
      message: 'Неверный PIN. Осталось попыток до задержки: $left.',
    );
  }

  // ---------------------------------------------------------------------------
  // Recovery Key (мнемонический ключ восстановления Vault)
  // ---------------------------------------------------------------------------

  static const List<String> recoveryWords = <String>[
    'apple',
    'anchor',
    'arrow',
    'autumn',
    'beach',
    'bear',
    'bench',
    'berry',
    'birch',
    'blade',
    'blaze',
    'bloom',
    'board',
    'boat',
    'bold',
    'bolt',
    'brook',
    'brush',
    'cabin',
    'cable',
    'camel',
    'candle',
    'candy',
    'cargo',
    'castle',
    'cedar',
    'chain',
    'chalk',
    'charm',
    'cherry',
    'chess',
    'chief',
    'cider',
    'circle',
    'cliff',
    'cloud',
    'clover',
    'coast',
    'cobra',
    'cocoa',
    'comet',
    'coral',
    'cotton',
    'crane',
    'crater',
    'crown',
    'crystal',
    'dance',
    'dawn',
    'deer',
    'delta',
    'desert',
    'diamond',
    'dolphin',
    'donor',
    'dragon',
    'dream',
    'drift',
    'eagle',
    'earth',
    'ember',
    'engine',
    'epoch',
    'essay',
    'falcon',
    'feather',
    'field',
    'flame',
    'flint',
    'flower',
    'flute',
    'forest',
    'fossil',
    'fox',
    'frost',
    'galaxy',
    'garden',
    'glacier',
    'globe',
    'glory',
    'grace',
    'grain',
    'grape',
    'grass',
    'gravel',
    'grove',
    'habit',
    'harbor',
    'harmony',
    'hawk',
    'hazel',
    'heart',
    'heron',
    'hill',
    'honey',
    'horizon',
    'horse',
    'hotel',
    'humble',
    'iceberg',
    'indigo',
    'iris',
    'island',
    'ivory',
    'jade',
    'jaguar',
    'jasmine',
    'jelly',
    'jewel',
    'joker',
    'journey',
    'joy',
    'jungle',
    'keystone',
    'kite',
    'koala',
    'lagoon',
    'lake',
    'lantern',
    'lark',
    'lava',
    'leaf',
    'lemon',
    'lily',
    'linen',
    'lion',
    'lizard',
    'lobby',
    'lotus',
    'lunar',
    'lynx',
    'magnet',
    'mango',
    'maple',
    'marble',
    'meadow',
    'melon',
    'meteor',
    'mint',
    'mirror',
    'mist',
    'monarch',
    'moon',
    'moss',
    'mountain',
    'mouse',
    'myth',
    'nectar',
    'needle',
    'noble',
    'north',
    'novel',
    'nutmeg',
    'oak',
    'oasis',
    'ocean',
    'olive',
    'onyx',
    'opal',
    'orbit',
    'orchid',
    'otter',
    'owl',
    'oyster',
    'panda',
    'panther',
    'paper',
    'parcel',
    'peach',
    'pearl',
    'pebble',
    'pelican',
    'pepper',
    'petal',
    'phoenix',
    'pilot',
    'pine',
    'pixel',
    'planet',
    'plum',
    'pocket',
    'polar',
    'pond',
    'poppy',
    'prism',
    'pulse',
    'pumpkin',
    'quartz',
    'quill',
    'rabbit',
    'radar',
    'raft',
    'rain',
    'raven',
    'reef',
    'ribbon',
    'ridge',
    'river',
    'robin',
    'rocket',
    'rose',
    'ruby',
    'sail',
    'salmon',
    'sand',
    'sapphire',
    'satin',
    'scale',
    'scarlet',
    'shadow',
    'shell',
    'shore',
    'silver',
    'sky',
    'slate',
    'sleep',
    'smoke',
    'snow',
    'solar',
    'song',
    'spark',
    'spice',
    'spring',
    'spruce',
    'square',
    'star',
    'steam',
    'stone',
    'storm',
    'story',
    'stream',
    'sugar',
    'summer',
    'summit',
    'sun',
    'swan',
    'sweet',
    'swift',
    'sword',
    'symbol',
    'tango',
    'temple',
    'thorn',
    'thunder',
    'tiger',
    'timber',
    'toast',
    'topaz',
    'torch',
    'trail',
    'train',
    'tree',
    'tribe',
    'tulip',
    'tundra',
    'turtle',
  ];

  static const int recoveryEntropyWords = 24;
  static const int recoveryTotalWords = 25;

  Map<String, int>? _recoveryIndexCache;

  Map<String, int> get _recoveryIndex {
    final cached = _recoveryIndexCache;
    if (cached != null) {
      return cached;
    }
    final map = <String, int>{};
    for (var i = 0; i < recoveryWords.length; i++) {
      map[recoveryWords[i]] = i;
    }
    _recoveryIndexCache = map;
    return map;
  }

  /// Генерирует новый ключ восстановления (24 слова энтропии + контрольное слово).
  RecoveryKey generateRecoveryKey() {
    final entropy = randomBytes(recoveryEntropyWords);
    final checksum = sha256Digest(entropy).first;
    final words = <String>[
      for (final byte in entropy) recoveryWords[byte],
      recoveryWords[checksum],
    ];
    return RecoveryKey(words: words, entropy: entropy);
  }

  /// Разбирает и проверяет контрольную сумму фразы восстановления.
  RecoveryKey parseRecoveryKey(String phrase) {
    final normalized = phrase
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z\s]'), ' ')
        .trim()
        .split(RegExp(r'\s+'))
        .where((part) => part.isNotEmpty)
        .toList();
    if (normalized.length != recoveryTotalWords) {
      throw const FormatException(
        'Ключ восстановления должен состоять из 25 слов',
      );
    }
    final index = _recoveryIndex;
    final entropy = Uint8List(recoveryEntropyWords);
    for (var i = 0; i < recoveryEntropyWords; i++) {
      final wordIndex = index[normalized[i]];
      if (wordIndex == null) {
        throw FormatException('Неизвестное слово ключа: ${normalized[i]}');
      }
      entropy[i] = wordIndex;
    }
    final checksumWord = normalized[recoveryEntropyWords];
    final checksumIndex = index[checksumWord];
    if (checksumIndex == null) {
      throw FormatException('Неизвестное контрольное слово: $checksumWord');
    }
    final expected = sha256Digest(entropy).first;
    if (checksumIndex != expected) {
      throw const FormatException(
        'Контрольная сумма ключа восстановления не совпадает',
      );
    }
    return RecoveryKey(
      words: List<String>.unmodifiable(normalized),
      entropy: entropy,
    );
  }

  /// Проверяет корректность фразы и (опционально) её отпечаток.
  bool verifyRecoveryKey(String phrase, {String? expectedVerifier}) {
    try {
      final key = parseRecoveryKey(phrase);
      if (expectedVerifier == null || expectedVerifier.isEmpty) {
        return true;
      }
      final actual = utf8.encode(key.verifier);
      final expected = utf8.encode(expectedVerifier);
      return ByteUtilsHex.constantTimeEquals(actual, expected);
    } on FormatException {
      return false;
    }
  }

  /// Выводит 32-байтный ключ из парольной фразы (PBKDF2-HMAC-SHA256).
  ///
  /// Используется для шифрованных экспортов/импортов (например, passkeys);
  /// сама фраза не сохраняется и не логируется.
  Future<Uint8List> derivePassphraseKey(
    String passphrase, {
    required List<int> salt,
    int iterations = 150000,
  }) {
    return _derivePbkdf2(
      utf8.encode(passphrase),
      salt,
      iterations: iterations,
      length: 32,
    );
  }

  /// KEK для обёртки мастер-ключа Vault, выведенный из фразы восстановления.
  Future<Uint8List> deriveRecoveryKek(
    RecoveryKey key, {
    required List<int> salt,
    int iterations = 210000,
  }) {
    final password = utf8.encode('lansync-recovery-v1:${key.phrase}');
    return _derivePbkdf2(password, salt, iterations: iterations, length: 32);
  }

  /// Шифрует мастер-ключ Vault ключом, производным от Recovery Key.
  Future<Uint8List> wrapWithRecoveryKey({
    required List<int> masterKey,
    required RecoveryKey recoveryKey,
    required List<int> salt,
    int iterations = 210000,
  }) async {
    final kek = await deriveRecoveryKek(
      recoveryKey,
      salt: salt,
      iterations: iterations,
    );
    return encryptBytes(
      masterKey,
      kek,
      aad: utf8.encode('lansync-vault-recovery-v1'),
    );
  }

  /// Расшифровывает мастер-ключ Vault с помощью Recovery Key.
  Future<Uint8List> unwrapWithRecoveryKey({
    required List<int> wrapped,
    required RecoveryKey recoveryKey,
    required List<int> salt,
    int iterations = 210000,
  }) async {
    final kek = await deriveRecoveryKek(
      recoveryKey,
      salt: salt,
      iterations: iterations,
    );
    return decryptBytes(
      wrapped,
      kek,
      aad: utf8.encode('lansync-vault-recovery-v1'),
    );
  }
}
