/// Голосовой AI-помощник и управление экраном ПК (Этап 7, v2.0).
///
/// Содержит:
///  * контракты и платформенные адаптеры STT/TTS/wake word/захвата экрана/UIA/
///    VLM/ввода (enigo) и системных команд;
///  * Set-of-Mark разметку кадров с учётом DPI и мультимониторов;
///  * Kill-Switch, классификатор опасных действий и обязательное подтверждение
///    голосом + окном (тайм-аут = отказ);
///  * Privacy Gate экрана (чёрный список окон, запрет облака);
///  * удалённое управление с Android (Ed25519-подпись, anti-replay, лимиты);
///  * оркестратор [VoiceScreenAgent].
///
/// Реальные Win32/DXGI/UIA/enigo/облачные вызовы инкапсулированы в адаптерах
/// (MethodChannel/Process/HTTP) и в тестах заменяются fake-реализациями.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:cryptography/cryptography.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;

import 'kill_switch.dart';
import 'screen_privacy.dart';
import 'voice_models.dart';

// ---------------------------------------------------------------------------
// Исключения
// ---------------------------------------------------------------------------

class VoiceAgentException implements Exception {
  const VoiceAgentException(this.message);

  final String message;

  @override
  String toString() => 'VoiceAgentException: $message';
}

class SttException implements Exception {
  const SttException(this.message);

  final String message;

  @override
  String toString() => 'SttException: $message';
}

class SttTimeoutException extends SttException {
  const SttTimeoutException(super.message);
}

class SttCancelledException extends SttException {
  const SttCancelledException([super.message = 'Распознавание отменено']);
}

class TtsException implements Exception {
  const TtsException(this.message);

  final String message;

  @override
  String toString() => 'TtsException: $message';
}

class ScreenCaptureException implements Exception {
  const ScreenCaptureException(this.message);

  final String message;

  @override
  String toString() => 'ScreenCaptureException: $message';
}

class VlmException implements Exception {
  const VlmException(this.message);

  final String message;

  @override
  String toString() => 'VlmException: $message';
}

class VlmPrivacyBlockedException extends VlmException {
  const VlmPrivacyBlockedException(super.message);
}

class InputExecutionException implements Exception {
  const InputExecutionException(this.message);

  final String message;

  @override
  String toString() => 'InputExecutionException: $message';
}

class SystemCommandRejectedException implements Exception {
  const SystemCommandRejectedException(this.message);

  final String message;

  @override
  String toString() => 'SystemCommandRejectedException: $message';
}

class SystemCommandException implements Exception {
  const SystemCommandException(this.message);

  final String message;

  @override
  String toString() => 'SystemCommandException: $message';
}

class RemoteControlRejectedException implements Exception {
  const RemoteControlRejectedException(this.status, this.message);

  final String status;
  final String message;

  @override
  String toString() => 'RemoteControlRejectedException($status): $message';
}

// ---------------------------------------------------------------------------
// Запись/воспроизведение аудио
// ---------------------------------------------------------------------------

/// Запись голоса для Push-to-Talk. Возвращает WAV PCM16 16 кГц моно.
abstract class AudioRecorderAdapter {
  bool get isRecording;

  Future<void> start();

  Future<Uint8List> stop();

  Future<void> cancel();
}

/// Платформенный рекордер (WinMM/WASAPI на Windows, AudioRecord на Android).
class MethodChannelAudioRecorderAdapter implements AudioRecorderAdapter {
  MethodChannelAudioRecorderAdapter({
    MethodChannel? channel,
    this.sampleRate = 16000,
    this.channels = 1,
  }) : _channel = channel ?? const MethodChannel('lan_sync/voice_audio');

  final MethodChannel _channel;
  final int sampleRate;
  final int channels;
  bool _recording = false;

  @override
  bool get isRecording => _recording;

  @override
  Future<void> start() async {
    try {
      await _channel.invokeMethod<void>('startRecording', <String, dynamic>{
        'sampleRate': sampleRate,
        'channels': channels,
      });
      _recording = true;
    } on MissingPluginException {
      throw const VoiceAgentException(
        'Запись микрофона недоступна на платформе',
      );
    } on PlatformException catch (error) {
      throw VoiceAgentException(
        'Не удалось начать запись: ${error.message ?? error.code}',
      );
    }
  }

  @override
  Future<Uint8List> stop() async {
    _recording = false;
    try {
      final raw = await _channel.invokeMethod<Uint8List>('stopRecording');
      return raw ?? Uint8List(0);
    } on MissingPluginException {
      throw const VoiceAgentException(
        'Запись микрофона недоступна на платформе',
      );
    } on PlatformException catch (error) {
      throw VoiceAgentException(
        'Не удалось завершить запись: ${error.message ?? error.code}',
      );
    }
  }

  @override
  Future<void> cancel() async {
    _recording = false;
    try {
      await _channel.invokeMethod<void>('cancelRecording');
    } catch (_) {
      // Канал может быть недоступен.
    }
  }
}

// ---------------------------------------------------------------------------
// Wake word (openWakeWord ONNX/ort)
// ---------------------------------------------------------------------------

abstract class WakeWordDetector {
  bool get isRunning;

  Stream<String> get detections;

  Future<void> start();

  Future<void> stop();
}

/// Контракт openWakeWord (ONNX Runtime / ort) через нативный канал.
class OpenWakeWordDetector implements WakeWordDetector {
  OpenWakeWordDetector({
    this.modelPath = '',
    this.modelName = 'openwakeword',
    this.threshold = 0.5,
    this.ortProvider = 'cpu',
    MethodChannel? methodChannel,
    EventChannel? eventChannel,
    Stream<dynamic>? eventStream,
  }) : _methodChannel =
           methodChannel ?? const MethodChannel('lan_sync/voice_wakeword'),
       _eventChannel =
           eventChannel ?? const EventChannel('lan_sync/voice_wakeword/events'),
       _eventStream = eventStream;

  final String modelPath;
  final String modelName;
  final double threshold;
  final String ortProvider;
  final MethodChannel _methodChannel;
  final EventChannel _eventChannel;
  final Stream<dynamic>? _eventStream;
  final StreamController<String> _controller =
      StreamController<String>.broadcast();
  StreamSubscription<dynamic>? _subscription;
  bool _running = false;

  @override
  bool get isRunning => _running;

  @override
  Stream<String> get detections => _controller.stream;

  @override
  Future<void> start() async {
    if (_running) {
      return;
    }
    try {
      await _methodChannel.invokeMethod<void>(
        'startWakeWord',
        <String, dynamic>{
          'modelPath': modelPath,
          'modelName': modelName,
          'threshold': threshold,
          'provider': ortProvider,
        },
      );
    } on MissingPluginException {
      throw const VoiceAgentException(
        'Детектор wake word (openWakeWord/ort) недоступен на платформе',
      );
    } on PlatformException catch (error) {
      throw VoiceAgentException(
        'Не удалось запустить wake word: ${error.message ?? error.code}',
      );
    }
    await _subscription?.cancel();
    final stream = _eventStream ?? _eventChannel.receiveBroadcastStream();
    _subscription = stream.listen((event) {
      final word = _parseDetection(event);
      if (word != null && !_controller.isClosed) {
        _controller.add(word);
      }
    });
    _running = true;
  }

  @override
  Future<void> stop() async {
    _running = false;
    await _subscription?.cancel();
    _subscription = null;
    try {
      await _methodChannel.invokeMethod<void>('stopWakeWord');
    } catch (_) {
      // Канал может быть недоступен.
    }
  }

  static String? _parseDetection(dynamic event) {
    if (event is String && event.trim().isNotEmpty) {
      return event.trim();
    }
    if (event is Map) {
      final word = '${event['word'] ?? event['model'] ?? ''}'.trim();
      if (word.isNotEmpty) {
        return word;
      }
    }
    return null;
  }

  Future<void> dispose() async {
    await stop();
    if (!_controller.isClosed) {
      await _controller.close();
    }
  }
}

// ---------------------------------------------------------------------------
// VAD Silero + STT (облако/офлайн)
// ---------------------------------------------------------------------------

/// Сегмент речи от VAD.
class VadSegment {
  const VadSegment({required this.startMs, required this.endMs});

  final int startMs;
  final int endMs;
}

abstract class SileroVad {
  Future<List<VadSegment>> detect(Uint8List pcm16, {int sampleRate = 16000});
}

/// Silero VAD через ONNX Runtime (нативный канал).
class SileroOnnxVad implements SileroVad {
  SileroOnnxVad({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('lan_sync/silero_vad');

  final MethodChannel _channel;

  @override
  Future<List<VadSegment>> detect(
    Uint8List pcm16, {
    int sampleRate = 16000,
  }) async {
    try {
      final raw = await _channel.invokeMethod<List<dynamic>>(
        'detectSpeech',
        <String, dynamic>{'pcm16': pcm16, 'sampleRate': sampleRate},
      );
      final segments = <VadSegment>[];
      if (raw != null) {
        for (final item in raw) {
          if (item is Map) {
            final start = _asIntValue(item['startMs']);
            final end = _asIntValue(item['endMs']);
            if (start != null && end != null && end > start) {
              segments.add(VadSegment(startMs: start, endMs: end));
            }
          }
        }
      }
      return segments;
    } on MissingPluginException {
      return <VadSegment>[
        VadSegment(startMs: 0, endMs: pcm16.length * 1000 ~/ (sampleRate * 2)),
      ];
    } on PlatformException {
      return <VadSegment>[];
    }
  }
}

abstract class SpeechToTextAdapter {
  String get engineId;

  bool get isOffline;

  Future<SttResult> transcribe(SttRequest request);

  Future<void> cancel();
}

enum CloudSttProvider { groq, gemini }

/// Облачный STT: Gemini Free или Groq `whisper-large-v3-turbo`.
class CloudSpeechToTextAdapter implements SpeechToTextAdapter {
  CloudSpeechToTextAdapter({
    required this.provider,
    required Future<String?> Function() apiKeyProvider,
    http.Client? httpClient,
    DateTime Function()? clock,
    this.groqModel = 'whisper-large-v3-turbo',
    this.geminiModel = 'gemini-2.0-flash',
    String? groqEndpoint,
    String? geminiEndpoint,
  }) : _apiKeyProvider = apiKeyProvider,
       _http = httpClient ?? http.Client(),
       _clock = clock ?? DateTime.now,
       _groqEndpoint =
           groqEndpoint ??
           'https://api.groq.com/openai/v1/audio/transcriptions',
       _geminiEndpoint =
           geminiEndpoint ??
           'https://generativelanguage.googleapis.com/v1beta/models';

  final CloudSttProvider provider;
  final Future<String?> Function() _apiKeyProvider;
  final http.Client _http;
  final DateTime Function() _clock;
  final String groqModel;
  final String geminiModel;
  final String _groqEndpoint;
  final String _geminiEndpoint;
  int _generation = 0;

  @override
  String get engineId => 'cloud-${provider.name}';

  @override
  bool get isOffline => false;

  @override
  Future<SttResult> transcribe(SttRequest request) async {
    if (request.audioBytes.isEmpty) {
      throw const SttException('Пустой аудиофрагмент');
    }
    final token = ++_generation;
    final stopwatch = Stopwatch()..start();
    final timeout = request.timeout ?? const Duration(seconds: 8);
    final apiKey = (await _apiKeyProvider())?.trim() ?? '';
    if (apiKey.isEmpty) {
      throw SttException('Не задан API-ключ для ${provider.name}');
    }
    _ensureActive(token);
    try {
      final text = await _perform(request, apiKey, token).timeout(
        timeout,
        onTimeout: () =>
            throw const SttTimeoutException('Тайм-аут распознавания речи'),
      );
      _ensureActive(token);
      stopwatch.stop();
      return SttResult(
        text: text.trim(),
        engine: engineId,
        offline: false,
        latencyMs: stopwatch.elapsedMilliseconds,
      );
    } on TimeoutException {
      throw const SttTimeoutException('Тайм-аут распознавания речи');
    } on SttException {
      rethrow;
    } catch (error) {
      _ensureActive(token);
      throw SttException('Ошибка облачного STT: $error');
    }
  }

  Future<String> _perform(SttRequest request, String apiKey, int token) async {
    if (provider == CloudSttProvider.groq) {
      final multipart = http.MultipartRequest('POST', Uri.parse(_groqEndpoint))
        ..headers['Authorization'] = 'Bearer $apiKey';
      multipart.fields['model'] = groqModel;
      multipart.fields['language'] = _languageCode(request.language);
      multipart.fields['response_format'] = 'json';
      multipart.fields['temperature'] = '0';
      multipart.files.add(
        http.MultipartFile.fromBytes(
          'file',
          request.audioBytes,
          filename: 'speech.wav',
        ),
      );
      final response = await _http.send(multipart);
      _ensureActive(token);
      final body = await response.stream.bytesToString();
      _ensureActive(token);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw SttException('Groq STT вернул код ${response.statusCode}');
      }
      final decoded = jsonDecode(body);
      if (decoded is! Map) {
        throw const SttException('Некорректный ответ Groq STT');
      }
      return '${decoded['text'] ?? ''}';
    }

    final uri = Uri.parse(
      '$_geminiEndpoint/$geminiModel:generateContent?key=$apiKey',
    );
    final body = <String, dynamic>{
      'contents': <dynamic>[
        <String, dynamic>{
          'parts': <dynamic>[
            <String, dynamic>{
              'text':
                  'Распознай русскую речь дословно и верни только текст без '
                  'комментариев. Язык: ${request.language}.',
            },
            <String, dynamic>{
              'inline_data': <String, dynamic>{
                'mime_type': request.mimeType,
                'data': base64Encode(request.audioBytes),
              },
            },
          ],
        },
      ],
      'generationConfig': <String, dynamic>{
        'temperature': 0,
        'maxOutputTokens': 1024,
      },
    };
    final response = await _http
        .post(
          uri,
          headers: const <String, String>{'Content-Type': 'application/json'},
          body: jsonEncode(body),
        )
        .timeout(request.timeout ?? const Duration(seconds: 8));
    _ensureActive(token);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw SttException('Gemini STT вернул код ${response.statusCode}');
    }
    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    return _extractGeminiText(decoded);
  }

  void _ensureActive(int token) {
    if (token != _generation) {
      throw const SttCancelledException();
    }
  }

  @override
  Future<void> cancel() async {
    _generation++;
  }

  static String _languageCode(String language) {
    final code = language.trim().toLowerCase();
    final dash = code.indexOf('-');
    return dash > 0 ? code.substring(0, dash) : code;
  }

  static String _extractGeminiText(dynamic decoded) {
    if (decoded is! Map) {
      throw const SttException('Некорректный ответ Gemini STT');
    }
    final candidates = decoded['candidates'];
    if (candidates is! List || candidates.isEmpty) {
      return '';
    }
    final content = (candidates.first as Map)['content'];
    if (content is! Map) {
      return '';
    }
    final parts = content['parts'];
    if (parts is! List) {
      return '';
    }
    final buffer = StringBuffer();
    for (final part in parts) {
      if (part is Map && part['text'] is String) {
        buffer.write(part['text']);
      }
    }
    return buffer.toString().trim();
  }

  /// Текущее время (для совместимости с инъекцией часов).
  DateTime now() => _clock();
}

/// Офлайн STT через whisper-rs / sherpa-rs CLI + Silero VAD.
class LocalWhisperSttAdapter implements SpeechToTextAdapter {
  LocalWhisperSttAdapter({
    required this.executablePath,
    required this.modelPath,
    SileroVad? vad,
    this.sampleRate = 16000,
    this.engineName = 'whisper-rs',
    DateTime Function()? clock,
  }) : _vad = vad ?? SileroOnnxVad(),
       _clock = clock ?? DateTime.now;

  final String executablePath;
  final String modelPath;
  final SileroVad _vad;
  final int sampleRate;
  final String engineName;
  final DateTime Function() _clock;
  Process? _process;
  int _generation = 0;

  @override
  String get engineId => engineName;

  @override
  bool get isOffline => true;

  @override
  Future<SttResult> transcribe(SttRequest request) async {
    if (request.audioBytes.isEmpty) {
      throw const SttException('Пустой аудиофрагмент');
    }
    final token = ++_generation;
    final stopwatch = Stopwatch()..start();
    final timeout = request.timeout ?? const Duration(seconds: 8);
    try {
      final segments = await _vad.detect(
        request.audioBytes,
        sampleRate: sampleRate,
      );
      _ensureActive(token);
      if (segments.isEmpty) {
        return SttResult(
          text: '',
          engine: engineId,
          offline: true,
          latencyMs: stopwatch.elapsedMilliseconds,
        );
      }
      final tempDir = await Directory.systemTemp.createTemp('lan_sync_stt_');
      final wavFile = File(
        '${tempDir.path}${Platform.pathSeparator}speech.wav',
      );
      final outputBase = '${tempDir.path}${Platform.pathSeparator}transcript';
      try {
        await wavFile.writeAsBytes(request.audioBytes, flush: true);
        final language = request.language.trim().isEmpty
            ? 'ru'
            : request.language.split('-').first;
        final process = await Process.start(executablePath, <String>[
          '--model',
          modelPath,
          '--file',
          wavFile.path,
          '--language',
          language,
          '--output-txt',
          '--output-file',
          outputBase,
        ]);
        _process = process;
        final stdoutFuture = process.stdout.transform(utf8.decoder).join();
        final stderrFuture = process.stderr.transform(utf8.decoder).join();
        int exitCode;
        try {
          exitCode = await process.exitCode.timeout(timeout);
        } on TimeoutException {
          process.kill();
          throw const SttTimeoutException('Тайм-аут офлайн-распознавания');
        }
        final stdoutText = await stdoutFuture;
        final stderrText = await stderrFuture;
        _ensureActive(token);
        if (exitCode != 0) {
          throw SttException(
            'Локальный STT завершился с кодом $exitCode: ${stderrText.trim()}',
          );
        }
        var text = stdoutText.trim();
        if (text.isEmpty) {
          final txtFile = File('$outputBase.txt');
          if (await txtFile.exists()) {
            text = (await txtFile.readAsString()).trim();
          }
        }
        stopwatch.stop();
        return SttResult(
          text: text,
          engine: engineId,
          offline: true,
          latencyMs: stopwatch.elapsedMilliseconds,
        );
      } finally {
        _process = null;
        try {
          await tempDir.delete(recursive: true);
        } catch (_) {
          // Временный каталог мог быть уже удалён.
        }
      }
    } on SttException {
      rethrow;
    } on FileSystemException catch (error) {
      throw SttException('Офлайн STT недоступен: ${error.message}');
    } on ProcessException catch (error) {
      throw SttException(
        'Не удалось запустить локальный STT: ${error.message}',
      );
    } catch (error) {
      _ensureActive(token);
      throw SttException('Ошибка офлайн-распознавания: $error');
    }
  }

  void _ensureActive(int token) {
    if (token != _generation) {
      throw const SttCancelledException();
    }
  }

  @override
  Future<void> cancel() async {
    _generation++;
    try {
      _process?.kill();
    } catch (_) {
      // Процесс уже завершён.
    }
    _process = null;
  }

  /// Текущее время (для совместимости с инъекцией часов).
  DateTime now() => _clock();
}

/// Каскад STT: основной движок, при ошибке — резервный (например, облако →
/// офлайн или наоборот). Отмена прерывает оба.
class FallbackSpeechToTextAdapter implements SpeechToTextAdapter {
  FallbackSpeechToTextAdapter({required this.primary, required this.fallback});

  final SpeechToTextAdapter primary;
  final SpeechToTextAdapter fallback;

  @override
  String get engineId => '${primary.engineId}+${fallback.engineId}';

  @override
  bool get isOffline => primary.isOffline && fallback.isOffline;

  @override
  Future<SttResult> transcribe(SttRequest request) async {
    try {
      return await primary.transcribe(request);
    } on SttCancelledException {
      rethrow;
    } catch (primaryError) {
      try {
        return await fallback.transcribe(request);
      } on SttCancelledException {
        rethrow;
      } catch (fallbackError) {
        throw SttException(
          'STT недоступен: ${primaryError.toString()}; ${fallbackError.toString()}',
        );
      }
    }
  }

  @override
  Future<void> cancel() async {
    await primary.cancel();
    await fallback.cancel();
  }
}

// ---------------------------------------------------------------------------
// TTS (Piper/Sherpa ONNX, WinRT Speech Synthesis)
// ---------------------------------------------------------------------------

abstract class TtsAdapter {
  String get engineId;

  Future<TtsResult> speak(
    String text, {
    TtsOptions options = const TtsOptions(),
  });

  Future<void> stop();
}

/// Приёмник WAV-аудио для воспроизведения (нативный PCM/WAV плеер).
abstract class TtsAudioSink {
  Future<void> playWav(Uint8List wavBytes);

  Future<void> stop();
}

class MethodChannelTtsAudioSink implements TtsAudioSink {
  const MethodChannelTtsAudioSink({
    MethodChannel channel = const MethodChannel('lan_sync/voice_audio'),
  }) : _channel = channel;

  final MethodChannel _channel;

  @override
  Future<void> playWav(Uint8List wavBytes) async {
    await _channel.invokeMethod<void>('playWav', <String, dynamic>{
      'bytes': wavBytes,
    });
  }

  @override
  Future<void> stop() async {
    await _channel.invokeMethod<void>('stopPlayback');
  }
}

/// Локальный TTS через бинарник Piper/Sherpa ONNX с русским голосом.
class PiperTtsAdapter implements TtsAdapter {
  PiperTtsAdapter({
    required this.modelPath,
    this.executablePath = 'piper',
    this.engineName = 'piper-onnx',
    TtsAudioSink? sink,
  }) : _sink = sink ?? const MethodChannelTtsAudioSink();

  final String modelPath;
  final String executablePath;
  final String engineName;
  final TtsAudioSink _sink;
  Process? _process;
  int _generation = 0;

  @override
  String get engineId => engineName;

  @override
  Future<TtsResult> speak(
    String text, {
    TtsOptions options = const TtsOptions(),
  }) async {
    final trimmed = _truncateText(text, options.maxChars);
    if (trimmed.isEmpty) {
      return TtsResult(text: '', engine: engineId, latencyMs: 0, spoken: false);
    }
    final token = ++_generation;
    final stopwatch = Stopwatch()..start();
    final tempDir = await Directory.systemTemp.createTemp('lan_sync_tts_');
    final outputPath = '${tempDir.path}${Platform.pathSeparator}speech.wav';
    try {
      final process = await Process.start(executablePath, <String>[
        '--model',
        modelPath,
        '--output_file',
        outputPath,
      ]);
      _process = process;
      process.stdin.write(trimmed);
      await process.stdin.close();
      final stderrFuture = process.stderr.transform(utf8.decoder).join();
      int exitCode;
      try {
        exitCode = await process.exitCode.timeout(options.timeout);
      } on TimeoutException {
        process.kill();
        await stderrFuture;
        throw const TtsException('Тайм-аут синтеза речи');
      }
      final stderrText = await stderrFuture;
      if (token != _generation) {
        return TtsResult(
          text: trimmed,
          engine: engineId,
          latencyMs: stopwatch.elapsedMilliseconds,
          spoken: false,
          cancelled: true,
        );
      }
      if (exitCode != 0) {
        throw TtsException(
          'Piper завершился с кодом $exitCode: ${stderrText.trim()}',
        );
      }
      final outFile = File(outputPath);
      if (!await outFile.exists()) {
        throw const TtsException('Piper не создал аудиофайл');
      }
      final wavBytes = await outFile.readAsBytes();
      await _sink.playWav(wavBytes);
      stopwatch.stop();
      return TtsResult(
        text: trimmed,
        engine: engineId,
        latencyMs: stopwatch.elapsedMilliseconds,
        spoken: true,
        audioBytes: wavBytes,
      );
    } on TtsException {
      rethrow;
    } on ProcessException catch (error) {
      throw TtsException('Не удалось запустить Piper: ${error.message}');
    } catch (error) {
      throw TtsException('Ошибка локального TTS: $error');
    } finally {
      _process = null;
      try {
        await tempDir.delete(recursive: true);
      } catch (_) {
        // Временный каталог мог быть уже удалён.
      }
    }
  }

  @override
  Future<void> stop() async {
    _generation++;
    try {
      _process?.kill();
    } catch (_) {
      // Процесс уже завершён.
    }
    _process = null;
    try {
      await _sink.stop();
    } catch (_) {
      // Плеер мог быть недоступен.
    }
  }
}

/// WinRT Speech Synthesis (SAPI/OneCore) на Windows через нативный канал.
class WinRtSpeechSynthesisAdapter implements TtsAdapter {
  WinRtSpeechSynthesisAdapter({MethodChannel? methodChannel})
    : _channel = methodChannel ?? const MethodChannel('lan_sync/voice_tts');

  final MethodChannel _channel;
  int _generation = 0;

  @override
  String get engineId => 'winrt-sapi-onecore';

  @override
  Future<TtsResult> speak(
    String text, {
    TtsOptions options = const TtsOptions(),
  }) async {
    final trimmed = _truncateText(text, options.maxChars);
    if (trimmed.isEmpty) {
      return TtsResult(text: '', engine: engineId, latencyMs: 0, spoken: false);
    }
    final token = ++_generation;
    final stopwatch = Stopwatch()..start();
    try {
      final raw = await _channel
          .invokeMethod<Map<dynamic, dynamic>>('speak', <String, dynamic>{
            'text': trimmed,
            'voice': options.voice,
            'rate': options.rate,
            'pitch': options.pitch,
          })
          .timeout(options.timeout);
      if (token != _generation) {
        return TtsResult(
          text: trimmed,
          engine: engineId,
          latencyMs: stopwatch.elapsedMilliseconds,
          spoken: false,
          cancelled: true,
        );
      }
      final cancelled = raw?['cancelled'] == true;
      stopwatch.stop();
      return TtsResult(
        text: trimmed,
        engine: engineId,
        latencyMs: stopwatch.elapsedMilliseconds,
        spoken: !cancelled,
        cancelled: cancelled,
      );
    } on MissingPluginException {
      throw const TtsException(
        'Синтез речи WinRT/SAPI недоступен на этой платформе',
      );
    } on PlatformException catch (error) {
      throw TtsException('Ошибка синтеза речи: ${error.message ?? error.code}');
    } on TimeoutException {
      unawaited(stop());
      throw const TtsException('Тайм-аут синтеза речи');
    }
  }

  @override
  Future<void> stop() async {
    _generation++;
    try {
      await _channel.invokeMethod<void>('stop');
    } catch (_) {
      // Канал может быть недоступен.
    }
  }
}

// ---------------------------------------------------------------------------
// Захват экрана (xcap/DXGI), UIA (uiautomation-rs), активное окно
// ---------------------------------------------------------------------------

abstract class ScreenCaptureAdapter {
  Future<List<MonitorInfo>> listMonitors();

  Future<CapturedFrame> capture(MonitorInfo monitor);
}

/// xcap (DXGI Desktop Duplication) через нативный канал; латентность <15 мс.
class XcapScreenCaptureAdapter implements ScreenCaptureAdapter {
  XcapScreenCaptureAdapter({
    MethodChannel? channel,
    DateTime Function()? clock,
    this.maxFrameBytes = 32 * 1024 * 1024,
  }) : _channel = channel ?? const MethodChannel('lan_sync/screen_capture'),
       _clock = clock ?? DateTime.now;

  final MethodChannel _channel;
  final DateTime Function() _clock;
  final int maxFrameBytes;

  @override
  Future<List<MonitorInfo>> listMonitors() async {
    try {
      final raw = await _channel.invokeMethod<List<dynamic>>('listMonitors');
      final result = <MonitorInfo>[];
      if (raw != null) {
        for (final item in raw) {
          final map = _asMap(item);
          if (map != null) {
            result.add(MonitorInfo.fromJson(map));
          }
        }
      }
      return result;
    } on MissingPluginException {
      throw const ScreenCaptureException(
        'Захват экрана xcap/DXGI недоступен на платформе',
      );
    } on PlatformException catch (error) {
      throw ScreenCaptureException(
        'Не удалось получить список мониторов: ${error.message ?? error.code}',
      );
    }
  }

  @override
  Future<CapturedFrame> capture(MonitorInfo monitor) async {
    final stopwatch = Stopwatch()..start();
    try {
      final raw = await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'captureMonitor',
        <String, dynamic>{'monitorId': monitor.id},
      );
      if (raw == null) {
        throw const ScreenCaptureException('Пустой ответ захвата экрана');
      }
      final bytesRaw = raw['bytes'];
      if (bytesRaw is! Uint8List || bytesRaw.isEmpty) {
        throw const ScreenCaptureException('Кадр экрана пуст');
      }
      if (bytesRaw.length > maxFrameBytes) {
        throw const ScreenCaptureException('Кадр экрана превышает лимит');
      }
      final width = _asIntValue(raw['width']) ?? 0;
      final height = _asIntValue(raw['height']) ?? 0;
      if (width <= 0 || height <= 0) {
        throw const ScreenCaptureException('Некорректный размер кадра');
      }
      stopwatch.stop();
      final scale = _asDoubleValue(raw['scaleFactor'], monitor.scaleFactor);
      return CapturedFrame(
        monitorId: monitor.id,
        imageBytes: bytesRaw,
        width: width,
        height: height,
        screenRect: monitor.bounds,
        scaleFactor: scale,
        capturedAt: _clock(),
        latencyMs:
            _asIntValue(raw['latencyMs']) ?? stopwatch.elapsedMilliseconds,
        mimeType: '${raw['mimeType'] ?? 'image/png'}',
      );
    } on ScreenCaptureException {
      rethrow;
    } on MissingPluginException {
      throw const ScreenCaptureException(
        'Захват экрана xcap/DXGI недоступен на платформе',
      );
    } on PlatformException catch (error) {
      throw ScreenCaptureException(
        'Ошибка захвата экрана: ${error.message ?? error.code}',
      );
    }
  }
}

abstract class UiaTreeAdapter {
  Future<List<UiNode>> fetchTree({
    String? windowTitle,
    int maxDepth = 6,
    int maxNodes = 200,
  });
}

/// uiautomation-rs (Win32 UIA) через нативный канал.
class MethodChannelUiaTreeAdapter implements UiaTreeAdapter {
  MethodChannelUiaTreeAdapter({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('lan_sync/uia');

  final MethodChannel _channel;

  @override
  Future<List<UiNode>> fetchTree({
    String? windowTitle,
    int maxDepth = 6,
    int maxNodes = 200,
  }) async {
    try {
      final raw = await _channel.invokeMethod<List<dynamic>>(
        'fetchTree',
        <String, dynamic>{
          'windowTitle': windowTitle ?? '',
          'maxDepth': maxDepth,
          'maxNodes': maxNodes,
        },
      );
      final nodes = <UiNode>[];
      if (raw != null) {
        for (final item in raw) {
          final map = _asMap(item);
          if (map != null) {
            nodes.add(UiNode.fromJson(map));
          }
        }
      }
      return nodes;
    } on MissingPluginException {
      throw const VoiceAgentException(
        'Дерево UIA (uiautomation-rs) недоступно на платформе',
      );
    } on PlatformException catch (error) {
      throw VoiceAgentException(
        'Ошибка чтения дерева UIA: ${error.message ?? error.code}',
      );
    }
  }
}

abstract class WindowInfoProvider {
  Future<WindowInfo> foregroundWindow();
}

/// Активное окно через нативный канал (Win32 GetForegroundWindow/UIA).
class MethodChannelWindowInfoProvider implements WindowInfoProvider {
  MethodChannelWindowInfoProvider({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('lan_sync/uia');

  final MethodChannel _channel;

  @override
  Future<WindowInfo> foregroundWindow() async {
    try {
      final raw = await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'foregroundWindow',
      );
      if (raw == null) {
        return const WindowInfo(processName: 'unknown', title: '');
      }
      return WindowInfo(
        processName: '${raw['processName'] ?? raw['process'] ?? 'unknown'}',
        title: '${raw['title'] ?? ''}',
        passwordFieldFocused: raw['passwordFieldFocused'] == true,
        monitorId: '${raw['monitorId'] ?? ''}',
      );
    } on MissingPluginException {
      throw const VoiceAgentException(
        'Определение активного окна недоступно на платформе',
      );
    } on PlatformException catch (error) {
      throw VoiceAgentException(
        'Ошибка определения окна: ${error.message ?? error.code}',
      );
    }
  }
}

// ---------------------------------------------------------------------------
// VLM (Gemini Flash/Computer Use, OpenRouter :free, локальные UI-TARS/Qwen)
// ---------------------------------------------------------------------------

abstract class ScreenVlmAdapter {
  String get modelId;

  bool get isLocal;

  Future<VlmResponse> analyze(VlmRequest request);
}

enum CloudVlmProvider { gemini, openRouter }

/// Облачный VLM. Жёстко отказывается обрабатывать запрос, если Privacy Gate
/// не разрешил облако (`cloudAllowed == false`).
class RemoteVlmAdapter implements ScreenVlmAdapter {
  RemoteVlmAdapter({
    required this.provider,
    required Future<String?> Function() apiKeyProvider,
    http.Client? httpClient,
    this.geminiModel = 'gemini-2.0-flash',
    this.openRouterModel = 'qwen/qwen2.5-vl-72b-instruct:free',
    String? geminiEndpoint,
    String? openRouterEndpoint,
  }) : _apiKeyProvider = apiKeyProvider,
       _http = httpClient ?? http.Client(),
       _geminiEndpoint =
           geminiEndpoint ??
           'https://generativelanguage.googleapis.com/v1beta/models',
       _openRouterEndpoint =
           openRouterEndpoint ??
           'https://openrouter.ai/api/v1/chat/completions';

  final CloudVlmProvider provider;
  final Future<String?> Function() _apiKeyProvider;
  final http.Client _http;
  final String geminiModel;
  final String openRouterModel;
  final String _geminiEndpoint;
  final String _openRouterEndpoint;

  @override
  String get modelId =>
      provider == CloudVlmProvider.gemini ? geminiModel : openRouterModel;

  @override
  bool get isLocal => false;

  @override
  Future<VlmResponse> analyze(VlmRequest request) async {
    if (!request.cloudAllowed || request.localOnly) {
      throw const VlmPrivacyBlockedException(
        'Облачный VLM запрещён Privacy Gate для этого окна',
      );
    }
    if (request.frame.mimeType == 'image/rgba') {
      throw const VlmException(
        'Незакодированный кадр нельзя отправлять в облако',
      );
    }
    final apiKey = (await _apiKeyProvider())?.trim() ?? '';
    if (apiKey.isEmpty) {
      throw VlmException('Не задан API-ключ для ${provider.name}');
    }
    final stopwatch = Stopwatch()..start();
    try {
      final text = provider == CloudVlmProvider.gemini
          ? await _callGemini(request, apiKey)
          : await _callOpenRouter(request, apiKey);
      stopwatch.stop();
      return VlmResponse(
        text: text,
        model: modelId,
        local: false,
        latencyMs: stopwatch.elapsedMilliseconds,
      );
    } on VlmException {
      rethrow;
    } on TimeoutException {
      throw const VlmException('Тайм-аут облачного VLM');
    } catch (error) {
      throw VlmException('Ошибка облачного VLM: $error');
    }
  }

  Future<String> _callGemini(VlmRequest request, String apiKey) async {
    final uri = Uri.parse(
      '$_geminiEndpoint/$geminiModel:generateContent?key=$apiKey',
    );
    final body = <String, dynamic>{
      'contents': <dynamic>[
        <String, dynamic>{
          'parts': <dynamic>[
            <String, dynamic>{'text': request.prompt},
            <String, dynamic>{
              'inline_data': <String, dynamic>{
                'mime_type': request.frame.mimeType,
                'data': base64Encode(request.frame.imageBytes),
              },
            },
          ],
        },
      ],
      'generationConfig': <String, dynamic>{
        'temperature': 0,
        'maxOutputTokens': request.maxOutputTokens,
        'responseMimeType': 'application/json',
      },
    };
    final response = await _http
        .post(
          uri,
          headers: const <String, String>{'Content-Type': 'application/json'},
          body: jsonEncode(body),
        )
        .timeout(request.timeout);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw VlmException('Gemini VLM вернул код ${response.statusCode}');
    }
    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    final text = CloudSpeechToTextAdapter._extractGeminiText(decoded);
    if (text.isEmpty) {
      throw const VlmException('Пустой ответ Gemini VLM');
    }
    return text;
  }

  Future<String> _callOpenRouter(VlmRequest request, String apiKey) async {
    final dataUrl =
        'data:${request.frame.mimeType};base64,${base64Encode(request.frame.imageBytes)}';
    final body = <String, dynamic>{
      'model': openRouterModel,
      'messages': <dynamic>[
        <String, dynamic>{
          'role': 'user',
          'content': <dynamic>[
            <String, dynamic>{'type': 'text', 'text': request.prompt},
            <String, dynamic>{
              'type': 'image_url',
              'image_url': <String, dynamic>{'url': dataUrl},
            },
          ],
        },
      ],
      'max_tokens': request.maxOutputTokens,
      'temperature': 0,
    };
    final response = await _http
        .post(
          Uri.parse(_openRouterEndpoint),
          headers: <String, String>{
            'Authorization': 'Bearer $apiKey',
            'Content-Type': 'application/json',
          },
          body: jsonEncode(body),
        )
        .timeout(request.timeout);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw VlmException('OpenRouter VLM вернул код ${response.statusCode}');
    }
    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    final text = _extractOpenAiText(decoded);
    if (text.isEmpty) {
      throw const VlmException('Пустой ответ OpenRouter VLM');
    }
    return text;
  }
}

/// Локальный VLM (UI-TARS-1.5-7B Q4_K_M / Qwen2.5-VL-7B) через OpenAI-
/// совместимый сервер mistral.rs/llama.cpp.
class LocalVlmAdapter implements ScreenVlmAdapter {
  LocalVlmAdapter({
    this.model = 'UI-TARS-1.5-7B-Q4_K_M',
    this.baseUrl = 'http://127.0.0.1:8080/v1',
    http.Client? httpClient,
    this.apiKey,
  }) : _http = httpClient ?? http.Client();

  final String model;
  final String baseUrl;
  final String? apiKey;
  final http.Client _http;

  @override
  String get modelId => model;

  @override
  bool get isLocal => true;

  @override
  Future<VlmResponse> analyze(VlmRequest request) async {
    final stopwatch = Stopwatch()..start();
    try {
      var bytes = request.frame.imageBytes;
      var mime = request.frame.mimeType;
      if (mime == 'image/rgba') {
        bytes = _encodeRgbaToPng(request.frame);
        mime = 'image/png';
      }
      final dataUrl = 'data:$mime;base64,${base64Encode(bytes)}';
      final body = <String, dynamic>{
        'model': model,
        'messages': <dynamic>[
          <String, dynamic>{
            'role': 'user',
            'content': <dynamic>[
              <String, dynamic>{'type': 'text', 'text': request.prompt},
              <String, dynamic>{
                'type': 'image_url',
                'image_url': <String, dynamic>{'url': dataUrl},
              },
            ],
          },
        ],
        'max_tokens': request.maxOutputTokens,
        'temperature': 0,
      };
      final uri = Uri.parse(
        '${baseUrl.replaceAll(RegExp(r'/+$'), '')}/chat/completions',
      );
      final response = await _http
          .post(
            uri,
            headers: <String, String>{
              'Content-Type': 'application/json',
              if (apiKey != null && apiKey!.isNotEmpty)
                'Authorization': 'Bearer $apiKey',
            },
            body: jsonEncode(body),
          )
          .timeout(request.timeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw VlmException('Локальный VLM вернул код ${response.statusCode}');
      }
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      final text = _extractOpenAiText(decoded);
      if (text.isEmpty) {
        throw const VlmException('Пустой ответ локального VLM');
      }
      stopwatch.stop();
      return VlmResponse(
        text: text,
        model: model,
        local: true,
        latencyMs: stopwatch.elapsedMilliseconds,
      );
    } on VlmException {
      rethrow;
    } on TimeoutException {
      throw const VlmException('Тайм-аут локального VLM');
    } catch (error) {
      throw VlmException('Ошибка локального VLM: $error');
    }
  }
}

// ---------------------------------------------------------------------------
// Исполнитель действий enigo + системные команды
// ---------------------------------------------------------------------------

enum MouseButton { left, right, middle }

/// Контракт enigo (Win32 SendInput / Unicode-ввод / горячие клавиши).
abstract class InputExecutor {
  Future<void> moveMouse(double x, double y);

  Future<void> click(
    double x,
    double y, {
    MouseButton button = MouseButton.left,
    int count = 1,
  });

  Future<void> doubleClick(double x, double y);

  Future<void> scroll(double dx, double dy);

  Future<void> typeText(String text);

  Future<void> pressHotkey(List<String> keys);

  Future<void> focusWindow(String titleOrProcess);

  Future<void> emergencyStop();

  Future<void> dispose();
}

/// enigo через нативный канал.
class EnigoInputExecutor implements InputExecutor {
  EnigoInputExecutor({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('lan_sync/input');

  final MethodChannel _channel;

  @override
  Future<void> moveMouse(double x, double y) =>
      _invoke('moveMouse', <String, dynamic>{'x': x, 'y': y});

  @override
  Future<void> click(
    double x,
    double y, {
    MouseButton button = MouseButton.left,
    int count = 1,
  }) => _invoke('click', <String, dynamic>{
    'x': x,
    'y': y,
    'button': button.name,
    'count': count < 1 ? 1 : count,
  });

  @override
  Future<void> doubleClick(double x, double y) => click(x, y, count: 2);

  @override
  Future<void> scroll(double dx, double dy) =>
      _invoke('scroll', <String, dynamic>{'dx': dx, 'dy': dy});

  @override
  Future<void> typeText(String text) =>
      _invoke('typeText', <String, dynamic>{'text': text});

  @override
  Future<void> pressHotkey(List<String> keys) =>
      _invoke('pressHotkey', <String, dynamic>{'keys': keys});

  @override
  Future<void> focusWindow(String titleOrProcess) =>
      _invoke('focusWindow', <String, dynamic>{'title': titleOrProcess});

  @override
  Future<void> emergencyStop() async {
    try {
      await _channel.invokeMethod<void>('emergencyStop');
    } catch (_) {
      // Аварийный останов не должен бросать исключения.
    }
  }

  @override
  Future<void> dispose() async {
    try {
      await _channel.invokeMethod<void>('dispose');
    } catch (_) {
      // Канал может быть недоступен.
    }
  }

  Future<void> _invoke(String method, Map<String, dynamic> args) async {
    try {
      await _channel.invokeMethod<void>(method, args);
    } on MissingPluginException {
      throw const InputExecutionException(
        'Исполнитель ввода enigo недоступен на платформе',
      );
    } on PlatformException catch (error) {
      throw InputExecutionException(
        'Ошибка ввода ($method): ${error.message ?? error.code}',
      );
    }
  }
}

enum SystemCommandKind {
  openFolder,
  volumeUp,
  volumeDown,
  volumeMute,
  sleepTimer,
  hibernateTimer,
  lockWorkstation,
}

/// Валидированная системная команда.
class SystemCommandRequest {
  const SystemCommandRequest({
    required this.kind,
    this.argument = '',
    this.minutes = 0,
  });

  final SystemCommandKind kind;
  final String argument;
  final int minutes;

  String get canonical {
    switch (kind) {
      case SystemCommandKind.openFolder:
        return 'open_folder:$argument';
      case SystemCommandKind.sleepTimer:
        return 'sleep_timer:$minutes';
      case SystemCommandKind.hibernateTimer:
        return 'hibernate_timer:$minutes';
      case SystemCommandKind.volumeUp:
        return 'volume_up';
      case SystemCommandKind.volumeDown:
        return 'volume_down';
      case SystemCommandKind.volumeMute:
        return 'volume_mute';
      case SystemCommandKind.lockWorkstation:
        return 'lock';
    }
  }
}

/// Белый список системных команд и запускаемых программ (без shell).
class SystemCommandPolicy {
  static const int maxCommandLength = 320;
  static const int maxArgumentLength = 260;
  static const int maxProgramArguments = 16;

  static const Set<String> defaultAllowedPrograms = <String>{
    'notepad.exe',
    'calc.exe',
    'mspaint.exe',
    'explorer.exe',
    'snippingtool.exe',
    'charmap.exe',
  };

  static final RegExp _shellMeta = RegExp(r'[&|;<>`$%\r\n\0"^!]');

  static SystemCommandRequest parse(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw const SystemCommandRejectedException('Пустая системная команда');
    }
    if (trimmed.length > maxCommandLength) {
      throw const SystemCommandRejectedException(
        'Системная команда слишком длинная',
      );
    }
    if (_shellMeta.hasMatch(trimmed)) {
      throw const SystemCommandRejectedException(
        'Команда содержит запрещённые символы оболочки',
      );
    }
    final colon = trimmed.indexOf(':');
    final rawKind = (colon >= 0 ? trimmed.substring(0, colon) : trimmed)
        .trim()
        .toLowerCase()
        .replaceAll('-', '_')
        .replaceAll(' ', '_');
    final argument = colon >= 0 ? trimmed.substring(colon + 1).trim() : '';
    void requireNoArgument() {
      if (argument.isNotEmpty) {
        throw SystemCommandRejectedException(
          'Команда «$rawKind» не принимает аргументов',
        );
      }
    }

    switch (rawKind) {
      case 'open_folder':
      case 'folder':
        return SystemCommandRequest(
          kind: SystemCommandKind.openFolder,
          argument: validateFolderPath(argument),
        );
      case 'volume_up':
        requireNoArgument();
        return const SystemCommandRequest(kind: SystemCommandKind.volumeUp);
      case 'volume_down':
        requireNoArgument();
        return const SystemCommandRequest(kind: SystemCommandKind.volumeDown);
      case 'volume_mute':
        requireNoArgument();
        return const SystemCommandRequest(kind: SystemCommandKind.volumeMute);
      case 'sleep_timer':
        return SystemCommandRequest(
          kind: SystemCommandKind.sleepTimer,
          minutes: _parseMinutes(argument),
        );
      case 'hibernate_timer':
        return SystemCommandRequest(
          kind: SystemCommandKind.hibernateTimer,
          minutes: _parseMinutes(argument),
        );
      case 'lock':
      case 'lock_workstation':
        requireNoArgument();
        return const SystemCommandRequest(
          kind: SystemCommandKind.lockWorkstation,
        );
      default:
        throw SystemCommandRejectedException(
          'Системная команда «$rawKind» не входит в белый список',
        );
    }
  }

  static String validateFolderPath(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty || trimmed.length > maxArgumentLength) {
      throw const SystemCommandRejectedException('Некорректный путь папки');
    }
    if (_shellMeta.hasMatch(trimmed)) {
      throw const SystemCommandRejectedException(
        'Путь содержит запрещённые символы',
      );
    }
    if (!RegExp(r'^[A-Za-z]:[\\/]').hasMatch(trimmed)) {
      throw const SystemCommandRejectedException(
        'Разрешены только абсолютные пути на локальном диске',
      );
    }
    final segments = trimmed.split(RegExp(r'[\\/]'));
    for (final segment in segments) {
      if (segment == '..') {
        throw const SystemCommandRejectedException(
          'Переход по .. в пути запрещён',
        );
      }
    }
    return trimmed;
  }

  static void validateProgram(
    String program,
    List<String> arguments, {
    Set<String> allowedPrograms = defaultAllowedPrograms,
  }) {
    final trimmed = program.trim();
    if (trimmed.isEmpty || trimmed.length > maxArgumentLength) {
      throw const SystemCommandRejectedException('Некорректная программа');
    }
    if (_shellMeta.hasMatch(trimmed) || trimmed.contains('..')) {
      throw const SystemCommandRejectedException(
        'Программа содержит запрещённые символы',
      );
    }
    final normalized = trimmed.replaceAll('/', '\\');
    final base = normalized.split('\\').last.toLowerCase();
    final allowed = allowedPrograms
        .map((item) => item.trim().toLowerCase())
        .toSet();
    if (!allowed.contains(base)) {
      throw SystemCommandRejectedException(
        'Программа «$base» не входит в белый список',
      );
    }
    if (arguments.length > maxProgramArguments) {
      throw const SystemCommandRejectedException(
        'Слишком много аргументов программы',
      );
    }
    for (final argument in arguments) {
      if (argument.length > maxArgumentLength ||
          argument.contains('\r') ||
          argument.contains('\n') ||
          argument.contains('\x00')) {
        throw const SystemCommandRejectedException(
          'Недопустимый аргумент программы',
        );
      }
    }
  }

  static int _parseMinutes(String raw) {
    final parsed = int.tryParse(raw.trim());
    if (parsed == null || parsed < 1 || parsed > 1440) {
      throw const SystemCommandRejectedException(
        'Таймер сна/гибернации должен быть от 1 до 1440 минут',
      );
    }
    return parsed;
  }
}

/// Мост к нативным системным действиям (громкость, питание, блокировка).
abstract class SystemControlBridge {
  Future<void> openFolder(String path);

  Future<void> changeVolume(int deltaPercent);

  Future<void> setMute(bool muted);

  Future<void> schedulePowerAction({
    required bool hibernate,
    required int minutes,
  });

  Future<void> lockWorkstation();

  Future<void> launchProgram(String program, List<String> arguments);
}

class MethodChannelSystemControlBridge implements SystemControlBridge {
  MethodChannelSystemControlBridge({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('lan_sync/system_control');

  final MethodChannel _channel;

  @override
  Future<void> openFolder(String path) =>
      _invoke('openFolder', <String, dynamic>{'path': path});

  @override
  Future<void> changeVolume(int deltaPercent) =>
      _invoke('changeVolume', <String, dynamic>{'deltaPercent': deltaPercent});

  @override
  Future<void> setMute(bool muted) =>
      _invoke('setMute', <String, dynamic>{'muted': muted});

  @override
  Future<void> schedulePowerAction({
    required bool hibernate,
    required int minutes,
  }) => _invoke('schedulePowerAction', <String, dynamic>{
    'hibernate': hibernate,
    'minutes': minutes,
  });

  @override
  Future<void> lockWorkstation() => _invoke('lockWorkstation');

  @override
  Future<void> launchProgram(String program, List<String> arguments) => _invoke(
    'launchProgram',
    <String, dynamic>{'program': program, 'arguments': arguments},
  );

  Future<void> _invoke(String method, [Map<String, dynamic>? args]) async {
    try {
      await _channel.invokeMethod<void>(method, args);
    } on MissingPluginException {
      throw const SystemCommandException(
        'Системные команды недоступны на платформе',
      );
    } on PlatformException catch (error) {
      throw SystemCommandException(
        'Ошибка системной команды ($method): ${error.message ?? error.code}',
      );
    }
  }
}

class SystemCommandExecutor {
  SystemCommandExecutor({
    SystemControlBridge? bridge,
    Set<String>? allowedPrograms,
  }) : _bridge = bridge ?? MethodChannelSystemControlBridge(),
       _allowedPrograms =
           allowedPrograms ?? SystemCommandPolicy.defaultAllowedPrograms;

  final SystemControlBridge _bridge;
  final Set<String> _allowedPrograms;
  bool _muted = false;

  Future<void> execute(SystemCommandRequest request) async {
    try {
      switch (request.kind) {
        case SystemCommandKind.openFolder:
          await _bridge.openFolder(request.argument);
        case SystemCommandKind.volumeUp:
          await _bridge.changeVolume(10);
        case SystemCommandKind.volumeDown:
          await _bridge.changeVolume(-10);
        case SystemCommandKind.volumeMute:
          _muted = !_muted;
          await _bridge.setMute(_muted);
        case SystemCommandKind.sleepTimer:
          await _bridge.schedulePowerAction(
            hibernate: false,
            minutes: request.minutes,
          );
        case SystemCommandKind.hibernateTimer:
          await _bridge.schedulePowerAction(
            hibernate: true,
            minutes: request.minutes,
          );
        case SystemCommandKind.lockWorkstation:
          await _bridge.lockWorkstation();
      }
    } on SystemCommandException {
      rethrow;
    } catch (error) {
      throw SystemCommandException('Не удалось выполнить команду: $error');
    }
  }

  Future<void> launchProgram(String program, List<String> arguments) async {
    SystemCommandPolicy.validateProgram(
      program,
      arguments,
      allowedPrograms: _allowedPrograms,
    );
    try {
      await _bridge.launchProgram(program.trim(), arguments);
    } on SystemCommandException {
      rethrow;
    } catch (error) {
      throw SystemCommandException('Не удалось запустить программу: $error');
    }
  }
}

// ---------------------------------------------------------------------------
// Классификатор опасных действий и подтверждение
// ---------------------------------------------------------------------------

class DangerClassifier {
  const DangerClassifier();

  static final RegExp _deletion = RegExp(
    r'удал(и|ить|ение|яй)|сотри|стереть|очисти|delete|remove|erase|format|форматир',
    caseSensitive: false,
  );
  static final RegExp _sending = RegExp(
    r'отправ(ь|ить|ка|ляй)|перешл(и|и́)|напиши|send|email|e-mail|опубликуй|post',
    caseSensitive: false,
  );
  static final RegExp _password = RegExp(
    r'парол|password|passwd|passcode|vault|хранилищ[еа] парол|токен|seed|ключ восстановлен|recovery key',
    caseSensitive: false,
  );
  static final RegExp _payment = RegExp(
    r'оплат|заплат|купи|покупк|переведи|перевод денег|payment|checkout|pay\b|сч[её]т на оплату',
    caseSensitive: false,
  );
  static final RegExp _admin = RegExp(
    r'cmd|powershell|терминал|командн(ую|ая) строк|regedit|реестр|администратор|admin|установи|установить программу|служб|service|diskpart|shutdown|выключи компьютер|перезагруз|отключи защит',
    caseSensitive: false,
  );

  DangerAssessment classifyCommand(String command) {
    final kinds = <DangerKind>{};
    final reasons = <String>[];
    void check(DangerKind kind, RegExp pattern, String label) {
      final match = pattern.firstMatch(command);
      if (match != null) {
        kinds.add(kind);
        reasons.add('$label: «${match.group(0)}»');
      }
    }

    check(DangerKind.deletion, _deletion, 'удаление');
    check(DangerKind.sending, _sending, 'отправка');
    check(DangerKind.passwordAccess, _password, 'пароли');
    check(DangerKind.payment, _payment, 'оплата');
    check(DangerKind.adminCommand, _admin, 'админ-команда');
    if (kinds.isEmpty) {
      return const DangerAssessment.safe();
    }
    return DangerAssessment(
      kinds: Set<DangerKind>.unmodifiable(kinds),
      reasons: List<String>.unmodifiable(reasons),
    );
  }
}

abstract class ConfirmationHandler {
  Future<ConfirmationDecision> confirm(ConfirmationRequest request);
}

class WindowConfirmationAdapter {
  WindowConfirmationAdapter({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('lan_sync/voice_agent');

  final MethodChannel _channel;

  Future<bool?> confirmInWindow(ConfirmationRequest request) async {
    try {
      final result = await _channel.invokeMethod<bool>(
        'confirmDangerousAction',
        <String, dynamic>{
          'id': request.id,
          'command': request.command,
          'summary': request.assessment.summary,
          'details': request.assessment.reasons.join('; '),
          'timeoutMs': request.timeout.inMilliseconds,
        },
      );
      return result;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }
}

/// Голосовое подтверждение: TTS задаёт вопрос, запись + STT слушают «да/нет».
class VoiceConfirmationAdapter {
  VoiceConfirmationAdapter({
    required AudioRecorderAdapter recorder,
    required SpeechToTextAdapter stt,
    TtsAdapter? tts,
  }) : _recorder = recorder,
       _stt = stt,
       _tts = tts;

  final AudioRecorderAdapter _recorder;
  final SpeechToTextAdapter _stt;
  final TtsAdapter? _tts;

  static const Set<String> _yesWords = <String>{
    'да',
    'подтверждаю',
    'подтвердить',
    'согласен',
    'разрешаю',
    'yes',
    'confirm',
    'ok',
  };
  static const Set<String> _noWords = <String>{
    'нет',
    'отмена',
    'отменить',
    'не надо',
    'не подтверждаю',
    'no',
    'cancel',
  };

  Future<bool?> confirmByVoice(
    ConfirmationRequest request, {
    Duration listenDuration = const Duration(seconds: 3),
  }) async {
    try {
      if (_tts != null) {
        await _tts
            .speak(
              'Опасное действие. Скажите да для подтверждения или нет для отмены.',
              options: TtsOptions(
                maxChars: 120,
                timeout: const Duration(seconds: 4),
              ),
            )
            .timeout(const Duration(seconds: 5));
      }
      await _recorder.start();
      final wait = listenDuration < request.timeout
          ? listenDuration
          : request.timeout;
      await Future<void>.delayed(wait);
      final audio = await _recorder.stop();
      if (audio.isEmpty) {
        return null;
      }
      final result = await _stt.transcribe(
        SttRequest(audioBytes: audio, timeout: const Duration(seconds: 4)),
      );
      return parseVoiceAnswer(result.text);
    } catch (_) {
      try {
        await _recorder.cancel();
      } catch (_) {
        // Рекордер мог не запуститься.
      }
      return null;
    }
  }

  static bool? parseVoiceAnswer(String text) {
    final normalized = text
        .toLowerCase()
        .replaceAll(RegExp(r'[^а-яa-z\s]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (normalized.isEmpty) {
      return null;
    }
    for (final word in _noWords) {
      if (normalized == word ||
          normalized.startsWith('$word ') ||
          normalized.endsWith(' $word')) {
        return false;
      }
    }
    for (final word in _yesWords) {
      if (normalized == word ||
          normalized.startsWith('$word ') ||
          normalized.endsWith(' $word')) {
        return true;
      }
    }
    return null;
  }
}

/// Обязательное подтверждение голосом И окном; тайм-аут/ошибка = отказ.
/// Автоподтверждение невозможно: нужны оба явных `true`.
typedef WindowConfirmCallback = Future<bool?> Function(
  ConfirmationRequest request,
);
typedef VoiceConfirmCallback = Future<bool?> Function(
  ConfirmationRequest request,
);

class DualConfirmationHandler implements ConfirmationHandler {
  DualConfirmationHandler({
    required WindowConfirmCallback windowConfirm,
    required VoiceConfirmCallback voiceConfirm,
  }) : _windowConfirm = windowConfirm,
       _voiceConfirm = voiceConfirm;

  factory DualConfirmationHandler.adapters({
    required WindowConfirmationAdapter windowAdapter,
    required VoiceConfirmationAdapter voiceAdapter,
    Duration voiceListenDuration = const Duration(seconds: 3),
  }) {
    return DualConfirmationHandler(
      windowConfirm: windowAdapter.confirmInWindow,
      voiceConfirm: (request) => voiceAdapter.confirmByVoice(
        request,
        listenDuration: voiceListenDuration,
      ),
    );
  }

  final WindowConfirmCallback _windowConfirm;
  final VoiceConfirmCallback _voiceConfirm;

  static Future<bool?> _guardConfirm(Future<bool?> source, Duration timeout) {
    final completer = Completer<bool?>();
    final timer = Timer(timeout, () {
      if (!completer.isCompleted) {
        completer.complete(null);
      }
    });
    source.then(
      (value) {
        if (!completer.isCompleted) {
          timer.cancel();
          completer.complete(value);
        }
      },
      onError: (Object _) {
        if (!completer.isCompleted) {
          timer.cancel();
          completer.complete(null);
        }
      },
    );
    return completer.future;
  }

  @override
  Future<ConfirmationDecision> confirm(ConfirmationRequest request) async {
    bool? voice;
    bool? window;
    final voiceFuture = _guardConfirm(_voiceConfirm(request), request.timeout);
    final windowFuture = _guardConfirm(
      _windowConfirm(request),
      request.timeout,
    );
    try {
      final results = await Future.wait<bool?>(<Future<bool?>>[
        voiceFuture,
        windowFuture,
      ]).timeout(request.timeout, onTimeout: () => <bool?>[null, null]);
      voice = results[0];
      window = results[1];
    } catch (_) {
      voice = null;
      window = null;
    }
    final decision = ConfirmationDecision.evaluate(
      voice: voice,
      window: window,
      denyReason: 'Нужно подтверждение и голосом, и в окне',
    );
    if (!decision.approved && (voice == null || window == null)) {
      return ConfirmationDecision(
        approved: false,
        byVoice: voice == true,
        byWindow: window == true,
        reason: 'Подтверждение не получено (тайм-аут)',
        timedOut: true,
      );
    }
    return decision;
  }
}

/// Безопасный обработчик по умолчанию: любые опасные действия отклоняются.
class DenyAllConfirmationHandler implements ConfirmationHandler {
  const DenyAllConfirmationHandler();

  @override
  Future<ConfirmationDecision> confirm(ConfirmationRequest request) async {
    return const ConfirmationDecision.denied(
      reason: 'Подтверждение не настроено',
    );
  }
}

// ---------------------------------------------------------------------------
// Set-of-Mark и парсер планов VLM
// ---------------------------------------------------------------------------

class SetOfMarkBuilder {
  const SetOfMarkBuilder();

  SetOfMarkResult build({
    required CapturedFrame frame,
    required List<UiNode> nodes,
    int gridRows = 8,
    int gridCols = 12,
  }) {
    final rows = gridRows < 1 ? 1 : gridRows;
    final cols = gridCols < 1 ? 1 : gridCols;
    final marks = <SetOfMark>[];
    final seen = <String>{};
    var index = 1;
    for (final node in nodes) {
      if (!node.enabled || node.bounds.isEmpty || node.isPasswordField) {
        continue;
      }
      if (!node.bounds.intersects(frame.screenRect)) {
        continue;
      }
      final key = node.automationId.isNotEmpty
          ? '${node.automationId}|${node.controlType}'
          : '${node.controlType}|${node.name}|${node.bounds.left.round()}|${node.bounds.top.round()}';
      if (!seen.add(key)) {
        continue;
      }
      final imageRect = globalRectToImageRect(frame, node.bounds);
      marks.add(
        SetOfMark(
          index: index,
          label: '$index',
          globalRect: node.bounds,
          imageRect: imageRect,
          uiNodeId: node.id,
          name: node.name,
          controlType: node.controlType,
        ),
      );
      index++;
    }
    final cellWidth = frame.screenRect.width / cols;
    final cellHeight = frame.screenRect.height / rows;
    final imageCellWidth = frame.width / cols;
    final imageCellHeight = frame.height / rows;
    for (var row = 0; row < rows; row++) {
      for (var col = 0; col < cols; col++) {
        marks.add(
          SetOfMark(
            index: index,
            label: 'g${row + 1}_${col + 1}',
            globalRect: ScreenRect(
              left: frame.screenRect.left + col * cellWidth,
              top: frame.screenRect.top + row * cellHeight,
              width: cellWidth,
              height: cellHeight,
            ),
            imageRect: ScreenRect(
              left: col * imageCellWidth,
              top: row * imageCellHeight,
              width: imageCellWidth,
              height: imageCellHeight,
            ),
            isGridCell: true,
            name: 'grid',
            controlType: 'cell',
          ),
        );
        index++;
      }
    }
    return SetOfMarkResult(
      frame: frame,
      marks: List<SetOfMark>.unmodifiable(marks),
      rows: rows,
      cols: cols,
    );
  }

  /// Глобальный прямоугольник → прямоугольник в пикселях кадра (с DPI).
  ScreenRect globalRectToImageRect(CapturedFrame frame, ScreenRect rect) {
    final topLeft = frame.globalToImagePixel(rect.left, rect.top);
    final bottomRight = frame.globalToImagePixel(rect.right, rect.bottom);
    return ScreenRect(
      left: topLeft.x,
      top: topLeft.y,
      width: bottomRight.x - topLeft.x < 0 ? 0 : bottomRight.x - topLeft.x,
      height: bottomRight.y - topLeft.y < 0 ? 0 : bottomRight.y - topLeft.y,
    );
  }

  /// Координаты пикселя изображения → глобальные координаты экрана.
  ScreenPoint resolveImagePixel(CapturedFrame frame, double px, double py) {
    return frame.imagePixelToGlobal(px, py);
  }

  /// Выбор цели по метке/координатам на скриншоте.
  SetOfMark? selectMark(
    SetOfMarkResult result, {
    String? label,
    int? index,
    double? imageX,
    double? imageY,
  }) {
    if (index != null) {
      return result.byIndex(index);
    }
    if (label != null && label.trim().isNotEmpty) {
      final found = result.byLabel(label);
      if (found != null) {
        return found;
      }
    }
    if (imageX != null && imageY != null) {
      final point = ScreenPoint(imageX, imageY);
      for (final mark in result.marks) {
        if (mark.imageRect.contains(point, tolerance: 1)) {
          return mark;
        }
      }
    }
    return null;
  }
}

class AgentPlanParser {
  const AgentPlanParser();

  AgentPlan parse({
    required String rawResponse,
    required SetOfMarkResult marks,
    required List<UiNode> nodes,
    required bool usedLocalModel,
    String? model,
    int maxActions = 12,
  }) {
    final json = parseVlmJsonObject(rawResponse);
    if (json == null) {
      throw const VoiceAgentException('VLM вернул некорректный ответ');
    }
    final summary = '${json['summary'] ?? ''}'.trim();
    final rawActions = json['actions'];
    if (rawActions is! List) {
      throw const VoiceAgentException(
        'В ответе VLM отсутствует список действий',
      );
    }
    final actions = <AgentAction>[];
    for (final raw in rawActions) {
      if (actions.length >= maxActions) {
        break;
      }
      if (raw is! Map) {
        continue;
      }
      final item = Map<String, dynamic>.from(raw);
      final type = _parseType('${item['type'] ?? ''}');
      if (type == null) {
        throw VoiceAgentException(
          'Неизвестное действие VLM: ${item['type'] ?? ''}',
        );
      }
      final action = _parseAction(type, item, marks, nodes);
      actions.add(action);
      if (type == AgentActionType.finish) {
        break;
      }
    }
    return AgentPlan(
      summary: summary,
      actions: List<AgentAction>.unmodifiable(actions),
      rawResponse: rawResponse,
      usedLocalModel: usedLocalModel,
      model: model,
    );
  }

  AgentAction _parseAction(
    AgentActionType type,
    Map<String, dynamic> item,
    SetOfMarkResult marks,
    List<UiNode> nodes,
  ) {
    switch (type) {
      case AgentActionType.click:
      case AgentActionType.doubleClick:
      case AgentActionType.rightClick:
      case AgentActionType.moveMouse:
        final target = _resolveTarget(item, marks, nodes);
        return AgentAction(
          type: type,
          x: target.x,
          y: target.y,
          markIndex: target.markIndex,
          uiNodeId: target.uiNodeId,
          comment: _optionalString(item['comment']),
        );
      case AgentActionType.typeText:
        final text = '${item['text'] ?? item['value'] ?? ''}';
        if (text.isEmpty) {
          throw const VoiceAgentException('Пустой текст для ввода');
        }
        if (text.length > 2000) {
          throw const VoiceAgentException('Слишком длинный текст для ввода');
        }
        return AgentAction(type: type, text: text);
      case AgentActionType.pressHotkey:
        final keys = _parseKeys(item);
        if (keys.isEmpty || keys.length > 8) {
          throw const VoiceAgentException('Некорректная горячая клавиша');
        }
        return AgentAction(type: type, keys: keys);
      case AgentActionType.scroll:
        return AgentAction(
          type: type,
          scrollDx: _doubleOrZero(item['scrollDx'] ?? item['dx']),
          scrollDy: _doubleOrZero(
            item['scrollDy'] ?? item['dy'] ?? item['scrollY'],
          ),
        );
      case AgentActionType.launchProgram:
        final program = '${item['program'] ?? item['exe'] ?? ''}'.trim();
        final arguments = <String>[];
        final rawArgs = item['arguments'] ?? item['args'];
        if (rawArgs is List) {
          for (final argument in rawArgs) {
            arguments.add('$argument');
          }
        }
        SystemCommandPolicy.validateProgram(program, arguments);
        return AgentAction(
          type: type,
          program: program,
          arguments: List<String>.unmodifiable(arguments),
        );
      case AgentActionType.focusWindow:
        final title =
            '${item['windowTitle'] ?? item['title'] ?? item['window'] ?? ''}'
                .trim();
        if (title.isEmpty) {
          throw const VoiceAgentException('Не указано окно для фокуса');
        }
        return AgentAction(type: type, windowTitle: title);
      case AgentActionType.systemCommand:
        final raw = '${item['systemCommand'] ?? item['command'] ?? ''}';
        final request = SystemCommandPolicy.parse(raw);
        return AgentAction(type: type, systemCommand: request.canonical);
      case AgentActionType.wait:
        final ms = _intOrZero(item['waitMs'] ?? item['ms'] ?? item['delayMs']);
        return AgentAction(type: type, waitMs: ms.clamp(0, 5000));
      case AgentActionType.finish:
        return AgentAction(
          type: type,
          comment: _optionalString(item['summary'] ?? item['comment']),
        );
    }
  }

  _ResolvedTarget _resolveTarget(
    Map<String, dynamic> item,
    SetOfMarkResult marks,
    List<UiNode> nodes,
  ) {
    int? markIndex;
    final markRaw = item['mark'] ?? item['markIndex'] ?? item['marker'];
    if (markRaw is num) {
      markIndex = markRaw.toInt();
    } else if (markRaw is String) {
      markIndex = int.tryParse(markRaw.replaceAll(RegExp(r'[^0-9]'), ''));
    }
    String? nodeQuery;
    final targetRaw = item['target'];
    if (targetRaw is String) {
      final target = targetRaw.trim();
      final lower = target.toLowerCase();
      if (markIndex == null && lower.startsWith('mark:')) {
        markIndex = int.tryParse(target.substring(5).trim());
      } else if (markIndex == null &&
          (lower.startsWith('#') || lower.startsWith('mark '))) {
        markIndex = int.tryParse(target.replaceAll(RegExp(r'[^0-9]'), ''));
      } else if (lower.startsWith('uia:') || lower.startsWith('id:')) {
        nodeQuery = target.substring(target.indexOf(':') + 1).trim();
      } else if (markIndex == null && target.isNotEmpty) {
        final byLabel = marks.byLabel(target);
        if (byLabel != null) {
          markIndex = byLabel.index;
        } else {
          nodeQuery = target;
        }
      }
    }
    nodeQuery ??= _optionalString(
      item['uiNodeId'] ?? item['uia'] ?? item['nodeId'],
    );
    if (markIndex != null) {
      final mark = marks.byIndex(markIndex);
      if (mark != null) {
        return _ResolvedTarget(
          x: mark.globalCenter.x,
          y: mark.globalCenter.y,
          markIndex: markIndex,
          uiNodeId: mark.uiNodeId,
        );
      }
    }
    if (nodeQuery != null && nodeQuery.isNotEmpty) {
      final node = _findNode(nodeQuery, nodes);
      if (node != null) {
        return _ResolvedTarget(
          x: node.bounds.center.x,
          y: node.bounds.center.y,
          uiNodeId: node.id,
        );
      }
      if (markIndex == null) {
        throw VoiceAgentException('Элемент UIA не найден: $nodeQuery');
      }
    }
    final x = _doubleOrNull(item['x'] ?? item['globalX']);
    final y = _doubleOrNull(item['y'] ?? item['globalY']);
    if (x != null && y != null) {
      return _ResolvedTarget(x: x, y: y);
    }
    final imageX = _doubleOrNull(item['imageX'] ?? item['px']);
    final imageY = _doubleOrNull(item['imageY'] ?? item['py']);
    if (imageX != null && imageY != null) {
      final point = marks.frame.imagePixelToGlobal(imageX, imageY);
      return _ResolvedTarget(x: point.x, y: point.y);
    }
    throw const VoiceAgentException('Не удалось определить цель действия');
  }

  static UiNode? _findNode(String query, List<UiNode> nodes) {
    final normalized = query.trim().toLowerCase();
    if (normalized.isEmpty) {
      return null;
    }
    for (final node in nodes) {
      if (node.id.toLowerCase() == normalized ||
          (node.automationId.isNotEmpty &&
              node.automationId.toLowerCase() == normalized)) {
        return node;
      }
    }
    for (final node in nodes) {
      if (node.name.trim().toLowerCase() == normalized) {
        return node;
      }
    }
    final matches = <UiNode>[];
    for (final node in nodes) {
      if (node.name.toLowerCase().contains(normalized)) {
        matches.add(node);
      }
    }
    return matches.length == 1 ? matches.first : null;
  }

  static List<String> _parseKeys(Map<String, dynamic> item) {
    final raw = item['keys'] ?? item['hotkey'] ?? item['key'];
    final result = <String>[];
    if (raw is List) {
      for (final key in raw) {
        final value = '$key'.trim().toLowerCase();
        if (value.isNotEmpty) {
          result.add(value);
        }
      }
    } else if (raw is String) {
      for (final part in raw.split('+')) {
        final value = part.trim().toLowerCase();
        if (value.isNotEmpty) {
          result.add(value);
        }
      }
    }
    return result;
  }

  static AgentActionType? _parseType(String raw) {
    final normalized = raw
        .trim()
        .toLowerCase()
        .replaceAll('_', '')
        .replaceAll('-', '')
        .replaceAll(' ', '');
    switch (normalized) {
      case 'click':
        return AgentActionType.click;
      case 'doubleclick':
        return AgentActionType.doubleClick;
      case 'rightclick':
      case 'contextclick':
        return AgentActionType.rightClick;
      case 'movemouse':
      case 'move':
        return AgentActionType.moveMouse;
      case 'typetext':
      case 'type':
      case 'text':
        return AgentActionType.typeText;
      case 'presshotkey':
      case 'hotkey':
      case 'key':
        return AgentActionType.pressHotkey;
      case 'scroll':
        return AgentActionType.scroll;
      case 'launchprogram':
      case 'launch':
      case 'openprogram':
        return AgentActionType.launchProgram;
      case 'focuswindow':
      case 'window':
        return AgentActionType.focusWindow;
      case 'systemcommand':
      case 'system':
        return AgentActionType.systemCommand;
      case 'wait':
      case 'sleep':
        return AgentActionType.wait;
      case 'finish':
      case 'done':
        return AgentActionType.finish;
    }
    return null;
  }
}

class _ResolvedTarget {
  const _ResolvedTarget({
    required this.x,
    required this.y,
    this.markIndex,
    this.uiNodeId,
  });

  final double x;
  final double y;
  final int? markIndex;
  final String? uiNodeId;
}

// ---------------------------------------------------------------------------
// Удалённое управление (iroh / #control)
// ---------------------------------------------------------------------------

abstract class RemoteControlTransport {
  Future<void> sendResult(String deviceId, RemoteControlResult result);
}

/// Транспорт отчётов через iroh/`#control` (нативный канал).
class IrohRemoteControlTransport implements RemoteControlTransport {
  IrohRemoteControlTransport({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('lan_sync/remote_control');

  final MethodChannel _channel;

  @override
  Future<void> sendResult(String deviceId, RemoteControlResult result) async {
    try {
      await _channel.invokeMethod<void>('sendControlReport', <String, dynamic>{
        'deviceId': deviceId,
        'topic': '#control',
        'payload': result.toJson(),
      });
    } on MissingPluginException {
      throw const RemoteControlRejectedException(
        'transport_unavailable',
        'Транспорт iroh/#control недоступен на платформе',
      );
    } on PlatformException catch (error) {
      throw RemoteControlRejectedException(
        'transport_error',
        'Не удалось отправить отчёт: ${error.message ?? error.code}',
      );
    }
  }
}

/// Подписанный конверт удалённой команды (Ed25519).
Future<RemoteControlEnvelope> createSignedRemoteControlEnvelope({
  required SimpleKeyPair keyPair,
  required String deviceId,
  required int seq,
  required String nonce,
  required DateTime timestamp,
  required String command,
  String? id,
}) async {
  final envelopeId = id ?? 'rc-${timestamp.microsecondsSinceEpoch}-$seq';
  final unsigned = RemoteControlEnvelope(
    id: envelopeId,
    deviceId: deviceId,
    seq: seq,
    nonce: nonce,
    timestampMs: timestamp.toUtc().millisecondsSinceEpoch,
    command: command,
    signatureBase64: '',
  );
  final signature = await Ed25519().sign(
    utf8.encode(unsigned.signingPayload()),
    keyPair: keyPair,
  );
  return RemoteControlEnvelope(
    id: envelopeId,
    deviceId: deviceId,
    seq: seq,
    nonce: nonce,
    timestampMs: unsigned.timestampMs,
    command: command,
    signatureBase64: base64Encode(signature.bytes),
  );
}

typedef RemoteCommandExecutor = Future<AgentReport> Function(
  RemoteControlEnvelope envelope,
);

class RemoteControlAuditEntry {
  const RemoteControlAuditEntry({
    required this.at,
    required this.deviceId,
    required this.status,
  });

  final DateTime at;
  final String deviceId;
  final String status;
}

/// Приём и проверка удалённых голосовых команд с Android.
class RemoteControlAdapter {
  RemoteControlAdapter({
    required Map<String, String> authorizedDevicePublicKeys,
    required RemoteCommandExecutor executor,
    RemoteControlTransport? transport,
    DateTime Function()? clock,
    VoiceAgentConfig config = const VoiceAgentConfig(),
    this.timestampSkew = const Duration(seconds: 300),
    this.maxSeenNonces = 1000,
  }) : _authorizedKeys = Map<String, String>.unmodifiable(
         authorizedDevicePublicKeys,
       ),
       _executor = executor,
       _transport = transport,
       _clock = clock ?? DateTime.now,
       _config = config;

  final Map<String, String> _authorizedKeys;
  final RemoteCommandExecutor _executor;
  final RemoteControlTransport? _transport;
  final DateTime Function() _clock;
  final VoiceAgentConfig _config;
  final Duration timestampSkew;
  final int maxSeenNonces;
  final Map<String, int> _lastSeqByDevice = <String, int>{};
  final Map<String, DateTime> _seenNonces = <String, DateTime>{};
  final Map<String, List<DateTime>> _rateWindow = <String, List<DateTime>>{};
  final List<RemoteControlAuditEntry> _audit = <RemoteControlAuditEntry>[];

  List<RemoteControlAuditEntry> get audit =>
      List<RemoteControlAuditEntry>.unmodifiable(_audit);

  Future<RemoteControlResult> handleJson(Map<String, dynamic> json) async {
    final envelope = RemoteControlEnvelope.tryParse(json);
    if (envelope == null) {
      return const RemoteControlResult(
        ok: false,
        status: 'rejected:invalid',
        error: 'Некорректный формат удалённой команды',
      );
    }
    return handleEnvelope(envelope);
  }

  Future<RemoteControlResult> handleEnvelope(
    RemoteControlEnvelope envelope,
  ) async {
    final now = _clock().toUtc();
    Future<RemoteControlResult> reject(String status, String message) async {
      _recordAudit(envelope.deviceId, status, now);
      return RemoteControlResult(ok: false, status: status, error: message);
    }

    final command = envelope.command.trim();
    if (command.isEmpty ||
        command.length > _config.maxCommandLength ||
        envelope.id.isEmpty ||
        envelope.id.length > 64 ||
        envelope.nonce.length < 8 ||
        envelope.nonce.length > 128 ||
        envelope.seq <= 0) {
      return reject('rejected:invalid', 'Некорректные параметры команды');
    }
    final publicKeyBase64 = _authorizedKeys[envelope.deviceId];
    if (publicKeyBase64 == null) {
      return reject(
        'rejected:unauthorized_device',
        'Устройство не авторизовано',
      );
    }
    final signatureOk = await _verifySignature(envelope, publicKeyBase64);
    if (!signatureOk) {
      return reject('rejected:signature', 'Недействительная подпись команды');
    }
    final timestamp = DateTime.fromMillisecondsSinceEpoch(
      envelope.timestampMs,
      isUtc: true,
    );
    if (now.difference(timestamp).abs() > timestampSkew) {
      return reject('rejected:expired', 'Команда устарела (anti-replay)');
    }
    final nonceKey = '${envelope.deviceId}|${envelope.nonce}';
    if (_seenNonces.containsKey(nonceKey)) {
      return reject('rejected:replay', 'Повторный nonce команды');
    }
    final lastSeq = _lastSeqByDevice[envelope.deviceId] ?? 0;
    if (envelope.seq <= lastSeq) {
      return reject('rejected:replay_seq', 'Устаревший номер команды');
    }
    final window = _rateWindow.putIfAbsent(
      envelope.deviceId,
      () => <DateTime>[],
    );
    window.removeWhere((at) => now.difference(at) > const Duration(minutes: 1));
    if (window.length >= _config.remoteMaxCommandsPerMinute) {
      return reject('rejected:rate_limited', 'Превышен лимит удалённых команд');
    }
    // Принимаем команду: фиксируем nonce/seq/rate только после всех проверок.
    _seenNonces[nonceKey] = now;
    _lastSeqByDevice[envelope.deviceId] = envelope.seq;
    window.add(now);
    _pruneNonces(now);

    AgentReport? report;
    try {
      report = await _executor(envelope);
    } catch (error) {
      _recordAudit(envelope.deviceId, 'error', now);
      final result = RemoteControlResult(
        ok: false,
        status: 'error',
        error: 'Ошибка выполнения команды: $error',
      );
      await _sendResultQuietly(envelope.deviceId, result);
      return result;
    }
    final result = RemoteControlResult(
      ok: report.success,
      status: report.success ? 'completed' : 'failed',
      report: report,
      screenshotBase64: report.screenshotBase64,
      error: report.success ? null : (report.error ?? report.message),
    );
    _recordAudit(
      envelope.deviceId,
      report.success ? 'completed' : 'failed',
      now,
    );
    await _sendResultQuietly(envelope.deviceId, result);
    return result;
  }

  Future<bool> _verifySignature(
    RemoteControlEnvelope envelope,
    String publicKeyBase64,
  ) async {
    try {
      final signatureBytes = base64Decode(envelope.signatureBase64.trim());
      final publicKeyBytes = base64Decode(publicKeyBase64.trim());
      if (signatureBytes.length != 64 || publicKeyBytes.length != 32) {
        return false;
      }
      return await Ed25519().verify(
        utf8.encode(envelope.signingPayload()),
        signature: Signature(
          signatureBytes,
          publicKey: SimplePublicKey(publicKeyBytes, type: KeyPairType.ed25519),
        ),
      );
    } catch (_) {
      return false;
    }
  }

  void _pruneNonces(DateTime now) {
    if (_seenNonces.length <= maxSeenNonces) {
      return;
    }
    final entries = _seenNonces.entries.toList()
      ..sort((a, b) => a.value.compareTo(b.value));
    final removeCount = _seenNonces.length - maxSeenNonces;
    for (var i = 0; i < removeCount && i < entries.length; i++) {
      _seenNonces.remove(entries[i].key);
    }
  }

  Future<void> _sendResultQuietly(
    String deviceId,
    RemoteControlResult result,
  ) async {
    final transport = _transport;
    if (transport == null) {
      return;
    }
    try {
      await transport.sendResult(deviceId, result);
    } catch (_) {
      // Ошибка транспорта не должна отменять выполненную команду.
    }
  }

  void _recordAudit(String deviceId, String status, DateTime at) {
    _audit.insert(
      0,
      RemoteControlAuditEntry(at: at, deviceId: deviceId, status: status),
    );
    if (_audit.length > 100) {
      _audit.removeRange(100, _audit.length);
    }
  }
}

// ---------------------------------------------------------------------------
// Оркестратор VoiceScreenAgent
// ---------------------------------------------------------------------------

class _AgentCancelledException implements Exception {
  const _AgentCancelledException(this.killSwitch);

  final bool killSwitch;
}

class _PlanOutcome {
  const _PlanOutcome({
    required this.plan,
    required this.safeFrame,
    required this.decision,
    required this.usedLocalModel,
  });

  final AgentPlan plan;
  final CapturedFrame safeFrame;
  final ScreenPrivacyDecision decision;
  final bool usedLocalModel;
}

/// Оркестратор голосового управления: PTT → STT → планирование (VLM/UIA/
/// Set-of-Mark) → подтверждение опасных действий → enigo → отчёт/скриншот.
class VoiceScreenAgent {
  VoiceScreenAgent({
    this.config = const VoiceAgentConfig(),
    required AudioRecorderAdapter recorder,
    required SpeechToTextAdapter stt,
    required TtsAdapter tts,
    required ScreenCaptureAdapter capture,
    required UiaTreeAdapter uia,
    required WindowInfoProvider windowInfo,
    required InputExecutor input,
    required SystemCommandExecutor systemCommands,
    ScreenVlmAdapter? remoteVlm,
    ScreenVlmAdapter? localVlm,
    ScreenPrivacyGate? privacyGate,
    KillSwitchDetector? killSwitch,
    ConfirmationHandler? confirmationHandler,
    DangerClassifier dangerClassifier = const DangerClassifier(),
    WakeWordDetector? wakeWordDetector,
    RemoteControlAdapter? remoteControl,
    DateTime Function()? clock,
  }) : _recorder = recorder,
       _stt = stt,
       _tts = tts,
       _capture = capture,
       _uia = uia,
       _windowInfo = windowInfo,
       _input = input,
       _systemCommands = systemCommands,
       _remoteVlm = remoteVlm,
       _localVlm = localVlm,
       _privacyGate = privacyGate ?? ScreenPrivacyGate(),
       _killSwitch = killSwitch ?? KillSwitchDetector(),
       _ownsKillSwitch = killSwitch == null,
       _confirmationHandler =
           confirmationHandler ?? const DenyAllConfirmationHandler(),
       _dangerClassifier = dangerClassifier,
       _wakeWordDetector = wakeWordDetector,
       _remoteControl = remoteControl,
       _clock = clock ?? DateTime.now {
    _killSwitch.addListener(_onKillSwitch);
  }

  final VoiceAgentConfig config;
  final AudioRecorderAdapter _recorder;
  final SpeechToTextAdapter _stt;
  final TtsAdapter _tts;
  final ScreenCaptureAdapter _capture;
  final UiaTreeAdapter _uia;
  final WindowInfoProvider _windowInfo;
  final InputExecutor _input;
  final SystemCommandExecutor _systemCommands;
  final ScreenVlmAdapter? _remoteVlm;
  final ScreenVlmAdapter? _localVlm;
  final ScreenPrivacyGate _privacyGate;
  final KillSwitchDetector _killSwitch;
  final bool _ownsKillSwitch;
  final ConfirmationHandler _confirmationHandler;
  final DangerClassifier _dangerClassifier;
  final WakeWordDetector? _wakeWordDetector;
  RemoteControlAdapter? _remoteControl;
  final DateTime Function() _clock;

  final StreamController<VoiceAgentState> _stateController =
      StreamController<VoiceAgentState>.broadcast();
  final StreamController<AgentReport> _reportController =
      StreamController<AgentReport>.broadcast();
  final List<VoiceCommandRecord> _history = <VoiceCommandRecord>[];
  StreamSubscription<String>? _wakeSubscription;
  Timer? _pttTimer;
  Completer<void>? _cancelCompleter;

  VoiceAgentState _state = VoiceAgentState.idle;
  bool _activePtt = false;
  bool _commandRunning = false;
  bool _killSwitchTriggered = false;
  int _cancelEpoch = 0;
  DateTime? _pttStartedAt;
  PttOrigin? _pttOrigin;
  bool _disposed = false;

  VoiceAgentState get state => _state;
  Stream<VoiceAgentState> get stateStream => _stateController.stream;
  Stream<AgentReport> get reportStream => _reportController.stream;
  List<VoiceCommandRecord> get history =>
      List<VoiceCommandRecord>.unmodifiable(_history);
  ScreenPrivacyGate get privacyGate => _privacyGate;
  KillSwitchDetector get killSwitch => _killSwitch;
  bool get isPushToTalkActive => _activePtt;
  bool get isCommandRunning => _commandRunning;
  RemoteControlAdapter? get remoteControl => _remoteControl;

  void bindRemoteControl(RemoteControlAdapter adapter) {
    _remoteControl = adapter;
  }

  Future<RemoteControlResult> handleRemoteEnvelope(
    RemoteControlEnvelope envelope,
  ) async {
    final adapter = _remoteControl;
    if (adapter == null) {
      return const RemoteControlResult(
        ok: false,
        status: 'rejected:not_configured',
        error: 'Удалённое управление не подключено',
      );
    }
    return adapter.handleEnvelope(envelope);
  }

  // -------------------------------------------------------------------------
  // Push-to-Talk state machine
  // -------------------------------------------------------------------------

  Future<bool> startPushToTalk({
    PttOrigin origin = PttOrigin.desktopHotkey,
  }) async {
    if (_disposed ||
        _activePtt ||
        _commandRunning ||
        _state == VoiceAgentState.recognizing ||
        _state == VoiceAgentState.thinking ||
        _state == VoiceAgentState.speaking) {
      return false;
    }
    _killSwitchTriggered = false;
    try {
      await _recorder.start();
    } catch (error) {
      _setState(VoiceAgentState.error);
      return false;
    }
    if (_disposed) {
      await _recorder.cancel();
      return false;
    }
    _activePtt = true;
    _pttOrigin = origin;
    _pttStartedAt = _clock();
    _setState(VoiceAgentState.listening);
    _pttTimer?.cancel();
    _pttTimer = Timer(config.pttMaxDuration, () {
      unawaited(stopPushToTalk());
    });
    return true;
  }

  Future<AgentReport?> stopPushToTalk() async {
    if (!_activePtt) {
      return null;
    }
    _activePtt = false;
    _pttTimer?.cancel();
    _pttTimer = null;
    final startedAt = _pttStartedAt ?? _clock();
    final origin = _pttOrigin ?? PttOrigin.desktopHotkey;
    _pttStartedAt = null;
    _pttOrigin = null;
    if (_commandRunning || _disposed) {
      _setState(VoiceAgentState.idle);
      return null;
    }
    _commandRunning = true;
    _killSwitchTriggered = false;
    final epoch = ++_cancelEpoch;
    _beginCommandCancellation();
    final commandId = _randomHexId(8);
    _setState(VoiceAgentState.recognizing);
    final duration = _clock().difference(startedAt);
    try {
      Uint8List audio;
      try {
        audio = await _recorder.stop();
      } catch (error) {
        return _finalizeCommand(
          command: '',
          commandId: commandId,
          origin: origin,
          startedAt: startedAt,
          success: false,
          state: VoiceAgentState.error,
          message: 'Ошибка записи: $error',
          error: 'Ошибка записи: $error',
          recordHistory: false,
        );
      }
      _ensureNotCancelled(epoch);
      if (audio.isEmpty || duration < config.minPttDuration) {
        return _finalizeCommand(
          command: '',
          commandId: commandId,
          origin: origin,
          startedAt: startedAt,
          success: false,
          state: VoiceAgentState.error,
          message: 'Слишком короткая запись',
          error: 'Слишком короткая запись',
          recordHistory: false,
        );
      }
      SttResult sttResult;
      try {
        sttResult = await _raceCancel(
          _stt
              .transcribe(
                SttRequest(audioBytes: audio, timeout: config.sttTimeout),
              )
              .timeout(
                config.sttTimeout,
                onTimeout: () => throw const SttTimeoutException(
                  'Тайм-аут распознавания речи',
                ),
              ),
          epoch,
        );
      } on SttCancelledException {
        _ensureNotCancelled(epoch);
        throw const VoiceAgentException('Распознавание отменено');
      } on SttTimeoutException catch (error) {
        throw VoiceAgentException(error.message);
      } on SttException catch (error) {
        throw VoiceAgentException(error.message);
      }
      _ensureNotCancelled(epoch);
      final transcript = sttResult.text.trim();
      if (transcript.isEmpty) {
        return _finalizeCommand(
          command: '',
          commandId: commandId,
          origin: origin,
          startedAt: startedAt,
          success: false,
          state: VoiceAgentState.error,
          message: 'Речь не распознана',
          error: 'Речь не распознана',
          recordHistory: false,
        );
      }
      return await _executeCommand(
        rawCommand: transcript,
        origin: origin,
        epoch: epoch,
        startedAt: startedAt,
        commandId: commandId,
      );
    } on _AgentCancelledException catch (cancelled) {
      final kill = cancelled.killSwitch;
      return _finalizeCommand(
        command: '',
        commandId: commandId,
        origin: origin,
        startedAt: startedAt,
        success: false,
        state: VoiceAgentState.idle,
        message: kill ? 'Остановлено Kill-Switch' : 'Отменено',
        killSwitchTriggered: kill,
        error: kill ? 'Kill-Switch' : 'Отменено',
        recordHistory: false,
      );
    } on VoiceAgentException catch (error) {
      return _finalizeCommand(
        command: '',
        commandId: commandId,
        origin: origin,
        startedAt: startedAt,
        success: false,
        state: VoiceAgentState.error,
        message: error.message,
        error: error.message,
        recordHistory: false,
      );
    } catch (error) {
      return _finalizeCommand(
        command: '',
        commandId: commandId,
        origin: origin,
        startedAt: startedAt,
        success: false,
        state: VoiceAgentState.error,
        message: 'Ошибка распознавания: $error',
        error: 'Ошибка распознавания: $error',
        recordHistory: false,
      );
    } finally {
      _commandRunning = false;
      _endCommandCancellation();
    }
  }

  /// Прямая обработка текстовой команды (например, удалённая команда или
  /// результат STT из внешнего контура).
  Future<AgentReport> handleUtterance(
    String transcript, {
    PttOrigin origin = PttOrigin.desktopHotkey,
  }) async {
    if (_disposed) {
      return _finalizeCommand(
        command: transcript,
        commandId: _randomHexId(8),
        origin: origin,
        startedAt: _clock(),
        success: false,
        state: VoiceAgentState.error,
        message: 'Агент остановлен',
        error: 'Агент остановлен',
        recordHistory: false,
      );
    }
    if (_commandRunning || _activePtt) {
      return _finalizeCommand(
        command: transcript,
        commandId: _randomHexId(8),
        origin: origin,
        startedAt: _clock(),
        success: false,
        state: _state,
        message: 'Агент занят',
        error: 'Агент занят',
        recordHistory: false,
      );
    }
    _commandRunning = true;
    _killSwitchTriggered = false;
    final epoch = ++_cancelEpoch;
    _beginCommandCancellation();
    final commandId = _randomHexId(8);
    final startedAt = _clock();
    _setState(VoiceAgentState.thinking);
    try {
      return await _executeCommand(
        rawCommand: transcript,
        origin: origin,
        epoch: epoch,
        startedAt: startedAt,
        commandId: commandId,
      );
    } on _AgentCancelledException catch (cancelled) {
      final kill = cancelled.killSwitch;
      return _finalizeCommand(
        command: transcript,
        commandId: commandId,
        origin: origin,
        startedAt: startedAt,
        success: false,
        state: VoiceAgentState.idle,
        message: kill ? 'Остановлено Kill-Switch' : 'Отменено',
        killSwitchTriggered: kill,
        error: kill ? 'Kill-Switch' : 'Отменено',
      );
    } catch (error) {
      return _finalizeCommand(
        command: transcript,
        commandId: commandId,
        origin: origin,
        startedAt: startedAt,
        success: false,
        state: VoiceAgentState.error,
        message: 'Ошибка выполнения: $error',
        error: '$error',
      );
    } finally {
      _commandRunning = false;
      _endCommandCancellation();
    }
  }

  Future<AgentReport> _executeCommand({
    required String rawCommand,
    required PttOrigin origin,
    required int epoch,
    required DateTime startedAt,
    required String commandId,
  }) async {
    final command = rawCommand.trim();
    final steps = <AgentStepRecord>[];
    _setState(VoiceAgentState.thinking);
    try {
      if (command.isEmpty) {
        throw const VoiceAgentException('Пустая команда');
      }
      if (command.length > config.maxCommandLength) {
        throw const VoiceAgentException('Команда слишком длинная');
      }
      final danger = _dangerClassifier.classifyCommand(command);
      if (danger.isDangerous) {
        _ensureNotCancelled(epoch);
        final request = ConfirmationRequest(
          id: _randomHexId(8),
          command: command,
          assessment: danger,
          createdAt: _clock(),
          timeout: config.confirmationTimeout,
          planSummary: danger.summary,
        );
        ConfirmationDecision decision;
        try {
          decision = await _raceCancel(
            _confirmationHandler
                .confirm(request)
                .timeout(
                  config.confirmationTimeout,
                  onTimeout: () => const ConfirmationDecision.denied(
                    reason: 'Тайм-аут подтверждения',
                    timedOut: true,
                  ),
                ),
            epoch,
          );
        } on _AgentCancelledException {
          rethrow;
        } catch (error) {
          decision = ConfirmationDecision.denied(
            reason: 'Ошибка подтверждения: $error',
          );
        }
        _ensureNotCancelled(epoch);
        if (!decision.approved) {
          final message = decision.timedOut
              ? 'Опасное действие отклонено по тайм-ауту'
              : 'Опасное действие отклонено: ${decision.reason}';
          _setState(VoiceAgentState.speaking);
          await _speakSafe('Действие отменено');
          _ensureNotCancelled(epoch);
          return _finalizeCommand(
            command: command,
            commandId: commandId,
            origin: origin,
            startedAt: startedAt,
            success: false,
            state: VoiceAgentState.idle,
            message: message,
            actions: steps,
            confirmationDenied: true,
            error: message,
          );
        }
      }

      final outcome = await _planCommand(command, epoch);
      _ensureNotCancelled(epoch);
      var failed = false;
      String? failureMessage;
      for (final action in outcome.plan.actions) {
        _ensureNotCancelled(epoch);
        if (action.type == AgentActionType.finish) {
          break;
        }
        final stepWatch = Stopwatch()..start();
        try {
          await _executeAction(action, epoch);
          stepWatch.stop();
          steps.add(
            AgentStepRecord(
              action: action,
              success: true,
              message: 'OK',
              elapsedMs: stepWatch.elapsedMilliseconds,
            ),
          );
        } on _AgentCancelledException {
          rethrow;
        } catch (error) {
          stepWatch.stop();
          steps.add(
            AgentStepRecord(
              action: action,
              success: false,
              message: '$error',
              elapsedMs: stepWatch.elapsedMilliseconds,
            ),
          );
          failed = true;
          failureMessage =
              'Ошибка действия ${action.type.name}: ${error is VoiceAgentException ? error.message : error}';
          break;
        }
        _ensureNotCancelled(epoch);
        if (config.actionStepDelay > Duration.zero &&
            action != outcome.plan.actions.last) {
          await Future<void>.delayed(config.actionStepDelay);
          _ensureNotCancelled(epoch);
        }
      }
      if (failed) {
        throw VoiceAgentException(
          failureMessage ?? 'Не удалось выполнить действие',
        );
      }
      final screenshotBase64 = _encodeScreenshot(outcome.safeFrame);
      _setState(VoiceAgentState.speaking);
      final summary = outcome.plan.summary.trim().isNotEmpty
          ? outcome.plan.summary.trim()
          : 'Готово';
      await _speakSafe(summary);
      _ensureNotCancelled(epoch);
      return _finalizeCommand(
        command: command,
        commandId: commandId,
        origin: origin,
        startedAt: startedAt,
        success: true,
        state: VoiceAgentState.idle,
        message: summary,
        actions: steps,
        usedLocalVlm: outcome.usedLocalModel,
        vlmModel: outcome.plan.model,
        planSummary: summary,
        screenshotBase64: screenshotBase64,
      );
    } on _AgentCancelledException catch (cancelled) {
      final kill = cancelled.killSwitch;
      final message = kill ? 'Остановлено Kill-Switch' : 'Отменено';
      return _finalizeCommand(
        command: command,
        commandId: commandId,
        origin: origin,
        startedAt: startedAt,
        success: false,
        state: VoiceAgentState.idle,
        message: message,
        actions: steps,
        killSwitchTriggered: kill,
        error: message,
      );
    } on VoiceAgentException catch (error) {
      return _finalizeCommand(
        command: command,
        commandId: commandId,
        origin: origin,
        startedAt: startedAt,
        success: false,
        state: VoiceAgentState.error,
        message: error.message,
        actions: steps,
        error: error.message,
      );
    } on TimeoutException {
      const message = 'Тайм-аут выполнения команды';
      return _finalizeCommand(
        command: command,
        commandId: commandId,
        origin: origin,
        startedAt: startedAt,
        success: false,
        state: VoiceAgentState.error,
        message: message,
        actions: steps,
        error: message,
      );
    } catch (error) {
      final message = 'Ошибка выполнения: $error';
      return _finalizeCommand(
        command: command,
        commandId: commandId,
        origin: origin,
        startedAt: startedAt,
        success: false,
        state: VoiceAgentState.error,
        message: message,
        actions: steps,
        error: message,
      );
    }
  }

  Future<_PlanOutcome> _planCommand(String command, int epoch) async {
    _ensureNotCancelled(epoch);
    List<MonitorInfo> monitors;
    try {
      monitors = await _raceCancel(
        _capture.listMonitors().timeout(config.screenCaptureTimeout),
        epoch,
      );
    } on _AgentCancelledException {
      rethrow;
    } on TimeoutException {
      throw const VoiceAgentException('Тайм-аут получения списка мониторов');
    } catch (error) {
      throw VoiceAgentException('Захват экрана недоступен: $error');
    }
    if (monitors.isEmpty) {
      throw const VoiceAgentException('Не найдено ни одного монитора');
    }
    final monitor = monitors.firstWhere(
      (item) => item.isPrimary,
      orElse: () => monitors.first,
    );
    WindowInfo window;
    try {
      window = await _raceCancel(
        _windowInfo.foregroundWindow().timeout(const Duration(seconds: 1)),
        epoch,
      );
    } on _AgentCancelledException {
      rethrow;
    } catch (_) {
      window = const WindowInfo(processName: 'unknown', title: '');
    }
    _ensureNotCancelled(epoch);
    final hasRemote = _remoteVlm != null;
    final preferLocal = config.preferLocalVlm || _localVlm == null;
    final cloudRequested = hasRemote && !preferLocal;
    final decision = _privacyGate.evaluate(
      window,
      cloudRequested: cloudRequested,
      basePolicy: ScreenPrivacyPolicy.sanitizedCloud,
    );
    final wantLocal = preferLocal || decision.localOnly || !hasRemote;
    final ScreenVlmAdapter? initialAdapter = wantLocal ? _localVlm : _remoteVlm;
    if (initialAdapter == null) {
      if (decision.localOnly) {
        throw const VoiceAgentException(
          'Окно требует локальной обработки: облачный VLM запрещён, локальный VLM недоступен',
        );
      }
      throw const VoiceAgentException('VLM не настроен');
    }
    var adapter = initialAdapter;
    if (!adapter.isLocal && !decision.cloudAllowed) {
      throw const VoiceAgentException(
        'Облачная обработка экрана запрещена Privacy Gate',
      );
    }
    CapturedFrame frame;
    try {
      frame = await _raceCancel(
        _capture.capture(monitor).timeout(config.screenCaptureTimeout),
        epoch,
      );
    } on _AgentCancelledException {
      rethrow;
    } on TimeoutException {
      throw const VoiceAgentException('Тайм-аут захвата экрана');
    } catch (error) {
      throw VoiceAgentException('Не удалось захватить экран: $error');
    }
    final safeFrame = decision.blackoutRequired || decision.maskContent
        ? _privacyGate.redactFrame(frame, decision)
        : frame;
    _ensureNotCancelled(epoch);
    List<UiNode> nodes;
    try {
      nodes = await _raceCancel(
        _uia
            .fetchTree(windowTitle: window.title, maxDepth: 6, maxNodes: 200)
            .timeout(const Duration(seconds: 2)),
        epoch,
      );
    } on _AgentCancelledException {
      rethrow;
    } catch (_) {
      nodes = const <UiNode>[];
    }
    _ensureNotCancelled(epoch);
    final marks = const SetOfMarkBuilder().build(
      frame: safeFrame,
      nodes: nodes,
      gridRows: config.setOfMarkRows,
      gridCols: config.setOfMarkCols,
    );
    final prompt = marks.toPrompt(command: command, visibleNodes: nodes);
    final request = VlmRequest(
      prompt: prompt,
      frame: safeFrame,
      marks: marks,
      cloudAllowed: decision.cloudAllowed,
      localOnly: wantLocal || decision.localOnly,
      timeout: config.vlmTimeout,
    );
    VlmResponse response;
    try {
      response = await _raceCancel(
        adapter.analyze(request).timeout(config.vlmTimeout),
        epoch,
      );
    } on _AgentCancelledException {
      rethrow;
    } on VlmPrivacyBlockedException catch (error) {
      throw VoiceAgentException(error.message);
    } catch (error) {
      final fallbackLocal = _localVlm;
      if (!adapter.isLocal && fallbackLocal != null && decision.cloudAllowed) {
        adapter = fallbackLocal;
        try {
          response = await _raceCancel(
            adapter
                .analyze(
                  VlmRequest(
                    prompt: prompt,
                    frame: safeFrame,
                    marks: marks,
                    cloudAllowed: false,
                    localOnly: true,
                    timeout: config.vlmTimeout,
                  ),
                )
                .timeout(config.vlmTimeout),
            epoch,
          );
        } on _AgentCancelledException {
          rethrow;
        } catch (localError) {
          throw VoiceAgentException(
            'Облачный VLM недоступен ($error), локальный тоже: $localError',
          );
        }
      } else {
        throw VoiceAgentException('Ошибка VLM: $error');
      }
    }
    _ensureNotCancelled(epoch);
    final usedLocal = adapter.isLocal;
    if (!usedLocal && !decision.cloudAllowed) {
      throw const VoiceAgentException(
        'Облачная обработка экрана запрещена Privacy Gate',
      );
    }
    final plan = const AgentPlanParser().parse(
      rawResponse: response.text,
      marks: marks,
      nodes: nodes,
      usedLocalModel: usedLocal,
      model: response.model,
      maxActions: config.maxActionsPerPlan,
    );
    return _PlanOutcome(
      plan: plan,
      safeFrame: safeFrame,
      decision: decision,
      usedLocalModel: usedLocal,
    );
  }

  Future<void> _executeAction(AgentAction action, int epoch) async {
    _ensureNotCancelled(epoch);
    switch (action.type) {
      case AgentActionType.click:
        _requirePoint(action);
        await _input.click(action.x!, action.y!);
      case AgentActionType.doubleClick:
        _requirePoint(action);
        await _input.doubleClick(action.x!, action.y!);
      case AgentActionType.rightClick:
        _requirePoint(action);
        await _input.click(action.x!, action.y!, button: MouseButton.right);
      case AgentActionType.moveMouse:
        _requirePoint(action);
        await _input.moveMouse(action.x!, action.y!);
      case AgentActionType.typeText:
        final text = action.text ?? '';
        if (text.isEmpty) {
          throw const VoiceAgentException('Пустой текст для ввода');
        }
        await _input.typeText(text);
      case AgentActionType.pressHotkey:
        if (action.keys.isEmpty) {
          throw const VoiceAgentException('Пустая горячая клавиша');
        }
        await _input.pressHotkey(action.keys);
      case AgentActionType.scroll:
        await _input.scroll(action.scrollDx, action.scrollDy);
      case AgentActionType.launchProgram:
        await _systemCommands.launchProgram(
          action.program ?? '',
          action.arguments,
        );
      case AgentActionType.focusWindow:
        final title = action.windowTitle ?? '';
        if (title.isEmpty) {
          throw const VoiceAgentException('Не указано окно');
        }
        await _input.focusWindow(title);
      case AgentActionType.systemCommand:
        final request = SystemCommandPolicy.parse(action.systemCommand ?? '');
        await _systemCommands.execute(request);
      case AgentActionType.wait:
        final ms = action.waitMs.clamp(0, 5000);
        if (ms > 0) {
          await Future<void>.delayed(Duration(milliseconds: ms));
        }
      case AgentActionType.finish:
        break;
    }
    _ensureNotCancelled(epoch);
  }

  void _requirePoint(AgentAction action) {
    if (action.x == null || action.y == null) {
      throw const VoiceAgentException('Не заданы координаты действия');
    }
  }

  AgentReport _finalizeCommand({
    required String command,
    required String commandId,
    required PttOrigin origin,
    required DateTime startedAt,
    required bool success,
    required VoiceAgentState state,
    required String message,
    List<AgentStepRecord> actions = const <AgentStepRecord>[],
    bool killSwitchTriggered = false,
    bool confirmationDenied = false,
    bool usedLocalVlm = false,
    String? vlmModel,
    String? planSummary,
    String? screenshotBase64,
    String? error,
    bool recordHistory = true,
  }) {
    final redacted = redactVoiceText(command);
    if (recordHistory) {
      _history.insert(
        0,
        VoiceCommandRecord(
          id: commandId,
          redactedText: redacted,
          origin: origin,
          at: _clock(),
          dangerous: _dangerClassifier.classifyCommand(command).isDangerous,
          success: success,
        ),
      );
      if (_history.length > config.historyLimit) {
        _history.removeRange(config.historyLimit, _history.length);
      }
    }
    _setState(state);
    final report = AgentReport(
      commandId: commandId,
      command: redacted,
      success: success,
      state: state,
      message: message,
      startedAt: startedAt,
      finishedAt: _clock(),
      actions: List<AgentStepRecord>.unmodifiable(actions),
      killSwitchTriggered: killSwitchTriggered,
      confirmationDenied: confirmationDenied,
      usedLocalVlm: usedLocalVlm,
      vlmModel: vlmModel,
      planSummary: planSummary,
      screenshotBase64: screenshotBase64,
      error: error,
    );
    if (!_reportController.isClosed) {
      _reportController.add(report);
    }
    return report;
  }

  Future<TtsResult?> _speakSafe(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    try {
      final future = _tts
          .speak(
            trimmed,
            options: TtsOptions(
              maxChars: config.ttsMaxChars,
              timeout: config.ttsTimeout,
            ),
          )
          .timeout(config.ttsTimeout + const Duration(milliseconds: 250));
      final cancel = _cancelCompleter;
      if (cancel == null) {
        return await future;
      }
      return await Future.any<TtsResult?>([
        future,
        cancel.future.then<TtsResult?>((_) => null),
      ]);
    } catch (_) {
      return null;
    }
  }

  String? _encodeScreenshot(CapturedFrame frame) {
    if (frame.imageBytes.isEmpty || frame.imageBytes.length > 2 * 1024 * 1024) {
      return null;
    }
    return base64Encode(frame.imageBytes);
  }

  // -------------------------------------------------------------------------
  // Kill-Switch, отмена, wake word
  // -------------------------------------------------------------------------

  void _onKillSwitch(KillSwitchEvent event) {
    if (_disposed) {
      return;
    }
    _cancelEpoch++;
    _killSwitchTriggered = true;
    _activePtt = false;
    _pttTimer?.cancel();
    _pttTimer = null;
    _signalCancellation();
    unawaited(_stopAllHardware());
    if (!_commandRunning) {
      _setState(VoiceAgentState.idle);
    }
  }

  void _beginCommandCancellation() {
    final previous = _cancelCompleter;
    if (previous != null && !previous.isCompleted) {
      previous.complete();
    }
    _cancelCompleter = Completer<void>();
  }

  void _endCommandCancellation() {
    final completer = _cancelCompleter;
    _cancelCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }

  void _signalCancellation() {
    final completer = _cancelCompleter;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }

  Future<T> _raceCancel<T>(Future<T> future, int epoch) {
    if (_disposed || epoch != _cancelEpoch) {
      return Future<T>.error(_AgentCancelledException(_killSwitchTriggered));
    }
    final completer = _cancelCompleter;
    if (completer == null) {
      return future;
    }
    final cancelFuture = completer.future.then<T>(
      (_) => throw _AgentCancelledException(_killSwitchTriggered),
    );
    return Future.any<T>(<Future<T>>[future, cancelFuture]);
  }

  Future<void> _stopAllHardware() async {
    try {
      await _input.emergencyStop();
    } catch (_) {
      // Аварийный останов не должен падать.
    }
    try {
      await _recorder.cancel();
    } catch (_) {
      // Рекордер мог быть не запущен.
    }
    try {
      await _stt.cancel();
    } catch (_) {
      // STT мог быть не запущен.
    }
    try {
      await _tts.stop();
    } catch (_) {
      // TTS мог быть не запущен.
    }
  }

  void _ensureNotCancelled(int epoch) {
    if (_disposed || epoch != _cancelEpoch) {
      throw _AgentCancelledException(_killSwitchTriggered);
    }
  }

  /// Обычная отмена текущего сценария (без флага Kill-Switch).
  Future<void> cancel() async {
    _cancelEpoch++;
    _killSwitchTriggered = false;
    _activePtt = false;
    _pttTimer?.cancel();
    _pttTimer = null;
    _signalCancellation();
    await _stopAllHardware();
    if (!_commandRunning) {
      _setState(VoiceAgentState.idle);
    }
  }

  Future<void> startWakeWord() async {
    final detector = _wakeWordDetector;
    if (detector == null) {
      throw const VoiceAgentException('Детектор wake word не настроен');
    }
    await detector.start();
    await _wakeSubscription?.cancel();
    _wakeSubscription = detector.detections.listen((word) {
      _onWakeWord(word);
    });
  }

  Future<void> stopWakeWord() async {
    await _wakeSubscription?.cancel();
    _wakeSubscription = null;
    await _wakeWordDetector?.stop();
  }

  void _onWakeWord(String word) {
    if (_disposed ||
        _activePtt ||
        _commandRunning ||
        _state != VoiceAgentState.idle) {
      return;
    }
    unawaited(startPushToTalk(origin: PttOrigin.wakeWord));
  }

  void _setState(VoiceAgentState next) {
    if (_state == next) {
      return;
    }
    _state = next;
    if (!_stateController.isClosed) {
      _stateController.add(next);
    }
  }

  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _cancelEpoch++;
    _pttTimer?.cancel();
    _pttTimer = null;
    _endCommandCancellation();
    _killSwitch.removeListener(_onKillSwitch);
    await _wakeSubscription?.cancel();
    _wakeSubscription = null;
    try {
      await _wakeWordDetector?.stop();
    } catch (_) {
      // Детектор мог быть не запущен.
    }
    try {
      await _recorder.cancel();
    } catch (_) {
      // Рекордер мог быть не запущен.
    }
    try {
      await _stt.cancel();
    } catch (_) {
      // STT мог быть не запущен.
    }
    try {
      await _tts.stop();
    } catch (_) {
      // TTS мог быть не запущен.
    }
    try {
      await _input.dispose();
    } catch (_) {
      // Исполнитель мог быть недоступен.
    }
    if (_ownsKillSwitch) {
      await _killSwitch.dispose();
    }
    if (!_stateController.isClosed) {
      await _stateController.close();
    }
    if (!_reportController.isClosed) {
      await _reportController.close();
    }
  }
}

// ---------------------------------------------------------------------------
// Вспомогательные функции
// ---------------------------------------------------------------------------

String _randomHexId(int bytes) {
  final random = math.Random.secure();
  final buffer = StringBuffer();
  for (var i = 0; i < bytes; i++) {
    buffer.write(random.nextInt(256).toRadixString(16).padLeft(2, '0'));
  }
  return buffer.toString();
}

String _truncateText(String text, int maxChars) {
  final normalized = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (normalized.isEmpty) {
    return '';
  }
  final limit = maxChars < 1 ? 1 : maxChars;
  if (normalized.length <= limit) {
    return normalized;
  }
  return '${normalized.substring(0, limit - 1)}…';
}

Map<String, dynamic>? _asMap(dynamic value) {
  if (value is Map) {
    return Map<String, dynamic>.from(value);
  }
  return null;
}

int? _asIntValue(dynamic value) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  if (value is String) {
    return int.tryParse(value.trim());
  }
  return null;
}

double _asDoubleValue(dynamic value, double fallback) {
  if (value is num) {
    return value.toDouble();
  }
  if (value is String) {
    return double.tryParse(value.trim()) ?? fallback;
  }
  return fallback;
}

double _doubleOrZero(dynamic value) => _doubleOrNull(value) ?? 0;

double? _doubleOrNull(dynamic value) {
  if (value is num) {
    return value.toDouble();
  }
  if (value is String) {
    return double.tryParse(value.trim());
  }
  return null;
}

int _intOrZero(dynamic value) {
  if (value is num) {
    return value.toInt();
  }
  if (value is String) {
    return int.tryParse(value.trim()) ?? 0;
  }
  return 0;
}

String? _optionalString(dynamic value) {
  if (value == null) {
    return null;
  }
  final text = '$value'.trim();
  return text.isEmpty ? null : text;
}

String _extractOpenAiText(dynamic decoded) {
  if (decoded is! Map) {
    return '';
  }
  final choices = decoded['choices'];
  if (choices is! List || choices.isEmpty) {
    return '';
  }
  final first = choices.first;
  if (first is! Map) {
    return '';
  }
  final message = first['message'];
  if (message is! Map) {
    return '';
  }
  final content = message['content'];
  if (content is String) {
    return content.trim();
  }
  if (content is List) {
    final buffer = StringBuffer();
    for (final part in content) {
      if (part is Map && part['text'] is String) {
        buffer.write(part['text']);
      }
    }
    return buffer.toString().trim();
  }
  return '';
}

Uint8List _encodeRgbaToPng(CapturedFrame frame) {
  final expected = frame.width * frame.height * 4;
  if (frame.width <= 0 ||
      frame.height <= 0 ||
      frame.imageBytes.length < expected) {
    throw const VlmException('Некорректный RGBA-кадр для кодирования');
  }
  final rgba = Uint8List.fromList(frame.imageBytes.sublist(0, expected));
  final image = img.Image.fromBytes(
    width: frame.width,
    height: frame.height,
    bytes: rgba.buffer,
    bytesOffset: rgba.offsetInBytes,
    numChannels: 4,
  );
  return img.encodePng(image);
}
