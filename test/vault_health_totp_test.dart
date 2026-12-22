import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/utils/clipboard_port.dart';
import 'package:lan_sync/vault/passwords/password_vault_service.dart';
import 'package:lan_sync/vault/passwords/totp.dart';

void main() {
  group('Аудит надёжности Vault (PasswordHealthReport)', () {
    late AppDatabase db;
    late InMemorySecretStore store;
    late DateTime now;
    late PasswordVaultService vault;

    Future<void> createVault() async {
      db = AppDatabase(NativeDatabase.memory());
      store = InMemorySecretStore();
      now = DateTime.utc(2025, 1, 1, 12);
      vault = PasswordVaultService(
        db: db,
        crypto: CryptoService(secretStore: store),
        secretStore: store,
        clock: () => now,
        recoveryIterations: 1000,
      );
      await vault.createVault();
      await vault.confirmRecoveryKeySaved();
    }

    tearDown(() async {
      vault.dispose();
      await db.close();
    });

    test('находит слабые, пустые, повторяющиеся и устаревшие записи без раскрытия паролей', () async {
      await createVault();
      // Старая надёжная запись: сохранена за 400 дней до проверки.
      final old = await vault.saveEntry(
        title: 'Old',
        username: 'old@example.com',
        password: 'Old-Strong-Password-2020!',
      );
      now = now.add(const Duration(days: 400));
      final weak = await vault.saveEntry(
        title: 'Weak',
        username: 'weak@example.com',
        password: '1234',
      );
      final empty = await vault.saveEntry(
        title: 'Empty',
        username: 'empty@example.com',
        password: '',
      );
      final reuseA = await vault.saveEntry(
        title: 'Reuse A',
        username: 'a@example.com',
        password: 'Correct-Horse-Battery-Staple-1',
      );
      final reuseB = await vault.saveEntry(
        title: 'Reuse B',
        username: 'b@example.com',
        password: 'Correct-Horse-Battery-Staple-1',
      );
      final fresh = await vault.saveEntry(
        title: 'Fresh',
        username: 'fresh@example.com',
        password: 'Fresh-Unique-Password-42',
      );
      final eight = await vault.saveEntry(
        title: 'Eight',
        username: 'eight@example.com',
        password: 'Abcd1234',
      );

      final report = await vault.analyzeHealth(minimumLength: 12);
      expect(report.hasError, isFalse);
      expect(report.totalEntries, 7);
      expect(report.weakEntries, 3); // Weak, Empty, Eight
      expect(report.emptyEntries, 1); // Empty
      expect(report.reusedEntries, 2); // Reuse A + Reuse B
      expect(report.reusedGroups, 1);
      expect(report.oldEntries, 1); // Old (400 дней > 365)
      expect(report.isHealthy, isFalse);
      expect(report.hasIssues, isTrue);
      expect(report.healthScore, closeTo(2 / 7, 1e-9));

      // Одна проблема на запись с приоритетом empty > weak > reused > old,
      // сортировка: weak, empty, reused, old; внутри — по title.
      expect(
        report.issues.map((issue) => '${issue.reason}:${issue.title}'),
        <String>[
          'weak:Eight',
          'weak:Weak',
          'empty:Empty',
          'reused:Reuse A',
          'reused:Reuse B',
          'old:Old',
        ],
      );
      final byId = <String, PasswordHealthIssue>{
        for (final issue in report.issues) issue.entryId: issue,
      };
      expect(byId[weak.id]?.reason, 'weak');
      expect(byId[empty.id]?.reason, 'empty');
      expect(byId[reuseA.id]?.reason, 'reused');
      expect(byId[reuseB.id]?.reason, 'reused');
      expect(byId[old.id]?.reason, 'old');
      expect(byId[old.id]?.updatedAt?.toUtc(), DateTime.utc(2025, 1, 1, 12));
      expect(byId.containsKey(fresh.id), isFalse);
      expect(byId[weak.id]?.username, 'weak@example.com');

      // Пароли не попадают в отчёт/детали проблем.
      final exposed = report.issues
          .expand(
            (issue) => <String>[
              issue.title,
              issue.username,
              issue.reason,
              issue.updatedAt?.toIso8601String() ?? '',
            ],
          )
          .join('\n');
      for (final secret in <String>[
        '1234',
        'Abcd1234',
        'Correct-Horse-Battery-Staple-1',
        'Old-Strong-Password-2020!',
        'Fresh-Unique-Password-42',
      ]) {
        expect(exposed.contains(secret), isFalse);
      }

      // Граница минимальной длины: 8 символов — уже не weak при пороге 8.
      final report8 = await vault.analyzeHealth(minimumLength: 8);
      expect(report8.weakEntries, 2); // Weak + Empty
      expect(report8.emptyEntries, 1);
      expect(report8.reusedGroups, 1);
      expect(report8.reusedEntries, 2);
      expect(report8.oldEntries, 1);
      expect(report8.healthScore, closeTo(3 / 7, 1e-9));
      expect(
        report8.issues.map((issue) => '${issue.reason}:${issue.title}'),
        <String>[
          'weak:Weak',
          'empty:Empty',
          'reused:Reuse A',
          'reused:Reuse B',
          'old:Old',
        ],
      );
      expect(report8.issues.any((issue) => issue.entryId == eight.id), isFalse);
    });

    test('приоритет причин и независимый подсчёт устаревших записей', () async {
      await createVault();
      final oldEmpty = await vault.saveEntry(title: 'Old Empty', password: '');
      final oldShared = await vault.saveEntry(
        title: 'Old Shared',
        password: 'Long-Shared-Password-X',
      );
      final oldWeakReused = await vault.saveEntry(
        title: 'Old Weak',
        password: '1234',
      );
      now = now.add(const Duration(days: 400));
      final newShared = await vault.saveEntry(
        title: 'New Shared',
        password: 'Long-Shared-Password-X',
      );
      final newWeakReused = await vault.saveEntry(
        title: 'New Short',
        password: '1234',
      );

      final report = await vault.analyzeHealth();
      expect(report.totalEntries, 5);
      expect(report.emptyEntries, 1);
      // Old Weak / New Short (weak) + Old Empty (empty тоже weak).
      expect(report.weakEntries, 3);
      expect(report.reusedGroups, 2);
      expect(report.reusedEntries, 4);
      // Все три старые записи учитываются независимо от приоритета причины.
      expect(report.oldEntries, 3);
      final byId = <String, PasswordHealthIssue>{
        for (final issue in report.issues) issue.entryId: issue,
      };
      expect(byId[oldEmpty.id]?.reason, 'empty'); // empty > old
      expect(byId[oldShared.id]?.reason, 'reused'); // reused > old
      expect(byId[oldWeakReused.id]?.reason, 'weak'); // weak > reused > old
      expect(byId[newShared.id]?.reason, 'reused');
      expect(byId[newWeakReused.id]?.reason, 'weak'); // weak > reused
      expect(
        report.issues.map((issue) => '${issue.reason}:${issue.title}'),
        <String>[
          'weak:New Short',
          'weak:Old Weak',
          'empty:Old Empty',
          'reused:New Shared',
          'reused:Old Shared',
        ],
      );
      expect(report.hasIssues, isTrue);
      expect(report.isHealthy, isFalse);
    });

    test('неинициализированный Vault возвращает пустой отчёт без ошибки', () async {
      db = AppDatabase(NativeDatabase.memory());
      store = InMemorySecretStore();
      now = DateTime.utc(2025, 1, 1, 12);
      vault = PasswordVaultService(
        db: db,
        crypto: CryptoService(secretStore: store),
        secretStore: store,
        clock: () => now,
        recoveryIterations: 1000,
      );
      final report = await vault.analyzeHealth();
      expect(report.hasError, isFalse);
      expect(report.totalEntries, 0);
      expect(report.weakEntries, 0);
      expect(report.emptyEntries, 0);
      expect(report.reusedGroups, 0);
      expect(report.reusedEntries, 0);
      expect(report.oldEntries, 0);
      expect(report.issues, isEmpty);
      expect(report.healthScore, 1);
      expect(report.isHealthy, isTrue);
      expect(report.hasIssues, isFalse);
      await expectLater(
        vault.importOtpAuthUri(
          'otpauth://totp/Example:alice?secret=JBSWY3DPEHPK3PXP&issuer=Example',
        ),
        throwsA(isA<VaultException>()),
      );
    });
  });

  group('TOTP: импорт otpauth://', () {
    late AppDatabase db;
    late InMemorySecretStore store;
    late PasswordVaultService vault;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      store = InMemorySecretStore();
      vault = PasswordVaultService(
        db: db,
        crypto: CryptoService(secretStore: store),
        secretStore: store,
        clock: () => DateTime.utc(2025, 1, 1, 12),
        recoveryIterations: 1000,
      );
      await vault.createVault();
      await vault.confirmRecoveryKeySaved();
    });

    tearDown(() async {
      vault.dispose();
      await db.close();
    });

    test('валидная ссылка создаёт TOTP-запись с расшифрованным секретом', () async {
      const uri =
          'otpauth://totp/Example:alice?secret=JBSWY3DPEHPK3PXP&issuer=Example';
      final item = await vault.importOtpAuthUri(uri);
      expect(item.issuer, 'Example');
      expect(item.account, 'alice');
      expect(item.secret, 'JBSWY3DPEHPK3PXP');
      expect(item.algorithm, TotpAlgorithm.sha1);
      expect(item.digits, 6);
      expect(item.period, 30);
      expect(item.title, 'Example');

      final list = await vault.listTotpItems();
      expect(list.length, 1);
      expect(list.single.id, item.id);
      expect(list.single.secret, 'JBSWY3DPEHPK3PXP');
      final fixedNow = DateTime.utc(2025, 1, 1, 12);
      final code = TotpGenerator.generateCode(
        list.single.secret,
        now: fixedNow,
        algorithm: list.single.algorithm,
        digits: list.single.digits,
        period: list.single.period,
      );
      expect(code.length, 6);
      expect(
        code,
        TotpGenerator.generateCode('JBSWY3DPEHPK3PXP', now: fixedNow),
      );

      // Секрет в БД зашифрован (открытый Base32 не хранится).
      final rows = await db.getTotpEntries();
      expect(rows.single.encryptedSecret, isNot(contains('JBSWY3DP')));
    });

    test('невалидные ссылки отклоняются с VaultException', () async {
      for (final raw in <String>[
        'не ссылка',
        'https://example.com/?secret=JBSWY3DPEHPK3PXP',
        'otpauth://hotp/Example:alice?secret=JBSWY3DPEHPK3PXP',
        'otpauth://totp/Example:alice?issuer=Example',
        'otpauth://totp/Example:alice?secret=!!!',
      ]) {
        await expectLater(
          vault.importOtpAuthUri(raw),
          throwsA(isA<VaultException>()),
          reason: raw,
        );
      }
      expect(await vault.listTotpItems(), isEmpty);
    });

    test('повторный импорт того же секрета не падает', () async {
      const uri =
          'otpauth://totp/Example:alice?secret=JBSWY3DPEHPK3PXP&issuer=Example';
      final first = await vault.importOtpAuthUri(uri);
      final second = await vault.importOtpAuthUri(uri);
      expect(second.id, isNot(first.id));
      final items = await vault.listTotpItems();
      expect(items.length, 2);
      expect(items.every((item) => item.secret == 'JBSWY3DPEHPK3PXP'), isTrue);
    });

    test('saveTotpItem валидирует Base32 и поддерживаемые параметры', () async {
      await expectLater(
        vault.saveTotpItem(issuer: 'Bad', secret: 'A'),
        throwsA(isA<VaultException>()),
      );
      await expectLater(
        vault.saveTotpItem(issuer: 'Bad', secret: '!!!'),
        throwsA(isA<VaultException>()),
      );
      await expectLater(
        vault.saveTotpItem(
          issuer: 'Bad',
          secret: 'JBSWY3DPEHPK3PXP',
          digits: 4,
        ),
        throwsA(isA<VaultException>()),
      );
      final saved = await vault.saveTotpItem(
        issuer: 'Bank',
        account: 'user@bank.test',
        secret: 'jbsw y3dp ehpk 3pxp',
        algorithm: TotpAlgorithm.sha256,
        digits: 8,
        period: 60,
      );
      expect(saved.secret, 'JBSWY3DPEHPK3PXP');
      expect(saved.algorithm, TotpAlgorithm.sha256);
      expect(saved.digits, 8);
      expect(saved.period, 60);
    });
  });

  group('Буфер обмена: copySecret и автоочистка', () {
    test('копирует секрет, переносит таймер и очищает буфер', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final store = InMemorySecretStore();
      final clipboard = InMemoryClipboardPort();
      final vault = PasswordVaultService(
        db: db,
        crypto: CryptoService(secretStore: store),
        secretStore: store,
        clipboard: clipboard,
        clock: () => DateTime.utc(2025, 1, 1, 12),
        recoveryIterations: 1000,
      );
      try {
        await vault.createVault();
        await vault.confirmRecoveryKeySaved();
        expect(await vault.clipboardAutoClearSeconds(), 30);
        await db.updateSettings(
          const AppSettingsCompanion(clipboardAutoClearSeconds: Value(0)),
        );
        expect(await vault.clipboardAutoClearSeconds(), 30);
        await db.updateSettings(
          const AppSettingsCompanion(clipboardAutoClearSeconds: Value(1)),
        );
        expect(await vault.clipboardAutoClearSeconds(), 1);

        final seconds = await vault.copySecret('first-secret');
        expect(seconds, 1);
        expect(await clipboard.read(), 'first-secret');

        // Повторное копирование отменяет предыдущий таймер и взводит новый.
        final seconds2 = await vault.copySecret('second-secret');
        expect(seconds2, 1);
        expect(await clipboard.read(), 'second-secret');
        await Future<void>.delayed(const Duration(milliseconds: 1300));
        expect(await clipboard.read(), '');

        // Если пользователь сам заменил буфер, чужое значение не стирается.
        await vault.copySecret('third-secret');
        await clipboard.write('user-value');
        await Future<void>.delayed(const Duration(milliseconds: 1300));
        expect(await clipboard.read(), 'user-value');
      } finally {
        vault.dispose();
        await db.close();
      }
    });
  });
}
