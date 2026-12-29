/// Хранение мастер-секрета/ключей и MTProto-сессии Telegram только в
/// защищённом хранилище (SecretStore) с шифрованием сессии и зашифрованным
/// экспортом/импортом ключей.
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../../core/crypto/secret_store.dart';
import 'telegram_crypto.dart';

/// Ошибка расшифровки резервной копии ключей Telegram.
class TelegramBackupException implements Exception {
  const TelegramBackupException(this.message);

  final String message;

  @override
  String toString() => 'TelegramBackupException: $message';
}

/// Сессия MTProto (секреты не попадают в KV/БД/логи).
class TelegramSessionData {
  TelegramSessionData({
    required this.authKeyBase64,
    this.userId,
    this.dcId = 2,
    this.serverSaltBase64 = '',
    this.isBot = false,
    Map<String, Object?> extra = const <String, Object?>{},
  }) : extra = Map<String, Object?>.unmodifiable(extra);

  final String authKeyBase64;
  final int? userId;
  final int dcId;
  final String serverSaltBase64;
  final bool isBot;
  final Map<String, Object?> extra;

  static const Set<String> _allowedKeys = <String>{
    'authKeyBase64',
    'userId',
    'dcId',
    'serverSaltBase64',
    'isBot',
    'extra',
  };

  void validate() {
    if (authKeyBase64.isEmpty || authKeyBase64.length > 2048) {
      throw const FormatException('Некорректный authKeyBase64');
    }
    try {
      final bytes = base64Decode(authKeyBase64);
      if (bytes.isEmpty) {
        throw const FormatException('Пустой authKey');
      }
    } on FormatException {
      throw const FormatException('authKeyBase64 не является base64');
    }
    if (userId != null && userId! <= 0) {
      throw const FormatException('userId должен быть положительным');
    }
    if (dcId < 1 || dcId > 5) {
      throw const FormatException('dcId должен быть в диапазоне 1..5');
    }
    if (serverSaltBase64.isNotEmpty) {
      try {
        base64Decode(serverSaltBase64);
      } on FormatException {
        throw const FormatException('serverSaltBase64 не является base64');
      }
    }
  }

  Map<String, Object?> toJson() {
    validate();
    return <String, Object?>{
      'authKeyBase64': authKeyBase64,
      if (userId != null) 'userId': userId,
      'dcId': dcId,
      'serverSaltBase64': serverSaltBase64,
      'isBot': isBot,
      'extra': extra,
    };
  }

  factory TelegramSessionData.fromJson(Map<String, Object?> json) {
    final unknown = json.keys.toSet().difference(_allowedKeys);
    if (unknown.isNotEmpty) {
      throw FormatException(
        'Неизвестные поля TelegramSessionData: ${unknown.join(', ')}',
      );
    }
    final auth = json['authKeyBase64'];
    if (auth is! String) {
      throw const FormatException('authKeyBase64 должен быть строкой');
    }
    final userIdRaw = json['userId'];
    if (userIdRaw != null && userIdRaw is! int) {
      throw const FormatException('userId должен быть int');
    }
    final dcRaw = json['dcId'];
    final dcId = dcRaw is int ? dcRaw : 2;
    final saltRaw = json['serverSaltBase64'];
    final salt = saltRaw is String ? saltRaw : '';
    final isBotRaw = json['isBot'];
    final extraRaw = json['extra'];
    final extra = <String, Object?>{};
    if (extraRaw != null) {
      if (extraRaw is! Map) {
        throw const FormatException('extra должен быть объектом');
      }
      for (final entry in extraRaw.entries) {
        if (entry.key is! String) {
          throw const FormatException('Ключи extra должны быть строками');
        }
        extra[entry.key as String] = entry.value;
      }
    }
    final session = TelegramSessionData(
      authKeyBase64: auth,
      userId: userIdRaw as int?,
      dcId: dcId,
      serverSaltBase64: salt,
      isBot: isBotRaw == true,
      extra: extra,
    );
    session.validate();
    return session;
  }

  @override
  String toString() =>
      'TelegramSessionData(userId: $userId, dcId: $dcId, isBot: $isBot)';
}

/// Хранилище Telegram-сессии и ключей (только SecretStore).
class TelegramSessionStore {
  TelegramSessionStore({
    required SecretStore secretStore,
    DateTime Function()? clock,
    Random? random,
    int defaultBackupIterations = 150000,
  }) : _store = secretStore,
       _clock = clock ?? DateTime.now,
       _random = random ?? Random.secure(),
       _defaultBackupIterations = defaultBackupIterations {
    if (defaultBackupIterations < minBackupIterations) {
      throw ArgumentError.value(
        defaultBackupIterations,
        'defaultBackupIterations',
        'PBKDF2 должно быть не менее $minBackupIterations итераций',
      );
    }
  }

  static const String seedSecretKey = 'v2.telegram.seed.v1';
  static const String sessionSecretKey = 'v2.telegram.session.v1';
  static const int minBackupIterations = 100000;
  static const String backupFormat = 'lansync-telegram-key-backup';
  static const String backupAad = 'lansync.telegram.backup.v1';
  static const String sessionAad = 'lansync.telegram.session.v1';

  final SecretStore _store;
  final DateTime Function() _clock;
  final Random _random;
  final int _defaultBackupIterations;

  Uint8List _randomBytes(int length) {
    final bytes = Uint8List(length);
    for (var i = 0; i < length; i++) {
      bytes[i] = _random.nextInt(256);
    }
    return bytes;
  }

  Future<bool> get isConfigured async {
    final raw = await _store.read(seedSecretKey);
    return raw != null && raw.isNotEmpty;
  }

  /// Сохраняет мастер-секрет (seed) в SecretStore.
  Future<void> saveMasterSeed(List<int> seed) async {
    if (seed.length < 16 || seed.length > 64) {
      throw ArgumentError.value(seed.length, 'seed', 'допустимо 16..64 байт');
    }
    await _store.write(seedSecretKey, base64Encode(seed));
  }

  /// Настраивает ключи из BIP-39 мнемоники (фраза не сохраняется и не логируется).
  Future<void> configureFromMnemonic(
    String phrase, {
    String passphrase = '',
  }) async {
    final seed = await Bip39.mnemonicToSeed(phrase, passphrase: passphrase);
    try {
      await saveMasterSeed(seed);
    } finally {
      zeroizeBytes(seed);
    }
  }

  /// Настраивает ключи из мастер-секрета OmniCore (DEK).
  Future<void> configureFromMasterSecret(List<int> masterSecret) =>
      saveMasterSeed(masterSecret);

  /// Читает мастер-секрет (только SecretStore).
  Future<Uint8List?> readMasterSeed() async {
    final raw = await _store.read(seedSecretKey);
    if (raw == null || raw.isEmpty) {
      return null;
    }
    try {
      final bytes = Uint8List.fromList(base64Decode(raw));
      if (bytes.length < 16 || bytes.length > 64) {
        throw const FormatException('bad length');
      }
      return bytes;
    } catch (_) {
      throw StateError('Повреждённый мастер-секрет Telegram в SecretStore');
    }
  }

  Future<Uint8List> _requireMasterSeed() async {
    final seed = await readMasterSeed();
    if (seed == null) {
      throw StateError('Ключи Telegram не настроены');
    }
    return seed;
  }

  /// Выводит набор ключей k_media/k_index/k_control/k_ai_vault.
  Future<TelegramKeySet> deriveKeys({List<int>? salt}) async {
    final seed = await _requireMasterSeed();
    try {
      return await TelegramKeyDerivation.deriveKeySet(seed, salt: salt);
    } finally {
      zeroizeBytes(seed);
    }
  }

  Future<Uint8List> _deriveSessionKey(Uint8List seed) async {
    final hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
    final derived = await hkdf.deriveKey(
      secretKey: SecretKey(seed),
      nonce: utf8.encode(TelegramKeyDerivation.defaultSalt),
      info: utf8.encode('lansync/tg/v1/session'),
    );
    return Uint8List.fromList(derived.bytes);
  }

  /// Шифрует и сохраняет сессию MTProto в SecretStore (AES-256-GCM).
  Future<void> saveSession(TelegramSessionData session) async {
    session.validate();
    final seed = await _requireMasterSeed();
    final key = await _deriveSessionKey(seed);
    zeroizeBytes(seed);
    try {
      final nonce = _randomBytes(12);
      final box = await AesGcm.with256bits().encrypt(
        utf8.encode(jsonEncode(session.toJson())),
        secretKey: SecretKey(key),
        nonce: nonce,
        aad: utf8.encode(sessionAad),
      );
      final bytes = box.concatenation();
      await _store.write(sessionSecretKey, base64Encode(bytes));
    } finally {
      zeroizeBytes(key);
    }
  }

  /// Читает и расшифровывает сессию MTProto.
  Future<TelegramSessionData?> readSession() async {
    final raw = await _store.read(sessionSecretKey);
    if (raw == null || raw.isEmpty) {
      return null;
    }
    final seed = await _requireMasterSeed();
    final key = await _deriveSessionKey(seed);
    zeroizeBytes(seed);
    Uint8List? clear;
    try {
      final bytes = base64Decode(raw);
      if (bytes.length < 12 + 16) {
        throw StateError('Повреждённая Telegram-сессия');
      }
      final box = SecretBox.fromConcatenation(
        bytes,
        nonceLength: 12,
        macLength: 16,
      );
      final decrypted = await AesGcm.with256bits().decrypt(
        box,
        secretKey: SecretKey(key),
        aad: utf8.encode(sessionAad),
      );
      clear = Uint8List.fromList(decrypted);
      final decoded = jsonDecode(utf8.decode(clear));
      if (decoded is! Map) {
        throw StateError('Повреждённая Telegram-сессия');
      }
      return TelegramSessionData.fromJson(Map<String, Object?>.from(decoded));
    } on StateError {
      rethrow;
    } catch (_) {
      throw StateError('Не удалось расшифровать Telegram-сессию');
    } finally {
      zeroizeBytes(key);
      if (clear != null) {
        zeroizeBytes(clear);
      }
    }
  }

  Future<void> deleteSession() => _store.delete(sessionSecretKey);

  Future<void> clearAll() async {
    await _store.delete(sessionSecretKey);
    await _store.delete(seedSecretKey);
  }

  /// Экспортирует зашифрованный бэкап ключей/сессии.
  ///
  /// Формат: JSON-конверт; содержимое (seed + сессия) зашифровано AES-256-GCM
  /// ключом PBKDF2-HMAC-SHA256 (≥100000 итераций). BIP-39-фраза не хранится
  /// и не экспортируется.
  Future<String> exportEncryptedBackup({
    required String passphrase,
    int? iterations,
  }) async {
    if (passphrase.isEmpty) {
      throw ArgumentError.value(
        passphrase,
        'passphrase',
        'не может быть пустой',
      );
    }
    final rounds = iterations ?? _defaultBackupIterations;
    if (rounds < minBackupIterations) {
      throw ArgumentError.value(
        rounds,
        'iterations',
        'должно быть не менее $minBackupIterations',
      );
    }
    final seed = await _requireMasterSeed();
    final session = await readSession();
    final salt = _randomBytes(16);
    final nonce = _randomBytes(12);
    final key = await _deriveBackupKey(passphrase, salt, rounds);
    Uint8List? plain;
    try {
      final payload = jsonEncode(<String, Object?>{
        'version': 1,
        'createdAtMs': _clock().millisecondsSinceEpoch,
        'seed': base64Encode(seed),
        'session': session?.toJson(),
      });
      plain = Uint8List.fromList(utf8.encode(payload));
      final box = await AesGcm.with256bits().encrypt(
        plain,
        secretKey: SecretKey(key),
        nonce: nonce,
        aad: utf8.encode(backupAad),
      );
      final envelope = <String, Object?>{
        'format': backupFormat,
        'version': 1,
        'kdf': 'PBKDF2-HMAC-SHA256',
        'iterations': rounds,
        'salt': base64Encode(salt),
        'nonce': base64Encode(nonce),
        'ciphertext': base64Encode(box.cipherText),
        'mac': base64Encode(box.mac.bytes),
      };
      return jsonEncode(envelope);
    } finally {
      zeroizeBytes(seed);
      zeroizeBytes(key);
      if (plain != null) {
        zeroizeBytes(plain);
      }
    }
  }

  Future<Uint8List> _deriveBackupKey(
    String passphrase,
    List<int> salt,
    int iterations,
  ) async {
    final pbkdf2 = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: iterations,
      bits: 256,
    );
    final derived = await pbkdf2.deriveKey(
      secretKey: SecretKey(utf8.encode(passphrase)),
      nonce: salt,
    );
    return Uint8List.fromList(await derived.extractBytes());
  }

  /// Импортирует зашифрованный бэкап ключей и сессии.
  Future<void> importEncryptedBackup({
    required String backupJson,
    required String passphrase,
  }) async {
    if (passphrase.isEmpty) {
      throw const TelegramBackupException(
        'Парольная фраза не может быть пустой',
      );
    }
    Map<String, Object?> envelope;
    try {
      final decoded = jsonDecode(backupJson);
      if (decoded is! Map) {
        throw const FormatException('not a map');
      }
      envelope = Map<String, Object?>.from(decoded);
    } catch (_) {
      throw const TelegramBackupException('Повреждённый формат бэкапа');
    }
    const allowed = <String>{
      'format',
      'version',
      'kdf',
      'iterations',
      'salt',
      'nonce',
      'ciphertext',
      'mac',
    };
    if (envelope.keys.toSet().difference(allowed).isNotEmpty) {
      throw const TelegramBackupException('Неизвестные поля бэкапа');
    }
    if (envelope['format'] != backupFormat) {
      throw const TelegramBackupException('Неверный формат бэкапа');
    }
    if (envelope['version'] != 1) {
      throw const TelegramBackupException('Неподдерживаемая версия бэкапа');
    }
    if (envelope['kdf'] != 'PBKDF2-HMAC-SHA256') {
      throw const TelegramBackupException('Неподдерживаемая KDF бэкапа');
    }
    final roundsRaw = envelope['iterations'];
    if (roundsRaw is! int || roundsRaw < minBackupIterations) {
      throw const TelegramBackupException(
        'Недостаточное число итераций PBKDF2',
      );
    }
    final saltRaw = envelope['salt'];
    final nonceRaw = envelope['nonce'];
    final cipherRaw = envelope['ciphertext'];
    final macRaw = envelope['mac'];
    if (saltRaw is! String ||
        nonceRaw is! String ||
        cipherRaw is! String ||
        macRaw is! String) {
      throw const TelegramBackupException('Некорректные поля шифротекста');
    }
    Uint8List salt;
    Uint8List nonce;
    Uint8List cipherText;
    Uint8List macBytes;
    try {
      salt = Uint8List.fromList(base64Decode(saltRaw));
      nonce = Uint8List.fromList(base64Decode(nonceRaw));
      cipherText = Uint8List.fromList(base64Decode(cipherRaw));
      macBytes = Uint8List.fromList(base64Decode(macRaw));
    } on FormatException {
      throw const TelegramBackupException('Некорректный base64 в бэкапе');
    }
    if (salt.length < 16 || nonce.length != 12 || macBytes.length != 16) {
      throw const TelegramBackupException('Некорректные размеры полей бэкапа');
    }
    final key = await _deriveBackupKey(passphrase, salt, roundsRaw);
    Uint8List? clear;
    try {
      final box = SecretBox(cipherText, nonce: nonce, mac: Mac(macBytes));
      final decrypted = await AesGcm.with256bits().decrypt(
        box,
        secretKey: SecretKey(key),
        aad: utf8.encode(backupAad),
      );
      clear = Uint8List.fromList(decrypted);
      final decoded = jsonDecode(utf8.decode(clear));
      if (decoded is! Map) {
        throw const TelegramBackupException('Повреждённое содержимое бэкапа');
      }
      final payload = Map<String, Object?>.from(decoded);
      const payloadAllowed = <String>{
        'version',
        'createdAtMs',
        'seed',
        'session',
      };
      if (payload.keys.toSet().difference(payloadAllowed).isNotEmpty) {
        throw const TelegramBackupException('Неизвестные поля содержимого');
      }
      if (payload['version'] != 1) {
        throw const TelegramBackupException(
          'Неподдерживаемая версия содержимого',
        );
      }
      final seedRaw = payload['seed'];
      if (seedRaw is! String) {
        throw const TelegramBackupException('В бэкапе отсутствует seed');
      }
      Uint8List seed;
      try {
        seed = Uint8List.fromList(base64Decode(seedRaw));
      } on FormatException {
        throw const TelegramBackupException('Повреждённый seed в бэкапе');
      }
      if (seed.length < 16 || seed.length > 64) {
        zeroizeBytes(seed);
        throw const TelegramBackupException('Некорректная длина seed');
      }
      TelegramSessionData? session;
      final sessionRaw = payload['session'];
      if (sessionRaw != null) {
        if (sessionRaw is! Map) {
          zeroizeBytes(seed);
          throw const TelegramBackupException('Повреждённая сессия в бэкапе');
        }
        try {
          session = TelegramSessionData.fromJson(
            Map<String, Object?>.from(sessionRaw),
          );
        } catch (_) {
          zeroizeBytes(seed);
          throw const TelegramBackupException('Повреждённая сессия в бэкапе');
        }
      }
      try {
        await saveMasterSeed(seed);
      } finally {
        zeroizeBytes(seed);
      }
      if (session != null) {
        await saveSession(session);
      } else {
        await deleteSession();
      }
    } on TelegramBackupException {
      rethrow;
    } on SecretBoxAuthenticationError {
      throw const TelegramBackupException(
        'Неверная парольная фраза или повреждённый бэкап',
      );
    } catch (_) {
      throw const TelegramBackupException(
        'Не удалось расшифровать бэкап ключей',
      );
    } finally {
      zeroizeBytes(key);
      if (clear != null) {
        zeroizeBytes(clear);
      }
    }
  }
}
