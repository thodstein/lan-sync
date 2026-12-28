/// Голосовой звонок 2.2 по LAN поверх E2EE-канала.
///
/// Сервис управляет состоянием 1:1-звонка (сигналинг RPC `chat_call_*`),
/// потоковой передачей PCM16-аудио (16 кГц, моно) через уведомления
/// `chat_call_audio`, рингтоном, журналом звонков (`KvKeys.callHistory`) и
/// платформенным аудио-бэкендом.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:record/record.dart';

import '../../core/database/app_database.dart';
import '../../core/utils/native_bridge.dart';
import '../../network/transport/secure_connection.dart';

/// Фаза текущего звонка.
enum CallPhase {
  idle,
  outgoingRinging,
  incomingRinging,
  connecting,
  active,
  ended,
}

/// Итог завершённого звонка (для журнала и экрана звонка).
enum CallOutcome { answered, missed, rejected, declined, ended, failed, busy }

/// Ошибка сервиса звонков (например, попытка позвонить во время другого звонка).
class CallException implements Exception {
  const CallException(this.message);

  final String message;

  @override
  String toString() => 'CallException: $message';
}

/// Состояние текущего звонка (иммутабельное).
class CallSession {
  const CallSession({
    required this.callId,
    required this.peerId,
    required this.peerName,
    required this.incoming,
    required this.phase,
    this.startedAt,
    this.connectedAt,
    this.endedAt,
    this.muted = false,
    this.speakerOn = false,
    this.outcome,
    this.error,
  });

  final String callId;
  final String peerId;
  final String peerName;
  final bool incoming;
  final CallPhase phase;
  final DateTime? startedAt;
  final DateTime? connectedAt;
  final DateTime? endedAt;
  final bool muted;
  final bool speakerOn;
  final CallOutcome? outcome;
  final String? error;

  /// Идёт ли звонок прямо сейчас (не завершён и не в ожидании сброса).
  bool get isActive => phase != CallPhase.idle && phase != CallPhase.ended;

  /// Завершён ли звонок (экран итога ещё может отображаться).
  bool get isTerminal => phase == CallPhase.ended || phase == CallPhase.idle;

  CallSession copyWith({
    String? callId,
    String? peerId,
    String? peerName,
    bool? incoming,
    CallPhase? phase,
    DateTime? startedAt,
    DateTime? connectedAt,
    DateTime? endedAt,
    bool? muted,
    bool? speakerOn,
    CallOutcome? outcome,
    String? error,
  }) {
    return CallSession(
      callId: callId ?? this.callId,
      peerId: peerId ?? this.peerId,
      peerName: peerName ?? this.peerName,
      incoming: incoming ?? this.incoming,
      phase: phase ?? this.phase,
      startedAt: startedAt ?? this.startedAt,
      connectedAt: connectedAt ?? this.connectedAt,
      endedAt: endedAt ?? this.endedAt,
      muted: muted ?? this.muted,
      speakerOn: speakerOn ?? this.speakerOn,
      outcome: outcome ?? this.outcome,
      error: error ?? this.error,
    );
  }

  @override
  String toString() =>
      'CallSession(callId: $callId, peer: $peerName, phase: ${phase.name}, '
      'outcome: ${outcome?.name}, muted: $muted, speakerOn: $speakerOn)';
}

/// Тип звонка в журнале (`call_history`): голосовой или видеозвонок.
///
/// Старые записи без поля `kind` читаются как [CallKind.audio], поэтому
/// голосовая история и её формат остаются совместимыми.
enum CallKind { audio, video }

/// Запись журнала звонков (хранится в KV `call_history` как JSON-список).
class CallHistoryEntry {
  const CallHistoryEntry({
    required this.id,
    required this.callId,
    required this.peerId,
    required this.peerName,
    required this.incoming,
    required this.outcome,
    required this.startedAt,
    this.connectedAt,
    required this.endedAt,
    required this.durationMs,
    this.error,
    this.kind = CallKind.audio,
  });

  final String id;
  final String callId;
  final String peerId;
  final String peerName;
  final bool incoming;
  final CallOutcome outcome;
  final DateTime startedAt;
  final DateTime? connectedAt;
  final DateTime endedAt;
  final int durationMs;
  final String? error;
  final CallKind kind;

  /// Является ли запись видеозвонком.
  bool get isVideo => kind == CallKind.video;

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'callId': callId,
      'peerId': peerId,
      'peerName': peerName,
      'incoming': incoming,
      'outcome': outcome.name,
      if (kind == CallKind.video) 'kind': kind.name,
      'startedAt': startedAt.toUtc().millisecondsSinceEpoch,
      if (connectedAt != null)
        'connectedAt': connectedAt!.toUtc().millisecondsSinceEpoch,
      'endedAt': endedAt.toUtc().millisecondsSinceEpoch,
      'durationMs': durationMs,
      if (error != null && error!.trim().isNotEmpty) 'error': error,
    };
  }

  factory CallHistoryEntry.fromJson(Map<String, dynamic> json) {
    DateTime? parseDate(dynamic raw) {
      if (raw is num) {
        return DateTime.fromMillisecondsSinceEpoch(raw.toInt(), isUtc: true);
      }
      if (raw is String) {
        return DateTime.tryParse(raw)?.toUtc();
      }
      return null;
    }

    final outcomeName = '${json['outcome'] ?? ''}';
    final outcome = CallOutcome.values.firstWhere(
      (value) => value.name == outcomeName,
      orElse: () => CallOutcome.ended,
    );
    final startedAt =
        parseDate(json['startedAt']) ??
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    final endedAt = parseDate(json['endedAt']) ?? startedAt;
    final rawDuration = json['durationMs'];
    final durationMs = rawDuration is num ? rawDuration.toInt() : 0;
    final rawError = json['error'];
    final kindName = '${json['kind'] ?? ''}';
    final kind = kindName == CallKind.video.name
        ? CallKind.video
        : CallKind.audio;
    return CallHistoryEntry(
      id: '${json['id'] ?? ''}',
      callId: '${json['callId'] ?? ''}',
      peerId: '${json['peerId'] ?? ''}',
      peerName: '${json['peerName'] ?? ''}',
      incoming: json['incoming'] == true,
      outcome: outcome,
      startedAt: startedAt,
      connectedAt: parseDate(json['connectedAt']),
      endedAt: endedAt,
      durationMs: durationMs < 0 ? 0 : durationMs,
      error: rawError is String && rawError.trim().isNotEmpty ? rawError : null,
      kind: kind,
    );
  }

  @override
  String toString() =>
      'CallHistoryEntry(callId: $callId, peer: $peerName, '
      'kind: ${kind.name}, outcome: ${outcome.name}, durationMs: $durationMs)';
}

/// Абстракция аудио-бэкенда звонка (для тестируемости без реального железа).
abstract class CallAudioBackend {
  /// Запускает захват микрофона; [onChunk] получает PCM16-чанки.
  Future<bool> startCapture(void Function(Uint8List chunk) onChunk);

  Future<void> stopCapture();

  Future<bool> startPlayback();

  Future<void> writePlayback(Uint8List chunk);

  Future<void> stopPlayback();

  Future<void> setSpeaker(bool enabled);

  Future<void> startRingtone();

  Future<void> stopRingtone();

  Future<void> dispose();
}

/// Продуктовый аудио-бэкенд: захват через `record`, воспроизведение через
/// нативный PCM-плеер (Android AudioTrack / Windows WinMM), рингтон через
/// `audioplayers` (сгенерированный WAV-тон, зацикленный).
class DeviceCallAudioBackend implements CallAudioBackend {
  DeviceCallAudioBackend({this.sampleRate = 16000, this.channels = 1});

  final int sampleRate;
  final int channels;

  AudioRecorder? _recorder;
  StreamSubscription<Uint8List>? _captureSubscription;
  AudioPlayer? _ringPlayer;
  bool _playbackActive = false;
  bool _disposed = false;
  static Uint8List? _cachedRingtoneWav;

  @override
  Future<bool> startCapture(void Function(Uint8List chunk) onChunk) async {
    if (_disposed) {
      return false;
    }
    try {
      final recorder = _recorder ??= AudioRecorder();
      final hasPermission = await recorder.hasPermission();
      if (!hasPermission) {
        return false;
      }
      try {
        await _captureSubscription?.cancel();
      } catch (_) {}
      _captureSubscription = null;
      final stream = await recorder.startStream(
        RecordConfig(
          encoder: AudioEncoder.pcm16bits,
          sampleRate: sampleRate,
          numChannels: channels,
          autoGain: false,
          echoCancel: true,
          noiseSuppress: true,
        ),
      );
      _captureSubscription = stream.listen(
        onChunk,
        onError: (_) {},
        cancelOnError: false,
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> stopCapture() async {
    final subscription = _captureSubscription;
    _captureSubscription = null;
    try {
      await subscription?.cancel();
    } catch (_) {}
    final recorder = _recorder;
    if (recorder == null) {
      return;
    }
    try {
      await recorder.stop();
    } catch (_) {
      try {
        await recorder.cancel();
      } catch (_) {}
    }
  }

  @override
  Future<bool> startPlayback() async {
    if (_disposed) {
      return false;
    }
    try {
      final ok = await NativeBridge.pcmPlayStart(
        sampleRate: sampleRate,
        channels: channels,
      );
      _playbackActive = ok;
      return ok;
    } catch (_) {
      _playbackActive = false;
      return false;
    }
  }

  @override
  Future<void> writePlayback(Uint8List chunk) async {
    if (!_playbackActive || chunk.isEmpty) {
      return;
    }
    try {
      await NativeBridge.pcmPlayChunk(chunk);
    } catch (_) {}
  }

  @override
  Future<void> stopPlayback() async {
    _playbackActive = false;
    try {
      await NativeBridge.pcmPlayStop();
    } catch (_) {}
  }

  @override
  Future<void> setSpeaker(bool enabled) async {
    try {
      await NativeBridge.callSetSpeaker(enabled);
    } catch (_) {}
  }

  @override
  Future<void> startRingtone() async {
    if (_disposed) {
      return;
    }
    try {
      final player = _ringPlayer ??= AudioPlayer();
      await player.setReleaseMode(ReleaseMode.loop);
      await player.setVolume(1.0);
      await player.play(
        BytesSource(_ringtoneWavBytes(), mimeType: 'audio/wav'),
      );
    } catch (_) {
      // Рингтон не критичен для сигналинга звонка.
    }
  }

  @override
  Future<void> stopRingtone() async {
    final player = _ringPlayer;
    if (player == null) {
      return;
    }
    try {
      await player.stop();
    } catch (_) {}
  }

  @override
  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    try {
      await stopRingtone();
    } catch (_) {}
    try {
      await stopCapture();
    } catch (_) {}
    try {
      await stopPlayback();
    } catch (_) {}
    final player = _ringPlayer;
    _ringPlayer = null;
    if (player != null) {
      try {
        await player.dispose();
      } catch (_) {}
    }
    final recorder = _recorder;
    _recorder = null;
    if (recorder != null) {
      try {
        await recorder.dispose();
      } catch (_) {}
    }
  }

  /// Генерирует WAV (PCM16, 16 кГц, моно, 1 секунда): тон 440 Гц, пауза,
  /// тон 660 Гц, пауза — для зацикливания в качестве рингтона.
  static Uint8List _ringtoneWavBytes() {
    final cached = _cachedRingtoneWav;
    if (cached != null) {
      return cached;
    }
    const rate = 16000;
    const totalSamples = rate; // 1 секунда
    final pcm = Uint8List(totalSamples * 2);
    final data = ByteData.sublistView(pcm);
    for (var i = 0; i < totalSamples; i++) {
      final ms = i * 1000 ~/ rate;
      var frequency = 0.0;
      var envelope = 0.0;
      if (ms < 350) {
        frequency = 440;
        envelope = _toneEnvelope(ms, 350);
      } else if (ms >= 400 && ms < 750) {
        frequency = 660;
        envelope = _toneEnvelope(ms - 400, 350);
      }
      var value = 0;
      if (envelope > 0) {
        final sample = sin(2 * pi * frequency * i / rate) * 0.35 * envelope;
        value = (sample * 32767).round().clamp(-32768, 32767);
      }
      data.setInt16(i * 2, value, Endian.little);
    }
    final header = ByteData(44);
    void writeAscii(int offset, String text) {
      for (var i = 0; i < text.length; i++) {
        header.setUint8(offset + i, text.codeUnitAt(i));
      }
    }

    writeAscii(0, 'RIFF');
    header.setUint32(4, 36 + pcm.length, Endian.little);
    writeAscii(8, 'WAVE');
    writeAscii(12, 'fmt ');
    header.setUint32(16, 16, Endian.little);
    header.setUint16(20, 1, Endian.little); // PCM
    header.setUint16(22, 1, Endian.little); // mono
    header.setUint32(24, rate, Endian.little);
    header.setUint32(28, rate * 2, Endian.little);
    header.setUint16(32, 2, Endian.little);
    header.setUint16(34, 16, Endian.little);
    writeAscii(36, 'data');
    header.setUint32(40, pcm.length, Endian.little);

    final builder = BytesBuilder(copy: false)
      ..add(header.buffer.asUint8List())
      ..add(pcm);
    final bytes = builder.toBytes();
    _cachedRingtoneWav = bytes;
    return bytes;
  }

  static double _toneEnvelope(int positionMs, int lengthMs) {
    const fadeMs = 20;
    if (positionMs < 0) {
      return 0;
    }
    if (positionMs < fadeMs) {
      return positionMs / fadeMs;
    }
    if (positionMs > lengthMs - fadeMs) {
      final remaining = lengthMs - positionMs;
      return remaining <= 0 ? 0 : remaining / fadeMs;
    }
    return 1;
  }
}

/// Сервис голосовых звонков 1:1 по LAN (поверх E2EE-соединения).
class VoiceCallService {
  VoiceCallService({
    required AppDatabase db,
    String localName = 'LAN Sync',
    DateTime Function()? clock,
    CallAudioBackend? audioBackend,
    Future<SecureConnection?> Function(String peerId)? connectionResolver,
    Future<SecureConnection?> Function()? activeConnectionProvider,
    Duration ringTimeout = const Duration(seconds: 30),
    Duration endedDisplay = const Duration(milliseconds: 1500),
    int sampleRate = 16000,
    int frameMs = 40,
    void Function(String message)? onLog,
  }) : _db = db,
       _localName = localName.trim().isEmpty ? 'LAN Sync' : localName.trim(),
       _clock = clock ?? DateTime.now,
       _audio = audioBackend ?? DeviceCallAudioBackend(sampleRate: sampleRate),
       _connectionResolver = connectionResolver,
       _activeConnectionProvider = activeConnectionProvider,
       _ringTimeout = ringTimeout,
       _endedDisplay = endedDisplay,
       _sampleRate = sampleRate <= 0 ? 16000 : sampleRate,
       _frameBytes = _computeFrameBytes(sampleRate, frameMs),
       _onLog = onLog;

  static const int maxCallIdLength = 128;
  static const int maxHistoryEntries = 100;
  static const int maxOutgoingAudioFrames = 50;
  static const int maxPlaybackBacklog = 50;
  static const int maxAudioChunkBytes = 4096;
  static const int maxAudioBase64Length = 8192;
  static const int maxCaptureBacklogBytes = 1280 * 8;

  static final RegExp _callIdPattern = RegExp(r'^[A-Za-z0-9_-]{1,128}$');

  final AppDatabase _db;
  final String _localName;
  final DateTime Function() _clock;
  final CallAudioBackend _audio;
  final Future<SecureConnection?> Function(String peerId)? _connectionResolver;
  final Future<SecureConnection?> Function()? _activeConnectionProvider;
  final Duration _ringTimeout;
  final Duration _endedDisplay;
  final int _sampleRate;
  final int _frameBytes;
  final void Function(String message)? _onLog;
  final Random _random = Random.secure();

  final StreamController<CallSession?> _stateController =
      StreamController<CallSession?>.broadcast();

  CallSession? _current;
  SecureConnection? _connection;
  StreamSubscription<Map<String, dynamic>>? _notificationSub;
  Timer? _ringTimer;
  Timer? _endedTimer;
  String? _endingCallId;
  bool _disposed = false;

  int _audioSeq = 0;
  int _lastRemoteSeq = -1;
  bool _audioStarted = false;
  final List<int> _captureRemainder = <int>[];
  final List<Uint8List> _outgoingAudio = <Uint8List>[];
  bool _audioSending = false;
  final List<Uint8List> _playbackQueue = <Uint8List>[];
  bool _playbackWriting = false;

  static int _computeFrameBytes(int sampleRate, int frameMs) {
    final rate = sampleRate <= 0 ? 16000 : sampleRate;
    final ms = frameMs <= 0 ? 40 : frameMs;
    final bytes = rate * ms ~/ 1000 * 2;
    return bytes <= 0 ? 1280 : bytes;
  }

  /// Поток состояний текущего звонка (`null` — активного звонка нет).
  Stream<CallSession?> get stateStream => _stateController.stream;

  /// Текущий звонок (включая завершённый до истечения [endedDisplay]).
  CallSession? get currentCall => _current;

  /// Идёт ли звонок прямо сейчас (не idle/ended).
  bool get hasActiveCall {
    final current = _current;
    return current != null &&
        current.phase != CallPhase.idle &&
        current.phase != CallPhase.ended;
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

  void _resetMediaState() {
    _captureRemainder.clear();
    _outgoingAudio.clear();
    _playbackQueue.clear();
    _audioSeq = 0;
    _lastRemoteSeq = -1;
    _audioStarted = false;
  }

  void _cancelRingTimer() {
    _ringTimer?.cancel();
    _ringTimer = null;
  }

  Future<void> _startRingtoneSafe() async {
    try {
      await _audio.startRingtone();
    } catch (_) {}
  }

  Future<void> _stopRingtoneSafe() async {
    try {
      await _audio.stopRingtone();
    } catch (_) {}
  }

  Future<void> _stopAudioSafe() async {
    try {
      await _audio.stopCapture();
    } catch (_) {}
    try {
      await _audio.stopPlayback();
    } catch (_) {}
    try {
      await _audio.setSpeaker(false);
    } catch (_) {}
  }

  Future<bool> _startAudio(String callId) async {
    if (_audioStarted) {
      return true;
    }
    var captureOk = false;
    try {
      captureOk = await _audio.startCapture(_onCaptureChunk);
    } catch (_) {
      captureOk = false;
    }
    if (!captureOk) {
      return false;
    }
    var playbackOk = false;
    try {
      playbackOk = await _audio.startPlayback();
    } catch (_) {
      playbackOk = false;
    }
    if (!playbackOk) {
      try {
        await _audio.stopCapture();
      } catch (_) {}
      return false;
    }
    if (!_isCurrentCall(callId)) {
      await _stopAudioSafe();
      return false;
    }
    _audioStarted = true;
    return true;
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
              current.phase == CallPhase.active || current.connectedAt != null;
          unawaited(
            _endSession(
              callId: current.callId,
              outcome: wasActive ? CallOutcome.ended : CallOutcome.failed,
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

  // ---------------------------------------------------------------------------
  // Журнал звонков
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

  Future<void> _recordHistory(CallSession session) async {
    final startedAt = session.startedAt;
    if (startedAt == null) {
      return;
    }
    final endedAt = session.endedAt ?? _clock().toUtc();
    final connectedAt = session.connectedAt;
    final outcome = session.outcome ?? CallOutcome.ended;
    final wasAnswered =
        connectedAt != null &&
        (outcome == CallOutcome.ended || outcome == CallOutcome.answered);
    final durationMs = wasAnswered
        ? max(0, endedAt.difference(connectedAt).inMilliseconds)
        : 0;
    final entry = CallHistoryEntry(
      id: '${session.callId}-${endedAt.microsecondsSinceEpoch}',
      callId: session.callId,
      peerId: session.peerId,
      peerName: session.peerName,
      incoming: session.incoming,
      outcome: outcome,
      startedAt: startedAt,
      connectedAt: connectedAt,
      endedAt: endedAt,
      durationMs: durationMs,
      error: session.error,
    );
    try {
      await addHistory(entry);
    } catch (_) {}
  }

  // ---------------------------------------------------------------------------
  // Исходящий и входящий звонок
  // ---------------------------------------------------------------------------

  /// Начинает исходящий звонок сопряжённому устройству [peerId].
  ///
  /// Если уже идёт другой звонок — бросает [CallException].
  Future<CallSession> startCall({
    required String peerId,
    required String peerName,
  }) async {
    if (_disposed) {
      throw const CallException('Сервис звонков остановлен');
    }
    if (hasActiveCall) {
      throw const CallException('Уже идёт звонок');
    }
    final targetId = peerId.trim();
    if (targetId.isEmpty) {
      throw const CallException('Не указано устройство для звонка');
    }
    _endedTimer?.cancel();
    _endedTimer = null;
    _cancelRingTimer();
    _resetMediaState();
    final now = _clock().toUtc();
    final callId = _newCallId();
    final displayName = peerName.trim().isEmpty
        ? 'Устройство'
        : peerName.trim();
    _current = CallSession(
      callId: callId,
      peerId: targetId,
      peerName: displayName,
      incoming: false,
      phase: CallPhase.outgoingRinging,
      startedAt: now,
    );
    _emit();
    _log('Исходящий звонок: $displayName');
    unawaited(_startRingtoneSafe());
    _ringTimer = Timer(_ringTimeout, () {
      unawaited(_handleOutgoingTimeout(callId));
    });
    SecureConnection? connection;
    try {
      connection = await _resolveConnection(targetId);
    } catch (_) {
      connection = null;
    }
    if (!_isCurrentCall(callId) ||
        _current!.phase != CallPhase.outgoingRinging) {
      return _current ?? _currentSessionFallback(callId);
    }
    if (connection == null ||
        connection.isClosed ||
        !connection.isHandshakeComplete) {
      await _endSession(
        callId: callId,
        outcome: CallOutcome.failed,
        error: 'Нет соединения с устройством',
      );
      return _current!;
    }
    _connection = connection;
    _attachNotifications(connection);
    Map<String, dynamic> reply;
    try {
      reply = await connection.request(
        'chat_call_invite',
        params: <String, dynamic>{
          'callId': callId,
          'sampleRate': _sampleRate,
          'channels': 1,
          'name': _localName,
        },
        timeout: const Duration(seconds: 10),
      );
    } catch (_) {
      if (_isCurrentCall(callId) && !_current!.isTerminal) {
        await _endSession(
          callId: callId,
          outcome: CallOutcome.failed,
          error: 'Не удалось отправить приглашение',
        );
      }
      return _current!;
    }
    final current = _current;
    if (current == null || current.callId != callId) {
      return current ?? _currentSessionFallback(callId);
    }
    if (current.phase != CallPhase.outgoingRinging) {
      // Звонок уже принят или завершён, пока ждали ответ на приглашение.
      return current;
    }
    if (reply['ok'] != true) {
      final rawError = '${reply['error'] ?? ''}'.trim();
      if (rawError == 'busy') {
        await _endSession(
          callId: callId,
          outcome: CallOutcome.busy,
          error: 'Абонент занят',
        );
      } else {
        await _endSession(
          callId: callId,
          outcome: CallOutcome.failed,
          error: rawError.isEmpty ? 'Вызов отклонён' : rawError,
        );
      }
      return _current ?? current;
    }
    return _current ?? current;
  }

  CallSession _currentSessionFallback(String callId) {
    return CallSession(
      callId: callId,
      peerId: '',
      peerName: 'Устройство',
      incoming: false,
      phase: CallPhase.ended,
      outcome: CallOutcome.failed,
      error: 'Звонок завершён',
    );
  }

  /// Обрабатывает входящий RPC `chat_call_invite`.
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
    final rate = (params['sampleRate'] as num?)?.toInt();
    final channels = (params['channels'] as num?)?.toInt();
    if (rate != _sampleRate || channels != 1) {
      return <String, dynamic>{'ok': false, 'error': 'unsupported_audio'};
    }
    if (hasActiveCall) {
      return <String, dynamic>{'ok': false, 'error': 'busy'};
    }
    _endedTimer?.cancel();
    _endedTimer = null;
    _cancelRingTimer();
    _resetMediaState();
    final remoteId = (connection.remoteDeviceId ?? '').trim();
    final pairedName = (connection.peer?.name ?? '').trim();
    final inviteName = '${params['name'] ?? ''}'.trim();
    final peerName = pairedName.isNotEmpty
        ? pairedName
        : (inviteName.isNotEmpty ? inviteName : 'Устройство');
    final now = _clock().toUtc();
    _current = CallSession(
      callId: callId,
      peerId: remoteId,
      peerName: peerName,
      incoming: true,
      phase: CallPhase.incomingRinging,
      startedAt: now,
    );
    _connection = connection;
    _attachNotifications(connection);
    _emit();
    _log('Входящий звонок: $peerName');
    unawaited(_startRingtoneSafe());
    _ringTimer = Timer(_ringTimeout, () {
      unawaited(_handleIncomingTimeout(callId));
    });
    return <String, dynamic>{'ok': true};
  }

  Future<void> _handleOutgoingTimeout(String callId) async {
    final current = _current;
    if (current == null ||
        current.callId != callId ||
        current.phase != CallPhase.outgoingRinging) {
      return;
    }
    await _endSession(
      callId: callId,
      outcome: CallOutcome.missed,
      error: 'Нет ответа',
      rpcMethod: 'chat_call_end',
      rpcParams: <String, dynamic>{'callId': callId, 'reason': 'timeout'},
    );
  }

  Future<void> _handleIncomingTimeout(String callId) async {
    final current = _current;
    if (current == null ||
        current.callId != callId ||
        current.phase != CallPhase.incomingRinging) {
      return;
    }
    await _endSession(
      callId: callId,
      outcome: CallOutcome.missed,
      error: 'Пропущен',
      rpcMethod: 'chat_call_end',
      rpcParams: <String, dynamic>{'callId': callId, 'reason': 'timeout'},
    );
  }

  /// Принимает входящий звонок (только в фазе [CallPhase.incomingRinging]).
  Future<void> acceptCall() async {
    final current = _current;
    if (current == null || current.phase != CallPhase.incomingRinging) {
      return;
    }
    final callId = current.callId;
    final connection = _connection;
    _cancelRingTimer();
    await _stopRingtoneSafe();
    if (!_isCurrentCall(callId) ||
        _current!.phase != CallPhase.incomingRinging) {
      return;
    }
    if (connection == null ||
        connection.isClosed ||
        !connection.isHandshakeComplete) {
      await _endSession(
        callId: callId,
        outcome: CallOutcome.failed,
        error: 'Соединение потеряно',
      );
      return;
    }
    _current = _current!.copyWith(phase: CallPhase.connecting);
    _emit();
    final audioOk = await _startAudio(callId);
    if (!_isCurrentCall(callId) || _current!.phase != CallPhase.connecting) {
      if (audioOk) {
        await _stopAudioSafe();
      }
      return;
    }
    if (!audioOk) {
      await _endSession(
        callId: callId,
        outcome: CallOutcome.failed,
        error: 'Нет доступа к микрофону или устройству воспроизведения',
        rpcMethod: 'chat_call_end',
        rpcParams: <String, dynamic>{'callId': callId},
      );
      return;
    }
    Map<String, dynamic> reply;
    try {
      reply = await connection.request(
        'chat_call_accept',
        params: <String, dynamic>{'callId': callId},
        timeout: const Duration(seconds: 10),
      );
    } catch (_) {
      if (_isCurrentCall(callId) && !_current!.isTerminal) {
        await _endSession(
          callId: callId,
          outcome: CallOutcome.failed,
          error: 'Не удалось подтвердить звонок',
        );
      }
      return;
    }
    if (!_isCurrentCall(callId) || _current!.phase != CallPhase.connecting) {
      return;
    }
    if (reply['ok'] != true) {
      final rawError = '${reply['error'] ?? ''}'.trim();
      await _endSession(
        callId: callId,
        outcome: CallOutcome.failed,
        error: rawError.isEmpty ? 'Вызов отклонён' : rawError,
      );
      return;
    }
    _current = _current!.copyWith(
      phase: CallPhase.active,
      connectedAt: _clock().toUtc(),
    );
    _emit();
    _log('Звонок начат: ${_current!.peerName}');
  }

  /// Обрабатывает входящий RPC `chat_call_accept` (на стороне звонящего).
  Future<Map<String, dynamic>> handleIncomingAccept(
    SecureConnection connection,
    Map<String, dynamic> params,
  ) async {
    final callId = _validCallId(params['callId']);
    if (callId == null) {
      return <String, dynamic>{'ok': false, 'error': 'invalid_call_id'};
    }
    final current = _current;
    if (current == null ||
        current.callId != callId ||
        current.incoming ||
        current.phase != CallPhase.outgoingRinging) {
      return <String, dynamic>{'ok': false, 'error': 'no_call'};
    }
    if (!_matchesPeer(connection, current.peerId)) {
      return <String, dynamic>{'ok': false, 'error': 'wrong_peer'};
    }
    _cancelRingTimer();
    await _stopRingtoneSafe();
    if (!_isCurrentCall(callId) ||
        _current!.phase != CallPhase.outgoingRinging) {
      return <String, dynamic>{'ok': false, 'error': 'no_call'};
    }
    _current = _current!.copyWith(phase: CallPhase.connecting);
    _emit();
    final audioOk = await _startAudio(callId);
    if (!_isCurrentCall(callId) || _current!.phase != CallPhase.connecting) {
      if (audioOk) {
        await _stopAudioSafe();
      }
      return <String, dynamic>{'ok': false, 'error': 'no_call'};
    }
    if (!audioOk) {
      await _endSession(
        callId: callId,
        outcome: CallOutcome.failed,
        error: 'Нет доступа к микрофону или устройству воспроизведения',
        rpcMethod: 'chat_call_end',
        rpcParams: <String, dynamic>{'callId': callId},
      );
      return <String, dynamic>{'ok': false, 'error': 'audio_unavailable'};
    }
    _current = _current!.copyWith(
      phase: CallPhase.active,
      connectedAt: _clock().toUtc(),
    );
    _emit();
    _log('Звонок начат: ${_current!.peerName}');
    return <String, dynamic>{'ok': true};
  }

  /// Отклоняет входящий звонок (только в фазе [CallPhase.incomingRinging]).
  Future<void> rejectCall() async {
    final current = _current;
    if (current == null || current.phase != CallPhase.incomingRinging) {
      return;
    }
    await _endSession(
      callId: current.callId,
      outcome: CallOutcome.declined,
      error: 'Вызов отклонён',
      rpcMethod: 'chat_call_reject',
      rpcParams: <String, dynamic>{
        'callId': current.callId,
        'reason': 'declined',
      },
    );
  }

  /// Обрабатывает входящий RPC `chat_call_reject` (на стороне звонящего).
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
    if (current.phase == CallPhase.ended) {
      return <String, dynamic>{'ok': true};
    }
    if (current.incoming || current.phase != CallPhase.outgoingRinging) {
      return <String, dynamic>{'ok': false, 'error': 'no_call'};
    }
    if (!_matchesPeer(connection, current.peerId)) {
      return <String, dynamic>{'ok': false, 'error': 'wrong_peer'};
    }
    final reason = '${params['reason'] ?? ''}'.trim();
    final CallOutcome outcome;
    final String error;
    if (reason == 'busy') {
      outcome = CallOutcome.busy;
      error = 'Абонент занят';
    } else if (reason == 'timeout') {
      outcome = CallOutcome.missed;
      error = 'Нет ответа';
    } else {
      outcome = CallOutcome.rejected;
      error = 'Вызов отклонён';
    }
    await _endSession(callId: callId, outcome: outcome, error: error);
    return <String, dynamic>{'ok': true};
  }

  /// Завершает текущий звонок (любая активная фаза).
  Future<void> endCall() async {
    final current = _current;
    if (current == null || current.isTerminal) {
      return;
    }
    final wasConnected =
        current.phase == CallPhase.active || current.connectedAt != null;
    await _endSession(
      callId: current.callId,
      outcome: CallOutcome.ended,
      error: wasConnected ? null : 'Вызов отменён',
      rpcMethod: 'chat_call_end',
      rpcParams: <String, dynamic>{'callId': current.callId},
    );
  }

  /// Обрабатывает входящий RPC `chat_call_end`.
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
    if (current.phase == CallPhase.ended) {
      return <String, dynamic>{'ok': true};
    }
    if (!_matchesPeer(connection, current.peerId)) {
      return <String, dynamic>{'ok': false, 'error': 'wrong_peer'};
    }
    final wasConnected =
        current.phase == CallPhase.active || current.connectedAt != null;
    final reason = '${params['reason'] ?? ''}'.trim();
    final CallOutcome outcome;
    final String? error;
    if (wasConnected) {
      outcome = CallOutcome.ended;
      error = null;
    } else {
      outcome = CallOutcome.missed;
      error = reason == 'timeout'
          ? (current.incoming ? 'Пропущен' : 'Нет ответа')
          : (current.incoming ? 'Пропущен' : 'Вызов отменён');
    }
    await _endSession(callId: callId, outcome: outcome, error: error);
    return <String, dynamic>{'ok': true};
  }

  bool _matchesPeer(SecureConnection connection, String peerId) {
    final remoteId = (connection.remoteDeviceId ?? '').trim();
    if (peerId.isEmpty || remoteId.isEmpty) {
      return true;
    }
    return remoteId == peerId;
  }

  /// Централизованное завершение звонка: останавливает аудио и таймеры,
  /// отправляет RPC (если нужно), фиксирует итог и историю.
  Future<void> _endSession({
    required String callId,
    required CallOutcome outcome,
    String? error,
    String? rpcMethod,
    Map<String, dynamic>? rpcParams,
  }) async {
    final current = _current;
    if (current == null || current.callId != callId) {
      return;
    }
    if (current.isTerminal || _endingCallId == callId) {
      return;
    }
    _endingCallId = callId;
    _cancelRingTimer();
    final now = _clock().toUtc();
    final connection = _connection;
    final subscription = _notificationSub;
    _connection = null;
    _notificationSub = null;
    final ended = current.copyWith(
      phase: CallPhase.ended,
      endedAt: now,
      outcome: outcome,
      error: error,
    );
    _current = ended;
    _captureRemainder.clear();
    _outgoingAudio.clear();
    _playbackQueue.clear();
    _audioStarted = false;
    _lastRemoteSeq = -1;
    _audioSeq = 0;
    _emit();
    try {
      await _stopRingtoneSafe();
      await _stopAudioSafe();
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
          latest.phase == CallPhase.ended) {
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
          current.phase == CallPhase.ended) {
        _current = null;
        _emit();
      }
    });
  }

  /// Немедленно скрывает завершённый звонок (кнопка «Закрыть»).
  void dismissEndedCall() {
    final current = _current;
    if (current == null || current.phase != CallPhase.ended) {
      return;
    }
    _endedTimer?.cancel();
    _endedTimer = null;
    _current = null;
    _emit();
  }

  // ---------------------------------------------------------------------------
  // Управление звонком (mute / speaker)
  // ---------------------------------------------------------------------------

  /// Переключает микрофон (mute/unmute) во время активного звонка.
  void toggleMute() {
    final current = _current;
    if (current == null || current.phase != CallPhase.active) {
      return;
    }
    setMuted(!current.muted);
  }

  /// Устанавливает режим mute; при выключенном микрофоне исходящие кадры
  /// не отправляются.
  void setMuted(bool muted) {
    final current = _current;
    if (current == null || current.phase != CallPhase.active) {
      return;
    }
    if (current.muted == muted) {
      return;
    }
    if (muted) {
      _outgoingAudio.clear();
    }
    _current = current.copyWith(muted: muted);
    _emit();
  }

  /// Включает/выключает громкую связь (платформенный вызов).
  Future<void> setSpeaker(bool enabled) async {
    final current = _current;
    if (current == null || current.isTerminal) {
      return;
    }
    try {
      await _audio.setSpeaker(enabled);
    } catch (_) {}
    final latest = _current;
    if (latest != null &&
        latest.callId == current.callId &&
        !latest.isTerminal) {
      _current = latest.copyWith(speakerOn: enabled);
      _emit();
    }
  }

  // ---------------------------------------------------------------------------
  // Аудио-пайплайн (PCM16 16 кГц моно, кадры по 40 мс = 1280 байт)
  // ---------------------------------------------------------------------------

  void _onCaptureChunk(Uint8List chunk) {
    if (chunk.isEmpty) {
      return;
    }
    final current = _current;
    if (current == null || current.phase != CallPhase.active) {
      return;
    }
    _captureRemainder.addAll(chunk);
    while (_captureRemainder.length >= _frameBytes) {
      final frame = Uint8List.fromList(
        _captureRemainder.sublist(0, _frameBytes),
      );
      _captureRemainder.removeRange(0, _frameBytes);
      final latest = _current;
      if (latest == null ||
          latest.callId != current.callId ||
          latest.phase != CallPhase.active ||
          latest.muted) {
        continue;
      }
      _enqueueOutgoingFrame(frame);
    }
    final maxBacklog = maxCaptureBacklogBytes < _frameBytes * 8
        ? _frameBytes * 8
        : maxCaptureBacklogBytes;
    if (_captureRemainder.length > maxBacklog) {
      _captureRemainder.removeRange(0, _captureRemainder.length - _frameBytes);
    }
  }

  void _enqueueOutgoingFrame(Uint8List frame) {
    if (_outgoingAudio.length >= maxOutgoingAudioFrames) {
      _outgoingAudio.removeAt(0);
    }
    _outgoingAudio.add(frame);
    if (!_audioSending) {
      _audioSending = true;
      unawaited(_drainOutgoingAudio());
    }
  }

  Future<void> _drainOutgoingAudio() async {
    try {
      while (_outgoingAudio.isNotEmpty) {
        final frame = _outgoingAudio.removeAt(0);
        final current = _current;
        final connection = _connection;
        if (current == null ||
            current.phase != CallPhase.active ||
            current.muted ||
            connection == null ||
            connection.isClosed) {
          continue;
        }
        final seq = _audioSeq++;
        try {
          await connection.sendNotification(
            'chat_call_audio',
            <String, dynamic>{
              'callId': current.callId,
              'seq': seq,
              'data': base64Encode(frame),
            },
          );
        } catch (_) {
          // Ошибка отправки кадра не должна ломать звонок.
        }
      }
    } finally {
      _audioSending = false;
    }
  }

  /// Обрабатывает событие `chat_call_audio` из потока уведомлений соединения.
  ///
  /// Публичный метод используется подпиской на [SecureConnection.notifications]
  /// и позволяет тестировать валидацию входящих кадров.
  void handleIncomingCallEvent(
    SecureConnection connection,
    Map<String, dynamic> envelope,
  ) {
    final event = '${envelope['event'] ?? ''}';
    if (event != 'chat_call_audio') {
      return;
    }
    final current = _current;
    if (current == null || current.phase != CallPhase.active) {
      return;
    }
    if (!_matchesPeer(connection, current.peerId)) {
      return;
    }
    final rawData = envelope['data'];
    if (rawData is! Map) {
      return;
    }
    final data = Map<String, dynamic>.from(rawData);
    if ('${data['callId'] ?? ''}' != current.callId) {
      return;
    }
    final rawSeq = data['seq'];
    if (rawSeq is! num) {
      return;
    }
    final seq = rawSeq.toInt();
    if (seq < 0 || seq <= _lastRemoteSeq) {
      return;
    }
    final encoded = data['data'];
    if (encoded is! String ||
        encoded.isEmpty ||
        encoded.length > maxAudioBase64Length) {
      return;
    }
    Uint8List bytes;
    try {
      bytes = Uint8List.fromList(base64Decode(encoded));
    } catch (_) {
      return;
    }
    if (bytes.isEmpty || bytes.length > maxAudioChunkBytes) {
      return;
    }
    _lastRemoteSeq = seq;
    _enqueuePlayback(bytes);
  }

  void _enqueuePlayback(Uint8List bytes) {
    if (_playbackQueue.length >= maxPlaybackBacklog) {
      _playbackQueue.removeAt(0);
    }
    _playbackQueue.add(bytes);
    if (!_playbackWriting) {
      _playbackWriting = true;
      unawaited(_drainPlaybackQueue());
    }
  }

  Future<void> _drainPlaybackQueue() async {
    try {
      while (_playbackQueue.isNotEmpty) {
        final chunk = _playbackQueue.removeAt(0);
        final current = _current;
        if (current == null || current.phase != CallPhase.active) {
          continue;
        }
        try {
          await _audio.writePlayback(chunk);
        } catch (_) {}
      }
    } finally {
      _playbackWriting = false;
    }
  }

  // ---------------------------------------------------------------------------
  // Освобождение ресурсов
  // ---------------------------------------------------------------------------

  /// Останавливает звонок и освобождает ресурсы. Идемпотентен.
  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _cancelRingTimer();
    _endedTimer?.cancel();
    _endedTimer = null;
    final subscription = _notificationSub;
    _notificationSub = null;
    _connection = null;
    _current = null;
    _captureRemainder.clear();
    _outgoingAudio.clear();
    _playbackQueue.clear();
    try {
      await subscription?.cancel();
    } catch (_) {}
    try {
      await _audio.stopRingtone();
    } catch (_) {}
    try {
      await _audio.stopCapture();
    } catch (_) {}
    try {
      await _audio.stopPlayback();
    } catch (_) {}
    try {
      await _audio.setSpeaker(false);
    } catch (_) {}
    try {
      await _audio.dispose();
    } catch (_) {}
    if (!_stateController.isClosed) {
      await _stateController.close();
    }
  }
}
