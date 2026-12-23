import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/utils/background_tasks.dart';
import 'package:lan_sync/network/transport/transfer_tuning.dart';
import 'package:path/path.dart' as p;

void main() {
  group('Адаптивное сжатие', () {
    test('isPrecompressedFile распознаёт уже сжатые форматы', () {
      for (final name in <String>[
        'photo.jpg',
        'PHOTO.JPG',
        'image.JPEG',
        'pic.png',
        'anim.GIF',
        'pic.webp',
        'pic.heic',
        'pic.heif',
        'pic.avif',
        'clip.mp4',
        'clip.MKV',
        'clip.mov',
        'clip.avi',
        'clip.webm',
        'track.mp3',
        'track.m4a',
        'track.aac',
        'track.ogg',
        'track.opus',
        'track.flac',
        'archive.zip',
        'archive.rar',
        'archive.7z',
        'file.gz',
        'file.xz',
        'file.bz2',
        'app.apk',
        'lib.jar',
        'pkg.msix',
        'doc.docx',
        'sheet.xlsx',
        'slides.pptx',
        'report.pdf',
        r'C:\Users\Me\Docs\Report.PDF',
        'dir.with.dots/video.MP4',
      ]) {
        expect(isPrecompressedFile(name), isTrue, reason: name);
      }
    });

    test('isPrecompressedFile не относит обычные файлы к сжатым', () {
      for (final name in <String>[
        '',
        '   ',
        'notes.txt',
        'data.bin',
        'archive.tar',
        'file',
        'file.',
        'dir.jpg/readme.txt',
        'photo.jpeg.txt',
        r'C:\docs\file',
      ]) {
        expect(isPrecompressedFile(name), isFalse, reason: '"$name"');
      }
    });

    test('shouldCompressFile учитывает настройку и расширение', () {
      expect(shouldCompressFile('notes.txt', true), isTrue);
      expect(shouldCompressFile('notes.txt', false), isFalse);
      expect(shouldCompressFile('photo.JPG', true), isFalse);
      expect(shouldCompressFile('photo.JPG', false), isFalse);
      expect(shouldCompressFile('video.mp4', true), isFalse);
      expect(shouldCompressFile('report.pdf', true), isFalse);
    });
  });

  group('Фоновые задачи и изоляты', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('lansync_bg_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test(
      'sha256FileInBackground и CryptoService.sha256File совпадают с эталоном',
      () async {
        final random = Random(42);
        final cryptoService = CryptoService(secretStore: InMemorySecretStore());

        final smallBytes = Uint8List.fromList(
          List<int>.generate(4096, (_) => random.nextInt(256)),
        );
        final smallFile = File(p.join(tempDir.path, 'small.bin'));
        await smallFile.writeAsBytes(smallBytes, flush: true);
        final smallSha = crypto.sha256.convert(smallBytes).toString();
        expect(await sha256FileIsolated(smallFile.path), smallSha);
        expect(await sha256FileInBackground(smallFile.path), smallSha);
        expect(await cryptoService.sha256File(smallFile.path), smallSha);

        final largeBytes = Uint8List.fromList(
          List<int>.generate(700 * 1024, (_) => random.nextInt(256)),
        );
        final largeFile = File(p.join(tempDir.path, 'large.bin'));
        await largeFile.writeAsBytes(largeBytes, flush: true);
        final largeSha = crypto.sha256.convert(largeBytes).toString();
        expect(
          await sha256FileIsolated(largeFile.path, bufferSize: 16 * 1024),
          largeSha,
        );
        expect(await sha256FileInBackground(largeFile.path), largeSha);
        expect(await cryptoService.sha256File(largeFile.path), largeSha);
      },
    );

    test(
      'computeBlockHashesInBackground и computeBlockHashes совпадают',
      () async {
        final random = Random(7);
        const blockSize = 256 * 1024;
        final bytes = Uint8List.fromList(
          List<int>.generate(1300 * 1024, (_) => random.nextInt(256)),
        );
        final file = File(p.join(tempDir.path, 'blocks.bin'));
        await file.writeAsBytes(bytes, flush: true);

        final expected = <String>[];
        for (var start = 0; start < bytes.length; start += blockSize) {
          final end = (start + blockSize < bytes.length)
              ? start + blockSize
              : bytes.length;
          expected.add(
            crypto.sha256.convert(bytes.sublist(start, end)).toString(),
          );
        }

        expect(expected.length, 6);
        expect(
          await computeBlockHashesInBackground(file.path, blockSize),
          expected,
        );
        expect(
          await computeBlockHashesIsolated(file.path, blockSize),
          expected,
        );
        expect(await computeBlockHashes(file, blockSize), expected);

        // Маленький файл (<= 1 МБ) считается локально тем же алгоритмом.
        final small = File(p.join(tempDir.path, 'small_blocks.bin'));
        final smallBytes = bytes.sublist(0, 600 * 1024);
        await small.writeAsBytes(smallBytes, flush: true);
        final smallExpected = await computeBlockHashesInBackground(
          small.path,
          blockSize,
        );
        expect(await computeBlockHashes(small, blockSize), smallExpected);
        expect(smallExpected.length, 3);
      },
    );

    test(
      'compressChunkInBackground/decompressChunk: сжимаемые данные',
      () async {
        final input = Uint8List.fromList(
          List<int>.generate(300 * 1024, (i) => 65 + (i % 26)),
        );
        final result = await compressChunkInBackground(input);
        expect(result.compressed, isTrue);
        expect(result.data.length, lessThan(input.length));
        expect(decompressChunk(result.data), equals(input));
        expect(await decompressChunkInBackground(result.data), equals(input));
        expect(await decompressChunkIsolated(result.data), equals(input));
      },
    );

    test('compressChunkInBackground: несжимаемые и короткие данные', () async {
      final random = Random(99);
      final noise = Uint8List.fromList(
        List<int>.generate(200 * 1024, (_) => random.nextInt(256)),
      );
      final result = await compressChunkInBackground(noise);
      expect(result.compressed, isFalse);
      expect(result.data, equals(noise));

      final tiny = Uint8List.fromList(<int>[1, 2, 3, 4]);
      final tinyResult = await compressChunkInBackground(tiny);
      expect(tinyResult.compressed, isFalse);
      expect(tinyResult.data, equals(tiny));
    });

    test('decompressChunkInBackground для крупного gzip-потока', () async {
      final random = Random(123);
      final noise = Uint8List.fromList(
        List<int>.generate(1200 * 1024, (_) => random.nextInt(256)),
      );
      final compressed = Uint8List.fromList(gzip.encode(noise));
      expect(
        compressed.length,
        greaterThanOrEqualTo(backgroundChunkIsolateThreshold),
      );
      expect(await decompressChunkInBackground(compressed), equals(noise));
      expect(decompressChunk(compressed), equals(noise));
    });

    test(
      'бенчмарк-проверка: 1 МБ данных сжимается и распаковывается',
      () async {
        final buffer = StringBuffer();
        for (var i = 0; i < 30000; i++) {
          buffer.write('{"id":$i,"line":"LAN Sync compression test $i"}\n');
        }
        final input = Uint8List.fromList(utf8.encode(buffer.toString()));
        expect(input.length, greaterThanOrEqualTo(1024 * 1024));

        final stopwatch = Stopwatch()..start();
        final result = await compressChunkInBackground(input);
        expect(result.compressed, isTrue);
        final restored = await decompressChunkInBackground(result.data);
        stopwatch.stop();

        expect(restored, equals(input));
        expect(stopwatch.elapsed, lessThan(const Duration(seconds: 30)));
      },
    );
  });
}
