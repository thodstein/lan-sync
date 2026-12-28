/// Безопасная очистка хранилища смартфона: удаление только подтверждённых на ПК медиа.
library;

import 'dart:io';

import '../../core/crypto/crypto_service.dart';
import '../../core/database/app_database.dart';
import '../../core/models/enums.dart';
import '../../core/models/file_models.dart';
import '../../core/utils/path_sanitizer.dart';
import '../engine/sync_engine.dart';

/// Сервис «Освободить место на телефоне».
///
/// Кандидат на удаление — фото/видео старше N дней, для которого:
///  1) локальный SHA-256 пересчитан и совпадает с записью FileIndex;
///  2) такой же SHA-256 присутствует в актуальном манифесте ПК (сверка по сети).
/// Удаление выполняется только после явного подтверждения пользователя.
class StorageCleanerService {
  StorageCleanerService({
    required AppDatabase db,
    required CryptoService crypto,
    required SyncEngine engine,
    DateTime Function()? clock,
  }) : _db = db,
       _crypto = crypto,
       _engine = engine,
       _clock = clock ?? DateTime.now;

  final AppDatabase _db;
  final CryptoService _crypto;
  final SyncEngine _engine;
  final DateTime Function() _clock;

  static const Set<FileCategory> defaultCategories = <FileCategory>{
    FileCategory.photos,
    FileCategory.screenshots,
    FileCategory.videos,
  };

  /// Ищет кандидатов старше [olderThanDays] и сверяет их SHA-256 с ПК.
  Future<CleanupPlan> findCandidates({
    int olderThanDays = 30,
    Set<FileCategory> categories = defaultCategories,
  }) async {
    final now = _clock();
    final cutoff = now.subtract(Duration(days: olderThanDays));
    final rows = await _db.getAllIndexEntries();
    final mediaRows = rows
        .where(
          (row) =>
              row.syncState != SyncFileState.deleted.name &&
              row.sha256.isNotEmpty &&
              categories.contains(fileCategoryFromWire(row.category)) &&
              row.modifiedAt.toUtc().isBefore(cutoff.toUtc()),
        )
        .toList();

    if (mediaRows.isEmpty) {
      return CleanupPlan(
        generatedAt: now,
        olderThanDays: olderThanDays,
        candidates: const <CleanupCandidate>[],
        skippedUnverified: 0,
        remoteChecked: false,
        note: 'На смартфоне нет фото и видео старше $olderThanDays дн.',
      );
    }

    final candidates = <CleanupCandidate>[];
    var skipped = 0;
    var remoteChecked = false;
    String? note;
    try {
      final remoteHashes = await _engine.fetchRemoteActiveHashes(
        categories: categories,
      );
      remoteChecked = true;
      for (final row in mediaRows) {
        final file = File(_ioPath(row.absolutePath));
        if (!await file.exists()) {
          skipped++;
          continue;
        }
        String actualSha;
        try {
          actualSha = await _crypto.sha256File(row.absolutePath);
        } catch (_) {
          skipped++;
          continue;
        }
        // Безопасность: файл на телефоне не изменился с момента индексации
        // и его точная копия подтверждена на ПК по SHA-256.
        if (actualSha != row.sha256 || !remoteHashes.contains(actualSha)) {
          skipped++;
          continue;
        }
        candidates.add(
          CleanupCandidate(
            indexId: row.id,
            relativePath: row.relativePath,
            absolutePath: row.absolutePath,
            category: fileCategoryFromWire(row.category),
            size: await file.length(),
            modifiedAt: row.modifiedAt,
            sha256: actualSha,
            verifiedOnPc: true,
          ),
        );
      }
      if (candidates.isEmpty && skipped > 0) {
        note = 'Ни один файл не подтверждён на ПК по SHA-256. Сначала выполните синхронизацию и убедитесь, что копии дошли до ПК.';
      }
    } catch (error) {
      note =
          'Не удалось связаться с ПК для сверки SHA-256: $error. Очистка недоступна, файлы не изменены.';
      skipped = mediaRows.length;
      candidates.clear();
    }

    return CleanupPlan(
      generatedAt: now,
      olderThanDays: olderThanDays,
      candidates: List<CleanupCandidate>.unmodifiable(candidates),
      skippedUnverified: skipped,
      remoteChecked: remoteChecked,
      note: note,
    );
  }

  /// Удаляет только кандидатов из подтверждённого [plan] (verifiedOnPc == true).
  ///
  /// Перед удалением каждого файла SHA-256 пересчитывается повторно.
  Future<CleanupResult> deleteConfirmed(CleanupPlan plan) async {
    var deletedCount = 0;
    var freedBytes = 0;
    final failedPaths = <String>[];
    for (final candidate in plan.candidates) {
      if (!candidate.verifiedOnPc) {
        failedPaths.add(candidate.absolutePath);
        continue;
      }
      try {
        final file = File(_ioPath(candidate.absolutePath));
        if (!await file.exists()) {
          await _db.deleteIndexEntry(candidate.indexId);
          failedPaths.add(candidate.absolutePath);
          continue;
        }
        final actualSha = await _crypto.sha256File(candidate.absolutePath);
        if (actualSha != candidate.sha256) {
          // Файл изменился после проверки — не удаляем.
          failedPaths.add(candidate.absolutePath);
          await _log(
            category: candidate.category.name,
            fileName: PathSanitizer.fileNameOf(candidate.relativePath),
            status: SyncLogStatus.error.name,
            message: 'Файл изменился после сверки SHA-256 — удаление отменено ради безопасности.',
          );
          continue;
        }
        final size = await file.length();
        await file.delete();
        // Запись удаляется из индекса полностью, чтобы не создавать tombstone
        // и не инициировать удаление подтверждённой копии на ПК.
        await _db.deleteIndexEntry(candidate.indexId);
        deletedCount++;
        freedBytes += size;
        await _log(
          category: candidate.category.name,
          fileName: PathSanitizer.fileNameOf(candidate.relativePath),
          status: SyncLogStatus.success.name,
          message:
              'Файл удалён с телефона (копия на ПК подтверждена по SHA-256). Освобождено ${_formatBytes(size)}.',
        );
      } catch (error) {
        failedPaths.add(candidate.absolutePath);
        await _log(
          category: candidate.category.name,
          fileName: PathSanitizer.fileNameOf(candidate.relativePath),
          status: SyncLogStatus.error.name,
          message: 'Не удалось удалить файл: $error',
        );
      }
    }
    return CleanupResult(
      deletedCount: deletedCount,
      freedBytes: freedBytes,
      failedPaths: List<String>.unmodifiable(failedPaths),
    );
  }

  Future<void> _log({
    required String category,
    required String fileName,
    required String status,
    required String message,
  }) async {
    try {
      await _db.addLog(
        category: category,
        fileName: fileName,
        direction: 'local',
        status: status,
        message: message,
      );
    } catch (_) {
      // Журнал не должен прерывать очистку.
    }
  }

  String _ioPath(String path) => PathSanitizer.applyWindowsLongPathPrefix(path);

  String _formatBytes(int bytes) {
    if (bytes < 1024) {
      return '$bytes Б';
    }
    final kb = bytes / 1024;
    if (kb < 1024) {
      return '${kb.toStringAsFixed(1)} КБ';
    }
    final mb = kb / 1024;
    if (mb < 1024) {
      return '${mb.toStringAsFixed(1)} МБ';
    }
    return '${(mb / 1024).toStringAsFixed(2)} ГБ';
  }
}
