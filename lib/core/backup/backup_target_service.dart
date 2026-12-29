/// Сервис внешних целей резервного копирования 3-2-1 2.0: CRUD целей
/// WebDAV/S3/SFTP, секреты только в SecretStore, проверка подключения, отправка
/// новых копий, очередь повторной отправки с backoff, ретенция на сервере,
/// проверка и восстановление из внешней цели.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../crypto/secret_store.dart';
import '../database/app_database.dart';
import 'backup_service.dart';
import 'backup_target.dart';
import 'targets/backup_target_adapter.dart';

/// Итог ретенции во внешней цели.
class BackupPruneResult {
  const BackupPruneResult({
    required this.deleted,
    required this.remaining,
    required this.failed,
  });

  final int deleted;
  final int remaining;
  final int failed;
}

class BackupTargetService implements BackupTargetUploader {
  BackupTargetService({
    required AppDatabase db,
    required SecretStore secretStore,
    required BackupService backup,
    BackupTargetAdapterFactory? adapterFactory,
    DateTime Function()? clock,
    Future<int> Function()? retentionProvider,
  }) : _db = db,
       _secretStore = secretStore,
       _backup = backup,
       _adapterFactory = adapterFactory ?? DefaultBackupTargetAdapterFactory(),
       _clock = clock ?? DateTime.now,
       _retentionProvider = retentionProvider ?? backup.retentionCount;

  final AppDatabase _db;
  final SecretStore _secretStore;
  final BackupService _backup;
  final BackupTargetAdapterFactory _adapterFactory;
  final DateTime Function() _clock;
  final Future<int> Function() _retentionProvider;

  bool _flushing = false;

  DateTime _nowUtc() => _clock().toUtc();

  // -------------------------------------------------------------------------
  // Цели: чтение/запись/удаление
  // -------------------------------------------------------------------------

  /// Загружает цели из KV толерантно к повреждённому JSON.
  Future<List<BackupTargetConfig>> loadTargets() async {
    String? raw;
    try {
      raw = await _db.getKv(backupTargetsKvKey);
    } catch (_) {
      return const <BackupTargetConfig>[];
    }
    return decodeBackupTargets(raw);
  }

  /// Статусы целей (в порядке целей) из KV-кэша, без сетевых запросов.
  @override
  Future<List<BackupTargetStatus>> targetStatuses() async {
    final targets = await loadTargets();
    final stored = decodeBackupTargetStatuses(
      await _safeGetKv(backupTargetStatusKvKey),
    );
    final outbox = decodeBackupOutbox(await _safeGetKv(backupOutboxKvKey));
    final pending = <String, int>{};
    for (final entry in outbox) {
      pending[entry.targetId] = (pending[entry.targetId] ?? 0) + 1;
    }
    return <BackupTargetStatus>[
      for (final target in targets)
        (stored[target.id] ?? BackupTargetStatus(targetId: target.id)).copyWith(
          enabled: target.enabled,
          pendingUploads: pending[target.id] ?? 0,
        ),
    ];
  }

  /// Есть ли непустой секрет поля [field] у цели.
  Future<bool> hasSecret(String targetId, String field) async {
    final value = await _readSecretRaw(targetId, field);
    return value != null && value.trim().isNotEmpty;
  }

  /// Заданы ли все обязательные секреты для конфигурации.
  Future<bool> hasRequiredSecrets(BackupTargetConfig config) async {
    try {
      final secrets = await _loadSecrets(config);
      return _missingSecrets(config, secrets).isEmpty;
    } catch (_) {
      return false;
    }
  }

  /// Сохраняет цель и её секреты. Пустые/отсутствующие секреты не затирают
  /// уже сохранённые (удобно при редактировании). При ошибке SecretStore или
  /// KV не оставляет полусохранённого состояния.
  Future<BackupTargetConfig> saveTarget(
    BackupTargetConfig config, {
    Map<String, String?>? secrets,
  }) async {
    final normalized = normalizeBackupTargetConfig(config);
    final errors = validateBackupTargetConfig(normalized);
    if (errors.isNotEmpty) {
      throw BackupTargetException(
        BackupTargetErrorKind.validation,
        message: errors.first,
      );
    }
    final targets = await loadTargets();
    final index = targets.indexWhere((target) => target.id == normalized.id);
    final existing = index >= 0 ? targets[index] : null;

    final allowed = normalized.allowedSecrets;
    final needed = normalized.requiredSecrets;
    final writes = <String, String>{};
    for (final field in allowed) {
      final raw = secrets?[field];
      final supplied = raw == null
          ? ''
          : (BackupTargetSecretFields.isRaw(field) ? raw : raw.trim());
      if (supplied.trim().isNotEmpty) {
        writes[field] = supplied;
        continue;
      }
      if (!needed.contains(field)) {
        // Необязательный секрет (например, парольная фраза ключа SSH).
        continue;
      }
      final existingValue = existing != null
          ? await _readSecretRawStrict(normalized.id, field)
          : null;
      if (existingValue == null || existingValue.trim().isEmpty) {
        throw BackupTargetException(
          BackupTargetErrorKind.validation,
          message: 'Укажите ${BackupTargetConfig.secretFieldLabel(field)}',
        );
      }
    }

    final previousValues = <String, String?>{};
    final writtenFields = <String>[];
    for (final entry in writes.entries) {
      final oldValue = await _readSecretRawStrict(normalized.id, entry.key);
      previousValues[entry.key] = oldValue;
      try {
        await _secretStore.write(
          backupTargetSecretStoreKey(normalized.id, entry.key),
          entry.value,
        );
        writtenFields.add(entry.key);
      } catch (_) {
        await _rollbackSecrets(normalized.id, writtenFields, previousValues);
        throw const BackupTargetException(
          BackupTargetErrorKind.secretStore,
          message: 'Не удалось сохранить секреты в защищённом хранилище. Изменения не применены',
        );
      }
    }

    final updated = List<BackupTargetConfig>.from(targets);
    if (index >= 0) {
      updated[index] = normalized;
    } else {
      updated.add(normalized);
    }
    try {
      await _db.setKv(backupTargetsKvKey, encodeBackupTargets(updated));
    } catch (_) {
      await _rollbackSecrets(normalized.id, writtenFields, previousValues);
      throw const BackupTargetException(
        BackupTargetErrorKind.secretStore,
        message: 'Не удалось сохранить настройки внешнего хранилища. Изменения не применены',
      );
    }

    // Удаляем секреты, не относящиеся к новому типу/авторизации, включая
    // устаревшие поля jump-серверов ProxyJump.
    final staleFields = <String>{
      ...BackupTargetSecretFields.all,
      ...?existing?.jumpSecretRefs,
    };
    for (final field in staleFields) {
      if (allowed.contains(field)) {
        continue;
      }
      try {
        await _secretStore.delete(
          backupTargetSecretStoreKey(normalized.id, field),
        );
      } catch (_) {}
    }

    if (existing != null) {
      try {
        final statuses = await _readStatuses();
        final previous = statuses[normalized.id];
        if (previous != null) {
          statuses[normalized.id] = previous.copyWith(
            probeOk: false,
            lastError: null,
          );
          await _writeStatuses(statuses);
        }
      } catch (_) {}
    }
    await _log(
      'success',
      'Сохранено внешнее хранилище резервных копий: ${normalized.name} (${normalized.kind.name.toUpperCase()})',
    );
    return normalized;
  }

  Future<void> _rollbackSecrets(
    String targetId,
    List<String> fields,
    Map<String, String?> previousValues,
  ) async {
    for (final field in fields.reversed) {
      final key = backupTargetSecretStoreKey(targetId, field);
      try {
        final oldValue = previousValues[field];
        if (oldValue == null || oldValue.isEmpty) {
          await _secretStore.delete(key);
        } else {
          await _secretStore.write(key, oldValue);
        }
      } catch (_) {}
    }
  }

  /// Удаляет цель, её статус, очередь и секреты. Локальное удаление
  /// выполняется даже при ошибках удаления файлов на сервере.
  Future<void> deleteTarget(
    String targetId, {
    bool deleteRemoteFiles = false,
  }) async {
    final targets = await loadTargets();
    BackupTargetConfig? target;
    for (final item in targets) {
      if (item.id == targetId) {
        target = item;
        break;
      }
    }
    if (target != null && deleteRemoteFiles) {
      BackupTargetSecrets secrets = BackupTargetSecrets.empty;
      BackupTargetAdapter? adapter;
      try {
        secrets = await _loadSecrets(target);
        adapter = _adapterFactory.create(target, secrets);
        final files = await adapter.list();
        for (final file in files) {
          if (!isBackupFileName(file.name)) {
            continue;
          }
          try {
            await adapter.delete(file.name);
          } catch (error) {
            final message = error is BackupTargetException
                ? _safeMessage(error.message, secrets)
                : 'ошибка удаления файла';
            await _log(
              'error',
              'Не удалось удалить файл ${file.name} из внешнего хранилища «${target.name}»: $message',
            );
          }
        }
      } catch (error) {
        final message = error is BackupTargetException
            ? _safeMessage(error.message, secrets)
            : 'внешнее хранилище недоступно';
        await _log(
          'error',
          'Не удалось удалить файлы из внешнего хранилища «${target.name}»: $message',
        );
      } finally {
        try {
          await adapter?.dispose();
        } catch (_) {}
      }
    }

    final remaining = targets
        .where((item) => item.id != targetId)
        .toList(growable: false);
    await _db.setKv(backupTargetsKvKey, encodeBackupTargets(remaining));
    final statuses = await _readStatuses();
    statuses.remove(targetId);
    try {
      await _writeStatuses(statuses);
    } catch (_) {}
    final outbox = (await _readOutbox())
      ..removeWhere((entry) => entry.targetId == targetId);
    try {
      await _db.setKv(backupOutboxKvKey, encodeBackupOutbox(outbox));
    } catch (_) {}
    final secretFields = <String>{
      ...BackupTargetSecretFields.all,
      ...?target?.jumpSecretRefs,
    };
    for (final field in secretFields) {
      try {
        await _secretStore.delete(backupTargetSecretStoreKey(targetId, field));
      } catch (_) {}
    }
    if (target != null) {
      await _log(
        'success',
        'Внешнее хранилище резервных копий удалено: ${target.name}',
      );
    }
  }

  // -------------------------------------------------------------------------
  // Проверка подключения
  // -------------------------------------------------------------------------

  /// Проверяет подключение к цели (probe), не создавая папок. Для сохранённой
  /// цели обновляет probeOk/lastProbeAt/статус в KV.
  Future<BackupTargetProbeResult> testTarget(
    BackupTargetConfig config, {
    Map<String, String?>? draftSecrets,
  }) async {
    BackupTargetConfig normalized;
    try {
      normalized = normalizeBackupTargetConfig(config);
    } on BackupTargetException catch (error) {
      return BackupTargetProbeResult(
        ok: false,
        message: error.message,
        kind: error.kind,
      );
    }
    final errors = validateBackupTargetConfig(normalized);
    if (errors.isNotEmpty) {
      return BackupTargetProbeResult(
        ok: false,
        message: errors.first,
        kind: BackupTargetErrorKind.validation,
      );
    }
    final secrets = await _mergeSecrets(normalized, draftSecrets);
    final missing = _missingSecrets(normalized, secrets);
    if (missing.isNotEmpty) {
      return BackupTargetProbeResult(
        ok: false,
        message:
            'Укажите ${missing.map(BackupTargetConfig.secretFieldLabel).join(' и ')}',
        kind: BackupTargetErrorKind.validation,
      );
    }
    BackupTargetProbeResult result;
    BackupTargetAdapter? adapter;
    try {
      adapter = _adapterFactory.create(normalized, secrets);
      final raw = await adapter.probe();
      result = BackupTargetProbeResult(
        ok: raw.ok,
        message: _safeMessage(raw.message, secrets),
        statusCode: raw.statusCode,
        kind: raw.kind,
        folderExists: raw.folderExists,
      );
    } on BackupTargetException catch (error) {
      result = BackupTargetProbeResult(
        ok: false,
        message: _safeMessage(error.message, secrets),
        statusCode: error.statusCode,
        kind: error.kind,
      );
    } catch (_) {
      result = const BackupTargetProbeResult(
        ok: false,
        message: 'Не удалось проверить подключение к внешнему хранилищу',
        kind: BackupTargetErrorKind.unknown,
      );
    } finally {
      try {
        await adapter?.dispose();
      } catch (_) {}
    }
    try {
      final targets = await loadTargets();
      if (targets.any((target) => target.id == normalized.id)) {
        final statuses = await _readStatuses();
        final now = _nowUtc();
        final previous =
            statuses[normalized.id] ??
            BackupTargetStatus(targetId: normalized.id);
        statuses[normalized.id] = previous.copyWith(
          lastAttemptAt: now,
          lastProbeAt: now,
          probeOk: result.ok,
          lastError: result.ok ? null : result.message,
        );
        await _persistStatusesAndOutbox(statuses, await _readOutbox());
      }
    } catch (_) {}
    return result;
  }

  // -------------------------------------------------------------------------
  // Загрузка и очередь повторной отправки
  // -------------------------------------------------------------------------

  /// Отправляет только что созданную резервную копию во все включённые
  /// внешние цели. Ошибки каждой цели независимы и ставятся в очередь.
  @override
  Future<List<BackupExternalUploadResult>> uploadBackup({
    required String fileName,
    required Uint8List bytes,
    List<String>? onlyTargetIds,
  }) async {
    if (!isBackupFileName(fileName)) {
      throw const BackupTargetException(
        BackupTargetErrorKind.validation,
        message: 'Недопустимое имя файла резервной копии',
      );
    }
    if (bytes.isEmpty) {
      throw const BackupTargetException(
        BackupTargetErrorKind.validation,
        message: 'Пустой файл резервной копии',
      );
    }
    final targets = (await loadTargets())
        .where(
          (target) =>
              target.enabled &&
              (onlyTargetIds == null || onlyTargetIds.contains(target.id)),
        )
        .toList(growable: false);
    final results = <BackupExternalUploadResult>[];
    for (final target in targets) {
      results.add(await _uploadToTarget(target, fileName, bytes));
    }
    return List<BackupExternalUploadResult>.unmodifiable(results);
  }

  Future<BackupExternalUploadResult> _uploadToTarget(
    BackupTargetConfig target,
    String fileName,
    Uint8List bytes,
  ) async {
    final now = _nowUtc();
    BackupTargetSecrets secrets;
    try {
      secrets = await _loadSecrets(target);
    } catch (_) {
      secrets = BackupTargetSecrets.empty;
    }
    final missing = _missingSecrets(target, secrets);
    if (missing.isNotEmpty) {
      final message =
          'Не заданы секреты внешнего хранилища: ${missing.map(BackupTargetConfig.secretFieldLabel).join(', ')}';
      return _recordFailure(target, fileName, now, message, secrets);
    }
    BackupTargetAdapter? adapter;
    try {
      adapter = _adapterFactory.create(target, secrets);
      final uploaded = await adapter.upload(fileName: fileName, bytes: bytes);
      int? remoteCount;
      try {
        final prune = await pruneRemote(
          adapter,
          target,
          await _safeRetentionCount(),
          redactSecrets: secrets.secretValues,
        );
        remoteCount = prune.remaining;
      } catch (error) {
        final message = error is BackupTargetException
            ? _safeMessage(error.message, secrets)
            : 'не удалось получить список файлов';
        await _log(
          'error',
          'Резервная копия $fileName загружена в «${target.name}», но ретенция не выполнена: $message',
        );
      }
      await _recordSuccess(
        target,
        fileName,
        now,
        uploaded,
        remoteCount: remoteCount,
      );
      return BackupExternalUploadResult(
        targetId: target.id,
        ok: true,
        fileName: fileName,
      );
    } on BackupTargetException catch (error) {
      return _recordFailure(
        target,
        fileName,
        now,
        _safeMessage(error.message, secrets),
        secrets,
      );
    } catch (_) {
      return _recordFailure(
        target,
        fileName,
        now,
        'Не удалось отправить резервную копию во внешнее хранилище',
        secrets,
      );
    } finally {
      try {
        await adapter?.dispose();
      } catch (_) {}
    }
  }

  /// Повторная отправка очереди (не более [maxEntries] попыток за вызов).
  /// Защищена от параллельного запуска; записи с `nextAttemptAt > now` и
  /// исчерпавшие лимит попыток пропускаются. Если локальный файл отсутствует,
  /// запись очереди удаляется.
  @override
  Future<List<BackupExternalUploadResult>> flushOutbox({
    int maxEntries = 3,
  }) async {
    if (_flushing || maxEntries < 1) {
      return const <BackupExternalUploadResult>[];
    }
    _flushing = true;
    final results = <BackupExternalUploadResult>[];
    try {
      final now = _nowUtc();
      final targets = await loadTargets();
      final targetMap = <String, BackupTargetConfig>{
        for (final target in targets) target.id: target,
      };
      final snapshot = await _readOutbox();
      snapshot.sort((a, b) {
        final aNext = a.nextAttemptAt;
        final bNext = b.nextAttemptAt;
        if (aNext != null && bNext != null) {
          final byNext = aNext.compareTo(bNext);
          if (byNext != 0) {
            return byNext;
          }
        } else if (aNext != null) {
          return -1;
        } else if (bNext != null) {
          return 1;
        }
        final byCreated = a.createdAt.compareTo(b.createdAt);
        if (byCreated != 0) {
          return byCreated;
        }
        return a.fileName.compareTo(b.fileName);
      });
      var processed = 0;
      for (final entry in snapshot) {
        if (processed >= maxEntries) {
          break;
        }
        if (!isBackupFileName(entry.fileName)) {
          await _removeOutboxEntry(entry.targetId, entry.fileName);
          continue;
        }
        final target = targetMap[entry.targetId];
        if (target == null) {
          await _removeOutboxEntry(entry.targetId, entry.fileName);
          continue;
        }
        if (!target.enabled) {
          continue;
        }
        if (!entry.isDue(now)) {
          continue;
        }
        processed++;
        Uint8List bytes;
        try {
          final dir = await _backup.primaryDirectory();
          final file = File(p.join(dir.path, entry.fileName));
          if (!await file.exists()) {
            await _removeOutboxEntry(entry.targetId, entry.fileName);
            await _log(
              'error',
              'Файл ${entry.fileName} отсутствует в основном хранилище — запись очереди для «${target.name}» удалена',
            );
            continue;
          }
          bytes = await file.readAsBytes();
        } catch (_) {
          final secrets = await _loadSecrets(target);
          results.add(
            await _recordFailure(
              target,
              entry.fileName,
              _nowUtc(),
              'Не удалось прочитать файл резервной копии из основного хранилища',
              secrets,
            ),
          );
          continue;
        }
        results.add(await _uploadToTarget(target, entry.fileName, bytes));
      }
    } finally {
      _flushing = false;
    }
    return List<BackupExternalUploadResult>.unmodifiable(results);
  }

  /// Ручной повтор: сбрасывает счётчик попыток/ожидание у всех записей
  /// очереди и сразу запускает отправку.
  Future<List<BackupExternalUploadResult>> retryPendingUploads({
    int maxEntries = 5,
  }) async {
    final now = _nowUtc();
    final outbox = await _readOutbox();
    if (outbox.isEmpty) {
      return const <BackupExternalUploadResult>[];
    }
    final updated = <BackupOutboxEntry>[
      for (final entry in outbox)
        entry.copyWith(attempts: 0, nextAttemptAt: now),
    ];
    try {
      final statuses = await _readStatuses();
      await _persistStatusesAndOutbox(statuses, updated);
    } catch (_) {}
    return flushOutbox(maxEntries: maxEntries);
  }

  /// Имена файлов, ожидающих отправки (их нельзя удалять локальной ротацией).
  @override
  Future<Set<String>> pendingFileNames() async {
    final outbox = await _readOutbox();
    return <String>{for (final entry in outbox) entry.fileName};
  }

  /// Записи очереди (для UI/диагностики).
  Future<List<BackupOutboxEntry>> loadOutbox() => _readOutbox();

  Future<void> _recordSuccess(
    BackupTargetConfig target,
    String fileName,
    DateTime now,
    RemoteBackupFile uploaded, {
    int? remoteCount,
  }) async {
    final statuses = await _readStatuses();
    final previous =
        statuses[target.id] ?? BackupTargetStatus(targetId: target.id);
    statuses[target.id] = previous.copyWith(
      lastAttemptAt: now,
      lastSuccessAt: now,
      latestFileName: fileName,
      latestAt: now,
      lastError: null,
      probeOk: true,
      lastProbeAt: previous.lastProbeAt ?? now,
      remoteCount: remoteCount ?? (previous.remoteCount + 1),
    );
    final outbox = (await _readOutbox())
      ..removeWhere(
        (entry) => entry.targetId == target.id && entry.fileName == fileName,
      );
    await _persistStatusesAndOutbox(statuses, outbox);
    await _log(
      'success',
      'Резервная копия $fileName отправлена во внешнее хранилище «${target.name}»'
          '${uploaded.size != null ? ' (${uploaded.size} байт)' : ''}',
    );
  }

  Future<BackupExternalUploadResult> _recordFailure(
    BackupTargetConfig target,
    String fileName,
    DateTime now,
    String message,
    BackupTargetSecrets secrets,
  ) async {
    final safeMessage = _safeMessage(message, secrets);
    final outbox = await _readOutbox();
    final index = outbox.indexWhere(
      (entry) => entry.targetId == target.id && entry.fileName == fileName,
    );
    final previous = index >= 0 ? outbox[index] : null;
    final attempts = (previous?.attempts ?? 0) + 1;
    final DateTime? nextAttemptAt;
    if (attempts >= maxBackupOutboxAttempts) {
      nextAttemptAt = null;
    } else {
      final indexBackoff = (attempts - 1).clamp(
        0,
        backupOutboxBackoff.length - 1,
      );
      nextAttemptAt = now.add(backupOutboxBackoff[indexBackoff]);
    }
    final entry = BackupOutboxEntry(
      targetId: target.id,
      fileName: fileName,
      attempts: attempts,
      createdAt: previous?.createdAt ?? now,
      nextAttemptAt: nextAttemptAt,
      lastError: safeMessage,
    );
    if (index >= 0) {
      outbox[index] = entry;
    } else {
      outbox.add(entry);
    }
    final statuses = await _readStatuses();
    final previousStatus =
        statuses[target.id] ?? BackupTargetStatus(targetId: target.id);
    statuses[target.id] = previousStatus.copyWith(
      lastAttemptAt: now,
      lastError: safeMessage,
    );
    await _persistStatusesAndOutbox(statuses, outbox);
    final exhausted = nextAttemptAt == null;
    await _log(
      'error',
      'Не удалось отправить резервную копию $fileName во внешнее хранилище «${target.name}» '
          '(попытка $attempts из $maxBackupOutboxAttempts${exhausted ? ', автоматические повторы исчерпаны' : ''}): $safeMessage',
    );
    return BackupExternalUploadResult(
      targetId: target.id,
      ok: false,
      fileName: fileName,
      error: safeMessage,
      queued: true,
      exhausted: exhausted,
    );
  }

  Future<void> _removeOutboxEntry(String targetId, String fileName) async {
    final outbox = await _readOutbox();
    final before = outbox.length;
    outbox.removeWhere(
      (entry) => entry.targetId == targetId && entry.fileName == fileName,
    );
    if (outbox.length == before) {
      return;
    }
    try {
      final statuses = await _readStatuses();
      await _persistStatusesAndOutbox(statuses, outbox);
    } catch (_) {}
  }

  // -------------------------------------------------------------------------
  // Ретенция во внешней цели
  // -------------------------------------------------------------------------

  /// Оставляет во внешней папке/префиксе [keepCount] самых новых наших
  /// резервных копий. Чужие файлы не трогаются (адаптер и фильтр по шаблону
  /// имени). Ошибки удаления логируются и не прерывают остальные удаления.
  Future<BackupPruneResult> pruneRemote(
    BackupTargetAdapter adapter,
    BackupTargetConfig target,
    int keepCount, {
    Iterable<String?> redactSecrets = const <String?>[],
  }) async {
    final keep = keepCount < 1 ? 1 : keepCount;
    final listed = await adapter.list();
    final ours = listed
        .where((file) => isBackupFileName(file.name))
        .toList(growable: false);
    ours.sort((a, b) {
      final aTime = a.modifiedAt;
      final bTime = b.modifiedAt;
      if (aTime != null && bTime != null) {
        final byTime = bTime.compareTo(aTime);
        if (byTime != 0) {
          return byTime;
        }
      } else if (aTime != null) {
        return -1;
      } else if (bTime != null) {
        return 1;
      }
      return b.name.compareTo(a.name);
    });
    var deleted = 0;
    var failed = 0;
    for (var i = keep; i < ours.length; i++) {
      final file = ours[i];
      try {
        await adapter.delete(file.name);
        deleted++;
      } catch (error) {
        failed++;
        final raw = error is BackupTargetException
            ? error.message
            : 'ошибка удаления файла';
        final message = sanitizeBackupErrorText(
          redactBackupSecrets(raw, redactSecrets),
        );
        await _log(
          'error',
          'Не удалось удалить старую резервную копию ${file.name} из внешнего хранилища «${target.name}»: $message',
        );
      }
    }
    return BackupPruneResult(
      deleted: deleted,
      remaining: ours.length - deleted,
      failed: failed,
    );
  }

  // -------------------------------------------------------------------------
  // Список, проверка и восстановление из внешней цели
  // -------------------------------------------------------------------------

  /// Список резервных копий во внешней цели (новые первыми).
  Future<List<RemoteBackupFile>> listRemoteBackups(String targetId) async {
    final target = await _requireTarget(targetId);
    final secrets = await _loadSecrets(target);
    BackupTargetAdapter? adapter;
    try {
      adapter = _adapterFactory.create(target, secrets);
      final files = (await adapter.list())
          .where((file) => isBackupFileName(file.name))
          .toList();
      files.sort((a, b) {
        final aTime = a.modifiedAt;
        final bTime = b.modifiedAt;
        if (aTime != null && bTime != null) {
          final byTime = bTime.compareTo(aTime);
          if (byTime != 0) {
            return byTime;
          }
        } else if (aTime != null) {
          return -1;
        } else if (bTime != null) {
          return 1;
        }
        return b.name.compareTo(a.name);
      });
      await _updateRemoteStatus(
        targetId,
        probeOk: true,
        lastError: null,
        remoteCount: files.length,
      );
      return List<RemoteBackupFile>.unmodifiable(files);
    } on BackupTargetException catch (error) {
      final message = _safeMessage(error.message, secrets);
      await _updateRemoteStatus(targetId, probeOk: false, lastError: message);
      throw BackupTargetException(
        error.kind,
        statusCode: error.statusCode,
        message: message,
      );
    } catch (_) {
      const message = 'Не удалось получить список файлов из внешнего хранилища';
      await _updateRemoteStatus(targetId, probeOk: false, lastError: message);
      throw const BackupTargetException(
        BackupTargetErrorKind.unknown,
        message: message,
      );
    } finally {
      try {
        await adapter?.dispose();
      } catch (_) {}
    }
  }

  /// Проверяет внешнюю резервную копию (скачивает, сверяет SHA-256 конверта
  /// при наличии и расшифровывает) без записи в базу.
  Future<BackupVerifyResult> verifyRemoteBackup(
    String targetId,
    String fileName,
    String passphrase,
  ) async {
    validateRemoteBackupFileName(fileName);
    if (passphrase.isEmpty) {
      throw const BackupException('Введите парольную фразу от резервной копии');
    }
    final content = await _downloadRemoteBackupContent(targetId, fileName);
    try {
      final result = await _backup.verifyBackupContent(
        rawContent: content,
        passphrase: passphrase,
      );
      await _log(
        'success',
        'Внешняя резервная копия $fileName проверена: формат и шифрование корректны',
      );
      return result;
    } on BackupException catch (error) {
      await _log(
        'error',
        'Проверка внешней резервной копии $fileName не удалась: ${sanitizeBackupErrorText(error.message)}',
      );
      rethrow;
    }
  }

  /// Восстанавливает базу из внешней резервной копии (скачивает, проверяет
  /// SHA-256 конверта при наличии и расшифровывает). Временные файлы не
  /// создаются; парольная фраза не логируется.
  Future<BackupRestoreResult> restoreRemoteBackup(
    String targetId,
    String fileName,
    String passphrase,
  ) async {
    validateRemoteBackupFileName(fileName);
    if (passphrase.isEmpty) {
      throw const BackupException('Введите парольную фразу от резервной копии');
    }
    final content = await _downloadRemoteBackupContent(targetId, fileName);
    try {
      final result = await _backup.restoreBackupContent(
        rawContent: content,
        passphrase: passphrase,
        sourceLabel: fileName,
      );
      await _log(
        'success',
        'База восстановлена из внешней резервной копии $fileName: таблиц ${result.tablesRestored}, строк ${result.rowsRestored}',
      );
      return result;
    } on BackupException catch (error) {
      await _log(
        'error',
        'Восстановление из внешней резервной копии $fileName не удалось: ${sanitizeBackupErrorText(error.message)}',
      );
      rethrow;
    }
  }

  Future<String> _downloadRemoteBackupContent(
    String targetId,
    String fileName,
  ) async {
    final target = await _requireTarget(targetId);
    final secrets = await _loadSecrets(target);
    BackupTargetAdapter? adapter;
    Uint8List bytes;
    try {
      adapter = _adapterFactory.create(target, secrets);
      bytes = await adapter.download(fileName);
      await _updateRemoteStatus(
        targetId,
        probeOk: true,
        lastError: null,
        touchAttempt: true,
      );
    } on BackupTargetException catch (error) {
      final message = _safeMessage(error.message, secrets);
      if (error.kind != BackupTargetErrorKind.notFound) {
        await _updateRemoteStatus(
          targetId,
          probeOk: false,
          lastError: message,
          touchAttempt: true,
        );
      }
      throw BackupTargetException(
        error.kind,
        statusCode: error.statusCode,
        message: message,
      );
    } catch (_) {
      const message =
          'Не удалось скачать резервную копию из внешнего хранилища';
      await _updateRemoteStatus(
        targetId,
        probeOk: false,
        lastError: message,
        touchAttempt: true,
      );
      throw const BackupTargetException(
        BackupTargetErrorKind.unknown,
        message: message,
      );
    } finally {
      try {
        await adapter?.dispose();
      } catch (_) {}
    }
    try {
      return utf8.decode(bytes);
    } catch (_) {
      throw const BackupException(
        'Файл резервной копии повреждён или имеет неверный формат',
      );
    }
  }

  Future<void> _updateRemoteStatus(
    String targetId, {
    required bool probeOk,
    required String? lastError,
    int? remoteCount,
    bool touchAttempt = false,
  }) async {
    try {
      final statuses = await _readStatuses();
      final now = _nowUtc();
      final previous =
          statuses[targetId] ?? BackupTargetStatus(targetId: targetId);
      statuses[targetId] = previous.copyWith(
        probeOk: probeOk,
        lastProbeAt: now,
        lastAttemptAt: touchAttempt || !probeOk ? now : previous.lastAttemptAt,
        lastError: lastError,
        remoteCount: remoteCount ?? previous.remoteCount,
      );
      await _persistStatusesAndOutbox(statuses, await _readOutbox());
    } catch (_) {}
  }

  Future<BackupTargetConfig> _requireTarget(String targetId) async {
    final targets = await loadTargets();
    for (final target in targets) {
      if (target.id == targetId) {
        return target;
      }
    }
    throw const BackupTargetException(
      BackupTargetErrorKind.notFound,
      message: 'Внешнее хранилище не найдено',
    );
  }

  // -------------------------------------------------------------------------
  // Секреты и служебные helpers
  // -------------------------------------------------------------------------

  Future<String?> _readSecretRaw(String targetId, String field) async {
    try {
      final value = await _secretStore.read(
        backupTargetSecretStoreKey(targetId, field),
      );
      if (value == null || value.trim().isEmpty) {
        return null;
      }
      return value;
    } catch (_) {
      return null;
    }
  }

  Future<String?> _readSecretRawStrict(String targetId, String field) async {
    try {
      return await _secretStore.read(
        backupTargetSecretStoreKey(targetId, field),
      );
    } catch (_) {
      throw const BackupTargetException(
        BackupTargetErrorKind.secretStore,
        message: 'Не удалось прочитать секреты из защищённого хранилища',
      );
    }
  }

  Future<BackupTargetSecrets> _loadSecrets(BackupTargetConfig config) async {
    final targetId = config.id;
    Future<String?> read(String field) async {
      final value = await _readSecretRaw(targetId, field);
      if (value == null) {
        return null;
      }
      return BackupTargetSecretFields.isRaw(field) ? value : value.trim();
    }

    final jumpSecrets = <String, String>{};
    for (final ref in config.jumpSecretRefs) {
      final value = await read(ref);
      if (value != null && value.isNotEmpty) {
        jumpSecrets[ref] = value;
      }
    }
    return BackupTargetSecrets(
      password: await read(BackupTargetSecretFields.password),
      token: await read(BackupTargetSecretFields.token),
      accessKeyId: await read(BackupTargetSecretFields.accessKeyId),
      secretAccessKey: await read(BackupTargetSecretFields.secretAccessKey),
      sessionToken: await read(BackupTargetSecretFields.sessionToken),
      privateKey: await read(BackupTargetSecretFields.privateKey),
      privateKeyPassphrase: await read(
        BackupTargetSecretFields.privateKeyPassphrase,
      ),
      jumpSecrets: jumpSecrets,
    );
  }

  Future<BackupTargetSecrets> _mergeSecrets(
    BackupTargetConfig config,
    Map<String, String?>? draft,
  ) async {
    final base = await _loadSecrets(config);
    final map = base.toSecretMap();
    if (draft != null) {
      draft.forEach((field, value) {
        if (value == null || value.trim().isEmpty) {
          return;
        }
        map[field] = BackupTargetSecretFields.isRaw(field)
            ? value
            : value.trim();
      });
    }
    String? read(String field) {
      final value = map[field];
      return (value == null || value.isEmpty) ? null : value;
    }

    final baseFields = BackupTargetSecretFields.all.toSet();
    final jumpSecrets = <String, String>{};
    map.forEach((field, value) {
      if (!baseFields.contains(field) && value.isNotEmpty) {
        jumpSecrets[field] = value;
      }
    });
    return BackupTargetSecrets(
      password: read(BackupTargetSecretFields.password),
      token: read(BackupTargetSecretFields.token),
      accessKeyId: read(BackupTargetSecretFields.accessKeyId),
      secretAccessKey: read(BackupTargetSecretFields.secretAccessKey),
      sessionToken: read(BackupTargetSecretFields.sessionToken),
      privateKey: read(BackupTargetSecretFields.privateKey),
      privateKeyPassphrase: read(BackupTargetSecretFields.privateKeyPassphrase),
      jumpSecrets: jumpSecrets,
    );
  }

  List<String> _missingSecrets(
    BackupTargetConfig config,
    BackupTargetSecrets secrets,
  ) {
    return <String>[
      for (final field in config.requiredSecrets)
        if ((secrets.valueOf(field) ?? '').trim().isEmpty) field,
    ];
  }

  String _safeMessage(String raw, BackupTargetSecrets secrets) =>
      sanitizeBackupErrorText(redactBackupSecrets(raw, secrets.secretValues));

  Future<int> _safeRetentionCount() async {
    try {
      final value = await _retentionProvider();
      return value < 1 ? 1 : value;
    } catch (_) {
      return BackupService.defaultRetentionCount;
    }
  }

  Future<String?> _safeGetKv(String key) async {
    try {
      return await _db.getKv(key);
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, BackupTargetStatus>> _readStatuses() async {
    return decodeBackupTargetStatuses(
      await _safeGetKv(backupTargetStatusKvKey),
    );
  }

  Future<void> _writeStatuses(Map<String, BackupTargetStatus> statuses) async {
    await _db.setKv(
      backupTargetStatusKvKey,
      encodeBackupTargetStatuses(statuses),
    );
  }

  Future<List<BackupOutboxEntry>> _readOutbox() async {
    return decodeBackupOutbox(await _safeGetKv(backupOutboxKvKey));
  }

  Future<void> _persistStatusesAndOutbox(
    Map<String, BackupTargetStatus> statuses,
    List<BackupOutboxEntry> outbox,
  ) async {
    final counts = <String, int>{};
    for (final entry in outbox) {
      counts[entry.targetId] = (counts[entry.targetId] ?? 0) + 1;
    }
    for (final key in statuses.keys.toList(growable: false)) {
      statuses[key] = statuses[key]!.copyWith(pendingUploads: counts[key] ?? 0);
    }
    try {
      await _db.setKv(backupOutboxKvKey, encodeBackupOutbox(outbox));
    } catch (_) {}
    try {
      await _writeStatuses(statuses);
    } catch (_) {}
  }

  Future<void> _log(String status, String message) async {
    try {
      await _db.addLog(
        category: 'system',
        fileName: 'backup-target',
        direction: 'backup',
        status: status,
        message: sanitizeBackupErrorText(message, maxLength: 400),
      );
    } catch (_) {}
  }

  /// Освобождает ресурсы сервиса (адаптеры создаются на операцию и
  /// закрываются в finally; долгоживущих соединений нет).
  // -------------------------------------------------------------------------
  // Экспорт/импорт настроек целей без секретов (v3.10.0)
  // -------------------------------------------------------------------------

  static const String configExportFormat = 'lansync-backup-targets';
  static const int configExportVersion = 1;
  static const int maxImportedTargets = 50;
  static const int maxConfigExportBytes = 256 * 1024;

  /// Экспортирует конфигурации целей в JSON без секретов. Пароли, ключи,
  /// парольные фразы и токены остаются только в SecretStore.
  Future<String> exportConfigJson() async {
    final targets = await loadTargets();
    return const JsonEncoder.withIndent('  ').convert(<String, dynamic>{
      'format': configExportFormat,
      'version': configExportVersion,
      'exportedAt': _nowUtc().toIso8601String(),
      'targets': targets
          .map((target) => target.toJson())
          .toList(growable: false),
    });
  }

  /// Импортирует конфигурации целей без секретов. Существующие секреты
  /// целей с совпадающими id сохраняются в SecretStore; для новых целей
  /// секреты нужно ввести отдельно (hasRequiredSecrets вернёт false).
  Future<BackupTargetImportResult> importConfigJson(
    String raw, {
    bool replace = false,
  }) async {
    if (raw.length > maxConfigExportBytes) {
      throw const BackupTargetException(
        BackupTargetErrorKind.validation,
        message: 'Файл настроек внешних хранилищ слишком большой',
      );
    }
    final Map<String, dynamic> map;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        throw const FormatException('Ожидался JSON-объект');
      }
      map = Map<String, dynamic>.from(decoded);
    } catch (_) {
      throw const BackupTargetException(
        BackupTargetErrorKind.validation,
        message: 'Файл настроек внешних хранилищ повреждён',
      );
    }
    if (map['format'] != configExportFormat) {
      throw const BackupTargetException(
        BackupTargetErrorKind.validation,
        message: 'Это не файл настроек внешних хранилищ LAN Sync',
      );
    }
    final version = (map['version'] as num?)?.toInt() ?? 0;
    if (version != configExportVersion) {
      throw BackupTargetException(
        BackupTargetErrorKind.validation,
        message: 'Неподдерживаемая версия файла настроек целей: $version',
      );
    }
    final rawTargets = map['targets'];
    if (rawTargets is! List) {
      throw const BackupTargetException(
        BackupTargetErrorKind.validation,
        message: 'В файле отсутствует список внешних хранилищ',
      );
    }
    if (rawTargets.length > maxImportedTargets) {
      throw const BackupTargetException(
        BackupTargetErrorKind.validation,
        message: 'Слишком много внешних хранилищ для импорта',
      );
    }
    final parsed = <BackupTargetConfig>[];
    final seenIds = <String>{};
    for (final item in rawTargets) {
      if (item is! Map) {
        throw const BackupTargetException(
          BackupTargetErrorKind.validation,
          message: 'Некорректная запись внешнего хранилища',
        );
      }
      BackupTargetConfig config;
      try {
        config = normalizeBackupTargetConfig(
          BackupTargetConfig.fromJson(Map<String, dynamic>.from(item)),
        );
      } catch (error) {
        throw BackupTargetException(
          BackupTargetErrorKind.validation,
          message: 'Некорректная конфигурация цели: $error',
        );
      }
      final errors = validateBackupTargetConfig(config);
      if (errors.isNotEmpty) {
        throw BackupTargetException(
          BackupTargetErrorKind.validation,
          message: errors.first,
        );
      }
      if (!seenIds.add(config.id)) {
        throw BackupTargetException(
          BackupTargetErrorKind.validation,
          message: 'Повторяющийся идентификатор цели: ${config.id}',
        );
      }
      parsed.add(config);
    }
    final existing = replace
        ? const <BackupTargetConfig>[]
        : await loadTargets();
    final merged = List<BackupTargetConfig>.from(existing);
    var imported = 0;
    var updated = 0;
    for (final config in parsed) {
      final index = merged.indexWhere((item) => item.id == config.id);
      if (index >= 0) {
        merged[index] = config;
        updated++;
      } else {
        merged.add(config);
        imported++;
      }
    }
    await _db.setKv(backupTargetsKvKey, encodeBackupTargets(merged));
    await _log(
      'success',
      'Импортированы настройки внешних хранилищ без секретов: '
          'новых $imported, обновлено $updated.',
    );
    return BackupTargetImportResult(
      imported: imported,
      updated: updated,
      total: merged.length,
    );
  }

  Future<void> dispose() => Future<void>.value();
}

/// Итог импорта настроек внешних хранилищ без секретов.
class BackupTargetImportResult {
  const BackupTargetImportResult({
    required this.imported,
    required this.updated,
    required this.total,
  });

  final int imported;
  final int updated;
  final int total;
}
