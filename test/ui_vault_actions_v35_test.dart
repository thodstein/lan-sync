import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/ui/l10n_ui.dart';
import 'package:lan_sync/ui/vault_ui/passwords_contacts_screen.dart';

import 'helpers/test_services.dart';

Future<void> _tapAndPump(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump(const Duration(milliseconds: 100));
  await tester.tap(finder);
  await tester.pump(const Duration(milliseconds: 350));
  await tester.pump(const Duration(milliseconds: 250));
  expect(tester.takeException(), isNull);
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  testWidgets('Vault: редакторы пароля, TOTP, заметки, passkey и контакта', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    final test = await createTestServices(
      tester,
      isAndroid: true,
      seedVault: true,
    );
    try {
      await tester.runAsync(() async {
        final v = test.services.vault;
        await v.saveEntry(
          title: 'GitHub',
          username: 'octocat',
          password: 'SuperSecret123!',
          url: 'https://github.com',
          notes: 'Заметка',
        );
        await v.saveTotpItem(
          issuer: 'GitHub',
          account: 'octocat',
          secret: 'JBSWY3DPEHPK3PXP',
        );
        await v.createPasskey(
          rpId: 'example.com',
          rpName: 'Example',
          username: 'alice',
        );
        await v.saveNote(title: 'Заметка', content: 'Текст заметки');
        await test.services.db.upsertContactRecord(
          ContactRecordsCompanion.insert(
            id: 'c1',
            displayName: const Value('Алиса'),
            phonesJson: const Value('["+79991234567"]'),
            emailsJson: const Value('["alice@example.com"]'),
            updatedAt: DateTime.utc(2026, 12, 26),
          ),
        );
      });
      await tester.pumpWidget(
        testApp(
          test,
          const Scaffold(body: SafeArea(child: PasswordsContactsScreen())),
        ),
      );
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);

      // Вкладка «Пароли»: редактор новой записи и существующей.
      await _tapAndPump(tester, find.text('Добавить пароль'));
      expect(find.text('Сохранить'), findsWidgets);
      await _tapAndPump(tester, find.text('Отмена').last);
      // Passkeys.
      await _tapAndPump(tester, find.byType(Tab).at(1));
      await _tapAndPump(tester, find.text('Создать passkey'));
      expect(find.text('Новый passkey (ECDSA P-256)'), findsOneWidget);
      await _tapAndPump(tester, find.text('Отмена').last);
      await _tapAndPump(tester, find.text('Экспорт passkeys'));
      expect(find.text('Экспорт passkeys'), findsWidgets);
      await _tapAndPump(tester, find.text('Отмена').last);
      await _tapAndPump(tester, find.text('Импорт passkeys'));
      expect(find.text('Импорт passkeys'), findsWidgets);
      await _tapAndPump(tester, find.text('Отмена').last);
      await _tapAndPump(tester, find.byTooltip('Удалить').first);
      expect(find.text('Удалить passkey?'), findsOneWidget);
      await _tapAndPump(tester, find.text('Отмена').last);

      // Заметки.
      await _tapAndPump(tester, find.byType(Tab).at(2));
      await _tapAndPump(tester, find.text('Новая заметка'));
      expect(find.text('Новая защищённая заметка'), findsOneWidget);
      await _tapAndPump(tester, find.text('Отмена').last);
      await _tapAndPump(tester, find.text('Заметка').first);
      expect(find.text('Сохранить'), findsWidgets);
      await _tapAndPump(tester, find.text('Отмена').last);
      await _tapAndPump(tester, find.byTooltip('Вложения').first);
      await _tapAndPump(tester, find.text('Закрыть').last);
      await _tapAndPump(tester, find.byType(Tab).at(2));

      // TOTP.
      await _tapAndPump(tester, find.byType(Tab).at(3));
      await tester.pump(const Duration(seconds: 1));
      expect(tester.takeException(), isNull);
      await _tapAndPump(tester, find.text('Добавить TOTP'));
      expect(find.text('Добавить TOTP'), findsWidgets);
      await _tapAndPump(tester, find.text('Отмена').last);
      await _tapAndPump(tester, find.text('Импорт из ссылки otpauth://'));
      expect(find.text('Импорт из ссылки otpauth://'), findsWidgets);
      await _tapAndPump(tester, find.text('Отмена').last);

      // Контакты.
      await _tapAndPump(tester, find.byType(Tab).at(4));
      await tester.pump(const Duration(seconds: 1));
      expect(tester.takeException(), isNull);
      await _tapAndPump(tester, find.text('Добавить контакт'));
      expect(find.text('Добавить контакт'), findsWidgets);
      await _tapAndPump(tester, find.text('Отмена').last);
      await _tapAndPump(tester, find.byTooltip('Изменить').first);
      expect(find.text('Сохранить'), findsWidgets);
      await _tapAndPump(tester, find.text('Отмена').last);
      await _tapAndPump(tester, find.byTooltip('Удалить').first);
      expect(find.text('Удалить контакт?'), findsOneWidget);
      await _tapAndPump(tester, find.text('Отмена').last);
    } finally {
      await disposeTestServices(tester, test);
    }
  });
}
