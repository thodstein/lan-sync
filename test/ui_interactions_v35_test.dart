import 'dart:convert';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/models/enums.dart';
import 'package:lan_sync/core/models/file_models.dart';
import 'package:lan_sync/ui/dashboard/dashboard_screen.dart';
import 'package:lan_sync/ui/dashboard/transfer_center_dialog.dart';
import 'package:lan_sync/ui/l10n_ui.dart';
import 'package:lan_sync/ui/logs/logs_screen.dart';
import 'package:lan_sync/ui/settings/automation_rules_section.dart';
import 'package:lan_sync/ui/vault_ui/passwords_contacts_screen.dart';

import 'helpers/test_services.dart';

TransferRecord _record({
  String id = 't1',
  TransferRecordStatus status = TransferRecordStatus.active,
}) {
  final now = DateTime.utc(2026, 12, 26, 12);
  return TransferRecord(
    id: id,
    peerName: 'Pixel',
    peerId: 'peer-1',
    fileName: 'photo.jpg',
    category: FileCategory.photos,
    receivedBytes: 50,
    totalBytes: 100,
    speedBytesPerSecond: 1024 * 1024,
    incoming: true,
    startedAt: now,
    updatedAt: now,
    status: status,
    localPath: '/tmp/photo.jpg',
    sha256: 'abc123',
  );
}

Future<void> _pump(
  WidgetTester tester,
  TestServices test,
  Widget child, {
  double width = 411,
  double height = 915,
}) async {
  tester.view.physicalSize = Size(width * 2.625, height * 2.625);
  tester.view.devicePixelRatio = 2.625;
  await tester.pumpWidget(
    testApp(test, Scaffold(body: SafeArea(child: child))),
  );
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump(const Duration(milliseconds: 300));
  expect(tester.takeException(), isNull, reason: child.runtimeType.toString());
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  testWidgets('Vault: все вкладки с записями, passkeys, заметками и TOTP', (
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
            updatedAt: DateTime.utc(2026, 12, 26),
          ),
        );
      });
      await _pump(tester, test, const PasswordsContactsScreen());
      for (var i = 1; i < 5; i++) {
        final tab = find.byType(Tab).at(i);
        await tester.ensureVisible(tab);
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(tab);
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump(const Duration(milliseconds: 200));
        expect(tester.takeException(), isNull, reason: 'tab $i');
      }
      expect(find.byType(Tab), findsNWidgets(5));
    } finally {
      await disposeTestServices(tester, test);
    }
  });

  testWidgets('AutomationRulesSection: шаблон, dry-run и редактор правила', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    final test = await createTestServices(tester, isAndroid: true);
    try {
      await _pump(
        tester,
        test,
        const SingleChildScrollView(
          padding: EdgeInsets.all(12),
          child: AutomationRulesSection(),
        ),
      );
      final chip = find.byType(ActionChip).first;
      await tester.tap(chip);
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
      final dryRun = find.byTooltip('Проверка правила (dry-run)');
      expect(dryRun, findsOneWidget);
      await tester.tap(dryRun);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.takeException(), isNull);
      expect(find.text('Проверка правила (dry-run)'), findsOneWidget);
      await tester.tap(find.text('Закрыть'));
      await tester.pump(const Duration(milliseconds: 300));

      await tester.tap(find.text('Своё правило'));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.takeException(), isNull);
      expect(find.text('Новое правило автоматизации'), findsOneWidget);
      await tester.tap(find.text('Отмена'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
    } finally {
      await disposeTestServices(tester, test);
    }
  });

  testWidgets('TransferCenterDialog: фильтры, детали и лимит скорости', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    final test = await createTestServices(tester, isAndroid: true);
    try {
      await tester.runAsync(() async {
        final db = test.services.db;
        final now = DateTime.utc(2026, 12, 26, 12);
        for (final entry in <(String, String)>[
          ('t1', 'completed'),
          ('t2', 'failed'),
          ('t3', 'cancelled'),
        ]) {
          await db.upsertTransferHistory(
            TransferHistoryCompanion.insert(
              id: entry.$1,
              peerId: const Value('peer-1'),
              peerName: const Value('Pixel'),
              fileName: Value('${entry.$1}.jpg'),
              category: const Value('photos'),
              receivedBytes: const Value(50),
              totalBytes: const Value(100),
              incoming: const Value(true),
              status: Value(entry.$2),
              error: Value(entry.$2 == 'failed' ? 'Ошибка сети' : null),
              sha256: const Value('abc123'),
              localPath: Value('/tmp/${entry.$1}.jpg'),
              startedAt: now,
              updatedAt: now,
            ),
          );
        }
        await test.services.engine.initialize();
      });
      await _pump(
        tester,
        test,
        TransferCenterDialog(
          records: <TransferRecord>[
            _record(),
            _record(id: 't2', status: TransferRecordStatus.completed),
            _record(id: 't3', status: TransferRecordStatus.failed),
          ],
        ),
      );
      await tester.tap(find.text('Завершённые'));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.text('Все'));
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.takeException(), isNull);

      final details = find.byTooltip('Подробнее');
      expect(details, findsWidgets);
      await tester.tap(details.first);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.takeException(), isNull);
      expect(find.text('SHA-256'), findsOneWidget);
      await tester.tap(find.text('Закрыть').last);
      await tester.pump(const Duration(milliseconds: 300));

      final speedDropdown = find.byType(DropdownButton<int>);
      expect(speedDropdown, findsOneWidget);
      await tester.tap(speedDropdown);
      await tester.pump(const Duration(milliseconds: 300));
      final option = find.text(
        '5 ${tester.element(find.byType(DropdownButton<int>)).tr('МБ/с')}',
      );
      expect(option, findsWidgets);
      await tester.tap(option.last);
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.takeException(), isNull);
      final settings = await tester.runAsync(
        () => test.services.db.getSettings(),
      );
      expect(settings?.bandwidthLimitMbPerSec, 5);
    } finally {
      await disposeTestServices(tester, test);
    }
  });

  testWidgets('LogsScreen: поиск и очистка поля; Dashboard прокручивается', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    final test = await createTestServices(tester, isAndroid: true);
    try {
      await tester.runAsync(() async {
        final db = test.services.db;
        await db.upsertPairedDevice(
          name: 'Pixel 8',
          platform: 'android',
          publicKey: base64Encode(List<int>.filled(32, 7)),
          lastIp: '192.168.1.5',
          port: 48720,
        );
        await db.addLog(
          category: 'system',
          fileName: 'test.txt',
          direction: 'local',
          status: 'success',
          message: 'Синхронизация завершена',
        );
        await db.addLog(
          category: 'documents',
          fileName: 'doc.pdf',
          direction: 'upload',
          status: 'error',
          message: 'Ошибка отправки',
        );
      });
      await _pump(tester, test, const LogsScreen());
      final search = find.byType(TextField).first;
      await tester.enterText(search, 'doc');
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.takeException(), isNull);
      await tester.tap(find.byTooltip('Очистить'));
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.takeException(), isNull);

      await _pump(tester, test, const DashboardScreen());
      for (var i = 0; i < 8; i++) {
        await tester.drag(find.byType(Scrollable).first, const Offset(0, -600));
        await tester.pump(const Duration(milliseconds: 150));
        expect(tester.takeException(), isNull, reason: 'scroll $i');
      }
    } finally {
      await disposeTestServices(tester, test);
    }
  });
}
