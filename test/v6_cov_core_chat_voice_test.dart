import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/utils/native_bridge.dart';
import 'package:lan_sync/network/transport/protocol.dart';
import 'package:lan_sync/network/transport/secure_connection.dart';
import 'package:lan_sync/sync/chat/lan_chat_service.dart';
import 'package:lan_sync/sync/chat/voice_call_service.dart';

class _FakeConnection implements SecureConnection {
  _FakeConnection({
    this.deviceId = 'peer-1',
    this.peerName = 'Phone',
    this.closed = false,
    this.handshake = true,
    this.hasPeer = true,
  });

  String? deviceId;
  String peerName;
  bool closed;
  bool handshake;
  bool hasPeer;
  bool throwNotifications = false;
  final StreamController<Map<String, dynamic>> notificationsController =
      StreamController<Map<String, dynamic>>.broadcast();
  final Completer<void> doneCompleter = Completer<void>();
  final Map<String, MethodHandler> handlers = <String, MethodHandler>{};
  final List<MapEntry<String, Map<String, dynamic>>> requests =
      <MapEntry<String, Map<String, dynamic>>>[];
  final List<MapEntry<String, Map<String, dynamic>>> sentNotifications =
      <MapEntry<String, Map<String, dynamic>>>[];
  Future<Map<String, dynamic>> Function(
    String method,
    Map<String, dynamic> params,
  )?
  onRequest;
  Future<void> Function(String event, Map<String, dynamic> data)?
  onNotification;

  @override
  SecurePeerInfo? get peer => hasPeer
      ? SecurePeerInfo(
          deviceId: deviceId ?? '',
          name: peerName,
          platform: 'android',
          ed25519PublicKey: Uint8List(32),
        )
      : null;

  @override
  String? get remoteDeviceId => deviceId;

  @override
  bool get isClosed => closed;

  @override
  bool get isHandshakeComplete => handshake;

  @override
  Stream<Map<String, dynamic>> get notifications => throwNotifications
      ? throw StateError('no stream')
      : notificationsController.stream;

  @override
  Future<void> get done => doneCompleter.future;

  @override
  void registerMethodHandler(String method, MethodHandler handler) {
    handlers[method] = handler;
  }

  @override
  Future<Map<String, dynamic>> request(
    String method, {
    Map<String, dynamic> params = const <String, dynamic>{},
    Duration? timeout,
  }) async {
    requests.add(MapEntry<String, Map<String, dynamic>>(method, params));
    if (onRequest != null) {
      return onRequest!(method, params);
    }
    return <String, dynamic>{'ok': true};
  }

  @override
  Future<void> sendNotification(String event, Map<String, dynamic> data) async {
    sentNotifications.add(MapEntry<String, Map<String, dynamic>>(event, data));
    await onNotification?.call(event, data);
  }

  @override
  Future<void> close({String? reason}) async {
    closed = true;
    await closeStreams();
  }

  Future<void> closeStreams() async {
    if (!notificationsController.isClosed) {
      await notificationsController.close();
    }
    if (!doneCompleter.isCompleted) {
      doneCompleter.complete();
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAudio implements CallAudioBackend {
  final List<Uint8List> played = <Uint8List>[];
  void Function(Uint8List chunk)? onCapture;
  bool allowCapture = true;
  bool allowPlayback = true;
  bool throwCapture = false;
  bool throwPlayback = false;
  bool throwSpeaker = false;
  bool throwStop = false;
  bool capturing = false;
  bool playing = false;
  bool speaker = false;
  bool ringtone = false;
  int ringtoneStarts = 0;
  int ringtoneStops = 0;
  int captureStops = 0;
  int playbackStops = 0;
  int disposed = 0;

  @override
  Future<bool> startCapture(void Function(Uint8List chunk) onChunk) async {
    if (throwCapture) {
      throw StateError('capture failed');
    }
    if (!allowCapture) {
      return false;
    }
    capturing = true;
    onCapture = onChunk;
    return true;
  }

  @override
  Future<void> stopCapture() async {
    if (throwStop) {
      throw StateError('stop capture failed');
    }
    capturing = false;
    captureStops++;
  }

  @override
  Future<bool> startPlayback() async {
    if (throwPlayback) {
      throw StateError('playback failed');
    }
    if (!allowPlayback) {
      return false;
    }
    playing = true;
    return true;
  }

  @override
  Future<void> writePlayback(Uint8List chunk) async {
    if (!playing) {
      return;
    }
    played.add(Uint8List.fromList(chunk));
  }

  @override
  Future<void> stopPlayback() async {
    playing = false;
    playbackStops++;
  }

  @override
  Future<void> setSpeaker(bool enabled) async {
    if (throwSpeaker) {
      throw StateError('speaker failed');
    }
    speaker = enabled;
  }

  @override
  Future<void> startRingtone() async {
    ringtone = true;
    ringtoneStarts++;
  }

  @override
  Future<void> stopRingtone() async {
    ringtone = false;
    ringtoneStops++;
  }

  @override
  Future<void> dispose() async {
    disposed++;
  }

  void emitCapture(List<int> bytes) {
    onCapture?.call(Uint8List.fromList(bytes));
  }
}

Future<void> _waitUntil(
  Future<bool> Function() condition, {
  Duration timeout = const Duration(seconds: 4),
}) async {
  final stopwatch = Stopwatch()..start();
  while (!await condition()) {
    if (stopwatch.elapsed > timeout) {
      fail('Condition was not met within $timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('LanChatService coverage', () {
    late AppDatabase db;
    late LanChatService service;
    late DateTime now;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      now = DateTime.utc(2026, 12, 30, 12);
      service = LanChatService(db: db, localName: 'PC', clock: () => now);
    });

    tearDown(() async {
      await service.dispose();
      await db.close();
    });

    test(
      'models: ChatException, ChatGroup and ChatPresence edge cases',
      () async {
        expect(const ChatException('x').toString(), 'ChatException: x');
        final group = ChatGroup.fromJson(<String, dynamic>{
          'id': 42,
          'memberIds': <dynamic>['a', '', 'b', 'a'],
          'memberNames': <dynamic>['bad'],
          'createdAt': 'not-a-number',
        });
        expect(group.id, '42');
        expect(group.name, isNotEmpty);
        expect(group.memberIds, <String>['a', 'b', 'a']);
        expect(group.memberNames, isEmpty);
        final groupMap = group.toJson();
        expect(groupMap['createdAt'], isA<int>());
        final parsed = ChatGroup.fromJson(groupMap);
        expect(parsed.id, '42');
        expect(parsed.memberIds, <String>['a', 'b', 'a']);
        expect(ChatGroup.fromJson(<String, dynamic>{}).createdAt.isUtc, isTrue);

        final busy = ChatPresence(status: 'busy', text: '', updatedAt: now);
        expect(busy.label, isNotEmpty);
        final busyText = ChatPresence(
          status: 'busy',
          text: 'meeting',
          updatedAt: now,
        );
        expect(busyText.label, contains('meeting'));
        final dnd = ChatPresence(status: 'dnd', updatedAt: now);
        expect(dnd.label, isNotEmpty);
        final dndText = ChatPresence(
          status: 'dnd',
          text: 'sleeping',
          updatedAt: now,
        );
        expect(dndText.label, contains('sleeping'));
        final available = ChatPresence(status: 'available', updatedAt: now);
        expect(available.label, isNotEmpty);
        final availableText = ChatPresence(
          status: 'available',
          text: 'hi',
          updatedAt: now,
        );
        expect(availableText.label, 'hi');
        final presence = ChatPresence.fromJson(<String, dynamic>{
          'status': 'dnd',
          'text': 'busy',
          'updatedAt': 123456,
        });
        expect(presence.status, 'dnd');
        expect(presence.updatedAt.millisecondsSinceEpoch, 123456);
        final fallback = ChatPresence.fromJson(<String, dynamic>{});
        expect(fallback.status, 'available');
        expect(fallback.updatedAt.isUtc, isTrue);
      },
    );

    test(
      'presence: local default, malformed KV, push errors and incoming events',
      () async {
        final initial = await service.getLocalPresence();
        expect(initial.status, 'available');
        await db.setKv(KvKeys.chatPresence, 'not-json');
        final broken = await service.getLocalPresence();
        expect(broken.status, 'available');
        await db.setKv(KvKeys.chatPresence, '[]');
        expect((await service.getLocalPresence()).status, 'available');

        final events = <ChatPresence>[];
        final sub = service.presenceEvents.listen(events.add);
        final closed = _FakeConnection(closed: true);
        final noHandshake = _FakeConnection(handshake: false);
        await service.pushPresence(closed);
        await service.pushPresence(noHandshake);
        expect(closed.requests, isEmpty);
        expect(noHandshake.requests, isEmpty);

        final conn = _FakeConnection();
        service.setActiveConnection(conn);
        await _waitUntil(() async => conn.requests.isNotEmpty);
        expect(conn.requests.first.key, 'chat_presence');

        final presence = await service.setLocalPresence('busy', '  meeting  ');
        expect(presence.text, 'meeting');
        await _waitUntil(() async => events.isNotEmpty);
        expect(events, isNotEmpty);
        expect((await service.getLocalPresence()).text, 'meeting');

        // Incoming presence without device id is ignored; valid one is stored.
        final anonymous = _FakeConnection(deviceId: '');
        await service.handleIncomingPresence(anonymous, <String, dynamic>{
          'status': 'dnd',
        });
        expect(service.remotePresenceFor(''), isNull);
        await service.handleIncomingPresence(conn, <String, dynamic>{
          'status': 'busy',
          'text': 'later',
          'updatedAt': 1000,
        });
        expect(service.remotePresenceFor('peer-1')?.text, 'later');

        // pushPresence swallows RPC errors.
        conn.onRequest = (method, params) async =>
            throw const RemoteCallException('offline');
        await service.setLocalPresence('available', '');
        await sub.cancel();
      },
    );

    test('hasConnection and connection provider states', () async {
      expect(service.hasConnection, isFalse);
      final closed = _FakeConnection(closed: true);
      service.setActiveConnection(closed);
      expect(service.hasConnection, isFalse);
      final noHandshake = _FakeConnection(handshake: false);
      service.setActiveConnection(noHandshake);
      expect(service.hasConnection, isFalse);
      final ok = _FakeConnection();
      service.setActiveConnection(ok);
      expect(service.hasConnection, isTrue);
      // Provider throwing is handled as no connection.
      service.setActiveConnection(null);
      service.attachConnectionProvider(() async => throw StateError('no conn'));
      final msg = await service.sendMessage('offline text');
      expect(msg.status, 'pending');
      // Provider returning a closed connection is also treated as offline.
      final returnedClosed = _FakeConnection(closed: true);
      service.attachConnectionProvider(() async => returnedClosed);
      final msg2 = await service.sendMessage('still offline');
      expect(msg2.status, 'pending');
    });

    test('typing: throttling, restore, no connection and incoming expiry', () async {
      // "not typing" without a prior active state does nothing.
      await service.sendTyping(false);
      // No connection: state is restored to empty so next attempt sends.
      await service.sendTyping(true);

      final conn = _FakeConnection(peerName: 'Phone');
      service.setActiveConnection(conn);
      await service.sendTyping(true);
      expect(conn.requests.where((e) => e.key == 'chat_typing'), hasLength(1));
      // Repeated within interval is throttled.
      await service.sendTyping(true);
      expect(conn.requests.where((e) => e.key == 'chat_typing'), hasLength(1));
      // After interval another typing event is sent.
      now = now.add(LanChatService.typingSendInterval);
      await service.sendTyping(true);
      expect(conn.requests.where((e) => e.key == 'chat_typing'), hasLength(2));
      // Stopping typing sends immediately.
      await service.sendTyping(false);
      expect(conn.requests.where((e) => e.key == 'chat_typing'), hasLength(3));

      // Group typing with unknown group restores throttle and sends nothing.
      final typingBefore = conn.requests
          .where((e) => e.key == 'chat_typing')
          .length;
      await service.sendTyping(true, groupId: 'missing-group');
      expect(
        conn.requests.where((e) => e.key == 'chat_typing').length,
        typingBefore,
      );
      // Restore path with non-null previous value/time: first send, then drop
      // connection and attempt stop -> connection null restores previous state.
      now = now.add(const Duration(seconds: 10));
      conn.closed = false;
      service.setActiveConnection(conn);
      conn.onRequest = (method, params) async => <String, dynamic>{'ok': true};
      await service.sendTyping(true);
      final active = service.hasConnection;
      expect(active, isTrue);
      // Force provider/closed to hit restore with previous non-null entries.
      conn.onRequest = (method, params) async =>
          throw const RemoteCallException('send failed');
      await service.sendTyping(false);
      expect(conn.requests.last.key, 'chat_typing');

      // Incoming typing events.
      final events = <ChatTypingEvent>[];
      final sub = service.typingEvents.listen(events.add);
      service.handleIncomingTyping(
        _FakeConnection(deviceId: ''),
        <String, dynamic>{'typing': true},
      );
      expect(events, isEmpty);
      final peer = _FakeConnection(peerName: 'FallbackName');
      service.handleIncomingTyping(peer, <String, dynamic>{'typing': true});
      await _waitUntil(() async => events.isNotEmpty);
      expect(events.last.senderName, 'FallbackName');
      expect(service.isPeerTyping('peer-1'), isTrue);
      expect(service.typingStateFor('peer-1'), isNotNull);
      now = now.add(LanChatService.typingTimeout);
      expect(service.isPeerTyping('peer-1'), isFalse);
      // A fresh event then non-typing removes it.
      service.handleIncomingTyping(peer, <String, dynamic>{
        'typing': 'true',
        'senderName': 'Phone',
      });
      expect(service.isPeerTyping('peer-1'), isTrue);
      service.handleIncomingTyping(peer, <String, dynamic>{'typing': false});
      expect(service.isPeerTyping('peer-1'), isFalse);
      expect(service.typingStateFor('unknown'), isNull);
      service.handleIncomingTyping(peer, <String, dynamic>{'typing': true});
      now = now.add(LanChatService.typingTimeout + const Duration(seconds: 1));
      expect(service.typingStateFor('peer-1'), isNull);
      await sub.cancel();
    });

    test(
      'sendMessage: errors and pending queue for failed/RemoteCall failures',
      () async {
        expect(() => service.sendMessage('   '), throwsA(isA<ChatException>()));
        final conn = _FakeConnection(peerName: 'Phone');
        service.setActiveConnection(conn);
        conn.onRequest = (method, params) async {
          if (method == 'chat_push') {
            return <String, dynamic>{'ok': true};
          }
          return <String, dynamic>{'ok': true};
        };
        final sent = await service.sendMessage('hello');
        expect(sent.status, 'sent');
        expect(sent.body, 'hello');

        conn.onRequest = (method, params) async =>
            throw const RemoteCallException('busy');
        final pending = await service.sendMessage('retry later');
        expect(pending.status, 'pending');
        expect(pending.body, 'retry later');

        conn.onRequest = (method, params) async => throw StateError('boom');
        final pending2 = await service.sendMessage('boom later');
        expect(pending2.status, 'pending');

        // Thread validation errors.
        expect(
          () => service.sendMessage('x', threadRootId: 'a' * 513),
          throwsA(isA<ChatException>()),
        );
        expect(
          () => service.sendMessage('x', threadRootId: 'missing-root'),
          throwsA(isA<ChatException>()),
        );
        final root = await service.sendMessage('root message');
        expect(
          () => service.sendMessage('x', threadRootId: root.id, groupId: 'g'),
          throwsA(isA<ChatException>()),
        );
        final reply = await service.sendMessage('reply', threadRootId: root.id);
        expect(reply.threadRootId, root.id);
        expect(
          () => service.sendMessage('nested', threadRootId: reply.id),
          throwsA(isA<ChatException>()),
        );
      },
    );

    test(
      'sendAttachment: wrapper queued sent, uploader failures and caption-only',
      () async {
        final temp = await Directory.systemTemp.createTemp('lansync_chat_att_');
        addTearDown(() async {
          if (await temp.exists()) {
            await temp.delete(recursive: true);
          }
        });
        final file = File('${temp.path}/photo.png');
        await file.writeAsBytes(List<int>.filled(16, 1));
        final videoFile = File('${temp.path}/clip.mp4');
        await videoFile.writeAsBytes(List<int>.filled(16, 1));

        // No connection -> pending attachment.
        final pending = await service.sendAttachment(file.path, caption: 'cap');
        expect(pending.status, 'pending');
        expect(pending.attachmentName, 'photo.png');
        expect(pending.kind, 'file');
        expect(pending.mediaMime, 'image/png');

        // Existing file with connection and uploader success -> sent.
        final conn = _FakeConnection(peerName: 'Phone');
        service.setActiveConnection(conn);
        var uploadCalls = 0;
        service.attachAttachmentUploader((c, id, path) async {
          uploadCalls++;
        });
        final sent = await service.sendAttachment(file.path, kind: 'image');
        expect(sent.status, 'sent');
        expect(uploadCalls, 1);

        // Uploader missing after push -> failed (pushed && !closed).
        service.attachAttachmentUploader((c, id, path) async {
          throw const ChatException('upload failed');
        });
        final failed = await service.sendAttachment(file.path);
        expect(failed.status, 'failed');
        expect(
          await db.getLogs(limit: 100),
          anyElement(
            predicate<SyncLogEntry>(
              (row) => row.message.contains('Не удалось отправить вложение'),
            ),
          ),
        );

        // Connection closed after push with upload error -> pending queued.
        service.attachAttachmentUploader((c, id, path) async {
          conn.closed = true;
          throw const ChatException('connection dropped');
        });
        conn.onRequest = (method, params) async => <String, dynamic>{
          'ok': true,
        };
        final queued = await service.sendAttachment(file.path);
        expect(queued.status, 'pending');
        expect(
          await db.getLogs(limit: 100),
          anyElement(
            predicate<SyncLogEntry>(
              (row) => row.message.contains('Вложение добавлено в очередь'),
            ),
          ),
        );
        conn.closed = false;

        // sendVoice with explicit waveform/JSON and duration validation.
        expect(
          () => service.sendVoice(file.path, durationMs: -1),
          throwsA(isA<ChatException>()),
        );
        final voice = await service.sendVoice(
          file.path,
          durationMs: 1200,
          waveform: <double>[0.1, 0.5, 1.2],
        );
        expect(voice.kind, 'voice');
        expect(voice.waveformJson, isNot('[]'));
        final voiceJson = await service.sendVoice(
          file.path,
          durationMs: 100,
          waveformJson: '[0.2,0.4]',
        );
        expect(voiceJson.waveformJson, contains('0.2'));

        // sendVideoMessage MIME validation and successful pending.
        expect(
          () => service.sendVideoMessage(file.path, mimeType: 'image/png'),
          throwsA(isA<ChatException>()),
        );
        expect(
          () => service.sendVideoMessage(file.path, durationMs: -5),
          throwsA(isA<ChatException>()),
        );
        final video = await service.sendVideoMessage(videoFile.path);
        expect(video.kind, 'video');
        expect(video.mediaMime, 'video/mp4');

        expect(
          () => service.sendAttachment('${temp.path}/missing.bin'),
          throwsA(isA<ChatException>()),
        );
        expect(
          () => service.sendAttachment(
            file.path,
            voiceDurationMs: LanChatService.maxMediaDurationMs + 1,
          ),
          throwsA(isA<ChatException>()),
        );
        expect(
          () => service.sendAttachment(file.path, mediaMime: 'not a mime'),
          throwsA(isA<ChatException>()),
        );
      },
    );

    test(
      'transcript: video/attachment sizes, deleted and system lines',
      () async {
        final rows = <ChatMessageRow>[];
        Future<void> seed(
          String id,
          String body, {
          String kind = 'text',
          String sender = 'PC',
          bool outgoing = true,
          String attachment = '',
          int size = 0,
          DateTime? deletedAt,
          int voiceMs = 0,
        }) async {
          final row = ChatMessageRow(
            id: id,
            peerId: 'peer-1',
            senderName: sender,
            body: body,
            outgoing: outgoing,
            status: 'sent',
            attachmentName: attachment,
            attachmentPath: '',
            attachmentSize: size,
            sentAt: now.add(Duration(seconds: rows.length)),
            replyToId: '',
            replyPreview: '',
            reaction: '',
            kind: kind,
            voiceDurationMs: voiceMs,
            groupId: '',
            isPinned: false,
            pinnedAt: null,
            threadRootId: '',
            deletedAt: deletedAt,
            deletedBy: '',
            waveformJson: '[]',
            mediaMime: '',
          );
          rows.add(row);
          await db.upsertChatMessage(
            ChatMessagesCompanion(
              id: Value(row.id),
              peerId: Value(row.peerId),
              senderName: Value(row.senderName),
              body: Value(row.body),
              outgoing: Value(row.outgoing),
              status: Value(row.status),
              attachmentName: Value(row.attachmentName),
              attachmentPath: Value(row.attachmentPath),
              attachmentSize: Value(row.attachmentSize),
              sentAt: Value(row.sentAt),
              replyToId: Value(row.replyToId),
              replyPreview: Value(row.replyPreview),
              reaction: Value(row.reaction),
              kind: Value(row.kind),
              voiceDurationMs: Value(row.voiceDurationMs),
              groupId: Value(row.groupId),
              isPinned: Value(row.isPinned),
              pinnedAt: Value(row.pinnedAt),
              threadRootId: Value(row.threadRootId),
              deletedAt: Value(row.deletedAt),
              deletedBy: Value(row.deletedBy),
              waveformJson: Value(row.waveformJson),
              mediaMime: Value(row.mediaMime),
            ),
          );
        }

        await seed('m1', 'system note', kind: 'system', sender: '');
        await seed(
          'm2',
          '',
          sender: '  ',
          outgoing: false,
          kind: 'video',
          attachment: 'clip.mp4',
          size: 5 * 1024 * 1024,
        );
        await seed(
          'm3',
          'caption',
          kind: 'file',
          attachment: 'doc.pdf',
          size: 1024 * 1024 * 1024 + 5,
        );
        await seed('m4', '', kind: 'file', attachment: 'small.txt', size: 512);
        await seed('m5', 'voice', kind: 'voice', voiceMs: 2500);
        await seed('m6', 'gone', deletedAt: now);
        final transcript = LanChatService.buildChatTranscript(rows);
        expect(transcript, contains('— system note —'));
        expect(transcript, contains('видео: clip.mp4'));
        expect(transcript, contains('5.0 МБ'));
        expect(transcript, contains('1.00 ГБ'));
        expect(transcript, contains('512 Б'));
        expect(transcript, contains('голосовое, 3 с'));
        expect(transcript, contains(LanChatService.deletedMessagePlaceholder));
        expect(
          LanChatService.buildChatTranscript(const <ChatMessageRow>[]),
          contains('Сообщений нет'),
        );
      },
    );

    test('waveform parsing, WAV extraction and MIME resolution edge cases', () async {
      expect(
        LanChatService.inferMediaMime('x.wav', kind: 'voice'),
        'audio/wav',
      );
      expect(
        LanChatService.inferMediaMime('x.mp4', kind: 'video'),
        'video/mp4',
      );
      expect(LanChatService.inferMediaMime('x.unknown', kind: 'video'), '');
      expect(
        LanChatService.inferMediaMime('x.webm', kind: 'voice'),
        'audio/webm',
      );
      expect(
        () =>
            LanChatService.resolveMediaMime('invalid mime', fileName: 'a.png'),
        throwsA(isA<ChatException>()),
      );
      expect(
        LanChatService.resolveMediaMime('', fileName: 'a.png'),
        'image/png',
      );
      expect(LanChatService.decodeWaveformJson(''), isEmpty);
      expect(LanChatService.decodeWaveformJson('[0, 0.5, 1]'), hasLength(3));
      expect(
        () => LanChatService.decodeWaveformJson('{bad'),
        throwsA(isA<ChatException>()),
      );
      expect(
        () => LanChatService.decodeWaveformJson('[2]'),
        throwsA(isA<ChatException>()),
      );
      expect(
        () => LanChatService.decodeWaveformJson('[0.1, "x"]'),
        throwsA(isA<ChatException>()),
      );
      // WAV parsing: construct minimal WAV and validate RMS buckets/zero case.
      Uint8List makeWav(List<int> samples, {int channels = 1, int bits = 16}) {
        final dataLen = samples.length * 2;
        final bytes = Uint8List(44 + dataLen);
        final bd = ByteData.sublistView(bytes);
        bytes.setRange(0, 4, ascii.encode('RIFF'));
        bd.setUint32(4, 36 + dataLen, Endian.little);
        bytes.setRange(8, 12, ascii.encode('WAVE'));
        bytes.setRange(12, 16, ascii.encode('fmt '));
        bd.setUint32(16, 16, Endian.little);
        bd.setUint16(20, 1, Endian.little);
        bd.setUint16(22, channels, Endian.little);
        bd.setUint32(24, 16000, Endian.little);
        bd.setUint32(28, 32000, Endian.little);
        bd.setUint16(32, 2, Endian.little);
        bd.setUint16(34, bits, Endian.little);
        bytes.setRange(36, 40, ascii.encode('data'));
        bd.setUint32(40, dataLen, Endian.little);
        for (var i = 0; i < samples.length; i++) {
          bd.setInt16(44 + i * 2, samples[i], Endian.little);
        }
        return bytes;
      }

      final wav = makeWav(<int>[0, 1000, -1000, 30000, -30000, 500, 500, 500]);
      final parsed = LanChatService.parseWavWaveform(wav, maxSamples: 4);
      expect(parsed, hasLength(4));
      expect(parsed.every((v) => v >= 0 && v <= 1), isTrue);
      final silent = LanChatService.parseWavWaveform(
        makeWav(List<int>.filled(8, 0)),
        maxSamples: 4,
      );
      expect(silent, everyElement(0.0));
      expect(LanChatService.parseWavWaveform(Uint8List(10)), isEmpty);
      expect(
        LanChatService.parseWavWaveform(makeWav(<int>[1, 2], channels: 0)),
        isEmpty,
      );
      expect(
        LanChatService.parseWavWaveform(makeWav(<int>[1, 2], bits: 8)),
        isEmpty,
      );
      final temp = await Directory.systemTemp.createTemp('lansync_wav_');
      addTearDown(() async {
        if (await temp.exists()) {
          await temp.delete(recursive: true);
        }
      });
      final wavFile = File('${temp.path}/voice.wav');
      await wavFile.writeAsBytes(wav);
      expect(
        await LanChatService.extractWaveformFromMediaFile(wavFile.path),
        isNotEmpty,
      );
      expect(
        await LanChatService.extractWaveformFromMediaFile(
          '${temp.path}/missing.wav',
        ),
        isEmpty,
      );
      final tiny = File('${temp.path}/tiny.wav');
      await tiny.writeAsBytes(<int>[1, 2, 3]);
      expect(
        await LanChatService.extractWaveformFromMediaFile(tiny.path),
        isEmpty,
      );
      expect(
        LanChatService.normalizeWaveform(<double>[double.nan, -1, 2]),
        isNotEmpty,
      );
      expect(LanChatService.threadKeyForGroup(' g '), 'group:g');
      expect(LanChatService.threadKeyForDirect(peerId: ' p '), 'direct:p');
    });

    test('flushPendingMessages: direct text/attachment branches and retry', () async {
      // Seed queued messages without connection.
      final textMsg = await service.sendMessage('queued text');
      final missingAtt = await service
          .sendAttachment(
            '${Directory.systemTemp.path}/nonexistent-${now.millisecondsSinceEpoch}',
          )
          .catchError((Object _) {
            // File absent is rejected before queueing; create a temp real file.
            throw StateError('unreachable');
          })
          .catchError((Object _) async {
            final temp = await Directory.systemTemp.createTemp('lansync_q_');
            final file = File('${temp.path}/drop.bin');
            await file.writeAsBytes(<int>[1, 2, 3]);
            return service.sendAttachment(file.path, caption: 'queued att');
          });
      expect(missingAtt.status, 'pending');

      // No connection: flush leaves messages pending and reaches _connectionOrNull.
      await service.flushPendingMessages();
      expect((await db.getChatMessage(textMsg.id))?.status, 'pending');

      // Connection success: text becomes sent; attachment uploader missing ->
      // failed; then retryMessage resets to pending.
      final conn = _FakeConnection(peerName: 'Phone');
      service.setActiveConnection(conn);
      final uploaderCalls = <String>[];
      service.attachAttachmentUploader((c, id, path) async {
        uploaderCalls.add(id);
      });
      await service.flushPendingMessages();
      expect((await db.getChatMessage(textMsg.id))?.status, 'sent');
      expect((await db.getChatMessage(missingAtt.id))?.status, 'sent');
      expect(uploaderCalls, contains(missingAtt.id));

      // Retry missing/non-outgoing message is no-op.
      await service.retryMessage('missing-id');
      final incoming = await service.handleIncomingPush(conn, <String, dynamic>{
        'id': 'incoming-1',
        'body': 'hi',
        'sentAt': 5,
      });
      await service.retryMessage(incoming.id);
      expect((await db.getChatMessage(incoming.id))?.status, 'sent');

      // Attachment with missing local file fails on flush.
      final temp = await Directory.systemTemp.createTemp('lansync_flush_');
      addTearDown(() async {
        if (await temp.exists()) {
          await temp.delete(recursive: true);
        }
      });
      final tempFile = File('${temp.path}/gone.txt');
      await tempFile.writeAsString('data');
      service.setActiveConnection(null);
      final att = await service.sendAttachment(tempFile.path, caption: 'gone');
      await tempFile.delete();
      service.setActiveConnection(conn);
      await service.flushPendingMessages();
      expect((await db.getChatMessage(att.id))?.status, 'failed');

      // Attachment uploader throws -> failed.
      final tempFile2 = File('${temp.path}/fail.txt');
      await tempFile2.writeAsString('data');
      service.setActiveConnection(null);
      final att2 = await service.sendAttachment(tempFile2.path, caption: 'f');
      service.setActiveConnection(conn);
      service.attachAttachmentUploader((c, id, path) async {
        throw const ChatException('upload fail');
      });
      await service.flushPendingMessages();
      expect((await db.getChatMessage(att2.id))?.status, 'failed');

      // Request fails and connection closes mid-flush -> stays pending.
      service.setActiveConnection(null);
      final text2 = await service.sendMessage('close mid flush');
      service.setActiveConnection(conn);
      service.attachAttachmentUploader((c, id, path) async {});
      conn.onRequest = (method, params) async {
        conn.closed = true;
        throw const RemoteCallException('closed');
      };
      await service.flushPendingMessages();
      expect((await db.getChatMessage(text2.id))?.status, 'pending');

      // Request fails while connection still open -> failed.
      conn.closed = false;
      conn.onRequest = (method, params) async =>
          throw const RemoteCallException('denied');
      final text3 = await service.sendMessage('denied text');
      await service.flushPendingMessages();
      expect((await db.getChatMessage(text3.id))?.status, 'failed');
      await service.retryMessage(text3.id);
      expect((await db.getChatMessage(text3.id))?.status, 'failed');
    });

    test('group pending flush: missing group, missing keys, encryption failure and delivery', () async {
      final group = await service.createGroup(
        name: 'Team',
        memberIds: const <String>['peer-1', 'peer-2'],
        memberNames: const <String, String>{'peer-1': 'Phone'},
      );
      // No group connections -> stays pending.
      final msg = await service.sendMessage('group hi', groupId: group.id);
      expect(msg.status, 'pending');
      await service.flushPendingMessages();
      expect((await db.getChatMessage(msg.id))?.status, 'pending');

      // group_encrypted without GroupKeyService -> failed.
      service.setActiveConnection(null);
      final encrypted = await service.sendMessage('enc', groupId: group.id);
      final msg2 = await service.sendMessage('deliver me', groupId: group.id);
      expect(msg2.status, 'pending');
      await db.setChatMessageKindForTest(encrypted.id, 'group_encrypted');
      final conn = _FakeConnection(peerName: 'Phone', deviceId: 'peer-1');
      service.attachPeerConnectionProvider((peerId) async {
        return peerId == 'peer-1' ? conn : null;
      });
      conn.onRequest = (method, params) async {
        if (method == 'chat_push') {
          return <String, dynamic>{'ok': true};
        }
        return <String, dynamic>{'ok': true};
      };
      await service.flushPendingMessages();
      expect((await db.getChatMessage(encrypted.id))?.status, 'failed');
      expect((await db.getChatMessage(msg2.id))?.status, 'sent');
      expect((await db.getChatMessage(msg.id))?.status, 'sent');

      // Group attachment: missing uploader or file -> failed.
      final temp = await Directory.systemTemp.createTemp('lansync_group_');
      addTearDown(() async {
        if (await temp.exists()) {
          await temp.delete(recursive: true);
        }
      });
      final file = File('${temp.path}/att.txt');
      await file.writeAsString('group attachment');
      service.attachPeerConnectionProvider((peerId) async => null);
      final groupAtt = await service.sendAttachment(
        file.path,
        groupId: group.id,
        caption: 'gatt',
      );
      expect(groupAtt.status, 'pending');
      service.attachPeerConnectionProvider((peerId) async {
        return peerId == 'peer-1' ? conn : null;
      });
      service.attachAttachmentUploader((c, id, path) async {});
      await service.flushPendingMessages();
      expect((await db.getChatMessage(groupAtt.id))?.status, 'sent');

      // Group attachment with deleted file -> failed during flush.
      service.attachPeerConnectionProvider((peerId) async => null);
      final groupAtt2 = await service.sendAttachment(
        file.path,
        groupId: group.id,
        caption: 'gatt2',
      );
      await file.delete();
      service.attachPeerConnectionProvider((peerId) async {
        return peerId == 'peer-1' ? conn : null;
      });
      await service.flushPendingMessages();
      expect((await db.getChatMessage(groupAtt2.id))?.status, 'failed');
    });

    test(
      'group encrypted flush with keys present but missing group key fails',
      () async {
        final crypto = CryptoService(secretStore: InMemorySecretStore());
        final keyService = LanChatService(
          db: db,
          localName: 'PC',
          clock: () => now,
          crypto: crypto,
        );
        addTearDown(() async {
          await keyService.dispose();
        });
        final group = await keyService.createGroup(
          name: 'Encrypted',
          memberIds: const <String>['peer-1'],
        );
        final conn = _FakeConnection(deviceId: 'peer-1');
        final pending = await keyService.sendMessage(
          'secret',
          groupId: group.id,
        );
        expect(pending.status, 'pending');
        keyService.attachPeerConnectionProvider((peerId) async => conn);
        conn.onRequest = (method, params) async => <String, dynamic>{
          'ok': true,
        };
        await db.setChatMessageKindForTest(pending.id, 'group_encrypted');
        await keyService.flushPendingMessages();
        expect((await db.getChatMessage(pending.id))?.status, 'failed');
      },
    );

    test('incoming push: validation, dedupe, group remember, preserved fields', () async {
      final conn = _FakeConnection(peerName: 'Phone');
      expect(
        () => service.handleIncomingPush(conn, <String, dynamic>{
          'id': 'bad-kind',
          'body': 'x',
          'kind': 'k' * 40,
        }),
        throwsA(isA<ChatException>()),
      );
      expect(
        () => service.handleIncomingPush(conn, <String, dynamic>{
          'id': 'empty',
          'body': '  ',
        }),
        throwsA(isA<ChatException>()),
      );
      expect(
        () => service.handleIncomingPush(conn, <String, dynamic>{
          'id': 'bad-size',
          'body': 'x',
          'attachmentName': 'a.bin',
          'attachmentSize': -1,
        }),
        throwsA(isA<ChatException>()),
      );
      expect(
        () => service.handleIncomingPush(conn, <String, dynamic>{
          'id': 'bad-duration',
          'body': 'x',
          'voiceDurationMs': -1,
        }),
        throwsA(isA<ChatException>()),
      );
      expect(
        () => service.handleIncomingPush(conn, <String, dynamic>{
          'id': 'video-no-file',
          'body': 'x',
          'kind': 'video',
        }),
        throwsA(isA<ChatException>()),
      );
      expect(
        () => service.handleIncomingPush(conn, <String, dynamic>{
          'id': 'bad-mime',
          'body': 'x',
          'mediaMime': 'bad mime',
        }),
        throwsA(isA<ChatException>()),
      );
      expect(
        () => service.handleIncomingPush(conn, <String, dynamic>{
          'id': 'video-mime',
          'body': 'x',
          'kind': 'video',
          'attachmentName': 'clip.mp4',
          'mediaMime': 'audio/mpeg',
        }),
        throwsA(isA<ChatException>()),
      );
      expect(
        () => service.handleIncomingPush(conn, <String, dynamic>{
          'id': 'bad-wave',
          'body': 'x',
          'waveform': <dynamic>[2],
        }),
        throwsA(isA<ChatException>()),
      );
      expect(
        () => service.handleIncomingPush(conn, <String, dynamic>{
          'id': 'group-enc-no-group',
          'body': 'x',
          'kind': 'group_encrypted',
        }),
        throwsA(isA<ChatException>()),
      );
      expect(
        () => service.handleIncomingPush(conn, <String, dynamic>{
          'id': 'group-enc-no-keys',
          'body': 'x',
          'kind': 'group_encrypted',
          'groupId': 'g1',
        }),
        throwsA(isA<ChatException>()),
      );
      // Self-thread root rejected.
      expect(
        () => service.handleIncomingPush(conn, <String, dynamic>{
          'id': 'self-root',
          'body': 'x',
          'threadRootId': 'self-root',
        }),
        throwsA(isA<ChatException>()),
      );
      // Incoming message with waveformJson, group membership, then duplicate
      // update preserves local reaction/pin/attachment path.
      final msg = await service.handleIncomingPush(conn, <String, dynamic>{
        'id': 'inc-1',
        'body': 'hello',
        'senderName': 'Alice',
        'groupId': 'g-inc',
        'groupName': 'Incoming group',
        'groupMemberIds': <dynamic>['peer-1', 'peer-2'],
        'groupMemberNames': <String, String>{'peer-1': 'Alice'},
        'waveformJson': '[0.2,0.4]',
        'mediaMime': 'image/png',
        'attachmentName': 'pic.png',
        'attachmentSize': 12,
        'kind': 'image',
      });
      expect(msg.senderName, 'Alice');
      expect(msg.waveformJson, contains('0.2'));
      final groups = await service.loadGroups();
      expect(groups.any((g) => g.id == 'g-inc'), isTrue);
      await db.setChatReaction(msg.id, '👍');
      await service.setAttachmentPath(msg.id, '/tmp/pic.png');
      final updated = await service.handleIncomingPush(conn, <String, dynamic>{
        'id': 'inc-1',
        'body': 'hello edited',
        'groupId': 'g-inc',
        'attachmentName': 'pic.png',
        'attachmentSize': 12,
        'kind': 'image',
      });
      expect(updated.reaction, '👍');
      expect(updated.attachmentPath, '/tmp/pic.png');
      expect(updated.waveformJson, contains('0.2'));
      expect(updated.mediaMime, 'image/png');

      // Existing incoming message group mismatch and wrong device are rejected.
      expect(
        () => service.handleIncomingPush(conn, <String, dynamic>{
          'id': 'inc-1',
          'body': 'x',
          'groupId': 'other-group',
        }),
        throwsA(isA<ChatException>()),
      );
      final other = _FakeConnection(deviceId: 'peer-other');
      expect(
        () => service.handleIncomingPush(other, <String, dynamic>{
          'id': 'inc-1',
          'body': 'x',
          'groupId': 'g-inc',
        }),
        throwsA(isA<ChatException>()),
      );
      // Outgoing message id cannot be overwritten by incoming push.
      final out = await service.sendMessage('mine');
      expect(
        () => service.handleIncomingPush(conn, <String, dynamic>{
          'id': out.id,
          'body': 'overwrite',
        }),
        throwsA(isA<ChatException>()),
      );
    });

    test('reactions, edits, history and soft delete flows', () async {
      final conn = _FakeConnection(peerName: 'Phone');
      service.setActiveConnection(conn);
      final msg = await service.sendMessage('original');
      expect(msg.status, 'sent');
      await service.setReaction(msg.id, '🔥');
      expect((await db.getChatMessage(msg.id))?.reaction, '🔥');
      await service.setReaction(msg.id, '🔥');
      expect((await db.getChatMessage(msg.id))?.reaction, '');
      await service.setReaction('missing', 'x');

      // Incoming edit validation branches.
      final incoming = await service.handleIncomingPush(conn, <String, dynamic>{
        'id': 'in-edit',
        'body': 'v1',
      });
      await service.handleIncomingEdit(conn, <String, dynamic>{
        'id': '',
        'body': 'x',
      });
      await service.handleIncomingEdit(conn, <String, dynamic>{
        'id': incoming.id,
        'body': '',
      });
      await service.handleIncomingEdit(conn, <String, dynamic>{
        'id': msg.id,
        'body': 'outgoing edit ignored',
      });
      final foreign = _FakeConnection(deviceId: 'other');
      await service.handleIncomingEdit(foreign, <String, dynamic>{
        'id': incoming.id,
        'body': 'wrong device',
      });
      expect((await db.getChatMessage(incoming.id))?.body, 'v1');
      await service.handleIncomingEdit(conn, <String, dynamic>{
        'id': incoming.id,
        'body': 'v2',
        'editedAt': now
            .subtract(const Duration(days: 30))
            .millisecondsSinceEpoch,
      });
      final edited = await db.getChatMessage(incoming.id);
      expect(edited?.body, 'v2');
      expect(edited?.editedAt, isNotNull);
      // Edit within thread with mismatched root is ignored.
      await service.handleIncomingEdit(conn, <String, dynamic>{
        'id': incoming.id,
        'body': 'v3',
        'threadRootId': 'some-root',
      });
      expect((await db.getChatMessage(incoming.id))?.body, 'v2');
      // Reaction incoming with wrong device ignored.
      await service.handleIncomingReaction(foreign, <String, dynamic>{
        'id': incoming.id,
        'reaction': 'X',
      });
      expect((await db.getChatMessage(incoming.id))?.reaction, '');
      await service.handleIncomingReaction(conn, <String, dynamic>{
        'id': incoming.id,
        'reaction': 'OK',
      });
      expect((await db.getChatMessage(incoming.id))?.reaction, 'OK');
      await service.handleIncomingReaction(conn, <String, dynamic>{
        'id': '',
        'reaction': 'X',
      });

      // Revert edit with invalid history id / no history.
      expect(
        () => service.revertMessageEdit('missing'),
        throwsA(isA<ChatException>()),
      );
      expect(
        () => service.revertMessageEdit(msg.id),
        throwsA(isA<ChatException>()),
      );
      final temp = await Directory.systemTemp.createTemp('lansync_chat_edit_');
      addTearDown(() async {
        if (await temp.exists()) {
          await temp.delete(recursive: true);
        }
      });
      final file = File('${temp.path}/x.png');
      await file.writeAsBytes(<int>[1]);
      final attMsg = await service.sendAttachment(file.path);
      expect(
        () => service.editMessage(attMsg.id, 'no'),
        throwsA(isA<ChatException>()),
      );
      expect(
        () => service.editMessage(msg.id, ''),
        throwsA(isA<ChatException>()),
      );
      expect(
        () => service.editMessage(
          msg.id,
          'x' * (LanChatService.maxEditLength + 1),
        ),
        throwsA(isA<ChatException>()),
      );
      expect(
        () => service.editMessage('missing', 'x'),
        throwsA(isA<ChatException>()),
      );
      expect(
        () => service.editMessage(incoming.id, 'x'),
        throwsA(isA<ChatException>()),
      );
      final editedOut = await service.editMessage(msg.id, 'updated');
      expect(editedOut.body, 'updated');
      expect(await service.loadMessageHistory('  '), isEmpty);
      expect(await service.loadMessageHistory(msg.id), isNotEmpty);
      // Revert to previous version.
      final reverted = await service.revertMessageEdit(msg.id);
      expect(reverted.body, 'original');
      await service.deleteMessageWithHistory('missing');
      // Soft delete with actor trim and pinned reset.
      await db.setChatMessagePinned(msg.id, true);
      await service.deleteMessageWithHistory(msg.id, actorName: '  Bob ');
      final deleted = await db.getChatMessage(msg.id);
      expect(deleted?.deletedAt, isNotNull);
      expect(deleted?.deletedBy, 'Bob');
      expect(deleted?.isPinned, isFalse);
      // Second delete is idempotent.
      await service.deleteMessageWithHistory(msg.id, actorName: 'Bob');

      // Incoming soft delete: validation branches, actor fallback, pinned reset.
      final incDelete = await service.handleIncomingPush(
        conn,
        <String, dynamic>{
          'id': 'inc-del',
          'body': 'to delete',
          'senderName': '',
        },
      );
      final incFlags = _FakeConnection(deviceId: conn.deviceId);
      incFlags.peerName = 'Phone';
      await service.handleIncomingDelete(incFlags, <String, dynamic>{'id': ''});
      await service.handleIncomingDelete(incFlags, <String, dynamic>{
        'id': 'missing',
      });
      await service.handleIncomingDelete(foreign, <String, dynamic>{
        'id': incDelete.id,
        'soft': true,
      });
      await service.handleIncomingDelete(incFlags, <String, dynamic>{
        'id': incDelete.id,
        'soft': true,
        'threadRootId': 'mismatch',
      });
      expect((await db.getChatMessage(incDelete.id))?.deletedAt, isNull);
      await db.setChatMessagePinned(incDelete.id, true);
      await service.handleIncomingDelete(incFlags, <String, dynamic>{
        'id': incDelete.id,
        'soft': 'true',
      });
      final softDeleted = await db.getChatMessage(incDelete.id);
      expect(softDeleted?.deletedAt, isNotNull);
      expect(softDeleted?.isPinned, isFalse);
      // Second soft delete ignored.
      await service.handleIncomingDelete(incFlags, <String, dynamic>{
        'id': incDelete.id,
        'soft': true,
        'deletedBy': 'Other',
      });
      expect(
        (await db.getChatMessage(incDelete.id))?.deletedBy,
        isNot('Other'),
      );
      // Hard incoming delete removes record.
      final incHard = await service.handleIncomingPush(conn, <String, dynamic>{
        'id': 'inc-hard',
        'body': 'hard',
      });
      await service.handleIncomingDelete(incFlags, <String, dynamic>{
        'id': incHard.id,
      });
      expect(await db.getChatMessage(incHard.id), isNull);

      // History RPC request/response.
      expect(
        (await service.handleIncomingHistoryRequest(
          conn,
          <String, dynamic>{},
        ))['entries'],
        isEmpty,
      );
      expect(
        (await service.handleIncomingHistoryRequest(conn, <String, dynamic>{
          'id': 'missing',
        }))['entries'],
        isEmpty,
      );
      final hist = await service.handleIncomingHistoryRequest(
        conn,
        <String, dynamic>{'messageId': msg.id},
      );
      expect(hist['id'], msg.id);
      expect(hist['entries'], isNotEmpty);
      expect(await service.requestMessageHistory('  '), isEmpty);
      conn.onRequest = (method, params) async {
        if (method == 'chat_history_request') {
          return <String, dynamic>{
            'id': msg.id,
            'entries': <dynamic>[
              'ignored',
              <String, dynamic>{
                'id': 7,
                'messageId': msg.id,
                'action': 'edit',
                'previousBody': 'old',
                'newBody': 'new',
                'timestamp': 123456,
                'actorName': 'PC',
              },
              <String, dynamic>{'id': 'bad-id', 'action': 'delete'},
            ],
          };
        }
        return <String, dynamic>{'ok': true};
      };
      final fetchedHistory = await service.requestMessageHistory(msg.id);
      expect(fetchedHistory, hasLength(1));
      expect(fetchedHistory.first.id, 7);
      expect(fetchedHistory.first.timestamp.millisecondsSinceEpoch, 123456);
      conn.onRequest = (method, params) async =>
          throw const RemoteCallException('offline');
      expect(await service.requestMessageHistory(msg.id), isEmpty);
    });

    test('pages, threads, pins and history helper APIs', () async {
      final conn = _FakeConnection(peerName: 'Phone');
      service.setActiveConnection(conn);
      final a = await service.sendMessage('one');
      final b = await service.sendMessage('two');
      final page = await service.loadMessagesPage(limit: 1);
      expect(page.messages, hasLength(1));
      expect(page.hasMore, isTrue);
      expect(page.nextCursor, isNotNull);
      final older = await service.loadMessagesPage(
        limit: 1,
        before: page.nextCursor,
      );
      expect(older.messages, isNotEmpty);
      expect(older.messages.first.id, isNot(page.messages.first.id));

      // Pin thread helpers and loaders.
      await service.pinThread('direct:peer-1');
      expect(await service.isThreadPinned('direct:peer-1'), isTrue);
      expect((await service.loadPinnedThreads()).isNotEmpty, isTrue);
      await service.unpinThread('direct:peer-1');
      expect(await service.isThreadPinned('direct:peer-1'), isFalse);

      // Thread reply: root and reply, reply count map, thread info.
      final root = await service.sendMessage('root');
      final reply = await service.sendMessage('reply', threadRootId: root.id);
      expect(await service.getThreadRootId(reply.id), root.id);
      final threadPage = await service.loadThreadMessages(root.id);
      expect(threadPage.messages.map((m) => m.id), contains(reply.id));
      expect(await service.getThreadReplyCount(root.id), 1);
      final counts = await service.loadThreadReplyCounts(<String>[
        root.id,
        a.id,
        '',
      ]);
      expect(counts[root.id], 1);
      expect(counts[a.id], 0);
      final info = await service.getThreadInfo(reply.id);
      expect(info.threadRootId, root.id);
      expect(info.replyCount, 1);
      expect(await service.getThreadRootId('missing'), '');

      // Pinned messages local setMessagePinned.
      await service.setMessagePinned(b.id, true);
      expect(
        (await service.getPinnedMessages()).map((m) => m.id),
        contains(b.id),
      );

      // Attachments query filters with peerId/kind/mime/cyrillic query.
      final temp = await Directory.systemTemp.createTemp('lansync_chat_query_');
      addTearDown(() async {
        if (await temp.exists()) {
          await temp.delete(recursive: true);
        }
      });
      final img = File('${temp.path}/photo.png');
      await img.writeAsBytes(<int>[1, 2]);
      await service.sendAttachment(img.path, caption: 'Фото парка');
      final byPeer = await service.loadAttachments(peerId: 'peer-1');
      expect(byPeer.messages, isNotEmpty);
      final byKind = await service.searchAttachments('фото', kind: 'image');
      expect(byKind.messages, isNotEmpty);
      final byMime = await service.loadAttachments(mediaMime: 'image/*');
      expect(byMime.messages, isNotEmpty);
      final byExact = await service.loadAttachments(mediaMime: 'image/png');
      expect(byExact.messages, isNotEmpty);
      await service.pinThread('direct:');
      await service.unpinThread('direct:');
      await service.clearHistory();
      expect(await service.loadAllConversationMessages(), isEmpty);
      expect(await service.loadSenders(), isEmpty);
    });

    test(
      'incoming group key envelope and group key helpers without crypto',
      () async {
        final conn = _FakeConnection(deviceId: 'peer-1');
        expect(
          () =>
              service.handleIncomingGroupKeyEnvelope(conn, <String, dynamic>{}),
          throwsA(isA<ChatException>()),
        );
        expect(
          () => service.ensureGroupKey('g', const <String>[]),
          throwsA(isA<ChatException>()),
        );
        expect(
          () => service.rotateGroupKey('g', const <String>[]),
          throwsA(isA<ChatException>()),
        );
        expect(
          () => service.unwrapGroupKey('g'),
          throwsA(isA<ChatException>()),
        );
        expect(
          () => service.buildKeyEnvelopesForRpc('g'),
          throwsA(isA<ChatException>()),
        );
        expect(await service.distributeGroupKeyEnvelopes('g'), 0);
        // Group mention typing clear path: create group, start typing member,
        // update/leave group clears typing indicators.
        final group = await service.createGroup(
          name: 'G',
          memberIds: const <String>['peer-1', 'peer-2'],
        );
        final events = <ChatTypingEvent>[];
        final sub = service.typingEvents.listen(events.add);
        service.handleIncomingTyping(conn, <String, dynamic>{'typing': true});
        expect(service.isPeerTyping('peer-1'), isTrue);
        await service.leaveGroup(group.id);
        expect(service.isPeerTyping('peer-1'), isFalse);
        await _waitUntil(() async => events.any((e) => !e.typing));
        expect(events.any((e) => !e.typing), isTrue);
        await sub.cancel();
      },
    );

    test('extra branches: keys rotation, group reaction/history, search pagination, raw delete/edit, attachment kind', () async {
      expect(service.groupKeys, isNull);
      final cryptoService = CryptoService(secretStore: InMemorySecretStore());
      final keyService = LanChatService(
        db: db,
        localName: 'PC',
        clock: () => now,
        crypto: cryptoService,
      );
      addTearDown(() async {
        await keyService.dispose();
      });
      expect(keyService.groupKeys, isNotNull);
      final keyedGroup = await keyService.createGroup(
        name: 'Keyed',
        memberIds: const <String>['peer-1', 'peer-2'],
      );
      await keyService.ensureGroupKey(keyedGroup.id, keyedGroup.memberIds);
      final updatedKeyed = await keyService.updateGroup(
        keyedGroup.id,
        name: 'Keyed 2',
        memberIds: const <String>['peer-1', 'peer-2'],
      );
      expect(updatedKeyed.name, 'Keyed 2');
      await keyService.leaveGroup(keyedGroup.id);
      final keyedGroup2 = await keyService.createGroup(
        name: 'Keyed2',
        memberIds: const <String>['peer-1'],
      );
      await keyService.ensureGroupKey(keyedGroup2.id, keyedGroup2.memberIds);
      await keyService.leaveGroup(keyedGroup2.id);

      final conn = _FakeConnection(peerName: 'Phone');
      conn.onRequest = (method, params) async => <String, dynamic>{
        'ok': true,
        'id': 'msg-x',
        'entries': <dynamic>[
          <String, dynamic>{
            'id': 1,
            'messageId': 'hist',
            'action': 'edit',
            'previousBody': 'a',
            'newBody': 'b',
            'timestamp': 1000,
            'actorName': 'Phone',
          },
        ],
      };
      service.setActiveConnection(null);
      service.attachConnectionProvider(() async => conn);
      await service.sendTyping(true);
      expect(service.hasConnection, isTrue);

      service.attachPeerConnectionProvider((peerId) async {
        return peerId == 'peer-1' ? conn : null;
      });
      service.attachAttachmentUploader((c, id, path) async {});
      final group = await service.createGroup(
        name: 'GroupExtra',
        memberIds: const <String>['peer-1', 'peer-2'],
      );
      final groupMsg = await service.sendMessage(
        'group body',
        groupId: group.id,
      );
      expect(groupMsg.status, 'sent');
      await service.setReaction(groupMsg.id, '👍');
      expect((await db.getChatMessage(groupMsg.id))?.reaction, '👍');
      final groupHistory = await service.requestMessageHistory(
        'hist',
        groupId: group.id,
      );
      expect(groupHistory, hasLength(1));
      final temp = await Directory.systemTemp.createTemp('lansync_extra_');
      addTearDown(() async {
        if (await temp.exists()) {
          await temp.delete(recursive: true);
        }
      });
      final file = File('${temp.path}/att.txt');
      await file.writeAsString('data');
      final groupAtt = await service.sendAttachment(
        file.path,
        groupId: group.id,
      );
      expect(groupAtt.status, 'sent');

      service.setActiveConnection(null);
      service.attachPeerConnectionProvider((peerId) async => null);
      final encrypted = await service.sendMessage(
        'encrypted text',
        groupId: group.id,
      );
      expect(encrypted.status, 'pending');
      await db.setChatMessageKindForTest(encrypted.id, 'group_encrypted');
      await keyService.ensureGroupKey(group.id, group.memberIds);
      keyService.attachPeerConnectionProvider(
        (peerId) async => peerId == 'peer-1' ? conn : null,
      );
      await keyService.flushPendingMessages();
      expect((await db.getChatMessage(encrypted.id))?.status, 'sent');

      service.attachPeerConnectionProvider((peerId) async => conn);
      final searchIds = <String>[];
      for (var i = 0; i < 5; i++) {
        final m = await service.sendMessage('needle $i');
        searchIds.add(m.id);
      }
      await service.deleteMessageWithHistory(searchIds.first);
      final firstPage = await service.searchMessages('needle', limit: 2);
      expect(firstPage.messages, hasLength(2));
      expect(firstPage.totalCount, 4);
      expect(firstPage.hasMore, isTrue);
      expect(firstPage.nextCursor, isNotNull);
      final secondPage = await service.searchMessages(
        'needle',
        limit: 2,
        before: firstPage.nextCursor,
      );
      expect(secondPage.messages, hasLength(2));
      expect(secondPage.messages.any((m) => m.id == searchIds.first), isFalse);
      final lastPage = await service.searchMessages(
        'needle',
        limit: 10,
        before: secondPage.nextCursor,
      );
      expect(lastPage.hasMore, isFalse);
      expect(lastPage.nextCursor, isNull);

      final att = await service.sendAttachment(file.path, kind: 'weird');
      expect(att.kind, 'weird');
      final weirdList = await service.loadAttachments(kind: 'weird');
      expect(weirdList.messages.map((m) => m.id), contains(att.id));

      final raw = await service.handleIncomingPush(conn, <String, dynamic>{
        'id': 'raw-msg',
        'body': 'old body',
        'senderName': 'Phone',
        'sentAt': 1000,
      });
      await db.customStatement(
        "UPDATE chat_messages SET sender_name = '' WHERE id = ?",
        <Object>[raw.id],
      );
      await service.handleIncomingEdit(conn, <String, dynamic>{
        'id': raw.id,
        'body': 'new body',
      });
      final editedRaw = await db.getChatMessage(raw.id);
      expect(editedRaw?.body, 'new body');
      expect(editedRaw?.editedAt, isNotNull);
      await service.handleIncomingDelete(conn, <String, dynamic>{
        'id': raw.id,
        'soft': true,
      });
      final deletedRaw = await db.getChatMessage(raw.id);
      expect(deletedRaw?.deletedBy, isNotNull);
      expect(await service.loadThreadReplyCounts(const <String>[]), isEmpty);
    });

    test('groups: deleting nonexistent group, update group errors and rotation path', () async {
      expect(
        () => service.updateGroup(
          'missing',
          name: 'x',
          memberIds: const <String>[],
        ),
        throwsA(isA<ChatException>()),
      );
      await service.deleteGroup('missing');
      final group = await service.createGroup(
        name: 'Work',
        memberIds: const <String>['peer-1'],
      );
      await service.renameGroup(group.id, 'Work 2');
      final updated = await service.updateGroup(
        group.id,
        name: 'Work 3',
        memberIds: const <String>['peer-1', 'peer-2'],
      );
      expect(updated.name, 'Work 3');
      // Rotation with group keys absent should be safe.
      await service.deleteGroup(group.id);
      expect(
        (await service.loadGroups()).any((g) => g.id == group.id),
        isFalse,
      );
    });
  });

  group('VoiceCallService coverage', () {
    late AppDatabase db;
    late _FakeAudio audio;
    late VoiceCallService voice;
    late List<String> logs;
    DateTime now = DateTime.utc(2026, 12, 30, 12);

    Future<void> makeVoice({
      Duration ringTimeout = const Duration(seconds: 30),
      Duration endedDisplay = const Duration(milliseconds: 1500),
      Future<SecureConnection?> Function(String peerId)? resolver,
      Future<SecureConnection?> Function()? activeProvider,
    }) async {
      db = AppDatabase(NativeDatabase.memory());
      audio = _FakeAudio();
      logs = <String>[];
      voice = VoiceCallService(
        db: db,
        localName: 'PC',
        clock: () => now,
        audioBackend: audio,
        ringTimeout: ringTimeout,
        endedDisplay: endedDisplay,
        connectionResolver: resolver,
        activeConnectionProvider: activeProvider,
        onLog: logs.add,
      );
    }

    setUp(() async {
      now = DateTime.utc(2026, 12, 30, 12);
      await makeVoice();
    });

    tearDown(() async {
      await voice.dispose();
      await db.close();
    });

    test('models and history parsing edge cases', () async {
      expect(const CallException('x').toString(), 'CallException: x');
      const session = CallSession(
        callId: 'c1',
        peerId: 'p1',
        peerName: 'Phone',
        incoming: false,
        phase: CallPhase.active,
      );
      expect(session.isActive, isTrue);
      expect(session.isTerminal, isFalse);
      expect(session.toString(), contains('c1'));
      expect(
        session
            .copyWith(phase: CallPhase.ended, outcome: CallOutcome.ended)
            .isTerminal,
        isTrue,
      );
      expect(
        const CallSession(
          callId: 'c',
          peerId: '',
          peerName: '',
          incoming: true,
          phase: CallPhase.idle,
        ).isActive,
        isFalse,
      );
      final entry = CallHistoryEntry(
        id: 'i',
        callId: 'c',
        peerId: 'p',
        peerName: 'Phone',
        incoming: true,
        outcome: CallOutcome.answered,
        startedAt: now,
        connectedAt: now,
        endedAt: now.add(const Duration(seconds: 5)),
        durationMs: 5000,
        kind: CallKind.video,
        error: 'err',
      );
      expect(entry.isVideo, isTrue);
      final json = entry.toJson();
      expect(json['kind'], 'video');
      expect(json['durationMs'], 5000);
      final parsed = CallHistoryEntry.fromJson(json);
      expect(parsed.kind, CallKind.video);
      expect(
        parsed.endedAt.millisecondsSinceEpoch,
        now.add(const Duration(seconds: 5)).millisecondsSinceEpoch,
      );
      expect(CallHistoryEntry.fromJson(<String, dynamic>{}).callId, '');
      expect(
        CallHistoryEntry.fromJson(<String, dynamic>{
          'outcome': 'unknown',
          'durationMs': -5,
          'startedAt': '2026-01-01T00:00:00Z',
          'error': '  ',
          'kind': 'unknown',
        }).outcome,
        CallOutcome.ended,
      );
      final fromString = CallHistoryEntry.fromJson(<String, dynamic>{
        'startedAt': '2026-01-01T00:00:00Z',
        'endedAt': '2026-01-01T00:00:05Z',
        'durationMs': -5,
      });
      expect(fromString.durationMs, 0);
      expect(fromString.startedAt.year, 2026);
      expect(entry.toString(), contains('durationMs: 5000'));

      // Malformed history rows are discarded.
      await db.setKv(KvKeys.callHistory, '{not a list');
      expect(await voice.loadHistory(), isEmpty);
      await db.setKv(KvKeys.callHistory, '{"a":1}');
      expect(await voice.loadHistory(), isEmpty);
      await db.setKv(
        KvKeys.callHistory,
        jsonEncode(<dynamic>[
          'bad',
          <String, dynamic>{'callId': ''},
          <String, dynamic>{'callId': 'c2', 'durationMs': 'bad'},
        ]),
      );
      final loaded = await voice.loadHistory();
      expect(loaded, hasLength(1));
      expect(loaded.single.callId, 'c2');
      // addHistory caps at 100 and clearHistory resets.
      for (var i = 0; i < 110; i++) {
        await voice.addHistory(
          CallHistoryEntry(
            id: 'h$i',
            callId: 'c$i',
            peerId: 'p',
            peerName: 'Phone',
            incoming: false,
            outcome: CallOutcome.ended,
            startedAt: now,
            endedAt: now,
            durationMs: 0,
          ),
        );
      }
      expect(
        (await voice.loadHistory()).length,
        VoiceCallService.maxHistoryEntries,
      );
      await voice.clearHistory();
      expect(await voice.loadHistory(), isEmpty);
    });

    test(
      'outgoing call validation, no connection, RPC errors and busy/timeout',
      () async {
        expect(
          () => voice.startCall(peerId: '  ', peerName: 'Phone'),
          throwsA(isA<CallException>()),
        );
        final stateEvents = <CallSession?>[];
        final sub = voice.stateStream.listen(stateEvents.add);

        // No connection -> failed.
        final failed = await voice.startCall(peerId: 'p1', peerName: 'Phone');
        expect(failed.phase, CallPhase.ended);
        expect(failed.outcome, CallOutcome.failed);
        expect(failed.error, contains('Нет соединения'));
        expect(voice.hasActiveCall, isFalse);

        // Resolver throws -> no connection.
        await voice.dispose();
        await db.close();
        await makeVoice(
          resolver: (_) async => throw StateError('resolver failed'),
        );
        final failed2 = await voice.startCall(peerId: 'p1', peerName: '');
        expect(failed2.outcome, CallOutcome.failed);
        expect(failed2.peerName, isNotEmpty);

        // Connection that fails invite RPC.
        await voice.dispose();
        await db.close();
        final conn = _FakeConnection(peerName: 'Phone');
        await makeVoice(resolver: (_) async => conn);
        conn.onRequest = (method, params) async =>
            throw const RemoteCallException('network');
        final failedRpc = await voice.startCall(
          peerId: 'p1',
          peerName: 'Phone',
        );
        expect(failedRpc.outcome, CallOutcome.failed);
        expect(failedRpc.error, contains('Не удалось отправить приглашение'));

        // Busy reply.
        conn.onRequest = (method, params) async => <String, dynamic>{
          'ok': false,
          'error': 'busy',
        };
        final busy = await voice.startCall(peerId: 'p1', peerName: 'Phone');
        expect(busy.outcome, CallOutcome.busy);
        expect(busy.error, 'Абонент занят');

        // Reject with empty error and custom error.
        conn.onRequest = (method, params) async => <String, dynamic>{
          'ok': false,
        };
        final rejected = await voice.startCall(peerId: 'p1', peerName: 'Phone');
        expect(rejected.outcome, CallOutcome.failed);
        expect(rejected.error, isNotEmpty);
        conn.onRequest = (method, params) async => <String, dynamic>{
          'ok': false,
          'error': 'custom deny',
        };
        final custom = await voice.startCall(peerId: 'p1', peerName: 'Phone');
        expect(custom.error, 'custom deny');

        // Accepted invite leaves session ringing; duplicate call prevented.
        conn.onRequest = (method, params) async => <String, dynamic>{
          'ok': true,
        };
        final ringing = await voice.startCall(peerId: 'p1', peerName: 'Phone');
        expect(ringing.phase, CallPhase.outgoingRinging);
        expect(voice.hasActiveCall, isTrue);
        expect(
          () => voice.startCall(peerId: 'p1', peerName: 'Phone'),
          throwsA(isA<CallException>()),
        );
        await voice.endCall();
        await sub.cancel();
        expect(stateEvents, isNotEmpty);
      },
    );

    test(
      'outgoing timeout triggers missed outcome and sends chat_call_end',
      () async {
        await voice.dispose();
        await db.close();
        final conn = _FakeConnection(peerName: 'Phone');
        await makeVoice(
          ringTimeout: const Duration(milliseconds: 30),
          endedDisplay: const Duration(milliseconds: 20),
          resolver: (_) async => conn,
        );
        conn.onRequest = (method, params) async {
          if (method == 'chat_call_invite') {
            // Hold invite briefly so ring timeout fires first.
            await Future<void>.delayed(const Duration(milliseconds: 120));
            return <String, dynamic>{'ok': true};
          }
          return <String, dynamic>{'ok': true};
        };
        final call = await voice.startCall(peerId: 'p1', peerName: 'Phone');
        expect(call.phase, isNot(CallPhase.outgoingRinging));
        await _waitUntil(
          () async =>
              voice.currentCall?.phase == CallPhase.ended ||
              voice.currentCall == null,
          timeout: const Duration(seconds: 2),
        );
        // Either ended (missed) or dismissed after endedDisplay.
        expect(voice.hasActiveCall, isFalse);
        // wait for ended dismiss timer and ensure currentCall clears.
        await Future<void>.delayed(const Duration(milliseconds: 60));
        expect(voice.currentCall, isNull);
        expect(conn.requests.any((r) => r.key == 'chat_call_end'), isTrue);
      },
    );

    test(
      'incoming invite validation, accept audio failures and reject',
      () async {
        final conn = _FakeConnection(deviceId: 'p1', peerName: 'Phone');
        // Invalid call ids.
        for (final bad in <dynamic>[null, '', 'x' * 200, 'bad id!', 42]) {
          final reply = await voice.handleIncomingInvite(
            conn,
            <String, dynamic>{
              'callId': bad,
              'sampleRate': 16000,
              'channels': 1,
            },
          );
          expect(reply['error'], 'invalid_call_id', reason: '$bad');
        }
        expect(
          (await voice.handleIncomingInvite(conn, <String, dynamic>{
            'callId': 'c1',
            'sampleRate': 8000,
            'channels': 1,
          }))['error'],
          'unsupported_audio',
        );
        final inv = await voice.handleIncomingInvite(conn, <String, dynamic>{
          'callId': 'c1',
          'sampleRate': 16000,
          'channels': 1,
          'name': 'Phone',
        });
        expect(inv['ok'], isTrue);
        expect(voice.currentCall?.phase, CallPhase.incomingRinging);
        // Busy for second invite while ringing.
        final busy = await voice.handleIncomingInvite(conn, <String, dynamic>{
          'callId': 'c2',
          'sampleRate': 16000,
          'channels': 1,
        });
        expect(busy['error'], 'busy');
        // Reject incoming call.
        await voice.rejectCall();
        expect(voice.currentCall?.phase, CallPhase.ended);
        expect(voice.currentCall?.outcome, CallOutcome.declined);
        expect(conn.requests.any((r) => r.key == 'chat_call_reject'), isTrue);
        voice.dismissEndedCall();
        expect(voice.currentCall, isNull);
        voice.dismissEndedCall();

        // Accept with capture failure.
        final inv2 = await voice.handleIncomingInvite(conn, <String, dynamic>{
          'callId': 'c3',
          'sampleRate': 16000,
          'channels': 1,
        });
        expect(inv2['ok'], isTrue);
        audio.allowCapture = false;
        await voice.acceptCall();
        expect(voice.currentCall?.outcome, CallOutcome.failed);
        expect(voice.currentCall?.error, contains('Нет доступа'));

        // Accept with playback failure stops capture.
        final inv3 = await voice.handleIncomingInvite(conn, <String, dynamic>{
          'callId': 'c4',
          'sampleRate': 16000,
          'channels': 1,
        });
        expect(inv3['ok'], isTrue);
        audio.allowCapture = true;
        audio.allowPlayback = false;
        await voice.acceptCall();
        expect(voice.currentCall?.outcome, CallOutcome.failed);
        expect(audio.captureStops, greaterThan(0));

        // Accept with capture throwing.
        await voice.handleIncomingInvite(conn, <String, dynamic>{
          'callId': 'c5',
          'sampleRate': 16000,
          'channels': 1,
        });
        audio.throwCapture = true;
        await voice.acceptCall();
        expect(voice.currentCall?.outcome, CallOutcome.failed);
        audio.throwCapture = false;
        audio.throwPlayback = false;

        // Accept with RPC error.
        await voice.handleIncomingInvite(conn, <String, dynamic>{
          'callId': 'c6',
          'sampleRate': 16000,
          'channels': 1,
        });
        audio.allowPlayback = true;
        conn.onRequest = (method, params) async {
          if (method == 'chat_call_accept') {
            throw const RemoteCallException('accept failed');
          }
          return <String, dynamic>{'ok': true};
        };
        await voice.acceptCall();
        expect(voice.currentCall?.outcome, CallOutcome.failed);
        expect(voice.currentCall?.error, contains('подтвердить'));

        // Accept with explicit reject reply.
        await voice.handleIncomingInvite(conn, <String, dynamic>{
          'callId': 'c7',
          'sampleRate': 16000,
          'channels': 1,
        });
        conn.onRequest = (method, params) async => <String, dynamic>{
          'ok': false,
          'error': 'nope',
        };
        await voice.acceptCall();
        expect(voice.currentCall?.error, 'nope');

        // Accept when connection closed during ringing.
        final inv8 = await voice.handleIncomingInvite(conn, <String, dynamic>{
          'callId': 'c8',
          'sampleRate': 16000,
          'channels': 1,
        });
        expect(inv8['ok'], isTrue);
        conn.closed = true;
        await voice.acceptCall();
        expect(voice.currentCall?.outcome, CallOutcome.failed);
        expect(voice.currentCall?.error, contains('Соединение потеряно'));
        conn.closed = false;
      },
    );

    test(
      'incoming accept/reject/end RPC handlers and wrong peer checks',
      () async {
        final conn = _FakeConnection(deviceId: 'p1', peerName: 'Phone');
        final foreign = _FakeConnection(deviceId: 'p2', peerName: 'Other');
        await voice.dispose();
        await db.close();
        await makeVoice(
          resolver: (_) async => conn,
          activeProvider: () async => conn,
        );
        // No current call -> invalid id / no_call.
        expect(
          (await voice.handleIncomingAccept(
            conn,
            <String, dynamic>{},
          ))['error'],
          'invalid_call_id',
        );
        expect(
          (await voice.handleIncomingAccept(conn, <String, dynamic>{
            'callId': 'missing',
          }))['error'],
          'no_call',
        );
        expect(
          (await voice.handleIncomingReject(
            conn,
            <String, dynamic>{},
          ))['error'],
          'invalid_call_id',
        );
        expect(
          (await voice.handleIncomingReject(conn, <String, dynamic>{
            'callId': 'missing',
          }))['error'],
          'no_call',
        );
        expect(
          (await voice.handleIncomingEnd(conn, <String, dynamic>{}))['error'],
          'invalid_call_id',
        );
        expect(
          (await voice.handleIncomingEnd(conn, <String, dynamic>{
            'callId': 'missing',
          }))['error'],
          'no_call',
        );

        // Start outgoing call.
        conn.onRequest = (method, params) async => <String, dynamic>{
          'ok': true,
        };
        final ringing = await voice.startCall(peerId: 'p1', peerName: 'Phone');
        expect(ringing.phase, CallPhase.outgoingRinging);
        expect(
          (await voice.handleIncomingAccept(foreign, <String, dynamic>{
            'callId': ringing.callId,
          }))['error'],
          'wrong_peer',
        );
        expect(
          (await voice.handleIncomingReject(foreign, <String, dynamic>{
            'callId': ringing.callId,
          }))['error'],
          'wrong_peer',
        );
        expect(
          (await voice.handleIncomingEnd(foreign, <String, dynamic>{
            'callId': ringing.callId,
          }))['error'],
          'wrong_peer',
        );
        // Audio failure on accept -> audio_unavailable.
        audio.allowCapture = false;
        expect(
          (await voice.handleIncomingAccept(conn, <String, dynamic>{
            'callId': ringing.callId,
          }))['error'],
          'audio_unavailable',
        );
        expect(voice.currentCall?.phase, CallPhase.ended);

        // New outgoing call accepted successfully then incoming end ends it.
        audio.allowCapture = true;
        final ringing2 = await voice.startCall(peerId: 'p1', peerName: 'Phone');
        final accepted = await voice.handleIncomingAccept(
          conn,
          <String, dynamic>{'callId': ringing2.callId},
        );
        expect(accepted['ok'], isTrue);
        expect(voice.currentCall?.phase, CallPhase.active);
        expect(voice.currentCall?.connectedAt, isNotNull);
        // Mute/speaker handling.
        voice.toggleMute();
        expect(voice.currentCall?.muted, isTrue);
        voice.setMuted(false);
        expect(voice.currentCall?.muted, isFalse);
        await voice.setSpeaker(true);
        expect(voice.currentCall?.speakerOn, isTrue);
        audio.throwSpeaker = true;
        await voice.setSpeaker(false);
        expect(voice.currentCall?.speakerOn, isFalse);
        // Duplicate accept during active returns no_call.
        expect(
          (await voice.handleIncomingAccept(conn, <String, dynamic>{
            'callId': ringing2.callId,
          }))['error'],
          'no_call',
        );
        final ended = await voice.handleIncomingEnd(conn, <String, dynamic>{
          'callId': ringing2.callId,
          'reason': 'done',
        });
        expect(ended['ok'], isTrue);
        expect(voice.currentCall?.outcome, CallOutcome.ended);
        // Repeated end on ended call returns ok true.
        final repeated = await voice.handleIncomingEnd(conn, <String, dynamic>{
          'callId': ringing2.callId,
        });
        expect(repeated['ok'], isTrue);
        // Repeated reject on ended call returns ok true.
        final repeatedReject = await voice.handleIncomingReject(
          conn,
          <String, dynamic>{'callId': ringing2.callId},
        );
        expect(repeatedReject['ok'], isTrue);
      },
    );

    test('incoming reject reasons and incoming end timeout', () async {
      final conn = _FakeConnection(deviceId: 'p1', peerName: 'Phone');
      await voice.dispose();
      await db.close();
      await makeVoice(
        resolver: (_) async => conn,
        activeProvider: () async => conn,
      );
      conn.onRequest = (method, params) async => <String, dynamic>{'ok': true};
      for (final entry in <String, CallOutcome>{
        'busy': CallOutcome.busy,
        'timeout': CallOutcome.missed,
        'declined': CallOutcome.rejected,
        'other': CallOutcome.rejected,
      }.entries) {
        final ringing = await voice.startCall(peerId: 'p1', peerName: 'Phone');
        final reply = await voice.handleIncomingReject(conn, <String, dynamic>{
          'callId': ringing.callId,
          'reason': entry.key,
        });
        expect(reply['ok'], isTrue, reason: entry.key);
        expect(voice.currentCall?.outcome, entry.value, reason: entry.key);
        voice.dismissEndedCall();
      }

      // Incoming call ended by remote timeout while still ringing -> missed.
      final inv = await voice.handleIncomingInvite(conn, <String, dynamic>{
        'callId': 'in-timeout',
        'sampleRate': 16000,
        'channels': 1,
      });
      expect(inv['ok'], isTrue);
      final reply = await voice.handleIncomingEnd(conn, <String, dynamic>{
        'callId': 'in-timeout',
        'reason': 'timeout',
      });
      expect(reply['ok'], isTrue);
      expect(voice.currentCall?.outcome, CallOutcome.missed);
      expect(voice.currentCall?.error, 'Пропущен');
    });

    test('incoming ring timeout missed and dispose behavior', () async {
      await voice.dispose();
      await db.close();
      await makeVoice(ringTimeout: const Duration(milliseconds: 30));
      final conn = _FakeConnection(deviceId: 'p1', peerName: 'Phone');
      final inv = await voice.handleIncomingInvite(conn, <String, dynamic>{
        'callId': 'ring-timeout',
        'sampleRate': 16000,
        'channels': 1,
      });
      expect(inv['ok'], isTrue);
      await _waitUntil(() async => voice.currentCall?.phase == CallPhase.ended);
      expect(voice.currentCall?.outcome, CallOutcome.missed);
      await _waitUntil(
        () async => conn.requests.any((r) => r.key == 'chat_call_end'),
      );
      expect(conn.requests.any((r) => r.key == 'chat_call_end'), isTrue);
      await voice.dispose();
      expect(
        (await voice.handleIncomingInvite(conn, <String, dynamic>{
          'callId': 'after-dispose',
          'sampleRate': 16000,
          'channels': 1,
        }))['error'],
        'unavailable',
      );
      // Idempotent dispose.
      await voice.dispose();
    });

    test(
      'connection notification stream done during active call ends it',
      () async {
        await voice.dispose();
        await db.close();
        final conn = _FakeConnection(deviceId: 'p1', peerName: 'Phone');
        await makeVoice(resolver: (_) async => conn);
        conn.onRequest = (method, params) async => <String, dynamic>{
          'ok': true,
        };
        final ringing = await voice.startCall(peerId: 'p1', peerName: 'Phone');
        await voice.handleIncomingAccept(conn, <String, dynamic>{
          'callId': ringing.callId,
        });
        expect(voice.currentCall?.phase, CallPhase.active);
        await conn.closeStreams();
        await _waitUntil(
          () async => voice.currentCall?.phase == CallPhase.ended,
        );
        expect(voice.currentCall?.outcome, CallOutcome.ended);
        expect(voice.currentCall?.error, 'Соединение потеряно');
      },
    );

    test(
      'connection notification stream done while ringing fails call',
      () async {
        final conn = _FakeConnection(deviceId: 'p1', peerName: 'Phone');
        final inv = await voice.handleIncomingInvite(conn, <String, dynamic>{
          'callId': 'stream-done',
          'sampleRate': 16000,
          'channels': 1,
        });
        expect(inv['ok'], isTrue);
        await conn.closeStreams();
        await _waitUntil(
          () async => voice.currentCall?.phase == CallPhase.ended,
        );
        expect(voice.currentCall?.outcome, CallOutcome.failed);
        expect(voice.currentCall?.error, 'Соединение потеряно');
      },
    );

    test(
      'audio pipeline frames, playback queue and validation of incoming events',
      () async {
        final conn = _FakeConnection(deviceId: 'p1', peerName: 'Phone');
        await voice.dispose();
        await db.close();
        await makeVoice(resolver: (_) async => conn);
        conn.onRequest = (method, params) async => <String, dynamic>{
          'ok': true,
        };
        final ringing = await voice.startCall(peerId: 'p1', peerName: 'Phone');
        await voice.handleIncomingAccept(conn, <String, dynamic>{
          'callId': ringing.callId,
        });
        expect(voice.currentCall?.phase, CallPhase.active);
        expect(audio.capturing, isTrue);
        expect(audio.playing, isTrue);
        final callId = voice.currentCall!.callId;

        // Send enough PCM for two 40ms frames (16kHz mono -> 1280 bytes/frame).
        audio.emitCapture(List<int>.filled(1280 * 2, 1));
        await _waitUntil(
          () async =>
              conn.sentNotifications
                  .where((n) => n.key == 'chat_call_audio')
                  .length >=
              2,
        );
        expect(conn.sentNotifications.first.key, 'chat_call_audio');
        expect(conn.sentNotifications.first.value['callId'], callId);
        // Outgoing errors are swallowed.
        conn.onNotification = (event, data) async {
          throw StateError('send failed');
        };
        audio.emitCapture(List<int>.filled(1280, 2));
        await Future<void>.delayed(const Duration(milliseconds: 20));
        conn.onNotification = null;

        // Incoming audio validation.
        void sendAudio(Map<String, dynamic> data, {_FakeConnection? from}) {
          voice.handleIncomingCallEvent(from ?? conn, <String, dynamic>{
            'event': 'chat_call_audio',
            'data': data,
          });
        }

        voice.handleIncomingCallEvent(conn, <String, dynamic>{
          'event': 'other_event',
          'data': <String, dynamic>{},
        });
        final encoded = base64Encode(List<int>.filled(320, 5));
        sendAudio(<String, dynamic>{
          'callId': callId,
          'seq': 0,
          'data': encoded,
        });
        await _waitUntil(() async => audio.played.isNotEmpty);
        expect(audio.played.first, hasLength(320));
        // Non-map data, wrong call, wrong seq/type, bad data ignored.
        voice.handleIncomingCallEvent(conn, <String, dynamic>{
          'event': 'chat_call_audio',
          'data': 'bad',
        });
        sendAudio(<String, dynamic>{
          'callId': 'other',
          'seq': 1,
          'data': encoded,
        });
        sendAudio(<String, dynamic>{
          'callId': callId,
          'seq': 1,
          'data': 'not base64!',
        });
        sendAudio(<String, dynamic>{
          'callId': callId,
          'seq': 1,
          'data': base64Encode(<int>[]),
        });
        sendAudio(<String, dynamic>{
          'callId': callId,
          'seq': 1,
          'data': 'A' * (VoiceCallService.maxAudioBase64Length + 1),
        });
        sendAudio(<String, dynamic>{
          'callId': callId,
          'seq': 0,
          'data': encoded,
        });
        sendAudio(<String, dynamic>{
          'callId': callId,
          'seq': 'bad',
          'data': encoded,
        });
        sendAudio(<String, dynamic>{
          'callId': callId,
          'seq': 2,
          'data': base64Encode(List<int>.filled(5000, 1)),
        });
        // Valid next sequence after bad ones: seq 3.
        sendAudio(<String, dynamic>{
          'callId': callId,
          'seq': 3,
          'data': encoded,
        });
        await _waitUntil(() async => audio.played.length >= 2);
        // Foreign peer audio ignored.
        sendAudio(<String, dynamic>{
          'callId': callId,
          'seq': 4,
          'data': encoded,
        }, from: _FakeConnection(deviceId: 'foreign'));

        // Mute clears outgoing queue and frames are not sent.
        conn.onNotification = null;
        voice.setMuted(true);
        audio.emitCapture(List<int>.filled(1280, 3));
        await Future<void>.delayed(const Duration(milliseconds: 20));
        voice.setMuted(false);
        // End call stops audio and clears state.
        conn.onRequest = (method, params) async => <String, dynamic>{
          'ok': true,
        };
        await voice.endCall();
        expect(voice.currentCall?.phase, CallPhase.ended);
        expect(audio.capturing, isFalse);
        expect(audio.playing, isFalse);
      },
    );

    test(
      'connection resolution fallback via active provider and closing',
      () async {
        await voice.dispose();
        await db.close();
        final conn = _FakeConnection(deviceId: 'p1', peerName: 'ActivePhone');
        await makeVoice(
          resolver: (_) async => _FakeConnection(closed: true),
          activeProvider: () async => conn,
        );
        conn.onRequest = (method, params) async => <String, dynamic>{
          'ok': true,
        };
        final call = await voice.startCall(peerId: 'p1', peerName: 'Name');
        expect(call.phase, CallPhase.outgoingRinging);
        expect(call.peerName, 'Name');
        await voice.endCall();

        // Active provider throws -> no connection.
        await voice.dispose();
        await db.close();
        await makeVoice(
          resolver: (_) async => null,
          activeProvider: () async => throw StateError('no active'),
        );
        final failed = await voice.startCall(peerId: 'p1', peerName: 'X');
        expect(failed.outcome, CallOutcome.failed);
      },
    );

    test('incoming invite name fallbacks and onLog errors', () async {
      await voice.dispose();
      await db.close();
      db = AppDatabase(NativeDatabase.memory());
      audio = _FakeAudio();
      voice = VoiceCallService(
        db: db,
        localName: '   ',
        clock: () => now,
        audioBackend: audio,
        onLog: (_) => throw StateError('log failed'),
      );
      final noPeer = _FakeConnection(deviceId: 'p1', hasPeer: false);
      final inv = await voice.handleIncomingInvite(noPeer, <String, dynamic>{
        'callId': 'no-peer',
        'sampleRate': 16000,
        'channels': 1,
        'name': 'InviteName',
      });
      expect(inv['ok'], isTrue);
      expect(voice.currentCall?.peerName, 'InviteName');
      await voice.rejectCall();
      // Accept/end callbacks do not throw when logger throws.
      final inv2 = await voice.handleIncomingInvite(noPeer, <String, dynamic>{
        'callId': 'no-peer-2',
        'sampleRate': 16000,
        'channels': 1,
      });
      expect(inv2['ok'], isTrue);
      await voice.rejectCall();
    });

    test('incoming accept success, dispose active call and reject while ringing', () async {
      final conn = _FakeConnection(deviceId: 'p1', peerName: 'Phone');
      conn.onRequest = (method, params) async => <String, dynamic>{'ok': true};
      final inv = await voice.handleIncomingInvite(conn, <String, dynamic>{
        'callId': 'accept-ok',
        'sampleRate': 16000,
        'channels': 1,
      });
      expect(inv['ok'], isTrue);
      // Reject RPC while incoming is ringing returns no_call and does not end.
      final wrongReject = await voice.handleIncomingReject(
        conn,
        <String, dynamic>{'callId': 'accept-ok'},
      );
      expect(wrongReject['error'], 'no_call');
      expect(voice.currentCall?.phase, CallPhase.incomingRinging);

      await voice.acceptCall();
      expect(voice.currentCall?.phase, CallPhase.active);
      expect(voice.currentCall?.connectedAt, isNotNull);
      expect(audio.capturing, isTrue);
      expect(audio.playing, isTrue);
      // Dispose active call stops audio and clears state idempotently.
      await voice.dispose();
      expect(voice.currentCall, isNull);
      expect(audio.capturing, isFalse);
      expect(audio.playing, isFalse);
      expect(audio.disposed, 1);
      await voice.dispose();
      expect(audio.disposed, 1);
    });

    test('incoming end non-timeout yields missed with Пропущен', () async {
      final conn = _FakeConnection(deviceId: 'p1', peerName: 'Phone');
      final inv = await voice.handleIncomingInvite(conn, <String, dynamic>{
        'callId': 'in-end',
        'sampleRate': 16000,
        'channels': 1,
      });
      expect(inv['ok'], isTrue);
      final reply = await voice.handleIncomingEnd(conn, <String, dynamic>{
        'callId': 'in-end',
        'reason': 'cancelled',
      });
      expect(reply['ok'], isTrue);
      expect(voice.currentCall?.outcome, CallOutcome.missed);
      expect(voice.currentCall?.error, 'Пропущен');
    });

    test(
      'outgoing timeout while resolver is pending returns ended call',
      () async {
        await voice.dispose();
        await db.close();
        final conn = _FakeConnection(deviceId: 'p1', peerName: 'Phone');
        await makeVoice(
          ringTimeout: const Duration(milliseconds: 20),
          endedDisplay: const Duration(milliseconds: 20),
          resolver: (_) async {
            await Future<void>.delayed(const Duration(milliseconds: 80));
            return conn;
          },
        );
        final call = await voice.startCall(peerId: 'p1', peerName: 'Phone');
        expect(call.phase, isNot(CallPhase.outgoingRinging));
        expect(call.phase, CallPhase.ended);
        expect(call.error, isNotNull);
        expect(voice.currentCall, isNull);
        expect(voice.hasActiveCall, isFalse);
      },
    );

    test(
      'notification stream listen failure and stream error are tolerated',
      () async {
        await voice.dispose();
        await db.close();
        final conn = _FakeConnection(deviceId: 'p1', peerName: 'Phone');
        conn.throwNotifications = true;
        await makeVoice(resolver: (_) async => conn);
        conn.onRequest = (method, params) async => <String, dynamic>{
          'ok': true,
        };
        final call = await voice.startCall(peerId: 'p1', peerName: 'Phone');
        expect(call.phase, CallPhase.outgoingRinging);
        await voice.endCall();

        final conn2 = _FakeConnection(deviceId: 'p1', peerName: 'Phone');
        await voice.dispose();
        await db.close();
        await makeVoice(resolver: (_) async => conn2);
        conn2.onRequest = (method, params) async => <String, dynamic>{
          'ok': true,
        };
        final inv = await voice.handleIncomingInvite(conn2, <String, dynamic>{
          'callId': 'stream-error',
          'sampleRate': 16000,
          'channels': 1,
        });
        expect(inv['ok'], isTrue);
        conn2.notificationsController.addError(StateError('stream failed'));
        await Future<void>.delayed(Duration.zero);
        expect(voice.currentCall?.phase, CallPhase.incomingRinging);
        await voice.rejectCall();
      },
    );

    test(
      'outgoing and incoming audio queue overflow drops oldest frames',
      () async {
        await voice.dispose();
        await db.close();
        final conn = _FakeConnection(deviceId: 'p1', peerName: 'Phone');
        await makeVoice(resolver: (_) async => conn);
        conn.onRequest = (method, params) async => <String, dynamic>{
          'ok': true,
        };
        final ringing = await voice.startCall(peerId: 'p1', peerName: 'Phone');
        await voice.handleIncomingAccept(conn, <String, dynamic>{
          'callId': ringing.callId,
        });
        expect(voice.currentCall?.phase, CallPhase.active);
        // 60 outgoing frames exceed maxOutgoingAudioFrames (50).
        audio.emitCapture(List<int>.filled(1280 * 60, 1));
        await _waitUntil(
          () async =>
              conn.sentNotifications
                  .where((n) => n.key == 'chat_call_audio')
                  .length >=
              50,
          timeout: const Duration(seconds: 3),
        );
        // 60 incoming audio events exceed maxPlaybackBacklog (50).
        final callId = voice.currentCall!.callId;
        final payload = base64Encode(List<int>.filled(320, 3));
        for (var i = 0; i < 60; i++) {
          voice.handleIncomingCallEvent(conn, <String, dynamic>{
            'event': 'chat_call_audio',
            'data': <String, dynamic>{
              'callId': callId,
              'seq': 10 + i,
              'data': payload,
            },
          });
        }
        await _waitUntil(() async => audio.played.length >= 50);
        expect(audio.played.length, greaterThanOrEqualTo(50));
        await voice.endCall();
      },
    );
  });

  group('DeviceCallAudioBackend coverage', () {
    test(
      'device backend bridges PCM and speaker through method channel',
      () async {
        final calls = <MethodCall>[];
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        final dynamicEventChannels = <String>[];
        messenger.setMockMethodCallHandler(NativeBridge.channel, (call) async {
          calls.add(call);
          return true;
        });
        addTearDown(() {
          messenger.setMockMethodCallHandler(NativeBridge.channel, null);
          for (final name in dynamicEventChannels) {
            messenger.setMockMethodCallHandler(MethodChannel(name), null);
          }
        });
        final backend = DeviceCallAudioBackend(sampleRate: 16000, channels: 1);
        const audioChannels = <String>[
          'xyz.luan/audioplayers',
          'xyz.luan/audioplayers.global',
          'xyz.luan/audioplayers.global/events',
        ];
        final audioCalls = <String>[];
        String? lastPlayerId;
        for (final name in audioChannels) {
          messenger.setMockMethodCallHandler(MethodChannel(name), (call) async {
            audioCalls.add('$name:${call.method}');
            if (call.method == 'create' && call.arguments is Map) {
              final args = Map<String, dynamic>.from(call.arguments as Map);
              final playerId = '${args['playerId'] ?? ''}';
              lastPlayerId = playerId;
              if (playerId.isNotEmpty) {
                final eventName = 'xyz.luan/audioplayers/events/$playerId';
                dynamicEventChannels.add(eventName);
                messenger.setMockMethodCallHandler(
                  MethodChannel(eventName),
                  (_) async => null,
                );
              }
            }
            return null;
          });
        }
        addTearDown(() {
          for (final name in audioChannels) {
            messenger.setMockMethodCallHandler(MethodChannel(name), null);
          }
        });
        var recordPermission = true;
        const recordChannel = MethodChannel('com.llfbandit.record/messages');
        messenger.setMockMethodCallHandler(recordChannel, (call) async {
          if (call.method == 'hasPermission') {
            return recordPermission;
          }
          if (call.method == 'create' && call.arguments is Map) {
            final args = Map<String, dynamic>.from(call.arguments as Map);
            final recorderId = '${args['recorderId'] ?? ''}';
            if (recorderId.isNotEmpty) {
              final eventName = 'com.llfbandit.record/eventsRecord/$recorderId';
              dynamicEventChannels.add(eventName);
              messenger.setMockMethodCallHandler(
                MethodChannel(eventName),
                (_) async => null,
              );
            }
          }
          if (call.method == 'stop' || call.method == 'cancel') {
            return null;
          }
          return null;
        });
        addTearDown(() {
          messenger.setMockMethodCallHandler(recordChannel, null);
        });

        expect(await backend.startPlayback(), isTrue);
        await backend.writePlayback(Uint8List.fromList(<int>[1, 2, 3]));
        await backend.writePlayback(Uint8List(0));
        await backend.stopPlayback();
        await backend.setSpeaker(true);
        expect(
          calls.map((c) => c.method),
          containsAll(<String>[
            'pcmPlayStart',
            'pcmPlayChunk',
            'pcmPlayStop',
            'callSetSpeaker',
          ]),
        );
        // Capture with mocked record channel succeeds, then stops cleanly.
        expect(
          await backend
              .startCapture((_) {})
              .timeout(const Duration(seconds: 2)),
          isTrue,
        );
        await backend.stopCapture().timeout(const Duration(seconds: 2));
        // Permission denied path returns false.
        recordPermission = false;
        final denied = DeviceCallAudioBackend();
        expect(
          await denied.startCapture((_) {}).timeout(const Duration(seconds: 2)),
          isFalse,
        );
        await denied.stopCapture().timeout(const Duration(seconds: 2));
        await denied.dispose().timeout(const Duration(seconds: 2));
        recordPermission = true;
        // Ringtone generation + audioplayers call path. `play` waits for the
        // native `audio.onPrepared` event, delivered via the mock event channel
        // once `setSourceBytes` has been invoked.
        final ringFuture = backend.startRingtone();
        final wait = Stopwatch()..start();
        while (!audioCalls.any((entry) => entry.endsWith(':setSourceBytes')) &&
            wait.elapsed < const Duration(seconds: 2)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        final playerId = lastPlayerId ?? '';
        if (playerId.isNotEmpty) {
          await messenger.handlePlatformMessage(
            'xyz.luan/audioplayers/events/$playerId',
            const StandardMethodCodec().encodeSuccessEnvelope(<String, dynamic>{
              'event': 'audio.onPrepared',
              'value': true,
            }),
            (_) {},
          );
        }
        await ringFuture.timeout(const Duration(seconds: 2));
        await backend.stopRingtone().timeout(const Duration(seconds: 2));
        expect(
          audioCalls.any((entry) => entry.endsWith(':setReleaseMode')),
          isTrue,
        );
        expect(audioCalls.any((entry) => entry.endsWith(':setVolume')), isTrue);
        expect(
          audioCalls.any((entry) => entry.endsWith(':setSourceBytes')),
          isTrue,
        );

        // Platform errors are swallowed by bridge helpers.
        messenger.setMockMethodCallHandler(NativeBridge.channel, (call) async {
          throw PlatformException(code: 'fail');
        });
        expect(await backend.startPlayback(), isFalse);
        await backend.writePlayback(Uint8List.fromList(<int>[1]));
        await backend.stopPlayback();
        await backend.setSpeaker(false);

        await backend.dispose();
        await backend.dispose();
        expect(await backend.startPlayback(), isFalse);
        expect(await backend.startCapture((_) {}), isFalse);
      },
    );
  });
}

extension on AppDatabase {
  Future<void> setChatMessageKindForTest(String id, String kind) {
    return customStatement(
      'UPDATE chat_messages SET kind = ? WHERE id = ?',
      <Object>[kind, id],
    );
  }
}
