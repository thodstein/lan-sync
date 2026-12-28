import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/sync/chat/chat_export_service.dart';
import 'package:lan_sync/sync/chat/lan_chat_service.dart';

Future<void> _insert(
  AppDatabase db, {
  required String id,
  String body = '',
  String senderName = 'PC',
  bool outgoing = false,
  String status = 'sent',
  String kind = 'text',
  String attachmentName = '',
  String attachmentPath = '',
  int attachmentSize = 0,
  String groupId = '',
  String peerId = '',
  DateTime? sentAt,
  DateTime? editedAt,
  String replyToId = '',
  String replyPreview = '',
  String reaction = '',
  int voiceDurationMs = 0,
}) {
  return db.upsertChatMessage(
    ChatMessagesCompanion.insert(
      id: id,
      body: body,
      senderName: Value(senderName),
      outgoing: Value(outgoing),
      status: Value(status),
      kind: Value(kind),
      attachmentName: Value(attachmentName),
      attachmentPath: Value(attachmentPath),
      attachmentSize: Value(attachmentSize),
      groupId: Value(groupId),
      peerId: Value(peerId),
      sentAt: sentAt ?? DateTime.utc(2026, 12, 26, 12),
      editedAt: Value(editedAt),
      replyToId: Value(replyToId),
      replyPreview: Value(replyPreview),
      reaction: Value(reaction),
      voiceDurationMs: Value(voiceDurationMs),
    ),
  );
}

ChatMessageRow _row({
  required String id,
  String body = '',
  String senderName = 'PC',
  bool outgoing = true,
  String status = 'sent',
  String kind = 'text',
  String attachmentName = '',
  String attachmentPath = '',
  int attachmentSize = 0,
  String groupId = '',
  DateTime? sentAt,
  DateTime? editedAt,
  String replyToId = '',
  String replyPreview = '',
  String reaction = '',
  int voiceDurationMs = 0,
}) {
  return ChatMessageRow(
    id: id,
    peerId: '',
    senderName: senderName,
    body: body,
    outgoing: outgoing,
    status: status,
    attachmentName: attachmentName,
    attachmentPath: attachmentPath,
    attachmentSize: attachmentSize,
    sentAt: sentAt ?? DateTime.utc(2026, 12, 26, 12),
    replyToId: replyToId,
    replyPreview: replyPreview,
    reaction: reaction,
    kind: kind,
    voiceDurationMs: voiceDurationMs,
    groupId: groupId,
    isPinned: false,
    pinnedAt: null,
    editedAt: editedAt,
    threadRootId: '',
    deletedAt: null,
    deletedBy: '',
    waveformJson: '[]',
    mediaMime: '',
  );
}

Future<Set<String>> _columns(AppDatabase db, String table) async {
  final rows = await db.customSelect('PRAGMA table_info("$table")').get();
  return rows.map((row) => '${row.data['name']}').toSet();
}

Future<Set<String>> _indexes(AppDatabase db) async {
  final rows = await db
      .customSelect("SELECT name FROM sqlite_master WHERE type = 'index'")
      .get();
  return rows.map((row) => '${row.data['name']}').toSet();
}

Future<Set<String>> _tables(AppDatabase db) async {
  final rows = await db
      .customSelect("SELECT name FROM sqlite_master WHERE type = 'table'")
      .get();
  return rows.map((row) => '${row.data['name']}').toSet();
}

Future<int> _userVersion(AppDatabase db) async {
  final rows = await db.customSelect('PRAGMA user_version').get();
  return (rows.single.data.values.first as num).toInt();
}

AppDatabase _openLegacyV9() {
  return AppDatabase(
    NativeDatabase.memory(
      setup: (raw) {
        raw.execute('''
CREATE TABLE app_settings (
  id INTEGER NOT NULL DEFAULT 1 PRIMARY KEY,
  battery_threshold INTEGER NOT NULL DEFAULT 20,
  sync_video_only_while_charging INTEGER NOT NULL DEFAULT 0,
  disk_space_threshold_mb INTEGER NOT NULL DEFAULT 2048,
  bandwidth_limit_mb_per_sec INTEGER NOT NULL DEFAULT 0,
  trash_retention_days INTEGER NOT NULL DEFAULT 14,
  clipboard_auto_clear_seconds INTEGER NOT NULL DEFAULT 30,
  parallel_transfers INTEGER NOT NULL DEFAULT 2
)''');
        raw.execute('''
CREATE TABLE sync_rules (
  id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
  category TEXT NOT NULL,
  source_path TEXT NOT NULL DEFAULT '',
  target_subpath TEXT NOT NULL DEFAULT '',
  direction TEXT NOT NULL DEFAULT 'bidirectional',
  enabled INTEGER NOT NULL DEFAULT 1,
  sync_deletions INTEGER NOT NULL DEFAULT 0
)''');
        raw.execute('''
CREATE TABLE ignore_patterns (
  id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
  pattern TEXT NOT NULL UNIQUE,
  is_default INTEGER NOT NULL DEFAULT 0,
  enabled INTEGER NOT NULL DEFAULT 1
)''');
        raw.execute('''
CREATE TABLE chat_messages (
  id TEXT NOT NULL PRIMARY KEY,
  peer_id TEXT NOT NULL DEFAULT '',
  sender_name TEXT NOT NULL DEFAULT '',
  body TEXT NOT NULL,
  outgoing INTEGER NOT NULL DEFAULT 0,
  status TEXT NOT NULL DEFAULT 'sent',
  attachment_name TEXT NOT NULL DEFAULT '',
  attachment_path TEXT NOT NULL DEFAULT '',
  attachment_size INTEGER NOT NULL DEFAULT 0,
  sent_at INTEGER NOT NULL,
  reply_to_id TEXT NOT NULL DEFAULT '',
  reply_preview TEXT NOT NULL DEFAULT '',
  reaction TEXT NOT NULL DEFAULT '',
  kind TEXT NOT NULL DEFAULT 'text',
  voice_duration_ms INTEGER NOT NULL DEFAULT 0,
  group_id TEXT NOT NULL DEFAULT '',
  edited_at INTEGER
)''');
        raw.execute(
          "INSERT INTO chat_messages (id, body, sent_at) "
          "VALUES ('legacy-v9', 'old message', 1700000000)",
        );
        raw.execute('PRAGMA user_version = 9;');
      },
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Drift v10: схема и миграция', () {
    test(
      'новая БД: schemaVersion 11, колонки, таблица пинов и индексы',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        try {
          expect(db.schemaVersion, 11);
          expect(await _userVersion(db), 11);
          expect(
            await _columns(db, 'chat_messages'),
            containsAll(<String>['is_pinned', 'pinned_at']),
          );
          expect(
            await _columns(db, 'chat_thread_pins'),
            containsAll(<String>['thread_key', 'pinned_at']),
          );
          expect(await _tables(db), contains('chat_thread_pins'));
          expect(
            await _indexes(db),
            containsAll(<String>[
              'idx_chat_messages_pinned',
              'idx_chat_messages_kind_sent',
              'idx_chat_messages_sent_id',
            ]),
          );

          await _insert(db, id: 'fresh', body: 'hello');
          final row = await db.getChatMessage('fresh');
          expect(row?.isPinned, isFalse);
          expect(row?.pinnedAt, isNull);

          await db.setChatThreadPinned(
            'direct:',
            true,
            pinnedAt: DateTime.utc(2026, 12, 26, 12),
          );
          expect(await db.isChatThreadPinned('direct:'), isTrue);
        } finally {
          await db.close();
        }
      },
    );

    test('миграция v9 → v10 сохраняет сообщения и добавляет пины', () async {
      final db = _openLegacyV9();
      try {
        expect(await _userVersion(db), 11);
        expect(
          await _columns(db, 'chat_messages'),
          containsAll(<String>['is_pinned', 'pinned_at']),
        );
        expect(await _tables(db), contains('chat_thread_pins'));
        expect(
          await _indexes(db),
          containsAll(<String>[
            'idx_chat_messages_peer_sent',
            'idx_chat_messages_group_sent',
            'idx_chat_messages_pinned',
            'idx_chat_messages_kind_sent',
            'idx_chat_messages_sent_id',
          ]),
        );
        final legacy = await db.getChatMessage('legacy-v9');
        expect(legacy, isNotNull);
        expect(legacy!.body, 'old message');
        expect(legacy.isPinned, isFalse);
        expect(legacy.pinnedAt, isNull);

        expect(await db.setChatMessagePinned('legacy-v9', true), isTrue);
        final pinned = await db.getChatMessage('legacy-v9');
        expect(pinned?.isPinned, isTrue);
        expect(pinned?.pinnedAt, isNotNull);
        expect(
          (await db.getPinnedChatMessages()).map((row) => row.id),
          <String>['legacy-v9'],
        );

        await db.setChatThreadPinned(
          'group:legacy',
          true,
          pinnedAt: DateTime.utc(2026, 12, 26),
        );
        expect((await db.getChatThreadPins()).single.threadKey, 'group:legacy');
      } finally {
        await db.close();
      }
    });
  });

  group('Keyset-пагинация сообщений', () {
    test('>300 сообщений, равные sentAt: без дублей и пропусков', () async {
      final db = AppDatabase(NativeDatabase.memory());
      try {
        final base = DateTime.utc(2026, 12, 26, 10);
        for (var i = 0; i < 325; i++) {
          await _insert(
            db,
            id: 'm-${i.toString().padLeft(3, '0')}',
            body: 'message $i',
            sentAt: base.add(Duration(seconds: i ~/ 5)),
          );
        }
        // Другие беседы не должны попадать в личную ленту.
        await _insert(
          db,
          id: 'group-msg',
          body: 'group',
          groupId: 'g1',
          sentAt: base.add(const Duration(seconds: 1)),
        );
        await _insert(
          db,
          id: 'other-group-msg',
          body: 'other',
          groupId: 'g2',
          sentAt: base.add(const Duration(seconds: 2)),
        );

        final seen = <String>[];
        final pageSizes = <int>[];
        ChatMessageCursor? cursor;
        var totalReported = 0;
        var guard = 0;
        while (true) {
          guard++;
          expect(guard, lessThan(20));
          final page = await db.getChatMessagesPage(
            personalOnly: true,
            limit: 50,
            before: cursor,
          );
          totalReported = page.totalCount;
          expect(page.messages.length, lessThanOrEqualTo(50));
          pageSizes.add(page.messages.length);
          final ids = page.messages.map((message) => message.id).toList();
          expect(ids.toSet().length, ids.length, reason: 'дубли на странице');
          // Страница отсортирована по возрастанию (sentAt, id).
          for (var i = 1; i < page.messages.length; i++) {
            final prev = page.messages[i - 1];
            final next = page.messages[i];
            final cmp = prev.sentAt.compareTo(next.sentAt);
            expect(
              cmp < 0 || (cmp == 0 && prev.id.compareTo(next.id) < 0),
              isTrue,
            );
          }
          seen.addAll(ids);
          if (!page.hasMore) {
            expect(page.nextCursor, isNull);
            break;
          }
          expect(page.nextCursor, isNotNull);
          expect(page.messages, isNotEmpty);
          cursor = page.nextCursor;
        }

        expect(totalReported, 325);
        expect(pageSizes, <int>[50, 50, 50, 50, 50, 50, 25]);
        expect(seen.length, 325);
        expect(seen.toSet().length, 325);
        expect(seen, isNot(contains('group-msg')));
        expect(seen, isNot(contains('other-group-msg')));
        final expected = <String>[
          for (var i = 0; i < 325; i++) 'm-${i.toString().padLeft(3, '0')}',
        ];
        final ordered = <String>[];
        var offset = seen.length;
        for (final size in pageSizes.reversed) {
          offset -= size;
          ordered.addAll(seen.sublist(offset, offset + size));
        }
        expect(ordered, expected);
      } finally {
        await db.close();
      }
    });

    test(
      'фильтры groupId/peerId/personalOnly/pinnedOnly/kind + totalCount',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        try {
          final base = DateTime.utc(2026, 12, 26, 11);
          await _insert(
            db,
            id: 'p1',
            body: 'personal',
            peerId: 'peer-1',
            sentAt: base,
          );
          await _insert(
            db,
            id: 'p2',
            body: 'personal other peer',
            peerId: 'peer-2',
            sentAt: base.add(const Duration(seconds: 1)),
          );
          await _insert(
            db,
            id: 'g1',
            body: 'group text',
            groupId: 'group-a',
            sentAt: base.add(const Duration(seconds: 2)),
          );
          await _insert(
            db,
            id: 'g2',
            body: '',
            groupId: 'group-a',
            kind: 'voice',
            attachmentName: 'voice.m4a',
            voiceDurationMs: 1500,
            sentAt: base.add(const Duration(seconds: 3)),
          );
          await _insert(
            db,
            id: 'g3',
            body: 'other group',
            groupId: 'group-b',
            sentAt: base.add(const Duration(seconds: 4)),
          );
          await db.setChatMessagePinned('g1', true, pinnedAt: base);

          final personal = await db.getChatMessagesPage(
            personalOnly: true,
            limit: 50,
          );
          expect(personal.messages.map((m) => m.id), <String>['p1', 'p2']);
          expect(personal.totalCount, 2);
          expect(personal.hasMore, isFalse);

          final peer = await db.getChatMessagesPage(
            peerId: 'peer-2',
            limit: 50,
          );
          expect(peer.messages.map((m) => m.id), <String>['p2']);

          final groupA = await db.getChatMessagesPage(
            groupId: 'group-a',
            limit: 50,
          );
          expect(groupA.messages.map((m) => m.id), <String>['g1', 'g2']);
          expect(groupA.totalCount, 2);

          final groupVoice = await db.getChatMessagesPage(
            groupId: 'group-a',
            kind: 'voice',
            limit: 50,
          );
          expect(groupVoice.messages.map((m) => m.id), <String>['g2']);

          final groupPinned = await db.getChatMessagesPage(
            groupId: 'group-a',
            pinnedOnly: true,
            limit: 50,
          );
          expect(groupPinned.messages.map((m) => m.id), <String>['g1']);

          final small = await db.getChatMessagesPage(
            groupId: 'group-a',
            limit: 1,
          );
          expect(small.messages.map((m) => m.id), <String>['g2']);
          expect(small.hasMore, isTrue);
          expect(small.totalCount, 2);
          expect(small.nextCursor, isNotNull);
          final older = await db.getChatMessagesPage(
            groupId: 'group-a',
            limit: 1,
            before: small.nextCursor,
          );
          expect(older.messages.map((m) => m.id), <String>['g1']);
          expect(older.hasMore, isFalse);

          expect(await db.countChatMessages(personalOnly: true), 2);
          expect(
            await db.countChatMessages(groupId: 'group-a', pinnedOnly: true),
            1,
          );
          expect(await db.getChatMessageSenders(groupId: 'group-a'), <String>[
            'PC',
          ]);
        } finally {
          await db.close();
        }
      },
    );
  });

  group('SQL-поиск по истории', () {
    late AppDatabase db;
    final base = DateTime.utc(2026, 12, 20, 10);

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      await _insert(
        db,
        id: 'm1',
        body: 'Скидка 100% на всё',
        senderName: 'Alice',
        sentAt: base,
      );
      await _insert(
        db,
        id: 'm2',
        body: 'a_b test',
        senderName: 'Bob',
        groupId: 'g1',
        sentAt: base.add(const Duration(minutes: 1)),
      );
      await _insert(
        db,
        id: 'm3',
        body: r'C:\temp\file',
        senderName: 'Alice',
        groupId: 'g1',
        kind: 'file',
        attachmentName: 'file.txt',
        attachmentPath: '/secret/path/file.txt',
        attachmentSize: 12,
        sentAt: base.add(const Duration(minutes: 2)),
      );
      await _insert(
        db,
        id: 'm4',
        body: '',
        senderName: 'Bob',
        outgoing: true,
        kind: 'voice',
        attachmentName: 'voice.m4a',
        voiceDurationMs: 2500,
        attachmentSize: 100,
        sentAt: base.add(const Duration(minutes: 3)),
      );
      await _insert(
        db,
        id: 'm5',
        body: 'Другой текст',
        senderName: 'Alice',
        outgoing: true,
        kind: 'file',
        attachmentName: 'photo.JPG',
        attachmentSize: 500,
        sentAt: base.add(const Duration(minutes: 4)),
      );
      await _insert(
        db,
        id: 'm6',
        body: 'archive_100%_done',
        senderName: 'Bob',
        sentAt: base.add(const Duration(minutes: 5)),
      );
      await _insert(
        db,
        id: 'm7',
        body: '',
        senderName: 'Carol',
        kind: 'file',
        attachmentName: 'report-final.pdf',
        attachmentSize: 700,
        sentAt: base.add(const Duration(minutes: 6)),
      );
    });

    tearDown(() async {
      await db.close();
    });

    test('LIKE-эскейп %, _ и \\', () async {
      final percent = await db.searchChatMessages(
        query: '%',
        personalOnly: true,
      );
      expect(percent.messages.map((m) => m.id).toSet(), <String>{'m1', 'm6'});
      expect(percent.totalCount, 2);

      final percentExact = await db.searchChatMessages(
        query: '100%',
        personalOnly: true,
      );
      expect(percentExact.messages.map((m) => m.id).toSet(), <String>{
        'm1',
        'm6',
      });

      final underscorePersonal = await db.searchChatMessages(
        query: '_',
        personalOnly: true,
      );
      expect(underscorePersonal.messages.map((m) => m.id).toSet(), <String>{
        'm6',
      });
      final underscoreAll = await db.searchChatMessages(query: '_');
      expect(underscoreAll.messages.map((m) => m.id).toSet(), <String>{
        'm2',
        'm6',
      });
      final underscoreLiteral = await db.searchChatMessages(query: 'a_b');
      expect(underscoreLiteral.messages.map((m) => m.id), <String>['m2']);

      final backslash = await db.searchChatMessages(query: r'\');
      expect(backslash.messages.map((m) => m.id), <String>['m3']);
      final backslashPath = await db.searchChatMessages(query: r'temp\file');
      expect(backslashPath.messages.map((m) => m.id), <String>['m3']);

      // Спецсимволы без экранирования не должны матчить всё подряд.
      final none = await db.searchChatMessages(query: 'zzz%zzz');
      expect(none.messages, isEmpty);
      expect(none.totalCount, 0);
    });

    test(
      'поиск по body, attachmentName, senderName и сортировка desc',
      () async {
        final byAttachment = await db.searchChatMessages(query: 'report-final');
        expect(byAttachment.messages.map((m) => m.id), <String>['m7']);

        final bySender = await db.searchChatMessages(query: 'carol');
        expect(bySender.messages.map((m) => m.id), <String>['m7']);

        final bySenderAll = await db.searchChatMessages(query: 'ALICE');
        expect(bySenderAll.messages.map((m) => m.id), <String>[
          'm5',
          'm3',
          'm1',
        ]);
        expect(bySenderAll.totalCount, 3);

        // Кириллица ищется без учёта регистра.
        final cyrillic = await db.searchChatMessages(
          query: 'скидка',
          personalOnly: true,
        );
        expect(cyrillic.messages.map((m) => m.id), <String>['m1']);
        final cyrillicUpper = await db.searchChatMessages(
          query: 'ДРУГОЙ',
          personalOnly: true,
        );
        expect(cyrillicUpper.messages.map((m) => m.id), <String>['m5']);

        final allDesc = await db.searchChatMessages();
        expect(allDesc.messages.map((m) => m.id), <String>[
          'm7',
          'm6',
          'm5',
          'm4',
          'm3',
          'm2',
          'm1',
        ]);

        // Равные sentAt сортируются по id desc.
        await _insert(
          db,
          id: 'tie-a',
          body: 'tie',
          sentAt: DateTime.utc(2026, 12, 26, 1),
        );
        await _insert(
          db,
          id: 'tie-z',
          body: 'tie',
          sentAt: DateTime.utc(2026, 12, 26, 1),
        );
        final ties = await db.searchChatMessages(query: 'tie');
        expect(ties.messages.map((m) => m.id), <String>['tie-z', 'tie-a']);
      },
    );

    test(
      'фильтры kind/sender/outgoing/date/pinned/attachments/беседа',
      () async {
        final textGroup = await db.searchChatMessages(
          groupId: 'g1',
          kind: 'text',
        );
        expect(textGroup.messages.map((m) => m.id), <String>['m2']);

        final files = await db.searchChatMessages(kind: 'file');
        expect(files.messages.map((m) => m.id), <String>['m7', 'm5', 'm3']);

        final voice = await db.searchChatMessages(kind: 'voice');
        expect(voice.messages.map((m) => m.id), <String>['m4']);

        final outgoing = await db.searchChatMessages(outgoing: true);
        expect(outgoing.messages.map((m) => m.id), <String>['m5', 'm4']);

        final incoming = await db.searchChatMessages(outgoing: false);
        expect(incoming.messages.map((m) => m.id), <String>[
          'm7',
          'm6',
          'm3',
          'm2',
          'm1',
        ]);

        final bySender = await db.searchChatMessages(senderName: 'Alice');
        expect(bySender.messages.map((m) => m.id), <String>['m5', 'm3', 'm1']);
        final senderExact = await db.searchChatMessages(senderName: 'alice');
        expect(senderExact.messages, isEmpty);

        final dateRange = await db.searchChatMessages(
          from: base.add(const Duration(minutes: 2)),
          to: base.add(const Duration(minutes: 4)),
        );
        expect(dateRange.messages.map((m) => m.id), <String>['m5', 'm4', 'm3']);

        final withAttachments = await db.searchChatMessages(
          personalOnly: true,
          withAttachmentsOnly: true,
        );
        expect(withAttachments.messages.map((m) => m.id), <String>[
          'm7',
          'm5',
          'm4',
        ]);

        await db.setChatMessagePinned('m6', true);
        final pinned = await db.searchChatMessages(
          personalOnly: true,
          pinnedOnly: true,
        );
        expect(pinned.messages.map((m) => m.id), <String>['m6']);

        final emptyPinned = await db.searchChatMessages(
          groupId: 'g1',
          pinnedOnly: true,
        );
        expect(emptyPinned.messages, isEmpty);
      },
    );

    test('курсор и лимит поиска без дублей', () async {
      final searchBase = DateTime.utc(2026, 12, 26, 15);
      for (var i = 0; i < 12; i++) {
        await _insert(
          db,
          id: 'bulk-${i.toString().padLeft(2, '0')}',
          body: 'bulk test $i',
          sentAt: searchBase.add(Duration(seconds: i)),
        );
      }
      final collected = <String>[];
      ChatMessageCursor? cursor;
      final pageSizes = <int>[];
      var guard = 0;
      var total = 0;
      while (true) {
        guard++;
        expect(guard, lessThan(10));
        final result = await db.searchChatMessages(
          query: 'bulk test',
          limit: 5,
          before: cursor,
        );
        total = result.totalCount;
        pageSizes.add(result.messages.length);
        collected.addAll(result.messages.map((m) => m.id));
        if (!result.hasMore) {
          expect(result.nextCursor, isNull);
          break;
        }
        expect(result.nextCursor, isNotNull);
        cursor = result.nextCursor;
      }
      expect(total, 12);
      expect(pageSizes, <int>[5, 5, 2]);
      expect(collected.length, 12);
      expect(collected.toSet().length, 12);
      expect(collected.first, 'bulk-11');
      expect(collected.last, 'bulk-00');
    });
  });

  group('Вложения (галерея)', () {
    test('фильтры image/video/file/voice, сортировка desc и курсор', () async {
      final db = AppDatabase(NativeDatabase.memory());
      try {
        final base = DateTime.utc(2026, 12, 26, 13);
        await _insert(db, id: 'text', body: 'просто текст', sentAt: base);
        await _insert(
          db,
          id: 'img',
          body: 'фото',
          kind: 'file',
          attachmentName: 'photo.png',
          attachmentSize: 100,
          sentAt: base.add(const Duration(seconds: 1)),
        );
        await _insert(
          db,
          id: 'vid',
          kind: 'file',
          attachmentName: 'clip.MP4',
          attachmentSize: 200,
          sentAt: base.add(const Duration(seconds: 2)),
        );
        await _insert(
          db,
          id: 'doc',
          kind: 'file',
          attachmentName: 'doc.pdf',
          attachmentSize: 300,
          sentAt: base.add(const Duration(seconds: 3)),
        );
        await _insert(
          db,
          id: 'voice',
          kind: 'voice',
          attachmentName: 'voice.m4a',
          voiceDurationMs: 4000,
          attachmentSize: 400,
          sentAt: base.add(const Duration(seconds: 4)),
        );
        await _insert(
          db,
          id: 'group-img',
          kind: 'file',
          attachmentName: 'group.jpg',
          groupId: 'g1',
          sentAt: base.add(const Duration(seconds: 5)),
        );

        final all = await db.getChatAttachments(personalOnly: true);
        expect(all.messages.map((m) => m.id), <String>[
          'voice',
          'doc',
          'vid',
          'img',
        ]);
        expect(all.totalCount, 4);

        Future<List<String>> ids(
          String kind, {
          bool personalOnly = true,
        }) async {
          final result = await db.getChatAttachments(
            personalOnly: personalOnly,
            kind: kind,
          );
          return result.messages.map((m) => m.id).toList(growable: false);
        }

        expect(await ids('image'), <String>['img']);
        expect(await ids('video'), <String>['vid']);
        expect(await ids('file'), <String>['doc']);
        expect(await ids('voice'), <String>['voice']);
        expect(await ids('all'), <String>['voice', 'doc', 'vid', 'img']);
        expect(await ids('image', personalOnly: false), <String>[
          'group-img',
          'img',
        ]);
        final groupOnly = await db.getChatAttachments(groupId: 'g1');
        expect(groupOnly.messages.map((m) => m.id), <String>['group-img']);

        final firstPage = await db.getChatAttachments(
          personalOnly: true,
          limit: 2,
        );
        expect(firstPage.messages.map((m) => m.id), <String>['voice', 'doc']);
        expect(firstPage.hasMore, isTrue);
        expect(firstPage.nextCursor, isNotNull);
        final secondPage = await db.getChatAttachments(
          personalOnly: true,
          limit: 2,
          before: firstPage.nextCursor,
        );
        expect(secondPage.messages.map((m) => m.id), <String>['vid', 'img']);
        expect(secondPage.hasMore, isFalse);
      } finally {
        await db.close();
      }
    });
  });

  group('Закреплённые сообщения и беседы', () {
    test('закрепление/открепление, порядок, лимит 50 на беседу', () async {
      final db = AppDatabase(NativeDatabase.memory());
      try {
        final base = DateTime.utc(2026, 12, 26, 14);
        for (var i = 0; i < 51; i++) {
          await _insert(
            db,
            id: 'p-${i.toString().padLeft(2, '0')}',
            body: 'pin $i',
            sentAt: base.add(Duration(seconds: i)),
          );
        }
        await _insert(
          db,
          id: 'group-1',
          body: 'group pin',
          groupId: 'g1',
          sentAt: base,
        );

        expect(await db.setChatMessagePinned('missing', true), isFalse);
        expect(await db.setChatMessagePinned('missing', false), isFalse);

        for (var i = 0; i < 50; i++) {
          final ok = await db.setChatMessagePinned(
            'p-${i.toString().padLeft(2, '0')}',
            true,
            pinnedAt: base.add(Duration(minutes: i)),
          );
          expect(ok, isTrue);
        }
        // Повторное закрепление идемпотентно и не тратит лимит.
        expect(await db.setChatMessagePinned('p-00', true), isTrue);
        // 51-е сообщение в той же беседе — отказ.
        expect(await db.setChatMessagePinned('p-50', true), isFalse);
        final rejected = await db.getChatMessage('p-50');
        expect(rejected?.isPinned, isFalse);
        expect(rejected?.pinnedAt, isNull);

        final pinned = await db.getPinnedChatMessages(limit: 100);
        expect(pinned.length, 50);
        expect(pinned.first.id, 'p-49');
        expect(pinned.last.id, 'p-00');
        expect(
          await db.countChatMessages(pinnedOnly: true, personalOnly: true),
          50,
        );

        // Другая беседа имеет собственный лимит.
        expect(await db.setChatMessagePinned('group-1', true), isTrue);
        final groupPinned = await db.getPinnedChatMessages(groupId: 'g1');
        expect(groupPinned.map((m) => m.id), <String>['group-1']);
        final personalPinned = await db.getPinnedChatMessages(
          personalOnly: true,
        );
        expect(personalPinned.length, 50);

        // Открепление освобождает слот.
        expect(await db.setChatMessagePinned('p-00', false), isTrue);
        final unpinned = await db.getChatMessage('p-00');
        expect(unpinned?.isPinned, isFalse);
        expect(unpinned?.pinnedAt, isNull);
        expect(await db.setChatMessagePinned('p-50', true), isTrue);
        expect(
          await db.countChatMessages(pinnedOnly: true, personalOnly: true),
          50,
        );

        // Удаление сообщения убирает его из закреплённых.
        await db.deleteChatMessage('p-50');
        expect(
          (await db.getPinnedChatMessages(limit: 100)).map((m) => m.id),
          isNot(contains('p-50')),
        );
      } finally {
        await db.close();
      }
    });

    test('закреплённые беседы и очистка при удалении/очистке чата', () async {
      final db = AppDatabase(NativeDatabase.memory());
      try {
        expect(ChatThreadKey.group(' g1 '), 'group:g1');
        expect(ChatThreadKey.direct('peer-1'), 'direct:peer-1');
        expect(ChatThreadKey.direct(), 'direct:');
        expect(ChatThreadKey.forConversation(groupId: 'g1'), 'group:g1');
        expect(ChatThreadKey.forConversation(), 'direct:');
        expect(
          ChatThreadKey.forConversation(peerId: 'peer-1'),
          'direct:peer-1',
        );

        await db.setChatThreadPinned(
          'group:g1',
          true,
          pinnedAt: DateTime.utc(2026, 12, 26, 10),
        );
        await db.setChatThreadPinned(
          'direct:',
          true,
          pinnedAt: DateTime.utc(2026, 12, 26, 11),
        );
        await db.setChatThreadPinned(
          'direct:peer-1',
          true,
          pinnedAt: DateTime.utc(2026, 12, 26, 12),
        );
        // Повторный pin не меняет время.
        await db.setChatThreadPinned(
          'group:g1',
          true,
          pinnedAt: DateTime.utc(2026, 12, 27),
        );
        final pins = await db.getChatThreadPins();
        expect(pins.map((pin) => pin.threadKey), <String>[
          'direct:peer-1',
          'direct:',
          'group:g1',
        ]);
        expect(pins.last.pinnedAt.toUtc(), DateTime.utc(2026, 12, 26, 10));
        expect(await db.isChatThreadPinned('direct:'), isTrue);
        expect(await db.isChatThreadPinned('direct:peer-2'), isFalse);

        await db.setChatThreadPinned('direct:peer-1', false);
        expect(await db.isChatThreadPinned('direct:peer-1'), isFalse);

        // Удаление сообщений группы очищает её пин.
        await _insert(db, id: 'g-msg', body: 'group', groupId: 'g1');
        await _insert(db, id: 'p-msg', body: 'personal', peerId: 'peer-1');
        await _insert(db, id: 'p-msg-2', body: 'personal 2', peerId: 'peer-2');
        await db.setChatMessagePinned('g-msg', true);
        await db.deleteGroupChatMessages('g1');
        expect(await db.getChatMessage('g-msg'), isNull);
        expect(await db.isChatThreadPinned('group:g1'), isFalse);
        expect(await db.isChatThreadPinned('direct:'), isTrue);

        await db.clearChatMessages(peerId: 'peer-1');
        expect(await db.getChatMessage('p-msg'), isNull);
        expect(await db.getChatMessage('p-msg-2'), isNotNull);

        await db.setChatMessagePinned('p-msg-2', true);
        await db.setChatThreadPinned('group:g2', true);
        await db.clearChatMessages();
        expect(await db.getChatMessages(limit: 1000), isEmpty);
        expect(await db.getChatThreadPins(), isEmpty);
        expect(await db.getPinnedChatMessages(), isEmpty);
      } finally {
        await db.close();
      }
    });
  });

  group('LanChatService: обёртки Chat 2.1', () {
    test('пагинация, поиск, вложения, пины и полный экспорт', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final chat = LanChatService(db: db, localName: 'PC');
      try {
        final base = DateTime.utc(2026, 12, 26, 16);
        for (var i = 0; i < 320; i++) {
          await _insert(
            db,
            id: 'all-${i.toString().padLeft(3, '0')}',
            body: 'full history $i',
            senderName: i.isEven ? 'PC' : 'Phone',
            outgoing: i.isEven,
            sentAt: base.add(Duration(seconds: i * 2)),
          );
        }
        await _insert(
          db,
          id: 'grp-1',
          body: 'group only',
          groupId: 'g1',
          kind: 'file',
          attachmentName: 'doc.pdf',
          attachmentSize: 42,
          sentAt: base.add(const Duration(hours: 1)),
        );

        final page = await chat.loadMessagesPage(personalOnly: true, limit: 50);
        expect(page.messages.length, 50);
        expect(page.totalCount, 320);
        expect(page.hasMore, isTrue);
        expect(page.messages.last.id, 'all-319');
        final older = await chat.loadMessagesPage(
          personalOnly: true,
          limit: 50,
          before: page.nextCursor,
        );
        expect(older.messages.last.id, 'all-269');
        expect(older.messages.first.id, 'all-220');

        final search = await chat.searchMessages(
          'full history 319',
          personalOnly: true,
        );
        expect(search.messages.single.id, 'all-319');
        expect(search.messages.single.kind, 'text');

        final attachments = await chat.loadAttachments(groupId: 'g1');
        expect(attachments.messages.single.id, 'grp-1');
        expect(attachments.messages.single.attachmentPath, isEmpty);

        expect(await chat.loadSenders(groupId: 'g1'), <String>['PC']);

        final all = await chat.loadAllConversationMessages();
        expect(all.length, 320);
        expect(all.first.id, 'all-000');
        expect(all.last.id, 'all-319');
        final groupAll = await chat.loadAllConversationMessages(groupId: 'g1');
        expect(groupAll.map((m) => m.id), <String>['grp-1']);

        expect(await chat.getPinnedMessages(personalOnly: true), isEmpty);
        await chat.setMessagePinned('all-100', true);
        final pinned = await chat.getPinnedMessages(personalOnly: true);
        expect(pinned.map((m) => m.id), <String>['all-100']);
        expect(pinned.single.isPinned, isTrue);
        expect(pinned.single.pinnedAt, isNotNull);

        // Правки/реакции/путь вложения не сбрасывают закрепление.
        await db.setChatMessageEdited(
          'all-100',
          'full history edited',
          base.add(const Duration(hours: 2)),
        );
        await db.setChatReaction('all-100', '👍');
        await db.setChatAttachmentPath('all-100', '/tmp/file.bin');
        final updated = await db.getChatMessage('all-100');
        expect(updated?.isPinned, isTrue);
        expect(updated?.pinnedAt, isNotNull);
        expect(
          (await chat.searchMessages(
            'edited',
            personalOnly: true,
          )).messages.single.id,
          'all-100',
        );

        await chat.setMessagePinned('all-100', false);
        expect(await chat.getPinnedMessages(personalOnly: true), isEmpty);

        await expectLater(
          chat.setMessagePinned('missing-id', true),
          throwsA(
            isA<ChatException>().having(
              (error) => error.message,
              'message',
              'Сообщение не найдено',
            ),
          ),
        );

        // Закрепление беседы и валидация ключа.
        await chat.pinThread(ChatThreadKey.group('g1'));
        await chat.pinThread('direct:peer-1');
        await chat.pinThread('direct:');
        expect(
          (await chat.loadPinnedThreads()).map((pin) => pin.threadKey).toSet(),
          <String>{'group:g1', 'direct:peer-1', 'direct:'},
        );
        await chat.unpinThread('direct:peer-1');
        expect(await chat.isThreadPinned('direct:peer-1'), isFalse);
        await expectLater(
          chat.pinThread('bad-key'),
          throwsA(isA<ChatException>()),
        );
        await expectLater(
          chat.pinThread('group:   '),
          throwsA(isA<ChatException>()),
        );

        // Удаление сообщения и истории очищает пины.
        await chat.setMessagePinned('all-319', true);
        await chat.deleteMessage('all-319');
        expect(
          (await chat.getPinnedMessages(personalOnly: true)).map((m) => m.id),
          isNot(contains('all-319')),
        );

        final group = await chat.createGroup(
          name: 'Team',
          memberIds: const <String>['peer-1'],
        );
        await chat.pinThread(ChatThreadKey.group(group.id));
        await chat.deleteGroup(group.id);
        expect(
          await chat.isThreadPinned(ChatThreadKey.group(group.id)),
          isFalse,
        );

        await chat.clearHistory();
        expect(await chat.loadAllConversationMessages(), isEmpty);
        expect(await chat.loadPinnedThreads(), isEmpty);
      } finally {
        await chat.dispose();
        await db.close();
      }
    });

    test('лимит закреплённых сообщений в сервисе', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final chat = LanChatService(db: db, localName: 'PC');
      try {
        final base = DateTime.utc(2026, 12, 26, 17);
        for (var i = 0; i < 51; i++) {
          await _insert(
            db,
            id: 'lim-$i',
            body: 'limit $i',
            sentAt: base.add(Duration(seconds: i)),
          );
        }
        for (var i = 0; i < 50; i++) {
          await chat.setMessagePinned('lim-$i', true);
        }
        await expectLater(
          chat.setMessagePinned('lim-50', true),
          throwsA(
            isA<ChatException>().having(
              (error) => error.message,
              'message',
              contains('50'),
            ),
          ),
        );
        final last = await db.getChatMessage('lim-50');
        expect(last?.isPinned, isFalse);
        expect(await chat.getPinnedMessages().then((rows) => rows.length), 50);
      } finally {
        await chat.dispose();
        await db.close();
      }
    });
  });

  group('Шифрованный экспорт .lsyncchat', () {
    late CryptoService crypto;
    late ChatExportService export;
    final fixedNow = DateTime.utc(2026, 12, 26, 18, 30);

    setUp(() {
      crypto = CryptoService(secretStore: InMemorySecretStore());
      export = ChatExportService(crypto: crypto, clock: () => fixedNow);
    });

    Map<String, dynamic> envelopeOf(String content) {
      return Map<String, dynamic>.from(jsonDecode(content) as Map);
    }

    test(
      'roundtrip: >300 сообщений, метаданные, отсутствие путей и пароля',
      () async {
        final messages = <ChatMessageRow>[
          for (var i = 0; i < 350; i++)
            _row(
              id: 'e-${i.toString().padLeft(3, '0')}',
              body: i == 0 ? 'Секретное первое сообщение' : 'Сообщение $i',
              senderName: i.isEven ? 'PC' : 'Phone',
              outgoing: i.isEven,
              status: i.isEven ? 'read' : 'sent',
              attachmentName: i == 7 ? 'secret.pdf' : '',
              attachmentPath: '/local/secret/path/secret.pdf',
              attachmentSize: i == 7 ? 2048 : 0,
              groupId: '',
              sentAt: fixedNow.subtract(Duration(minutes: 350 - i)),
              editedAt: i == 1 ? fixedNow : null,
              replyToId: i == 2 ? 'e-001' : '',
              replyPreview: i == 2 ? 'Ответ' : '',
              reaction: i == 3 ? '🔥' : '',
              kind: i == 4 ? 'voice' : (i == 7 ? 'file' : 'text'),
              voiceDurationMs: i == 4 ? 3200 : 0,
            ),
        ];
        const passphrase = '  correct horse battery  ';
        final content = await export.encryptChatExport(
          messages: messages,
          passphrase: passphrase,
          title: 'LAN Sync — тест',
          groupId: 'g1',
          peerId: 'peer-1',
          exportedAt: fixedNow,
        );

        expect(content, isNot(contains('correct horse')));
        expect(content, isNot(contains('/local/secret/path')));
        expect(content, isNot(contains('secret.pdf')));
        expect(content, isNot(contains('Секретное первое сообщение')));
        expect(content, isNot(contains('attachmentPath')));
        expect(content, isNot(contains('attachment_path')));

        final envelope = envelopeOf(content);
        expect(envelope['format'], 'lsync-chat-export');
        expect(envelope['version'], 1);
        expect(envelope['aad'], 'lansync-chat-export-v1');
        expect(envelope['compression'], 'gzip');
        expect(envelope['exportedAt'], fixedNow.toIso8601String());
        final kdf = Map<String, dynamic>.from(envelope['kdf'] as Map);
        expect(kdf['algorithm'], 'PBKDF2-HMAC-SHA256');
        expect(kdf['iterations'], 100000);
        expect(base64Decode(kdf['salt'] as String).length, 16);
        final cipher = Map<String, dynamic>.from(envelope['cipher'] as Map);
        expect(cipher['algorithm'], 'AES-256-GCM');
        expect(base64Decode(cipher['nonce'] as String).length, 12);
        expect(base64Decode(cipher['mac'] as String).length, 16);
        expect(base64Decode(cipher['ciphertext'] as String), isNotEmpty);

        final decoded = await export.decryptChatExport(
          content,
          passphrase: 'correct horse battery',
        );
        expect(decoded.title, 'LAN Sync — тест');
        expect(decoded.groupId, 'g1');
        expect(decoded.peerId, 'peer-1');
        expect(decoded.exportedAt, fixedNow);
        expect(decoded.messages.length, 350);
        expect(decoded.messages.first.id, 'e-000');
        expect(decoded.messages.first.body, 'Секретное первое сообщение');
        expect(decoded.messages.last.id, 'e-349');
        expect(decoded.messages.first.outgoing, isTrue);
        expect(decoded.messages[1].outgoing, isFalse);
        expect(decoded.messages[1].editedAtMs, fixedNow.millisecondsSinceEpoch);
        expect(decoded.messages[2].replyToId, 'e-001');
        expect(decoded.messages[2].replyPreview, 'Ответ');
        expect(decoded.messages[3].reaction, '🔥');
        expect(decoded.messages[4].kind, 'voice');
        expect(decoded.messages[4].voiceDurationMs, 3200);
        expect(decoded.messages[7].attachmentName, 'secret.pdf');
        expect(decoded.messages[7].attachmentSize, 2048);
        expect(decoded.messages[7].status, 'sent');
        expect(
          decoded.messages[7].sentAtMs,
          messages[7].sentAt.toUtc().millisecondsSinceEpoch,
        );

        // Сериализация сообщения не содержит локального пути.
        final json = ChatExportMessage.fromRow(
          _row(
            id: 'x',
            attachmentName: 'a.bin',
            attachmentPath: '/secret/path',
          ),
        ).toJson();
        expect(json.containsKey('attachmentPath'), isFalse);
        expect(json.containsKey('attachment_path'), isFalse);
        expect(jsonEncode(json), isNot(contains('/secret/path')));
      },
    );

    test('сжатие можно отключить (compression: none)', () async {
      final content = await export.encryptChatExport(
        messages: <ChatMessageRow>[_row(id: 'one', body: 'plain')],
        passphrase: 'passphrase-123',
        compress: false,
      );
      expect(envelopeOf(content)['compression'], 'none');
      final decoded = await export.decryptChatExport(
        content,
        passphrase: 'passphrase-123',
      );
      expect(decoded.messages.single.body, 'plain');
      expect(decoded.title, 'LAN Sync — LAN-чат');
      expect(decoded.peerId, isNull);
      expect(decoded.messages.single.editedAtMs, isNull);
    });

    test('пустая переписка и валидация парольной фразы', () async {
      final empty = await export.encryptChatExport(
        messages: const <ChatMessageRow>[],
        passphrase: '12345678',
      );
      final decoded = await export.decryptChatExport(
        empty,
        passphrase: '12345678',
      );
      expect(decoded.messages, isEmpty);

      for (final bad in <String>['', '1234567', '  1234567  ']) {
        await expectLater(
          export.encryptChatExport(
            messages: const <ChatMessageRow>[],
            passphrase: bad,
          ),
          throwsA(isA<ChatExportException>()),
        );
        await expectLater(
          export.decryptChatExport(empty, passphrase: bad),
          throwsA(isA<ChatExportException>()),
        );
      }
      await expectLater(
        export.encryptChatExport(
          messages: const <ChatMessageRow>[],
          passphrase: '12345678',
          iterations: 99999,
        ),
        throwsA(isA<ChatExportException>()),
      );
      await expectLater(
        export.encryptChatExport(
          messages: const <ChatMessageRow>[],
          passphrase: '12345678',
          iterations: 1000001,
        ),
        throwsA(isA<ChatExportException>()),
      );
    });

    test('неверная фраза и подмена полей конверта отклоняются', () async {
      final content = await export.encryptChatExport(
        messages: <ChatMessageRow>[
          _row(id: 'm1', body: 'secret', attachmentName: 'file.txt'),
        ],
        passphrase: 'passphrase-123',
      );
      await expectLater(
        export.decryptChatExport(content, passphrase: 'wrong-passphrase'),
        throwsA(isA<ChatExportException>()),
      );

      Map<String, dynamic> mutate(void Function(Map<String, dynamic> env) fn) {
        final env = envelopeOf(content);
        fn(env);
        return env;
      }

      List<int> flipFirst(List<int> bytes) {
        final copy = List<int>.of(bytes);
        copy[0] = copy[0] ^ 0xFF;
        return copy;
      }

      final tampered = <String, Map<String, dynamic>>{
        'ciphertext': mutate((env) {
          final cipher = Map<String, dynamic>.from(env['cipher'] as Map);
          cipher['ciphertext'] = base64Encode(
            flipFirst(base64Decode(cipher['ciphertext'] as String)),
          );
          env['cipher'] = cipher;
        }),
        'nonce': mutate((env) {
          final cipher = Map<String, dynamic>.from(env['cipher'] as Map);
          cipher['nonce'] = base64Encode(
            flipFirst(base64Decode(cipher['nonce'] as String)),
          );
          env['cipher'] = cipher;
        }),
        'mac': mutate((env) {
          final cipher = Map<String, dynamic>.from(env['cipher'] as Map);
          cipher['mac'] = base64Encode(
            flipFirst(base64Decode(cipher['mac'] as String)),
          );
          env['cipher'] = cipher;
        }),
        'aad': mutate((env) => env['aad'] = 'lansync-chat-export-v2'),
        'format': mutate((env) => env['format'] = 'other-format'),
        'version': mutate((env) => env['version'] = 2),
        'kdf-algorithm': mutate((env) {
          final kdf = Map<String, dynamic>.from(env['kdf'] as Map);
          kdf['algorithm'] = 'PBKDF2-HMAC-SHA1';
          env['kdf'] = kdf;
        }),
        'cipher-algorithm': mutate((env) {
          final cipher = Map<String, dynamic>.from(env['cipher'] as Map);
          cipher['algorithm'] = 'AES-256-CBC';
          env['cipher'] = cipher;
        }),
        'iterations-low': mutate((env) {
          final kdf = Map<String, dynamic>.from(env['kdf'] as Map);
          kdf['iterations'] = 99999;
          env['kdf'] = kdf;
        }),
        'iterations-high': mutate((env) {
          final kdf = Map<String, dynamic>.from(env['kdf'] as Map);
          kdf['iterations'] = 1000001;
          env['kdf'] = kdf;
        }),
        'iterations-string': mutate((env) {
          final kdf = Map<String, dynamic>.from(env['kdf'] as Map);
          kdf['iterations'] = '100000';
          env['kdf'] = kdf;
        }),
        'salt-base64': mutate((env) {
          final kdf = Map<String, dynamic>.from(env['kdf'] as Map);
          kdf['salt'] = 'not base64 !!!';
          env['kdf'] = kdf;
        }),
        'nonce-base64': mutate((env) {
          final cipher = Map<String, dynamic>.from(env['cipher'] as Map);
          cipher['nonce'] = '%%%';
          env['cipher'] = cipher;
        }),
        'mac-short': mutate((env) {
          final cipher = Map<String, dynamic>.from(env['cipher'] as Map);
          cipher['mac'] = base64Encode(<int>[1, 2, 3]);
          env['cipher'] = cipher;
        }),
        'nonce-short': mutate((env) {
          final cipher = Map<String, dynamic>.from(env['cipher'] as Map);
          cipher['nonce'] = base64Encode(<int>[1, 2, 3]);
          env['cipher'] = cipher;
        }),
        'empty-ciphertext': mutate((env) {
          final cipher = Map<String, dynamic>.from(env['cipher'] as Map);
          cipher['ciphertext'] = '';
          env['cipher'] = cipher;
        }),
        'salt-short': mutate((env) {
          final kdf = Map<String, dynamic>.from(env['kdf'] as Map);
          kdf['salt'] = base64Encode(<int>[1, 2, 3, 4]);
          env['kdf'] = kdf;
        }),
        'compression': mutate((env) => env['compression'] = 'zip'),
        'compression-none': mutate((env) => env['compression'] = 'none'),
        'missing-kdf': mutate((env) => env.remove('kdf')),
        'missing-cipher': mutate((env) => env.remove('cipher')),
        'missing-aad': mutate((env) => env.remove('aad')),
        'bad-exportedAt': mutate((env) => env['exportedAt'] = 'not-a-date'),
        'exportedAt-number': mutate((env) => env['exportedAt'] = 123),
      };

      for (final entry in tampered.entries) {
        await expectLater(
          export.decryptChatExport(
            jsonEncode(entry.value),
            passphrase: 'passphrase-123',
          ),
          throwsA(isA<ChatExportException>()),
          reason: 'подмена ${entry.key} должна отклоняться',
        );
      }

      for (final bad in <String>['', '   ', '{', '[]', '"str"', 'null']) {
        await expectLater(
          export.decryptChatExport(bad, passphrase: 'passphrase-123'),
          throwsA(isA<ChatExportException>()),
        );
      }
    });
  });

  group('Текстовый экспорт .txt без лимита 300', () {
    test('loadAllConversationMessages + buildChatTranscript содержат все сообщения', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final chat = LanChatService(db: db, localName: 'PC');
      try {
        final base = DateTime.utc(2026, 12, 26, 19);
        for (var i = 0; i < 320; i++) {
          await _insert(
            db,
            id: 'txt-$i',
            body: 'Сообщение ${i.toString().padLeft(3, '0')}',
            senderName: i.isEven ? 'PC' : 'Phone',
            outgoing: i.isEven,
            sentAt: base.add(Duration(seconds: i)),
          );
        }
        await _insert(
          db,
          id: 'txt-group',
          body: 'Групповое',
          groupId: 'g1',
          sentAt: base,
        );
        final personal = await chat.loadAllConversationMessages();
        expect(personal.length, 320);
        final transcript = LanChatService.buildChatTranscript(
          personal,
          title: 'LAN Sync — LAN-чат',
        );
        expect(transcript.split('\n').first, 'LAN Sync — LAN-чат');
        expect(RegExp(r'Сообщение \d{3}').allMatches(transcript).length, 320);
        expect(transcript, contains('Сообщение 000'));
        expect(transcript, contains('Сообщение 159'));
        expect(transcript, contains('Сообщение 319'));
        expect(transcript, isNot(contains('Групповое')));

        final groupAll = await chat.loadAllConversationMessages(groupId: 'g1');
        expect(groupAll.map((m) => m.body), <String>['Групповое']);
      } finally {
        await chat.dispose();
        await db.close();
      }
    });
  });
}
