import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show SizedBox, Widget;
import 'package:flutter_webrtc/flutter_webrtc.dart' show RTCVideoView;
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/network/transport/secure_connection.dart';
import 'package:lan_sync/sync/background/android_background_service.dart';
import 'package:lan_sync/sync/chat/video_call_service.dart';
import 'package:lan_sync/sync/chat/voice_call_service.dart'
    show CallHistoryEntry, CallKind, CallOutcome;
import 'package:lan_sync/sync/chat/webrtc_gateway.dart';

const List<WebRtcIceServer> _testIceServers = <WebRtcIceServer>[
  WebRtcIceServer(urls: <String>['stun:stun.example.test:3478']),
  WebRtcIceServer(
    urls: <String>['turn:turn.example.test:3478'],
    username: 'user',
    credential: 'secret',
  ),
];

const StandardMethodCodec _methodCodec = StandardMethodCodec();

Map<String, dynamic> _trackMap(String id, String kind, {bool enabled = true}) {
  return <String, dynamic>{
    'id': id,
    'label': kind,
    'kind': kind,
    'enabled': enabled,
    'settings': <String, dynamic>{},
  };
}

Map<String, dynamic> _rtpParametersMap() {
  return <String, dynamic>{
    'encodings': <dynamic>[],
    'headerExtensions': <dynamic>[],
    'codecs': <dynamic>[],
    'rtcp': <String, dynamic>{'cname': 'cname', 'reducedSize': true},
  };
}

Map<String, dynamic> _onTrackEvent({
  required List<Map<String, dynamic>> streams,
  required String trackId,
  String kind = 'video',
}) {
  final track = _trackMap(trackId, kind);
  return <String, dynamic>{
    'event': 'onTrack',
    'streams': streams,
    'receiver': <String, dynamic>{
      'receiverId': 'receiver-$trackId',
      'track': track,
      'rtpParameters': _rtpParametersMap(),
    },
    'track': track,
    'transceiver': null,
  };
}

/// Мок платформенных каналов `flutter_webrtc` и `lan_sync/native`.
class _FakeWebRtcPlatform {
  final TestDefaultBinaryMessenger _messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  static const MethodChannel _webrtcChannel = MethodChannel(
    'FlutterWebRTC.Method',
  );
  static const MethodChannel _nativeChannel = MethodChannel('lan_sync/native');

  final List<String> _eventChannels = <String>[];
  final List<MethodCall> methodCalls = <MethodCall>[];
  final List<Map<String, dynamic>> trackEnableCalls = <Map<String, dynamic>>[];
  final List<Map<String, dynamic>> setSrcObjectCalls = <Map<String, dynamic>>[];
  final List<String> disposedTracks = <String>[];
  final List<String> disposedStreams = <String>[];
  final List<dynamic> disposedRenderers = <dynamic>[];
  final List<String> nativeCalls = <String>[];

  Map<String, dynamic>? lastPeerConfiguration;
  Map<String, dynamic>? lastPeerConstraints;
  Map<String, dynamic>? lastGetUserMediaConstraints;
  Map<String, dynamic>? lastSetLocalDescription;
  Map<String, dynamic>? lastSetRemoteDescription;
  Map<String, dynamic>? lastAddCandidate;
  Map<String, dynamic>? lastOfferConstraints;
  Map<String, dynamic>? lastAnswerConstraints;
  String? lastTrackIdSetEnabled;

  int _peerSeq = 0;
  int _textureSeq = 100;
  int _streamSeq = 0;
  String? lastPeerId;
  int getUserMediaCalls = 0;
  int addTrackCalls = 0;
  int createOfferCalls = 0;
  int createAnswerCalls = 0;
  int setLocalDescriptionCalls = 0;
  int setRemoteDescriptionCalls = 0;
  int addCandidateCalls = 0;
  int restartIceCalls = 0;
  int peerDisposeCalls = 0;
  int peerCloseCalls = 0;
  int createRendererCalls = 0;
  int switchCameraCalls = 0;
  int speakerCalls = 0;
  int createLocalMediaStreamCalls = 0;

  bool failGetUserMedia = false;
  Completer<void>? getUserMediaGate;
  bool failAddTrack = false;
  bool failTrackDispose = false;
  bool failStreamDispose = false;
  bool failOffer = false;
  bool failAnswer = false;
  bool failSetLocalDescription = false;
  bool failSetRemoteDescription = false;
  bool failAddCandidate = false;
  bool failRestartIce = false;
  bool failPeerDispose = false;
  bool failPeerClose = false;
  bool failCreateRenderer = false;
  Completer<void>? rendererGate;
  bool failRendererDispose = false;
  bool failSwitchCamera = false;
  bool? switchCameraResult = true;
  bool failEnableSpeakerphone = false;
  bool failCreateLocalMediaStream = false;
  bool nullCreateLocalMediaStream = false;
  bool throwNativeSpeaker = false;
  Map<String, dynamic>? offerResponse;
  Map<String, dynamic>? answerResponse;
  Map<String, dynamic>? createRendererResponse;

  void install() {
    _messenger.setMockMethodCallHandler(_webrtcChannel, _handleMethodCall);
    _messenger.setMockMethodCallHandler(_nativeChannel, (call) async {
      nativeCalls.add(call.method);
      if (call.method == 'callSetSpeaker') {
        if (throwNativeSpeaker) {
          throw PlatformException(code: 'speaker');
        }
        return true;
      }
      return null;
    });
    _registerEventChannel('FlutterWebRTC.Event');
  }

  void uninstall() {
    _messenger.setMockMethodCallHandler(_webrtcChannel, null);
    _messenger.setMockMethodCallHandler(_nativeChannel, null);
    for (final name in _eventChannels) {
      _messenger.setMockMethodCallHandler(MethodChannel(name), null);
    }
    _eventChannels.clear();
  }

  void _registerEventChannel(String name) {
    if (_eventChannels.contains(name)) {
      return;
    }
    _eventChannels.add(name);
    _messenger.setMockMethodCallHandler(
      MethodChannel(name),
      (call) async => null,
    );
  }

  Future<void> emitPeerEvent(
    String peerConnectionId,
    Map<String, dynamic> event,
  ) async {
    await _messenger.handlePlatformMessage(
      'FlutterWebRTC/peerConnectionEvent$peerConnectionId',
      _methodCodec.encodeSuccessEnvelope(event),
      (_) {},
    );
    await Future<void>.delayed(Duration.zero);
  }

  Future<void> emitLastPeerEvent(Map<String, dynamic> event) {
    final id = lastPeerId;
    if (id == null) {
      throw StateError('Нет созданного peer connection');
    }
    return emitPeerEvent(id, event);
  }

  Future<dynamic> _handleMethodCall(MethodCall call) async {
    methodCalls.add(call);
    final rawArgs = call.arguments;
    final args = rawArgs is Map
        ? Map<String, dynamic>.from(rawArgs)
        : <String, dynamic>{};

    switch (call.method) {
      case 'initialize':
        return null;
      case 'createPeerConnection':
        lastPeerConfiguration = args['configuration'] is Map
            ? Map<String, dynamic>.from(args['configuration'] as Map)
            : null;
        lastPeerConstraints = args['constraints'] is Map
            ? Map<String, dynamic>.from(args['constraints'] as Map)
            : null;
        final id = 'pc-${++_peerSeq}';
        lastPeerId = id;
        _registerEventChannel('FlutterWebRTC/peerConnectionEvent$id');
        return <String, dynamic>{'peerConnectionId': id};
      case 'getUserMedia':
        getUserMediaCalls++;
        lastGetUserMediaConstraints = args['constraints'] is Map
            ? Map<String, dynamic>.from(args['constraints'] as Map)
            : null;
        final gate = getUserMediaGate;
        if (gate != null) {
          await gate.future;
          getUserMediaGate = null;
        }
        if (failGetUserMedia) {
          throw PlatformException(code: 'gum', message: 'denied');
        }
        final streamId = 'local-stream-${++_streamSeq}';
        final constraints = lastGetUserMediaConstraints ?? <String, dynamic>{};
        final wantVideo = constraints['video'] != false;
        return <String, dynamic>{
          'streamId': streamId,
          'audioTracks': <Map<String, dynamic>>[
            _trackMap('$streamId-audio', 'audio'),
          ],
          'videoTracks': <Map<String, dynamic>>[
            if (wantVideo) _trackMap('$streamId-video', 'video'),
          ],
        };
      case 'addTrack':
        addTrackCalls++;
        if (failAddTrack) {
          throw PlatformException(code: 'addTrack');
        }
        return <String, dynamic>{
          'senderId': 'sender-${args['trackId']}',
          'track': <String, dynamic>{},
          'rtpParameters': _rtpParametersMap(),
          'ownsTrack': false,
        };
      case 'mediaStreamTrackSetEnable':
        trackEnableCalls.add(args);
        lastTrackIdSetEnabled = args['trackId'] as String?;
        return null;
      case 'mediaStreamTrackSwitchCamera':
        switchCameraCalls++;
        if (failSwitchCamera) {
          throw PlatformException(code: 'switchCamera');
        }
        return switchCameraResult;
      case 'trackDispose':
        final trackId = '${args['trackId']}';
        disposedTracks.add(trackId);
        if (failTrackDispose) {
          throw PlatformException(code: 'trackDispose');
        }
        return null;
      case 'streamDispose':
        final streamId = '${args['streamId']}';
        disposedStreams.add(streamId);
        if (failStreamDispose) {
          throw PlatformException(code: 'streamDispose');
        }
        return null;
      case 'createOffer':
        createOfferCalls++;
        lastOfferConstraints = args['constraints'] is Map
            ? Map<String, dynamic>.from(args['constraints'] as Map)
            : null;
        if (failOffer) {
          throw PlatformException(code: 'createOffer');
        }
        return offerResponse ??
            <String, dynamic>{'sdp': 'v=0 offer', 'type': 'offer'};
      case 'createAnswer':
        createAnswerCalls++;
        lastAnswerConstraints = args['constraints'] is Map
            ? Map<String, dynamic>.from(args['constraints'] as Map)
            : null;
        if (failAnswer) {
          throw PlatformException(code: 'createAnswer');
        }
        return answerResponse ??
            <String, dynamic>{'sdp': 'v=0 answer', 'type': 'answer'};
      case 'setLocalDescription':
        setLocalDescriptionCalls++;
        lastSetLocalDescription = args['description'] is Map
            ? Map<String, dynamic>.from(args['description'] as Map)
            : null;
        if (failSetLocalDescription) {
          throw PlatformException(code: 'setLocalDescription');
        }
        return null;
      case 'setRemoteDescription':
        setRemoteDescriptionCalls++;
        lastSetRemoteDescription = args['description'] is Map
            ? Map<String, dynamic>.from(args['description'] as Map)
            : null;
        if (failSetRemoteDescription) {
          throw PlatformException(code: 'setRemoteDescription');
        }
        return null;
      case 'addCandidate':
        addCandidateCalls++;
        lastAddCandidate = args['candidate'] is Map
            ? Map<String, dynamic>.from(args['candidate'] as Map)
            : null;
        if (failAddCandidate) {
          throw PlatformException(code: 'addCandidate');
        }
        return null;
      case 'restartIce':
        restartIceCalls++;
        if (failRestartIce) {
          throw PlatformException(code: 'restartIce');
        }
        return null;
      case 'peerConnectionDispose':
        peerDisposeCalls++;
        if (failPeerDispose) {
          throw PlatformException(code: 'peerDispose');
        }
        return null;
      case 'peerConnectionClose':
        peerCloseCalls++;
        if (failPeerClose) {
          throw PlatformException(code: 'peerClose');
        }
        return null;
      case 'createVideoRenderer':
        createRendererCalls++;
        if (failCreateRenderer) {
          throw PlatformException(code: 'createRenderer');
        }
        final gate = rendererGate;
        if (gate != null) {
          await gate.future;
          rendererGate = null;
        }
        final response =
            createRendererResponse ??
            <String, dynamic>{'textureId': ++_textureSeq};
        _registerEventChannel('FlutterWebRTC/Texture${response['textureId']}');
        return response;
      case 'videoRendererSetSrcObject':
        setSrcObjectCalls.add(args);
        return null;
      case 'videoRendererDispose':
        disposedRenderers.add(args['textureId']);
        if (failRendererDispose) {
          throw PlatformException(code: 'rendererDispose');
        }
        return null;
      case 'createLocalMediaStream':
        createLocalMediaStreamCalls++;
        if (failCreateLocalMediaStream) {
          throw PlatformException(code: 'createLocalMediaStream');
        }
        if (nullCreateLocalMediaStream) {
          return null;
        }
        return <String, dynamic>{'streamId': 'remote-stream-${++_streamSeq}'};
      case 'enableSpeakerphone':
        speakerCalls++;
        if (failEnableSpeakerphone) {
          throw PlatformException(code: 'speakerphone');
        }
        return null;
      default:
        return null;
    }
  }
}

class _ServiceClock {
  _ServiceClock(this.value);

  DateTime value;

  DateTime call() => value;

  void advance(Duration duration) {
    value = value.add(duration);
  }
}

class _ServiceMediaTrack implements WebRtcMediaTrack {
  _ServiceMediaTrack(this.id, this.kind);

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

class _ServiceMediaStream implements WebRtcMediaStream {
  _ServiceMediaStream(this.id, {bool video = true}) {
    _tracks.add(_ServiceMediaTrack('$id-audio', 'audio'));
    if (video) {
      _tracks.add(_ServiceMediaTrack('$id-video', 'video'));
    }
  }

  @override
  final String id;

  final List<_ServiceMediaTrack> _tracks = <_ServiceMediaTrack>[];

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
}

class _ServiceVideoSink implements WebRtcVideoSink {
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
    return const SizedBox.expand();
  }

  @override
  Future<void> dispose() async {
    disposed = true;
  }
}

class _ServicePeer extends WebRtcPeer {
  @override
  WebRtcMediaStream? localStream;

  @override
  WebRtcMediaStream? remoteStream;

  bool failStartLocalMedia = false;
  bool startLocalMediaRawError = false;
  bool failCreateOffer = false;
  bool failCreateAnswer = false;
  bool failSetLocalDescription = false;
  bool failSetRemoteDescription = false;
  bool failAddIceCandidate = false;
  bool failRestartIce = false;
  bool failSetMuted = false;
  bool failSetCameraEnabled = false;
  bool failSwitchCamera = false;
  bool failSetSpeaker = false;
  bool switchCameraResult = true;
  String? createOfferSdp;
  String? createAnswerSdp;
  Completer<void>? startLocalMediaGate;
  Completer<void>? createOfferGate;
  Completer<void>? setRemoteDescriptionGate;
  Completer<void>? setLocalDescriptionGate;
  bool startLocalMediaStarted = false;
  bool createOfferStarted = false;
  bool setRemoteDescriptionStarted = false;
  bool setLocalDescriptionStarted = false;
  int closeCount = 0;
  bool closed = false;
  bool failClose = false;
  int restartIceCount = 0;
  int switchCameraCount = 0;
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
    startLocalMediaStarted = true;
    final gate = startLocalMediaGate;
    if (gate != null) {
      await gate.future;
      startLocalMediaGate = null;
    }
    if (failStartLocalMedia) {
      throw const WebRtcException('getUserMedia failed');
    }
    if (startLocalMediaRawError) {
      throw StateError('raw media error');
    }
    if (closed) {
      throw const WebRtcException('Соединение закрыто');
    }
    localStream = _ServiceMediaStream('local', video: video);
  }

  @override
  Future<WebRtcSessionDescription> createOffer() async {
    createOfferStarted = true;
    final gate = createOfferGate;
    if (gate != null) {
      await gate.future;
      createOfferGate = null;
    }
    if (failCreateOffer) {
      throw const WebRtcException('createOffer failed');
    }
    return WebRtcSessionDescription(
      type: 'offer',
      sdp: createOfferSdp ?? 'v=0 offer',
    );
  }

  @override
  Future<WebRtcSessionDescription> createAnswer() async {
    if (failCreateAnswer) {
      throw const WebRtcException('createAnswer failed');
    }
    return WebRtcSessionDescription(
      type: 'answer',
      sdp: createAnswerSdp ?? 'v=0 answer',
    );
  }

  @override
  Future<void> setLocalDescription(WebRtcSessionDescription description) async {
    setLocalDescriptionStarted = true;
    final gate = setLocalDescriptionGate;
    if (gate != null) {
      await gate.future;
      setLocalDescriptionGate = null;
    }
    if (failSetLocalDescription) {
      throw const WebRtcException('setLocalDescription failed');
    }
    localDescriptions.add(description);
  }

  @override
  Future<void> setRemoteDescription(
    WebRtcSessionDescription description,
  ) async {
    setRemoteDescriptionStarted = true;
    final gate = setRemoteDescriptionGate;
    if (gate != null) {
      await gate.future;
      setRemoteDescriptionGate = null;
    }
    if (failSetRemoteDescription) {
      throw const WebRtcException('setRemoteDescription failed');
    }
    remoteDescriptions.add(description);
  }

  @override
  Future<void> addIceCandidate(WebRtcIceCandidate candidate) async {
    if (failAddIceCandidate) {
      throw const WebRtcException('addIceCandidate failed');
    }
    addedIceCandidates.add(candidate);
  }

  @override
  Future<void> restartIce() async {
    if (failRestartIce) {
      throw const WebRtcException('restartIce failed');
    }
    restartIceCount++;
  }

  @override
  Future<void> setMuted(bool muted) async {
    if (failSetMuted) {
      throw const WebRtcException('setMuted failed');
    }
    mutedValues.add(muted);
  }

  @override
  Future<void> setCameraEnabled(bool enabled) async {
    if (failSetCameraEnabled) {
      throw const WebRtcException('setCameraEnabled failed');
    }
    cameraEnabledValues.add(enabled);
  }

  @override
  Future<bool> switchCamera() async {
    switchCameraCount++;
    if (failSwitchCamera) {
      throw const WebRtcException('switchCamera failed');
    }
    return switchCameraResult;
  }

  @override
  Future<void> setSpeaker(bool enabled) async {
    if (failSetSpeaker) {
      throw const WebRtcException('setSpeaker failed');
    }
    speakerValues.add(enabled);
  }

  @override
  Future<void> close() async {
    closeCount++;
    closed = true;
    if (failClose) {
      throw StateError('close failed');
    }
  }

  void emitIce(WebRtcIceCandidate candidate) {
    onIceCandidate?.call(candidate);
  }

  void emitConnection(WebRtcConnectionState state) {
    onConnectionState?.call(state);
  }

  void emitRemoteStream({bool video = true}) {
    final stream = _ServiceMediaStream('remote', video: video);
    remoteStream = stream;
    onTrack?.call(stream);
  }
}

class _ServiceGateway implements WebRtcGateway {
  final List<WebRtcConfiguration> configs = <WebRtcConfiguration>[];
  final List<_ServicePeer> peers = <_ServicePeer>[];
  final List<_ServiceVideoSink> sinks = <_ServiceVideoSink>[];
  void Function(_ServicePeer peer)? peerConfigurator;
  Completer<void>? createPeerGate;
  bool failCreatePeer = false;
  bool failCreatePeerRaw = false;
  bool disposed = false;
  int disposeCount = 0;

  @override
  Future<WebRtcPeer> createPeer(WebRtcConfiguration configuration) async {
    configs.add(configuration);
    final gate = createPeerGate;
    if (gate != null) {
      await gate.future;
      createPeerGate = null;
    }
    if (failCreatePeer) {
      throw const WebRtcException('createPeer failed');
    }
    if (failCreatePeerRaw) {
      throw StateError('createPeer raw failed');
    }
    final peer = _ServicePeer();
    peerConfigurator?.call(peer);
    peers.add(peer);
    return peer;
  }

  @override
  WebRtcVideoSink createVideoSink() {
    final sink = _ServiceVideoSink();
    sinks.add(sink);
    return sink;
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    disposeCount++;
  }
}

class _ServiceGatewayFactory {
  final List<_ServiceGateway> gateways = <_ServiceGateway>[];
  void Function(_ServiceGateway gateway)? configure;

  WebRtcGateway create(WebRtcConfiguration configuration) {
    final gateway = _ServiceGateway();
    configure?.call(gateway);
    gateways.add(gateway);
    return gateway;
  }

  _ServiceGateway get latest => gateways.last;
}

class _ServicePermissionGate implements CallPermissionGate {
  CallPermissionResult result = const CallPermissionResult(
    cameraGranted: true,
    microphoneGranted: true,
  );
  int requests = 0;
  int openSettingsCalls = 0;
  bool cameraRequested = false;
  bool microphoneRequested = false;
  bool throwOnRequest = false;
  Completer<void>? gate;
  String rationaleText = 'Нужен доступ к камере и микрофону';

  @override
  Future<CallPermissionResult> request({
    required bool camera,
    required bool microphone,
  }) async {
    requests++;
    cameraRequested = camera;
    microphoneRequested = microphone;
    final pending = gate;
    if (pending != null) {
      await pending.future;
      gate = null;
    }
    if (throwOnRequest) {
      throw StateError('permission request failed');
    }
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
    openSettingsCalls++;
  }

  @override
  String rationale({required bool camera, required bool microphone}) {
    return rationaleText;
  }
}

class _ServiceNotificationPort implements CallNotificationPort {
  final List<String> incoming = <String>[];
  final List<String> ongoing = <String>[];
  int stopCount = 0;
  bool throwOnShow = false;
  bool throwOnStop = false;

  @override
  Future<void> showIncoming({
    required String callId,
    required String peerName,
    required bool video,
  }) async {
    if (throwOnShow) {
      throw StateError('showIncoming failed');
    }
    incoming.add(callId);
  }

  @override
  Future<void> showOngoing({
    required String callId,
    required String peerName,
    required bool video,
  }) async {
    if (throwOnShow) {
      throw StateError('showOngoing failed');
    }
    ongoing.add(callId);
  }

  @override
  Future<void> stop() async {
    stopCount++;
    if (throwOnStop) {
      throw StateError('stop failed');
    }
  }
}

class _FakeBackgroundService extends AndroidBackgroundService {
  bool running = false;
  bool throwOnUpdate = false;
  final List<(String, String)> updates = <(String, String)>[];

  @override
  bool get isRunning => running;

  @override
  Future<void> updateNotification({
    required String title,
    required String text,
  }) async {
    if (throwOnUpdate) {
      throw StateError('update failed');
    }
    updates.add((title, text));
  }
}

class _FakeForegroundPort implements CallForegroundPort {
  final List<(String, String)> starts = <(String, String)>[];
  int stopCount = 0;
  bool throwOnStart = false;
  bool throwOnStop = false;

  @override
  Future<void> start({required String title, required String body}) async {
    if (throwOnStart) {
      throw StateError('start failed');
    }
    starts.add((title, body));
  }

  @override
  Future<void> stop() async {
    stopCount++;
    if (throwOnStop) {
      throw StateError('stop failed');
    }
  }
}

class _RpcCall {
  _RpcCall(this.method, this.params, this.timeout);

  final String method;
  final Map<String, dynamic> params;
  final Duration? timeout;
}

class _FakeConnection implements SecureConnection {
  _FakeConnection({
    this.remoteId = 'peer-1',
    this.closed = false,
    this.handshakeComplete = true,
  });

  String? remoteId;
  bool closed;
  bool handshakeComplete;
  SecurePeerInfo? peerInfo;
  bool throwOnNotifications = false;

  Future<Map<String, dynamic>> Function(
    String method,
    Map<String, dynamic> params,
  )?
  requestHandler;

  final List<_RpcCall> calls = <_RpcCall>[];
  final Map<String, MethodHandler> handlers = <String, MethodHandler>{};
  final StreamController<Map<String, dynamic>> _notifications =
      StreamController<Map<String, dynamic>>.broadcast();
  bool _notificationsClosed = false;

  @override
  bool get isClosed => closed;

  @override
  bool get isHandshakeComplete => handshakeComplete;

  @override
  String? get remoteDeviceId => remoteId;

  @override
  SecurePeerInfo? get peer => peerInfo;

  @override
  Stream<Map<String, dynamic>> get notifications {
    if (throwOnNotifications) {
      throw StateError('notifications unavailable');
    }
    return _notifications.stream;
  }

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
    calls.add(_RpcCall(method, Map<String, dynamic>.of(params), timeout));
    final custom = requestHandler;
    if (custom != null) {
      return custom(method, Map<String, dynamic>.of(params));
    }
    switch (method) {
      case VideoCallService.methodIce:
        if (params['restart'] == true) {
          return <String, dynamic>{
            'ok': true,
            'answer': <String, dynamic>{'type': 'answer', 'sdp': 'v=0 answer'},
          };
        }
        return <String, dynamic>{'ok': true};
      default:
        return <String, dynamic>{'ok': true};
    }
  }

  @override
  Future<void> close({String? reason}) async {
    closed = true;
    await closeNotifications();
  }

  void pushNotificationEvent(String event, Map<String, dynamic> data) {
    if (!_notifications.isClosed) {
      _notifications.add(<String, dynamic>{
        'event': event,
        'data': Map<String, dynamic>.of(data),
      });
    }
  }

  void pushError(Object error) {
    if (!_notifications.isClosed) {
      _notifications.addError(error);
    }
  }

  Future<void> closeNotifications() async {
    if (_notificationsClosed) {
      return;
    }
    _notificationsClosed = true;
    await _notifications.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    throw UnimplementedError('${invocation.memberName}');
  }
}

class _CallHarness {
  _CallHarness({
    required this.db,
    required this.service,
    required this.connection,
    required this.gatewayFactory,
    required this.permissions,
    required this.notifications,
    required this.logs,
    required this.clock,
  });

  final AppDatabase db;
  final VideoCallService service;
  final _FakeConnection connection;
  final _ServiceGatewayFactory gatewayFactory;
  final _ServicePermissionGate permissions;
  final _ServiceNotificationPort notifications;
  final List<String> logs;
  final _ServiceClock clock;
  bool _disposed = false;

  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    try {
      await service.dispose();
    } catch (_) {}
    try {
      await connection.closeNotifications();
    } catch (_) {}
    try {
      await db.close();
    } catch (_) {}
  }
}

Future<_CallHarness> _createHarness({
  Duration ringTimeout = const Duration(seconds: 30),
  Duration connectTimeout = const Duration(seconds: 25),
  Duration endedDisplay = const Duration(seconds: 30),
  _FakeConnection? connection,
  Future<SecureConnection?> Function(String peerId)? resolver,
  Future<SecureConnection?> Function()? activeProvider,
  WebRtcGateway Function(WebRtcConfiguration configuration)? gatewayFactory,
  CallPermissionGate? permissionGate,
  CallNotificationPort? notificationPort,
  String localName = 'PC',
}) async {
  final db = AppDatabase(NativeDatabase.memory());
  final conn = connection ?? _FakeConnection();
  final factory = _ServiceGatewayFactory();
  final permissions = _ServicePermissionGate();
  final notifications = _ServiceNotificationPort();
  final logs = <String>[];
  final clock = _ServiceClock(DateTime.utc(2026, 1, 1, 12));
  final service = VideoCallService(
    db: db,
    localName: localName,
    clock: clock.call,
    gatewayFactory: gatewayFactory ?? factory.create,
    iceServers: _testIceServers,
    permissionGate: permissionGate ?? permissions,
    notificationPort: notificationPort ?? notifications,
    connectionResolver:
        resolver ??
        (peerId) async => peerId == (conn.remoteId ?? 'peer-1') ? conn : null,
    activeConnectionProvider: activeProvider,
    ringTimeout: ringTimeout,
    connectTimeout: connectTimeout,
    endedDisplay: endedDisplay,
    onLog: logs.add,
  );
  return _CallHarness(
    db: db,
    service: service,
    connection: conn,
    gatewayFactory: factory,
    permissions: permissions,
    notifications: notifications,
    logs: logs,
    clock: clock,
  );
}

Future<void> _waitFor(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 3),
  String? reason,
}) async {
  final watch = Stopwatch()..start();
  while (!condition()) {
    if (watch.elapsed > timeout) {
      fail(reason ?? 'Условие не выполнилось за $timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

Future<void> _ringIncoming(
  _CallHarness h, {
  String callId = 'incoming-call',
  String name = 'Peer',
  bool video = true,
  bool relayOnly = false,
}) async {
  final reply = await h.service.handleIncomingInvite(
    h.connection,
    <String, dynamic>{
      'callId': callId,
      'name': name,
      'video': video,
      'relayOnly': relayOnly,
      'offer': <String, dynamic>{'type': 'offer', 'sdp': 'v=0 offer'},
    },
  );
  expect(reply['ok'], isTrue, reason: 'входящий invite должен приниматься');
}

Map<String, dynamic> _validOfferParams(String callId) {
  return <String, dynamic>{
    'callId': callId,
    'name': 'Peer',
    'video': true,
    'relayOnly': false,
    'offer': <String, dynamic>{'type': 'offer', 'sdp': 'v=0 offer'},
  };
}

Map<String, dynamic> _answerParams(String callId) {
  return <String, dynamic>{
    'callId': callId,
    'answer': <String, dynamic>{'type': 'answer', 'sdp': 'v=0 answer'},
  };
}

Future<VideoCallSession> _startOutgoing(
  _CallHarness h, {
  String peerId = 'peer-1',
  String peerName = 'Peer',
  bool video = true,
  bool relayOnly = false,
}) {
  return h.service.startCall(
    peerId: peerId,
    peerName: peerName,
    video: video,
    relayOnly: relayOnly,
  );
}

Future<void> _acceptOutgoingToConnecting(_CallHarness h) async {
  final callId = h.service.currentCall!.callId;
  final reply = await h.service.handleIncomingAccept(
    h.connection,
    _answerParams(callId),
  );
  expect(reply['ok'], isTrue);
}

Future<void> _makeActive(_CallHarness h) async {
  await _startOutgoing(h);
  await _acceptOutgoingToConnecting(h);
  final peer = h.gatewayFactory.latest.peers.single;
  peer.emitConnection(WebRtcConnectionState.connected);
  expect(h.service.currentCall?.phase, VideoCallPhase.active);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('DeviceWebRtcGateway: конфигурация, пиры и dispose', () {
    late _FakeWebRtcPlatform platform;

    setUp(() {
      platform = _FakeWebRtcPlatform();
      platform.install();
    });

    tearDown(() {
      platform.uninstall();
    });

    test('WebRtcException.toString', () {
      expect(const WebRtcException('сбой').toString(), 'WebRtcException: сбой');
    });

    test('createPeer: default ICE/relay-only и dispose', () async {
      final gateway = DeviceWebRtcGateway(
        defaultRelayOnly: true,
        defaultIceServers: const <WebRtcIceServer>[
          WebRtcIceServer(urls: <String>['turn:default.example.test:3478']),
        ],
      );
      final peer1 = await gateway.createPeer(
        const WebRtcConfiguration(video: true),
      );
      expect(peer1, isA<WebRtcPeer>());
      expect(platform.lastPeerConfiguration?['iceTransportPolicy'], 'relay');
      expect(platform.lastPeerConfiguration?['sdpSemantics'], 'unified-plan');
      final servers1 =
          platform.lastPeerConfiguration?['iceServers'] as List<dynamic>;
      expect(servers1.single, <String, dynamic>{
        'urls': 'turn:default.example.test:3478',
      });
      final constraints = platform.lastPeerConstraints!;
      expect(constraints['mandatory'], <String, dynamic>{});
      expect(constraints['optional'], <Map<String, dynamic>>[
        <String, dynamic>{'DtlsSrtpKeyAgreement': true},
      ]);

      // Явные ICE-серверы не заменяются дефолтными.
      final peer2 = await gateway.createPeer(
        const WebRtcConfiguration(
          iceServers: <WebRtcIceServer>[
            WebRtcIceServer(urls: <String>['stun:custom.example.test:3478']),
          ],
          relayOnly: false,
          video: false,
        ),
      );
      final servers2 =
          platform.lastPeerConfiguration?['iceServers'] as List<dynamic>;
      expect(servers2.single, <String, dynamic>{
        'urls': 'stun:custom.example.test:3478',
      });
      expect(platform.lastPeerConfiguration?['iceTransportPolicy'], 'relay');

      // Шлюз с дефолтными STUN-серверами и policy all.
      final defaultGateway = DeviceWebRtcGateway();
      final peer3 = await defaultGateway.createPeer(
        const WebRtcConfiguration(),
      );
      expect(platform.lastPeerConfiguration?['iceTransportPolicy'], 'all');
      final servers3 =
          platform.lastPeerConfiguration?['iceServers'] as List<dynamic>;
      expect(servers3.single, <String, dynamic>{
        'urls': 'stun:stun.l.google.com:19302',
      });

      await gateway.dispose();
      expect(platform.peerDisposeCalls, 2);
      expect(platform.peerCloseCalls, 2);
      await gateway.dispose();
      expect(platform.peerDisposeCalls, 2);
      await expectLater(
        gateway.createPeer(const WebRtcConfiguration()),
        throwsA(
          isA<WebRtcException>().having(
            (error) => error.message,
            'message',
            contains('остановлен'),
          ),
        ),
      );

      await defaultGateway.dispose();
      expect(platform.peerDisposeCalls, 3);
      expect(peer2, isNotNull);
      expect(peer3, isNotNull);
    });

    test('startLocalMedia: треки, constraints, повтор и ошибки', () async {
      final gateway = DeviceWebRtcGateway();
      final peer = await gateway.createPeer(
        const WebRtcConfiguration(video: true),
      ) as dynamic;
      await peer.startLocalMedia(video: true);
      expect(platform.getUserMediaCalls, 1);
      expect(platform.lastGetUserMediaConstraints?['audio'], true);
      expect(platform.lastGetUserMediaConstraints?['video'], <String, dynamic>{
        'facingMode': 'user',
        'width': 1280,
        'height': 720,
      });
      final stream = peer.localStream as WebRtcMediaStream;
      expect(stream, isNotNull);
      expect(stream.id, startsWith('local-stream-'));
      expect(stream.tracks.length, 2);
      expect(stream.audioTracks.length, 1);
      expect(stream.videoTracks.length, 1);
      final audio = stream.audioTracks.single;
      final video = stream.videoTracks.single;
      expect(audio.id, endsWith('-audio'));
      expect(audio.kind, 'audio');
      expect(video.kind, 'video');
      expect(audio.enabled, isTrue);
      expect(video.enabled, isTrue);
      expect(audio.stopped, isFalse);

      audio.enabled = false;
      expect(audio.enabled, isFalse);
      await Future<void>.delayed(Duration.zero);
      expect(platform.trackEnableCalls.last['enabled'], false);
      expect(platform.trackEnableCalls.last['trackId'], audio.id);

      await audio.stop();
      expect(audio.stopped, isTrue);
      expect(platform.disposedTracks, contains(audio.id));
      final disposedCount = platform.disposedTracks.length;
      await audio.stop();
      expect(platform.disposedTracks.length, disposedCount);
      audio.enabled = true;
      expect(audio.enabled, isFalse);
      expect(platform.trackEnableCalls.last['enabled'], false);

      // Повторный вызов не запрашивает медиа заново.
      await peer.startLocalMedia(video: true);
      expect(platform.getUserMediaCalls, 1);

      // Аудио-режим: без видеотрека.
      final peer2 = await gateway.createPeer(
        const WebRtcConfiguration(video: false),
      ) as dynamic;
      await peer2.startLocalMedia(video: false);
      expect(platform.lastGetUserMediaConstraints?['video'], false);
      final audioOnly = peer2.localStream as WebRtcMediaStream;
      expect(audioOnly.videoTracks, isEmpty);
      expect(audioOnly.audioTracks.length, 1);
      expect(peer2.localStream!.tracks.length, 1);

      // Ошибка getUserMedia.
      platform.failGetUserMedia = true;
      final peer3 =
          await gateway.createPeer(const WebRtcConfiguration()) as dynamic;
      await expectLater(
        peer3.startLocalMedia(),
        throwsA(
          isA<WebRtcException>().having(
            (error) => error.message,
            'message',
            'Не удалось открыть камеру или микрофон',
          ),
        ),
      );
      platform.failGetUserMedia = false;

      // Ошибка addTrack: поток останавливается и освобождается.
      platform.failAddTrack = true;
      platform.failTrackDispose = true;
      platform.failStreamDispose = true;
      final peer4 =
          await gateway.createPeer(const WebRtcConfiguration()) as dynamic;
      await expectLater(
        peer4.startLocalMedia(),
        throwsA(
          isA<WebRtcException>().having(
            (error) => error.message,
            'message',
            'Не удалось добавить медиапоток',
          ),
        ),
      );
      expect(platform.disposedTracks, isNotEmpty);
      expect(platform.disposedStreams, isNotEmpty);

      // Закрытый пир не запускает медиа.
      platform.failAddTrack = false;
      final peer5 =
          await gateway.createPeer(const WebRtcConfiguration()) as dynamic;
      await peer5.close();
      await expectLater(
        peer5.startLocalMedia(),
        throwsA(
          isA<WebRtcException>().having(
            (error) => error.message,
            'message',
            'Соединение закрыто',
          ),
        ),
      );
      await gateway.dispose();
    });

    test(
      'startLocalMedia: закрытие во время getUserMedia и mute/camera',
      () async {
        final gateway = DeviceWebRtcGateway();
        final peer =
            await gateway.createPeer(const WebRtcConfiguration()) as dynamic;
        final gate = Completer<void>();
        platform.getUserMediaGate = gate;
        final future = peer.startLocalMedia();
        await _waitFor(() => platform.getUserMediaCalls == 1);
        await peer.close();
        gate.complete();
        await expectLater(
          future,
          throwsA(
            isA<WebRtcException>().having(
              (error) => error.message,
              'message',
              'Соединение закрыто',
            ),
          ),
        );
        expect(platform.disposedTracks, isNotEmpty);
        expect(platform.disposedStreams, isNotEmpty);

        // Mute/camera до захвата медиа применяются к новым трекам.
        final peer2 =
            await gateway.createPeer(const WebRtcConfiguration()) as dynamic;
        await peer2.setMuted(true);
        await peer2.setCameraEnabled(false);
        expect(peer2.localStream, isNull);
        await peer2.startLocalMedia(video: true);
        final stream = peer2.localStream as WebRtcMediaStream;
        expect(stream.audioTracks.single.enabled, isFalse);
        expect(stream.videoTracks.single.enabled, isFalse);
        await peer2.setMuted(false);
        await peer2.setCameraEnabled(true);
        expect(stream.audioTracks.single.enabled, isTrue);
        expect(stream.videoTracks.single.enabled, isTrue);
        await gateway.dispose();
      },
    );

    test('SDP/ICE операции, ошибки и закрытый пир', () async {
      final gateway = DeviceWebRtcGateway();
      final peer =
          await gateway.createPeer(const WebRtcConfiguration()) as dynamic;

      final offer = await peer.createOffer();
      expect(offer.type, 'offer');
      expect(offer.sdp, 'v=0 offer');
      expect(platform.createOfferCalls, 1);
      expect(platform.lastOfferConstraints?['mandatory'], <String, dynamic>{
        'OfferToReceiveAudio': true,
        'OfferToReceiveVideo': true,
      });

      final answer = await peer.createAnswer();
      expect(answer.type, 'answer');
      expect(answer.sdp, 'v=0 answer');
      expect(platform.createAnswerCalls, 1);

      platform.offerResponse = <String, dynamic>{'sdp': '', 'type': 'offer'};
      await expectLater(
        peer.createOffer(),
        throwsA(
          isA<WebRtcException>().having(
            (error) => error.message,
            'message',
            'Пустой SDP offer',
          ),
        ),
      );
      platform.answerResponse = <String, dynamic>{'sdp': '', 'type': 'answer'};
      await expectLater(
        peer.createAnswer(),
        throwsA(
          isA<WebRtcException>().having(
            (error) => error.message,
            'message',
            'Пустой SDP answer',
          ),
        ),
      );
      platform.offerResponse = null;
      platform.answerResponse = null;

      await peer.setLocalDescription(
        const WebRtcSessionDescription(type: 'offer', sdp: 'local-sdp'),
      );
      expect(platform.setLocalDescriptionCalls, 1);
      expect(platform.lastSetLocalDescription, <String, dynamic>{
        'sdp': 'local-sdp',
        'type': 'offer',
      });
      await peer.setRemoteDescription(
        const WebRtcSessionDescription(type: 'answer', sdp: 'remote-sdp'),
      );
      expect(platform.setRemoteDescriptionCalls, 1);
      expect(platform.lastSetRemoteDescription, <String, dynamic>{
        'sdp': 'remote-sdp',
        'type': 'answer',
      });
      await peer.addIceCandidate(
        const WebRtcIceCandidate(
          candidate: 'candidate:1 1 udp 1 10.0.0.1 5000 typ host',
          sdpMid: '0',
          sdpMLineIndex: 0,
          usernameFragment: 'ufrag',
        ),
      );
      expect(platform.addCandidateCalls, 1);
      expect(
        platform.lastAddCandidate?['candidate'],
        'candidate:1 1 udp 1 10.0.0.1 5000 typ host',
      );
      expect(platform.lastAddCandidate?['sdpMid'], '0');
      expect(platform.lastAddCandidate?['sdpMLineIndex'], 0);
      await peer.restartIce();
      expect(platform.restartIceCalls, 1);

      // Ошибки платформы превращаются в WebRtcException.
      platform.failOffer = true;
      await expectLater(
        peer.createOffer(),
        throwsA(
          isA<WebRtcException>().having(
            (error) => error.message,
            'message',
            'Не удалось создать offer',
          ),
        ),
      );
      platform.failOffer = false;
      platform.failAnswer = true;
      await expectLater(
        peer.createAnswer(),
        throwsA(
          isA<WebRtcException>().having(
            (error) => error.message,
            'message',
            'Не удалось создать answer',
          ),
        ),
      );
      platform.failAnswer = false;
      platform.failSetLocalDescription = true;
      await expectLater(
        peer.setLocalDescription(
          const WebRtcSessionDescription(type: 'offer', sdp: 'x'),
        ),
        throwsA(
          isA<WebRtcException>().having(
            (error) => error.message,
            'message',
            'Не удалось применить локальный SDP',
          ),
        ),
      );
      platform.failSetLocalDescription = false;
      platform.failSetRemoteDescription = true;
      await expectLater(
        peer.setRemoteDescription(
          const WebRtcSessionDescription(type: 'answer', sdp: 'x'),
        ),
        throwsA(
          isA<WebRtcException>().having(
            (error) => error.message,
            'message',
            'Не удалось применить удалённый SDP',
          ),
        ),
      );
      platform.failSetRemoteDescription = false;
      platform.failAddCandidate = true;
      await expectLater(
        peer.addIceCandidate(
          const WebRtcIceCandidate(candidate: 'candidate:2'),
        ),
        throwsA(
          isA<WebRtcException>().having(
            (error) => error.message,
            'message',
            'Не удалось добавить ICE-кандидата',
          ),
        ),
      );
      platform.failAddCandidate = false;
      platform.failRestartIce = true;
      await expectLater(
        peer.restartIce(),
        throwsA(
          isA<WebRtcException>().having(
            (error) => error.message,
            'message',
            'Не удалось перезапустить ICE',
          ),
        ),
      );
      platform.failRestartIce = false;

      await peer.close();
      final addCallsBefore = platform.addCandidateCalls;
      await peer.addIceCandidate(
        const WebRtcIceCandidate(candidate: 'candidate:3'),
      );
      expect(platform.addCandidateCalls, addCallsBefore);
      await expectLater(
        peer.createOffer(),
        throwsA(
          isA<WebRtcException>().having(
            (error) => error.message,
            'message',
            'Соединение закрыто',
          ),
        ),
      );
      await expectLater(
        peer.createAnswer(),
        throwsA(
          isA<WebRtcException>().having(
            (error) => error.message,
            'message',
            'Соединение закрыто',
          ),
        ),
      );
      await expectLater(
        peer.setLocalDescription(
          const WebRtcSessionDescription(type: 'offer', sdp: 'x'),
        ),
        throwsA(isA<WebRtcException>()),
      );
      await expectLater(
        peer.setRemoteDescription(
          const WebRtcSessionDescription(type: 'answer', sdp: 'x'),
        ),
        throwsA(isA<WebRtcException>()),
      );
      await expectLater(peer.restartIce(), throwsA(isA<WebRtcException>()));
      await gateway.dispose();
    });

    test('switchCamera и setSpeaker', () async {
      final gateway = DeviceWebRtcGateway();
      final peer =
          await gateway.createPeer(const WebRtcConfiguration()) as dynamic;
      expect(await peer.switchCamera(), isFalse);

      await peer.startLocalMedia(video: false);
      expect(await peer.switchCamera(), isFalse);

      final videoPeer =
          await gateway.createPeer(const WebRtcConfiguration()) as dynamic;
      await videoPeer.startLocalMedia(video: true);
      platform.switchCameraResult = true;
      expect(await videoPeer.switchCamera(), isTrue);
      expect(platform.switchCameraCalls, 1);
      platform.switchCameraResult = false;
      expect(await videoPeer.switchCamera(), isFalse);
      platform.failSwitchCamera = true;
      expect(await videoPeer.switchCamera(), isFalse);
      platform.failSwitchCamera = false;

      await videoPeer.setSpeaker(true);
      expect(platform.speakerCalls, 1);
      expect(platform.methodCalls.last.method, 'enableSpeakerphone');
      expect(platform.methodCalls.last.arguments, <String, dynamic>{
        'enable': true,
      });
      expect(platform.nativeCalls, contains('callSetSpeaker'));
      platform.failEnableSpeakerphone = true;
      platform.throwNativeSpeaker = true;
      await videoPeer.setSpeaker(false);

      await videoPeer.close();
      expect(await videoPeer.switchCamera(), isFalse);
      await gateway.dispose();
    });

    test('onIceCandidate: события, пустой кандидат и закрытие', () async {
      final gateway = DeviceWebRtcGateway();
      final peer =
          await gateway.createPeer(const WebRtcConfiguration()) as dynamic;
      final candidates = <WebRtcIceCandidate>[];
      peer.onIceCandidate = candidates.add;
      await platform.emitLastPeerEvent(<String, dynamic>{
        'event': 'onCandidate',
        'candidate': <String, dynamic>{
          'candidate': 'candidate:1 1 udp 1 192.168.1.2 5000 typ host',
          'sdpMid': '0',
          'sdpMLineIndex': 0,
          'usernameFragment': 'ufrag',
        },
      });
      expect(candidates.length, 1);
      expect(candidates.single.candidate, contains('192.168.1.2'));
      expect(candidates.single.sdpMid, '0');
      expect(candidates.single.sdpMLineIndex, 0);
      expect(candidates.single.usernameFragment, 'ufrag');

      await platform.emitLastPeerEvent(<String, dynamic>{
        'event': 'onCandidate',
        'candidate': <String, dynamic>{
          'candidate': '',
          'sdpMid': '0',
          'sdpMLineIndex': 0,
        },
      });
      expect(candidates.length, 1);

      await peer.close();
      await platform.emitLastPeerEvent(<String, dynamic>{
        'event': 'onCandidate',
        'candidate': <String, dynamic>{
          'candidate': 'candidate:2',
          'sdpMid': '0',
          'sdpMLineIndex': 0,
        },
      });
      expect(candidates.length, 1);
      expect(peer.onIceCandidate, isNull);
      await gateway.dispose();
    });

    test('onTrack: потоки, createLocalMediaStream и ошибки', () async {
      final gateway = DeviceWebRtcGateway();
      final peer =
          await gateway.createPeer(const WebRtcConfiguration()) as dynamic;
      final streams = <WebRtcMediaStream>[];
      peer.onTrack = streams.add;
      final remoteTrack = _trackMap('remote-track-1', 'video');
      await platform.emitLastPeerEvent(
        _onTrackEvent(
          streams: <Map<String, dynamic>>[
            <String, dynamic>{
              'streamId': 'remote-stream-1',
              'ownerTag': 'pc',
              'audioTracks': <Map<String, dynamic>>[],
              'videoTracks': <Map<String, dynamic>>[remoteTrack],
            },
          ],
          trackId: 'remote-track-1',
        ),
      );
      expect(streams.length, 1);
      expect(streams.single.id, 'remote-stream-1');
      expect(streams.single.videoTracks.single.id, 'remote-track-1');
      expect(peer.remoteStream, same(streams.single));

      // Пустой streams: трек добавляется в уже сохранённый нативный поток.
      await platform.emitLastPeerEvent(
        _onTrackEvent(
          streams: <Map<String, dynamic>>[],
          trackId: 'remote-track-2',
          kind: 'audio',
        ),
      );
      expect(streams.length, 2);
      expect(streams[1].id, streams[0].id);
      expect(streams[1].audioTracks.single.id, 'remote-track-2');
      expect(streams[1].tracks.length, 2);

      await platform.emitLastPeerEvent(
        _onTrackEvent(
          streams: <Map<String, dynamic>>[],
          trackId: 'remote-track-3',
          kind: 'video',
        ),
      );
      expect(streams.length, 3);
      expect(streams[2].id, streams[0].id);
      expect(streams[2].tracks.length, 3);

      // Свежий пир без нативного потока: createLocalMediaStream.
      final freshPeer =
          await gateway.createPeer(const WebRtcConfiguration()) as dynamic;
      final freshStreams = <WebRtcMediaStream>[];
      freshPeer.onTrack = freshStreams.add;
      await platform.emitLastPeerEvent(
        _onTrackEvent(
          streams: <Map<String, dynamic>>[],
          trackId: 'remote-track-fresh-1',
          kind: 'audio',
        ),
      );
      expect(freshStreams.length, 1);
      expect(freshStreams.single.id, startsWith('remote-stream-'));
      expect(freshStreams.single.audioTracks.single.id, 'remote-track-fresh-1');
      await platform.emitLastPeerEvent(
        _onTrackEvent(
          streams: <Map<String, dynamic>>[],
          trackId: 'remote-track-fresh-2',
          kind: 'video',
        ),
      );
      expect(freshStreams.length, 2);
      expect(freshStreams[1].id, freshStreams[0].id);
      expect(freshStreams[1].tracks.length, 2);
      await freshPeer.close();

      // Ошибка createLocalMediaStream не роняет обработчик.
      final failPeer =
          await gateway.createPeer(const WebRtcConfiguration()) as dynamic;
      final failStreams = <WebRtcMediaStream>[];
      failPeer.onTrack = failStreams.add;
      platform.failCreateLocalMediaStream = true;
      await platform.emitLastPeerEvent(
        _onTrackEvent(
          streams: <Map<String, dynamic>>[],
          trackId: 'remote-track-4',
        ),
      );
      expect(failStreams, isEmpty);
      platform.failCreateLocalMediaStream = false;

      // null-ответ createLocalMediaStream.
      platform.nullCreateLocalMediaStream = true;
      await platform.emitLastPeerEvent(
        _onTrackEvent(
          streams: <Map<String, dynamic>>[],
          trackId: 'remote-track-5',
        ),
      );
      expect(failStreams, isEmpty);
      platform.nullCreateLocalMediaStream = false;

      await peer.close();
      await platform.emitLastPeerEvent(
        _onTrackEvent(
          streams: <Map<String, dynamic>>[],
          trackId: 'remote-track-6',
        ),
      );
      expect(streams.length, 3);
      expect(peer.onTrack, isNull);
      await gateway.dispose();
    });

    test(
      'состояния соединения: peerConnectionState и iceConnectionState',
      () async {
        final gateway = DeviceWebRtcGateway();
        final peer =
            await gateway.createPeer(const WebRtcConfiguration()) as dynamic;
        final states = <WebRtcConnectionState>[];
        peer.onConnectionState = states.add;

        await platform.emitLastPeerEvent(<String, dynamic>{
          'event': 'peerConnectionState',
          'state': 'new',
        });
        expect(states, isEmpty);
        await platform.emitLastPeerEvent(<String, dynamic>{
          'event': 'iceConnectionState',
          'state': 'checking',
        });
        expect(states, <WebRtcConnectionState>[
          WebRtcConnectionState.connecting,
        ]);
        await platform.emitLastPeerEvent(<String, dynamic>{
          'event': 'peerConnectionState',
          'state': 'connecting',
        });
        expect(states.length, 1);
        await platform.emitLastPeerEvent(<String, dynamic>{
          'event': 'iceConnectionState',
          'state': 'connected',
        });
        expect(states.last, WebRtcConnectionState.connected);
        await platform.emitLastPeerEvent(<String, dynamic>{
          'event': 'peerConnectionState',
          'state': 'connecting',
        });
        await platform.emitLastPeerEvent(<String, dynamic>{
          'event': 'peerConnectionState',
          'state': 'new',
        });
        expect(states.last, WebRtcConnectionState.connected);
        await platform.emitLastPeerEvent(<String, dynamic>{
          'event': 'iceConnectionState',
          'state': 'completed',
        });
        expect(states.last, WebRtcConnectionState.connected);
        await platform.emitLastPeerEvent(<String, dynamic>{
          'event': 'peerConnectionState',
          'state': 'disconnected',
        });
        expect(states.last, WebRtcConnectionState.disconnected);
        await platform.emitLastPeerEvent(<String, dynamic>{
          'event': 'iceConnectionState',
          'state': 'count',
        });
        expect(states.last, WebRtcConnectionState.disconnected);
        await platform.emitLastPeerEvent(<String, dynamic>{
          'event': 'peerConnectionState',
          'state': 'failed',
        });
        expect(states.last, WebRtcConnectionState.failed);
        await platform.emitLastPeerEvent(<String, dynamic>{
          'event': 'iceConnectionState',
          'state': 'closed',
        });
        expect(states.last, WebRtcConnectionState.closed);
        expect(states, <WebRtcConnectionState>[
          WebRtcConnectionState.connecting,
          WebRtcConnectionState.connected,
          WebRtcConnectionState.disconnected,
          WebRtcConnectionState.failed,
          WebRtcConnectionState.closed,
        ]);

        // Маппинг остальных ICE-состояний на новом пире.
        final peer2 =
            await gateway.createPeer(const WebRtcConfiguration()) as dynamic;
        final states2 = <WebRtcConnectionState>[];
        peer2.onConnectionState = states2.add;
        for (final state in <String>[
          'new',
          'checking',
          'completed',
          'disconnected',
          'failed',
          'closed',
          'count',
        ]) {
          await platform.emitLastPeerEvent(<String, dynamic>{
            'event': 'iceConnectionState',
            'state': state,
          });
        }
        expect(states2, <WebRtcConnectionState>[
          WebRtcConnectionState.connecting,
          WebRtcConnectionState.connected,
          WebRtcConnectionState.disconnected,
          WebRtcConnectionState.failed,
          WebRtcConnectionState.closed,
          WebRtcConnectionState.disconnected,
        ]);
        await peer.close();
        await platform.emitLastPeerEvent(<String, dynamic>{
          'event': 'peerConnectionState',
          'state': 'failed',
        });
        await platform.emitLastPeerEvent(<String, dynamic>{
          'event': 'iceConnectionState',
          'state': 'failed',
        });
        expect(states.last, WebRtcConnectionState.closed);
        await gateway.dispose();
      },
    );

    test('close: треки, обработчики, ошибки и идемпотентность', () async {
      final gateway = DeviceWebRtcGateway();
      final peer =
          await gateway.createPeer(const WebRtcConfiguration()) as dynamic;
      await peer.startLocalMedia(video: true);
      final local = peer.localStream as WebRtcMediaStream;
      final localId = local.id;
      final remoteEvents = <WebRtcMediaStream>[];
      peer.onIceCandidate = (_) {};
      peer.onTrack = remoteEvents.add;
      peer.onConnectionState = (_) {};
      await platform.emitLastPeerEvent(
        _onTrackEvent(
          streams: <Map<String, dynamic>>[
            <String, dynamic>{
              'streamId': 'remote-close-1',
              'ownerTag': 'pc',
              'audioTracks': <Map<String, dynamic>>[],
              'videoTracks': <Map<String, dynamic>>[
                _trackMap('remote-close-track', 'video'),
              ],
            },
          ],
          trackId: 'remote-close-track',
        ),
      );
      expect(remoteEvents.length, 1);
      final remote = peer.remoteStream as WebRtcMediaStream;
      expect(remote, isNotNull);

      await peer.close();
      expect(peer.onIceCandidate, isNull);
      expect(peer.onTrack, isNull);
      expect(peer.onConnectionState, isNull);
      expect(peer.localStream, isNull);
      expect(peer.remoteStream, isNull);
      expect(platform.disposedStreams, contains(localId));
      expect(platform.disposedStreams, contains('remote-close-1'));
      expect(platform.disposedTracks, contains('$localId-audio'));
      expect(platform.disposedTracks, contains('$localId-video'));
      expect(platform.disposedTracks, contains('remote-close-track'));
      final disposeIndex = platform.methodCalls.indexWhere(
        (call) => call.method == 'peerConnectionDispose',
      );
      final closeIndex = platform.methodCalls.indexWhere(
        (call) => call.method == 'peerConnectionClose',
      );
      expect(disposeIndex, greaterThanOrEqualTo(0));
      expect(closeIndex, greaterThan(disposeIndex));
      final disposeCalls = platform.peerDisposeCalls;
      final closeCalls = platform.peerCloseCalls;
      await peer.close();
      expect(platform.peerDisposeCalls, disposeCalls);
      expect(platform.peerCloseCalls, closeCalls);

      // Ошибки платформы при уборке ресурсов подавляются.
      final errorPeer =
          await gateway.createPeer(const WebRtcConfiguration()) as dynamic;
      await errorPeer.startLocalMedia(video: true);
      await platform.emitLastPeerEvent(
        _onTrackEvent(
          streams: <Map<String, dynamic>>[
            <String, dynamic>{
              'streamId': 'remote-close-2',
              'ownerTag': 'pc',
              'audioTracks': <Map<String, dynamic>>[],
              'videoTracks': <Map<String, dynamic>>[
                _trackMap('remote-close-track-2', 'video'),
              ],
            },
          ],
          trackId: 'remote-close-track-2',
        ),
      );
      platform.failTrackDispose = true;
      platform.failStreamDispose = true;
      platform.failPeerDispose = true;
      platform.failPeerClose = true;
      await errorPeer.close();
      expect(errorPeer.localStream, isNull);
      expect(errorPeer.remoteStream, isNull);

      // Пир без медиа закрывается штатно.
      final emptyPeer =
          await gateway.createPeer(const WebRtcConfiguration()) as dynamic;
      await emptyPeer.close();
      await gateway.dispose();
    });

    test(
      'WebRtcVideoSink: initialize, bind, buildView, dispose и ошибки',
      () async {
        final gateway = DeviceWebRtcGateway();
        final sink = gateway.createVideoSink();
        expect(sink.hasStream, isFalse);
        expect(sink.buildView(), isNot(isA<RTCVideoView>()));

        final peer =
            await gateway.createPeer(const WebRtcConfiguration()) as dynamic;
        await peer.startLocalMedia(video: true);
        final deviceStream = peer.localStream as WebRtcMediaStream;

        await sink.initialize();
        expect(platform.createRendererCalls, 1);
        await sink.initialize();
        expect(platform.createRendererCalls, 1);
        expect(sink.hasStream, isFalse);

        sink.bind(deviceStream);
        expect(sink.hasStream, isTrue);
        await Future<void>.delayed(Duration.zero);
        expect(platform.setSrcObjectCalls.last['streamId'], deviceStream.id);
        expect(sink.buildView(), isA<RTCVideoView>());
        expect(sink.buildView(mirror: true), isA<RTCVideoView>());

        // Не-DeviceMediaStream: нативный поток не привязывается.
        sink.bind(_ServiceMediaStream('foreign'));
        expect(sink.hasStream, isTrue);
        await Future<void>.delayed(Duration.zero);
        expect(platform.setSrcObjectCalls.last['streamId'], '');

        sink.bind(null);
        expect(sink.hasStream, isFalse);
        await Future<void>.delayed(Duration.zero);
        expect(platform.setSrcObjectCalls.last['streamId'], '');
        expect(sink.buildView(), isNot(isA<RTCVideoView>()));

        await sink.dispose();
        expect(platform.disposedRenderers, isNotEmpty);
        expect(sink.hasStream, isFalse);
        sink.bind(deviceStream);
        expect(sink.hasStream, isFalse);
        await sink.dispose();
        expect(sink.buildView(), isNot(isA<RTCVideoView>()));

        // Ошибка initialize: рендерер освобождается, исключение не выходит.
        platform.failCreateRenderer = true;
        final failedSink = gateway.createVideoSink();
        await failedSink.initialize();
        expect(failedSink.hasStream, isFalse);
        expect(failedSink.buildView(), isNot(isA<RTCVideoView>()));
        await failedSink.dispose();
        platform.failCreateRenderer = false;

        // bind до initialize применяется после создания рендерера.
        final lateSink = gateway.createVideoSink();
        lateSink.bind(deviceStream);
        await lateSink.initialize();
        await Future<void>.delayed(Duration.zero);
        expect(lateSink.hasStream, isTrue);
        expect(platform.setSrcObjectCalls.last['streamId'], deviceStream.id);
        await lateSink.dispose();

        // dispose во время асинхронного initialize освобождает рендерер.
        final gate = Completer<void>();
        platform.rendererGate = gate;
        final racingSink = gateway.createVideoSink();
        final initFuture = racingSink.initialize();
        await _waitFor(() => platform.rendererGate != null);
        final renderersBefore = platform.disposedRenderers.length;
        await racingSink.dispose();
        gate.complete();
        await initFuture;
        expect(racingSink.hasStream, isFalse);
        expect(platform.disposedRenderers.length, renderersBefore + 1);

        // Некорректный textureId: ошибки srcObject не выходят наружу.
        platform.createRendererResponse = <String, dynamic>{'textureId': null};
        final nullTextureSink = gateway.createVideoSink();
        await nullTextureSink.initialize();
        nullTextureSink.bind(deviceStream);
        expect(nullTextureSink.hasStream, isTrue);
        await nullTextureSink.dispose();
        platform.createRendererResponse = null;

        // Ошибка videoRendererDispose подавляется.
        final disposeErrorSink = gateway.createVideoSink();
        await disposeErrorSink.initialize();
        disposeErrorSink.bind(deviceStream);
        platform.failRendererDispose = true;
        await disposeErrorSink.dispose();
        platform.failRendererDispose = false;

        await gateway.dispose();
      },
    );
  });

  group('VideoCallService: порты, разрешения и уведомления', () {
    test('toString ошибки/сессии и CallPermissionResult', () {
      const exception = VideoCallException('занято');
      expect(exception.toString(), 'VideoCallException: занято');
      final session = VideoCallSession(
        callId: 'call-1',
        peerId: 'peer-1',
        peerName: 'Phone',
        incoming: false,
        phase: VideoCallPhase.active,
        startedAt: DateTime.utc(2026, 1, 1),
        outcome: VideoCallOutcome.answered,
        muted: true,
        cameraEnabled: false,
        minimized: true,
        route: VideoCallRoute.cloud,
      );
      final text = session.toString();
      expect(text, contains('call-1'));
      expect(text, contains('Phone'));
      expect(text, contains('active'));
      expect(text, contains('cloud'));
      expect(text, contains('answered'));
      expect(text, contains('muted: true'));
      expect(text, contains('cameraEnabled: false'));
      expect(text, contains('minimized: true'));
      expect(session.isActive, isTrue);
      expect(session.isTerminal, isFalse);
      const denied = CallPermissionResult(
        cameraGranted: true,
        microphoneGranted: false,
      );
      expect(denied.granted, isFalse);
      const granted = CallPermissionResult(
        cameraGranted: true,
        microphoneGranted: true,
      );
      expect(granted.granted, isTrue);
    });

    test('DeviceCallPermissionGate на desktop', () async {
      const gate = DeviceCallPermissionGate();
      final request = await gate.request(camera: true, microphone: true);
      expect(request.cameraGranted, isTrue);
      expect(request.microphoneGranted, isTrue);
      expect(request.permanentlyDenied, isFalse);
      expect(request.granted, isTrue);
      final noMedia = await gate.request(camera: false, microphone: false);
      expect(noMedia.granted, isTrue);
      expect(await gate.hasPermissions(camera: true, microphone: true), isTrue);
      expect(
        await gate.hasPermissions(camera: false, microphone: false),
        isTrue,
      );
      await gate.openSettings();

      expect(
        gate.rationale(camera: true, microphone: true),
        contains('камере и микрофону'),
      );
      expect(
        gate.rationale(camera: true, microphone: false),
        contains('камере'),
      );
      expect(
        gate.rationale(camera: true, microphone: false),
        isNot(contains('микрофон')),
      );
      expect(
        gate.rationale(camera: false, microphone: true),
        contains('микрофону'),
      );
      expect(
        gate.rationale(camera: false, microphone: false),
        contains('микрофону'),
      );
    });

    test('AndroidBackgroundCallForegroundPort: start/stop и ошибки', () async {
      final background = _FakeBackgroundService();
      final port = AndroidBackgroundCallForegroundPort(background);
      await port.start(title: 'Звонок', body: 'Phone');
      await port.stop();
      expect(background.updates, isEmpty);

      background.running = true;
      await port.start(title: 'Звонок', body: 'Phone');
      expect(background.updates.single, ('Звонок', 'Phone'));
      await port.stop();
      expect(background.updates.length, 2);
      expect(background.updates.last.$1, 'LAN Sync активен');
      expect(background.updates.last.$2, contains('Ожидание'));

      background.throwOnUpdate = true;
      await port.start(title: 'Звонок', body: 'Phone');
      await port.stop();
      expect(background.updates.length, 2);
    });

    test('DeviceCallNotificationPort: уведомления и foreground-хук', () async {
      final foreground = _FakeForegroundPort();
      final port = DeviceCallNotificationPort(
        foregroundPort: foreground,
        notificationId: 999,
      );
      expect(port.notificationId, 999);
      await port.showIncoming(callId: 'call-1', peerName: 'Phone', video: true);
      await port.showOngoing(callId: 'call-1', peerName: 'Phone', video: true);
      expect(foreground.starts.single, ('Видеозвонок', 'Phone'));
      await port.stop();
      expect(foreground.stopCount, 1);

      final throwingForeground = _FakeForegroundPort()
        ..throwOnStart = true
        ..throwOnStop = true;
      final throwingPort = DeviceCallNotificationPort(
        foregroundPort: throwingForeground,
      );
      await throwingPort.showOngoing(
        callId: 'call-2',
        peerName: 'PC',
        video: false,
      );
      await throwingPort.stop();

      final plainPort = DeviceCallNotificationPort();
      await plainPort.stop();
    });

    test('конструктор по умолчанию: геттеры, поток, настройки', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final service = VideoCallService(db: db, localName: '   ');
      addTearDown(() async {
        await service.dispose();
        await db.close();
      });
      expect(service.currentCall, isNull);
      expect(service.hasActiveCall, isFalse);
      expect(service.localStream, isNull);
      expect(service.remoteStream, isNull);
      expect(service.createVideoSink(), isNull);
      expect(service.permissionRationale, contains('камере и микрофону'));
      final emissions = <VideoCallSession?>[];
      final sub = service.stateStream.listen(emissions.add);
      addTearDown(sub.cancel);
      await service.openPermissionSettings();
      service.toggleMinimize();
      service.dismissEndedCall();
      await service.endCall();
      await service.toggleMute();
      await service.setMuted(true);
      await service.setCameraEnabled(false);
      expect(await service.switchCamera(), isFalse);
      await service.setSpeaker(true);
      await service.handleNetworkChange(VideoCallRoute.cloud);
      expect(service.currentCall, isNull);
      expect(emissions, isEmpty);
      final fakeNotifications = _ServiceNotificationPort();
      final serviceWithPort = VideoCallService(
        db: db,
        gatewayFactory: (_) => _ServiceGateway(),
        permissionGate: _ServicePermissionGate(),
        notificationPort: fakeNotifications,
      );
      final fg = _FakeForegroundPort();
      serviceWithPort.attachForegroundPort(fg);
      expect(fakeNotifications.stopCount, 0);
      await serviceWithPort.dispose();
      await service.dispose();
      expect(service.currentCall, isNull);
    });

    test(
      'attachForegroundPort подключает хук к DeviceCallNotificationPort',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        final notifications = DeviceCallNotificationPort();
        final service = VideoCallService(
          db: db,
          gatewayFactory: (_) => _ServiceGateway(),
          permissionGate: _ServicePermissionGate(),
          notificationPort: notifications,
        );
        addTearDown(() async {
          await service.dispose();
          await db.close();
        });
        final foreground = _FakeForegroundPort();
        service.attachForegroundPort(foreground);
        expect(notifications.foregroundPort, same(foreground));
        await notifications.showOngoing(
          callId: 'call-1',
          peerName: 'Phone',
          video: true,
        );
        expect(foreground.starts.single, ('Видеозвонок', 'Phone'));
      },
    );
  });

  group('VideoCallService: исходящий вызов, разрешения и соединение', () {
    test('исходящий вызов: состояние, геттеры, лог, peerName и sink', () async {
      final h = await _createHarness();
      addTearDown(h.dispose);
      final emissions = <VideoCallSession?>[];
      final sub = h.service.stateStream.listen(emissions.add);
      addTearDown(sub.cancel);

      expect(h.service.localStream, isNull);
      expect(h.service.remoteStream, isNull);
      expect(h.service.createVideoSink(), isNull);
      expect(
        h.service.permissionRationale,
        'Нужен доступ к камере и микрофону',
      );

      final longName = 'n' * 120;
      final session = await _startOutgoing(h, peerName: longName);
      expect(session.phase, VideoCallPhase.outgoingRinging);
      expect(session.peerName.length, VideoCallService.maxPeerNameLength);
      expect(session.peerId, 'peer-1');
      expect(session.video, isTrue);
      expect(session.route, VideoCallRoute.lan);
      expect(h.permissions.requests, 1);
      expect(h.permissions.cameraRequested, isTrue);
      expect(h.permissions.microphoneRequested, isTrue);
      expect(h.logs, isNotEmpty);
      expect(h.logs.any((line) => line.contains('исходящий')), isTrue);

      final gateway = h.gatewayFactory.latest;
      expect(gateway.configs.single.iceServers.length, 2);
      expect(gateway.configs.single.video, isTrue);
      final peer = gateway.peers.single;
      expect(h.service.localStream, same(peer.localStream));
      expect(h.service.localStream, isNotNull);
      expect(h.service.remoteStream, isNull);

      final sink = h.service.createVideoSink();
      expect(sink, isA<_ServiceVideoSink>());
      expect(gateway.sinks.length, 1);

      // remoteStream из peer без onTrack.
      final peerStream = _ServiceMediaStream('peer-remote');
      peer.remoteStream = peerStream;
      expect(h.service.remoteStream, same(peerStream));

      peer.emitRemoteStream(video: true);
      expect(h.service.remoteStream, same(peer.remoteStream));
      expect(emissions, isNotEmpty);
      expect(
        emissions.any((item) => item?.phase == VideoCallPhase.outgoingRinging),
        isTrue,
      );

      await h.service.endCall();
      expect(h.service.currentCall?.phase, VideoCallPhase.ended);
      expect(h.service.currentCall?.outcome, VideoCallOutcome.ended);
      expect(peer.closed, isTrue);
      expect(gateway.disposed, isTrue);
      expect(h.notifications.stopCount, greaterThanOrEqualTo(1));
      expect(h.service.localStream, isNull);
      expect(h.service.remoteStream, isNull);
      h.service.dismissEndedCall();
      expect(h.service.currentCall, isNull);
    });

    test('исходящий аудио-вызов через relay (video=false)', () async {
      final h = await _createHarness();
      addTearDown(h.dispose);
      final session = await _startOutgoing(h, video: false, relayOnly: true);
      expect(session.video, isFalse);
      expect(session.cameraEnabled, isFalse);
      expect(session.route, VideoCallRoute.cloud);
      expect(session.relayOnly, isTrue);
      expect(h.permissions.cameraRequested, isFalse);
      expect(h.permissions.microphoneRequested, isTrue);
      final gateway = h.gatewayFactory.latest;
      expect(gateway.configs.single.video, isFalse);
      expect(gateway.configs.single.relayOnly, isTrue);
      final peer = gateway.peers.single;
      expect(peer.localStream!.videoTracks, isEmpty);
      await h.service.endCall();
    });

    test(
      'отказ разрешений, исключение permission gate и отмена во время запроса',
      () async {
        final h = await _createHarness();
        addTearDown(h.dispose);
        h.permissions.result = const CallPermissionResult(
          cameraGranted: false,
          microphoneGranted: true,
          permanentlyDenied: true,
        );
        final denied = await _startOutgoing(h);
        expect(denied.phase, VideoCallPhase.ended);
        expect(denied.outcome, VideoCallOutcome.failed);
        expect(denied.permissionDenied, isTrue);
        expect(denied.error, contains('Откройте настройки приложения'));
        expect(h.gatewayFactory.gateways, isEmpty);
        h.service.dismissEndedCall();

        h.permissions.result = const CallPermissionResult(
          cameraGranted: true,
          microphoneGranted: true,
        );
        h.permissions.throwOnRequest = true;
        final errored = await _startOutgoing(h);
        expect(errored.phase, VideoCallPhase.ended);
        expect(errored.outcome, VideoCallOutcome.failed);
        expect(errored.permissionDenied, isTrue);
        h.permissions.throwOnRequest = false;
        h.service.dismissEndedCall();

        // Отмена вызова во время запроса разрешений.
        final gate = Completer<void>();
        h.permissions.gate = gate;
        final future = _startOutgoing(h);
        expect(h.service.currentCall?.phase, VideoCallPhase.outgoingRinging);
        await h.service.endCall();
        gate.complete();
        final cancelled = await future;
        expect(cancelled.phase, VideoCallPhase.ended);
        expect(cancelled.outcome, VideoCallOutcome.ended);
        h.service.dismissEndedCall();

        // dispose во время запроса разрешений возвращает fallback-сессию.
        final gate2 = Completer<void>();
        h.permissions.gate = gate2;
        final future2 = _startOutgoing(h);
        final callId = h.service.currentCall!.callId;
        await h.service.dispose();
        gate2.complete();
        final fallback = await future2;
        expect(fallback.callId, callId);
        expect(fallback.phase, VideoCallPhase.ended);
        expect(fallback.outcome, VideoCallOutcome.failed);
        expect(fallback.error, 'Звонок завершён');
      },
    );

    test('соединение: resolver/activeConnectionProvider и ошибки', () async {
      _FakeConnection? active;
      final h = await _createHarness(
        resolver: (_) async => throw StateError('resolver failed'),
        activeProvider: () async => active,
      );
      addTearDown(h.dispose);

      active = _FakeConnection(closed: true);
      final closedFailed = await _startOutgoing(h);
      expect(closedFailed.phase, VideoCallPhase.ended);
      expect(closedFailed.error, 'Нет соединения с устройством');
      h.service.dismissEndedCall();

      active = _FakeConnection(handshakeComplete: false);
      final handshakeFailed = await _startOutgoing(h);
      expect(handshakeFailed.error, 'Нет соединения с устройством');
      h.service.dismissEndedCall();

      active = _FakeConnection(remoteId: 'other-peer');
      final mismatchFailed = await _startOutgoing(h, peerId: 'peer-1');
      expect(mismatchFailed.error, 'Нет соединения с устройством');
      h.service.dismissEndedCall();

      active = null;
      final nullFailed = await _startOutgoing(h);
      expect(nullFailed.error, 'Нет соединения с устройством');
      h.service.dismissEndedCall();

      // Совпадение remoteDeviceId.
      active = _FakeConnection(remoteId: 'peer-1');
      final matched = await _startOutgoing(h, peerId: 'peer-1');
      expect(matched.phase, VideoCallPhase.outgoingRinging);
      await h.service.endCall();
      h.service.dismissEndedCall();

      // Пустой remoteDeviceId допускает любое устройство.
      active = _FakeConnection(remoteId: '');
      final emptyId = await _startOutgoing(h, peerId: 'peer-x');
      expect(emptyId.phase, VideoCallPhase.outgoingRinging);
      await h.service.endCall();
      h.service.dismissEndedCall();

      // activeProvider бросает исключение.
      final h2 = await _createHarness(
        resolver: (_) async => null,
        activeProvider: () async => throw StateError('active failed'),
      );
      addTearDown(h2.dispose);
      final failed = await _startOutgoing(h2);
      expect(failed.error, 'Нет соединения с устройством');

      // resolver возвращает закрытое соединение — используется activeProvider.
      late _CallHarness h3;
      h3 = await _createHarness(
        resolver: (_) async => _FakeConnection(closed: true),
        activeProvider: () async => h3.connection,
      );
      addTearDown(h3.dispose);
      final fallbackActive = await _startOutgoing(h3);
      expect(fallbackActive.phase, VideoCallPhase.outgoingRinging);
      await h3.service.endCall();
    });

    test('подготовка медиа: ошибка фабрики, createPeer и закрытие во время createPeer', () async {
      final h = await _createHarness(
        gatewayFactory: (_) => throw StateError('factory failed'),
      );
      addTearDown(h.dispose);
      final factoryFailed = await _startOutgoing(h);
      expect(factoryFailed.phase, VideoCallPhase.ended);
      expect(factoryFailed.outcome, VideoCallOutcome.failed);
      expect(factoryFailed.error, 'Не удалось запустить WebRTC');
      final endCall = h.connection.calls
          .where((call) => call.method == VideoCallService.methodEnd)
          .toList();
      expect(endCall.single.params['reason'], 'media_error');

      final h2 = await _createHarness();
      addTearDown(h2.dispose);
      h2.gatewayFactory.configure = (gateway) => gateway.failCreatePeer = true;
      final createFailed = await _startOutgoing(h2);
      expect(createFailed.outcome, VideoCallOutcome.failed);
      expect(createFailed.error, 'createPeer failed');
      expect(h2.gatewayFactory.latest.disposed, isTrue);

      final h3 = await _createHarness();
      addTearDown(h3.dispose);
      h3.gatewayFactory.configure = (gateway) =>
          gateway.failCreatePeerRaw = true;
      final rawFailed = await _startOutgoing(h3);
      expect(rawFailed.outcome, VideoCallOutcome.failed);
      expect(rawFailed.error, 'Не удалось открыть камеру или микрофон');

      // Закрытие во время ожидания createPeer: пир закрывается и не остаётся.
      final h4 = await _createHarness();
      addTearDown(h4.dispose);
      final gate = Completer<void>();
      h4.gatewayFactory.configure = (gateway) => gateway.createPeerGate = gate;
      final pending = _startOutgoing(h4);
      await _waitFor(() => h4.gatewayFactory.gateways.isNotEmpty);
      expect(h4.service.currentCall?.phase, VideoCallPhase.outgoingRinging);
      await h4.service.endCall();
      gate.complete();
      final ended = await pending;
      expect(ended.phase, VideoCallPhase.ended);
      final peer = h4.gatewayFactory.latest.peers.single;
      expect(peer.closed, isTrue);
      expect(peer.closeCount, 1);
    });

    test('createOffer: ошибки, большой SDP и отмена во время offer', () async {
      final h = await _createHarness();
      addTearDown(h.dispose);
      h.gatewayFactory.configure = (gateway) {
        gateway.peerConfigurator = (peer) => peer.failCreateOffer = true;
      };
      final failed = await _startOutgoing(h);
      expect(failed.phase, VideoCallPhase.ended);
      expect(failed.outcome, VideoCallOutcome.failed);
      expect(failed.error, 'Не удалось подготовить видеозвонок');
      final endCall = h.connection.calls
          .where((call) => call.method == VideoCallService.methodEnd)
          .toList();
      expect(endCall.single.params['reason'], 'media_error');

      final h2 = await _createHarness();
      addTearDown(h2.dispose);
      h2.gatewayFactory.configure = (gateway) {
        gateway.peerConfigurator = (peer) =>
            peer.createOfferSdp = 'x' * (VideoCallService.maxSdpLength + 1);
      };
      final huge = await _startOutgoing(h2);
      expect(huge.outcome, VideoCallOutcome.failed);
      expect(huge.error, 'Не удалось подготовить видеозвонок');

      final h3 = await _createHarness();
      addTearDown(h3.dispose);
      final gate = Completer<void>();
      h3.gatewayFactory.configure = (gateway) {
        gateway.peerConfigurator = (peer) => peer.createOfferGate = gate;
      };
      final pending = _startOutgoing(h3);
      await _waitFor(
        () =>
            h3.gatewayFactory.gateways.isNotEmpty &&
            h3.gatewayFactory.latest.peers.isNotEmpty &&
            h3.gatewayFactory.latest.peers.single.createOfferStarted,
      );
      final peer = h3.gatewayFactory.latest.peers.single;
      await h3.service.endCall();
      gate.complete();
      final ended = await pending;
      expect(ended.phase, VideoCallPhase.ended);
      expect(peer.closed, isTrue);
    });

    test('invite: исключение, busy/error/empty ответы и fallback', () async {
      final h = await _createHarness();
      addTearDown(h.dispose);
      h.connection.requestHandler = (method, params) async {
        if (method == VideoCallService.methodInvite) {
          throw StateError('invite failed');
        }
        return <String, dynamic>{'ok': true};
      };
      final sendFailed = await _startOutgoing(h);
      expect(sendFailed.phase, VideoCallPhase.ended);
      expect(sendFailed.outcome, VideoCallOutcome.failed);
      expect(sendFailed.error, 'Не удалось отправить приглашение');
      h.service.dismissEndedCall();

      h.connection.requestHandler = (method, params) async {
        if (method == VideoCallService.methodInvite) {
          return <String, dynamic>{'ok': false, 'error': 'busy'};
        }
        return <String, dynamic>{'ok': true};
      };
      final busy = await _startOutgoing(h);
      expect(busy.outcome, VideoCallOutcome.busy);
      expect(busy.error, 'Абонент занят');
      final history = await h.service.loadHistory();
      expect(history.first.outcome, CallOutcome.busy);
      expect(history.first.kind, CallKind.video);
      h.service.dismissEndedCall();

      h.connection.requestHandler = (method, params) async {
        if (method == VideoCallService.methodInvite) {
          return <String, dynamic>{'ok': false, 'error': 'remote_error'};
        }
        return <String, dynamic>{'ok': true};
      };
      final remoteError = await _startOutgoing(h);
      expect(remoteError.outcome, VideoCallOutcome.failed);
      expect(remoteError.error, 'remote_error');
      h.service.dismissEndedCall();

      h.connection.requestHandler = (method, params) async {
        if (method == VideoCallService.methodInvite) {
          return <String, dynamic>{'ok': false};
        }
        return <String, dynamic>{'ok': true};
      };
      final emptyError = await _startOutgoing(h);
      expect(emptyError.outcome, VideoCallOutcome.failed);
      expect(emptyError.error, 'Вызов отклонён');
      h.service.dismissEndedCall();

      // Ответ приходит после истечения endedDisplay — fallback-сессия.
      final h2 = await _createHarness(
        endedDisplay: const Duration(milliseconds: 20),
      );
      addTearDown(h2.dispose);
      final inviteCompleter = Completer<Map<String, dynamic>>();
      h2.connection.requestHandler = (method, params) async {
        if (method == VideoCallService.methodInvite) {
          return inviteCompleter.future;
        }
        return <String, dynamic>{'ok': true};
      };
      final pending = _startOutgoing(h2);
      await _waitFor(
        () => h2.connection.calls.any(
          (call) => call.method == VideoCallService.methodInvite,
        ),
      );
      await h2.service.endCall();
      await _waitFor(() => h2.service.currentCall == null);
      inviteCompleter.complete(<String, dynamic>{'ok': true});
      final fallback = await pending;
      expect(fallback.phase, VideoCallPhase.ended);
      expect(fallback.outcome, VideoCallOutcome.failed);
      expect(fallback.error, 'Звонок завершён');
    });

    test('локальные ICE: очередь до invite, лимит и ошибка отправки', () async {
      final h = await _createHarness();
      addTearDown(h.dispose);
      final inviteCompleter = Completer<Map<String, dynamic>>();
      h.connection.requestHandler = (method, params) async {
        if (method == VideoCallService.methodInvite) {
          return inviteCompleter.future;
        }
        return <String, dynamic>{'ok': true};
      };
      final pending = _startOutgoing(h);
      await _waitFor(
        () =>
            h.gatewayFactory.gateways.isNotEmpty &&
            h.gatewayFactory.latest.peers.isNotEmpty,
      );
      final peer = h.gatewayFactory.latest.peers.single;
      for (var i = 0; i < 70; i++) {
        peer.emitIce(
          WebRtcIceCandidate(candidate: 'candidate:$i', sdpMid: '0'),
        );
      }
      peer.emitIce(WebRtcIceCandidate(candidate: 'x' * 5000));
      inviteCompleter.complete(<String, dynamic>{'ok': true});
      await pending;

      await _waitFor(
        () =>
            h.connection.calls
                .where((call) => call.method == VideoCallService.methodIce)
                .length ==
            VideoCallService.maxPendingIceCandidates,
      );
      final iceCalls = h.connection.calls
          .where((call) => call.method == VideoCallService.methodIce)
          .toList();
      expect(iceCalls.length, VideoCallService.maxPendingIceCandidates);
      expect(
        (iceCalls.first.params['candidate']
            as Map<String, dynamic>)['candidate'],
        'candidate:0',
      );
      expect(
        (iceCalls.last.params['candidate']
            as Map<String, dynamic>)['candidate'],
        'candidate:63',
      );
      await h.service.endCall();
      h.service.dismissEndedCall();

      // Ошибка отправки ICE после включения trickle.
      final h2 = await _createHarness();
      addTearDown(h2.dispose);
      h2.connection.requestHandler = (method, params) async {
        if (method == VideoCallService.methodIce) {
          throw StateError('ice send failed');
        }
        return <String, dynamic>{'ok': true};
      };
      await _startOutgoing(h2);
      final peer2 = h2.gatewayFactory.latest.peers.single;
      peer2.emitIce(
        WebRtcIceCandidate(candidate: 'candidate:late', sdpMid: '0'),
      );
      await _waitFor(
        () => h2.logs.any((line) => line.contains('передать ICE-кандидата')),
      );
      await h2.service.endCall();
    });

    test('входящий invite: disposed, закрытое соединение, валидация, busy и таймаут', () async {
      final h = await _createHarness();
      addTearDown(h.dispose);
      await h.service.dispose();
      final disposed = await h.service.handleIncomingInvite(
        h.connection,
        _validOfferParams('call-disposed'),
      );
      expect(disposed, <String, dynamic>{'ok': false, 'error': 'unavailable'});

      final h2 = await _createHarness();
      addTearDown(h2.dispose);
      h2.connection.closed = true;
      final closed = await h2.service.handleIncomingInvite(
        h2.connection,
        _validOfferParams('call-closed'),
      );
      expect(closed['error'], 'unavailable');
      h2.connection.closed = false;
      h2.connection.handshakeComplete = false;
      final notReady = await h2.service.handleIncomingInvite(
        h2.connection,
        _validOfferParams('call-not-ready'),
      );
      expect(notReady['error'], 'unavailable');
      h2.connection.handshakeComplete = true;

      final invalidName = await h2.service.handleIncomingInvite(
        h2.connection,
        <String, dynamic>{
          'callId': 'call-name',
          'name': 42,
          'offer': <String, dynamic>{'type': 'offer', 'sdp': 'v=0'},
        },
      );
      expect(invalidName['error'], 'invalid_params');

      // Пары имени: приоритет у имени сопряжённого устройства.
      h2.connection.peerInfo = SecurePeerInfo(
        deviceId: 'peer-1',
        name: 'Paired Phone',
        platform: 'android',
        ed25519PublicKey: Uint8List(32),
      );
      await _ringIncoming(h2, callId: 'call-1', name: 'Invite Name');
      expect(h2.service.currentCall?.peerName, 'Paired Phone');
      final busy = await h2.service.handleIncomingInvite(
        h2.connection,
        _validOfferParams('call-busy'),
      );
      expect(busy, <String, dynamic>{'ok': false, 'error': 'busy'});
      expect((await h2.service.loadHistory()).first.outcome, CallOutcome.busy);
      await h2.service.rejectCall();
      h2.service.dismissEndedCall();

      final h3 = await _createHarness(
        ringTimeout: const Duration(milliseconds: 30),
      );
      addTearDown(h3.dispose);
      await _ringIncoming(h3, callId: 'call-timeout', name: 'Invite Only');
      expect(h3.service.currentCall?.peerName, 'Invite Only');
      await _waitFor(
        () => h3.service.currentCall?.phase == VideoCallPhase.ended,
        timeout: const Duration(seconds: 3),
      );
      expect(h3.service.currentCall?.outcome, VideoCallOutcome.missed);
      expect(h3.service.currentCall?.error, 'Пропущен');
    });
  });

  group('VideoCallService: ручное согласование и состояние', () {
    test('acceptCall: закрытое соединение, ответы ошибок и catch', () async {
      final h = await _createHarness();
      addTearDown(h.dispose);
      await _ringIncoming(h, callId: 'call-closed');
      h.connection.closed = true;
      await h.service.acceptCall();
      expect(h.service.currentCall?.phase, VideoCallPhase.ended);
      expect(h.service.currentCall?.outcome, VideoCallOutcome.failed);
      expect(h.service.currentCall?.error, 'Соединение потеряно');
      h.service.dismissEndedCall();

      // Некорректный/пустой ошибками ответ на accept + ошибка flush ICE.
      final h2 = await _createHarness();
      addTearDown(h2.dispose);
      await _ringIncoming(h2, callId: 'call-reply');
      final queued = await h2.service.handleIncomingIce(
        h2.connection,
        <String, dynamic>{
          'callId': 'call-reply',
          'candidate': <String, dynamic>{
            'candidate': 'candidate:queued',
            'sdpMid': '0',
            'sdpMLineIndex': 0,
          },
        },
      );
      expect(queued['queued'], isTrue);
      h2.gatewayFactory.configure = (gateway) {
        gateway.peerConfigurator = (peer) => peer.failAddIceCandidate = true;
      };
      h2.connection.requestHandler = (method, params) async {
        if (method == VideoCallService.methodAccept) {
          return <String, dynamic>{'ok': false, 'error': 'busy'};
        }
        return <String, dynamic>{'ok': true};
      };
      await h2.service.acceptCall();
      expect(h2.service.currentCall?.phase, VideoCallPhase.ended);
      expect(h2.service.currentCall?.outcome, VideoCallOutcome.failed);
      expect(h2.service.currentCall?.error, 'busy');
      expect(
        h2.logs.any((line) => line.contains('применить ICE-кандидата')),
        isTrue,
      );
      h2.service.dismissEndedCall();

      // Пустая ошибка ответа → стандартный текст.
      h2.connection.requestHandler = (method, params) async {
        if (method == VideoCallService.methodAccept) {
          return <String, dynamic>{'ok': false};
        }
        return <String, dynamic>{'ok': true};
      };
      await _ringIncoming(h2, callId: 'call-reply-2');
      await h2.service.acceptCall();
      expect(h2.service.currentCall?.error, 'Вызов отклонён');
      h2.service.dismissEndedCall();

      // Исключение при согласовании → catch с media_error.
      final h3 = await _createHarness();
      addTearDown(h3.dispose);
      await _ringIncoming(h3, callId: 'call-negotiation');
      h3.gatewayFactory.configure = (gateway) {
        gateway.peerConfigurator = (peer) =>
            peer.failSetRemoteDescription = true;
      };
      await h3.service.acceptCall();
      expect(h3.service.currentCall?.phase, VideoCallPhase.ended);
      expect(h3.service.currentCall?.outcome, VideoCallOutcome.failed);
      expect(h3.service.currentCall?.error, 'Не удалось установить соединение');
      final endCall = h3.connection.calls
          .where((call) => call.method == VideoCallService.methodEnd)
          .toList();
      expect(endCall.single.params['reason'], 'media_error');

      // Успешный accept и применение очереди ICE.
      final h4 = await _createHarness();
      addTearDown(h4.dispose);
      await _ringIncoming(h4, callId: 'call-ok');
      await h4.service.handleIncomingIce(h4.connection, <String, dynamic>{
        'callId': 'call-ok',
        'candidate': <String, dynamic>{'candidate': 'candidate:ok'},
      });
      await h4.service.acceptCall();
      expect(h4.service.currentCall?.phase, VideoCallPhase.connecting);
      final peer = h4.gatewayFactory.latest.peers.single;
      expect(
        peer.addedIceCandidates.map((candidate) => candidate.candidate),
        contains('candidate:ok'),
      );
      expect(peer.remoteDescriptions.single.type, 'offer');
      expect(peer.localDescriptions.last.type, 'answer');
      await h4.service.endCall();
    });

    test(
      'handleIncomingAccept: валидация, peer null, ошибки и отмена',
      () async {
        final h = await _createHarness();
        addTearDown(h.dispose);
        expect(
          await h.service.handleIncomingAccept(h.connection, <String, dynamic>{
            'callId': '',
          }),
          <String, dynamic>{'ok': false, 'error': 'invalid_call_id'},
        );
        expect(
          await h.service.handleIncomingAccept(
            h.connection,
            _answerParams('unknown-call'),
          ),
          <String, dynamic>{'ok': false, 'error': 'no_call'},
        );

        await _startOutgoing(h);
        final callId = h.service.currentCall!.callId;
        final wrongPeer = _FakeConnection(remoteId: 'other-peer');
        expect(
          await h.service.handleIncomingAccept(
            wrongPeer,
            _answerParams(callId),
          ),
          <String, dynamic>{'ok': false, 'error': 'wrong_peer'},
        );
        final invalidAnswer = await h.service.handleIncomingAccept(
          h.connection,
          <String, dynamic>{
            'callId': callId,
            'answer': <String, dynamic>{'type': 'answer', 'sdp': ''},
          },
        );
        expect(invalidAnswer['error'], 'invalid_answer');
        expect(h.service.currentCall?.phase, VideoCallPhase.ended);
        h.service.dismissEndedCall();

        final hBad = await _createHarness();
        addTearDown(hBad.dispose);
        await _startOutgoing(hBad);
        final badId = hBad.service.currentCall!.callId;
        final tooLarge = await hBad.service.handleIncomingAccept(
          hBad.connection,
          <String, dynamic>{
            'callId': badId,
            'answer': <String, dynamic>{
              'type': 'answer',
              'sdp': 'x' * (VideoCallService.maxSdpLength + 1),
            },
          },
        );
        expect(tooLarge['error'], 'answer_too_large');
        hBad.service.dismissEndedCall();

        // peer == null во время запроса разрешений.
        final h2 = await _createHarness();
        addTearDown(h2.dispose);
        final permissionGate = Completer<void>();
        h2.permissions.gate = permissionGate;
        final pendingCall = _startOutgoing(h2);
        final pendingId = h2.service.currentCall!.callId;
        final noPeer = await h2.service.handleIncomingAccept(
          h2.connection,
          _answerParams(pendingId),
        );
        expect(noPeer, <String, dynamic>{'ok': false, 'error': 'no_peer'});
        expect(h2.service.currentCall?.phase, VideoCallPhase.ended);
        expect(h2.service.currentCall?.outcome, VideoCallOutcome.failed);
        expect(h2.service.currentCall?.error, 'Соединение потеряно');
        permissionGate.complete();
        await pendingCall;

        // Терминальное состояние во время setRemoteDescription.
        final h3 = await _createHarness();
        addTearDown(h3.dispose);
        await _startOutgoing(h3);
        final peer3 = h3.gatewayFactory.latest.peers.single;
        final gate3 = Completer<void>();
        peer3.setRemoteDescriptionGate = gate3;
        final id3 = h3.service.currentCall!.callId;
        final acceptFuture = h3.service.handleIncomingAccept(
          h3.connection,
          _answerParams(id3),
        );
        await _waitFor(() => peer3.setRemoteDescriptionStarted);
        await h3.service.endCall();
        gate3.complete();
        final terminalReply = await acceptFuture;
        expect(terminalReply, <String, dynamic>{
          'ok': false,
          'error': 'no_call',
        });

        // Исключение при setRemoteDescription.
        final h4 = await _createHarness();
        addTearDown(h4.dispose);
        await _startOutgoing(h4);
        final peer4 = h4.gatewayFactory.latest.peers.single;
        peer4.failSetRemoteDescription = true;
        final id4 = h4.service.currentCall!.callId;
        final failedReply = await h4.service.handleIncomingAccept(
          h4.connection,
          _answerParams(id4),
        );
        expect(failedReply, <String, dynamic>{
          'ok': false,
          'error': 'negotiation_failed',
        });
        expect(h4.service.currentCall?.outcome, VideoCallOutcome.failed);
        expect(
          h4.service.currentCall?.error,
          'Не удалось установить соединение',
        );
        final endCall = h4.connection.calls
            .where((call) => call.method == VideoCallService.methodEnd)
            .toList();
        expect(endCall.single.params['reason'], 'media_error');

        // Успешный accept и переход в connecting.
        final h5 = await _createHarness();
        addTearDown(h5.dispose);
        await _startOutgoing(h5);
        await _acceptOutgoingToConnecting(h5);
        expect(h5.service.currentCall?.phase, VideoCallPhase.connecting);
        final peer5 = h5.gatewayFactory.latest.peers.single;
        expect(peer5.remoteDescriptions.single.type, 'answer');
        await h5.service.endCall();
      },
    );

    test(
      'reject/end/ice: валидация, wrong_peer, ended и лимит кандидатов',
      () async {
        final h = await _createHarness();
        addTearDown(h.dispose);
        expect(
          await h.service.handleIncomingReject(h.connection, <String, dynamic>{
            'callId': '',
          }),
          <String, dynamic>{'ok': false, 'error': 'invalid_call_id'},
        );
        expect(
          await h.service.handleIncomingReject(h.connection, <String, dynamic>{
            'callId': 'unknown-call',
          }),
          <String, dynamic>{'ok': false, 'error': 'no_call'},
        );
        expect(
          await h.service.handleIncomingIce(h.connection, <String, dynamic>{
            'callId': '',
          }),
          <String, dynamic>{'ok': false, 'error': 'invalid_call_id'},
        );
        expect(
          await h.service.handleIncomingIce(h.connection, <String, dynamic>{
            'callId': 'unknown-call',
          }),
          <String, dynamic>{'ok': false, 'error': 'no_call'},
        );
        expect(
          await h.service.handleIncomingEnd(h.connection, <String, dynamic>{
            'callId': '',
          }),
          <String, dynamic>{'ok': false, 'error': 'invalid_call_id'},
        );
        expect(
          await h.service.handleIncomingEnd(h.connection, <String, dynamic>{
            'callId': 'unknown-call',
          }),
          <String, dynamic>{'ok': false, 'error': 'no_call'},
        );

        await _startOutgoing(h);
        final callId = h.service.currentCall!.callId;
        final wrongPeer = _FakeConnection(remoteId: 'other-peer');
        expect(
          await h.service.handleIncomingReject(wrongPeer, <String, dynamic>{
            'callId': callId,
            'reason': 'declined',
          }),
          <String, dynamic>{'ok': false, 'error': 'wrong_peer'},
        );
        expect(
          await h.service.handleIncomingReject(h.connection, <String, dynamic>{
            'callId': callId,
            'reason': 123,
          }),
          <String, dynamic>{'ok': false, 'error': 'invalid_params'},
        );
        expect(
          await h.service.handleIncomingReject(h.connection, <String, dynamic>{
            'callId': callId,
            'reason': 'x' * 70,
          }),
          <String, dynamic>{'ok': false, 'error': 'invalid_params'},
        );
        expect(
          await h.service.handleIncomingIce(h.connection, <String, dynamic>{
            'callId': callId,
            'restart': true,
            'offer': <String, dynamic>{'type': 'offer', 'sdp': 'v=0'},
          }),
          <String, dynamic>{'ok': false, 'error': 'no_call'},
        );
        expect(
          await h.service.handleIncomingEnd(wrongPeer, <String, dynamic>{
            'callId': callId,
            'reason': 'ended',
          }),
          <String, dynamic>{'ok': false, 'error': 'wrong_peer'},
        );
        expect(
          await h.service.handleIncomingEnd(h.connection, <String, dynamic>{
            'callId': callId,
            'reason': 77,
          }),
          <String, dynamic>{'ok': false, 'error': 'invalid_params'},
        );
        expect(
          await h.service.handleIncomingReject(h.connection, <String, dynamic>{
            'callId': callId,
            'reason': 'declined',
          }),
          <String, dynamic>{'ok': true},
        );
        expect(h.service.currentCall?.phase, VideoCallPhase.ended);
        expect(h.service.currentCall?.outcome, VideoCallOutcome.rejected);
        expect(
          await h.service.handleIncomingReject(h.connection, <String, dynamic>{
            'callId': callId,
            'reason': 'declined',
          }),
          <String, dynamic>{'ok': true},
        );
        expect(
          await h.service.handleIncomingIce(h.connection, <String, dynamic>{
            'callId': callId,
            'candidate': <String, dynamic>{'candidate': 'candidate:late'},
          }),
          <String, dynamic>{'ok': false, 'error': 'no_call'},
        );
        expect(
          await h.service.handleIncomingEnd(h.connection, <String, dynamic>{
            'callId': callId,
            'reason': 'ended',
          }),
          <String, dynamic>{'ok': true},
        );
        h.service.dismissEndedCall();

        // Входящий звонок: reject не для outgoing, лимит 64 кандидатов,
        // невалидный usernameFragment.
        final h2 = await _createHarness();
        addTearDown(h2.dispose);
        await _ringIncoming(h2, callId: 'call-incoming');
        expect(
          await h2.service.handleIncomingReject(
            h2.connection,
            <String, dynamic>{'callId': 'call-incoming', 'reason': 'busy'},
          ),
          <String, dynamic>{'ok': false, 'error': 'no_call'},
        );
        final badUfrag = await h2.service.handleIncomingIce(
          h2.connection,
          <String, dynamic>{
            'callId': 'call-incoming',
            'candidate': <String, dynamic>{
              'candidate': 'candidate:1',
              'usernameFragment': 'u' * 300,
            },
          },
        );
        expect(badUfrag['error'], 'invalid_candidate');
        final badIndex = await h2.service.handleIncomingIce(
          h2.connection,
          <String, dynamic>{
            'callId': 'call-incoming',
            'candidate': <String, dynamic>{
              'candidate': 'candidate:1',
              'sdpMLineIndex': 999,
            },
          },
        );
        expect(badIndex['error'], 'invalid_candidate');
        for (var i = 0; i < VideoCallService.maxPendingIceCandidates; i++) {
          final reply = await h2.service.handleIncomingIce(
            h2.connection,
            <String, dynamic>{
              'callId': 'call-incoming',
              'candidate': <String, dynamic>{'candidate': 'candidate:$i'},
            },
          );
          expect(reply['ok'], isTrue);
          expect(reply['queued'], isTrue);
        }
        final overflow = await h2.service.handleIncomingIce(
          h2.connection,
          <String, dynamic>{
            'callId': 'call-incoming',
            'candidate': <String, dynamic>{'candidate': 'candidate:overflow'},
          },
        );
        expect(overflow, <String, dynamic>{
          'ok': false,
          'error': 'too_many_candidates',
        });
      },
    );

    test(
      'handleIncomingIce: restart, negotiation, ошибки и terminal',
      () async {
        final h = await _createHarness();
        addTearDown(h.dispose);
        final permissionGate = Completer<void>();
        h.permissions.gate = permissionGate;
        await _ringIncoming(h, callId: 'call-restart');
        final acceptFuture = h.service.acceptCall();
        await _waitFor(
          () => h.service.currentCall?.phase == VideoCallPhase.connecting,
        );
        final noPeer = await h.service.handleIncomingIce(
          h.connection,
          <String, dynamic>{
            'callId': 'call-restart',
            'restart': true,
            'offer': <String, dynamic>{'type': 'offer', 'sdp': 'v=0 restart'},
          },
        );
        expect(noPeer, <String, dynamic>{'ok': false, 'error': 'no_peer'});
        permissionGate.complete();
        await acceptFuture;
        expect(h.service.currentCall?.phase, VideoCallPhase.connecting);
        final peer = h.gatewayFactory.latest.peers.single;

        final invalidOffer = await h.service.handleIncomingIce(
          h.connection,
          <String, dynamic>{
            'callId': 'call-restart',
            'restart': true,
            'offer': 'not-map',
          },
        );
        expect(invalidOffer['error'], 'invalid_offer');

        peer.createAnswerSdp = 'x' * (VideoCallService.maxSdpLength + 1);
        final tooLarge = await h.service.handleIncomingIce(
          h.connection,
          <String, dynamic>{
            'callId': 'call-restart',
            'restart': true,
            'offer': <String, dynamic>{'type': 'offer', 'sdp': 'v=0 big'},
          },
        );
        expect(tooLarge, <String, dynamic>{
          'ok': false,
          'error': 'answer_too_large',
        });
        peer.createAnswerSdp = null;

        peer.failSetRemoteDescription = true;
        final failed = await h.service.handleIncomingIce(
          h.connection,
          <String, dynamic>{
            'callId': 'call-restart',
            'restart': true,
            'offer': <String, dynamic>{'type': 'offer', 'sdp': 'v=0 fail'},
          },
        );
        expect(failed, <String, dynamic>{
          'ok': false,
          'error': 'negotiation_failed',
        });
        peer.failSetRemoteDescription = false;

        final success = await h.service.handleIncomingIce(
          h.connection,
          <String, dynamic>{
            'callId': 'call-restart',
            'restart': true,
            'route': 'cloud',
            'offer': <String, dynamic>{'type': 'offer', 'sdp': 'v=0 restart'},
          },
        );
        expect(success['ok'], isTrue);
        expect(success['answer'], isA<Map<String, dynamic>>());
        expect(h.service.currentCall?.route, VideoCallRoute.cloud);

        // Терминальное состояние во время setLocalDescription.
        final gate = Completer<void>();
        peer.setLocalDescriptionGate = gate;
        peer.setLocalDescriptionStarted = false;
        final restartFuture = h.service.handleIncomingIce(
          h.connection,
          <String, dynamic>{
            'callId': 'call-restart',
            'restart': true,
            'offer': <String, dynamic>{'type': 'offer', 'sdp': 'v=0 wait'},
          },
        );
        await _waitFor(() => peer.setLocalDescriptionStarted);
        await h.service.endCall();
        gate.complete();
        final terminal = await restartFuture;
        expect(terminal, <String, dynamic>{'ok': false, 'error': 'no_call'});

        // ice_failed при ошибке addIceCandidate в активном звонке.
        final h2 = await _createHarness();
        addTearDown(h2.dispose);
        await _makeActive(h2);
        final peer2 = h2.gatewayFactory.latest.peers.single;
        peer2.failAddIceCandidate = true;
        final iceFailed = await h2.service.handleIncomingIce(
          h2.connection,
          <String, dynamic>{
            'callId': h2.service.currentCall!.callId,
            'candidate': <String, dynamic>{'candidate': 'candidate:fail'},
          },
        );
        expect(iceFailed, <String, dynamic>{
          'ok': false,
          'error': 'ice_failed',
        });
      },
    );

    test('notifications: события, onError, onDone и ошибки потока', () async {
      final h = await _createHarness();
      addTearDown(h.dispose);
      h.service.handleIncomingCallEvent(h.connection, <String, dynamic>{
        'event': 'chat_message',
        'data': <String, dynamic>{'text': 'hi'},
      });
      h.service.handleIncomingCallEvent(h.connection, <String, dynamic>{
        'event': 'video_call_end',
        'data': 'bad-data',
      });
      h.service.handleIncomingCallEvent(h.connection, <String, dynamic>{
        'event': 'video_call_unknown',
        'data': <String, dynamic>{},
      });
      h.service.handleIncomingCallEvent(h.connection, <String, dynamic>{
        'event': 'video_call_ice',
        'data': <String, dynamic>{
          'callId': 'missing-call',
          'candidate': <String, dynamic>{'candidate': 'candidate:1'},
        },
      });
      h.service.handleIncomingCallEvent(h.connection, <String, dynamic>{
        'event': 'video_call_end',
        'data': <String, dynamic>{'callId': 'missing-call'},
      });
      await Future<void>.delayed(Duration.zero);

      await _makeActive(h);
      final callId = h.service.currentCall!.callId;
      h.connection.pushError(StateError('notification stream error'));
      h.connection.pushNotificationEvent(
        VideoCallService.methodIce,
        <String, dynamic>{
          'callId': callId,
          'candidate': <String, dynamic>{'candidate': 'candidate:notify'},
        },
      );
      final peer = h.gatewayFactory.latest.peers.single;
      await _waitFor(
        () => peer.addedIceCandidates.any(
          (candidate) => candidate.candidate == 'candidate:notify',
        ),
      );
      h.connection.pushNotificationEvent(
        VideoCallService.methodEnd,
        <String, dynamic>{'callId': callId, 'reason': 'ended'},
      );
      await _waitFor(
        () => h.service.currentCall?.phase == VideoCallPhase.ended,
      );
      expect(h.service.currentCall?.outcome, VideoCallOutcome.ended);
      expect(h.service.currentCall?.error, isNull);
      h.service.dismissEndedCall();

      // onDone активного звонка → ended.
      final h2 = await _createHarness();
      addTearDown(h2.dispose);
      await _makeActive(h2);
      await h2.connection.closeNotifications();
      await _waitFor(
        () => h2.service.currentCall?.phase == VideoCallPhase.ended,
      );
      expect(h2.service.currentCall?.outcome, VideoCallOutcome.ended);
      expect(h2.service.currentCall?.error, 'Соединение потеряно');

      // onDone до установления соединения → failed.
      final h3 = await _createHarness();
      addTearDown(h3.dispose);
      await _startOutgoing(h3);
      await h3.connection.closeNotifications();
      await _waitFor(
        () => h3.service.currentCall?.phase == VideoCallPhase.ended,
      );
      expect(h3.service.currentCall?.outcome, VideoCallOutcome.failed);
      expect(h3.service.currentCall?.error, 'Соединение потеряно');

      // Поток уведомлений недоступен: исключение подавляется.
      final h4 = await _createHarness(
        connection: _FakeConnection()..throwOnNotifications = true,
      );
      addTearDown(h4.dispose);
      final call = await _startOutgoing(h4);
      expect(call.phase, VideoCallPhase.outgoingRinging);
      await h4.service.endCall();
    });

    test(
      'управление звонком: mute/camera/speaker/switch/minimize и ошибки',
      () async {
        final h = await _createHarness();
        addTearDown(h.dispose);
        await _makeActive(h);
        final peer = h.gatewayFactory.latest.peers.single;
        final callId = h.service.currentCall!.callId;

        await h.service.toggleMute();
        expect(h.service.currentCall?.muted, isTrue);
        expect(peer.mutedValues, <bool>[true]);
        await h.service.toggleMute();
        expect(h.service.currentCall?.muted, isFalse);
        expect(peer.mutedValues, <bool>[true, false]);
        await h.service.setMuted(false);
        expect(peer.mutedValues.length, 2);
        peer.failSetMuted = true;
        await h.service.setMuted(true);
        expect(h.service.currentCall?.muted, isFalse);
        expect(
          h.logs.any((line) => line.contains('переключить микрофон')),
          isTrue,
        );
        peer.failSetMuted = false;

        await h.service.setCameraEnabled(false);
        expect(h.service.currentCall?.cameraEnabled, isFalse);
        expect(peer.cameraEnabledValues, <bool>[false]);
        await h.service.setCameraEnabled(false);
        expect(peer.cameraEnabledValues.length, 1);
        peer.failSetCameraEnabled = true;
        await h.service.setCameraEnabled(true);
        expect(h.service.currentCall?.cameraEnabled, isFalse);
        expect(
          h.logs.any((line) => line.contains('переключить камеру')),
          isTrue,
        );
        peer.failSetCameraEnabled = false;

        expect(await h.service.switchCamera(), isTrue);
        expect(h.service.currentCall?.frontCamera, isFalse);
        expect(await h.service.switchCamera(), isTrue);
        expect(h.service.currentCall?.frontCamera, isTrue);
        peer.switchCameraResult = false;
        expect(await h.service.switchCamera(), isFalse);
        expect(h.service.currentCall?.frontCamera, isTrue);
        peer.switchCameraResult = true;
        peer.failSwitchCamera = true;
        expect(await h.service.switchCamera(), isFalse);
        peer.failSwitchCamera = false;
        expect(peer.switchCameraCount, 4);

        await h.service.setSpeaker(true);
        expect(h.service.currentCall?.speakerOn, isTrue);
        expect(peer.speakerValues, <bool>[true]);
        peer.failSetSpeaker = true;
        await h.service.setSpeaker(false);
        expect(h.service.currentCall?.speakerOn, isFalse);
        expect(
          h.logs.any((line) => line.contains('переключить динамик')),
          isTrue,
        );
        peer.failSetSpeaker = false;

        h.service.toggleMinimize();
        expect(h.service.currentCall?.minimized, isTrue);
        h.service.toggleMinimize();
        expect(h.service.currentCall?.minimized, isFalse);

        peer.emitConnection(WebRtcConnectionState.disconnected);
        peer.emitConnection(WebRtcConnectionState.newState);
        peer.emitConnection(WebRtcConnectionState.connecting);
        peer.emitConnection(WebRtcConnectionState.closed);
        expect(
          h.logs.any((line) => line.contains('соединение нестабильно')),
          isTrue,
        );
        expect(h.service.currentCall?.phase, VideoCallPhase.active);

        h.clock.advance(const Duration(seconds: 7));
        await h.service.endCall();
        expect(h.service.currentCall?.phase, VideoCallPhase.ended);
        expect(h.service.currentCall?.outcome, VideoCallOutcome.ended);
        expect(h.service.currentCall?.error, isNull);
        expect(h.service.currentCall?.callId, callId);
        final history = await h.service.loadHistory();
        expect(history.first.outcome, CallOutcome.ended);
        expect(history.first.durationMs, greaterThanOrEqualTo(7000));
        await h.service.toggleMute();
        expect(await h.service.switchCamera(), isFalse);
        await h.service.setSpeaker(true);
        h.service.toggleMinimize();
        h.service.dismissEndedCall();
        expect(h.service.currentCall, isNull);
        await h.service.handleNetworkChange(VideoCallRoute.cloud);
      },
    );

    test(
      'handleNetworkChange: маршрут, renegotiation, ошибки и terminal',
      () async {
        // Смена маршрута до соединения: только обновляется route.
        final h = await _createHarness();
        addTearDown(h.dispose);
        await _startOutgoing(h);
        await h.service.handleNetworkChange(VideoCallRoute.cloud);
        expect(h.service.currentCall?.route, VideoCallRoute.cloud);
        expect(h.gatewayFactory.latest.peers.single.restartIceCount, 0);
        await h.service.endCall();

        // Успешный ICE restart на активном звонке.
        final h2 = await _createHarness();
        addTearDown(h2.dispose);
        await _makeActive(h2);
        final peer2 = h2.gatewayFactory.latest.peers.single;
        await h2.service.handleNetworkChange(VideoCallRoute.cloud);
        expect(h2.service.currentCall?.phase, VideoCallPhase.active);
        expect(h2.service.currentCall?.route, VideoCallRoute.cloud);
        expect(peer2.restartIceCount, 1);
        expect(peer2.createOfferStarted, isTrue);
        expect(peer2.remoteDescriptions.last.type, 'answer');
        expect(
          h2.connection.calls.any(
            (call) =>
                call.method == VideoCallService.methodIce &&
                call.params['restart'] == true &&
                call.params['route'] == 'cloud',
          ),
          isTrue,
        );
        expect(h2.logs.any((line) => line.contains('ICE перезапущен')), isTrue);

        // Ответ renegotiation с ошибкой → завершение звонка.
        final h3 = await _createHarness();
        addTearDown(h3.dispose);
        await _makeActive(h3);
        h3.connection.requestHandler = (method, params) async {
          if (method == VideoCallService.methodIce &&
              params['restart'] == true) {
            return <String, dynamic>{'ok': false};
          }
          return <String, dynamic>{'ok': true};
        };
        await h3.service.handleNetworkChange(VideoCallRoute.cloud);
        expect(h3.service.currentCall?.phase, VideoCallPhase.ended);
        expect(h3.service.currentCall?.outcome, VideoCallOutcome.failed);
        expect(h3.service.currentCall?.error, 'Соединение потеряно');
        final endCall3 = h3.connection.calls
            .where((call) => call.method == VideoCallService.methodEnd)
            .toList();
        expect(endCall3.last.params['reason'], 'renegotiation_failed');
        h3.service.dismissEndedCall();

        // Исключение peer.restartIce → завершение звонка.
        final h4 = await _createHarness();
        addTearDown(h4.dispose);
        await _makeActive(h4);
        final peer4 = h4.gatewayFactory.latest.peers.single;
        peer4.failRestartIce = true;
        await h4.service.handleNetworkChange(VideoCallRoute.cloud);
        expect(h4.service.currentCall?.phase, VideoCallPhase.ended);
        expect(h4.service.currentCall?.outcome, VideoCallOutcome.failed);
        expect(h4.service.currentCall?.error, 'Соединение потеряно');
        final endCall4 = h4.connection.calls
            .where((call) => call.method == VideoCallService.methodEnd)
            .toList();
        expect(endCall4.last.params['reason'], 'renegotiation_failed');

        expect(h.service.currentCall?.callId, isNotNull);
      },
    );

    test('журнал: KV не-список и пустые значения', () async {
      final h = await _createHarness();
      addTearDown(h.dispose);
      expect(await h.service.loadHistory(), isEmpty);
      await h.db.setKv(KvKeys.callHistory, '{"not":"list"}');
      expect(await h.service.loadHistory(), isEmpty);
      await h.db.setKv(
        KvKeys.callHistory,
        jsonEncode(<dynamic>[
          'bad',
          <String, dynamic>{'callId': ''},
        ]),
      );
      expect(await h.service.loadHistory(), isEmpty);
      final now = DateTime.utc(2026, 1, 2, 10);
      await h.service.addHistory(
        CallHistoryEntry(
          id: 'entry-1',
          callId: 'call-1',
          peerId: 'peer-1',
          peerName: 'Phone',
          incoming: false,
          outcome: CallOutcome.busy,
          startedAt: now,
          endedAt: now,
          durationMs: 0,
          kind: CallKind.video,
        ),
      );
      final loaded = await h.service.loadHistory();
      expect(loaded.single.kind, CallKind.video);
      expect(loaded.single.outcome, CallOutcome.busy);
      await h.service.clearHistory();
      expect(await h.service.loadHistory(), isEmpty);
    });
  });
}
