import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart' hide EnginePhase;
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/database/db_encryption.dart';
import 'package:lan_sync/core/health/health_check_service.dart';
import 'package:lan_sync/core/health/self_healing_service.dart';
import 'package:lan_sync/core/models/enums.dart';
import 'package:lan_sync/core/models/file_models.dart';
import 'package:lan_sync/network/diagnostics/network_diagnostics_service.dart';
import 'package:lan_sync/network/discovery/discovery_service.dart';
import 'package:lan_sync/network/transport/peer_lookup.dart';
import 'package:lan_sync/network/transport/transport_server.dart';
import 'package:lan_sync/vault/passwords/password_vault_service.dart';

final DateTime _fixedNow = DateTime.utc(2026, 12, 23, 12);

class _HealthEnv {
  _HealthEnv({
    required this.db,
    required this.diagnostics,
    required this.selfHealing,
    required this.vault,
  });

  final AppDatabase db;
  final NetworkDiagnosticsService diagnostics;
  final SelfHealingService selfHealing;
  final PasswordVaultService vault;

  static Future<_HealthEnv> create({
    required AppDatabase db,
    required Directory tempDir,
  }) async {
    final store = InMemorySecretStore();
    final crypto = CryptoService(secretStore: store);
    final discovery = DiscoveryService(
      db: db,
      crypto: crypto,
      localName: 'PC',
      localPlatform: 'windows',
      port: 48720,
    );
    final server = TransportServer(
      crypto: crypto,
      localName: 'PC',
      localPlatform: 'windows',
      lookupPairedPeer: (deviceId) => lookupPairedPeer(db, deviceId),
      onPairChannel: (_) async {},
      port: 48720,
    );
    final diagnostics = NetworkDiagnosticsService(
      db: db,
      discovery: discovery,
      server: server,
    );
    final selfHealing = SelfHealingService(
      db: db,
      clock: () => _fixedNow,
      tempDirProvider: () async => tempDir,
    );
    final vault = PasswordVaultService(
      db: db,
      crypto: crypto,
      secretStore: store,
    );
    return _HealthEnv(
      db: db,
      diagnostics: diagnostics,
      selfHealing: selfHealing,
      vault: vault,
    );
  }
}

HealthCheckService _buildService(
  _HealthEnv env, {
  DbEncryptionStatus encryption = const DbEncryptionStatus(
    encrypted: true,
    cipher: '4.6.1',
  ),
  String appVersion = '2.3.0',
  DateTime? now,
  Future<int?> Function()? freeSpace,
  Future<NetworkDiagnosticReport> Function()? network,
  Future<SelfHealReport> Function()? selfHeal,
  Future<PasswordHealthReport> Function()? vaultHealth,
  Future<bool> Function()? vaultInitialized,
  Future<SyncEngineSnapshot?> Function()? syncState,
}) {
  final clockNow = now ?? _fixedNow;
  return HealthCheckService(
    db: env.db,
    diagnostics: env.diagnostics,
    selfHealing: env.selfHealing,
    encryption: encryption,
    vault: env.vault,
    appVersion: appVersion,
    freeSpaceBytesProvider: freeSpace ?? () async => 10 * 1024 * 1024 * 1024,
    networkReportProvider:
        network ??
        () async => NetworkDiagnosticReport(
          generatedAt: clockNow,
          summary: 'Сеть готова',
          items: const <DiagnosticItem>[
            DiagnosticItem(
              title: 'Wi-Fi подключение',
              level: DiagnosticLevel.ok,
              details: 'IP: 192.168.1.5',
            ),
            DiagnosticItem(
              title: 'TCP-порт 48720',
              level: DiagnosticLevel.ok,
              details: 'Порт свободен',
            ),
          ],
        ),
    selfHealRunner:
        selfHeal ??
        () async => SelfHealReport(
          checkedAt: clockNow,
          issues: const <String>[],
          repaired: 0,
          dbIntegrityOk: true,
        ),
    vaultHealthProvider:
        vaultHealth ??
        () async => const PasswordHealthReport(
          totalEntries: 5,
          weakEntries: 0,
          emptyEntries: 0,
          reusedEntries: 0,
          reusedGroups: 0,
          minimumLength: 12,
        ),
    vaultInitializedProvider: vaultInitialized ?? () async => true,
    syncStateProvider: syncState,
    clock: () => clockNow,
  );
}

HealthCheckItem? _itemById(HealthCheckReport report, String id) {
  for (final item in report.items) {
    if (item.id == id) {
      return item;
    }
  }
  return null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('HealthCheckService', () {
    test('полный отчёт: все пункты в порядке', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final tempDir = await Directory.systemTemp.createTemp('lansync_health_');
      try {
        final env = await _HealthEnv.create(db: db, tempDir: tempDir);
        await db.setKv(
          KvKeys.selfHealLastAt,
          '${_fixedNow.subtract(const Duration(days: 1)).millisecondsSinceEpoch}',
        );
        await db.setKv(
          KvKeys.backupLastAt,
          '${_fixedNow.subtract(const Duration(days: 2)).millisecondsSinceEpoch}',
        );
        await db.setKv(KvKeys.updateChannel, 'beta');
        await db.upsertPairedDevice(
          name: 'Pixel 9',
          platform: 'android',
          publicKey: 'public-key-1',
          pairedAt: _fixedNow.subtract(const Duration(days: 3)),
        );
        var selfHealCalls = 0;
        final service = _buildService(
          env,
          selfHeal: () async {
            selfHealCalls++;
            return SelfHealReport(
              checkedAt: _fixedNow,
              issues: const <String>[],
              repaired: 0,
              dbIntegrityOk: true,
            );
          },
        );

        final report = await service.runCheck();

        // runCheck не должен запускать самовосстановление.
        expect(selfHealCalls, 0);
        expect(report.items.map((item) => item.id).toList(), <String>[
          'db_encryption',
          'self_heal',
          'net_0',
          'net_1',
          'paired_devices',
          'backup',
          'vault',
          'storage',
          'version',
        ]);
        expect(report.errorCount, 0);
        expect(report.warningCount, 0);
        expect(report.okCount, report.items.length);
        expect(report.isHealthy, isTrue);

        final encryption = _itemById(report, 'db_encryption')!;
        expect(encryption.status, HealthStatus.ok);
        expect(encryption.summary, 'SQLCipher активен');
        expect(encryption.details, contains('4.6.1'));

        final paired = _itemById(report, 'paired_devices')!;
        expect(paired.status, HealthStatus.ok);
        expect(paired.summary, 'Сопряжено устройств: 1');
        expect(paired.details, contains('Pixel 9'));
        expect(paired.details, contains('android'));

        final vault = _itemById(report, 'vault')!;
        expect(vault.status, HealthStatus.ok);
        expect(vault.summary, 'Пароли в порядке');
        expect(vault.details, contains('Записей: 5'));

        final storage = _itemById(report, 'storage')!;
        expect(storage.status, HealthStatus.ok);
        expect(storage.details, contains('10.00 ГБ'));

        final version = _itemById(report, 'version')!;
        expect(version.status, HealthStatus.ok);
        expect(version.summary, 'LAN Sync v2.3.0');
        expect(version.details, contains('beta'));

        final text = report.toPlainText();
        expect(text, contains('LAN Sync — проверка здоровья'));
        expect(
          text,
          contains('[OK] Шифрование базы данных — SQLCipher активен'),
        );
        expect(text, contains('Сопряжено устройств: 1'));
        expect(text, isNot(contains('[ОШИБКА]')));
        expect(text, isNot(contains('[!]')));
      } finally {
        await db.close();
        await tempDir.delete(recursive: true);
      }
    });

    test('отчёт отражает предупреждения и ошибки', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final tempDir = await Directory.systemTemp.createTemp('lansync_health_');
      try {
        final env = await _HealthEnv.create(db: db, tempDir: tempDir);
        await db.setKv(
          KvKeys.backupLastAt,
          '${_fixedNow.subtract(const Duration(days: 10)).millisecondsSinceEpoch}',
        );
        final service = _buildService(
          env,
          encryption: const DbEncryptionStatus(
            encrypted: false,
            warning: 'SQLCipher недоступен в этой сборке',
          ),
          network: () async => NetworkDiagnosticReport(
            generatedAt: _fixedNow,
            summary: 'Есть ошибки сети',
            items: const <DiagnosticItem>[
              DiagnosticItem(
                title: 'Wi-Fi подключение',
                level: DiagnosticLevel.ok,
                details: 'IP: 192.168.1.5',
              ),
              DiagnosticItem(
                title: 'Доверенная Wi-Fi сеть',
                level: DiagnosticLevel.warning,
                details: 'Сеть не в списке доверенных',
                hint: 'Добавьте сеть в доверенные',
              ),
              DiagnosticItem(
                title: 'TCP-порт 48720',
                level: DiagnosticLevel.error,
                details: 'Порт занят другой программой',
                hint: 'Запустите сервер LAN Sync',
              ),
            ],
          ),
          vaultInitialized: () async => true,
          vaultHealth: () async => const PasswordHealthReport(
            totalEntries: 4,
            weakEntries: 2,
            emptyEntries: 0,
            reusedEntries: 1,
            reusedGroups: 1,
            minimumLength: 12,
          ),
          freeSpace: () async => 100 * 1024 * 1024,
        );

        final report = await service.runCheck();

        final encryption = _itemById(report, 'db_encryption')!;
        expect(encryption.status, HealthStatus.warning);
        expect(encryption.summary, 'SQLCipher недоступен');
        expect(
          encryption.details,
          contains('SQLCipher недоступен в этой сборке'),
        );
        expect(encryption.hint, contains('Надёжность'));

        final selfHeal = _itemById(report, 'self_heal')!;
        expect(selfHeal.status, HealthStatus.warning);
        expect(selfHeal.summary, 'Ещё не выполнялось');

        expect(_itemById(report, 'net_0')!.status, HealthStatus.ok);
        final netWarning = _itemById(report, 'net_1')!;
        expect(netWarning.status, HealthStatus.warning);
        expect(netWarning.summary, 'Предупреждение');
        expect(netWarning.details, contains('не в списке доверенных'));
        expect(netWarning.hint, 'Добавьте сеть в доверенные');
        final netError = _itemById(report, 'net_2')!;
        expect(netError.status, HealthStatus.error);
        expect(netError.summary, 'Ошибка');
        expect(netError.hint, 'Запустите сервер LAN Sync');

        final paired = _itemById(report, 'paired_devices')!;
        expect(paired.status, HealthStatus.warning);
        expect(paired.summary, 'Нет сопряжённых устройств');
        expect(paired.hint, isNotNull);

        final backup = _itemById(report, 'backup')!;
        expect(backup.status, HealthStatus.warning);
        expect(backup.summary, 'Копия устарела');
        expect(backup.details, contains('10 дн. назад'));

        final vault = _itemById(report, 'vault')!;
        expect(vault.status, HealthStatus.warning);
        expect(vault.summary, 'Слабых: 2, повторяющихся: 1');
        expect(vault.details, contains('Записей: 4'));

        final storage = _itemById(report, 'storage')!;
        expect(storage.status, HealthStatus.error);
        expect(storage.summary, 'Критически мало места');
        expect(storage.details, contains('100.0 МБ'));

        final version = _itemById(report, 'version')!;
        expect(version.status, HealthStatus.ok);
        expect(version.details, contains('stable'));

        expect(report.errorCount, 2);
        expect(report.warningCount, 6);
        expect(report.okCount, 2);
        expect(report.isHealthy, isFalse);

        final text = report.toPlainText();
        expect(text, contains('[ОШИБКА] TCP-порт 48720 — Ошибка'));
        expect(text, contains('[!] Резервная копия 3-2-1 — Копия устарела'));
        expect(text, contains('Подсказка: Запустите сервер LAN Sync'));
        expect(text, contains('Ошибок: 2 · Предупреждений: 6 · В порядке: 2'));
      } finally {
        await db.close();
        await tempDir.delete(recursive: true);
      }
    });

    test('пороги свободного места и отсутствие данных', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final tempDir = await Directory.systemTemp.createTemp('lansync_health_');
      try {
        final env = await _HealthEnv.create(db: db, tempDir: tempDir);
        int? freeBytes = 100 * 1024 * 1024;
        final service = _buildService(env, freeSpace: () async => freeBytes);

        var report = await service.runCheck();
        expect(_itemById(report, 'storage')!.status, HealthStatus.error);

        freeBytes = 1024 * 1024 * 1024;
        report = await service.runCheck();
        final warning = _itemById(report, 'storage')!;
        expect(warning.status, HealthStatus.warning);
        expect(warning.summary, 'Мало свободного места');
        expect(warning.details, contains('1.00 ГБ'));

        freeBytes = 5 * 1024 * 1024 * 1024;
        report = await service.runCheck();
        expect(_itemById(report, 'storage')!.status, HealthStatus.ok);

        freeBytes = null;
        report = await service.runCheck();
        final unknown = _itemById(report, 'storage')!;
        expect(unknown.status, HealthStatus.warning);
        expect(unknown.summary, 'Не удалось определить');
      } finally {
        await db.close();
        await tempDir.delete(recursive: true);
      }
    });

    test('Vault: не создан, ошибка анализа и слабые пароли', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final tempDir = await Directory.systemTemp.createTemp('lansync_health_');
      try {
        final env = await _HealthEnv.create(db: db, tempDir: tempDir);
        var initialized = false;
        var healthCalls = 0;
        PasswordHealthReport health = const PasswordHealthReport(
          totalEntries: 3,
          weakEntries: 1,
          emptyEntries: 0,
          reusedEntries: 0,
          reusedGroups: 0,
          minimumLength: 12,
        );
        final service = _buildService(
          env,
          vaultInitialized: () async => initialized,
          vaultHealth: () async {
            healthCalls++;
            return health;
          },
        );

        var report = await service.runCheck();
        var vault = _itemById(report, 'vault')!;
        expect(vault.status, HealthStatus.warning);
        expect(vault.summary, 'Хранилище паролей не создано');
        expect(healthCalls, 0);

        initialized = true;
        health = const PasswordHealthReport(
          totalEntries: 3,
          weakEntries: 0,
          emptyEntries: 0,
          reusedEntries: 0,
          reusedGroups: 0,
          minimumLength: 12,
          error: 'Не удалось расшифровать записи',
        );
        report = await service.runCheck();
        vault = _itemById(report, 'vault')!;
        expect(vault.status, HealthStatus.warning);
        expect(vault.summary, 'Не удалось проверить пароли');
        expect(vault.details, contains('Не удалось расшифровать записи'));

        health = const PasswordHealthReport(
          totalEntries: 3,
          weakEntries: 1,
          emptyEntries: 0,
          reusedEntries: 0,
          reusedGroups: 0,
          minimumLength: 12,
        );
        report = await service.runCheck();
        vault = _itemById(report, 'vault')!;
        expect(vault.status, HealthStatus.warning);
        expect(vault.summary, 'Слабых: 1, повторяющихся: 0');
        expect(healthCalls, 2);

        health = const PasswordHealthReport(
          totalEntries: 3,
          weakEntries: 0,
          emptyEntries: 0,
          reusedEntries: 0,
          reusedGroups: 0,
          minimumLength: 12,
        );
        report = await service.runCheck();
        vault = _itemById(report, 'vault')!;
        expect(vault.status, HealthStatus.ok);
        expect(vault.summary, 'Пароли в порядке');
        expect(vault.details, contains('Записей: 3'));
      } finally {
        await db.close();
        await tempDir.delete(recursive: true);
      }
    });

    test('устойчивость к исключениям провайдеров', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final tempDir = await Directory.systemTemp.createTemp('lansync_health_');
      try {
        final env = await _HealthEnv.create(db: db, tempDir: tempDir);
        final service = _buildService(
          env,
          network: () async => throw StateError('network down'),
          freeSpace: () async => throw StateError('disk fail'),
          vaultHealth: () async => throw StateError('vault fail'),
        );

        final report = await service.runCheck();

        expect(report.items.map((item) => item.id).toList(), <String>[
          'db_encryption',
          'self_heal',
          'net_error',
          'paired_devices',
          'backup',
          'vault',
          'storage',
          'version',
        ]);

        final netError = _itemById(report, 'net_error')!;
        expect(netError.status, HealthStatus.error);
        expect(netError.summary, 'Проверка не выполнена');
        expect(netError.details, contains('network down'));

        final vault = _itemById(report, 'vault')!;
        expect(vault.status, HealthStatus.error);
        expect(vault.details, contains('vault fail'));

        final storage = _itemById(report, 'storage')!;
        expect(storage.status, HealthStatus.error);
        expect(storage.summary, 'Проверка не выполнена');
        expect(storage.details, contains('Проверка не выполнена'));
        expect(storage.details, contains('disk fail'));

        // Остальные проверки не пострадали.
        expect(_itemById(report, 'db_encryption')!.status, HealthStatus.ok);
        expect(_itemById(report, 'version')!.status, HealthStatus.ok);
        expect(report.errorCount, 3);
      } finally {
        await db.close();
        await tempDir.delete(recursive: true);
      }
    });

    test('sync_engine: ok / warning / error / stalled и детали', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final tempDir = await Directory.systemTemp.createTemp('lansync_health_');
      try {
        final env = await _HealthEnv.create(db: db, tempDir: tempDir);
        await db.setKv(
          KvKeys.selfHealLastAt,
          '${_fixedNow.subtract(const Duration(days: 1)).millisecondsSinceEpoch}',
        );
        await db.setKv(
          KvKeys.backupLastAt,
          '${_fixedNow.subtract(const Duration(days: 2)).millisecondsSinceEpoch}',
        );
        await db.upsertPairedDevice(
          name: 'Pixel 9',
          platform: 'android',
          publicKey: 'public-key-1',
          pairedAt: _fixedNow.subtract(const Duration(days: 3)),
        );
        var snapshot = SyncEngineSnapshot(
          phase: EnginePhase.idle,
          lastProgressAt: _fixedNow.subtract(const Duration(minutes: 1)),
        );
        final service = _buildService(env, syncState: () async => snapshot);

        var report = await service.runCheck();
        expect(
          report.items.map((item) => item.id).toList(),
          contains('sync_engine'),
        );
        expect(report.items.last.id, 'sync_engine');
        var item = _itemById(report, 'sync_engine')!;
        expect(item.status, HealthStatus.ok);
        expect(item.summary, 'Синхронизация в порядке');
        expect(item.details, contains('Фаза: Готово'));
        expect(item.details, contains('Последний прогресс'));

        snapshot = SyncEngineSnapshot(
          phase: EnginePhase.paused,
          paused: true,
          pauseReason: 'Пауза пользователя',
          lastProgressAt: _fixedNow,
        );
        report = await service.runCheck();
        item = _itemById(report, 'sync_engine')!;
        expect(item.status, HealthStatus.warning);
        expect(item.summary, 'Синхронизация на паузе');
        expect(item.details, contains('Пауза пользователя'));

        snapshot = const SyncEngineSnapshot(phase: EnginePhase.noPeer);
        report = await service.runCheck();
        item = _itemById(report, 'sync_engine')!;
        expect(item.status, HealthStatus.warning);
        expect(item.summary, 'Нет сопряжённого устройства');

        snapshot = SyncEngineSnapshot(
          phase: EnginePhase.waitingForCharge,
          lastError: 'Низкий заряд',
        );
        report = await service.runCheck();
        item = _itemById(report, 'sync_engine')!;
        expect(item.status, HealthStatus.warning);
        expect(item.summary, 'Ожидание зарядки');
        expect(item.details, contains('Низкий заряд'));

        snapshot = SyncEngineSnapshot(
          phase: EnginePhase.error,
          lastError: 'Таймаут передачи: нет прогресса 5 мин',
          lastProgressAt: _fixedNow.subtract(const Duration(minutes: 6)),
        );
        report = await service.runCheck();
        item = _itemById(report, 'sync_engine')!;
        expect(item.status, HealthStatus.error);
        expect(item.summary, 'Ошибка синхронизации');
        expect(item.details, contains('Таймаут передачи: нет прогресса 5 мин'));

        snapshot = SyncEngineSnapshot(
          phase: EnginePhase.idle,
          stalled: true,
          stallReason: 'Таймаут синхронизации: нет прогресса 15 мин',
          lastError: 'Таймаут синхронизации: нет прогресса 15 мин',
          lastProgressAt: _fixedNow.subtract(const Duration(minutes: 16)),
        );
        report = await service.runCheck();
        item = _itemById(report, 'sync_engine')!;
        expect(item.status, HealthStatus.error);
        expect(item.summary, 'Обнаружено зависание синхронизации');
        expect(
          item.details,
          contains('Таймаут синхронизации: нет прогресса 15 мин'),
        );
        expect(report.toPlainText(), contains('Обнаружено зависание'));

        // Провайдер вернул null — предупреждение, отчёт не падает.
        final nullService = _buildService(env, syncState: () async => null);
        report = await nullService.runCheck();
        item = _itemById(report, 'sync_engine')!;
        expect(item.status, HealthStatus.warning);
        expect(item.summary, 'Состояние недоступно');

        // Исключение провайдера превращается в error-пункт.
        final failing = _buildService(
          env,
          syncState: () async => throw StateError('sync boom'),
        );
        report = await failing.runCheck();
        item = _itemById(report, 'sync_engine')!;
        expect(item.status, HealthStatus.error);
        expect(item.summary, 'Проверка не выполнена');
        expect(item.details, contains('sync boom'));
      } finally {
        await db.close();
        await tempDir.delete(recursive: true);
      }
    });

    test(
      'runSelfHealing вызывает runner, пишет журнал и пробрасывает ошибку',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        final tempDir = await Directory.systemTemp.createTemp(
          'lansync_health_',
        );
        try {
          final env = await _HealthEnv.create(db: db, tempDir: tempDir);
          var calls = 0;
          final service = _buildService(
            env,
            selfHeal: () async {
              calls++;
              return SelfHealReport(
                checkedAt: _fixedNow,
                issues: const <String>['Файл из индекса отсутствует на диске'],
                repaired: 2,
                dbIntegrityOk: true,
              );
            },
          );

          final result = await service.runSelfHealing();
          expect(calls, 1);
          expect(result.repaired, 2);
          expect(result.issues.length, 1);
          expect(result.dbIntegrityOk, isTrue);
          expect(result.isHealthy, isFalse);

          final logs = await db.getLogs();
          final entry = logs.firstWhere(
            (log) => log.fileName == 'Проверка здоровья',
          );
          expect(entry.category, 'system');
          expect(entry.direction, 'local');
          expect(entry.status, 'success');
          expect(entry.message, contains('исправлено 2'));
          final logsBefore = logs.length;

          final failing = _buildService(
            env,
            selfHeal: () async => throw StateError('heal boom'),
          );
          await expectLater(
            failing.runSelfHealing(),
            throwsA(isA<StateError>()),
          );
          expect((await db.getLogs()).length, logsBefore);
        } finally {
          await db.close();
          await tempDir.delete(recursive: true);
        }
      },
    );
  });
}
