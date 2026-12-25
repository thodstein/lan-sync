import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/backup/backup_scheduler_service.dart';
import 'package:lan_sync/core/backup/backup_service.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:path/path.dart' as p;

class _TestClock {
  _TestClock(this.now);

  DateTime now;

  DateTime call() => now;
}

typedef _Notification = ({String title, String body});

class _Harness {
  _Harness({
    required this.tempDir,
    required this.db,
    required this.secretStore,
    required this.backup,
    required this.scheduler,
    required this.clock,
    required this.primary,
    required this.secondary,
    required this.tertiary,
    required this.notifications,
  });

  final Directory tempDir;
  final AppDatabase db;
  final InMemorySecretStore secretStore;
  final BackupService backup;
  final BackupSchedulerService scheduler;
  final _TestClock clock;
  final Directory primary;
  final Directory secondary;
  final Directory tertiary;
  final List<_Notification> notifications;

  Future<void> dispose() async {
    await db.close();
    try {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    } catch (_) {}
  }
}

Future<_Harness> _createHarness({
  DateTime? start,
  bool configureStorage = false,
}) async {
  final tempDir = await Directory.systemTemp.createTemp(
    'lansync_backup_sched_',
  );
  final db = AppDatabase(NativeDatabase.memory());
  final secretStore = InMemorySecretStore();
  final crypto = CryptoService(secretStore: secretStore);
  final primary = Directory(p.join(tempDir.path, 'primary'));
  final secondary = Directory(p.join(tempDir.path, 'secondary'));
  final tertiary = Directory(p.join(tempDir.path, 'tertiary'));
  final clock = _TestClock(start ?? DateTime(2026, 12, 21, 9, 0));
  final notifications = <_Notification>[];
  final backup = BackupService(
    db: db,
    crypto: crypto,
    deviceName: 'Test-PC',
    appVersion: '2.3.1',
    secretStore: secretStore,
    primaryDirProvider: () async => primary,
    clock: () => clock.now,
  );
  if (configureStorage) {
    await backup.configure(
      secondaryDir: secondary.path,
      tertiaryDir: tertiary.path,
    );
  }
  final scheduler = BackupSchedulerService(
    db: db,
    backup: backup,
    secretStore: secretStore,
    clock: () => clock.now,
    notify:
        ({required String title, required String body, int id = 48721}) async {
          notifications.add((title: title, body: body));
          return true;
        },
  );
  return _Harness(
    tempDir: tempDir,
    db: db,
    secretStore: secretStore,
    backup: backup,
    scheduler: scheduler,
    clock: clock,
    primary: primary,
    secondary: secondary,
    tertiary: tertiary,
    notifications: notifications,
  );
}

void main() {
  group('Проверка и статус резервных копий', () {
    test('verifyBackup расшифровывает копию без записи в БД и отклоняет ошибки', () async {
      final h = await _createHarness(configureStorage: true);
      try {
        await h.db.updateSettings(
          const AppSettingsCompanion(batteryThreshold: Value(37)),
        );
        await h.db.setKv('custom_key', 'custom_value');
        await h.db.upsertContactRecord(
          ContactRecordsCompanion.insert(
            id: 'contact-1',
            displayName: const Value('Алиса'),
            updatedAt: DateTime.utc(2026, 12, 20),
          ),
        );
        await h.secretStore.write('vault.master.key.v1', 'vault-secret-value');

        const passphrase = 'correct-passphrase-123';
        final created = await h.backup.createBackup(passphrase: passphrase);

        // Меняем данные после создания копии: проверка не должна их откатывать.
        await h.db.updateSettings(
          const AppSettingsCompanion(batteryThreshold: Value(88)),
        );
        await h.db.setKv('custom_key', 'changed_after_backup');

        final verified = await h.backup.verifyBackup(
          filePath: created.primaryPath,
          passphrase: passphrase,
        );
        expect(verified.valid, isTrue);
        expect(verified.deviceName, 'Test-PC');
        expect(verified.appVersion, '2.3.1');
        expect(verified.createdAt, isNotNull);
        expect(verified.formatVersion, BackupService.formatVersion);
        expect(verified.tableCounts['contact_records'], 1);
        expect(verified.tableCounts.containsKey('app_settings'), isTrue);
        expect(
          verified.tableCounts.keys.toSet(),
          BackupService.backupTables.toSet(),
        );
        expect(verified.totalRows, greaterThan(0));
        expect(verified.vaultSecretsCount, greaterThanOrEqualTo(1));

        // База не изменилась после проверки.
        expect((await h.db.getSettings()).batteryThreshold, 88);
        expect(await h.db.getKv('custom_key'), 'changed_after_backup');
        final contacts = await h.db.getContactRecords();
        expect(contacts.map((row) => row.id), contains('contact-1'));

        await expectLater(
          h.backup.verifyBackup(
            filePath: created.primaryPath,
            passphrase: 'wrong-passphrase-456',
          ),
          throwsA(isA<BackupException>()),
        );

        final corrupted = File(p.join(h.tempDir.path, 'corrupted.lsyncbackup'));
        await corrupted.writeAsString('{not-json');
        await expectLater(
          h.backup.verifyBackup(
            filePath: corrupted.path,
            passphrase: passphrase,
          ),
          throwsA(isA<BackupException>()),
        );

        final wrongFormat = File(p.join(h.tempDir.path, 'other.lsyncbackup'));
        await wrongFormat.writeAsString('{"format":"other"}');
        await expectLater(
          h.backup.verifyBackup(
            filePath: wrongFormat.path,
            passphrase: passphrase,
          ),
          throwsA(isA<BackupException>()),
        );

        await expectLater(
          h.backup.verifyBackup(
            filePath: p.join(h.tempDir.path, 'missing.lsyncbackup'),
            passphrase: passphrase,
          ),
          throwsA(isA<BackupException>()),
        );
      } finally {
        await h.dispose();
      }
    });

    test('отклоняет резервную копию с заниженным PBKDF2 (v3.1)', () async {
      final h = await _createHarness();
      try {
        const passphrase = 'correct-passphrase-123';
        final created = await h.backup.createBackup(passphrase: passphrase);
        final raw = jsonDecode(
          await File(created.primaryPath).readAsString(),
        ) as Map<String, dynamic>;
        raw['iterations'] = 1000;
        final weak = File(p.join(h.tempDir.path, 'weak.lsyncbackup'));
        await weak.writeAsString(jsonEncode(raw));
        await expectLater(
          h.backup.verifyBackup(filePath: weak.path, passphrase: passphrase),
          throwsA(isA<BackupException>()),
        );
        await expectLater(
          h.backup.restoreBackup(filePath: weak.path, passphrase: passphrase),
          throwsA(isA<BackupException>()),
        );
      } finally {
        await h.dispose();
      }
    });

    test(
      'storageStatus показывает три хранилища и не создаёт отсутствующие папки',
      () async {
        final h = await _createHarness();
        try {
          final initial = await h.backup.storageStatus();
          expect(initial.destinations, hasLength(3));
          expect(initial.destinations.map((d) => d.id).toList(), <String>[
            'primary',
            'secondary',
            'tertiary',
          ]);
          expect(initial.configuredCount, 1);
          expect(initial.healthyCount, 0);
          expect(initial.isComplete, isFalse);
          expect(initial.latestAt, isNull);
          expect(initial.destinations[0].configured, isTrue);
          expect(initial.destinations[0].exists, isFalse);
          expect(initial.destinations[0].healthy, isFalse);
          expect(initial.destinations[1].configured, isFalse);
          expect(initial.destinations[2].configured, isFalse);
          // Статус только читает: директории не создаются.
          expect(await h.primary.exists(), isFalse);

          await h.backup.configure(
            secondaryDir: h.secondary.path,
            tertiaryDir: h.tertiary.path,
          );
          final configured = await h.backup.storageStatus();
          expect(configured.configuredCount, 3);
          expect(configured.healthyCount, 0);
          expect(configured.isComplete, isFalse);
          expect(await h.secondary.exists(), isFalse);
          expect(await h.tertiary.exists(), isFalse);

          final created = await h.backup.createBackup(
            passphrase: 'correct-passphrase-123',
          );
          final healthy = await h.backup.storageStatus();
          expect(healthy.configuredCount, 3);
          expect(healthy.healthyCount, 3);
          expect(healthy.isComplete, isTrue);
          expect(healthy.latestAt, isNotNull);
          for (final destination in healthy.destinations) {
            expect(destination.configured, isTrue);
            expect(destination.exists, isTrue);
            expect(destination.healthy, isTrue);
            expect(destination.backupCount, 1);
            expect(destination.latestFileName, created.fileName);
            expect(destination.latestAt, isNotNull);
          }
        } finally {
          await h.dispose();
        }
      },
    );
  });

  group('BackupSchedulerService: конфигурация и фраза', () {
    test('loadConfig/saveConfig и copyWith нормализуют значения', () async {
      final h = await _createHarness();
      try {
        final defaults = await h.scheduler.loadConfig();
        expect(defaults.enabled, isFalse);
        expect(defaults.daysMask, 0x7F);
        expect(defaults.minuteOfDay, 180);
        expect(defaults.reminderEnabled, isTrue);
        expect(defaults.hasAnyDay, isTrue);

        await h.scheduler.saveConfig(
          const BackupScheduleConfig(
            enabled: true,
            daysMask: 0,
            minuteOfDay: 5000,
            reminderEnabled: false,
          ),
        );
        final normalized = await h.scheduler.loadConfig();
        expect(normalized.enabled, isTrue);
        expect(normalized.daysMask, 0x7F);
        expect(normalized.minuteOfDay, 1439);
        expect(normalized.reminderEnabled, isFalse);

        await h.scheduler.saveConfig(
          const BackupScheduleConfig(
            enabled: true,
            daysMask: 0xFF,
            minuteOfDay: -10,
          ),
        );
        final masked = await h.scheduler.loadConfig();
        expect(masked.daysMask, 0x7F);
        expect(masked.minuteOfDay, 0);
        expect(masked.reminderEnabled, isTrue);

        await h.scheduler.saveConfig(
          const BackupScheduleConfig(
            enabled: false,
            daysMask: 0x05,
            minuteOfDay: 90,
            reminderEnabled: false,
          ),
        );
        final custom = await h.scheduler.loadConfig();
        expect(custom.enabled, isFalse);
        expect(custom.daysMask, 0x05);
        expect(custom.minuteOfDay, 90);
        expect(custom.reminderEnabled, isFalse);
        expect(custom.hasAnyDay, isTrue);

        final copied = custom.copyWith(
          enabled: true,
          daysMask: 0,
          minuteOfDay: 600,
          reminderEnabled: true,
        );
        expect(copied.enabled, isTrue);
        expect(copied.daysMask, 0);
        expect(copied.hasAnyDay, isFalse);
        expect(copied.minuteOfDay, 600);
        expect(copied.reminderEnabled, isTrue);
        expect(copied.copyWith().daysMask, 0);
      } finally {
        await h.dispose();
      }
    });

    test(
      'setStoredPassphrase проверяет длину, сохраняет и удаляет фразу',
      () async {
        final h = await _createHarness();
        try {
          expect(await h.scheduler.hasStoredPassphrase(), isFalse);
          await expectLater(
            h.scheduler.setStoredPassphrase('short'),
            throwsA(isA<BackupException>()),
          );
          expect(await h.scheduler.hasStoredPassphrase(), isFalse);
          expect(
            await h.secretStore.read(
              BackupSchedulerService.passphraseSecretKey,
            ),
            isNull,
          );

          await h.scheduler.setStoredPassphrase('  long-enough-passphrase  ');
          expect(await h.scheduler.hasStoredPassphrase(), isTrue);
          expect(
            await h.secretStore.read(
              BackupSchedulerService.passphraseSecretKey,
            ),
            'long-enough-passphrase',
          );

          await h.scheduler.setStoredPassphrase(null);
          expect(await h.scheduler.hasStoredPassphrase(), isFalse);
          expect(
            await h.secretStore.read(
              BackupSchedulerService.passphraseSecretKey,
            ),
            isNull,
          );

          await h.scheduler.setStoredPassphrase('another-passphrase');
          expect(await h.scheduler.hasStoredPassphrase(), isTrue);
          await h.scheduler.setStoredPassphrase('   ');
          expect(await h.scheduler.hasStoredPassphrase(), isFalse);
        } finally {
          await h.dispose();
        }
      },
    );
  });

  group('BackupSchedulerService: расписание и tick', () {
    test('isDue учитывает день недели, слот и последний запуск', () async {
      final h = await _createHarness(start: DateTime(2026, 12, 21, 9, 0));
      try {
        // 21 декабря 2026 — понедельник; бит Пн = 1.
        const mondayConfig = BackupScheduleConfig(
          enabled: true,
          daysMask: 1,
          minuteOfDay: 600,
          reminderEnabled: false,
        );
        expect(
          await h.scheduler.isDue(
            DateTime(2026, 12, 21, 11),
            config: const BackupScheduleConfig(
              enabled: false,
              daysMask: 1,
              minuteOfDay: 600,
            ),
          ),
          isFalse,
        );
        expect(
          await h.scheduler.isDue(
            DateTime(2026, 12, 21, 11),
            config: const BackupScheduleConfig(
              enabled: true,
              daysMask: 0,
              minuteOfDay: 600,
            ),
          ),
          isFalse,
        );
        // Вторник не выбран, запусков ещё не было.
        expect(
          await h.scheduler.isDue(
            DateTime(2026, 12, 22, 11),
            config: mondayConfig,
          ),
          isFalse,
        );
        // Понедельник до слота, запусков не было.
        expect(
          await h.scheduler.isDue(
            DateTime(2026, 12, 21, 9, 59),
            config: mondayConfig,
          ),
          isFalse,
        );
        // Понедельник после слота, запусков не было.
        expect(
          await h.scheduler.isDue(
            DateTime(2026, 12, 21, 10, 0),
            config: mondayConfig,
          ),
          isTrue,
        );
        // После запуска в день слота повторно не пора.
        await h.db.setKv(
          KvKeys.backupScheduleLastRunAt,
          '${DateTime(2026, 12, 21, 10, 5).millisecondsSinceEpoch}',
        );
        expect(
          await h.scheduler.isDue(
            DateTime(2026, 12, 21, 12, 0),
            config: mondayConfig,
          ),
          isFalse,
        );
        // Следующий понедельник — снова пора (через сохранённый конфиг).
        await h.scheduler.saveConfig(mondayConfig);
        expect(await h.scheduler.isDue(DateTime(2026, 12, 28, 10, 1)), isTrue);
        // Пропущенный слот (последний запуск 10 дней назад) — догоняем.
        await h.db.setKv(
          KvKeys.backupScheduleLastRunAt,
          '${DateTime(2026, 12, 12, 10, 0).millisecondsSinceEpoch}',
        );
        expect(
          await h.scheduler.isDue(
            DateTime(2026, 12, 22, 8, 0),
            config: mondayConfig,
          ),
          isTrue,
        );
        // Ровно в момент слота после прошлого запуска — пора.
        await h.scheduler.saveConfig(
          const BackupScheduleConfig(
            enabled: true,
            daysMask: 1,
            minuteOfDay: 600,
            reminderEnabled: false,
          ),
        );
        expect(await h.scheduler.isDue(DateTime(2026, 12, 21, 10, 0)), isTrue);
      } finally {
        await h.dispose();
      }
    });

    test(
      'tick создаёт плановую копию и не повторяет её в тот же день',
      () async {
        final h = await _createHarness(
          start: DateTime(2026, 12, 21, 10, 5),
          configureStorage: true,
        );
        try {
          await h.scheduler.saveConfig(
            const BackupScheduleConfig(
              enabled: true,
              daysMask: 1,
              minuteOfDay: 600,
              reminderEnabled: false,
            ),
          );
          await h.scheduler.setStoredPassphrase('planned-passphrase-123');

          final first = await h.scheduler.tick();
          expect(first.outcome, BackupScheduleOutcome.completed);
          expect(first.backup, isNotNull);
          expect(first.backup!.fileName, isNotEmpty);
          expect(await h.backup.listBackups(), hasLength(1));
          final lastRunRaw = await h.db.getKv(KvKeys.backupScheduleLastRunAt);
          expect(lastRunRaw, isNotNull);
          expect(
            int.parse(lastRunRaw!),
            h.clock.now.toUtc().millisecondsSinceEpoch,
          );
          expect(h.notifications, isEmpty);

          h.clock.now = DateTime(2026, 12, 21, 11, 0);
          final second = await h.scheduler.tick();
          expect(second.outcome, BackupScheduleOutcome.notDue);
          expect(second.backup, isNull);
          expect(await h.backup.listBackups(), hasLength(1));

          // Следующий понедельник — новая копия.
          h.clock.now = DateTime(2026, 12, 28, 10, 1);
          final third = await h.scheduler.tick();
          expect(third.outcome, BackupScheduleOutcome.completed);
          expect(await h.backup.listBackups(), hasLength(2));
        } finally {
          await h.dispose();
        }
      },
    );

    test('tick без сохранённой фразы возвращает missingPassphrase и уведомляет', () async {
      final h = await _createHarness(
        start: DateTime(2026, 12, 21, 10, 5),
        configureStorage: true,
      );
      try {
        await h.scheduler.saveConfig(
          const BackupScheduleConfig(
            enabled: true,
            daysMask: 1,
            minuteOfDay: 600,
            reminderEnabled: false,
          ),
        );
        final result = await h.scheduler.tick();
        expect(result.outcome, BackupScheduleOutcome.missingPassphrase);
        expect(result.backup, isNull);
        expect(await h.backup.listBackups(), isEmpty);
        expect(await h.db.getKv(KvKeys.backupScheduleLastRunAt), isNull);
        expect(h.notifications, hasLength(1));
        expect(h.notifications.first.title, 'LAN Sync: резервная копия');
        expect(
          h.notifications.first.body,
          contains('не сохранена парольная фраза'),
        );

        // Повторный tick в тот же день не спамит уведомлением.
        final again = await h.scheduler.tick();
        expect(again.outcome, BackupScheduleOutcome.missingPassphrase);
        expect(h.notifications, hasLength(1));

        // После сохранения фразы копия создаётся без ожидания следующей недели.
        await h.scheduler.setStoredPassphrase('planned-passphrase-123');
        final after = await h.scheduler.tick();
        expect(after.outcome, BackupScheduleOutcome.completed);
        expect(await h.backup.listBackups(), hasLength(1));
      } finally {
        await h.dispose();
      }
    });

    test(
      'tick при ошибке createBackup пишет в журнал и не раскрывает фразу',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'lansync_backup_sched_err_',
        );
        final db = AppDatabase(NativeDatabase.memory());
        try {
          final secretStore = InMemorySecretStore();
          final crypto = CryptoService(secretStore: secretStore);
          final clock = _TestClock(DateTime(2026, 12, 21, 10, 5));
          final notifications = <_Notification>[];
          final failingBackup = BackupService(
            db: db,
            crypto: crypto,
            deviceName: 'Test-PC',
            appVersion: '2.3.1',
            secretStore: secretStore,
            primaryDirProvider: () async =>
                throw const FileSystemException('Нет доступа к диску'),
            clock: () => clock.now,
          );
          final scheduler = BackupSchedulerService(
            db: db,
            backup: failingBackup,
            secretStore: secretStore,
            clock: () => clock.now,
            notify:
                ({
                  required String title,
                  required String body,
                  int id = 48721,
                }) async {
                  notifications.add((title: title, body: body));
                  return true;
                },
          );
          await scheduler.saveConfig(
            const BackupScheduleConfig(
              enabled: true,
              daysMask: 1,
              minuteOfDay: 600,
              reminderEnabled: false,
            ),
          );
          const phrase = 'super-secret-passphrase-987';
          await scheduler.setStoredPassphrase(phrase);

          final result = await scheduler.tick();
          expect(result.outcome, BackupScheduleOutcome.error);
          expect(result.backup, isNull);
          expect(result.message, isNotNull);
          expect(result.message, contains('Ошибка плановой резервной копии'));
          expect(result.message!, isNot(contains(phrase)));
          expect(await db.getKv(KvKeys.backupScheduleLastRunAt), isNull);

          final logs = await db.getLogs();
          expect(logs, isNotEmpty);
          expect(
            logs.any(
              (log) =>
                  log.category == 'system' &&
                  log.direction == 'backup' &&
                  log.status == 'error' &&
                  log.message.contains('Ошибка плановой резервной копии'),
            ),
            isTrue,
          );
          for (final log in logs) {
            expect(log.message, isNot(contains(phrase)));
          }
          expect(result.reminderSent, isTrue);
          expect(notifications, hasLength(1));
          expect(notifications.first.title, 'LAN Sync: ошибка резервной копии');
          expect(
            notifications.first.body,
            contains('Ошибка плановой резервной копии'),
          );
          expect(notifications.first.body, isNot(contains(phrase)));

          // Повторный tick в тот же день не повторяет уведомление об ошибке.
          final again = await scheduler.tick();
          expect(again.outcome, BackupScheduleOutcome.error);
          expect(again.reminderSent, isFalse);
          expect(notifications, hasLength(1));
        } finally {
          await db.close();
          try {
            await tempDir.delete(recursive: true);
          } catch (_) {}
        }
      },
    );

    test(
      'tick отправляет напоминание не чаще раза в день и уважает настройку',
      () async {
        final h = await _createHarness(start: DateTime(2026, 12, 21, 9, 0));
        try {
          // Расписание выключено по умолчанию, напоминание включено, копий нет.
          final first = await h.scheduler.tick();
          expect(first.outcome, BackupScheduleOutcome.disabled);
          expect(first.reminderSent, isTrue);
          expect(h.notifications, hasLength(1));
          expect(h.notifications.first.title, 'LAN Sync: резервная копия');
          expect(
            h.notifications.first.body,
            contains('Резервная копия ещё не создавалась'),
          );
          expect(await h.db.getKv(KvKeys.backupReminderLastAt), isNotNull);

          // Повторный tick в тот же день — без нового уведомления.
          final second = await h.scheduler.tick();
          expect(second.reminderSent, isFalse);
          expect(h.notifications, hasLength(1));

          // На следующий день копии всё ещё нет — снова напоминаем.
          h.clock.now = DateTime(2026, 12, 22, 9, 0);
          final third = await h.scheduler.tick();
          expect(third.reminderSent, isTrue);
          expect(h.notifications, hasLength(2));

          // Копия создана только что — напоминание не отправляется.
          await h.db.setKv(
            KvKeys.backupLastAt,
            '${h.clock.now.toUtc().millisecondsSinceEpoch}',
          );
          h.clock.now = DateTime(2026, 12, 23, 9, 0);
          final fresh = await h.scheduler.tick();
          expect(fresh.reminderSent, isFalse);
          expect(h.notifications, hasLength(2));

          // Больше 7 дней без копии — снова напоминаем.
          h.clock.now = DateTime(2027, 1, 3, 9, 0);
          final stale = await h.scheduler.tick();
          expect(stale.reminderSent, isTrue);
          expect(h.notifications, hasLength(3));
          expect(
            h.notifications.last.body,
            contains('Давно не создавалась резервная копия'),
          );

          // Выключенное напоминание не отправляется.
          await h.scheduler.saveConfig(
            const BackupScheduleConfig(enabled: false, reminderEnabled: false),
          );
          h.clock.now = DateTime(2027, 1, 4, 9, 0);
          final off = await h.scheduler.tick();
          expect(off.outcome, BackupScheduleOutcome.disabled);
          expect(off.reminderSent, isFalse);
          expect(h.notifications, hasLength(3));
        } finally {
          await h.dispose();
        }
      },
    );

    test('reminderOverride подменяет отправку напоминания', () async {
      final h = await _createHarness(start: DateTime(2026, 12, 21, 9, 0));
      try {
        final overrides = <String>[];
        final scheduler = BackupSchedulerService(
          db: h.db,
          backup: h.backup,
          secretStore: h.secretStore,
          clock: () => h.clock.now,
          notify:
              ({
                required String title,
                required String body,
                int id = 48721,
              }) async {
                h.notifications.add((title: title, body: body));
                return true;
              },
          reminderOverride: (title, body) async {
            overrides.add('$title: $body');
          },
        );
        final result = await scheduler.tick();
        expect(result.reminderSent, isTrue);
        expect(overrides, hasLength(1));
        expect(h.notifications, isEmpty);
      } finally {
        await h.dispose();
      }
    });
  });
}
