import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/network/transport/peer_lookup.dart';
import 'package:lan_sync/network/transport/secure_connection.dart';
import 'package:lan_sync/network/transport/transport_client.dart';
import 'package:lan_sync/network/transport/transport_server.dart';
import 'package:lan_sync/sync/chat/lan_chat_service.dart';
import 'package:path/path.dart' as p;

Future<int> _freePort() async {
  final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = socket.port;
  await socket.close();
  return port;
}

class _Loopback {
  _Loopback({
    required this.dbA,
    required this.dbB,
    required this.cryptoA,
    required this.cryptoB,
    required this.idA,
    required this.idB,
    required this.port,
    required this.server,
    required this.clientConn,
    required this.serverConn,
  });

  final AppDatabase dbA;
  final AppDatabase dbB;
  final CryptoService cryptoA;
  final CryptoService cryptoB;
  final DeviceIdentity idA;
  final DeviceIdentity idB;
  final int port;
  final TransportServer server;
  final SecureConnection clientConn;
  final SecureConnection serverConn;

  Future<void> close() async {
    try {
      await clientConn.close();
    } catch (_) {}
    try {
      await serverConn.close();
    } catch (_) {}
    await server.dispose();
    await dbA.close();
    await dbB.close();
  }
}

Future<_Loopback> _openLoopback() async {
  final dbA = AppDatabase(NativeDatabase.memory());
  final dbB = AppDatabase(NativeDatabase.memory());
  final cryptoA = CryptoService(secretStore: InMemorySecretStore());
  final cryptoB = CryptoService(secretStore: InMemorySecretStore());
  final idA = await cryptoA.loadOrCreateIdentity();
  final idB = await cryptoB.loadOrCreateIdentity();
  final port = await _freePort();
  final server = TransportServer(
    crypto: cryptoB,
    localName: 'Phone',
    localPlatform: 'android',
    lookupPairedPeer: (deviceId) => lookupPairedPeer(dbB, deviceId),
    onPairChannel: (_) async {},
    port: port,
  );
  try {
    await dbA.upsertPairedDevice(
      name: 'Phone',
      platform: 'android',
      publicKey: idB.ed25519PublicKeyBase64,
      lastIp: '127.0.0.1',
      port: port,
    );
    await dbB.upsertPairedDevice(
      name: 'PC',
      platform: 'windows',
      publicKey: idA.ed25519PublicKeyBase64,
      lastIp: '127.0.0.1',
      port: port,
    );
    await server.start();
    final serverConnFuture = server.connections.first;
    final client = TransportClient(
      crypto: cryptoA,
      localName: 'PC',
      localPlatform: 'windows',
      lookupPairedPeer: (deviceId) => lookupPairedPeer(dbA, deviceId),
    );
    final clientConn = await client.connect(
      host: '127.0.0.1',
      port: port,
      expectedDeviceId: idB.deviceId,
    );
    final serverConn = await serverConnFuture.timeout(
      const Duration(seconds: 5),
    );
    return _Loopback(
      dbA: dbA,
      dbB: dbB,
      cryptoA: cryptoA,
      cryptoB: cryptoB,
      idA: idA,
      idB: idB,
      port: port,
      server: server,
      clientConn: clientConn,
      serverConn: serverConn,
    );
  } catch (error) {
    await server.dispose();
    await dbA.close();
    await dbB.close();
    rethrow;
  }
}

ChatMessageRow _row({
  required String id,
  String body = '',
  String senderName = 'PC',
  String attachmentName = '',
  String attachmentPath = '',
  int attachmentSize = 0,
  String kind = 'text',
  bool outgoing = true,
  String status = 'sent',
  String groupId = '',
  String replyToId = '',
  String replyPreview = '',
  String reaction = '',
  int voiceDurationMs = 0,
  DateTime? sentAt,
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
    sentAt: sentAt ?? DateTime.utc(2026, 12, 23, 12),
    replyToId: replyToId,
    replyPreview: replyPreview,
    reaction: reaction,
    kind: kind,
    voiceDurationMs: voiceDurationMs,
    groupId: groupId,
    isPinned: false,
    pinnedAt: null,
    threadRootId: '',
    deletedAt: null,
    deletedBy: '',
    waveformJson: '[]',
    mediaMime: '',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Экспорт переписки', () {
    test('buildChatTranscript: пустая история', () {
      expect(
        LanChatService.buildChatTranscript(const <ChatMessageRow>[]),
        'LAN Sync — LAN-чат\n\nСообщений нет.\n',
      );
      expect(
        LanChatService.buildChatTranscript(
          const <ChatMessageRow>[],
          title: 'LAN Sync — группа «Семья»',
        ),
        'LAN Sync — группа «Семья»\n\nСообщений нет.\n',
      );
    });

    test('buildChatTranscript: сортировка, системные, вложения, голосовые', () {
      final messages = <ChatMessageRow>[
        _row(
          id: 'm-voice',
          senderName: 'Phone',
          body: '',
          outgoing: false,
          kind: 'voice',
          attachmentName: 'voice.m4a',
          attachmentSize: 4096,
          voiceDurationMs: 3400,
          sentAt: DateTime(2026, 12, 23, 9, 10),
        ),
        _row(
          id: 'm-attach',
          senderName: 'PC',
          body: 'Файл',
          attachmentName: 'report.pdf',
          attachmentSize: 2048,
          kind: 'file',
          sentAt: DateTime(2026, 12, 23, 9, 9),
        ),
        _row(
          id: 'm-out-empty-name',
          senderName: '',
          body: 'Ответ',
          sentAt: DateTime(2026, 12, 23, 9, 7),
        ),
        _row(
          id: 'm-in',
          senderName: 'Phone',
          body: 'Привет!',
          outgoing: false,
          sentAt: DateTime(2026, 12, 23, 9, 5),
        ),
        _row(
          id: 'm-system',
          senderName: '',
          body: 'Группа переименована: «Семья» → «Друзья»',
          outgoing: false,
          kind: 'system',
          sentAt: DateTime(2026, 12, 23, 9, 1),
        ),
      ];
      final text = LanChatService.buildChatTranscript(
        messages,
        title: 'LAN Sync — группа «Друзья»',
      );
      final lines = text.split('\n');
      expect(lines.first, 'LAN Sync — группа «Друзья»');
      expect(lines[1], isEmpty);

      final expected = <String>[
        '— Группа переименована: «Семья» → «Друзья» —',
        '[23.12.2026 09:05] Phone: Привет!',
        '[23.12.2026 09:07] Вы: Ответ',
        '[23.12.2026 09:09] PC: Файл [вложение: report.pdf, 2.0 КБ]',
        '[23.12.2026 09:10] Phone: [голосовое, 3 с]',
      ];
      final bodyLines = lines
          .skip(2)
          .where((line) => line.isNotEmpty)
          .toList(growable: false);
      expect(bodyLines, expected);

      // Исходный список не мутируется и не сортируется на месте.
      expect(messages.first.id, 'm-voice');
    });

    test('buildChatTranscript: размер вложения в байтах', () {
      final text = LanChatService.buildChatTranscript(<ChatMessageRow>[
        _row(
          id: 'small',
          body: '',
          attachmentName: 'note.txt',
          attachmentSize: 512,
          kind: 'file',
          sentAt: DateTime(2026, 12, 23, 9),
        ),
      ]);
      expect(text, contains('[вложение: note.txt, 512 Б]'));
    });
  });

  group('Пересылка сообщений', () {
    test('forwardMessage: валидация без соединения', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final chat = LanChatService(db: db, localName: 'PC');
      final tempDir = await Directory.systemTemp.createTemp(
        'lan_sync_forward_validation_',
      );
      try {
        // Нечего пересылать: ни текста, ни вложения.
        await expectLater(
          chat.forwardMessage(_row(id: 'empty')),
          throwsA(
            isA<ChatException>().having(
              (error) => error.message,
              'message',
              'Нечего пересылать',
            ),
          ),
        );
        // Вложение без файла на диске и без подписи.
        await expectLater(
          chat.forwardMessage(
            _row(
              id: 'missing-file',
              attachmentName: 'gone.bin',
              attachmentPath: p.join(tempDir.path, 'gone.bin'),
            ),
          ),
          throwsA(
            isA<ChatException>().having(
              (error) => error.message,
              'message',
              'Вложение недоступно для пересылки',
            ),
          ),
        );
        // Вложение без пути и без подписи.
        await expectLater(
          chat.forwardMessage(_row(id: 'no-path', attachmentName: 'gone.bin')),
          throwsA(isA<ChatException>()),
        );
      } finally {
        await chat.dispose();
        await db.close();
        await tempDir.delete(recursive: true);
      }
    });

    test(
      'forwardMessage: текст и вложения через loopback, группы и очередь',
      () async {
        final link = await _openLoopback();
        final chatA = LanChatService(db: link.dbA, localName: 'PC');
        final chatB = LanChatService(db: link.dbB, localName: 'Phone');
        final tempDir = await Directory.systemTemp.createTemp(
          'lan_sync_forward_',
        );
        try {
          final attachment = File(p.join(tempDir.path, 'doc.txt'));
          await attachment.writeAsString('hello attachment');

          chatA.setActiveConnection(link.clientConn);
          chatB.setActiveConnection(link.serverConn);
          var pushCalls = 0;
          link.serverConn.registerMethodHandler('chat_push', (params) async {
            pushCalls++;
            final message = await chatB.handleIncomingPush(
              link.serverConn,
              params,
            );
            return <String, dynamic>{'ok': true, 'id': message.id};
          });

          // Исходное сообщение и пересылка текста в личный чат.
          final source = await chatA.sendMessage('Исходный текст');
          expect(pushCalls, 1);
          final sourceRow = _row(
            id: source.id,
            body: source.body,
            senderName: source.senderName,
            outgoing: source.outgoing,
            groupId: source.groupId,
            sentAt: source.sentAt,
          );
          final forwarded = await chatA.forwardMessage(sourceRow);
          expect(forwarded.id, isNot(source.id));
          expect(forwarded.body, 'Исходный текст');
          expect(forwarded.outgoing, isTrue);
          expect(forwarded.status, 'sent');
          expect(forwarded.groupId, isEmpty);
          expect(pushCalls, 2);
          final received = await link.dbB.getChatMessage(forwarded.id);
          expect(received, isNotNull);
          expect(received?.body, 'Исходный текст');
          expect(received?.outgoing, isFalse);
          expect(received?.senderName, 'PC');
          expect(received?.id, forwarded.id);

          // Пересылка в группу: ответы и реакции не переносятся.
          final group = await chatA.createGroup(
            name: 'Команда',
            memberIds: <String>[link.idB.deviceId],
            memberNames: <String, String>{link.idB.deviceId: 'Phone'},
          );
          final groupForward = await chatA.forwardMessage(
            _row(
              id: 'with-reply',
              body: 'Текст в группу',
              replyToId: 'quoted-id',
              replyPreview: 'Цитата',
              reaction: '👍',
            ),
            targetGroupId: group.id,
          );
          expect(groupForward.outgoing, isTrue);
          expect(groupForward.status, 'sent');
          expect(groupForward.groupId, group.id);
          expect(groupForward.body, 'Текст в группу');
          expect(groupForward.replyToId, isEmpty);
          expect(groupForward.replyPreview, isEmpty);
          expect(groupForward.reaction, isEmpty);
          final groupMessagesOnB = await link.dbB.getChatMessagesForGroup(
            group.id,
          );
          expect(groupMessagesOnB, hasLength(1));
          expect(groupMessagesOnB.single.body, 'Текст в группу');
          expect(groupMessagesOnB.single.replyPreview, isEmpty);
          final groupOnB = (await chatB.loadGroups()).single;
          expect(groupOnB.name, 'Команда');
          expect(
            groupOnB.memberIds,
            containsAll(<String>[link.idA.deviceId, link.idB.deviceId]),
          );

          // Пересылка вложения с существующим файлом.
          var uploads = 0;
          chatA.attachAttachmentUploader((
            connection,
            messageId,
            localPath,
          ) async {
            uploads++;
            expect(localPath, attachment.path);
            expect(connection.remoteDeviceId, link.idB.deviceId);
          });
          final attachmentForward = await chatA.forwardMessage(
            _row(
              id: 'attach-source',
              body: 'Подпись к файлу',
              attachmentName: 'doc.txt',
              attachmentPath: attachment.path,
              attachmentSize: 16,
              kind: 'file',
            ),
          );
          expect(attachmentForward.outgoing, isTrue);
          expect(attachmentForward.status, 'sent');
          expect(attachmentForward.kind, 'file');
          expect(attachmentForward.body, 'Подпись к файлу');
          expect(attachmentForward.attachmentName, 'doc.txt');
          expect(attachmentForward.attachmentPath, attachment.path);
          expect(attachmentForward.attachmentSize, attachment.lengthSync());
          expect(uploads, 1);
          final attachmentOnB = await link.dbB.getChatMessage(
            attachmentForward.id,
          );
          expect(attachmentOnB?.attachmentName, 'doc.txt');
          expect(attachmentOnB?.body, 'Подпись к файлу');
          expect(attachmentOnB?.kind, 'file');
          expect(attachmentOnB?.outgoing, isFalse);

          // Вложение пропало с диска, но есть подпись — пересылается текст.
          final textOnly = await chatA.forwardMessage(
            _row(
              id: 'attach-missing',
              body: 'Только подпись',
              attachmentName: 'gone.bin',
              attachmentPath: p.join(tempDir.path, 'gone.bin'),
              attachmentSize: 10,
              kind: 'file',
            ),
          );
          expect(textOnly.outgoing, isTrue);
          expect(textOnly.status, 'sent');
          expect(textOnly.body, 'Только подпись');
          expect(textOnly.attachmentName, isEmpty);
          expect(textOnly.attachmentPath, isEmpty);
          expect(textOnly.kind, 'text');
          final textOnlyOnB = await link.dbB.getChatMessage(textOnly.id);
          expect(textOnlyOnB?.body, 'Только подпись');
          expect(textOnlyOnB?.attachmentName, isEmpty);

          // Без соединения пересылка ставится в очередь.
          chatA.setActiveConnection(null);
          final pending = await chatA.forwardMessage(
            _row(id: 'offline-source', body: 'Офлайн-пересылка'),
          );
          expect(pending.outgoing, isTrue);
          expect(pending.status, 'pending');
          expect(pending.body, 'Офлайн-пересылка');
          final storedPending = await link.dbA.getChatMessage(pending.id);
          expect(storedPending?.body, 'Офлайн-пересылка');
          expect(storedPending?.status, 'pending');
        } finally {
          await chatA.dispose();
          await chatB.dispose();
          await link.close();
          await tempDir.delete(recursive: true);
        }
      },
    );
  });
}
