import 'dart:async';
import 'dart:convert';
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
import 'package:lan_sync/sync/chat/video_call_service.dart';
import 'package:lan_sync/sync/chat/voice_call_service.dart'
    show CallHistoryEntry, CallKind, CallOutcome;
import 'package:lan_sync/sync/chat/webrtc_gateway.dart';
import 'package:lan_sync/ui/chat/video_call_screen.dart';
import 'package:lan_sync/ui/l10n_ui.dart';

const List<WebRtcIceServer> _testIceServers = <WebRtcIceServer>[
  WebRtcIceServer(urls: <String>['stun:stun.example.test:3478']),
  WebRtcIceServer(
    urls: <String>['turn:turn.example.test:3478'],
    username: 'user',
    credential: 'secret',
  ),
];

class _TestClock {
  _TestClock(this.value);

  DateTime value;

  DateTime call() => value;

  void advance(Duration duration) {
    value = value.add(duration);
  }
}

class _FakeMediaTrack implements WebRtcMediaTrack {
  _FakeMediaTrack(this.id, this.kind);

  @override
  final String id;

  @override
  final String kind;

  @override
  bool enabled = true;

  bool _stopped = false;

  @override
  bool get stopped => _stopped;

  @override
  Future<void> stop() async {
    _stopped = true;
    enabled = false;
  }
}

class _FakeMediaStream implements WebRtcMediaStream {
  _FakeMediaStream(this.id, {bool video = true}) {
    _tracks.add(_FakeMediaTrack('$id-audio', 'audio'));
    if (video) {
      _tracks.add(_FakeMediaTrack('$id-video', 'video'));
    }
  }

  @override
  final String id;

  final List<_FakeMediaTrack> _tracks = <_FakeMediaTrack>[];

  @override
  List<WebRtcMediaTrack> get tracks =>
      List<WebRtcMediaTrack>.unmodifiable(_tracks);

  @override
  List<WebRtcMediaTrack> get audioTracks => _tracks
      .where((track) => track.kind == 'audio')
      .cast<WebRtcMediaTrack>()
      .toList(growable: false);

  @override
  List<WebRtcMediaTrack> get videoTracks => _tracks
      .where((track) => track.kind == 'video')
      .cast<WebRtcMediaTrack>()
      .toList(growable: false);

  bool get allTracksStopped => _tracks.every((track) => track.stopped);
}

class _FakeVideoSink implements WebRtcVideoSink {
  bool initialized = false;
  bool disposed = false;
  WebRtcMediaStream? bound;

  @override
  bool get hasStream => bound != null;

  @override
  Future<void> initialize() async {
    initialized = true;
  }

  @override
  void bind(WebRtcMediaStream? stream) {
    bound = stream;
  }

  @override
  Widget buildView({bool mirror = false}) {
    return const Center(
      key: ValueKey<String>('fake-video-view'),
      child: Icon(Icons.videocam_rounded),
    );
  }

  @override
  Future<void> dispose() async {
    disposed = true;
  }
}

class _FakeWebRtcPeer extends WebRtcPeer {
  @override
  WebRtcMediaStream? localStream;

  @override
  WebRtcMediaStream? remoteStream;

  bool failStartLocalMedia = false;
  bool closed = false;
  int closeCount = 0;
  int createOfferCount = 0;
  int createAnswerCount = 0;
  int restartIceCount = 0;
  int switchCameraCount = 0;
  bool switchCameraResult = true;
  int _sdpCounter = 0;
  final List<WebRtcSessionDescription> localDescriptions =
      <WebRtcSessionDescription>[];
  final List<WebRtcSessionDescription> remoteDescriptions =
      <WebRtcSessionDescription>[];
  final List<WebRtcIceCandidate> addedIceCandidates = <WebRtcIceCandidate>[];
  final List<bool> mutedValues = <bool>[];
  final List<bool> cameraEnabledValues = <bool>[];
  final List<bool> speakerValues = <bool>[];

  @override
  Future<void> startLocalMedia({bool video = true}) async {
    if (failStartLocalMedia) {
      throw const WebRtcException('getUserMedia failed');
    }
    localStream = _FakeMediaStream('local', video: video);
  }

  @override
  Future<WebRtcSessionDescription> createOffer() async {
    createOfferCount++;
    _sdpCounter++;
    return WebRtcSessionDescription(
      type: 'offer',
      sdp: 'v=0\r\no=- $_sdpCounter 1 IN IP4 127.0.0.1\r\ns=-\r\n',
    );
  }

  @override
  Future<WebRtcSessionDescription> createAnswer() async {
    createAnswerCount++;
    _sdpCounter++;
    return WebRtcSessionDescription(
      type: 'answer',
      sdp: 'v=0\r\no=- $_sdpCounter 1 IN IP4 127.0.0.1\r\ns=-\r\n',
    );
  }

  @override
  Future<void> setLocalDescription(WebRtcSessionDescription description) async {
    localDescriptions.add(description);
  }

  @override
  Future<void> setRemoteDescription(
    WebRtcSessionDescription description,
  ) async {
    remoteDescriptions.add(description);
  }

  @override
  Future<void> addIceCandidate(WebRtcIceCandidate candidate) async {
    addedIceCandidates.add(candidate);
  }

  @override
  Future<void> restartIce() async {
    restartIceCount++;
  }

  @override
  Future<void> setMuted(bool muted) async {
    mutedValues.add(muted);
  }

  @override
  Future<void> setCameraEnabled(bool enabled) async {
    cameraEnabledValues.add(enabled);
  }

  @override
  Future<bool> switchCamera() async {
    switchCameraCount++;
    return switchCameraResult;
  }

  @override
  Future<void> setSpeaker(bool enabled) async {
    speakerValues.add(enabled);
  }

  @override
  Future<void> close() async {
    if (closed) {
      return;
    }
    closed = true;
    closeCount++;
    final local = localStream;
    final remote = remoteStream;
    localStream = null;
    remoteStream = null;
    if (local is _FakeMediaStream) {
      for (final track in local.tracks) {
        await track.stop();
      }
    }
    if (remote is _FakeMediaStream) {
      for (final track in remote.tracks) {
        await track.stop();
      }
    }
  }

  void emitIce(WebRtcIceCandidate candidate) {
    onIceCandidate?.call(candidate);
  }

  void emitConnection(WebRtcConnectionState state) {
    onConnectionState?.call(state);
  }

  void emitRemoteStream({bool video = true}) {
    final stream = _FakeMediaStream('remote', video: video);
    remoteStream = stream;
    onTrack?.call(stream);
  }
}

class _FakeWebRtcGateway implements WebRtcGateway {
  _FakeWebRtcGateway();

  final List<WebRtcConfiguration> configs = <WebRtcConfiguration>[];
  final List<_FakeWebRtcPeer> peers = <_FakeWebRtcPeer>[];
  bool failCreatePeer = false;
  bool failStartLocalMedia = false;
  bool disposed = false;
  int disposeCount = 0;
  final List<_FakeVideoSink> sinks = <_FakeVideoSink>[];

  @override
  Future<WebRtcPeer> createPeer(WebRtcConfiguration configuration) async {
    configs.add(configuration);
    if (failCreatePeer) {
      throw const WebRtcException('createPeer failed');
    }
    final peer = _FakeWebRtcPeer()..failStartLocalMedia = failStartLocalMedia;
    peers.add(peer);
    return peer;
  }

  @override
  WebRtcVideoSink createVideoSink() {
    final sink = _FakeVideoSink();
    sinks.add(sink);
    return sink;
  }

  @override
  Future<void> dispose() async {
    if (disposed) {
      return;
    }
    disposed = true;
    disposeCount++;
    for (final peer in peers) {
      await peer.close();
    }
  }
}

class _FakeGatewayFactory {
  final List<_FakeWebRtcGateway> gateways = <_FakeWebRtcGateway>[];
  bool failCreatePeer = false;
  bool failStartLocalMedia = false;

  WebRtcGateway create(WebRtcConfiguration configuration) {
    final gateway = _FakeWebRtcGateway()
      ..failCreatePeer = failCreatePeer
      ..failStartLocalMedia = failStartLocalMedia;
    gateways.add(gateway);
    return gateway;
  }

  _FakeWebRtcGateway? get latest => gateways.isEmpty ? null : gateways.last;
}

class _FakePermissionGate implements CallPermissionGate {
  CallPermissionResult result = const CallPermissionResult(
    cameraGranted: true,
    microphoneGranted: true,
  );
  int requests = 0;
  bool cameraRequested = false;
  bool microphoneRequested = false;
  bool openSettingsCalled = false;

  @override
  Future<CallPermissionResult> request({
    required bool camera,
    required bool microphone,
  }) async {
    requests++;
    cameraRequested = camera;
    microphoneRequested = microphone;
    return result;
  }

  @override
  Future<bool> hasPermissions({
    required bool camera,
    required bool microphone,
  }) async {
    return result.granted;
  }

  @override
  Future<void> openSettings() async {
    openSettingsCalled = true;
  }

  @override
  String rationale({required bool camera, required bool microphone}) {
    return 'Нужен доступ к камере и микрофону';
  }
}

class _FakeNotificationPort implements CallNotificationPort {
  final List<String> incoming = <String>[];
  final List<String> ongoing = <String>[];
  final List<String> events = <String>[];
  int stopCount = 0;

  @override
  Future<void> showIncoming({
    required String callId,
    required String peerName,
    required bool video,
  }) async {
    incoming.add(callId);
    events.add('incoming:$callId');
  }

  @override
  Future<void> showOngoing({
    required String callId,
    required String peerName,
    required bool video,
  }) async {
    ongoing.add(callId);
    events.add('ongoing:$callId');
  }

  @override
  Future<void> stop() async {
    stopCount++;
    events.add('stop');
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

Future<void> _waitForHistory(VideoCallService service, int expected) async {
  final watch = Stopwatch()..start();
  while (true) {
    final history = await service.loadHistory();
    if (history.length >= expected) {
      return;
    }
    if (watch.elapsed > const Duration(seconds: 3)) {
      fail('История видеозвонков не записана за 3 с');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

class _VideoHarness {
  _VideoHarness({
    required this.link,
    required this.clock,
    required this.videoA,
    required this.videoB,
    required this.factoryA,
    required this.factoryB,
    required this.permA,
    required this.permB,
    required this.notifyA,
    required this.notifyB,
  });

  final _Loopback link;
  final _TestClock clock;
  final VideoCallService videoA;
  final VideoCallService videoB;
  final _FakeGatewayFactory factoryA;
  final _FakeGatewayFactory factoryB;
  final _FakePermissionGate permA;
  final _FakePermissionGate permB;
  final _FakeNotificationPort notifyA;
  final _FakeNotificationPort notifyB;

  Future<VideoCallSession> startFromA({
    bool relayOnly = false,
    bool video = true,
  }) async {
    final future = videoA.startCall(
      peerId: link.idB.deviceId,
      peerName: 'Phone',
      video: video,
      relayOnly: relayOnly,
    );
    await _waitFor(
      () => videoB.currentCall?.phase == VideoCallPhase.incomingRinging,
    );
    return future;
  }

  Future<void> acceptAndConnect() async {
    await videoB.acceptCall();
    await _waitFor(
      () =>
          videoA.currentCall?.phase == VideoCallPhase.connecting &&
          videoB.currentCall?.phase == VideoCallPhase.connecting,
    );
    final peerA = factoryA.latest!.peers.single;
    final peerB = factoryB.latest!.peers.single;
    peerA.emitConnection(WebRtcConnectionState.connected);
    peerB.emitConnection(WebRtcConnectionState.connected);
    await _waitFor(
      () =>
          videoA.currentCall?.phase == VideoCallPhase.active &&
          videoB.currentCall?.phase == VideoCallPhase.active,
    );
  }

  Future<void> dispose() async {
    await videoA.dispose();
    await videoB.dispose();
    await link.close();
  }
}

Future<_VideoHarness> _createHarness({
  Duration ringTimeout = const Duration(seconds: 5),
  Duration connectTimeout = const Duration(seconds: 5),
  Duration endedDisplay = const Duration(milliseconds: 150),
}) async {
  final link = await _openLoopback();
  final clock = _TestClock(DateTime.utc(2026, 1, 1, 12));
  final factoryA = _FakeGatewayFactory();
  final factoryB = _FakeGatewayFactory();
  final permA = _FakePermissionGate();
  final permB = _FakePermissionGate();
  final notifyA = _FakeNotificationPort();
  final notifyB = _FakeNotificationPort();
  final videoA = VideoCallService(
    db: link.dbA,
    localName: 'PC',
    clock: clock.call,
    gatewayFactory: factoryA.create,
    iceServers: _testIceServers,
    permissionGate: permA,
    notificationPort: notifyA,
    connectionResolver: (peerId) async =>
        peerId == link.idB.deviceId ? link.clientConn : null,
    activeConnectionProvider: () async => link.clientConn,
    ringTimeout: ringTimeout,
    connectTimeout: connectTimeout,
    endedDisplay: endedDisplay,
  );
  final videoB = VideoCallService(
    db: link.dbB,
    localName: 'Phone',
    clock: clock.call,
    gatewayFactory: factoryB.create,
    iceServers: _testIceServers,
    permissionGate: permB,
    notificationPort: notifyB,
    connectionResolver: (peerId) async =>
        peerId == link.idA.deviceId ? link.serverConn : null,
    activeConnectionProvider: () async => link.serverConn,
    ringTimeout: ringTimeout,
    connectTimeout: connectTimeout,
    endedDisplay: endedDisplay,
  );
  videoA.registerHandlers(link.clientConn);
  videoB.registerHandlers(link.serverConn);
  return _VideoHarness(
    link: link,
    clock: clock,
    videoA: videoA,
    videoB: videoB,
    factoryA: factoryA,
    factoryB: factoryB,
    permA: permA,
    permB: permB,
    notifyA: notifyA,
    notifyB: notifyB,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Видеозвонок WebRTC (signaling/состояния на fake-медиа)', () {
    test(
      'полный сценарий: invite→accept→ICE→connected→управление→end',
      () async {
        final h = await _createHarness();
        try {
          final outgoing = await h.startFromA();
          expect(outgoing.phase, VideoCallPhase.outgoingRinging);
          expect(h.videoA.currentCall?.phase, VideoCallPhase.outgoingRinging);
          expect(h.videoB.currentCall?.phase, VideoCallPhase.incomingRinging);
          expect(h.videoA.currentCall?.peerName, 'Phone');
          expect(h.videoB.currentCall?.peerName, 'PC');
          expect(h.videoA.currentCall?.route, VideoCallRoute.lan);
          expect(h.permA.requests, 1);
          expect(h.permA.cameraRequested, isTrue);
          expect(h.permA.microphoneRequested, isTrue);
          await _waitFor(() => h.notifyB.incoming.length == 1);
          expect(h.notifyA.incoming, isEmpty);

          final gatewayA = h.factoryA.latest!;
          expect(gatewayA.configs.single.relayOnly, isFalse);
          expect(gatewayA.configs.single.iceServers.length, 2);
          expect(
            gatewayA.configs.single.iceServers[1].urls.single,
            'turn:turn.example.test:3478',
          );
          expect(gatewayA.configs.single.iceServers[1].username, 'user');
          final peerA = gatewayA.peers.single;
          expect(peerA.localStream, isNotNull);
          expect(peerA.localStream!.videoTracks.length, 1);
          expect(peerA.remoteStream, isNull);
          expect(peerA.localDescriptions.single.type, 'offer');

          // ICE-кандидат от A до принятия B должен встать в очередь B.
          peerA.emitIce(
            const WebRtcIceCandidate(
              candidate:
                  'candidate:1 1 udp 2122260223 192.168.1.2 50000 typ host',
              sdpMid: '0',
              sdpMLineIndex: 0,
            ),
          );
          await h.videoB.acceptCall();
          await _waitFor(
            () =>
                h.videoA.currentCall?.phase == VideoCallPhase.connecting &&
                h.videoB.currentCall?.phase == VideoCallPhase.connecting,
          );
          final gatewayB = h.factoryB.latest!;
          final peerB = gatewayB.peers.single;
          expect(peerB.localStream, isNotNull);
          expect(peerB.localStream!.videoTracks.length, 1);
          expect(gatewayB.configs.single.relayOnly, isFalse);
          expect(gatewayB.configs.single.iceServers.length, 2);
          expect(h.permB.requests, 1);
          expect(h.permB.cameraRequested, isTrue);
          expect(h.notifyB.stopCount, greaterThanOrEqualTo(1));
          expect(peerB.remoteDescriptions.single.type, 'offer');
          expect(peerB.localDescriptions.last.type, 'answer');
          expect(peerA.remoteDescriptions.single.type, 'answer');
          expect(peerB.addedIceCandidates.length, 1);

          peerB.emitIce(
            const WebRtcIceCandidate(
              candidate:
                  'candidate:2 1 udp 2122260223 192.168.1.3 50001 typ host',
              sdpMid: '0',
              sdpMLineIndex: 0,
            ),
          );
          await _waitFor(() => peerA.addedIceCandidates.length == 1);
          expect(
            peerA.addedIceCandidates.single.candidate,
            contains('192.168.1.3'),
          );

          peerA.emitRemoteStream();
          peerB.emitRemoteStream();
          await _waitFor(
            () =>
                h.videoA.remoteStream != null && h.videoB.remoteStream != null,
          );

          peerA.emitConnection(WebRtcConnectionState.connected);
          peerB.emitConnection(WebRtcConnectionState.connected);
          await _waitFor(
            () =>
                h.videoA.currentCall?.phase == VideoCallPhase.active &&
                h.videoB.currentCall?.phase == VideoCallPhase.active,
          );
          expect(h.videoA.currentCall?.connectedAt, isNotNull);
          expect(h.videoB.currentCall?.connectedAt, isNotNull);
          await _waitFor(
            () =>
                h.notifyA.ongoing.length == 1 && h.notifyB.ongoing.length == 1,
          );

          await h.videoA.toggleMute();
          expect(h.videoA.currentCall?.muted, isTrue);
          expect(peerA.mutedValues.last, isTrue);
          await h.videoA.setCameraEnabled(false);
          expect(h.videoA.currentCall?.cameraEnabled, isFalse);
          expect(peerA.cameraEnabledValues.last, isFalse);
          expect(await h.videoA.switchCamera(), isTrue);
          expect(peerA.switchCameraCount, 1);
          expect(h.videoA.currentCall?.frontCamera, isFalse);
          await h.videoA.setSpeaker(true);
          expect(h.videoA.currentCall?.speakerOn, isTrue);
          expect(peerA.speakerValues.last, isTrue);
          h.videoA.toggleMinimize();
          expect(h.videoA.currentCall?.minimized, isTrue);
          h.videoA.toggleMinimize();
          expect(h.videoA.currentCall?.minimized, isFalse);

          h.clock.advance(const Duration(seconds: 12));
          final localStreamA = peerA.localStream! as _FakeMediaStream;
          final localStreamB = peerB.localStream! as _FakeMediaStream;
          expect(localStreamA.allTracksStopped, isFalse);
          expect(localStreamB.allTracksStopped, isFalse);
          await h.videoA.endCall();
          await _waitFor(
            () => h.videoB.currentCall?.phase == VideoCallPhase.ended,
          );
          expect(h.videoA.currentCall?.phase, VideoCallPhase.ended);
          expect(h.videoA.currentCall?.outcome, VideoCallOutcome.ended);
          expect(h.videoB.currentCall?.outcome, VideoCallOutcome.ended);
          expect(h.videoA.currentCall?.error, isNull);
          expect(peerA.closed, isTrue);
          expect(peerB.closed, isTrue);
          expect(peerA.closeCount, 1);
          expect(peerB.closeCount, 1);
          expect(localStreamA.allTracksStopped, isTrue);
          expect(localStreamB.allTracksStopped, isTrue);
          expect(gatewayA.disposeCount, 1);
          expect(gatewayB.disposeCount, 1);
          expect(h.notifyA.stopCount, greaterThanOrEqualTo(1));
          expect(h.notifyB.stopCount, greaterThanOrEqualTo(1));

          await _waitForHistory(h.videoA, 1);
          await _waitForHistory(h.videoB, 1);
          final historyA = await h.videoA.loadHistory();
          final historyB = await h.videoB.loadHistory();
          expect(historyA.single.kind, CallKind.video);
          expect(historyA.single.outcome, CallOutcome.ended);
          expect(historyA.single.incoming, isFalse);
          expect(historyA.single.peerName, 'Phone');
          expect(historyA.single.durationMs, greaterThanOrEqualTo(12000));
          expect(historyB.single.kind, CallKind.video);
          expect(historyB.single.incoming, isTrue);
          expect(historyB.single.peerName, 'PC');
          expect(historyB.single.durationMs, greaterThanOrEqualTo(12000));

          await _waitFor(() => h.videoA.currentCall == null);
          await _waitFor(() => h.videoB.currentCall == null);
        } finally {
          await h.dispose();
        }
      },
    );

    test('отклонение входящего вызова', () async {
      final h = await _createHarness();
      try {
        await h.startFromA();
        await h.videoB.rejectCall();
        await _waitFor(
          () =>
              h.videoA.currentCall?.phase == VideoCallPhase.ended &&
              h.videoB.currentCall?.phase == VideoCallPhase.ended,
        );
        expect(h.videoA.currentCall?.outcome, VideoCallOutcome.rejected);
        expect(h.videoB.currentCall?.outcome, VideoCallOutcome.declined);
        expect(h.factoryB.gateways, isEmpty);
        expect(h.factoryA.latest!.disposeCount, 1);
        expect(h.factoryA.latest!.peers.single.closed, isTrue);
        expect(h.notifyB.stopCount, greaterThanOrEqualTo(1));
        await _waitForHistory(h.videoA, 1);
        await _waitForHistory(h.videoB, 1);
        final historyA = await h.videoA.loadHistory();
        final historyB = await h.videoB.loadHistory();
        expect(historyA.single.kind, CallKind.video);
        expect(historyA.single.outcome, CallOutcome.rejected);
        expect(historyB.single.kind, CallKind.video);
        expect(historyB.single.outcome, CallOutcome.declined);
        expect(historyA.single.durationMs, 0);
      } finally {
        await h.dispose();
      }
    });

    test('таймаут кольцевого вызова → missed', () async {
      final h = await _createHarness(
        ringTimeout: const Duration(milliseconds: 100),
      );
      try {
        await h.startFromA();
        await _waitFor(
          () =>
              h.videoA.currentCall?.phase == VideoCallPhase.ended &&
              h.videoB.currentCall?.phase == VideoCallPhase.ended,
          timeout: const Duration(seconds: 3),
        );
        expect(h.videoA.currentCall?.outcome, VideoCallOutcome.missed);
        expect(h.videoB.currentCall?.outcome, VideoCallOutcome.missed);
        expect(h.videoA.currentCall?.error, 'Нет ответа');
        expect(h.videoB.currentCall?.error, 'Пропущен');
        expect(h.factoryA.latest!.peers.single.closed, isTrue);
        expect(h.notifyB.stopCount, greaterThanOrEqualTo(1));
        await _waitForHistory(h.videoA, 1);
        await _waitForHistory(h.videoB, 1);
        expect(
          (await h.videoA.loadHistory()).single.outcome,
          CallOutcome.missed,
        );
        expect(
          (await h.videoB.loadHistory()).single.outcome,
          CallOutcome.missed,
        );
      } finally {
        await h.dispose();
      }
    });

    test('таймаут установки соединения → failed и очистка ресурсов', () async {
      final h = await _createHarness(
        ringTimeout: const Duration(seconds: 5),
        connectTimeout: const Duration(milliseconds: 100),
      );
      try {
        await h.startFromA();
        await h.videoB.acceptCall();
        await _waitFor(
          () =>
              h.videoA.currentCall?.phase == VideoCallPhase.connecting &&
              h.videoB.currentCall?.phase == VideoCallPhase.connecting,
        );
        final peerA = h.factoryA.latest!.peers.single;
        final peerB = h.factoryB.latest!.peers.single;
        await _waitFor(
          () =>
              h.videoA.currentCall?.phase == VideoCallPhase.ended &&
              h.videoB.currentCall?.phase == VideoCallPhase.ended,
          timeout: const Duration(seconds: 3),
        );
        expect(h.videoA.currentCall?.outcome, VideoCallOutcome.failed);
        expect(h.videoA.currentCall?.error, contains('соединение'));
        // Фаза ended эмитится до асинхронной очистки peer/gateway — дожидаемся
        // закрытия ресурсов, чтобы не ловить гонку на медленном CI.
        await _waitFor(
          () =>
              peerA.closed &&
              peerB.closed &&
              h.factoryA.latest!.disposeCount == 1 &&
              h.factoryB.latest!.disposeCount == 1,
          timeout: const Duration(seconds: 3),
        );
        expect(peerA.closed, isTrue);
        expect(peerB.closed, isTrue);
        expect(h.factoryA.latest!.disposeCount, 1);
        expect(h.factoryB.latest!.disposeCount, 1);
        await _waitForHistory(h.videoA, 1);
        await _waitForHistory(h.videoB, 1);
        expect(
          (await h.videoA.loadHistory()).single.outcome,
          CallOutcome.failed,
        );
        expect(
          (await h.videoB.loadHistory()).single.outcome,
          CallOutcome.failed,
        );
      } finally {
        await h.dispose();
      }
    });

    test('занято: busy и запрет параллельного звонка', () async {
      final h = await _createHarness();
      try {
        await h.startFromA();
        final callIdB = h.videoB.currentCall!.callId;
        final validOffer = <String, dynamic>{'type': 'offer', 'sdp': 'v=0\r\n'};
        final busy = await h.videoB.handleIncomingInvite(
          h.link.serverConn,
          <String, dynamic>{
            'callId': 'second-call',
            'name': 'Other',
            'video': true,
            'relayOnly': false,
            'offer': validOffer,
          },
        );
        expect(busy['ok'], isFalse);
        expect(busy['error'], 'busy');
        expect(h.videoB.currentCall?.phase, VideoCallPhase.incomingRinging);
        expect(h.videoB.currentCall?.callId, callIdB);
        await _waitForHistory(h.videoB, 1);
        final busyHistory = await h.videoB.loadHistory();
        expect(busyHistory.single.kind, CallKind.video);
        expect(busyHistory.single.outcome, CallOutcome.busy);
        expect(busyHistory.single.incoming, isTrue);

        await expectLater(
          h.videoA.startCall(peerId: h.link.idB.deviceId, peerName: 'Phone'),
          throwsA(isA<VideoCallException>()),
        );
        await expectLater(
          h.videoA.startCall(peerId: '   ', peerName: 'Phone'),
          throwsA(isA<VideoCallException>()),
        );
        await expectLater(
          h.videoA.startCall(peerId: 'bad peer', peerName: 'Phone'),
          throwsA(isA<VideoCallException>()),
        );
        await expectLater(
          h.videoA.startCall(
            peerId: 'x' * (VideoCallService.maxPeerIdLength + 1),
            peerName: 'Phone',
          ),
          throwsA(isA<VideoCallException>()),
        );

        await h.videoB.rejectCall();
        await _waitFor(
          () => h.videoA.currentCall?.phase == VideoCallPhase.ended,
        );
      } finally {
        await h.dispose();
      }
    });

    test('отказ разрешений: исходящий и входящий звонок', () async {
      final h = await _createHarness();
      try {
        h.permA.result = const CallPermissionResult(
          cameraGranted: false,
          microphoneGranted: true,
          permanentlyDenied: true,
        );
        final failed = await h.videoA.startCall(
          peerId: h.link.idB.deviceId,
          peerName: 'Phone',
        );
        expect(failed.phase, VideoCallPhase.ended);
        expect(failed.outcome, VideoCallOutcome.failed);
        expect(failed.permissionDenied, isTrue);
        expect(failed.error, contains('камере'));
        expect(h.factoryA.gateways, isEmpty);
        expect(h.videoB.currentCall, isNull);
        expect(h.notifyB.incoming, isEmpty);
        await _waitForHistory(h.videoA, 1);
        final firstHistory = await h.videoA.loadHistory();
        expect(firstHistory.single.kind, CallKind.video);
        expect(firstHistory.single.outcome, CallOutcome.failed);
        await h.videoA.openPermissionSettings();
        expect(h.permA.openSettingsCalled, isTrue);
        h.videoA.dismissEndedCall();
        expect(h.videoA.currentCall, isNull);

        h.permA.result = const CallPermissionResult(
          cameraGranted: true,
          microphoneGranted: true,
        );
        h.permB.result = const CallPermissionResult(
          cameraGranted: false,
          microphoneGranted: true,
          permanentlyDenied: false,
        );
        await h.startFromA();
        await h.videoB.acceptCall();
        await _waitFor(
          () =>
              h.videoB.currentCall?.phase == VideoCallPhase.ended &&
              h.videoA.currentCall?.phase == VideoCallPhase.ended,
        );
        expect(h.videoB.currentCall?.outcome, VideoCallOutcome.failed);
        expect(h.videoB.currentCall?.permissionDenied, isTrue);
        expect(h.videoB.currentCall?.error, contains('камере'));
        expect(h.videoA.currentCall?.outcome, VideoCallOutcome.failed);
        expect(
          h.videoA.currentCall?.error,
          'Нет доступа к камере или микрофону',
        );
        expect(h.factoryB.gateways, isEmpty);
        expect(h.factoryA.latest!.disposed, isTrue);
        await _waitForHistory(h.videoA, 2);
        await _waitForHistory(h.videoB, 1);
        final secondHistory = await h.videoA.loadHistory();
        expect(secondHistory.first.outcome, CallOutcome.failed);
        expect(
          (await h.videoB.loadHistory()).single.outcome,
          CallOutcome.failed,
        );
      } finally {
        await h.dispose();
      }
    });

    test(
      'смена сети: ICE restart/renegotiation и очередь кандидатов',
      () async {
        final h = await _createHarness();
        try {
          await h.startFromA();
          await h.acceptAndConnect();
          final peerA = h.factoryA.latest!.peers.single;
          final peerB = h.factoryB.latest!.peers.single;
          final callId = h.videoA.currentCall!.callId;
          peerA.addedIceCandidates.clear();

          final networkFuture = h.videoA.handleNetworkChange(
            VideoCallRoute.cloud,
          );
          final queuedReply = await h.videoA.handleIncomingIce(
            h.link.clientConn,
            <String, dynamic>{
              'callId': callId,
              'candidate': <String, dynamic>{
                'candidate':
                    'candidate:queued 1 udp 2122260223 10.0.0.2 60000 typ host',
                'sdpMid': '0',
                'sdpMLineIndex': 0,
              },
            },
          );
          expect(queuedReply['ok'], isTrue);
          expect(queuedReply['queued'], isTrue);
          await networkFuture;

          expect(h.videoA.currentCall?.phase, VideoCallPhase.active);
          expect(h.videoB.currentCall?.phase, VideoCallPhase.active);
          expect(h.videoA.currentCall?.route, VideoCallRoute.cloud);
          expect(h.videoB.currentCall?.route, VideoCallRoute.cloud);
          expect(peerA.restartIceCount, 1);
          expect(peerA.createOfferCount, 2);
          expect(peerB.createAnswerCount, 2);
          expect(peerA.remoteDescriptions.length, 2);
          expect(peerA.remoteDescriptions.last.type, 'answer');
          expect(peerB.remoteDescriptions.length, 2);
          expect(peerB.remoteDescriptions.last.type, 'offer');
          expect(peerA.localDescriptions.length, 2);
          expect(peerA.localDescriptions.last.type, 'offer');
          expect(peerB.localDescriptions.length, 2);
          expect(peerB.localDescriptions.last.type, 'answer');
          expect(
            peerA.addedIceCandidates.any(
              (candidate) => candidate.candidate.contains('queued'),
            ),
            isTrue,
          );
        } finally {
          await h.dispose();
        }
      },
    );

    test('relayOnly: TURN-конфигурация и облачный маршрут', () async {
      final h = await _createHarness();
      try {
        await h.startFromA(relayOnly: true);
        final current = h.videoA.currentCall!;
        expect(current.route, VideoCallRoute.cloud);
        expect(current.relayOnly, isTrue);
        expect(h.videoB.currentCall?.route, VideoCallRoute.cloud);
        final config = h.factoryA.latest!.configs.single;
        expect(config.relayOnly, isTrue);
        expect(config.toRtcConfiguration()['iceTransportPolicy'], 'relay');
        expect(config.iceServers.length, 2);
        await h.videoB.rejectCall();
        await _waitFor(
          () => h.videoA.currentCall?.phase == VideoCallPhase.ended,
        );
        expect(h.videoA.currentCall?.outcome, VideoCallOutcome.rejected);
      } finally {
        await h.dispose();
      }
    });

    test(
      'ошибка gateway: connection failed, createPeer, startLocalMedia',
      () async {
        final h = await _createHarness();
        try {
          await h.startFromA();
          await h.acceptAndConnect();
          final peerA = h.factoryA.latest!.peers.single;
          peerA.emitConnection(WebRtcConnectionState.failed);
          await _waitFor(
            () =>
                h.videoA.currentCall?.phase == VideoCallPhase.ended &&
                h.videoB.currentCall?.phase == VideoCallPhase.ended,
          );
          expect(h.videoA.currentCall?.outcome, VideoCallOutcome.failed);
          expect(h.videoA.currentCall?.error, 'Соединение потеряно');
          expect(h.videoB.currentCall?.outcome, VideoCallOutcome.ended);
          expect(peerA.closed, isTrue);
          expect(h.factoryA.latest!.disposeCount, 1);
          await _waitForHistory(h.videoA, 1);
          expect(
            (await h.videoA.loadHistory()).single.outcome,
            CallOutcome.failed,
          );
          h.videoA.dismissEndedCall();

          // Ошибка createPeer: шлюз создан, но должен быть освобождён.
          h.factoryA.failCreatePeer = true;
          final createFailed = await h.videoA.startCall(
            peerId: h.link.idB.deviceId,
            peerName: 'Phone',
          );
          expect(createFailed.phase, VideoCallPhase.ended);
          expect(createFailed.outcome, VideoCallOutcome.failed);
          expect(h.factoryA.latest!.disposed, isTrue);
          expect(h.factoryA.latest!.disposeCount, 1);
          await _waitForHistory(h.videoA, 2);
          h.videoA.dismissEndedCall();

          // Ошибка getUserMedia/startLocalMedia: пир и шлюз закрываются.
          h.factoryA.failCreatePeer = false;
          h.factoryA.failStartLocalMedia = true;
          final mediaFailed = await h.videoA.startCall(
            peerId: h.link.idB.deviceId,
            peerName: 'Phone',
          );
          expect(mediaFailed.phase, VideoCallPhase.ended);
          expect(mediaFailed.outcome, VideoCallOutcome.failed);
          expect(mediaFailed.error, contains('getUserMedia'));
          final failedGateway = h.factoryA.latest!;
          expect(failedGateway.peers.single.closed, isTrue);
          expect(failedGateway.disposed, isTrue);
          await _waitForHistory(h.videoA, 3);
          final history = await h.videoA.loadHistory();
          expect(history.length, 3);
          expect(
            history.every((entry) => entry.kind == CallKind.video),
            isTrue,
          );
          expect(
            history.every((entry) => entry.outcome == CallOutcome.failed),
            isTrue,
          );
        } finally {
          await h.dispose();
        }
      },
    );

    test('dispose сервиса останавливает треки и освобождает шлюз', () async {
      final h = await _createHarness();
      try {
        await h.startFromA();
        await h.acceptAndConnect();
        final peerA = h.factoryA.latest!.peers.single;
        final local = peerA.localStream! as _FakeMediaStream;
        expect(local.allTracksStopped, isFalse);
        await h.videoA.dispose();
        expect(peerA.closed, isTrue);
        expect(local.allTracksStopped, isTrue);
        expect(h.factoryA.latest!.disposeCount, 1);
        expect(h.notifyA.stopCount, greaterThanOrEqualTo(1));
        expect(h.videoA.currentCall, isNull);
        await h.videoA.dispose();
        expect(h.factoryA.latest!.disposeCount, 1);
        await expectLater(
          h.videoA.startCall(peerId: h.link.idB.deviceId, peerName: 'Phone'),
          throwsA(isA<VideoCallException>()),
        );
      } finally {
        await h.dispose();
      }
    });
  });

  group('Валидация signaling, лимиты и журнал видеозвонков', () {
    test('валидация callId/offer/ICE/answer и ошибок протокола', () async {
      final h = await _createHarness();
      try {
        await h.startFromA();
        final callIdA = h.videoA.currentCall!.callId;
        final callIdB = h.videoB.currentCall!.callId;
        final validOffer = <String, dynamic>{'type': 'offer', 'sdp': 'v=0\r\n'};

        expect(
          (await h.videoB.handleIncomingInvite(
            h.link.serverConn,
            <String, dynamic>{'callId': '   ', 'offer': validOffer},
          ))['error'],
          'invalid_call_id',
        );
        expect(
          (await h.videoB.handleIncomingInvite(
            h.link.serverConn,
            <String, dynamic>{
              'callId': 'x' * (VideoCallService.maxCallIdLength + 1),
              'offer': validOffer,
            },
          ))['error'],
          'invalid_call_id',
        );
        expect(
          (await h.videoB.handleIncomingInvite(
            h.link.serverConn,
            <String, dynamic>{
              'callId': 'second',
              'video': 'yes',
              'offer': validOffer,
            },
          ))['error'],
          'invalid_params',
        );
        expect(
          (await h.videoB.handleIncomingInvite(
            h.link.serverConn,
            <String, dynamic>{
              'callId': 'second',
              'relayOnly': 1,
              'offer': validOffer,
            },
          ))['error'],
          'invalid_params',
        );
        expect(
          (await h.videoB.handleIncomingInvite(
            h.link.serverConn,
            <String, dynamic>{
              'callId': 'second',
              'name': 'n' * (VideoCallService.maxPeerNameLength + 1),
              'offer': validOffer,
            },
          ))['error'],
          'invalid_params',
        );
        expect(
          (await h.videoB.handleIncomingInvite(
            h.link.serverConn,
            <String, dynamic>{'callId': 'second', 'offer': 'not-map'},
          ))['error'],
          'invalid_offer',
        );
        expect(
          (await h.videoB.handleIncomingInvite(
            h.link.serverConn,
            <String, dynamic>{
              'callId': 'second',
              'offer': <String, dynamic>{'type': 'answer', 'sdp': 'v=0'},
            },
          ))['error'],
          'invalid_offer',
        );
        expect(
          (await h.videoB.handleIncomingInvite(
            h.link.serverConn,
            <String, dynamic>{
              'callId': 'second',
              'offer': <String, dynamic>{
                'type': 'offer',
                'sdp': 'x' * (VideoCallService.maxSdpLength + 1),
              },
            },
          ))['error'],
          'offer_too_large',
        );

        expect(
          (await h.videoB.handleIncomingIce(
            h.link.serverConn,
            <String, dynamic>{
              'callId': callIdB,
              'candidate': <String, dynamic>{'candidate': ''},
            },
          ))['error'],
          'invalid_candidate',
        );
        expect(
          (await h.videoB.handleIncomingIce(h.link.serverConn, <
            String,
            dynamic
          >{
            'callId': callIdB,
            'candidate': <String, dynamic>{
              'candidate':
                  'candidate:1 ${'x' * VideoCallService.maxIceCandidateLength}',
            },
          }))['error'],
          'invalid_candidate',
        );
        expect(
          (await h.videoB.handleIncomingIce(
            h.link.serverConn,
            <String, dynamic>{
              'callId': callIdB,
              'candidate': <String, dynamic>{
                'candidate': 'candidate:1',
                'sdpMLineIndex': '0',
              },
            },
          ))['error'],
          'invalid_candidate',
        );
        expect(
          (await h.videoB.handleIncomingIce(
            h.link.serverConn,
            <String, dynamic>{
              'callId': callIdB,
              'candidate': <String, dynamic>{
                'candidate': 'candidate:1',
                'sdpMLineIndex': -1,
              },
            },
          ))['error'],
          'invalid_candidate',
        );
        expect(
          (await h.videoB.handleIncomingIce(
            h.link.serverConn,
            <String, dynamic>{
              'callId': 'other-call',
              'candidate': <String, dynamic>{'candidate': 'candidate:1'},
            },
          ))['error'],
          'no_call',
        );
        final okCandidate = await h.videoB.handleIncomingIce(
          h.link.serverConn,
          <String, dynamic>{
            'callId': callIdB,
            'candidate': <String, dynamic>{
              'candidate':
                  'candidate:1 1 udp 2122260223 10.0.0.5 50000 typ host',
              'sdpMid': '0',
              'sdpMLineIndex': 0,
            },
          },
        );
        expect(okCandidate['ok'], isTrue);
        expect(okCandidate['queued'], isTrue);

        expect(
          (await h.videoB.handleIncomingEnd(
            h.link.serverConn,
            <String, dynamic>{'callId': '  '},
          ))['error'],
          'invalid_call_id',
        );
        expect(
          (await h.videoB.handleIncomingEnd(
            h.link.serverConn,
            <String, dynamic>{'callId': 'unknown-call'},
          ))['error'],
          'no_call',
        );
        expect(
          (await h.videoB.handleIncomingAccept(
            h.link.serverConn,
            <String, dynamic>{'callId': callIdB, 'answer': validOffer},
          ))['error'],
          'no_call',
        );

        // Некорректный answer завершает исходящий звонок ошибкой.
        final invalidAccept = await h.videoA.handleIncomingAccept(
          h.link.clientConn,
          <String, dynamic>{
            'callId': callIdA,
            'answer': <String, dynamic>{'type': 'offer', 'sdp': 'v=0'},
          },
        );
        expect(invalidAccept['ok'], isFalse);
        expect(invalidAccept['error'], 'invalid_answer');
        expect(h.videoA.currentCall?.phase, VideoCallPhase.ended);
        expect(h.videoA.currentCall?.outcome, VideoCallOutcome.failed);

        // A завершился с invalid_answer и уведомил B; входящий звонок B
        // считается пропущенным (соединение ещё не было установлено).
        await _waitFor(
          () => h.videoB.currentCall?.phase == VideoCallPhase.ended,
        );
        expect(h.videoB.currentCall?.outcome, VideoCallOutcome.missed);
        await _waitForHistory(h.videoA, 1);
        await _waitForHistory(h.videoB, 1);
        expect(
          (await h.videoA.loadHistory()).single.outcome,
          CallOutcome.failed,
        );
        expect(
          (await h.videoB.loadHistory()).single.outcome,
          CallOutcome.missed,
        );
      } finally {
        await h.dispose();
      }
    });

    test('журнал: лимит 100, совместимость с голосовыми и битый KV', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final service = VideoCallService(
        db: db,
        gatewayFactory: (_) => _FakeWebRtcGateway(),
        permissionGate: _FakePermissionGate(),
        notificationPort: _FakeNotificationPort(),
        endedDisplay: const Duration(milliseconds: 20),
      );
      try {
        final now = DateTime.utc(2026, 1, 2, 10);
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
              kind: i.isEven ? CallKind.video : CallKind.audio,
            ),
          );
        }
        final history = await service.loadHistory();
        expect(history.length, VideoCallService.maxHistoryEntries);
        expect(history.first.id, 'entry-104');
        expect(history.first.kind, CallKind.video);
        expect(history.any((entry) => entry.id == 'entry-0'), isFalse);
        expect(history.any((entry) => entry.kind == CallKind.audio), isTrue);

        // Старая голосовая запись без поля kind читается как audio.
        final legacy = CallHistoryEntry.fromJson(<String, dynamic>{
          'id': 'legacy-audio',
          'callId': 'legacy-call',
          'peerId': 'peer-1',
          'peerName': 'PC',
          'incoming': false,
          'outcome': 'ended',
          'startedAt': now.millisecondsSinceEpoch,
          'endedAt': now.millisecondsSinceEpoch,
          'durationMs': 5000,
        });
        expect(legacy.kind, CallKind.audio);
        expect(legacy.toJson().containsKey('kind'), isFalse);
        final videoJson = CallHistoryEntry(
          id: 'video-1',
          callId: 'video-call',
          peerId: 'peer-1',
          peerName: 'Phone',
          incoming: true,
          outcome: CallOutcome.answered,
          startedAt: now,
          endedAt: now,
          durationMs: 1000,
          kind: CallKind.video,
        ).toJson();
        expect(videoJson['kind'], 'video');
        await db.setKv(
          KvKeys.callHistory,
          jsonEncode(<Map<String, dynamic>>[videoJson, legacy.toJson()]),
        );
        final mixed = await service.loadHistory();
        expect(mixed.length, 2);
        expect(mixed[0].kind, CallKind.video);
        expect(mixed[1].kind, CallKind.audio);

        await db.setKv(KvKeys.callHistory, '{not json');
        expect(await service.loadHistory(), isEmpty);
        await service.clearHistory();
        expect(await service.loadHistory(), isEmpty);

        await service.dispose();
        await service.dispose();
        expect(service.currentCall, isNull);
        await expectLater(
          service.startCall(peerId: 'peer-1', peerName: 'Phone'),
          throwsA(isA<VideoCallException>()),
        );
      } finally {
        await db.close();
      }
    });
  });

  group('UI видеозвонка (VideoCallOverlay)', () {
    testWidgets('входящий вызов: принять/отклонить', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final service = _UiFakeService(db);
      addTearDown(() async {
        await service.dispose();
        await db.close();
      });
      tester.view.physicalSize = const Size(400, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final now = DateTime.utc(2026, 1, 3, 9);
      service.push(
        VideoCallSession(
          callId: 'incoming-ui',
          peerId: 'peer-1',
          peerName: 'Phone',
          incoming: true,
          phase: VideoCallPhase.incomingRinging,
          startedAt: now,
          video: true,
        ),
      );
      await tester.pumpWidget(_uiApp(service));
      await tester.pump();
      expect(find.text('Входящий звонок'), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('video-reject')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('video-accept')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey<String>('video-reject')));
      await tester.pump();
      expect(service.calls, contains('reject'));
      await tester.tap(find.byKey(const ValueKey<String>('video-accept')));
      await tester.pump();
      expect(service.calls, contains('accept'));
      expect(tester.takeException(), isNull);
    });

    testWidgets('активный звонок на 320dp: кнопки, таймер, PiP', (
      tester,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      final service = _UiFakeService(db);
      addTearDown(() async {
        await service.dispose();
        await db.close();
      });
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      service.fakeLocalStream = _FakeMediaStream('local', video: true);
      service.fakeRemoteStream = _FakeMediaStream('remote', video: true);
      final now = DateTime.utc(2026, 1, 3, 9);
      final active = VideoCallSession(
        callId: 'active-ui',
        peerId: 'peer-1',
        peerName: 'Phone',
        incoming: false,
        phase: VideoCallPhase.active,
        startedAt: now,
        connectedAt: now.subtract(const Duration(seconds: 65)),
        route: VideoCallRoute.cloud,
        video: true,
      );
      service.push(active);
      await tester.pumpWidget(_uiApp(service));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      expect(tester.takeException(), isNull);
      expect(find.text('Разговор'), findsOneWidget);
      expect(find.text('TURN'), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('video-call-timer')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('video-local-surface')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('video-remote-surface')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('fake-video-view')),
        findsNWidgets(2),
      );

      await tester.tap(find.byKey(const ValueKey<String>('video-mute')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey<String>('video-camera')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey<String>('video-speaker')));
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey<String>('video-switch-camera')),
      );
      await tester.pump();
      expect(
        service.calls,
        containsAll(<String>['mute', 'camera:false', 'speaker:true', 'switch']),
      );

      await tester.tap(find.byKey(const ValueKey<String>('video-minimize')));
      await tester.pump();
      expect(
        find.byKey(const ValueKey<String>('video-call-pip')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey<String>('video-mute')), findsNothing);
      expect(
        find.byKey(const ValueKey<String>('video-pip-timer')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey<String>('video-pip-end')));
      await tester.pump();
      expect(service.calls, contains('end'));
      await tester.tap(find.byKey(const ValueKey<String>('video-restore')));
      await tester.pump();
      expect(service.calls.where((call) => call == 'minimize').length, 2);
      expect(
        find.byKey(const ValueKey<String>('video-call-pip')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('завершённый звонок: ошибка разрешений и настройки', (
      tester,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      final service = _UiFakeService(db);
      addTearDown(() async {
        await service.dispose();
        await db.close();
      });
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final now = DateTime.utc(2026, 1, 3, 9);
      service.push(
        VideoCallSession(
          callId: 'ended-ui',
          peerId: 'peer-1',
          peerName: 'Phone',
          incoming: false,
          phase: VideoCallPhase.ended,
          startedAt: now,
          connectedAt: now,
          endedAt: now.add(const Duration(seconds: 42)),
          error: 'Нужен доступ к камере и микрофону',
          outcome: VideoCallOutcome.failed,
          permissionDenied: true,
          video: true,
        ),
      );
      await tester.pumpWidget(_uiApp(service));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('Нужен доступ к камере и микрофону'), findsOneWidget);
      expect(find.text('Не удалось позвонить'), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('video-settings')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey<String>('video-settings')));
      await tester.pump();
      expect(service.calls, contains('settings'));
      await tester.tap(find.byKey(const ValueKey<String>('video-close')));
      await tester.pump();
      expect(service.calls, contains('dismiss'));
      expect(tester.takeException(), isNull);
    });

    testWidgets('журнал звонков: видеозаписи, голосовые, очистка', (
      tester,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      final service = _UiFakeService(db);
      addTearDown(() async {
        await service.dispose();
        await db.close();
      });
      final now = DateTime.utc(2026, 1, 3, 9);
      service.historyEntries.addAll(<CallHistoryEntry>[
        CallHistoryEntry(
          id: 'h-video',
          callId: 'c-video',
          peerId: 'peer-1',
          peerName: 'VideoPhone',
          incoming: false,
          outcome: CallOutcome.ended,
          startedAt: now,
          connectedAt: now,
          endedAt: now.add(const Duration(seconds: 14)),
          durationMs: 14000,
          kind: CallKind.video,
        ),
        CallHistoryEntry(
          id: 'h-audio',
          callId: 'c-audio',
          peerId: 'peer-2',
          peerName: 'AudioPC',
          incoming: true,
          outcome: CallOutcome.missed,
          startedAt: now,
          endedAt: now,
          durationMs: 0,
          kind: CallKind.audio,
        ),
      ]);
      service.push(
        VideoCallSession(
          callId: 'history-ui',
          peerId: 'peer-1',
          peerName: 'Phone',
          incoming: false,
          phase: VideoCallPhase.active,
          startedAt: now,
          connectedAt: now,
          video: true,
        ),
      );
      await tester.pumpWidget(_uiApp(service));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey<String>('video-history')));
      await tester.pumpAndSettle();
      expect(find.text('Журнал звонков'), findsWidgets);
      expect(find.text('VideoPhone'), findsOneWidget);
      expect(find.text('AudioPC'), findsOneWidget);
      expect(find.text('Завершён'), findsOneWidget);
      expect(find.text('Пропущен'), findsOneWidget);
      await tester.tap(find.text('Очистить журнал'));
      await tester.pumpAndSettle();
      expect(find.text('Очистить журнал звонков?'), findsOneWidget);
      await tester.tap(find.text('Очистить'));
      await tester.pumpAndSettle();
      expect(service.calls, contains('clearHistory'));
      expect(find.text('Звонков пока нет'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}

Widget _uiApp(VideoCallService service) {
  return MaterialApp(
    locale: const Locale('ru'),
    supportedLocales: const <Locale>[
      Locale('ru'),
      Locale('en'),
      Locale('de'),
      Locale('es'),
    ],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    home: VideoCallOverlay(
      service: service,
      child: const Scaffold(body: Center(child: Text('app'))),
    ),
  );
}

class _UiFakeService extends VideoCallService {
  _UiFakeService(AppDatabase db)
    : super(
        db: db,
        gatewayFactory: (_) => _FakeWebRtcGateway(),
        permissionGate: _FakePermissionGate(),
        notificationPort: _FakeNotificationPort(),
      );

  final StreamController<VideoCallSession?> _controller =
      StreamController<VideoCallSession?>.broadcast();
  VideoCallSession? _session;
  final List<String> calls = <String>[];
  final List<CallHistoryEntry> historyEntries = <CallHistoryEntry>[];
  WebRtcMediaStream? fakeLocalStream;
  WebRtcMediaStream? fakeRemoteStream;

  @override
  Stream<VideoCallSession?> get stateStream => _controller.stream;

  @override
  VideoCallSession? get currentCall => _session;

  @override
  WebRtcMediaStream? get localStream => fakeLocalStream;

  @override
  WebRtcMediaStream? get remoteStream => fakeRemoteStream;

  @override
  WebRtcVideoSink? createVideoSink() => _FakeVideoSink();

  void push(VideoCallSession? session) {
    _session = session;
    _controller.add(session);
  }

  @override
  Future<void> acceptCall() async {
    calls.add('accept');
  }

  @override
  Future<void> rejectCall() async {
    calls.add('reject');
  }

  @override
  Future<void> endCall() async {
    calls.add('end');
  }

  @override
  Future<void> toggleMute() async {
    calls.add('mute');
  }

  @override
  Future<void> setCameraEnabled(bool enabled) async {
    calls.add('camera:$enabled');
  }

  @override
  Future<bool> switchCamera() async {
    calls.add('switch');
    return true;
  }

  @override
  Future<void> setSpeaker(bool enabled) async {
    calls.add('speaker:$enabled');
  }

  @override
  void toggleMinimize() {
    calls.add('minimize');
    final current = _session;
    if (current != null) {
      _session = current.copyWith(minimized: !current.minimized);
      _controller.add(_session);
    }
  }

  @override
  void dismissEndedCall() {
    calls.add('dismiss');
  }

  @override
  Future<void> openPermissionSettings() async {
    calls.add('settings');
  }

  @override
  Future<List<CallHistoryEntry>> loadHistory() async {
    return List<CallHistoryEntry>.of(historyEntries);
  }

  @override
  Future<void> clearHistory() async {
    calls.add('clearHistory');
    historyEntries.clear();
  }

  @override
  Future<void> dispose() async {
    if (!_controller.isClosed) {
      await _controller.close();
    }
    await super.dispose();
  }
}
