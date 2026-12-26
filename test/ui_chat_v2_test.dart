import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/sync/chat/lan_chat_service.dart';
import 'package:lan_sync/ui/chat/chat_screen.dart';
import 'package:lan_sync/ui/l10n_ui.dart';
import 'package:path/path.dart' as p;

import 'helpers/test_services.dart';

Future<void> _pump(
  WidgetTester tester,
  TestServices test,
  Widget child, {
  Size logicalSize = const Size(411, 914),
}) async {
  const dpr = 2.625;
  tester.view.physicalSize = Size(
    logicalSize.width * dpr,
    logicalSize.height * dpr,
  );
  tester.view.devicePixelRatio = dpr;
  await tester.pumpWidget(
    testApp(test, Scaffold(body: SafeArea(child: child))),
  );
  await tester.pump(const Duration(milliseconds: 350));
  await tester.pump(const Duration(milliseconds: 350));
  expect(tester.takeException(), isNull);
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 150));
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump(const Duration(milliseconds: 100));
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  testWidgets('Chat 2.1: пагинация, поиск по истории, закрепление и плашка', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2600);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    final test = await createTestServices(tester, isAndroid: true);
    try {
      final s = test.services;
      final db = s.db;
      final now = DateTime.utc(2026, 12, 26, 12);
      await tester.runAsync(() async {
        for (var i = 1; i <= 60; i++) {
          final n = i.toString().padLeft(3, '0');
          await db.upsertChatMessage(
            ChatMessagesCompanion.insert(
              id: 'p-$n',
              peerId: const Value('peer-1'),
              senderName: Value(i.isEven ? 'Me' : 'Pixel'),
              body: 'История сообщение $n',
              outgoing: Value(i.isEven),
              status: const Value('sent'),
              sentAt: now.add(Duration(seconds: i)),
            ),
          );
        }
        expect(
          await db.setChatMessagePinned(
            'p-050',
            true,
            pinnedAt: now.add(const Duration(hours: 1)),
          ),
          isTrue,
        );
        expect(
          await db.setChatMessagePinned(
            'p-005',
            true,
            pinnedAt: now.add(const Duration(hours: 2)),
          ),
          isTrue,
        );
      });

      await _pump(tester, test, const ChatScreen());
      expect(find.text('Показано 50 из 60'), findsOneWidget);
      expect(find.text('Загрузить ещё'), findsOneWidget);
      expect(find.text('Закреплённые сообщения: 2'), findsOneWidget);
      expect(find.textContaining('История сообщение 005'), findsWidgets);

      // Диалог закреплённых: сообщение вне загруженной страницы открывается
      // в диалоге деталей, не зависая.
      await tester.tap(find.text('Закреплённые сообщения: 2'));
      await _settle(tester);
      expect(find.text('Закреплённые сообщения'), findsOneWidget);
      final pinnedDialog = find.byType(AlertDialog);
      final pinnedItem = find.descendant(
        of: pinnedDialog,
        matching: find.textContaining('История сообщение 005'),
      );
      expect(pinnedItem, findsOneWidget);
      await tester.tap(pinnedItem);
      await _settle(tester);
      expect(find.text('Сообщение'), findsOneWidget);
      expect(find.text('История сообщение 005'), findsWidgets);
      await tester.tap(find.text('Закрыть').last);
      await _settle(tester);
      expect(find.text('Сообщение'), findsNothing);

      // Поиск по всей истории (сообщение p-001 не входит в первые 50).
      final searchField = find.byType(TextField).first;
      await tester.enterText(searchField, '001');
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Найдено: 1'), findsOneWidget);
      expect(find.text('История сообщение 001'), findsOneWidget);
      await tester.tap(find.text('История сообщение 001'));
      await _settle(tester);
      expect(find.text('Сообщение'), findsOneWidget);
      expect(find.text('История сообщение 001'), findsWidgets);
      await tester.tap(find.text('Закрыть').last);
      await _settle(tester);

      // Очистка поиска (иконка в поле поиска — последняя с tooltip «Очистить»).
      await tester.tap(find.byTooltip('Очистить').last);
      await _settle(tester);
      expect(find.text('Показано 50 из 60'), findsOneWidget);

      // Фильтр «Закреплённые».
      await tester.tap(find.text('Закреплённые'));
      await _settle(tester);
      expect(find.text('Найдено: 2'), findsOneWidget);
      expect(find.text('История сообщение 005'), findsOneWidget);
      expect(find.text('История сообщение 050'), findsOneWidget);
      await tester.tap(find.text('Все'));
      await _settle(tester);
      expect(find.text('Показано 50 из 60'), findsOneWidget);

      // Догрузка предыдущей страницы.
      await tester.tap(find.text('Загрузить ещё'));
      await _settle(tester);
      expect(find.text('Показано 60 из 60'), findsOneWidget);
      expect(find.text('Загрузить ещё'), findsNothing);

      // Закрепление сообщения из пузыря обновляет плашку.
      final pinButtons = find.byTooltip('Закрепить');
      expect(pinButtons, findsWidgets);
      await tester.tap(pinButtons.first);
      await _settle(tester);
      await _settle(tester);
      expect(find.text('Закреплённые сообщения: 3'), findsOneWidget);
    } finally {
      await disposeTestServices(tester, test);
    }
  });

  testWidgets('Chat 2.1: галерея вложений и закреплённые чаты', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    final test = await createTestServices(tester, isAndroid: true);
    try {
      final s = test.services;
      final db = s.db;
      final now = DateTime.utc(2026, 12, 26, 13);
      late ChatGroup family;
      late ChatGroup work;
      await tester.runAsync(() async {
        family = await s.chat.createGroup(
          name: 'Family',
          memberIds: const <String>['peer-1'],
          memberNames: const <String, String>{'peer-1': 'Pixel'},
        );
        work = await s.chat.createGroup(
          name: 'Work',
          memberIds: const <String>['peer-1'],
          memberNames: const <String, String>{'peer-1': 'Pixel'},
        );
        const png1x1 =
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';
        final imgFile = File(p.join(test.tempDir.path, 'photo.png'));
        await imgFile.writeAsBytes(base64Decode(png1x1));
        Future<void> insert({
          required String id,
          String body = '',
          String kind = 'file',
          String attachmentName = '',
          String attachmentPath = '',
          int attachmentSize = 0,
          int voiceDurationMs = 0,
          DateTime? sentAt,
        }) {
          return db.upsertChatMessage(
            ChatMessagesCompanion.insert(
              id: id,
              peerId: const Value('peer-1'),
              senderName: const Value('Me'),
              body: body,
              outgoing: const Value(true),
              kind: Value(kind),
              attachmentName: Value(attachmentName),
              attachmentPath: Value(attachmentPath),
              attachmentSize: Value(attachmentSize),
              voiceDurationMs: Value(voiceDurationMs),
              sentAt: sentAt ?? now,
            ),
          );
        }

        await insert(
          id: 'att-text',
          body: 'Просто текст',
          kind: 'text',
          sentAt: now,
        );
        await insert(
          id: 'att-img',
          body: 'Фото',
          attachmentName: 'photo.png',
          attachmentPath: imgFile.path,
          attachmentSize: 68,
          sentAt: now.add(const Duration(seconds: 1)),
        );
        await insert(
          id: 'att-video',
          attachmentName: 'clip.mp4',
          attachmentSize: 2048,
          sentAt: now.add(const Duration(seconds: 2)),
        );
        await insert(
          id: 'att-doc',
          attachmentName: 'doc.pdf',
          attachmentSize: 1024,
          sentAt: now.add(const Duration(seconds: 3)),
        );
        await insert(
          id: 'att-voice',
          kind: 'voice',
          attachmentName: 'voice.m4a',
          attachmentSize: 300,
          voiceDurationMs: 4200,
          sentAt: now.add(const Duration(seconds: 4)),
        );
      });

      await _pump(tester, test, const ChatScreen());
      await tester.tap(find.byTooltip('Галерея вложений'));
      await _settle(tester);
      final dialog = find.byType(AlertDialog);
      expect(dialog, findsOneWidget);
      expect(
        find.descendant(of: dialog, matching: find.text('Галерея вложений')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: dialog, matching: find.text('Показано 4 из 4')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: dialog, matching: find.text('photo.png')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: dialog, matching: find.text('clip.mp4')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: dialog, matching: find.text('doc.pdf')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: dialog, matching: find.text('Голосовое сообщение')),
        findsOneWidget,
      );

      await tester.tap(
        find.descendant(of: dialog, matching: find.text('Изображения')),
      );
      await _settle(tester);
      expect(
        find.descendant(of: dialog, matching: find.text('photo.png')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: dialog, matching: find.text('clip.mp4')),
        findsNothing,
      );

      await tester.tap(
        find.descendant(of: dialog, matching: find.text('Видео')),
      );
      await _settle(tester);
      expect(
        find.descendant(of: dialog, matching: find.text('clip.mp4')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: dialog, matching: find.text('photo.png')),
        findsNothing,
      );

      await tester.tap(
        find.descendant(of: dialog, matching: find.text('Файлы')),
      );
      await _settle(tester);
      expect(
        find.descendant(of: dialog, matching: find.text('doc.pdf')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: dialog, matching: find.text('photo.png')),
        findsNothing,
      );

      await tester.tap(
        find.descendant(of: dialog, matching: find.text('Голосовые')),
      );
      await _settle(tester);
      expect(
        find.descendant(of: dialog, matching: find.text('Голосовое сообщение')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: dialog, matching: find.text('doc.pdf')),
        findsNothing,
      );

      // Переход к сообщению закрывает галерею и подсвечивает сообщение.
      await tester.tap(
        find.descendant(
          of: dialog,
          matching: find.byTooltip('Перейти к сообщению'),
        ),
      );
      await _settle(tester);
      expect(find.byType(AlertDialog), findsNothing);

      // Пустое состояние галереи в группе без вложений.
      await tester.tap(find.byType(DropdownButton<String>).first);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('Группа: Family').last);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byTooltip('Галерея вложений'));
      await _settle(tester);
      final emptyDialog = find.byType(AlertDialog);
      expect(
        find.descendant(
          of: emptyDialog,
          matching: find.text('Вложений пока нет.'),
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Закрыть').last);
      await _settle(tester);

      // Закрепление группового чата.
      expect(find.text('Закрепить чат'), findsOneWidget);
      await tester.tap(find.text('Закрепить чат'));
      await _settle(tester);
      expect(find.text('Открепить чат'), findsOneWidget);
      final afterGroupPin = await tester.runAsync(
        () => s.chat.loadPinnedThreads(),
      );
      expect(
        afterGroupPin?.map((pin) => pin.threadKey),
        contains('group:${family.id}'),
      );

      // Закрепление личной ленты.
      await tester.tap(find.byType(DropdownButton<String>).first);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('Личный чат').last);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Закрепить чат'));
      await _settle(tester);
      final bothPins = await tester.runAsync(() => s.chat.loadPinnedThreads());
      expect(bothPins?.map((pin) => pin.threadKey).toSet(), <String>{
        'group:${family.id}',
        'direct:',
      });
      // Закреплённая группа идёт в списке выбора раньше незакреплённой.
      final dropdown = tester.widget<DropdownButton<String>>(
        find.byType(DropdownButton<String>).first,
      );
      final values = dropdown.items
          ?.map((item) => item.value ?? '')
          .toList(growable: false);
      expect(values, <String>['', family.id, work.id]);

      // Снятие закреплений.
      await tester.tap(find.text('Открепить чат'));
      await _settle(tester);
      expect(find.text('Закрепить чат'), findsOneWidget);
      await tester.tap(find.byType(DropdownButton<String>).first);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('Группа: Family').last);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Открепить чат'));
      await _settle(tester);
      final remaining = await tester.runAsync(() => s.chat.loadPinnedThreads());
      expect(remaining, isEmpty);
    } finally {
      await disposeTestServices(tester, test);
    }
  });

  testWidgets('Chat 2.1: диалог зашифрованного экспорта — валидация и отмена', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    final test = await createTestServices(tester, isAndroid: true);
    try {
      final s = test.services;
      final db = s.db;
      final now = DateTime.utc(2026, 12, 26, 14);
      await tester.runAsync(() async {
        await db.upsertChatMessage(
          ChatMessagesCompanion.insert(
            id: 'exp-1',
            peerId: const Value('peer-1'),
            senderName: const Value('Me'),
            body: 'Секретное сообщение для экспорта',
            outgoing: const Value(true),
            sentAt: now,
          ),
        );
        await db.upsertChatMessage(
          ChatMessagesCompanion.insert(
            id: 'exp-2',
            peerId: const Value('peer-1'),
            senderName: const Value('Pixel'),
            body: 'Ответ собеседника',
            status: const Value('read'),
            sentAt: now.add(const Duration(seconds: 1)),
          ),
        );
      });
      await _pump(tester, test, const ChatScreen());
      await tester.tap(find.byTooltip('Экспорт переписки'));
      await _settle(tester);
      expect(find.text('Экспорт переписки'), findsWidgets);
      expect(find.text('Копировать текст'), findsOneWidget);
      expect(find.text('Сохранить .txt'), findsOneWidget);
      expect(find.text('Сохранить зашифрованный .lsyncchat'), findsOneWidget);
      expect(
        find.textContaining('Секретное сообщение для экспорта'),
        findsWidgets,
      );

      await tester.tap(find.text('Сохранить зашифрованный .lsyncchat'));
      await _settle(tester);
      expect(find.text('Зашифрованный экспорт переписки'), findsOneWidget);
      expect(find.textContaining('невозможно'), findsOneWidget);
      final passDialog = find.byType(AlertDialog);
      final fields = find.descendant(
        of: passDialog,
        matching: find.byType(TextField),
      );
      expect(fields, findsNWidgets(2));
      expect(tester.widget<TextField>(fields.at(0)).obscureText, isTrue);
      expect(tester.widget<TextField>(fields.at(1)).obscureText, isTrue);

      await tester.enterText(fields.at(0), 'short');
      await tester.enterText(fields.at(1), 'short');
      await tester.tap(find.text('Продолжить'));
      await _settle(tester);
      expect(
        find.text('Парольная фраза должна быть не короче 8 символов'),
        findsOneWidget,
      );

      await tester.enterText(fields.at(0), '12345678');
      await tester.enterText(fields.at(1), '87654321');
      await tester.tap(find.text('Продолжить'));
      await _settle(tester);
      expect(find.text('Парольные фразы не совпадают'), findsOneWidget);

      await tester.tap(find.text('Отмена'));
      await _settle(tester);
      expect(find.text('Зашифрованный экспорт переписки'), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      await disposeTestServices(tester, test);
    }
  });

  testWidgets('Chat 2.1: узкий экран 320 dp без overflow', (tester) async {
    addTearDown(tester.view.reset);
    final test = await createTestServices(tester, isAndroid: true);
    try {
      final s = test.services;
      final db = s.db;
      final now = DateTime.utc(2026, 12, 26, 15);
      await tester.runAsync(() async {
        await db.upsertChatMessage(
          ChatMessagesCompanion.insert(
            id: 'narrow-1',
            peerId: const Value('peer-1'),
            senderName: const Value('Me'),
            body: 'Очень длинное сообщение для проверки узкого экрана 320 dp',
            outgoing: const Value(true),
            sentAt: now,
          ),
        );
        await db.upsertChatMessage(
          ChatMessagesCompanion.insert(
            id: 'narrow-2',
            peerId: const Value('peer-1'),
            senderName: const Value('Pixel'),
            body: 'Вложение',
            status: const Value('read'),
            kind: const Value('file'),
            attachmentName: const Value('photo.png'),
            attachmentSize: const Value(1024),
            sentAt: now.add(const Duration(seconds: 1)),
          ),
        );
        await db.upsertChatMessage(
          ChatMessagesCompanion.insert(
            id: 'narrow-3',
            peerId: const Value('peer-1'),
            senderName: const Value('Pixel'),
            body: 'Закреплённая заметка',
            status: const Value('read'),
            sentAt: now.add(const Duration(seconds: 2)),
          ),
        );
        await db.setChatMessagePinned('narrow-3', true);
      });
      await _pump(
        tester,
        test,
        const ChatScreen(),
        logicalSize: const Size(320, 720),
      );
      expect(find.textContaining('Закреплённая заметка'), findsWidgets);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byTooltip('Галерея вложений'));
      await _settle(tester);
      expect(tester.takeException(), isNull);
      expect(find.text('Галерея вложений'), findsWidgets);
      await tester.tap(find.text('Закрыть').last);
      await _settle(tester);

      await tester.tap(find.byTooltip('Экспорт переписки'));
      await _settle(tester);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Сохранить зашифрованный .lsyncchat'));
      await _settle(tester);
      expect(tester.takeException(), isNull);
      expect(find.text('Зашифрованный экспорт переписки'), findsOneWidget);
      await tester.tap(find.text('Отмена'));
      await _settle(tester);
      expect(tester.takeException(), isNull);

      // Плашка последнего закреплённого сообщения открывает список пинов.
      await tester.tap(find.text('Закреплённое сообщение'));
      await _settle(tester);
      expect(tester.takeException(), isNull);
      expect(find.text('Закреплённые сообщения'), findsOneWidget);
      await tester.tap(find.text('Закрыть').last);
      await _settle(tester);

      await tester.enterText(find.byType(TextField).first, 'сообщение');
      await tester.pump(const Duration(milliseconds: 350));
      await _settle(tester);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byTooltip('Очистить').last);
      await _settle(tester);
      expect(tester.takeException(), isNull);
    } finally {
      await disposeTestServices(tester, test);
    }
  });
}
