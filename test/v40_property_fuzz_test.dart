import 'dart:math';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/diagnostics/log_export_service.dart';
import 'package:lan_sync/core/utils/path_sanitizer.dart';
import 'package:lan_sync/sync/background/background_resume_service.dart';
import 'package:lan_sync/sync/background/battery_diagnostics_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Property/fuzz v4.0: редактор секретов', () {
    test(
      'redactLine идемпотентен и никогда не бросает на случайных строках',
      () {
        final random = Random(424242);
        const alphabet =
            'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789'
            ' :;="\'{}[]&?/\\@._-+=,!№()\n\r\t';
        const samples = <String>[
          'token=abc',
          'password: "qwerty123456789012345"',
          'Authorization: Bearer a.b.c',
          'https://u:p@host/x?token=t',
          '-----BEGIN PRIVATE KEY-----\nAAAA\n-----END PRIVATE KEY-----',
        ];
        for (var i = 0; i < 300; i++) {
          final length = random.nextInt(160);
          final buffer = StringBuffer();
          for (var j = 0; j < length; j++) {
            buffer.write(alphabet[random.nextInt(alphabet.length)]);
          }
          final input = i < samples.length ? samples[i] : buffer.toString();
          final first = LogSecretRedactor.redactLine(input);
          final second = LogSecretRedactor.redactLine(first);
          expect(second, first, reason: 'строка #$i: $input');
          expect(first, isNot(contains('\n')));
          expect(LogSecretRedactor.looksRedacted(first), isTrue);
          // Многострочный редактор сохраняет число строк.
          final multi = '$first\n$first';
          expect(LogSecretRedactor.redact(multi), '$first\n$first');
        }
      },
    );

    test('секреты в ключах с разным регистром и пробелами маскируются', () {
      final out = LogSecretRedactor.redactLine(
        'PASSWD = topsecret1234567890123456 API-KEY: abcdefghijklmnopqrstuvwxyz '
        'private_key=0123456789abcdef0123456789abcdef',
      );
      expect(out, isNot(contains('topsecret')));
      expect(out, isNot(contains('abcdefghijklmnop')));
      expect(out, isNot(contains('0123456789abcdef')));
    });
  });

  group('Property: диагностика батареи', () {
    test('score всегда 0..100, рекомендации согласованы с issues', () {
      final random = Random(77);
      const brands = <String>[
        'Google',
        'Xiaomi',
        'HUAWEI',
        'samsung',
        'OnePlus',
        'Unknown',
        '',
      ];
      for (var i = 0; i < 200; i++) {
        final info = BackgroundRestrictionInfo(
          manufacturer: brands[random.nextInt(brands.length)],
          brand: brands[random.nextInt(brands.length)],
          model: 'M$i',
          sdkInt: 28 + random.nextInt(10),
          ignoringBatteryOptimizations: random.nextBool(),
          powerSaveMode: random.nextBool(),
          backgroundRestricted: random.nextBool(),
          isAndroid: true,
          readable: true,
        );
        final report = BatteryDiagnosticsService.evaluate(info);
        expect(report.score, inInclusiveRange(0, 100));
        expect(report.recommendations.length, report.issues.length);
        expect(
          report.recommendations.map((r) => r.code).toSet(),
          report.issues.toSet(),
        );
        if (report.healthy) {
          expect(report.score, 100);
        }
      }
    });
  });

  group('Property: PathSanitizer', () {
    test('sanitizeRelativePath не пропускает .. и абсолютные пути', () {
      final random = Random(1337);
      const parts = <String>[
        '..',
        '.',
        'docs',
        'a',
        'C:',
        'con',
        'Фото',
        'x y',
        '',
        '/',
        '\\',
        '...',
        'nul',
      ];
      for (var i = 0; i < 400; i++) {
        final count = 1 + random.nextInt(5);
        final raw = List<String>.generate(
          count,
          (_) => parts[random.nextInt(parts.length)],
        ).join('/');
        final safe = PathSanitizer.sanitizeRelativePath(raw).sanitizedPath;
        expect(safe, isNot(contains('..')));
        expect(safe.startsWith('/'), isFalse);
        expect(safe.startsWith('\\'), isFalse);
        if (safe.isNotEmpty) {
          expect(PathSanitizer.isSafeRelativePath(safe), isTrue);
        }
      }
    });
  });

  group('Property: BackgroundResumeService', () {
    test('случайные записи истории не приводят к исключениям', () async {
      final db = AppDatabase(NativeDatabase.memory());
      try {
        final random = Random(2026);
        final statuses = <String>[
          'completed',
          'failed',
          'active',
          'cancelled',
          'queued',
        ];
        final errors = <String>[
          '',
          'Передача прервана перезапуском приложения',
          'таймаут',
        ];
        for (var i = 0; i < 12; i++) {
          final now = DateTime.utc(2026, 12, 29, 4, i);
          await db.upsertTransferHistory(
            TransferHistoryCompanion.insert(
              id: 'r$i',
              peerId: Value('p${i % 3}'),
              peerName: const Value('Peer'),
              fileName: Value('f$i.bin'),
              status: Value(statuses[random.nextInt(statuses.length)]),
              error: Value(errors[random.nextInt(errors.length)]),
              incoming: Value(random.nextBool()),
              localPath: Value('/nonexistent/f$i.bin'),
              remoteRelativePath: Value(i.isEven ? 'docs/f$i.bin' : ''),
              startedAt: now,
              updatedAt: now,
            ),
          );
        }
        // Сервис вызываем через публичный API, проверяя устойчивость.
        final service = BackgroundResumeService(
          db: db,
          hasConnection: (_) async => true,
          retryTransfer: (_) async => true,
        );
        final report = await service.resumeInterrupted(force: true);
        expect(report.candidates, greaterThanOrEqualTo(0));
        expect(report.resumed + report.failed, report.candidates);
      } finally {
        await db.close();
      }
    });
  });
}
