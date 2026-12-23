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

/// Управляемые часы для детерминированных системных сообщений.
class _ManualClock {
  _ManualClock(this._now);

  DateTime _now;

  DateTime now() => _now;

  void advance(Duration duration) => _now = _now.add(duration);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Синхронизация групп чата 2.3.1', () {
    test('chat_group_update синхронизирует название, участников и системные сообщения', () async {
      final link = await _openLoopback();
      final clockA = _ManualClock(DateTime.utc(2026, 12, 23, 9));
      final clockB = _ManualClock(DateTime.utc(2026, 12, 23, 9));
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
      final eventsB = <ChatMessageRow>[];
      StreamSubscription<ChatMessageRow>? subB;
      try {
        chatA.setActiveConnection(link.clientConn);
        chatB.setActiveConnection(link.serverConn);
        subB = chatB.events.listen(eventsB.add);
        var updateCalls = 0;
        link.serverConn.registerMethodHandler('chat_push', (params) async {
          final message = await chatB.handleIncomingPush(
            link.serverConn,
            params,
          );
          return <String, dynamic>{'ok': true, 'id': message.id};
        });
        link.serverConn.registerMethodHandler('chat_group_update', (
          params,
        ) async {
          updateCalls++;
          await chatB.handleIncomingGroupUpdate(link.serverConn, params);
          return <String, dynamic>{'ok': true};
        });

        final group = await chatA.createGroup(
          name: 'Семья',
          memberIds: <String>[link.idB.deviceId],
          memberNames: <String, String>{link.idB.deviceId: 'Phone'},
        );
        // Сообщение создаёт группу и на стороне B (через chat_push).
        await chatA.sendMessage('Привет группе', groupId: group.id);
        final groupOnB = (await chatB.loadGroups()).single;
        expect(groupOnB.name, 'Семья');
        expect(groupOnB.memberIds.toSet(), <String>{
          link.idA.deviceId,
          link.idB.deviceId,
        });
        expect(await link.dbB.getChatMessagesForGroup(group.id), hasLength(1));
        expect(updateCalls, 0);

        // A переименовывает группу и добавляет участника C.
        clockA.advance(const Duration(minutes: 1));
        clockB.advance(const Duration(minutes: 1));
        final updated = await chatA.updateGroup(
          group.id,
          name: 'Друзья',
          memberIds: <String>[link.idB.deviceId, 'dev-c'],
          memberNames: <String, String>{
            link.idB.deviceId: 'Phone',
            'dev-c': 'Ноутбук',
          },
        );
        expect(updated.name, 'Друзья');
        expect(updateCalls, 1);

        final storedB = (await chatB.loadGroups()).single;
        expect(storedB.name, 'Друзья');
        expect(storedB.memberIds, hasLength(3));
        expect(storedB.memberIds.toSet(), <String>{
          link.idA.deviceId,
          link.idB.deviceId,
          'dev-c',
        });
        expect(storedB.memberNames[link.idA.deviceId], 'PC');
        expect(storedB.memberNames[link.idB.deviceId], 'Phone');
        expect(storedB.memberNames['dev-c'], 'Ноутбук');
        // Дата создания группы на B сохраняется.
        expect(storedB.createdAt.toUtc(), groupOnB.createdAt.toUtc());

        var messagesB = await link.dbB.getChatMessagesForGroup(group.id);
        expect(messagesB, hasLength(3));
        final systemB = messagesB
            .where((message) => message.kind == 'system')
            .toList();
        expect(systemB.map((message) => message.body).toSet(), <String>{
          'Группа переименована: «Семья» → «Друзья»',
          'Добавлен участник: Ноутбук',
        });
        expect(systemB.every((message) => message.groupId == group.id), isTrue);
        expect(systemB.every((message) => !message.outgoing), isTrue);
        await pumpEventQueue();
        expect(
          eventsB.where((message) => message.kind == 'system'),
          hasLength(2),
        );

        // Повторное сохранение без изменений не шлёт RPC и не плодит
        // системные сообщения.
        clockA.advance(const Duration(minutes: 1));
        await chatA.updateGroup(
          group.id,
          name: 'Друзья',
          memberIds: <String>[link.idB.deviceId, 'dev-c'],
          memberNames: <String, String>{
            link.idB.deviceId: 'Phone',
            'dev-c': 'Ноутбук',
          },
        );
        expect(updateCalls, 1);
        expect(await link.dbB.getChatMessagesForGroup(group.id), hasLength(3));

        // Повторный входящий update с теми же данными тоже ничего не меняет.
        await chatB.handleIncomingGroupUpdate(
          link.serverConn,
          <String, dynamic>{
            'groupId': group.id,
            'name': 'Друзья',
            'memberIds': <String>[link.idB.deviceId, 'dev-c'],
            'memberNames': <String, String>{
              link.idB.deviceId: 'Phone',
              'dev-c': 'Ноутбук',
            },
          },
        );
        expect(await link.dbB.getChatMessagesForGroup(group.id), hasLength(3));
        expect(updateCalls, 1);

        // A удаляет участника C — B получает системное сообщение об удалении.
        clockA.advance(const Duration(minutes: 1));
        clockB.advance(const Duration(minutes: 1));
        await chatA.updateGroup(
          group.id,
          name: 'Друзья',
          memberIds: <String>[link.idB.deviceId],
        );
        expect(updateCalls, 2);
        final afterRemoveB = (await chatB.loadGroups()).single;
        expect(afterRemoveB.memberIds.toSet(), <String>{
          link.idA.deviceId,
          link.idB.deviceId,
        });
        messagesB = await link.dbB.getChatMessagesForGroup(group.id);
        expect(messagesB, hasLength(4));
        expect(messagesB.last.kind, 'system');
        expect(messagesB.last.body, 'Участник удалён: Ноутбук');

        // Валидация входящего RPC: пустой groupId/пустой memberIds — игнор,
        // группа и переписка не меняются.
        final groupsBefore = await chatB.loadGroups();
        await chatB.handleIncomingGroupUpdate(
          link.serverConn,
          <String, dynamic>{
            'groupId': '   ',
            'name': 'Мусор',
            'memberIds': <String>['dev-x'],
          },
        );
        await chatB.handleIncomingGroupUpdate(
          link.serverConn,
          <String, dynamic>{
            'groupId': group.id,
            'name': 'Взлом',
            'memberIds': <String>[],
          },
        );
        final groupsAfter = await chatB.loadGroups();
        expect(groupsAfter.map((g) => g.id), groupsBefore.map((g) => g.id));
        final kept = groupsAfter.firstWhere((g) => g.id == group.id);
        expect(kept.name, 'Друзья');
        expect(kept.memberIds.toSet(), <String>{
          link.idA.deviceId,
          link.idB.deviceId,
        });
        expect(await link.dbB.getChatMessagesForGroup(group.id), hasLength(4));

        // Новая внешняя группа создаётся с отправителем в составе и без
        // системных сообщений; пустое название заменяется на «Группа».
        await chatB.handleIncomingGroupUpdate(
          link.serverConn,
          <String, dynamic>{
            'groupId': 'grp-ext',
            'name': '   ',
            'memberIds': <String>['dev-x'],
            'memberNames': <String, String>{'dev-x': 'Ноутбук'},
          },
        );
        final external = (await chatB.loadGroups()).firstWhere(
          (g) => g.id == 'grp-ext',
        );
        expect(external.name, 'Группа');
        expect(external.memberIds, <String>['dev-x', link.idA.deviceId]);
        expect(external.memberNames['dev-x'], 'Ноутбук');
        expect(external.memberNames[link.idA.deviceId], 'PC');
        expect(await link.dbB.getChatMessagesForGroup('grp-ext'), isEmpty);

        // Слишком длинный список участников ограничивается 50, отправитель
        // остаётся в составе.
        final manyIds = <String>[for (var i = 0; i < 60; i++) 'dev-$i'];
        await chatB.handleIncomingGroupUpdate(
          link.serverConn,
          <String, dynamic>{
            'groupId': 'grp-many',
            'name': 'Много',
            'memberIds': manyIds,
          },
        );
        final many = (await chatB.loadGroups()).firstWhere(
          (g) => g.id == 'grp-many',
        );
        expect(many.memberIds, hasLength(LanChatService.maxGroupMembers));
        expect(
          many.memberIds.toSet(),
          hasLength(LanChatService.maxGroupMembers),
        );
        expect(many.memberIds, contains(link.idA.deviceId));
        expect(many.memberIds.first, 'dev-0');
      } finally {
        await subB?.cancel();
        await chatA.dispose();
        await chatB.dispose();
        await link.close();
      }
    });

    test(
      'chat_group_leave уведомляет участников и удаляет опустевшую группу',
      () async {
        final link = await _openLoopback();
        final clockA = _ManualClock(DateTime.utc(2026, 12, 23, 10));
        final clockB = _ManualClock(DateTime.utc(2026, 12, 23, 10));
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
        final eventsA = <ChatMessageRow>[];
        StreamSubscription<ChatMessageRow>? subA;
        try {
          chatA.setActiveConnection(link.clientConn);
          chatB.setActiveConnection(link.serverConn);
          subA = chatA.events.listen(eventsA.add);
          var leaveCallsA = 0;
          link.serverConn.registerMethodHandler('chat_push', (params) async {
            final message = await chatB.handleIncomingPush(
              link.serverConn,
              params,
            );
            return <String, dynamic>{'ok': true, 'id': message.id};
          });
          link.clientConn.registerMethodHandler('chat_group_leave', (
            params,
          ) async {
            leaveCallsA++;
            await chatA.handleIncomingGroupLeave(link.clientConn, params);
            return <String, dynamic>{'ok': true};
          });

          // Группа с двумя удалёнными участниками; сообщение создаёт её на B.
          final group = await chatA.createGroup(
            name: 'Команда',
            memberIds: <String>[link.idB.deviceId, 'dev-c'],
            memberNames: <String, String>{
              link.idB.deviceId: 'Phone',
              'dev-c': 'Ноутбук',
            },
          );
          await chatA.sendMessage('Всем привет', groupId: group.id);
          final groupOnB = (await chatB.loadGroups()).single;
          expect(groupOnB.id, group.id);
          expect(groupOnB.memberIds.toSet(), <String>{
            link.idA.deviceId,
            link.idB.deviceId,
            'dev-c',
          });

          // B покидает группу: A получает уведомление и системное сообщение.
          clockB.advance(const Duration(minutes: 1));
          await chatB.leaveGroup(group.id);
          expect(leaveCallsA, 1);
          expect(await chatB.loadGroups(), isEmpty);
          expect(await link.dbB.getChatMessagesForGroup(group.id), isEmpty);

          final groupOnA = (await chatA.loadGroups()).single;
          expect(groupOnA.id, group.id);
          expect(groupOnA.memberIds, <String>['dev-c']);
          expect(groupOnA.memberNames['dev-c'], 'Ноутбук');
          final messagesA = await link.dbA.getChatMessagesForGroup(group.id);
          expect(messagesA.where((m) => m.kind == 'system'), hasLength(1));
          final systemMessage = messagesA.firstWhere((m) => m.kind == 'system');
          expect(systemMessage.body, 'Участник покинул группу: Phone');
          await pumpEventQueue();
          expect(
            eventsA.where((m) => m.body == 'Участник покинул группу: Phone'),
            hasLength(1),
          );

          // Повторный/чужой leave от не-участника игнорируется.
          await chatA.handleIncomingGroupLeave(
            link.clientConn,
            <String, dynamic>{'groupId': group.id},
          );
          expect(
            await link.dbA.getChatMessagesForGroup(group.id),
            hasLength(2),
          );
          final stillThere = (await chatA.loadGroups()).single;
          expect(stillThere.memberIds, <String>['dev-c']);
          // Пустой groupId и неизвестная группа тоже игнорируются.
          await chatA.handleIncomingGroupLeave(
            link.clientConn,
            <String, dynamic>{'groupId': ''},
          );
          await chatA.handleIncomingGroupLeave(
            link.clientConn,
            <String, dynamic>{'groupId': 'missing-group'},
          );
          expect((await chatA.loadGroups()).single.id, group.id);

          // Группа, где B — единственный удалённый участник: после выхода B
          // группа и её переписка на A удаляются.
          final solo = await chatA.createGroup(
            name: 'Двое',
            memberIds: <String>[link.idB.deviceId],
            memberNames: <String, String>{link.idB.deviceId: 'Phone'},
          );
          await chatA.sendMessage('Только для B', groupId: solo.id);
          final soloOnB = (await chatB.loadGroups()).single;
          expect(soloOnB.id, solo.id);
          expect(soloOnB.memberIds.toSet(), <String>{
            link.idA.deviceId,
            link.idB.deviceId,
          });

          clockB.advance(const Duration(minutes: 1));
          await chatB.leaveGroup(solo.id);
          expect(leaveCallsA, 2);
          expect(await chatB.loadGroups(), isEmpty);
          expect(await link.dbB.getChatMessagesForGroup(solo.id), isEmpty);
          final remainingOnA = await chatA.loadGroups();
          expect(remainingOnA.map((g) => g.id), <String>[group.id]);
          expect(await link.dbA.getChatMessagesForGroup(solo.id), isEmpty);
        } finally {
          await subA?.cancel();
          await chatA.dispose();
          await chatB.dispose();
          await link.close();
        }
      },
    );

    test('updateGroup и leaveGroup без соединений не падают', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final chat = LanChatService(db: db, localName: 'PC');
      try {
        final group = await chat.createGroup(
          name: 'Офлайн',
          memberIds: <String>['dev-b', 'dev-c'],
          memberNames: <String, String>{'dev-b': 'Phone', 'dev-c': 'Tablet'},
        );
        final updated = await chat.updateGroup(
          group.id,
          name: 'Офлайн+',
          memberIds: <String>['dev-b', 'dev-d'],
          memberNames: <String, String>{'dev-d': 'Ноутбук'},
        );
        expect(updated.name, 'Офлайн+');
        expect(updated.memberIds, <String>['dev-b', 'dev-d']);
        expect(updated.memberNames, <String, String>{
          'dev-b': 'Phone',
          'dev-d': 'Ноутбук',
        });
        final messages = await db.getChatMessagesForGroup(group.id);
        expect(messages, hasLength(3));
        expect(messages.map((m) => m.body).toSet(), <String>{
          'Группа переименована: «Офлайн» → «Офлайн+»',
          'Добавлен участник: Ноутбук',
          'Участник удалён: Tablet',
        });
        await chat.leaveGroup(group.id);
        expect(await chat.loadGroups(), isEmpty);
        expect(await db.getChatMessagesForGroup(group.id), isEmpty);
        // Повторный выход из удалённой/пустой группы не падает.
        await chat.leaveGroup(group.id);
        await chat.leaveGroup('   ');
      } finally {
        await chat.dispose();
        await db.close();
      }
    });
  });
}
