import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/ui/l10n_ui.dart';
import 'package:lan_sync/ui/settings/backup_schedule_section.dart';
import 'package:lan_sync/ui/settings/devices_security_screen.dart';
import 'package:lan_sync/ui/settings/reliability_sections.dart';
import 'package:lan_sync/ui/settings/update_section.dart';

import 'helpers/test_services.dart';

Future<void> _pump(
  WidgetTester tester,
  TestServices test,
  Widget child, {
  double width = 411,
  double height = 1200,
  bool scroll = false,
}) async {
  tester.view.physicalSize = Size(width * 2.625, height * 2.625);
  tester.view.devicePixelRatio = 2.625;
  final content = scroll
      ? SingleChildScrollView(padding: const EdgeInsets.all(12), child: child)
      : child;
  await tester.pumpWidget(
    testApp(test, Scaffold(body: SafeArea(child: content))),
  );
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump(const Duration(milliseconds: 300));
  expect(tester.takeException(), isNull, reason: child.runtimeType.toString());
}

Future<void> _flush(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 250));
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 80)),
  );
  await tester.pump(const Duration(milliseconds: 150));
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  testWidgets('ReliabilitySection: аудит, самовосстановление, бэкапы, отчёты', (
    tester,
  ) async {
    addTearDown(tester.view.reset);
    final test = await createTestServices(
      tester,
      isAndroid: true,
      seedVault: true,
    );
    try {
      await _pump(
        tester,
        test,
        const ReliabilitySection(),
        height: 2000,
        scroll: true,
      );
      await _flush(tester);
      await tester.tap(find.text('Аудит безопасности'));
      await _flush(tester);
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.takeException(), isNull);
      expect(find.text('Закрыть'), findsWidgets);
      await tester.tap(find.text('Закрыть').last);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.ensureVisible(find.text('Самовосстановление').first);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.text('Самовосстановление').first);
      await _flush(tester);
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.takeException(), isNull);

      // Диалог резервных копий 3-2-1: открыть и закрыть.
      await tester.ensureVisible(find.text('Резервные копии 3-2-1'));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.text('Резервные копии 3-2-1'));
      await _flush(tester);
      expect(find.text('Резервные копии 3-2-1'), findsWidgets);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Закрыть').last);
      await tester.pump(const Duration(milliseconds: 350));
      expect(tester.takeException(), isNull);

      // Opt-in отчёты о сбоях: переключение и диалог просмотра.
      final crashSwitch = find.text('Локальные отчёты о сбоях (opt-in)');
      await tester.ensureVisible(crashSwitch);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(crashSwitch);
      await _flush(tester);
      expect(tester.takeException(), isNull);
      await tester.tap(crashSwitch);
      await _flush(tester);
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.text('Открыть отчёты о сбоях'));
      await tester.tap(find.text('Открыть отчёты о сбоях'));
      await _flush(tester);
      expect(find.text('Локальные отчёты о сбоях (opt-in)'), findsWidgets);
      await tester.tap(find.text('Закрыть').last);
      await tester.pump(const Duration(milliseconds: 350));
      expect(tester.takeException(), isNull);
    } finally {
      await disposeTestServices(tester, test);
    }
  });

  testWidgets('BackupScheduleSection: расписание, фраза, удаление фразы', (
    tester,
  ) async {
    addTearDown(tester.view.reset);
    final test = await createTestServices(tester, isAndroid: true);
    try {
      await _pump(
        tester,
        test,
        const BackupScheduleSection(),
        height: 2200,
        scroll: true,
      );
      await _flush(tester);
      // Переключаем расписание и день недели.
      await tester.tap(
        find.text('Автоматическое резервное копирование по расписанию'),
      );
      await _flush(tester);
      expect(tester.takeException(), isNull);
      final chip = find.byType(FilterChip).first;
      await tester.tap(chip);
      await _flush(tester);
      expect(tester.takeException(), isNull);

      // Сохранение парольной фразы (мин. 8 символов).
      final phraseField = find.byType(TextField).first;
      Future<void> tapVisible(Finder finder) async {
        await tester.ensureVisible(finder);
        await tester.pump(const Duration(milliseconds: 120));
        await tester.tap(finder);
      }

      await tester.ensureVisible(phraseField);
      await tester.enterText(phraseField, 'short');
      await tapVisible(find.text('Сохранить фразу'));
      await _flush(tester);
      expect(
        find.text('Парольная фраза должна быть не короче 8 символов.'),
        findsOneWidget,
      );
      await tester.ensureVisible(phraseField);
      await tester.enterText(phraseField, 'BackupPass123!');
      await tapVisible(find.byTooltip('Показать фразу'));
      await tester.pump(const Duration(milliseconds: 100));
      await tapVisible(find.text('Сохранить фразу'));
      await _flush(tester);
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Удалить фразу'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Удаление фразы с подтверждением (Отмена, затем Удалить).
      await tapVisible(find.text('Удалить фразу'));
      await _flush(tester);
      expect(find.text('Удалить сохранённую парольную фразу?'), findsOneWidget);
      await tester.tap(find.text('Отмена').last);
      await tester.pump(const Duration(milliseconds: 300));
      await tapVisible(find.text('Удалить фразу'));
      await _flush(tester);
      await tester.tap(find.text('Удалить').last);
      await _flush(tester);
      expect(tester.takeException(), isNull);
    } finally {
      await disposeTestServices(tester, test);
    }
  });

  testWidgets(
    'UpdateSection: канал, автопроверка, зеркало и проверка обновлений',
    (tester) async {
      addTearDown(tester.view.reset);
      final test = await createTestServices(tester, isAndroid: true);
      try {
        await _pump(
          tester,
          test,
          const UpdateSection(),
          height: 1600,
          scroll: true,
        );
        await _flush(tester);
        // Переключатель автопроверки.
        await tester.tap(
          find.text('Проверять обновления автоматически при запуске'),
        );
        await _flush(tester);
        expect(tester.takeException(), isNull);
        // Канал beta и обратно stable.
        await tester.tap(find.text('Стабильный (stable)'));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.text('Бета-канал (beta, пре-релизы)').last);
        await _flush(tester);
        expect(tester.takeException(), isNull);

        // Пользовательское зеркало: неверный URL и корректный HTTPS.
        final mirror = find.byType(TextField).first;
        await tester.enterText(mirror, 'http://insecure.example');
        await tester.tap(find.text('Сохранить зеркало'));
        await _flush(tester);
        expect(tester.takeException(), isNull);
        await tester.enterText(mirror, 'https://mirror.example/');
        await tester.tap(find.text('Сохранить зеркало'));
        await _flush(tester);
        await tester.pump(const Duration(milliseconds: 200));
        expect(tester.takeException(), isNull);
        await tester.tap(find.text('Сбросить'));
        await _flush(tester);
        expect(tester.takeException(), isNull);

        // Проверка обновлений: сеть в тестах недоступна (HTTP 400), ошибка
        // обрабатывается без падения.
        await tester.tap(find.text('Проверить обновления'));
        await _flush(tester);
        await tester.pump(const Duration(seconds: 1));
        expect(tester.takeException(), isNull);
      } finally {
        await disposeTestServices(tester, test);
      }
    },
  );

  testWidgets('DevicesSecurityScreen (Android): диалоги, PIN, диагностика', (
    tester,
  ) async {
    addTearDown(tester.view.reset);
    final test = await createTestServices(
      tester,
      isAndroid: true,
      seedVault: true,
    );
    try {
      await _pump(tester, test, const DevicesSecurityScreen(), height: 1500);
      await _flush(tester);
      final list = find.byType(Scrollable).first;
      Future<void> reveal(Finder finder) async {
        await tester.scrollUntilVisible(
          finder,
          260,
          scrollable: list,
          maxScrolls: 80,
        );
        await tester.pump(const Duration(milliseconds: 150));
      }

      // Смена PIN: неверный формат и отмена.
      await reveal(find.text('Изменить PIN-код'));
      await tester.tap(find.text('Изменить PIN-код'));
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('Изменение PIN-кода'), findsOneWidget);
      final pinFields = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      expect(pinFields, findsNWidgets(3));
      await tester.enterText(pinFields.at(1), '12');
      await tester.tap(find.text('Изменить PIN'));
      await tester.pump(const Duration(milliseconds: 200));
      expect(
        find.text('Новый PIN-код должен состоять из 4–8 цифр'),
        findsOneWidget,
      );
      await tester.enterText(pinFields.at(1), '1234');
      await tester.enterText(pinFields.at(2), '1234');
      await tester.tap(find.text('Изменить PIN'));
      await _flush(tester);
      expect(tester.takeException(), isNull);
      if (find.text('Отмена').evaluate().isNotEmpty) {
        await tester.tap(find.text('Отмена').last);
        await tester.pump(const Duration(milliseconds: 300));
      }

      // Ввод ключа восстановления: пустой/неверный и отмена.
      await reveal(find.text('Восстановить доступ по фразе'));
      await tester.tap(find.text('Восстановить доступ по фразе'));
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('Ввод ключа восстановления'), findsOneWidget);
      await tester.tap(find.text('Отмена').last);
      await tester.pump(const Duration(milliseconds: 300));

      // Мастер разрешений Android и диагностика сети.
      await reveal(find.text('Мастер разрешений Android'));
      await tester.tap(find.text('Мастер разрешений Android'));
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('Мастер разрешений Android'), findsWidgets);
      await tester.tap(find.text('Закрыть').last);
      await tester.pump(const Duration(milliseconds: 300));
      await reveal(find.text('Диагностика сети'));
      await tester.tap(find.text('Диагностика сети'));
      await _flush(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
    } finally {
      await disposeTestServices(tester, test);
    }
  });

  testWidgets('DevicesSecurityScreen (Windows): создание QR-приглашения', (
    tester,
  ) async {
    addTearDown(tester.view.reset);
    final test = await createTestServices(tester, isWindows: true);
    try {
      await _pump(tester, test, const DevicesSecurityScreen(), height: 1600);
      await _flush(tester);
      expect(tester.takeException(), isNull);
      final list = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(
        find.text('Создать QR-код и 6-значный код'),
        200,
        scrollable: list,
        maxScrolls: 40,
      );
      await tester.tap(find.text('Создать QR-код и 6-значный код'));
      await _flush(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
      expect(find.byType(DevicesSecurityScreen), findsOneWidget);
    } finally {
      await disposeTestServices(tester, test);
    }
  });
}
