/// Абстракция WebRTC для видеозвонков 1:1 и её продуктовая реализация на
/// `flutter_webrtc` (Android / Windows).
///
/// Медиа передаётся через DTLS-SRTP, signaling идёт отдельно поверх E2EE-канала
/// `SecureConnection` (см. `video_call_service.dart`). Слой абстракции позволяет
/// подменять WebRTC в тестах: fake-шлюз не вызывает platform channels, а
/// UI-рендерер создаётся через [WebRtcVideoSink] (в тестах — заглушка).
///
/// Ограничения среды: физический E2E Windows↔Android и реальный TURN-сервер
/// требуют устройств с камерами и сетевого стенда; здесь покрыты конфигурация
/// ICE/DTLS, signaling и состояния, а нативный стек используется в
/// [DeviceWebRtcGateway].
library;

import 'package:flutter/widgets.dart' show Widget, SizedBox;
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../../core/utils/native_bridge.dart';

/// Ошибка WebRTC-слоя. Текст не содержит SDP, ICE-кандидатов и адресов.
class WebRtcException implements Exception {
  const WebRtcException(this.message);

  final String message;

  @override
  String toString() => 'WebRtcException: $message';
}

/// Нормализованное состояние соединения WebRTC (не зависит от платформы).
enum WebRtcConnectionState {
  newState,
  connecting,
  connected,
  disconnected,
  failed,
  closed,
}

/// ICE-сервер (STUN/TURN) из конфигурации видеозвонка.
class WebRtcIceServer {
  const WebRtcIceServer({required this.urls, this.username, this.credential});

  final List<String> urls;
  final String? username;
  final String? credential;

  /// Преобразование в формат `RTCPeerConnection` (`urls`/`username`/`credential`).
  Map<String, dynamic> toRtcIceServer() {
    return <String, dynamic>{
      'urls': urls.length == 1 ? urls.first : List<String>.from(urls),
      if (username != null && username!.isNotEmpty) 'username': username,
      if (credential != null && credential!.isNotEmpty)
        'credential': credential,
    };
  }
}

/// Конфигурация одного WebRTC-соединения.
class WebRtcConfiguration {
  const WebRtcConfiguration({
    this.iceServers = const <WebRtcIceServer>[],
    this.relayOnly = false,
    this.video = true,
  });

  final List<WebRtcIceServer> iceServers;

  /// Принудительный relay через TURN (`iceTransportPolicy: relay`).
  final bool relayOnly;

  /// Запрашивать ли видеотрек (иначе только аудио).
  final bool video;

  /// Конфигурация для `createPeerConnection`.
  ///
  /// `sdpSemantics: unified-plan` нужен для `onTrack`, `addTrack` и
  /// `RTCRtpSender.replaceTrack` на Android и Windows.
  Map<String, dynamic> toRtcConfiguration() {
    return <String, dynamic>{
      'iceServers': iceServers
          .map((server) => server.toRtcIceServer())
          .toList(growable: false),
      'iceTransportPolicy': relayOnly ? 'relay' : 'all',
      'sdpSemantics': 'unified-plan',
    };
  }
}

/// SDP-описание сессии (offer/answer) для signaling.
class WebRtcSessionDescription {
  const WebRtcSessionDescription({required this.type, required this.sdp});

  final String type;
  final String sdp;

  Map<String, dynamic> toJson() {
    return <String, dynamic>{'type': type, 'sdp': sdp};
  }

  /// Разбирает описание из JSON-карты signaling; `null` при неверных типах.
  static WebRtcSessionDescription? tryParse(dynamic raw) {
    if (raw is! Map) {
      return null;
    }
    final type = raw['type'];
    final sdp = raw['sdp'];
    if (type is! String || sdp is! String) {
      return null;
    }
    if (type.trim().isEmpty || sdp.trim().isEmpty) {
      return null;
    }
    return WebRtcSessionDescription(type: type, sdp: sdp);
  }
}

/// ICE-кандидат для trickle-обмена через signaling.
class WebRtcIceCandidate {
  const WebRtcIceCandidate({
    required this.candidate,
    this.sdpMid,
    this.sdpMLineIndex,
    this.usernameFragment,
  });

  final String candidate;
  final String? sdpMid;
  final int? sdpMLineIndex;
  final String? usernameFragment;

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'candidate': candidate,
      if (sdpMid != null) 'sdpMid': sdpMid,
      if (sdpMLineIndex != null) 'sdpMLineIndex': sdpMLineIndex,
      if (usernameFragment != null && usernameFragment!.isNotEmpty)
        'usernameFragment': usernameFragment,
    };
  }

  /// Разбирает кандидата из JSON-карты signaling; `null` при неверных типах.
  static WebRtcIceCandidate? tryParse(dynamic raw) {
    if (raw is! Map) {
      return null;
    }
    final candidate = raw['candidate'];
    if (candidate is! String || candidate.trim().isEmpty) {
      return null;
    }
    final rawMid = raw['sdpMid'];
    if (rawMid != null && rawMid is! String) {
      return null;
    }
    final rawIndex = raw['sdpMLineIndex'];
    if (rawIndex != null && rawIndex is! num) {
      return null;
    }
    final rawUfrag = raw['usernameFragment'];
    if (rawUfrag != null && rawUfrag is! String) {
      return null;
    }
    return WebRtcIceCandidate(
      candidate: candidate,
      sdpMid: rawMid as String?,
      sdpMLineIndex: rawIndex is num ? rawIndex.toInt() : null,
      usernameFragment: rawUfrag as String?,
    );
  }
}

/// Абстракция медиатрека (аудио/видео) для управления из сервиса и тестов.
abstract class WebRtcMediaTrack {
  String get id;
  String get kind;
  bool get enabled;
  set enabled(bool value);
  bool get stopped;
  Future<void> stop();
}

/// Абстракция медиапотока (локального или удалённого).
abstract class WebRtcMediaStream {
  String get id;
  List<WebRtcMediaTrack> get tracks;
  List<WebRtcMediaTrack> get audioTracks;
  List<WebRtcMediaTrack> get videoTracks;
}

/// Рендерер видеопотока, не зависящий от платформы.
///
/// Продуктовая реализация оборачивает `RTCVideoRenderer`/`RTCVideoView`,
/// тестовая — возвращает виджет-заглушку и не вызывает platform channels.
abstract class WebRtcVideoSink {
  Future<void> initialize();
  void bind(WebRtcMediaStream? stream);
  bool get hasStream;
  Widget buildView({bool mirror = false});
  Future<void> dispose();
}

/// Один WebRTC peer connection с локальными медиа и обработчиками событий.
abstract class WebRtcPeer {
  WebRtcMediaStream? get localStream;
  WebRtcMediaStream? get remoteStream;

  /// Локальный ICE-кандидат для отправки собеседнику через signaling.
  void Function(WebRtcIceCandidate candidate)? onIceCandidate;

  /// Получен удалённый медиапоток (unified-plan `onTrack`).
  void Function(WebRtcMediaStream stream)? onTrack;

  /// Изменилось состояние соединения/ICE.
  void Function(WebRtcConnectionState state)? onConnectionState;

  /// Захватывает локальные медиа (камера/микрофон) и добавляет треки в PC.
  Future<void> startLocalMedia({bool video = true});

  Future<WebRtcSessionDescription> createOffer();

  Future<WebRtcSessionDescription> createAnswer();

  Future<void> setLocalDescription(WebRtcSessionDescription description);

  Future<void> setRemoteDescription(WebRtcSessionDescription description);

  Future<void> addIceCandidate(WebRtcIceCandidate candidate);

  /// Перезапуск ICE (после смены сети/маршрута).
  Future<void> restartIce();

  Future<void> setMuted(bool muted);

  Future<void> setCameraEnabled(bool enabled);

  /// Переключение фронтальной/основной камеры; `false` — не удалось.
  Future<bool> switchCamera();

  Future<void> setSpeaker(bool enabled);

  /// Останавливает все локальные/удалённые треки, закрывает PC и рендереры.
  Future<void> close();
}

/// Фабрика WebRTC-пиров и видеорендереров (подменяется в тестах).
abstract class WebRtcGateway {
  Future<WebRtcPeer> createPeer(WebRtcConfiguration configuration);

  WebRtcVideoSink createVideoSink();

  /// Закрывает все созданные пиры и освобождает ресурсы шлюза.
  Future<void> dispose();
}

/// ICE-серверы по умолчанию: публичный STUN для NAT; TURN добавляется
/// конфигурацией облака/релея (URL, username, credential).
const List<WebRtcIceServer> defaultVideoIceServers = <WebRtcIceServer>[
  WebRtcIceServer(urls: <String>['stun:stun.l.google.com:19302']),
];

// -----------------------------------------------------------------------------
// Продуктовая реализация на flutter_webrtc
// -----------------------------------------------------------------------------

class _DeviceMediaTrack implements WebRtcMediaTrack {
  _DeviceMediaTrack(this._track);

  final MediaStreamTrack _track;
  bool _stopped = false;

  @override
  String get id => _track.id ?? '';

  @override
  String get kind => _track.kind ?? '';

  @override
  bool get enabled => _track.enabled;

  @override
  set enabled(bool value) {
    if (_stopped) {
      return;
    }
    _track.enabled = value;
  }

  @override
  bool get stopped => _stopped;

  @override
  Future<void> stop() async {
    if (_stopped) {
      return;
    }
    _stopped = true;
    try {
      await _track.stop();
    } catch (_) {
      // Остановка уже завершённого трека не должна ломать уборку ресурсов.
    }
  }
}

class _DeviceMediaStream implements WebRtcMediaStream {
  _DeviceMediaStream(this.stream)
    : _tracks = stream
          .getTracks()
          .map<_DeviceMediaTrack>(_DeviceMediaTrack.new)
          .toList(growable: false);

  final MediaStream stream;
  final List<_DeviceMediaTrack> _tracks;

  @override
  String get id => stream.id;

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

  Future<void> stopAllTracks() async {
    for (final track in _tracks) {
      await track.stop();
    }
  }

  Future<void> disposeStream() async {
    try {
      await stream.dispose();
    } catch (_) {
      // Поток мог быть уже освобождён нативным стеком.
    }
  }
}

class _DeviceWebRtcVideoSink implements WebRtcVideoSink {
  RTCVideoRenderer? _renderer;
  WebRtcMediaStream? _boundStream;
  bool _disposed = false;

  @override
  bool get hasStream => !_disposed && _renderer != null && _boundStream != null;

  @override
  Future<void> initialize() async {
    if (_disposed || _renderer != null) {
      return;
    }
    final renderer = RTCVideoRenderer();
    try {
      await renderer.initialize();
    } catch (_) {
      try {
        await renderer.dispose();
      } catch (_) {}
      return;
    }
    if (_disposed) {
      try {
        await renderer.dispose();
      } catch (_) {}
      return;
    }
    _renderer = renderer;
    _applyBoundStream();
  }

  void _applyBoundStream() {
    final renderer = _renderer;
    if (renderer == null || _disposed) {
      return;
    }
    final bound = _boundStream;
    MediaStream? nativeStream;
    if (bound is _DeviceMediaStream) {
      nativeStream = bound.stream;
    }
    try {
      renderer.srcObject = nativeStream;
    } catch (_) {
      // Рендерер мог ещё не получить textureId — повторим при следующем bind.
    }
  }

  @override
  void bind(WebRtcMediaStream? stream) {
    if (_disposed) {
      return;
    }
    _boundStream = stream;
    _applyBoundStream();
  }

  @override
  Widget buildView({bool mirror = false}) {
    final renderer = _renderer;
    if (renderer == null || _boundStream == null) {
      return const SizedBox.expand();
    }
    return RTCVideoView(
      renderer,
      mirror: mirror,
      objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
      placeholderBuilder: (_) => const SizedBox.expand(),
    );
  }

  @override
  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _boundStream = null;
    final renderer = _renderer;
    _renderer = null;
    if (renderer == null) {
      return;
    }
    try {
      renderer.srcObject = null;
    } catch (_) {}
    try {
      await renderer.dispose();
    } catch (_) {}
  }
}

/// Продуктовый шлюз WebRTC на `flutter_webrtc` (Android / Windows).
///
/// `createPeerConnection` получает ICE-серверы и `iceTransportPolicy` из
/// [WebRtcConfiguration]; локальные медиа захватываются через `getUserMedia`,
/// треки добавляются `addTrack`, при завершении все треки останавливаются.
/// В тестах не используется (платформенные каналы недоступны).
class DeviceWebRtcGateway implements WebRtcGateway {
  DeviceWebRtcGateway({
    this.defaultIceServers = defaultVideoIceServers,
    this.defaultRelayOnly = false,
  });

  /// ICE-серверы, если сервис не передал собственные.
  final List<WebRtcIceServer> defaultIceServers;
  final bool defaultRelayOnly;

  final Set<_DeviceWebRtcPeer> _peers = <_DeviceWebRtcPeer>{};
  bool _disposed = false;

  /// Итоговая конфигурация для `createPeerConnection` (публична для тестов).
  static Map<String, dynamic> buildRtcConfiguration(
    WebRtcConfiguration configuration,
  ) {
    return configuration.toRtcConfiguration();
  }

  @override
  Future<WebRtcPeer> createPeer(WebRtcConfiguration configuration) async {
    if (_disposed) {
      throw const WebRtcException('WebRTC-шлюз остановлен');
    }
    final effective =
        configuration.iceServers.isEmpty && defaultIceServers.isNotEmpty
        ? WebRtcConfiguration(
            iceServers: List<WebRtcIceServer>.unmodifiable(defaultIceServers),
            relayOnly: configuration.relayOnly || defaultRelayOnly,
            video: configuration.video,
          )
        : WebRtcConfiguration(
            iceServers: configuration.iceServers,
            relayOnly: configuration.relayOnly || defaultRelayOnly,
            video: configuration.video,
          );
    final rtcConfiguration = buildRtcConfiguration(effective);
    final pc = await createPeerConnection(
      rtcConfiguration,
      const <String, dynamic>{
        'mandatory': <String, dynamic>{},
        'optional': <Map<String, dynamic>>[
          <String, dynamic>{'DtlsSrtpKeyAgreement': true},
        ],
      },
    );
    final peer = _DeviceWebRtcPeer(pc);
    _peers.add(peer);
    return peer;
  }

  @override
  WebRtcVideoSink createVideoSink() => _DeviceWebRtcVideoSink();

  @override
  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    final peers = _peers.toList(growable: false);
    _peers.clear();
    for (final peer in peers) {
      try {
        await peer.close();
      } catch (_) {}
    }
  }
}

class _DeviceWebRtcPeer extends WebRtcPeer {
  _DeviceWebRtcPeer(this._pc) {
    _pc.onIceCandidate = _handleIceCandidate;
    _pc.onTrack = _handleTrack;
    _pc.onConnectionState = _handleConnectionState;
    _pc.onIceConnectionState = _handleIceConnectionState;
  }

  final RTCPeerConnection _pc;

  _DeviceMediaStream? _localStream;
  _DeviceMediaStream? _remoteStream;
  MediaStream? _localNativeStream;
  MediaStream? _remoteNativeStream;
  WebRtcConnectionState _lastState = WebRtcConnectionState.newState;
  bool _closed = false;
  bool _muted = false;
  bool _cameraEnabled = true;

  @override
  WebRtcMediaStream? get localStream => _localStream;

  @override
  WebRtcMediaStream? get remoteStream => _remoteStream;

  @override
  Future<void> startLocalMedia({bool video = true}) async {
    if (_closed) {
      throw const WebRtcException('Соединение закрыто');
    }
    if (_localNativeStream != null) {
      return;
    }
    final constraints = <String, dynamic>{
      'audio': true,
      'video': video
          ? <String, dynamic>{
              'facingMode': 'user',
              'width': 1280,
              'height': 720,
            }
          : false,
    };
    MediaStream stream;
    try {
      stream = await navigator.mediaDevices.getUserMedia(constraints);
    } catch (_) {
      throw const WebRtcException('Не удалось открыть камеру или микрофон');
    }
    if (_closed) {
      await _stopNativeStream(stream);
      throw const WebRtcException('Соединение закрыто');
    }
    try {
      for (final track in stream.getTracks()) {
        await _pc.addTrack(track, stream);
      }
    } catch (_) {
      await _stopNativeStream(stream);
      throw const WebRtcException('Не удалось добавить медиапоток');
    }
    _localNativeStream = stream;
    _localStream = _DeviceMediaStream(stream);
    if (_muted) {
      for (final track in stream.getAudioTracks()) {
        track.enabled = false;
      }
    }
    if (!_cameraEnabled) {
      for (final track in stream.getVideoTracks()) {
        track.enabled = false;
      }
    }
  }

  Future<void> _stopNativeStream(MediaStream stream) async {
    for (final track in stream.getTracks()) {
      try {
        await track.stop();
      } catch (_) {}
    }
    try {
      await stream.dispose();
    } catch (_) {}
  }

  @override
  Future<WebRtcSessionDescription> createOffer() async {
    if (_closed) {
      throw const WebRtcException('Соединение закрыто');
    }
    try {
      final description = await _pc.createOffer();
      final sdp = description.sdp ?? '';
      if (sdp.isEmpty) {
        throw const WebRtcException('Пустой SDP offer');
      }
      return WebRtcSessionDescription(
        type: description.type ?? 'offer',
        sdp: sdp,
      );
    } on WebRtcException {
      rethrow;
    } catch (_) {
      throw const WebRtcException('Не удалось создать offer');
    }
  }

  @override
  Future<WebRtcSessionDescription> createAnswer() async {
    if (_closed) {
      throw const WebRtcException('Соединение закрыто');
    }
    try {
      final description = await _pc.createAnswer();
      final sdp = description.sdp ?? '';
      if (sdp.isEmpty) {
        throw const WebRtcException('Пустой SDP answer');
      }
      return WebRtcSessionDescription(
        type: description.type ?? 'answer',
        sdp: sdp,
      );
    } on WebRtcException {
      rethrow;
    } catch (_) {
      throw const WebRtcException('Не удалось создать answer');
    }
  }

  @override
  Future<void> setLocalDescription(WebRtcSessionDescription description) async {
    if (_closed) {
      throw const WebRtcException('Соединение закрыто');
    }
    try {
      await _pc.setLocalDescription(
        RTCSessionDescription(description.sdp, description.type),
      );
    } catch (_) {
      throw const WebRtcException('Не удалось применить локальный SDP');
    }
  }

  @override
  Future<void> setRemoteDescription(
    WebRtcSessionDescription description,
  ) async {
    if (_closed) {
      throw const WebRtcException('Соединение закрыто');
    }
    try {
      await _pc.setRemoteDescription(
        RTCSessionDescription(description.sdp, description.type),
      );
    } catch (_) {
      throw const WebRtcException('Не удалось применить удалённый SDP');
    }
  }

  @override
  Future<void> addIceCandidate(WebRtcIceCandidate candidate) async {
    if (_closed) {
      return;
    }
    try {
      await _pc.addCandidate(
        RTCIceCandidate(
          candidate.candidate,
          candidate.sdpMid,
          candidate.sdpMLineIndex,
          usernameFragment: candidate.usernameFragment,
        ),
      );
    } catch (_) {
      throw const WebRtcException('Не удалось добавить ICE-кандидата');
    }
  }

  @override
  Future<void> restartIce() async {
    if (_closed) {
      throw const WebRtcException('Соединение закрыто');
    }
    try {
      await _pc.restartIce();
    } catch (_) {
      throw const WebRtcException('Не удалось перезапустить ICE');
    }
  }

  @override
  Future<void> setMuted(bool muted) async {
    _muted = muted;
    final stream = _localNativeStream;
    if (stream == null) {
      return;
    }
    for (final track in stream.getAudioTracks()) {
      try {
        track.enabled = !muted;
      } catch (_) {}
    }
  }

  @override
  Future<void> setCameraEnabled(bool enabled) async {
    _cameraEnabled = enabled;
    final stream = _localNativeStream;
    if (stream == null) {
      return;
    }
    for (final track in stream.getVideoTracks()) {
      try {
        track.enabled = enabled;
      } catch (_) {}
    }
  }

  @override
  Future<bool> switchCamera() async {
    final stream = _localNativeStream;
    if (stream == null || _closed) {
      return false;
    }
    final videoTracks = stream.getVideoTracks();
    if (videoTracks.isEmpty) {
      return false;
    }
    try {
      return await Helper.switchCamera(videoTracks.first);
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> setSpeaker(bool enabled) async {
    // WebRTC-аудио-менеджер (Android/iOS) + существующий нативный хук LAN Sync
    // (Android AudioManager, Windows — no-op).
    try {
      await Helper.setSpeakerphoneOn(enabled);
    } catch (_) {}
    try {
      await NativeBridge.callSetSpeaker(enabled);
    } catch (_) {}
  }

  void _handleIceCandidate(RTCIceCandidate candidate) {
    if (_closed) {
      return;
    }
    final raw = candidate.candidate ?? '';
    if (raw.isEmpty) {
      return;
    }
    onIceCandidate?.call(
      WebRtcIceCandidate(
        candidate: raw,
        sdpMid: candidate.sdpMid,
        sdpMLineIndex: candidate.sdpMLineIndex,
        usernameFragment: candidate.usernameFragment,
      ),
    );
  }

  Future<void> _handleTrack(RTCTrackEvent event) async {
    if (_closed) {
      return;
    }
    MediaStream? stream;
    if (event.streams.isNotEmpty) {
      stream = event.streams.first;
    } else {
      stream = _remoteNativeStream;
      if (stream == null) {
        try {
          stream = await createLocalMediaStream('remote-media');
        } catch (_) {
          stream = null;
        }
      }
      if (stream != null) {
        try {
          await stream.addTrack(event.track, addToNative: false);
        } catch (_) {}
      }
    }
    if (_closed || stream == null) {
      return;
    }
    _remoteNativeStream = stream;
    final wrapper = _DeviceMediaStream(stream);
    _remoteStream = wrapper;
    onTrack?.call(wrapper);
  }

  void _handleConnectionState(RTCPeerConnectionState state) {
    if (_closed) {
      return;
    }
    final mapped = switch (state) {
      RTCPeerConnectionState.RTCPeerConnectionStateNew =>
        WebRtcConnectionState.newState,
      RTCPeerConnectionState.RTCPeerConnectionStateConnecting =>
        WebRtcConnectionState.connecting,
      RTCPeerConnectionState.RTCPeerConnectionStateConnected =>
        WebRtcConnectionState.connected,
      RTCPeerConnectionState.RTCPeerConnectionStateDisconnected =>
        WebRtcConnectionState.disconnected,
      RTCPeerConnectionState.RTCPeerConnectionStateFailed =>
        WebRtcConnectionState.failed,
      RTCPeerConnectionState.RTCPeerConnectionStateClosed =>
        WebRtcConnectionState.closed,
    };
    _notifyState(mapped);
  }

  void _handleIceConnectionState(RTCIceConnectionState state) {
    if (_closed) {
      return;
    }
    final mapped = switch (state) {
      RTCIceConnectionState.RTCIceConnectionStateNew =>
        WebRtcConnectionState.newState,
      RTCIceConnectionState.RTCIceConnectionStateChecking =>
        WebRtcConnectionState.connecting,
      RTCIceConnectionState.RTCIceConnectionStateConnected ||
      RTCIceConnectionState.RTCIceConnectionStateCompleted =>
        WebRtcConnectionState.connected,
      RTCIceConnectionState.RTCIceConnectionStateDisconnected =>
        WebRtcConnectionState.disconnected,
      RTCIceConnectionState.RTCIceConnectionStateFailed =>
        WebRtcConnectionState.failed,
      RTCIceConnectionState.RTCIceConnectionStateClosed =>
        WebRtcConnectionState.closed,
      RTCIceConnectionState.RTCIceConnectionStateCount =>
        WebRtcConnectionState.disconnected,
    };
    _notifyState(mapped);
  }

  void _notifyState(WebRtcConnectionState state) {
    if (state == _lastState) {
      return;
    }
    // После connected не понижаем состояние из-за промежуточного ICE-disconnected:
    // переподключение обрабатывает сервис через ICE restart, а failed закроет звонок.
    if (_lastState == WebRtcConnectionState.connected &&
        (state == WebRtcConnectionState.connecting ||
            state == WebRtcConnectionState.newState)) {
      return;
    }
    _lastState = state;
    onConnectionState?.call(state);
  }

  @override
  Future<void> close() async {
    if (_closed) {
      return;
    }
    _closed = true;
    onIceCandidate = null;
    onTrack = null;
    onConnectionState = null;
    try {
      _pc.onIceCandidate = null;
      _pc.onTrack = null;
      _pc.onConnectionState = null;
      _pc.onIceConnectionState = null;
    } catch (_) {}
    final local = _localStream;
    final remote = _remoteStream;
    _localStream = null;
    _remoteStream = null;
    if (local != null) {
      try {
        await local.stopAllTracks();
      } catch (_) {}
      await local.disposeStream();
    } else if (_localNativeStream != null) {
      await _stopNativeStream(_localNativeStream!);
    }
    _localNativeStream = null;
    if (remote != null) {
      try {
        await remote.stopAllTracks();
      } catch (_) {}
      await remote.disposeStream();
    } else if (_remoteNativeStream != null) {
      await _stopNativeStream(_remoteNativeStream!);
    }
    _remoteNativeStream = null;
    // Порядок как в регрессионном smoke-тесте flutter_webrtc: сначала
    // dispose (отменяет event subscription), затем close.
    try {
      await _pc.dispose();
    } catch (_) {}
    try {
      await _pc.close();
    } catch (_) {}
  }
}
