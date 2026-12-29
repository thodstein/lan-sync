import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lan_sync/sync/media/exif_sanitizer.dart';
import 'package:lan_sync/v2/media/media_derivatives_service.dart';

img.Image _patternImage({int width = 800, int height = 600}) {
  final image = img.Image(width: width, height: height);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final block = ((x ~/ 24) + (y ~/ 24)).isEven;
      final r = block ? (x * 255 ~/ width) : 40 + (y * 120 ~/ height);
      final g = block ? 60 + (y * 150 ~/ height) : 30 + ((x + y) % 180);
      final b = ((x * 3 + y * 5) % 256);
      image.setPixelRgb(x, y, r, g, b);
    }
  }
  return image;
}

img.Image _stripeImage({int width = 240, int height = 180}) {
  final image = img.Image(width: width, height: height);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final dx = x - width / 2;
      final dy = y - height / 2;
      final circle = dx * dx + dy * dy < 2500 ? 255 : 0;
      final stripe = (y ~/ 20).isEven ? 180 : 40;
      image.setPixelRgb(x, y, circle, stripe, 255 - circle);
    }
  }
  return image;
}

Uint8List _injectJpegApp1(Uint8List jpeg, List<int> payload) {
  final length = payload.length + 2;
  final segment = <int>[
    0xFF,
    0xE1,
    (length >> 8) & 0xFF,
    length & 0xFF,
    ...payload,
  ];
  return Uint8List.fromList(<int>[
    ...jpeg.sublist(0, 2),
    ...segment,
    ...jpeg.sublist(2),
  ]);
}

void main() {
  group('MediaDerivativesService: превью 360px', () {
    final service = MediaDerivativesService(
      clock: () => DateTime.utc(2026, 1, 1),
    );
    late Uint8List sourceJpeg;
    late img.Image sourceImage;

    setUpAll(() {
      sourceImage = _patternImage();
      sourceJpeg = Uint8List.fromList(img.encodeJpg(sourceImage, quality: 92));
    });

    test('WebP q75 360px (реальный lossy WebP, не имитация)', () {
      final result = service.generateThumbnail(sourceJpeg);
      expect(result.format, PreviewFormat.webp);
      expect(result.width, 360);
      expect(result.height, 270);
      expect(result.sourceWidth, 800);
      expect(result.sourceHeight, 600);
      expect(result.quality, 75);
      expect(result.metadataStripped, isTrue);
      expect(result.hadMetadata, isFalse);
      expect(result.sizeBytes, greaterThan(100));
      expect(result.bytes.length, result.sizeBytes);
      expect(ExifSanitizer.isWebp(result.bytes), isTrue);
      expect(ImageMetadataInspector.hasMetadataMarkers(result.bytes), isFalse);
      expect(ExifSanitizer.hasExifGps(result.bytes), isFalse);
      final decoded = img.decodeImage(result.bytes);
      expect(decoded, isNotNull);
      expect(decoded!.width, 360);
      expect(decoded.height, 270);
      expect(PreviewFormat.webp.extension, '.webp');
      expect(PreviewFormat.webp.mimeType, 'image/webp');
    });

    test('JPEG q75/q60 и PNG кодируются реально', () {
      final jpeg75 = service.generateThumbnail(
        sourceJpeg,
        options: const PreviewOptions(format: PreviewFormat.jpeg, quality: 75),
      );
      expect(ExifSanitizer.isJpeg(jpeg75.bytes), isTrue);
      expect(ImageMetadataInspector.hasMetadataMarkers(jpeg75.bytes), isFalse);
      final decodedJpeg = img.decodeImage(jpeg75.bytes)!;
      expect(decodedJpeg.width, 360);
      expect(decodedJpeg.height, 270);
      final jpeg60 = service.generateThumbnail(
        sourceJpeg,
        options: const PreviewOptions(format: PreviewFormat.jpeg, quality: 60),
      );
      expect(jpeg60.sizeBytes, lessThanOrEqualTo(jpeg75.sizeBytes));
      expect(jpeg60.quality, 60);

      final png = service.generateThumbnail(
        sourceJpeg,
        options: const PreviewOptions(format: PreviewFormat.png),
      );
      expect(ExifSanitizer.isPng(png.bytes), isTrue);
      expect(ImageMetadataInspector.hasMetadataMarkers(png.bytes), isFalse);
      final decodedPng = img.decodeImage(png.bytes)!;
      expect(decodedPng.width, 360);
      expect(decodedPng.height, 270);
      final webp60 = service.generateThumbnail(
        sourceJpeg,
        options: const PreviewOptions(quality: 60),
      );
      expect(webp60.quality, 60);
      expect(ExifSanitizer.isWebp(webp60.bytes), isTrue);
    });

    test('маленькое изображение не апскейлится без allowUpscale', () {
      final small = img.encodePng(img.Image(width: 200, height: 100));
      final result = service.generateThumbnail(
        Uint8List.fromList(small),
        options: const PreviewOptions(format: PreviewFormat.jpeg),
      );
      expect(result.width, 200);
      expect(result.height, 100);
      final upscaled = service.generateThumbnail(
        Uint8List.fromList(small),
        options: const PreviewOptions(
          format: PreviewFormat.jpeg,
          allowUpscale: true,
        ),
      );
      expect(upscaled.width, 360);
      expect(upscaled.height, 180);
    });

    test('EXIF/XMP вырезаются перекодированием, orientation применяется', () {
      final exifPayload = <int>[
        0x45,
        0x78,
        0x69,
        0x66,
        0,
        0, // Exif\0\0
        0x4D,
        0x4D,
        0,
        0x2A,
        0,
        0,
        0,
        8,
        0,
        0,
        0,
        0,
        0,
        0,
        0,
        0,
      ];
      final withExif = _injectJpegApp1(sourceJpeg, exifPayload);
      expect(ImageMetadataInspector.hasMetadataMarkers(withExif), isTrue);
      final result = service.generateThumbnail(withExif);
      expect(result.hadMetadata, isTrue);
      expect(result.metadataStripped, isTrue);
      expect(ImageMetadataInspector.hasMetadataMarkers(result.bytes), isFalse);
      expect(ExifSanitizer.hasExifGps(result.bytes), isFalse);
      expect(ExifSanitizer.sanitizeBytes(result.bytes), result.bytes);

      final xmpPayload = <int>[
        ...'http://ns.adobe.com/xap/1.0/\u0000'.codeUnits,
        ...'<x:xmpmeta xmlns:x="adobe:ns:meta/"/>'.codeUnits,
      ];
      final withXmp = _injectJpegApp1(sourceJpeg, xmpPayload);
      expect(ImageMetadataInspector.hasMetadataMarkers(withXmp), isTrue);
      final xmpResult = service.generateThumbnail(
        withXmp,
        options: const PreviewOptions(format: PreviewFormat.jpeg),
      );
      expect(xmpResult.hadMetadata, isTrue);
      expect(
        ImageMetadataInspector.hasMetadataMarkers(xmpResult.bytes),
        isFalse,
      );

      final oriented = img.Image.from(_patternImage(width: 400, height: 300));
      oriented.exif.imageIfd.orientation = 6;
      final orientedBytes = Uint8List.fromList(img.encodeJpg(oriented));
      expect(ImageMetadataInspector.hasMetadataMarkers(orientedBytes), isTrue);
      final baked = service.generateThumbnail(orientedBytes);
      expect(baked.width, 270);
      expect(baked.height, 360);
      expect(ImageMetadataInspector.hasMetadataMarkers(baked.bytes), isFalse);
    });

    test('валидация опций и повреждённых данных', () {
      expect(
        () => service.generateThumbnail(Uint8List(0)),
        throwsArgumentError,
      );
      expect(
        () => service.generateThumbnail(Uint8List.fromList(<int>[1, 2, 3, 4])),
        throwsFormatException,
      );
      expect(
        () => service.generateThumbnail(
          sourceJpeg,
          options: const PreviewOptions(maxDimension: 8),
        ),
        throwsArgumentError,
      );
      expect(
        () => service.generateThumbnail(
          sourceJpeg,
          options: const PreviewOptions(quality: 0),
        ),
        throwsArgumentError,
      );
      expect(
        () => service.generateThumbnail(
          sourceJpeg,
          options: const PreviewOptions(maxDimension: 5000),
        ),
        throwsArgumentError,
      );
    });

    test('файлы и пакетная обработка с ошибками/прогрессом', () async {
      final temp = await Directory.systemTemp.createTemp('lansync_deriv_');
      try {
        final inputJpeg = File('${temp.path}${Platform.pathSeparator}in.jpg');
        await inputJpeg.writeAsBytes(sourceJpeg);
        final inputPng = File('${temp.path}${Platform.pathSeparator}in.png');
        await inputPng.writeAsBytes(
          Uint8List.fromList(
            img.encodePng(_patternImage(width: 400, height: 300)),
          ),
        );
        final corrupt = File('${temp.path}${Platform.pathSeparator}bad.jpg');
        await corrupt.writeAsBytes(Uint8List.fromList(<int>[1, 2, 3, 4, 5]));
        final outJpeg = File('${temp.path}${Platform.pathSeparator}out.jpg');
        final single = await service.generateThumbnailFile(
          inputJpeg,
          outJpeg,
          options: const PreviewOptions(format: PreviewFormat.jpeg),
        );
        expect(await outJpeg.exists(), isTrue);
        expect(await outJpeg.readAsBytes(), single.bytes);
        expect(single.width, 360);
        await expectLater(
          service.generateThumbnailFile(
            File('${temp.path}${Platform.pathSeparator}missing.jpg'),
            outJpeg,
          ),
          throwsA(isA<FileSystemException>()),
        );
        await expectLater(
          service.generateThumbnailFile(inputJpeg, outJpeg, maxInputBytes: 10),
          throwsFormatException,
        );

        final progress = <int>[];
        final report = await service.generateBatch(
          <DerivativeJob>[
            DerivativeJob(
              id: 'jpg',
              input: inputJpeg,
              output: File('${temp.path}${Platform.pathSeparator}a.webp'),
            ),
            DerivativeJob(
              id: 'png',
              input: inputPng,
              output: File('${temp.path}${Platform.pathSeparator}b.webp'),
            ),
            DerivativeJob(
              id: 'bad',
              input: corrupt,
              output: File('${temp.path}${Platform.pathSeparator}c.webp'),
            ),
          ],
          concurrency: 2,
          onProgress: (completed, total, id) {
            expect(total, 3);
            progress.add(completed);
          },
        );
        expect(report.total, 3);
        expect(report.succeeded, 2);
        expect(report.failed, 1);
        expect(report.results, hasLength(3));
        expect(report.results[0].ok, isTrue);
        expect(report.results[1].ok, isTrue);
        expect(report.results[2].ok, isFalse);
        expect(report.results[2].error, isNotNull);
        expect(progress, <int>[1, 2, 3]);
        expect(
          await File('${temp.path}${Platform.pathSeparator}a.webp').exists(),
          isTrue,
        );
        final empty = await service.generateBatch(const <DerivativeJob>[]);
        expect(empty.total, 0);
        expect(
          () => service.generateBatch(const <DerivativeJob>[], concurrency: 0),
          throwsArgumentError,
        );
        expect(
          () => service.generateBatch(const <DerivativeJob>[], concurrency: 17),
          throwsArgumentError,
        );
      } finally {
        await temp.delete(recursive: true);
      }
    });
  });

  group('Контроль качества', () {
    test('Laplacian variance: резкое/размытое/тёмное/пересвеченное', () {
      final sharp = img.Image(width: 64, height: 64);
      for (var y = 0; y < 64; y++) {
        for (var x = 0; x < 64; x++) {
          final value = ((x ~/ 4 + y ~/ 4) % 2 == 0) ? 240 : 15;
          sharp.setPixelRgb(x, y, value, value, value);
        }
      }
      final sharpReport = ImageQualityAnalyzer.analyze(sharp);
      expect(
        sharpReport.laplacianVariance,
        greaterThan(const QualityThresholds().minSharpness),
      );
      expect(sharpReport.isBlurry, isFalse);
      expect(sharpReport.isDark, isFalse);
      expect(sharpReport.qualityScore, inInclusiveRange(0.0, 1.0));

      final blurred = img.gaussianBlur(img.Image.from(sharp), radius: 4);
      final blurredReport = ImageQualityAnalyzer.analyze(blurred);
      expect(
        blurredReport.laplacianVariance,
        lessThan(sharpReport.laplacianVariance),
      );
      expect(blurredReport.isBlurry, isTrue);
      expect(blurredReport.qualityScore, lessThan(sharpReport.qualityScore));

      final dark = img.Image(width: 32, height: 32);
      for (var y = 0; y < 32; y++) {
        for (var x = 0; x < 32; x++) {
          dark.setPixelRgb(x, y, 12, 12, 12);
        }
      }
      final darkReport = ImageQualityAnalyzer.analyze(dark);
      expect(darkReport.isDark, isTrue);
      expect(darkReport.meanLuminance, closeTo(12, 0.5));

      final bright = img.Image(width: 32, height: 32);
      for (var y = 0; y < 32; y++) {
        for (var x = 0; x < 32; x++) {
          bright.setPixelRgb(x, y, 250, 250, 250);
        }
      }
      final brightReport = ImageQualityAnalyzer.analyze(bright);
      expect(brightReport.isOverexposed, isTrue);
      expect(brightReport.meanLuminance, closeTo(250, 0.5));

      final eyesClosed = ImageQualityAnalyzer.analyze(sharp, eyesOpen: false);
      expect(eyesClosed.isEyesClosed, isTrue);
      expect(eyesClosed.qualityScore, lessThan(sharpReport.qualityScore));
      final eyesOpen = ImageQualityAnalyzer.analyze(sharp, eyesOpen: true);
      expect(eyesOpen.isEyesClosed, isFalse);
      expect(
        () => ImageQualityAnalyzer.analyze(img.Image(width: 2, height: 2)),
        throwsArgumentError,
      );
    });

    test('перцептивный хеш и дедупликация серий по качеству', () {
      expect(PerceptualHash.hammingDistance(0, 0), 0);
      expect(PerceptualHash.hammingDistance(0, 1), 1);
      expect(PerceptualHash.hammingDistance(-1, 0), 64);
      final base = _patternImage(width: 240, height: 180);
      final baseHash = PerceptualHasher.compute(base);
      final recompressed = img.decodeImage(
        img.encodeJpg(
          img.copyResize(base, width: 180, height: 135),
          quality: 50,
        ),
      )!;
      final variantHash = PerceptualHasher.compute(recompressed);
      expect(baseHash.aHashDistance(variantHash), lessThanOrEqualTo(8));
      expect(baseHash.dHashDistance(variantHash), lessThanOrEqualTo(10));
      final otherHash = PerceptualHasher.compute(_stripeImage());
      expect(baseHash.aHashDistance(otherHash), greaterThan(8));
      expect(baseHash.dHashDistance(otherHash), greaterThan(10));
      final result = DeduplicationService.deduplicate(<DedupItem>[
        DedupItem(
          id: 'a',
          hash: baseHash,
          qualityScore: 0.8,
          width: 160,
          height: 120,
          eyesOpen: true,
        ),
        DedupItem(
          id: 'b',
          hash: variantHash,
          qualityScore: 0.6,
          width: 120,
          height: 90,
          eyesOpen: true,
        ),
        DedupItem(
          id: 'c',
          hash: otherHash,
          qualityScore: 0.9,
          width: 160,
          height: 120,
          eyesOpen: false,
        ),
      ]);
      expect(result.groups, hasLength(2));
      expect(result.bestIds.toSet(), <String>{'a', 'c'});
      expect(result.duplicateIds, <String>['b']);
      final firstGroup = result.groups.firstWhere(
        (group) => group.items.any((item) => item.id == 'a'),
      );
      expect(firstGroup.bestId, 'a');
      expect(firstGroup.duplicateIds, <String>['b']);
      final eyesTie = DeduplicationService.deduplicate(<DedupItem>[
        DedupItem(
          id: 'x',
          hash: baseHash,
          qualityScore: 0.7,
          width: 100,
          height: 100,
          eyesOpen: false,
        ),
        DedupItem(
          id: 'y',
          hash: baseHash,
          qualityScore: 0.7,
          width: 100,
          height: 100,
          eyesOpen: true,
        ),
      ]);
      expect(eyesTie.bestIds, <String>['y']);
      final empty = DeduplicationService.deduplicate(const <DedupItem>[]);
      expect(empty.groups, isEmpty);
      expect(
        () => DeduplicationService.deduplicate(<DedupItem>[
          DedupItem(
            id: 'same',
            hash: baseHash,
            qualityScore: 1,
            width: 1,
            height: 1,
          ),
          DedupItem(
            id: 'same',
            hash: otherHash,
            qualityScore: 1,
            width: 1,
            height: 1,
          ),
        ]),
        throwsArgumentError,
      );
      expect(
        () => DeduplicationService.deduplicate(
          const <DedupItem>[],
          maxAHashDistance: 65,
        ),
        throwsArgumentError,
      );
    });
  });

  group('Видео-превью (FFmpeg)', () {
    late Directory temp;
    late File input;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('lansync_ffmpeg_');
      input = File('${temp.path}${Platform.pathSeparator}video.mp4');
      await input.writeAsBytes(Uint8List.fromList(<int>[0, 0, 0, 24, 1, 2]));
    });

    tearDown(() async {
      if (await temp.exists()) {
        await temp.delete(recursive: true);
      }
    });

    test('статочное превью: аргументы без shell, путь и результат', () async {
      final calls = <List<String>>[];
      final extractor = FfmpegVideoPreviewExtractor(
        runner: (arguments, timeout) async {
          calls.add(List<String>.from(arguments));
          await File(arguments.last)
              .writeAsBytes(Uint8List.fromList(<int>[1, 2, 3, 4]));
          return ProcessResult(0, 0, '', '');
        },
      );
      final output = File('${temp.path}${Platform.pathSeparator}thumb.webp');
      final result = await extractor.extractStillPreview(
        input,
        output,
        position: const Duration(seconds: 2),
        maxDimension: 320,
        quality: 70,
      );
      expect(result.bytesWritten, 4);
      expect(result.positionMs, 2000);
      expect(result.format, PreviewFormat.webp);
      expect(await output.exists(), isTrue);
      expect(calls, hasLength(1));
      final args = calls.single;
      expect(args, containsAllInOrder(<String>['-ss', '2.000']));
      expect(args, containsAllInOrder(<String>['-i', input.path]));
      expect(args, containsAllInOrder(<String>['-frames:v', '1']));
      expect(
        args,
        contains('scale=320:320:force_original_aspect_ratio=decrease'),
      );
      expect(args, containsAllInOrder(<String>['-c:v', 'libwebp']));
      expect(args, containsAllInOrder(<String>['-quality', '70']));
      expect(args.last, output.path);
      expect(args, isNot(contains('cmd')));
      expect(args, isNot(contains('/c')));

      final jpegOut = File('${temp.path}${Platform.pathSeparator}thumb.jpg');
      await extractor.extractStillPreview(
        input,
        jpegOut,
        format: PreviewFormat.jpeg,
        quality: 80,
      );
      expect(calls.last, containsAllInOrder(<String>['-q:v', '8']));
    });

    test('анимированное 4-секундное превью WebP/GIF и контракт', () async {
      final calls = <List<String>>[];
      final extractor = FfmpegVideoPreviewExtractor(
        runner: (arguments, timeout) async {
          calls.add(List<String>.from(arguments));
          await File(arguments.last)
              .writeAsBytes(Uint8List.fromList(<int>[5, 6, 7]));
          return ProcessResult(0, 0, '', '');
        },
      );
      final webpOut = File('${temp.path}${Platform.pathSeparator}anim.webp');
      final webpResult = await extractor.extractAnimatedPreview(
        input,
        webpOut,
        start: const Duration(milliseconds: 500),
        duration: const Duration(seconds: 4),
        fps: 10,
        quality: 55,
      );
      expect(webpResult.bytesWritten, 3);
      expect(webpResult.durationMs, 4000);
      expect(webpResult.fps, 10);
      expect(webpResult.format, AnimatedPreviewFormat.webp);
      final webpArgs = calls.single;
      expect(webpArgs, containsAllInOrder(<String>['-ss', '0.500']));
      expect(webpArgs, containsAllInOrder(<String>['-t', '4.000']));
      expect(
        webpArgs,
        contains('fps=10,scale=360:360:force_original_aspect_ratio=decrease'),
      );
      expect(webpArgs, containsAllInOrder(<String>['-c:v', 'libwebp_anim']));
      expect(webpArgs, containsAllInOrder(<String>['-loop', '0']));
      expect(webpArgs, containsAllInOrder(<String>['-quality', '55']));
      expect(webpArgs.last, webpOut.path);

      final gifOut = File('${temp.path}${Platform.pathSeparator}anim.gif');
      final gifResult = await extractor.extractAnimatedPreview(
        input,
        gifOut,
        format: AnimatedPreviewFormat.gif,
        duration: const Duration(seconds: 3),
      );
      expect(gifResult.format, AnimatedPreviewFormat.gif);
      expect(gifResult.durationMs, 3000);
      expect(calls.last, isNot(contains('libwebp_anim')));
      expect(calls.last.last.endsWith('anim.gif'), isTrue);
      expect(AnimatedPreviewFormat.gif.mimeType, 'image/gif');

      expect(
        () => extractor.extractAnimatedPreview(
          input,
          webpOut,
          duration: const Duration(seconds: 5),
        ),
        throwsArgumentError,
      );
      expect(
        () => extractor.extractAnimatedPreview(
          input,
          webpOut,
          duration: Duration.zero,
        ),
        throwsArgumentError,
      );
      expect(
        () => extractor.extractAnimatedPreview(
          input,
          webpOut,
          start: const Duration(seconds: -1),
        ),
        throwsArgumentError,
      );
      expect(
        () => extractor.extractAnimatedPreview(input, webpOut, fps: 0),
        throwsArgumentError,
      );
      expect(
        () => extractor.extractAnimatedPreview(
          input,
          File('${temp.path}${Platform.pathSeparator}anim.png'),
        ),
        throwsArgumentError,
      );
      expect(
        () => extractor.extractStillPreview(
          input,
          File('${temp.path}${Platform.pathSeparator}thumb.gif'),
        ),
        throwsArgumentError,
      );
    });

    test('валидация путей и ffmpeg-ошибки/таймауты/недоступность', () async {
      final extractor = FfmpegVideoPreviewExtractor(
        runner: (arguments, timeout) async {
          await File(arguments.last)
              .writeAsBytes(Uint8List.fromList(<int>[1, 2]));
          return ProcessResult(0, 0, '', '');
        },
      );
      final goodOut = File('${temp.path}${Platform.pathSeparator}out.webp');
      await expectLater(
        extractor.extractStillPreview(
          File('${temp.path}${Platform.pathSeparator}missing.mp4'),
          goodOut,
        ),
        throwsA(isA<VideoPreviewException>()),
      );
      await expectLater(
        extractor.extractStillPreview(input, File('-injection.webp')),
        throwsArgumentError,
      );
      await expectLater(
        extractor.extractStillPreview(
          input,
          goodOut,
          position: const Duration(seconds: -1),
        ),
        throwsArgumentError,
      );
      await expectLater(
        extractor.extractStillPreview(input, goodOut, maxDimension: 8),
        throwsArgumentError,
      );
      await expectLater(
        extractor.extractStillPreview(input, goodOut, quality: 101),
        throwsArgumentError,
      );
      final directoryOutput = Directory(
        '${temp.path}${Platform.pathSeparator}output_dir.webp',
      );
      await directoryOutput.create();
      await expectLater(
        extractor.extractStillPreview(input, File(directoryOutput.path)),
        throwsArgumentError,
      );

      final failing = FfmpegVideoPreviewExtractor(
        runner: (arguments, timeout) async =>
            ProcessResult(0, 1, '', 'boom: invalid data'),
      );
      await expectLater(
        failing.extractStillPreview(input, goodOut),
        throwsA(
          isA<VideoPreviewException>().having(
            (error) => error.message,
            'message',
            contains('boom'),
          ),
        ),
      );
      final noOutput = FfmpegVideoPreviewExtractor(
        runner: (arguments, timeout) async => ProcessResult(0, 0, '', ''),
      );
      final missingOut = File('${temp.path}${Platform.pathSeparator}none.webp');
      await expectLater(
        noOutput.extractStillPreview(input, missingOut),
        throwsA(isA<VideoPreviewException>()),
      );
      final timeout = FfmpegVideoPreviewExtractor(
        timeout: const Duration(milliseconds: 5),
        runner: (arguments, timeout) async {
          throw TimeoutException('ffmpeg timeout');
        },
      );
      await expectLater(
        timeout.extractStillPreview(input, goodOut),
        throwsA(
          isA<VideoPreviewException>().having(
            (error) => error.message,
            'message',
            contains('таймаут'),
          ),
        ),
      );
      final unavailable = FfmpegVideoPreviewExtractor(
        runner: (arguments, timeout) async {
          throw const ProcessException('ffmpeg', <String>[], 'not found', 2);
        },
      );
      await expectLater(
        unavailable.extractStillPreview(input, goodOut),
        throwsA(
          isA<VideoPreviewException>().having(
            (error) => error.message,
            'message',
            contains('недоступен'),
          ),
        ),
      );
      final tooLarge = FfmpegVideoPreviewExtractor(
        maxOutputBytes: 2,
        runner: (arguments, timeout) async {
          await File(arguments.last)
              .writeAsBytes(Uint8List.fromList(<int>[1, 2, 3, 4]));
          return ProcessResult(0, 0, '', '');
        },
      );
      final largeOut = File('${temp.path}${Platform.pathSeparator}large.webp');
      await expectLater(
        tooLarge.extractStillPreview(input, largeOut),
        throwsA(isA<VideoPreviewException>()),
      );
      expect(await largeOut.exists(), isFalse);

      final realMissing = FfmpegVideoPreviewExtractor(
        ffmpegPath: 'lansync-nonexistent-ffmpeg-binary',
        timeout: const Duration(seconds: 2),
      );
      await expectLater(
        realMissing.extractStillPreview(input, goodOut),
        throwsA(isA<VideoPreviewException>()),
      );
      expect(
        () => FfmpegVideoPreviewExtractor(ffmpegPath: '  '),
        throwsArgumentError,
      );
      expect(
        () => FfmpegVideoPreviewExtractor(timeout: Duration.zero),
        throwsArgumentError,
      );
      expect(
        () => FfmpegVideoPreviewExtractor(maxOutputBytes: 0),
        throwsArgumentError,
      );
    });
  });
}
