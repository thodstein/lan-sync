import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/diagnostics/log_export_service.dart';
import 'package:lan_sync/sync/background/background_resume_service.dart';
import 'package:lan_sync/sync/background/battery_diagnostics_service.dart';
import 'package:path/path.dart' as p;

void main() {
  group('BatteryDiagnosticsService', () {
    test('нечитаемая среда — здоровый отчёт без обращений к каналу', () async {
      var called = false;
      final service = BatteryDiagnosticsService(
        androidOverride: false,
        nativeReader: () async {
          called = true;
          return <String, dynamic>{'brand': 'Xiaomi'};
        },
      );
      final report = await service.diagnose();
      expect(called, isFalse);
      expect(report.healthy, isTrue);
      expect(report.score, 100);
      expect(report.info.readable, isFalse);
    });

    test('Xiaomi + батарея + энергосбережение + Android 15', () async {
      final service = BatteryDiagnosticsService(
        nativeReader: () async => <String, dynamic>{
          'manufacturer': 'Xiaomi',
          'brand': 'Redmi',
          'model': 'Note',
          'sdkInt': 35,
          'ignoringBatteryOptimizations': false,
          'powerSaveMode': true,
          'backgroundRestricted': false,
        },
      );
      final report = await service.diagnose();
      expect(report.info.readable, isTrue);
      expect(report.info.manufacturer, 'Xiaomi');
      expect(report.issues, contains(BackgroundIssueCode.aggressiveOem));
      expect(
        report.issues,
        contains(BackgroundIssueCode.batteryOptimizationIgnoredMissing),
      );
      expect(report.issues, contains(BackgroundIssueCode.powerSaveMode));
      expect(report.issues, contains(BackgroundIssueCode.dataSyncLimit));
      expect(report.score, 35);
      expect(report.recommendations.length, 4);
      expect(
        report.recommendations.map((r) => r.actionUrl),
        contains('lansync://settings/oem'),
      );
    });

    test('полностью разрешённый фон на обычном устройстве — 100', () async {
      final service = BatteryDiagnosticsService(
        nativeReader: () async => <String, dynamic>{
          'manufacturer': 'Google',
          'brand': 'google',
          'sdkInt': 34,
          'ignoringBatteryOptimizations': true,
          'powerSaveMode': false,
          'backgroundRestricted': false,
        },
      );
      final report = await service.diagnose();
      expect(report.healthy, isTrue);
      expect(report.score, 100);
      expect(report.issues, isEmpty);
    });

    test('фоновая активность ограничена — критичное предупреждение', () async {
      final info = const BackgroundRestrictionInfo(
        manufacturer: 'Samsung',
        brand: 'samsung',
        sdkInt: 36,
        ignoringBatteryOptimizations: true,
        backgroundRestricted: true,
        isAndroid: true,
        readable: true,
      );
      final report = BatteryDiagnosticsService.evaluate(info);
      expect(report.issues, contains(BackgroundIssueCode.backgroundRestricted));
      expect(report.issues, contains(BackgroundIssueCode.aggressiveOem));
      expect(report.score, 45);
    });

    test('исключение при чтении канала не роняет диагностику', () async {
      final service = BatteryDiagnosticsService(
        androidOverride: true,
        nativeReader: () async => throw StateError('нет канала'),
      );
      final report = await service.diagnose();
      expect(report.info.readable, isFalse);
      expect(report.healthy, isTrue);
    });

    test('Json-сериализация и разбор', () {
      final info = BackgroundRestrictionInfo.fromMap(<String, dynamic>{
        'manufacturer': 'Huawei',
        'brand': 'HONOR',
        'model': 'X',
        'sdkInt': 34.0,
        'ignoringBatteryOptimizations': true,
        'powerSaveMode': true,
        'backgroundRestricted': true,
      });
      final round = BackgroundRestrictionInfo.fromMap(info.toJson());
      expect(round.brand, 'HONOR');
      expect(round.sdkInt, 34);
      expect(round.powerSaveMode, isTrue);
      expect(BatteryDiagnosticsService.isAggressiveOem(info), isTrue);
    });
  });

  group('BackgroundResumeService', () {
    late AppDatabase db;
    late Directory tempDir;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      tempDir = await Directory.systemTemp.createTemp('lansync-resume-test');
    });

    tearDown(() async {
      await db.close();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    TransferHistoryCompanion row({
      required String id,
      required String peerId,
      required String status,
      required bool incoming,
      String error = '',
      String localPath = '',
      String remotePath = '',
      DateTime? updatedAt,
    }) {
      final now = updatedAt ?? DateTime.utc(2026, 12, 29, 4);
      return TransferHistoryCompanion(
        id: Value(id),
        peerId: Value(peerId),
        peerName: const Value('Phone'),
        fileName: const Value('file.bin'),
        category: const Value('documents'),
        receivedBytes: const Value(10),
        totalBytes: const Value(100),
        incoming: Value(incoming),
        status: Value(status),
        error: Value(error),
        sha256: const Value('abc'),
        localPath: Value(localPath),
        remoteRelativePath: Value(remotePath),
        startedAt: Value(now.subtract(const Duration(seconds: 5))),
        updatedAt: Value(now),
      );
    }

    test('возобновляет прерванную загрузку и скачивание', () async {
      final file = File(p.join(tempDir.path, 'upload.bin'));
      await file.writeAsBytes(<int>[1, 2, 3]);
      await db.upsertTransferHistory(
        row(
          id: 'up',
          peerId: 'peer-a',
          status: 'failed',
          incoming: false,
          error: 'Передача прервана перезапуском приложения',
          localPath: file.path,
        ),
      );
      await db.upsertTransferHistory(
        row(
          id: 'down',
          peerId: 'peer-b',
          status: 'active',
          incoming: true,
          remotePath: 'docs/file.bin',
        ),
      );
      final retried = <String>[];
      final service = BackgroundResumeService(
        db: db,
        hasConnection: (peerId) async => true,
        retryTransfer: (id) async {
          retried.add(id);
          return true;
        },
        clock: () => DateTime.utc(2026, 12, 29, 4, 10),
      );
      final report = await service.resumeInterrupted();
      expect(report.candidates, 2);
      expect(report.resumed, 2);
      expect(report.failed, 0);
      expect(retried, containsAll(<String>['up', 'down']));
      // Повторный проход сразу — guard не даёт мгновенно повторять.
      final second = await service.resumeInterrupted();
      expect(second.candidates, 0);
      expect(second.skipped, 2);
    });

    test('пропускает без соединения, без файла и при запрете сети', () async {
      await db.upsertTransferHistory(
        row(
          id: 'nofile',
          peerId: 'p1',
          status: 'active',
          incoming: false,
          localPath: p.join(tempDir.path, 'missing.bin'),
        ),
      );
      await db.upsertTransferHistory(
        row(
          id: 'offline',
          peerId: 'p2',
          status: 'active',
          incoming: true,
          remotePath: 'x.bin',
        ),
      );
      final retried = <String>[];
      final service = BackgroundResumeService(
        db: db,
        hasConnection: (peerId) async => peerId == 'p2' ? false : true,
        retryTransfer: (id) async {
          retried.add(id);
          return true;
        },
      );
      final report = await service.resumeInterrupted();
      expect(report.candidates, 0);
      expect(report.skipped, 2);
      expect(retried, isEmpty);

      final blocked = BackgroundResumeService(
        db: db,
        hasConnection: (peerId) async => true,
        retryTransfer: (id) async => true,
        networkAllowed: () async => false,
      );
      final report2 = await blocked.resumeInterrupted();
      expect(report2.candidates, 0);
    });

    test(
      'ошибка/ложный возврат retryTransfer учитываются как failed',
      () async {
        await db.upsertTransferHistory(
          row(
            id: 'fail1',
            peerId: 'p',
            status: 'active',
            incoming: true,
            remotePath: 'a.bin',
          ),
        );
        await db.upsertTransferHistory(
          row(
            id: 'fail2',
            peerId: 'p',
            status: 'active',
            incoming: true,
            remotePath: 'b.bin',
          ),
        );
        final service = BackgroundResumeService(
          db: db,
          hasConnection: (peerId) async => true,
          retryTransfer: (id) async {
            if (id == 'fail1') {
              return false;
            }
            throw StateError('сбой');
          },
        );
        final report = await service.resumeInterrupted();
        expect(report.candidates, 2);
        expect(report.failed, 2);
        expect(report.resumed, 0);
      },
    );

    test('cohooledown истёк — повторная попытка разрешена', () async {
      await db.upsertTransferHistory(
        row(
          id: 'retry-after',
          peerId: 'p',
          status: 'active',
          incoming: true,
          remotePath: 'a.bin',
        ),
      );
      var now = DateTime.utc(2026, 12, 29, 4);
      var ok = false;
      final service = BackgroundResumeService(
        db: db,
        hasConnection: (peerId) async => true,
        retryTransfer: (id) async => ok,
        clock: () => now,
      );
      expect((await service.resumeInterrupted()).failed, 1);
      now = now.add(const Duration(minutes: 3));
      ok = true;
      final report = await service.resumeInterrupted();
      expect(report.resumed, 1);
    });
  });

  group('Локальная диагностика и экспорт журнала', () {
    test('редактор скрывает пароли, токены, JWT, URL userinfo, PEM', () {
      const raw =
          'Authorization: Bearer abc.def.ghi token=secret123 '
          '{"password":"p@ss","api_key":"k"} '
          'https://user:pass@example.com/x?token=abc&ok=1 '
          'eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.abcdefghijklmnop '
          '-----BEGIN PRIVATE KEY-----\nMIIE...\n-----END PRIVATE KEY-----';
      final redacted = LogSecretRedactor.redactLine(raw);
      expect(redacted, isNot(contains('secret123')));
      expect(redacted, isNot(contains('p@ss')));
      expect(redacted, isNot(contains('user:pass')));
      expect(redacted, isNot(contains('eyJhbGci')));
      expect(redacted, isNot(contains('MIIE')));
      expect(redacted, contains('ok=1'));
      expect(LogSecretRedactor.looksRedacted(redacted), isTrue);
    });

    test('редактор маскирует seed/восстановительную фразу и пустые строки', () {
      expect(LogSecretRedactor.redact(''), '');
      final out = LogSecretRedactor.redact(
        'seed phrase: alpha beta gamma\nобычная строка',
      );
      expect(out, isNot(contains('alpha beta')));
      expect(out, contains('обычная строка'));
    });

    test('каталог ошибок классифицирует типовые сбои', () {
      expect(
        DiagnosticErrorCatalog.classify('host key mismatch')!.code,
        'AUTH_HOST_KEY',
      );
      expect(
        DiagnosticErrorCatalog.classify('SHA-256 не совпадает')!.code,
        'CHECKSUM_MISMATCH',
      );
      expect(
        DiagnosticErrorCatalog.classify('No space left on device')!.code,
        'DISK_FULL',
      );
      expect(
        DiagnosticErrorCatalog.classify('операция timeout')!.code,
        'TIMEOUT',
      );
      expect(
        DiagnosticErrorCatalog.classify('manifest signature invalid')!.code,
        'UPDATE_SIGNATURE',
      );
      expect(
        DiagnosticErrorCatalog.classify('path traversal detected')!.code,
        'PATH_BLOCKED',
      );
      expect(
        DiagnosticErrorCatalog.classify('cloud_limit exceeded')!.code,
        'CLOUD_LIMIT',
      );
      expect(DiagnosticErrorCatalog.classify('ok', status: 'success'), isNull);
    });

    test('экспорт читает журнал, редактирует секреты и коды ошибок', () async {
      final db = AppDatabase(NativeDatabase.memory());
      try {
        await db.addLog(
          category: 'system',
          fileName: 'test',
          direction: 'backup',
          status: 'error',
          message: 'Authorization: Bearer top-secret-token SHA-256 mismatch',
        );
        await db.addLog(
          category: 'system',
          fileName: 'ok-file',
          direction: 'sync',
          status: 'success',
          message: 'Всё хорошо token=hidden-value',
        );
        final service = LogExportService(
          db: db,
          appVersion: '4.0.0',
          deviceName: 'PC',
          clock: () => DateTime.utc(2026, 12, 29),
        );
        final export = await service.buildExport(
          extra: <String, dynamic>{
            'relay': 'wss://relay.example/ws?token=extra-secret',
            'count': 2,
          },
        );
        expect(export.entries.length, 2);
        final text = export.toPrettyJson();
        expect(text, isNot(contains('top-secret-token')));
        expect(text, isNot(contains('hidden-value')));
        expect(text, isNot(contains('extra-secret')));
        expect(text, contains('CHECKSUM_MISMATCH'));
        expect(export.issues.first['code'], 'CHECKSUM_MISMATCH');
        expect(export.issues.first['count'], 1);
        expect(export.toJson()['format'], 'lansync-diagnostics');
      } finally {
        await db.close();
      }
    });
  });
}
