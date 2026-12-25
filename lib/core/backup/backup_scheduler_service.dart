/// Планировщик автоматического резервного копирования LAN Sync:
/// расписание по дням недели и времени, хранение парольной фразы в
/// защищённом хранилище ОС (SecretStore) и напоминания о старых копиях.
library;

import '../crypto/secret_store.dart';
import '../database/app_database.dart';
import '../utils/native_bridge.dart';
import 'backup_service.dart';

/// Конфигурация расписания резервного копирования.
class BackupScheduleConfig {
  const BackupScheduleConfig({
    this.enabled = false,
    this.daysMask = 0x7F,
    this.minuteOfDay = 180,
    this.reminderEnabled = true,
  });

  final bool enabled;

  /// Биты дней недели: 1=Пн, 2=Вт, 4=Ср, 8=Чт, 16=Пт, 32=Сб, 64=Вс.
  final int daysMask;

  /// Минуты от начала локальных суток (0..1439), по умолчанию 03:00.
  final int minuteOfDay;

  final bool reminderEnabled;

  bool get hasAnyDay => (daysMask & 0x7F) != 0;

  BackupScheduleConfig copyWith({
    bool? enabled,
    int? daysMask,
    int? minuteOfDay,
    bool? reminderEnabled,
  }) {
    return BackupScheduleConfig(
      enabled: enabled ?? this.enabled,
      daysMask: daysMask ?? this.daysMask,
      minuteOfDay: minuteOfDay ?? this.minuteOfDay,
      reminderEnabled: reminderEnabled ?? this.reminderEnabled,
    );
  }
}

enum BackupScheduleOutcome {
  idle,
  disabled,
  notDue,
  missingPassphrase,
  completed,
  error,
}

class BackupScheduleTickResult {
  const BackupScheduleTickResult({
    required this.outcome,
    this.message,
    this.backup,
    this.reminderSent = false,
  });

  final BackupScheduleOutcome outcome;
  final String? message;
  final BackupResult? backup;
  final bool reminderSent;
}

/// Колбэк системного уведомления (по умолчанию — NativeBridge).
typedef BackupNotifyCallback = Future<bool> Function({
  required String title,
  required String body,
  int id,
});

/// Планировщик резервного копирования: проверяет расписание и напоминания
/// при вызове [tick] из фонового обслуживания приложения.
class BackupSchedulerService {
  BackupSchedulerService({
    required AppDatabase db,
    required BackupService backup,
    required SecretStore secretStore,
    DateTime Function()? clock,
    BackupNotifyCallback? notify,
    Future<void> Function(String title, String body)? reminderOverride,
  }) : _db = db,
       _backup = backup,
       _secretStore = secretStore,
       _clock = clock ?? DateTime.now,
       _notify = notify ?? NativeBridge.showSystemNotification,
       _reminderOverride = reminderOverride;

  /// Ключ SecretStore для парольной фразы автоматических резервных копий.
  static const String passphraseSecretKey = 'backup.passphrase.v1';

  static const int defaultDaysMask = 0x7F;
  static const int defaultMinuteOfDay = 180;

  final AppDatabase _db;
  final BackupService _backup;
  final SecretStore _secretStore;
  final DateTime Function() _clock;
  final BackupNotifyCallback _notify;
  final Future<void> Function(String title, String body)? _reminderOverride;

  Future<BackupScheduleConfig> loadConfig() async {
    final enabled = _parseBool(
      await _db.getKv(KvKeys.backupScheduleEnabled),
      false,
    );
    final rawMask = int.tryParse(
      (await _db.getKv(KvKeys.backupScheduleDaysMask)) ?? '',
    );
    var daysMask = rawMask == null ? defaultDaysMask : (rawMask & 0x7F);
    if (daysMask == 0) {
      daysMask = defaultDaysMask;
    }
    final rawMinute = int.tryParse(
      (await _db.getKv(KvKeys.backupScheduleMinuteOfDay)) ?? '',
    );
    final minuteOfDay = (rawMinute ?? defaultMinuteOfDay).clamp(0, 1439);
    return BackupScheduleConfig(
      enabled: enabled,
      daysMask: daysMask,
      minuteOfDay: minuteOfDay,
      reminderEnabled: _parseBool(
        await _db.getKv(KvKeys.backupReminderEnabled),
        true,
      ),
    );
  }

  Future<void> saveConfig(BackupScheduleConfig config) async {
    var daysMask = config.daysMask & 0x7F;
    if (daysMask == 0) {
      daysMask = defaultDaysMask;
    }
    final minuteOfDay = config.minuteOfDay.clamp(0, 1439);
    await _db.setKv(
      KvKeys.backupScheduleEnabled,
      config.enabled ? 'true' : 'false',
    );
    await _db.setKv(KvKeys.backupScheduleDaysMask, '$daysMask');
    await _db.setKv(KvKeys.backupScheduleMinuteOfDay, '$minuteOfDay');
    await _db.setKv(
      KvKeys.backupReminderEnabled,
      config.reminderEnabled ? 'true' : 'false',
    );
  }

  /// Есть ли в SecretStore сохранённая парольная фраза для автобэкапа.
  Future<bool> hasStoredPassphrase() async {
    final value = await _readStoredPassphrase();
    return value != null && value.isNotEmpty;
  }

  /// Сохраняет (или удаляет при пустом значении) парольную фразу в SecretStore.
  /// Значение никогда не логируется и не возвращается в сообщениях об ошибках.
  Future<void> setStoredPassphrase(String? passphrase) async {
    final normalized = passphrase?.trim() ?? '';
    if (normalized.isEmpty) {
      try {
        await _secretStore.delete(passphraseSecretKey);
      } catch (_) {
        throw const BackupException(
          'Не удалось удалить парольную фразу из защищённого хранилища',
        );
      }
      return;
    }
    if (normalized.length < 8) {
      throw const BackupException(
        'Парольная фраза резервной копии должна быть не короче 8 символов',
      );
    }
    try {
      await _secretStore.write(passphraseSecretKey, normalized);
    } catch (_) {
      throw const BackupException(
        'Не удалось сохранить парольную фразу в защищённом хранилище',
      );
    }
  }

  /// Пора ли создавать резервную копию по расписанию в момент [nowLocal].
  Future<bool> isDue(DateTime nowLocal, {BackupScheduleConfig? config}) async {
    final cfg = config ?? await loadConfig();
    if (!cfg.enabled) {
      return false;
    }
    if ((cfg.daysMask & 0x7F) == 0) {
      return false;
    }
    final occurrence = _mostRecentOccurrence(nowLocal, cfg);
    if (occurrence == null) {
      return false;
    }
    final lastRunMs = _intOrNull(
      await _db.getKv(KvKeys.backupScheduleLastRunAt),
    );
    if (lastRunMs == null) {
      // Без истории запусков не «догоняем» прошлую неделю: ждём наступления
      // слота в текущие сутки.
      final todayStart = DateTime(nowLocal.year, nowLocal.month, nowLocal.day);
      return !occurrence.isBefore(todayStart);
    }
    return lastRunMs < occurrence.millisecondsSinceEpoch;
  }

  /// Выполняет один шаг планировщика: напоминание о старой копии и, если
  /// наступил слот расписания, создание резервной копии с сохранённой фразой.
  Future<BackupScheduleTickResult> tick() async {
    final now = _clock();
    final nowUtc = now.toUtc();
    final local = now.toLocal();
    final config = await loadConfig();
    final remindedToday = await _wasRemindedToday(local);
    var reminderSent = false;

    final due = config.enabled && await isDue(local, config: config);
    if (due) {
      final passphrase = await _readStoredPassphrase();
      if (passphrase == null || passphrase.isEmpty) {
        if (!remindedToday) {
          await _sendNotification(
            'LAN Sync: резервная копия',
            'Запланированная резервная копия не создана: не сохранена парольная фраза.',
          );
          await _markReminded(nowUtc);
          reminderSent = true;
        }
        return BackupScheduleTickResult(
          outcome: BackupScheduleOutcome.missingPassphrase,
          message: 'Запланированная резервная копия не создана: не сохранена парольная фраза.',
          reminderSent: reminderSent,
        );
      }
      try {
        final result = await _backup.createBackup(passphrase: passphrase);
        await _db.setKv(
          KvKeys.backupScheduleLastRunAt,
          '${nowUtc.millisecondsSinceEpoch}',
        );
        return BackupScheduleTickResult(
          outcome: BackupScheduleOutcome.completed,
          message: 'Резервная копия создана по расписанию: ${result.fileName}',
          backup: result,
        );
      } catch (error) {
        // Парольная фраза намеренно не попадает в сообщение и журнал.
        final message = 'Ошибка плановой резервной копии: $error';
        try {
          await _db.addLog(
            category: 'system',
            fileName: 'scheduled-backup',
            direction: 'backup',
            status: 'error',
            message: message,
          );
        } catch (_) {}
        if (!remindedToday) {
          final preview = message.length > 220
              ? '${message.substring(0, 220)}…'
              : message;
          await _sendNotification(
            'LAN Sync: ошибка резервной копии',
            'Плановая резервная копия не создана. $preview',
          );
          await _markReminded(nowUtc);
          reminderSent = true;
        }
        return BackupScheduleTickResult(
          outcome: BackupScheduleOutcome.error,
          message: message,
          reminderSent: reminderSent,
        );
      }
    }

    // Напоминание о давно не создававшейся копии (в том числе при выключенном
    // расписании, если включены напоминания).
    if (config.reminderEnabled && !remindedToday) {
      reminderSent = await _maybeSendStaleReminder(nowUtc);
    }

    return BackupScheduleTickResult(
      outcome: config.enabled
          ? BackupScheduleOutcome.notDue
          : BackupScheduleOutcome.disabled,
      reminderSent: reminderSent,
    );
  }

  Future<bool> _maybeSendStaleReminder(DateTime nowUtc) async {
    final lastBackupMs = _intOrNull(await _db.getKv(KvKeys.backupLastAt));
    final isStale =
        lastBackupMs == null ||
        nowUtc.difference(
              DateTime.fromMillisecondsSinceEpoch(lastBackupMs, isUtc: true),
            ) >
            const Duration(days: 7);
    if (!isStale) {
      return false;
    }
    final body = lastBackupMs == null
        ? 'Резервная копия ещё не создавалась. Откройте раздел «Надёжность» и создайте копию 3-2-1.'
        : 'Давно не создавалась резервная копия. Откройте раздел «Надёжность» и создайте копию 3-2-1.';
    await _sendNotification('LAN Sync: резервная копия', body);
    await _markReminded(nowUtc);
    return true;
  }

  /// Ближайший прошедший (включая текущий момент) слот расписания в пределах
  /// последних 7 дней или null, если ни один день не выбран.
  DateTime? _mostRecentOccurrence(DateTime nowLocal, BackupScheduleConfig cfg) {
    final mask = cfg.daysMask & 0x7F;
    if (mask == 0) {
      return null;
    }
    final minute = cfg.minuteOfDay.clamp(0, 1439);
    final hour = minute ~/ 60;
    final minuteOfHour = minute % 60;
    for (var offset = 0; offset <= 7; offset++) {
      final dayStart = DateTime(
        nowLocal.year,
        nowLocal.month,
        nowLocal.day - offset,
      );
      final bit = 1 << (dayStart.weekday - 1);
      if ((mask & bit) == 0) {
        continue;
      }
      final candidate = DateTime(
        dayStart.year,
        dayStart.month,
        dayStart.day,
        hour,
        minuteOfHour,
      );
      if (!candidate.isAfter(nowLocal)) {
        return candidate;
      }
    }
    return null;
  }

  Future<String?> _readStoredPassphrase() async {
    try {
      final value = await _secretStore.read(passphraseSecretKey);
      final trimmed = value?.trim() ?? '';
      return trimmed.isEmpty ? null : trimmed;
    } catch (_) {
      return null;
    }
  }

  Future<bool> _wasRemindedToday(DateTime local) async {
    final lastMs = _intOrNull(await _db.getKv(KvKeys.backupReminderLastAt));
    if (lastMs == null) {
      return false;
    }
    final lastLocal = DateTime.fromMillisecondsSinceEpoch(
      lastMs,
      isUtc: true,
    ).toLocal();
    return lastLocal.year == local.year &&
        lastLocal.month == local.month &&
        lastLocal.day == local.day;
  }

  Future<void> _markReminded(DateTime nowUtc) async {
    try {
      await _db.setKv(
        KvKeys.backupReminderLastAt,
        '${nowUtc.millisecondsSinceEpoch}',
      );
    } catch (_) {}
  }

  Future<bool> _sendNotification(String title, String body) async {
    try {
      final override = _reminderOverride;
      if (override != null) {
        await override(title, body);
        return true;
      }
      return await _notify(title: title, body: body);
    } catch (_) {
      return false;
    }
  }

  int? _intOrNull(String? raw) {
    final trimmed = raw?.trim() ?? '';
    if (trimmed.isEmpty) {
      return null;
    }
    return int.tryParse(trimmed);
  }

  bool _parseBool(String? raw, bool fallback) {
    final normalized = raw?.trim().toLowerCase();
    if (normalized == null || normalized.isEmpty) {
      return fallback;
    }
    if (normalized == 'true' || normalized == '1') {
      return true;
    }
    if (normalized == 'false' || normalized == '0') {
      return false;
    }
    return fallback;
  }
}
