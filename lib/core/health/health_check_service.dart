/// Единая проверка здоровья LAN Sync: шифрование БД, самовосстановление,
/// сетевая диагностика, сопряжённые устройства, резервная копия 3-2-1, Vault,
/// свободное место и версия приложения.
library;

import '../database/app_database.dart';
import '../database/db_encryption.dart';
import '../models/enums.dart';
import '../models/file_models.dart';
import '../updates/update_service.dart';
import '../utils/native_bridge.dart';
import '../../network/diagnostics/network_diagnostics_service.dart';
import '../../vault/passwords/password_vault_service.dart';
import 'self_healing_service.dart';

/// Итоговый статус пункта проверки здоровья.
enum HealthStatus { ok, warning, error }

/// Один пункт проверки здоровья приложения.
class HealthCheckItem {
  const HealthCheckItem({
    required this.id,
    required this.title,
    required this.summary,
    required this.status,
    required this.details,
    this.hint,
    this.checkedAt,
  });

  /// Стабильный идентификатор проверки (`db_encryption`, `self_heal`, `net_*`…).
  final String id;
  final String title;
  final String summary;
  final HealthStatus status;
  final String details;
  final String? hint;
  final DateTime? checkedAt;
}

/// Итоговый отчёт проверки здоровья.
class HealthCheckReport {
  const HealthCheckReport({required this.generatedAt, required this.items});

  final DateTime generatedAt;
  final List<HealthCheckItem> items;

  bool get isHealthy => errorCount == 0 && warningCount == 0;

  int get errorCount =>
      items.where((item) => item.status == HealthStatus.error).length;

  int get warningCount =>
      items.where((item) => item.status == HealthStatus.warning).length;

  int get okCount =>
      items.where((item) => item.status == HealthStatus.ok).length;

  /// Текстовое представление отчёта для буфера обмена и сообщений.
  String toPlainText() {
    final buffer = StringBuffer()
      ..writeln('LAN Sync — проверка здоровья')
      ..writeln('Сформирован: ${_formatHealthDateTime(generatedAt)}')
      ..writeln(
        'Ошибок: $errorCount · Предупреждений: $warningCount · В порядке: $okCount',
      )
      ..writeln();
    for (final item in items) {
      final marker = switch (item.status) {
        HealthStatus.ok => 'OK',
        HealthStatus.warning => '!',
        HealthStatus.error => 'ОШИБКА',
      };
      buffer
        ..writeln('[$marker] ${item.title} — ${item.summary}')
        ..writeln(item.details);
      final hint = item.hint?.trim() ?? '';
      if (hint.isNotEmpty) {
        buffer.writeln('Подсказка: $hint');
      }
      buffer.writeln();
    }
    return buffer.toString().trimRight();
  }
}

/// Сервис проверки здоровья приложения и запуска самовосстановления.
class HealthCheckService {
  HealthCheckService({
    required AppDatabase db,
    required NetworkDiagnosticsService diagnostics,
    required SelfHealingService selfHealing,
    required DbEncryptionStatus encryption,
    required PasswordVaultService vault,
    String? appVersion,
    Future<int?> Function()? freeSpaceBytesProvider,
    Future<NetworkDiagnosticReport> Function()? networkReportProvider,
    Future<SelfHealReport> Function()? selfHealRunner,
    Future<PasswordHealthReport> Function()? vaultHealthProvider,
    Future<bool> Function()? vaultInitializedProvider,
    Future<SyncEngineSnapshot?> Function()? syncStateProvider,
    DateTime Function()? clock,
  }) : _db = db,
       _selfHealing = selfHealing,
       _encryption = encryption,
       _appVersion = appVersion ?? AppVersion.version,
       _freeSpaceBytesProvider = freeSpaceBytesProvider ?? _defaultFreeSpace,
       _networkReportProvider =
           networkReportProvider ?? (() => diagnostics.runDiagnostics()),
       _selfHealRunner = selfHealRunner ?? (() => selfHealing.run()),
       _vaultHealthProvider =
           vaultHealthProvider ?? (() => vault.analyzeHealth()),
       _vaultInitializedProvider =
           vaultInitializedProvider ?? (() => vault.isInitialized()),
       _syncStateProvider = syncStateProvider,
       _clock = clock ?? DateTime.now;

  final AppDatabase _db;
  final SelfHealingService _selfHealing;
  final DbEncryptionStatus _encryption;
  final String _appVersion;
  final Future<int?> Function() _freeSpaceBytesProvider;
  final Future<NetworkDiagnosticReport> Function() _networkReportProvider;
  final Future<SelfHealReport> Function() _selfHealRunner;
  final Future<PasswordHealthReport> Function() _vaultHealthProvider;
  final Future<bool> Function() _vaultInitializedProvider;
  final Future<SyncEngineSnapshot?> Function()? _syncStateProvider;
  final DateTime Function() _clock;

  static Future<int?> _defaultFreeSpace() => NativeBridge.getFreeSpace();

  /// Выполняет полный набор проверок. Исключение отдельного провайдера не
  /// роняет отчёт: пункт получает статус error и пояснение.
  Future<HealthCheckReport> runCheck() async {
    final now = _clock().toUtc();
    final items = <HealthCheckItem>[];

    Future<void> add(
      String id,
      String title,
      Future<HealthCheckItem> Function() check,
    ) async {
      try {
        items.add(await check());
      } catch (error) {
        items.add(
          HealthCheckItem(
            id: id,
            title: title,
            summary: 'Проверка не выполнена',
            status: HealthStatus.error,
            details: 'Проверка не выполнена: $error',
            hint: 'Повторите проверку. Если ошибка повторяется, проверьте журнал операций.',
            checkedAt: now,
          ),
        );
      }
    }

    // 1. Шифрование локальной базы данных.
    await add('db_encryption', 'Шифрование базы данных', () async {
      final warning = _encryption.warning?.trim() ?? '';
      if (_encryption.encrypted) {
        final cipher = _encryption.cipher?.trim() ?? '';
        return HealthCheckItem(
          id: 'db_encryption',
          title: 'Шифрование базы данных',
          summary: 'SQLCipher активен',
          status: HealthStatus.ok,
          details: warning.isNotEmpty
              ? warning
              : 'База данных зашифрована${cipher.isEmpty ? '' : ' ($cipher)'}.',
          hint: warning.isNotEmpty
              ? 'Проверьте SQLCipher в разделе «Устройства и безопасность» → Надёжность.'
              : null,
          checkedAt: now,
        );
      }
      return HealthCheckItem(
        id: 'db_encryption',
        title: 'Шифрование базы данных',
        summary: 'SQLCipher недоступен',
        status: HealthStatus.warning,
        details: warning.isNotEmpty
            ? warning
            : 'База данных хранится без шифрования.',
        hint: 'Проверьте SQLCipher в разделе «Устройства и безопасность» → Надёжность.',
        checkedAt: now,
      );
    });

    // 2. Самовосстановление (только чтение отметки времени, без запуска).
    await add('self_heal', 'Самовосстановление', () async {
      final lastRun = await _selfHealing.lastRunAt();
      if (lastRun == null) {
        return HealthCheckItem(
          id: 'self_heal',
          title: 'Самовосстановление',
          summary: 'Ещё не выполнялось',
          status: HealthStatus.warning,
          details: 'Самовосстановление ещё ни разу не запускалось.',
          hint: 'Запустите самовосстановление, чтобы проверить целостность базы и индекса файлов.',
          checkedAt: now,
        );
      }
      final age = now.difference(lastRun);
      final days = age.isNegative ? 0 : age.inDays;
      final stale = age > const Duration(days: 7);
      return HealthCheckItem(
        id: 'self_heal',
        title: 'Самовосстановление',
        summary: stale ? 'Давно не выполнялось' : 'Выполнялось недавно',
        status: stale ? HealthStatus.warning : HealthStatus.ok,
        details:
            'Последний запуск: ${_formatHealthDateTime(lastRun)} ($days дн. назад).',
        hint: stale ? 'Запустите самовосстановление повторно.' : null,
        checkedAt: now,
      );
    });

    // 3. Сетевые проверки из NetworkDiagnosticsService.
    try {
      final report = await _networkReportProvider();
      if (report.items.isEmpty) {
        items.add(
          HealthCheckItem(
            id: 'net_0',
            title: 'Сетевая диагностика',
            summary: 'Нет данных проверки',
            status: HealthStatus.warning,
            details: 'Сетевая диагностика не вернула ни одного пункта.',
            hint: 'Повторите проверку сети в разделе «Журнал».',
            checkedAt: now,
          ),
        );
      }
      for (var i = 0; i < report.items.length; i++) {
        final item = report.items[i];
        final (HealthStatus status, String summary) = switch (item.level) {
          DiagnosticLevel.ok => (HealthStatus.ok, 'В порядке'),
          DiagnosticLevel.warning => (HealthStatus.warning, 'Предупреждение'),
          DiagnosticLevel.error => (HealthStatus.error, 'Ошибка'),
        };
        items.add(
          HealthCheckItem(
            id: 'net_$i',
            title: item.title,
            summary: summary,
            status: status,
            details: item.details,
            hint: item.hint,
            checkedAt: now,
          ),
        );
      }
    } catch (error) {
      items.add(
        HealthCheckItem(
          id: 'net_error',
          title: 'Сетевая диагностика',
          summary: 'Проверка не выполнена',
          status: HealthStatus.error,
          details: 'Не удалось выполнить сетевую диагностику: $error',
          hint: 'Повторите проверку. При повторной ошибке откройте журнал.',
          checkedAt: now,
        ),
      );
    }

    // 4. Сопряжённые устройства.
    await add('paired_devices', 'Сопряжённые устройства', () async {
      final devices = await _db.getPairedDevices();
      if (devices.isEmpty) {
        return HealthCheckItem(
          id: 'paired_devices',
          title: 'Сопряжённые устройства',
          summary: 'Нет сопряжённых устройств',
          status: HealthStatus.warning,
          details: 'Пока не сопряжено ни одного устройства.',
          hint: 'Сопрягите устройства через «Устройства и безопасность» → «Сопряжение по QR».',
          checkedAt: now,
        );
      }
      final names = devices
          .take(10)
          .map((device) => '${device.name} (${device.platform})')
          .join(', ');
      final tail = devices.length > 10 ? ' и ещё ${devices.length - 10}' : '';
      return HealthCheckItem(
        id: 'paired_devices',
        title: 'Сопряжённые устройства',
        summary: 'Сопряжено устройств: ${devices.length}',
        status: HealthStatus.ok,
        details:
            'Список: $names$tail. Последнее сопряжение: ${_formatHealthDateTime(devices.first.pairedAt)}.',
        hint: null,
        checkedAt: now,
      );
    });

    // 5. Резервная копия 3-2-1.
    await add('backup', 'Резервная копия 3-2-1', () async {
      final raw = (await _db.getKv(KvKeys.backupLastAt))?.trim() ?? '';
      final ms = int.tryParse(raw);
      if (ms == null) {
        return HealthCheckItem(
          id: 'backup',
          title: 'Резервная копия 3-2-1',
          summary: 'Резервная копия ещё не создавалась',
          status: HealthStatus.warning,
          details: 'Отметка о последней резервной копии отсутствует.',
          hint: 'Создайте резервную копию в разделе «Надёжность».',
          checkedAt: now,
        );
      }
      final last = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
      final age = now.difference(last);
      final days = age.isNegative ? 0 : age.inDays;
      final stale = age > const Duration(days: 7);
      return HealthCheckItem(
        id: 'backup',
        title: 'Резервная копия 3-2-1',
        summary: stale ? 'Копия устарела' : 'Копия свежая',
        status: stale ? HealthStatus.warning : HealthStatus.ok,
        details:
            'Последняя копия: ${_formatHealthDateTime(last)} ($days дн. назад).',
        hint: stale
            ? 'Создайте новую резервную копию в разделе «Надёжность».'
            : null,
        checkedAt: now,
      );
    });

    // 6. Vault и пароли.
    await add('vault', 'Vault и пароли', () async {
      final initialized = await _vaultInitializedProvider();
      if (!initialized) {
        return HealthCheckItem(
          id: 'vault',
          title: 'Vault и пароли',
          summary: 'Хранилище паролей не создано',
          status: HealthStatus.warning,
          details: 'Мастер-ключ Vault ещё не создан.',
          hint: 'Откройте раздел «Vault» и создайте хранилище паролей, если планируете его использовать.',
          checkedAt: now,
        );
      }
      final report = await _vaultHealthProvider();
      if (report.hasError) {
        return HealthCheckItem(
          id: 'vault',
          title: 'Vault и пароли',
          summary: 'Не удалось проверить пароли',
          status: HealthStatus.warning,
          details: 'Ошибка анализа: ${report.error}',
          hint: 'Откройте Vault и убедитесь, что хранилище разблокировано, затем повторите проверку.',
          checkedAt: now,
        );
      }
      if (report.weakEntries > 0 || report.reusedGroups > 0) {
        return HealthCheckItem(
          id: 'vault',
          title: 'Vault и пароли',
          summary:
              'Слабых: ${report.weakEntries}, повторяющихся: ${report.reusedGroups}',
          status: HealthStatus.warning,
          details:
              'Записей: ${report.totalEntries} · слабых: ${report.weakEntries} · повторяющихся групп: ${report.reusedGroups}.',
          hint: 'Замените слабые и повторяющиеся пароли в разделе Vault.',
          checkedAt: now,
        );
      }
      return HealthCheckItem(
        id: 'vault',
        title: 'Vault и пароли',
        summary: 'Пароли в порядке',
        status: HealthStatus.ok,
        details: 'Записей: ${report.totalEntries}.',
        hint: null,
        checkedAt: now,
      );
    });

    // 7. Свободное место на диске.
    await add('storage', 'Свободное место', () async {
      final bytes = await _freeSpaceBytesProvider();
      if (bytes == null) {
        return HealthCheckItem(
          id: 'storage',
          title: 'Свободное место',
          summary: 'Не удалось определить',
          status: HealthStatus.warning,
          details: 'Нативный канал не вернул свободное место на диске.',
          hint: 'Проверьте свободное место вручную в системных настройках.',
          checkedAt: now,
        );
      }
      const mb = 1024 * 1024;
      const gb = 1024 * mb;
      final freeText = bytes >= gb
          ? '${(bytes / gb).toStringAsFixed(2)} ГБ'
          : '${(bytes / mb).toStringAsFixed(1)} МБ';
      if (bytes < 500 * mb) {
        return HealthCheckItem(
          id: 'storage',
          title: 'Свободное место',
          summary: 'Критически мало места',
          status: HealthStatus.error,
          details: 'Свободно: $freeText (меньше 500 МБ).',
          hint: 'Освободите место на диске, чтобы синхронизация и резервные копии работали стабильно.',
          checkedAt: now,
        );
      }
      if (bytes < 2 * gb) {
        return HealthCheckItem(
          id: 'storage',
          title: 'Свободное место',
          summary: 'Мало свободного места',
          status: HealthStatus.warning,
          details: 'Свободно: $freeText (меньше 2 ГБ).',
          hint: 'Рекомендуем освободить место на диске.',
          checkedAt: now,
        );
      }
      return HealthCheckItem(
        id: 'storage',
        title: 'Свободное место',
        summary: 'Достаточно свободного места',
        status: HealthStatus.ok,
        details: 'Свободно: $freeText.',
        hint: null,
        checkedAt: now,
      );
    });

    // 8. Версия приложения и канал обновлений.
    await add('version', 'Версия приложения', () async {
      final rawChannel = (await _db.getKv(KvKeys.updateChannel))?.trim() ?? '';
      final channel = rawChannel.isEmpty ? 'stable' : rawChannel;
      return HealthCheckItem(
        id: 'version',
        title: 'Версия приложения',
        summary: 'LAN Sync v$_appVersion',
        status: HealthStatus.ok,
        details:
            'Канал обновлений: $channel · Проверено: ${_formatHealthDateTime(now)}.',
        hint: null,
        checkedAt: now,
      );
    });

    // 9. Состояние движка синхронизации (если провайдер подключён).
    final syncStateProvider = _syncStateProvider;
    if (syncStateProvider != null) {
      await add('sync_engine', 'Движок синхронизации', () async {
        final snapshot = await syncStateProvider();
        if (snapshot == null) {
          return HealthCheckItem(
            id: 'sync_engine',
            title: 'Движок синхронизации',
            summary: 'Состояние недоступно',
            status: HealthStatus.warning,
            details: 'Движок синхронизации ещё не инициализирован.',
            hint: 'Откройте главный экран и повторите проверку.',
            checkedAt: now,
          );
        }
        final phase = snapshot.phase;
        final lastError = snapshot.lastError?.trim() ?? '';
        final stallReason = snapshot.stallReason?.trim() ?? '';
        final pauseReason = snapshot.pauseReason?.trim() ?? '';
        final progressAt = snapshot.lastProgressAt;
        final progressText = progressAt == null
            ? 'нет данных'
            : _formatHealthDateTime(progressAt);
        final detailsParts = <String>[
          'Фаза: ${phase.label}.',
          if (stallReason.isNotEmpty) 'Причина зависания: $stallReason.',
          if (lastError.isNotEmpty) 'Последняя ошибка: $lastError.',
          if (pauseReason.isNotEmpty) 'Причина паузы: $pauseReason.',
          'Последний прогресс: $progressText.',
          if (snapshot.currentFile != null && snapshot.currentFile!.isNotEmpty)
            'Текущий файл: ${snapshot.currentFile}.',
        ];
        final details = detailsParts.join(' ');
        if (snapshot.stalled || phase == EnginePhase.error) {
          return HealthCheckItem(
            id: 'sync_engine',
            title: 'Движок синхронизации',
            summary: snapshot.stalled
                ? 'Обнаружено зависание синхронизации'
                : 'Ошибка синхронизации',
            status: HealthStatus.error,
            details: details,
            hint: 'Проверьте соединение и журнал операций; при необходимости запустите синхронизацию повторно.',
            checkedAt: now,
          );
        }
        if (snapshot.paused ||
            phase == EnginePhase.paused ||
            phase == EnginePhase.waitingForCharge ||
            phase == EnginePhase.lowDisk ||
            phase == EnginePhase.noPeer) {
          final String summary;
          switch (phase) {
            case EnginePhase.waitingForCharge:
              summary = 'Ожидание зарядки';
            case EnginePhase.lowDisk:
              summary = 'Мало места на диске';
            case EnginePhase.noPeer:
              summary = 'Нет сопряжённого устройства';
            default:
              summary = snapshot.paused || phase == EnginePhase.paused
                  ? 'Синхронизация на паузе'
                  : 'Синхронизация ожидает условий';
          }
          return HealthCheckItem(
            id: 'sync_engine',
            title: 'Движок синхронизации',
            summary: summary,
            status: HealthStatus.warning,
            details: details,
            hint: 'Проверьте условия синхронизации и при необходимости снимите паузу.',
            checkedAt: now,
          );
        }
        if (phase == EnginePhase.idle && lastError.isNotEmpty) {
          return HealthCheckItem(
            id: 'sync_engine',
            title: 'Движок синхронизации',
            summary: 'Последняя синхронизация завершилась с ошибкой',
            status: HealthStatus.warning,
            details: details,
            hint: 'Откройте журнал операций и центр передач, чтобы повторить проблемную передачу.',
            checkedAt: now,
          );
        }
        final inProgress =
            phase == EnginePhase.scanning ||
            phase == EnginePhase.connecting ||
            phase == EnginePhase.syncing;
        return HealthCheckItem(
          id: 'sync_engine',
          title: 'Движок синхронизации',
          summary: inProgress
              ? 'Синхронизация выполняется'
              : 'Синхронизация в порядке',
          status: HealthStatus.ok,
          details: details,
          hint: null,
          checkedAt: now,
        );
      });
    }

    return HealthCheckReport(
      generatedAt: now,
      items: List<HealthCheckItem>.unmodifiable(items),
    );
  }

  /// Запускает самовосстановление (через [selfHealRunner]) и пишет запись в
  /// журнал. Ошибку runner пробрасывает вызывающему коду (UI ловит сам).
  Future<SelfHealReport> runSelfHealing() async {
    final report = await _selfHealRunner();
    try {
      await _db.addLog(
        category: 'system',
        fileName: 'Проверка здоровья',
        direction: 'local',
        status: report.dbIntegrityOk ? 'success' : 'error',
        message: report.issues.isEmpty
            ? 'Самовосстановление из диагностики: проблем не найдено.'
            : 'Самовосстановление из диагностики: проблем ${report.issues.length}, исправлено ${report.repaired}. ${report.issues.take(3).join(' ')}',
        timestamp: _clock(),
      );
    } catch (_) {
      // Журнал недоступен — не мешаем возврату отчёта.
    }
    return report;
  }
}

String _formatHealthDateTime(DateTime value) {
  final local = value.toLocal();
  String two(int number) => number.toString().padLeft(2, '0');
  return '${two(local.day)}.${two(local.month)}.${local.year} '
      '${two(local.hour)}:${two(local.minute)}';
}
