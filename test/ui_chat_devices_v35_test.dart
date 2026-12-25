import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/models/enums.dart';
import 'package:lan_sync/ui/chat/chat_screen.dart';
import 'package:lan_sync/ui/dashboard/share_links_dialog.dart';
import 'package:lan_sync/ui/devices/devices_hub_dialog.dart';
import 'package:lan_sync/ui/l10n_ui.dart';
import 'package:path/path.dart' as p;

import 'helpers/test_services.dart';

Future<void> _pump(
  WidgetTester tester,
  TestServices test,
  Widget child, {
  bool scroll = false,
  double height = 915,
}) async {
  tester.view.physicalSize = Size(1080, height * 2.625);
  tester.view.devicePixelRatio = 2.625;
  final content = scroll
      ? SingleChildScrollView(padding: const EdgeInsets.all(12), child: child)
      : child;
  await tester.pumpWidget(
    testApp(test, Scaffold(body: SafeArea(child: content))),
  );
  await tester.pump(const Duration(milliseconds: 350));
  await tester.pump(const Duration(milliseconds: 350));
  expect(tester.takeException(), isNull, reason: child.runtimeType.toString());
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  testWidgets('ChatScreen: сообщения, ответы, реакции, группы и диалоги', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    final test = await createTestServices(tester, isAndroid: true);
    try {
      await tester.runAsync(() async {
        final s = test.services;
        final db = s.db;
        final now = DateTime.utc(2026, 12, 26, 12);
        await db.upsertPairedDevice(
          name: 'Pixel 8',
          platform: 'android',
          publicKey: base64Encode(List<int>.filled(32, 3)),
          lastIp: '192.168.1.20',
          port: 48720,
        );
        final group = await s.chat.createGroup(
          name: 'Family',
          memberIds: const <String>['peer-1'],
          memberNames: const <String, String>{'peer-1': 'Pixel'},
        );
        await db.upsertChatMessage(
          ChatMessagesCompanion.insert(
            id: 'incoming-1',
            peerId: const Value('peer-1'),
            senderName: const Value('Pixel'),
            body: 'Входящее сообщение',
            status: const Value('read'),
            sentAt: now,
          ),
        );
        await db.upsertChatMessage(
          ChatMessagesCompanion.insert(
            id: 'outgoing-1',
            peerId: const Value('peer-1'),
            senderName: const Value('Me'),
            body: 'Ошибочное сообщение',
            outgoing: const Value(true),
            status: const Value('failed'),
            sentAt: now.add(const Duration(seconds: 1)),
          ),
        );
        await db.upsertChatMessage(
          ChatMessagesCompanion.insert(
            id: 'outgoing-2',
            peerId: const Value('peer-1'),
            senderName: const Value('Me'),
            body: 'Файл',
            outgoing: const Value(true),
            status: const Value('sent'),
            kind: const Value('file'),
            attachmentName: const Value('doc.txt'),
            attachmentPath: const Value('/tmp/doc.txt'),
            attachmentSize: const Value(10),
            sentAt: now.add(const Duration(seconds: 2)),
          ),
        );
        await db.upsertChatMessage(
          ChatMessagesCompanion.insert(
            id: 'group-1',
            peerId: const Value('peer-1'),
            senderName: const Value('Pixel'),
            body: 'Групповое сообщение',
            status: const Value('read'),
            groupId: Value(group.id),
            sentAt: now.add(const Duration(seconds: 3)),
          ),
        );
      });
      await _pump(tester, test, const ChatScreen(), height: 1600);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Входящее сообщение'), findsWidgets);
      expect(find.text('Ошибочное сообщение'), findsWidgets);

      await tester.tap(find.byTooltip('Ответить').first);
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byTooltip('Отменить ответ'), findsOneWidget);
      await tester.tap(find.byTooltip('Отменить ответ'));
      await tester.pump(const Duration(milliseconds: 200));

      await tester.tap(find.byTooltip('Реакция').first);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Реакция на сообщение'), findsOneWidget);
      await tester.tap(find.text('Отмена').last);
      await tester.pump(const Duration(milliseconds: 300));

      await tester.tap(find.byTooltip('Переслать').first);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Переслать сообщение'), findsOneWidget);
      await tester.tap(find.text('Отмена').last);
      await tester.pump(const Duration(milliseconds: 300));

      await tester.tap(find.byTooltip('Редактировать').first);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Редактировать сообщение'), findsOneWidget);
      await tester.tap(find.text('Отмена').last);
      await tester.pump(const Duration(milliseconds: 300));

      await tester.tap(find.byTooltip('Удалить').first);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Удалить сообщение?'), findsOneWidget);
      await tester.tap(find.text('Отмена').last);
      await tester.pump(const Duration(milliseconds: 300));

      await tester.tap(find.byTooltip('Очистить').first);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Очистить историю чата?'), findsOneWidget);
      await tester.tap(find.text('Отмена').last);
      await tester.pump(const Duration(milliseconds: 300));

      await tester.tap(find.text('Новая группа'));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Новая группа'), findsWidgets);
      await tester.tap(find.text('Отмена').last);
      await tester.pump(const Duration(milliseconds: 300));

      await tester.tap(find.byTooltip('История уведомлений'));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Центр уведомлений'), findsOneWidget);
      await tester.tap(find.text('Закрыть').last);
      await tester.pump(const Duration(milliseconds: 300));

      await tester.tap(find.byTooltip('Экспорт переписки'));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Экспорт переписки'), findsWidgets);
      await tester.tap(find.text('Закрыть').last);
      await tester.pump(const Duration(milliseconds: 300));

      final dropdown = find.byType(DropdownButton<String>);
      expect(dropdown, findsOneWidget);
      await tester.tap(dropdown);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('Группа: Family').last);
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.takeException(), isNull);
      expect(find.text('Групповое сообщение'), findsWidgets);
      await tester.tap(find.text('Управление группой'));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Управление группой'), findsWidgets);
      await tester.tap(find.text('Отмена').last);
      await tester.pump(const Duration(milliseconds: 300));

      final search = find.byType(TextField).first;
      await tester.enterText(search, 'Групповое');
      await tester.pump(const Duration(milliseconds: 250));
      expect(tester.takeException(), isNull);
      expect(find.text('Групповое сообщение'), findsWidgets);
    } finally {
      await disposeTestServices(tester, test);
    }
  });

  testWidgets(
    'DevicesHubDialog: карточка устройства, статус, правила и отвязка',
    (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.625;
      addTearDown(tester.view.reset);
      final test = await createTestServices(tester, isAndroid: true);
      try {
        await tester.runAsync(() async {
          await test.services.db.upsertPairedDevice(
            name: 'Pixel 8',
            platform: 'android',
            publicKey: base64Encode(List<int>.filled(32, 5)),
            lastIp: '192.168.1.30',
            port: 48720,
          );
        });
        await _pump(tester, test, const DevicesHubDialog());
        await tester.pump(const Duration(milliseconds: 400));
        expect(tester.takeException(), isNull);
        expect(find.textContaining('Pixel 8'), findsWidgets);

        final rules = find.text('Правила синхронизации');
        await tester.ensureVisible(rules.first);
        await tester.pump(const Duration(milliseconds: 150));
        await tester.tap(rules.first);
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(milliseconds: 200));
        expect(tester.takeException(), isNull);
        expect(find.text('Правила синхронизации'), findsWidgets);
        await tester.tap(find.text('Отмена').last);
        await tester.pump(const Duration(milliseconds: 300));

        final rename = find.text('Переименовать');
        await tester.ensureVisible(rename.first);
        await tester.pump(const Duration(milliseconds: 150));
        await tester.tap(rename.first);
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(milliseconds: 200));
        expect(tester.takeException(), isNull);
        expect(find.text('Переименовать устройство'), findsOneWidget);
        await tester.enterText(find.byType(TextField).last, 'Pixel 9');
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(find.text('Сохранить'));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 150)),
        );
        await tester.pump(const Duration(milliseconds: 400));
        final devices = await tester.runAsync(
          () => test.services.db.getPairedDevices(),
        );
        expect(devices?.single.name, 'Pixel 9');

        final unpair = find.text('Отвязать');
        await tester.ensureVisible(unpair.first);
        await tester.pump(const Duration(milliseconds: 150));
        await tester.tap(unpair.first);
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.text('Отвязать устройство?'), findsOneWidget);
        await tester.tap(find.text('Отмена').last);
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.takeException(), isNull);
      } finally {
        await disposeTestServices(tester, test);
      }
    },
  );

  testWidgets('ShareLinksDialog: создание ссылки — поиск и выбор файла', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    final test = await createTestServices(tester, isAndroid: true);
    try {
      await tester.runAsync(() async {
        final file = File(p.join(test.tempDir.path, 'photo.jpg'));
        await file.writeAsBytes(<int>[1, 2, 3]);
        await test.services.db.upsertIndexEntry(
          relativePath: 'photos/photo.jpg',
          absolutePath: file.path,
          category: FileCategory.photos.name,
          size: 3,
          modifiedAt: DateTime.utc(2026, 12, 26),
          sha256: 'abc',
          syncState: SyncFileState.synced.name,
        );
      });
      await _pump(tester, test, const ShareLinksDialog());
      expect(find.textContaining('Нет активных'), findsOneWidget);
      await tester.tap(find.text('Создать ссылку'));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
      expect(find.text('Новая ссылка на файл'), findsOneWidget);
      await tester.enterText(find.byType(TextField).last, 'photo');
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('photo.jpg'), findsOneWidget);
      await tester.tap(find.text('photo.jpg'));
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.textContaining('Выбран файл:'), findsOneWidget);
      await tester.tap(find.text('Отмена').last);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('Закрыть').last);
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
    } finally {
      await disposeTestServices(tester, test);
    }
  });
}
