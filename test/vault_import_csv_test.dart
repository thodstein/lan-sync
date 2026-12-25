import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/vault/passwords/password_vault_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late PasswordVaultService vault;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    final store = InMemorySecretStore();
    vault = PasswordVaultService(
      db: db,
      crypto: CryptoService(secretStore: store),
      secretStore: store,
      recoveryIterations: 1000,
    );
    await vault.createVault();
  });

  tearDown(() async {
    vault.dispose();
    await db.close();
  });

  test(
    'импорт 1Password CSV: заголовки, OTPAuth и шифрование паролей',
    () async {
      const csv =
          'Title,Website,Username,Password,OTPAuth,Notes\r\n'
          'GitHub,https://github.com,octocat,SuperSecret1!,otpauth://totp/GitHub?secret=ABC,"Основной аккаунт"\r\n'
          'Bank,https://bank.example,user2,SuperSecret2!,,Заметка\r\n';
      final count = await vault.importCsv(csv);
      expect(count, 2);
      final entries = await db.getPasswordEntries();
      expect(entries, hasLength(2));
      final github = entries.firstWhere((e) => e.title == 'GitHub');
      expect(github.username, 'octocat');
      expect(github.url, 'https://github.com');
      expect(github.encryptedPassword, isNot(contains('SuperSecret1!')));
      expect(github.notes, contains('Основной аккаунт'));
      expect(github.notes, contains('otpauth://totp/GitHub'));
      expect(await vault.revealPassword(github.id), 'SuperSecret1!');
      final bank = entries.firstWhere((e) => e.title == 'Bank');
      expect(bank.notes, 'Заметка');
      expect(await vault.revealPassword(bank.id), 'SuperSecret2!');
    },
  );

  test('импорт KeePass CSV: Account/Login Name/Web Site/Comments', () async {
    const csv =
        'Group,Account,Login Name,Password,Web Site,Comments\r\n'
        'Root,Mail,alice@example.com,PassMail1!,https://mail.example,Комментарий\r\n'
        'Root,,,,, \r\n'
        'Root,NoUrl,user3,Pass3!,,\r\n';
    final count = await vault.importCsv(csv);
    expect(count, 2);
    final entries = await db.getPasswordEntries();
    expect(entries, hasLength(2));
    final mail = entries.firstWhere((e) => e.title == 'Mail');
    expect(mail.username, 'alice@example.com');
    expect(mail.url, 'https://mail.example');
    expect(mail.notes, 'Комментарий');
    expect(await vault.revealPassword(mail.id), 'PassMail1!');
    final noUrl = entries.firstWhere((e) => e.title == 'NoUrl');
    expect(noUrl.url, '');
    expect(noUrl.username, 'user3');
    expect(await vault.revealPassword(noUrl.id), 'Pass3!');
  });

  test(
    'BOM, кавычки и заголовок Chrome/Edge, а также fallback без заголовка',
    () async {
      const withBom =
          '\uFEFFname,url,username,password,note\r\n'
          'Site,"https://example.com/a,b",user,"pass,word",note\r\n';
      expect(await vault.importCsv(withBom), 1);
      final entries = await db.getPasswordEntries();
      expect(entries, hasLength(1));
      final site = entries.single;
      expect(site.title, 'Site');
      expect(site.url, 'https://example.com/a,b');
      expect(site.username, 'user');
      expect(await vault.revealPassword(site.id), 'pass,word');

      const headerless =
          'NoHeader,https://noh.example,user2,PassNoHeader!,note2\r\n';
      expect(await vault.importCsv(headerless), 1);
      final all = await db.getPasswordEntries();
      expect(all, hasLength(2));
      final noHeader = all.firstWhere((e) => e.title == 'NoHeader');
      expect(noHeader.url, 'https://noh.example');
      expect(noHeader.notes, 'note2');
      expect(await vault.revealPassword(noHeader.id), 'PassNoHeader!');
    },
  );

  test(
    'пустой CSV и строка только с пустыми колонками ничего не добавляют',
    () async {
      expect(await vault.importCsv(''), 0);
      expect(await vault.importCsv('Title,Username,Password\n,,\n'), 0);
      expect(await db.getPasswordEntries(), isEmpty);
    },
  );
}
