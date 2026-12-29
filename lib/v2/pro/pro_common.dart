/// Общие примитивы модулей «Экосистема ПРО» (v2.0).
///
/// Содержит контракты KV-хранилища без секретов, AES-256-GCM шифрование
/// локальных данных модулей и базовый интерфейс модуля для фасада
/// [ProModulesController]. Ключи шифрования в KV не попадают: они живут в
/// [SecretStore] либо передаются явно (в тестах — фиксированный ключ).
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../../core/crypto/secret_store.dart';
import '../../core/database/app_database.dart';

/// Идентификаторы модулей «Экосистемы ПРО».
enum ProModuleId {
  screenRecall('screen_recall'),
  meetingScribe('meeting_scribe'),
  kvm('kvm'),
  continuityClipboard('continuity_clipboard'),
  visualRpa('visual_rpa'),
  tripGuard('trip_guard'),
  selfUpdater('self_updater');

  const ProModuleId(this.wireName);

  final String wireName;

  static ProModuleId? tryParse(String raw) {
    final normalized = raw.trim();
    for (final value in ProModuleId.values) {
      if (value.wireName == normalized || value.name == normalized) {
        return value;
      }
    }
    return null;
  }
}

/// Минимальный интерфейс модуля для фасада ПРО.
abstract class ProModule {
  ProModuleId get moduleId;

  bool get isRunning;

  Future<void> start();

  Future<void> stop();

  /// Немедленная зачистка данных/буфера и запрет записи до [unlock].
  Future<void> panicLock();

  /// Разблокировка после [panicLock].
  Future<void> unlock();

  Map<String, dynamic> status();
}

/// KV-хранилище модулей ПРО (без секретов; в продакшене — SQLCipher KV).
abstract class ProKvStore {
  Future<String?> read(String key);

  Future<void> write(String key, String value);

  Future<void> delete(String key);
}

/// Реализация поверх Drift/SQLCipher [AppDatabase].
class AppDatabaseProKvStore implements ProKvStore {
  AppDatabaseProKvStore(this._db);

  final AppDatabase _db;

  @override
  Future<String?> read(String key) => _db.getKv(key);

  @override
  Future<void> write(String key, String value) => _db.setKv(key, value);

  @override
  Future<void> delete(String key) => _db.removeKv(key);
}

/// Оперативное KV-хранилище для тестов и сценариев восстановления.
class InMemoryProKvStore implements ProKvStore {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

/// Шифр AES-256-GCM для локальных данных модулей ПРО.
abstract class ProCipher {
  Future<Uint8List> encrypt(
    List<int> plaintext, {
    List<int> aad = const <int>[],
  });

  Future<Uint8List> decrypt(
    List<int> envelope, {
    List<int> aad = const <int>[],
  });

  Future<String> encryptString(
    String plaintext, {
    List<int> aad = const <int>[],
  }) async {
    final bytes = await encrypt(utf8.encode(plaintext), aad: aad);
    return base64Encode(bytes);
  }

  Future<String> decryptString(
    String envelopeBase64, {
    List<int> aad = const <int>[],
  }) async {
    final clear = await decrypt(base64Decode(envelopeBase64), aad: aad);
    return utf8.decode(clear);
  }

  Future<String> encryptBytesToBase64(
    List<int> plaintext, {
    List<int> aad = const <int>[],
  }) async {
    final bytes = await encrypt(plaintext, aad: aad);
    return base64Encode(bytes);
  }

  Future<Uint8List> decryptFromBase64(
    String envelopeBase64, {
    List<int> aad = const <int>[],
  }) {
    return decrypt(base64Decode(envelopeBase64), aad: aad);
  }
}

/// Ошибка целостности/расшифровки данных модуля ПРО.
class ProCryptoException implements Exception {
  const ProCryptoException(this.message);

  final String message;

  @override
  String toString() => 'ProCryptoException: $message';
}

/// AES-256-GCM (nonce 12 байт + ciphertext + MAC 16 байт).
class AesGcmProCipher extends ProCipher {
  AesGcmProCipher(List<int> keyBytes) : _key = Uint8List.fromList(keyBytes) {
    if (_key.length != 32) {
      throw ArgumentError('Ключ AES-256 должен быть длиной 32 байта');
    }
  }

  static const int nonceLength = 12;
  static const int macLength = 16;

  final Uint8List _key;
  final AesGcm _aead = AesGcm.with256bits();

  @override
  Future<Uint8List> encrypt(
    List<int> plaintext, {
    List<int> aad = const <int>[],
  }) async {
    final box = await _aead.encrypt(
      plaintext,
      secretKey: SecretKey(_key),
      aad: aad,
    );
    return Uint8List.fromList(box.concatenation());
  }

  @override
  Future<Uint8List> decrypt(
    List<int> envelope, {
    List<int> aad = const <int>[],
  }) async {
    if (envelope.length < nonceLength + macLength) {
      throw const ProCryptoException('Слишком короткий зашифрованный конверт');
    }
    try {
      final box = SecretBox.fromConcatenation(
        envelope,
        nonceLength: nonceLength,
        macLength: macLength,
      );
      final clear = await _aead.decrypt(
        box,
        secretKey: SecretKey(_key),
        aad: aad,
      );
      return Uint8List.fromList(clear);
    } catch (_) {
      throw const ProCryptoException('Не удалось расшифровать данные');
    }
  }

  /// Загружает ключ из [SecretStore] или генерирует новый 32-байтовый ключ.
  static Future<AesGcmProCipher> fromSecretStore(
    SecretStore store, {
    String keyName = 'pro_modules_master_key_v1',
  }) async {
    final existing = await store.read(keyName);
    if (existing != null && existing.trim().isNotEmpty) {
      try {
        final decoded = base64Decode(existing.trim());
        if (decoded.length == 32) {
          return AesGcmProCipher(decoded);
        }
      } catch (_) {
        // Повреждённый ключ заменяется новым (старые данные станут
        // недоступны; это безопаснее, чем использовать слабый ключ).
      }
    }
    final random = Random.secure();
    final fresh = List<int>.generate(32, (_) => random.nextInt(256));
    await store.write(keyName, base64Encode(fresh));
    return AesGcmProCipher(fresh);
  }
}

/// Безопасный разбор JSON-объекта из KV (повреждённые данные игнорируются).
Map<String, dynamic>? decodeJsonMap(String? raw) {
  if (raw == null || raw.trim().isEmpty) {
    return null;
  }
  try {
    final decoded = jsonDecode(raw);
    if (decoded is Map) {
      return Map<String, dynamic>.from(decoded);
    }
  } catch (_) {
    // Игнорируем повреждённый JSON.
  }
  return null;
}

/// Гекс-хеш SHA-256 (используется для идентификаторов/аудита без секретов).
String hexEncode(List<int> bytes) {
  final buffer = StringBuffer();
  for (final byte in bytes) {
    buffer.write(byte.toRadixString(16).padLeft(2, '0'));
  }
  return buffer.toString();
}

/// Генерирует криптостойкий случайный идентификатор (hex).
String randomHexId(int byteLength, {Random? random}) {
  final source = random ?? Random.secure();
  final bytes = List<int>.generate(byteLength, (_) => source.nextInt(256));
  return hexEncode(bytes);
}

/// Кодирует PCM16-моно в WAV-контейнер (для локального STT/расшифровки).
Uint8List encodePcm16Wav(
  List<int> pcmBytes, {
  int sampleRate = 16000,
  int channels = 1,
}) {
  final dataLength = pcmBytes.length;
  final byteRate = sampleRate * channels * 2;
  final blockAlign = channels * 2;
  final header = BytesBuilder();
  void writeAscii(String value) => header.add(ascii.encode(value));
  void writeUint32(int value) {
    header.add(<int>[
      value & 0xFF,
      (value >> 8) & 0xFF,
      (value >> 16) & 0xFF,
      (value >> 24) & 0xFF,
    ]);
  }

  void writeUint16(int value) {
    header.add(<int>[value & 0xFF, (value >> 8) & 0xFF]);
  }

  writeAscii('RIFF');
  writeUint32(36 + dataLength);
  writeAscii('WAVE');
  writeAscii('fmt ');
  writeUint32(16);
  writeUint16(1);
  writeUint16(channels);
  writeUint32(sampleRate);
  writeUint32(byteRate);
  writeUint16(blockAlign);
  writeUint16(16);
  writeAscii('data');
  writeUint32(dataLength);
  header.add(pcmBytes);
  return header.toBytes();
}
