/// Meeting & Call Scribe: 2-канальная запись встреч, расшифровка и протокол.
///
/// Каналы: «Я» (микрофон) и «Собеседники» (WASAPI Loopback / системный звук).
/// Расшифровка — локальный whisper-rs/sherpa-rs или облачный OpenAI-совместимый
/// Whisper (Groq whisper-large-v3-turbo / Gemini-совместимый шлюз). Протокол
/// (тезисы/задачи/сроки/участники) строится детерминированным парсером, при
/// наличии — уточняется AI-энхансером. Экспорт — в DocRadar (инъектируемый).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io' show Directory, File, Platform, Process, ProcessException;
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import 'pro_common.dart';

class ScribeException implements Exception {
  const ScribeException(this.message);

  final String message;

  @override
  String toString() => 'ScribeException: $message';
}

// ---------------------------------------------------------------------------
// Аудио: WASAPI Loopback / cpal (2 канала)
// ---------------------------------------------------------------------------

/// Канал записи встречи.
enum ScribeChannel {
  me('me', 'Я'),
  others('others', 'Собеседники');

  const ScribeChannel(this.wireName, this.speakerLabel);

  final String wireName;
  final String speakerLabel;

  static ScribeChannel? tryParse(String raw) {
    final value = raw.trim().toLowerCase();
    for (final channel in ScribeChannel.values) {
      if (channel.wireName == value ||
          channel.speakerLabel.toLowerCase() == value) {
        return channel;
      }
    }
    return null;
  }
}

/// Чанк PCM16 (16 кГц, моно) с каналом и меткой времени.
class AudioChunk {
  const AudioChunk({
    required this.channel,
    required this.pcm16,
    required this.timestamp,
    this.sampleRate = 16000,
  });

  final ScribeChannel channel;
  final Uint8List pcm16;
  final DateTime timestamp;
  final int sampleRate;

  Duration get duration {
    if (sampleRate <= 0) {
      return Duration.zero;
    }
    final samples = pcm16.length ~/ 2;
    return Duration(microseconds: samples * 1000000 ~/ sampleRate);
  }
}

/// Контракт захвата звука: WASAPI Loopback (Windows) / cpal / fake.
abstract class WasapiLoopbackAdapter {
  bool get isSupported;

  Stream<AudioChunk> get chunks;

  Future<void> start();

  Future<void> stop();
}

/// Нативный адаптер через MethodChannel + EventChannel.
class WasapiLoopbackMethodChannelAdapter implements WasapiLoopbackAdapter {
  WasapiLoopbackMethodChannelAdapter({
    MethodChannel? methodChannel,
    EventChannel? eventChannel,
    Stream<dynamic>? eventStream,
    this.sampleRate = 16000,
    bool? isSupportedOverride,
  }) : _methodChannel =
           methodChannel ?? const MethodChannel('lan_sync/wasapi_loopback'),
       _eventChannel =
           eventChannel ??
           const EventChannel('lan_sync/wasapi_loopback/chunks'),
       _eventStream = eventStream,
       _isSupportedOverride = isSupportedOverride;

  final MethodChannel _methodChannel;
  final EventChannel _eventChannel;
  final Stream<dynamic>? _eventStream;
  final bool? _isSupportedOverride;
  final int sampleRate;
  final StreamController<AudioChunk> _controller =
      StreamController<AudioChunk>.broadcast();
  StreamSubscription<dynamic>? _subscription;
  bool _running = false;

  @override
  bool get isSupported => _isSupportedOverride ?? Platform.isWindows;

  @override
  Stream<AudioChunk> get chunks => _controller.stream;

  @override
  Future<void> start() async {
    if (_running) {
      return;
    }
    try {
      await _methodChannel.invokeMethod<void>('startCapture', <String, dynamic>{
        'sampleRate': sampleRate,
        'channels': <String>['mic', 'loopback'],
      });
    } on MissingPluginException {
      throw const ScribeException(
        'Захват WASAPI Loopback/микрофона недоступен на платформе',
      );
    } on PlatformException catch (error) {
      throw ScribeException(
        'Не удалось запустить захват звука: ${error.message ?? error.code}',
      );
    }
    await _subscription?.cancel();
    final stream = _eventStream ?? _eventChannel.receiveBroadcastStream();
    _subscription = stream.listen(
      (event) {
        final chunk = _parseChunk(event);
        if (chunk != null && !_controller.isClosed) {
          _controller.add(chunk);
        }
      },
      onError: (_) {
        // Ошибки потока не должны завершать сервис.
      },
    );
    _running = true;
  }

  AudioChunk? _parseChunk(dynamic event) {
    if (event is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(event);
    final channel = ScribeChannel.tryParse('${map['channel'] ?? ''}');
    final rawBytes = map['pcm16'] ?? map['bytes'];
    if (channel == null || rawBytes is! Uint8List || rawBytes.isEmpty) {
      return null;
    }
    final timestampMs = (map['timestampMs'] as num?)?.toInt();
    return AudioChunk(
      channel: channel,
      pcm16: rawBytes,
      timestamp: timestampMs != null && timestampMs > 0
          ? DateTime.fromMillisecondsSinceEpoch(timestampMs, isUtc: true)
          : DateTime.now().toUtc(),
      sampleRate: (map['sampleRate'] as num?)?.toInt() ?? sampleRate,
    );
  }

  @override
  Future<void> stop() async {
    _running = false;
    await _subscription?.cancel();
    _subscription = null;
    try {
      await _methodChannel.invokeMethod<void>('stopCapture');
    } catch (_) {
      // Канал мог быть уже закрыт.
    }
  }

  Future<void> dispose() async {
    await stop();
    if (!_controller.isClosed) {
      await _controller.close();
    }
  }
}

// ---------------------------------------------------------------------------
// STT
// ---------------------------------------------------------------------------

class ScribeAudioSegment {
  const ScribeAudioSegment({
    required this.channel,
    required this.pcm16,
    required this.startedAt,
    required this.endedAt,
    this.sampleRate = 16000,
  });

  final ScribeChannel channel;
  final Uint8List pcm16;
  final DateTime startedAt;
  final DateTime endedAt;
  final int sampleRate;
}

abstract class ScribeSttAdapter {
  String get engineId;

  Future<String> transcribe(ScribeAudioSegment segment);
}

/// Локальный whisper-rs/sherpa-rs через бинарник (без shell).
class ProcessScribeSttAdapter implements ScribeSttAdapter {
  ProcessScribeSttAdapter({
    required this.executablePath,
    required this.modelPath,
    this.engineName = 'whisper-rs',
    this.timeout = const Duration(seconds: 20),
    this.language = 'ru',
  });

  final String executablePath;
  final String modelPath;
  final String engineName;
  final Duration timeout;
  final String language;

  Process? _process;

  @override
  String get engineId => engineName;

  @override
  Future<String> transcribe(ScribeAudioSegment segment) async {
    if (segment.pcm16.isEmpty) {
      return '';
    }
    final tempDir = await Directory.systemTemp.createTemp('lan_sync_scribe_');
    final wavPath = '${tempDir.path}${Platform.pathSeparator}segment.wav';
    try {
      final wav = encodePcm16Wav(segment.pcm16, sampleRate: segment.sampleRate);
      await File(wavPath).writeAsBytes(wav, flush: true);
      final process = await Process.start(executablePath, <String>[
        '--model',
        modelPath,
        '--file',
        wavPath,
        '--language',
        language,
        '--output-txt',
      ]);
      _process = process;
      final stdoutFuture = process.stdout.transform(utf8.decoder).join();
      final stderrFuture = process.stderr.transform(utf8.decoder).join();
      int exitCode;
      try {
        exitCode = await process.exitCode.timeout(timeout);
      } on TimeoutException {
        process.kill();
        throw const ScribeException('Тайм-аут расшифровки сегмента');
      }
      final stdoutText = await stdoutFuture;
      final stderrText = await stderrFuture;
      if (exitCode != 0) {
        throw ScribeException(
          'Локальный STT завершился с кодом $exitCode: ${stderrText.trim()}',
        );
      }
      return stdoutText.trim();
    } on ScribeException {
      rethrow;
    } on ProcessException catch (error) {
      throw ScribeException(
        'Не удалось запустить локальный STT: ${error.message}',
      );
    } finally {
      _process = null;
      try {
        await tempDir.delete(recursive: true);
      } catch (_) {
        // Временный каталог уже удалён.
      }
    }
  }

  Future<void> cancel() async {
    try {
      _process?.kill();
    } catch (_) {
      // Процесс уже завершён.
    }
    _process = null;
  }
}

/// Облачный/локальный OpenAI-совместимый Whisper (Groq `whisper-large-v3-turbo`).
class OpenAiCompatibleScribeSttAdapter implements ScribeSttAdapter {
  OpenAiCompatibleScribeSttAdapter({
    required Future<String?> Function() apiKeyProvider,
    this.endpoint = 'https://api.groq.com/openai/v1/audio/transcriptions',
    this.model = 'whisper-large-v3-turbo',
    this.engineName = 'cloud-whisper',
    this.language = 'ru',
    http.Client? httpClient,
    this.timeout = const Duration(seconds: 20),
  }) : _apiKeyProvider = apiKeyProvider,
       _http = httpClient ?? http.Client();

  final Future<String?> Function() _apiKeyProvider;
  final String endpoint;
  final String model;
  final String engineName;
  final String language;
  final http.Client _http;
  final Duration timeout;

  @override
  String get engineId => engineName;

  @override
  Future<String> transcribe(ScribeAudioSegment segment) async {
    if (segment.pcm16.isEmpty) {
      return '';
    }
    final apiKey = (await _apiKeyProvider())?.trim() ?? '';
    if (apiKey.isEmpty && endpoint.startsWith('https://')) {
      throw const ScribeException('Не задан API-ключ для облачного STT');
    }
    final request = http.MultipartRequest('POST', Uri.parse(endpoint));
    if (apiKey.isNotEmpty) {
      request.headers['Authorization'] = 'Bearer $apiKey';
    }
    request.fields['model'] = model;
    request.fields['language'] = language;
    request.fields['response_format'] = 'json';
    request.files.add(
      http.MultipartFile.fromBytes(
        'file',
        encodePcm16Wav(segment.pcm16, sampleRate: segment.sampleRate),
        filename: 'segment.wav',
      ),
    );
    try {
      final response = await _http.send(request).timeout(timeout);
      final body = await response.stream.bytesToString();
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw ScribeException('Облачный STT вернул код ${response.statusCode}');
      }
      final decoded = jsonDecode(body);
      if (decoded is! Map) {
        throw const ScribeException('Некорректный ответ облачного STT');
      }
      return '${decoded['text'] ?? ''}'.trim();
    } on ScribeException {
      rethrow;
    } on TimeoutException {
      throw const ScribeException('Тайм-аут облачной расшифровки');
    }
  }
}

// ---------------------------------------------------------------------------
// Протокол встречи
// ---------------------------------------------------------------------------

class TranscriptSegment {
  const TranscriptSegment({
    required this.id,
    required this.channel,
    required this.speaker,
    required this.startedAt,
    required this.endedAt,
    required this.timecode,
    required this.text,
  });

  final String id;
  final ScribeChannel channel;
  final String speaker;
  final DateTime startedAt;
  final DateTime endedAt;
  final String timecode;
  final String text;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'channel': channel.wireName,
    'speaker': speaker,
    'startedAt': startedAt.toUtc().millisecondsSinceEpoch,
    'endedAt': endedAt.toUtc().millisecondsSinceEpoch,
    'timecode': timecode,
    'text': text,
  };

  static TranscriptSegment? tryFromJson(Map<String, dynamic> json) {
    final channel = ScribeChannel.tryParse('${json['channel'] ?? ''}');
    final text = '${json['text'] ?? ''}'.trim();
    if (channel == null) {
      return null;
    }
    final started = (json['startedAt'] as num?)?.toInt() ?? 0;
    final ended = (json['endedAt'] as num?)?.toInt() ?? started;
    return TranscriptSegment(
      id: '${json['id'] ?? ''}',
      channel: channel,
      speaker: '${json['speaker'] ?? channel.speakerLabel}',
      startedAt: DateTime.fromMillisecondsSinceEpoch(started, isUtc: true),
      endedAt: DateTime.fromMillisecondsSinceEpoch(ended, isUtc: true),
      timecode: '${json['timecode'] ?? '00:00'}',
      text: text,
    );
  }
}

class ProtocolTask {
  const ProtocolTask({required this.text, this.assignee, this.deadline});

  final String text;
  final String? assignee;
  final String? deadline;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'text': text,
    'assignee': assignee,
    'deadline': deadline,
  };

  static ProtocolTask? tryFromJson(Map<String, dynamic> json) {
    final text = '${json['text'] ?? ''}'.trim();
    if (text.isEmpty) {
      return null;
    }
    return ProtocolTask(
      text: text,
      assignee: _nullableString(json['assignee']),
      deadline: _nullableString(json['deadline']),
    );
  }
}

class MeetingProtocol {
  const MeetingProtocol({
    required this.id,
    required this.title,
    required this.createdAt,
    required this.startedAt,
    required this.endedAt,
    required this.participants,
    required this.theses,
    required this.tasks,
    required this.deadlines,
    required this.transcript,
  });

  final String id;
  final String title;
  final DateTime createdAt;
  final DateTime startedAt;
  final DateTime endedAt;
  final List<String> participants;
  final List<String> theses;
  final List<ProtocolTask> tasks;
  final List<String> deadlines;
  final List<TranscriptSegment> transcript;

  int get durationMs => endedAt.difference(startedAt).inMilliseconds;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'title': title,
    'createdAt': createdAt.toUtc().millisecondsSinceEpoch,
    'startedAt': startedAt.toUtc().millisecondsSinceEpoch,
    'endedAt': endedAt.toUtc().millisecondsSinceEpoch,
    'participants': participants,
    'theses': theses,
    'tasks': tasks.map((task) => task.toJson()).toList(growable: false),
    'deadlines': deadlines,
    'transcript': transcript
        .map((item) => item.toJson())
        .toList(growable: false),
  };

  static MeetingProtocol? tryFromJson(Map<String, dynamic> json) {
    final id = '${json['id'] ?? ''}'.trim();
    if (id.isEmpty) {
      return null;
    }
    final transcript = <TranscriptSegment>[];
    final rawTranscript = json['transcript'];
    if (rawTranscript is List) {
      for (final item in rawTranscript) {
        if (item is Map) {
          final segment = TranscriptSegment.tryFromJson(
            Map<String, dynamic>.from(item),
          );
          if (segment != null) {
            transcript.add(segment);
          }
        }
      }
    }
    final tasks = <ProtocolTask>[];
    final rawTasks = json['tasks'];
    if (rawTasks is List) {
      for (final item in rawTasks) {
        if (item is Map) {
          final task = ProtocolTask.tryFromJson(
            Map<String, dynamic>.from(item),
          );
          if (task != null) {
            tasks.add(task);
          }
        }
      }
    }
    return MeetingProtocol(
      id: id,
      title: '${json['title'] ?? ''}',
      createdAt: DateTime.fromMillisecondsSinceEpoch(
        (json['createdAt'] as num?)?.toInt() ?? 0,
        isUtc: true,
      ),
      startedAt: DateTime.fromMillisecondsSinceEpoch(
        (json['startedAt'] as num?)?.toInt() ?? 0,
        isUtc: true,
      ),
      endedAt: DateTime.fromMillisecondsSinceEpoch(
        (json['endedAt'] as num?)?.toInt() ?? 0,
        isUtc: true,
      ),
      participants: _stringList(json['participants']),
      theses: _stringList(json['theses']),
      tasks: tasks,
      deadlines: _stringList(json['deadlines']),
      transcript: transcript,
    );
  }

  /// Текст протокола для экспорта/копирования (без сырого аудио).
  String toMarkdown() {
    final buffer = StringBuffer()
      ..writeln('# $title')
      ..writeln()
      ..writeln(
        'Участники: ${participants.isEmpty ? '—' : participants.join(', ')}',
      )
      ..writeln();
    if (theses.isNotEmpty) {
      buffer.writeln('## Тезисы');
      for (final thesis in theses) {
        buffer.writeln('- $thesis');
      }
      buffer.writeln();
    }
    if (tasks.isNotEmpty) {
      buffer.writeln('## Задачи');
      for (final task in tasks) {
        final assignee = task.assignee == null ? '' : ' (${task.assignee})';
        final deadline = task.deadline == null
            ? ''
            : ' — срок: ${task.deadline}';
        buffer.writeln('- ${task.text}$assignee$deadline');
      }
      buffer.writeln();
    }
    if (deadlines.isNotEmpty) {
      buffer.writeln('## Сроки');
      for (final deadline in deadlines) {
        buffer.writeln('- $deadline');
      }
      buffer.writeln();
    }
    if (transcript.isNotEmpty) {
      buffer.writeln('## Расшифровка');
      for (final segment in transcript) {
        buffer.writeln(
          '- [${segment.timecode}] ${segment.speaker}: ${segment.text}',
        );
      }
    }
    return buffer.toString().trim();
  }
}

/// Формат таймкода `mm:ss` (или `hh:mm:ss` для встреч > 1 часа).
String formatMeetingTimecode(DateTime start, DateTime timestamp) {
  var seconds = timestamp.difference(start).inSeconds;
  if (seconds < 0) {
    seconds = 0;
  }
  final hours = seconds ~/ 3600;
  final minutes = (seconds % 3600) ~/ 60;
  final secs = seconds % 60;
  final mm = minutes.toString().padLeft(2, '0');
  final ss = secs.toString().padLeft(2, '0');
  if (hours > 0) {
    return '${hours.toString().padLeft(2, '0')}:$mm:$ss';
  }
  return '$mm:$ss';
}

abstract class ProtocolAiEnhancer {
  Future<MeetingProtocol> enhance(MeetingProtocol draft);
}

/// Детерминированный построитель протокола (0 токенов LLM).
class MeetingProtocolBuilder {
  const MeetingProtocolBuilder();

  static final RegExp _taskMarker = RegExp(
    r'(?:^|[^а-яёa-z])(?:нужно|надо|необходимо|следует|сделать|подготовить|отправить|позвонить|проверить|согласовать|написать|обсудить|решить|назначить|todo|action item)(?![а-яёa-z])|'
    r'(?:^|[^а-яёa-z])[А-ЯЁ][а-яё]+\s+(?:отправит|подготовит|сделает|проверит|позвонит|напишет|согласует|обсудит|решит|назначит)(?![а-яёa-z])',
    caseSensitive: false,
  );

  static final RegExp _thesisMarker = RegExp(
    r'обсуд|важно|главн|итог|решил|договорил|утверд|согласовал|проблем|риск|план|цел[ьи]|бюджет|запуск|релиз|отчёт|отчет',
    caseSensitive: false,
  );

  static final RegExp _assigneeLeading = RegExp(
    r'^([А-ЯЁA-Z][а-яёa-z]+)\s+(?:отправит|подготовит|сделает|проверит|позвонит|напишет|согласует|обсудит|решит|назначит)(?![а-яёa-z])',
  );

  static final RegExp _assigneeExplicit = RegExp(
    r'(?:ответственн(?:ый|ая|ого)|исполнитель|поручено)\s*[:\-—]?\s*([А-ЯЁA-Z][а-яёa-z]+)',
    caseSensitive: false,
  );

  static const String _monthName =
      r'(?:январ[яь]|феврал[яь]|март[а]?|апрел[яь]|ма[яй]|июн[яь]|июл[яь]|август[а]?|сентябр[яь]|октябр[яь]|ноябр[яь]|декабр[яь])';

  static final RegExp _deadlinePattern = RegExp(
    r'до\s+(?:конца\s+)?(?:понедельника|вторника|среды|четверга|пятницы|субботы|воскресенья|недели|месяца|дня|утра|вечера|обеда|'
            r'января|февраля|марта|апреля|мая|июня|июля|августа|сентября|октября|ноября|декабря)|'
            r'к\s+(?:понедельнику|вторнику|среде|четвергу|пятнице|субботе|воскресенью|концу\s+недели|концу\s+месяца)|'
            r'\b\d{1,2}[./]\d{1,2}(?:[./]\d{2,4})?\b|'
            r'\b\d{4}-\d{2}-\d{2}\b|'
            r'\b\d{1,2}\s+' +
        _monthName +
        r'(?![а-яё])|'
            r'(?:^|[^а-яёa-z])(?:завтра|послезавтра|сегодня|на\s+следующей\s+неделе)(?![а-яёa-z])',
    caseSensitive: false,
  );

  Future<MeetingProtocol> build({
    required String id,
    required String title,
    required DateTime createdAt,
    required DateTime startedAt,
    required DateTime endedAt,
    required List<TranscriptSegment> segments,
    ProtocolAiEnhancer? enhancer,
  }) async {
    final sorted = List<TranscriptSegment>.of(segments)
      ..sort((a, b) => a.startedAt.compareTo(b.startedAt));
    final participants = <String>[];
    for (final segment in sorted) {
      if (!participants.contains(segment.speaker)) {
        participants.add(segment.speaker);
      }
    }
    final theses = <String>[];
    final tasks = <ProtocolTask>[];
    final deadlines = <String>[];
    final seenTheses = <String>{};
    final seenTasks = <String>{};
    for (final segment in sorted) {
      final sentences = _splitSentences(segment.text);
      for (final sentence in sentences) {
        final clean = sentence.trim().replaceAll(RegExp(r'\s+'), ' ');
        if (clean.length < 4) {
          continue;
        }
        final lower = clean.toLowerCase();
        final deadline = _extractDeadline(clean);
        if (deadline != null && !deadlines.contains(deadline)) {
          deadlines.add(deadline);
        }
        final isTask = _taskMarker.hasMatch(lower);
        if (isTask) {
          final taskText = clean.replaceAll(RegExp(r'[.!?]+$'), '').trim();
          if (seenTasks.add(taskText.toLowerCase())) {
            tasks.add(
              ProtocolTask(
                text: taskText,
                assignee: _extractAssignee(taskText),
                deadline: deadline,
              ),
            );
          }
          continue;
        }
        final looksLikeThesis =
            _thesisMarker.hasMatch(lower) ||
            theses.isEmpty ||
            clean.length >= 20;
        if (looksLikeThesis && seenTheses.add(lower)) {
          theses.add(clean);
        }
      }
    }
    final protocol = MeetingProtocol(
      id: id,
      title: title,
      createdAt: createdAt,
      startedAt: startedAt,
      endedAt: endedAt,
      participants: List<String>.unmodifiable(participants),
      theses: List<String>.unmodifiable(theses.take(12)),
      tasks: List<ProtocolTask>.unmodifiable(tasks.take(30)),
      deadlines: List<String>.unmodifiable(deadlines.take(30)),
      transcript: List<TranscriptSegment>.unmodifiable(sorted),
    );
    final ai = enhancer;
    if (ai == null) {
      return protocol;
    }
    try {
      return await ai.enhance(protocol);
    } catch (_) {
      // Детерминированный протокол остаётся резервом.
      return protocol;
    }
  }

  static List<String> _splitSentences(String text) {
    final result = <String>[];
    final buffer = StringBuffer();
    void flush() {
      final value = buffer.toString().trim();
      if (value.isNotEmpty) {
        result.add(value);
      }
      buffer.clear();
    }

    bool isDigitCode(int code) => code >= 48 && code <= 57;
    for (var i = 0; i < text.length; i++) {
      final char = text[i];
      if (char == '!' || char == '?' || char == ';' || char == '\n') {
        flush();
        continue;
      }
      if (char == '.') {
        final prevDigit = i > 0 && isDigitCode(text.codeUnitAt(i - 1));
        final nextDigit =
            i + 1 < text.length && isDigitCode(text.codeUnitAt(i + 1));
        if (prevDigit && nextDigit) {
          buffer.write(char);
          continue;
        }
        flush();
        continue;
      }
      buffer.write(char);
    }
    flush();
    return result;
  }

  static String? _extractDeadline(String sentence) {
    final match = _deadlinePattern.firstMatch(sentence);
    if (match == null) {
      return null;
    }
    var value = match.group(0)!.trim().replaceAll(RegExp(r'\s+'), ' ');
    while (value.isNotEmpty &&
        !RegExp(r'[а-яёa-z0-9]', caseSensitive: false).hasMatch(value[0])) {
      value = value.substring(1).trim();
    }
    value = value.replaceAll(RegExp(r'[.,;:]+$'), '');
    return value.isEmpty ? null : value;
  }

  static String? _extractAssignee(String taskText) {
    final explicit = _assigneeExplicit.firstMatch(taskText);
    if (explicit != null) {
      return explicit.group(1);
    }
    final leading = _assigneeLeading.firstMatch(taskText);
    if (leading != null) {
      return leading.group(1);
    }
    return null;
  }
}

// ---------------------------------------------------------------------------
// Хранение и экспорт
// ---------------------------------------------------------------------------

abstract class ScribeStore {
  Future<void> save(MeetingProtocol protocol);

  Future<MeetingProtocol?> get(String id);

  Future<List<MeetingProtocol>> list();

  Future<void> delete(String id);

  Future<void> clear();
}

/// Зашифрованное хранилище протоколов и расшифровок в KV (AES-256-GCM).
class EncryptedScribeStore implements ScribeStore {
  EncryptedScribeStore({required ProKvStore kvStore, required ProCipher cipher})
    : _kv = kvStore,
      _cipher = cipher;

  static const String _idsKey = 'v2_pro_scribe_ids_v1';
  static const String _recordPrefix = 'v2_pro_scribe_record_v1_';
  static final RegExp _validId = RegExp(r'^[a-zA-Z0-9_-]{1,64}$');

  final ProKvStore _kv;
  final ProCipher _cipher;

  @override
  Future<void> save(MeetingProtocol protocol) async {
    if (!_validId.hasMatch(protocol.id)) {
      throw ArgumentError('Некорректный идентификатор встречи');
    }
    final encrypted = await _cipher.encryptString(
      jsonEncode(protocol.toJson()),
      aad: utf8.encode('scribe:${protocol.id}'),
    );
    await _kv.write('$_recordPrefix${protocol.id}', encrypted);
    final ids = await _loadIds();
    if (!ids.contains(protocol.id)) {
      ids.add(protocol.id);
      await _kv.write(_idsKey, jsonEncode(ids));
    }
  }

  @override
  Future<MeetingProtocol?> get(String id) async {
    if (!_validId.hasMatch(id)) {
      return null;
    }
    final raw = await _kv.read('$_recordPrefix$id');
    if (raw == null || raw.isEmpty) {
      return null;
    }
    try {
      final clear = await _cipher.decryptString(
        raw,
        aad: utf8.encode('scribe:$id'),
      );
      final decoded = jsonDecode(clear);
      if (decoded is! Map) {
        return null;
      }
      return MeetingProtocol.tryFromJson(Map<String, dynamic>.from(decoded));
    } catch (_) {
      return null;
    }
  }

  @override
  Future<List<MeetingProtocol>> list() async {
    final ids = await _loadIds();
    final result = <MeetingProtocol>[];
    for (final id in ids) {
      final protocol = await get(id);
      if (protocol != null) {
        result.add(protocol);
      }
    }
    result.sort((a, b) => b.startedAt.compareTo(a.startedAt));
    return result;
  }

  @override
  Future<void> delete(String id) async {
    if (!_validId.hasMatch(id)) {
      return;
    }
    await _kv.delete('$_recordPrefix$id');
    final ids = await _loadIds();
    if (ids.remove(id)) {
      await _kv.write(_idsKey, jsonEncode(ids));
    }
  }

  @override
  Future<void> clear() async {
    final ids = await _loadIds();
    for (final id in ids) {
      await _kv.delete('$_recordPrefix$id');
    }
    await _kv.delete(_idsKey);
  }

  Future<List<String>> _loadIds() async {
    final raw = await _kv.read(_idsKey);
    if (raw == null || raw.trim().isEmpty) {
      return <String>[];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        return <String>[];
      }
      return decoded.map((item) => '$item').where(_validId.hasMatch).toList();
    } catch (_) {
      return <String>[];
    }
  }
}

class ExportResult {
  const ExportResult({
    required this.ok,
    required this.target,
    this.location,
    this.error,
  });

  final bool ok;
  final String target;
  final String? location;
  final String? error;
}

abstract class ProtocolExporter {
  String get target;

  Future<ExportResult> export(MeetingProtocol protocol);
}

/// Экспорт протокола в DocRadar через нативный канал/интеграцию.
class DocRadarExporter implements ProtocolExporter {
  DocRadarExporter({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('lan_sync/docradar');

  final MethodChannel _channel;

  @override
  String get target => 'docradar';

  @override
  Future<ExportResult> export(MeetingProtocol protocol) async {
    try {
      final raw = await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'exportProtocol',
        <String, dynamic>{
          'id': protocol.id,
          'title': protocol.title,
          'markdown': protocol.toMarkdown(),
          'protocol': protocol.toJson(),
        },
      );
      final location = raw == null ? null : '${raw['location'] ?? ''}';
      return ExportResult(
        ok: true,
        target: target,
        location: location == null || location.isEmpty ? null : location,
      );
    } on MissingPluginException {
      return const ExportResult(
        ok: false,
        target: 'docradar',
        error: 'Интеграция DocRadar недоступна на платформе',
      );
    } on PlatformException catch (error) {
      return ExportResult(
        ok: false,
        target: target,
        error: 'Ошибка экспорта в DocRadar: ${error.message ?? error.code}',
      );
    }
  }
}

// ---------------------------------------------------------------------------
// Сервис
// ---------------------------------------------------------------------------

class MeetingScribeConfig {
  const MeetingScribeConfig({
    this.segmentDuration = const Duration(seconds: 5),
    this.flushInterval = const Duration(seconds: 5),
    this.maxRecordingDuration = const Duration(hours: 4),
    this.maxTranscriptChars = 100000,
    this.maxMeetings = 20,
    this.titleMaxLength = 200,
  });

  final Duration segmentDuration;
  final Duration flushInterval;
  final Duration maxRecordingDuration;
  final int maxTranscriptChars;
  final int maxMeetings;
  final int titleMaxLength;
}

class _ChannelBuffer {
  final List<AudioChunk> chunks = <AudioChunk>[];

  Duration get duration {
    var total = Duration.zero;
    for (final chunk in chunks) {
      total += chunk.duration;
    }
    return total;
  }

  void clear() => chunks.clear();
}

class _PendingSegment {
  const _PendingSegment({
    required this.channel,
    required this.pcm16,
    required this.startedAt,
    required this.endedAt,
    required this.sampleRate,
  });

  final ScribeChannel channel;
  final Uint8List pcm16;
  final DateTime startedAt;
  final DateTime endedAt;
  final int sampleRate;
}

/// Meeting & Call Scribe.
class MeetingScribeService implements ProModule {
  MeetingScribeService({
    required WasapiLoopbackAdapter audio,
    required ScribeSttAdapter stt,
    required ScribeStore store,
    ProtocolExporter? exporter,
    ProtocolAiEnhancer? aiEnhancer,
    this.config = const MeetingScribeConfig(),
    DateTime Function()? clock,
  }) : _audio = audio,
       _stt = stt,
       _store = store,
       _exporter = exporter ?? DocRadarExporter(),
       _aiEnhancer = aiEnhancer,
       _clock = clock ?? DateTime.now;

  final WasapiLoopbackAdapter _audio;
  final ScribeSttAdapter _stt;
  final ScribeStore _store;
  final ProtocolExporter _exporter;
  final ProtocolAiEnhancer? _aiEnhancer;
  final MeetingScribeConfig config;
  final DateTime Function() _clock;

  final Map<ScribeChannel, _ChannelBuffer> _buffers =
      <ScribeChannel, _ChannelBuffer>{
        ScribeChannel.me: _ChannelBuffer(),
        ScribeChannel.others: _ChannelBuffer(),
      };
  StreamSubscription<AudioChunk>? _audioSubscription;
  Timer? _flushTimer;
  Future<List<TranscriptSegment>> _flushChain =
      Future<List<TranscriptSegment>>.value(const <TranscriptSegment>[]);
  final List<TranscriptSegment> _segments = <TranscriptSegment>[];
  bool _active = false;
  bool _recording = false;
  bool _panicLocked = false;
  bool _limitReached = false;
  bool _audioSubscribed = false;
  String? _meetingId;
  String _meetingTitle = '';
  DateTime? _meetingStartedAt;
  int _savedCount = 0;

  @override
  ProModuleId get moduleId => ProModuleId.meetingScribe;

  @override
  bool get isRunning => _active;

  bool get isRecording => _recording;

  bool get isPanicLocked => _panicLocked;

  bool get limitReached => _limitReached;

  String get sttEngineId => _stt.engineId;

  int get savedMeetingsCount => _savedCount;

  @override
  Future<void> start() async {
    if (_panicLocked) {
      throw const ScribeException(
        'Meeting Scribe заблокирован Panic Lock до разблокировки',
      );
    }
    if (_active) {
      return;
    }
    try {
      await _audio.start();
    } on ScribeException {
      rethrow;
    } catch (error) {
      throw ScribeException('Не удалось запустить захват звука: $error');
    }
    if (!_audioSubscribed) {
      _audioSubscription = _audio.chunks.listen((chunk) {
        unawaited(ingestChunk(chunk));
      });
      _audioSubscribed = true;
    }
    _active = true;
  }

  @override
  Future<void> stop() async {
    if (_recording) {
      _cancelRecordingState();
    }
    await _audioSubscription?.cancel();
    _audioSubscription = null;
    _audioSubscribed = false;
    _active = false;
    try {
      await _audio.stop();
    } catch (_) {
      // Адаптер мог быть уже остановлен.
    }
  }

  /// Начинает запись встречи (звук уже захватывается через [start]).
  Future<String> startMeeting({String title = ''}) async {
    if (_panicLocked) {
      throw const ScribeException(
        'Meeting Scribe заблокирован Panic Lock до разблокировки',
      );
    }
    if (_recording) {
      throw const ScribeException('Запись встречи уже идёт');
    }
    if (!_active) {
      await start();
    }
    _recording = true;
    _limitReached = false;
    _segments.clear();
    for (final buffer in _buffers.values) {
      buffer.clear();
    }
    final now = _clock().toUtc();
    _meetingStartedAt = now;
    _meetingId =
        'mtg-${now.millisecondsSinceEpoch.toRadixString(36)}-${randomHexId(4)}';
    final trimmed = title.trim();
    _meetingTitle = trimmed.isEmpty
        ? 'Встреча ${now.toIso8601String().substring(0, 16).replaceAll('T', ' ')}'
        : (trimmed.length > config.titleMaxLength
              ? trimmed.substring(0, config.titleMaxLength)
              : trimmed);
    _flushTimer?.cancel();
    _flushTimer = Timer.periodic(config.flushInterval, (_) {
      unawaited(flushPending());
    });
    return _meetingId!;
  }

  /// Добавляет чанк звука в буфер канала. При достижении длины сегмента
  /// выполняет расшифровку накопленного фрагмента.
  Future<void> ingestChunk(AudioChunk chunk) async {
    if (!_recording || _panicLocked || _limitReached) {
      return;
    }
    if (chunk.pcm16.isEmpty) {
      return;
    }
    final startedAt = _meetingStartedAt;
    if (startedAt != null &&
        chunk.timestamp.difference(startedAt) > config.maxRecordingDuration) {
      _limitReached = true;
      return;
    }
    final buffer = _buffers[chunk.channel]!;
    buffer.chunks.add(chunk);
    if (buffer.duration >= config.segmentDuration) {
      await flushPending();
    }
  }

  /// Расшифровывает накопленные фрагменты обоих каналов (таймкоды сохраняются).
  Future<List<TranscriptSegment>> flushPending() {
    final next = _flushChain.then((_) => _flushPendingInternal());
    _flushChain = next;
    return next;
  }

  Future<List<TranscriptSegment>> _flushPendingInternal() async {
    if (!_recording || _panicLocked) {
      return const <TranscriptSegment>[];
    }
    final startedAt = _meetingStartedAt;
    if (startedAt == null) {
      return const <TranscriptSegment>[];
    }
    final pending = <_PendingSegment>[];
    for (final channel in ScribeChannel.values) {
      final buffer = _buffers[channel]!;
      if (buffer.chunks.isEmpty) {
        continue;
      }
      final chunks = List<AudioChunk>.of(buffer.chunks);
      buffer.clear();
      final bytes = BytesBuilder();
      var sampleRate = chunks.first.sampleRate;
      for (final chunk in chunks) {
        bytes.add(chunk.pcm16);
        sampleRate = chunk.sampleRate;
      }
      final segmentStart = chunks.first.timestamp.toUtc();
      final segmentEnd = chunks.last.timestamp.toUtc().add(
        chunks.last.duration,
      );
      pending.add(
        _PendingSegment(
          channel: channel,
          pcm16: bytes.toBytes(),
          startedAt: segmentStart,
          endedAt: segmentEnd,
          sampleRate: sampleRate,
        ),
      );
    }
    if (pending.isEmpty) {
      return const <TranscriptSegment>[];
    }
    pending.sort((a, b) => a.startedAt.compareTo(b.startedAt));
    final created = <TranscriptSegment>[];
    for (final segment in pending) {
      String text;
      try {
        text = (await _stt.transcribe(
          ScribeAudioSegment(
            channel: segment.channel,
            pcm16: segment.pcm16,
            startedAt: segment.startedAt,
            endedAt: segment.endedAt,
            sampleRate: segment.sampleRate,
          ),
        )).trim();
      } catch (_) {
        text = '';
      }
      if (text.isEmpty) {
        continue;
      }
      final transcriptSegment = TranscriptSegment(
        id: 'seg-${_segments.length + 1}-${randomHexId(3)}',
        channel: segment.channel,
        speaker: segment.channel.speakerLabel,
        startedAt: segment.startedAt,
        endedAt: segment.endedAt,
        timecode: formatMeetingTimecode(startedAt, segment.startedAt),
        text: text,
      );
      _segments.add(transcriptSegment);
      created.add(transcriptSegment);
    }
    return created;
  }

  /// Останавливает запись, строит протокол, сохраняет зашифрованно и
  /// возвращает его.
  Future<MeetingProtocol> stopMeeting() async {
    if (!_recording) {
      throw const ScribeException('Запись встречи не активна');
    }
    _flushTimer?.cancel();
    _flushTimer = null;
    try {
      await flushPending();
    } catch (_) {
      // Ошибки STT не должны терять уже расшифрованные фрагменты.
    }
    final startedAt = _meetingStartedAt ?? _clock().toUtc();
    final endedAt = _clock().toUtc();
    final meetingId = _meetingId ?? 'mtg-${startedAt.millisecondsSinceEpoch}';
    final title = _meetingTitle;
    final segments = _trimSegments(List<TranscriptSegment>.of(_segments));
    _recording = false;
    _flushTimer = null;
    _meetingStartedAt = null;
    _meetingId = null;
    _segments.clear();
    for (final buffer in _buffers.values) {
      buffer.clear();
    }
    final protocol = await const MeetingProtocolBuilder().build(
      id: meetingId,
      title: title,
      createdAt: _clock().toUtc(),
      startedAt: startedAt,
      endedAt: endedAt.isBefore(startedAt) ? startedAt : endedAt,
      segments: segments,
      enhancer: _aiEnhancer,
    );
    await _store.save(protocol);
    _savedCount++;
    await _pruneMeetings();
    return protocol;
  }

  List<TranscriptSegment> _trimSegments(List<TranscriptSegment> segments) {
    segments.sort((a, b) => a.startedAt.compareTo(b.startedAt));
    final result = <TranscriptSegment>[];
    var chars = 0;
    for (final segment in segments) {
      if (chars + segment.text.length > config.maxTranscriptChars) {
        break;
      }
      chars += segment.text.length;
      result.add(segment);
    }
    return result;
  }

  Future<void> _pruneMeetings() async {
    final all = await _store.list();
    if (all.length <= config.maxMeetings) {
      return;
    }
    for (final old in all.skip(config.maxMeetings)) {
      await _store.delete(old.id);
    }
  }

  Future<ExportResult> exportProtocol(
    String id, {
    ProtocolExporter? exporter,
  }) async {
    final protocol = await _store.get(id);
    if (protocol == null) {
      throw ScribeException('Протокол встречи не найден: $id');
    }
    final target = exporter ?? _exporter;
    return target.export(protocol);
  }

  Future<List<MeetingProtocol>> listMeetings() => _store.list();

  Future<void> deleteMeeting(String id) async {
    await _store.delete(id);
  }

  void _cancelRecordingState() {
    _flushTimer?.cancel();
    _flushTimer = null;
    _recording = false;
    _meetingId = null;
    _meetingStartedAt = null;
    _segments.clear();
    for (final buffer in _buffers.values) {
      buffer.clear();
    }
  }

  @override
  Future<void> panicLock() async {
    _panicLocked = true;
    _cancelRecordingState();
    await _audioSubscription?.cancel();
    _audioSubscription = null;
    _audioSubscribed = false;
    _active = false;
    try {
      await _audio.stop();
    } catch (_) {
      // Адаптер мог быть не запущен.
    }
    await _store.clear();
    _savedCount = 0;
  }

  @override
  Future<void> unlock() async {
    _panicLocked = false;
  }

  @override
  Map<String, dynamic> status() => <String, dynamic>{
    'active': _active,
    'recording': _recording,
    'panicLocked': _panicLocked,
    'limitReached': _limitReached,
    'sttEngine': _stt.engineId,
    'savedMeetings': _savedCount,
    'bufferedChunks':
        _buffers[ScribeChannel.me]!.chunks.length +
        _buffers[ScribeChannel.others]!.chunks.length,
  };

  Future<void> dispose() async {
    await stop();
  }
}

String? _nullableString(dynamic value) {
  if (value == null) {
    return null;
  }
  final text = '$value'.trim();
  return text.isEmpty ? null : text;
}

List<String> _stringList(dynamic raw) {
  if (raw is! List) {
    return const <String>[];
  }
  return raw
      .map((item) => '$item')
      .where((item) => item.trim().isNotEmpty)
      .toList(growable: false);
}
