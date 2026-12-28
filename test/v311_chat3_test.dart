import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/network/transport/peer_lookup.dart';
import 'package:lan_sync/network/transport/secure_connection.dart';
import 'package:lan_sync/network/transport/transport_client.dart';
import 'package:lan_sync/network/transport/transport_server.dart';
import 'package:lan_sync/sync/chat/chat_export_service.dart';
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
      x25519PublicKey: idB.x25519PublicKeyBase64,
      lastIp: '127.0.0.1',
      port: port,
    );
    await dbB.upsertPairedDevice(
      name: 'PC',
      platform: 'windows',
      publicKey: idA.ed25519PublicKeyBase64,
      x25519PublicKey: idA.x25519PublicKeyBase64,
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

class _ManualClock {
  _ManualClock(this._now);

  DateTime _now;

  DateTime now() => _now;

  void advance(Duration duration) => _now = _now.add(duration);
}

Uint8List _makeWav({
  int samples = 8000,
  double frequency = 440,
  int sampleRate = 16000,
}) {
  final dataSize = samples * 2;
  final bytes = Uint8List(44 + dataSize);
  final data = ByteData.sublistView(bytes);
  void ascii(int offset, String text) {
    for (var i = 0; i < text.length; i++) {
      bytes[offset + i] = text.codeUnitAt(i);
    }
  }

  ascii(0, 'RIFF');
  data.setUint32(4, 36 + dataSize, Endian.little);
  ascii(8, 'WAVE');
  ascii(12, 'fmt ');
  data.setUint32(16, 16, Endian.little);
  data.setUint16(20, 1, Endian.little);
  data.setUint16(22, 1, Endian.little);
  data.setUint32(24, sampleRate, Endian.little);
  data.setUint32(28, sampleRate * 2, Endian.little);
  data.setUint16(32, 2, Endian.little);
  data.setUint16(34, 16, Endian.little);
  ascii(36, 'data');
  data.setUint32(40, dataSize, Endian.little);
  for (var i = 0; i < samples; i++) {
    final value = (math.sin(2 * math.pi * frequency * i / sampleRate) * 16000)
        .round();
    data.setInt16(44 + i * 2, value, Endian.little);
  }
  return bytes;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Chat 3.0: ветки/треды', () {
    test('отправка, валидация, пагинация и счётчики ответов', () async {
      final clock = _ManualClock(DateTime.utc(2026, 12, 29, 9));
      final db = AppDatabase(NativeDatabase.memory());
      final chat = LanChatService(db: db, localName: 'PC', clock: clock.now);
      try {
        final root = await chat.sendMessage('Корень ветки');
        expect(root.threadRootId, isEmpty);
        final reply1 = await chat.sendMessage(
          'Ответ 1',
          threadRootId: root.id,
          replyToId: root.id,
          replyPreview: 'Корень ветки',
        );
        expect(reply1.threadRootId, root.id);
        expect(await chat.getThreadRootId(root.id), isEmpty);
        expect(await chat.getThreadRootId(reply1.id), root.id);
        expect(await chat.getThreadReplyCount(root.id), 1);
        final counts = await chat.loadThreadReplyCounts(<String>[
          root.id,
          'missing-root',
        ]);
        expect(counts, <String, int>{root.id: 1, 'missing-root': 0});

        for (var i = 2; i <= 5; i++) {
          clock.advance(const Duration(seconds: 10));
          final reply = await chat.sendMessage(
            'Ответ $i',
            threadRootId: root.id,
          );
          expect(reply.threadRootId, root.id);
        }
        expect(await chat.getThreadReplyCount(root.id), 5);

        final firstPage = await chat.loadThreadMessages(root.id, limit: 2);
        expect(firstPage.totalCount, 5);
        expect(firstPage.hasMore, isTrue);
        expect(firstPage.messages.map((m) => m.body), <String>[
          'Ответ 4',
          'Ответ 5',
        ]);
        final secondPage = await chat.loadThreadMessages(
          root.id,
          limit: 2,
          before: firstPage.nextCursor,
        );
        expect(secondPage.messages.map((m) => m.body), <String>[
          'Ответ 2',
          'Ответ 3',
        ]);
        expect(secondPage.hasMore, isTrue);
        final thirdPage = await chat.loadThreadMessages(
          root.id,
          limit: 2,
          before: secondPage.nextCursor,
        );
        expect(thirdPage.messages.map((m) => m.body), <String>['Ответ 1']);
        expect(thirdPage.hasMore, isFalse);
        expect(thirdPage.nextCursor, isNull);

        // Валидация: несуществующий корень, вложенные ветки, чужая беседа.
        await expectLater(
          chat.sendMessage('Ответ', threadRootId: 'no-such-root'),
          throwsA(isA<ChatException>()),
        );
        await expectLater(
          chat.sendMessage('Вложенный', threadRootId: reply1.id),
          throwsA(isA<ChatException>()),
        );
        final group = await chat.createGroup(
          name: 'Группа',
          memberIds: const <String>['dev-b'],
        );
        final groupRoot = await chat.sendMessage(
          'Корень группы',
          groupId: group.id,
        );
        await expectLater(
          chat.sendMessage(
            'Чужой корень',
            groupId: group.id,
            threadRootId: root.id,
          ),
          throwsA(isA<ChatException>()),
        );
        final groupReply = await chat.sendMessage(
          'Ответ в группе',
          groupId: group.id,
          threadRootId: groupRoot.id,
        );
        expect(groupReply.threadRootId, groupRoot.id);
        expect(await chat.getThreadReplyCount(groupRoot.id), 1);
        expect(
          (await chat.loadThreadMessages(groupRoot.id)).messages.single.id,
          groupReply.id,
        );
        expect(await chat.getThreadReplyCount(root.id), 5);

        // Мягко удалённый ответ не учитывается в счётчике, но остаётся в ветке.
        await chat.deleteMessageWithHistory(reply1.id);
        expect(await chat.getThreadReplyCount(root.id), 4);
        final deletedInThread = (await chat.loadThreadMessages(root.id))
            .messages
            .firstWhere((m) => m.id == reply1.id);
        expect(deletedInThread.deletedAt, isNotNull);
        final info = await chat.getThreadInfo(reply1.id);
        expect(info.threadRootId, root.id);
        expect(info.replyCount, 4);
      } finally {
        await chat.dispose();
        await db.close();
      }
    });
  });

  group('Chat 3.0: история, мягкое удаление и экспорт', () {
    test('edit/revert/delete с историей, скрытие удалённого текста', () async {
      final clock = _ManualClock(DateTime.utc(2026, 12, 29, 10));
      final db = AppDatabase(NativeDatabase.memory());
      final chat = LanChatService(db: db, localName: 'PC', clock: clock.now);
      try {
        final other = await chat.sendMessage('Открытый текст');
        final message = await chat.sendMessage('Секретная версия 1');
        clock.advance(const Duration(seconds: 5));
        final edited1 = await chat.editMessage(
          message.id,
          'Секретная версия 2',
        );
        expect(edited1.body, 'Секретная версия 2');
        var history = await chat.loadMessageHistory(message.id);
        expect(history, hasLength(1));
        expect(history.single.action, 'edit');
        expect(history.single.previousBody, 'Секретная версия 1');
        expect(history.single.newBody, 'Секретная версия 2');
        expect(history.single.actorName, 'PC');
        expect(
          history.single.timestamp.toUtc(),
          DateTime.utc(2026, 12, 29, 10, 0, 5),
        );

        clock.advance(const Duration(seconds: 5));
        final edited2 = await chat.editMessage(
          message.id,
          'Публичная версия 3',
        );
        expect(edited2.body, 'Публичная версия 3');
        history = await chat.loadMessageHistory(message.id);
        expect(history, hasLength(2));
        expect(history.last.previousBody, 'Секретная версия 2');
        expect(history.last.newBody, 'Публичная версия 3');

        // Правка с тем же текстом не создаёт запись истории.
        clock.advance(const Duration(seconds: 5));
        await chat.editMessage(message.id, 'Публичная версия 3');
        expect(await chat.loadMessageHistory(message.id), hasLength(2));

        // Восстановление предыдущей версии пишет запись истории.
        clock.advance(const Duration(seconds: 5));
        final reverted = await chat.revertMessageEdit(message.id);
        expect(reverted.body, 'Секретная версия 2');
        history = await chat.loadMessageHistory(message.id);
        expect(history, hasLength(3));
        expect(history.last.action, 'revert');
        expect(history.last.previousBody, 'Публичная версия 3');
        expect(history.last.newBody, 'Секретная версия 2');
        expect(history.last.actorName, 'PC');

        // Восстановление по конкретной записи истории (первая правка → v1).
        final revertedToFirst = await chat.revertMessageEdit(
          message.id,
          historyId: history.first.id,
        );
        expect(revertedToFirst.body, 'Секретная версия 1');

        // Мягкое удаление с историей и снятием закрепления.
        await chat.setMessagePinned(message.id, true);
        clock.advance(const Duration(seconds: 5));
        await chat.deleteMessageWithHistory(message.id);
        final deleted = await db.getChatMessage(message.id);
        expect(deleted, isNotNull);
        expect(deleted!.deletedAt, isNotNull);
        expect(deleted.deletedBy, 'PC');
        expect(deleted.isPinned, isFalse);
        history = await chat.loadMessageHistory(message.id);
        expect(history.last.action, 'delete');
        expect(history.last.previousBody, 'Секретная версия 1');
        expect(history.last.newBody, isEmpty);
        expect(history.last.actorName, 'PC');
        expect(
          (await chat.getPinnedMessages()).map((m) => m.id),
          isNot(contains(message.id)),
        );
        // Повторное мягкое удаление не дублирует историю.
        await chat.deleteMessageWithHistory(message.id);
        expect(await chat.loadMessageHistory(message.id), hasLength(5));

        // Поиск не возвращает удалённый текст и не считает его в totalCount.
        final secretSearch = await chat.searchMessages('Секретная');
        expect(secretSearch.messages, isEmpty);
        expect(secretSearch.totalCount, 0);
        final otherSearch = await chat.searchMessages('Открытый');
        expect(otherSearch.messages.single.id, other.id);
        expect(otherSearch.totalCount, 1);

        // Транскрипт и экспорт содержат заглушку, а не удалённый текст.
        final all = await chat.loadAllConversationMessages();
        expect(all.map((m) => m.id), contains(message.id));
        final transcript = LanChatService.buildChatTranscript(all);
        expect(transcript, contains(LanChatService.deletedMessagePlaceholder));
        expect(transcript, isNot(contains('Секретная версия')));

        final reply = await chat.sendMessage(
          'Ответ на открытое',
          threadRootId: other.id,
        );
        final containedAll = await chat.loadAllConversationMessages();
        final crypto = CryptoService(secretStore: InMemorySecretStore());
        final export = ChatExportService(crypto: crypto, clock: clock.now);
        final exported = await export.encryptChatExport(
          messages: containedAll,
          passphrase: 'passphrase-123',
        );
        expect(exported, isNot(contains('Секретная версия')));
        final document = await export.decryptChatExport(
          exported,
          passphrase: 'passphrase-123',
        );
        final exportedDeleted = document.messages.firstWhere(
          (m) => m.id == message.id,
        );
        expect(exportedDeleted.body, ChatExportMessage.deletedBodyPlaceholder);
        expect(exportedDeleted.deletedAtMs, isNotNull);
        expect(exportedDeleted.deletedBy, 'PC');
        final exportedReply = document.messages.firstWhere(
          (m) => m.id == reply.id,
        );
        expect(exportedReply.threadRootId, other.id);

        // Старый физический deleteMessage сохранён для совместимости.
        final legacy = await chat.sendMessage('Физически удалить');
        await chat.deleteMessage(legacy.id);
        expect(await db.getChatMessage(legacy.id), isNull);
      } finally {
        await chat.dispose();
        await db.close();
      }
    });
  });

  group('Chat 3.0: голосовая волна, видео и поиск вложений', () {
    test('WAV-волна, нормализация, лимиты и видеосообщение', () async {
      final tempDir = await Directory.systemTemp.createTemp('lansync_v311_');
      final db = AppDatabase(NativeDatabase.memory());
      final chat = LanChatService(db: db, localName: 'PC');
      try {
        final wavFile = File(p.join(tempDir.path, 'voice.wav'));
        await wavFile.writeAsBytes(_makeWav());
        final voice = await chat.sendVoice(wavFile.path, durationMs: 1234);
        expect(voice.kind, 'voice');
        expect(voice.mediaMime, 'audio/wav');
        expect(voice.voiceDurationMs, 1234);
        expect(voice.status, 'pending');
        final waveform = jsonDecode(voice.waveformJson) as List;
        expect(waveform, isNotEmpty);
        expect(waveform.length, lessThanOrEqualTo(256));
        expect(waveform.every((v) => v is num && v >= 0 && v <= 1), isTrue);
        expect(waveform.any((v) => (v as num).toDouble() > 0.9), isTrue);
        expect(voice.waveformJson, isNot(contains('Infinity')));

        // Явная волна длиннее лимита ужимается до 256 значений 0..1.
        final m4a = File(p.join(tempDir.path, 'voice.m4a'));
        await m4a.writeAsBytes(<int>[1, 2, 3, 4]);
        final voice2 = await chat.sendVoice(
          m4a.path,
          durationMs: 500,
          waveform: List<double>.generate(300, (i) => i.isEven ? 5 : -2),
        );
        expect(voice2.mediaMime, 'audio/mp4');
        final normalized = jsonDecode(voice2.waveformJson) as List;
        expect(normalized, hasLength(LanChatService.maxWaveformSamples));
        expect(normalized.every((v) => v is num && v >= 0 && v <= 1), isTrue);

        // Явный waveformJson проверяется строго.
        final voice3 = await chat.sendVoice(
          m4a.path,
          durationMs: 600,
          waveformJson: '[0.2, 0.8]',
        );
        expect(jsonDecode(voice3.waveformJson), <num>[0.2, 0.8]);
        await expectLater(
          chat.sendVoice(m4a.path, durationMs: 600, waveformJson: '[0.5, 1.5]'),
          throwsA(isA<ChatException>()),
        );
        expect(
          LanChatService.parseWavWaveform(Uint8List.fromList(<int>[1, 2, 3])),
          isEmpty,
        );
        expect(
          LanChatService.normalizeWaveform(<num>[2, -1, double.nan]),
          <double>[1.0, 0.0, 0.0],
        );
        expect(
          () => LanChatService.decodeWaveformJson(
            jsonEncode(List<double>.filled(257, 0.5)),
          ),
          throwsA(isA<ChatException>()),
        );

        // Видеосообщение.
        final clip = File(p.join(tempDir.path, 'clip.mp4'));
        await clip.writeAsBytes(List<int>.generate(128, (i) => i));
        final video = await chat.sendVideoMessage(
          clip.path,
          durationMs: 4200,
          caption: 'Отпуск видео',
        );
        expect(video.kind, 'video');
        expect(video.mediaMime, 'video/mp4');
        expect(video.voiceDurationMs, 4200);
        expect(video.body, 'Отпуск видео');
        expect(video.attachmentName, 'clip.mp4');
        expect(video.status, 'pending');
        await expectLater(
          chat.sendVideoMessage(
            p.join(tempDir.path, 'missing.mp4'),
            durationMs: 1000,
          ),
          throwsA(isA<ChatException>()),
        );
        await expectLater(
          chat.sendVideoMessage(clip.path, durationMs: -1),
          throwsA(isA<ChatException>()),
        );
        await expectLater(
          chat.sendVideoMessage(
            clip.path,
            durationMs: LanChatService.maxMediaDurationMs + 1,
          ),
          throwsA(isA<ChatException>()),
        );
        await expectLater(
          chat.sendVideoMessage(clip.path, mimeType: 'audio/mp4'),
          throwsA(isA<ChatException>()),
        );

        // Документ с MIME и подписью.
        final pdf = File(p.join(tempDir.path, 'contract.pdf'));
        await pdf.writeAsBytes(<int>[1, 2, 3, 4, 5]);
        final doc = await chat.sendAttachment(
          pdf.path,
          caption: 'Договор аренды',
          mediaMime: 'application/pdf',
        );
        expect(doc.kind, 'file');
        expect(doc.mediaMime, 'application/pdf');

        final attachments = await chat.loadAttachments();
        expect(attachments.totalCount, 5);
        final videos = await chat.loadAttachments(kind: 'video');
        expect(videos.messages.map((m) => m.id), <String>[video.id]);
        final videosByMime = await chat.loadAttachments(
          kind: 'video',
          mediaMime: 'video/mp4',
        );
        expect(videosByMime.messages.single.id, video.id);
        final files = await chat.loadAttachments(kind: 'file');
        expect(files.messages.map((m) => m.id), <String>[doc.id]);
        final voices = await chat.loadAttachments(kind: 'voice');
        expect(voices.messages.map((m) => m.id).toSet(), <String>{
          voice.id,
          voice2.id,
          voice3.id,
        });
        final audioWildcard = await chat.loadAttachments(mediaMime: 'audio/*');
        expect(audioWildcard.messages.map((m) => m.id).toSet(), <String>{
          voice.id,
          voice2.id,
          voice3.id,
        });

        // Поиск по имени/подписи/MIME (включая кириллицу).
        expect(
          (await chat.searchAttachments('отпуск')).messages.single.id,
          video.id,
        );
        expect(
          (await chat.searchAttachments('clip')).messages.single.id,
          video.id,
        );
        expect(
          (await chat.searchAttachments('аренды')).messages.single.id,
          doc.id,
        );
        expect(
          (await chat.searchAttachments('')).messages.map((m) => m.id),
          contains(doc.id),
        );
        expect(
          (await chat.searchAttachments('video/mp4')).messages.single.id,
          video.id,
        );
        final paged = await chat.searchAttachments('', kind: 'all', limit: 2);
        expect(paged.messages, hasLength(2));
        expect(paged.hasMore, isTrue);
        expect(paged.totalCount, 5);
        final nextPage = await chat.searchAttachments(
          '',
          kind: 'all',
          limit: 2,
          before: paged.nextCursor,
        );
        expect(nextPage.messages, hasLength(2));
        expect(nextPage.hasMore, isTrue);
        final lastPage = await chat.searchAttachments(
          '',
          kind: 'all',
          limit: 2,
          before: nextPage.nextCursor,
        );
        expect(lastPage.messages, hasLength(1));
        expect(lastPage.hasMore, isFalse);

        // Мягко удалённое вложение исчезает из поиска и выборки.
        await chat.deleteMessageWithHistory(video.id);
        expect(
          await chat.searchAttachments('отпуск').then((r) => r.messages),
          isEmpty,
        );
        expect((await chat.loadAttachments(kind: 'video')).messages, isEmpty);
      } finally {
        await chat.dispose();
        await db.close();
        await tempDir.delete(recursive: true);
      }
    });
  });

  group('Chat 3.0: wire-совместимость и синхронизация через loopback', () {
    test('старые поля, RPC ветки/edit/delete/history, голос и видео', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'lansync_v311_net_',
      );
      final link = await _openLoopback();
      final clockA = _ManualClock(DateTime.utc(2026, 12, 29, 11));
      final clockB = _ManualClock(DateTime.utc(2026, 12, 29, 11));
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
      Map<String, dynamic>? lastPush;
      var uploads = 0;
      try {
        chatA.setActiveConnection(link.clientConn);
        chatB.setActiveConnection(link.serverConn);
        chatA.attachAttachmentUploader((
          connection,
          messageId,
          localPath,
        ) async {
          uploads++;
        });
        link.serverConn.registerMethodHandler('chat_push', (params) async {
          lastPush = Map<String, dynamic>.from(params);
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
        link.serverConn.registerMethodHandler('chat_delete', (params) async {
          await chatB.handleIncomingDelete(link.serverConn, params);
          return <String, dynamic>{'ok': true};
        });
        link.serverConn.registerMethodHandler('chat_history_request', (
          params,
        ) async {
          return chatB.handleIncomingHistoryRequest(link.serverConn, params);
        });

        // Старый пир без новых полей: отсутствующие поля = значения по умолчанию.
        final legacy = await chatB.handleIncomingPush(
          link.serverConn,
          <String, dynamic>{
            'id': 'legacy-1',
            'senderName': 'PC',
            'body': 'Старое сообщение',
            'sentAt': DateTime.utc(2026, 12, 29, 11).millisecondsSinceEpoch,
          },
        );
        expect(legacy.threadRootId, isEmpty);
        expect(legacy.waveformJson, '[]');
        expect(legacy.mediaMime, isEmpty);
        expect(legacy.kind, 'text');
        expect(legacy.replyToId, isEmpty);

        // Старый chat_edit без threadRootId и новый soft delete.
        await chatB.handleIncomingEdit(link.serverConn, <String, dynamic>{
          'id': 'legacy-1',
          'body': 'Старое правленое',
          'editedAt': DateTime.utc(2026, 12, 29, 11, 1).millisecondsSinceEpoch,
        });
        final legacyEdited = await link.dbB.getChatMessage('legacy-1');
        expect(legacyEdited?.body, 'Старое правленое');
        final legacyHistory = await chatB.loadMessageHistory('legacy-1');
        expect(legacyHistory, hasLength(1));
        expect(legacyHistory.single.action, 'edit');
        expect(legacyHistory.single.previousBody, 'Старое сообщение');
        expect(legacyHistory.single.actorName, 'PC');

        final legacyDelete = await chatB.handleIncomingPush(
          link.serverConn,
          <String, dynamic>{
            'id': 'legacy-2',
            'senderName': 'PC',
            'body': 'Физически удалить',
            'sentAt': DateTime.utc(2026, 12, 29, 11).millisecondsSinceEpoch,
          },
        );
        expect(legacyDelete.id, 'legacy-2');
        await chatB.handleIncomingDelete(link.serverConn, <String, dynamic>{
          'id': 'legacy-2',
        });
        expect(await link.dbB.getChatMessage('legacy-2'), isNull);

        // Ветка: корень и ответы через wire.
        final root = await chatA.sendMessage('Корень');
        expect(root.threadRootId, isEmpty);
        expect(lastPush!.containsKey('threadRootId'), isFalse);
        expect(lastPush!.containsKey('waveform'), isFalse);
        expect(lastPush!.containsKey('mediaMime'), isFalse);
        final rootOnB = await link.dbB.getChatMessage(root.id);
        expect(rootOnB?.body, 'Корень');
        expect(rootOnB?.threadRootId, isEmpty);

        clockA.advance(const Duration(seconds: 10));
        final reply = await chatA.sendMessage(
          'Ответ',
          threadRootId: root.id,
          replyToId: root.id,
          replyPreview: 'Корень',
        );
        expect(reply.threadRootId, root.id);
        expect(lastPush!['threadRootId'], root.id);
        final replyOnB = await link.dbB.getChatMessage(reply.id);
        expect(replyOnB?.threadRootId, root.id);
        expect(replyOnB?.replyToId, root.id);
        expect(await chatB.getThreadReplyCount(root.id), 1);
        expect(
          (await chatB.loadThreadMessages(root.id)).messages.single.id,
          reply.id,
        );

        // Правка и восстановление ответа синхронизируются с историей.
        clockA.advance(const Duration(seconds: 10));
        final edited = await chatA.editMessage(reply.id, 'Ответ правленый');
        expect(edited.body, 'Ответ правленый');
        final editedOnB = await link.dbB.getChatMessage(reply.id);
        expect(editedOnB?.body, 'Ответ правленый');
        var historyB = await chatB.loadMessageHistory(reply.id);
        expect(historyB, hasLength(1));
        expect(historyB.single.action, 'edit');
        expect(historyB.single.previousBody, 'Ответ');
        expect(historyB.single.newBody, 'Ответ правленый');
        expect(historyB.single.actorName, 'PC');

        clockA.advance(const Duration(seconds: 10));
        final reverted = await chatA.revertMessageEdit(reply.id);
        expect(reverted.body, 'Ответ');
        expect((await link.dbB.getChatMessage(reply.id))?.body, 'Ответ');
        historyB = await chatB.loadMessageHistory(reply.id);
        expect(historyB.map((h) => h.action), <String>['edit', 'revert']);
        expect(historyB.last.previousBody, 'Ответ правленый');
        expect(historyB.last.newBody, 'Ответ');

        // Мягкое удаление синхронизируется, текст скрывается из поиска.
        clockA.advance(const Duration(seconds: 10));
        await chatA.deleteMessageWithHistory(reply.id);
        final deletedA = await link.dbA.getChatMessage(reply.id);
        expect(deletedA?.deletedAt, isNotNull);
        expect(deletedA?.deletedBy, 'PC');
        final deletedB = await link.dbB.getChatMessage(reply.id);
        expect(deletedB?.deletedAt, isNotNull);
        expect(deletedB?.deletedBy, 'PC');
        historyB = await chatB.loadMessageHistory(reply.id);
        expect(historyB.last.action, 'delete');
        expect(historyB.last.previousBody, 'Ответ');
        expect((await chatB.searchMessages('Ответ')).messages, isEmpty);
        expect(await chatB.getThreadReplyCount(root.id), 0);

        // RPC chat_history_request возвращает историю удалённого сообщения.
        final remoteHistory = await chatA.requestMessageHistory(reply.id);
        expect(remoteHistory.map((h) => h.action), <String>[
          'edit',
          'revert',
          'delete',
        ]);
        expect(remoteHistory.last.previousBody, 'Ответ');

        // Голосовое с волной и привязкой к ветке через push.
        final wav = File(p.join(tempDir.path, 'voice.wav'));
        await wav.writeAsBytes(_makeWav(samples: 2000));
        clockA.advance(const Duration(seconds: 10));
        final voice = await chatA.sendVoice(
          wav.path,
          durationMs: 700,
          threadRootId: root.id,
        );
        expect(voice.kind, 'voice');
        expect(voice.mediaMime, 'audio/wav');
        expect(voice.threadRootId, root.id);
        expect(voice.status, 'sent');
        expect(uploads, 1);
        expect(lastPush!['kind'], 'voice');
        expect(lastPush!['mediaMime'], 'audio/wav');
        expect(lastPush!['voiceDurationMs'], 700);
        expect(lastPush!['threadRootId'], root.id);
        expect(lastPush!['waveform'], isA<List>());
        expect((lastPush!['waveform'] as List), isNotEmpty);
        final voiceOnB = await link.dbB.getChatMessage(voice.id);
        expect(voiceOnB?.kind, 'voice');
        expect(voiceOnB?.mediaMime, 'audio/wav');
        expect(voiceOnB?.voiceDurationMs, 700);
        expect(voiceOnB?.threadRootId, root.id);
        expect(voiceOnB?.waveformJson, voice.waveformJson);

        // Видеосообщение через push.
        final clip = File(p.join(tempDir.path, 'clip.mp4'));
        await clip.writeAsBytes(List<int>.generate(64, (i) => i));
        clockA.advance(const Duration(seconds: 10));
        final video = await chatA.sendVideoMessage(
          clip.path,
          durationMs: 900,
          caption: 'Видео в ветке',
          threadRootId: root.id,
        );
        expect(video.kind, 'video');
        expect(video.status, 'sent');
        expect(uploads, 2);
        expect(lastPush!['kind'], 'video');
        expect(lastPush!['mediaMime'], 'video/mp4');
        expect(lastPush!['voiceDurationMs'], 900);
        expect(lastPush!['threadRootId'], root.id);
        final videoOnB = await link.dbB.getChatMessage(video.id);
        expect(videoOnB?.kind, 'video');
        expect(videoOnB?.mediaMime, 'video/mp4');
        expect(videoOnB?.voiceDurationMs, 900);
        expect(videoOnB?.body, 'Видео в ветке');
        expect(videoOnB?.threadRootId, root.id);

        // Валидация входящих новых полей.
        await expectLater(
          chatB.handleIncomingPush(link.serverConn, <String, dynamic>{
            'id': 'bad-waveform-1',
            'body': 'x',
            'waveform': List<double>.filled(257, 0.5),
          }),
          throwsA(isA<ChatException>()),
        );
        await expectLater(
          chatB.handleIncomingPush(link.serverConn, <String, dynamic>{
            'id': 'bad-waveform-2',
            'body': 'x',
            'waveform': <dynamic>[0.5, 2],
          }),
          throwsA(isA<ChatException>()),
        );
        await expectLater(
          chatB.handleIncomingPush(link.serverConn, <String, dynamic>{
            'id': 'bad-mime',
            'body': 'x',
            'mediaMime': 'not a mime!',
          }),
          throwsA(isA<ChatException>()),
        );
        await expectLater(
          chatB.handleIncomingPush(link.serverConn, <String, dynamic>{
            'id': 'bad-video',
            'body': 'x',
            'kind': 'video',
          }),
          throwsA(isA<ChatException>()),
        );
        await expectLater(
          chatB.handleIncomingPush(link.serverConn, <String, dynamic>{
            'id': 'bad-size',
            'body': 'x',
            'attachmentName': 'a.bin',
            'attachmentSize': LanChatService.maxAttachmentBytes + 1,
          }),
          throwsA(isA<ChatException>()),
        );
        await expectLater(
          chatB.handleIncomingPush(link.serverConn, <String, dynamic>{
            'id': 'bad-root-missing',
            'body': 'x',
            'threadRootId': 'missing-root',
          }),
          throwsA(isA<ChatException>()),
        );
        await expectLater(
          chatB.handleIncomingPush(link.serverConn, <String, dynamic>{
            'id': 'bad-root-self',
            'body': 'x',
            'threadRootId': 'bad-root-self',
          }),
          throwsA(isA<ChatException>()),
        );
        // reply.threadRootId = root.id → вложенная ветка запрещена.
        await expectLater(
          chatB.handleIncomingPush(link.serverConn, <String, dynamic>{
            'id': 'nested-root',
            'body': 'x',
            'threadRootId': reply.id,
          }),
          throwsA(isA<ChatException>()),
        );
        // Зашифрованное групповое сообщение без сервиса ключей отклоняется.
        await expectLater(
          chatB.handleIncomingPush(link.serverConn, <String, dynamic>{
            'id': 'enc-no-keys',
            'body': 'x',
            'kind': 'group_encrypted',
            'groupId': 'grp-x',
          }),
          throwsA(isA<ChatException>()),
        );
      } finally {
        await chatA.dispose();
        await chatB.dispose();
        await link.close();
        await tempDir.delete(recursive: true);
      }
    });
  });
}
