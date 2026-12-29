/// E2EE видеозвонок 1:1 поверх WebRTC/DTLS-SRTP с signaling через
/// `SecureConnection`.
///
/// Протокол signaling (отдельный префикс `video_call_*`, чтобы не конфликтовать
/// с голосовым `VoiceCallService` на `chat_call_*`):
/// * `video_call_invite`  — offer + callId/name/video/relayOnly → `{ok}`/busy;
/// * `video_call_accept`  — answer в params → `{ok}`;
/// * `video_call_reject`  — отклонение/занято/таймаут → `{ok}`;
/// * `video_call_ice`     — trickle ICE-кандидат `{callId, candidate}`;
///   при смене сети/маршрута — `{callId, restart: true, offer, route}`,
///   ответ содержит новый `answer` (ICE restart/renegotiation);
/// * `video_call_end`     — завершение `{callId, reason}` → `{ok}`.
///
/// Все методы — RPC `SecureConnection.request`; подписка на notifications
/// `video_call_*` дополнительно принимает `video_call_ice`/`video_call_end`
/// как fire-and-forget события и отслеживает закрытие соединения. SDP и
/// ICE-кандидаты ограничены по размеру; содержимое SDP/кандидатов и TURN-
/// учётные данные не логируются.
///
/// Ограничения среды: физический E2E Windows↔Android и реальный TURN-сервер
/// недоступны в юнит-тестах; они покрыты fake-шлюзом и loopback-сигналингом, а
/// нативный WebRTC включается через [DeviceWebRtcGateway].
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:math';

import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride, kIsWeb;
import 'package:permission_handler/permission_handler.dart';

import '../../core/database/app_database.dart';
import '../../core/utils/native_bridge.dart';
import '../../network/transport/secure_connection.dart';
import '../../v2/platform/android_call_foreground_service.dart';
import '../background/android_background_service.dart';
import 'voice_call_service.dart';
import 'webrtc_gateway.dart';

/// Фаза видеозвонка.
enum VideoCallPhase {
  idle,
  outgoingRinging,
  incomingRinging,
  connecting,
  active,
  ended,
}

/// Итог завершённого видеозвонка.
enum VideoCallOutcome {
  answered,
  missed,
  rejected,
  declined,
  ended,
  failed,
  busy,
}

/// Маршрут медиа: прямой LAN или облако/TURN.
enum VideoCallRoute { lan, cloud }

/// Ошибка сервиса видеозвонков (занятость, некорректный peerId, disposed).
class VideoCallException implements Exception {
  const VideoCallException(this.message);

  final String message;

  @override
  String toString() => 'VideoCallException: $message';
}

/// Иммутабельное состояние текущего видеозвонка.
class VideoCallSession {
  const VideoCallSession({
    required this.callId,
    required this.peerId,
    required this.peerName,
    required this.incoming,
    required this.phase,
    this.startedAt,
    this.connectedAt,
    this.endedAt,
    this.muted = false,
    this.cameraEnabled = true,
    this.frontCamera = true,
    this.speakerOn = false,
    this.minimized = false,
    this.route = VideoCallRoute.lan,
    this.video = true,
    this.relayOnly = false,
    this.error,
    this.outcome,
    this.permissionDenied = false,
  });

  final String callId;
  final String peerId;
  final String peerName;
  final bool incoming;
  final VideoCallPhase phase;
  final DateTime? startedAt;
  final DateTime? connectedAt;
  final DateTime? endedAt;
  final bool muted;
  final bool cameraEnabled;
  final bool frontCamera;
  final bool speakerOn;
  final bool minimized;
  final VideoCallRoute route;
  final bool video;
  final bool relayOnly;
  final String? error;
  final VideoCallOutcome? outcome;
  final bool permissionDenied;

  bool get isActive =>
      phase != VideoCallPhase.idle && phase != VideoCallPhase.ended;

  bool get isTerminal =>
      phase == VideoCallPhase.ended || phase == VideoCallPhase.idle;

  VideoCallSession copyWith({
    String? callId,
    String? peerId,
    String? peerName,
    bool? incoming,
    VideoCallPhase? phase,
    DateTime? startedAt,
    DateTime? connectedAt,
    DateTime? endedAt,
    bool? muted,
    bool? cameraEnabled,
    bool? frontCamera,
    bool? speakerOn,
    bool? minimized,
    VideoCallRoute? route,
    bool? video,
    bool? relayOnly,
    String? error,
    VideoCallOutcome? outcome,
    bool? permissionDenied,
  }) {
    return VideoCallSession(
      callId: callId ?? this.callId,
      peerId: peerId ?? this.peerId,
      peerName: peerName ?? this.peerName,
      incoming: incoming ?? this.incoming,
      phase: phase ?? this.phase,
      startedAt: startedAt ?? this.startedAt,
      connectedAt: connectedAt ?? this.connectedAt,
      endedAt: endedAt ?? this.endedAt,
      muted: muted ?? this.muted,
      cameraEnabled: cameraEnabled ?? this.cameraEnabled,
      frontCamera: frontCamera ?? this.frontCamera,
      speakerOn: speakerOn ?? this.speakerOn,
      minimized: minimized ?? this.minimized,
      route: route ?? this.route,
      video: video ?? this.video,
      relayOnly: relayOnly ?? this.relayOnly,
      error: error ?? this.error,
      outcome: outcome ?? this.outcome,
      permissionDenied: permissionDenied ?? this.permissionDenied,
    );
  }

  @override
  String toString() =>
      'VideoCallSession(callId: $callId, peer: $peerName, '
      'phase: ${phase.name}, route: ${route.name}, '
      'outcome: ${outcome?.name}, muted: $muted, '
      'cameraEnabled: $cameraEnabled, minimized: $minimized)';
}

/// Результат запроса разрешений камеры/микрофона.
class CallPermissionResult {
  const CallPermissionResult({
    required this.cameraGranted,
    required this.microphoneGranted,
    this.permanentlyDenied = false,
  });

  final bool cameraGranted;
  final bool microphoneGranted;
  final bool permanentlyDenied;

  bool get granted => cameraGranted && microphoneGranted;
}

/// Абстракция запроса/проверки разрешений камеры и микрофона.
abstract class CallPermissionGate {
  Future<CallPermissionResult> request({
    required bool camera,
    required bool microphone,
  });

  Future<bool> hasPermissions({required bool camera, required bool microphone});

  Future<void> openSettings();

  /// Объяснение пользователю, зачем нужны разрешения.
  String rationale({required bool camera, required bool microphone});
}

/// Чтение текущего статуса разрешения без запроса пользователю.
typedef PermissionStatusReader = Future<PermissionStatus> Function(
  Permission permission,
);

/// Запрос разрешения у пользователя.
typedef PermissionRequester = Future<PermissionStatus> Function(
  Permission permission,
);

Future<PermissionStatus> _defaultPermissionStatusReader(
  Permission permission,
) => permission.status;

Future<PermissionStatus> _defaultPermissionRequester(Permission permission) =>
    permission.request();

Future<void> _defaultPermissionSettingsOpener() => openAppSettings();

bool _isPermissionAllowed(PermissionStatus status) =>
    status.isGranted || status.isLimited;

/// Продуктовый шлюз разрешений через `permission_handler` (Android/iOS).
///
/// На Windows/desktop системное согласие на захват камеры/микрофона запрашивает
/// сам WebRTC/ОС, поэтому плагин не блокирует звонок. Чтение/запрос статусов и
/// определение мобильной платформы инъектируются для тестов.
class DeviceCallPermissionGate implements CallPermissionGate {
  const DeviceCallPermissionGate({
    this.statusReader,
    this.permissionRequester,
    this.settingsOpener,
    this.isMobileProvider,
  });

  final PermissionStatusReader? statusReader;
  final PermissionRequester? permissionRequester;
  final Future<void> Function()? settingsOpener;
  final bool Function()? isMobileProvider;

  bool get _isMobile {
    final override = isMobileProvider;
    if (override != null) {
      return override();
    }
    if (kIsWeb) {
      return false;
    }
    final platformOverride = debugDefaultTargetPlatformOverride;
    if (platformOverride != null) {
      return platformOverride == TargetPlatform.android ||
          platformOverride == TargetPlatform.iOS;
    }
    // Не опираемся на defaultTargetPlatform: flutter_test принудительно
    // подменяет его на android (FLUTTER_TEST), ломая desktop-ветку тестов.
    return Platform.isAndroid || Platform.isIOS;
  }

  @override
  Future<CallPermissionResult> request({
    required bool camera,
    required bool microphone,
  }) async {
    if (!_isMobile) {
      return const CallPermissionResult(
        cameraGranted: true,
        microphoneGranted: true,
      );
    }
    final readStatus = statusReader ?? _defaultPermissionStatusReader;
    final requestStatus = permissionRequester ?? _defaultPermissionRequester;
    var cameraGranted = !camera;
    var microphoneGranted = !microphone;
    var permanentlyDenied = false;

    Future<PermissionStatus> ensureGranted(Permission permission) async {
      final status = await readStatus(permission);
      if (_isPermissionAllowed(status)) {
        return status;
      }
      if (status.isPermanentlyDenied || status.isRestricted) {
        return status;
      }
      return requestStatus(permission);
    }

    try {
      if (camera) {
        final status = await ensureGranted(Permission.camera);
        cameraGranted = _isPermissionAllowed(status);
        if (status.isPermanentlyDenied || status.isRestricted) {
          permanentlyDenied = true;
        }
      }
    } catch (_) {
      cameraGranted = false;
    }
    try {
      if (microphone) {
        final status = await ensureGranted(Permission.microphone);
        microphoneGranted = _isPermissionAllowed(status);
        if (status.isPermanentlyDenied || status.isRestricted) {
          permanentlyDenied = true;
        }
      }
    } catch (_) {
      microphoneGranted = false;
    }
    return CallPermissionResult(
      cameraGranted: cameraGranted,
      microphoneGranted: microphoneGranted,
      permanentlyDenied: permanentlyDenied,
    );
  }

  @override
  Future<bool> hasPermissions({
    required bool camera,
    required bool microphone,
  }) async {
    if (!_isMobile) {
      return true;
    }
    final readStatus = statusReader ?? _defaultPermissionStatusReader;
    try {
      if (camera) {
        final cameraStatus = await readStatus(Permission.camera);
        if (!_isPermissionAllowed(cameraStatus)) {
          return false;
        }
      }
      if (microphone) {
        final microphoneStatus = await readStatus(Permission.microphone);
        if (!_isPermissionAllowed(microphoneStatus)) {
          return false;
        }
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> openSettings() async {
    final opener = settingsOpener ?? _defaultPermissionSettingsOpener;
    try {
      await opener();
    } catch (_) {
      // Настройки недоступны в тестовой/настольной среде.
    }
  }

  @override
  String rationale({required bool camera, required bool microphone}) {
    if (camera && microphone) {
      return 'Для видеозвонка нужен доступ к камере и микрофону. '
          'Разрешите его в настройках приложения.';
    }
    if (camera) {
      return 'Для видеозвонка нужен доступ к камере. '
          'Разрешите его в настройках приложения.';
    }
    return 'Для звонка нужен доступ к микрофону. '
        'Разрешите его в настройках приложения.';
  }
}

/// Абстракция системных уведомлений и foreground-статуса звонка.
abstract class CallNotificationPort {
  Future<void> showIncoming({
    required String callId,
    required String peerName,
    required bool video,
  });

  Future<void> showOngoing({
    required String callId,
    required String peerName,
    required bool video,
  });

  Future<void> stop();
}

/// Хук foreground-службы Android, совместимый с существующей
/// [AndroidBackgroundService] (не запускает и не останавливает dataSync-службу,
/// только обновляет её уведомление и возвращает стандартный текст после звонка).
abstract class CallForegroundPort {
  Future<void> start({required String title, required String body});

  Future<void> stop();
}

/// Реализация хука поверх уже запущенной `AndroidBackgroundService`.
class AndroidBackgroundCallForegroundPort implements CallForegroundPort {
  AndroidBackgroundCallForegroundPort(this._backgroundService);

  final AndroidBackgroundService _backgroundService;

  static const String _defaultTitle = 'LAN Sync активен';
  static const String _defaultText =
      'Ожидание доверенной Wi-Fi сети и сопряжённого ПК…';

  @override
  Future<void> start({required String title, required String body}) async {
    // Отдельная FGS типов camera|microphone (Android 14–16) для звонка.
    try {
      await AndroidCallForegroundService().start(
        title: title,
        body: body,
        camera: true,
        microphone: true,
      );
    } catch (_) {
      // FGS звонка не критична при отказе системы/разрешений.
    }
    if (!_backgroundService.isRunning) {
      return;
    }
    try {
      await _backgroundService.updateNotification(title: title, text: body);
    } catch (_) {
      // Обновление уведомления не критично для звонка.
    }
  }

  @override
  Future<void> stop() async {
    try {
      await AndroidCallForegroundService().stop();
    } catch (_) {}
    if (!_backgroundService.isRunning) {
      return;
    }
    try {
      await _backgroundService.updateNotification(
        title: _defaultTitle,
        text: _defaultText,
      );
    } catch (_) {}
  }
}

/// Продуктовый порт уведомлений: `NativeBridge.showSystemNotification` +
/// совместимый хук foreground-службы Android. При завершении звонка
/// уведомление отменяется через `NativeBridge.cancelSystemNotification`.
class DeviceCallNotificationPort implements CallNotificationPort {
  DeviceCallNotificationPort({
    this.foregroundPort,
    this.notificationId = 48722,
  });

  CallForegroundPort? foregroundPort;
  final int notificationId;

  @override
  Future<void> showIncoming({
    required String callId,
    required String peerName,
    required bool video,
  }) async {
    try {
      await NativeBridge.showSystemNotification(
        title: 'Входящий видеозвонок',
        body: '$peerName звонит вам',
        id: notificationId,
        actions: const <NativeToastAction>[
          NativeToastAction(label: 'Открыть', arguments: 'lansync://open'),
        ],
      );
    } catch (_) {}
  }

  @override
  Future<void> showOngoing({
    required String callId,
    required String peerName,
    required bool video,
  }) async {
    try {
      await foregroundPort?.start(title: 'Видеозвонок', body: peerName);
    } catch (_) {}
    try {
      await NativeBridge.showSystemNotification(
        title: 'Видеозвонок',
        body: peerName,
        id: notificationId,
      );
    } catch (_) {}
  }

  @override
  Future<void> stop() async {
    try {
      await foregroundPort?.stop();
    } catch (_) {}
    try {
      await NativeBridge.cancelSystemNotification(id: notificationId);
    } catch (_) {
      // В тестовой среде/на Windows метод может быть недоступен.
    }
  }
}

class _DescriptionParseResult {
  const _DescriptionParseResult.ok(this.description) : error = null;
  const _DescriptionParseResult.error(this.error) : description = null;

  final WebRtcSessionDescription? description;
  final String? error;

  bool get isOk => description != null;
}

/// Сервис видеозвонков 1:1 (WebRTC/DTLS-SRTP, signaling поверх E2EE).
class VideoCallService {
  VideoCallService({
    required AppDatabase db,
    String localName = 'LAN Sync',
    DateTime Function()? clock,
    WebRtcGateway Function(WebRtcConfiguration configuration)? gatewayFactory,
    List<WebRtcIceServer> iceServers = defaultVideoIceServers,
    CallPermissionGate? permissionGate,
    CallNotificationPort? notificationPort,
    Future<SecureConnection?> Function(String peerId)? connectionResolver,
    Future<SecureConnection?> Function()? activeConnectionProvider,
    Duration ringTimeout = const Duration(seconds: 30),
    Duration connectTimeout = const Duration(seconds: 25),
    Duration endedDisplay = const Duration(milliseconds: 2500),
    void Function(String message)? onLog,
  }) : _db = db,
       _localName = localName.trim().isEmpty ? 'LAN Sync' : localName.trim(),
       _clock = clock ?? DateTime.now,
       _gatewayFactory = gatewayFactory,
       _iceServers = List<WebRtcIceServer>.unmodifiable(iceServers),
       _permissions = permissionGate ?? const DeviceCallPermissionGate(),
       _notifications = notificationPort ?? DeviceCallNotificationPort(),
       _connectionResolver = connectionResolver,
       _activeConnectionProvider = activeConnectionProvider,
       _ringTimeout = ringTimeout,
       _connectTimeout = connectTimeout,
       _endedDisplay = endedDisplay,
       _onLog = onLog;

  static const String methodInvite = 'video_call_invite';
  static const String methodAccept = 'video_call_accept';
  static const String methodReject = 'video_call_reject';
  static const String methodIce = 'video_call_ice';
  static const String methodEnd = 'video_call_end';

  static const List<String> signalingMethods = <String>[
    methodInvite,
    methodAccept,
    methodReject,
    methodIce,
    methodEnd,
  ];

  static const int maxCallIdLength = 128;
  static const int maxPeerIdLength = 128;
  static const int maxPeerNameLength = 80;
  static const int maxSdpLength = 65536;
  static const int maxIceCandidateLength = 4096;
  static const int maxPendingIceCandidates = 64;
  static const int maxHistoryEntries = 100;

  static final RegExp _callIdPattern = RegExp(r'^[A-Za-z0-9_-]{1,128}$');
  static final RegExp _peerIdPattern = RegExp(r'^[A-Za-z0-9._:-]{1,128}$');

  final AppDatabase _db;
  final String _localName;
  final DateTime Function() _clock;
  final WebRtcGateway Function(WebRtcConfiguration configuration)?
  _gatewayFactory;
  final List<WebRtcIceServer> _iceServers;
  final CallPermissionGate _permissions;
  final CallNotificationPort _notifications;
  final Future<SecureConnection?> Function(String peerId)? _connectionResolver;
  final Future<SecureConnection?> Function()? _activeConnectionProvider;
  final Duration _ringTimeout;
  final Duration _connectTimeout;
  final Duration _endedDisplay;
  final void Function(String message)? _onLog;
  final Random _random = Random.secure();

  final StreamController<VideoCallSession?> _stateController =
      StreamController<VideoCallSession?>.broadcast();

  VideoCallSession? _current;
  SecureConnection? _connection;
  StreamSubscription<Map<String, dynamic>>? _notificationSub;
  Timer? _ringTimer;
  Timer? _connectTimer;
  Timer? _endedTimer;
  String? _endingCallId;
  bool _disposed = false;

  WebRtcGateway? _gateway;
  WebRtcPeer? _peer;
  WebRtcMediaStream? _remoteStream;
  WebRtcSessionDescription? _pendingRemoteOffer;
  final List<WebRtcIceCandidate> _pendingRemoteCandidates =
      <WebRtcIceCandidate>[];
  final List<WebRtcIceCandidate> _localIceQueue = <WebRtcIceCandidate>[];
  bool _localIceEnabled = false;
  bool _remoteDescriptionSet = false;
  bool _queueRemoteCandidates = false;
  bool _renegotiating = false;
  bool _localVideoRequested = true;

  /// Поток состояний текущего видеозвонка (`null` — звонка нет).
  Stream<VideoCallSession?> get stateStream => _stateController.stream;

  /// Текущий звонок (включая завершённый до истечения `endedDisplay`).
  VideoCallSession? get currentCall => _current;

  /// Идёт ли звонок прямо сейчас (не idle/ended).
  bool get hasActiveCall {
    final current = _current;
    return current != null && current.isActive;
  }

  /// Локальный медиапоток текущего звонка (для UI-рендерера).
  WebRtcMediaStream? get localStream => _peer?.localStream;

  /// Удалённый медиапоток текущего звонка (для UI-рендерера).
  WebRtcMediaStream? get remoteStream => _remoteStream ?? _peer?.remoteStream;

  /// Создаёт рендерер видео для текущего шлюза (в тестах — заглушку).
  WebRtcVideoSink? createVideoSink() {
    final gateway = _gateway;
    if (gateway == null) {
      return null;
    }
    return gateway.createVideoSink();
  }

  /// Объяснение причины запроса разрешений (для UI/ошибок).
  String get permissionRationale =>
      _permissions.rationale(camera: _localVideoRequested, microphone: true);

  /// Открывает системные настройки разрешений приложения.
  Future<void> openPermissionSettings() => _permissions.openSettings();

  /// Подключает хук foreground-уведомления Android (например, поверх уже
  /// запущенной [AndroidBackgroundService]) к продуктовому порту уведомлений.
  void attachForegroundPort(CallForegroundPort port) {
    final notifications = _notifications;
    if (notifications is DeviceCallNotificationPort) {
      notifications.foregroundPort = port;
    }
  }

  /// Регистрирует обработчики RPC `video_call_*` на соединении.
  void registerHandlers(SecureConnection connection) {
    connection.registerMethodHandler(
      methodInvite,
      (params) => handleIncomingInvite(connection, params),
    );
    connection.registerMethodHandler(
      methodAccept,
      (params) => handleIncomingAccept(connection, params),
    );
    connection.registerMethodHandler(
      methodReject,
      (params) => handleIncomingReject(connection, params),
    );
    connection.registerMethodHandler(
      methodIce,
      (params) => handleIncomingIce(connection, params),
    );
    connection.registerMethodHandler(
      methodEnd,
      (params) => handleIncomingEnd(connection, params),
    );
  }

  void _log(String message) {
    final callback = _onLog;
    if (callback != null) {
      try {
        callback(message);
      } catch (_) {}
    }
  }

  void _emit() {
    if (_disposed || _stateController.isClosed) {
      return;
    }
    _stateController.add(_current);
  }

  bool _isCurrentCall(String callId) {
    final current = _current;
    return current != null && current.callId == callId;
  }

  String _newCallId() {
    final bytes = List<int>.generate(8, (_) => _random.nextInt(256));
    return bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
  }

  String? _validCallId(dynamic raw) {
    if (raw is! String) {
      return null;
    }
    final value = raw.trim();
    if (value.isEmpty || value.length > maxCallIdLength) {
      return null;
    }
    return _callIdPattern.hasMatch(value) ? value : null;
  }

  bool _isValidPeerId(String value) {
    return value.isNotEmpty &&
        value.length <= maxPeerIdLength &&
        _peerIdPattern.hasMatch(value);
  }

  String _normalizePeerName(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return 'Устройство';
    }
    if (trimmed.length <= maxPeerNameLength) {
      return trimmed;
    }
    return trimmed.substring(0, maxPeerNameLength);
  }

  String? _validReason(dynamic raw) {
    if (raw == null) {
      return '';
    }
    if (raw is! String) {
      return null;
    }
    final value = raw.trim();
    if (value.length > 64) {
      return null;
    }
    return value;
  }

  bool? _parseBool(dynamic raw, {required bool defaultValue}) {
    if (raw == null) {
      return defaultValue;
    }
    if (raw is bool) {
      return raw;
    }
    return null;
  }

  VideoCallRoute? _parseRoute(dynamic raw) {
    if (raw == VideoCallRoute.lan.name) {
      return VideoCallRoute.lan;
    }
    if (raw == VideoCallRoute.cloud.name) {
      return VideoCallRoute.cloud;
    }
    return null;
  }

  _DescriptionParseResult _parseDescription(
    dynamic raw, {
    required String expectedType,
  }) {
    final errorCode = expectedType == 'offer'
        ? 'invalid_offer'
        : 'invalid_answer';
    final description = WebRtcSessionDescription.tryParse(raw);
    if (description == null || description.type != expectedType) {
      return _DescriptionParseResult.error(errorCode);
    }
    if (description.sdp.length > maxSdpLength) {
      return _DescriptionParseResult.error(
        expectedType == 'offer' ? 'offer_too_large' : 'answer_too_large',
      );
    }
    return _DescriptionParseResult.ok(description);
  }

  WebRtcIceCandidate? _parseIceCandidate(dynamic raw) {
    final candidate = WebRtcIceCandidate.tryParse(raw);
    if (candidate == null) {
      return null;
    }
    if (candidate.candidate.length > maxIceCandidateLength) {
      return null;
    }
    if (candidate.sdpMid != null && candidate.sdpMid!.length > 256) {
      return null;
    }
    final index = candidate.sdpMLineIndex;
    if (index != null && (index < 0 || index > 64)) {
      return null;
    }
    if (candidate.usernameFragment != null &&
        candidate.usernameFragment!.length > 256) {
      return null;
    }
    return candidate;
  }

  void _resetMediaState() {
    _gateway = null;
    _peer = null;
    _remoteStream = null;
    _pendingRemoteOffer = null;
    _pendingRemoteCandidates.clear();
    _localIceQueue.clear();
    _localIceEnabled = false;
    _remoteDescriptionSet = false;
    _queueRemoteCandidates = false;
    _renegotiating = false;
  }

  void _cancelRingTimer() {
    _ringTimer?.cancel();
    _ringTimer = null;
  }

  void _cancelConnectTimer() {
    _connectTimer?.cancel();
    _connectTimer = null;
  }

  void _cancelSessionTimers() {
    _cancelRingTimer();
    _cancelConnectTimer();
  }

  void _startConnectTimer(String callId) {
    _cancelConnectTimer();
    _connectTimer = Timer(_connectTimeout, () {
      unawaited(_handleConnectTimeout(callId));
    });
  }

  void _attachNotifications(SecureConnection connection) {
    final previous = _notificationSub;
    _notificationSub = null;
    if (previous != null) {
      unawaited(previous.cancel().catchError((_) {}));
    }
    try {
      _notificationSub = connection.notifications.listen(
        (envelope) => handleIncomingCallEvent(connection, envelope),
        onError: (_) {},
        onDone: () {
          final current = _current;
          if (current == null || current.isTerminal) {
            return;
          }
          final wasActive =
              current.phase == VideoCallPhase.active ||
              current.connectedAt != null;
          unawaited(
            _endSession(
              callId: current.callId,
              outcome: wasActive
                  ? VideoCallOutcome.ended
                  : VideoCallOutcome.failed,
              error: 'Соединение потеряно',
            ),
          );
        },
      );
    } catch (_) {
      _notificationSub = null;
    }
  }

  Future<SecureConnection?> _resolveConnection(String peerId) async {
    final resolver = _connectionResolver;
    if (resolver != null) {
      try {
        final candidate = await resolver(peerId);
        if (candidate != null &&
            !candidate.isClosed &&
            candidate.isHandshakeComplete) {
          return candidate;
        }
      } catch (_) {}
    }
    final activeProvider = _activeConnectionProvider;
    if (activeProvider != null) {
      try {
        final candidate = await activeProvider();
        if (candidate != null &&
            !candidate.isClosed &&
            candidate.isHandshakeComplete) {
          final remoteId = (candidate.remoteDeviceId ?? '').trim();
          if (remoteId.isEmpty || peerId.isEmpty || remoteId == peerId) {
            return candidate;
          }
        }
      } catch (_) {}
    }
    return null;
  }

  bool _matchesPeer(SecureConnection connection, String peerId) {
    final remoteId = (connection.remoteDeviceId ?? '').trim();
    if (peerId.isEmpty || remoteId.isEmpty) {
      return true;
    }
    return remoteId == peerId;
  }

  Future<void> _notifyIncomingSafe(String callId) async {
    final current = _current;
    if (current == null || current.callId != callId) {
      return;
    }
    try {
      await _notifications.showIncoming(
        callId: current.callId,
        peerName: current.peerName,
        video: current.video,
      );
    } catch (_) {}
  }

  Future<void> _notifyOngoingSafe(String callId) async {
    final current = _current;
    if (current == null ||
        current.callId != callId ||
        current.phase != VideoCallPhase.active) {
      return;
    }
    try {
      await _notifications.showOngoing(
        callId: current.callId,
        peerName: current.peerName,
        video: current.video,
      );
    } catch (_) {}
  }

  Future<void> _stopNotificationSafe() async {
    try {
      await _notifications.stop();
    } catch (_) {}
  }

  Future<CallPermissionResult> _requestPermissions({
    required bool video,
  }) async {
    try {
      return await _permissions.request(camera: video, microphone: true);
    } catch (_) {
      return const CallPermissionResult(
        cameraGranted: false,
        microphoneGranted: false,
      );
    }
  }

  String _permissionError(CallPermissionResult result, bool video) {
    final base = _permissions.rationale(camera: video, microphone: true);
    if (result.permanentlyDenied) {
      return '$base Откройте настройки приложения.';
    }
    return base;
  }

  // ---------------------------------------------------------------------------
  // Журнал звонков (общий KV `call_history`, тип Kind.video)
  // ---------------------------------------------------------------------------

  /// Загружает журнал звонков (новые записи первыми, не более 100).
  Future<List<CallHistoryEntry>> loadHistory() async {
    final raw = await _db.getKv(KvKeys.callHistory);
    if (raw == null || raw.trim().isEmpty) {
      return <CallHistoryEntry>[];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        return <CallHistoryEntry>[];
      }
      final result = <CallHistoryEntry>[];
      for (final item in decoded) {
        if (item is! Map) {
          continue;
        }
        try {
          final entry = CallHistoryEntry.fromJson(
            Map<String, dynamic>.from(item),
          );
          if (entry.callId.isNotEmpty) {
            result.add(entry);
          }
        } catch (_) {
          // Пропускаем повреждённую запись.
        }
        if (result.length >= maxHistoryEntries) {
          break;
        }
      }
      return result;
    } catch (_) {
      return <CallHistoryEntry>[];
    }
  }

  /// Добавляет запись в начало журнала (не более [maxHistoryEntries]).
  Future<void> addHistory(CallHistoryEntry entry) async {
    final entries = await loadHistory();
    entries.insert(0, entry);
    if (entries.length > maxHistoryEntries) {
      entries.removeRange(maxHistoryEntries, entries.length);
    }
    await _db.setKv(
      KvKeys.callHistory,
      jsonEncode(entries.map((item) => item.toJson()).toList(growable: false)),
    );
  }

  /// Очищает журнал звонков.
  Future<void> clearHistory() async {
    await _db.setKv(KvKeys.callHistory, '[]');
  }

  CallOutcome _historyOutcome(VideoCallOutcome outcome) {
    return switch (outcome) {
      VideoCallOutcome.answered => CallOutcome.answered,
      VideoCallOutcome.missed => CallOutcome.missed,
      VideoCallOutcome.rejected => CallOutcome.rejected,
      VideoCallOutcome.declined => CallOutcome.declined,
      VideoCallOutcome.ended => CallOutcome.ended,
      VideoCallOutcome.failed => CallOutcome.failed,
      VideoCallOutcome.busy => CallOutcome.busy,
    };
  }

  Future<void> _recordHistory(VideoCallSession session) async {
    final startedAt = session.startedAt;
    if (startedAt == null) {
      return;
    }
    final endedAt = session.endedAt ?? _clock().toUtc();
    final connectedAt = session.connectedAt;
    final outcome = session.outcome ?? VideoCallOutcome.ended;
    final wasAnswered =
        connectedAt != null &&
        (outcome == VideoCallOutcome.ended ||
            outcome == VideoCallOutcome.answered);
    final durationMs = wasAnswered
        ? max(0, endedAt.difference(connectedAt).inMilliseconds)
        : 0;
    final entry = CallHistoryEntry(
      id: '${session.callId}-${endedAt.microsecondsSinceEpoch}',
      callId: session.callId,
      peerId: session.peerId,
      peerName: session.peerName,
      incoming: session.incoming,
      outcome: _historyOutcome(outcome),
      startedAt: startedAt,
      connectedAt: connectedAt,
      endedAt: endedAt,
      durationMs: durationMs,
      error: session.error,
      kind: CallKind.video,
    );
    try {
      await addHistory(entry);
    } catch (_) {}
  }

  Future<void> _recordBusyInvite(
    SecureConnection connection,
    String callId,
    String inviteName,
  ) async {
    try {
      final now = _clock().toUtc();
      final remoteId = (connection.remoteDeviceId ?? '').trim();
      final pairedName = (connection.peer?.name ?? '').trim();
      final displayName = _normalizePeerName(
        pairedName.isNotEmpty ? pairedName : inviteName,
      );
      await addHistory(
        CallHistoryEntry(
          id: '$callId-${now.microsecondsSinceEpoch}',
          callId: callId,
          peerId: remoteId,
          peerName: displayName,
          incoming: true,
          outcome: CallOutcome.busy,
          startedAt: now,
          endedAt: now,
          durationMs: 0,
          error: 'Абонент занят',
          kind: CallKind.video,
        ),
      );
    } catch (_) {}
  }

  // ---------------------------------------------------------------------------
  // WebRTC-подготовка и ICE
  // ---------------------------------------------------------------------------

  Future<bool> _preparePeer(
    String callId, {
    required bool video,
    required bool relayOnly,
  }) async {
    final configuration = WebRtcConfiguration(
      iceServers: _iceServers,
      relayOnly: relayOnly,
      video: video,
    );
    WebRtcGateway gateway;
    try {
      gateway = _gatewayFactory?.call(configuration) ?? DeviceWebRtcGateway();
    } catch (_) {
      await _endSession(
        callId: callId,
        outcome: VideoCallOutcome.failed,
        error: 'Не удалось запустить WebRTC',
        rpcMethod: _connection != null ? methodEnd : null,
        rpcParams: <String, dynamic>{'callId': callId, 'reason': 'media_error'},
      );
      return false;
    }
    _gateway = gateway;
    try {
      final peer = await gateway.createPeer(configuration);
      if (!_isCurrentCall(callId) || _current!.isTerminal) {
        try {
          await peer.close();
        } catch (_) {}
        return false;
      }
      _peer = peer;
      peer.onIceCandidate = (candidate) {
        _onLocalIceCandidate(callId, candidate);
      };
      peer.onTrack = (stream) {
        if (!_isCurrentCall(callId) || _current!.isTerminal) {
          return;
        }
        _remoteStream = stream;
        _emit();
      };
      peer.onConnectionState = (state) {
        _handlePeerConnectionState(callId, state);
      };
      await peer.startLocalMedia(video: video);
      if (!_isCurrentCall(callId) || _current!.isTerminal) {
        return false;
      }
      _emit();
      return true;
    } catch (error) {
      final message = error is WebRtcException
          ? error.message
          : 'Не удалось открыть камеру или микрофон';
      _log('Видеозвонок: ошибка подготовки медиа');
      if (_isCurrentCall(callId) && !_current!.isTerminal) {
        await _endSession(
          callId: callId,
          outcome: VideoCallOutcome.failed,
          error: message,
          rpcMethod: _connection != null ? methodEnd : null,
          rpcParams: <String, dynamic>{
            'callId': callId,
            'reason': 'media_error',
          },
        );
      }
      return false;
    }
  }

  void _onLocalIceCandidate(String callId, WebRtcIceCandidate candidate) {
    final current = _current;
    if (current == null || current.callId != callId || current.isTerminal) {
      return;
    }
    if (candidate.candidate.length > maxIceCandidateLength) {
      return;
    }
    if (!_localIceEnabled) {
      if (_localIceQueue.length < maxPendingIceCandidates) {
        _localIceQueue.add(candidate);
      }
      return;
    }
    unawaited(_sendIceRequest(callId, candidate));
  }

  void _enableIceAndFlush(String callId) {
    _localIceEnabled = true;
    if (_localIceQueue.isEmpty) {
      return;
    }
    final queued = List<WebRtcIceCandidate>.of(_localIceQueue);
    _localIceQueue.clear();
    for (final candidate in queued) {
      unawaited(_sendIceRequest(callId, candidate));
    }
  }

  Future<void> _sendIceRequest(
    String callId,
    WebRtcIceCandidate candidate,
  ) async {
    final current = _current;
    if (current == null || current.callId != callId || current.isTerminal) {
      return;
    }
    final connection = _connection;
    if (connection == null || connection.isClosed) {
      return;
    }
    try {
      await connection.request(
        methodIce,
        params: <String, dynamic>{
          'callId': callId,
          'candidate': candidate.toJson(),
        },
        timeout: const Duration(seconds: 5),
      );
    } catch (_) {
      _log('Видеозвонок: не удалось передать ICE-кандидата');
    }
  }

  Future<void> _flushPendingRemoteCandidates(String callId) async {
    final peer = _peer;
    if (peer == null) {
      return;
    }
    final queued = List<WebRtcIceCandidate>.of(_pendingRemoteCandidates);
    _pendingRemoteCandidates.clear();
    for (final candidate in queued) {
      if (!_isCurrentCall(callId) || _current!.isTerminal) {
        return;
      }
      try {
        await peer.addIceCandidate(candidate);
      } catch (_) {
        _log('Видеозвонок: не удалось применить ICE-кандидата');
      }
    }
  }

  void _handlePeerConnectionState(String callId, WebRtcConnectionState state) {
    if (!_isCurrentCall(callId)) {
      return;
    }
    final current = _current!;
    if (current.isTerminal) {
      return;
    }
    switch (state) {
      case WebRtcConnectionState.connected:
        _cancelConnectTimer();
        if (current.phase == VideoCallPhase.connecting) {
          _current = current.copyWith(
            phase: VideoCallPhase.active,
            connectedAt: _clock().toUtc(),
          );
          _emit();
          _log('Видеозвонок: соединение установлено');
          unawaited(_notifyOngoingSafe(callId));
        }
      case WebRtcConnectionState.failed:
        if (current.phase == VideoCallPhase.connecting ||
            current.phase == VideoCallPhase.active) {
          unawaited(
            _endSession(
              callId: callId,
              outcome: VideoCallOutcome.failed,
              error: 'Соединение потеряно',
              rpcMethod: methodEnd,
              rpcParams: <String, dynamic>{
                'callId': callId,
                'reason': 'connection_failed',
              },
            ),
          );
        }
      case WebRtcConnectionState.disconnected:
        _log('Видеозвонок: соединение нестабильно');
      case WebRtcConnectionState.newState:
      case WebRtcConnectionState.connecting:
      case WebRtcConnectionState.closed:
        break;
    }
  }

  // ---------------------------------------------------------------------------
  // Исходящий и входящий вызов
  // ---------------------------------------------------------------------------

  /// Начинает исходящий видеозвонок сопряжённому устройству [peerId].
  ///
  /// Бросает [VideoCallException], если сервис остановлен, уже идёт звонок
  /// или [peerId] некорректен. Отказ в разрешениях/сети завершает сессию
  /// с понятной ошибкой и записью в журнал.
  Future<VideoCallSession> startCall({
    required String peerId,
    required String peerName,
    bool video = true,
    bool relayOnly = false,
  }) async {
    if (_disposed) {
      throw const VideoCallException('Сервис видеозвонков остановлен');
    }
    if (hasActiveCall) {
      throw const VideoCallException('Уже идёт звонок');
    }
    final targetId = peerId.trim();
    if (!_isValidPeerId(targetId)) {
      throw const VideoCallException('Не указано устройство для звонка');
    }
    _endedTimer?.cancel();
    _endedTimer = null;
    _cancelSessionTimers();
    _resetMediaState();
    final now = _clock().toUtc();
    final callId = _newCallId();
    final displayName = _normalizePeerName(peerName);
    _localVideoRequested = video;
    _current = VideoCallSession(
      callId: callId,
      peerId: targetId,
      peerName: displayName,
      incoming: false,
      phase: VideoCallPhase.outgoingRinging,
      startedAt: now,
      route: relayOnly ? VideoCallRoute.cloud : VideoCallRoute.lan,
      video: video,
      relayOnly: relayOnly,
      cameraEnabled: video,
    );
    _emit();
    _log('Видеозвонок: исходящий вызов');

    final permission = await _requestPermissions(video: video);
    if (!_isCurrentCall(callId) ||
        _current!.phase != VideoCallPhase.outgoingRinging) {
      return _current ?? _fallback(callId);
    }
    if (!permission.granted) {
      await _endSession(
        callId: callId,
        outcome: VideoCallOutcome.failed,
        error: _permissionError(permission, video),
        permissionDenied: true,
      );
      return _current ?? _fallback(callId);
    }

    SecureConnection? connection;
    try {
      connection = await _resolveConnection(targetId);
    } catch (_) {
      connection = null;
    }
    if (!_isCurrentCall(callId) ||
        _current!.phase != VideoCallPhase.outgoingRinging) {
      return _current ?? _fallback(callId);
    }
    if (connection == null ||
        connection.isClosed ||
        !connection.isHandshakeComplete) {
      await _endSession(
        callId: callId,
        outcome: VideoCallOutcome.failed,
        error: 'Нет соединения с устройством',
      );
      return _current ?? _fallback(callId);
    }
    _connection = connection;
    _attachNotifications(connection);

    final prepared = await _preparePeer(
      callId,
      video: video,
      relayOnly: relayOnly,
    );
    if (!prepared) {
      return _current ?? _fallback(callId);
    }
    final peer = _peer;
    if (peer == null) {
      await _endSession(
        callId: callId,
        outcome: VideoCallOutcome.failed,
        error: 'Не удалось запустить WebRTC',
      );
      return _current ?? _fallback(callId);
    }

    _ringTimer = Timer(_ringTimeout, () {
      unawaited(_handleOutgoingTimeout(callId));
    });

    WebRtcSessionDescription offer;
    try {
      offer = await peer.createOffer();
      if (offer.sdp.length > maxSdpLength) {
        throw const WebRtcException('Слишком большой SDP offer');
      }
      await peer.setLocalDescription(offer);
    } catch (_) {
      if (_isCurrentCall(callId) && !_current!.isTerminal) {
        await _endSession(
          callId: callId,
          outcome: VideoCallOutcome.failed,
          error: 'Не удалось подготовить видеозвонок',
          rpcMethod: methodEnd,
          rpcParams: <String, dynamic>{
            'callId': callId,
            'reason': 'media_error',
          },
        );
      }
      return _current ?? _fallback(callId);
    }
    if (!_isCurrentCall(callId) || _current!.isTerminal) {
      return _current ?? _fallback(callId);
    }

    Map<String, dynamic> reply;
    try {
      reply = await connection.request(
        methodInvite,
        params: <String, dynamic>{
          'callId': callId,
          'name': _localName,
          'video': video,
          'relayOnly': relayOnly,
          'offer': offer.toJson(),
        },
        timeout: const Duration(seconds: 10),
      );
    } catch (_) {
      if (_isCurrentCall(callId) &&
          _current!.phase == VideoCallPhase.outgoingRinging) {
        await _endSession(
          callId: callId,
          outcome: VideoCallOutcome.failed,
          error: 'Не удалось отправить приглашение',
        );
      }
      return _current ?? _fallback(callId);
    }
    final current = _current;
    if (current == null || current.callId != callId) {
      return current ?? _fallback(callId);
    }
    if (reply['ok'] != true) {
      if (current.phase == VideoCallPhase.outgoingRinging) {
        final rawError = '${reply['error'] ?? ''}'.trim();
        if (rawError == 'busy') {
          await _endSession(
            callId: callId,
            outcome: VideoCallOutcome.busy,
            error: 'Абонент занят',
          );
        } else {
          await _endSession(
            callId: callId,
            outcome: VideoCallOutcome.failed,
            error: rawError.isEmpty ? 'Вызов отклонён' : rawError,
          );
        }
      }
      return _current ?? _fallback(callId);
    }
    if (!current.isTerminal) {
      _enableIceAndFlush(callId);
    }
    return _current ?? current;
  }

  VideoCallSession _fallback(String callId) {
    return VideoCallSession(
      callId: callId,
      peerId: '',
      peerName: 'Устройство',
      incoming: false,
      phase: VideoCallPhase.ended,
      outcome: VideoCallOutcome.failed,
      error: 'Звонок завершён',
    );
  }

  /// Обрабатывает входящий RPC `video_call_invite`.
  Future<Map<String, dynamic>> handleIncomingInvite(
    SecureConnection connection,
    Map<String, dynamic> params,
  ) async {
    if (_disposed) {
      return <String, dynamic>{'ok': false, 'error': 'unavailable'};
    }
    final callId = _validCallId(params['callId']);
    if (callId == null) {
      return <String, dynamic>{'ok': false, 'error': 'invalid_call_id'};
    }
    if (connection.isClosed || !connection.isHandshakeComplete) {
      return <String, dynamic>{'ok': false, 'error': 'unavailable'};
    }
    final video = _parseBool(params['video'], defaultValue: true);
    if (video == null) {
      return <String, dynamic>{'ok': false, 'error': 'invalid_params'};
    }
    final relayOnly = _parseBool(params['relayOnly'], defaultValue: false);
    if (relayOnly == null) {
      return <String, dynamic>{'ok': false, 'error': 'invalid_params'};
    }
    final rawName = params['name'];
    var inviteName = '';
    if (rawName != null) {
      if (rawName is! String) {
        return <String, dynamic>{'ok': false, 'error': 'invalid_params'};
      }
      inviteName = rawName.trim();
      if (inviteName.length > maxPeerNameLength) {
        return <String, dynamic>{'ok': false, 'error': 'invalid_params'};
      }
    }
    final parsedOffer = _parseDescription(
      params['offer'],
      expectedType: 'offer',
    );
    if (!parsedOffer.isOk) {
      return <String, dynamic>{'ok': false, 'error': parsedOffer.error};
    }
    if (hasActiveCall) {
      await _recordBusyInvite(connection, callId, inviteName);
      return <String, dynamic>{'ok': false, 'error': 'busy'};
    }
    _endedTimer?.cancel();
    _endedTimer = null;
    _cancelSessionTimers();
    _resetMediaState();
    final remoteId = (connection.remoteDeviceId ?? '').trim();
    final pairedName = (connection.peer?.name ?? '').trim();
    final peerName = _normalizePeerName(
      pairedName.isNotEmpty ? pairedName : inviteName,
    );
    final now = _clock().toUtc();
    _localVideoRequested = video;
    _pendingRemoteOffer = parsedOffer.description;
    _current = VideoCallSession(
      callId: callId,
      peerId: remoteId,
      peerName: peerName,
      incoming: true,
      phase: VideoCallPhase.incomingRinging,
      startedAt: now,
      route: relayOnly ? VideoCallRoute.cloud : VideoCallRoute.lan,
      video: video,
      relayOnly: relayOnly,
      cameraEnabled: video,
    );
    _connection = connection;
    _attachNotifications(connection);
    _emit();
    _log('Видеозвонок: входящий вызов');
    unawaited(_notifyIncomingSafe(callId));
    _ringTimer = Timer(_ringTimeout, () {
      unawaited(_handleIncomingTimeout(callId));
    });
    return <String, dynamic>{'ok': true};
  }

  Future<void> _handleOutgoingTimeout(String callId) async {
    final current = _current;
    if (current == null ||
        current.callId != callId ||
        current.phase != VideoCallPhase.outgoingRinging) {
      return;
    }
    await _endSession(
      callId: callId,
      outcome: VideoCallOutcome.missed,
      error: 'Нет ответа',
      rpcMethod: methodEnd,
      rpcParams: <String, dynamic>{'callId': callId, 'reason': 'timeout'},
    );
  }

  Future<void> _handleIncomingTimeout(String callId) async {
    final current = _current;
    if (current == null ||
        current.callId != callId ||
        current.phase != VideoCallPhase.incomingRinging) {
      return;
    }
    await _endSession(
      callId: callId,
      outcome: VideoCallOutcome.missed,
      error: 'Пропущен',
      rpcMethod: methodEnd,
      rpcParams: <String, dynamic>{'callId': callId, 'reason': 'timeout'},
    );
  }

  Future<void> _handleConnectTimeout(String callId) async {
    final current = _current;
    if (current == null ||
        current.callId != callId ||
        current.phase != VideoCallPhase.connecting) {
      return;
    }
    await _endSession(
      callId: callId,
      outcome: VideoCallOutcome.failed,
      error: 'Не удалось установить соединение',
      rpcMethod: methodEnd,
      rpcParams: <String, dynamic>{
        'callId': callId,
        'reason': 'connect_timeout',
      },
    );
  }

  /// Принимает входящий видеозвонок (запрашивает разрешения и медиа).
  Future<void> acceptCall() async {
    final current = _current;
    if (current == null || current.phase != VideoCallPhase.incomingRinging) {
      return;
    }
    final callId = current.callId;
    final connection = _connection;
    final offer = _pendingRemoteOffer;
    final video = current.video;
    final relayOnly = current.relayOnly;
    _cancelRingTimer();
    await _stopNotificationSafe();
    if (!_isCurrentCall(callId) ||
        _current!.phase != VideoCallPhase.incomingRinging) {
      return;
    }
    if (connection == null ||
        connection.isClosed ||
        !connection.isHandshakeComplete ||
        offer == null) {
      await _endSession(
        callId: callId,
        outcome: VideoCallOutcome.failed,
        error: connection == null || connection.isClosed
            ? 'Соединение потеряно'
            : 'Некорректное приглашение',
      );
      return;
    }
    _current = _current!.copyWith(phase: VideoCallPhase.connecting);
    _emit();

    final permission = await _requestPermissions(video: video);
    if (!_isCurrentCall(callId) ||
        _current!.phase != VideoCallPhase.connecting) {
      return;
    }
    if (!permission.granted) {
      await _endSession(
        callId: callId,
        outcome: VideoCallOutcome.failed,
        error: _permissionError(permission, video),
        rpcMethod: methodEnd,
        rpcParams: <String, dynamic>{
          'callId': callId,
          'reason': 'permission_denied',
        },
        permissionDenied: true,
      );
      return;
    }

    final prepared = await _preparePeer(
      callId,
      video: video,
      relayOnly: relayOnly,
    );
    if (!prepared) {
      return;
    }
    final peer = _peer;
    if (peer == null) {
      await _endSession(
        callId: callId,
        outcome: VideoCallOutcome.failed,
        error: 'Не удалось запустить WebRTC',
      );
      return;
    }
    if (!_isCurrentCall(callId) ||
        _current!.phase != VideoCallPhase.connecting) {
      return;
    }

    try {
      await peer.setRemoteDescription(offer);
      if (!_isCurrentCall(callId) ||
          _current!.phase != VideoCallPhase.connecting) {
        return;
      }
      _pendingRemoteOffer = null;
      _remoteDescriptionSet = true;
      await _flushPendingRemoteCandidates(callId);
      final answer = await peer.createAnswer();
      if (answer.sdp.length > maxSdpLength) {
        throw const WebRtcException('Слишком большой SDP answer');
      }
      await peer.setLocalDescription(answer);
      if (!_isCurrentCall(callId) ||
          _current!.phase != VideoCallPhase.connecting) {
        return;
      }
      final reply = await connection.request(
        methodAccept,
        params: <String, dynamic>{'callId': callId, 'answer': answer.toJson()},
        timeout: const Duration(seconds: 10),
      );
      if (!_isCurrentCall(callId) || _current!.isTerminal) {
        return;
      }
      if (reply['ok'] != true) {
        final rawError = '${reply['error'] ?? ''}'.trim();
        await _endSession(
          callId: callId,
          outcome: VideoCallOutcome.failed,
          error: rawError.isEmpty ? 'Вызов отклонён' : rawError,
        );
        return;
      }
      if (_current!.phase == VideoCallPhase.connecting) {
        _enableIceAndFlush(callId);
        _startConnectTimer(callId);
      }
      _log('Видеозвонок: ответ отправлен');
    } catch (_) {
      if (_isCurrentCall(callId) && !_current!.isTerminal) {
        await _endSession(
          callId: callId,
          outcome: VideoCallOutcome.failed,
          error: 'Не удалось установить соединение',
          rpcMethod: methodEnd,
          rpcParams: <String, dynamic>{
            'callId': callId,
            'reason': 'media_error',
          },
        );
      }
    }
  }

  /// Обрабатывает входящий RPC `video_call_accept` (на стороне звонящего).
  Future<Map<String, dynamic>> handleIncomingAccept(
    SecureConnection connection,
    Map<String, dynamic> params,
  ) async {
    final callId = _validCallId(params['callId']);
    if (callId == null) {
      return <String, dynamic>{'ok': false, 'error': 'invalid_call_id'};
    }
    final current = _current;
    if (current == null || current.callId != callId) {
      return <String, dynamic>{'ok': false, 'error': 'no_call'};
    }
    if (current.incoming || current.phase != VideoCallPhase.outgoingRinging) {
      return <String, dynamic>{'ok': false, 'error': 'no_call'};
    }
    if (!_matchesPeer(connection, current.peerId)) {
      return <String, dynamic>{'ok': false, 'error': 'wrong_peer'};
    }
    final parsedAnswer = _parseDescription(
      params['answer'],
      expectedType: 'answer',
    );
    if (!parsedAnswer.isOk) {
      await _endSession(
        callId: callId,
        outcome: VideoCallOutcome.failed,
        error: 'Некорректный ответ собеседника',
        rpcMethod: methodEnd,
        rpcParams: <String, dynamic>{
          'callId': callId,
          'reason': 'invalid_answer',
        },
      );
      return <String, dynamic>{'ok': false, 'error': parsedAnswer.error};
    }
    final peer = _peer;
    if (peer == null) {
      await _endSession(
        callId: callId,
        outcome: VideoCallOutcome.failed,
        error: 'Соединение потеряно',
      );
      return <String, dynamic>{'ok': false, 'error': 'no_peer'};
    }
    _cancelRingTimer();
    _current = current.copyWith(phase: VideoCallPhase.connecting);
    _emit();
    try {
      await peer.setRemoteDescription(parsedAnswer.description!);
      if (!_isCurrentCall(callId) || _current!.isTerminal) {
        return <String, dynamic>{'ok': false, 'error': 'no_call'};
      }
      _remoteDescriptionSet = true;
      await _flushPendingRemoteCandidates(callId);
      _enableIceAndFlush(callId);
      _startConnectTimer(callId);
      _log('Видеозвонок: принят собеседником');
      return <String, dynamic>{'ok': true};
    } catch (_) {
      if (_isCurrentCall(callId) && !_current!.isTerminal) {
        await _endSession(
          callId: callId,
          outcome: VideoCallOutcome.failed,
          error: 'Не удалось установить соединение',
          rpcMethod: methodEnd,
          rpcParams: <String, dynamic>{
            'callId': callId,
            'reason': 'media_error',
          },
        );
      }
      return <String, dynamic>{'ok': false, 'error': 'negotiation_failed'};
    }
  }

  /// Отклоняет входящий видеозвонок.
  Future<void> rejectCall() async {
    final current = _current;
    if (current == null || current.phase != VideoCallPhase.incomingRinging) {
      return;
    }
    await _endSession(
      callId: current.callId,
      outcome: VideoCallOutcome.declined,
      error: 'Вызов отклонён',
      rpcMethod: methodReject,
      rpcParams: <String, dynamic>{
        'callId': current.callId,
        'reason': 'declined',
      },
    );
  }

  /// Обрабатывает входящий RPC `video_call_reject` (на стороне звонящего).
  Future<Map<String, dynamic>> handleIncomingReject(
    SecureConnection connection,
    Map<String, dynamic> params,
  ) async {
    final callId = _validCallId(params['callId']);
    if (callId == null) {
      return <String, dynamic>{'ok': false, 'error': 'invalid_call_id'};
    }
    final current = _current;
    if (current == null || current.callId != callId) {
      return <String, dynamic>{'ok': false, 'error': 'no_call'};
    }
    if (current.phase == VideoCallPhase.ended) {
      return <String, dynamic>{'ok': true};
    }
    if (current.incoming || current.phase != VideoCallPhase.outgoingRinging) {
      return <String, dynamic>{'ok': false, 'error': 'no_call'};
    }
    if (!_matchesPeer(connection, current.peerId)) {
      return <String, dynamic>{'ok': false, 'error': 'wrong_peer'};
    }
    final reason = _validReason(params['reason']);
    if (reason == null) {
      return <String, dynamic>{'ok': false, 'error': 'invalid_params'};
    }
    final VideoCallOutcome outcome;
    final String error;
    if (reason == 'busy') {
      outcome = VideoCallOutcome.busy;
      error = 'Абонент занят';
    } else if (reason == 'timeout') {
      outcome = VideoCallOutcome.missed;
      error = 'Нет ответа';
    } else {
      outcome = VideoCallOutcome.rejected;
      error = 'Вызов отклонён';
    }
    await _endSession(callId: callId, outcome: outcome, error: error);
    return <String, dynamic>{'ok': true};
  }

  /// Обрабатывает входящий RPC `video_call_ice`.
  ///
  /// Принимает trickle-кандидата, а при `restart: true` + `offer` выполняет
  /// пересогласование (ICE restart) и возвращает `answer`.
  Future<Map<String, dynamic>> handleIncomingIce(
    SecureConnection connection,
    Map<String, dynamic> params,
  ) async {
    final callId = _validCallId(params['callId']);
    if (callId == null) {
      return <String, dynamic>{'ok': false, 'error': 'invalid_call_id'};
    }
    final current = _current;
    if (current == null || current.callId != callId) {
      return <String, dynamic>{'ok': false, 'error': 'no_call'};
    }
    if (current.phase == VideoCallPhase.ended) {
      return <String, dynamic>{'ok': false, 'error': 'no_call'};
    }
    if (!_matchesPeer(connection, current.peerId)) {
      return <String, dynamic>{'ok': false, 'error': 'wrong_peer'};
    }
    final restart = params['restart'] == true;
    final hasOffer = params.containsKey('offer');
    if (restart || hasOffer) {
      if (current.phase != VideoCallPhase.active &&
          current.phase != VideoCallPhase.connecting) {
        return <String, dynamic>{'ok': false, 'error': 'no_call'};
      }
      final peer = _peer;
      if (peer == null) {
        return <String, dynamic>{'ok': false, 'error': 'no_peer'};
      }
      final parsedOffer = _parseDescription(
        params['offer'],
        expectedType: 'offer',
      );
      if (!parsedOffer.isOk) {
        return <String, dynamic>{'ok': false, 'error': parsedOffer.error};
      }
      final route = _parseRoute(params['route']);
      if (route != null && _current != null && _current!.route != route) {
        _current = _current!.copyWith(route: route);
        _emit();
      }
      try {
        await peer.setRemoteDescription(parsedOffer.description!);
        final answer = await peer.createAnswer();
        if (answer.sdp.length > maxSdpLength) {
          return <String, dynamic>{'ok': false, 'error': 'answer_too_large'};
        }
        await peer.setLocalDescription(answer);
        if (!_isCurrentCall(callId) || _current!.isTerminal) {
          return <String, dynamic>{'ok': false, 'error': 'no_call'};
        }
        _remoteDescriptionSet = true;
        _log('Видеозвонок: ICE restart принят');
        return <String, dynamic>{'ok': true, 'answer': answer.toJson()};
      } catch (_) {
        return <String, dynamic>{'ok': false, 'error': 'negotiation_failed'};
      }
    }
    final candidate = _parseIceCandidate(params['candidate']);
    if (candidate == null) {
      return <String, dynamic>{'ok': false, 'error': 'invalid_candidate'};
    }
    final peer = _peer;
    if (peer == null || !_remoteDescriptionSet || _queueRemoteCandidates) {
      if (_pendingRemoteCandidates.length >= maxPendingIceCandidates) {
        return <String, dynamic>{'ok': false, 'error': 'too_many_candidates'};
      }
      _pendingRemoteCandidates.add(candidate);
      return <String, dynamic>{'ok': true, 'queued': true};
    }
    try {
      await peer.addIceCandidate(candidate);
      return <String, dynamic>{'ok': true};
    } catch (_) {
      return <String, dynamic>{'ok': false, 'error': 'ice_failed'};
    }
  }

  /// Обрабатывает входящий RPC `video_call_end`.
  Future<Map<String, dynamic>> handleIncomingEnd(
    SecureConnection connection,
    Map<String, dynamic> params,
  ) async {
    final callId = _validCallId(params['callId']);
    if (callId == null) {
      return <String, dynamic>{'ok': false, 'error': 'invalid_call_id'};
    }
    final current = _current;
    if (current == null || current.callId != callId) {
      return <String, dynamic>{'ok': false, 'error': 'no_call'};
    }
    if (current.phase == VideoCallPhase.ended) {
      return <String, dynamic>{'ok': true};
    }
    if (!_matchesPeer(connection, current.peerId)) {
      return <String, dynamic>{'ok': false, 'error': 'wrong_peer'};
    }
    final reason = _validReason(params['reason']);
    if (reason == null) {
      return <String, dynamic>{'ok': false, 'error': 'invalid_params'};
    }
    final wasConnected =
        current.phase == VideoCallPhase.active || current.connectedAt != null;
    final VideoCallOutcome outcome;
    final String? error;
    if (wasConnected) {
      outcome = VideoCallOutcome.ended;
      error = null;
    } else if (reason == 'timeout') {
      outcome = VideoCallOutcome.missed;
      error = current.incoming ? 'Пропущен' : 'Нет ответа';
    } else if (reason == 'permission_denied') {
      outcome = VideoCallOutcome.failed;
      error = 'Нет доступа к камере или микрофону';
    } else if (reason == 'media_error' ||
        reason == 'connection_failed' ||
        reason == 'renegotiation_failed' ||
        reason == 'connect_timeout') {
      outcome = VideoCallOutcome.failed;
      error = 'Соединение потеряно';
    } else {
      outcome = VideoCallOutcome.missed;
      error = current.incoming ? 'Пропущен' : 'Вызов отменён';
    }
    await _endSession(callId: callId, outcome: outcome, error: error);
    return <String, dynamic>{'ok': true};
  }

  /// Обрабатывает notification `video_call_ice`/`video_call_end` (fallback).
  void handleIncomingCallEvent(
    SecureConnection connection,
    Map<String, dynamic> envelope,
  ) {
    final event = '${envelope['event'] ?? ''}';
    if (!event.startsWith('video_call_')) {
      return;
    }
    final rawData = envelope['data'];
    if (rawData is! Map) {
      return;
    }
    final data = Map<String, dynamic>.from(rawData);
    switch (event) {
      case methodIce:
        unawaited(handleIncomingIce(connection, data));
      case methodEnd:
        unawaited(handleIncomingEnd(connection, data));
      default:
        break;
    }
  }

  /// Завершает текущий видеозвонок (любая активная фаза).
  Future<void> endCall() async {
    final current = _current;
    if (current == null || current.isTerminal) {
      return;
    }
    final wasConnected =
        current.phase == VideoCallPhase.active || current.connectedAt != null;
    await _endSession(
      callId: current.callId,
      outcome: VideoCallOutcome.ended,
      error: wasConnected ? null : 'Вызов отменён',
      rpcMethod: methodEnd,
      rpcParams: <String, dynamic>{
        'callId': current.callId,
        'reason': wasConnected ? 'ended' : 'cancelled',
      },
    );
  }

  /// Централизованное завершение: таймеры, уведомления, треки, RPC, история.
  Future<void> _endSession({
    required String callId,
    required VideoCallOutcome outcome,
    String? error,
    String? rpcMethod,
    Map<String, dynamic>? rpcParams,
    bool permissionDenied = false,
  }) async {
    final current = _current;
    if (current == null || current.callId != callId) {
      return;
    }
    if (current.isTerminal || _endingCallId == callId) {
      return;
    }
    _endingCallId = callId;
    _cancelSessionTimers();
    final now = _clock().toUtc();
    final connection = _connection;
    final subscription = _notificationSub;
    final peer = _peer;
    final gateway = _gateway;
    _connection = null;
    _notificationSub = null;
    _peer = null;
    _gateway = null;
    _remoteStream = null;
    _pendingRemoteOffer = null;
    _pendingRemoteCandidates.clear();
    _localIceQueue.clear();
    _localIceEnabled = false;
    _remoteDescriptionSet = false;
    _queueRemoteCandidates = false;
    _renegotiating = false;
    final ended = current.copyWith(
      phase: VideoCallPhase.ended,
      endedAt: now,
      outcome: outcome,
      error: error,
      permissionDenied: permissionDenied || current.permissionDenied,
    );
    _current = ended;
    _emit();
    try {
      await _stopNotificationSafe();
      if (peer != null) {
        try {
          await peer.close();
        } catch (_) {}
      }
      if (gateway != null) {
        try {
          await gateway.dispose();
        } catch (_) {}
      }
      try {
        await subscription?.cancel();
      } catch (_) {}
      if (connection != null && !connection.isClosed && rpcMethod != null) {
        try {
          await connection.request(
            rpcMethod,
            params: rpcParams ?? <String, dynamic>{'callId': callId},
            timeout: const Duration(seconds: 5),
          );
        } catch (_) {
          // Соединение могло закрыться — завершение звонка не отменяется.
        }
      }
      await _recordHistory(ended);
      final latest = _current;
      if (latest != null &&
          latest.callId == callId &&
          latest.phase == VideoCallPhase.ended) {
        _scheduleEndedDismiss(callId);
      }
    } finally {
      if (_endingCallId == callId) {
        _endingCallId = null;
      }
    }
  }

  void _scheduleEndedDismiss(String callId) {
    _endedTimer?.cancel();
    _endedTimer = Timer(_endedDisplay, () {
      _endedTimer = null;
      final current = _current;
      if (current != null &&
          current.callId == callId &&
          current.phase == VideoCallPhase.ended) {
        _current = null;
        _emit();
      }
    });
  }

  /// Немедленно скрывает завершённый звонок.
  void dismissEndedCall() {
    final current = _current;
    if (current == null || current.phase != VideoCallPhase.ended) {
      return;
    }
    _endedTimer?.cancel();
    _endedTimer = null;
    _current = null;
    _emit();
  }

  // ---------------------------------------------------------------------------
  // Управление звонком и смена сети
  // ---------------------------------------------------------------------------

  /// Переключает микрофон (mute/unmute) во время активного звонка.
  Future<void> toggleMute() async {
    final current = _current;
    if (current == null || current.phase != VideoCallPhase.active) {
      return;
    }
    await setMuted(!current.muted);
  }

  /// Устанавливает режим mute и применяет его к аудиотреку.
  Future<void> setMuted(bool muted) async {
    final current = _current;
    if (current == null || current.phase != VideoCallPhase.active) {
      return;
    }
    if (current.muted == muted) {
      return;
    }
    final peer = _peer;
    _current = current.copyWith(muted: muted);
    _emit();
    if (peer == null) {
      return;
    }
    try {
      await peer.setMuted(muted);
    } catch (_) {
      if (_isCurrentCall(current.callId) &&
          _current!.phase == VideoCallPhase.active) {
        _current = _current!.copyWith(muted: current.muted);
        _emit();
      }
      _log('Видеозвонок: не удалось переключить микрофон');
    }
  }

  /// Включает/выключает видеотрек (камеру) без сброса соединения.
  Future<void> setCameraEnabled(bool enabled) async {
    final current = _current;
    if (current == null ||
        current.phase != VideoCallPhase.active ||
        !current.video) {
      return;
    }
    if (current.cameraEnabled == enabled) {
      return;
    }
    final peer = _peer;
    _current = current.copyWith(cameraEnabled: enabled);
    _emit();
    if (peer == null) {
      return;
    }
    try {
      await peer.setCameraEnabled(enabled);
    } catch (_) {
      if (_isCurrentCall(current.callId) &&
          _current!.phase == VideoCallPhase.active) {
        _current = _current!.copyWith(cameraEnabled: current.cameraEnabled);
        _emit();
      }
      _log('Видеозвонок: не удалось переключить камеру');
    }
  }

  /// Переключает фронтальную/основную камеру; возвращает успех.
  Future<bool> switchCamera() async {
    final current = _current;
    if (current == null ||
        current.phase != VideoCallPhase.active ||
        !current.video) {
      return false;
    }
    final peer = _peer;
    if (peer == null) {
      return false;
    }
    try {
      final switched = await peer.switchCamera();
      if (switched && _isCurrentCall(current.callId)) {
        final latest = _current!;
        if (latest.phase == VideoCallPhase.active) {
          _current = latest.copyWith(frontCamera: !current.frontCamera);
          _emit();
        }
      }
      return switched;
    } catch (_) {
      _log('Видеозвонок: не удалось переключить камеру');
      return false;
    }
  }

  /// Включает/выключает громкую связь (динамик/наушник).
  Future<void> setSpeaker(bool enabled) async {
    final current = _current;
    if (current == null || current.isTerminal) {
      return;
    }
    final peer = _peer;
    if (peer != null) {
      try {
        await peer.setSpeaker(enabled);
      } catch (_) {
        _log('Видеозвонок: не удалось переключить динамик');
      }
    }
    final latest = _current;
    if (latest != null &&
        latest.callId == current.callId &&
        !latest.isTerminal) {
      _current = latest.copyWith(speakerOn: enabled);
      _emit();
    }
  }

  /// Сворачивает полноэкранный звонок в компактный плавающий PiP-виджет.
  void toggleMinimize() {
    final current = _current;
    if (current == null || current.isTerminal) {
      return;
    }
    _current = current.copyWith(minimized: !current.minimized);
    _emit();
  }

  /// Смена сети/маршрута: обновляет route и при активном звонке перезапускает
  /// ICE с новым offer/answer (renegotiation поверх `video_call_ice`).
  Future<void> handleNetworkChange(VideoCallRoute route) async {
    final current = _current;
    if (current == null || current.isTerminal) {
      return;
    }
    final callId = current.callId;
    if (current.route != route) {
      _current = current.copyWith(route: route);
      _emit();
      _log('Видеозвонок: маршрут изменён');
    }
    final latest = _current;
    if (latest == null || latest.callId != callId || latest.isTerminal) {
      return;
    }
    if (latest.phase != VideoCallPhase.active &&
        latest.phase != VideoCallPhase.connecting) {
      return;
    }
    if (!_remoteDescriptionSet || _renegotiating) {
      return;
    }
    final peer = _peer;
    final connection = _connection;
    if (peer == null || connection == null || connection.isClosed) {
      return;
    }
    _renegotiating = true;
    _queueRemoteCandidates = true;
    _localIceEnabled = false;
    try {
      await peer.restartIce();
      if (!_isCurrentCall(callId) || _current!.isTerminal) {
        return;
      }
      final offer = await peer.createOffer();
      if (offer.sdp.length > maxSdpLength) {
        throw const WebRtcException('Слишком большой SDP offer');
      }
      await peer.setLocalDescription(offer);
      if (!_isCurrentCall(callId) || _current!.isTerminal) {
        return;
      }
      final reply = await connection.request(
        methodIce,
        params: <String, dynamic>{
          'callId': callId,
          'restart': true,
          'route': route.name,
          'offer': offer.toJson(),
        },
        timeout: const Duration(seconds: 10),
      );
      if (!_isCurrentCall(callId) || _current!.isTerminal) {
        return;
      }
      final parsedAnswer = _parseDescription(
        reply['answer'],
        expectedType: 'answer',
      );
      if (reply['ok'] != true || !parsedAnswer.isOk) {
        await _endSession(
          callId: callId,
          outcome: VideoCallOutcome.failed,
          error: 'Соединение потеряно',
          rpcMethod: methodEnd,
          rpcParams: <String, dynamic>{
            'callId': callId,
            'reason': 'renegotiation_failed',
          },
        );
        return;
      }
      await peer.setRemoteDescription(parsedAnswer.description!);
      if (!_isCurrentCall(callId) || _current!.isTerminal) {
        return;
      }
      _remoteDescriptionSet = true;
      _log('Видеозвонок: ICE перезапущен');
    } catch (_) {
      if (_isCurrentCall(callId) && !_current!.isTerminal) {
        await _endSession(
          callId: callId,
          outcome: VideoCallOutcome.failed,
          error: 'Соединение потеряно',
          rpcMethod: methodEnd,
          rpcParams: <String, dynamic>{
            'callId': callId,
            'reason': 'renegotiation_failed',
          },
        );
      }
    } finally {
      _renegotiating = false;
      _queueRemoteCandidates = false;
      if (_isCurrentCall(callId) && !_current!.isTerminal) {
        _enableIceAndFlush(callId);
        unawaited(_flushPendingRemoteCandidates(callId));
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Освобождение ресурсов
  // ---------------------------------------------------------------------------

  /// Останавливает активный звонок, закрывает треки/шлюз и освобождает ресурсы.
  /// Идемпотентен.
  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _cancelSessionTimers();
    _endedTimer?.cancel();
    _endedTimer = null;
    final subscription = _notificationSub;
    _notificationSub = null;
    final peer = _peer;
    final gateway = _gateway;
    _connection = null;
    _peer = null;
    _gateway = null;
    _current = null;
    _remoteStream = null;
    _pendingRemoteOffer = null;
    _pendingRemoteCandidates.clear();
    _localIceQueue.clear();
    _localIceEnabled = false;
    _remoteDescriptionSet = false;
    _queueRemoteCandidates = false;
    _renegotiating = false;
    try {
      await _notifications.stop();
    } catch (_) {}
    if (peer != null) {
      try {
        await peer.close();
      } catch (_) {}
    }
    if (gateway != null) {
      try {
        await gateway.dispose();
      } catch (_) {}
    }
    try {
      await subscription?.cancel();
    } catch (_) {}
    if (!_stateController.isClosed) {
      await _stateController.close();
    }
  }
}
