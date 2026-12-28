/// Возобновление прерванных передач после перезапуска приложения/сна
/// (Android OEM-прошивки и агрессивное убийство процесса).
///
/// При старте движок помечает активные передачи как «прервано перезапуском».
/// Сервис находит такие записи в истории и повторяет загрузки (файл ещё есть
/// на диске) и скачивания (есть относительный путь на пире), но не чаще
/// заданного лимита и только при доступном соединении.
library;

import 'dart:io';

import '../../core/database/app_database.dart';

/// Отчёт одного прохода возобновления.
class BackgroundResumeReport {
  const BackgroundResumeReport({
    required this.candidates,
    required this.resumed,
    required this.skipped,
    required this.failed,
  });

  final int candidates;
  final int resumed;
  final int skipped;
  final int failed;

  bool get didWork => resumed > 0 || failed > 0;

  @override
  String toString() =>
      'BackgroundResumeReport(candidates: $candidates, resumed: $resumed, '
      'skipped: $skipped, failed: $failed)';
}

/// Сервис возобновления прерванных передач.
class BackgroundResumeService {
  BackgroundResumeService({
    required AppDatabase db,
    required Future<bool> Function(String peerId) hasConnection,
    required Future<bool> Function(String transferId) retryTransfer,
    Future<bool> Function()? networkAllowed,
    int maxPerPass = 3,
    DateTime Function()? clock,
  }) : _db = db,
       _hasConnection = hasConnection,
       _retryTransfer = retryTransfer,
       _networkAllowed = networkAllowed,
       maxPerPass = maxPerPass < 1 ? 1 : maxPerPass,
       _clock = clock ?? DateTime.now;

  final AppDatabase _db;
  final Future<bool> Function(String peerId) _hasConnection;
  final Future<bool> Function(String transferId) _retryTransfer;
  final Future<bool> Function()? _networkAllowed;
  final int maxPerPass;
  final DateTime Function() _clock;

  /// Ключ KV с временем последней попытки по transferId (защита от
  /// бесконечного цикла мгновенных повторов).
  static const String retryGuardKvKey = 'background_resume_guard_v1';

  /// Максимальное число записей в guard-кэше.
  static const int maxGuardEntries = 64;

  /// Минимальный интервал между попытками возобновления одной передачи.
  static const Duration retryCooldown = Duration(minutes: 2);

  Future<Map<String, int>> _loadGuard() async {
    final raw = await _db.getKv(retryGuardKvKey);
    if (raw == null || raw.trim().isEmpty) {
      return <String, int>{};
    }
    final result = <String, int>{};
    for (final part in raw.split(',')) {
      final pair = part.split(':');
      if (pair.length != 2) {
        continue;
      }
      final id = pair[0].trim();
      final ts = int.tryParse(pair[1].trim());
      if (id.isNotEmpty && ts != null) {
        result[id] = ts;
      }
    }
    return result;
  }

  Future<void> _saveGuard(Map<String, int> guard) async {
    final entries = guard.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final limited = entries.take(maxGuardEntries);
    await _db.setKv(
      retryGuardKvKey,
      limited.map((e) => '${e.key}:${e.value}').join(','),
    );
  }

  /// Один проход возобновления. Возвращает отчёт; ошибки не выбрасывает.
  Future<BackgroundResumeReport> resumeInterrupted({bool force = false}) async {
    if (!force) {
      final provider = _networkAllowed;
      if (provider != null) {
        try {
          if (!await provider()) {
            return const BackgroundResumeReport(
              candidates: 0,
              resumed: 0,
              skipped: 0,
              failed: 0,
            );
          }
        } catch (_) {
          return const BackgroundResumeReport(
            candidates: 0,
            resumed: 0,
            skipped: 0,
            failed: 0,
          );
        }
      }
    }
    var candidates = 0;
    var resumed = 0;
    var skipped = 0;
    var failed = 0;
    List<TransferHistoryRow> rows;
    try {
      rows = await _db.getTransferHistory(limit: 300);
    } catch (_) {
      return const BackgroundResumeReport(
        candidates: 0,
        resumed: 0,
        skipped: 0,
        failed: 0,
      );
    }
    final now = _clock().toUtc();
    final guard = await _loadGuard();
    var changed = false;
    for (final row in rows) {
      if (candidates >= maxPerPass) {
        break;
      }
      final interrupted =
          row.status == 'active' ||
          (row.status == 'failed' &&
              (row.error ?? '').contains('перезапуском приложения'));
      if (!interrupted) {
        continue;
      }
      final peerId = row.peerId.trim();
      if (peerId.isEmpty) {
        skipped++;
        continue;
      }
      final lastTryMs = guard[row.id];
      if (lastTryMs != null &&
          now.difference(
                DateTime.fromMillisecondsSinceEpoch(lastTryMs, isUtc: true),
              ) <
              retryCooldown) {
        skipped++;
        continue;
      }
      // Проверяем локальную возможность повтора.
      if (!row.incoming) {
        final localPath = row.localPath.trim();
        if (localPath.isEmpty || !await File(localPath).exists()) {
          skipped++;
          continue;
        }
      } else if (row.remoteRelativePath.trim().isEmpty) {
        skipped++;
        continue;
      }
      bool connected;
      try {
        connected = await _hasConnection(peerId);
      } catch (_) {
        connected = false;
      }
      if (!connected) {
        skipped++;
        continue;
      }
      candidates++;
      guard[row.id] = now.millisecondsSinceEpoch;
      changed = true;
      try {
        final ok = await _retryTransfer(row.id);
        if (ok) {
          resumed++;
          // Запись guard сохраняется до cooldown: если движок не успел
          // обновить статус в истории, следующий проход не задублирует
          // возобновление мгновенно.
        } else {
          failed++;
        }
      } catch (_) {
        failed++;
      }
    }
    if (changed) {
      try {
        await _saveGuard(guard);
      } catch (_) {}
    }
    return BackgroundResumeReport(
      candidates: candidates,
      resumed: resumed,
      skipped: skipped,
      failed: failed,
    );
  }
}
