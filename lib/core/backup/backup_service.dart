/// Резервное копирование 3-2-1: зашифрованный снимок всей базы LAN Sync
/// (настройки, правила, контакты, чат, Vault, passkeys, заметки) с копированием
/// в основное, вторичное и внешнее хранилище, ротацией и восстановлением.
///
/// Формат `.lsyncbackup`: JSON-конверт с метаданными и зашифрованным
/// (PBKDF2-HMAC-SHA256 100 000 итераций + AES-256-GCM) gzip-JSON снимком таблиц.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../crypto/crypto_service.dart';
import '../crypto/secret_store.dart';
import '../database/app_database.dart';
import 'backup_target.dart';

/// Результат создания резервной копии.
class BackupResult {
  const BackupResult({
    required this.fileName,
    required this.primaryPath,
    required this.destinations,
    required this.sizeBytes,
    required this.createdAt,
    required this.tableCounts,
    this.externalUploads = const <BackupExternalUploadResult>[],
  });

  final String fileName;
  final String primaryPath;
  final List<String> destinations;
  final int sizeBytes;
  final DateTime createdAt;
  final Map<String, int> tableCounts;

  /// Результаты отправки во внешние цели (WebDAV/S3). Пустой список, если
  /// внешние цели не настроены или сервис целей не подключён.
  final List<BackupExternalUploadResult> externalUploads;

  int get copyCount => destinations.length;

  int get externalSuccessCount =>
      externalUploads.where((upload) => upload.ok).length;

  int get externalFailureCount =>
      externalUploads.where((upload) => !upload.ok).length;
}

/// Метаданные файла резервной копии (без расшифровки содержимого).
class BackupFileInfo {
  const BackupFileInfo({
    required this.path,
    required this.fileName,
    required this.sizeBytes,
    required this.createdAt,
    required this.deviceName,
    required this.appVersion,
    required this.tableCounts,
  });

  final String path;
  final String fileName;
  final int sizeBytes;
  final DateTime createdAt;
  final String deviceName;
  final String appVersion;
  final Map<String, int> tableCounts;
}

/// Итог восстановления из резервной копии.
class BackupRestoreResult {
  const BackupRestoreResult({
    required this.tablesRestored,
    required this.rowsRestored,
    required this.createdAt,
    required this.deviceName,
  });

  final int tablesRestored;
  final int rowsRestored;
  final DateTime createdAt;
  final String deviceName;
}

/// Результат проверки (верификации) резервной копии без записи в базу.
class BackupVerifyResult {
  const BackupVerifyResult({
    required this.valid,
    required this.createdAt,
    required this.deviceName,
    required this.appVersion,
    required this.tableCounts,
    required this.totalRows,
    required this.vaultSecretsCount,
    required this.formatVersion,
  });

  final bool valid;
  final DateTime? createdAt;
  final String deviceName;
  final String appVersion;
  final Map<String, int> tableCounts;
  final int totalRows;
  final int vaultSecretsCount;
  final int formatVersion;
}

/// Статус одного из хранилищ резервных копий (правило 3-2-1).
class BackupDestinationStatus {
  const BackupDestinationStatus({
    required this.id,
    required this.title,
    required this.path,
    required this.configured,
    required this.exists,
    required this.backupCount,
    required this.latestFileName,
    required this.latestAt,
    required this.healthy,
  });

  /// Идентификатор: `primary`, `secondary` или `tertiary`.
  final String id;
  final String title;
  final String path;
  final bool configured;
  final bool exists;
  final int backupCount;
  final String? latestFileName;
  final DateTime? latestAt;
  final bool healthy;
}

/// Сводный статус хранилищ резервных копий 3-2-1.
class BackupStorageStatus {
  const BackupStorageStatus({
    required this.destinations,
    this.externalTargets = const <BackupTargetStatus>[],
  });

  final List<BackupDestinationStatus> destinations;

  /// Статусы внешних целей (WebDAV/S3) из KV-кэша, без сетевых запросов.
  final List<BackupTargetStatus> externalTargets;

  /// Правило 3-2-1 выполнено: основное и второе локальные хранилища
  /// исправны, а третья копия есть либо в локальном внешнем хранилище, либо
  /// хотя бы в одной включённой внешней цели (WebDAV/S3) с копиями.
  /// При пустом списке внешних целей поведение полностью совпадает с
  /// прежним: нужны все три исправных локальных хранилища.
  bool get isComplete {
    final primaryOk = destinations.any(
      (destination) => destination.id == 'primary' && destination.healthy,
    );
    if (!primaryOk) {
      return false;
    }
    final secondaryOk = destinations.any(
      (destination) => destination.id == 'secondary' && destination.healthy,
    );
    if (!secondaryOk) {
      return false;
    }
    final tertiaryOk = destinations.any(
      (destination) => destination.id == 'tertiary' && destination.healthy,
    );
    if (tertiaryOk) {
      return true;
    }
    return externalTargets.any(
      (target) =>
          target.enabled &&
          target.healthy &&
          (target.remoteCount > 0 || target.lastSuccessAt != null),
    );
  }

  int get configuredCount =>
      destinations.where((destination) => destination.configured).length;

  int get healthyCount =>
      destinations.where((destination) => destination.healthy).length;

  int get externalConfiguredCount => externalTargets.length;

  int get externalHealthyCount =>
      externalTargets.where((target) => target.healthy).length;

  DateTime? get latestAt {
    DateTime? latest;
    for (final destination in destinations) {
      final at = destination.latestAt;
      if (at != null && (latest == null || at.isAfter(latest))) {
        latest = at;
      }
    }
    for (final target in externalTargets) {
      for (final at in <DateTime?>[target.latestAt, target.lastSuccessAt]) {
        if (at != null && (latest == null || at.isAfter(latest))) {
          latest = at;
        }
      }
    }
    return latest;
  }
}

class BackupException implements Exception {
  const BackupException(this.message);

  final String message;

  @override
  String toString() => 'BackupException: $message';
}

class BackupService {
  BackupService({
    required AppDatabase db,
    required CryptoService crypto,
    required String deviceName,
    String appVersion = '2.0.0',
    SecretStore? secretStore,
    Future<Directory> Function()? primaryDirProvider,
    DateTime Function()? clock,
    BackupTargetUploader? targetUploader,
  }) : _db = db,
       _crypto = crypto,
       _deviceName = deviceName,
       _appVersion = appVersion,
       _secretStore = secretStore,
       _primaryDirProvider = primaryDirProvider,
       _clock = clock ?? DateTime.now,
       _targetUploader = targetUploader;

  static const String format = 'lsync-backup';
  static const int formatVersion = 1;
  static const int defaultRetentionCount = 5;

  /// Локальные для устройства KV-ключи (внешние цели, их статусы и очередь
  /// отправки), которые не попадают в снимок и не затираются восстановлением.
  static const Set<String> deviceLocalKvKeys = <String>{
    backupTargetsKvKey,
    backupTargetStatusKvKey,
    backupOutboxKvKey,
  };
  static const int _pbkdf2Iterations = 100000;
  static const String _aadText = 'lansync-backup-v1';

  /// Ключи SecretStore, содержащие мастер-ключ и обёртку Recovery Key Vault.
  /// Они входят в зашифрованный парольной фразой снимок, чтобы восстановление
  /// на новом устройстве возвращало доступ к паролям, passkeys и заметкам.
  static const List<String> vaultSecretKeys = <String>[
    'vault.master.key.v1',
    'vault.recovery.salt.v1',
    'vault.recovery.wrap.v1',
    'vault.recovery.verifier.v1',
    'vault.recovery.confirmed.v1',
  ];

  /// Таблицы, входящие в снимок (порядок важен для восстановления).
  static const List<String> backupTables = <String>[
    'app_settings',
    'sync_rules',
    'paired_devices',
    'trusted_networks',
    'ignore_patterns',
    'file_index',
    'password_entries',
    'password_histories',
    'totp_entries',
    'passkey_entries',
    'vault_notes',
    'vault_note_attachments',
    'contact_records',
    'chat_messages',
    'chat_thread_pins',
    'key_value_store',
  ];

  final AppDatabase _db;
  final CryptoService _crypto;
  final String _deviceName;
  final String _appVersion;
  final SecretStore? _secretStore;
  final Future<Directory> Function()? _primaryDirProvider;
  final DateTime Function() _clock;
  BackupTargetUploader? _targetUploader;

  /// Подключённый сервис внешних целей (WebDAV/S3), если настроен.
  BackupTargetUploader? get targetUploader => _targetUploader;

  /// Подключает (или отключает при null) сервис внешних целей. Вызывается
  /// при сборке приложения/сервисов, чтобы не создавать циклическую
  /// зависимость в конструкторах.
  void attachTargetUploader(BackupTargetUploader? uploader) {
    _targetUploader = uploader;
  }

  Future<Directory> primaryDirectory() =>
      _resolvePrimaryDirectory(create: true);

  Future<Directory> _resolvePrimaryDirectory({required bool create}) async {
    Directory dir;
    if (_primaryDirProvider != null) {
      dir = await _primaryDirProvider();
    } else {
      final support = await getApplicationSupportDirectory();
      dir = Directory(p.join(support.path, 'backups'));
    }
    if (create) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<String> secondaryDirectoryPath() async =>
      (await _db.getKv(KvKeys.backupSecondaryDir))?.trim() ?? '';

  Future<String> tertiaryDirectoryPath() async =>
      (await _db.getKv(KvKeys.backupTertiaryDir))?.trim() ?? '';

  Future<int> retentionCount() async {
    final parsed =
        int.tryParse(await _db.getKv(KvKeys.backupRetentionCount) ?? '') ??
        defaultRetentionCount;
    if (parsed < 1) {
      return 1;
    }
    if (parsed > 50) {
      return 50;
    }
    return parsed;
  }

  Future<void> configure({
    String? secondaryDir,
    String? tertiaryDir,
    int? retentionCount,
  }) async {
    if (secondaryDir != null) {
      await _db.setKv(KvKeys.backupSecondaryDir, secondaryDir.trim());
    }
    if (tertiaryDir != null) {
      await _db.setKv(KvKeys.backupTertiaryDir, tertiaryDir.trim());
    }
    if (retentionCount != null) {
      await _db.setKv(
        KvKeys.backupRetentionCount,
        '${retentionCount.clamp(1, 50)}',
      );
    }
  }

  /// Создаёт зашифрованную резервную копию и раскладывает её по всем
  /// настроенным хранилищам (основное + вторичное + внешнее).
  Future<BackupResult> createBackup({
    required String passphrase,
    bool includeSyncLogs = false,
  }) async {
    if (passphrase.trim().length < 8) {
      throw const BackupException(
        'Парольная фраза резервной копии должна быть не короче 8 символов',
      );
    }
    final now = _clock().toUtc();
    final tables = <String, List<Map<String, dynamic>>>{};
    final counts = <String, int>{};
    for (final table in backupTables) {
      final rows = await _db.customSelect('SELECT * FROM "$table"').get();
      var encoded = rows
          .map((row) => _encodeRow(Map<String, dynamic>.from(row.data)))
          .toList(growable: false);
      if (table == 'key_value_store') {
        // Настройки внешних целей, статусы и очередь — локальные для
        // устройства (секреты в SecretStore), в снимок не входят.
        encoded = encoded
            .where((row) => !deviceLocalKvKeys.contains('${row['key']}'))
            .toList(growable: false);
      }
      tables[table] = encoded;
      counts[table] = encoded.length;
    }
    final vaultSecrets = <String, String>{};
    final store = _secretStore;
    if (store != null) {
      for (final key in vaultSecretKeys) {
        try {
          final value = await store.read(key);
          if (value != null && value.isNotEmpty) {
            vaultSecrets[key] = value;
          }
        } catch (_) {}
      }
    }
    final payload = <String, dynamic>{
      'format': format,
      'version': formatVersion,
      'createdAt': now.millisecondsSinceEpoch,
      'deviceName': _deviceName,
      'appVersion': _appVersion,
      'tables': tables,
      if (vaultSecrets.isNotEmpty) 'vaultSecrets': vaultSecrets,
    };
    final raw = utf8.encode(jsonEncode(payload));
    final compressed = gzip.encode(raw);
    final salt = _crypto.randomBytes(16);
    final key = await _crypto.derivePasswordKey(
      passphrase,
      salt,
      iterations: _pbkdf2Iterations,
    );
    final encrypted = await _crypto.encryptBytes(
      compressed,
      key,
      aad: utf8.encode(_aadText),
    );
    final envelope = <String, dynamic>{
      'format': format,
      'version': formatVersion,
      'createdAt': now.millisecondsSinceEpoch,
      'deviceName': _deviceName,
      'appVersion': _appVersion,
      'salt': base64Encode(salt),
      'iterations': _pbkdf2Iterations,
      'counts': counts,
      // Контрольная сумма зашифрованных данных (SHA-256 от base64-decoded
      // ciphertext). Старые копии без поля читаются как раньше.
      'sha256': sha256.convert(encrypted).toString(),
      'data': base64Encode(encrypted),
    };
    final stamp = _timestamp(now);
    final primaryDir = await primaryDirectory();
    // Два бэкапа в одну секунду не должны перезаписывать друг друга.
    var fileName = 'lan-sync-backup-$stamp.lsyncbackup';
    var suffix = 2;
    while (await File(p.join(primaryDir.path, fileName)).exists()) {
      fileName = 'lan-sync-backup-$stamp-$suffix.lsyncbackup';
      suffix++;
    }
    final content = jsonEncode(envelope);
    final contentBytes = Uint8List.fromList(utf8.encode(content));
    final primaryPath = p.join(primaryDir.path, fileName);
    await File(primaryPath).writeAsString(content, flush: true);

    // Файлы, ожидающие отправки во внешние цели, не удаляем локальной
    // ротацией — иначе очередь не сможет их повторить.
    Set<String> keepNames = const <String>{};
    final uploader = _targetUploader;
    if (uploader != null) {
      try {
        keepNames = await uploader.pendingFileNames();
      } catch (_) {
        keepNames = const <String>{};
      }
    }

    final destinations = <String>[primaryPath];
    final seenDirs = <String>{_dirKey(primaryDir)};
    final retention = await retentionCount();
    await _pruneDirectory(
      primaryDir,
      retention,
      keepName: fileName,
      keepNames: keepNames,
    );
    final extras = <String>[
      await secondaryDirectoryPath(),
      await tertiaryDirectoryPath(),
    ];
    for (final rawDir in extras) {
      if (rawDir.isEmpty) {
        continue;
      }
      final dir = Directory(rawDir);
      final key = _dirKey(dir);
      if (!seenDirs.add(key)) {
        // Второе и внешнее хранилище должны быть разными папками.
        continue;
      }
      try {
        await dir.create(recursive: true);
        final targetPath = p.join(dir.path, fileName);
        await File(targetPath).writeAsString(content, flush: true);
        destinations.add(targetPath);
        await _pruneDirectory(
          dir,
          retention,
          keepName: fileName,
          keepNames: keepNames,
        );
      } catch (_) {
        // Недоступное внешнее хранилище не отменяет остальные копии.
      }
    }
    await _db.setKv(KvKeys.backupLastAt, '${now.millisecondsSinceEpoch}');
    try {
      await _db.addLog(
        category: 'system',
        fileName: fileName,
        direction: 'backup',
        status: 'success',
        message:
            'Создана резервная копия 3-2-1: копий ${destinations.length}, таблиц ${counts.length}, размер ${content.length} байт.',
      );
    } catch (_) {}

    // Внешние цели (WebDAV/S3): ошибки одной цели не ломают локальный бэкап
    // и не влияют на другие цели.
    var externalUploads = const <BackupExternalUploadResult>[];
    if (uploader != null) {
      try {
        externalUploads = await uploader.uploadBackup(
          fileName: fileName,
          bytes: contentBytes,
        );
      } catch (error) {
        externalUploads = const <BackupExternalUploadResult>[];
        try {
          await _db.addLog(
            category: 'system',
            fileName: fileName,
            direction: 'backup',
            status: 'error',
            message:
                'Не удалось отправить резервную копию во внешние хранилища: ${sanitizeBackupErrorText('$error')}',
          );
        } catch (_) {}
      }
    }
    return BackupResult(
      fileName: fileName,
      primaryPath: primaryPath,
      destinations: destinations,
      sizeBytes: content.length,
      createdAt: now,
      tableCounts: counts,
      externalUploads: List<BackupExternalUploadResult>.unmodifiable(
        externalUploads,
      ),
    );
  }

  /// Повторная отправка очереди во внешние цели (делегирует uploader-у).
  Future<void> flushExternalOutbox({int maxEntries = 3}) async {
    final uploader = _targetUploader;
    if (uploader == null) {
      return;
    }
    try {
      await uploader.flushOutbox(maxEntries: maxEntries);
    } catch (_) {
      // Ошибки очереди не должны ломать планировщик/запуск приложения.
    }
  }

  String _dirKey(Directory dir) {
    final absolute = p.normalize(dir.absolute.path);
    return Platform.isWindows ? absolute.toLowerCase() : absolute;
  }

  String _timestamp(DateTime time) {
    String two(int value) => value.toString().padLeft(2, '0');
    return '${time.year}${two(time.month)}${two(time.day)}-${two(time.hour)}${two(time.minute)}${two(time.second)}';
  }

  Future<void> _pruneDirectory(
    Directory dir,
    int keep, {
    String? keepName,
    Set<String> keepNames = const <String>{},
  }) async {
    try {
      final files = <File>[];
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is File &&
            entity.path.toLowerCase().endsWith('.lsyncbackup')) {
          files.add(entity);
        }
      }
      final pinned = <String>{...keepNames};
      if (keepName != null) {
        pinned.add(keepName);
      }
      int rank(String name) {
        if (name == keepName) {
          return 0;
        }
        if (pinned.contains(name)) {
          return 1;
        }
        return 2;
      }

      files.sort((a, b) {
        final aName = p.basename(a.path);
        final bName = p.basename(b.path);
        final byRank = rank(aName).compareTo(rank(bName));
        if (byRank != 0) {
          return byRank;
        }
        return bName.compareTo(aName);
      });
      for (var i = keep; i < files.length; i++) {
        final name = p.basename(files[i].path);
        if (pinned.contains(name)) {
          // Файл ещё в очереди на отправку во внешнюю цель — сохраняем.
          continue;
        }
        try {
          await files[i].delete();
        } catch (_) {}
      }
    } catch (_) {}
  }

  /// Список резервных копий в основном хранилище (новые первыми).
  Future<List<BackupFileInfo>> listBackups() async {
    final dir = await primaryDirectory();
    final result = <BackupFileInfo>[];
    try {
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File ||
            !entity.path.toLowerCase().endsWith('.lsyncbackup')) {
          continue;
        }
        try {
          final content = await entity.readAsString();
          final decoded = jsonDecode(content);
          if (decoded is! Map) {
            continue;
          }
          final metadata = _decodeMeta(Map<String, dynamic>.from(decoded));
          result.add(
            BackupFileInfo(
              path: entity.path,
              fileName: p.basename(entity.path),
              sizeBytes: await entity.length(),
              createdAt: metadata.createdAt,
              deviceName: metadata.deviceName,
              appVersion: metadata.appVersion,
              tableCounts: metadata.tableCounts,
            ),
          );
        } catch (_) {
          // Повреждённый файл пропускается.
        }
      }
    } catch (_) {}
    result.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return result;
  }

  BackupFileInfo _decodeMeta(Map<String, dynamic> envelope) {
    final createdRaw = envelope['createdAt'];
    final counts = <String, int>{};
    final rawCounts = envelope['counts'];
    if (rawCounts is Map) {
      rawCounts.forEach((key, value) {
        counts['$key'] = (value as num?)?.toInt() ?? 0;
      });
    }
    return BackupFileInfo(
      path: '',
      fileName: '',
      sizeBytes: 0,
      createdAt: createdRaw is num
          ? DateTime.fromMillisecondsSinceEpoch(createdRaw.toInt(), isUtc: true)
          : DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      deviceName: '${envelope['deviceName'] ?? ''}',
      appVersion: '${envelope['appVersion'] ?? ''}',
      tableCounts: counts,
    );
  }

  /// Проверяет резервную копию: расшифровывает её и считает содержимое,
  /// ничего не записывая в базу данных и не изменяя файл.
  Future<BackupVerifyResult> verifyBackup({
    required String filePath,
    required String passphrase,
  }) async {
    final file = File(filePath);
    if (!await file.exists()) {
      throw const BackupException('Файл резервной копии не найден');
    }
    String rawContent;
    try {
      rawContent = await file.readAsString();
    } catch (_) {
      throw const BackupException(
        'Файл резервной копии повреждён или имеет неверный формат',
      );
    }
    return verifyBackupContent(rawContent: rawContent, passphrase: passphrase);
  }

  /// Проверка резервной копии из уже прочитанного содержимого конверта
  /// (используется также для копий, скачанных из внешних целей).
  Future<BackupVerifyResult> verifyBackupContent({
    required String rawContent,
    required String passphrase,
  }) async {
    final decoded = await _decodeBackupEnvelope(rawContent, passphrase);
    final envelope = decoded.envelope;
    final payload = decoded.payload;
    final rawTables = payload['tables'];
    if (rawTables is! Map) {
      throw const BackupException('В резервной копии нет таблиц данных');
    }
    final tableCounts = <String, int>{};
    var totalRows = 0;
    for (final table in backupTables) {
      final rowsRaw = rawTables[table];
      var count = 0;
      if (rowsRaw is List) {
        for (final rawRow in rowsRaw) {
          if (rawRow is Map) {
            count++;
          }
        }
      }
      tableCounts[table] = count;
      totalRows += count;
    }
    var vaultSecretsCount = 0;
    final rawVaultSecrets = payload['vaultSecrets'];
    if (rawVaultSecrets is Map) {
      for (final value in rawVaultSecrets.values) {
        if (value is String && value.isNotEmpty) {
          vaultSecretsCount++;
        }
      }
    }
    final createdRaw = payload['createdAt'] ?? envelope['createdAt'];
    final createdAt = createdRaw is num
        ? DateTime.fromMillisecondsSinceEpoch(createdRaw.toInt(), isUtc: true)
        : null;
    final versionRaw = payload['version'] ?? envelope['version'];
    final formatVersionValue = versionRaw is num
        ? versionRaw.toInt()
        : int.tryParse('$versionRaw') ?? BackupService.formatVersion;
    return BackupVerifyResult(
      valid: true,
      createdAt: createdAt,
      deviceName: '${payload['deviceName'] ?? envelope['deviceName'] ?? ''}',
      appVersion: '${payload['appVersion'] ?? envelope['appVersion'] ?? ''}',
      tableCounts: tableCounts,
      totalRows: totalRows,
      vaultSecretsCount: vaultSecretsCount,
      formatVersion: formatVersionValue,
    );
  }

  /// Статус трёх хранилищ резервных копий (3-2-1) без создания директорий
  /// и без изменения данных.
  Future<BackupStorageStatus> storageStatus() async {
    String primaryPath = '';
    try {
      primaryPath = (await _resolvePrimaryDirectory(create: false)).path;
    } catch (_) {
      primaryPath = '';
    }
    String secondaryPath = '';
    try {
      secondaryPath = (await secondaryDirectoryPath()).trim();
    } catch (_) {
      secondaryPath = '';
    }
    String tertiaryPath = '';
    try {
      tertiaryPath = (await tertiaryDirectoryPath()).trim();
    } catch (_) {
      tertiaryPath = '';
    }
    final destinations = <BackupDestinationStatus>[
      await _scanDestination(
        id: 'primary',
        title: 'Основное хранилище',
        path: primaryPath,
        configured: primaryPath.trim().isNotEmpty,
      ),
      await _scanDestination(
        id: 'secondary',
        title: 'Второе хранилище',
        path: secondaryPath,
        configured: secondaryPath.isNotEmpty,
      ),
      await _scanDestination(
        id: 'tertiary',
        title: 'Внешнее хранилище',
        path: tertiaryPath,
        configured: tertiaryPath.isNotEmpty,
      ),
    ];
    return BackupStorageStatus(
      destinations: List<BackupDestinationStatus>.unmodifiable(destinations),
      externalTargets: await _externalTargetStatuses(),
    );
  }

  Future<List<BackupTargetStatus>> _externalTargetStatuses() async {
    final uploader = _targetUploader;
    if (uploader == null) {
      return const <BackupTargetStatus>[];
    }
    try {
      final statuses = await uploader.targetStatuses();
      return List<BackupTargetStatus>.unmodifiable(statuses);
    } catch (_) {
      return const <BackupTargetStatus>[];
    }
  }

  Future<BackupDestinationStatus> _scanDestination({
    required String id,
    required String title,
    required String path,
    required bool configured,
  }) async {
    if (!configured || path.trim().isEmpty) {
      return BackupDestinationStatus(
        id: id,
        title: title,
        path: path,
        configured: false,
        exists: false,
        backupCount: 0,
        latestFileName: null,
        latestAt: null,
        healthy: false,
      );
    }
    var exists = false;
    var backupCount = 0;
    String? latestFileName;
    DateTime? latestAt;
    try {
      final dir = Directory(path);
      exists = await dir.exists();
      if (exists) {
        final files = <_ScannedBackupFile>[];
        await for (final entity in dir.list(followLinks: false)) {
          if (entity is! File ||
              !entity.path.toLowerCase().endsWith('.lsyncbackup')) {
            continue;
          }
          try {
            final stat = await entity.stat();
            files.add(
              _ScannedBackupFile(
                name: p.basename(entity.path),
                modifiedAt: stat.modified.toUtc(),
              ),
            );
          } catch (_) {
            // Отдельный недоступный файл не ломает статус хранилища.
          }
        }
        backupCount = files.length;
        if (files.isNotEmpty) {
          files.sort((a, b) {
            final byTime = b.modifiedAt.compareTo(a.modifiedAt);
            if (byTime != 0) {
              return byTime;
            }
            return b.name.compareTo(a.name);
          });
          latestFileName = files.first.name;
          latestAt = files.first.modifiedAt;
        }
      }
    } catch (_) {
      // Ошибки чтения/доступа отражаются как неисправное хранилище.
    }
    return BackupDestinationStatus(
      id: id,
      title: title,
      path: path,
      configured: true,
      exists: exists,
      backupCount: backupCount,
      latestFileName: latestFileName,
      latestAt: latestAt,
      healthy: configured && exists && backupCount > 0,
    );
  }

  /// Общая расшифровка и разбор конверта `.lsyncbackup`.
  Future<_DecodedBackupEnvelope> _decodeBackupEnvelope(
    String rawContent,
    String passphrase,
  ) async {
    Map<String, dynamic> envelope;
    try {
      final decoded = jsonDecode(rawContent);
      if (decoded is! Map) {
        throw const FormatException('Ожидался JSON-объект');
      }
      envelope = Map<String, dynamic>.from(decoded);
    } catch (_) {
      throw const BackupException(
        'Файл резервной копии повреждён или имеет неверный формат',
      );
    }
    if (envelope['format'] != format) {
      throw const BackupException('Это не резервная копия LAN Sync');
    }
    final saltRaw = '${envelope['salt'] ?? ''}';
    final dataRaw = '${envelope['data'] ?? ''}';
    if (saltRaw.isEmpty || dataRaw.isEmpty) {
      throw const BackupException(
        'В резервной копии отсутствуют данные шифрования',
      );
    }
    Uint8List cipherBytes;
    try {
      cipherBytes = base64Decode(dataRaw);
    } catch (_) {
      throw const BackupException(
        'Файл резервной копии повреждён или имеет неверный формат',
      );
    }
    final expectedSha = envelope['sha256'];
    if (expectedSha is String && expectedSha.trim().isNotEmpty) {
      final actualSha = sha256.convert(cipherBytes).toString();
      if (actualSha != expectedSha.trim().toLowerCase()) {
        throw const BackupException(
          'Целостность резервной копии нарушена: контрольная сумма SHA-256 не совпадает',
        );
      }
    }
    final iterationsRaw = envelope['iterations'];
    final iterations = iterationsRaw is num
        ? iterationsRaw.toInt()
        : int.tryParse('${iterationsRaw ?? ''}') ?? _pbkdf2Iterations;
    if (iterations < _pbkdf2Iterations || iterations > 1000000) {
      throw const BackupException(
        'Недопустимое число итераций PBKDF2 в резервной копии',
      );
    }
    Map<String, dynamic> payload;
    try {
      final salt = base64Decode(saltRaw);
      final key = await _crypto.derivePasswordKey(
        passphrase,
        salt,
        iterations: iterations,
      );
      final compressed = await _crypto.decryptBytes(
        cipherBytes,
        key,
        aad: utf8.encode(_aadText),
      );
      final raw = gzip.decode(compressed);
      final decoded = jsonDecode(utf8.decode(raw));
      if (decoded is! Map) {
        throw const FormatException('Повреждённое содержимое');
      }
      payload = Map<String, dynamic>.from(decoded);
    } catch (_) {
      throw const BackupException(
        'Не удалось расшифровать резервную копию: неверная парольная фраза или повреждённые данные',
      );
    }
    return _DecodedBackupEnvelope(envelope: envelope, payload: payload);
  }

  /// Восстанавливает базу из файла `.lsyncbackup` (заменяет данные таблиц).
  Future<BackupRestoreResult> restoreBackup({
    required String filePath,
    required String passphrase,
  }) async {
    final file = File(filePath);
    if (!await file.exists()) {
      throw const BackupException('Файл резервной копии не найден');
    }
    String rawContent;
    try {
      rawContent = await file.readAsString();
    } catch (_) {
      throw const BackupException(
        'Файл резервной копии повреждён или имеет неверный формат',
      );
    }
    return restoreBackupContent(
      rawContent: rawContent,
      passphrase: passphrase,
      sourceLabel: p.basename(filePath),
    );
  }

  /// Восстанавливает базу из содержимого конверта `.lsyncbackup`
  /// (используется также при восстановлении из внешних целей).
  Future<BackupRestoreResult> restoreBackupContent({
    required String rawContent,
    required String passphrase,
    String? sourceLabel,
  }) async {
    final decoded = await _decodeBackupEnvelope(rawContent, passphrase);
    final payload = decoded.payload;
    final rawTables = payload['tables'];
    if (rawTables is! Map) {
      throw const BackupException('В резервной копии нет таблиц данных');
    }
    final now = _clock().toUtc();
    final preservedDeviceKv = <String, String>{};
    for (final key in deviceLocalKvKeys) {
      final existing = await _db.getKv(key);
      if (existing != null) {
        preservedDeviceKv[key] = existing;
      }
    }
    var rowsRestored = 0;
    var tablesRestored = 0;
    await _db.transaction(() async {
      for (final entry in rawTables.entries) {
        final table = '${entry.key}';
        if (!backupTables.contains(table)) {
          continue;
        }
        final rowsRaw = entry.value;
        if (rowsRaw is! List) {
          continue;
        }
        // Список допустимых колонок берём из фактической схемы БД, а не из
        // файла: это защищает от SQL-инъекции через имена колонок в
        // подготовленном резервном файле.
        final tableInfo = await _db
            .customSelect('PRAGMA table_info("$table")')
            .get();
        final allowedColumns = tableInfo
            .map((row) => '${row.data['name']}')
            .where((name) => name.isNotEmpty)
            .toSet();
        if (allowedColumns.isEmpty) {
          continue;
        }
        await _db.customStatement('DELETE FROM "$table"');
        for (final rawRow in rowsRaw) {
          if (rawRow is! Map) {
            continue;
          }
          Map<String, dynamic> decodedRow;
          try {
            decodedRow = _decodeRow(Map<String, dynamic>.from(rawRow));
          } catch (_) {
            throw BackupException(
              'Повреждённые данные в таблице «$table» резервной копии',
            );
          }
          final row = <String, dynamic>{
            for (final item in decodedRow.entries)
              if (allowedColumns.contains(item.key)) item.key: item.value,
          };
          if (row.isEmpty) {
            continue;
          }
          if (table == 'key_value_store' &&
              deviceLocalKvKeys.contains('${row['key']}')) {
            continue;
          }
          final columns = row.keys.toList(growable: false);
          final columnSql = columns.map((name) => '"$name"').join(', ');
          final placeholders = List<String>.filled(
            columns.length,
            '?',
          ).join(', ');
          await _db.customStatement(
            'INSERT OR REPLACE INTO "$table" ($columnSql) VALUES ($placeholders)',
            columns.map((name) => row[name]).toList(growable: false),
          );
          rowsRestored++;
        }
        tablesRestored++;
      }
      // Возвращаем локальные KV-ключи внешних целей, сохранённые до
      // восстановления (в снимке их нет, а DELETE выше очистил таблицу).
      for (final entry in preservedDeviceKv.entries) {
        await _db.customStatement(
          'INSERT OR REPLACE INTO "key_value_store" ("key", "value") VALUES (?, ?)',
          <Object?>[entry.key, entry.value],
        );
      }
    });
    final store = _secretStore;
    final rawVaultSecrets = payload['vaultSecrets'];
    if (store != null && rawVaultSecrets is Map) {
      for (final key in vaultSecretKeys) {
        final value = rawVaultSecrets[key];
        if (value is String && value.isNotEmpty) {
          try {
            await store.write(key, value);
          } catch (_) {}
        }
      }
    }
    await _db.setKv(KvKeys.backupLastAt, '${now.millisecondsSinceEpoch}');
    try {
      await _db.addLog(
        category: 'system',
        fileName: (sourceLabel == null || sourceLabel.isEmpty)
            ? 'backup'
            : sourceLabel,
        direction: 'backup',
        status: 'success',
        message:
            'База восстановлена из резервной копии: таблиц $tablesRestored, строк $rowsRestored.',
      );
    } catch (_) {}
    final createdRaw = payload['createdAt'];
    return BackupRestoreResult(
      tablesRestored: tablesRestored,
      rowsRestored: rowsRestored,
      createdAt: createdRaw is num
          ? DateTime.fromMillisecondsSinceEpoch(createdRaw.toInt(), isUtc: true)
          : now,
      deviceName: '${payload['deviceName'] ?? ''}',
    );
  }

  Map<String, dynamic> _encodeRow(Map<String, dynamic> row) {
    final result = <String, dynamic>{};
    row.forEach((key, value) {
      if (value is Uint8List) {
        result[key] = <String, dynamic>{'__bytes__': base64Encode(value)};
      } else {
        result[key] = value;
      }
    });
    return result;
  }

  Map<String, dynamic> _decodeRow(Map<String, dynamic> row) {
    final result = <String, dynamic>{};
    row.forEach((key, value) {
      if (value is Map && value['__bytes__'] is String) {
        result[key] = base64Decode('${value['__bytes__']}');
      } else {
        result[key] = value;
      }
    });
    return result;
  }

  /// Удаляет старую резервную копию из основного хранилища.
  Future<void> deleteBackup(String filePath) async {
    try {
      final file = File(filePath);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {}
  }
}

class _DecodedBackupEnvelope {
  const _DecodedBackupEnvelope({required this.envelope, required this.payload});

  final Map<String, dynamic> envelope;
  final Map<String, dynamic> payload;
}

class _ScannedBackupFile {
  const _ScannedBackupFile({required this.name, required this.modifiedAt});

  final String name;
  final DateTime modifiedAt;
}
