/// Шифрование локальной базы данных LAN Sync через SQLCipher.
///
/// Ключ (256 бит) генерируется случайно и хранится в защищённом хранилище ОС
/// (Android Keystore / Windows Credential Manager) через [SecretStore].
/// При первом запуске после обновления существующая открытая база
/// автоматически перешифровывается через `sqlcipher_export`. Если SQLCipher
/// недоступен в текущей сборке, приложение продолжает работать с обычной БД
/// и сообщает об этом в аудите безопасности.
library;

import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart' as sqlite3;

import '../crypto/secret_store.dart';

/// Статус шифрования базы данных.
class DbEncryptionStatus {
  const DbEncryptionStatus({
    required this.encrypted,
    this.cipher,
    this.warning,
    this.migratedFromPlaintext = false,
  });

  final bool encrypted;
  final String? cipher;
  final String? warning;
  final bool migratedFromPlaintext;

  String get summary {
    if (encrypted) {
      return 'База данных зашифрована${cipher == null || cipher!.isEmpty ? ' (SQLCipher)' : ' ($cipher)'}';
    }
    return warning ?? 'База данных не зашифрована';
  }
}

class DbEncryptionManager {
  DbEncryptionManager._();

  static const String keyStoreKey = 'db.encryption.key.v1';

  /// Читает или создаёт 256-битный ключ шифрования БД в защищённом хранилище.
  static Future<Uint8List> loadOrCreateKey(SecretStore store) async {
    final stored = await store.read(keyStoreKey);
    if (stored != null && stored.trim().length == 64) {
      final bytes = _hexToBytes(stored.trim());
      if (bytes != null && bytes.length == 32) {
        return bytes;
      }
    }
    final random = Random.secure();
    final key = Uint8List.fromList(
      List<int>.generate(32, (_) => random.nextInt(256)),
    );
    await store.write(keyStoreKey, _bytesToHex(key));
    return key;
  }

  static String _bytesToHex(List<int> bytes) =>
      bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  static Uint8List? _hexToBytes(String hex) {
    if (hex.length.isOdd) {
      return null;
    }
    final result = Uint8List(hex.length ~/ 2);
    for (var i = 0; i < result.length; i++) {
      final value = int.tryParse(hex.substring(i * 2, i * 2 + 2), radix: 16);
      if (value == null) {
        return null;
      }
      result[i] = value;
    }
    return result;
  }

  static String hexKey(Uint8List key) => _bytesToHex(key);

  /// SQL-выражение для установки ключа SQLCipher.
  static String pragmaKeySql(Uint8List key) =>
      "PRAGMA key = \"x'${_bytesToHex(key)}'\";";

  /// Проверяет, является ли файл обычной (незашифрованной) базой SQLite.
  static bool isPlaintextSqliteFile(File file) {
    try {
      if (!file.existsSync() || file.lengthSync() < 16) {
        return false;
      }
      final raf = file.openSync(mode: FileMode.read);
      try {
        final header = raf.readSync(16);
        const expected = 'SQLite format 3\u0000';
        if (header.length != expected.length) {
          return false;
        }
        for (var i = 0; i < expected.length; i++) {
          if (header[i] != expected.codeUnitAt(i)) {
            return false;
          }
        }
        return true;
      } finally {
        raf.closeSync();
      }
    } catch (_) {
      return false;
    }
  }

  /// Проверяет доступность SQLCipher в текущей сборке.
  static String? detectCipherVersion() {
    sqlite3.Database? db;
    try {
      db = sqlite3.sqlite3.openInMemory();
      final rows = db.select('PRAGMA cipher_version;');
      if (rows.isEmpty) {
        return null;
      }
      final value = rows.first.values.first;
      final version = value == null ? '' : '$value'.trim();
      return version.isEmpty ? null : version;
    } catch (_) {
      return null;
    } finally {
      db?.close();
    }
  }

  /// Готовит файл БД к открытию с шифрованием: при необходимости перешифровывает
  /// существующую открытую базу. Возвращает статус (encrypted=false — SQLCipher
  /// недоступен или миграция не удалась, нужно открыть обычную БД).
  static Future<DbEncryptionStatus> prepare({
    required String dbPath,
    required Uint8List key,
  }) async {
    final cipher = detectCipherVersion();
    if (cipher == null) {
      return const DbEncryptionStatus(
        encrypted: false,
        warning:
            'SQLCipher недоступен в этой сборке — база данных не зашифрована',
      );
    }
    final file = File(dbPath);
    final backupPlain = File('$dbPath.plain-backup');
    // Восстановление после аварийного завершения миграции: если основной файл
    // отсутствует, а осталась открытая резервная копия — возвращаем её на место.
    if (!file.existsSync() && backupPlain.existsSync()) {
      try {
        backupPlain.renameSync(dbPath);
      } catch (_) {}
    }
    if (file.existsSync() && backupPlain.existsSync()) {
      // Подчищаем оставшуюся открытую копию от прошлой миграции.
      _secureDelete(backupPlain);
    }
    // Удаляем осиротевшие временные зашифрованные копии от прерванных миграций.
    try {
      for (final entity in file.parent.listSync(followLinks: false)) {
        if (entity is File) {
          final name = entity.uri.pathSegments.isEmpty
              ? ''
              : entity.uri.pathSegments.last;
          if (name.startsWith('lan_sync.enc.') && name.endsWith('.sqlite')) {
            _secureDelete(entity);
          }
        }
      }
    } catch (_) {}
    if (!file.existsSync()) {
      return DbEncryptionStatus(encrypted: true, cipher: cipher);
    }
    if (!isPlaintextSqliteFile(file)) {
      // Уже зашифрована (или повреждена) — проверим ключ.
      if (_canOpenWithKey(dbPath, key)) {
        return DbEncryptionStatus(encrypted: true, cipher: cipher);
      }
      return const DbEncryptionStatus(
        encrypted: false,
        warning: 'Файл базы данных зашифрован, но ключ недоступен. Проверьте хранилище ключей ОС.',
      );
    }
    // Перешифровываем существующую открытую базу.
    final dir = file.parent.path;
    final encryptedPath =
        '$dir${Platform.pathSeparator}lan_sync.enc.${DateTime.now().microsecondsSinceEpoch}.sqlite';
    final target = File(encryptedPath);
    sqlite3.Database? plain;
    try {
      plain = sqlite3.sqlite3.open(dbPath);
      try {
        plain.execute('PRAGMA wal_checkpoint(TRUNCATE);');
      } catch (_) {}
      final hex = _bytesToHex(key);
      final escaped = encryptedPath.replaceAll("'", "''");
      plain.execute("ATTACH DATABASE '$escaped' AS encrypted KEY \"x'$hex'\";");
      plain.execute("SELECT sqlcipher_export('encrypted');");
      plain.execute('DETACH DATABASE encrypted;');
      plain.close();
      plain = null;
      if (!_canOpenWithKey(encryptedPath, key)) {
        throw StateError(
          'Зашифрованная копия не прошла проверку ключом SQLCipher',
        );
      }
      // Удаляем старые WAL/SHM и заменяем файл зашифрованной копией.
      for (final suffix in <String>['-wal', '-shm']) {
        final side = File('$dbPath$suffix');
        if (side.existsSync()) {
          try {
            side.deleteSync();
          } catch (_) {}
        }
      }
      file.renameSync(backupPlain.path);
      try {
        target.renameSync(dbPath);
      } catch (_) {
        // Возвращаем исходный файл, если переименование не удалось.
        if (!file.existsSync() && backupPlain.existsSync()) {
          backupPlain.renameSync(dbPath);
        }
        rethrow;
      }
      final plainRemoved = _secureDelete(backupPlain);
      return DbEncryptionStatus(
        encrypted: true,
        cipher: cipher,
        migratedFromPlaintext: true,
        warning: plainRemoved
            ? null
            : 'Не удалось удалить временную открытую копию БД: ${backupPlain.path}',
      );
    } catch (error) {
      try {
        plain?.close();
      } catch (_) {}
      if (target.existsSync()) {
        try {
          target.deleteSync();
        } catch (_) {}
      }
      return DbEncryptionStatus(
        encrypted: false,
        warning: 'Не удалось перешифровать базу данных через SQLCipher: $error',
      );
    }
  }

  /// Безвозвратно удаляет файл: сначала затирает содержимое нулями, затем
  /// удаляет (при невозможности перезаписи пытается хотя бы удалить файл).
  static bool _secureDelete(File file) {
    try {
      if (!file.existsSync()) {
        return true;
      }
      try {
        final length = file.lengthSync();
        if (length > 0) {
          final raf = file.openSync(mode: FileMode.append);
          try {
            raf.setPositionSync(0);
            final zeros = Uint8List(64 * 1024);
            var remaining = length;
            while (remaining > 0) {
              final chunk = remaining < zeros.length ? remaining : zeros.length;
              raf.writeFromSync(zeros, 0, chunk);
              remaining -= chunk;
            }
            raf.flushSync();
          } finally {
            raf.closeSync();
          }
        }
      } catch (_) {
        // Перезапись недоступна (например, файл только для чтения) — пробуем удалить.
      }
      if (file.existsSync()) {
        file.deleteSync();
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  static bool _canOpenWithKey(String dbPath, Uint8List key) {
    sqlite3.Database? db;
    try {
      db = sqlite3.sqlite3.open(dbPath);
      db.execute("PRAGMA key = \"x'${_bytesToHex(key)}'\";");
      final rows = db.select('SELECT count(*) AS c FROM sqlite_master;');
      return rows.isNotEmpty;
    } catch (_) {
      return false;
    } finally {
      try {
        db?.close();
      } catch (_) {}
    }
  }
}
