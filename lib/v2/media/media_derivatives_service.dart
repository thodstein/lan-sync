/// Генерация медиа-производных LAN Sync v2.0: превью 360px, очистка
/// EXIF/GPS/XMP, контроль качества, перцептивные хеши/дедупликация серий и
/// видео-превью через FFmpeg.
///
/// ## Форматы превью и ограничения
/// Установленный `package:image` 4.15.1 содержит настоящий lossy WebP-энкодер
/// (`WebPEncoder(lossless: false)`), поэтому превью по умолчанию кодируются в
/// WebP q75/q60. JPEG (q75/q60) и PNG также поддерживаются. **AVIF в
/// `package:image` 4.15.1 отсутствует** (нет AVIF-энкодера) — этот формат не
/// имитируется; для экономии размера используется WebP, а AVIF остаётся
/// задачей нативной libavif/libvips-сборки.
///
/// Каждое превью перекодируется из декодированных пикселей (EXIF orientation
/// применяется до масштабирования), после чего EXIF/ICC/XMP гарантированно
/// отсутствуют: метаданные очищаются на уровне объекта `Image`, а результат
/// дополнительно проходит [ExifSanitizer.sanitizeBytes] и проверку
/// [ImageMetadataInspector.hasMetadataMarkers].
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import '../../sync/media/exif_sanitizer.dart';

/// Формат генерируемого превью изображения.
///
/// AVIF не поддерживается `package:image` 4.15.1 и намеренно отсутствует в
/// перечислении (см. doc-комментарий библиотеки).
enum PreviewFormat { webp, jpeg, png }

extension PreviewFormatX on PreviewFormat {
  /// Расширение файла с точкой.
  String get extension {
    switch (this) {
      case PreviewFormat.webp:
        return '.webp';
      case PreviewFormat.jpeg:
        return '.jpg';
      case PreviewFormat.png:
        return '.png';
    }
  }

  String get mimeType {
    switch (this) {
      case PreviewFormat.webp:
        return 'image/webp';
      case PreviewFormat.jpeg:
        return 'image/jpeg';
      case PreviewFormat.png:
        return 'image/png';
    }
  }
}

/// Формат анимированного видео-превью (4 секунды).
enum AnimatedPreviewFormat { webp, gif }

extension AnimatedPreviewFormatX on AnimatedPreviewFormat {
  String get extension {
    switch (this) {
      case AnimatedPreviewFormat.webp:
        return '.webp';
      case AnimatedPreviewFormat.gif:
        return '.gif';
    }
  }

  String get mimeType {
    switch (this) {
      case AnimatedPreviewFormat.webp:
        return 'image/webp';
      case AnimatedPreviewFormat.gif:
        return 'image/gif';
    }
  }
}

/// Параметры генерации превью.
class PreviewOptions {
  const PreviewOptions({
    this.maxDimension = 360,
    this.quality = 75,
    this.format = PreviewFormat.webp,
    this.stripMetadata = true,
    this.allowUpscale = false,
  });

  /// Максимальная сторона превью в пикселях.
  final int maxDimension;

  /// Качество lossy-кодека (1..100); для PNG игнорируется.
  final int quality;

  final PreviewFormat format;

  /// Удалять метаданные (всегда true для новых превью; false не отключает
  /// перекодирование, но оставляет проверку маркеров выключенной).
  final bool stripMetadata;

  /// Разрешать увеличение маленьких изображений до [maxDimension].
  final bool allowUpscale;

  void validate() {
    if (maxDimension < 16 || maxDimension > 4096) {
      throw ArgumentError.value(
        maxDimension,
        'maxDimension',
        'maxDimension должен быть в диапазоне 16..4096',
      );
    }
    if (quality < 1 || quality > 100) {
      throw ArgumentError.value(
        quality,
        'quality',
        'quality должен быть 1..100',
      );
    }
  }
}

/// Результат генерации превью.
class ImageDerivativeResult {
  const ImageDerivativeResult({
    required this.bytes,
    required this.width,
    required this.height,
    required this.sourceWidth,
    required this.sourceHeight,
    required this.format,
    required this.quality,
    required this.hadMetadata,
    required this.metadataStripped,
  });

  final Uint8List bytes;
  final int width;
  final int height;
  final int sourceWidth;
  final int sourceHeight;
  final PreviewFormat format;
  final int quality;
  final bool hadMetadata;
  final bool metadataStripped;

  int get sizeBytes => bytes.length;
}

/// Задание пакетной обработки производных.
class DerivativeJob {
  const DerivativeJob({
    required this.id,
    required this.input,
    required this.output,
    this.options = const PreviewOptions(),
  });

  final String id;
  final File input;
  final File output;
  final PreviewOptions options;
}

/// Результат одного задания пакетной обработки.
class DerivativeJobResult {
  const DerivativeJobResult({
    required this.id,
    required this.ok,
    this.result,
    this.error,
  });

  final String id;
  final bool ok;
  final ImageDerivativeResult? result;
  final String? error;
}

/// Итог пакетной обработки превью.
class BatchDerivativeReport {
  const BatchDerivativeReport({
    required this.total,
    required this.succeeded,
    required this.failed,
    required this.results,
  });

  final int total;
  final int succeeded;
  final int failed;
  final List<DerivativeJobResult> results;
}

/// Проверка наличия EXIF/XMP-маркеров в контейнерах JPEG/PNG/WebP.
class ImageMetadataInspector {
  ImageMetadataInspector._();

  /// Есть ли в файле EXIF/XMP/GPS-маркеры (без декодирования пикселей).
  static bool hasMetadataMarkers(Uint8List bytes) {
    if (ExifSanitizer.isJpeg(bytes)) {
      return _jpegHasMetadata(bytes);
    }
    if (ExifSanitizer.isPng(bytes)) {
      return _pngHasMetadata(bytes);
    }
    if (ExifSanitizer.isWebp(bytes)) {
      return _webpHasMetadata(bytes);
    }
    return false;
  }

  static bool _jpegHasMetadata(Uint8List bytes) {
    var pos = 2;
    while (pos < bytes.length) {
      if (bytes[pos] != 0xFF) {
        return false;
      }
      while (pos < bytes.length && bytes[pos] == 0xFF) {
        pos++;
      }
      if (pos >= bytes.length) {
        return false;
      }
      final marker = bytes[pos++];
      if (marker == 0xD9 || marker == 0xDA) {
        return false;
      }
      if (marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7)) {
        continue;
      }
      if (pos + 2 > bytes.length) {
        return false;
      }
      final length = (bytes[pos] << 8) | bytes[pos + 1];
      if (length < 2 || pos + length > bytes.length) {
        return false;
      }
      if (marker == 0xE1) {
        final start = pos + 2;
        final end = pos + length;
        final payload = bytes.sublist(start, end);
        if (_startsWith(payload, <int>[0x45, 0x78, 0x69, 0x66, 0, 0])) {
          return true;
        }
        if (_startsWithAscii(payload, 'http://ns.adobe.com/xap/1.0/')) {
          return true;
        }
      }
      pos += length;
    }
    return false;
  }

  static bool _pngHasMetadata(Uint8List bytes) {
    var pos = 8;
    while (pos + 12 <= bytes.length) {
      final length =
          ((bytes[pos] << 24) |
              (bytes[pos + 1] << 16) |
              (bytes[pos + 2] << 8) |
              bytes[pos + 3]) &
          0xFFFFFFFF;
      final type = String.fromCharCodes(bytes, pos + 4, pos + 8);
      if (type == 'eXIf' ||
          type == 'tEXt' ||
          type == 'iTXt' ||
          type == 'zTXt' ||
          type == 'tIME') {
        return true;
      }
      if (type == 'IEND') {
        return false;
      }
      pos += 12 + length;
    }
    return false;
  }

  static bool _webpHasMetadata(Uint8List bytes) {
    var pos = 12;
    while (pos + 8 <= bytes.length) {
      final fourcc = String.fromCharCodes(bytes, pos, pos + 4);
      if (fourcc == 'EXIF' || fourcc == 'XMP ') {
        return true;
      }
      final size =
          (bytes[pos + 4] |
              (bytes[pos + 5] << 8) |
              (bytes[pos + 6] << 16) |
              (bytes[pos + 7] << 24)) &
          0xFFFFFFFF;
      final padded = size.isOdd ? size + 1 : size;
      pos += 8 + padded;
    }
    return false;
  }

  static bool _startsWith(Uint8List data, List<int> prefix) {
    if (data.length < prefix.length) {
      return false;
    }
    for (var i = 0; i < prefix.length; i++) {
      if (data[i] != prefix[i]) {
        return false;
      }
    }
    return true;
  }

  static bool _startsWithAscii(Uint8List data, String prefix) {
    final expected = ascii.encode(prefix);
    return _startsWith(data, expected);
  }
}

/// Генератор превью и пакетной обработки изображений.
class MediaDerivativesService {
  MediaDerivativesService({DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;

  /// Генерирует превью из байтов изображения (360px по умолчанию, WebP q75).
  ImageDerivativeResult generateThumbnail(
    Uint8List bytes, {
    PreviewOptions options = const PreviewOptions(),
  }) {
    options.validate();
    if (bytes.isEmpty) {
      throw ArgumentError.value(bytes, 'bytes', 'Пустой буфер изображения');
    }
    final hadMetadata = ImageMetadataInspector.hasMetadataMarkers(bytes);
    final decoded = img.decodeImage(bytes);
    if (decoded == null) {
      throw const FormatException('Не удалось декодировать изображение');
    }
    final sourceWidth = decoded.width;
    final sourceHeight = decoded.height;
    var working = img.bakeOrientation(decoded);
    working.exif = img.ExifData();
    working.iccProfile = null;
    final maxSide = math.max(working.width, working.height);
    var targetWidth = working.width;
    var targetHeight = working.height;
    if (maxSide > options.maxDimension ||
        (options.allowUpscale && maxSide < options.maxDimension)) {
      final scale = options.maxDimension / maxSide;
      targetWidth = math.max(1, (working.width * scale).round());
      targetHeight = math.max(1, (working.height * scale).round());
    }
    if (targetWidth != working.width || targetHeight != working.height) {
      working = img.copyResize(
        working,
        width: targetWidth,
        height: targetHeight,
        interpolation: img.Interpolation.average,
      );
    }
    working.exif = img.ExifData();
    working.iccProfile = null;
    final Uint8List encoded;
    switch (options.format) {
      case PreviewFormat.webp:
        final prepared = working.convert(format: img.Format.uint8);
        prepared.exif = img.ExifData();
        prepared.iccProfile = null;
        encoded = img.encodeWebP(
          prepared,
          lossless: false,
          quality: options.quality,
          method: 4,
          singleFrame: true,
        );
        break;
      case PreviewFormat.jpeg:
        final prepared = working.convert(
          format: img.Format.uint8,
          numChannels: 3,
        );
        prepared.exif = img.ExifData();
        prepared.iccProfile = null;
        encoded = img.encodeJpg(
          prepared,
          quality: options.quality,
          chroma: img.JpegChroma.yuv420,
        );
        break;
      case PreviewFormat.png:
        final prepared = working.convert(format: img.Format.uint8);
        prepared.exif = img.ExifData();
        prepared.iccProfile = null;
        encoded = img.encodePng(prepared, singleFrame: true);
        break;
    }
    final Uint8List resultBytes;
    if (options.stripMetadata) {
      final sanitized = ExifSanitizer.sanitizeBytes(encoded);
      if (ImageMetadataInspector.hasMetadataMarkers(sanitized) ||
          ExifSanitizer.hasExifGps(sanitized)) {
        throw StateError('В превью остались метаданные EXIF/XMP/GPS');
      }
      resultBytes = sanitized;
    } else {
      resultBytes = encoded;
    }
    return ImageDerivativeResult(
      bytes: resultBytes,
      width: working.width,
      height: working.height,
      sourceWidth: sourceWidth,
      sourceHeight: sourceHeight,
      format: options.format,
      quality: options.quality,
      hadMetadata: hadMetadata,
      metadataStripped: options.stripMetadata,
    );
  }

  /// Генерирует превью файла и атомарно записывает его в [output].
  Future<ImageDerivativeResult> generateThumbnailFile(
    File input,
    File output, {
    PreviewOptions options = const PreviewOptions(),
    int maxInputBytes = 128 * 1024 * 1024,
  }) async {
    options.validate();
    if (maxInputBytes <= 0) {
      throw ArgumentError.value(
        maxInputBytes,
        'maxInputBytes',
        'Лимит входного файла должен быть > 0',
      );
    }
    final inputStat = await input.stat();
    if (inputStat.type != FileSystemEntityType.file) {
      throw FileSystemException('Исходный файл не найден', input.path);
    }
    if (inputStat.size <= 0) {
      throw FormatException('Пустой исходный файл: ${input.path}');
    }
    if (inputStat.size > maxInputBytes) {
      throw FormatException(
        'Файл ${input.path} превышает лимит $maxInputBytes байт',
      );
    }
    final bytes = await input.readAsBytes();
    final result = generateThumbnail(bytes, options: options);
    await _writeAtomically(output, result.bytes);
    return result;
  }

  /// Пакетная обработка с ограничением параллелизма.
  Future<BatchDerivativeReport> generateBatch(
    List<DerivativeJob> jobs, {
    int concurrency = 2,
    void Function(int completed, int total, String jobId)? onProgress,
    int maxInputBytes = 128 * 1024 * 1024,
  }) async {
    if (concurrency < 1 || concurrency > 16) {
      throw ArgumentError.value(
        concurrency,
        'concurrency',
        'concurrency должен быть в диапазоне 1..16',
      );
    }
    if (jobs.isEmpty) {
      return const BatchDerivativeReport(
        total: 0,
        succeeded: 0,
        failed: 0,
        results: <DerivativeJobResult>[],
      );
    }
    final results = List<DerivativeJobResult?>.filled(jobs.length, null);
    var nextIndex = 0;
    var completed = 0;
    Future<void> worker() async {
      while (true) {
        final index = nextIndex;
        nextIndex++;
        if (index >= jobs.length) {
          return;
        }
        final job = jobs[index];
        DerivativeJobResult outcome;
        try {
          final result = await generateThumbnailFile(
            job.input,
            job.output,
            options: job.options,
            maxInputBytes: maxInputBytes,
          );
          outcome = DerivativeJobResult(id: job.id, ok: true, result: result);
        } catch (error) {
          outcome = DerivativeJobResult(id: job.id, ok: false, error: '$error');
        }
        results[index] = outcome;
        completed++;
        onProgress?.call(completed, jobs.length, job.id);
      }
    }

    final workers = <Future<void>>[
      for (var i = 0; i < math.min(concurrency, jobs.length); i++) worker(),
    ];
    await Future.wait(workers);
    final finalResults = <DerivativeJobResult>[
      for (final result in results) result!,
    ];
    final succeeded = finalResults.where((result) => result.ok).length;
    return BatchDerivativeReport(
      total: jobs.length,
      succeeded: succeeded,
      failed: jobs.length - succeeded,
      results: List<DerivativeJobResult>.unmodifiable(finalResults),
    );
  }

  Future<void> _writeAtomically(File output, Uint8List bytes) async {
    final parent = output.parent;
    if (!await parent.exists()) {
      await parent.create(recursive: true);
    }
    final temp = File('${output.path}.tmp_${_clock().microsecondsSinceEpoch}');
    try {
      await temp.writeAsBytes(bytes, flush: true);
      if (await output.exists()) {
        await output.delete();
      }
      await temp.rename(output.path);
    } catch (_) {
      try {
        if (await temp.exists()) {
          await temp.delete();
        }
      } catch (_) {
        // Игнорируем ошибку очистки временного файла.
      }
      rethrow;
    }
  }
}

// ---------------------------------------------------------------------------
// Контроль качества и перцептивные хеши
// ---------------------------------------------------------------------------

/// Пороговые значения оценки качества кадра.
class QualityThresholds {
  const QualityThresholds({
    this.minSharpness = 100.0,
    this.minMeanLuminance = 40.0,
    this.maxMeanLuminance = 235.0,
  });

  /// Минимальная дисперсия лапласиана (резкость).
  final double minSharpness;

  /// Минимальная средняя яркость (0..255).
  final double minMeanLuminance;

  /// Максимальная средняя яркость (0..255).
  final double maxMeanLuminance;
}

/// Проблемы качества изображения.
enum QualityIssue { blurry, dark, overexposed, eyesClosed }

/// Результат оценки качества изображения.
class QualityAssessment {
  const QualityAssessment({
    required this.laplacianVariance,
    required this.meanLuminance,
    required this.qualityScore,
    required this.issues,
    required this.eyesOpen,
  });

  final double laplacianVariance;
  final double meanLuminance;

  /// Итоговая оценка 0..1 (чем больше, тем лучше).
  final double qualityScore;
  final Set<QualityIssue> issues;
  final bool? eyesOpen;

  bool get isBlurry => issues.contains(QualityIssue.blurry);
  bool get isDark => issues.contains(QualityIssue.dark);
  bool get isOverexposed => issues.contains(QualityIssue.overexposed);
  bool get isEyesClosed => issues.contains(QualityIssue.eyesClosed);
}

/// Анализ резкости (Laplacian variance), яркости и открытых глаз.
class ImageQualityAnalyzer {
  ImageQualityAnalyzer._();

  /// Оценивает изображение; `eyesOpen` передаётся от детектора лиц.
  static QualityAssessment analyze(
    img.Image image, {
    bool? eyesOpen,
    QualityThresholds thresholds = const QualityThresholds(),
  }) {
    if (image.width < 3 || image.height < 3) {
      throw ArgumentError('Изображение слишком маленькое для оценки качества');
    }
    final width = image.width;
    final height = image.height;
    final luminance = Float64List(width * height);
    var sum = 0.0;
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final pixel = image.getPixel(x, y);
        final value =
            0.299 * pixel.r.toDouble() +
            0.587 * pixel.g.toDouble() +
            0.114 * pixel.b.toDouble();
        luminance[y * width + x] = value;
        sum += value;
      }
    }
    final mean = sum / (width * height);
    var lapSum = 0.0;
    var lapSquareSum = 0.0;
    var count = 0;
    for (var y = 1; y < height - 1; y++) {
      for (var x = 1; x < width - 1; x++) {
        final index = y * width + x;
        final lap =
            4.0 * luminance[index] -
            luminance[index - 1] -
            luminance[index + 1] -
            luminance[index - width] -
            luminance[index + width];
        lapSum += lap;
        lapSquareSum += lap * lap;
        count++;
      }
    }
    final lapMean = count == 0 ? 0.0 : lapSum / count;
    final variance = count == 0
        ? 0.0
        : math.max(0.0, lapSquareSum / count - lapMean * lapMean);
    final issues = <QualityIssue>{};
    if (variance < thresholds.minSharpness) {
      issues.add(QualityIssue.blurry);
    }
    if (mean < thresholds.minMeanLuminance) {
      issues.add(QualityIssue.dark);
    }
    if (mean > thresholds.maxMeanLuminance) {
      issues.add(QualityIssue.overexposed);
    }
    if (eyesOpen == false) {
      issues.add(QualityIssue.eyesClosed);
    }
    final sharpnessRef = math.max(1.0, thresholds.minSharpness);
    final sharpnessScore = (variance / (variance + sharpnessRef)).clamp(
      0.0,
      1.0,
    );
    final brightnessScore = (1.0 - (mean - 128.0).abs() / 128.0).clamp(
      0.0,
      1.0,
    );
    final eyesScore = eyesOpen == false ? 0.3 : (eyesOpen == true ? 1.0 : 0.8);
    final score =
        (0.55 * sharpnessScore + 0.30 * brightnessScore + 0.15 * eyesScore)
            .clamp(0.0, 1.0);
    return QualityAssessment(
      laplacianVariance: variance,
      meanLuminance: mean,
      qualityScore: score,
      issues: Set<QualityIssue>.unmodifiable(issues),
      eyesOpen: eyesOpen,
    );
  }
}

/// Перцептивный хеш (average hash + dHash, 64 бита каждый).
class PerceptualHash {
  const PerceptualHash({required this.aHash, required this.dHash});

  final int aHash;
  final int dHash;

  /// Расстояние Хэмминга между average hash.
  int aHashDistance(PerceptualHash other) =>
      hammingDistance(aHash, other.aHash);

  /// Расстояние Хэмминга между dHash.
  int dHashDistance(PerceptualHash other) =>
      hammingDistance(dHash, other.dHash);

  /// Число различающихся битов двух 64-битных значений.
  static int hammingDistance(int a, int b) {
    var value = a ^ b;
    var count = 0;
    for (var i = 0; i < 64; i++) {
      count += value & 1;
      value = value >>> 1;
    }
    return count;
  }
}

/// Вычисление перцептивных хешей изображений.
class PerceptualHasher {
  PerceptualHasher._();

  /// Строит average hash (8×8) и dHash (9×8) по изображению.
  static PerceptualHash compute(img.Image image) {
    if (image.width < 1 || image.height < 1) {
      throw ArgumentError('Пустое изображение');
    }
    final small = img.copyResize(
      image,
      width: 9,
      height: 8,
      interpolation: img.Interpolation.average,
    );
    double lum(int x, int y) {
      final pixel = small.getPixel(x, y);
      return 0.299 * pixel.r + 0.587 * pixel.g + 0.114 * pixel.b;
    }

    final avgValues = <double>[];
    for (var y = 0; y < 8; y++) {
      for (var x = 0; x < 8; x++) {
        avgValues.add(lum(x, y));
      }
    }
    final mean = avgValues.reduce((a, b) => a + b) / avgValues.length;
    var aHash = 0;
    for (var i = 0; i < 64; i++) {
      if (avgValues[i] > mean) {
        aHash |= 1 << i;
      }
    }
    var dHash = 0;
    var bit = 0;
    for (var y = 0; y < 8; y++) {
      for (var x = 0; x < 8; x++) {
        if (lum(x, y) > lum(x + 1, y)) {
          dHash |= 1 << bit;
        }
        bit++;
      }
    }
    return PerceptualHash(aHash: aHash, dHash: dHash);
  }
}

/// Кандидат для дедупликации серии/дублей.
class DedupItem {
  const DedupItem({
    required this.id,
    required this.hash,
    required this.qualityScore,
    required this.width,
    required this.height,
    this.eyesOpen,
  });

  final String id;
  final PerceptualHash hash;
  final double qualityScore;
  final int width;
  final int height;
  final bool? eyesOpen;

  int get pixels => width * height;
}

/// Группа похожих кадров с выбранным лучшим.
class DedupGroup {
  const DedupGroup({required this.items, required this.bestId});

  final List<DedupItem> items;
  final String bestId;

  List<String> get duplicateIds => <String>[
    for (final item in items)
      if (item.id != bestId) item.id,
  ];
}

/// Итог дедупликации серии.
class DedupResult {
  const DedupResult({required this.groups, required this.bestIds});

  final List<DedupGroup> groups;
  final List<String> bestIds;

  List<String> get duplicateIds => <String>[
    for (final group in groups) ...group.duplicateIds,
  ];
}

/// Дедупликация серий по перцептивному хешу и качеству.
class DeduplicationService {
  DeduplicationService._();

  /// Группирует похожие кадры (объединение по близости хешей) и выбирает
  /// лучший кадр в каждой группе по качеству/глазам/разрешению.
  static DedupResult deduplicate(
    List<DedupItem> items, {
    int maxAHashDistance = 8,
    int maxDHashDistance = 10,
  }) {
    if (maxAHashDistance < 0 || maxAHashDistance > 64) {
      throw ArgumentError.value(
        maxAHashDistance,
        'maxAHashDistance',
        'Дистанция должна быть 0..64',
      );
    }
    if (maxDHashDistance < 0 || maxDHashDistance > 64) {
      throw ArgumentError.value(
        maxDHashDistance,
        'maxDHashDistance',
        'Дистанция должна быть 0..64',
      );
    }
    if (items.isEmpty) {
      return const DedupResult(groups: <DedupGroup>[], bestIds: <String>[]);
    }
    final ids = <String>{};
    for (final item in items) {
      if (item.id.trim().isEmpty) {
        throw ArgumentError('Пустой id элемента дедупликации');
      }
      if (!ids.add(item.id)) {
        throw ArgumentError('Дублирующийся id элемента: ${item.id}');
      }
    }
    final parent = List<int>.generate(items.length, (index) => index);
    int find(int value) {
      var root = value;
      while (parent[root] != root) {
        root = parent[root];
      }
      var current = value;
      while (parent[current] != root) {
        final next = parent[current];
        parent[current] = root;
        current = next;
      }
      return root;
    }

    void union(int a, int b) {
      final rootA = find(a);
      final rootB = find(b);
      if (rootA != rootB) {
        parent[rootB] = rootA;
      }
    }

    for (var i = 0; i < items.length; i++) {
      for (var j = i + 1; j < items.length; j++) {
        final aDist = items[i].hash.aHashDistance(items[j].hash);
        final dDist = items[i].hash.dHashDistance(items[j].hash);
        if (aDist <= maxAHashDistance && dDist <= maxDHashDistance) {
          union(i, j);
        }
      }
    }
    final grouped = <int, List<int>>{};
    for (var i = 0; i < items.length; i++) {
      grouped.putIfAbsent(find(i), () => <int>[]).add(i);
    }
    final groups = <DedupGroup>[];
    final bestIds = <String>[];
    for (final indexes in grouped.values) {
      final groupItems = <DedupItem>[for (final index in indexes) items[index]];
      groupItems.sort((a, b) {
        final byQuality = b.qualityScore.compareTo(a.qualityScore);
        if (byQuality != 0) {
          return byQuality;
        }
        final aEyes = a.eyesOpen == true ? 1 : 0;
        final bEyes = b.eyesOpen == true ? 1 : 0;
        if (aEyes != bEyes) {
          return bEyes.compareTo(aEyes);
        }
        final byPixels = b.pixels.compareTo(a.pixels);
        if (byPixels != 0) {
          return byPixels;
        }
        return a.id.compareTo(b.id);
      });
      final best = groupItems.first;
      bestIds.add(best.id);
      groups.add(DedupGroup(items: groupItems, bestId: best.id));
    }
    groups.sort((a, b) {
      final bestA = a.items.firstWhere((item) => item.id == a.bestId);
      final bestB = b.items.firstWhere((item) => item.id == b.bestId);
      final byQuality = bestB.qualityScore.compareTo(bestA.qualityScore);
      return byQuality != 0 ? byQuality : a.bestId.compareTo(b.bestId);
    });
    bestIds
      ..clear()
      ..addAll(groups.map((group) => group.bestId));
    return DedupResult(
      groups: List<DedupGroup>.unmodifiable(groups),
      bestIds: List<String>.unmodifiable(bestIds),
    );
  }
}

// ---------------------------------------------------------------------------
// Видео-превью (FFmpeg)
// ---------------------------------------------------------------------------

/// Ошибка извлечения видео-превью/недоступности FFmpeg.
class VideoPreviewException implements Exception {
  const VideoPreviewException(this.message);

  final String message;

  @override
  String toString() => 'VideoPreviewException: $message';
}

/// Результат статичного видео-превью.
class VideoPreviewResult {
  const VideoPreviewResult({
    required this.outputPath,
    required this.bytesWritten,
    required this.positionMs,
    required this.format,
  });

  final String outputPath;
  final int bytesWritten;
  final int positionMs;
  final PreviewFormat format;
}

/// Результат 4-секундного анимированного видео-превью.
class AnimatedVideoPreviewResult {
  const AnimatedVideoPreviewResult({
    required this.outputPath,
    required this.bytesWritten,
    required this.durationMs,
    required this.fps,
    required this.format,
  });

  final String outputPath;
  final int bytesWritten;
  final int durationMs;
  final int fps;
  final AnimatedPreviewFormat format;
}

/// Контракт извлечения видео-превью.
abstract class VideoPreviewExtractor {
  /// Максимальная длительность анимированного превью — 4 секунды.
  static const Duration maxAnimatedDuration = Duration(seconds: 4);

  /// Извлекает один кадр в [output].
  Future<VideoPreviewResult> extractStillPreview(
    File input,
    File output, {
    Duration position = const Duration(seconds: 1),
    int maxDimension = 360,
    int quality = 75,
    PreviewFormat format = PreviewFormat.webp,
  });

  /// Извлекает анимированное превью длительностью до 4 секунд.
  Future<AnimatedVideoPreviewResult> extractAnimatedPreview(
    File input,
    File output, {
    Duration start = Duration.zero,
    Duration duration = const Duration(seconds: 4),
    int maxDimension = 360,
    int fps = 12,
    int quality = 60,
    AnimatedPreviewFormat format = AnimatedPreviewFormat.webp,
  });
}

/// Запуск FFmpeg без shell; подменяется в тестах.
typedef FfmpegRunner = Future<ProcessResult> Function(
  List<String> arguments,
  Duration timeout,
);

/// Реализация [VideoPreviewExtractor] поверх процесса FFmpeg.
///
/// Аргументы передаются списком в `Process.start(..., runInShell: false)` —
/// shell не используется, поэтому метасимволы путей не интерпретируются.
/// Пути валидируются (существование файла, запрет `-`-префикса, NUL/переводов
/// строк, соответствие расширения формату). Таймаут убивает процесс.
class FfmpegVideoPreviewExtractor implements VideoPreviewExtractor {
  FfmpegVideoPreviewExtractor({
    this.ffmpegPath = 'ffmpeg',
    this.timeout = const Duration(seconds: 30),
    this.maxOutputBytes = 64 * 1024 * 1024,
    FfmpegRunner? runner,
  }) : _runner = runner {
    final executable = ffmpegPath.trim();
    if (executable.isEmpty) {
      throw ArgumentError.value(
        ffmpegPath,
        'ffmpegPath',
        'Пустой путь к FFmpeg',
      );
    }
    if (executable.contains('\u0000') ||
        executable.contains('\n') ||
        executable.contains('\r')) {
      throw ArgumentError.value(
        ffmpegPath,
        'ffmpegPath',
        'Недопустимые символы',
      );
    }
    if (timeout <= Duration.zero) {
      throw ArgumentError.value(timeout, 'timeout', 'Таймаут должен быть > 0');
    }
    if (maxOutputBytes <= 0) {
      throw ArgumentError.value(
        maxOutputBytes,
        'maxOutputBytes',
        'Лимит должен быть > 0',
      );
    }
  }

  final String ffmpegPath;
  final Duration timeout;
  final int maxOutputBytes;
  final FfmpegRunner? _runner;

  @override
  Future<VideoPreviewResult> extractStillPreview(
    File input,
    File output, {
    Duration position = const Duration(seconds: 1),
    int maxDimension = 360,
    int quality = 75,
    PreviewFormat format = PreviewFormat.webp,
  }) async {
    if (position < Duration.zero) {
      throw ArgumentError.value(
        position,
        'position',
        'Позиция не может быть < 0',
      );
    }
    _validateCommon(maxDimension: maxDimension, quality: quality);
    final inputPath = await _validateInput(input);
    final outputPath = await _validateOutput(
      output,
      allowedExtensions: <String>[
        format.extension,
        if (format == PreviewFormat.jpeg) '.jpeg',
      ],
    );
    final arguments = <String>[
      '-hide_banner',
      '-loglevel',
      'error',
      '-y',
      '-ss',
      _seconds(position),
      '-i',
      inputPath,
      '-frames:v',
      '1',
      '-vf',
      'scale=$maxDimension:$maxDimension:force_original_aspect_ratio=decrease',
      if (format == PreviewFormat.jpeg) ...<String>[
        '-q:v',
        _jpegQuality(quality),
      ],
      if (format == PreviewFormat.webp) ...<String>[
        '-c:v',
        'libwebp',
        '-quality',
        '$quality',
      ],
      outputPath,
    ];
    final result = await _runFfmpeg(arguments);
    final bytesWritten = await _verifyOutput(outputPath, result);
    return VideoPreviewResult(
      outputPath: outputPath,
      bytesWritten: bytesWritten,
      positionMs: position.inMilliseconds,
      format: format,
    );
  }

  @override
  Future<AnimatedVideoPreviewResult> extractAnimatedPreview(
    File input,
    File output, {
    Duration start = Duration.zero,
    Duration duration = const Duration(seconds: 4),
    int maxDimension = 360,
    int fps = 12,
    int quality = 60,
    AnimatedPreviewFormat format = AnimatedPreviewFormat.webp,
  }) async {
    if (start < Duration.zero) {
      throw ArgumentError.value(start, 'start', 'Начало не может быть < 0');
    }
    if (duration <= Duration.zero) {
      throw ArgumentError.value(
        duration,
        'duration',
        'Длительность должна быть > 0',
      );
    }
    if (duration > VideoPreviewExtractor.maxAnimatedDuration) {
      throw ArgumentError.value(
        duration,
        'duration',
        'Анимированное превью не может быть длиннее 4 секунд',
      );
    }
    _validateCommon(maxDimension: maxDimension, quality: quality);
    if (fps < 1 || fps > 30) {
      throw ArgumentError.value(fps, 'fps', 'fps должен быть 1..30');
    }
    final inputPath = await _validateInput(input);
    final outputPath = await _validateOutput(
      output,
      allowedExtensions: <String>[format.extension],
    );
    final arguments = <String>[
      '-hide_banner',
      '-loglevel',
      'error',
      '-y',
      '-ss',
      _seconds(start),
      '-i',
      inputPath,
      '-t',
      _seconds(duration),
      '-vf',
      'fps=$fps,scale=$maxDimension:$maxDimension:'
          'force_original_aspect_ratio=decrease',
      if (format == AnimatedPreviewFormat.webp) ...<String>[
        '-c:v',
        'libwebp_anim',
        '-loop',
        '0',
        '-quality',
        '$quality',
      ] else ...<String>['-loop', '0'],
      outputPath,
    ];
    final result = await _runFfmpeg(arguments);
    final bytesWritten = await _verifyOutput(outputPath, result);
    return AnimatedVideoPreviewResult(
      outputPath: outputPath,
      bytesWritten: bytesWritten,
      durationMs: duration.inMilliseconds,
      fps: fps,
      format: format,
    );
  }

  void _validateCommon({required int maxDimension, required int quality}) {
    if (maxDimension < 16 || maxDimension > 4096) {
      throw ArgumentError.value(
        maxDimension,
        'maxDimension',
        'maxDimension должен быть 16..4096',
      );
    }
    if (quality < 1 || quality > 100) {
      throw ArgumentError.value(
        quality,
        'quality',
        'quality должен быть 1..100',
      );
    }
  }

  Future<String> _validateInput(File input) async {
    final normalized = _validateRawPath(input.path, label: 'input');
    final stat = await File(normalized).stat();
    if (stat.type != FileSystemEntityType.file) {
      throw VideoPreviewException('Входной файл не найден: $normalized');
    }
    if (stat.size <= 0) {
      throw VideoPreviewException('Входной файл пуст: $normalized');
    }
    return normalized;
  }

  Future<String> _validateOutput(
    File output, {
    required List<String> allowedExtensions,
  }) async {
    final normalized = _validateRawPath(output.path, label: 'output');
    final extension = p.extension(normalized).toLowerCase();
    if (!allowedExtensions.contains(extension)) {
      throw ArgumentError.value(
        output.path,
        'output',
        'Ожидаемое расширение: ${allowedExtensions.join(', ')}',
      );
    }
    final entityType = await FileSystemEntity.type(normalized);
    if (entityType == FileSystemEntityType.directory) {
      throw ArgumentError.value(
        output.path,
        'output',
        'Путь является каталогом',
      );
    }
    final parent = Directory(p.dirname(normalized));
    if (!await parent.exists()) {
      await parent.create(recursive: true);
    }
    if (entityType == FileSystemEntityType.file) {
      await File(normalized).delete();
    }
    return normalized;
  }

  String _validateRawPath(String raw, {required String label}) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError.value(raw, label, 'Путь не должен быть пустым');
    }
    if (trimmed.contains('\u0000') ||
        trimmed.contains('\n') ||
        trimmed.contains('\r')) {
      throw ArgumentError.value(
        raw,
        label,
        'Путь содержит управляющие символы',
      );
    }
    if (trimmed.startsWith('-')) {
      throw ArgumentError.value(
        raw,
        label,
        'Путь не должен начинаться с дефиса (инъекция опций FFmpeg)',
      );
    }
    return p.normalize(trimmed);
  }

  Future<ProcessResult> _runFfmpeg(List<String> arguments) async {
    final custom = _runner;
    try {
      final result = custom != null
          ? await custom(arguments, timeout)
          : await _defaultRun(arguments);
      if (result.exitCode != 0) {
        final stderrText = '${result.stderr}'.trim();
        final tail = stderrText.length > 400
            ? stderrText.substring(stderrText.length - 400)
            : stderrText;
        throw VideoPreviewException(
          'FFmpeg завершился с кодом ${result.exitCode}: $tail',
        );
      }
      return result;
    } on VideoPreviewException {
      rethrow;
    } on TimeoutException {
      throw VideoPreviewException(
        'FFmpeg превысил таймаут ${timeout.inSeconds} с',
      );
    } on ProcessException catch (error) {
      throw VideoPreviewException('FFmpeg недоступен ($ffmpegPath): $error');
    }
  }

  Future<ProcessResult> _defaultRun(List<String> arguments) async {
    final process = await Process.start(
      ffmpegPath,
      arguments,
      runInShell: false,
    );
    final stdoutFuture = process.stdout.transform(utf8.decoder).join();
    final stderrFuture = process.stderr.transform(utf8.decoder).join();
    int exitCode;
    try {
      exitCode = await process.exitCode.timeout(timeout);
    } on TimeoutException {
      process.kill(ProcessSignal.sigkill);
      rethrow;
    }
    final out = await stdoutFuture;
    final err = await stderrFuture;
    return ProcessResult(process.pid, exitCode, out, err);
  }

  Future<int> _verifyOutput(String outputPath, ProcessResult result) async {
    final file = File(outputPath);
    if (!await file.exists()) {
      final stderrText = '${result.stderr}'.trim();
      throw VideoPreviewException(
        'FFmpeg не создал выходной файл $outputPath: $stderrText',
      );
    }
    final length = await file.length();
    if (length <= 0) {
      throw VideoPreviewException('FFmpeg создал пустой файл $outputPath');
    }
    if (length > maxOutputBytes) {
      await file.delete();
      throw VideoPreviewException(
        'Видео-превью превышает лимит $maxOutputBytes байт',
      );
    }
    return length;
  }

  static String _seconds(Duration value) {
    final seconds = value.inMicroseconds / Duration.microsecondsPerSecond;
    return seconds.toStringAsFixed(3);
  }

  static String _jpegQuality(int quality) {
    // FFmpeg qscale 2..31 (меньше — лучше); инвертируем 1..100.
    final q = (31 - ((quality - 1) * 29 / 99).round()).clamp(2, 31);
    return '$q';
  }
}
