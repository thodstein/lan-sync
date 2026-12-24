import 'dart:convert';
import 'dart:io';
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
import 'package:lan_sync/sync/chat/voice_call_service.dart';

class _FakeAudio implements CallAudioBackend {
  final List<Uint8List> played = <Uint8List>[];
  void Function(Uint8List chunk)? onCapture;
  bool allowCapture = true;
  bool allowPlayback = true;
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
    if (!allowCapture) {
      return false;
    }
    capturing = true;
    onCapture = onChunk;
    return true;
  }

  @override
  Future<void> stopCapture() async {
    capturing = false;
    captureStops++;
  }

  @override
  Future<bool> startPlayback() async {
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
    required this.idA,
    required this.idB,
    required this.server,
    required this.clientConn,
    required this.serverConn,
  });

  final AppDatabase dbA;
  final AppDatabase dbB;
  final DeviceIdentity idA;
  final DeviceIdentity idB;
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
      idA: idA,
      idB: idB,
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

void _registerCallRpc(SecureConnection connection, VoiceCallService service) {
  connection.registerMethodHandler('chat_call_invite', (params) async {
    return service.handleIncomingInvite(connection, params);
  });
  connection.registerMethodHandler('chat_call_accept', (params) async {
    return service.handleIncomingAccept(connection, params);
  });
  connection.registerMethodHandler('chat_call_reject', (params) async {
    return service.handleIncomingReject(connection, params);
  });
  connection.registerMethodHandler('chat_call_end', (params) async {
    return service.handleIncomingEnd(connection, params);
  });
}

Future<void> _waitFor(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final watch = Stopwatch()..start();
  while (!condition()) {
    if (watch.elapsed > timeout) {
      fail('Условие не выполнилось за $timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

Future<void> _waitForHistory(VoiceCallService service, int expected) async {
  final watch = Stopwatch()..start();
  while (true) {
    final history = await service.loadHistory();
    if (history.length >= expected) {
      return;
    }
    if (watch.elapsed > const Duration(seconds: 3)) {
      fail('История звонков не записана за 3 с');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

class _CallHarness {
  _CallHarness({
    required this.link,
    required this.voiceA,
    required this.voiceB,
    required this.audioA,
    required this.audioB,
  });

  final _Loopback link;
  final VoiceCallService voiceA;
  final VoiceCallService voiceB;
  final _FakeAudio audioA;
  final _FakeAudio audioB;

  Future<CallSession> startFromA() async {
    final future = voiceA.startCall(
      peerId: link.idB.deviceId,
      peerName: 'Phone',
    );
    await _waitFor(
      () => voiceB.currentCall?.phase == CallPhase.incomingRinging,
    );
    return future;
  }

  Future<void> dispose() async {
    await voiceA.dispose();
    await voiceB.dispose();
    await link.close();
  }
}

Future<_CallHarness> _createHarness({
  Duration ringTimeout = const Duration(seconds: 5),
  Duration endedDisplay = const Duration(milliseconds: 150),
  bool allowCaptureA = true,
}) async {
  final link = await _openLoopback();
  final audioA = _FakeAudio()..allowCapture = allowCaptureA;
  final audioB = _FakeAudio();
  final voiceA = VoiceCallService(
    db: link.dbA,
    localName: 'PC',
    audioBackend: audioA,
    connectionResolver: (peerId) async =>
        peerId == link.idB.deviceId ? link.clientConn : null,
    activeConnectionProvider: () async => link.clientConn,
    ringTimeout: ringTimeout,
    endedDisplay: endedDisplay,
  );
  final voiceB = VoiceCallService(
    db: link.dbB,
    localName: 'Phone',
    audioBackend: audioB,
    connectionResolver: (peerId) async =>
        peerId == link.idA.deviceId ? link.serverConn : null,
    activeConnectionProvider: () async => link.serverConn,
    ringTimeout: ringTimeout,
    endedDisplay: endedDisplay,
  );
  _registerCallRpc(link.clientConn, voiceA);
  _registerCallRpc(link.serverConn, voiceB);
  return _CallHarness(
    link: link,
    voiceA: voiceA,
    voiceB: voiceB,
    audioA: audioA,
    audioB: audioB,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Голосовой звонок LAN (E2EE)', () {
    test(
      'полный сценарий: вызов, приём, PCM-аудио, mute, speaker, завершение',
      () async {
        final h = await _createHarness();
        try {
          final outgoing = await h.startFromA();
          expect(outgoing.phase, CallPhase.outgoingRinging);
          expect(h.voiceA.currentCall?.phase, CallPhase.outgoingRinging);
          expect(h.voiceB.currentCall?.phase, CallPhase.incomingRinging);
          expect(h.audioA.ringtone, isTrue);
          expect(h.audioB.ringtone, isTrue);
          expect(h.voiceA.currentCall?.peerName, 'Phone');

          await h.voiceB.acceptCall();
          await _waitFor(() => h.voiceA.currentCall?.phase == CallPhase.active);
          expect(h.voiceA.currentCall?.phase, CallPhase.active);
          expect(h.voiceB.currentCall?.phase, CallPhase.active);
          expect(h.voiceA.currentCall?.connectedAt, isNotNull);
          expect(h.audioA.ringtone, isFalse);
          expect(h.audioB.ringtone, isFalse);
          expect(h.audioA.capturing, isTrue);
          expect(h.audioA.playing, isTrue);
          expect(h.audioB.capturing, isTrue);
          expect(h.audioB.playing, isTrue);

          // A отправляет два кадра по 1280 байт (40 мс при 16 кГц mono).
          final firstFrame = List<int>.filled(1280, 0x11);
          h.audioA.emitCapture(<int>[...firstFrame, ...firstFrame]);
          await _waitFor(() => h.audioB.played.length >= 2);
          expect(h.audioB.played[0], firstFrame);
          expect(h.audioB.played[1], firstFrame);

          // Mute: исходящие кадры не отправляются.
          h.voiceA.setMuted(true);
          expect(h.voiceA.currentCall?.muted, isTrue);
          h.audioA.emitCapture(List<int>.filled(1280, 0x33));
          await Future<void>.delayed(const Duration(milliseconds: 120));
          expect(h.audioB.played.length, 2);

          // Unmute: снова доставляются.
          h.voiceA.setMuted(false);
          expect(h.voiceA.currentCall?.muted, isFalse);
          final secondFrame = List<int>.filled(1280, 0x22);
          h.audioA.emitCapture(secondFrame);
          await _waitFor(() => h.audioB.played.length >= 3);
          expect(h.audioB.played.last, secondFrame);

          // Громкая связь.
          await h.voiceA.setSpeaker(true);
          expect(h.audioA.speaker, isTrue);
          expect(h.voiceA.currentCall?.speakerOn, isTrue);
          h.voiceA.toggleMute();
          expect(h.voiceA.currentCall?.muted, isTrue);

          // Некорректные входящие кадры игнорируются: устаревший seq,
          // чужой callId и кадр больше допустимого размера.
          final before = h.audioB.played.length;
          final callId = h.voiceB.currentCall!.callId;
          h.voiceB.handleIncomingCallEvent(h.link.serverConn, <String, dynamic>{
            'event': 'chat_call_audio',
            'data': <String, dynamic>{
              'callId': callId,
              'seq': 1,
              'data': base64Encode(List<int>.filled(1280, 0x44)),
            },
          });
          h.voiceB.handleIncomingCallEvent(h.link.serverConn, <String, dynamic>{
            'event': 'chat_call_audio',
            'data': <String, dynamic>{
              'callId': 'other-call',
              'seq': 101,
              'data': base64Encode(List<int>.filled(1280, 0x44)),
            },
          });
          h.voiceB.handleIncomingCallEvent(h.link.serverConn, <String, dynamic>{
            'event': 'chat_call_audio',
            'data': <String, dynamic>{
              'callId': callId,
              'seq': 102,
              'data': base64Encode(List<int>.filled(9000, 0x44)),
            },
          });
          await Future<void>.delayed(const Duration(milliseconds: 80));
          expect(h.audioB.played.length, before);

          await h.voiceA.endCall();
          await _waitFor(() => h.voiceB.currentCall?.phase == CallPhase.ended);
          expect(h.voiceA.currentCall?.phase, CallPhase.ended);
          expect(h.voiceB.currentCall?.phase, CallPhase.ended);
          expect(h.voiceA.currentCall?.outcome, CallOutcome.ended);
          expect(h.audioA.capturing, isFalse);
          expect(h.audioB.capturing, isFalse);
          expect(h.audioA.playing, isFalse);
          expect(h.audioB.playing, isFalse);

          await _waitForHistory(h.voiceA, 1);
          await _waitForHistory(h.voiceB, 1);
          final historyA = await h.voiceA.loadHistory();
          final historyB = await h.voiceB.loadHistory();
          expect(historyA.single.outcome, CallOutcome.ended);
          expect(historyA.single.incoming, isFalse);
          expect(historyA.single.peerName, 'Phone');
          expect(historyB.single.outcome, CallOutcome.ended);
          expect(historyB.single.incoming, isTrue);
          expect(historyB.single.peerName, 'PC');
          expect(historyB.single.durationMs, greaterThanOrEqualTo(0));

          // По истечении endedDisplay текущий звонок сбрасывается в idle.
          await _waitFor(() => h.voiceA.currentCall == null);
          await _waitFor(() => h.voiceB.currentCall == null);
        } finally {
          await h.dispose();
        }
      },
    );

    test('отклонение входящего вызова', () async {
      final h = await _createHarness();
      try {
        await h.startFromA();
        await h.voiceB.rejectCall();
        await _waitFor(
          () =>
              h.voiceA.currentCall?.phase == CallPhase.ended &&
              h.voiceB.currentCall?.phase == CallPhase.ended,
        );
        expect(h.voiceA.currentCall?.outcome, CallOutcome.rejected);
        expect(h.voiceB.currentCall?.outcome, CallOutcome.declined);
        expect(h.audioA.ringtone, isFalse);
        expect(h.audioB.ringtone, isFalse);
        await _waitForHistory(h.voiceA, 1);
        await _waitForHistory(h.voiceB, 1);
        expect(
          (await h.voiceA.loadHistory()).single.outcome,
          CallOutcome.rejected,
        );
        expect(
          (await h.voiceB.loadHistory()).single.outcome,
          CallOutcome.declined,
        );
      } finally {
        await h.dispose();
      }
    });

    test('таймаут входящего и исходящего вызова → missed', () async {
      final h = await _createHarness(
        ringTimeout: const Duration(milliseconds: 80),
      );
      try {
        await h.startFromA();
        await _waitFor(
          () =>
              h.voiceA.currentCall?.phase == CallPhase.ended &&
              h.voiceB.currentCall?.phase == CallPhase.ended,
          timeout: const Duration(seconds: 3),
        );
        expect(h.voiceA.currentCall?.outcome, CallOutcome.missed);
        expect(h.voiceB.currentCall?.outcome, CallOutcome.missed);
        expect(h.audioA.ringtone, isFalse);
        expect(h.audioB.ringtone, isFalse);
        await _waitForHistory(h.voiceA, 1);
        await _waitForHistory(h.voiceB, 1);
        expect(
          (await h.voiceA.loadHistory()).single.outcome,
          CallOutcome.missed,
        );
        expect(
          (await h.voiceB.loadHistory()).single.outcome,
          CallOutcome.missed,
        );
      } finally {
        await h.dispose();
      }
    });

    test(
      'занято: второй звонок получает busy, состояние не ломается',
      () async {
        final h = await _createHarness();
        try {
          await h.startFromA();
          final busyReply = await h.voiceB.handleIncomingInvite(
            h.link.serverConn,
            <String, dynamic>{
              'callId': 'second-call',
              'sampleRate': 16000,
              'channels': 1,
              'name': 'Other',
            },
          );
          expect(busyReply['ok'], isFalse);
          expect(busyReply['error'], 'busy');
          expect(h.voiceB.currentCall?.phase, CallPhase.incomingRinging);
          // Повторный исходящий звонок с A запрещён.
          await expectLater(
            h.voiceA.startCall(peerId: h.link.idB.deviceId, peerName: 'Phone'),
            throwsA(isA<CallException>()),
          );
          final invalid = await h.voiceB.handleIncomingInvite(
            h.link.serverConn,
            <String, dynamic>{
              'callId': '   ',
              'sampleRate': 16000,
              'channels': 1,
            },
          );
          expect(invalid['ok'], isFalse);
          final badRate = await h.voiceA.handleIncomingInvite(
            h.link.clientConn,
            <String, dynamic>{
              'callId': 'valid-id',
              'sampleRate': 8000,
              'channels': 1,
            },
          );
          expect(badRate['ok'], isFalse);
        } finally {
          await h.dispose();
        }
      },
    );

    test('нет соединения / отказ микрофона / dispose', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final audio = _FakeAudio();
      final service = VoiceCallService(
        db: db,
        localName: 'PC',
        audioBackend: audio,
        endedDisplay: const Duration(milliseconds: 20),
      );
      try {
        final failed = await service.startCall(
          peerId: 'peer-1',
          peerName: 'Phone',
        );
        expect(failed.phase, CallPhase.ended);
        expect(failed.outcome, CallOutcome.failed);
        expect(audio.ringtone, isFalse);
        expect(
          (await service.loadHistory()).single.outcome,
          CallOutcome.failed,
        );

        // Битый журнал и лимит 100.
        await db.setKv(KvKeys.callHistory, '{not json');
        expect(await service.loadHistory(), isEmpty);
        final now = DateTime.utc(2026, 12, 24, 6);
        for (var i = 0; i < 105; i++) {
          await service.addHistory(
            CallHistoryEntry(
              id: 'entry-$i',
              callId: 'call-$i',
              peerId: 'peer-1',
              peerName: 'Phone',
              incoming: i.isEven,
              outcome: CallOutcome.ended,
              startedAt: now.add(Duration(seconds: i)),
              endedAt: now.add(Duration(seconds: i + 1)),
              durationMs: 1000,
            ),
          );
        }
        final history = await service.loadHistory();
        expect(history.length, VoiceCallService.maxHistoryEntries);
        expect(history.first.id, 'entry-104');
        expect(history.any((e) => e.id == 'entry-0'), isFalse);
        await service.clearHistory();
        expect(await service.loadHistory(), isEmpty);

        await service.dispose();
        await service.dispose();
        expect(service.currentCall, isNull);
        expect(audio.disposed, 1);
        await expectLater(
          service.startCall(peerId: 'x', peerName: 'X'),
          throwsA(isA<CallException>()),
        );
      } finally {
        await db.close();
      }
    });

    test('отказ запуска аудио завершает звонок ошибкой', () async {
      final h = await _createHarness(allowCaptureA: true);
      try {
        // На приёмнике B запрещаем захват микрофона.
        h.audioB.allowCapture = false;
        await h.startFromA();
        await h.voiceB.acceptCall();
        await _waitFor(() => h.voiceB.currentCall?.phase == CallPhase.ended);
        expect(h.voiceB.currentCall?.outcome, CallOutcome.failed);
        expect(h.voiceB.currentCall?.error, contains('микрофон'));
        expect(h.audioB.ringtone, isFalse);
        await _waitFor(() => h.voiceA.currentCall?.phase == CallPhase.ended);
        // A получает ошибку/завершение от B (нет accept) — либо остаётся
        // ringing до таймаута, либо failed; проверим, что A не active.
        expect(h.voiceA.currentCall?.phase, isNot(CallPhase.active));
      } finally {
        await h.dispose();
      }
    });
  });
}
