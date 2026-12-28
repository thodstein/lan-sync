/// Поиск дубликатов файлов по SHA-256 в локальном индексе FileIndex.
library;

import '../../core/database/app_database.dart';
import '../../core/models/enums.dart';
import '../../core/models/file_models.dart';

/// Сервис поиска одинаковых файлов (по контрольной сумме).
///
/// Отчёт носит информационный характер: файлы автоматически не удаляются,
/// пользователь сам решает, какую копию оставить.
class DuplicateFinderService {
  DuplicateFinderService({required AppDatabase db, DateTime Function()? clock})
    : _db = db,
      _clock = clock ?? DateTime.now;

  final AppDatabase _db;
  final DateTime Function() _clock;

  /// Группирует активные записи индекса по SHA-256 и возвращает группы с 2+ копиями.
  Future<DuplicateReport> findDuplicates({int limit = 100}) async {
    final rows = await _db.getAllIndexEntries();
    final buckets = <String, List<FileIndexEntry>>{};
    for (final row in rows) {
      if (row.syncState == SyncFileState.deleted.name || row.sha256.isEmpty) {
        continue;
      }
      buckets
          .putIfAbsent('${row.sha256}|${row.size}', () => <FileIndexEntry>[])
          .add(row);
    }
    final groups = <DuplicateGroup>[];
    for (final bucket in buckets.values) {
      if (bucket.length < 2) {
        continue;
      }
      // Одинаковые relativePath в разных категориях считаются разными файлами,
      // но дублирование одного и того же пути игнорируем.
      final seenPaths = <String>{};
      final refs = <DuplicateFileRef>[];
      for (final row in bucket) {
        final key = '${row.category}|${row.relativePath}';
        if (!seenPaths.add(key)) {
          continue;
        }
        refs.add(
          DuplicateFileRef(
            relativePath: row.relativePath,
            absolutePath: row.absolutePath,
            category: row.category,
          ),
        );
      }
      if (refs.length < 2) {
        continue;
      }
      refs.sort((a, b) => a.relativePath.compareTo(b.relativePath));
      groups.add(
        DuplicateGroup(
          sha256: bucket.first.sha256,
          size: bucket.first.size,
          entries: List<DuplicateFileRef>.unmodifiable(refs),
        ),
      );
    }
    groups.sort((a, b) {
      final byWaste = b.wastedBytes.compareTo(a.wastedBytes);
      if (byWaste != 0) {
        return byWaste;
      }
      return a.sha256.compareTo(b.sha256);
    });
    return DuplicateReport(
      generatedAt: _clock(),
      groups: List<DuplicateGroup>.unmodifiable(
        groups.length > limit ? groups.sublist(0, limit) : groups,
      ),
    );
  }
}
