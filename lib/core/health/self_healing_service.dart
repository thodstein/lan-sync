/// Самовосстановление LAN Sync: проверка целостности БД, сверка индекса с
/// файловой системой, удаление осиротевших вложений и устаревших .part-файлов.
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../database/app_database.dart';
import '../models/enums.dart';

/// Итог самовосстановления.
class SelfHealReport {
  const SelfHealReport({
    required this.checkedAt,
    required this.issues,
    required this.repaired,
    required this.dbIntegrityOk,
  });

  final DateTime checkedAt;
  final List<String> issues;
  final int repaired;
  final bool dbIntegrityOk;

  bool get isHealthy => issues.isEmpty && dbIntegrityOk;
}

class SelfHealingService {
  SelfHealingService({
    required AppDatabase db,
    DateTime Function()? clock,
    Future<Directory?> Function()? tempDirProvider,
    Duration stalePartAge = const Duration(days: 7),
  }) : _db = db,
       _clock = clock ?? DateTime.now,
       _tempDirProvider = tempDirProvider,
       _stalePartAge = stalePartAge;

  final AppDatabase _db;
  final DateTime Function() _clock;
  final Future<Directory?> Function()? _tempDirProvider;
  final Duration _stalePartAge;

  Future<SelfHealReport> run() async {
    final now = _clock().toUtc();
    final issues = <String>[];
    var repaired = 0;
    var dbIntegrityOk = true;

    // 1. Целостность базы данных.
    try {
      final rows = await _db.customSelect('PRAGMA integrity_check').get();
      final result = rows.isEmpty ? 'ok' : '${rows.first.data.values.first}';
      if (result.toLowerCase() != 'ok') {
        dbIntegrityOk = false;
        issues.add('Целостность БД нарушена: $result');
        try {
          await _db.customStatement('REINDEX');
          repaired++;
        } catch (_) {}
      }
    } catch (error) {
      dbIntegrityOk = false;
      issues.add('Не удалось проверить целостность БД: $error');
    }

    // 2. Сверка индекса файлов с диском. При недоступной корневой папке,
    // недоступных каталогах или массовой недоступности файлов записи НЕ
    // помечаются удалёнными, чтобы не разослать ложные tombstone-удаления пирам.
    try {
      final rootRaw = (await _db.getKv(KvKeys.rootFolderPath))?.trim() ?? '';
      if (rootRaw.isNotEmpty && !await Directory(rootRaw).exists()) {
        issues.add(
          'Корневая папка недоступна ($rootRaw) — сверка индекса пропущена, файлы не помечены удалёнными.',
        );
      } else {
        final rows = await _db.getAllIndexEntries();
        final active = rows
            .where((row) => row.syncState != SyncFileState.deleted.name)
            .toList(growable: false);
        final missing = <FileIndexEntry>[];
        for (final row in active) {
          final file = File(row.absolutePath);
          if (!await file.exists()) {
            missing.add(row);
          }
        }
        if (active.length >= 5 && missing.length * 2 > active.length) {
          issues.add(
            'Временно недоступна большая часть файлов индекса '
            '(${missing.length} из ${active.length}) — сверка пропущена, файлы не помечены удалёнными.',
          );
        } else {
          for (final row in missing) {
            final parent = Directory(p.dirname(row.absolutePath));
            if (!await parent.exists()) {
              issues.add(
                'Каталог файла недоступен: ${p.dirname(row.relativePath)} — запись оставлена без изменений.',
              );
              continue;
            }
            await _db.markIndexDeleted(row.id);
            repaired++;
            issues.add(
              'Файл из индекса отсутствует на диске: ${row.relativePath} — запись помечена удалённой.',
            );
          }
        }
      }
    } catch (error) {
      issues.add('Ошибка сверки индекса: $error');
    }

    // 3. Осиротевшие вложения защищённых заметок.
    try {
      final notes = await _db.getVaultNotes(includeDeleted: true);
      final noteIds = notes.map((note) => note.id).toSet();
      final attachments = await _db.getAllVaultNoteAttachments();
      for (final attachment in attachments) {
        if (!noteIds.contains(attachment.noteId)) {
          await _db.deleteVaultNoteAttachment(attachment.id);
          repaired++;
          issues.add(
            'Удалено осиротевшее вложение заметки: ${attachment.name}',
          );
        }
      }
    } catch (error) {
      issues.add('Ошибка очистки вложений заметок: $error');
    }

    // 4. Устаревшие .part во временной папке приложения.
    try {
      Directory? tempDir;
      if (_tempDirProvider != null) {
        tempDir = await _tempDirProvider();
      } else {
        try {
          tempDir = await getTemporaryDirectory();
        } catch (_) {
          tempDir = null;
        }
      }
      if (tempDir != null && await tempDir.exists()) {
        final cutoff = _clock().toUtc().subtract(_stalePartAge);
        await for (final entity in tempDir.list(followLinks: false)) {
          if (entity is File && entity.path.endsWith('.part')) {
            try {
              final stat = await entity.stat();
              if (stat.modified.toUtc().isBefore(cutoff)) {
                await entity.delete();
                repaired++;
                issues.add(
                  'Удалён устаревший временный файл: ${p.basename(entity.path)}',
                );
              }
            } catch (_) {}
          }
        }
      }
    } catch (_) {
      // Временная папка недоступна — не критично.
    }

    await _db.setKv(KvKeys.selfHealLastAt, '${now.millisecondsSinceEpoch}');
    try {
      await _db.addLog(
        category: 'system',
        fileName: 'Самовосстановление',
        direction: 'local',
        status: dbIntegrityOk ? 'success' : 'error',
        message: issues.isEmpty
            ? 'Проверка целостности пройдена, проблем не найдено.'
            : 'Найдено проблем: ${issues.length}, исправлено: $repaired. ${issues.take(3).join(' ')}',
      );
    } catch (_) {}
    return SelfHealReport(
      checkedAt: now,
      issues: issues,
      repaired: repaired,
      dbIntegrityOk: dbIntegrityOk,
    );
  }

  Future<DateTime?> lastRunAt() async {
    final ms = int.tryParse(await _db.getKv(KvKeys.selfHealLastAt) ?? '');
    return ms == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
  }
}
