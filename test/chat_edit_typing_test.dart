import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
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

/// Управляемые часы для детерминированных проверок editedAt/тайм-аутов.
class _ManualClock {
  _ManualClock(this._now);

  DateTime _now;

  DateTime now() => _now;

  void advance(Duration duration) => _now = _now.add(duration);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Чат 2.1: редактирование и индикатор набора', () {
    test(
      'редактирование личного сообщения синхронизируется через loopback',
      () async {
        final link = await _openLoopback();
        final clockA = _ManualClock(DateTime.utc(2026, 12, 22, 10));
        final clockB = _ManualClock(DateTime.utc(2026, 12, 22, 10));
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
        try {
          chatA.setActiveConnection(link.clientConn);
          chatB.setActiveConnection(link.serverConn);
          link.serverConn.registerMethodHandler('chat_push', (params) async {
            final message = await chatB.handleIncomingPush(
              link.serverConn,
              params,
            );
            return <String, dynamic>{'ok': true, 'id': message.id};
          });
          link.serverConn.registerMethodHandler('chat_edit', (params) async {
            await chatB.handleIncomingEdit(link.serverConn, params);
            return <String, dynamic>{'ok': true};
          });
          link.clientConn.registerMethodHandler('chat_push', (params) async {
            final message = await chatA.handleIncomingPush(
              link.clientConn,
              params,
            );
            return <String, dynamic>{'ok': true, 'id': message.id};
          });
          link.clientConn.registerMethodHandler('chat_edit', (params) async {
            await chatA.handleIncomingEdit(link.clientConn, params);
            return <String, dynamic>{'ok': true};
          });

          final sent = await chatA.sendMessage('Старый текст');
          expect(sent.editedAt, isNull);
          final receivedOnB = await link.dbB.getChatMessage(sent.id);
          expect(receivedOnB?.body, 'Старый текст');
          expect(receivedOnB?.outgoing, isFalse);
          expect(receivedOnB?.editedAt, isNull);

          // Правка синхронизируется на B вместе с пометкой времени.
          clockA.advance(const Duration(minutes: 1));
          final edited = await chatA.editMessage(sent.id, 'Новый текст');
          expect(edited.body, 'Новый текст');
          expect(edited.editedAt, isNotNull);
          expect(edited.editedAt?.toUtc(), DateTime.utc(2026, 12, 22, 10, 1));
          final storedOnA = await link.dbA.getChatMessage(sent.id);
          expect(storedOnA?.body, 'Новый текст');
          expect(
            storedOnA?.editedAt?.toUtc(),
            DateTime.utc(2026, 12, 22, 10, 1),
          );
          final editedOnB = await link.dbB.getChatMessage(sent.id);
          expect(editedOnB?.body, 'Новый текст');
          expect(
            editedOnB?.editedAt?.toUtc(),
            DateTime.utc(2026, 12, 22, 10, 1),
          );

          // Повторная правка с тем же текстом ничего не меняет и не шлёт RPC.
          clockA.advance(const Duration(minutes: 2));
          final unchanged = await chatA.editMessage(sent.id, 'Новый текст');
          expect(
            unchanged.editedAt?.toUtc(),
            DateTime.utc(2026, 12, 22, 10, 1),
          );
          expect(
            (await link.dbB.getChatMessage(sent.id))?.editedAt?.toUtc(),
            DateTime.utc(2026, 12, 22, 10, 1),
          );

          // Валидация.
          await expectLater(
            chatA.editMessage(sent.id, '   '),
            throwsA(isA<ChatException>()),
          );
          await expectLater(
            chatA.editMessage(
              sent.id,
              'a' * (LanChatService.maxEditLength + 1),
            ),
            throwsA(isA<ChatException>()),
          );
          await expectLater(
            chatA.editMessage('missing-id', 'Текст'),
            throwsA(isA<ChatException>()),
          );
          // Входящее сообщение редактировать нельзя.
          await expectLater(
            chatB.editMessage(sent.id, 'Чужая правка'),
            throwsA(isA<ChatException>()),
          );
          expect((await link.dbB.getChatMessage(sent.id))?.body, 'Новый текст');

          // Чужое устройство не может редактировать сообщение.
          await link.dbB.upsertChatMessage(
            ChatMessagesCompanion.insert(
              id: 'foreign',
              peerId: const Value('stranger-device'),
              body: 'Чужое сообщение',
              sentAt: DateTime.utc(2026, 12, 22, 10),
            ),
          );
          await chatB.handleIncomingEdit(link.serverConn, <String, dynamic>{
            'id': 'foreign',
            'body': 'hack',
            'editedAt': DateTime.utc(
              2026,
              12,
              22,
              10,
              5,
            ).millisecondsSinceEpoch,
          });
          final foreign = await link.dbB.getChatMessage('foreign');
          expect(foreign?.body, 'Чужое сообщение');
          expect(foreign?.editedAt, isNull);

          // Исходящее сообщение нельзя перезаписать входящим chat_edit.
          await link.dbB.upsertChatMessage(
            ChatMessagesCompanion.insert(
              id: 'outgoing-1',
              peerId: Value(link.idA.deviceId),
              body: 'Исходящее',
              outgoing: const Value(true),
              sentAt: DateTime.utc(2026, 12, 22, 10),
            ),
          );
          await chatB.handleIncomingEdit(link.serverConn, <String, dynamic>{
            'id': 'outgoing-1',
            'body': 'Подмена',
          });
          final stillOutgoing = await link.dbB.getChatMessage('outgoing-1');
          expect(stillOutgoing?.body, 'Исходящее');
          expect(stillOutgoing?.editedAt, isNull);

          // Голосовые и вложения редактировать нельзя.
          await link.dbB.upsertChatMessage(
            ChatMessagesCompanion.insert(
              id: 'voice-1',
              peerId: Value(link.idA.deviceId),
              body: 'Старая подпись',
              kind: const Value('voice'),
              attachmentName: const Value('voice.m4a'),
              sentAt: DateTime.utc(2026, 12, 22, 10),
            ),
          );
          await chatB.handleIncomingEdit(link.serverConn, <String, dynamic>{
            'id': 'voice-1',
            'body': 'Новая подпись',
          });
          final voice = await link.dbB.getChatMessage('voice-1');
          expect(voice?.body, 'Старая подпись');
          expect(voice?.editedAt, isNull);

          // editedAt не может быть раньше времени отправки сообщения.
          await link.dbB.upsertChatMessage(
            ChatMessagesCompanion.insert(
              id: 'clamp-1',
              peerId: Value(link.idA.deviceId),
              body: 'До',
              sentAt: DateTime.utc(2026, 12, 22, 10, 30),
            ),
          );
          await chatB.handleIncomingEdit(link.serverConn, <String, dynamic>{
            'id': 'clamp-1',
            'body': 'После',
            'editedAt': DateTime.utc(
              2026,
              12,
              22,
              10,
              10,
            ).millisecondsSinceEpoch,
          });
          final clamped = await link.dbB.getChatMessage('clamp-1');
          expect(clamped?.body, 'После');
          expect(
            clamped?.editedAt?.toUtc(),
            DateTime.utc(2026, 12, 22, 10, 30),
          );

          // Без соединения правка сохраняется локально и не бросает.
          chatA.setActiveConnection(null);
          clockA.advance(const Duration(minutes: 5));
          final offlineEdited = await chatA.editMessage(
            sent.id,
            'Офлайн-правка',
          );
          expect(offlineEdited.body, 'Офлайн-правка');
          expect(
            offlineEdited.editedAt?.toUtc(),
            DateTime.utc(2026, 12, 22, 10, 8),
          );
        } finally {
          await chatA.dispose();
          await chatB.dispose();
          await link.close();
        }
      },
    );

    test(
      'редактирование группового сообщения синхронизируется участникам',
      () async {
        final link = await _openLoopback();
        final clockA = _ManualClock(DateTime.utc(2026, 12, 22, 11));
        final chatA = LanChatService(
          db: link.dbA,
          localName: 'PC',
          clock: clockA.now,
        );
        final chatB = LanChatService(db: link.dbB, localName: 'Phone');
        try {
          chatA.setActiveConnection(link.clientConn);
          chatB.setActiveConnection(link.serverConn);
          chatA.attachPeerConnectionProvider((peerId) async {
            return peerId == link.idB.deviceId ? link.clientConn : null;
          });
          link.serverConn.registerMethodHandler('chat_push', (params) async {
            final message = await chatB.handleIncomingPush(
              link.serverConn,
              params,
            );
            return <String, dynamic>{'ok': true, 'id': message.id};
          });
          link.serverConn.registerMethodHandler('chat_edit', (params) async {
            await chatB.handleIncomingEdit(link.serverConn, params);
            return <String, dynamic>{'ok': true};
          });

          final group = await chatA.createGroup(
            name: 'Семья',
            memberIds: <String>[link.idB.deviceId],
            memberNames: <String, String>{link.idB.deviceId: 'Phone'},
          );
          final groupMessage = await chatA.sendMessage(
            'Всем привет!',
            groupId: group.id,
          );
          expect(groupMessage.status, 'sent');
          expect(
            (await link.dbB.getChatMessage(groupMessage.id))?.body,
            'Всем привет!',
          );

          clockA.advance(const Duration(minutes: 1));
          final edited = await chatA.editMessage(
            groupMessage.id,
            'Всем привет, обновлено!',
          );
          expect(edited.body, 'Всем привет, обновлено!');
          expect(edited.editedAt, isNotNull);
          final editedOnB = await link.dbB.getChatMessage(groupMessage.id);
          expect(editedOnB?.body, 'Всем привет, обновлено!');
          expect(editedOnB?.editedAt, isNotNull);

          // Правка сообщения несуществующей группы не падает и сохраняется локально.
          await link.dbA.upsertChatMessage(
            ChatMessagesCompanion.insert(
              id: 'orphan-group-msg',
              peerId: Value(link.idB.deviceId),
              body: 'Старый',
              outgoing: const Value(true),
              groupId: const Value('missing-group'),
              sentAt: DateTime.utc(2026, 12, 22, 11),
            ),
          );
          final orphan = await chatA.editMessage('orphan-group-msg', 'Новый');
          expect(orphan.body, 'Новый');
          expect(
            (await link.dbA.getChatMessage('orphan-group-msg'))?.body,
            'Новый',
          );
        } finally {
          await chatA.dispose();
          await chatB.dispose();
          await link.close();
        }
      },
    );

    test(
      'индикатор набора: приём, истечение, троттлинг и отсутствие связи',
      () async {
        final link = await _openLoopback();
        final clockA = _ManualClock(DateTime.utc(2026, 12, 22, 12));
        final clockB = _ManualClock(DateTime.utc(2026, 12, 22, 12));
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

          await chatA.sendTyping(true);
          await pumpEventQueue();
          expect(typingCalls, 1);
          expect(chatB.isPeerTyping(link.idA.deviceId), isTrue);
          expect(events, hasLength(1));
          final started = events.last;
          expect(started.typing, isTrue);
          expect(started.peerId, link.idA.deviceId);
          expect(started.senderName, 'PC');
          expect(
            started.expiresAt,
            DateTime.utc(2026, 12, 22, 12).add(LanChatService.typingTimeout),
          );
          expect(chatB.typingStateFor(link.idA.deviceId)?.typing, isTrue);

          // Повторное «печатает…» в пределах интервала троттлинга не шлёт RPC.
          clockA.advance(const Duration(seconds: 1));
          await chatA.sendTyping(true);
          await pumpEventQueue();
          expect(typingCalls, 1);
          expect(events, hasLength(1));

          // По истечении тайм-аута индикатор гаснет.
          clockB.advance(
            LanChatService.typingTimeout + const Duration(seconds: 1),
          );
          expect(chatB.isPeerTyping(link.idA.deviceId), isFalse);
          expect(chatB.typingStateFor(link.idA.deviceId), isNull);

          // Через typingSendInterval повторное «печатает…» снова отправляется.
          clockA.advance(const Duration(seconds: 2));
          await chatA.sendTyping(true);
          await pumpEventQueue();
          expect(typingCalls, 2);
          expect(chatB.isPeerTyping(link.idA.deviceId), isTrue);
          expect(events, hasLength(2));

          // «Перестал печатать» уходит сразу и снимает индикатор.
          await chatA.sendTyping(false);
          await pumpEventQueue();
          expect(typingCalls, 3);
          expect(chatB.isPeerTyping(link.idA.deviceId), isFalse);
          expect(events.last.typing, isFalse);
          expect(events.last.peerId, link.idA.deviceId);
          expect(chatB.typingStateFor(link.idA.deviceId), isNull);

          // Повторное «не печатает» не шлёт лишний RPC.
          await chatA.sendTyping(false);
          await pumpEventQueue();
          expect(typingCalls, 3);

          // Без соединения отправка молча игнорируется и не бросает.
          chatA.setActiveConnection(null);
          await chatA.sendTyping(true);
          await pumpEventQueue();
          expect(typingCalls, 3);
          expect(chatB.isPeerTyping(link.idA.deviceId), isFalse);

          // При смене/потере соединения состояние набора на B сбрасывается.
          chatB.setActiveConnection(null);
          expect(chatB.isPeerTyping(link.idA.deviceId), isFalse);
          expect(chatB.typingStateFor(link.idA.deviceId), isNull);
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
