import 'dart:async';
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

/// Управляемые часы для детерминированных проверок времени и троттлинга.
class _ManualClock {
  _ManualClock(this._now);

  DateTime _now;

  DateTime now() => _now;

  void advance(Duration duration) => _now = _now.add(duration);
}

Matcher _chatExceptionWith(String message) => throwsA(
  isA<ChatException>().having((error) => error.message, 'message', message),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Группы чата 2.0', () {
    test('updateGroup сохраняет изменения и добавляет системные сообщения', () async {
      final clock = _ManualClock(DateTime.utc(2026, 12, 23, 9));
      final db = AppDatabase(NativeDatabase.memory());
      final chat = LanChatService(db: db, localName: 'PC', clock: clock.now);
      final events = <ChatMessageRow>[];
      final subscription = chat.events.listen(events.add);
      try {
        final group = await chat.createGroup(
          name: 'Семья',
          memberIds: <String>['dev-b'],
          memberNames: <String, String>{'dev-b': 'Phone'},
        );
        expect(group.name, 'Семья');
        expect(group.memberNames, <String, String>{'dev-b': 'Phone'});
        // createGroup не добавляет системных сообщений (совместимость).
        expect(await db.getChatMessagesForGroup(group.id), isEmpty);

        clock.advance(const Duration(minutes: 1));
        final updated = await chat.updateGroup(
          group.id,
          name: '  Друзья  ',
          memberIds: <String>['dev-b', 'dev-c', 'dev-c'],
          memberNames: <String, String>{'dev-c': 'Ноутбук', 'ignored': 'X'},
        );
        expect(updated.name, 'Друзья');
        expect(updated.createdAt.toUtc(), group.createdAt.toUtc());
        expect(updated.memberIds, <String>['dev-b', 'dev-c']);
        expect(updated.memberNames, <String, String>{
          'dev-b': 'Phone',
          'dev-c': 'Ноутбук',
        });
        final stored = (await chat.loadGroups()).single;
        expect(stored.name, 'Друзья');
        expect(stored.memberIds, <String>['dev-b', 'dev-c']);
        expect(stored.memberNames, <String, String>{
          'dev-b': 'Phone',
          'dev-c': 'Ноутбук',
        });
        expect(stored.memberNames.containsKey('ignored'), isFalse);
        expect(stored.createdAt.toUtc(), group.createdAt.toUtc());

        var messages = await db.getChatMessagesForGroup(group.id);
        expect(messages, hasLength(2));
        expect(messages.every((m) => m.kind == 'system'), isTrue);
        expect(messages.every((m) => m.groupId == group.id), isTrue);
        expect(messages.every((m) => !m.outgoing), isTrue);
        expect(messages.every((m) => m.status == 'sent'), isTrue);
        expect(messages.every((m) => m.senderName.isEmpty), isTrue);
        expect(messages.map((m) => m.sentAt.toUtc()).toSet(), <DateTime>{
          DateTime.utc(2026, 12, 23, 9, 1),
        });
        expect(messages.map((m) => m.body).toSet(), <String>{
          'Группа переименована: «Семья» → «Друзья»',
          'Добавлен участник: Ноутбук',
        });
        await pumpEventQueue();
        expect(events, hasLength(2));
        expect(
          events.map((m) => m.id).toSet(),
          messages.map((m) => m.id).toSet(),
        );

        // Повторное сохранение без изменений не добавляет системных сообщений.
        clock.advance(const Duration(minutes: 1));
        final unchanged = await chat.updateGroup(
          group.id,
          name: 'Друзья',
          memberIds: <String>['dev-b', 'dev-c'],
          memberNames: <String, String>{'dev-b': 'Phone', 'dev-c': 'Ноутбук'},
        );
        expect(unchanged.name, 'Друзья');
        expect(await db.getChatMessagesForGroup(group.id), hasLength(2));
        await pumpEventQueue();
        expect(events, hasLength(2));

        // Прежние имена сохраняются; новый участник без имени получает id.
        clock.advance(const Duration(minutes: 1));
        final fallback = await chat.updateGroup(
          group.id,
          name: 'Друзья',
          memberIds: <String>['dev-b', 'dev-c', 'dev-d'],
        );
        expect(fallback.memberNames, <String, String>{
          'dev-b': 'Phone',
          'dev-c': 'Ноутбук',
          'dev-d': 'dev-d',
        });
        messages = await db.getChatMessagesForGroup(group.id);
        expect(messages, hasLength(3));
        expect(
          messages.map((m) => m.body),
          contains('Добавлен участник: dev-d'),
        );
        await pumpEventQueue();
        expect(events, hasLength(3));

        // Удаление нескольких участников перечисляет имена через запятую.
        clock.advance(const Duration(minutes: 1));
        final trimmedMembers = await chat.updateGroup(
          group.id,
          name: 'Друзья',
          memberIds: <String>['dev-b'],
        );
        expect(trimmedMembers.memberIds, <String>['dev-b']);
        messages = await db.getChatMessagesForGroup(group.id);
        expect(messages, hasLength(4));
        expect(
          messages.map((m) => m.body),
          contains('Участник удалён: Ноутбук, dev-d'),
        );
        await pumpEventQueue();
        expect(events, hasLength(4));

        // Добавление нескольких участников перечисляет имена через запятую.
        clock.advance(const Duration(minutes: 1));
        final multi = await chat.updateGroup(
          group.id,
          name: 'Друзья',
          memberIds: <String>['dev-b', 'dev-e', 'dev-f'],
          memberNames: <String, String>{
            'dev-e': 'Планшет',
            'dev-f': 'Телевизор',
          },
        );
        expect(multi.memberIds, <String>['dev-b', 'dev-e', 'dev-f']);
        messages = await db.getChatMessagesForGroup(group.id);
        expect(messages, hasLength(5));
        expect(
          messages.map((m) => m.body),
          contains('Добавлен участник: Планшет, Телевизор'),
        );
        await pumpEventQueue();
        expect(events, hasLength(5));
      } finally {
        await subscription.cancel();
        await chat.dispose();
        await db.close();
      }
    });

    test('renameGroup сохраняет участников, валидация updateGroup', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final chat = LanChatService(db: db, localName: 'PC');
      try {
        final group = await chat.createGroup(
          name: 'Семья',
          memberIds: <String>['dev-b', 'dev-c'],
          memberNames: <String, String>{'dev-b': 'Phone', 'dev-c': 'Tablet'},
        );
        final renamed = await chat.renameGroup(group.id, '  Родные  ');
        expect(renamed.name, 'Родные');
        expect(renamed.memberIds, <String>['dev-b', 'dev-c']);
        expect(renamed.memberNames, <String, String>{
          'dev-b': 'Phone',
          'dev-c': 'Tablet',
        });
        expect((await chat.loadGroups()).single.name, 'Родные');
        final messages = await db.getChatMessagesForGroup(group.id);
        expect(messages, hasLength(1));
        expect(messages.single.kind, 'system');
        expect(
          messages.single.body,
          'Группа переименована: «Семья» → «Родные»',
        );

        await expectLater(
          chat.updateGroup(
            'missing-group',
            name: 'X',
            memberIds: <String>['dev-b'],
          ),
          _chatExceptionWith('Группа не найдена'),
        );
        await expectLater(
          chat.renameGroup('missing-group', 'X'),
          _chatExceptionWith('Группа не найдена'),
        );
        await expectLater(
          chat.updateGroup(group.id, name: '   ', memberIds: <String>['dev-b']),
          _chatExceptionWith('Введите название группы'),
        );
        await expectLater(
          chat.updateGroup(
            group.id,
            name: 'a' * (LanChatService.maxGroupNameLength + 1),
            memberIds: <String>['dev-b'],
          ),
          _chatExceptionWith('Слишком длинное название группы'),
        );
        await expectLater(
          chat.updateGroup(group.id, name: 'Ок', memberIds: <String>['  ', '']),
          _chatExceptionWith('Выберите хотя бы одно устройство для группы'),
        );
        await expectLater(
          chat.updateGroup(
            group.id,
            name: 'Ок',
            memberIds: <String>[for (var i = 0; i < 51; i++) 'dev-$i'],
          ),
          throwsA(isA<ChatException>()),
        );

        // После ошибок валидации группа и её сообщения не изменились.
        expect((await chat.loadGroups()).single.name, 'Родные');
        expect(await db.getChatMessagesForGroup(group.id), hasLength(1));

        // Граница длины названия (80 символов) допустима.
        final maxName = 'a' * LanChatService.maxGroupNameLength;
        final renamedMax = await chat.renameGroup(group.id, maxName);
        expect(renamedMax.name, maxName);
        expect(await db.getChatMessagesForGroup(group.id), hasLength(2));
      } finally {
        await chat.dispose();
        await db.close();
      }
    });

    test('leaveGroup и deleteGroup удаляют группу и её сообщения', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final chat = LanChatService(db: db, localName: 'PC');
      try {
        final first = await chat.createGroup(
          name: 'Первая',
          memberIds: <String>['dev-b'],
          memberNames: <String, String>{'dev-b': 'Phone'},
        );
        final second = await chat.createGroup(
          name: 'Вторая',
          memberIds: <String>['dev-c'],
          memberNames: <String, String>{'dev-c': 'Tablet'},
        );
        await chat.updateGroup(
          first.id,
          name: 'Первая (обновлено)',
          memberIds: <String>['dev-b'],
        );
        await chat.sendMessage('Привет первой группе', groupId: first.id);
        await chat.sendMessage('Привет второй группе', groupId: second.id);
        expect(await db.getChatMessagesForGroup(first.id), hasLength(2));
        expect(await db.getChatMessagesForGroup(second.id), hasLength(1));

        await chat.leaveGroup(first.id);
        final remaining = await chat.loadGroups();
        expect(remaining.map((group) => group.id), <String>[second.id]);
        expect(await db.getChatMessagesForGroup(first.id), isEmpty);
        expect(await db.getChatMessagesForGroup(second.id), hasLength(1));

        // Повторный выход из уже удалённой группы не падает.
        await chat.leaveGroup(first.id);
        expect((await chat.loadGroups()).map((group) => group.id), <String>[
          second.id,
        ]);

        // deleteGroup продолжает работать.
        await chat.deleteGroup(second.id);
        expect(await chat.loadGroups(), isEmpty);
        expect(await db.getChatMessagesForGroup(second.id), isEmpty);
      } finally {
        await chat.dispose();
        await db.close();
      }
    });

    test(
      'групповой chat_typing рассылается участникам с отдельным троттлингом',
      () async {
        final link = await _openLoopback();
        final clockA = _ManualClock(DateTime.utc(2026, 12, 23, 12));
        final clockB = _ManualClock(DateTime.utc(2026, 12, 23, 12));
        final chatA = LanChatService(
          db: link.dbA,
          localName: 'PC',
          clock: clockA.now,
        );
        final chatB = LanChatService(
          db: link.dbB,
          localName: 'Phone',
          clock: clockB.now,
        );
        var typingCalls = 0;
        var peerOffline = true;
        final events = <ChatTypingEvent>[];
        StreamSubscription<ChatTypingEvent>? typingSub;
        try {
          chatA.setActiveConnection(link.clientConn);
          chatB.setActiveConnection(link.serverConn);
          link.serverConn.registerMethodHandler('chat_typing', (params) async {
            typingCalls++;
            chatB.handleIncomingTyping(link.serverConn, params);
            return <String, dynamic>{'ok': true};
          });
          typingSub = chatB.typingEvents.listen(events.add);

          final group = await chatA.createGroup(
            name: 'Команда',
            memberIds: <String>[link.idB.deviceId, 'offline-device'],
            memberNames: <String, String>{
              link.idB.deviceId: 'Phone',
              'offline-device': 'Offline',
            },
          );
          chatA.attachPeerConnectionProvider((peerId) async {
            if (peerOffline) {
              return null;
            }
            return peerId == link.idB.deviceId ? link.clientConn : null;
          });
          // Групповая рассылка не зависит от активного личного соединения.
          chatA.setActiveConnection(null);

          // Нет соединений — RPC не уходит, троттлинг откатывается.
          await chatA.sendTyping(true, groupId: group.id);
          await pumpEventQueue();
          expect(typingCalls, 0);
          expect(events, isEmpty);
          expect(chatB.isPeerTyping(link.idA.deviceId), isFalse);

          // Связь появилась: первое «печатает…» уходит сразу, офлайн-участник
          // не мешает доставке остальным.
          peerOffline = false;
          await chatA.sendTyping(true, groupId: group.id);
          await pumpEventQueue();
          expect(typingCalls, 1);
          expect(events, hasLength(1));
          expect(events.last.typing, isTrue);
          expect(events.last.peerId, link.idA.deviceId);
          expect(events.last.senderName, 'PC');
          expect(chatB.isPeerTyping(link.idA.deviceId), isTrue);

          // Повторное «печатает…» в пределах интервала не шлёт RPC.
          clockA.advance(const Duration(seconds: 1));
          await chatA.sendTyping(true, groupId: group.id);
          await pumpEventQueue();
          expect(typingCalls, 1);
          expect(events, hasLength(1));

          // «Перестал печатать» уходит сразу и снимает индикатор.
          await chatA.sendTyping(false, groupId: group.id);
          await pumpEventQueue();
          expect(typingCalls, 2);
          expect(events, hasLength(2));
          expect(events.last.typing, isFalse);
          expect(chatB.isPeerTyping(link.idA.deviceId), isFalse);
          expect(chatB.typingStateFor(link.idA.deviceId), isNull);

          // Повторное «не печатает» не шлёт лишний RPC.
          await chatA.sendTyping(false, groupId: group.id);
          await pumpEventQueue();
          expect(typingCalls, 2);

          // Личный typing по-прежнему работает при активном соединении.
          chatA.setActiveConnection(link.clientConn);
          await chatA.sendTyping(true);
          await pumpEventQueue();
          expect(typingCalls, 3);
          expect(events, hasLength(3));
          expect(events.last.typing, isTrue);
          expect(chatB.isPeerTyping(link.idA.deviceId), isTrue);

          await chatA.sendTyping(false);
          await pumpEventQueue();
          expect(typingCalls, 4);
          expect(events, hasLength(4));
          expect(events.last.typing, isFalse);
          expect(chatB.isPeerTyping(link.idA.deviceId), isFalse);
        } finally {
          await typingSub?.cancel();
          await chatA.dispose();
          await chatB.dispose();
          await link.close();
        }
      },
    );
  });
}
