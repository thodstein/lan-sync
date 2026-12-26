import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/models/enums.dart';
import 'package:lan_sync/ui/l10n_ui.dart';
import 'package:lan_sync/ui/search/command_palette.dart';
import 'package:lan_sync/ui/settings/diagnostics_dialog.dart';
import 'package:lan_sync/ui/settings/settings_search_dialog.dart';
import 'package:lan_sync/ui/vault_ui/passwords_contacts_screen.dart';
import 'package:lan_sync/ui/vault_ui/vault_extras_tabs.dart';

import 'helpers/test_services.dart';

Future<void> _flush(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 250));
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 80)),
  );
  await tester.pump(const Duration(milliseconds: 120));
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  testWidgets('CommandPaletteDialog: действия, поиск по данным и навигация', (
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
      final s = test.services;
      await tester.runAsync(() async {
        await s.vault.saveEntry(
          title: 'GitHub',
          username: 'octocat',
          password: 'SuperSecret123!',
          url: 'https://github.com',
          notes: 'Note',
        );
        await s.db.upsertContactRecord(
          ContactRecordsCompanion.insert(
            id: 'c1',
            displayName: const Value('Алиса'),
            updatedAt: DateTime.utc(2026, 12, 26),
          ),
        );
        await s.db.upsertChatMessage(
          ChatMessagesCompanion.insert(
            id: 'm1',
            peerId: const Value('peer-1'),
            senderName: const Value('Pixel'),
            body: 'Привет из чата',
            sentAt: DateTime.utc(2026, 12, 26, 12),
          ),
        );
        await s.db.addLog(
          category: 'files',
          fileName: 'photo.jpg',
          direction: 'incoming',
          status: 'success',
          message: 'Файл получен',
        );
        await s.db.upsertIndexEntry(
          relativePath: 'photos/photo.jpg',
          absolutePath: '/tmp/photos/photo.jpg',
          category: FileCategory.photos.name,
          size: 1024,
          modifiedAt: DateTime.utc(2026, 12, 26),
          sha256: 'abc',
        );
      });
      await tester.pumpWidget(
        testApp(
          test,
          Consumer(
            builder: (context, ref, _) => Scaffold(
              body: Builder(
                builder: (ctx) => Center(
                  child: TextButton(
                    onPressed: () => showCommandPalette(ctx, ref),
                    child: const Text('open-palette'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open-palette'));
      await _flush(tester);
      expect(tester.takeException(), isNull);
      expect(find.text('Синхронизировать сейчас'), findsOneWidget);
      expect(find.text('Дашборд'), findsOneWidget);
      expect(find.text('Настройки'), findsNothing);
      // Фильтрация действий.
      final field = find.byType(TextField).first;
      await tester.enterText(field, 'search');
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Поиск по настройкам'), findsWidgets);
      // Поиск по данным Vault/контактам/чату/журналу/файлам.
      await tester.enterText(field, 'GitHub');
      await _flush(tester);
      expect(find.text('GitHub'), findsWidgets);
      await tester.enterText(field, 'Алиса');
      await _flush(tester);
      expect(find.text('Алиса'), findsWidgets);
      await tester.enterText(field, 'Привет');
      await _flush(tester);
      expect(find.textContaining('Привет'), findsWidgets);
      await tester.enterText(field, 'photo');
      await _flush(tester);
      expect(find.textContaining('photo'), findsWidgets);
      await tester.enterText(field, 'zzz-no-such-item');
      await _flush(tester);
      expect(find.textContaining('ничего не найдено'), findsOneWidget);
      await tester.enterText(field, '');
      await tester.pump(const Duration(milliseconds: 100));
      // Навигация: выбор «Дашборд» закрывает палитру и меняет вкладку.
      await tester.tap(find.text('Дашборд').first);
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      expect(tester.takeException(), isNull);
      expect(find.byType(CommandPaletteDialog), findsNothing);
    } finally {
      await disposeTestServices(tester, test);
    }
  });

  testWidgets('SettingsSearchDialog: фильтр, пункты каталога и открытие', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    final test = await createTestServices(tester, isAndroid: true);
    try {
      await tester.pumpWidget(
        testApp(
          test,
          Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => showSettingsSearchDialog(context),
                  child: const Text('open-search'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open-search'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
      expect(find.text('Дашборд'), findsWidgets);
      final field = find.byType(TextField).first;
      await tester.enterText(field, 'оформление');
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Оформление, язык и тема'), findsOneWidget);
      await tester.enterText(field, 'резервная копия настроек');
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Резервная копия настроек'), findsOneWidget);
      await tester.enterText(field, 'zzz-no-such');
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Ничего не найдено'), findsOneWidget);
      await tester.enterText(field, 'обновления приложения');
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Обновления приложения'), findsOneWidget);
      // Выбор пункта каталога: переход к разделу настроек.
      await tester.tap(find.text('Обновления приложения').first);
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      expect(tester.takeException(), isNull);
      expect(find.byType(SettingsSearchDialog), findsNothing);
    } finally {
      await disposeTestServices(tester, test);
    }
  });

  testWidgets('DiagnosticsDialog: отчёт, повтор, самовосстановление, копия', (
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
      await tester.pumpWidget(
        testApp(
          test,
          const Scaffold(body: SafeArea(child: DiagnosticsDialog())),
        ),
      );
      await _flush(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
      expect(find.text('Диагностика и здоровье'), findsWidgets);
      expect(find.text('Повторить'), findsWidgets);
      await tester.tap(find.text('Повторить').first);
      await _flush(tester);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Самовосстановление').first);
      await _flush(tester);
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Копировать отчёт').first);
      await _flush(tester);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Закрыть').last);
      await tester.pump(const Duration(milliseconds: 300));
    } finally {
      await disposeTestServices(tester, test);
    }
  });

  testWidgets('VaultNotesTab: выбор шаблона заметки', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    final test = await createTestServices(
      tester,
      isAndroid: true,
      seedVault: true,
    );
    try {
      await tester.pumpWidget(
        testApp(test, const Scaffold(body: SafeArea(child: VaultNotesTab()))),
      );
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
      await tester.tap(find.byTooltip('Шаблоны заметок'));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Банковская карта'), findsWidgets);
      expect(find.text('Сервер'), findsWidgets);
      await tester.tap(find.text('Wi-Fi').last);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.takeException(), isNull);
      expect(find.textContaining('Сеть (SSID):'), findsOneWidget);
      await tester.tap(find.text('Отмена').last);
      await tester.pump(const Duration(milliseconds: 300));
    } finally {
      await disposeTestServices(tester, test);
    }
  });

  testWidgets('PasswordsContactsScreen: кнопки импорта .1pux/.kdbx', (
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
      await tester.pumpWidget(
        testApp(
          test,
          const Scaffold(body: SafeArea(child: PasswordsContactsScreen())),
        ),
      );
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
      expect(find.text('Импорт 1Password .1pux'), findsOneWidget);
      expect(find.text('Импорт KeePass .kdbx'), findsOneWidget);
    } finally {
      await disposeTestServices(tester, test);
    }
  });
}
