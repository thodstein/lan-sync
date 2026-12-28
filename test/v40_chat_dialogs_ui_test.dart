import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/sync/chat/group_key_service.dart';
import 'package:lan_sync/ui/chat/chat_threads_dialog.dart';
import 'package:lan_sync/ui/l10n_ui.dart';
import 'package:lan_sync/ui/theme.dart';

import 'helpers/test_services.dart';

Future<void> _settle(WidgetTester tester, {int rounds = 4}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 40)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Widget _app(Widget child) {
  return MaterialApp(
    theme: buildLanSyncTheme(Brightness.light),
    locale: const Locale('ru'),
    supportedLocales: const <Locale>[Locale('ru'), Locale('en')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    home: Scaffold(body: child),
  );
}

void main() {
  testWidgets('Chat 3.0: ветка, история сообщения и восстановление', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    final test = await createTestServices(tester, isAndroid: false);
    try {
      final db = test.services.db;
      final chat = test.services.chat;
      final now = DateTime.utc(2026, 12, 29, 10);
      await db.upsertChatMessage(
        ChatMessagesCompanion.insert(
          id: 'root',
          body: 'Корневое сообщение',
          sentAt: now,
          outgoing: const Value(true),
          senderName: const Value('Test-PC'),
        ),
      );
      await db.upsertChatMessage(
        ChatMessagesCompanion.insert(
          id: 'reply-1',
          body: 'Ответ в ветке',
          sentAt: now.add(const Duration(seconds: 5)),
          senderName: const Value('Pixel'),
          threadRootId: const Value('root'),
        ),
      );
      await db.upsertChatMessage(
        ChatMessagesCompanion.insert(
          id: 'edit-me',
          body: 'Новый текст',
          sentAt: now.add(const Duration(seconds: 10)),
          outgoing: const Value(true),
          senderName: const Value('Test-PC'),
          editedAt: Value(now.add(const Duration(minutes: 1))),
        ),
      );
      await db.addChatMessageHistory(
        ChatMessageHistoriesCompanion.insert(
          messageId: 'edit-me',
          action: 'edit',
          previousBody: const Value('Старый текст'),
          newBody: const Value('Новый текст'),
          timestamp: now.add(const Duration(minutes: 1)),
          actorName: const Value('Test-PC'),
        ),
      );
      await db.addChatMessageHistory(
        ChatMessageHistoriesCompanion.insert(
          messageId: 'edit-me',
          action: 'delete',
          previousBody: const Value('Новый текст'),
          timestamp: now.add(const Duration(minutes: 2)),
          actorName: const Value('Test-PC'),
        ),
      );

      // Ветка.
      await tester.pumpWidget(
        _app(
          ChatThreadDialog(
            chat: chat,
            rootId: 'root',
            rootPreview: 'Корневое сообщение',
          ),
        ),
      );
      await _settle(tester);
      expect(find.text('Ответ в ветке'), findsOneWidget);
      expect(find.text('Pixel'), findsOneWidget);
      // Открываем историю ответа из ветки.
      await tester.tap(find.byIcon(Icons.history_rounded).first);
      await _settle(tester);
      expect(find.text('Нет записей'), findsOneWidget);
      await tester.tap(find.text('Закрыть').last);
      await _settle(tester);
      expect(find.byType(ChatThreadDialog), findsOneWidget);
    } finally {
      await disposeTestServices(tester, test);
    }
  });

  testWidgets(
    'ChatMessageHistoryDialog: список версий, восстановление, ошибки',
    (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.625;
      addTearDown(tester.view.reset);
      final test = await createTestServices(tester, isAndroid: false);
      try {
        final db = test.services.db;
        final chat = test.services.chat;
        final now = DateTime.utc(2026, 12, 29, 11);
        await db.upsertChatMessage(
          ChatMessagesCompanion.insert(
            id: 'm-edit',
            body: 'Новый текст',
            sentAt: now,
            outgoing: const Value(true),
            senderName: const Value('Test-PC'),
            editedAt: Value(now.add(const Duration(minutes: 1))),
          ),
        );
        await db.addChatMessageHistory(
          ChatMessageHistoriesCompanion.insert(
            messageId: 'm-edit',
            action: 'edit',
            previousBody: const Value('Старый текст'),
            newBody: const Value('Новый текст'),
            timestamp: now.add(const Duration(minutes: 1)),
            actorName: const Value('Test-PC'),
          ),
        );
        await db.addChatMessageHistory(
          ChatMessageHistoriesCompanion.insert(
            messageId: 'm-edit',
            action: 'delete',
            previousBody: const Value('Новый текст'),
            timestamp: now.add(const Duration(minutes: 2)),
            actorName: const Value('Test-PC'),
          ),
        );

        await tester.pumpWidget(
          _app(
            ChatMessageHistoryDialog(
              chat: chat,
              messageId: 'm-edit',
              messagePreview: 'Новый текст',
            ),
          ),
        );
        await _settle(tester);
        expect(find.textContaining('edit · Test-PC'), findsOneWidget);
        expect(find.textContaining('− Старый текст'), findsOneWidget);
        expect(find.text('Восстановить'), findsOneWidget);
        await tester.tap(find.text('Восстановить'));
        await _settle(tester, rounds: 6);
        final restored = await db.getChatMessage('m-edit');
        expect(restored?.body, 'Старый текст');
        expect(find.textContaining('edit · Test-PC'), findsWidgets);
        // Дожидаемся завершения фонового поиска сопряжённых устройств
        // (discoverPairedPeers ждёт до 4 секунд), чтобы не оставлять таймер.
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 4200)),
        );
        await tester.pump(const Duration(milliseconds: 500));

        // Пустая история.
        await db.upsertChatMessage(
          ChatMessagesCompanion.insert(
            id: 'm-empty',
            body: 'Без истории',
            sentAt: now,
          ),
        );
        await tester.pumpWidget(
          _app(
            ChatMessageHistoryDialog(
              key: const ValueKey<String>('empty-history'),
              chat: chat,
              messageId: 'm-empty',
            ),
          ),
        );
        await _settle(tester);
        expect(find.text('Нет записей'), findsOneWidget);
      } finally {
        await disposeTestServices(tester, test);
      }
    },
  );

  testWidgets('ChatGroupKeysDialog: создание, ротация и отсутствующие ключи', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    final test = await createTestServices(tester, isAndroid: false);
    try {
      final db = test.services.db;
      final cryptoService = test.services.crypto;
      final identity = await cryptoService.loadOrCreateIdentity();
      final peerKey = base64Encode(
        List<int>.generate(32, (i) => (i + 1) % 256),
      );
      final peerX = base64Encode(List<int>.generate(32, (i) => (i + 17) % 256));
      await db.upsertPairedDevice(
        name: 'Pixel',
        platform: 'android',
        publicKey: peerKey,
        x25519PublicKey: peerX,
      );
      final peerId = CryptoService.deviceIdFromPublicKey(base64Decode(peerKey));
      final keyService = GroupKeyService(db: db, crypto: cryptoService);
      var keyChanged = 0;
      await tester.pumpWidget(
        _app(
          ChatGroupKeysDialog(
            service: keyService,
            groupId: 'grp-1',
            memberIds: <String>[identity.deviceId, peerId, 'missing-peer'],
            groupName: 'Семья',
            memberNames: <String, String>{'Pixel': 'Pixel'},
            onKeyChanged: () async {
              keyChanged++;
            },
          ),
        ),
      );
      await _settle(tester);
      expect(find.text('Семья'), findsOneWidget);
      expect(find.text('Нет записей'), findsOneWidget);

      await tester.tap(find.text('Создать новый ключ'));
      await _settle(tester, rounds: 8);
      expect(keyChanged, 1);
      expect(find.textContaining('epoch 1'), findsOneWidget);
      expect(find.textContaining('missing: missing-peer'), findsOneWidget);

      await tester.tap(find.text('Создать новый ключ'));
      await _settle(tester, rounds: 8);
      expect(keyChanged, 2);
      expect(find.textContaining('epoch 2'), findsOneWidget);
      // Ротация сохраняет старую эпоху в списке.
      expect(find.textContaining('epoch 1'), findsOneWidget);
    } finally {
      await disposeTestServices(tester, test);
    }
  });
}
