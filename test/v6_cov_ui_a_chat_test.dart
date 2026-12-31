import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/sync/chat/lan_chat_service.dart';
import 'package:lan_sync/ui/chat/chat_screen.dart';
import 'package:lan_sync/ui/chat/chat_threads_dialog.dart';
import 'package:lan_sync/ui/l10n_ui.dart';

import 'helpers/test_services.dart';

Future<void> _flush(WidgetTester tester, {int rounds = 6}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 15)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _waitForSnack(WidgetTester tester, String text) async {
  for (var i = 0; i < 30; i++) {
    await tester.pump(const Duration(milliseconds: 300));
    if (find.textContaining(text).evaluate().isNotEmpty) {
      return;
    }
  }
}

Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump(const Duration(milliseconds: 80));
  await tester.tap(finder);
  await tester.pump();
}

Future<void> _clearSnacks(WidgetTester tester) async {
  for (var i = 0; i < 3; i++) {
    await tester.pump(const Duration(seconds: 5));
  }
}

Future<void> _pumpChat(
  WidgetTester tester,
  TestServices test, {
  double width = 800,
  double height = 2200,
}) async {
  tester.view.physicalSize = Size(width, height);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  test.services.chat.attachConnectionProvider(() async {
    throw StateError('offline');
  });
  test.services.chat.attachPeerConnectionProvider((_) async => null);
  await tester.pumpWidget(
    testApp(test, const Scaffold(body: SafeArea(child: ChatScreen()))),
  );
  await _flush(tester);
}

Future<void> _seedMessage(
  AppDatabase db, {
  required String id,
  required String body,
  required DateTime sentAt,
  String senderName = '',
  bool outgoing = false,
  String status = 'sent',
  String kind = 'text',
  String attachmentName = '',
  String attachmentPath = '',
  int attachmentSize = 0,
  int voiceDurationMs = 0,
  String waveformJson = '[]',
  String reaction = '',
  String replyPreview = '',
  String replyToId = '',
  String groupId = '',
  bool pinned = false,
  DateTime? editedAt,
  DateTime? deletedAt,
  String threadRootId = '',
}) {
  return db.upsertChatMessage(
    ChatMessagesCompanion.insert(
      id: id,
      body: body,
      sentAt: sentAt,
      senderName: Value(senderName),
      outgoing: Value(outgoing),
      status: Value(status),
      kind: Value(kind),
      attachmentName: Value(attachmentName),
      attachmentPath: Value(attachmentPath),
      attachmentSize: Value(attachmentSize),
      voiceDurationMs: Value(voiceDurationMs),
      waveformJson: Value(waveformJson),
      reaction: Value(reaction),
      replyPreview: Value(replyPreview),
      replyToId: Value(replyToId),
      groupId: Value(groupId),
      isPinned: Value(pinned),
      pinnedAt: pinned ? Value(sentAt) : const Value.absent(),
      editedAt: editedAt == null ? const Value.absent() : Value(editedAt),
      deletedAt: deletedAt == null ? const Value.absent() : Value(deletedAt),
      threadRootId: Value(threadRootId),
    ),
  );
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  testWidgets(
    'ChatScreen: рендер всех типов сообщений, закрепления, статус, группы и вложения',
    (tester) async {
      final test = await createTestServices(tester, isWindows: true);
      try {
        final s = test.services;
        final db = s.db;
        final base = DateTime.utc(2026, 12, 31, 10);
        final pngFile = File('${test.tempDir.path}/pic.png');
        late ChatGroup group;
        await tester.runAsync(() async {
          await pngFile.writeAsBytes(
            base64Decode(
              'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
            ),
          );
          group = await s.chat.createGroup(
            name: 'Family',
            memberIds: const <String>['peer-1'],
            memberNames: const <String, String>{'peer-1': 'Pixel'},
          );
          await _seedMessage(
            db,
            id: 'm-in',
            body: 'Входящее с ответом',
            sentAt: base,
            senderName: 'Pixel',
            replyPreview: 'Предыдущее сообщение',
            reaction: '👍',
          );
          await _seedMessage(
            db,
            id: 'm-out-read',
            body: 'Прочитано мной',
            sentAt: base.add(const Duration(seconds: 1)),
            outgoing: true,
            status: 'read',
            editedAt: base.add(const Duration(minutes: 1)),
            pinned: true,
          );
          await _seedMessage(
            db,
            id: 'm-out-sent',
            body: 'Доставлено',
            sentAt: base.add(const Duration(seconds: 2)),
            outgoing: true,
            status: 'sent',
          );
          await _seedMessage(
            db,
            id: 'm-pending',
            body: 'В очереди',
            sentAt: base.add(const Duration(seconds: 3)),
            outgoing: true,
            status: 'pending',
          );
          await _seedMessage(
            db,
            id: 'm-failed',
            body: 'Ошибка',
            sentAt: base.add(const Duration(seconds: 4)),
            outgoing: true,
            status: 'failed',
          );
          await _seedMessage(
            db,
            id: 'm-deleted',
            body: 'Удалённое',
            sentAt: base.add(const Duration(seconds: 5)),
            senderName: 'Pixel',
            deletedAt: base.add(const Duration(seconds: 6)),
          );
          await _seedMessage(
            db,
            id: 'm-image',
            body: '',
            sentAt: base.add(const Duration(seconds: 7)),
            senderName: 'Pixel',
            kind: 'file',
            attachmentName: 'pic.png',
            attachmentPath: pngFile.path,
            attachmentSize: 1234,
          );
          await _seedMessage(
            db,
            id: 'm-audiofile',
            body: '',
            sentAt: base.add(const Duration(seconds: 8)),
            outgoing: true,
            kind: 'file',
            attachmentName: 'song.mp3',
            attachmentSize: 2048,
          );
          await _seedMessage(
            db,
            id: 'm-voice',
            body: '',
            sentAt: base.add(const Duration(seconds: 9)),
            senderName: 'Pixel',
            kind: 'voice',
            attachmentName: 'voice.m4a',
            attachmentSize: 4096,
            voiceDurationMs: 65000,
            waveformJson: '[0.2,0.8,0.5,1.0]',
          );
          await _seedMessage(
            db,
            id: 'm-video',
            body: '',
            sentAt: base.add(const Duration(seconds: 10)),
            outgoing: true,
            kind: 'video',
            attachmentName: 'clip.mp4',
            attachmentSize: 8192,
          );
          await _seedMessage(
            db,
            id: 'm-system',
            body: 'Группа переименована',
            sentAt: base.add(const Duration(seconds: 11)),
            kind: 'system',
          );
          await _seedMessage(
            db,
            id: 'm-missing',
            body: '',
            sentAt: base.add(const Duration(seconds: 12)),
            senderName: 'Pixel',
            kind: 'file',
            attachmentName: 'missing.bin',
            attachmentPath: '/nonexistent/missing.bin',
            attachmentSize: 10,
          );
          await _seedMessage(
            db,
            id: 'm-group',
            body: 'Групповой привет',
            sentAt: base.add(const Duration(seconds: 13)),
            senderName: 'Pixel',
            groupId: group.id,
          );
          await _seedMessage(
            db,
            id: 'm-pin2',
            body: 'Второе закреплённое',
            sentAt: base.add(const Duration(seconds: 14)),
            outgoing: true,
            status: 'sent',
            pinned: true,
          );
        });

        await _pumpChat(tester, test, height: 3000);

        expect(tester.takeException(), isNull);
        expect(
          find.text('LAN-чат с сопряжёнными устройствами'),
          findsOneWidget,
        );
        expect(
          find.textContaining('Сообщения можно писать офлайн'),
          findsOneWidget,
        );
        expect(find.text('Вы: На связи'), findsOneWidget);
        expect(find.text('Входящее с ответом'), findsOneWidget);
        expect(find.text('Предыдущее сообщение'), findsOneWidget);
        expect(find.text('Прочитано мной'), findsOneWidget);
        expect(find.text('Доставлено'), findsWidgets);
        expect(find.text('В очереди'), findsWidgets);
        expect(find.text('Ошибка'), findsOneWidget);
        expect(find.text('Сообщение удалено'), findsOneWidget);
        expect(find.text('Голосовое сообщение'), findsWidgets);
        expect(find.textContaining('01:05'), findsOneWidget);
        expect(find.text('Группа переименована'), findsOneWidget);
        expect(find.text('Групповой привет'), findsNothing);
        expect(find.text('Прочитано'), findsOneWidget);
        expect(find.text('изменено'), findsOneWidget);
        expect(find.text('Второе закреплённое'), findsOneWidget);
        expect(find.text('pic.png'), findsWidgets);
        expect(find.text('Голосовое сообщение'), findsNWidgets(2));
        expect(find.text('clip.mp4'), findsOneWidget);
        expect(find.text('missing.bin'), findsOneWidget);
        expect(
          find.textContaining('Закреплённые сообщения: 2'),
          findsOneWidget,
        );

        // Переход к закреплённым и открепление.
        await _tapVisible(
          tester,
          find.textContaining('Закреплённые сообщения: 2'),
        );
        await _flush(tester);
        expect(find.text('Закреплённые сообщения'), findsOneWidget);
        final unpinButtons = find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byTooltip('Открепить'),
        );
        expect(unpinButtons, findsNWidgets(2));
        await tester.tap(unpinButtons.first);
        await _flush(tester);
        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.byTooltip('Открепить'),
          ),
          findsOneWidget,
        );
        await tester.tap(
          find
              .descendant(
                of: find.byType(AlertDialog),
                matching: find.byType(ListTile),
              )
              .first,
        );
        await _flush(tester);
        expect(find.text('Закреплённые сообщения'), findsNothing);
        expect(find.text('Входящее с ответом'), findsOneWidget);

        // Изменение локального статуса.
        await tester.tap(find.text('Вы: На связи'));
        await _flush(tester);
        expect(find.text('Мой статус в LAN-чате'), findsOneWidget);
        await tester.tap(find.text('Занят'));
        await tester.pump();
        await tester.enterText(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.byType(TextField),
          ),
          'на встрече',
        );
        await tester.tap(find.text('Сохранить'));
        await _waitForSnack(tester, 'Статус обновлён');
        final presence = await tester.runAsync(
          () => test.services.chat.getLocalPresence(),
        );
        expect(presence!.status, 'busy');
        expect(presence.text, 'на встрече');
        expect(find.textContaining('Вы: Занят'), findsOneWidget);

        // Отмена диалога статуса не меняет состояние.
        await tester.tap(find.textContaining('Вы: Занят'));
        await _flush(tester);
        await tester.tap(find.text('Отмена').last);
        await _flush(tester);

        // Переключение на группу и обратно.
        await tester.tap(find.byType(DropdownButton<String>).first);
        await tester.pump(const Duration(milliseconds: 250));
        await tester.tap(find.text('Группа: Family').last);
        await _flush(tester);
        expect(find.text('Группа «Family»'), findsOneWidget);
        expect(
          find.textContaining('Участников: 1 · сообщения рассылаются'),
          findsOneWidget,
        );
        expect(find.text('Групповой привет'), findsOneWidget);
        expect(find.text('Управление группой'), findsOneWidget);
        expect(find.byTooltip('Групповые ключи'), findsOneWidget);
        await _tapVisible(tester, find.byTooltip('Групповые ключи'));
        await _waitForSnack(tester, 'Сервис групповых ключей недоступен');
        await tester.tap(find.byType(DropdownButton<String>).first);
        await tester.pump(const Duration(milliseconds: 250));
        await tester.tap(find.text('Личный чат').last);
        await _flush(tester);
        expect(
          find.text('LAN-чат с сопряжёнными устройствами'),
          findsOneWidget,
        );
        expect(find.text('Групповой привет'), findsNothing);

        // Закрепление и открепление чата.
        await _tapVisible(tester, find.text('Закрепить чат'));
        await _waitForSnack(tester, 'Чат закреплён');
        expect(find.text('Открепить чат'), findsOneWidget);
        await _tapVisible(tester, find.text('Открепить чат'));
        await _waitForSnack(tester, 'Чат откреплён');
        expect(find.text('Закрепить чат'), findsOneWidget);

        // Воспроизведение недоступного аудио.
        await _tapVisible(tester, find.byTooltip('Воспроизвести').first);
        await _waitForSnack(tester, 'Аудиофайл ещё не получен');
        expect(find.textContaining('Аудиофайл ещё не получен'), findsOneWidget);
      } finally {
        await disposeTestServices(tester, test);
      }
    },
  );

  testWidgets(
    'ChatScreen: отправка, ответ, реакция, правка, пересылка, удаление и очистка',
    (tester) async {
      final test = await createTestServices(tester, isWindows: true);
      try {
        final s = test.services;
        final db = s.db;
        late ChatGroup group;
        await tester.runAsync(() async {
          group = await s.chat.createGroup(
            name: 'Family',
            memberIds: const <String>['peer-1'],
          );
          await _seedMessage(
            db,
            id: 'in-1',
            body: 'Исходное сообщение',
            sentAt: DateTime.utc(2026, 12, 31, 9),
            senderName: 'Pixel',
          );
        });
        await _pumpChat(tester, test);

        final composer = find.byType(TextField).last;
        final sendButton = find.widgetWithText(FilledButton, 'Отправить');
        expect(sendButton, findsOneWidget);

        // Пустая отправка игнорируется.
        await tester.tap(sendButton);
        await _flush(tester, rounds: 2);
        expect(
          (await tester.runAsync(() => db.getChatMessagesPage(limit: 50)))
              ?.messages
              .length,
          1,
        );

        // Отправка текста.
        await tester.enterText(composer, 'Моё сообщение');
        await tester.pump(const Duration(milliseconds: 120));
        expect(
          tester.widget<TextField>(composer).controller?.text,
          'Моё сообщение',
        );
        expect(tester.widget<FilledButton>(sendButton).onPressed, isNotNull);
        await tester.tap(sendButton);
        await _flush(tester);
        expect(find.text('Моё сообщение'), findsOneWidget);
        await _waitForSnack(tester, 'Сообщение в очереди');
        expect(find.byIcon(Icons.hourglass_top_rounded), findsNothing);
        await _clearSnacks(tester);
        final afterSend = await tester.runAsync(
          () => db.getChatMessagesPage(limit: 50),
        );
        expect(
          afterSend!.messages
              .map((m) => '${m.body}/${m.outgoing}/${m.status}')
              .toList(),
          contains('Моё сообщение/true/pending'),
        );

        // Ответ: отмена и отправка.
        await _tapVisible(tester, find.byTooltip('Ответить').last);
        expect(find.textContaining('Ответ для '), findsOneWidget);
        await tester.tap(find.byTooltip('Отменить ответ'));
        await tester.pump();
        expect(find.textContaining('Ответ для '), findsNothing);
        await _tapVisible(tester, find.byTooltip('Ответить').last);
        await tester.enterText(composer, 'Ответ на сообщение');
        await tester.pump(const Duration(milliseconds: 120));
        await tester.testTextInput.receiveAction(TextInputAction.send);
        await _flush(tester);
        expect(find.text('Ответ на сообщение'), findsOneWidget);
        await _clearSnacks(tester);
        final afterReply = await tester.runAsync(
          () => db.getChatMessagesPage(limit: 50),
        );
        final replyRow = afterReply!.messages.firstWhere(
          (m) => m.body == 'Ответ на сообщение',
        );
        expect(<String>[
          'Исходное сообщение',
          'Моё сообщение',
        ], contains(replyRow.replyPreview));
        expect(replyRow.replyToId, isNotEmpty);

        // Реакция и её снятие.
        await _tapVisible(tester, find.byTooltip('Реакция').first);
        await _flush(tester);
        expect(find.text('Реакция на сообщение'), findsOneWidget);
        await tester.tap(find.text('🔥'));
        await _flush(tester);
        final reacted = await tester.runAsync(
          () => db.getChatMessagesPage(limit: 50),
        );
        expect(reacted!.messages.any((m) => m.reaction == '🔥'), isTrue);
        await _tapVisible(tester, find.byTooltip('Реакция').first);
        await _flush(tester);
        expect(find.text('Убрать реакцию'), findsOneWidget);
        await tester.tap(find.text('Убрать реакцию'));
        await _flush(tester);
        final unreacted = await tester.runAsync(
          () => db.getChatMessagesPage(limit: 50),
        );
        expect(unreacted!.messages.every((m) => m.reaction.isEmpty), isTrue);
        await _tapVisible(tester, find.byTooltip('Реакция').first);
        await _flush(tester);
        await tester.tap(find.text('Отмена').last);
        await _flush(tester);

        // Редактирование: пустой текст, затем изменение.
        await _tapVisible(tester, find.byTooltip('Редактировать').first);
        await _flush(tester);
        expect(find.text('Редактировать сообщение'), findsOneWidget);
        final editField = find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        );
        await tester.enterText(editField, '   ');
        await tester.tap(find.text('Сохранить'));
        await _waitForSnack(tester, 'Текст сообщения не может быть пустым');
        await _tapVisible(tester, find.byTooltip('Редактировать').first);
        await _flush(tester);
        await tester.enterText(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.byType(TextField),
          ),
          'Исправленный текст',
        );
        await tester.tap(find.text('Сохранить'));
        await _waitForSnack(tester, 'Сообщение изменено');
        expect(find.text('Исправленный текст'), findsOneWidget);
        final edited = await tester.runAsync(
          () => db.getChatMessagesPage(limit: 50),
        );
        expect(
          edited!.messages.any(
            (m) => m.body == 'Исправленный текст' && m.editedAt != null,
          ),
          isTrue,
        );

        // Пересылка в группу и в личный чат.
        await _tapVisible(tester, find.byTooltip('Переслать').first);
        await _flush(tester);
        expect(find.text('Переслать сообщение'), findsOneWidget);
        final forwardDialog = find.byType(AlertDialog);
        expect(
          find.descendant(of: forwardDialog, matching: find.text('Личный чат')),
          findsOneWidget,
        );
        await tester.tap(
          find.descendant(of: forwardDialog, matching: find.text('Family')),
        );
        await _waitForSnack(tester, 'Сообщение переслано в группу «Family»');
        await _clearSnacks(tester);
        await _tapVisible(tester, find.byTooltip('Переслать').first);
        await _flush(tester);
        await tester.tap(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('Личный чат'),
          ),
        );
        await _waitForSnack(tester, 'Сообщение переслано');
        await _clearSnacks(tester);
        final afterForward = await tester.runAsync(
          () => db.getChatMessagesPage(limit: 100),
        );
        expect(afterForward!.messages.length, greaterThan(4));
        final groupPage = await tester.runAsync(
          () => db.getChatMessagesPage(groupId: group.id, limit: 50),
        );
        expect(groupPage!.messages, isNotEmpty);

        // Удаление сообщения: отмена и подтверждение.
        await _tapVisible(tester, find.byTooltip('Удалить').first);
        await _flush(tester);
        expect(find.text('Удалить сообщение?'), findsOneWidget);
        await tester.tap(find.text('Отмена').last);
        await _flush(tester);
        await _tapVisible(tester, find.byTooltip('Удалить').first);
        await _flush(tester);
        await tester.tap(find.text('Удалить').last);
        await _flush(tester);
        expect(find.text('Сообщение удалено'), findsWidgets);
        final afterDelete = await tester.runAsync(
          () => db.getChatMessagesPage(limit: 100),
        );
        expect(afterDelete!.messages.any((m) => m.deletedAt != null), isTrue);

        // Очистка истории: отмена, затем подтверждение.
        await _tapVisible(tester, find.byTooltip('Очистить'));
        await _flush(tester);
        expect(find.text('Очистить историю чата?'), findsOneWidget);
        await tester.tap(find.text('Отмена').last);
        await _flush(tester);
        await _tapVisible(tester, find.byTooltip('Очистить'));
        await _flush(tester);
        await tester.tap(find.text('Очистить').last);
        await _waitForSnack(tester, 'История чата очищена');
        await _flush(tester);
        expect(find.textContaining('Пока нет сообщений'), findsOneWidget);
      } finally {
        await disposeTestServices(tester, test);
      }
    },
  );

  testWidgets(
    'ChatScreen: пагинация, поиск с фильтрами, детали, история и ветка',
    (tester) async {
      final test = await createTestServices(tester, isWindows: true);
      try {
        final s = test.services;
        final db = s.db;
        final now = DateTime.now().toUtc();
        await tester.runAsync(() async {
          await _seedMessage(
            db,
            id: 'old1',
            body: 'Секретный старый отчёт',
            sentAt: now.subtract(const Duration(days: 40)),
            senderName: 'Alice',
          );
          for (var i = 0; i < 51; i++) {
            await _seedMessage(
              db,
              id: 'fill-$i',
              body: 'Заполнитель $i',
              sentAt: now
                  .subtract(const Duration(days: 30))
                  .add(Duration(minutes: i)),
              senderName: i.isEven ? 'Alice' : 'Bob',
            );
          }
          await _seedMessage(
            db,
            id: 'old2',
            body: 'Отчёт за неделю',
            sentAt: now.subtract(const Duration(days: 2)),
            senderName: 'Bob',
            kind: 'file',
            attachmentName: 'doc.pdf',
            attachmentSize: 100,
          );
          await _seedMessage(
            db,
            id: 'old3',
            body: 'Голосовой отчёт',
            sentAt: now.subtract(const Duration(hours: 2)),
            senderName: 'Alice',
            kind: 'voice',
            attachmentName: 'note.m4a',
            attachmentSize: 200,
            voiceDurationMs: 5000,
          );
          await _seedMessage(
            db,
            id: 'old4',
            body: 'Закреплённый отчёт',
            sentAt: now.subtract(const Duration(hours: 1)),
            senderName: 'Bob',
            pinned: true,
          );
        });
        await _pumpChat(tester, test);

        expect(find.text('Показано 50 из 55'), findsOneWidget);
        expect(find.text('Загрузить ещё'), findsOneWidget);
        await _tapVisible(tester, find.text('Загрузить ещё'));
        await _flush(tester);
        expect(find.text('Показано 55 из 55'), findsOneWidget);
        expect(find.text('Загрузить ещё'), findsNothing);

        // Сообщение вне загруженного окна: попадёт только в поиск.
        await tester.runAsync(
          () => _seedMessage(
            db,
            id: 'hidden-old',
            body: 'Секретный отчёт из архива',
            sentAt: now.subtract(const Duration(days: 50)),
            senderName: 'Alice',
            replyPreview: 'Старый ответ',
            reaction: '😮',
            pinned: true,
          ),
        );
        await _flush(tester);

        final searchField = find.byType(TextField).first;
        await tester.enterText(searchField, 'отчёт');
        await tester.pump(const Duration(milliseconds: 350));
        await _flush(tester);
        expect(find.textContaining('Найдено:'), findsOneWidget);
        expect(find.textContaining('Секретный старый отчёт'), findsOneWidget);
        expect(find.textContaining('Отчёт за неделю'), findsOneWidget);
        expect(find.textContaining('Голосовой отчёт'), findsOneWidget);
        expect(find.textContaining('Закреплённый отчёт'), findsOneWidget);

        // Фильтры по типу.
        await tester.tap(find.widgetWithText(ChoiceChip, 'Текст'));
        await _flush(tester);
        expect(find.textContaining('Отчёт за неделю'), findsNothing);
        expect(find.textContaining('Голосовой отчёт'), findsNothing);
        expect(find.textContaining('Секретный старый отчёт'), findsOneWidget);
        await tester.tap(find.widgetWithText(ChoiceChip, 'Вложения'));
        await _flush(tester);
        expect(find.textContaining('Отчёт за неделю'), findsOneWidget);
        expect(find.textContaining('Секретный старый отчёт'), findsNothing);
        await tester.tap(find.widgetWithText(ChoiceChip, 'Голосовые'));
        await _flush(tester);
        expect(find.textContaining('Голосовой отчёт'), findsOneWidget);
        expect(find.textContaining('Отчёт за неделю'), findsNothing);
        await tester.tap(find.widgetWithText(ChoiceChip, 'Закреплённые'));
        await _flush(tester);
        expect(find.textContaining('Закреплённый отчёт'), findsOneWidget);
        expect(
          find.textContaining('Секретный отчёт из архива'),
          findsOneWidget,
        );
        expect(find.textContaining('Голосовой отчёт'), findsNothing);
        await tester.tap(find.widgetWithText(ChoiceChip, 'Все'));
        await _flush(tester);

        // Период: 7 дней отсекает старый отчёт.
        await tester.tap(find.text('За всё время'));
        await tester.pump(const Duration(milliseconds: 250));
        await tester.tap(find.text('7 дней').last);
        await _flush(tester);
        expect(find.textContaining('Секретный старый отчёт'), findsNothing);
        expect(find.textContaining('Отчёт за неделю'), findsOneWidget);
        await tester.tap(find.text('7 дней'));
        await tester.pump(const Duration(milliseconds: 250));
        await tester.tap(find.text('Сегодня').last);
        await _flush(tester);
        expect(find.textContaining('Отчёт за неделю'), findsNothing);
        expect(find.textContaining('Голосовой отчёт'), findsOneWidget);
        await tester.tap(find.text('Сегодня'));
        await tester.pump(const Duration(milliseconds: 250));
        await tester.tap(find.text('За всё время').last);
        await _flush(tester);
        expect(find.textContaining('Секретный старый отчёт'), findsOneWidget);

        // Фильтр по отправителю.
        await tester.tap(find.text('Все отправители'));
        await tester.pump(const Duration(milliseconds: 250));
        await tester.tap(find.text('Alice').last);
        await _flush(tester);
        expect(find.textContaining('Голосовой отчёт'), findsOneWidget);
        expect(find.textContaining('Отчёт за неделю'), findsNothing);
        await tester.tap(find.byType(DropdownButton<String>).last);
        await tester.pump(const Duration(milliseconds: 250));
        await tester.tap(find.text('Все отправители').last);
        await _flush(tester);

        // Пустой результат поиска и очистка.
        await tester.enterText(searchField, 'zzz');
        await tester.pump(const Duration(milliseconds: 350));
        await _flush(tester);
        expect(
          find.text('Сообщений по запросу «zzz» не найдено.'),
          findsOneWidget,
        );
        final clearInField = find.descendant(
          of: searchField,
          matching: find.byIcon(Icons.clear_rounded),
        );
        await tester.tap(clearInField);
        await _flush(tester);
        expect(find.text('Показано 55 из 56'), findsOneWidget);

        // Секретный отчёт из архива: поиск и диалог деталей.
        await tester.enterText(searchField, 'Секретный отчёт из архива');
        await tester.pump(const Duration(milliseconds: 350));
        await _flush(tester);
        final searchResultTile = find.descendant(
          of: find.byType(ListView),
          matching: find.textContaining('Секретный отчёт из архива'),
        );
        await tester.tap(searchResultTile);
        await _flush(tester);
        expect(find.text('Сообщение'), findsOneWidget);
        expect(find.textContaining('Alice ·'), findsOneWidget);
        expect(find.textContaining('Старый ответ'), findsOneWidget);
        expect(find.text('Закреплено'), findsOneWidget);
        expect(find.text('😮'), findsWidgets);
        await tester.tap(find.text('Ответить').last);
        await _flush(tester);
        expect(find.textContaining('Ответ для Alice'), findsOneWidget);
        await tester.tap(find.byTooltip('Отменить ответ'));
        await _flush(tester);
        // Закрепление/открепление из диалога деталей.
        await tester.tap(searchResultTile);
        await _flush(tester);
        await tester.tap(find.text('Открепить').last);
        await _waitForSnack(tester, 'Сообщение откреплено');
        await tester.tap(searchResultTile);
        await _flush(tester);
        await tester.tap(find.text('Закрепить').last);
        await _waitForSnack(tester, 'Сообщение закреплено');
        await tester.tap(searchResultTile);
        await _flush(tester);
        await tester.tap(find.text('Закрыть').last);
        await _flush(tester);

        // Очистка поиска и галерея вложений.
        await tester.tap(clearInField);
        await _flush(tester);
        await _tapVisible(tester, find.byTooltip('Галерея вложений'));
        await _flush(tester);
        expect(find.text('Галерея вложений'), findsOneWidget);
        final gallery = find.byType(AlertDialog);
        expect(
          find.descendant(of: gallery, matching: find.text('doc.pdf')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: gallery,
            matching: find.text('Голосовое сообщение'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(of: gallery, matching: find.text('Показано 2 из 2')),
          findsOneWidget,
        );
        await tester.tap(
          find.descendant(
            of: gallery,
            matching: find.widgetWithText(ChoiceChip, 'Изображения'),
          ),
        );
        await _flush(tester);
        expect(
          find.descendant(
            of: gallery,
            matching: find.text('Вложений по выбранному фильтру нет.'),
          ),
          findsOneWidget,
        );
        await tester.tap(
          find.descendant(
            of: gallery,
            matching: find.widgetWithText(ChoiceChip, 'Все'),
          ),
        );
        await _flush(tester);
        await _tapVisible(tester, find.byTooltip('Перейти к сообщению').first);
        await _flush(tester);
        expect(find.text('Галерея вложений'), findsNothing);

        // История сообщения и ветка.
        await _tapVisible(tester, find.byTooltip('История сообщения').first);
        await _flush(tester);
        expect(find.byType(ChatMessageHistoryDialog), findsOneWidget);
        await tester.tap(find.text('Закрыть').last);
        await _flush(tester);
        await _tapVisible(tester, find.byTooltip('Ветка').first);
        await _flush(tester);
        expect(find.byType(ChatThreadDialog), findsOneWidget);
        await tester.tap(find.text('Закрыть').last);
        await _flush(tester);
        expect(tester.takeException(), isNull);
      } finally {
        await disposeTestServices(tester, test);
      }
    },
  );
}
