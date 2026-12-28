import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/backup/backup_service.dart';
import 'package:lan_sync/core/backup/incremental_backup_service.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:path/path.dart' as p;

const String _passphrase = 'chain-passphrase-123';
const String _newPassphrase = 'chain-passphrase-new-456';
const String _legacyPassphrase = 'legacy-backup-pass-789';
const String _deviceName = 'Test PC';
const String _appVersion = '3.10.0';

class _TestClock {
  DateTime now = DateTime.utc(2026, 12, 29, 10, 0, 0);

  DateTime call() => now;

  void advance([Duration duration = const Duration(seconds: 1)]) {
    now = now.add(duration);
  }
}

class _Harness {
  _Harness({
    required this.tempDir,
    required this.primaryDir,
    required this.db,
    required this.secretStore,
    required this.crypto,
    required this.clock,
    required this.backup,
    required this.incremental,
  });

  final Directory tempDir;
  final Directory primaryDir;
  final AppDatabase db;
  final InMemorySecretStore secretStore;
  final CryptoService crypto;
  final _TestClock clock;
  final BackupService backup;
  final IncrementalBackupService incremental;
  bool _disposed = false;

  static Future<_Harness> create({
    int maxFileBytes = IncrementalBackupService.defaultMaxFileBytes,
  }) async {
    final tempDir = await Directory.systemTemp.createTemp('lansync_chain_');
    final primaryDir = Directory(p.join(tempDir.path, 'backups'));
    await primaryDir.create(recursive: true);
    final db = AppDatabase(NativeDatabase.memory());
    final secretStore = InMemorySecretStore();
    final crypto = CryptoService(secretStore: secretStore);
    final clock = _TestClock();
    final backup = BackupService(
      db: db,
      crypto: crypto,
      deviceName: _deviceName,
      appVersion: _appVersion,
      secretStore: secretStore,
      primaryDirProvider: () async => primaryDir,
      clock: clock.call,
    );
    final incremental = IncrementalBackupService(
      db: db,
      crypto: crypto,
      backupService: backup,
      deviceName: _deviceName,
      appVersion: _appVersion,
      secretStore: secretStore,
      clock: clock.call,
      maxFileBytes: maxFileBytes,
    );
    return _Harness(
      tempDir: tempDir,
      primaryDir: primaryDir,
      db: db,
      secretStore: secretStore,
      crypto: crypto,
      clock: clock,
      backup: backup,
      incremental: incremental,
    );
  }

  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    await db.close();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  }
}

Future<void> _deleteKv(AppDatabase db, String key) async {
  await db.customStatement(
    'DELETE FROM key_value_store WHERE key = ?',
    <Object?>[key],
  );
}

Future<void> _insertRule(
  AppDatabase db,
  int id,
  String category, {
  String sourcePath = '',
}) async {
  await db.customStatement(
    'INSERT OR REPLACE INTO sync_rules '
    '(id, category, source_path, target_subpath, direction, enabled, '
    'sync_deletions) VALUES (?, ?, ?, ?, ?, ?, ?)',
    <Object?>[
      id,
      category,
      sourcePath.isEmpty ? '/src/$id' : sourcePath,
      '',
      'bidirectional',
      1,
      0,
    ],
  );
}

Future<void> _deleteRule(AppDatabase db, int id) async {
  await db.customStatement('DELETE FROM sync_rules WHERE id = ?', <Object?>[
    id,
  ]);
}

Future<List<int>> _ruleIds(AppDatabase db) async {
  // В новой БД Drift уже есть правила по умолчанию — проверяем только
  // тестовые правила с отдельными категориями.
  final rows = await db
      .customSelect(
        'SELECT id FROM sync_rules '
        "WHERE category LIKE 'test-%' ORDER BY id",
      )
      .get();
  return rows.map((row) => (row.data['id'] as num).toInt()).toList();
}

Future<void> _seedInitialState(AppDatabase db) async {
  await db.updateSettings(
    const AppSettingsCompanion(batteryThreshold: Value(11)),
  );
  await db.setKv('k1', 'v1');
  await db.setKv('k2', 'v2');
  await _insertRule(db, 101, 'test-docs');
}

Future<void> _applyFirstChange(AppDatabase db) async {
  await db.setKv('k1', 'v1b');
  await _deleteKv(db, 'k2');
  await db.setKv('k3', 'v3');
  await db.updateSettings(
    const AppSettingsCompanion(batteryThreshold: Value(33)),
  );
  await _deleteRule(db, 101);
  await _insertRule(db, 102, 'test-photos');
}

Future<void> _applySecondChange(AppDatabase db) async {
  await db.setKv('k1', 'v1c');
  await _deleteKv(db, 'k3');
  await db.updateSettings(
    const AppSettingsCompanion(batteryThreshold: Value(44)),
  );
  await _deleteRule(db, 102);
  await _insertRule(db, 103, 'test-music');
}

Future<void> _expectState1(_Harness h) async {
  expect(await h.db.getKv('k1'), 'v1');
  expect(await h.db.getKv('k2'), 'v2');
  expect(await h.db.getKv('k3'), isNull);
  expect((await h.db.getSettings()).batteryThreshold, 11);
  expect(await _ruleIds(h.db), <int>[101]);
}

Future<void> _expectState2(_Harness h) async {
  expect(await h.db.getKv('k1'), 'v1b');
  expect(await h.db.getKv('k2'), isNull);
  expect(await h.db.getKv('k3'), 'v3');
  expect((await h.db.getSettings()).batteryThreshold, 33);
  expect(await _ruleIds(h.db), <int>[102]);
}

Future<void> _expectState3(_Harness h) async {
  expect(await h.db.getKv('k1'), 'v1c');
  expect(await h.db.getKv('k2'), isNull);
  expect(await h.db.getKv('k3'), isNull);
  expect((await h.db.getSettings()).batteryThreshold, 44);
  expect(await _ruleIds(h.db), <int>[103]);
}

Future<List<BackupChainPoint>> _createThreePointChain(_Harness h) async {
  await _seedInitialState(h.db);
  final p1 = await h.incremental.createIncrementalBackup(
    passphrase: _passphrase,
  );
  h.clock.advance();
  await _applyFirstChange(h.db);
  final p2 = await h.incremental.createIncrementalBackup(
    passphrase: _passphrase,
  );
  h.clock.advance();
  await _applySecondChange(h.db);
  final p3 = await h.incremental.createIncrementalBackup(
    passphrase: _passphrase,
  );
  return <BackupChainPoint>[p1, p2, p3];
}

void main() {
  group('Инкрементальные бэкапы: цепочка и восстановление', () {
    test('полный + 2 инкремента: изменения/добавления/удаления, restore любой точки', () async {
      final h = await _Harness.create();
      addTearDown(h.dispose);
      final points = await _createThreePointChain(h);
      final p1 = points[0];
      final p2 = points[1];
      final p3 = points[2];

      expect(p1.isFull, isTrue);
      expect(p1.sequence, 1);
      expect(p1.parentId, isNull);
      expect(p1.keyEpoch, 1);
      expect(p1.fileName, endsWith('.lsyncfull'));
      expect(p1.filePath, endsWith(p1.fileName));
      expect(await File(p1.filePath).exists(), isTrue);

      expect(p2.isIncremental, isTrue);
      expect(p2.sequence, 2);
      expect(p2.parentId, p1.id);
      expect(p2.fileName, endsWith('.lsyncinc'));
      expect(await File(p2.filePath).exists(), isTrue);
      expect(p2.upsertedRows, greaterThanOrEqualTo(4));
      expect(p2.deletedRows, greaterThanOrEqualTo(2));

      expect(p3.isIncremental, isTrue);
      expect(p3.sequence, 3);
      expect(p3.parentId, p2.id);
      expect(await File(p3.filePath).exists(), isTrue);
      expect(p3.upsertedRows, greaterThanOrEqualTo(3));
      expect(p3.deletedRows, greaterThanOrEqualTo(2));

      final manifestFile = File(
        p.join(h.primaryDir.path, IncrementalBackupService.manifestFileName),
      );
      expect(await manifestFile.exists(), isTrue);
      final manifestRaw = await manifestFile.readAsString();
      expect(manifestRaw, isNot(contains(_passphrase)));
      final manifest = jsonDecode(manifestRaw) as Map<String, dynamic>;
      expect(manifest['format'], IncrementalBackupService.manifestFormat);
      final wraps = manifest['keyWraps'] as List<dynamic>;
      expect(wraps, isNotEmpty);
      for (final rawWrap in wraps) {
        final wrap = rawWrap as Map<String, dynamic>;
        expect(wrap.containsKey('key'), isFalse);
        expect(wrap['iterations'] as int, greaterThanOrEqualTo(100000));
        expect(wrap['wrapped'], isA<String>());
      }

      final listed = await h.incremental.listPoints();
      expect(listed.map((point) => point.id).toList(), <String>[
        p3.id,
        p2.id,
        p1.id,
      ]);
      expect(listed.every((point) => point.filePath.isNotEmpty), isTrue);

      final report = await h.incremental.verifyChain(passphrase: _passphrase);
      expect(report.valid, isTrue);
      expect(report.points, 3);
      expect(report.brokenPointId, isNull);
      expect(report.error, isNull);
      expect(report.pointIds, <String>[p1.id, p2.id, p3.id]);
      expect(report.counts['key_value_store'], greaterThanOrEqualTo(2));
      expect(report.totalRows, greaterThan(0));

      final restore3 = await h.incremental.restorePoint(
        pointId: p3.id,
        passphrase: _passphrase,
      );
      expect(restore3.pointId, p3.id);
      expect(restore3.dryRun, isFalse);
      expect(restore3.rowsRestored, greaterThan(0));
      await _expectState3(h);

      final restore2 = await h.incremental.restorePoint(
        pointId: p2.id,
        passphrase: _passphrase,
      );
      expect(restore2.pointId, p2.id);
      await _expectState2(h);

      final restore1 = await h.incremental.restorePoint(
        pointId: p1.id,
        passphrase: _passphrase,
      );
      expect(restore1.pointId, p1.id);
      expect(restore1.appliedUpserts, 0);
      expect(restore1.appliedDeletes, 0);
      await _expectState1(h);

      // Пробное восстановление не меняет БД.
      await h.db.setKv('k1', 'marker');
      final dryRun = await h.incremental.restorePoint(
        pointId: p2.id,
        passphrase: _passphrase,
        dryRun: true,
      );
      expect(dryRun.dryRun, isTrue);
      expect(dryRun.rowsRestored, greaterThan(0));
      expect(await h.db.getKv('k1'), 'marker');
      expect((await h.db.getSettings()).batteryThreshold, 11);
      expect(await _ruleIds(h.db), <int>[101]);

      // Повторное реальное восстановление после dry-run.
      await h.incremental.restorePoint(pointId: p2.id, passphrase: _passphrase);
      await _expectState2(h);
    });
  });

  group('Инкрементальные бэкапы: целостность цепочки', () {
    test(
      'неверная фраза: verify false, restore без частичного изменения БД',
      () async {
        final h = await _Harness.create();
        addTearDown(h.dispose);
        final points = await _createThreePointChain(h);

        final report = await h.incremental.verifyChain(
          passphrase: 'wrong-passphrase-999',
        );
        expect(report.valid, isFalse);
        expect(report.error, contains('парольная фраза'));
        expect(report.brokenPointId, points.first.id);
        expect(report.points, 0);

        await h.db.setKv('k1', 'marker');
        await expectLater(
          h.incremental.restorePoint(
            pointId: points.last.id,
            passphrase: 'wrong-passphrase-999',
          ),
          throwsA(
            isA<BackupException>().having(
              (error) => error.message,
              'message',
              contains('парольная фраза'),
            ),
          ),
        );
        expect(await h.db.getKv('k1'), 'marker');
      },
    );

    test(
      'подмена байта и пропажа файла: ошибка без частичного восстановления',
      () async {
        final h = await _Harness.create();
        addTearDown(h.dispose);
        final points = await _createThreePointChain(h);
        final p1 = points[0];
        final p2 = points[1];
        final p3 = points[2];

        // Подменяем байт в инкременте p2.
        final p2File = File(p2.filePath);
        final originalP2 = await p2File.readAsBytes();
        final tampered = List<int>.from(originalP2);
        tampered[tampered.length ~/ 2] ^= 0x01;
        await p2File.writeAsBytes(tampered, flush: true);

        final tamperedReport = await h.incremental.verifyChain(
          passphrase: _passphrase,
        );
        expect(tamperedReport.valid, isFalse);
        expect(tamperedReport.brokenPointId, p2.id);
        expect(tamperedReport.error, contains('Контрольная сумма'));
        expect(tamperedReport.points, 1);
        expect(tamperedReport.pointIds, <String>[p1.id]);

        await h.db.setKv('k1', 'marker-tampered');
        await expectLater(
          h.incremental.restorePoint(pointId: p3.id, passphrase: _passphrase),
          throwsA(isA<BackupException>()),
        );
        expect(await h.db.getKv('k1'), 'marker-tampered');
        await expectLater(
          h.incremental.restorePoint(pointId: p2.id, passphrase: _passphrase),
          throwsA(isA<BackupException>()),
        );
        expect(await h.db.getKv('k1'), 'marker-tampered');

        // Точка до повреждённого инкремента всё ещё восстанавливается.
        await h.incremental.restorePoint(
          pointId: p1.id,
          passphrase: _passphrase,
        );
        await _expectState1(h);

        // Возвращаем файл p2 и удаляем файл p3.
        await p2File.writeAsBytes(originalP2, flush: true);
        final p3File = File(p3.filePath);
        final originalP3 = await p3File.readAsBytes();
        await p3File.delete();

        final missingReport = await h.incremental.verifyChain(
          passphrase: _passphrase,
        );
        expect(missingReport.valid, isFalse);
        expect(missingReport.brokenPointId, p3.id);
        expect(missingReport.error, contains('не найден'));
        expect(missingReport.points, 2);

        await h.db.setKv('k1', 'marker-missing');
        await expectLater(
          h.incremental.restorePoint(pointId: p3.id, passphrase: _passphrase),
          throwsA(
            isA<BackupException>().having(
              (error) => error.message,
              'message',
              contains('не найден'),
            ),
          ),
        );
        expect(await h.db.getKv('k1'), 'marker-missing');

        // Без p3 восстанавливается p2.
        await h.incremental.restorePoint(
          pointId: p2.id,
          passphrase: _passphrase,
        );
        await _expectState2(h);

        // Восстанавливаем файл p3 — цепочка снова валидна.
        await p3File.writeAsBytes(originalP3, flush: true);
        final fixed = await h.incremental.verifyChain(passphrase: _passphrase);
        expect(fixed.valid, isTrue);
        expect(fixed.points, 3);
      },
    );

    test('неизвестная точка и отсутствие цепочки', () async {
      final h = await _Harness.create();
      addTearDown(h.dispose);
      expect(await h.incremental.listPoints(), isEmpty);
      final emptyReport = await h.incremental.verifyChain(
        passphrase: _passphrase,
      );
      expect(emptyReport.valid, isFalse);
      expect(emptyReport.error, contains('не найден'));
      await expectLater(
        h.incremental.restorePoint(
          pointId: '0123456789abcdef',
          passphrase: _passphrase,
        ),
        throwsA(
          isA<BackupException>().having(
            (error) => error.message,
            'message',
            contains('не найдена'),
          ),
        ),
      );
    });
  });

  group('Инкрементальные бэкапы: ретенция, ключи, лимиты', () {
    test('ретенция не рвёт цепочку и удаляет старые полные сегменты целиком', () async {
      final h = await _Harness.create();
      addTearDown(h.dispose);
      await _seedInitialState(h.db);
      final p1 = await h.incremental.createIncrementalBackup(
        passphrase: _passphrase,
      );
      h.clock.advance();
      await _applyFirstChange(h.db);
      final p2 = await h.incremental.createIncrementalBackup(
        passphrase: _passphrase,
      );
      h.clock.advance();
      await _applySecondChange(h.db);
      final p3 = await h.incremental.createIncrementalBackup(
        passphrase: _passphrase,
      );

      // keep = 1, но инкремент p3 зависит от p2 и p1 — ничего не удаляем.
      final firstPrune = await h.incremental.pruneChain(keep: 1);
      expect(firstPrune.removedPointIds, isEmpty);
      expect(firstPrune.keptPointIds, <String>[p1.id, p2.id, p3.id]);
      expect(await File(p1.filePath).exists(), isTrue);
      expect(
        (await h.incremental.verifyChain(passphrase: _passphrase)).valid,
        isTrue,
      );

      // Новая полная точка начинает новый сегмент.
      h.clock.advance();
      await h.db.setKv('k1', 'v4');
      final p4 = await h.incremental.createIncrementalBackup(
        passphrase: _passphrase,
        forceFull: true,
      );
      expect(p4.isFull, isTrue);
      expect(p4.sequence, 4);
      expect(p4.parentId, isNull);
      h.clock.advance();
      await h.db.setKv('k1', 'v5');
      final p5 = await h.incremental.createIncrementalBackup(
        passphrase: _passphrase,
      );
      expect(p5.parentId, p4.id);
      expect(p5.sequence, 5);

      // keep = 2: остаются p4 (полный) + p5 (инкремент), старый сегмент удалён.
      final secondPrune = await h.incremental.pruneChain(keep: 2);
      expect(secondPrune.keptPointIds, <String>[p4.id, p5.id]);
      expect(secondPrune.removedPointIds.toSet(), <String>{
        p1.id,
        p2.id,
        p3.id,
      });
      expect(secondPrune.freedBytes, greaterThan(0));
      expect(await File(p1.filePath).exists(), isFalse);
      expect(await File(p2.filePath).exists(), isFalse);
      expect(await File(p3.filePath).exists(), isFalse);
      expect(await File(p4.filePath).exists(), isTrue);
      expect(await File(p5.filePath).exists(), isTrue);
      final remaining = await h.incremental.listPoints();
      expect(remaining.map((point) => point.id).toList(), <String>[
        p5.id,
        p4.id,
      ]);

      final report = await h.incremental.verifyChain(passphrase: _passphrase);
      expect(report.valid, isTrue);
      expect(report.points, 2);
      await expectLater(
        h.incremental.restorePoint(pointId: p2.id, passphrase: _passphrase),
        throwsA(isA<BackupException>()),
      );
      await h.incremental.restorePoint(pointId: p5.id, passphrase: _passphrase);
      expect(await h.db.getKv('k1'), 'v5');

      // Ещё один инкремент: keep = 1 сохраняет весь сегмент от полного p4.
      h.clock.advance();
      await h.db.setKv('k1', 'v6');
      final p6 = await h.incremental.createIncrementalBackup(
        passphrase: _passphrase,
      );
      final thirdPrune = await h.incremental.pruneChain(keep: 1);
      expect(thirdPrune.removedPointIds, isEmpty);
      expect(thirdPrune.keptPointIds, <String>[p4.id, p5.id, p6.id]);
      expect(
        (await h.incremental.verifyChain(passphrase: _passphrase)).valid,
        isTrue,
      );
      await h.incremental.restorePoint(pointId: p6.id, passphrase: _passphrase);
      expect(await h.db.getKv('k1'), 'v6');
    });

    test(
      'ротация ключа: новая эпоха, старые точки восстанавливаются',
      () async {
        final h = await _Harness.create();
        addTearDown(h.dispose);
        await _seedInitialState(h.db);
        final p1 = await h.incremental.createIncrementalBackup(
          passphrase: _passphrase,
        );
        h.clock.advance();
        await _applyFirstChange(h.db);
        final p2 = await h.incremental.createIncrementalBackup(
          passphrase: _passphrase,
        );
        expect(p1.keyEpoch, 1);
        expect(p2.keyEpoch, 1);

        final manifestFile = File(
          p.join(h.primaryDir.path, IncrementalBackupService.manifestFileName),
        );
        final beforeManifest = await manifestFile.readAsString();

        await expectLater(
          h.incremental.rotateChainKey(passphrase: 'wrong-passphrase-999'),
          throwsA(isA<BackupException>()),
        );
        expect(await manifestFile.readAsString(), beforeManifest);

        final rotation = await h.incremental.rotateChainKey(
          passphrase: _passphrase,
          newPassphrase: _newPassphrase,
        );
        expect(rotation.previousEpoch, 1);
        expect(rotation.newEpoch, 2);
        expect(rotation.passphraseChanged, isTrue);

        final rotatedManifestRaw = await manifestFile.readAsString();
        expect(rotatedManifestRaw, isNot(contains(_passphrase)));
        expect(rotatedManifestRaw, isNot(contains(_newPassphrase)));
        final rotatedManifest =
            jsonDecode(rotatedManifestRaw) as Map<String, dynamic>;
        expect(rotatedManifest['currentKeyEpoch'], 2);
        final wraps = rotatedManifest['keyWraps'] as List<dynamic>;
        for (final rawWrap in wraps) {
          final wrap = rawWrap as Map<String, dynamic>;
          expect(wrap.containsKey('key'), isFalse);
          expect(wrap['iterations'] as int, greaterThanOrEqualTo(100000));
        }

        // Старые точки валидны и новой, и старой фразой.
        expect(
          (await h.incremental.verifyChain(passphrase: _newPassphrase)).valid,
          isTrue,
        );
        expect(
          (await h.incremental.verifyChain(passphrase: _passphrase)).valid,
          isTrue,
        );

        // Новый инкремент — под новой эпохой и новой фразой.
        h.clock.advance();
        await h.db.setKv('k1', 'at-p3');
        final p3 = await h.incremental.createIncrementalBackup(
          passphrase: _newPassphrase,
        );
        expect(p3.keyEpoch, 2);
        expect(p3.parentId, p2.id);

        final newReport = await h.incremental.verifyChain(
          passphrase: _newPassphrase,
        );
        expect(newReport.valid, isTrue);
        expect(newReport.points, 3);

        final oldReport = await h.incremental.verifyChain(
          passphrase: _passphrase,
        );
        expect(oldReport.valid, isFalse);
        expect(oldReport.brokenPointId, p3.id);
        expect(oldReport.points, 2);

        await expectLater(
          h.incremental.createIncrementalBackup(passphrase: _passphrase),
          throwsA(isA<BackupException>()),
        );

        // Новая фраза восстанавливает старую точку.
        await h.incremental.restorePoint(
          pointId: p2.id,
          passphrase: _newPassphrase,
        );
        await _expectState2(h);

        // Старая фраза тоже ещё восстанавливает старую точку (old wraps сохранены).
        await h.incremental.restorePoint(
          pointId: p2.id,
          passphrase: _passphrase,
        );
        await _expectState2(h);

        // Новая точка новой фразой восстанавливается, старой — нет.
        await h.incremental.restorePoint(
          pointId: p3.id,
          passphrase: _newPassphrase,
        );
        expect(await h.db.getKv('k1'), 'at-p3');
        await expectLater(
          h.incremental.restorePoint(pointId: p3.id, passphrase: _passphrase),
          throwsA(isA<BackupException>()),
        );
        expect(await h.db.getKv('k1'), 'at-p3');
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test('ротация ключа без смены фразы создаёт новую эпоху', () async {
      final h = await _Harness.create();
      addTearDown(h.dispose);
      await _seedInitialState(h.db);
      final p1 = await h.incremental.createIncrementalBackup(
        passphrase: _passphrase,
      );
      expect(p1.keyEpoch, 1);
      final rotation = await h.incremental.rotateChainKey(
        passphrase: _passphrase,
      );
      expect(rotation.previousEpoch, 1);
      expect(rotation.newEpoch, 2);
      expect(rotation.passphraseChanged, isFalse);
      h.clock.advance();
      await h.db.setKv('k1', 'v-after-rot');
      final p2 = await h.incremental.createIncrementalBackup(
        passphrase: _passphrase,
      );
      expect(p2.keyEpoch, 2);
      final report = await h.incremental.verifyChain(passphrase: _passphrase);
      expect(report.valid, isTrue);
      expect(report.points, 2);
      await h.incremental.restorePoint(pointId: p2.id, passphrase: _passphrase);
      expect(await h.db.getKv('k1'), 'v-after-rot');
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('лимит размера, временные файлы и cleanupTempFiles', () async {
      final limited = await _Harness.create(maxFileBytes: 64);
      addTearDown(limited.dispose);
      await _seedInitialState(limited.db);
      await expectLater(
        limited.incremental.createIncrementalBackup(passphrase: _passphrase),
        throwsA(
          isA<BackupException>().having(
            (error) => error.message,
            'message',
            contains('лимит'),
          ),
        ),
      );
      final afterLimit = await limited.primaryDir.list().toList();
      expect(
        afterLimit.whereType<File>().where(
          (file) => p.basename(file.path).startsWith('lan-sync-chain-'),
        ),
        isEmpty,
      );
      expect(
        await File(
          p.join(
            limited.primaryDir.path,
            IncrementalBackupService.manifestFileName,
          ),
        ).exists(),
        isFalse,
      );
      expect(await limited.incremental.cleanupTempFiles(), 0);
      await limited.dispose();

      final h = await _Harness.create();
      addTearDown(h.dispose);
      final points = await _createThreePointChain(h);
      final chainPart = File(
        p.join(h.primaryDir.path, 'lan-sync-chain-inc-dead.lsyncinc.part'),
      );
      await chainPart.writeAsString('partial');
      final manifestPart = File(
        p.join(
          h.primaryDir.path,
          '${IncrementalBackupService.manifestFileName}.part',
        ),
      );
      await manifestPart.writeAsString('partial');
      final unrelated = File(p.join(h.primaryDir.path, 'keep-me.txt'));
      await unrelated.writeAsString('keep');

      final removed = await h.incremental.cleanupTempFiles();
      expect(removed, 2);
      expect(await chainPart.exists(), isFalse);
      expect(await manifestPart.exists(), isFalse);
      expect(await unrelated.exists(), isTrue);
      // Рабочие файлы цепочки и манифест не затронуты.
      for (final point in points) {
        expect(await File(point.filePath).exists(), isTrue);
      }
      final report = await h.incremental.verifyChain(passphrase: _passphrase);
      expect(report.valid, isTrue);
      expect(report.points, 3);
      expect(await h.incremental.cleanupTempFiles(), 0);
    });
  });

  group('Совместимость со старым полным .lsyncbackup', () {
    test('старый BackupService.createBackup/restoreBackup работает при наличии цепочки', () async {
      final h = await _Harness.create();
      addTearDown(h.dispose);
      await _seedInitialState(h.db);
      final chainFull = await h.incremental.createIncrementalBackup(
        passphrase: _passphrase,
      );
      await _expectState1(h);

      // Состояние B сохраняем старым полным бэкапом.
      await h.db.setKv('k1', 'legacy-b');
      await h.db.setKv('legacy_only', 'yes');
      await h.db.updateSettings(
        const AppSettingsCompanion(batteryThreshold: Value(77)),
      );
      final legacy = await h.backup.createBackup(passphrase: _legacyPassphrase);
      expect(legacy.fileName, endsWith('.lsyncbackup'));
      expect(await File(legacy.primaryPath).exists(), isTrue);
      final legacyVerify = await h.backup.verifyBackup(
        filePath: legacy.primaryPath,
        passphrase: _legacyPassphrase,
      );
      expect(legacyVerify.valid, isTrue);

      // Состояние C — инкремент цепочки.
      h.clock.advance();
      await h.db.setKv('k1', 'chain-c');
      final chainInc = await h.incremental.createIncrementalBackup(
        passphrase: _passphrase,
      );
      expect(chainInc.parentId, chainFull.id);
      expect(
        (await h.backup.listBackups())
            .map((info) => info.fileName)
            .where((name) => name == legacy.fileName),
        isNotEmpty,
      );
      expect(
        (await h.backup.listBackups())
            .map((info) => info.fileName)
            .where((name) => name.startsWith('lan-sync-chain-')),
        isEmpty,
      );

      // Старое восстановление работает как раньше и не ломает цепочку.
      final legacyRestore = await h.backup.restoreBackup(
        filePath: legacy.primaryPath,
        passphrase: _legacyPassphrase,
      );
      expect(legacyRestore.rowsRestored, greaterThan(0));
      expect(await h.db.getKv('k1'), 'legacy-b');
      expect(await h.db.getKv('legacy_only'), 'yes');
      expect((await h.db.getSettings()).batteryThreshold, 77);
      expect(
        await File(
          p.join(h.primaryDir.path, IncrementalBackupService.manifestFileName),
        ).exists(),
        isTrue,
      );
      final chainReport = await h.incremental.verifyChain(
        passphrase: _passphrase,
      );
      expect(chainReport.valid, isTrue);
      expect(chainReport.points, 2);

      // После старого восстановления точки цепочки по-прежнему работают.
      await h.incremental.restorePoint(
        pointId: chainFull.id,
        passphrase: _passphrase,
      );
      await _expectState1(h);
      await h.incremental.restorePoint(
        pointId: chainInc.id,
        passphrase: _passphrase,
      );
      expect(await h.db.getKv('k1'), 'chain-c');
      expect(await h.db.getKv('legacy_only'), 'yes');

      // И старый бэкап всё ещё восстанавливается повторно.
      await h.backup.restoreBackup(
        filePath: legacy.primaryPath,
        passphrase: _legacyPassphrase,
      );
      expect(await h.db.getKv('k1'), 'legacy-b');
      expect((await h.db.getSettings()).batteryThreshold, 77);
    });
  });
}
