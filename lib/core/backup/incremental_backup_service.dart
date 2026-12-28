/// Инкрементальные (дельта) резервные копии LAN Sync: цепочка «полный снимок
/// + инкременты», восстановление на любую точку, ретенция, проверка
/// целостности цепочки, ротация ключа шифрования и очистка временных файлов.
///
/// Формат:
///  * манифест `lan-sync-backup-chain.json` в основном каталоге бэкапов
///    (файл, а не KV, чтобы переживать восстановление старых `.lsyncbackup`);
///  * полные точки `lan-sync-chain-full-<id>.lsyncfull` и инкременты
///    `lan-sync-chain-inc-<id>.lsyncinc` — JSON-конверты с gzip-JSON payload,
///    зашифрованным AES-256-GCM ключом эпохи цепочки (AAD привязан к
///    chainId/pointId/виду/номеру/эпохе), с SHA-256 зашифрованных данных и
///    всего файла в манифесте;
///  * ключи эпох — случайные 32 байта, в манифесте хранятся только их
///    обёртки PBKDF2-HMAC-SHA256 (>= 100 000 итераций) + AES-256-GCM (AAD с
///    chainId/эпохой). Открытый ключ на диск не пишется.
///
/// Старые полные `.lsyncbackup` и [BackupService] не изменяются: их можно
/// создавать и восстанавливать как раньше, манифест цепочки при этом не
/// затрагивается.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:path/path.dart' as p;

import '../crypto/crypto_service.dart';
import '../crypto/secret_store.dart';
import '../database/app_database.dart';
import 'backup_service.dart';

/// Вид точки цепочки инкрементальных резервных копий.
enum BackupChainPointKind {
  /// Полный снимок всех таблиц (начало сегмента цепочки).
  full,

  /// Инкремент: изменения строк относительно предыдущей точки.
  incremental,
}

/// Точка (снимок состояния) в цепочке инкрементальных резервных копий.
class BackupChainPoint {
  const BackupChainPoint({
    required this.id,
    required this.kind,
    required this.sequence,
    required this.parentId,
    required this.keyEpoch,
    required this.createdAt,
    required this.deviceName,
    required this.appVersion,
    required this.fileName,
    required this.filePath,
    required this.sizeBytes,
    required this.fileSha256,
    required this.cipherSha256,
    required this.counts,
    required this.upsertedRows,
    required this.deletedRows,
  });

  /// Уникальный идентификатор точки (16 hex-символов).
  final String id;

  /// Вид точки: полный снимок или инкремент.
  final BackupChainPointKind kind;

  /// Порядковый номер точки в цепочке (строго возрастает).
  final int sequence;

  /// Идентификатор родительской точки; `null` только у полного снимка.
  final String? parentId;

  /// Эпоха ключа цепочки, которым зашифрована точка.
  final int keyEpoch;

  /// Время создания точки (UTC).
  final DateTime createdAt;

  /// Имя устройства, создавшего точку.
  final String deviceName;

  /// Версия приложения, создавшего точку.
  final String appVersion;

  /// Имя файла точки в основном каталоге бэкапов.
  final String fileName;

  /// Абсолютный путь к файлу точки (заполняется методами сервиса).
  final String filePath;

  /// Размер файла точки в байтах.
  final int sizeBytes;

  /// SHA-256 всего файла точки (hex).
  final String fileSha256;

  /// SHA-256 зашифрованных данных конверта (hex).
  final String cipherSha256;

  /// Количество строк по таблицам после применения точки.
  final Map<String, int> counts;

  /// Сколько строк добавлено/изменено этой точкой (для полной — 0).
  final int upsertedRows;

  /// Сколько строк удалено этой точкой (для полной — 0).
  final int deletedRows;

  /// Является ли точка полным снимком.
  bool get isFull => kind == BackupChainPointKind.full;

  /// Является ли точка инкрементом.
  bool get isIncremental => kind == BackupChainPointKind.incremental;
}

/// Итог восстановления базы из точки цепочки.
class BackupChainRestoreResult {
  const BackupChainRestoreResult({
    required this.pointId,
    required this.dryRun,
    required this.tablesRestored,
    required this.rowsRestored,
    required this.appliedUpserts,
    required this.appliedDeletes,
    required this.createdAt,
    required this.deviceName,
  });

  /// Идентификатор восстановленной точки.
  final String pointId;

  /// Была ли проверка пробной (без записи в БД).
  final bool dryRun;

  /// Количество обработанных таблиц.
  final int tablesRestored;

  /// Количество восстановленных строк.
  final int rowsRestored;

  /// Сколько инкрементальных изменений (upsert) применено по пути к точке.
  final int appliedUpserts;

  /// Сколько удалений (tombstones) применено по пути к точке.
  final int appliedDeletes;

  /// Время создания точки.
  final DateTime createdAt;

  /// Имя устройства, создавшего точку.
  final String deviceName;
}

/// Отчёт о проверке целостности цепочки инкрементальных резервных копий.
class BackupChainVerifyReport {
  const BackupChainVerifyReport({
    required this.valid,
    required this.points,
    required this.brokenPointId,
    required this.error,
    required this.counts,
    required this.totalRows,
    required this.pointIds,
  });

  /// Цепочка целостна и расшифровывается указанной парольной фразой.
  final bool valid;

  /// Количество успешно проверенных точек.
  final int points;

  /// Идентификатор первой повреждённой точки (null, если ошибка не в точке).
  final String? brokenPointId;

  /// Описание ошибки (null при успешной проверке).
  final String? error;

  /// Количество строк по таблицам на последней успешно проверенной точке.
  final Map<String, int> counts;

  /// Общее количество строк на последней успешно проверенной точке.
  final int totalRows;

  /// Идентификаторы успешно проверенных точек в порядке проверки.
  final List<String> pointIds;
}

/// Итог ретенции (очистки старых точек) цепочки.
class BackupChainPruneResult {
  const BackupChainPruneResult({
    required this.keptPointIds,
    required this.removedPointIds,
    required this.freedBytes,
  });

  /// Идентификаторы оставшихся точек (в порядке возрастания номера).
  final List<String> keptPointIds;

  /// Идентификаторы удалённых точек.
  final List<String> removedPointIds;

  /// Сколько байт файлов удалось освободить.
  final int freedBytes;

  /// Количество оставшихся точек.
  int get keptCount => keptPointIds.length;

  /// Количество удалённых точек.
  int get removedCount => removedPointIds.length;
}

/// Итог ротации ключа цепочки инкрементальных резервных копий.
class BackupChainKeyRotationResult {
  const BackupChainKeyRotationResult({
    required this.previousEpoch,
    required this.newEpoch,
    required this.passphraseChanged,
  });

  /// Предыдущая активная эпоха ключа.
  final int previousEpoch;

  /// Новая активная эпоха ключа.
  final int newEpoch;

  /// Была ли задана новая парольная фраза (отличная от текущей).
  final bool passphraseChanged;
}

/// Сервис инкрементальных резервных копий с цепочкой полный+инкременты.
///
/// Работает поверх [AppDatabase] и [BackupService] (использует его основной
/// каталог, список таблиц [BackupService.backupTables], формат payload и
/// ключи Vault). Старые `.lsyncbackup` не затрагиваются.
class IncrementalBackupService {
  IncrementalBackupService({
    required AppDatabase db,
    required CryptoService crypto,
    required BackupService backupService,
    required String deviceName,
    String appVersion = '3.10.0',
    SecretStore? secretStore,
    DateTime Function()? clock,
    int maxFileBytes = defaultMaxFileBytes,
    int keyWrapIterations = defaultKeyWrapIterations,
  }) : _db = db,
       _crypto = crypto,
       _backup = backupService,
       _deviceName = deviceName,
       _appVersion = appVersion,
       _secretStore = secretStore,
       _clock = clock ?? DateTime.now,
       _maxFileBytes = maxFileBytes,
       _keyWrapIterations = keyWrapIterations {
    if (maxFileBytes <= 0) {
      throw ArgumentError.value(
        maxFileBytes,
        'maxFileBytes',
        'Лимит размера файла должен быть положительным',
      );
    }
    if (keyWrapIterations < minKeyWrapIterations ||
        keyWrapIterations > maxKeyWrapIterations) {
      throw ArgumentError.value(
        keyWrapIterations,
        'keyWrapIterations',
        'PBKDF2 должен использовать от $minKeyWrapIterations до '
            '$maxKeyWrapIterations итераций',
      );
    }
  }

  /// Имя файла манифеста цепочки в основном каталоге бэкапов.
  static const String manifestFileName = 'lan-sync-backup-chain.json';

  /// Формат манифеста цепочки.
  static const String manifestFormat = 'lsync-backup-chain';

  /// Версия формата манифеста цепочки.
  static const int manifestVersion = 1;

  /// Формат конверта полной точки цепочки.
  static const String fullEnvelopeFormat = 'lsync-chain-full';

  /// Формат конверта инкрементальной точки цепочки.
  static const String incrementalEnvelopeFormat = 'lsync-chain-inc';

  /// Минимально допустимое число итераций PBKDF2 для обёртки ключа.
  static const int minKeyWrapIterations = 100000;

  /// Число итераций PBKDF2 по умолчанию для обёртки ключа.
  static const int defaultKeyWrapIterations = 100000;

  /// Максимально допустимое число итераций PBKDF2 в манифесте.
  static const int maxKeyWrapIterations = 1000000;

  /// Лимит размера одного файла резервной копии (512 МиБ).
  static const int defaultMaxFileBytes = 512 * 1024 * 1024;

  static const String _keyWrapAadPrefix = 'lansync-backup-chain-key-v1';
  static const String _pointAadPrefix = 'lansync-backup-chain-v1';

  static const Set<String> _preservedDeviceKvKeys = <String>{
    ...BackupService.deviceLocalKvKeys,
    KvKeys.backupChainManifest,
    KvKeys.backupChainKey,
  };

  final AppDatabase _db;
  final CryptoService _crypto;
  final BackupService _backup;
  final String _deviceName;
  final String _appVersion;
  final SecretStore? _secretStore;
  final DateTime Function() _clock;
  final int _maxFileBytes;
  final int _keyWrapIterations;

  Future<Directory> _primaryDirectory() => _backup.primaryDirectory();

  // ---------------------------------------------------------------------------
  // Публичный API
  // ---------------------------------------------------------------------------

  /// Создаёт новую точку цепочки: полный снимок при отсутствии цепочки или
  /// при [forceFull] = true, иначе инкремент относительно последней точки.
  ///
  /// [passphrase] должна открывать текущий ключ цепочки (для новой цепочки —
  /// задаёт парольную фразу обёртки ключа). Возвращает созданную точку с
  /// абсолютным путём к файлу.
  Future<BackupChainPoint> createIncrementalBackup({
    required String passphrase,
    bool forceFull = false,
  }) async {
    _validatePassphrase(passphrase);
    final dir = await _primaryDirectory();
    final existing = await _loadManifest(dir);

    late _ChainManifest manifest;
    late Uint8List currentKey;
    _ChainState? previousState;
    late final bool createFull;

    if (existing == null) {
      final initialized = await _createInitializedChain(passphrase);
      manifest = initialized.manifest;
      currentKey = initialized.key;
      createFull = true;
    } else {
      manifest = existing;
      if (forceFull || manifest.points.isEmpty) {
        final key = await _tryUnwrapKey(
          chainId: manifest.chainId,
          epoch: manifest.currentKeyEpoch,
          passphrase: passphrase,
          wraps: manifest.keyWraps,
        );
        if (key == null) {
          throw const BackupException(
            'Неверная парольная фраза: не удалось расшифровать ключ цепочки '
            'резервных копий',
          );
        }
        currentKey = key;
        createFull = true;
      } else {
        final head = manifest.points.last;
        final path = _pathToPoint(manifest, head);
        final requiredEpochs = <int>{
          for (final point in path) point.keyEpoch,
          manifest.currentKeyEpoch,
        };
        final keys = await _unwrapEpochs(
          manifest: manifest,
          passphrase: passphrase,
          epochs: requiredEpochs,
        );
        currentKey = keys[manifest.currentKeyEpoch]!;
        final replay = await _replayPathWithKeys(
          dir: dir,
          manifest: manifest,
          path: path,
          keys: keys,
        );
        previousState = replay.state;
        createFull = false;
      }
    }

    final now = _clock().toUtc();
    final snapshot = await _readCurrentSnapshot();
    final pointId = _newPointId(manifest);
    final sequence = manifest.points.isEmpty
        ? 1
        : manifest.points.last.sequence + 1;
    final parentId = createFull ? null : manifest.points.last.id;
    final kind = createFull
        ? BackupChainPointKind.full
        : BackupChainPointKind.incremental;

    final Map<String, dynamic> payload;
    final Map<String, int> counts;
    var upsertedRows = 0;
    var deletedRows = 0;
    if (createFull) {
      counts = snapshot.counts;
      payload = _buildFullPayload(
        chainId: manifest.chainId,
        pointId: pointId,
        sequence: sequence,
        now: now,
        snapshot: snapshot,
        counts: counts,
      );
    } else {
      final delta = _computeDelta(previousState!, snapshot);
      counts = delta.counts;
      upsertedRows = delta.upsertedRows;
      deletedRows = delta.deletedRows;
      payload = _buildIncrementalPayload(
        chainId: manifest.chainId,
        pointId: pointId,
        sequence: sequence,
        now: now,
        delta: delta.delta,
        primaryKeys: snapshot.primaryKeys,
        counts: counts,
        vaultSecrets: snapshot.vaultSecrets,
      );
    }

    final sealed = await _sealPoint(
      chainId: manifest.chainId,
      pointId: pointId,
      kind: kind,
      sequence: sequence,
      parentId: parentId,
      keyEpoch: manifest.currentKeyEpoch,
      keyBytes: currentKey,
      payload: payload,
      counts: counts,
      upsertedRows: upsertedRows,
      deletedRows: deletedRows,
      createdAt: now,
    );

    final pointFile = File(p.join(dir.path, sealed.point.fileName));
    try {
      await _writeAtomic(pointFile, sealed.bytes);
    } catch (_) {
      throw const BackupException(
        'Не удалось записать файл точки цепочки резервных копий',
      );
    }

    manifest.points.add(sealed.point);
    manifest.updatedAtMs = now.millisecondsSinceEpoch;
    try {
      await _saveManifest(dir, manifest);
    } catch (_) {
      try {
        if (await pointFile.exists()) {
          await pointFile.delete();
        }
      } catch (_) {}
      throw const BackupException(
        'Не удалось сохранить манифест цепочки резервных копий',
      );
    }

    try {
      await _db.setKv(KvKeys.backupLastAt, '${now.millisecondsSinceEpoch}');
    } catch (_) {}
    try {
      await _db.addLog(
        category: 'system',
        fileName: sealed.point.fileName,
        direction: 'backup',
        status: 'success',
        message:
            'Создана точка цепочки резервных копий (${createFull ? 'полная' : 'инкрементальная'}): '
            'изменено строк $upsertedRows, удалено строк $deletedRows.',
      );
    } catch (_) {}

    return _withPath(sealed.point, dir);
  }

  /// Список точек цепочки (новые первыми). Пустой список, если цепочки нет.
  Future<List<BackupChainPoint>> listPoints() async {
    final dir = await _primaryDirectory();
    final manifest = await _loadManifest(dir);
    if (manifest == null) {
      return const <BackupChainPoint>[];
    }
    final points =
        manifest.points.map((point) => _withPath(point, dir)).toList()
          ..sort((a, b) => b.sequence.compareTo(a.sequence));
    return List<BackupChainPoint>.unmodifiable(points);
  }

  /// Восстанавливает базу на указанную точку [pointId].
  ///
  /// Перед записью в БД вся цепочка от полного снимка до точки проверяется и
  /// расшифровывается; при любой ошибке (неверная фраза, повреждение файла,
  /// пропажа точки) база не изменяется. При [dryRun] = true выполняется
  /// только проверка и подсчёт строк без записи в БД и SecretStore.
  Future<BackupChainRestoreResult> restorePoint({
    required String pointId,
    required String passphrase,
    bool dryRun = false,
  }) async {
    _validatePassphrase(passphrase);
    final dir = await _primaryDirectory();
    final manifest = await _loadManifest(dir);
    if (manifest == null) {
      throw const BackupException('Цепочка резервных копий не найдена');
    }
    BackupChainPoint? target;
    for (final point in manifest.points) {
      if (point.id == pointId) {
        target = point;
        break;
      }
    }
    if (target == null) {
      throw BackupException(
        'Точка цепочки резервных копий не найдена: $pointId',
      );
    }
    final path = _pathToPoint(manifest, target);
    final requiredEpochs = <int>{for (final point in path) point.keyEpoch};
    final keys = await _unwrapEpochs(
      manifest: manifest,
      passphrase: passphrase,
      epochs: requiredEpochs,
    );
    final replay = await _replayPathWithKeys(
      dir: dir,
      manifest: manifest,
      path: path,
      keys: keys,
    );
    final now = _clock().toUtc();
    return _applyStateToDatabase(
      state: replay.state,
      point: target,
      dryRun: dryRun,
      appliedUpserts: replay.upserted,
      appliedDeletes: replay.deleted,
      now: now,
    );
  }

  /// Проверяет целостность всей цепочки и доступность её данных указанной
  /// парольной фразой, ничего не записывая в базу.
  ///
  /// Возвращает отчёт: проверяются наличие и размер файлов, SHA-256 файла и
  /// конверта, привязка метаданных к манифесту, AES-GCM (AAD), gzip-JSON,
  /// связи родитель/потомок и счётчики строк.
  Future<BackupChainVerifyReport> verifyChain({
    required String passphrase,
  }) async {
    late final Directory dir;
    late final _ChainManifest manifest;
    try {
      dir = await _primaryDirectory();
      final loaded = await _loadManifest(dir);
      if (loaded == null) {
        return const BackupChainVerifyReport(
          valid: false,
          points: 0,
          brokenPointId: null,
          error: 'Манифест цепочки резервных копий не найден',
          counts: <String, int>{},
          totalRows: 0,
          pointIds: <String>[],
        );
      }
      manifest = loaded;
    } on BackupException catch (error) {
      return BackupChainVerifyReport(
        valid: false,
        points: 0,
        brokenPointId: null,
        error: error.message,
        counts: const <String, int>{},
        totalRows: 0,
        pointIds: const <String>[],
      );
    } catch (_) {
      return const BackupChainVerifyReport(
        valid: false,
        points: 0,
        brokenPointId: null,
        error: 'Не удалось прочитать манифест цепочки резервных копий',
        counts: <String, int>{},
        totalRows: 0,
        pointIds: <String>[],
      );
    }

    final points = List<BackupChainPoint>.from(manifest.points)
      ..sort((a, b) => a.sequence.compareTo(b.sequence));
    if (points.isEmpty) {
      return const BackupChainVerifyReport(
        valid: true,
        points: 0,
        brokenPointId: null,
        error: null,
        counts: <String, int>{},
        totalRows: 0,
        pointIds: <String>[],
      );
    }

    final epochKeys = <int, Uint8List?>{};
    final checkedIds = <String>[];
    _ChainState? currentState;
    String? segmentHeadId;
    int? previousSequence;

    for (final point in points) {
      try {
        if (previousSequence != null && point.sequence <= previousSequence) {
          throw BackupException('Нарушен порядок точек цепочки: ${point.id}');
        }
        previousSequence = point.sequence;

        Uint8List? key;
        if (epochKeys.containsKey(point.keyEpoch)) {
          key = epochKeys[point.keyEpoch];
        } else {
          key = await _tryUnwrapKey(
            chainId: manifest.chainId,
            epoch: point.keyEpoch,
            passphrase: passphrase,
            wraps: manifest.keyWraps,
          );
          epochKeys[point.keyEpoch] = key;
        }
        if (key == null) {
          throw const BackupException(
            'Не удалось расшифровать ключ цепочки резервных копий: неверная '
            'парольная фраза или повреждённый манифест',
          );
        }

        final decoded = await _decodePointFile(
          dir: dir,
          manifest: manifest,
          point: point,
          keyBytes: key,
        );
        if (point.kind == BackupChainPointKind.full) {
          if (point.parentId != null) {
            throw BackupException(
              'Полная точка ${point.id} не может иметь родителя',
            );
          }
          final state = await _stateFromFullPayload(decoded.payload);
          _verifyPayloadCounts(state, decoded.payload, point.id);
          currentState = state;
          segmentHeadId = point.id;
        } else {
          final state = currentState;
          if (state == null) {
            throw BackupException(
              'Инкрементальная точка ${point.id} не имеет полного предка',
            );
          }
          if (point.parentId != segmentHeadId) {
            throw BackupException('Нарушена связь точек цепочки: ${point.id}');
          }
          _applyIncrementPayload(state, decoded.payload);
          _verifyPayloadCounts(state, decoded.payload, point.id);
          segmentHeadId = point.id;
        }
        checkedIds.add(point.id);
      } on BackupException catch (error) {
        return BackupChainVerifyReport(
          valid: false,
          points: checkedIds.length,
          brokenPointId: point.id,
          error: error.message,
          counts: currentState?.counts() ?? const <String, int>{},
          totalRows: currentState?.totalRows ?? 0,
          pointIds: List<String>.unmodifiable(checkedIds),
        );
      } catch (_) {
        return BackupChainVerifyReport(
          valid: false,
          points: checkedIds.length,
          brokenPointId: point.id,
          error: 'Повреждена точка цепочки резервных копий ${point.id}',
          counts: currentState?.counts() ?? const <String, int>{},
          totalRows: currentState?.totalRows ?? 0,
          pointIds: List<String>.unmodifiable(checkedIds),
        );
      }
    }

    return BackupChainVerifyReport(
      valid: true,
      points: checkedIds.length,
      brokenPointId: null,
      error: null,
      counts: currentState?.counts() ?? const <String, int>{},
      totalRows: currentState?.totalRows ?? 0,
      pointIds: List<String>.unmodifiable(checkedIds),
    );
  }

  /// Ротирует ключ цепочки: создаёт новую эпоху и оборачивает её ключ
  /// парольной фразой [newPassphrase] (или текущей [passphrase], если новая не
  /// задана).
  ///
  /// При смене фразы все существующие ключи эпох дополнительно перепаковываются
  /// под новую фразу, а старые обёртки сохраняются: старые точки остаются
  /// восстановимы как новой, так и старой фразой; новые точки требуют новую
  /// фразу. Старые точки не перешифровываются.
  Future<BackupChainKeyRotationResult> rotateChainKey({
    required String passphrase,
    String? newPassphrase,
  }) async {
    _validatePassphrase(passphrase);
    if (newPassphrase != null) {
      _validatePassphrase(newPassphrase);
    }
    final targetPassphrase = newPassphrase ?? passphrase;
    final dir = await _primaryDirectory();
    final manifest = await _loadManifest(dir);
    if (manifest == null) {
      throw const BackupException(
        'Цепочка резервных копий не найдена — сначала создайте полную '
        'резервную копию',
      );
    }
    final epochs = <int>{
      for (final wrap in manifest.keyWraps) wrap.epoch,
      manifest.currentKeyEpoch,
    };
    final keys = await _unwrapEpochs(
      manifest: manifest,
      passphrase: passphrase,
      epochs: epochs,
    );
    if (newPassphrase != null) {
      for (final epoch in epochs) {
        final key = keys[epoch]!;
        final existing = await _tryUnwrapKey(
          chainId: manifest.chainId,
          epoch: epoch,
          passphrase: targetPassphrase,
          wraps: manifest.keyWraps,
        );
        if (existing == null || !_bytesEqual(existing, key)) {
          manifest.keyWraps.add(
            await _wrapChainKey(
              chainId: manifest.chainId,
              epoch: epoch,
              keyBytes: key,
              passphrase: targetPassphrase,
            ),
          );
        }
      }
    }
    final previousEpoch = manifest.currentKeyEpoch;
    final newEpoch = epochs.reduce((a, b) => a > b ? a : b) + 1;
    final newKey = _crypto.randomBytes(32);
    manifest.keyWraps.add(
      await _wrapChainKey(
        chainId: manifest.chainId,
        epoch: newEpoch,
        keyBytes: newKey,
        passphrase: targetPassphrase,
      ),
    );
    manifest.currentKeyEpoch = newEpoch;
    manifest.updatedAtMs = _clock().toUtc().millisecondsSinceEpoch;
    try {
      await _saveManifest(dir, manifest);
    } catch (_) {
      throw const BackupException(
        'Не удалось сохранить манифест после ротации ключа цепочки',
      );
    }
    return BackupChainKeyRotationResult(
      previousEpoch: previousEpoch,
      newEpoch: newEpoch,
      passphraseChanged: newPassphrase != null && newPassphrase != passphrase,
    );
  }

  /// Удаляет старые точки по ретенции [keep] (сколько последних точек нужно
  /// сохранить, минимум 1).
  ///
  /// Родительские точки, от которых зависят оставшиеся инкременты, не
  /// удаляются: в пределах сегмента сохраняется цепочка от полного снимка.
  /// Старые сегменты (полный снимок + его инкременты) удаляются целиком.
  /// Файлы точек удаляются только после успешного удаления каждого файла;
  /// при ошибке удаления более старые точки сохраняются, чтобы не порвать
  /// цепочку.
  Future<BackupChainPruneResult> pruneChain({int keep = 5}) async {
    final dir = await _primaryDirectory();
    final manifest = await _loadManifest(dir);
    if (manifest == null) {
      throw const BackupException('Цепочка резервных копий не найдена');
    }
    final effectiveKeep = keep < 1 ? 1 : (keep > 1000 ? 1000 : keep);
    final sortedDesc = List<BackupChainPoint>.from(manifest.points)
      ..sort((a, b) => b.sequence.compareTo(a.sequence));
    final byId = <String, BackupChainPoint>{
      for (final point in manifest.points) point.id: point,
    };
    final keepIds = <String>{};
    final queue = <BackupChainPoint>[...sortedDesc.take(effectiveKeep)];
    while (queue.isNotEmpty) {
      final point = queue.removeLast();
      if (!keepIds.add(point.id)) {
        continue;
      }
      final parentId = point.parentId;
      if (parentId != null) {
        final parent = byId[parentId];
        if (parent == null) {
          throw BackupException(
            'Цепочка резервных копий повреждена: у точки ${point.id} не '
            'найден родитель $parentId',
          );
        }
        if (!keepIds.contains(parent.id)) {
          queue.add(parent);
        }
      } else if (point.kind != BackupChainPointKind.full) {
        throw BackupException(
          'Цепочка резервных копий повреждена: инкремент ${point.id} без '
          'полного снимка',
        );
      }
    }
    for (final point in manifest.points) {
      if (keepIds.contains(point.id) &&
          point.parentId != null &&
          !keepIds.contains(point.parentId)) {
        throw const BackupException(
          'Ретенция не может удалить родительскую точку, от которой зависит '
          'инкремент',
        );
      }
    }

    final sortedAsc = List<BackupChainPoint>.from(manifest.points)
      ..sort((a, b) => a.sequence.compareTo(b.sequence));
    final candidatesDesc = sortedAsc.reversed
        .where((point) => !keepIds.contains(point.id))
        .toList(growable: false);
    final actuallyRemoved = <String>{};
    var freedBytes = 0;
    var stopped = false;
    for (final point in candidatesDesc) {
      if (stopped) {
        break;
      }
      final file = File(_pointFilePath(dir, point));
      try {
        if (await file.exists()) {
          await file.delete();
        }
        actuallyRemoved.add(point.id);
        freedBytes += point.sizeBytes;
      } catch (_) {
        // Не удалось удалить файл — оставляем эту и все более старые точки,
        // чтобы не нарушить цепочку.
        stopped = true;
      }
    }

    final remaining = manifest.points
        .where((point) => !actuallyRemoved.contains(point.id))
        .toList(growable: false);
    if (actuallyRemoved.isNotEmpty) {
      manifest.points
        ..clear()
        ..addAll(remaining);
      manifest.updatedAtMs = _clock().toUtc().millisecondsSinceEpoch;
      final usedEpochs = <int>{
        for (final point in manifest.points) point.keyEpoch,
        manifest.currentKeyEpoch,
      };
      manifest.keyWraps.removeWhere((wrap) => !usedEpochs.contains(wrap.epoch));
      try {
        await _saveManifest(dir, manifest);
      } catch (_) {
        throw const BackupException(
          'Не удалось сохранить манифест после очистки старых точек',
        );
      }
    }

    return BackupChainPruneResult(
      keptPointIds: List<String>.unmodifiable(
        remaining.map((point) => point.id),
      ),
      removedPointIds: List<String>.unmodifiable(
        sortedDesc
            .where((point) => actuallyRemoved.contains(point.id))
            .map((point) => point.id),
      ),
      freedBytes: freedBytes,
    );
  }

  /// Удаляет оставшиеся временные файлы `.part` цепочки и манифеста в
  /// основном каталоге бэкапов. Возвращает количество удалённых файлов.
  Future<int> cleanupTempFiles() async {
    final dir = await _primaryDirectory();
    var removed = 0;
    try {
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File) {
          continue;
        }
        final name = p.basename(entity.path);
        final isChainPart =
            name.startsWith('lan-sync-chain-') && name.endsWith('.part');
        final isManifestPart =
            name == '$manifestFileName.part' || name == '$manifestFileName.tmp';
        if (!isChainPart && !isManifestPart) {
          continue;
        }
        try {
          await entity.delete();
          removed++;
        } catch (_) {}
      }
    } catch (_) {}
    return removed;
  }

  // ---------------------------------------------------------------------------
  // Манифест и ключи
  // ---------------------------------------------------------------------------

  Future<_InitializedChain> _createInitializedChain(String passphrase) async {
    final chainId = _crypto.randomHex(16);
    final key = _crypto.randomBytes(32);
    final wrap = await _wrapChainKey(
      chainId: chainId,
      epoch: 1,
      keyBytes: key,
      passphrase: passphrase,
    );
    final nowMs = _clock().toUtc().millisecondsSinceEpoch;
    final manifest = _ChainManifest(
      chainId: chainId,
      createdAtMs: nowMs,
      updatedAtMs: nowMs,
      currentKeyEpoch: 1,
      keyWraps: <_KeyWrap>[wrap],
      points: <BackupChainPoint>[],
    );
    return _InitializedChain(manifest: manifest, key: key);
  }

  Future<_KeyWrap> _wrapChainKey({
    required String chainId,
    required int epoch,
    required List<int> keyBytes,
    required String passphrase,
  }) async {
    final salt = _crypto.randomBytes(16);
    final kek = await _crypto.derivePasswordKey(
      passphrase,
      salt,
      iterations: _keyWrapIterations,
    );
    final wrapped = await _crypto.encryptBytes(
      keyBytes,
      kek,
      aad: utf8.encode('$_keyWrapAadPrefix|$chainId|$epoch'),
    );
    return _KeyWrap(
      epoch: epoch,
      saltBase64: base64Encode(salt),
      iterations: _keyWrapIterations,
      wrappedBase64: base64Encode(wrapped),
      createdAtMs: _clock().toUtc().millisecondsSinceEpoch,
    );
  }

  Future<Uint8List?> _tryUnwrapKey({
    required String chainId,
    required int epoch,
    required String passphrase,
    required List<_KeyWrap> wraps,
  }) async {
    // Сначала проверяем более поздние обёртки: после ротации актуальная
    // фраза обычно добавлена последней.
    for (final wrap in wraps.reversed) {
      if (wrap.epoch != epoch) {
        continue;
      }
      try {
        final salt = base64Decode(wrap.saltBase64);
        final wrapped = base64Decode(wrap.wrappedBase64);
        final kek = await _crypto.derivePasswordKey(
          passphrase,
          salt,
          iterations: wrap.iterations,
        );
        final clear = await _crypto.decryptBytes(
          wrapped,
          kek,
          aad: utf8.encode('$_keyWrapAadPrefix|$chainId|$epoch'),
        );
        if (clear.length == 32) {
          return Uint8List.fromList(clear);
        }
      } catch (_) {
        // Обёртка не подходит (другая фраза/соль) — пробуем следующую.
      }
    }
    return null;
  }

  Future<Map<int, Uint8List>> _unwrapEpochs({
    required _ChainManifest manifest,
    required String passphrase,
    required Set<int> epochs,
  }) async {
    final result = <int, Uint8List>{};
    for (final epoch in epochs) {
      final key = await _tryUnwrapKey(
        chainId: manifest.chainId,
        epoch: epoch,
        passphrase: passphrase,
        wraps: manifest.keyWraps,
      );
      if (key == null) {
        throw const BackupException(
          'Не удалось расшифровать ключ цепочки резервных копий: неверная '
          'парольная фраза или повреждённый манифест',
        );
      }
      result[epoch] = key;
    }
    return result;
  }

  Future<_ChainManifest?> _loadManifest(Directory dir) async {
    final file = File(p.join(dir.path, manifestFileName));
    if (!await file.exists()) {
      return null;
    }
    Map<String, dynamic> decoded;
    try {
      final raw = await file.readAsString();
      final parsed = jsonDecode(raw);
      if (parsed is! Map) {
        throw const FormatException('Ожидался JSON-объект');
      }
      decoded = Map<String, dynamic>.from(parsed);
    } on BackupException {
      rethrow;
    } catch (_) {
      throw const BackupException(
        'Манифест цепочки резервных копий повреждён или имеет неверный формат',
      );
    }
    try {
      return _ChainManifest.fromJson(decoded);
    } on BackupException {
      rethrow;
    } catch (_) {
      throw const BackupException(
        'Манифест цепочки резервных копий повреждён или имеет неверный формат',
      );
    }
  }

  Future<void> _saveManifest(Directory dir, _ChainManifest manifest) async {
    final file = File(p.join(dir.path, manifestFileName));
    final bytes = Uint8List.fromList(
      utf8.encode(jsonEncode(manifest.toJson())),
    );
    await _writeAtomic(file, bytes);
  }

  Future<void> _writeAtomic(File target, List<int> bytes) async {
    final part = File('${target.path}.part');
    try {
      await part.writeAsBytes(bytes, flush: true);
      if (await target.exists()) {
        await target.delete();
      }
      await part.rename(target.path);
    } catch (_) {
      try {
        if (await part.exists()) {
          await part.delete();
        }
      } catch (_) {}
      rethrow;
    }
  }

  // ---------------------------------------------------------------------------
  // Чтение/применение снимков и инкрементов
  // ---------------------------------------------------------------------------

  Future<_CurrentSnapshot> _readCurrentSnapshot() async {
    final tables = <String, List<Map<String, dynamic>>>{};
    final primaryKeys = <String, List<String>>{};
    for (final table in BackupService.backupTables) {
      primaryKeys[table] = await _pkColumnsForTable(table);
      final rows = await _db.customSelect('SELECT * FROM "$table"').get();
      final encodedRows = <Map<String, dynamic>>[];
      for (final row in rows) {
        final encoded = _encodeRow(Map<String, dynamic>.from(row.data));
        if (table == 'key_value_store' && _isDeviceLocalKvRow(encoded)) {
          continue;
        }
        encodedRows.add(encoded);
      }
      tables[table] = encodedRows;
    }
    final vaultSecrets = <String, String>{};
    final store = _secretStore;
    if (store != null) {
      for (final key in BackupService.vaultSecretKeys) {
        try {
          final value = await store.read(key);
          if (value != null && value.isNotEmpty) {
            vaultSecrets[key] = value;
          }
        } catch (_) {}
      }
    }
    return _CurrentSnapshot(
      tables: tables,
      primaryKeys: primaryKeys,
      vaultSecrets: vaultSecrets,
    );
  }

  Future<List<String>> _pkColumnsForTable(String table) async {
    final info = await _db.customSelect('PRAGMA table_info("$table")').get();
    final pkRows = <MapEntry<int, String>>[];
    for (final row in info) {
      final pkOrder = (row.data['pk'] as num?)?.toInt() ?? 0;
      final name = '${row.data['name'] ?? ''}';
      if (pkOrder > 0 && name.isNotEmpty) {
        pkRows.add(MapEntry<int, String>(pkOrder, name));
      }
    }
    pkRows.sort((a, b) => a.key.compareTo(b.key));
    return pkRows.map((entry) => entry.value).toList(growable: false);
  }

  Future<Map<String, List<String>>> _primaryKeysFromPayload(
    Map<String, dynamic> payload,
  ) async {
    final raw = payload['primaryKeys'];
    final result = <String, List<String>>{};
    for (final table in BackupService.backupTables) {
      final value = raw is Map ? raw[table] : null;
      if (value is List) {
        final columns = <String>[];
        for (final item in value) {
          if (item is! String || item.isEmpty) {
            throw const BackupException(
              'Повреждены первичные ключи в резервной копии',
            );
          }
          columns.add(item);
        }
        result[table] = columns;
      } else {
        result[table] = await _pkColumnsForTable(table);
      }
    }
    return result;
  }

  Future<_ChainState> _stateFromFullPayload(
    Map<String, dynamic> payload,
  ) async {
    if (payload['format'] != BackupService.format) {
      throw const BackupException('Полный снимок имеет неверный формат');
    }
    final rawTables = payload['tables'];
    if (rawTables is! Map) {
      throw const BackupException('В полном снимке отсутствуют таблицы данных');
    }
    final primaryKeys = await _primaryKeysFromPayload(payload);
    final tables = <String, Map<String, Map<String, dynamic>>>{};
    for (final table in BackupService.backupTables) {
      final target = <String, Map<String, dynamic>>{};
      final rawRows = rawTables[table];
      if (rawRows != null && rawRows is! List) {
        throw BackupException(
          'Повреждены данные таблицы «$table» в полном снимке',
        );
      }
      if (rawRows is List) {
        final pk = primaryKeys[table] ?? const <String>[];
        for (final rawRow in rawRows) {
          if (rawRow is! Map) {
            throw BackupException(
              'Повреждены данные таблицы «$table» в полном снимке',
            );
          }
          final encoded = Map<String, dynamic>.from(rawRow);
          if (table == 'key_value_store' && _isDeviceLocalKvRow(encoded)) {
            continue;
          }
          final key = _rowKey(encoded, pk);
          if (target.containsKey(key)) {
            throw BackupException(
              'Дублирующийся первичный ключ в таблице «$table» полного снимка',
            );
          }
          target[key] = encoded;
        }
      }
      tables[table] = target;
    }
    return _ChainState(
      tables: tables,
      primaryKeys: primaryKeys,
      vaultSecrets: _parseVaultSecrets(payload),
    );
  }

  _AppliedDelta _applyIncrementPayload(
    _ChainState state,
    Map<String, dynamic> payload,
  ) {
    if (payload['format'] != incrementalEnvelopeFormat) {
      throw const BackupException('Инкремент имеет неверный формат');
    }
    final rawDelta = payload['delta'];
    if (rawDelta is! Map) {
      throw const BackupException('В инкременте отсутствуют изменения таблиц');
    }
    final rawPrimaryKeys = payload['primaryKeys'];
    var upserted = 0;
    var deleted = 0;
    for (final entry in rawDelta.entries) {
      final table = '${entry.key}';
      if (!BackupService.backupTables.contains(table)) {
        throw BackupException(
          'Инкремент содержит неизвестную таблицу «$table»',
        );
      }
      final rawTableDelta = entry.value;
      if (rawTableDelta is! Map) {
        throw BackupException(
          'Повреждены изменения таблицы «$table» в инкременте',
        );
      }
      var pkColumns = state.primaryKeys[table] ?? const <String>[];
      final rawPk = rawPrimaryKeys is Map ? rawPrimaryKeys[table] : null;
      if (rawPk is List) {
        final columns = <String>[];
        for (final item in rawPk) {
          if (item is! String || item.isEmpty) {
            throw const BackupException(
              'Повреждены первичные ключи в инкременте',
            );
          }
          columns.add(item);
        }
        pkColumns = columns;
        state.primaryKeys[table] = columns;
      }
      final rows = state.tables.putIfAbsent(
        table,
        () => <String, Map<String, dynamic>>{},
      );
      final rawDeletes = rawTableDelta['deletes'];
      if (rawDeletes != null && rawDeletes is! List) {
        throw BackupException(
          'Повреждены удаления таблицы «$table» в инкременте',
        );
      }
      if (rawDeletes is List) {
        for (final rawTombstone in rawDeletes) {
          if (rawTombstone is! Map) {
            throw BackupException(
              'Повреждены удаления таблицы «$table» в инкременте',
            );
          }
          final tombstone = Map<String, dynamic>.from(rawTombstone);
          rows.remove(_rowKeyFromTombstone(tombstone, pkColumns));
          deleted++;
        }
      }
      final rawUpserts = rawTableDelta['upserts'];
      if (rawUpserts != null && rawUpserts is! List) {
        throw BackupException(
          'Повреждены изменения таблицы «$table» в инкременте',
        );
      }
      if (rawUpserts is List) {
        for (final rawRow in rawUpserts) {
          if (rawRow is! Map) {
            throw BackupException(
              'Повреждены изменения таблицы «$table» в инкременте',
            );
          }
          final encoded = Map<String, dynamic>.from(rawRow);
          if (table == 'key_value_store' && _isDeviceLocalKvRow(encoded)) {
            continue;
          }
          rows[_rowKey(encoded, pkColumns)] = encoded;
          upserted++;
        }
      }
    }
    if (payload.containsKey('vaultSecrets')) {
      state.vaultSecrets = _parseVaultSecrets(payload);
    }
    return _AppliedDelta(upserted: upserted, deleted: deleted);
  }

  Map<String, String> _parseVaultSecrets(Map<String, dynamic> payload) {
    final raw = payload['vaultSecrets'];
    final result = <String, String>{};
    if (raw is Map) {
      for (final key in BackupService.vaultSecretKeys) {
        final value = raw[key];
        if (value is String && value.isNotEmpty) {
          result[key] = value;
        }
      }
    }
    return result;
  }

  void _verifyPayloadCounts(
    _ChainState state,
    Map<String, dynamic> payload,
    String pointId,
  ) {
    final raw = payload['counts'];
    if (raw is! Map) {
      throw BackupException('В точке $pointId отсутствуют счётчики строк');
    }
    final actual = state.counts();
    for (final table in BackupService.backupTables) {
      final expected = (raw[table] as num?)?.toInt() ?? 0;
      if (expected != (actual[table] ?? 0)) {
        throw BackupException(
          'Счётчики строк таблицы «$table» в точке $pointId не совпадают',
        );
      }
    }
  }

  Future<_ReplayResult> _replayPathWithKeys({
    required Directory dir,
    required _ChainManifest manifest,
    required List<BackupChainPoint> path,
    required Map<int, Uint8List> keys,
  }) async {
    _ChainState? state;
    var upserted = 0;
    var deleted = 0;
    for (var index = 0; index < path.length; index++) {
      final point = path[index];
      final key = keys[point.keyEpoch];
      if (key == null) {
        throw const BackupException(
          'Не удалось расшифровать ключ цепочки резервных копий',
        );
      }
      final decoded = await _decodePointFile(
        dir: dir,
        manifest: manifest,
        point: point,
        keyBytes: key,
      );
      if (point.kind == BackupChainPointKind.full) {
        if (index != 0) {
          throw const BackupException(
            'Цепочка резервных копий содержит лишний полный снимок',
          );
        }
        final fullState = await _stateFromFullPayload(decoded.payload);
        _verifyPayloadCounts(fullState, decoded.payload, point.id);
        state = fullState;
      } else {
        final current = state;
        if (current == null) {
          throw const BackupException(
            'Инкремент не имеет полного снимка в начале цепочки',
          );
        }
        if (point.parentId != path[index - 1].id) {
          throw BackupException('Нарушена связь точек цепочки: ${point.id}');
        }
        final applied = _applyIncrementPayload(current, decoded.payload);
        _verifyPayloadCounts(current, decoded.payload, point.id);
        upserted += applied.upserted;
        deleted += applied.deleted;
      }
    }
    final finalState = state;
    if (finalState == null) {
      throw const BackupException('Цепочка резервных копий пуста');
    }
    return _ReplayResult(
      state: finalState,
      upserted: upserted,
      deleted: deleted,
    );
  }

  Future<_DecodedPointPayload> _decodePointFile({
    required Directory dir,
    required _ChainManifest manifest,
    required BackupChainPoint point,
    required List<int> keyBytes,
  }) async {
    final file = File(_pointFilePath(dir, point));
    if (!await file.exists()) {
      throw BackupException(
        'Файл точки ${point.id} не найден: ${point.fileName}',
      );
    }
    final int length;
    try {
      length = await file.length();
    } catch (_) {
      throw BackupException('Не удалось прочитать файл точки ${point.id}');
    }
    if (length > _maxFileBytes) {
      throw BackupException(
        'Файл точки ${point.id} превышает допустимый размер',
      );
    }
    if (length != point.sizeBytes) {
      throw BackupException(
        'Размер файла точки ${point.id} не совпадает с манифестом',
      );
    }
    Uint8List fileBytes;
    try {
      fileBytes = await file.readAsBytes();
    } catch (_) {
      throw BackupException('Не удалось прочитать файл точки ${point.id}');
    }
    final actualFileSha = crypto.sha256.convert(fileBytes).toString();
    if (actualFileSha.toLowerCase() != point.fileSha256.toLowerCase()) {
      throw BackupException(
        'Контрольная сумма файла точки ${point.id} не совпадает',
      );
    }

    Map<String, dynamic> envelope;
    try {
      final decoded = jsonDecode(utf8.decode(fileBytes));
      if (decoded is! Map) {
        throw const FormatException('Ожидался JSON-объект');
      }
      envelope = Map<String, dynamic>.from(decoded);
    } catch (_) {
      throw BackupException(
        'Файл точки ${point.id} повреждён или имеет неверный формат',
      );
    }
    final kindName = point.kind == BackupChainPointKind.full
        ? 'full'
        : 'incremental';
    final expectedFormat = point.kind == BackupChainPointKind.full
        ? fullEnvelopeFormat
        : incrementalEnvelopeFormat;
    final createdRaw = envelope['createdAt'];
    if (envelope['format'] != expectedFormat ||
        envelope['version'] != 1 ||
        envelope['kind'] != kindName ||
        envelope['chainId'] != manifest.chainId ||
        envelope['pointId'] != point.id ||
        envelope['sequence'] != point.sequence ||
        envelope['parentId'] != point.parentId ||
        envelope['keyEpoch'] != point.keyEpoch ||
        envelope['deviceName'] != point.deviceName ||
        envelope['appVersion'] != point.appVersion ||
        createdRaw is! num ||
        createdRaw.toInt() != point.createdAt.millisecondsSinceEpoch) {
      throw BackupException(
        'Метаданные конверта точки ${point.id} не соответствуют манифесту',
      );
    }
    if (!_intMapEquals(envelope['counts'], point.counts) ||
        (envelope['upsertedRows'] as num?)?.toInt() != point.upsertedRows ||
        (envelope['deletedRows'] as num?)?.toInt() != point.deletedRows) {
      throw BackupException(
        'Счётчики конверта точки ${point.id} не соответствуют манифесту',
      );
    }
    final dataRaw = envelope['data'];
    final shaRaw = envelope['sha256'];
    if (dataRaw is! String ||
        dataRaw.isEmpty ||
        shaRaw is! String ||
        shaRaw.isEmpty) {
      throw BackupException(
        'В конверте точки ${point.id} отсутствуют данные шифрования',
      );
    }
    Uint8List cipher;
    try {
      cipher = base64Decode(dataRaw);
    } catch (_) {
      throw BackupException('Файл точки ${point.id} повреждён');
    }
    final actualCipherSha = crypto.sha256.convert(cipher).toString();
    if (actualCipherSha.toLowerCase() != shaRaw.trim().toLowerCase() ||
        actualCipherSha.toLowerCase() != point.cipherSha256.toLowerCase()) {
      throw BackupException(
        'Контрольная сумма конверта точки ${point.id} не совпадает',
      );
    }
    Uint8List decrypted;
    try {
      final aad = utf8.encode(
        _pointAad(
          manifest.chainId,
          point.id,
          kindName,
          point.sequence,
          point.keyEpoch,
        ),
      );
      decrypted = await _crypto.decryptBytes(cipher, keyBytes, aad: aad);
    } catch (_) {
      throw BackupException(
        'Не удалось расшифровать данные точки ${point.id}: неверный ключ или '
        'повреждённые данные',
      );
    }
    Map<String, dynamic> payload;
    try {
      final decoded = jsonDecode(utf8.decode(gzip.decode(decrypted)));
      if (decoded is! Map) {
        throw const FormatException('Ожидался JSON-объект');
      }
      payload = Map<String, dynamic>.from(decoded);
    } catch (_) {
      throw BackupException('Повреждённые данные точки ${point.id}');
    }
    if (payload['chainId'] != manifest.chainId ||
        payload['pointId'] != point.id ||
        payload['sequence'] != point.sequence ||
        payload['kind'] != kindName) {
      throw BackupException(
        'Содержимое точки ${point.id} не соответствует метаданным',
      );
    }
    return _DecodedPointPayload(envelope: envelope, payload: payload);
  }

  Future<BackupChainRestoreResult> _applyStateToDatabase({
    required _ChainState state,
    required BackupChainPoint point,
    required bool dryRun,
    required int appliedUpserts,
    required int appliedDeletes,
    required DateTime now,
  }) async {
    final preparedTables = <_PreparedTable>[];
    var rowsCount = 0;
    for (final table in BackupService.backupTables) {
      final rowsMap = state.tables[table];
      if (rowsMap == null) {
        continue;
      }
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
      final preparedRows = <Map<String, dynamic>>[];
      for (final encodedRow in rowsMap.values) {
        Map<String, dynamic> decoded;
        try {
          decoded = _decodeRow(encodedRow);
        } catch (_) {
          throw BackupException(
            'Повреждённые данные в таблице «$table» точки ${point.id}',
          );
        }
        final row = <String, dynamic>{
          for (final entry in decoded.entries)
            if (allowedColumns.contains(entry.key)) entry.key: entry.value,
        };
        if (row.isEmpty) {
          continue;
        }
        if (table == 'key_value_store' && _isDeviceLocalKvRow(row)) {
          continue;
        }
        preparedRows.add(row);
      }
      preparedTables.add(_PreparedTable(table: table, rows: preparedRows));
      rowsCount += preparedRows.length;
    }

    if (!dryRun) {
      final preservedDeviceKv = <String, String>{};
      for (final key in _preservedDeviceKvKeys) {
        final existing = await _db.getKv(key);
        if (existing != null) {
          preservedDeviceKv[key] = existing;
        }
      }
      await _db.transaction(() async {
        for (final prepared in preparedTables) {
          final table = prepared.table;
          await _db.customStatement('DELETE FROM "$table"');
          for (final row in prepared.rows) {
            final columns = row.keys.toList(growable: false);
            final columnSql = columns.map((name) => '"$name"').join(', ');
            final placeholders = List<String>.filled(
              columns.length,
              '?',
            ).join(', ');
            await _db.customStatement(
              'INSERT OR REPLACE INTO "$table" ($columnSql) VALUES '
              '($placeholders)',
              columns.map((name) => row[name]).toList(growable: false),
            );
          }
        }
        for (final entry in preservedDeviceKv.entries) {
          await _db.customStatement(
            'INSERT OR REPLACE INTO "key_value_store" ("key", "value") '
            'VALUES (?, ?)',
            <Object?>[entry.key, entry.value],
          );
        }
      });
      final store = _secretStore;
      if (store != null) {
        for (final key in BackupService.vaultSecretKeys) {
          final value = state.vaultSecrets[key];
          if (value != null && value.isNotEmpty) {
            try {
              await store.write(key, value);
            } catch (_) {}
          }
        }
      }
      try {
        await _db.setKv(KvKeys.backupLastAt, '${now.millisecondsSinceEpoch}');
      } catch (_) {}
      try {
        await _db.addLog(
          category: 'system',
          fileName: 'chain-${point.id}',
          direction: 'backup',
          status: 'success',
          message:
              'База восстановлена из точки цепочки резервных копий: таблиц '
              '${preparedTables.length}, строк $rowsCount.',
        );
      } catch (_) {}
    }

    return BackupChainRestoreResult(
      pointId: point.id,
      dryRun: dryRun,
      tablesRestored: preparedTables.length,
      rowsRestored: rowsCount,
      appliedUpserts: appliedUpserts,
      appliedDeletes: appliedDeletes,
      createdAt: point.createdAt,
      deviceName: point.deviceName,
    );
  }

  // ---------------------------------------------------------------------------
  // Построение точки
  // ---------------------------------------------------------------------------

  _DeltaResult _computeDelta(_ChainState previous, _CurrentSnapshot current) {
    final currentState = _stateFromSnapshot(current);
    final delta = <String, Map<String, dynamic>>{};
    var totalUpserts = 0;
    var totalDeletes = 0;
    for (final table in BackupService.backupTables) {
      final previousRows =
          previous.tables[table] ?? const <String, Map<String, dynamic>>{};
      final currentRows =
          currentState.tables[table] ?? const <String, Map<String, dynamic>>{};
      final pk = currentState.primaryKeys[table] ?? const <String>[];
      final upserts = <Map<String, dynamic>>[];
      final deletes = <Map<String, dynamic>>[];
      for (final entry in currentRows.entries) {
        final oldRow = previousRows[entry.key];
        final changed =
            oldRow == null ||
            _canonicalJson(oldRow) != _canonicalJson(entry.value);
        if (changed) {
          upserts.add(Map<String, dynamic>.from(entry.value));
        }
      }
      for (final entry in previousRows.entries) {
        if (!currentRows.containsKey(entry.key)) {
          deletes.add(_tombstoneForRow(entry.value, pk));
        }
      }
      if (upserts.isNotEmpty || deletes.isNotEmpty) {
        delta[table] = <String, dynamic>{
          'upserts': upserts,
          'deletes': deletes,
        };
        totalUpserts += upserts.length;
        totalDeletes += deletes.length;
      }
    }
    return _DeltaResult(
      delta: delta,
      counts: currentState.counts(),
      upsertedRows: totalUpserts,
      deletedRows: totalDeletes,
    );
  }

  _ChainState _stateFromSnapshot(_CurrentSnapshot snapshot) {
    final tables = <String, Map<String, Map<String, dynamic>>>{};
    for (final table in BackupService.backupTables) {
      final pk = snapshot.primaryKeys[table] ?? const <String>[];
      final map = <String, Map<String, dynamic>>{};
      for (final row in snapshot.tables[table] ?? const []) {
        final key = _rowKey(row, pk);
        if (map.containsKey(key)) {
          throw BackupException(
            'Дублирующийся первичный ключ в таблице «$table»',
          );
        }
        map[key] = row;
      }
      tables[table] = map;
    }
    return _ChainState(
      tables: tables,
      primaryKeys: snapshot.primaryKeys,
      vaultSecrets: snapshot.vaultSecrets,
    );
  }

  Map<String, dynamic> _buildFullPayload({
    required String chainId,
    required String pointId,
    required int sequence,
    required DateTime now,
    required _CurrentSnapshot snapshot,
    required Map<String, int> counts,
  }) {
    return <String, dynamic>{
      'format': BackupService.format,
      'version': BackupService.formatVersion,
      'pointId': pointId,
      'chainId': chainId,
      'sequence': sequence,
      'kind': 'full',
      'createdAt': now.millisecondsSinceEpoch,
      'deviceName': _deviceName,
      'appVersion': _appVersion,
      'tables': snapshot.tables,
      'primaryKeys': snapshot.primaryKeys,
      'counts': counts,
      'vaultSecrets': snapshot.vaultSecrets,
    };
  }

  Map<String, dynamic> _buildIncrementalPayload({
    required String chainId,
    required String pointId,
    required int sequence,
    required DateTime now,
    required Map<String, Map<String, dynamic>> delta,
    required Map<String, List<String>> primaryKeys,
    required Map<String, int> counts,
    required Map<String, String> vaultSecrets,
  }) {
    return <String, dynamic>{
      'format': incrementalEnvelopeFormat,
      'version': 1,
      'pointId': pointId,
      'chainId': chainId,
      'sequence': sequence,
      'kind': 'incremental',
      'createdAt': now.millisecondsSinceEpoch,
      'deviceName': _deviceName,
      'appVersion': _appVersion,
      'primaryKeys': primaryKeys,
      'delta': delta,
      'counts': counts,
      'vaultSecrets': vaultSecrets,
    };
  }

  Future<_SealedPoint> _sealPoint({
    required String chainId,
    required String pointId,
    required BackupChainPointKind kind,
    required int sequence,
    required String? parentId,
    required int keyEpoch,
    required List<int> keyBytes,
    required Map<String, dynamic> payload,
    required Map<String, int> counts,
    required int upsertedRows,
    required int deletedRows,
    required DateTime createdAt,
  }) async {
    final rawBytes = utf8.encode(jsonEncode(payload));
    if (rawBytes.length > _maxFileBytes) {
      throw const BackupException(
        'Размер снимка резервной копии превышает допустимый лимит',
      );
    }
    final compressed = gzip.encode(rawBytes);
    final kindName = kind == BackupChainPointKind.full ? 'full' : 'incremental';
    final aad = utf8.encode(
      _pointAad(chainId, pointId, kindName, sequence, keyEpoch),
    );
    final cipher = await _crypto.encryptBytes(compressed, keyBytes, aad: aad);
    final cipherSha = crypto.sha256.convert(cipher).toString();
    final envelope = <String, dynamic>{
      'format': kind == BackupChainPointKind.full
          ? fullEnvelopeFormat
          : incrementalEnvelopeFormat,
      'version': 1,
      'kind': kindName,
      'chainId': chainId,
      'pointId': pointId,
      'sequence': sequence,
      'parentId': parentId,
      'keyEpoch': keyEpoch,
      'createdAt': createdAt.millisecondsSinceEpoch,
      'deviceName': _deviceName,
      'appVersion': _appVersion,
      'counts': counts,
      'upsertedRows': upsertedRows,
      'deletedRows': deletedRows,
      'sha256': cipherSha,
      'data': base64Encode(cipher),
    };
    final fileBytes = Uint8List.fromList(utf8.encode(jsonEncode(envelope)));
    if (fileBytes.length > _maxFileBytes) {
      throw const BackupException(
        'Размер файла резервной копии превышает допустимый лимит',
      );
    }
    final fileSha = crypto.sha256.convert(fileBytes).toString();
    final fileName = kind == BackupChainPointKind.full
        ? 'lan-sync-chain-full-$pointId.lsyncfull'
        : 'lan-sync-chain-inc-$pointId.lsyncinc';
    final point = BackupChainPoint(
      id: pointId,
      kind: kind,
      sequence: sequence,
      parentId: parentId,
      keyEpoch: keyEpoch,
      createdAt: createdAt,
      deviceName: _deviceName,
      appVersion: _appVersion,
      fileName: fileName,
      filePath: '',
      sizeBytes: fileBytes.length,
      fileSha256: fileSha,
      cipherSha256: cipherSha,
      counts: Map<String, int>.unmodifiable(counts),
      upsertedRows: upsertedRows,
      deletedRows: deletedRows,
    );
    return _SealedPoint(point: point, bytes: fileBytes);
  }

  String _newPointId(_ChainManifest manifest) {
    for (var attempt = 0; attempt < 8; attempt++) {
      final id = _crypto.randomHex(8);
      if (!manifest.points.any((point) => point.id == id)) {
        return id;
      }
    }
    throw const BackupException(
      'Не удалось сгенерировать идентификатор точки резервной копии',
    );
  }

  // ---------------------------------------------------------------------------
  // Вспомогательные функции
  // ---------------------------------------------------------------------------

  void _validatePassphrase(String passphrase) {
    if (passphrase.trim().length < 8) {
      throw const BackupException(
        'Парольная фраза резервной копии должна быть не короче 8 символов',
      );
    }
  }

  List<BackupChainPoint> _pathToPoint(
    _ChainManifest manifest,
    BackupChainPoint target,
  ) {
    final byId = <String, BackupChainPoint>{
      for (final point in manifest.points) point.id: point,
    };
    final path = <BackupChainPoint>[];
    final seen = <String>{};
    BackupChainPoint? current = target;
    while (current != null) {
      if (!seen.add(current.id)) {
        throw const BackupException('Цикл в цепочке резервных копий');
      }
      path.add(current);
      final parentId = current.parentId;
      if (parentId == null) {
        if (current.kind != BackupChainPointKind.full) {
          throw const BackupException(
            'Цепочка резервных копий повреждена: инкремент без полного снимка',
          );
        }
        break;
      }
      final parent = byId[parentId];
      if (parent == null) {
        throw BackupException(
          'Цепочка резервных копий повреждена: не найдена родительская '
          'точка $parentId',
        );
      }
      current = parent;
    }
    return path.reversed.toList(growable: false);
  }

  BackupChainPoint _withPath(BackupChainPoint point, Directory dir) {
    return BackupChainPoint(
      id: point.id,
      kind: point.kind,
      sequence: point.sequence,
      parentId: point.parentId,
      keyEpoch: point.keyEpoch,
      createdAt: point.createdAt,
      deviceName: point.deviceName,
      appVersion: point.appVersion,
      fileName: point.fileName,
      filePath: _pointFilePath(dir, point),
      sizeBytes: point.sizeBytes,
      fileSha256: point.fileSha256,
      cipherSha256: point.cipherSha256,
      counts: point.counts,
      upsertedRows: point.upsertedRows,
      deletedRows: point.deletedRows,
    );
  }

  String _pointFilePath(Directory dir, BackupChainPoint point) =>
      p.join(dir.path, point.fileName);

  String _pointAad(
    String chainId,
    String pointId,
    String kindName,
    int sequence,
    int keyEpoch,
  ) => '$_pointAadPrefix|$chainId|$pointId|$kindName|$sequence|$keyEpoch';

  bool _isDeviceLocalKvRow(Map<String, dynamic> row) {
    final key = '${row['key'] ?? ''}';
    return _preservedDeviceKvKeys.contains(key);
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

  String _rowKey(Map<String, dynamic> encodedRow, List<String> pkColumns) {
    if (pkColumns.isEmpty) {
      return _canonicalJson(encodedRow);
    }
    return _canonicalJson(<String, dynamic>{
      for (final column in pkColumns) column: encodedRow[column],
    });
  }

  Map<String, dynamic> _tombstoneForRow(
    Map<String, dynamic> encodedRow,
    List<String> pkColumns,
  ) {
    if (pkColumns.isEmpty) {
      return Map<String, dynamic>.from(encodedRow);
    }
    return <String, dynamic>{
      for (final column in pkColumns) column: encodedRow[column],
    };
  }

  String _rowKeyFromTombstone(
    Map<String, dynamic> tombstone,
    List<String> pkColumns,
  ) {
    if (pkColumns.isEmpty) {
      return _canonicalJson(tombstone);
    }
    return _canonicalJson(<String, dynamic>{
      for (final column in pkColumns) column: tombstone[column],
    });
  }

  Object? _canonicalize(Object? value) {
    if (value is Map) {
      final keys = value.keys.map((key) => '$key').toList()..sort();
      return <String, dynamic>{
        for (final key in keys) key: _canonicalize(value[key]),
      };
    }
    if (value is List) {
      return value.map(_canonicalize).toList(growable: false);
    }
    return value;
  }

  String _canonicalJson(Object? value) => jsonEncode(_canonicalize(value));

  bool _intMapEquals(Object? raw, Map<String, int> expected) {
    if (raw is! Map) {
      return false;
    }
    for (final entry in expected.entries) {
      final actual = raw[entry.key];
      final actualInt = actual is num ? actual.toInt() : null;
      if (actualInt != entry.value) {
        return false;
      }
    }
    for (final key in raw.keys) {
      if (!expected.containsKey('$key')) {
        return false;
      }
    }
    return true;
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
}

// -----------------------------------------------------------------------------
// Внутренние модели
// -----------------------------------------------------------------------------

class _InitializedChain {
  const _InitializedChain({required this.manifest, required this.key});

  final _ChainManifest manifest;
  final Uint8List key;
}

class _KeyWrap {
  const _KeyWrap({
    required this.epoch,
    required this.saltBase64,
    required this.iterations,
    required this.wrappedBase64,
    required this.createdAtMs,
  });

  final int epoch;
  final String saltBase64;
  final int iterations;
  final String wrappedBase64;
  final int createdAtMs;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'epoch': epoch,
    'salt': saltBase64,
    'iterations': iterations,
    'wrapped': wrappedBase64,
    'createdAt': createdAtMs,
  };

  factory _KeyWrap.fromJson(Object? raw) {
    if (raw is! Map) {
      throw const BackupException(
        'Повреждена обёртка ключа в манифесте цепочки',
      );
    }
    final map = Map<String, dynamic>.from(raw);
    final epoch = _requireInt(map['epoch'], 'epoch');
    final iterations = _requireInt(map['iterations'], 'iterations');
    final salt = map['salt'];
    final wrapped = map['wrapped'];
    final createdAt = _requireInt(map['createdAt'], 'createdAt');
    if (epoch < 1 ||
        iterations < IncrementalBackupService.minKeyWrapIterations ||
        iterations > IncrementalBackupService.maxKeyWrapIterations ||
        salt is! String ||
        salt.isEmpty ||
        wrapped is! String ||
        wrapped.isEmpty ||
        createdAt < 0) {
      throw const BackupException(
        'Повреждена обёртка ключа в манифесте цепочки',
      );
    }
    return _KeyWrap(
      epoch: epoch,
      saltBase64: salt,
      iterations: iterations,
      wrappedBase64: wrapped,
      createdAtMs: createdAt,
    );
  }
}

class _ChainManifest {
  _ChainManifest({
    required this.chainId,
    required this.createdAtMs,
    required this.updatedAtMs,
    required this.currentKeyEpoch,
    required this.keyWraps,
    required this.points,
  });

  final String chainId;
  int createdAtMs;
  int updatedAtMs;
  int currentKeyEpoch;
  final List<_KeyWrap> keyWraps;
  final List<BackupChainPoint> points;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'format': IncrementalBackupService.manifestFormat,
    'version': IncrementalBackupService.manifestVersion,
    'chainId': chainId,
    'createdAt': createdAtMs,
    'updatedAt': updatedAtMs,
    'currentKeyEpoch': currentKeyEpoch,
    'keyWraps': keyWraps.map((wrap) => wrap.toJson()).toList(growable: false),
    'points': points.map(_pointToJson).toList(growable: false),
  };

  factory _ChainManifest.fromJson(Map<String, dynamic> json) {
    if (json['format'] != IncrementalBackupService.manifestFormat ||
        (json['version'] as num?)?.toInt() !=
            IncrementalBackupService.manifestVersion) {
      throw const BackupException(
        'Манифест цепочки резервных копий имеет неверный формат',
      );
    }
    final chainId = json['chainId'];
    if (chainId is! String || !RegExp(r'^[0-9a-f]{16,64}$').hasMatch(chainId)) {
      throw const BackupException(
        'Повреждён идентификатор цепочки резервных копий',
      );
    }
    final createdAtMs = _requireInt(json['createdAt'], 'createdAt');
    final updatedAtMs = _requireInt(json['updatedAt'], 'updatedAt');
    final currentKeyEpoch = _requireInt(
      json['currentKeyEpoch'],
      'currentKeyEpoch',
    );
    final rawWraps = json['keyWraps'];
    if (rawWraps is! List || rawWraps.isEmpty) {
      throw const BackupException(
        'В манифесте цепочки отсутствуют обёртки ключа',
      );
    }
    final keyWraps = <_KeyWrap>[];
    for (final raw in rawWraps) {
      keyWraps.add(_KeyWrap.fromJson(raw));
    }
    if (currentKeyEpoch < 1 ||
        !keyWraps.any((wrap) => wrap.epoch == currentKeyEpoch) ||
        keyWraps.any((wrap) => wrap.epoch > currentKeyEpoch)) {
      throw const BackupException(
        'Повреждена текущая эпоха ключа в манифесте цепочки',
      );
    }
    final rawPoints = json['points'];
    if (rawPoints is! List) {
      throw const BackupException('Повреждён список точек в манифесте цепочки');
    }
    final points = <BackupChainPoint>[];
    final seenIds = <String>{};
    final seenSequences = <int>{};
    final seenFiles = <String>{};
    for (final raw in rawPoints) {
      final point = _pointFromJson(raw);
      if (!seenIds.add(point.id) ||
          !seenSequences.add(point.sequence) ||
          !seenFiles.add(point.fileName)) {
        throw const BackupException(
          'Манифест цепочки содержит повторяющиеся точки',
        );
      }
      points.add(point);
    }
    points.sort((a, b) => a.sequence.compareTo(b.sequence));
    return _ChainManifest(
      chainId: chainId,
      createdAtMs: createdAtMs,
      updatedAtMs: updatedAtMs,
      currentKeyEpoch: currentKeyEpoch,
      keyWraps: keyWraps,
      points: points,
    );
  }
}

Map<String, dynamic> _pointToJson(BackupChainPoint point) => <String, dynamic>{
  'id': point.id,
  'kind': point.kind == BackupChainPointKind.full ? 'full' : 'incremental',
  'sequence': point.sequence,
  'parentId': point.parentId,
  'keyEpoch': point.keyEpoch,
  'createdAt': point.createdAt.millisecondsSinceEpoch,
  'deviceName': point.deviceName,
  'appVersion': point.appVersion,
  'fileName': point.fileName,
  'sizeBytes': point.sizeBytes,
  'fileSha256': point.fileSha256,
  'cipherSha256': point.cipherSha256,
  'counts': point.counts,
  'upsertedRows': point.upsertedRows,
  'deletedRows': point.deletedRows,
};

BackupChainPoint _pointFromJson(Object? raw) {
  if (raw is! Map) {
    throw const BackupException('Повреждена точка в манифесте цепочки');
  }
  final map = Map<String, dynamic>.from(raw);
  final id = map['id'];
  final kindRaw = map['kind'];
  final kind = kindRaw == 'full'
      ? BackupChainPointKind.full
      : kindRaw == 'incremental'
      ? BackupChainPointKind.incremental
      : null;
  final sequence = _requireInt(map['sequence'], 'sequence');
  final parentRaw = map['parentId'];
  final parentId = parentRaw is String && parentRaw.isNotEmpty
      ? parentRaw
      : null;
  final keyEpoch = _requireInt(map['keyEpoch'], 'keyEpoch');
  final createdAtMs = _requireInt(map['createdAt'], 'createdAt');
  final deviceName = map['deviceName'];
  final appVersion = map['appVersion'];
  final fileName = map['fileName'];
  final sizeBytes = _requireInt(map['sizeBytes'], 'sizeBytes');
  final fileSha256 = map['fileSha256'];
  final cipherSha256 = map['cipherSha256'];
  final rawUpserted = map['upsertedRows'];
  final rawDeleted = map['deletedRows'];
  final upsertedRows = rawUpserted is num ? rawUpserted.toInt() : -1;
  final deletedRows = rawDeleted is num ? rawDeleted.toInt() : -1;
  final countsRaw = map['counts'];
  final counts = <String, int>{};
  if (countsRaw is Map) {
    countsRaw.forEach((key, value) {
      if (value is num && value.toInt() >= 0) {
        counts['$key'] = value.toInt();
      }
    });
  }
  if (id is! String ||
      !RegExp(r'^[0-9a-f]{8,64}$').hasMatch(id) ||
      kind == null ||
      sequence < 1 ||
      (kind == BackupChainPointKind.full && parentId != null) ||
      (kind == BackupChainPointKind.incremental && parentId == null) ||
      parentRaw != null && parentRaw is! String ||
      keyEpoch < 1 ||
      createdAtMs < 0 ||
      deviceName is! String ||
      appVersion is! String ||
      fileName is! String ||
      !_isValidPointFileName(fileName, kind) ||
      sizeBytes < 0 ||
      fileSha256 is! String ||
      !RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(fileSha256) ||
      cipherSha256 is! String ||
      !RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(cipherSha256) ||
      upsertedRows < 0 ||
      deletedRows < 0 ||
      countsRaw is! Map) {
    throw const BackupException('Повреждена точка в манифесте цепочки');
  }
  return BackupChainPoint(
    id: id,
    kind: kind,
    sequence: sequence,
    parentId: parentId,
    keyEpoch: keyEpoch,
    createdAt: DateTime.fromMillisecondsSinceEpoch(createdAtMs, isUtc: true),
    deviceName: deviceName,
    appVersion: appVersion,
    fileName: fileName,
    filePath: '',
    sizeBytes: sizeBytes,
    fileSha256: fileSha256.toLowerCase(),
    cipherSha256: cipherSha256.toLowerCase(),
    counts: Map<String, int>.unmodifiable(counts),
    upsertedRows: upsertedRows,
    deletedRows: deletedRows,
  );
}

bool _isValidPointFileName(String fileName, BackupChainPointKind kind) {
  if (fileName.isEmpty ||
      fileName != p.basename(fileName) ||
      fileName.contains('/') ||
      fileName.contains('\\') ||
      fileName.contains('..')) {
    return false;
  }
  if (kind == BackupChainPointKind.full) {
    return fileName.startsWith('lan-sync-chain-full-') &&
        fileName.endsWith('.lsyncfull');
  }
  return fileName.startsWith('lan-sync-chain-inc-') &&
      fileName.endsWith('.lsyncinc');
}

int _requireInt(Object? value, String field) {
  if (value is num) {
    return value.toInt();
  }
  throw BackupException('Повреждено числовое поле «$field» в манифесте');
}

class _CurrentSnapshot {
  const _CurrentSnapshot({
    required this.tables,
    required this.primaryKeys,
    required this.vaultSecrets,
  });

  final Map<String, List<Map<String, dynamic>>> tables;
  final Map<String, List<String>> primaryKeys;
  final Map<String, String> vaultSecrets;

  Map<String, int> get counts => <String, int>{
    for (final table in BackupService.backupTables)
      table: (tables[table] ?? const <Map<String, dynamic>>[]).length,
  };
}

class _ChainState {
  _ChainState({
    required this.tables,
    required this.primaryKeys,
    required this.vaultSecrets,
  });

  final Map<String, Map<String, Map<String, dynamic>>> tables;
  final Map<String, List<String>> primaryKeys;
  Map<String, String> vaultSecrets;

  Map<String, int> counts() => <String, int>{
    for (final table in BackupService.backupTables)
      table: tables[table]?.length ?? 0,
  };

  int get totalRows =>
      tables.values.fold<int>(0, (sum, rows) => sum + rows.length);
}

class _AppliedDelta {
  const _AppliedDelta({required this.upserted, required this.deleted});

  final int upserted;
  final int deleted;
}

class _DeltaResult {
  const _DeltaResult({
    required this.delta,
    required this.counts,
    required this.upsertedRows,
    required this.deletedRows,
  });

  final Map<String, Map<String, dynamic>> delta;
  final Map<String, int> counts;
  final int upsertedRows;
  final int deletedRows;
}

class _SealedPoint {
  const _SealedPoint({required this.point, required this.bytes});

  final BackupChainPoint point;
  final Uint8List bytes;
}

class _DecodedPointPayload {
  const _DecodedPointPayload({required this.envelope, required this.payload});

  final Map<String, dynamic> envelope;
  final Map<String, dynamic> payload;
}

class _ReplayResult {
  const _ReplayResult({
    required this.state,
    required this.upserted,
    required this.deleted,
  });

  final _ChainState state;
  final int upserted;
  final int deleted;
}

class _PreparedTable {
  const _PreparedTable({required this.table, required this.rows});

  final String table;
  final List<Map<String, dynamic>> rows;
}
