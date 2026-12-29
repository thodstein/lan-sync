/// Local Screen Recall: локальная память экрана с шифрованием (Этап 8).
///
/// Захватывает кадр только при изменении (перцептивный хеш), кодирует
/// WebP/AVIF/JPEG-превью, распознаёт текст локальным OCR, индексирует
/// текст/векторы в зашифрованном хранилище, хранит кольцевой буфер 7–14 дней,
/// пропускает чёрный список окон и поддерживает Panic Lock с немедленной
/// зачисткой и запретом записи до разблокировки.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;

import '../agent/screen_privacy.dart';
import 'pro_common.dart';

// ---------------------------------------------------------------------------
// Захват и превью
// ---------------------------------------------------------------------------

/// Сырой кадр экрана (RGBA) с описанием активного окна.
class RecallCapture {
  const RecallCapture({
    required this.window,
    required this.rgbaBytes,
    required this.width,
    required this.height,
    this.monitorId = 'primary',
    this.capturedAt,
  });

  final WindowInfo window;
  final Uint8List rgbaBytes;
  final int width;
  final int height;
  final String monitorId;
  final DateTime? capturedAt;

  bool get hasValidPixels =>
      width > 0 && height > 0 && rgbaBytes.length >= width * height * 4;
}

/// Источник кадров для Screen Recall (xcap/DXGI или fake в тестах).
abstract class RecallCaptureSource {
  Future<RecallCapture?> capture();
}

class RecallCaptureException implements Exception {
  const RecallCaptureException(this.message);

  final String message;

  @override
  String toString() => 'RecallCaptureException: $message';
}

/// Нативный источник кадров (xcap + определение активного окна).
class MethodChannelRecallCaptureSource implements RecallCaptureSource {
  MethodChannelRecallCaptureSource({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('lan_sync/screen_recall');

  final MethodChannel _channel;

  @override
  Future<RecallCapture?> capture() async {
    try {
      final raw = await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'captureFrame',
      );
      if (raw == null) {
        return null;
      }
      final bytes = raw['rgba'];
      if (bytes is! Uint8List || bytes.isEmpty) {
        throw const RecallCaptureException('Кадр экрана пуст');
      }
      final width = _asInt(raw['width']);
      final height = _asInt(raw['height']);
      if (width <= 0 || height <= 0) {
        throw const RecallCaptureException('Некорректный размер кадра');
      }
      final windowRaw = raw['window'];
      final windowMap = windowRaw is Map
          ? Map<String, dynamic>.from(windowRaw)
          : const <String, dynamic>{};
      return RecallCapture(
        window: WindowInfo(
          processName: '${windowMap['processName'] ?? 'unknown'}',
          title: '${windowMap['title'] ?? ''}',
          passwordFieldFocused: windowMap['passwordFieldFocused'] == true,
          monitorId: '${raw['monitorId'] ?? ''}',
        ),
        rgbaBytes: bytes,
        width: width,
        height: height,
        monitorId: '${raw['monitorId'] ?? 'primary'}',
        capturedAt: _asInt(raw['timestampMs']) > 0
            ? DateTime.fromMillisecondsSinceEpoch(
                _asInt(raw['timestampMs']),
                isUtc: true,
              )
            : null,
      );
    } on MissingPluginException {
      throw const RecallCaptureException(
        'Захват экрана для Screen Recall недоступен на платформе',
      );
    } on PlatformException catch (error) {
      throw RecallCaptureException(
        'Ошибка захвата экрана: ${error.message ?? error.code}',
      );
    }
  }
}

enum PreviewFormat { webp, avif, jpeg }

class EncodedPreview {
  const EncodedPreview({
    required this.bytes,
    required this.mimeType,
    required this.format,
    required this.width,
    required this.height,
  });

  final Uint8List bytes;
  final String mimeType;
  final PreviewFormat format;
  final int width;
  final int height;
}

abstract class RecallPreviewEncoder {
  Future<EncodedPreview> encode(
    Uint8List rgbaBytes,
    int width,
    int height,
    PreviewFormat format, {
    int maxWidth = 640,
  });
}

/// Кодирование превью через пакет `image` (WebP/JPEG) + нативный AVIF-кодек.
class ImageRecallPreviewEncoder implements RecallPreviewEncoder {
  ImageRecallPreviewEncoder({MethodChannel? mediaChannel, this.quality = 75})
    : _mediaChannel = mediaChannel ?? const MethodChannel('lan_sync/pro_media');

  final MethodChannel _mediaChannel;
  final int quality;

  @override
  Future<EncodedPreview> encode(
    Uint8List rgbaBytes,
    int width,
    int height,
    PreviewFormat format, {
    int maxWidth = 640,
  }) async {
    final expected = width * height * 4;
    if (width <= 0 || height <= 0 || rgbaBytes.length < expected) {
      throw ArgumentError('Некорректный RGBA-кадр для превью');
    }
    if (format == PreviewFormat.avif) {
      try {
        final raw = await _mediaChannel.invokeMethod<Uint8List>(
          'encodeAvif',
          <String, dynamic>{
            'rgba': rgbaBytes,
            'width': width,
            'height': height,
            'maxWidth': maxWidth,
            'quality': quality,
          },
        );
        if (raw != null && raw.isNotEmpty) {
          return EncodedPreview(
            bytes: raw,
            mimeType: 'image/avif',
            format: PreviewFormat.avif,
            width: width,
            height: height,
          );
        }
      } catch (_) {
        // Нативный AVIF-кодек недоступен — откатываемся к WebP.
        format = PreviewFormat.webp;
      }
    }
    final source = Uint8List.fromList(rgbaBytes.sublist(0, expected));
    var image = img.Image.fromBytes(
      width: width,
      height: height,
      bytes: source.buffer,
      bytesOffset: source.offsetInBytes,
      numChannels: 4,
    );
    if (image.width > maxWidth) {
      image = img.copyResize(image, width: maxWidth);
    }
    final bytes = format == PreviewFormat.jpeg
        ? img.encodeJpg(image, quality: quality)
        : img.encodeWebP(image, quality: quality, lossless: false);
    return EncodedPreview(
      bytes: bytes,
      mimeType: format == PreviewFormat.jpeg ? 'image/jpeg' : 'image/webp',
      format: format,
      width: image.width,
      height: image.height,
    );
  }
}

// ---------------------------------------------------------------------------
// Перцептивный хеш (average hash 8x8)
// ---------------------------------------------------------------------------

class PerceptualHash {
  const PerceptualHash._();

  /// Вычисляет 64-битный average hash (16 hex-символов) по RGBA-кадру.
  static String compute(Uint8List rgbaBytes, int width, int height) {
    if (width <= 0 || height <= 0 || rgbaBytes.length < width * height * 4) {
      return '0' * 16;
    }
    final values = List<int>.filled(64, 0);
    var sum = 0;
    for (var gy = 0; gy < 8; gy++) {
      final sy = ((gy + 0.5) * height / 8).floor().clamp(0, height - 1);
      for (var gx = 0; gx < 8; gx++) {
        final sx = ((gx + 0.5) * width / 8).floor().clamp(0, width - 1);
        final offset = (sy * width + sx) * 4;
        final r = rgbaBytes[offset];
        final g = rgbaBytes[offset + 1];
        final b = rgbaBytes[offset + 2];
        final luminance = (299 * r + 587 * g + 114 * b) ~/ 1000;
        values[gy * 8 + gx] = luminance;
        sum += luminance;
      }
    }
    final average = sum / 64.0;
    final buffer = StringBuffer();
    for (var nibble = 0; nibble < 16; nibble++) {
      var bits = 0;
      for (var bit = 0; bit < 4; bit++) {
        final index = nibble * 4 + bit;
        bits = (bits << 1) | (values[index] >= average ? 1 : 0);
      }
      buffer.write(bits.toRadixString(16));
    }
    return buffer.toString();
  }

  static int hammingDistance(String a, String b) {
    if (a.length != 16 || b.length != 16) {
      return 64;
    }
    final left = int.tryParse(a, radix: 16);
    final right = int.tryParse(b, radix: 16);
    if (left == null || right == null) {
      return 64;
    }
    var x = left ^ right;
    var count = 0;
    while (x != 0) {
      x &= x - 1;
      count++;
    }
    return count;
  }
}

// ---------------------------------------------------------------------------
// OCR и записи
// ---------------------------------------------------------------------------

class OcrResult {
  const OcrResult({required this.text, this.confidence, this.engine = ''});

  final String text;
  final double? confidence;
  final String engine;
}

abstract class RecallOcrAdapter {
  Future<OcrResult> recognize(
    Uint8List previewBytes, {
    required String mimeType,
  });
}

class RecallOcrException implements Exception {
  const RecallOcrException(this.message);

  final String message;

  @override
  String toString() => 'RecallOcrException: $message';
}

/// Локальный OCR через нативный канал (Windows.Media.Ocr / Tesseract).
class MethodChannelOcrAdapter implements RecallOcrAdapter {
  MethodChannelOcrAdapter({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('lan_sync/pro_ocr');

  final MethodChannel _channel;

  @override
  Future<OcrResult> recognize(
    Uint8List previewBytes, {
    required String mimeType,
  }) async {
    try {
      final raw = await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'recognize',
        <String, dynamic>{'bytes': previewBytes, 'mimeType': mimeType},
      );
      if (raw == null) {
        return const OcrResult(text: '', engine: 'native');
      }
      return OcrResult(
        text: '${raw['text'] ?? ''}',
        confidence: (raw['confidence'] as num?)?.toDouble(),
        engine: '${raw['engine'] ?? 'native'}',
      );
    } on MissingPluginException {
      throw const RecallOcrException('Локальный OCR недоступен на платформе');
    } on PlatformException catch (error) {
      throw RecallOcrException('Ошибка OCR: ${error.message ?? error.code}');
    }
  }
}

class RecallRecord {
  const RecallRecord({
    required this.id,
    required this.capturedAt,
    required this.processName,
    required this.titleHash,
    required this.perceptualHash,
    required this.previewBytes,
    required this.previewMime,
    required this.ocrText,
    this.width = 0,
    this.height = 0,
    this.monitorId = 'primary',
  });

  final String id;
  final DateTime capturedAt;
  final String processName;
  final String titleHash;
  final String perceptualHash;
  final Uint8List previewBytes;
  final String previewMime;
  final String ocrText;
  final int width;
  final int height;
  final String monitorId;

  int get sizeBytes => previewBytes.length + ocrText.length * 2;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'capturedAt': capturedAt.toUtc().millisecondsSinceEpoch,
    'processName': processName,
    'titleHash': titleHash,
    'perceptualHash': perceptualHash,
    'preview': base64Encode(previewBytes),
    'previewMime': previewMime,
    'ocrText': ocrText,
    'width': width,
    'height': height,
    'monitorId': monitorId,
  };

  static RecallRecord? tryFromJson(Map<String, dynamic> json) {
    try {
      final id = '${json['id'] ?? ''}'.trim();
      final timestamp = (json['capturedAt'] as num?)?.toInt() ?? 0;
      final preview = base64Decode('${json['preview'] ?? ''}');
      if (id.isEmpty || timestamp <= 0) {
        return null;
      }
      return RecallRecord(
        id: id,
        capturedAt: DateTime.fromMillisecondsSinceEpoch(timestamp, isUtc: true),
        processName: '${json['processName'] ?? ''}',
        titleHash: '${json['titleHash'] ?? ''}',
        perceptualHash: '${json['perceptualHash'] ?? ''}',
        previewBytes: preview,
        previewMime: '${json['previewMime'] ?? 'image/webp'}',
        ocrText: '${json['ocrText'] ?? ''}',
        width: (json['width'] as num?)?.toInt() ?? 0,
        height: (json['height'] as num?)?.toInt() ?? 0,
        monitorId: '${json['monitorId'] ?? 'primary'}',
      );
    } catch (_) {
      return null;
    }
  }
}

// ---------------------------------------------------------------------------
// Хранилище (шифрованное) и индексы
// ---------------------------------------------------------------------------

abstract class RecallStore {
  Future<void> put(RecallRecord record);

  Future<RecallRecord?> get(String id);

  Future<List<RecallRecord>> list();

  Future<void> delete(String id);

  Future<void> clear();

  Future<int> totalBytes();
}

/// Шифрованное KV-хранилище (поверх SQLCipher KV или in-memory KV в тестах).
class EncryptedRecallStore implements RecallStore {
  EncryptedRecallStore({required ProKvStore kvStore, required ProCipher cipher})
    : _kv = kvStore,
      _cipher = cipher;

  static const String _idListKey = 'v2_pro_recall_ids_v1';
  static const String _recordPrefix = 'v2_pro_recall_record_v1_';
  static final RegExp _validId = RegExp(r'^[a-zA-Z0-9_-]{1,64}$');

  final ProKvStore _kv;
  final ProCipher _cipher;

  @override
  Future<void> put(RecallRecord record) async {
    if (!_validId.hasMatch(record.id)) {
      throw ArgumentError('Некорректный идентификатор записи Screen Recall');
    }
    final encrypted = await _cipher.encryptString(
      jsonEncode(record.toJson()),
      aad: utf8.encode('recall:${record.id}'),
    );
    await _kv.write('$_recordPrefix${record.id}', encrypted);
    final ids = await _loadIds();
    if (!ids.contains(record.id)) {
      ids.add(record.id);
      await _saveIds(ids);
    }
  }

  @override
  Future<RecallRecord?> get(String id) async {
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
        aad: utf8.encode('recall:$id'),
      );
      final decoded = jsonDecode(clear);
      if (decoded is! Map) {
        return null;
      }
      return RecallRecord.tryFromJson(Map<String, dynamic>.from(decoded));
    } catch (_) {
      return null;
    }
  }

  @override
  Future<List<RecallRecord>> list() async {
    final ids = await _loadIds();
    final result = <RecallRecord>[];
    for (final id in ids) {
      final record = await get(id);
      if (record != null) {
        result.add(record);
      }
    }
    result.sort((a, b) => b.capturedAt.compareTo(a.capturedAt));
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
      await _saveIds(ids);
    }
  }

  @override
  Future<void> clear() async {
    final ids = await _loadIds();
    for (final id in ids) {
      await _kv.delete('$_recordPrefix$id');
    }
    await _kv.delete(_idListKey);
  }

  @override
  Future<int> totalBytes() async {
    final records = await list();
    var total = 0;
    for (final record in records) {
      total += record.sizeBytes;
    }
    return total;
  }

  Future<List<String>> _loadIds() async {
    final raw = await _kv.read(_idListKey);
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

  Future<void> _saveIds(List<String> ids) async {
    await _kv.write(_idListKey, jsonEncode(ids));
  }
}

/// Шифрованное файловое хранилище (AES-256-GCM, имена файлов — id записей).
class EncryptedFileRecallStore implements RecallStore {
  EncryptedFileRecallStore({
    required Future<Directory> Function() directoryProvider,
    required ProCipher cipher,
  }) : _directoryProvider = directoryProvider,
       _cipher = cipher;

  static final RegExp _validId = RegExp(r'^[a-zA-Z0-9_-]{1,64}$');

  final Future<Directory> Function() _directoryProvider;
  final ProCipher _cipher;

  Future<Directory> _dir() async {
    final dir = await _directoryProvider();
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  File _file(Directory dir, String id) =>
      File('${dir.path}${Platform.pathSeparator}$id.lsr');

  @override
  Future<void> put(RecallRecord record) async {
    if (!_validId.hasMatch(record.id)) {
      throw ArgumentError('Некорректный идентификатор записи Screen Recall');
    }
    final dir = await _dir();
    final encrypted = await _cipher.encrypt(
      utf8.encode(jsonEncode(record.toJson())),
      aad: utf8.encode('recall:${record.id}'),
    );
    await _file(dir, record.id).writeAsBytes(encrypted, flush: true);
  }

  @override
  Future<RecallRecord?> get(String id) async {
    if (!_validId.hasMatch(id)) {
      return null;
    }
    final dir = await _dir();
    final file = _file(dir, id);
    if (!await file.exists()) {
      return null;
    }
    try {
      final clear = await _cipher.decrypt(
        await file.readAsBytes(),
        aad: utf8.encode('recall:$id'),
      );
      final decoded = jsonDecode(utf8.decode(clear));
      if (decoded is! Map) {
        return null;
      }
      return RecallRecord.tryFromJson(Map<String, dynamic>.from(decoded));
    } catch (_) {
      return null;
    }
  }

  @override
  Future<List<RecallRecord>> list() async {
    final dir = await _dir();
    final result = <RecallRecord>[];
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File || !entity.path.endsWith('.lsr')) {
        continue;
      }
      final name = entity.uri.pathSegments.isEmpty
          ? ''
          : entity.uri.pathSegments.last;
      final id = name.substring(0, name.length - 4);
      final record = await get(id);
      if (record != null) {
        result.add(record);
      }
    }
    result.sort((a, b) => b.capturedAt.compareTo(a.capturedAt));
    return result;
  }

  @override
  Future<void> delete(String id) async {
    if (!_validId.hasMatch(id)) {
      return;
    }
    final dir = await _dir();
    final file = _file(dir, id);
    if (await file.exists()) {
      await file.delete();
    }
  }

  @override
  Future<void> clear() async {
    final directory = await _directoryProvider();
    if (!await directory.exists()) {
      return;
    }
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is File && entity.path.endsWith('.lsr')) {
        try {
          await entity.delete();
        } catch (_) {
          // Файл мог быть удалён параллельно.
        }
      }
    }
  }

  @override
  Future<int> totalBytes() async {
    final records = await list();
    var total = 0;
    for (final record in records) {
      total += record.sizeBytes;
    }
    return total;
  }
}

class RecallMatch {
  const RecallMatch({
    required this.id,
    required this.score,
    required this.matchedTerms,
  });

  final String id;
  final double score;
  final List<String> matchedTerms;
}

class RecallHit {
  const RecallHit({
    required this.record,
    required this.score,
    required this.matchedTerms,
  });

  final RecallRecord record;
  final double score;
  final List<String> matchedTerms;
}

abstract class RecallIndex {
  Future<void> index(RecallRecord record);

  Future<List<RecallMatch>> search(String query, {int limit = 20});

  Future<void> delete(String id);

  Future<void> clear();
}

/// Инвертированный текстовый индекс (контракт Tantivy) в зашифрованном KV.
class EncryptedInMemoryRecallIndex implements RecallIndex {
  EncryptedInMemoryRecallIndex({
    required ProKvStore kvStore,
    required ProCipher cipher,
  }) : _kv = kvStore,
       _cipher = cipher;

  static const String _indexKey = 'v2_pro_recall_index_v1';

  final ProKvStore _kv;
  final ProCipher _cipher;

  @override
  Future<void> index(RecallRecord record) async {
    final state = await _load();
    final tokens = tokenizeRecallText(
      '${record.processName} ${record.ocrText}',
    );
    final counts = <String, int>{};
    for (final token in tokens) {
      counts[token] = (counts[token] ?? 0) + 1;
    }
    final docs = state['docs'] is Map
        ? Map<String, dynamic>.from(state['docs'] as Map)
        : <String, dynamic>{};
    docs[record.id] = <String, dynamic>{
      'tokens': counts,
      'length': tokens.length,
    };
    state['docs'] = docs;
    await _save(state);
  }

  @override
  Future<List<RecallMatch>> search(String query, {int limit = 20}) async {
    final queryTokens = tokenizeRecallText(query).toSet();
    if (queryTokens.isEmpty) {
      return const <RecallMatch>[];
    }
    final state = await _load();
    final docsRaw = state['docs'];
    if (docsRaw is! Map) {
      return const <RecallMatch>[];
    }
    final matches = <RecallMatch>[];
    for (final entry in docsRaw.entries) {
      final id = '${entry.key}';
      final docRaw = entry.value;
      if (docRaw is! Map) {
        continue;
      }
      final tokensRaw = docRaw['tokens'];
      if (tokensRaw is! Map) {
        continue;
      }
      var matched = 0;
      var frequency = 0;
      final matchedTerms = <String>[];
      for (final term in queryTokens) {
        final count = (tokensRaw[term] as num?)?.toInt() ?? 0;
        if (count > 0) {
          matched++;
          frequency += count;
          matchedTerms.add(term);
        }
      }
      if (matched == 0) {
        continue;
      }
      final score = matched / queryTokens.length + frequency / 100.0;
      matches.add(
        RecallMatch(
          id: id,
          score: score,
          matchedTerms: List<String>.unmodifiable(matchedTerms),
        ),
      );
    }
    matches.sort((a, b) => b.score.compareTo(a.score));
    return matches.length > limit ? matches.sublist(0, limit) : matches;
  }

  @override
  Future<void> delete(String id) async {
    final state = await _load();
    final docsRaw = state['docs'];
    if (docsRaw is Map) {
      final docs = Map<String, dynamic>.from(docsRaw);
      if (docs.remove(id) != null) {
        state['docs'] = docs;
        await _save(state);
      }
    }
  }

  @override
  Future<void> clear() async {
    await _kv.delete(_indexKey);
  }

  Future<Map<String, dynamic>> _load() async {
    final raw = await _kv.read(_indexKey);
    if (raw == null || raw.isEmpty) {
      return <String, dynamic>{};
    }
    try {
      final clear = await _cipher.decryptString(
        raw,
        aad: utf8.encode('recall-index'),
      );
      final decoded = jsonDecode(clear);
      if (decoded is Map) {
        return Map<String, dynamic>.from(decoded);
      }
    } catch (_) {
      // Повреждённый индекс пересоздаётся.
    }
    return <String, dynamic>{};
  }

  Future<void> _save(Map<String, dynamic> state) async {
    final encrypted = await _cipher.encryptString(
      jsonEncode(state),
      aad: utf8.encode('recall-index'),
    );
    await _kv.write(_indexKey, encrypted);
  }
}

/// Контракт векторного индекса (sqlite-vec): int8-квантование в KV.
abstract class RecallVectorIndex {
  Future<void> upsert(String recordId, List<double> vector);

  Future<List<String>> searchNearest(
    List<double> query, {
    int limit = 10,
    double minScore = 0.2,
  });

  Future<void> delete(String recordId);

  Future<void> clear();
}

class EncryptedRecallVectorIndex implements RecallVectorIndex {
  EncryptedRecallVectorIndex({
    required ProKvStore kvStore,
    required ProCipher cipher,
  }) : _kv = kvStore,
       _cipher = cipher;

  static const String _vectorsKey = 'v2_pro_recall_vectors_v1';

  final ProKvStore _kv;
  final ProCipher _cipher;

  @override
  Future<void> upsert(String recordId, List<double> vector) async {
    if (vector.isEmpty) {
      return;
    }
    final state = await _load();
    var maxAbs = 0.0;
    for (final value in vector) {
      final abs = value.abs();
      if (abs > maxAbs) {
        maxAbs = abs;
      }
    }
    final scale = maxAbs <= 0 ? 1.0 : maxAbs / 127.0;
    final quantized = vector
        .map((value) => (value / scale).round().clamp(-127, 127))
        .toList(growable: false);
    state[recordId] = <String, dynamic>{'scale': scale, 'q': quantized};
    await _save(state);
  }

  @override
  Future<List<String>> searchNearest(
    List<double> query, {
    int limit = 10,
    double minScore = 0.2,
  }) async {
    if (query.isEmpty) {
      return const <String>[];
    }
    final state = await _load();
    final scored = <MapEntry<String, double>>[];
    for (final entry in state.entries) {
      final raw = entry.value;
      if (raw is! Map) {
        continue;
      }
      final scale = (raw['scale'] as num?)?.toDouble() ?? 1.0;
      final qRaw = raw['q'];
      if (qRaw is! List || qRaw.length != query.length) {
        continue;
      }
      final vector = qRaw
          .map((item) => ((item as num?)?.toDouble() ?? 0) * scale)
          .toList(growable: false);
      final score = cosineSimilarity(query, vector);
      if (score >= minScore) {
        scored.add(MapEntry(entry.key, score));
      }
    }
    scored.sort((a, b) => b.value.compareTo(a.value));
    return scored.take(limit).map((entry) => entry.key).toList(growable: false);
  }

  @override
  Future<void> delete(String recordId) async {
    final state = await _load();
    if (state.remove(recordId) != null) {
      await _save(state);
    }
  }

  @override
  Future<void> clear() async {
    await _kv.delete(_vectorsKey);
  }

  Future<Map<String, dynamic>> _load() async {
    final raw = await _kv.read(_vectorsKey);
    if (raw == null || raw.isEmpty) {
      return <String, dynamic>{};
    }
    try {
      final clear = await _cipher.decryptString(
        raw,
        aad: utf8.encode('recall-vectors'),
      );
      final decoded = jsonDecode(clear);
      if (decoded is Map) {
        return Map<String, dynamic>.from(decoded);
      }
    } catch (_) {
      // Повреждённые векторы пересоздаются.
    }
    return <String, dynamic>{};
  }

  Future<void> _save(Map<String, dynamic> state) async {
    final encrypted = await _cipher.encryptString(
      jsonEncode(state),
      aad: utf8.encode('recall-vectors'),
    );
    await _kv.write(_vectorsKey, encrypted);
  }

  static double cosineSimilarity(List<double> a, List<double> b) {
    if (a.isEmpty || a.length != b.length) {
      return 0;
    }
    var dot = 0.0;
    var normA = 0.0;
    var normB = 0.0;
    for (var i = 0; i < a.length; i++) {
      dot += a[i] * b[i];
      normA += a[i] * a[i];
      normB += b[i] * b[i];
    }
    if (normA <= 0 || normB <= 0) {
      return 0;
    }
    return dot / (math.sqrt(normA) * math.sqrt(normB));
  }
}

abstract class RecallEmbeddingProvider {
  Future<List<double>> embedText(String text);
}

// ---------------------------------------------------------------------------
// Конфигурация и сервис
// ---------------------------------------------------------------------------

class ScreenRecallConfig {
  const ScreenRecallConfig({
    this.interval = const Duration(seconds: 4),
    this.retentionDays = 7,
    this.maxStorageBytes = 256 * 1024 * 1024,
    this.maxFrames = 2000,
    this.previewFormat = PreviewFormat.webp,
    this.maxPreviewWidth = 640,
    this.maxPreviewBytes = 512 * 1024,
    this.changeThreshold = 2,
    this.maxOcrChars = 4000,
  });

  final Duration interval;
  final int retentionDays;
  final int maxStorageBytes;
  final int maxFrames;
  final PreviewFormat previewFormat;
  final int maxPreviewWidth;
  final int maxPreviewBytes;
  final int changeThreshold;
  final int maxOcrChars;

  /// Интервал ограничен 3–5 сек, ретенция — 7–14 днями (ТЗ v2.0).
  Duration get effectiveInterval {
    if (interval < const Duration(seconds: 3)) {
      return const Duration(seconds: 3);
    }
    if (interval > const Duration(seconds: 5)) {
      return const Duration(seconds: 5);
    }
    return interval;
  }

  int get effectiveRetentionDays => retentionDays.clamp(7, 14);
}

class RecallTickResult {
  const RecallTickResult({
    required this.stored,
    this.skippedReason,
    this.record,
    this.previewBytes = 0,
    this.ocrChars = 0,
    this.deletedCount = 0,
    this.totalRecords = 0,
    this.totalBytes = 0,
    this.panicLocked = false,
  });

  final bool stored;
  final String? skippedReason;
  final RecallRecord? record;
  final int previewBytes;
  final int ocrChars;
  final int deletedCount;
  final int totalRecords;
  final int totalBytes;
  final bool panicLocked;
}

class RecallAuditEntry {
  const RecallAuditEntry({
    required this.at,
    required this.action,
    required this.reason,
    this.recordId,
    this.processName,
  });

  final DateTime at;
  final String action;
  final String reason;
  final String? recordId;
  final String? processName;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'at': at.toUtc().millisecondsSinceEpoch,
    'action': action,
    'reason': reason,
    'recordId': recordId,
    'processName': processName,
  };
}

/// Local Screen Recall.
class ScreenRecallService implements ProModule {
  ScreenRecallService({
    required RecallCaptureSource capture,
    required RecallOcrAdapter ocr,
    required RecallStore store,
    required RecallIndex index,
    RecallPreviewEncoder? previewEncoder,
    ScreenPrivacyGate? privacyGate,
    RecallVectorIndex? vectorIndex,
    RecallEmbeddingProvider? embeddingProvider,
    this.config = const ScreenRecallConfig(),
    DateTime Function()? clock,
  }) : _capture = capture,
       _ocr = ocr,
       _store = store,
       _index = index,
       _previewEncoder = previewEncoder ?? ImageRecallPreviewEncoder(),
       _privacyGate = privacyGate ?? ScreenPrivacyGate(),
       _vectorIndex = vectorIndex,
       _embeddingProvider = embeddingProvider,
       _clock = clock ?? DateTime.now;

  final RecallCaptureSource _capture;
  final RecallOcrAdapter _ocr;
  final RecallStore _store;
  final RecallIndex _index;
  final RecallPreviewEncoder _previewEncoder;
  final ScreenPrivacyGate _privacyGate;
  final RecallVectorIndex? _vectorIndex;
  final RecallEmbeddingProvider? _embeddingProvider;
  final ScreenRecallConfig config;
  final DateTime Function() _clock;

  final List<RecallAuditEntry> _audit = <RecallAuditEntry>[];
  Timer? _timer;
  bool _running = false;
  bool _paused = false;
  bool _panicLocked = false;
  String? _lastHash;
  String? _lastError;
  int _tickCounter = 0;

  static const int maxAuditEntries = 200;

  @override
  ProModuleId get moduleId => ProModuleId.screenRecall;

  @override
  bool get isRunning => _running;

  bool get isPaused => _paused;

  bool get isPanicLocked => _panicLocked;

  String? get lastError => _lastError;

  List<RecallAuditEntry> get auditLog =>
      List<RecallAuditEntry>.unmodifiable(_audit);

  @override
  Future<void> start() async {
    if (_panicLocked) {
      throw StateError(
        'Screen Recall заблокирован Panic Lock до разблокировки',
      );
    }
    if (_running) {
      return;
    }
    _running = true;
    _timer?.cancel();
    _timer = Timer.periodic(config.effectiveInterval, (_) {
      unawaited(tick());
    });
  }

  @override
  Future<void> stop() async {
    _running = false;
    _timer?.cancel();
    _timer = null;
  }

  void pause() {
    _paused = true;
    _auditEvent('pause', 'Захват приостановлен пользователем');
  }

  void resume() {
    if (_panicLocked) {
      return;
    }
    _paused = false;
    _auditEvent('resume', 'Захват возобновлён пользователем');
  }

  /// Один цикл захвата (также вызывается таймером). Безопасен при ошибках.
  Future<RecallTickResult> tick({DateTime? now}) async {
    final timestamp = (now ?? _clock()).toUtc();
    if (_panicLocked) {
      return RecallTickResult(
        stored: false,
        skippedReason: 'panic_locked',
        panicLocked: true,
        totalRecords: (await _store.list()).length,
      );
    }
    if (_paused) {
      return RecallTickResult(
        stored: false,
        skippedReason: 'paused',
        totalRecords: (await _store.list()).length,
      );
    }
    RecallCapture? capture;
    try {
      capture = await _capture.capture();
    } catch (error) {
      _lastError = 'capture_error';
      _auditEvent('skip', 'capture_error');
      return const RecallTickResult(
        stored: false,
        skippedReason: 'capture_error',
      );
    }
    if (capture == null) {
      return const RecallTickResult(stored: false, skippedReason: 'no_frame');
    }
    if (!capture.hasValidPixels) {
      _lastError = 'invalid_frame';
      _auditEvent('skip', 'invalid_frame');
      return const RecallTickResult(
        stored: false,
        skippedReason: 'invalid_frame',
      );
    }
    _tickCounter++;
    final decision = _privacyGate.evaluate(
      capture.window,
      cloudRequested: false,
    );
    if (decision.blackoutRequired || decision.maskContent) {
      _auditEvent(
        'skip',
        'blacklisted_window',
        processName: capture.window.processName,
      );
      return RecallTickResult(
        stored: false,
        skippedReason: 'blacklisted_window',
        totalRecords: (await _store.list()).length,
      );
    }
    final hash = PerceptualHash.compute(
      capture.rgbaBytes,
      capture.width,
      capture.height,
    );
    final previousHash = _lastHash;
    if (previousHash != null &&
        PerceptualHash.hammingDistance(previousHash, hash) <=
            config.changeThreshold) {
      return RecallTickResult(
        stored: false,
        skippedReason: 'duplicate',
        totalRecords: (await _store.list()).length,
      );
    }
    _lastHash = hash;

    EncodedPreview preview;
    try {
      preview = await _previewEncoder.encode(
        capture.rgbaBytes,
        capture.width,
        capture.height,
        config.previewFormat,
        maxWidth: config.maxPreviewWidth,
      );
    } catch (error) {
      _lastHash = previousHash;
      _lastError = 'preview_error';
      _auditEvent('skip', 'preview_error');
      return const RecallTickResult(
        stored: false,
        skippedReason: 'preview_error',
      );
    }
    if (preview.bytes.isEmpty ||
        preview.bytes.length > config.maxPreviewBytes) {
      _lastHash = previousHash;
      _auditEvent('skip', 'preview_too_large');
      return const RecallTickResult(
        stored: false,
        skippedReason: 'preview_too_large',
      );
    }

    var ocrText = '';
    try {
      final ocr = await _ocr.recognize(
        preview.bytes,
        mimeType: preview.mimeType,
      );
      ocrText = ocr.text.trim();
      if (ocrText.length > config.maxOcrChars) {
        ocrText = ocrText.substring(0, config.maxOcrChars);
      }
    } catch (_) {
      // OCR необязателен: кадр сохраняется и без текста.
      ocrText = '';
    }

    final record = RecallRecord(
      id: _newRecordId(timestamp),
      capturedAt: capture.capturedAt?.toUtc() ?? timestamp,
      processName: capture.window.processName.trim().toLowerCase(),
      titleHash: crypto.sha256
          .convert(utf8.encode(capture.window.title))
          .toString()
          .substring(0, 16),
      perceptualHash: hash,
      previewBytes: preview.bytes,
      previewMime: preview.mimeType,
      ocrText: ocrText,
      width: capture.width,
      height: capture.height,
      monitorId: capture.monitorId,
    );
    if (record.sizeBytes > config.maxStorageBytes) {
      _lastHash = previousHash;
      _auditEvent('skip', 'record_too_large');
      return const RecallTickResult(
        stored: false,
        skippedReason: 'record_too_large',
      );
    }
    try {
      await _store.put(record);
      await _index.index(record);
    } catch (_) {
      _lastHash = previousHash;
      _lastError = 'store_error';
      _auditEvent('skip', 'store_error');
      return const RecallTickResult(
        stored: false,
        skippedReason: 'store_error',
      );
    }
    final vectorIndex = _vectorIndex;
    final embedder = _embeddingProvider;
    if (vectorIndex != null && embedder != null && ocrText.isNotEmpty) {
      try {
        final vector = await embedder.embedText(ocrText);
        if (vector.isNotEmpty) {
          await vectorIndex.upsert(record.id, vector);
        }
      } catch (_) {
        // Векторная индексация не должна блокировать запись кадра.
      }
    }
    final deleted = await _enforceRetention(timestamp);
    final records = await _store.list();
    var totalBytes = 0;
    for (final item in records) {
      totalBytes += item.sizeBytes;
    }
    _auditEvent('store', 'stored', recordId: record.id);
    return RecallTickResult(
      stored: true,
      record: record,
      previewBytes: preview.bytes.length,
      ocrChars: ocrText.length,
      deletedCount: deleted,
      totalRecords: records.length,
      totalBytes: totalBytes,
    );
  }

  Future<int> _enforceRetention(DateTime now) async {
    final records = await _store.list();
    final cutoff = now.subtract(Duration(days: config.effectiveRetentionDays));
    final toDelete = <RecallRecord>[];
    final keep = <RecallRecord>[];
    for (final record in records) {
      if (record.capturedAt.isBefore(cutoff)) {
        toDelete.add(record);
      } else {
        keep.add(record);
      }
    }
    keep.sort((a, b) => a.capturedAt.compareTo(b.capturedAt));
    var totalBytes = 0;
    for (final record in keep) {
      totalBytes += record.sizeBytes;
    }
    while (keep.isNotEmpty &&
        (keep.length > config.maxFrames ||
            totalBytes > config.maxStorageBytes)) {
      final oldest = keep.removeAt(0);
      toDelete.add(oldest);
      totalBytes -= oldest.sizeBytes;
    }
    for (final record in toDelete) {
      await _store.delete(record.id);
      await _index.delete(record.id);
      await _vectorIndex?.delete(record.id);
    }
    return toDelete.length;
  }

  Future<List<RecallRecord>> listRecords() => _store.list();

  Future<List<RecallHit>> search(String query, {int limit = 20}) async {
    if (_panicLocked) {
      return const <RecallHit>[];
    }
    final matches = await _index.search(query, limit: limit);
    final hits = <RecallHit>[];
    for (final match in matches) {
      final record = await _store.get(match.id);
      if (record != null) {
        hits.add(
          RecallHit(
            record: record,
            score: match.score,
            matchedTerms: match.matchedTerms,
          ),
        );
      }
    }
    final vectorIndex = _vectorIndex;
    final embedder = _embeddingProvider;
    if (vectorIndex == null || embedder == null || query.trim().isEmpty) {
      return hits;
    }
    try {
      final queryVector = await embedder.embedText(query);
      if (queryVector.isEmpty) {
        return hits;
      }
      final ids = await vectorIndex.searchNearest(queryVector, limit: limit);
      final seen = hits.map((hit) => hit.record.id).toSet();
      final merged = List<RecallHit>.of(hits);
      for (final id in ids) {
        if (!seen.add(id)) {
          continue;
        }
        final record = await _store.get(id);
        if (record != null) {
          merged.add(
            RecallHit(
              record: record,
              score: 0.5,
              matchedTerms: const <String>[],
            ),
          );
        }
      }
      if (merged.length > limit) {
        return merged.sublist(0, limit);
      }
      return merged;
    } catch (_) {
      return hits;
    }
  }

  /// Panic Lock: немедленная зачистка буфера, индекса, векторов и файлов.
  @override
  Future<void> panicLock() async {
    _panicLocked = true;
    _running = false;
    _paused = false;
    _timer?.cancel();
    _timer = null;
    _lastHash = null;
    await _store.clear();
    await _index.clear();
    await _vectorIndex?.clear();
    _auditEvent('panic_lock', 'Очистка буфера и индекса Screen Recall');
  }

  @override
  Future<void> unlock() async {
    _panicLocked = false;
    _lastHash = null;
    _auditEvent('unlock', 'Разблокировка Screen Recall');
  }

  @override
  Map<String, dynamic> status() => <String, dynamic>{
    'running': _running,
    'paused': _paused,
    'panicLocked': _panicLocked,
    'intervalSeconds': config.effectiveInterval.inSeconds,
    'retentionDays': config.effectiveRetentionDays,
    'maxStorageBytes': config.maxStorageBytes,
    'maxFrames': config.maxFrames,
    'ticks': _tickCounter,
    'lastError': _lastError,
    'auditEntries': _audit.length,
  };

  Future<void> dispose() async {
    await stop();
  }

  void _auditEvent(
    String action,
    String reason, {
    String? recordId,
    String? processName,
  }) {
    _audit.insert(
      0,
      RecallAuditEntry(
        at: _clock(),
        action: action,
        reason: reason,
        recordId: recordId,
        processName: processName,
      ),
    );
    if (_audit.length > maxAuditEntries) {
      _audit.removeRange(maxAuditEntries, _audit.length);
    }
  }

  String _newRecordId(DateTime timestamp) {
    return '${timestamp.millisecondsSinceEpoch.toRadixString(36)}-${randomHexId(4)}';
  }
}

List<String> tokenizeRecallText(String text) {
  final normalized = text.toLowerCase();
  final matches = RegExp(r'[a-zа-яё0-9]+').allMatches(normalized);
  return matches
      .map((match) => match.group(0)!)
      .where((token) => token.length >= 2)
      .toList(growable: false);
}

int _asInt(dynamic value) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  if (value is String) {
    return int.tryParse(value.trim()) ?? 0;
  }
  return 0;
}
