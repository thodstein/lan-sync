/// Встроенное зашифрованное хранилище паролей LAN Sync (AES-256-GCM + Recovery Key).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:drift/drift.dart' show Value;
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:pointycastle/export.dart' as pc;

import '../../core/crypto/crypto_service.dart';
import '../../core/crypto/secret_store.dart';
import '../../core/database/app_database.dart';
import '../../core/models/enums.dart';
import '../../core/utils/clipboard_port.dart';
import '../../core/utils/native_bridge.dart';
import '../../network/transport/secure_connection.dart';
import 'totp.dart';
import 'vault_external_import.dart';

export 'vault_external_import.dart'
    show
        VaultImportConflictPolicy,
        VaultImportPreview,
        VaultImportPreviewItem,
        VaultImportResult,
        maxKdbxKeyfileBytes;

/// Ошибка хранилища паролей.
class VaultException implements Exception {
  const VaultException(this.message);

  final String message;

  @override
  String toString() => 'VaultException: $message';
}

/// Результат первичного создания Vault (нужно показать и подтвердить Recovery Key).
class VaultInitResult {
  const VaultInitResult({required this.recoveryKey, required this.fingerprint});

  final RecoveryKey recoveryKey;
  final String fingerprint;
}

/// Результат восстановления из файла .lsyncvault.
class VaultRestoreResult {
  const VaultRestoreResult({
    required this.restoredEntries,
    required this.totalEntries,
    required this.recoveryKeyVerified,
    this.totpRestored = 0,
  });

  final int restoredEntries;
  final int totalEntries;
  final bool recoveryKeyVerified;
  final int totpRestored;
}

/// Расшифрованная запись TOTP-аутентификатора (для UI и экспорта кодов).
class TotpItem {
  const TotpItem({
    required this.id,
    required this.issuer,
    required this.account,
    required this.secret,
    required this.createdAt,
    required this.updatedAt,
    this.algorithm = TotpAlgorithm.sha1,
    this.digits = TotpGenerator.defaultDigits,
    this.period = TotpGenerator.defaultPeriod,
  });

  final String id;
  final String issuer;
  final String account;
  final String secret;
  final DateTime createdAt;
  final DateTime updatedAt;
  final TotpAlgorithm algorithm;
  final int digits;
  final int period;

  String get title =>
      issuer.isEmpty ? (account.isEmpty ? 'TOTP' : account) : issuer;
}

/// Старый пароль из истории изменений записи (расшифровывается после re-auth).
class PasswordHistoryItem {
  const PasswordHistoryItem({required this.password, required this.changedAt});

  final String password;
  final DateTime changedAt;
}

/// Проблемная запись Vault из аудита надёжности (без раскрытия пароля).
class PasswordHealthIssue {
  const PasswordHealthIssue({
    required this.entryId,
    required this.title,
    required this.username,
    required this.reason,
    this.updatedAt,
  });

  final String entryId;
  final String title;
  final String username;

  /// Причина: `'weak'` | `'empty'` | `'reused'` | `'old'`.
  final String reason;
  final DateTime? updatedAt;
}

/// Итоги аудита надёжности паролей в Vault (без раскрытия открытых паролей).
class PasswordHealthReport {
  const PasswordHealthReport({
    required this.totalEntries,
    required this.weakEntries,
    required this.emptyEntries,
    required this.reusedEntries,
    required this.reusedGroups,
    required this.minimumLength,
    this.issues = const <PasswordHealthIssue>[],
    this.oldEntries = 0,
    this.error,
  });

  static const PasswordHealthReport empty = PasswordHealthReport(
    totalEntries: 0,
    weakEntries: 0,
    emptyEntries: 0,
    reusedEntries: 0,
    reusedGroups: 0,
    minimumLength: 12,
  );

  final int totalEntries;
  final int weakEntries;
  final int emptyEntries;
  final int reusedEntries;
  final int reusedGroups;
  final int minimumLength;

  /// Детали проблемных записей (по одной записи с приоритетом причины).
  final List<PasswordHealthIssue> issues;

  /// Количество записей старше порога `maxAge` (не влияет на healthScore).
  final int oldEntries;
  final String? error;

  bool get isHealthy => weakEntries == 0 && reusedGroups == 0;
  bool get hasIssues => !isHealthy || oldEntries > 0;
  bool get hasError => error != null && error!.isNotEmpty;

  /// Доля записей без замечаний (0.0–1.0).
  double get healthScore {
    if (totalEntries == 0) {
      return 1;
    }
    final problemEntries = (weakEntries + reusedEntries).clamp(0, totalEntries);
    return ((totalEntries - problemEntries) / totalEntries)
        .clamp(0.0, 1.0)
        .toDouble();
  }
}

/// Статус автоматической резервной копии Vault на ПК.
class VaultBackupInfo {
  const VaultBackupInfo({
    this.directoryPath,
    this.filePath,
    this.exists = false,
    this.updatedAt,
  });

  final String? directoryPath;
  final String? filePath;
  final bool exists;
  final DateTime? updatedAt;

  bool get configured => filePath != null && filePath!.isNotEmpty;
}

/// Разбор CSV (RFC 4180): поддерживает кавычки, запятые и переводы строк в полях.
List<List<String>> parseCsv(String input) {
  var text = input;
  if (text.isNotEmpty && text.codeUnitAt(0) == 0xFEFF) {
    text = text.substring(1);
  }
  final rows = <List<String>>[];
  var row = <String>[];
  final field = StringBuffer();
  var inQuotes = false;
  var i = 0;
  while (i < text.length) {
    final ch = text[i];
    if (inQuotes) {
      if (ch == '"') {
        if (i + 1 < text.length && text[i + 1] == '"') {
          field.write('"');
          i += 2;
          continue;
        }
        inQuotes = false;
        i++;
        continue;
      }
      field.write(ch);
      i++;
      continue;
    }
    if (ch == '"') {
      inQuotes = true;
      i++;
      continue;
    }
    if (ch == ',') {
      row.add(field.toString());
      field.clear();
      i++;
      continue;
    }
    if (ch == '\r' || ch == '\n') {
      if (ch == '\r' && i + 1 < text.length && text[i + 1] == '\n') {
        i++;
      }
      row.add(field.toString());
      field.clear();
      rows.add(row);
      row = <String>[];
      i++;
      continue;
    }
    field.write(ch);
    i++;
  }
  if (field.isNotEmpty || row.isNotEmpty) {
    row.add(field.toString());
    rows.add(row);
  }
  return rows;
}

String _encodeCsvField(String value) {
  if (value.contains(',') ||
      value.contains('"') ||
      value.contains('\n') ||
      value.contains('\r')) {
    return '"${value.replaceAll('"', '""')}"';
  }
  return value;
}

/// Кодирует строки в CSV.
String encodeCsv(List<List<String>> rows) {
  final buffer = StringBuffer();
  for (final row in rows) {
    buffer.write(row.map(_encodeCsvField).join(','));
    buffer.write('\r\n');
  }
  return buffer.toString();
}

class _TaggedEntry {
  const _TaggedEntry(this.entry, this.key);

  final PasswordEntry entry;
  final Uint8List? key;
}

/// Строка истории паролей для синхронизации/резервной копии.
class _HistoryRow {
  const _HistoryRow({
    required this.entryId,
    required this.encryptedPassword,
    required this.changedAt,
  });

  final String entryId;
  final String encryptedPassword;
  final DateTime changedAt;
}

/// Запись о найденном в утечке пароле (без раскрытия самого пароля).
class BreachedPasswordInfo {
  const BreachedPasswordInfo({
    required this.entryId,
    required this.title,
    required this.username,
    required this.count,
  });

  final String entryId;
  final String title;
  final String username;

  /// Сколько раз пароль встречался в утечках по данным HIBP.
  final int count;
}

/// Чистая функция разбора ответа HIBP range API: возвращает количество утечек
/// для SHA-1-суффикса [suffix] из [rangeResponse] (строки `SUFFIX:COUNT`).
int hibpCountForSuffix(String suffix, String rangeResponse) {
  final wanted = suffix.trim().toUpperCase();
  for (final rawLine in rangeResponse.split(RegExp(r'\r?\n'))) {
    final line = rawLine.trim();
    if (line.isEmpty) {
      continue;
    }
    final colon = line.indexOf(':');
    if (colon <= 0) {
      continue;
    }
    final candidate = line.substring(0, colon).trim().toUpperCase();
    if (candidate == wanted) {
      return int.tryParse(line.substring(colon + 1).trim()) ?? 0;
    }
  }
  return 0;
}

/// Результат импорта passkeys из шифрованного конверта.
class PasskeyImportResult {
  const PasskeyImportResult({
    required this.imported,
    required this.skipped,
    required this.total,
  });

  final int imported;
  final int skipped;
  final int total;
}

/// Результат проверки фразы Recovery Key (без раскрытия секрета).
class RecoveryPhraseCheckResult {
  const RecoveryPhraseCheckResult({
    required this.valid,
    required this.wordCount,
    required this.checksumValid,
    this.message,
  });

  final bool valid;
  final int wordCount;
  final bool checksumValid;
  final String? message;
}

/// Сервис Vault: мастер-ключ, Recovery Key, CRUD, CSV, .lsyncvault и синхронизация.
class PasswordVaultService {
  PasswordVaultService({
    required AppDatabase db,
    required CryptoService crypto,
    required SecretStore secretStore,
    ClipboardPort clipboard = const SystemClipboardPort(),
    DateTime Function()? clock,
    this.recoveryIterations = 100000,
    Future<Directory?> Function()? backupDirectoryProvider,
  }) : _db = db,
       _crypto = crypto,
       _store = secretStore,
       _clipboard = clipboard,
       _clock = clock ?? DateTime.now,
       _backupDirectoryProvider = backupDirectoryProvider;

  /// Имя автоматической резервной копии в системной подпапке [КорневаяПапка]/Vault.
  static const String automaticBackupFileName = 'lan_sync_backup.lsyncvault';

  static const String _masterKeyKey = 'vault.master.key.v1';
  static const String _recoverySaltKey = 'vault.recovery.salt.v1';
  static const String _recoveryWrapKey = 'vault.recovery.wrap.v1';
  static const String _recoveryVerifierKey = 'vault.recovery.verifier.v1';
  static const String _recoveryConfirmedKey = 'vault.recovery.confirmed.v1';
  static const String _aadPrefix = 'lansync-password-v1|';
  static const String _totpAadPrefix = 'lansync-totp-v1|';
  static const String _vaultFileFormat = 'lsyncvault';

  final AppDatabase _db;
  final CryptoService _crypto;
  final SecretStore _store;
  final ClipboardPort _clipboard;
  final DateTime Function() _clock;
  final int recoveryIterations;
  final Future<Directory?> Function()? _backupDirectoryProvider;

  Uint8List? _cachedMasterKey;
  Timer? _clipboardClearTimer;
  bool _backupRunning = false;
  bool _backupDirty = false;
  String? _lastBackupPath;

  /// Путь последней созданной автоматической резервной копии.
  String? get lastAutomaticBackupPath => _lastBackupPath;

  // ---------------------------------------------------------------------------
  // Мастер-ключ и Recovery Key
  // ---------------------------------------------------------------------------

  /// Создано ли хранилище (есть ли мастер-ключ).
  Future<bool> isInitialized() async => (await _readMasterKey()) != null;

  Future<Uint8List?> _readMasterKey() async {
    final cached = _cachedMasterKey;
    if (cached != null) {
      return cached;
    }
    final stored = await _store.read(_masterKeyKey);
    if (stored == null || stored.isEmpty) {
      return null;
    }
    try {
      final decoded = base64Decode(stored);
      if (decoded.length != 32) {
        return null;
      }
      final key = Uint8List.fromList(decoded);
      _cachedMasterKey = key;
      return key;
    } catch (_) {
      return null;
    }
  }

  Future<Uint8List> _requireMasterKey() async {
    final key = await _readMasterKey();
    if (key == null) {
      throw const VaultException(
        'Хранилище паролей не инициализировано. Создайте его и сохраните ключ восстановления (Recovery Key).',
      );
    }
    return key;
  }

  Future<void> _setMasterKey(Uint8List key) async {
    if (key.length != 32) {
      throw const VaultException('Некорректная длина мастер-ключа Vault');
    }
    final copy = Uint8List.fromList(key);
    _cachedMasterKey = copy;
    await _store.write(_masterKeyKey, base64Encode(copy));
  }

  String _fingerprint(List<int> key) =>
      _crypto.sha256Bytes(key).substring(0, 16);

  String _newUuid() {
    final random = _crypto.randomBytes(16);
    random[6] = (random[6] & 0x0f) | 0x40;
    random[8] = (random[8] & 0x3f) | 0x80;
    final hex = random
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
  }

  /// Создаёт новое хранилище: мастер-ключ + Recovery Key (25 слов).
  ///
  /// Возвращает ключ восстановления — пользователь обязан сохранить его и
  /// подтвердить подтверждением [confirmRecoveryKeySaved].
  Future<VaultInitResult> createVault() async {
    if (await isInitialized()) {
      throw const VaultException(
        'Хранилище паролей уже создано. Для смены ключа используйте перегенерацию Recovery Key.',
      );
    }
    final master = _crypto.randomBytes(32);
    await _setMasterKey(master);
    final recoveryKey = await _issueRecoveryKey(master);
    await _store.write(_recoveryConfirmedKey, 'false');
    await _touchVaultUpdatedAt();
    await _log(
      fileName: 'Vault',
      message: 'Создано хранилище паролей; сгенерирован ключ восстановления (Recovery Key).',
    );
    _scheduleAutoBackup();
    return VaultInitResult(
      recoveryKey: recoveryKey,
      fingerprint: _fingerprint(master),
    );
  }

  Future<RecoveryKey> _issueRecoveryKey(Uint8List master) async {
    final recoveryKey = _crypto.generateRecoveryKey();
    final salt = _crypto.randomBytes(16);
    final wrapped = await _crypto.wrapWithRecoveryKey(
      masterKey: master,
      recoveryKey: recoveryKey,
      salt: salt,
      iterations: recoveryIterations,
    );
    await _store.write(_recoverySaltKey, base64Encode(salt));
    await _store.write(_recoveryWrapKey, base64Encode(wrapped));
    await _store.write(_recoveryVerifierKey, recoveryKey.verifier);
    return recoveryKey;
  }

  /// Генерирует новый ключ восстановления (старая фраза становится недействительной).
  Future<RecoveryKey> regenerateRecoveryKey() async {
    final master = await _requireMasterKey();
    final recoveryKey = await _issueRecoveryKey(master);
    await _store.write(_recoveryConfirmedKey, 'false');
    await _log(
      fileName: 'Vault',
      message: 'Сгенерирован новый ключ восстановления (Recovery Key).',
    );
    _scheduleAutoBackup();
    return recoveryKey;
  }

  /// Пользователь подтвердил, что сохранил ключ восстановления.
  Future<void> confirmRecoveryKeySaved() async {
    await _store.write(_recoveryConfirmedKey, 'true');
    _scheduleAutoBackup();
  }

  /// Подтверждён ли ключ восстановления.
  Future<bool> isRecoveryKeyConfirmed() async =>
      (await _store.read(_recoveryConfirmedKey)) == 'true';

  /// Есть ли локально сохранённый ключ восстановления (обёртка мастер-ключа).
  Future<bool> hasRecoveryKey() async {
    final wrap = await _store.read(_recoveryWrapKey);
    return wrap != null && wrap.isNotEmpty;
  }

  /// Проверяет, подходит ли фраза к текущему хранилищу (без разблокировки).
  Future<bool> verifyRecoveryPhrase(String phrase) async {
    final verifier = await _store.read(_recoveryVerifierKey);
    if (verifier == null || verifier.isEmpty) {
      return false;
    }
    return _crypto.verifyRecoveryKey(phrase, expectedVerifier: verifier);
  }

  /// Подробная проверка фразы Recovery Key для мастера в UI.
  ///
  /// Не изменяет Vault и не логирует фразу.
  Future<RecoveryPhraseCheckResult> checkRecoveryPhrase(String phrase) async {
    final normalized = phrase
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z\s]'), ' ')
        .trim()
        .split(RegExp(r'\s+'))
        .where((part) => part.isNotEmpty)
        .toList(growable: false);
    final wordCount = normalized.length;
    final verifier = await _store.read(_recoveryVerifierKey);
    if (verifier == null || verifier.isEmpty) {
      return RecoveryPhraseCheckResult(
        valid: false,
        wordCount: wordCount,
        checksumValid: false,
        message: 'Ключ восстановления для этого устройства не настроен. Создайте Vault или восстановите .lsyncvault.',
      );
    }
    try {
      _crypto.parseRecoveryKey(phrase);
    } on FormatException catch (error) {
      return RecoveryPhraseCheckResult(
        valid: false,
        wordCount: wordCount,
        checksumValid: false,
        message: error.message,
      );
    }
    final ok = _crypto.verifyRecoveryKey(phrase, expectedVerifier: verifier);
    if (!ok) {
      return RecoveryPhraseCheckResult(
        valid: false,
        wordCount: wordCount,
        checksumValid: true,
        message: 'Фраза Recovery Key не подходит к этому хранилищу',
      );
    }
    return RecoveryPhraseCheckResult(
      valid: true,
      wordCount: wordCount,
      checksumValid: true,
    );
  }

  /// Восстанавливает доступ к локальному хранилищу по фразе Recovery Key.
  Future<void> unlockWithRecoveryKey(String phrase) async {
    final saltB64 = await _store.read(_recoverySaltKey);
    final wrapB64 = await _store.read(_recoveryWrapKey);
    final verifier = await _store.read(_recoveryVerifierKey);
    if (saltB64 == null ||
        wrapB64 == null ||
        saltB64.isEmpty ||
        wrapB64.isEmpty) {
      throw const VaultException(
        'Ключ восстановления для этого устройства не найден. Импортируйте резервный файл .lsyncvault.',
      );
    }
    final RecoveryKey key;
    try {
      key = _crypto.parseRecoveryKey(phrase);
    } on FormatException catch (error) {
      throw VaultException(
        'Некорректный ключ восстановления: ${error.message}',
      );
    }
    if (verifier != null &&
        verifier.isNotEmpty &&
        !_crypto.verifyRecoveryKey(phrase, expectedVerifier: verifier)) {
      throw const VaultException(
        'Ключ восстановления не подходит к этому хранилищу',
      );
    }
    Uint8List master;
    try {
      master = await _crypto.unwrapWithRecoveryKey(
        wrapped: base64Decode(wrapB64),
        recoveryKey: key,
        salt: base64Decode(saltB64),
        iterations: recoveryIterations,
      );
    } catch (_) {
      throw const VaultException(
        'Не удалось расшифровать мастер-ключ по Recovery Key',
      );
    }
    await _setMasterKey(master);
    await _store.write(_recoveryConfirmedKey, 'true');
    await _log(
      fileName: 'Vault',
      message: 'Доступ к хранилищу паролей восстановлен по Recovery Key.',
    );
    _scheduleAutoBackup();
  }

  // ---------------------------------------------------------------------------
  // Шифрование паролей (AES-256-GCM, AAD = id записи)
  // ---------------------------------------------------------------------------

  List<int> _aadFor(String entryId) => utf8.encode('$_aadPrefix$entryId');

  Future<String> _encryptWithKey(
    String plain,
    List<int> key,
    String entryId,
  ) async {
    final envelope = await _crypto.encryptBytes(
      utf8.encode(plain),
      key,
      aad: _aadFor(entryId),
    );
    return base64Encode(envelope);
  }

  Future<String> _decryptWithKey(
    String encryptedBase64,
    List<int> key,
    String entryId,
  ) async {
    if (encryptedBase64.isEmpty) {
      return '';
    }
    try {
      final clear = await _crypto.decryptBytes(
        base64Decode(encryptedBase64),
        key,
        aad: _aadFor(entryId),
      );
      return utf8.decode(clear);
    } catch (_) {
      throw VaultException(
        'Не удалось расшифровать пароль записи $entryId (неверный мастер-ключ или повреждённые данные)',
      );
    }
  }

  // ---------------------------------------------------------------------------
  // CRUD записей и буфер обмена
  // ---------------------------------------------------------------------------

  Future<int> clipboardAutoClearSeconds() async {
    try {
      final settings = await _db.getSettings();
      final value = settings.clipboardAutoClearSeconds;
      return value <= 0 ? 30 : value;
    } catch (_) {
      return 30;
    }
  }

  /// Список записей с поиском по названию, логину, URL и заметкам.
  Future<List<PasswordEntry>> searchEntries({String query = ''}) async {
    final entries = await _db.getPasswordEntries();
    return _filterEntries(entries, query);
  }

  /// Поток активных записей с поиском.
  Stream<List<PasswordEntry>> watchEntries({String query = ''}) {
    return _db.watchPasswordEntries().map(
      (entries) => _filterEntries(entries, query),
    );
  }

  List<PasswordEntry> _filterEntries(
    List<PasswordEntry> entries,
    String query,
  ) {
    final normalized = query.trim().toLowerCase();
    if (normalized.isEmpty) {
      return entries;
    }
    return entries
        .where(
          (entry) =>
              entry.title.toLowerCase().contains(normalized) ||
              entry.username.toLowerCase().contains(normalized) ||
              entry.url.toLowerCase().contains(normalized) ||
              entry.notes.toLowerCase().contains(normalized) ||
              entry.category.toLowerCase().contains(normalized) ||
              entry.tags.toLowerCase().contains(normalized),
        )
        .toList(growable: false);
  }

  String _normalizeTags(String tags) {
    final seen = <String>{};
    for (final raw in tags.split(RegExp(r'[,\n;]'))) {
      final tag = raw.trim();
      if (tag.isNotEmpty) {
        seen.add(tag.toLowerCase());
      }
    }
    final ordered = seen.toList()..sort();
    return ordered.join(', ');
  }

  /// Создаёт новую (id == null) или обновляет существующую запись.
  ///
  /// При смене пароля предыдущее значение сохраняется в истории изменений
  /// (зашифровано мастер-ключом Vault, последние 20 значений на запись).
  Future<PasswordEntry> saveEntry({
    String? id,
    required String title,
    String username = '',
    required String password,
    String url = '',
    String notes = '',
    String? category,
    String? tags,
    bool? isFavorite,
  }) async {
    final key = await _requireMasterKey();
    final now = _clock().toUtc();
    if (id == null || id.isEmpty) {
      final newId = _newUuid();
      final encrypted = await _encryptWithKey(password, key, newId);
      final entry = PasswordEntry(
        id: newId,
        title: title.trim(),
        username: username.trim(),
        encryptedPassword: encrypted,
        url: url.trim(),
        notes: notes.trim(),
        category: (category ?? '').trim(),
        tags: _normalizeTags(tags ?? ''),
        isFavorite: isFavorite ?? false,
        updatedAt: now,
        isDeleted: false,
      );
      await _db.upsertPasswordEntry(_entryToCompanion(entry));
      await _touchVaultUpdatedAt(now);
      _scheduleAutoBackup();
      unawaited(refreshAutofillCache());
      return entry;
    }
    final existing = await _db.getPasswordEntry(id);
    if (existing == null) {
      throw const VaultException('Запись пароля не найдена');
    }
    var passwordChanged = false;
    if (existing.encryptedPassword.isNotEmpty) {
      try {
        final oldPassword = await _decryptWithKey(
          existing.encryptedPassword,
          key,
          id,
        );
        passwordChanged = oldPassword != password;
      } catch (_) {
        // Не удалось расшифровать старый пароль — сохраняем как есть, без истории.
      }
    }
    if (passwordChanged) {
      await _db.insertPasswordHistory(
        entryId: id,
        encryptedPassword: existing.encryptedPassword,
        changedAt: existing.updatedAt,
      );
      await _db.trimPasswordHistory(id);
    }
    final encrypted = await _encryptWithKey(password, key, id);
    final updated = existing.copyWith(
      title: title.trim(),
      username: username.trim(),
      encryptedPassword: encrypted,
      url: url.trim(),
      notes: notes.trim(),
      category: category == null ? existing.category : category.trim(),
      tags: tags == null ? existing.tags : _normalizeTags(tags),
      isFavorite: isFavorite ?? existing.isFavorite,
      updatedAt: now,
      isDeleted: false,
    );
    await _db.upsertPasswordEntry(_entryToCompanion(updated));
    await _touchVaultUpdatedAt(now);
    _scheduleAutoBackup();
    unawaited(refreshAutofillCache());
    return updated;
  }

  /// Помечает запись избранной/обычной (без re-auth: метаданные, не секрет).
  Future<PasswordEntry> setFavorite(String id, bool favorite) async {
    final existing = await _db.getPasswordEntry(id);
    if (existing == null || existing.isDeleted) {
      throw const VaultException('Запись пароля не найдена');
    }
    if (existing.isFavorite == favorite) {
      return existing;
    }
    final now = _clock().toUtc();
    final updated = existing.copyWith(isFavorite: favorite, updatedAt: now);
    await _db.upsertPasswordEntry(_entryToCompanion(updated));
    await _touchVaultUpdatedAt(now);
    _scheduleAutoBackup();
    return updated;
  }

  /// История изменений пароля записи (расшифрованные пароли; вызывать после re-auth).
  Future<List<PasswordHistoryItem>> revealPasswordHistory(
    String entryId,
  ) async {
    final key = await _requireMasterKey();
    final rows = await _db.getPasswordHistory(entryId);
    final result = <PasswordHistoryItem>[];
    for (final row in rows) {
      try {
        final plain = await _decryptWithKey(
          row.encryptedPassword,
          key,
          entryId,
        );
        result.add(
          PasswordHistoryItem(password: plain, changedAt: row.changedAt),
        );
      } catch (_) {
        // Повреждённая запись истории пропускается.
      }
    }
    return result;
  }

  /// Количество сохранённых старых паролей записи.
  Future<int> passwordHistoryCount(String entryId) async {
    return (await _db.getPasswordHistory(entryId)).length;
  }

  /// Мягкое удаление (tombstone для слияния между устройствами).
  Future<void> deleteEntry(String id) async {
    final existing = await _db.getPasswordEntry(id);
    if (existing == null) {
      return;
    }
    final now = _clock().toUtc();
    final tombstone = existing.copyWith(isDeleted: true, updatedAt: now);
    await _db.upsertPasswordEntry(_entryToCompanion(tombstone));
    await _touchVaultUpdatedAt(now);
    _scheduleAutoBackup();
    unawaited(refreshAutofillCache());
  }

  // ---------------------------------------------------------------------------
  // TOTP-аутентификатор (RFC 6238): секреты шифруются мастер-ключом Vault
  // ---------------------------------------------------------------------------

  List<int> _totpAadFor(String entryId) =>
      utf8.encode('$_totpAadPrefix$entryId');

  Future<String> _encryptTotpSecret(
    String plain,
    List<int> key,
    String entryId,
  ) async {
    final envelope = await _crypto.encryptBytes(
      utf8.encode(plain),
      key,
      aad: _totpAadFor(entryId),
    );
    return base64Encode(envelope);
  }

  Future<String> _decryptTotpSecret(
    String encryptedBase64,
    List<int> key,
    String entryId,
  ) async {
    try {
      final clear = await _crypto.decryptBytes(
        base64Decode(encryptedBase64),
        key,
        aad: _totpAadFor(entryId),
      );
      return utf8.decode(clear);
    } catch (_) {
      throw VaultException(
        'Не удалось расшифровать секрет TOTP $entryId (неверный мастер-ключ или повреждённые данные)',
      );
    }
  }

  /// Список TOTP-записей с расшифрованными секретами.
  Future<List<TotpItem>> listTotpItems() async {
    final key = await _readMasterKey();
    if (key == null) {
      return const <TotpItem>[];
    }
    final rows = await _db.getTotpEntries();
    final result = <TotpItem>[];
    for (final row in rows) {
      if (row.isDeleted) {
        continue;
      }
      try {
        final secret = await _decryptTotpSecret(
          row.encryptedSecret,
          key,
          row.id,
        );
        result.add(
          TotpItem(
            id: row.id,
            issuer: row.issuer,
            account: row.account,
            secret: secret,
            createdAt: row.createdAt,
            updatedAt: row.updatedAt,
            algorithm: TotpAlgorithmX.parse(row.algorithm),
            digits: row.digits,
            period: row.period,
          ),
        );
      } catch (_) {
        // Повреждённая запись пропускается, остальные остаются доступны.
      }
    }
    result.sort((a, b) {
      final byIssuer = a.issuer.toLowerCase().compareTo(b.issuer.toLowerCase());
      return byIssuer != 0
          ? byIssuer
          : a.account.toLowerCase().compareTo(b.account.toLowerCase());
    });
    return result;
  }

  /// Создаёт или обновляет TOTP-запись. Секрет валидируется как Base32.
  Future<TotpItem> saveTotpItem({
    String? id,
    required String issuer,
    String account = '',
    required String secret,
    TotpAlgorithm algorithm = TotpAlgorithm.sha1,
    int digits = TotpGenerator.defaultDigits,
    int period = TotpGenerator.defaultPeriod,
  }) async {
    final key = await _requireMasterKey();
    final String normalizedSecret;
    try {
      normalizedSecret = TotpGenerator.normalizeBase32(secret);
      TotpGenerator.decodeBase32(normalizedSecret);
      TotpGenerator.generateCode(
        normalizedSecret,
        algorithm: algorithm,
        digits: digits,
        period: period,
      );
    } on TotpException catch (error) {
      throw VaultException(error.message);
    }
    final now = _clock().toUtc();
    final newId = (id == null || id.isEmpty) ? _newUuid() : id;
    final existingRows = await _db.getTotpEntries();
    TotpEntry? existing;
    for (final row in existingRows) {
      if (row.id == newId) {
        existing = row;
        break;
      }
    }
    final createdAt = existing?.createdAt ?? now;
    final encrypted = await _encryptTotpSecret(normalizedSecret, key, newId);
    final entry = TotpEntry(
      id: newId,
      issuer: issuer.trim(),
      account: account.trim(),
      encryptedSecret: encrypted,
      algorithm: algorithm.wireName,
      digits: digits,
      period: period,
      createdAt: createdAt,
      updatedAt: now,
      isDeleted: false,
    );
    await _db.upsertTotpEntry(_totpToCompanion(entry));
    await _touchVaultUpdatedAt(now);
    await _log(
      fileName: entry.issuer.isEmpty ? entry.account : entry.issuer,
      message: existing == null
          ? 'TOTP-запись добавлена в Vault (секрет зашифрован AES-256-GCM).'
          : 'TOTP-запись обновлена в Vault.',
    );
    _scheduleAutoBackup();
    unawaited(refreshAutofillCache());
    return TotpItem(
      id: entry.id,
      issuer: entry.issuer,
      account: entry.account,
      secret: normalizedSecret,
      createdAt: createdAt,
      updatedAt: now,
      algorithm: algorithm,
      digits: digits,
      period: period,
    );
  }

  /// Импорт TOTP из ссылки `otpauth://totp/...`.
  Future<TotpItem> importOtpAuthUri(String rawUri) async {
    final TotpImportInfo info;
    try {
      info = TotpGenerator.parseOtpAuthUri(rawUri);
    } on TotpException catch (error) {
      throw VaultException(error.message);
    }
    return saveTotpItem(
      issuer: info.issuer,
      account: info.account,
      secret: info.secret,
      algorithm: info.algorithm,
      digits: info.digits,
      period: info.period,
    );
  }

  /// Мягкое удаление TOTP-записи (tombstone для синхронизации).
  Future<void> deleteTotpItem(String id) async {
    final rows = await _db.getTotpEntries();
    TotpEntry? existing;
    for (final row in rows) {
      if (row.id == id) {
        existing = row;
        break;
      }
    }
    if (existing == null) {
      return;
    }
    final now = _clock().toUtc();
    await _db.upsertTotpEntry(
      _totpToCompanion(existing.copyWith(updatedAt: now, isDeleted: true)),
    );
    await _touchVaultUpdatedAt(now);
    _scheduleAutoBackup();
    unawaited(refreshAutofillCache());
  }

  /// Расшифровывает пароль записи (только для отображения/копирования после re-auth).
  Future<String> revealPassword(String id) async {
    final key = await _requireMasterKey();
    final entry = await _db.getPasswordEntry(id);
    if (entry == null || entry.isDeleted) {
      throw const VaultException('Запись пароля не найдена');
    }
    return _decryptWithKey(entry.encryptedPassword, key, entry.id);
  }

  /// Копирует произвольный секрет в буфер и планирует автоочистку.
  Future<int> copySecret(String value) async {
    final seconds = await clipboardAutoClearSeconds();
    await _clipboard.write(value);
    _scheduleClipboardClear(value, seconds);
    return seconds;
  }

  /// Копирует пароль записи в буфер с автоочисткой через 30 секунд (по настройке).
  Future<int> copyPassword(String id) async {
    final value = await revealPassword(id);
    return copySecret(value);
  }

  void _scheduleClipboardClear(String value, int seconds) {
    _clipboardClearTimer?.cancel();
    _clipboardClearTimer = Timer(Duration(seconds: seconds), () async {
      try {
        final current = await _clipboard.read();
        if (current == value) {
          await _clipboard.write('');
        }
      } catch (_) {
        // Некоторые ОС запрещают чтение буфера из фона — попытка очистки выполнена.
      }
    });
  }

  // ---------------------------------------------------------------------------
  // Шифрованный шаринг отдельной записи (Vault 3.0)
  // ---------------------------------------------------------------------------

  static const String _shareFormat = 'lsync-share';

  /// Экспортирует запись Vault в самодостаточный зашифрованный пакет
  /// (base64 JSON), зашифрованный парольной фразой [passphrase] через
  /// PBKDF2-HMAC-SHA256 + AES-256-GCM. Вызывать после re-auth.
  Future<String> exportEntryShare(String entryId, String passphrase) async {
    if (passphrase.trim().length < 8) {
      throw const VaultException(
        'Парольная фраза для шаринга должна быть не короче 8 символов',
      );
    }
    final key = await _requireMasterKey();
    final entry = await _db.getPasswordEntry(entryId);
    if (entry == null || entry.isDeleted) {
      throw const VaultException('Запись пароля не найдена');
    }
    final password = await _decryptWithKey(
      entry.encryptedPassword,
      key,
      entry.id,
    );
    final payload = <String, dynamic>{
      'title': entry.title,
      'username': entry.username,
      'password': password,
      'url': entry.url,
      'notes': entry.notes,
      'category': entry.category,
      'tags': entry.tags,
    };
    final salt = _crypto.randomBytes(16);
    const iterations = 100000;
    final shareKey = await _crypto.derivePasswordKey(
      passphrase,
      salt,
      iterations: iterations,
    );
    final envelope = await _crypto.encryptBytes(
      utf8.encode(jsonEncode(payload)),
      shareKey,
      aad: utf8.encode('lansync-share-v1'),
    );
    final wrapper = <String, dynamic>{
      'format': _shareFormat,
      'version': 1,
      'salt': base64Encode(salt),
      'iterations': iterations,
      'data': base64Encode(envelope),
    };
    return base64Encode(utf8.encode(jsonEncode(wrapper)));
  }

  /// Импортирует запись из пакета `exportEntryShare`, расшифровывая его
  /// парольной фразой [passphrase]. Создаёт новую запись Vault.
  Future<PasswordEntry> importEntryShare(
    String sharePayload,
    String passphrase,
  ) async {
    await _requireMasterKey();
    if (passphrase.trim().length < 8) {
      throw const VaultException(
        'Парольная фраза для импорта должна быть не короче 8 символов',
      );
    }
    Map<String, dynamic> wrapper;
    try {
      final decodedText = utf8.decode(base64Decode(sharePayload.trim()));
      final decoded = jsonDecode(decodedText);
      if (decoded is! Map) {
        throw const FormatException('Ожидался JSON-объект');
      }
      wrapper = Map<String, dynamic>.from(decoded);
    } catch (_) {
      throw const VaultException(
        'Код шаринга повреждён или имеет неверный формат',
      );
    }
    if (wrapper['format'] != _shareFormat) {
      throw const VaultException('Это не код шаринга LAN Sync Vault');
    }
    final saltRaw = '${wrapper['salt'] ?? ''}';
    final dataRaw = '${wrapper['data'] ?? ''}';
    final iterationsRaw = wrapper['iterations'];
    final iterations = iterationsRaw == null
        ? 100000
        : (iterationsRaw is num
              ? iterationsRaw.toInt()
              : int.tryParse('$iterationsRaw') ?? 0);
    if (saltRaw.isEmpty || dataRaw.isEmpty) {
      throw const VaultException(
        'В коде шаринга отсутствуют данные шифрования',
      );
    }
    if (iterations < 100000 || iterations > 1000000) {
      throw const VaultException(
        'Недопустимое число итераций PBKDF2 в коде шаринга',
      );
    }
    try {
      final salt = base64Decode(saltRaw);
      final shareKey = await _crypto.derivePasswordKey(
        passphrase,
        salt,
        iterations: iterations,
      );
      final clear = await _crypto.decryptBytes(
        base64Decode(dataRaw),
        shareKey,
        aad: utf8.encode('lansync-share-v1'),
      );
      final decoded = jsonDecode(utf8.decode(clear));
      if (decoded is! Map) {
        throw const FormatException('Некорректное содержимое');
      }
      final data = Map<String, dynamic>.from(decoded);
      final saved = await saveEntry(
        title: '${data['title'] ?? ''}'.trim().isEmpty
            ? 'Импортированная запись'
            : '${data['title']}',
        username: '${data['username'] ?? ''}',
        password: '${data['password'] ?? ''}',
        url: '${data['url'] ?? ''}',
        notes: '${data['notes'] ?? ''}',
        category: '${data['category'] ?? ''}',
        tags: '${data['tags'] ?? ''}',
      );
      await _log(
        fileName: saved.title,
        message: 'Запись импортирована из зашифрованного кода шаринга Vault.',
      );
      return saved;
    } on VaultException {
      rethrow;
    } catch (_) {
      throw const VaultException(
        'Не удалось расшифровать код шаринга: неверная парольная фраза или повреждённые данные',
      );
    }
  }

  /// Отменяет запланированную автоочистку буфера.
  void cancelClipboardTimer() {
    _clipboardClearTimer?.cancel();
    _clipboardClearTimer = null;
  }

  // ---------------------------------------------------------------------------
  // Импорт/экспорт CSV (формат Chrome/Edge: name,url,username,password,note)
  // ---------------------------------------------------------------------------

  /// Экспорт в CSV, совместимый с Chrome/Edge. Вызывать после re-auth!
  Future<String> exportCsv() async {
    final key = await _requireMasterKey();
    final entries = await _db.getPasswordEntries();
    final rows = <List<String>>[
      <String>['name', 'url', 'username', 'password', 'note'],
    ];
    for (final entry in entries) {
      final password = await _decryptWithKey(
        entry.encryptedPassword,
        key,
        entry.id,
      );
      rows.add(<String>[
        entry.title,
        entry.url,
        entry.username,
        password,
        entry.notes,
      ]);
    }
    return encodeCsv(rows);
  }

  /// Импорт CSV: каждая строка создаёт новую запись (пароли сразу шифруются).
  ///
  /// Поддерживаются экспорты Chrome/Edge, 1Password CSV и KeePass CSV:
  /// колонки определяются по заголовку (`Title`/`Account`/`name`,
  /// `Url`/`Web Site`/`website`, `Username`/`Login Name`/`login`,
  /// `Password`, `Notes`/`Comments`). Если заголовка нет, используется
  /// позиционный формат Chrome/Edge: name,url,username,password,note.
  /// Зашифрованные .kdbx/.1pux импортируются отдельными методами
  /// [importKdbx]/[import1Pux]; этот метод отвечает только за CSV.
  Future<int> importCsv(String csvText) async {
    final key = await _requireMasterKey();
    final normalized = csvText.startsWith('\uFEFF')
        ? csvText.substring(1)
        : csvText;
    final rows = parseCsv(normalized);
    if (rows.isEmpty) {
      return 0;
    }
    final mapping = _detectCsvColumns(rows.first);
    final start = mapping == null ? 0 : 1;
    final columns =
        mapping ??
        const <String, List<int>>{
          'title': <int>[0],
          'url': <int>[1],
          'username': <int>[2],
          'password': <int>[3],
          'notes': <int>[4],
          'otp': <int>[],
        };
    final now = _clock().toUtc();
    final newEntries = <PasswordEntry>[];
    for (var i = start; i < rows.length; i++) {
      final row = rows[i];
      if (row.every((cell) => cell.trim().isEmpty)) {
        continue;
      }
      String cell(String field) {
        for (final index in columns[field] ?? const <int>[]) {
          if (index < row.length && row[index].trim().isNotEmpty) {
            return row[index].trim();
          }
        }
        return '';
      }

      final name = cell('title');
      final url = cell('url');
      final username = cell('username');
      final password = cell('password');
      final otp = cell('otp');
      var note = cell('notes');
      if (otp.isNotEmpty) {
        note = note.isEmpty ? otp : '$note\n$otp';
      }
      if (name.isEmpty && url.isEmpty && username.isEmpty && password.isEmpty) {
        continue;
      }
      final id = _newUuid();
      final encrypted = await _encryptWithKey(password, key, id);
      newEntries.add(
        PasswordEntry(
          id: id,
          title: name.isEmpty ? (url.isNotEmpty ? url : 'Без названия') : name,
          username: username,
          encryptedPassword: encrypted,
          url: url,
          notes: note,
          category: '',
          tags: '',
          isFavorite: false,
          updatedAt: now,
          isDeleted: false,
        ),
      );
    }
    if (newEntries.isNotEmpty) {
      await _db.upsertPasswordEntries(newEntries.map(_entryToCompanion));
      await _touchVaultUpdatedAt(now);
      await _log(
        fileName: 'CSV',
        message: 'Импортировано записей паролей из CSV: ${newEntries.length}.',
      );
      _scheduleAutoBackup();
      unawaited(refreshAutofillCache());
    }
    return newEntries.length;
  }

  static const Map<String, List<String>> _csvHeaderAliases =
      <String, List<String>>{
        'title': <String>[
          'title',
          'name',
          'account',
          'account name',
          'название',
          'заголовок',
          'сервис',
        ],
        'url': <String>[
          'url',
          'website',
          'web site',
          'website url',
          'login url',
          'сайт',
          'веб-сайт',
          'адрес сайта',
        ],
        'username': <String>[
          'username',
          'login',
          'login name',
          'user',
          'login username',
          'логин',
          'имя пользователя',
        ],
        'password': <String>['password', 'pass', 'пароль'],
        'notes': <String>[
          'notes',
          'note',
          'comments',
          'comment',
          'extra',
          'заметки',
          'заметка',
          'комментарии',
          'примечание',
        ],
        'otp': <String>[
          'otpauth',
          'otp',
          'totp',
          'totp secret',
          'one-time password',
          'one time password',
        ],
      };

  Map<String, List<int>>? _detectCsvColumns(List<String> headerRow) {
    final result = <String, List<int>>{};
    for (var i = 0; i < headerRow.length; i++) {
      final header = headerRow[i]
          .trim()
          .toLowerCase()
          .replaceAll('_', ' ')
          .replaceAll(RegExp(r'\s+'), ' ');
      if (header.isEmpty) {
        continue;
      }
      for (final entry in _csvHeaderAliases.entries) {
        if (entry.value.contains(header)) {
          result.putIfAbsent(entry.key, () => <int>[]).add(i);
          break;
        }
      }
    }
    final hasStrongSignal =
        result.containsKey('password') ||
        result.containsKey('username') ||
        result.containsKey('url');
    if (result.length < 2 || !hasStrongSignal) {
      return null;
    }
    return result;
  }

  /// Импорт незашифрованного JSON-экспорта Bitwarden (items type=1 login).
  Future<int> importBitwardenJson(String jsonText) async {
    final key = await _requireMasterKey();
    dynamic decoded;
    try {
      decoded = jsonDecode(jsonText);
    } catch (_) {
      throw const VaultException('Некорректный JSON-файл Bitwarden');
    }
    if (decoded is! Map) {
      throw const VaultException('Ожидался JSON-объект экспорта Bitwarden');
    }
    final items = decoded['items'];
    if (items is! List) {
      throw const VaultException('В файле Bitwarden нет списка items');
    }
    final now = _clock().toUtc();
    final newEntries = <PasswordEntry>[];
    for (final raw in items) {
      if (raw is! Map) {
        continue;
      }
      final type = raw['type'];
      if (type != null && type != 1) {
        continue; // Только записи входа (login), остальные типы пропускаем.
      }
      final loginRaw = raw['login'];
      final login = loginRaw is Map
          ? Map<String, dynamic>.from(loginRaw)
          : const <String, dynamic>{};
      var name = '${raw['name'] ?? ''}'.trim();
      final username = '${login['username'] ?? ''}'.trim();
      final password = '${login['password'] ?? ''}';
      var url = '';
      final uris = login['uris'];
      if (uris is List) {
        for (final uriRaw in uris) {
          if (uriRaw is Map) {
            final candidate = '${uriRaw['uri'] ?? ''}'.trim();
            if (candidate.isNotEmpty) {
              url = candidate;
              break;
            }
          }
        }
      }
      final notes = '${raw['notes'] ?? ''}'.trim();
      if (name.isEmpty) {
        name = url.isNotEmpty
            ? url
            : (username.isNotEmpty ? username : 'Без названия');
      }
      if (username.isEmpty &&
          password.isEmpty &&
          url.isEmpty &&
          notes.isEmpty) {
        continue;
      }
      final id = _newUuid();
      final encrypted = await _encryptWithKey(password, key, id);
      newEntries.add(
        PasswordEntry(
          id: id,
          title: name,
          username: username,
          encryptedPassword: encrypted,
          url: url,
          notes: notes,
          category: '',
          tags: '',
          isFavorite: false,
          updatedAt: now,
          isDeleted: false,
        ),
      );
    }
    if (newEntries.isNotEmpty) {
      await _db.upsertPasswordEntries(newEntries.map(_entryToCompanion));
      await _touchVaultUpdatedAt(now);
      await _log(
        fileName: 'Bitwarden JSON',
        message:
            'Импортировано записей паролей из Bitwarden JSON: ${newEntries.length}.',
      );
      _scheduleAutoBackup();
      unawaited(refreshAutofillCache());
    }
    return newEntries.length;
  }

  /// Прямой локальный импорт записей из `.1pux` (1Password 8).
  ///
  /// Архив распаковывается в памяти, пароли сразу шифруются мастер-ключом
  /// Vault (AES-256-GCM с AAD = id записи). В 1Password 8 экспорт `.1pux`
  /// штатно не шифруется паролем; файл не покидает устройство.
  /// Расшифровка выполняется в отдельном isolate, чтобы Argon2/AES-KDF не
  /// блокировали UI-поток; результат сразу шифруется мастер-ключом Vault.
  ///
  /// [policy] управляет дубликатами (по умолчанию [VaultImportConflictPolicy.addAnyway]
  /// — прежнее поведение «добавить все записи»). Возвращает число реально
  /// применённых записей (новые + заменённые). Для подробного отчёта
  /// используйте [import1PuxWithResult].
  Future<int> import1Pux(
    Uint8List bytes, {
    VaultImportConflictPolicy policy = VaultImportConflictPolicy.addAnyway,
  }) async {
    final result = await import1PuxWithResult(bytes, policy: policy);
    return result.applied;
  }

  /// Импорт `.1pux` с подробным отчётом (новые/заменённые/пропущенные).
  Future<VaultImportResult> import1PuxWithResult(
    Uint8List bytes, {
    VaultImportConflictPolicy policy = VaultImportConflictPolicy.addAnyway,
  }) async {
    final key = await _requireMasterKey();
    final items = await _parse1PuxInIsolate(bytes);
    return _storeExternalItems(
      items,
      key,
      fileName: '1Password 1PUX',
      logBase: 'Импортировано записей из 1Password (1PUX)',
      policy: policy,
    );
  }

  /// Предпросмотр импорта `.1pux` без раскрытия паролей и заметок в UI.
  ///
  /// Сравнивает записи с существующими неудалёнными записями Vault по
  /// нормализованным названию, логину и URL.
  Future<VaultImportPreview> preview1Pux(Uint8List bytes) async {
    await _requireMasterKey();
    final items = await _parse1PuxInIsolate(bytes);
    return _buildImportPreview(items);
  }

  /// Прямой локальный импорт записей из `.kdbx` (KeePass 2, KDBX 3.1/4.x).
  ///
  /// Поддерживаются AES-KDF, Argon2d, Argon2id, AES-256-CBC и ChaCha20,
  /// gzip-сжатие, защищённые поля Salsa20/ChaCha20 и keyfile (см.
  /// [parseKdbxKeyfile]). Пароль и keyfile используются только в памяти и не
  /// сохраняются/не логируются. [password] может быть пустым, если задан
  /// [keyfile]. Возвращает число реально применённых записей.
  Future<int> importKdbx(
    Uint8List bytes,
    String password, {
    Uint8List? keyfile,
    VaultImportConflictPolicy policy = VaultImportConflictPolicy.addAnyway,
  }) async {
    final result = await importKdbxWithResult(
      bytes,
      password,
      keyfile: keyfile,
      policy: policy,
    );
    return result.applied;
  }

  /// Импорт `.kdbx` с подробным отчётом (новые/заменённые/пропущенные).
  Future<VaultImportResult> importKdbxWithResult(
    Uint8List bytes,
    String password, {
    Uint8List? keyfile,
    VaultImportConflictPolicy policy = VaultImportConflictPolicy.addAnyway,
  }) async {
    final key = await _requireMasterKey();
    final items = await _parseKdbxInIsolate(bytes, password, keyfile);
    return _storeExternalItems(
      items,
      key,
      fileName: 'KeePass KDBX',
      logBase: 'Импортировано записей из KeePass (.kdbx)',
      policy: policy,
    );
  }

  /// Предпросмотр импорта `.kdbx` без раскрытия паролей и заметок в UI.
  Future<VaultImportPreview> previewKdbx(
    Uint8List bytes,
    String password, {
    Uint8List? keyfile,
  }) async {
    await _requireMasterKey();
    final items = await _parseKdbxInIsolate(bytes, password, keyfile);
    return _buildImportPreview(items);
  }

  Future<List<ExternalVaultItem>> _parse1PuxInIsolate(Uint8List bytes) async {
    final outcome = await Isolate.run<_ExternalImportOutcome>(() {
      try {
        return _ExternalImportOutcome.success(parse1Pux(bytes));
      } on VaultImportException catch (error) {
        return _ExternalImportOutcome.failure(error.message);
      } catch (error) {
        return _ExternalImportOutcome.failure(
          'Не удалось импортировать .1pux: $error',
        );
      }
    });
    if (outcome.error != null) {
      throw VaultException(outcome.error!);
    }
    return outcome.items;
  }

  Future<List<ExternalVaultItem>> _parseKdbxInIsolate(
    Uint8List bytes,
    String password,
    Uint8List? keyfile,
  ) async {
    final outcome = await Isolate.run<_ExternalImportOutcome>(() {
      try {
        return _ExternalImportOutcome.success(
          parseKdbx(bytes, password, keyfile: keyfile),
        );
      } on VaultImportException catch (error) {
        return _ExternalImportOutcome.failure(error.message);
      } catch (error) {
        return _ExternalImportOutcome.failure(
          'Не удалось импортировать .kdbx: $error',
        );
      }
    });
    if (outcome.error != null) {
      throw VaultException(outcome.error!);
    }
    return outcome.items;
  }

  Future<VaultImportPreview> _buildImportPreview(
    List<ExternalVaultItem> items,
  ) async {
    final existing = await _db.getPasswordEntries();
    final existingKeys = <String>{
      for (final entry in existing)
        _importMatchKey(entry.title, entry.username, entry.url),
    };
    final previewItems = <VaultImportPreviewItem>[];
    var duplicates = 0;
    for (final item in items) {
      final title = _importItemTitle(item);
      final username = item.username.trim();
      final url = item.url.trim();
      final isDuplicate = existingKeys.contains(
        _importMatchKey(title, username, url),
      );
      if (isDuplicate) {
        duplicates++;
      }
      previewItems.add(
        VaultImportPreviewItem(
          title: title,
          username: username,
          url: url,
          hasPassword: item.password.isNotEmpty,
          hasNotes: item.notes.trim().isNotEmpty,
          isDuplicate: isDuplicate,
        ),
      );
    }
    return VaultImportPreview(
      total: items.length,
      newCount: items.length - duplicates,
      duplicateCount: duplicates,
      items: List<VaultImportPreviewItem>.unmodifiable(previewItems),
    );
  }

  Future<VaultImportResult> _storeExternalItems(
    List<ExternalVaultItem> items,
    Uint8List key, {
    required String fileName,
    required String logBase,
    required VaultImportConflictPolicy policy,
  }) async {
    if (items.isEmpty) {
      return VaultImportResult.empty;
    }
    final now = _clock().toUtc();
    final existing = await _db.getPasswordEntries();
    final existingByKey = <String, PasswordEntry>{};
    for (final entry in existing) {
      final matchKey = _importMatchKey(entry.title, entry.username, entry.url);
      existingByKey.putIfAbsent(matchKey, () => entry);
    }
    final newEntries = <PasswordEntry>[];
    final replacedEntries = <PasswordEntry>[];
    var skipped = 0;
    for (final item in items) {
      final title = _importItemTitle(item);
      final username = item.username.trim();
      final url = item.url.trim();
      final notes = item.notes.trim();
      final matchKey = _importMatchKey(title, username, url);
      final duplicate = existingByKey[matchKey];
      if (duplicate != null) {
        switch (policy) {
          case VaultImportConflictPolicy.skipExisting:
            skipped++;
            continue;
          case VaultImportConflictPolicy.replaceExisting:
            final updated = await _replaceExternalItem(
              duplicate,
              item,
              title: title,
              username: username,
              url: url,
              notes: notes,
              key: key,
              now: now,
            );
            existingByKey[matchKey] = updated;
            replacedEntries.add(updated);
            continue;
          case VaultImportConflictPolicy.addAnyway:
            break;
        }
      }
      final id = _newUuid();
      final encrypted = await _encryptWithKey(item.password, key, id);
      newEntries.add(
        PasswordEntry(
          id: id,
          title: title,
          username: username,
          encryptedPassword: encrypted,
          url: url,
          notes: notes,
          category: '',
          tags: '',
          isFavorite: false,
          updatedAt: now,
          isDeleted: false,
        ),
      );
    }
    final updatedEntries = <PasswordEntry>[...newEntries, ...replacedEntries];
    if (updatedEntries.isNotEmpty) {
      await _db.upsertPasswordEntries(updatedEntries.map(_entryToCompanion));
      await _touchVaultUpdatedAt(now);
      await _log(
        fileName: fileName,
        message: _externalImportLogMessage(
          logBase,
          importedNew: newEntries.length,
          replaced: replacedEntries.length,
          skipped: skipped,
        ),
      );
      _scheduleAutoBackup();
      unawaited(refreshAutofillCache());
    }
    return VaultImportResult(
      importedNew: newEntries.length,
      replaced: replacedEntries.length,
      skipped: skipped,
    );
  }

  Future<PasswordEntry> _replaceExternalItem(
    PasswordEntry existing,
    ExternalVaultItem item, {
    required String title,
    required String username,
    required String url,
    required String notes,
    required Uint8List key,
    required DateTime now,
  }) async {
    if (existing.encryptedPassword.isNotEmpty) {
      try {
        final oldPassword = await _decryptWithKey(
          existing.encryptedPassword,
          key,
          existing.id,
        );
        if (oldPassword != item.password) {
          await _db.insertPasswordHistory(
            entryId: existing.id,
            encryptedPassword: existing.encryptedPassword,
            changedAt: existing.updatedAt,
          );
          await _db.trimPasswordHistory(existing.id);
        }
      } catch (_) {
        // Не удалось расшифровать старый пароль — заменяем без истории.
      }
    }
    final encrypted = await _encryptWithKey(item.password, key, existing.id);
    return existing.copyWith(
      title: title,
      username: username,
      encryptedPassword: encrypted,
      url: url,
      notes: notes,
      updatedAt: now,
      isDeleted: false,
    );
  }

  // ---------------------------------------------------------------------------
  // Зашифрованный резервный файл .lsyncvault
  // ---------------------------------------------------------------------------

  /// Экспорт зашифрованного резервного файла .lsyncvault (JSON).
  ///
  /// Мастер-ключ не покидает устройство в открытом виде: в файле только
  /// обёртка мастер-ключа Recovery Key и зашифрованные записи.
  Future<String> exportVaultFile({String? deviceName}) async {
    await _requireMasterKey();
    final salt = await _store.read(_recoverySaltKey);
    final wrap = await _store.read(_recoveryWrapKey);
    final verifier = await _store.read(_recoveryVerifierKey);
    if (salt == null || wrap == null || salt.isEmpty || wrap.isEmpty) {
      throw const VaultException(
        'Сначала создайте ключ восстановления (Recovery Key) для хранилища.',
      );
    }
    final entries = await _db.getPasswordEntries(includeDeleted: true);
    final totpRows = await _db.getTotpEntries();
    final historyRows = await _loadHistoryRows();
    final payload = <String, dynamic>{
      'format': _vaultFileFormat,
      'version': 3,
      'createdAt': _clock().toUtc().toIso8601String(),
      if (deviceName != null && deviceName.isNotEmpty) 'deviceName': deviceName,
      'recovery': <String, dynamic>{
        'salt': salt,
        'wrappedMasterKey': wrap,
        'verifier': verifier ?? '',
        'iterations': recoveryIterations,
      },
      'entries': entries.map(_entryToJson).toList(growable: false),
      'totpEntries': totpRows.map(_totpToJson).toList(growable: false),
      'history': historyRows.map(_historyRowToJson).toList(growable: false),
    };
    return const JsonEncoder.withIndent('  ').convert(payload);
  }

  /// Восстановление хранилища из .lsyncvault по фразе Recovery Key.
  ///
  /// При `merge == false` локальные данные заменяются данными из файла.
  /// При `merge == true` локальные записи объединяются с файлом по правилам
  /// Vault (более свежий updatedAt/tombstone побеждает), а мастер-ключом
  /// становится ключ восстановленного файла.
  Future<VaultRestoreResult> restoreVaultFile(
    String content,
    String recoveryPhrase, {
    bool merge = false,
  }) async {
    final Map<String, dynamic> map;
    try {
      final decoded = jsonDecode(content);
      if (decoded is! Map) {
        throw const FormatException('Ожидался JSON-объект');
      }
      map = Map<String, dynamic>.from(decoded);
    } catch (_) {
      throw const VaultException(
        'Файл .lsyncvault повреждён или имеет неверный формат',
      );
    }
    if (map['format'] != _vaultFileFormat) {
      throw const VaultException('Это не файл резервной копии .lsyncvault');
    }
    final recoveryRaw = map['recovery'];
    if (recoveryRaw is! Map) {
      throw const VaultException('В файле отсутствуют данные Recovery Key');
    }
    final recovery = Map<String, dynamic>.from(recoveryRaw);
    final saltB64 = '${recovery['salt'] ?? ''}';
    final wrapB64 = '${recovery['wrappedMasterKey'] ?? ''}';
    final verifier = '${recovery['verifier'] ?? ''}';
    if (saltB64.isEmpty || wrapB64.isEmpty) {
      throw const VaultException(
        'В файле отсутствуют параметры обёртки мастер-ключа',
      );
    }
    final RecoveryKey recoveryKey;
    try {
      recoveryKey = _crypto.parseRecoveryKey(recoveryPhrase);
    } on FormatException catch (error) {
      throw VaultException(
        'Некорректный ключ восстановления: ${error.message}',
      );
    }
    if (verifier.isNotEmpty &&
        !_crypto.verifyRecoveryKey(
          recoveryPhrase,
          expectedVerifier: verifier,
        )) {
      throw const VaultException(
        'Ключ восстановления не подходит к файлу .lsyncvault',
      );
    }
    var fileIterations = recoveryIterations;
    final rawFileIterations = recovery['iterations'];
    if (rawFileIterations != null) {
      final parsedIterations = rawFileIterations is num
          ? rawFileIterations.toInt()
          : int.tryParse('$rawFileIterations');
      if (parsedIterations == null ||
          parsedIterations < 1000 ||
          parsedIterations > 1000000) {
        throw const VaultException(
          'Недопустимое число итераций Recovery Key в файле .lsyncvault',
        );
      }
      fileIterations = parsedIterations;
    }
    Uint8List master;
    try {
      master = await _crypto.unwrapWithRecoveryKey(
        wrapped: base64Decode(wrapB64),
        recoveryKey: recoveryKey,
        salt: base64Decode(saltB64),
        iterations: fileIterations,
      );
    } catch (_) {
      throw const VaultException(
        'Не удалось расшифровать мастер-ключ файла по Recovery Key',
      );
    }
    final entries = _parseEntries(map['entries']);
    // Проверяем выборочно, что записи действительно зашифрованы этим мастер-ключом.
    var checked = 0;
    for (final entry in entries.where(
      (item) => !item.isDeleted && item.encryptedPassword.isNotEmpty,
    )) {
      await _decryptWithKey(entry.encryptedPassword, master, entry.id);
      checked++;
      if (checked >= 3) {
        break;
      }
    }
    final oldKey = await _readMasterKey();
    final localEntries = oldKey == null
        ? const <PasswordEntry>[]
        : await _db.getPasswordEntries(includeDeleted: true);
    final localTotp = oldKey == null
        ? const <TotpEntry>[]
        : await _db.getTotpEntries();
    final localHistory = oldKey == null
        ? const <_HistoryRow>[]
        : await _loadHistoryRows();
    final incomingTotp = _parseTotpEntries(map['totpEntries']);
    final incomingHistory = _parseHistoryRows(map['history']);

    var mergedEntries = entries;
    var mergedTotp = incomingTotp;
    var mergedHistory = incomingHistory;
    if (merge && oldKey != null) {
      final mergedMap = <String, PasswordEntry>{
        for (final entry in entries) entry.id: entry,
      };
      for (final local in localEntries) {
        final incoming = mergedMap[local.id];
        if (incoming == null) {
          mergedMap[local.id] = await _reencryptEntry(
            local,
            fromKey: oldKey,
            toKey: master,
          );
          continue;
        }
        if (_localEntryWins(local, incoming)) {
          mergedMap[local.id] = await _reencryptEntry(
            local,
            fromKey: oldKey,
            toKey: master,
          );
        }
      }
      mergedEntries = mergedMap.values.toList(growable: false);
      mergedTotp = await _mergeTotpAcrossKeys(
        localRows: localTotp,
        localKey: oldKey,
        remoteRows: incomingTotp,
        remoteKey: master,
        winnerKey: master,
      );
      mergedHistory = await _mergeHistoryAcrossKeys(
        localRows: localHistory,
        localKey: oldKey,
        remoteRows: incomingHistory,
        remoteKey: master,
        winnerKey: master,
      );
    }

    await _setMasterKey(master);
    await _store.write(_recoverySaltKey, saltB64);
    await _store.write(_recoveryWrapKey, wrapB64);
    await _store.write(
      _recoveryVerifierKey,
      verifier.isEmpty ? recoveryKey.verifier : verifier,
    );
    await _store.write(_recoveryConfirmedKey, 'true');
    final existing = await _db.getPasswordEntries(includeDeleted: true);
    for (final old in existing) {
      await _db.deletePasswordEntryHard(old.id);
    }
    if (mergedEntries.isNotEmpty) {
      await _db.upsertPasswordEntries(mergedEntries.map(_entryToCompanion));
    }
    await _replaceHistoryRows(mergedHistory);
    await _replaceTotpEntries(mergedTotp);
    await _touchVaultUpdatedAt(_clock().toUtc());
    final activeCount = mergedEntries.where((entry) => !entry.isDeleted).length;
    final activeTotp = mergedTotp.where((row) => !row.isDeleted).length;
    await _log(
      fileName: '.lsyncvault',
      message:
          '${merge ? 'Хранилище объединено с .lsyncvault' : 'Хранилище восстановлено из .lsyncvault'} по Recovery Key (активных записей: $activeCount, TOTP: $activeTotp, история: ${mergedHistory.length}).',
    );
    _scheduleAutoBackup();
    unawaited(refreshAutofillCache());
    return VaultRestoreResult(
      restoredEntries: activeCount,
      totalEntries: mergedEntries.length,
      recoveryKeyVerified: true,
      totpRestored: activeTotp,
    );
  }

  // ---------------------------------------------------------------------------
  // Аудит надёжности паролей (генератор и оценка стойкости — password_generator.dart)
  // ---------------------------------------------------------------------------

  /// Анализирует активные записи Vault: пустые, короткие (< [minimumLength]),
  /// повторяющиеся и устаревшие (старше [maxAge]) пароли. Открытые пароли не
  /// покидают память и не логируются; в [PasswordHealthReport.issues] попадают
  /// только метаданные записей и причина.
  Future<PasswordHealthReport> analyzeHealth({
    int minimumLength = 12,
    Duration maxAge = const Duration(days: 365),
  }) async {
    try {
      final key = await _readMasterKey();
      if (key == null) {
        return PasswordHealthReport(
          totalEntries: 0,
          weakEntries: 0,
          emptyEntries: 0,
          reusedEntries: 0,
          reusedGroups: 0,
          minimumLength: minimumLength,
        );
      }
      final now = _clock().toUtc();
      final cutoff = now.subtract(maxAge);
      final entries = await _db.getPasswordEntries();
      final counts = <String, int>{};
      final plains = List<String?>.filled(entries.length, null);
      final failed = List<bool>.filled(entries.length, false);
      var empty = 0;
      var weak = 0;
      var oldEntries = 0;
      for (var i = 0; i < entries.length; i++) {
        final entry = entries[i];
        if (entry.updatedAt.toUtc().isBefore(cutoff)) {
          oldEntries++;
        }
        String plain;
        try {
          plain = await _decryptWithKey(entry.encryptedPassword, key, entry.id);
        } catch (_) {
          // Не расшифровавшаяся запись считается проблемной.
          weak++;
          failed[i] = true;
          continue;
        }
        plains[i] = plain;
        if (plain.isEmpty) {
          empty++;
          weak++;
          continue;
        }
        if (plain.length < minimumLength) {
          weak++;
        }
        counts[plain] = (counts[plain] ?? 0) + 1;
      }
      var reusedGroups = 0;
      var reusedEntries = 0;
      final reusedPlains = <String>{};
      for (final group in counts.entries) {
        if (group.value > 1) {
          reusedGroups++;
          reusedEntries += group.value;
          reusedPlains.add(group.key);
        }
      }
      final issues = <PasswordHealthIssue>[];
      for (var i = 0; i < entries.length; i++) {
        final entry = entries[i];
        final plain = plains[i];
        String? reason;
        if (failed[i]) {
          reason = 'weak';
        } else if (plain == null) {
          continue;
        } else if (plain.isEmpty) {
          reason = 'empty';
        } else if (plain.length < minimumLength) {
          reason = 'weak';
        } else if (reusedPlains.contains(plain)) {
          reason = 'reused';
        } else if (entry.updatedAt.toUtc().isBefore(cutoff)) {
          reason = 'old';
        }
        if (reason != null) {
          issues.add(
            PasswordHealthIssue(
              entryId: entry.id,
              title: entry.title,
              username: entry.username,
              reason: reason,
              updatedAt: entry.updatedAt.toUtc(),
            ),
          );
        }
      }
      const reasonOrder = <String, int>{
        'weak': 0,
        'empty': 1,
        'reused': 2,
        'old': 3,
      };
      issues.sort((a, b) {
        final byReason = (reasonOrder[a.reason] ?? 99).compareTo(
          reasonOrder[b.reason] ?? 99,
        );
        if (byReason != 0) {
          return byReason;
        }
        final byTitle = a.title.toLowerCase().compareTo(b.title.toLowerCase());
        if (byTitle != 0) {
          return byTitle;
        }
        return a.entryId.compareTo(b.entryId);
      });
      return PasswordHealthReport(
        totalEntries: entries.length,
        weakEntries: weak,
        emptyEntries: empty,
        reusedEntries: reusedEntries,
        reusedGroups: reusedGroups,
        minimumLength: minimumLength,
        issues: issues,
        oldEntries: oldEntries,
      );
    } catch (error) {
      return PasswordHealthReport(
        totalEntries: 0,
        weakEntries: 0,
        emptyEntries: 0,
        reusedEntries: 0,
        reusedGroups: 0,
        minimumLength: minimumLength,
        error: '$error',
      );
    }
  }

  // ---------------------------------------------------------------------------
  // Автоматическая резервная копия .lsyncvault на ПК: [КорневаяПапка]/Vault/
  // ---------------------------------------------------------------------------

  void _scheduleAutoBackup() {
    if (_backupDirectoryProvider == null) {
      return;
    }
    _backupDirty = true;
    if (!_backupRunning) {
      unawaited(_runAutoBackupLoop());
    }
  }

  Future<void> _runAutoBackupLoop() async {
    if (_backupRunning) {
      return;
    }
    _backupRunning = true;
    try {
      while (_backupDirty) {
        _backupDirty = false;
        await writeAutomaticBackup();
      }
    } finally {
      _backupRunning = false;
    }
  }

  /// Дожидается завершения фоновой автоматической резервной копии (для тестов/синхронизации).
  Future<void> waitForAutoBackup() async {
    while (_backupRunning) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  /// Записывает актуальную зашифрованную копию .lsyncvault в системную подпапку
  /// Vault корневой папки ПК. Возвращает путь к файлу или null, если автобэкап
  /// не настроен/невозможен (нет мастер-ключа или локальной обёртки Recovery Key).
  Future<String?> writeAutomaticBackup() async {
    final provider = _backupDirectoryProvider;
    if (provider == null) {
      return null;
    }
    try {
      if (!await isInitialized() || !await hasRecoveryKey()) {
        return null;
      }
      final dir = await provider();
      if (dir == null) {
        return null;
      }
      final content = await exportVaultFile(deviceName: 'LAN Sync PC');
      await dir.create(recursive: true);
      final target = File(p.join(dir.path, automaticBackupFileName));
      final tmp = File('${target.path}.tmp');
      await tmp.writeAsString(content, flush: true);
      try {
        if (await target.exists()) {
          await target.delete();
        }
        await tmp.rename(target.path);
      } on FileSystemException {
        await tmp.copy(target.path);
        await tmp.delete();
      }
      _lastBackupPath = target.path;
      await _db.setKv(
        KvKeys.vaultBackupUpdatedAt,
        '${_clock().toUtc().millisecondsSinceEpoch}',
      );
      await _log(
        fileName: automaticBackupFileName,
        message:
            'Автоматическая резервная копия Vault обновлена: ${target.path}',
      );
      return target.path;
    } catch (error) {
      try {
        await _log(
          fileName: automaticBackupFileName,
          message:
              'Не удалось создать автоматическую резервную копию Vault: $error',
        );
      } catch (_) {}
      return null;
    }
  }

  /// Статус автоматической резервной копии Vault для UI (только на ПК).
  Future<VaultBackupInfo> getAutomaticBackupStatus() async {
    final provider = _backupDirectoryProvider;
    if (provider == null) {
      return const VaultBackupInfo();
    }
    try {
      final dir = await provider();
      if (dir == null) {
        return const VaultBackupInfo();
      }
      final file = File(p.join(dir.path, automaticBackupFileName));
      final exists = await file.exists();
      DateTime? updatedAt;
      if (exists) {
        try {
          updatedAt = (await file.stat()).modified.toUtc();
        } catch (_) {
          updatedAt = null;
        }
      }
      if (updatedAt == null) {
        final ms = int.tryParse(
          await _db.getKv(KvKeys.vaultBackupUpdatedAt) ?? '',
        );
        if (ms != null) {
          updatedAt = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
        }
      }
      return VaultBackupInfo(
        directoryPath: dir.path,
        filePath: file.path,
        exists: exists,
        updatedAt: updatedAt,
      );
    } catch (_) {
      return const VaultBackupInfo();
    }
  }

  // ---------------------------------------------------------------------------
  // Синхронизация Vault между сопряжёнными устройствами (E2EE-канал)
  // ---------------------------------------------------------------------------

  /// RPC: снимок Vault для партнёра. Мастер-ключ передаётся только внутри
  /// зашифрованной AES-256-GCM сессии SecureConnection.
  Future<Map<String, dynamic>> handleSnapshotRequest(
    Map<String, dynamic> params,
  ) async {
    final key = await _readMasterKey();
    if (key == null) {
      return <String, dynamic>{'initialized': false};
    }
    final entries = await _db.getPasswordEntries(includeDeleted: true);
    final totpRows = await _db.getTotpEntries();
    final historyRows = await _loadHistoryRows();
    return <String, dynamic>{
      'initialized': true,
      'masterKey': base64Encode(key),
      'fingerprint': _fingerprint(key),
      'updatedAt': await _vaultUpdatedAtMs(),
      'entries': entries.map(_entryToJson).toList(growable: false),
      'totpEntries': totpRows.map(_totpToJson).toList(growable: false),
      'history': historyRows.map(_historyRowToJson).toList(growable: false),
    };
  }

  /// RPC: применить объединённый снимок Vault от партнёра.
  Future<Map<String, dynamic>> handleApplyRequest(
    Map<String, dynamic> params,
  ) async {
    if (params['initialized'] != true) {
      return <String, dynamic>{'applied': false};
    }
    final incomingKeyB64 = '${params['masterKey'] ?? ''}';
    if (incomingKeyB64.isEmpty) {
      return <String, dynamic>{
        'applied': false,
        'error': 'Не передан мастер-ключ',
      };
    }
    final Uint8List incomingKey;
    try {
      incomingKey = Uint8List.fromList(base64Decode(incomingKeyB64));
      if (incomingKey.length != 32) {
        return <String, dynamic>{
          'applied': false,
          'error': 'Неверная длина мастер-ключа',
        };
      }
    } catch (_) {
      return <String, dynamic>{
        'applied': false,
        'error': 'Некорректный мастер-ключ',
      };
    }
    final incomingEntries = _parseEntries(params['entries']);
    final incomingTotp = _parseTotpEntries(params['totpEntries']);
    final incomingHistory = _parseHistoryRows(params['history']);
    if (!await _isValidSnapshot(
      key: incomingKey,
      entries: incomingEntries,
      totpRows: incomingTotp,
      historyRows: incomingHistory,
    )) {
      return <String, dynamic>{
        'applied': false,
        'error': 'Записи Vault не расшифровываются переданным мастер-ключом',
      };
    }
    final localKey = await _readMasterKey();
    final localEntries = await _db.getPasswordEntries(includeDeleted: true);
    final merged = <String, PasswordEntry>{
      for (final entry in incomingEntries) entry.id: entry,
    };
    for (final local in localEntries) {
      final incoming = merged[local.id];
      if (incoming == null) {
        merged[local.id] = await _reencryptEntry(
          local,
          fromKey: localKey,
          toKey: incomingKey,
        );
        continue;
      }
      if (_localEntryWins(local, incoming)) {
        merged[local.id] = await _reencryptEntry(
          local,
          fromKey: localKey,
          toKey: incomingKey,
        );
      }
    }
    final localTotp = await _db.getTotpEntries();
    final mergedTotp = <String, TotpEntry>{
      for (final row in incomingTotp) row.id: row,
    };
    for (final local in localTotp) {
      final incoming = mergedTotp[local.id];
      if (incoming == null) {
        mergedTotp[local.id] = await _reencryptTotpRow(
          local,
          fromKey: localKey,
          toKey: incomingKey,
        );
        continue;
      }
      if (_localTotpWins(local, incoming)) {
        mergedTotp[local.id] = await _reencryptTotpRow(
          local,
          fromKey: localKey,
          toKey: incomingKey,
        );
      }
    }
    final localHistory = await _loadHistoryRows();
    final mergedHistory = await _mergeHistoryAcrossKeys(
      localRows: localHistory,
      localKey: localKey,
      remoteRows: incomingHistory,
      remoteKey: incomingKey,
      winnerKey: incomingKey,
    );
    await _setMasterKey(incomingKey);
    await _db.upsertPasswordEntries(merged.values.map(_entryToCompanion));
    await _replaceTotpEntries(mergedTotp.values.toList(growable: false));
    await _replaceHistoryRows(mergedHistory);
    final incomingUpdatedAt = (params['updatedAt'] as num?)?.toInt() ?? 0;
    final nowMs = _clock().toUtc().millisecondsSinceEpoch;
    await _writeVaultUpdatedAtMs(math.max(incomingUpdatedAt, nowMs));
    _scheduleAutoBackup();
    unawaited(refreshAutofillCache());
    return <String, dynamic>{
      'applied': true,
      'count': merged.length,
      'totpCount': mergedTotp.values.where((row) => !row.isDeleted).length,
      'historyCount': mergedHistory.length,
      'fingerprint': _fingerprint(incomingKey),
    };
  }

  /// Проверяет, что все переданные записи расшифровываются указанным
  /// мастер-ключом (защита от записи нерасшифровываемого «мусора» в Vault).
  Future<bool> _isValidSnapshot({
    required Uint8List key,
    required List<PasswordEntry> entries,
    required List<TotpEntry> totpRows,
    required List<_HistoryRow> historyRows,
  }) async {
    try {
      for (final entry in entries) {
        if (entry.encryptedPassword.isNotEmpty) {
          await _decryptWithKey(entry.encryptedPassword, key, entry.id);
        }
      }
      for (final row in totpRows) {
        if (row.encryptedSecret.isNotEmpty) {
          await _decryptTotpSecret(row.encryptedSecret, key, row.id);
        }
      }
      for (final row in historyRows) {
        if (row.encryptedPassword.isNotEmpty) {
          await _decryptWithKey(row.encryptedPassword, key, row.entryId);
        }
      }
      return true;
    } on VaultException {
      return false;
    } catch (_) {
      return false;
    }
  }

  /// Синхронизация Vault с партнёром по защищённому соединению.
  ///
  /// Политика слияния: объединение записей по id, при равном updatedAt
  /// tombstone побеждает; при разных мастер-ключах побеждает хранилище с более
  /// свежим updatedAt (при равенстве — лексикографически больший fingerprint),
  /// после чего записи проигравшего перешифровываются ключом победителя.
  Future<void> syncWithConnection(
    SecureConnection connection, {
    required bool canSend,
    required bool canReceive,
  }) async {
    if (!canSend && !canReceive) {
      return;
    }
    final localKey = await _readMasterKey();
    final localInitialized = localKey != null;
    if (!canReceive) {
      // Режим «только отправка»: не запрашиваем и не принимаем чужие данные,
      // отправляем собственный снимок Vault без слияния с удалёнными записями.
      if (!canSend || !localInitialized) {
        return;
      }
      final localEntries = await _db.getPasswordEntries(includeDeleted: true);
      final localTotp = await _db.getTotpEntries();
      final localHistory = await _loadHistoryRows();
      await connection.request(
        'vault_apply',
        params: <String, dynamic>{
          'initialized': true,
          'masterKey': base64Encode(localKey),
          'updatedAt': await _vaultUpdatedAtMs(),
          'entries': localEntries.map(_entryToJson).toList(growable: false),
          'totpEntries': localTotp.map(_totpToJson).toList(growable: false),
          'history': localHistory
              .map(_historyRowToJson)
              .toList(growable: false),
        },
        timeout: const Duration(seconds: 25),
      );
      _scheduleAutoBackup();
      unawaited(refreshAutofillCache());
      return;
    }
    final remote = await connection.request(
      'vault_snapshot',
      params: const <String, dynamic>{},
      timeout: const Duration(seconds: 25),
    );
    final remoteInitialized = remote['initialized'] == true;

    if (!remoteInitialized) {
      if (localInitialized && canSend) {
        final localEntries = await _db.getPasswordEntries(includeDeleted: true);
        final localTotp = await _db.getTotpEntries();
        final localHistory = await _loadHistoryRows();
        await connection.request(
          'vault_apply',
          params: <String, dynamic>{
            'initialized': true,
            'masterKey': base64Encode(localKey),
            'updatedAt': await _vaultUpdatedAtMs(),
            'entries': localEntries.map(_entryToJson).toList(growable: false),
            'totpEntries': localTotp.map(_totpToJson).toList(growable: false),
            'history': localHistory
                .map(_historyRowToJson)
                .toList(growable: false),
          },
          timeout: const Duration(seconds: 25),
        );
      }
      return;
    }

    if (!localInitialized) {
      if (!canReceive) {
        return;
      }
      await _adoptRemoteSnapshot(remote);
      return;
    }

    final remoteKeyB64 = '${remote['masterKey'] ?? ''}';
    if (remoteKeyB64.isEmpty) {
      throw const VaultException('Партнёр не передал мастер-ключ хранилища');
    }
    final Uint8List remoteKey;
    try {
      remoteKey = Uint8List.fromList(base64Decode(remoteKeyB64));
    } catch (_) {
      throw const VaultException('Партнёр передал некорректный мастер-ключ');
    }
    if (remoteKey.length != 32) {
      throw const VaultException('Партнёр передал мастер-ключ неверной длины');
    }
    final remoteEntries = _parseEntries(remote['entries']);
    final remoteTotp = _parseTotpEntries(remote['totpEntries']);
    final remoteHistory = _parseHistoryRows(remote['history']);
    if (!await _isValidSnapshot(
      key: remoteKey,
      entries: remoteEntries,
      totpRows: remoteTotp,
      historyRows: remoteHistory,
    )) {
      throw const VaultException(
        'Снимок Vault партнёра не расшифровывается переданным мастер-ключом',
      );
    }
    final localEntries = await _db.getPasswordEntries(includeDeleted: true);
    final sameKey = _bytesEqual(localKey, remoteKey);
    final localUpdatedAt = await _vaultUpdatedAtMs();
    final remoteUpdatedAt = (remote['updatedAt'] as num?)?.toInt() ?? 0;

    bool weWin;
    if (sameKey) {
      weWin = true;
    } else if (canReceive && !canSend) {
      weWin = false;
    } else if (canSend && !canReceive) {
      weWin = true;
    } else {
      weWin =
          localUpdatedAt > remoteUpdatedAt ||
          (localUpdatedAt == remoteUpdatedAt &&
              _fingerprint(localKey).compareTo(_fingerprint(remoteKey)) >= 0);
    }
    final winnerKey = weWin ? localKey : remoteKey;
    final merged = await _mergeAcrossKeys(
      localEntries: localEntries,
      localKey: localKey,
      remoteEntries: remoteEntries,
      remoteKey: remoteKey,
      winnerKey: winnerKey,
    );
    final localTotp = await _db.getTotpEntries();
    final mergedTotp = await _mergeTotpAcrossKeys(
      localRows: localTotp,
      localKey: localKey,
      remoteRows: canReceive ? remoteTotp : const <TotpEntry>[],
      remoteKey: remoteKey,
      winnerKey: winnerKey,
    );
    final localHistory = await _loadHistoryRows();
    final mergedHistory = await _mergeHistoryAcrossKeys(
      localRows: localHistory,
      localKey: localKey,
      remoteRows: canReceive ? remoteHistory : const <_HistoryRow>[],
      remoteKey: remoteKey,
      winnerKey: winnerKey,
    );
    if (!weWin) {
      await _setMasterKey(remoteKey);
    }
    await _db.upsertPasswordEntries(merged.map(_entryToCompanion));
    await _replaceTotpEntries(mergedTotp);
    await _replaceHistoryRows(mergedHistory);
    if (!sameKey ||
        _hasEntryDifferences(localEntries, merged) ||
        _hasTotpDifferences(localTotp, mergedTotp) ||
        _hasHistoryDifferences(localHistory, mergedHistory)) {
      await _touchVaultUpdatedAt(_clock().toUtc());
    }
    if (canSend) {
      final updatedAt = await _vaultUpdatedAtMs();
      await connection.request(
        'vault_apply',
        params: <String, dynamic>{
          'initialized': true,
          'masterKey': base64Encode(winnerKey),
          'updatedAt': updatedAt,
          'entries': merged.map(_entryToJson).toList(growable: false),
          'totpEntries': mergedTotp.map(_totpToJson).toList(growable: false),
          'history': mergedHistory
              .map(_historyRowToJson)
              .toList(growable: false),
        },
        timeout: const Duration(seconds: 25),
      );
    }
    _scheduleAutoBackup();
    unawaited(refreshAutofillCache());
  }

  Future<void> _adoptRemoteSnapshot(Map<String, dynamic> remote) async {
    final keyB64 = '${remote['masterKey'] ?? ''}';
    if (keyB64.isEmpty) {
      throw const VaultException('Партнёр не передал мастер-ключ хранилища');
    }
    final Uint8List key;
    try {
      key = Uint8List.fromList(base64Decode(keyB64));
    } catch (_) {
      throw const VaultException('Некорректный мастер-ключ в снимке Vault');
    }
    if (key.length != 32) {
      throw const VaultException(
        'Мастер-ключ в снимке Vault имеет неверную длину',
      );
    }
    final entries = _parseEntries(remote['entries']);
    final totpRows = _parseTotpEntries(remote['totpEntries']);
    final historyRows = _parseHistoryRows(remote['history']);
    if (!await _isValidSnapshot(
      key: key,
      entries: entries,
      totpRows: totpRows,
      historyRows: historyRows,
    )) {
      throw const VaultException(
        'Снимок Vault не расшифровывается переданным мастер-ключом',
      );
    }
    await _setMasterKey(key);
    final existing = await _db.getPasswordEntries(includeDeleted: true);
    for (final old in existing) {
      await _db.deletePasswordEntryHard(old.id);
    }
    if (entries.isNotEmpty) {
      await _db.upsertPasswordEntries(entries.map(_entryToCompanion));
    }
    await _replaceHistoryRows(historyRows);
    await _replaceTotpEntries(totpRows);
    final remoteUpdatedAt = (remote['updatedAt'] as num?)?.toInt() ?? 0;
    final nowMs = _clock().toUtc().millisecondsSinceEpoch;
    await _writeVaultUpdatedAtMs(math.max(remoteUpdatedAt, nowMs));
    await _log(
      fileName: 'Vault',
      message:
          'Хранилище паролей подключено к общему Vault сопряжённого устройства (записей: ${entries.where((e) => !e.isDeleted).length}, TOTP: ${totpRows.where((e) => !e.isDeleted).length}, история: ${historyRows.length}).',
    );
    _scheduleAutoBackup();
    unawaited(refreshAutofillCache());
  }

  Future<List<PasswordEntry>> _mergeAcrossKeys({
    required List<PasswordEntry> localEntries,
    required Uint8List localKey,
    required List<PasswordEntry> remoteEntries,
    required Uint8List remoteKey,
    required Uint8List winnerKey,
  }) async {
    final tagged = <String, _TaggedEntry>{};
    for (final local in localEntries) {
      tagged[local.id] = _TaggedEntry(local, localKey);
    }
    for (final remote in remoteEntries) {
      final existing = tagged[remote.id];
      if (existing == null) {
        tagged[remote.id] = _TaggedEntry(remote, remoteKey);
        continue;
      }
      final winner = _pickNewerEntry(existing.entry, remote);
      if (identical(winner, remote)) {
        tagged[remote.id] = _TaggedEntry(remote, remoteKey);
      }
    }
    final result = <PasswordEntry>[];
    for (final item in tagged.values) {
      final sourceKey = item.key;
      if (sourceKey == null ||
          _bytesEqual(sourceKey, winnerKey) ||
          item.entry.encryptedPassword.isEmpty) {
        result.add(item.entry);
        continue;
      }
      final plain = await _decryptWithKey(
        item.entry.encryptedPassword,
        sourceKey,
        item.entry.id,
      );
      final reencrypted = await _encryptWithKey(
        plain,
        winnerKey,
        item.entry.id,
      );
      result.add(item.entry.copyWith(encryptedPassword: reencrypted));
    }
    return result;
  }

  Future<PasswordEntry> _reencryptEntry(
    PasswordEntry entry, {
    required Uint8List? fromKey,
    required Uint8List toKey,
  }) async {
    if (fromKey == null ||
        entry.encryptedPassword.isEmpty ||
        _bytesEqual(fromKey, toKey)) {
      return entry;
    }
    try {
      final plain = await _decryptWithKey(
        entry.encryptedPassword,
        fromKey,
        entry.id,
      );
      final reencrypted = await _encryptWithKey(plain, toKey, entry.id);
      return entry.copyWith(encryptedPassword: reencrypted);
    } catch (_) {
      // Если локальная запись не расшифровывается старым ключом, не теряем её:
      // оставляем как есть (она будет перезаписана более свежей копией при слиянии).
      return entry;
    }
  }

  PasswordEntry _pickNewerEntry(PasswordEntry a, PasswordEntry b) {
    final aTime = a.updatedAt.toUtc();
    final bTime = b.updatedAt.toUtc();
    if (aTime.isAfter(bTime)) {
      return a;
    }
    if (bTime.isAfter(aTime)) {
      return b;
    }
    if (a.isDeleted != b.isDeleted) {
      return a.isDeleted ? a : b;
    }
    return a;
  }

  bool _localEntryWins(PasswordEntry local, PasswordEntry incoming) {
    final localTime = local.updatedAt.toUtc();
    final incomingTime = incoming.updatedAt.toUtc();
    if (localTime.isAfter(incomingTime)) {
      return true;
    }
    if (incomingTime.isAfter(localTime)) {
      return false;
    }
    if (local.isDeleted != incoming.isDeleted) {
      return local.isDeleted;
    }
    return false;
  }

  bool _hasEntryDifferences(
    List<PasswordEntry> before,
    List<PasswordEntry> after,
  ) {
    if (before.length != after.length) {
      return true;
    }
    final beforeById = <String, PasswordEntry>{
      for (final entry in before) entry.id: entry,
    };
    for (final entry in after) {
      final old = beforeById[entry.id];
      if (old == null ||
          old.updatedAt.toUtc() != entry.updatedAt.toUtc() ||
          old.isDeleted != entry.isDeleted ||
          old.encryptedPassword != entry.encryptedPassword ||
          old.title != entry.title ||
          old.username != entry.username ||
          old.url != entry.url ||
          old.notes != entry.notes ||
          old.category != entry.category ||
          old.tags != entry.tags ||
          old.isFavorite != entry.isFavorite) {
        return true;
      }
    }
    return false;
  }

  bool _bytesEqual(List<int> a, List<int> b) {
    if (a.length != b.length) {
      return false;
    }
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }

  // ---------------------------------------------------------------------------
  // Автозаполнение Android и проверка утечек HIBP
  // ---------------------------------------------------------------------------

  /// Включено ли автозаполнение форм Android (AutofillService).
  Future<bool> isAutofillEnabled() async =>
      (await _db.getKv(KvKeys.autofillEnabled, defaultValue: 'false')) ==
      'true';

  /// Включает/выключает автозаполнение и синхронизирует кэш в нативную службу.
  Future<void> setAutofillEnabled(bool enabled) async {
    await _db.setKv(KvKeys.autofillEnabled, enabled ? 'true' : 'false');
    if (enabled) {
      await refreshAutofillCache();
    } else {
      await NativeBridge.clearAutofillEntries();
    }
  }

  /// Возвращает список записей для Android AutofillService (только пока Vault
  /// разблокирован); поле totp заполняется, если к записи подходит TOTP-запись.
  Future<List<Map<String, String>>> buildAutofillPayload({
    int maxEntries = 100,
  }) async {
    if (maxEntries <= 0 || !await isAutofillEnabled()) {
      return const <Map<String, String>>[];
    }
    final key = await _readMasterKey();
    if (key == null) {
      return const <Map<String, String>>[];
    }
    var totpItems = const <TotpItem>[];
    try {
      totpItems = await listTotpItems();
    } catch (_) {
      totpItems = const <TotpItem>[];
    }
    final entries = await _db.getPasswordEntries();
    final payload = <Map<String, String>>[];
    for (final entry in entries) {
      if (payload.length >= maxEntries) {
        break;
      }
      try {
        final password = await _decryptWithKey(
          entry.encryptedPassword,
          key,
          entry.id,
        );
        if (password.isEmpty) {
          continue;
        }
        final item = <String, String>{
          'title': entry.title,
          'username': entry.username,
          'password': password,
          'url': entry.url,
        };
        final totp = _matchTotpForAutofill(entry, totpItems);
        if (totp != null) {
          try {
            final code = TotpGenerator.current(
              totp.secret,
              now: _clock(),
              algorithm: totp.algorithm,
              digits: totp.digits,
              period: totp.period,
            ).code;
            if (code.isNotEmpty) {
              item['totp'] = code;
            }
          } catch (_) {
            // Ошибка генерации TOTP не должна ломать автозаполнение пароля.
          }
        }
        payload.add(item);
      } catch (_) {
        // Повреждённая запись пропускается.
      }
    }
    return payload;
  }

  String _normalizeAutofillToken(String value) =>
      value.toLowerCase().replaceAll(RegExp(r'\s+'), '').trim();

  String _autofillHostFromUrl(String url) {
    final raw = url.trim();
    if (raw.isEmpty) {
      return '';
    }
    final withScheme = raw.contains('://') ? raw : 'https://$raw';
    final uri = Uri.tryParse(withScheme);
    var host = (uri?.host ?? '').toLowerCase().trim();
    if (host.startsWith('www.')) {
      host = host.substring(4);
    }
    return _normalizeAutofillToken(host);
  }

  String _autofillAccountLocal(String account) {
    final normalized = _normalizeAutofillToken(account);
    final at = normalized.indexOf('@');
    return at > 0 ? normalized.substring(0, at) : normalized;
  }

  bool _autofillLabelMatchesHost(String label, String host) {
    if (label.isEmpty || host.isEmpty) {
      return false;
    }
    var normalizedLabel = label;
    if (normalizedLabel.startsWith('www.')) {
      normalizedLabel = normalizedLabel.substring(4);
    }
    if (normalizedLabel.isEmpty) {
      return false;
    }
    if (normalizedLabel == host) {
      return true;
    }
    if (normalizedLabel.contains('.')) {
      return host.endsWith('.$normalizedLabel') ||
          normalizedLabel.endsWith('.$host');
    }
    return host.split('.').contains(normalizedLabel);
  }

  TotpItem? _matchTotpForAutofill(
    PasswordEntry entry,
    List<TotpItem> totpItems,
  ) {
    if (totpItems.isEmpty) {
      return null;
    }
    final entryTitle = _normalizeAutofillToken(entry.title);
    final entryHost = _autofillHostFromUrl(entry.url);
    final entryUsername = _normalizeAutofillToken(entry.username);
    final entryAccountLocal = _autofillAccountLocal(entry.username);
    TotpItem? best;
    var bestRank = 99;
    for (final item in totpItems) {
      final issuer = _normalizeAutofillToken(item.issuer);
      final title = _normalizeAutofillToken(item.title);
      final labels = <String>{
        if (issuer.isNotEmpty) issuer,
        if (title.isNotEmpty) title,
      };
      final account = _normalizeAutofillToken(item.account);
      final accountLocal = _autofillAccountLocal(item.account);
      final labelMatchesTitle = labels.any(
        (label) => entryTitle.isNotEmpty && label == entryTitle,
      );
      final labelEqualsHost = labels.any(
        (label) => entryHost.isNotEmpty && label == entryHost,
      );
      final labelMatchesHost = labels.any(
        (label) => _autofillLabelMatchesHost(label, entryHost),
      );
      final accountMatchesUsername =
          entryUsername.isNotEmpty &&
          (account == entryUsername ||
              accountLocal == entryAccountLocal ||
              accountLocal == entryUsername ||
              account == entryAccountLocal);
      final accountMatchesTitle =
          entryTitle.isNotEmpty &&
          (account == entryTitle || accountLocal == entryTitle);
      int? rank;
      if (labelMatchesTitle) {
        rank = 0;
      } else if (labelEqualsHost) {
        rank = 1;
      } else if (accountMatchesUsername && labelMatchesHost) {
        rank = 2;
      } else if (accountMatchesTitle && labelMatchesHost) {
        rank = 3;
      }
      if (rank != null && rank < bestRank) {
        best = item;
        bestRank = rank;
      }
    }
    return best;
  }

  /// Передаёт расшифрованные записи (включая актуальные коды TOTP) в Android
  /// AutofillService, только пока приложение разблокировано и функция включена;
  /// при блокировке/выключении кэш чистится.
  Future<void> refreshAutofillCache() async {
    if (!NativeBridge.isAndroid) {
      return;
    }
    try {
      if (!await isAutofillEnabled() || await _readMasterKey() == null) {
        await NativeBridge.clearAutofillEntries();
        return;
      }
      final payload = await buildAutofillPayload();
      await NativeBridge.setAutofillEntries(payload);
    } catch (_) {
      // Автозаполнение не должно ломать работу Vault.
    }
  }

  /// Проверяет активные пароли по базе утечек Have I Been Pwned (k-anonymity:
  /// наружу отправляются только первые 5 символов SHA-1, сам пароль не покидает
  /// устройство). Возвращает список найденных утечек без раскрытия паролей.
  Future<List<BreachedPasswordInfo>> checkBreachedPasswords({
    http.Client? client,
  }) async {
    final key = await _requireMasterKey();
    final entries = await _db.getPasswordEntries();
    final httpClient = client ?? http.Client();
    final ownClient = client == null;
    try {
      final responses = <String, String>{};
      final checkedHashes = <String, int>{};
      final result = <BreachedPasswordInfo>[];
      for (final entry in entries) {
        String plain;
        try {
          plain = await _decryptWithKey(entry.encryptedPassword, key, entry.id);
        } catch (_) {
          continue;
        }
        if (plain.isEmpty) {
          continue;
        }
        final sha1 = crypto.sha1
            .convert(utf8.encode(plain))
            .toString()
            .toUpperCase();
        final prefix = sha1.substring(0, 5);
        final suffix = sha1.substring(5);
        if (checkedHashes.containsKey(sha1)) {
          final known = checkedHashes[sha1]!;
          if (known > 0) {
            result.add(
              BreachedPasswordInfo(
                entryId: entry.id,
                title: entry.title,
                username: entry.username,
                count: known,
              ),
            );
          }
          continue;
        }
        var body = responses[prefix];
        if (body == null) {
          final response = await httpClient
              .get(
                Uri.parse('https://api.pwnedpasswords.com/range/$prefix'),
                headers: const <String, String>{
                  'User-Agent': 'LAN-Sync-Vault',
                  'Add-Padding': 'true',
                },
              )
              .timeout(const Duration(seconds: 15));
          if (response.statusCode != 200) {
            throw VaultException('HIBP вернул код ${response.statusCode}');
          }
          body = response.body;
          responses[prefix] = body;
        }
        final count = hibpCountForSuffix(suffix, body);
        checkedHashes[sha1] = count;
        if (count > 0) {
          result.add(
            BreachedPasswordInfo(
              entryId: entry.id,
              title: entry.title,
              username: entry.username,
              count: count,
            ),
          );
        }
      }
      result.sort((a, b) => b.count.compareTo(a.count));
      return result;
    } on TimeoutException {
      throw const VaultException('Истёк таймаут проверки утечек HIBP');
    } finally {
      if (ownClient) {
        httpClient.close();
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Vault 3.0: passkeys, защищённые заметки, вложения, фоновый мониторинг
  // ---------------------------------------------------------------------------

  static const String _passkeyAadPrefix = 'lansync-passkey-v1|';
  static const String _noteAadPrefix = 'lansync-note-v1|';
  static const String _noteAttachmentAadPrefix = 'lansync-note-attachment-v1|';

  /// Создаёт passkey (WebAuthn-совместимую пару ключей ECDSA P-256) для
  /// сайта [rpId]. Приватный ключ шифруется мастер-ключом Vault (AES-256-GCM).
  Future<PasskeyEntry> createPasskey({
    required String rpId,
    String rpName = '',
    required String username,
    String userId = '',
  }) async {
    final key = await _requireMasterKey();
    final domain = rpId.trim().toLowerCase();
    if (domain.isEmpty) {
      throw const VaultException(
        'Укажите домен сайта (rpId), например example.com',
      );
    }
    final account = username.trim();
    if (account.isEmpty) {
      throw const VaultException('Укажите имя пользователя для passkey');
    }
    final curve = pc.ECCurve_prime256v1();
    final d = _generateP256Scalar(curve.n);
    final point = curve.G * d;
    final x = point!.x!.toBigInteger()!;
    final y = point.y!.toBigInteger()!;
    final xBytes = _bigIntToFixedBytes(x, 32);
    final yBytes = _bigIntToFixedBytes(y, 32);
    final publicBytes = <int>[0x04, ...xBytes, ...yBytes];
    final id = _newUuid();
    final credentialId = base64UrlEncode(_crypto.randomBytes(32))
        .replaceAll('=', '');
    final privatePayload = jsonEncode(<String, dynamic>{
      'd': base64UrlEncode(_bigIntToFixedBytes(d, 32)),
      'x': base64UrlEncode(xBytes),
      'y': base64UrlEncode(yBytes),
      'credentialId': credentialId,
    });
    final encryptedPrivate = base64Encode(
      await _crypto.encryptBytes(
        utf8.encode(privatePayload),
        key,
        aad: utf8.encode('$_passkeyAadPrefix$id'),
      ),
    );
    final now = _clock().toUtc();
    await _db.upsertPasskeyEntry(
      PasskeyEntriesCompanion.insert(
        id: id,
        rpId: domain,
        rpName: Value(rpName.trim()),
        username: Value(account),
        userId: Value(userId.trim().isEmpty ? account : userId.trim()),
        credentialId: credentialId,
        publicKey: base64UrlEncode(publicBytes),
        encryptedPrivateKey: encryptedPrivate,
        algorithm: const Value('ES256'),
        signCount: const Value(0),
        createdAt: now,
        updatedAt: now,
      ),
    );
    await _touchVaultUpdatedAt();
    await _log(
      fileName: '$domain ($account)',
      message: 'Создан passkey (ECDSA P-256) для $domain.',
    );
    return (await _db.getPasskeyEntry(id))!;
  }

  /// Список сохранённых passkeys (без приватных ключей).
  Future<List<PasskeyEntry>> listPasskeys() => _db.getPasskeyEntries();

  /// Удаляет passkey из Vault.
  Future<void> deletePasskey(String id) async {
    await _db.deletePasskeyEntryHard(id);
    await _touchVaultUpdatedAt();
    await _log(fileName: 'Passkeys', message: 'Passkey удалён из Vault.');
  }

  /// Подписывает challenge приватным ключом passkey (ECDSA P-256 / SHA-256)
  /// и увеличивает счётчик подписей. Возвращает подпись в base64url (IEEE P1363).
  Future<String> signPasskeyChallenge(String id, List<int> challenge) async {
    final key = await _requireMasterKey();
    final entry = await _db.getPasskeyEntry(id);
    if (entry == null || entry.isDeleted) {
      throw const VaultException('Passkey не найден');
    }
    final clear = await _crypto.decryptBytes(
      base64Decode(entry.encryptedPrivateKey),
      key,
      aad: utf8.encode('$_passkeyAadPrefix$id'),
    );
    final payload = Map<String, dynamic>.from(
      jsonDecode(utf8.decode(clear)) as Map,
    );
    final d = _bigIntFromBytes(
      base64Url.decode(base64Url.normalize('${payload['d']}')),
    );
    final x = _bigIntFromBytes(
      base64Url.decode(base64Url.normalize('${payload['x']}')),
    );
    final y = _bigIntFromBytes(
      base64Url.decode(base64Url.normalize('${payload['y']}')),
    );
    final domain = pc.ECCurve_prime256v1();
    final signer = pc.ECDSASigner(
      pc.SHA256Digest(),
      pc.HMac(pc.SHA256Digest(), 64),
    );
    signer.init(
      true,
      pc.PrivateKeyParameter<pc.ECPrivateKey>(pc.ECPrivateKey(d, domain)),
    );
    final ecSig = signer.generateSignature(
      Uint8List.fromList(challenge),
    ) as pc.ECSignature;
    final signatureBytes = <int>[
      ..._bigIntToFixedBytes(ecSig.r, 32),
      ..._bigIntToFixedBytes(ecSig.s, 32),
    ];
    final publicRaw = <int>[
      0x04,
      ..._bigIntToFixedBytes(x, 32),
      ..._bigIntToFixedBytes(y, 32),
    ];
    await _db.upsertPasskeyEntry(
      PasskeyEntriesCompanion(
        id: Value(entry.id),
        rpId: Value(entry.rpId),
        rpName: Value(entry.rpName),
        username: Value(entry.username),
        userId: Value(entry.userId),
        credentialId: Value(entry.credentialId),
        publicKey: Value(base64UrlEncode(publicRaw)),
        encryptedPrivateKey: Value(entry.encryptedPrivateKey),
        algorithm: Value(entry.algorithm),
        signCount: Value(entry.signCount + 1),
        createdAt: Value(entry.createdAt),
        updatedAt: Value(_clock().toUtc()),
        isDeleted: Value(entry.isDeleted),
      ),
    );
    return base64UrlEncode(signatureBytes).replaceAll('=', '');
  }

  BigInt _generateP256Scalar(BigInt order) {
    while (true) {
      final candidate = _bigIntFromBytes(_crypto.randomBytes(32));
      if (candidate > BigInt.zero && candidate < order) {
        return candidate;
      }
    }
  }

  Uint8List _bigIntToFixedBytes(BigInt value, int length) {
    final hex = value.toRadixString(16).padLeft(length * 2, '0');
    final result = Uint8List(length);
    for (var i = 0; i < length; i++) {
      result[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return result;
  }

  BigInt _bigIntFromBytes(List<int> bytes) {
    var result = BigInt.zero;
    for (final byte in bytes) {
      result = (result << 8) | BigInt.from(byte & 0xFF);
    }
    return result;
  }

  /// Возвращает публичный дескриптор passkey в формате JSON (без секрета).
  Future<String> exportPasskeyDescriptor(String id) async {
    final entry = await _db.getPasskeyEntry(id);
    if (entry == null || entry.isDeleted) {
      throw const VaultException('Passkey не найден');
    }
    return jsonEncode(<String, dynamic>{
      'type': 'public-key',
      'id': entry.credentialId,
      'algorithm': entry.algorithm,
      'rpId': entry.rpId,
      'rpName': entry.rpName,
      'username': entry.username,
      'userId': entry.userId,
      'publicKey': entry.publicKey,
      'signCount': entry.signCount,
    });
  }

  // ---------------------------------------------------------------------------
  // Vault Pro: шифрованный экспорт/импорт passkeys
  // ---------------------------------------------------------------------------

  static const String _passkeysExportFormat = 'lsync-passkeys';
  static const String _passkeysExportAad = 'lansync-passkeys-v1';
  static const int _passkeysExportIterations = 150000;
  static const int _passkeysExportMinIterations = 100000;
  static const int _passkeysExportMaxIterations = 2000000;
  static const int _passkeysExportMaxCount = 500;

  /// Экспортирует все passkeys в зашифрованный JSON-конверт.
  ///
  /// Приватные ключи расшифровываются мастер-ключом Vault и заново
  /// шифруются ключом из [passphrase] (PBKDF2-HMAC-SHA256 ≥ 100 000 итераций
  /// + AES-256-GCM с AAD). Парольная фраза не сохраняется и не логируется.
  Future<String> exportPasskeysEncrypted({
    required String passphrase,
    String? deviceName,
  }) async {
    final phrase = passphrase.trim();
    if (phrase.length < 8) {
      throw const VaultException(
        'Парольная фраза должна быть не короче 8 символов',
      );
    }
    final master = await _requireMasterKey();
    final entries = await listPasskeys();
    final exported = <Map<String, dynamic>>[];
    for (final entry in entries) {
      Map<String, dynamic> payload;
      try {
        final clear = await _crypto.decryptBytes(
          base64Decode(entry.encryptedPrivateKey),
          master,
          aad: utf8.encode('$_passkeyAadPrefix${entry.id}'),
        );
        final decoded = jsonDecode(utf8.decode(clear));
        if (decoded is! Map) {
          throw const FormatException('bad passkey payload');
        }
        payload = Map<String, dynamic>.from(decoded);
      } catch (_) {
        throw const VaultException(
          'Не удалось расшифровать приватный ключ passkey',
        );
      }
      payload['credentialId'] = entry.credentialId;
      exported.add(<String, dynamic>{
        'id': entry.id,
        'rpId': entry.rpId,
        'rpName': entry.rpName,
        'username': entry.username,
        'userId': entry.userId,
        'credentialId': entry.credentialId,
        'publicKey': entry.publicKey,
        'algorithm': entry.algorithm,
        'signCount': entry.signCount,
        'createdAtMs': entry.createdAt.toUtc().millisecondsSinceEpoch,
        'updatedAtMs': entry.updatedAt.toUtc().millisecondsSinceEpoch,
        'privatePayload': payload,
      });
    }
    final plaintext = utf8.encode(
      jsonEncode(<String, dynamic>{'version': 1, 'passkeys': exported}),
    );
    final salt = _crypto.randomBytes(16);
    final key = await _crypto.derivePassphraseKey(
      phrase,
      salt: salt,
      iterations: _passkeysExportIterations,
    );
    try {
      final envelope = await _crypto.encryptBytes(
        plaintext,
        key,
        aad: utf8.encode(_passkeysExportAad),
      );
      const nonceLength = 12;
      const macLength = 16;
      if (envelope.length < nonceLength + macLength) {
        throw const VaultException('Не удалось зашифровать passkeys');
      }
      final nonce = envelope.sublist(0, nonceLength);
      final mac = envelope.sublist(envelope.length - macLength);
      final ciphertext = envelope.sublist(
        nonceLength,
        envelope.length - macLength,
      );
      return jsonEncode(<String, dynamic>{
        'format': _passkeysExportFormat,
        'version': 1,
        'exportedAt': _clock().toUtc().toIso8601String(),
        if (deviceName != null && deviceName.trim().isNotEmpty)
          'deviceName': deviceName.trim(),
        'kdf': <String, dynamic>{
          'algorithm': 'PBKDF2-HMAC-SHA256',
          'iterations': _passkeysExportIterations,
          'salt': base64Encode(salt),
        },
        'cipher': <String, dynamic>{
          'algorithm': 'AES-256-GCM',
          'nonce': base64Encode(nonce),
          'ciphertext': base64Encode(ciphertext),
          'mac': base64Encode(mac),
        },
        'aad': _passkeysExportAad,
      });
    } finally {
      key.fillRange(0, key.length, 0);
    }
  }

  /// Импортирует passkeys из шифрованного конверта [exportPasskeysEncrypted].
  ///
  /// Возвращает количество импортированных и пропущенных записей. Дубликаты
  /// по `credentialId` и повреждённые записи пропускаются.
  Future<PasskeyImportResult> importPasskeysEncrypted(
    String payload, {
    required String passphrase,
  }) async {
    final phrase = passphrase.trim();
    if (phrase.length < 8) {
      throw const VaultException(
        'Парольная фраза должна быть не короче 8 символов',
      );
    }
    final master = await _requireMasterKey();
    var rawText = payload.trim();
    if (rawText.isEmpty) {
      throw const VaultException('Пустой конверт passkeys');
    }
    Map<String, dynamic> envelope;
    try {
      if (!rawText.startsWith('{')) {
        rawText = utf8.decode(base64Decode(rawText));
      }
      final decoded = jsonDecode(rawText);
      if (decoded is! Map) {
        throw const FormatException('not a map');
      }
      envelope = Map<String, dynamic>.from(decoded);
    } catch (_) {
      throw const VaultException('Повреждённый формат конверта passkeys');
    }
    if (envelope['format'] != _passkeysExportFormat ||
        envelope['version'] != 1 ||
        envelope['aad'] != _passkeysExportAad) {
      throw const VaultException('Неподдерживаемый формат конверта passkeys');
    }
    final kdfRaw = envelope['kdf'];
    final cipherRaw = envelope['cipher'];
    if (kdfRaw is! Map || cipherRaw is! Map) {
      throw const VaultException('Повреждённый конверт passkeys');
    }
    final kdf = Map<String, dynamic>.from(kdfRaw);
    final cipher = Map<String, dynamic>.from(cipherRaw);
    final iterations = (kdf['iterations'] as num?)?.toInt() ?? 0;
    if (kdf['algorithm'] != 'PBKDF2-HMAC-SHA256' ||
        iterations < _passkeysExportMinIterations ||
        iterations > _passkeysExportMaxIterations) {
      throw const VaultException('Недопустимые параметры шифрования');
    }
    if (cipher['algorithm'] != 'AES-256-GCM') {
      throw const VaultException('Неподдерживаемый алгоритм шифрования');
    }
    final List<int> salt;
    final List<int> nonce;
    final List<int> ciphertext;
    final List<int> mac;
    try {
      salt = base64Decode('${kdf['salt'] ?? ''}');
      nonce = base64Decode('${cipher['nonce'] ?? ''}');
      ciphertext = base64Decode('${cipher['ciphertext'] ?? ''}');
      mac = base64Decode('${cipher['mac'] ?? ''}');
    } catch (_) {
      throw const VaultException('Повреждённый конверт passkeys');
    }
    if (salt.length < 8 ||
        nonce.length != 12 ||
        mac.length != 16 ||
        ciphertext.isEmpty) {
      throw const VaultException('Повреждённый конверт passkeys');
    }
    final key = await _crypto.derivePassphraseKey(
      phrase,
      salt: salt,
      iterations: iterations,
    );
    List<int> clear;
    try {
      final combined = <int>[...nonce, ...ciphertext, ...mac];
      clear = await _crypto.decryptBytes(
        combined,
        key,
        aad: utf8.encode(_passkeysExportAad),
      );
    } catch (_) {
      throw const VaultException(
        'Неверная парольная фраза или повреждённый файл passkeys',
      );
    } finally {
      key.fillRange(0, key.length, 0);
    }
    Map<String, dynamic> plain;
    try {
      final decoded = jsonDecode(utf8.decode(clear));
      if (decoded is! Map || decoded['version'] != 1) {
        throw const FormatException('bad plaintext');
      }
      plain = Map<String, dynamic>.from(decoded);
    } catch (_) {
      throw const VaultException('Повреждённый конверт passkeys');
    }
    final rawList = plain['passkeys'];
    if (rawList is! List) {
      throw const VaultException('Повреждённый конверт passkeys');
    }
    if (rawList.length > _passkeysExportMaxCount) {
      throw const VaultException('Слишком много passkeys в конверте');
    }
    final existingAll = await _db.getPasskeyEntries(includeDeleted: true);
    final existingCredentials = <String>{
      for (final entry in existingAll)
        if (!entry.isDeleted) entry.credentialId,
    };
    final usedIds = <String>{for (final entry in existingAll) entry.id};
    final now = _clock().toUtc();
    var imported = 0;
    var skipped = 0;
    for (final item in rawList) {
      if (item is! Map) {
        skipped++;
        continue;
      }
      final raw = Map<String, dynamic>.from(item);
      final rpId = '${raw['rpId'] ?? ''}'.trim().toLowerCase();
      final credentialId = '${raw['credentialId'] ?? ''}'.trim();
      final username = '${raw['username'] ?? ''}'.trim();
      final algorithm = '${raw['algorithm'] ?? 'ES256'}'.trim();
      if (rpId.isEmpty ||
          rpId.length > 255 ||
          credentialId.isEmpty ||
          credentialId.length > 512 ||
          !algorithm.startsWith('ES256') ||
          existingCredentials.contains(credentialId)) {
        skipped++;
        continue;
      }
      final privatePayload = _decodeAndValidatePasskeyPayload(
        raw['privatePayload'],
        credentialId,
      );
      if (privatePayload == null) {
        skipped++;
        continue;
      }
      final publicBytes = <int>[
        0x04,
        ..._bigIntToFixedBytes(privatePayload.$1, 32),
        ..._bigIntToFixedBytes(privatePayload.$2, 32),
      ];
      final rawPublic = '${raw['publicKey'] ?? ''}'.trim();
      if (rawPublic.isNotEmpty) {
        try {
          final decodedPublic = base64Url.decode(
            base64Url.normalize(rawPublic),
          );
          if (!ByteUtilsHex.constantTimeEquals(decodedPublic, publicBytes)) {
            skipped++;
            continue;
          }
        } catch (_) {
          skipped++;
          continue;
        }
      }
      var id = '${raw['id'] ?? ''}'.trim();
      if (id.isEmpty || usedIds.contains(id)) {
        do {
          id = _newUuid();
        } while (usedIds.contains(id));
      }
      usedIds.add(id);
      final payloadMap = Map<String, dynamic>.from(
        (raw['privatePayload'] is Map)
            ? raw['privatePayload'] as Map
            : jsonDecode('${raw['privatePayload']}') as Map,
      );
      payloadMap['credentialId'] = credentialId;
      final encryptedPrivate = base64Encode(
        await _crypto.encryptBytes(
          utf8.encode(jsonEncode(payloadMap)),
          master,
          aad: utf8.encode('$_passkeyAadPrefix$id'),
        ),
      );
      final createdAtMs = (raw['createdAtMs'] as num?)?.toInt();
      final updatedAtMs = (raw['updatedAtMs'] as num?)?.toInt();
      final createdAt = createdAtMs != null && createdAtMs > 0
          ? DateTime.fromMillisecondsSinceEpoch(createdAtMs, isUtc: true)
          : now;
      final updatedAt = updatedAtMs != null && updatedAtMs > 0
          ? DateTime.fromMillisecondsSinceEpoch(updatedAtMs, isUtc: true)
          : now;
      final signCount = (raw['signCount'] as num?)?.toInt() ?? 0;
      await _db.upsertPasskeyEntry(
        PasskeyEntriesCompanion.insert(
          id: id,
          rpId: rpId,
          rpName: Value('${raw['rpName'] ?? ''}'.trim()),
          username: Value(username),
          userId: Value(
            '${raw['userId'] ?? ''}'.trim().isEmpty
                ? username
                : '${raw['userId']}'.trim(),
          ),
          credentialId: credentialId,
          publicKey: base64UrlEncode(publicBytes),
          encryptedPrivateKey: encryptedPrivate,
          algorithm: const Value('ES256'),
          signCount: Value(signCount < 0 ? 0 : signCount),
          createdAt: createdAt,
          updatedAt: updatedAt,
        ),
      );
      existingCredentials.add(credentialId);
      imported++;
    }
    if (imported > 0) {
      await _touchVaultUpdatedAt(now);
      await _log(
        fileName: 'Passkeys',
        message: 'Импортировано passkeys: $imported (пропущено: $skipped).',
      );
    }
    return PasskeyImportResult(
      imported: imported,
      skipped: skipped,
      total: rawList.length,
    );
  }

  /// Проверяет приватный payload passkey и возвращает координаты (x, y).
  (BigInt, BigInt)? _decodeAndValidatePasskeyPayload(
    Object? raw,
    String expectedCredentialId,
  ) {
    Map<String, dynamic>? map;
    try {
      if (raw is Map) {
        map = Map<String, dynamic>.from(raw);
      } else if (raw is String && raw.trim().isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          map = Map<String, dynamic>.from(decoded);
        }
      }
    } catch (_) {
      return null;
    }
    if (map == null) {
      return null;
    }
    final payloadCredential = '${map['credentialId'] ?? ''}'.trim();
    if (payloadCredential.isNotEmpty &&
        payloadCredential != expectedCredentialId) {
      return null;
    }
    try {
      final dBytes = base64Url.decode(base64Url.normalize('${map['d'] ?? ''}'));
      final xBytes = base64Url.decode(base64Url.normalize('${map['x'] ?? ''}'));
      final yBytes = base64Url.decode(base64Url.normalize('${map['y'] ?? ''}'));
      if (dBytes.length != 32 || xBytes.length != 32 || yBytes.length != 32) {
        return null;
      }
      final d = _bigIntFromBytes(dBytes);
      final curve = pc.ECCurve_prime256v1();
      if (d <= BigInt.zero || d >= curve.n) {
        return null;
      }
      final point = curve.G * d;
      final px = point?.x?.toBigInteger();
      final py = point?.y?.toBigInteger();
      if (px == null || py == null) {
        return null;
      }
      final derivedX = _bigIntToFixedBytes(px, 32);
      final derivedY = _bigIntToFixedBytes(py, 32);
      if (!ByteUtilsHex.constantTimeEquals(derivedX, xBytes) ||
          !ByteUtilsHex.constantTimeEquals(derivedY, yBytes)) {
        return null;
      }
      return (px, py);
    } catch (_) {
      return null;
    }
  }

  Future<VaultNote> saveNote({
    String? id,
    required String title,
    required String content,
    bool isFavorite = false,
  }) async {
    final key = await _requireMasterKey();
    final noteId = (id == null || id.isEmpty) ? _newUuid() : id;
    final now = _clock().toUtc();
    final existing = await _db.getVaultNote(noteId);
    final encrypted = base64Encode(
      await _crypto.encryptBytes(
        utf8.encode(content),
        key,
        aad: utf8.encode('$_noteAadPrefix$noteId'),
      ),
    );
    await _db.upsertVaultNote(
      VaultNotesCompanion.insert(
        id: noteId,
        title: Value(title.trim().isEmpty ? 'Без названия' : title.trim()),
        encryptedContent: encrypted,
        isFavorite: Value(isFavorite || (existing?.isFavorite ?? false)),
        createdAt: existing?.createdAt ?? now,
        updatedAt: now,
      ),
    );
    await _touchVaultUpdatedAt();
    return (await _db.getVaultNote(noteId))!;
  }

  Future<String> revealNoteContent(String noteId) async {
    final key = await _requireMasterKey();
    final note = await _db.getVaultNote(noteId);
    if (note == null || note.isDeleted) {
      throw const VaultException('Заметка не найдена');
    }
    final clear = await _crypto.decryptBytes(
      base64Decode(note.encryptedContent),
      key,
      aad: utf8.encode('$_noteAadPrefix$noteId'),
    );
    return utf8.decode(clear);
  }

  Future<List<VaultNote>> listNotes() => _db.getVaultNotes();

  Future<void> deleteNote(String noteId) async {
    await _db.deleteVaultNoteHard(noteId);
    await _touchVaultUpdatedAt();
    await _log(
      fileName: 'Заметки',
      message: 'Защищённая заметка удалена из Vault.',
    );
  }

  /// Добавляет зашифрованное вложение к заметке (байты шифруются AES-256-GCM).
  Future<VaultNoteAttachment> addNoteAttachment({
    required String noteId,
    required String name,
    required List<int> bytes,
    String mimeType = 'application/octet-stream',
  }) async {
    final key = await _requireMasterKey();
    final note = await _db.getVaultNote(noteId);
    if (note == null || note.isDeleted) {
      throw const VaultException('Заметка не найдена');
    }
    final id = _newUuid();
    final encrypted = base64Encode(
      await _crypto.encryptBytes(
        bytes,
        key,
        aad: utf8.encode('$_noteAttachmentAadPrefix$id'),
      ),
    );
    await _db.upsertVaultNoteAttachment(
      VaultNoteAttachmentsCompanion.insert(
        id: id,
        noteId: noteId,
        name: name.trim().isEmpty ? 'attachment.bin' : name.trim(),
        mimeType: Value(mimeType),
        size: Value(bytes.length),
        encryptedData: encrypted,
        createdAt: _clock().toUtc(),
      ),
    );
    await _touchVaultUpdatedAt();
    return (await _db.getVaultNoteAttachments(noteId))
        .firstWhere((item) => item.id == id);
  }

  Future<List<VaultNoteAttachment>> listNoteAttachments(String noteId) =>
      _db.getVaultNoteAttachments(noteId);

  Future<Uint8List> readNoteAttachment(String attachmentId) async {
    final key = await _requireMasterKey();
    final all = await _db.getAllVaultNoteAttachments();
    final attachment = all.where((item) => item.id == attachmentId).firstOrNull;
    if (attachment == null) {
      throw const VaultException('Вложение не найдено');
    }
    final clear = await _crypto.decryptBytes(
      base64Decode(attachment.encryptedData),
      key,
      aad: utf8.encode('$_noteAttachmentAadPrefix$attachmentId'),
    );
    return Uint8List.fromList(clear);
  }

  Future<void> deleteNoteAttachment(String attachmentId) async {
    await _db.deleteVaultNoteAttachment(attachmentId);
    await _touchVaultUpdatedAt();
  }

  /// Включён ли фоновый мониторинг утечек HIBP.
  Future<bool> isBreachMonitorEnabled() async =>
      (await _db.getKv(KvKeys.breachMonitorEnabled, defaultValue: 'false')) ==
      'true';

  Future<void> setBreachMonitorEnabled(bool enabled) async {
    await _db.setKv(KvKeys.breachMonitorEnabled, enabled ? 'true' : 'false');
  }

  Future<DateTime?> lastBreachCheckAt() async {
    final raw = await _db.getKv(KvKeys.breachLastCheckAt);
    final ms = int.tryParse(raw ?? '');
    return ms == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
  }

  /// Последние сохранённые результаты фоновой проверки утечек.
  Future<List<BreachedPasswordInfo>> lastBreachFindings() async {
    final raw = await _db.getKv(KvKeys.breachLastFindings);
    if (raw == null || raw.trim().isEmpty) {
      return const <BreachedPasswordInfo>[];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        return const <BreachedPasswordInfo>[];
      }
      final result = <BreachedPasswordInfo>[];
      for (final item in decoded) {
        if (item is Map) {
          result.add(
            BreachedPasswordInfo(
              entryId: '${item['entryId'] ?? ''}',
              title: '${item['title'] ?? ''}',
              username: '${item['username'] ?? ''}',
              count: (item['count'] as num?)?.toInt() ?? 0,
            ),
          );
        }
      }
      return result;
    } catch (_) {
      return const <BreachedPasswordInfo>[];
    }
  }

  /// Фоновая проверка утечек (вызывается координатором автосинхронизации):
  /// сохраняет время и результаты, пишет сводку в журнал.
  Future<List<BreachedPasswordInfo>> runBackgroundBreachCheck({
    http.Client? client,
  }) async {
    if (!await isInitialized()) {
      return const <BreachedPasswordInfo>[];
    }
    final now = _clock().toUtc();
    try {
      final findings = await checkBreachedPasswords(client: client);
      await _db.setKv(
        KvKeys.breachLastCheckAt,
        '${now.millisecondsSinceEpoch}',
      );
      await _db.setKv(
        KvKeys.breachLastFindings,
        jsonEncode(
          findings
              .map(
                (item) => <String, dynamic>{
                  'entryId': item.entryId,
                  'title': item.title,
                  'username': item.username,
                  'count': item.count,
                },
              )
              .toList(growable: false),
        ),
      );
      await _log(
        fileName: 'Мониторинг утечек',
        message: findings.isEmpty
            ? 'Фоновая проверка HIBP завершена: утечек не найдено.'
            : 'Фоновая проверка HIBP: найдено паролей в утечках — ${findings.length}.',
      );
      return findings;
    } on VaultException {
      await _db.setKv(
        KvKeys.breachLastCheckAt,
        '${now.millisecondsSinceEpoch}',
      );
      rethrow;
    }
  }

  // ---------------------------------------------------------------------------
  // История паролей (синхронизация и резервные копии)
  // ---------------------------------------------------------------------------

  Future<List<_HistoryRow>> _loadHistoryRows() async {
    final rows = await _db.getAllPasswordHistories();
    return rows
        .map(
          (row) => _HistoryRow(
            entryId: row.entryId,
            encryptedPassword: row.encryptedPassword,
            changedAt: row.changedAt,
          ),
        )
        .toList(growable: false);
  }

  Map<String, dynamic> _historyRowToJson(_HistoryRow row) => <String, dynamic>{
    'entryId': row.entryId,
    'encryptedPassword': row.encryptedPassword,
    'changedAt': row.changedAt.toUtc().millisecondsSinceEpoch,
  };

  List<_HistoryRow> _parseHistoryRows(dynamic raw) {
    final result = <_HistoryRow>[];
    if (raw is List) {
      for (final item in raw) {
        if (item is Map) {
          final map = Map<String, dynamic>.from(item);
          final entryId = '${map['entryId'] ?? ''}';
          final encrypted = '${map['encryptedPassword'] ?? ''}';
          if (entryId.isEmpty || encrypted.isEmpty) {
            continue;
          }
          final changedRaw = map['changedAt'];
          final changedAt = changedRaw is int
              ? DateTime.fromMillisecondsSinceEpoch(changedRaw, isUtc: true)
              : DateTime.tryParse('$changedRaw') ?? DateTime.now().toUtc();
          result.add(
            _HistoryRow(
              entryId: entryId,
              encryptedPassword: encrypted,
              changedAt: changedAt,
            ),
          );
        }
      }
    }
    return result;
  }

  Future<void> _replaceHistoryRows(List<_HistoryRow> rows) async {
    await _db.clearPasswordHistories();
    for (final row in rows) {
      if (row.entryId.isEmpty || row.encryptedPassword.isEmpty) {
        continue;
      }
      await _db.insertPasswordHistory(
        entryId: row.entryId,
        encryptedPassword: row.encryptedPassword,
        changedAt: row.changedAt.toUtc(),
      );
    }
  }

  Future<List<_HistoryRow>> _mergeHistoryAcrossKeys({
    required List<_HistoryRow> localRows,
    required Uint8List? localKey,
    required List<_HistoryRow> remoteRows,
    required Uint8List? remoteKey,
    required Uint8List winnerKey,
  }) async {
    final merged = <String, _HistoryRow>{};
    Future<void> addRow(_HistoryRow row, Uint8List? sourceKey) async {
      if (sourceKey == null ||
          row.entryId.isEmpty ||
          row.encryptedPassword.isEmpty) {
        return;
      }
      String plain;
      try {
        plain = await _decryptWithKey(
          row.encryptedPassword,
          sourceKey,
          row.entryId,
        );
      } catch (_) {
        return;
      }
      final changedAt = row.changedAt.toUtc();
      final keyId = '${row.entryId}|${changedAt.millisecondsSinceEpoch}|$plain';
      if (merged.containsKey(keyId)) {
        return;
      }
      final encrypted = _bytesEqual(sourceKey, winnerKey)
          ? row.encryptedPassword
          : await _encryptWithKey(plain, winnerKey, row.entryId);
      merged[keyId] = _HistoryRow(
        entryId: row.entryId,
        encryptedPassword: encrypted,
        changedAt: changedAt,
      );
    }

    for (final row in localRows) {
      await addRow(row, localKey);
    }
    for (final row in remoteRows) {
      await addRow(row, remoteKey);
    }
    final result = merged.values.toList()
      ..sort((a, b) => a.changedAt.compareTo(b.changedAt));
    return result;
  }

  bool _hasHistoryDifferences(
    List<_HistoryRow> before,
    List<_HistoryRow> after,
  ) {
    if (before.length != after.length) {
      return true;
    }
    final beforeKeys = before
        .map(
          (row) =>
              '${row.entryId}|${row.changedAt.toUtc().millisecondsSinceEpoch}|${row.encryptedPassword}',
        )
        .toSet();
    for (final row in after) {
      final key =
          '${row.entryId}|${row.changedAt.toUtc().millisecondsSinceEpoch}|${row.encryptedPassword}';
      if (!beforeKeys.contains(key)) {
        return true;
      }
    }
    return false;
  }

  // ---------------------------------------------------------------------------
  // Вспомогательные методы
  // ---------------------------------------------------------------------------

  Map<String, dynamic> _entryToJson(PasswordEntry entry) => <String, dynamic>{
    'id': entry.id,
    'title': entry.title,
    'username': entry.username,
    'encryptedPassword': entry.encryptedPassword,
    'url': entry.url,
    'notes': entry.notes,
    'category': entry.category,
    'tags': entry.tags,
    'isFavorite': entry.isFavorite,
    'updatedAt': entry.updatedAt.toUtc().millisecondsSinceEpoch,
    'isDeleted': entry.isDeleted,
  };

  PasswordEntry _entryFromJson(Map<String, dynamic> json) {
    final updatedRaw = json['updatedAt'];
    return PasswordEntry(
      id: '${json['id'] ?? ''}',
      title: '${json['title'] ?? ''}',
      username: '${json['username'] ?? ''}',
      encryptedPassword: '${json['encryptedPassword'] ?? ''}',
      url: '${json['url'] ?? ''}',
      notes: '${json['notes'] ?? ''}',
      category: '${json['category'] ?? ''}',
      tags: '${json['tags'] ?? ''}',
      isFavorite: json['isFavorite'] == true,
      updatedAt: updatedRaw is int
          ? DateTime.fromMillisecondsSinceEpoch(updatedRaw, isUtc: true)
          : DateTime.tryParse('$updatedRaw') ?? DateTime.now().toUtc(),
      isDeleted: json['isDeleted'] == true,
    );
  }

  Map<String, dynamic> _totpToJson(TotpEntry entry) => <String, dynamic>{
    'id': entry.id,
    'issuer': entry.issuer,
    'account': entry.account,
    'encryptedSecret': entry.encryptedSecret,
    'algorithm': entry.algorithm,
    'digits': entry.digits,
    'period': entry.period,
    'createdAt': entry.createdAt.toUtc().millisecondsSinceEpoch,
    'updatedAt': entry.updatedAt.toUtc().millisecondsSinceEpoch,
    'isDeleted': entry.isDeleted,
  };

  TotpEntry _totpFromJson(Map<String, dynamic> json) {
    DateTime parseTime(dynamic raw, DateTime fallback) {
      if (raw is int) {
        return DateTime.fromMillisecondsSinceEpoch(raw, isUtc: true);
      }
      return DateTime.tryParse('$raw') ?? fallback;
    }

    final now = DateTime.now().toUtc();
    final created = parseTime(json['createdAt'], now);
    return TotpEntry(
      id: '${json['id'] ?? ''}',
      issuer: '${json['issuer'] ?? ''}',
      account: '${json['account'] ?? ''}',
      encryptedSecret: '${json['encryptedSecret'] ?? ''}',
      algorithm: TotpAlgorithmX.parse('${json['algorithm'] ?? 'SHA1'}')
          .wireName,
      digits: ((json['digits'] as num?)?.toInt() ?? 6).clamp(6, 8),
      period: ((json['period'] as num?)?.toInt() ?? 30).clamp(1, 300),
      createdAt: created,
      updatedAt: parseTime(json['updatedAt'], created),
      isDeleted: json['isDeleted'] == true,
    );
  }

  List<TotpEntry> _parseTotpEntries(dynamic raw) {
    final result = <TotpEntry>[];
    if (raw is List) {
      for (final item in raw) {
        if (item is Map) {
          try {
            final entry = _totpFromJson(Map<String, dynamic>.from(item));
            if (entry.id.isNotEmpty) {
              result.add(entry);
            }
          } catch (_) {
            // Повреждённая запись пропускается.
          }
        }
      }
    }
    return result;
  }

  TotpEntriesCompanion _totpToCompanion(TotpEntry entry) {
    return TotpEntriesCompanion(
      id: Value(entry.id),
      issuer: Value(entry.issuer),
      account: Value(entry.account),
      encryptedSecret: Value(entry.encryptedSecret),
      algorithm: Value(entry.algorithm),
      digits: Value(entry.digits),
      period: Value(entry.period),
      createdAt: Value(entry.createdAt),
      updatedAt: Value(entry.updatedAt),
      isDeleted: Value(entry.isDeleted),
    );
  }

  Future<void> _replaceTotpEntries(List<TotpEntry> entries) async {
    await _db.clearTotpEntries();
    for (final entry in entries) {
      await _db.upsertTotpEntry(_totpToCompanion(entry));
    }
  }

  bool _localTotpWins(TotpEntry local, TotpEntry incoming) {
    final localTime = local.updatedAt.toUtc();
    final incomingTime = incoming.updatedAt.toUtc();
    if (localTime.isAfter(incomingTime)) {
      return true;
    }
    if (incomingTime.isAfter(localTime)) {
      return false;
    }
    if (local.isDeleted != incoming.isDeleted) {
      return local.isDeleted;
    }
    return false;
  }

  TotpEntry _pickNewerTotp(TotpEntry a, TotpEntry b) {
    final aTime = a.updatedAt.toUtc();
    final bTime = b.updatedAt.toUtc();
    if (aTime.isAfter(bTime)) {
      return a;
    }
    if (bTime.isAfter(aTime)) {
      return b;
    }
    if (a.isDeleted != b.isDeleted) {
      return a.isDeleted ? a : b;
    }
    return a;
  }

  Future<TotpEntry> _reencryptTotpRow(
    TotpEntry row, {
    required Uint8List? fromKey,
    required Uint8List toKey,
  }) async {
    if (fromKey == null ||
        row.encryptedSecret.isEmpty ||
        _bytesEqual(fromKey, toKey)) {
      return row;
    }
    try {
      final plain = await _decryptTotpSecret(
        row.encryptedSecret,
        fromKey,
        row.id,
      );
      final encrypted = await _encryptTotpSecret(plain, toKey, row.id);
      return row.copyWith(encryptedSecret: encrypted);
    } catch (_) {
      return row;
    }
  }

  Future<List<TotpEntry>> _mergeTotpAcrossKeys({
    required List<TotpEntry> localRows,
    required Uint8List localKey,
    required List<TotpEntry> remoteRows,
    required Uint8List remoteKey,
    required Uint8List winnerKey,
  }) async {
    final tagged = <String, (TotpEntry, Uint8List)>{
      for (final local in localRows) local.id: (local, localKey),
    };
    for (final remote in remoteRows) {
      final existing = tagged[remote.id];
      if (existing == null) {
        tagged[remote.id] = (remote, remoteKey);
        continue;
      }
      final winner = _pickNewerTotp(existing.$1, remote);
      if (identical(winner, remote)) {
        tagged[remote.id] = (remote, remoteKey);
      }
    }
    final result = <TotpEntry>[];
    for (final item in tagged.values) {
      final row = item.$1;
      final sourceKey = item.$2;
      if (_bytesEqual(sourceKey, winnerKey) || row.encryptedSecret.isEmpty) {
        result.add(row);
        continue;
      }
      result.add(
        await _reencryptTotpRow(row, fromKey: sourceKey, toKey: winnerKey),
      );
    }
    return result;
  }

  bool _hasTotpDifferences(List<TotpEntry> before, List<TotpEntry> after) {
    if (before.length != after.length) {
      return true;
    }
    final beforeById = <String, TotpEntry>{
      for (final row in before) row.id: row,
    };
    for (final row in after) {
      final old = beforeById[row.id];
      if (old == null ||
          old.updatedAt.toUtc() != row.updatedAt.toUtc() ||
          old.isDeleted != row.isDeleted ||
          old.encryptedSecret != row.encryptedSecret ||
          old.algorithm != row.algorithm ||
          old.digits != row.digits ||
          old.period != row.period) {
        return true;
      }
    }
    return false;
  }

  List<PasswordEntry> _parseEntries(dynamic raw) {
    final result = <PasswordEntry>[];
    if (raw is List) {
      for (final item in raw) {
        if (item is Map) {
          try {
            final entry = _entryFromJson(Map<String, dynamic>.from(item));
            if (entry.id.isNotEmpty) {
              result.add(entry);
            }
          } catch (_) {
            // Повреждённая запись пропускается.
          }
        }
      }
    }
    return result;
  }

  PasswordEntriesCompanion _entryToCompanion(PasswordEntry entry) {
    return PasswordEntriesCompanion(
      id: Value(entry.id),
      title: Value(entry.title),
      username: Value(entry.username),
      encryptedPassword: Value(entry.encryptedPassword),
      url: Value(entry.url),
      notes: Value(entry.notes),
      category: Value(entry.category),
      tags: Value(entry.tags),
      isFavorite: Value(entry.isFavorite),
      updatedAt: Value(entry.updatedAt),
      isDeleted: Value(entry.isDeleted),
    );
  }

  Future<int> _vaultUpdatedAtMs() async {
    final raw = await _db.getKv(KvKeys.vaultUpdatedAt);
    final stored = int.tryParse(raw ?? '');
    if (stored != null) {
      return stored;
    }
    final entries = await _db.getPasswordEntries(includeDeleted: true);
    var maxMs = 0;
    for (final entry in entries) {
      final ms = entry.updatedAt.toUtc().millisecondsSinceEpoch;
      if (ms > maxMs) {
        maxMs = ms;
      }
    }
    return maxMs;
  }

  Future<void> _writeVaultUpdatedAtMs(int ms) async {
    await _db.setKv(KvKeys.vaultUpdatedAt, '$ms');
  }

  Future<void> _touchVaultUpdatedAt([DateTime? at]) async {
    final nowMs = (at ?? _clock()).toUtc().millisecondsSinceEpoch;
    final existing =
        int.tryParse(await _db.getKv(KvKeys.vaultUpdatedAt) ?? '') ?? 0;
    await _writeVaultUpdatedAtMs(math.max(nowMs, existing));
  }

  Future<void> _log({required String fileName, required String message}) async {
    try {
      await _db.addLog(
        category: FileCategory.passwords.name,
        fileName: fileName,
        direction: 'local',
        status: SyncLogStatus.success.name,
        message: message,
      );
    } catch (_) {
      // Журнал не должен ломать работу Vault.
    }
  }

  /// Освобождает таймер автоочистки буфера.
  void dispose() {
    _clipboardClearTimer?.cancel();
    _clipboardClearTimer = null;
  }
}

class _ExternalImportOutcome {
  const _ExternalImportOutcome.success(this.items) : error = null;

  const _ExternalImportOutcome.failure(this.error)
    : items = const <ExternalVaultItem>[];

  final List<ExternalVaultItem> items;
  final String? error;
}

/// Отображаемое/сохраняемое название импортируемой записи.
String _importItemTitle(ExternalVaultItem item) {
  final title = item.title.trim();
  if (title.isNotEmpty) {
    return title;
  }
  final url = item.url.trim();
  if (url.isNotEmpty) {
    return url;
  }
  final username = item.username.trim();
  if (username.isNotEmpty) {
    return username;
  }
  return 'Без названия';
}

/// Нормализация части ключа дедупликации: trim, нижний регистр, одиночные
/// пробелы. Регистр и лишние пробелы не считаются различиями.
String _normalizeImportMatchPart(String value) =>
    value.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

/// Детерминированный ключ дубликата: нормализованные название, логин и URL.
String _importMatchKey(String title, String username, String url) =>
    '${_normalizeImportMatchPart(title)}\u0000'
    '${_normalizeImportMatchPart(username)}\u0000'
    '${_normalizeImportMatchPart(url)}';

String _externalImportLogMessage(
  String base, {
  required int importedNew,
  required int replaced,
  required int skipped,
}) {
  final applied = importedNew + replaced;
  if (replaced == 0 && skipped == 0) {
    return '$base: $applied.';
  }
  return '$base: $applied '
      '(новых: $importedNew, заменено: $replaced, пропущено: $skipped).';
}
