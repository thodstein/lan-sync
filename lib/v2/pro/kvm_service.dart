/// Zero-Lag KVM: xcap DXGI → NVENC/Media Foundation H.264/HEVC → iroh QUIC →
/// Android, сенсорный ввод через enigo, бюджет задержки <150 мс, деградация
/// качества и Privacy Curtain (чёрный экран ПК).
library;

import 'dart:async';

import 'package:flutter/services.dart';

import '../agent/voice_models.dart';
import 'pro_common.dart';

class KvmException implements Exception {
  const KvmException(this.message);

  final String message;

  @override
  String toString() => 'KvmException: $message';
}

class KvmAuthException extends KvmException {
  const KvmAuthException(super.message);
}

enum KvmCodec { h264, hevc }

/// Профиль потока KVM. Лестница деградации качества при превышении бюджета.
class KvmStreamProfile {
  const KvmStreamProfile({
    required this.name,
    required this.width,
    required this.height,
    required this.fps,
    required this.bitrateKbps,
    this.codec = KvmCodec.h264,
    this.encoder = 'nvenc',
  });

  final String name;
  final int width;
  final int height;
  final int fps;
  final int bitrateKbps;
  final KvmCodec codec;
  final String encoder;

  static const List<KvmStreamProfile> ladder = <KvmStreamProfile>[
    KvmStreamProfile(
      name: '1080p60',
      width: 1920,
      height: 1080,
      fps: 60,
      bitrateKbps: 8000,
    ),
    KvmStreamProfile(
      name: '1080p30',
      width: 1920,
      height: 1080,
      fps: 30,
      bitrateKbps: 4000,
    ),
    KvmStreamProfile(
      name: '720p30',
      width: 1280,
      height: 720,
      fps: 30,
      bitrateKbps: 2500,
    ),
    KvmStreamProfile(
      name: '540p30',
      width: 960,
      height: 540,
      fps: 30,
      bitrateKbps: 1500,
    ),
    KvmStreamProfile(
      name: '360p20',
      width: 640,
      height: 360,
      fps: 20,
      bitrateKbps: 700,
    ),
  ];

  Map<String, dynamic> toJson() => <String, dynamic>{
    'name': name,
    'width': width,
    'height': height,
    'fps': fps,
    'bitrateKbps': bitrateKbps,
    'codec': codec.name,
    'encoder': encoder,
  };
}

/// Замер задержки по этапам конвейера KVM.
class KvmLatencyStages {
  const KvmLatencyStages({
    required this.captureMs,
    required this.encodeMs,
    required this.networkMs,
    required this.decodeMs,
    required this.renderMs,
  });

  final int captureMs;
  final int encodeMs;
  final int networkMs;
  final int decodeMs;
  final int renderMs;

  int get totalMs => captureMs + encodeMs + networkMs + decodeMs + renderMs;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'captureMs': captureMs,
    'encodeMs': encodeMs,
    'networkMs': networkMs,
    'decodeMs': decodeMs,
    'renderMs': renderMs,
    'totalMs': totalMs,
  };
}

class KvmLatencyBudget {
  const KvmLatencyBudget({
    this.maxTotalMs = 150,
    this.maxCaptureMs = 15,
    this.maxEncodeMs = 45,
    this.maxNetworkMs = 45,
    this.maxDecodeMs = 25,
    this.maxRenderMs = 25,
  });

  final int maxTotalMs;
  final int maxCaptureMs;
  final int maxEncodeMs;
  final int maxNetworkMs;
  final int maxDecodeMs;
  final int maxRenderMs;

  KvmBudgetEvaluation evaluate(KvmLatencyStages stages) {
    final violations = <String>[];
    if (stages.captureMs > maxCaptureMs) {
      violations.add('capture');
    }
    if (stages.encodeMs > maxEncodeMs) {
      violations.add('encode');
    }
    if (stages.networkMs > maxNetworkMs) {
      violations.add('network');
    }
    if (stages.decodeMs > maxDecodeMs) {
      violations.add('decode');
    }
    if (stages.renderMs > maxRenderMs) {
      violations.add('render');
    }
    if (stages.totalMs > maxTotalMs) {
      violations.add('total');
    }
    return KvmBudgetEvaluation(
      withinBudget: violations.isEmpty,
      totalMs: stages.totalMs,
      violations: List<String>.unmodifiable(violations),
    );
  }
}

class KvmBudgetEvaluation {
  const KvmBudgetEvaluation({
    required this.withinBudget,
    required this.totalMs,
    required this.violations,
  });

  final bool withinBudget;
  final int totalMs;
  final List<String> violations;
}

// ---------------------------------------------------------------------------
// Захват (xcap DXGI), энкодер (NVENC/MF), декодер (Android), транспорт (iroh)
// ---------------------------------------------------------------------------

abstract class KvmCaptureSource {
  Future<CapturedFrame> capture();
}

/// Захват основного монитора через xcap/DXGI (нативный канал).
class XcapKvmCaptureSource implements KvmCaptureSource {
  XcapKvmCaptureSource({MethodChannel? channel, DateTime Function()? clock})
    : _channel = channel ?? const MethodChannel('lan_sync/screen_capture'),
      _clock = clock ?? DateTime.now;

  final MethodChannel _channel;
  final DateTime Function() _clock;

  @override
  Future<CapturedFrame> capture() async {
    try {
      final rawMonitors = await _channel.invokeMethod<List<dynamic>>(
        'listMonitors',
      );
      MonitorInfo? primary;
      if (rawMonitors != null) {
        for (final item in rawMonitors) {
          if (item is Map) {
            final monitor = MonitorInfo.fromJson(
              Map<String, dynamic>.from(item),
            );
            if (primary == null || monitor.isPrimary) {
              primary = monitor;
              if (monitor.isPrimary) {
                break;
              }
            }
          }
        }
      }
      if (primary == null) {
        throw const KvmException('Не найден монитор для захвата KVM');
      }
      final stopwatch = Stopwatch()..start();
      final raw = await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'captureMonitor',
        <String, dynamic>{'monitorId': primary.id},
      );
      stopwatch.stop();
      if (raw == null || raw['bytes'] is! Uint8List) {
        throw const KvmException('Пустой кадр захвата KVM');
      }
      final bytes = raw['bytes'] as Uint8List;
      final width =
          (raw['width'] as num?)?.toInt() ?? primary.bounds.width.toInt();
      final height =
          (raw['height'] as num?)?.toInt() ?? primary.bounds.height.toInt();
      final latencyMs =
          (raw['latencyMs'] as num?)?.toInt() ?? stopwatch.elapsedMilliseconds;
      return CapturedFrame(
        monitorId: primary.id,
        imageBytes: bytes,
        width: width,
        height: height,
        screenRect: primary.bounds,
        scaleFactor:
            (raw['scaleFactor'] as num?)?.toDouble() ?? primary.scaleFactor,
        capturedAt: _clock(),
        latencyMs: latencyMs,
        mimeType: '${raw['mimeType'] ?? 'image/png'}',
      );
    } on KvmException {
      rethrow;
    } on MissingPluginException {
      throw const KvmException('Захват экрана xcap/DXGI недоступен');
    } on PlatformException catch (error) {
      throw KvmException('Ошибка захвата KVM: ${error.message ?? error.code}');
    }
  }
}

class EncodedKvmFrame {
  const EncodedKvmFrame({
    required this.frameId,
    required this.bytes,
    required this.codec,
    required this.width,
    required this.height,
    required this.isKeyFrame,
    required this.encodeMs,
    required this.profile,
    this.blackFrame = false,
  });

  final int frameId;
  final Uint8List bytes;
  final KvmCodec codec;
  final int width;
  final int height;
  final bool isKeyFrame;
  final int encodeMs;
  final KvmStreamProfile profile;
  final bool blackFrame;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'frameId': frameId,
    'codec': codec.name,
    'width': width,
    'height': height,
    'keyFrame': isKeyFrame,
    'encodeMs': encodeMs,
    'profile': profile.name,
    'bytes': bytes.length,
  };
}

abstract class KvmVideoEncoder {
  String get backend;

  Future<EncodedKvmFrame> encode(
    CapturedFrame frame,
    KvmStreamProfile profile, {
    required int frameId,
  });

  Future<void> reset();
}

/// NVENC / Media Foundation H.264/HEVC энкодер (нативный канал).
class NvencMediaFoundationEncoder implements KvmVideoEncoder {
  NvencMediaFoundationEncoder({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('lan_sync/kvm_encoder');

  final MethodChannel _channel;

  @override
  String get backend => 'nvenc-mediafoundation';

  @override
  Future<EncodedKvmFrame> encode(
    CapturedFrame frame,
    KvmStreamProfile profile, {
    required int frameId,
  }) async {
    try {
      final raw = await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'encodeFrame',
        <String, dynamic>{
          'frameId': frameId,
          'bytes': frame.imageBytes,
          'width': frame.width,
          'height': frame.height,
          'profile': profile.toJson(),
          'codec': profile.codec.name,
        },
      );
      if (raw == null || raw['bytes'] is! Uint8List) {
        throw const KvmException('Энкодер не вернул видеокадр');
      }
      final bytes = raw['bytes'] as Uint8List;
      return EncodedKvmFrame(
        frameId: frameId,
        bytes: bytes,
        codec: profile.codec,
        width: (raw['width'] as num?)?.toInt() ?? profile.width,
        height: (raw['height'] as num?)?.toInt() ?? profile.height,
        isKeyFrame: raw['keyFrame'] == true,
        encodeMs: (raw['encodeMs'] as num?)?.toInt() ?? 0,
        profile: profile,
        blackFrame: raw['blackFrame'] == true,
      );
    } on KvmException {
      rethrow;
    } on MissingPluginException {
      throw const KvmException(
        'Аппаратный энкодер NVENC/Media Foundation недоступен',
      );
    } on PlatformException catch (error) {
      throw KvmException('Ошибка энкодера KVM: ${error.message ?? error.code}');
    }
  }

  @override
  Future<void> reset() async {
    try {
      await _channel.invokeMethod<void>('resetEncoder');
    } catch (_) {
      // Канал может быть недоступен.
    }
  }
}

/// Декодер H.264/HEVC на стороне Android (MediaCodec).
abstract class KvmVideoDecoder {
  Future<Uint8List> decode(EncodedKvmFrame frame);
}

class AndroidMediaCodecKvmDecoder implements KvmVideoDecoder {
  AndroidMediaCodecKvmDecoder({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('lan_sync/kvm_decoder');

  final MethodChannel _channel;

  @override
  Future<Uint8List> decode(EncodedKvmFrame frame) async {
    try {
      final raw = await _channel.invokeMethod<Uint8List>(
        'decodeFrame',
        <String, dynamic>{
          'frameId': frame.frameId,
          'bytes': frame.bytes,
          'codec': frame.codec.name,
          'keyFrame': frame.isKeyFrame,
        },
      );
      return raw ?? Uint8List(0);
    } on MissingPluginException {
      throw const KvmException('Декодер MediaCodec недоступен');
    } on PlatformException catch (error) {
      throw KvmException('Ошибка декодера KVM: ${error.message ?? error.code}');
    }
  }
}

class KvmTransportAck {
  const KvmTransportAck({
    required this.networkMs,
    required this.decodeMs,
    required this.renderMs,
  });

  final int networkMs;
  final int decodeMs;
  final int renderMs;
}

abstract class KvmTransport {
  Future<void> connect(String deviceId);

  Future<KvmTransportAck> send(
    EncodedKvmFrame frame, {
    required String sessionToken,
  });

  Future<void> close();
}

/// iroh P2P QUIC транспорт до Android (нативный канал).
class IrohQuicKvmTransport implements KvmTransport {
  IrohQuicKvmTransport({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('lan_sync/iroh_kvm');

  final MethodChannel _channel;

  @override
  Future<void> connect(String deviceId) async {
    try {
      await _channel.invokeMethod<void>('connect', <String, dynamic>{
        'deviceId': deviceId,
      });
    } on MissingPluginException {
      throw const KvmException('Транспорт iroh QUIC недоступен на платформе');
    } on PlatformException catch (error) {
      throw KvmException(
        'Не удалось подключиться к KVM: ${error.message ?? error.code}',
      );
    }
  }

  @override
  Future<KvmTransportAck> send(
    EncodedKvmFrame frame, {
    required String sessionToken,
  }) async {
    try {
      final stopwatch = Stopwatch()..start();
      final raw = await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'sendFrame',
        <String, dynamic>{
          'frameId': frame.frameId,
          'bytes': frame.bytes,
          'codec': frame.codec.name,
          'keyFrame': frame.isKeyFrame,
          'width': frame.width,
          'height': frame.height,
          'token': sessionToken,
        },
      );
      stopwatch.stop();
      return KvmTransportAck(
        networkMs:
            (raw?['networkMs'] as num?)?.toInt() ??
            stopwatch.elapsedMilliseconds,
        decodeMs: (raw?['decodeMs'] as num?)?.toInt() ?? 0,
        renderMs: (raw?['renderMs'] as num?)?.toInt() ?? 0,
      );
    } on MissingPluginException {
      throw const KvmException('Транспорт iroh QUIC недоступен на платформе');
    } on PlatformException catch (error) {
      throw KvmException(
        'Ошибка передачи кадра KVM: ${error.message ?? error.code}',
      );
    }
  }

  @override
  Future<void> close() async {
    try {
      await _channel.invokeMethod<void>('close');
    } catch (_) {
      // Канал мог быть уже закрыт.
    }
  }
}

// ---------------------------------------------------------------------------
// Privacy Curtain и ввод
// ---------------------------------------------------------------------------

abstract class PrivacyCurtainController {
  bool get isEngaged;

  Future<void> engage();

  Future<void> disengage();

  Future<void> toggle();
}

/// Нативный чёрный полноэкранный оверлей поверх всех мониторов ПК.
class PlatformPrivacyCurtain implements PrivacyCurtainController {
  PlatformPrivacyCurtain({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('lan_sync/kvm');

  final MethodChannel _channel;
  bool _engaged = false;

  @override
  bool get isEngaged => _engaged;

  @override
  Future<void> engage() => _setEnabled(true);

  @override
  Future<void> disengage() => _setEnabled(false);

  @override
  Future<void> toggle() => _setEnabled(!_engaged);

  Future<void> _setEnabled(bool enabled) async {
    try {
      await _channel.invokeMethod<void>('setPrivacyCurtain', <String, dynamic>{
        'enabled': enabled,
      });
      _engaged = enabled;
    } on MissingPluginException {
      throw const KvmException('Privacy Curtain недоступен на платформе');
    } on PlatformException catch (error) {
      throw KvmException(
        'Ошибка Privacy Curtain: ${error.message ?? error.code}',
      );
    }
  }
}

abstract class KvmInputSink {
  Future<void> pointerDown(double x, double y, {String button = 'left'});

  Future<void> pointerMove(double x, double y);

  Future<void> pointerUp(double x, double y);

  Future<void> scroll(double delta, double x, double y);

  Future<void> keyTap(String key);

  Future<void> releaseAll();
}

/// Сенсорный ввод Android → enigo (нативный канал ввода).
class EnigoKvmInputSink implements KvmInputSink {
  EnigoKvmInputSink({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('lan_sync/input');

  final MethodChannel _channel;

  @override
  Future<void> pointerDown(double x, double y, {String button = 'left'}) =>
      _invoke('pointerDown', <String, dynamic>{
        'x': x,
        'y': y,
        'button': button,
      });

  @override
  Future<void> pointerMove(double x, double y) =>
      _invoke('pointerMove', <String, dynamic>{'x': x, 'y': y});

  @override
  Future<void> pointerUp(double x, double y) =>
      _invoke('pointerUp', <String, dynamic>{'x': x, 'y': y});

  @override
  Future<void> scroll(double delta, double x, double y) =>
      _invoke('scroll', <String, dynamic>{'delta': delta, 'x': x, 'y': y});

  @override
  Future<void> keyTap(String key) =>
      _invoke('keyTap', <String, dynamic>{'key': key});

  @override
  Future<void> releaseAll() async {
    try {
      await _channel.invokeMethod<void>('releaseAll');
    } catch (_) {
      // Аварийное освобождение кнопок не должно падать.
    }
  }

  Future<void> _invoke(String method, Map<String, dynamic> args) async {
    try {
      await _channel.invokeMethod<void>(method, args);
    } on MissingPluginException {
      throw const KvmException('Исполнитель ввода enigo недоступен');
    } on PlatformException catch (error) {
      throw KvmException('Ошибка ввода KVM: ${error.message ?? error.code}');
    }
  }
}

enum KvmInputType { touchDown, touchMove, touchUp, scroll, keyTap }

/// Сенсорное событие Android в нормализованных координатах кадра [0..1].
class KvmInputEvent {
  const KvmInputEvent({
    required this.type,
    this.x = 0,
    this.y = 0,
    this.delta = 0,
    this.key = '',
    this.button = 'left',
  });

  final KvmInputType type;
  final double x;
  final double y;
  final double delta;
  final String key;
  final String button;
}

ScreenPoint mapNormalizedToGlobal(
  ScreenRect monitorRect,
  double nx,
  double ny,
) {
  final clampedX = nx.clamp(0.0, 1.0);
  final clampedY = ny.clamp(0.0, 1.0);
  return ScreenPoint(
    monitorRect.left + clampedX * monitorRect.width,
    monitorRect.top + clampedY * monitorRect.height,
  );
}

// ---------------------------------------------------------------------------
// Сессии и авторизация
// ---------------------------------------------------------------------------

class KvmSession {
  const KvmSession({
    required this.sessionId,
    required this.deviceId,
    required this.token,
    required this.createdAt,
    required this.expiresAt,
  });

  final String sessionId;
  final String deviceId;
  final String token;
  final DateTime createdAt;
  final DateTime expiresAt;

  bool isExpired(DateTime now) => !now.isBefore(expiresAt);
}

class KvmSessionManager {
  KvmSessionManager({
    required Set<String> authorizedDeviceIds,
    DateTime Function()? clock,
    this.sessionTtl = const Duration(minutes: 30),
    this.minTokenLength = 16,
  }) : _authorizedDeviceIds = authorizedDeviceIds
           .map((id) => id.trim())
           .where((id) => id.isNotEmpty)
           .toSet(),
       _clock = clock ?? DateTime.now;

  final Set<String> _authorizedDeviceIds;
  final DateTime Function() _clock;
  final Duration sessionTtl;
  final int minTokenLength;
  KvmSession? _active;

  KvmSession? get activeSession => _active;

  KvmSession openSession({required String deviceId, required String token}) {
    final device = deviceId.trim();
    final trimmedToken = token.trim();
    if (!_authorizedDeviceIds.contains(device)) {
      throw const KvmAuthException('Устройство не авторизовано для KVM');
    }
    if (trimmedToken.length < minTokenLength) {
      throw const KvmAuthException('Слишком короткий токен сессии KVM');
    }
    final now = _clock().toUtc();
    final existing = _active;
    if (existing != null && !existing.isExpired(now)) {
      throw const KvmAuthException('Активная сессия KVM уже существует');
    }
    final session = KvmSession(
      sessionId:
          'kvm-${now.millisecondsSinceEpoch.toRadixString(36)}-${randomHexId(4)}',
      deviceId: device,
      token: trimmedToken,
      createdAt: now,
      expiresAt: now.add(sessionTtl),
    );
    _active = session;
    return session;
  }

  bool authorize(String deviceId, String token) {
    final session = _active;
    if (session == null) {
      return false;
    }
    final now = _clock().toUtc();
    if (session.isExpired(now)) {
      _active = null;
      return false;
    }
    return session.deviceId == deviceId.trim() &&
        _constantTimeEquals(session.token, token.trim());
  }

  bool matchesToken(String token) {
    final session = _active;
    if (session == null) {
      return false;
    }
    if (session.isExpired(_clock().toUtc())) {
      _active = null;
      return false;
    }
    return _constantTimeEquals(session.token, token.trim());
  }

  void revoke() {
    _active = null;
  }

  static bool _constantTimeEquals(String a, String b) {
    final left = a.codeUnits;
    final right = b.codeUnits;
    if (left.length != right.length) {
      return false;
    }
    var diff = 0;
    for (var i = 0; i < left.length; i++) {
      diff |= left[i] ^ right[i];
    }
    return diff == 0;
  }
}

// ---------------------------------------------------------------------------
// Сервис
// ---------------------------------------------------------------------------

class KvmConfig {
  const KvmConfig({
    this.budget = const KvmLatencyBudget(),
    this.budgetWindowSize = 5,
    this.recoverAfterGoodFrames = 30,
    this.maxInputEventsPerSecond = 120,
    this.startProfileIndex = 0,
  });

  final KvmLatencyBudget budget;
  final int budgetWindowSize;
  final int recoverAfterGoodFrames;
  final int maxInputEventsPerSecond;
  final int startProfileIndex;
}

class KvmFrameResult {
  const KvmFrameResult({
    required this.success,
    required this.frameId,
    required this.profile,
    required this.stages,
    required this.evaluation,
    required this.degraded,
    required this.curtainEngaged,
    required this.bytesSent,
    this.error,
  });

  final bool success;
  final int frameId;
  final KvmStreamProfile profile;
  final KvmLatencyStages stages;
  final KvmBudgetEvaluation evaluation;
  final bool degraded;
  final bool curtainEngaged;
  final int bytesSent;
  final String? error;
}

class KvmAuditEntry {
  const KvmAuditEntry({
    required this.at,
    required this.action,
    required this.detail,
  });

  final DateTime at;
  final String action;
  final String detail;
}

/// Zero-Lag KVM.
class KvmService implements ProModule {
  KvmService({
    required KvmCaptureSource capture,
    required KvmVideoEncoder encoder,
    required KvmTransport transport,
    required KvmSessionManager sessions,
    PrivacyCurtainController? curtain,
    KvmInputSink? inputSink,
    this.config = const KvmConfig(),
    DateTime Function()? clock,
  }) : _capture = capture,
       _encoder = encoder,
       _transport = transport,
       _sessions = sessions,
       _curtain = curtain ?? PlatformPrivacyCurtain(),
       _inputSink = inputSink ?? EnigoKvmInputSink(),
       _clock = clock ?? DateTime.now;

  final KvmCaptureSource _capture;
  final KvmVideoEncoder _encoder;
  final KvmTransport _transport;
  final KvmSessionManager _sessions;
  final PrivacyCurtainController _curtain;
  final KvmInputSink _inputSink;
  final KvmConfig config;
  final DateTime Function() _clock;

  final List<KvmAuditEntry> _audit = <KvmAuditEntry>[];
  final List<KvmLatencyStages> _recentStages = <KvmLatencyStages>[];
  final List<DateTime> _recentInputs = <DateTime>[];
  bool _active = false;
  bool _panicLocked = false;
  int _profileIndex = 0;
  int _frameId = 0;
  int _goodFrames = 0;
  ScreenRect? _lastFrameRect;
  KvmBudgetEvaluation? _lastEvaluation;
  KvmLatencyStages? _lastStages;

  @override
  ProModuleId get moduleId => ProModuleId.kvm;

  @override
  bool get isRunning => _active;

  bool get isPanicLocked => _panicLocked;

  bool get isCurtainEngaged => _curtain.isEngaged;

  KvmStreamProfile get currentProfile =>
      KvmStreamProfile.ladder[_profileIndex.clamp(
        0,
        KvmStreamProfile.ladder.length - 1,
      )];

  List<KvmLatencyStages> get recentStages =>
      List<KvmLatencyStages>.unmodifiable(_recentStages);

  List<KvmAuditEntry> get auditLog => List<KvmAuditEntry>.unmodifiable(_audit);

  @override
  Future<void> start() async {
    if (_panicLocked) {
      throw const KvmException('KVM заблокирован Panic Lock до разблокировки');
    }
    _active = true;
  }

  @override
  Future<void> stop() async {
    await stopSession();
    _active = false;
  }

  Future<KvmSession> startSession({
    required String deviceId,
    required String token,
  }) async {
    if (_panicLocked) {
      throw const KvmException('KVM заблокирован Panic Lock до разблокировки');
    }
    final session = _sessions.openSession(deviceId: deviceId, token: token);
    try {
      await _transport.connect(session.deviceId);
    } catch (_) {
      _sessions.revoke();
      rethrow;
    }
    _active = true;
    _profileIndex = config.startProfileIndex.clamp(
      0,
      KvmStreamProfile.ladder.length - 1,
    );
    _frameId = 0;
    _goodFrames = 0;
    _recentStages.clear();
    _auditEntry('session_start', 'Устройство ${session.deviceId}');
    return session;
  }

  Future<void> stopSession({bool disengageCurtain = true}) async {
    final session = _sessions.activeSession;
    if (session != null) {
      try {
        await _inputSink.releaseAll();
      } catch (_) {
        // Ввод мог быть неактивен.
      }
      await _transport.close();
      _sessions.revoke();
      _auditEntry('session_stop', 'Устройство ${session.deviceId}');
    }
    if (disengageCurtain && _curtain.isEngaged) {
      try {
        await _curtain.disengage();
      } catch (_) {
        // Ошибка снятия шторы не должна мешать остановке.
      }
    }
    _lastFrameRect = null;
  }

  /// Один кадр конвейера: capture → encode → iroh send → latency budget.
  Future<KvmFrameResult> processFrame() async {
    if (_panicLocked) {
      throw const KvmException('KVM заблокирован Panic Lock');
    }
    final session = _requireActiveSession();
    final profileBefore = currentProfile;
    final captureStopwatch = Stopwatch()..start();
    final frame = await _capture.capture();
    captureStopwatch.stop();
    final captureMs = frame.latencyMs > 0
        ? frame.latencyMs
        : captureStopwatch.elapsedMilliseconds;
    _lastFrameRect = frame.screenRect;
    _frameId++;
    final encoded = await _encoder.encode(
      frame,
      profileBefore,
      frameId: _frameId,
    );
    final ack = await _transport.send(encoded, sessionToken: session.token);
    final stages = KvmLatencyStages(
      captureMs: captureMs,
      encodeMs: encoded.encodeMs,
      networkMs: ack.networkMs,
      decodeMs: ack.decodeMs,
      renderMs: ack.renderMs,
    );
    final evaluation = config.budget.evaluate(stages);
    _lastStages = stages;
    _lastEvaluation = evaluation;
    _recentStages.add(stages);
    while (_recentStages.length > config.budgetWindowSize) {
      _recentStages.removeAt(0);
    }
    var degraded = false;
    if (!evaluation.withinBudget) {
      _goodFrames = 0;
      if (_profileIndex < KvmStreamProfile.ladder.length - 1) {
        _profileIndex++;
        degraded = true;
        _auditEntry(
          'degrade',
          '${profileBefore.name} → ${currentProfile.name} '
              '(${stages.totalMs} мс: ${evaluation.violations.join(',')})',
        );
      }
    } else {
      _goodFrames++;
      if (_profileIndex > 0 && _goodFrames >= config.recoverAfterGoodFrames) {
        _profileIndex--;
        _goodFrames = 0;
        _auditEntry(
          'upgrade',
          '${profileBefore.name} → ${currentProfile.name}',
        );
      }
    }
    return KvmFrameResult(
      success: true,
      frameId: _frameId,
      profile: profileBefore,
      stages: stages,
      evaluation: evaluation,
      degraded: degraded,
      curtainEngaged: _curtain.isEngaged,
      bytesSent: encoded.bytes.length,
    );
  }

  KvmSession _requireActiveSession() {
    final session = _sessions.activeSession;
    final now = _clock().toUtc();
    if (session == null || session.isExpired(now)) {
      _sessions.revoke();
      throw const KvmAuthException('Сессия KVM не активна или истекла');
    }
    return session;
  }

  Future<void> togglePrivacyCurtain({String source = 'local'}) async {
    await _curtain.toggle();
    _auditEntry('curtain', '${_curtain.isEngaged ? 'on' : 'off'} ($source)');
  }

  Future<void> setPrivacyCurtain(
    bool enabled, {
    String source = 'local',
  }) async {
    if (_curtain.isEngaged == enabled) {
      return;
    }
    if (enabled) {
      await _curtain.engage();
    } else {
      await _curtain.disengage();
    }
    _auditEntry('curtain', '${enabled ? 'on' : 'off'} ($source)');
  }

  /// Удалённая команда управления шторой (только от авторизованной сессии).
  Future<void> handleRemoteCommand({
    required String deviceId,
    required String sessionToken,
    required String command,
  }) async {
    if (!_sessions.authorize(deviceId, sessionToken)) {
      throw const KvmAuthException('Неавторизованная команда KVM');
    }
    final normalized = command.trim().toLowerCase();
    switch (normalized) {
      case 'curtain_on':
        await setPrivacyCurtain(true, source: 'remote');
      case 'curtain_off':
        await setPrivacyCurtain(false, source: 'remote');
      case 'curtain_toggle':
        await togglePrivacyCurtain(source: 'remote');
      default:
        throw KvmException('Неизвестная команда KVM: $command');
    }
  }

  /// Сенсорный ввод Android → глобальные координаты → enigo.
  Future<void> handleInput(KvmInputEvent event, {String? sessionToken}) async {
    if (_panicLocked) {
      throw const KvmException('KVM заблокирован Panic Lock');
    }
    _requireActiveSession();
    if (sessionToken != null && !_sessions.matchesToken(sessionToken)) {
      throw const KvmAuthException('Недействительный токен ввода KVM');
    }
    final rect = _lastFrameRect;
    if (rect == null) {
      throw const KvmException('Нет активного кадра для координат ввода');
    }
    final now = _clock().toUtc();
    _recentInputs.removeWhere(
      (at) => now.difference(at) > const Duration(seconds: 1),
    );
    if (_recentInputs.length >= config.maxInputEventsPerSecond) {
      throw const KvmException('Превышен лимит событий ввода KVM');
    }
    _recentInputs.add(now);
    final point = mapNormalizedToGlobal(rect, event.x, event.y);
    switch (event.type) {
      case KvmInputType.touchDown:
        await _inputSink.pointerDown(point.x, point.y, button: event.button);
      case KvmInputType.touchMove:
        await _inputSink.pointerMove(point.x, point.y);
      case KvmInputType.touchUp:
        await _inputSink.pointerUp(point.x, point.y);
      case KvmInputType.scroll:
        await _inputSink.scroll(event.delta, point.x, point.y);
      case KvmInputType.keyTap:
        if (event.key.trim().isEmpty) {
          throw const KvmException('Пустая клавиша KVM');
        }
        await _inputSink.keyTap(event.key.trim());
    }
  }

  @override
  Future<void> panicLock() async {
    _panicLocked = true;
    await stopSession(disengageCurtain: false);
    try {
      if (!_curtain.isEngaged) {
        await _curtain.engage();
      }
    } catch (_) {
      // Штора могла быть недоступна.
    }
    _auditEntry('panic_lock', 'Сессия KVM остановлена, экран закрыт шторой');
  }

  @override
  Future<void> unlock() async {
    _panicLocked = false;
    if (_curtain.isEngaged) {
      try {
        await _curtain.disengage();
      } catch (_) {
        // Штора могла быть недоступна.
      }
    }
    _auditEntry('unlock', 'KVM разблокирован');
  }

  @override
  Map<String, dynamic> status() => <String, dynamic>{
    'active': _active,
    'panicLocked': _panicLocked,
    'curtainEngaged': _curtain.isEngaged,
    'profile': currentProfile.name,
    'profileIndex': _profileIndex,
    'framesSent': _frameId,
    'lastLatencyMs': _lastStages?.totalMs,
    'withinBudget': _lastEvaluation?.withinBudget,
    'lastViolations': _lastEvaluation?.violations ?? const <String>[],
    'hasSession': _sessions.activeSession != null,
  };

  void _auditEntry(String action, String detail) {
    _audit.insert(
      0,
      KvmAuditEntry(at: _clock(), action: action, detail: detail),
    );
    if (_audit.length > 100) {
      _audit.removeRange(100, _audit.length);
    }
  }
}
