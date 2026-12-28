import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/sync/media/exif_sanitizer.dart';
import 'package:lan_sync/sync/media/media_gallery_service.dart';
import 'package:lan_sync/sync/media/media_preview_cache.dart';
import 'package:lan_sync/ui/l10n_ui.dart';
import 'package:lan_sync/ui/media/media_gallery_dialog.dart';
import 'package:lan_sync/ui/theme.dart';
import 'package:path/path.dart' as p;

// ---------------------------------------------------------------------------
// Синтетические изображения для тестов EXIF
// ---------------------------------------------------------------------------

Uint8List _b(String hex) {
  final cleaned = hex.replaceAll(RegExp(r'\s+'), '');
  final out = Uint8List(cleaned.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(cleaned.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

List<int> _be16(int value) => <int>[(value >> 8) & 0xFF, value & 0xFF];
List<int> _be32(int value) => <int>[
  (value >> 24) & 0xFF,
  (value >> 16) & 0xFF,
  (value >> 8) & 0xFF,
  value & 0xFF,
];

/// Минимальный TIFF EXIF с IFD0, содержащим GPSInfoIFDPointer (0x8825).
Uint8List _tiffWithGps() {
  // Заголовок TIFF (little-endian): II, 42, offset to IFD0 = 8.
  final tiff = <int>[
    0x49,
    0x49,
    0x2A,
    0x00,
    0x08,
    0x00,
    0x00,
    0x00,
    // IFD0: 1 запись.
    0x01,
    0x00,
    // Тег 0x8825, тип LONG (4), count 1, value = 26 (смещение GPS IFD).
    0x25,
    0x88,
    0x04,
    0x00,
    0x01,
    0x00,
    0x00,
    0x00,
    0x1A,
    0x00,
    0x00,
    0x00,
    // Следующий IFD = 0.
    0x00,
    0x00,
    0x00,
    0x00,
  ];
  // GPS IFD по смещению 26: пустой (0 записей) + next=0.
  tiff.addAll(<int>[0x00, 0x00, 0x00, 0x00, 0x00, 0x00]);
  return Uint8List.fromList(tiff);
}

Uint8List _app1Exif({required bool gps}) {
  final tiff = gps ? _tiffWithGps() : _tiffWithoutGps();
  final payload = <int>[0x45, 0x78, 0x69, 0x66, 0x00, 0x00, ...tiff];
  return Uint8List.fromList(<int>[
    0xFF,
    0xE1,
    ..._be16(payload.length + 2),
    ...payload,
  ]);
}

Uint8List _tiffWithoutGps() {
  return Uint8List.fromList(<int>[
    0x49,
    0x49,
    0x2A,
    0x00,
    0x08,
    0x00,
    0x00,
    0x00,
    0x00,
    0x00,
    0x00,
    0x00,
    0x00,
    0x00,
  ]);
}

Uint8List _jpegWithSegments({
  required List<Uint8List> appSegments,
  Uint8List? entropy,
}) {
  final out = BytesBuilder(copy: false)
    ..add(<int>[0xFF, 0xD8])
    ..add(_b('FFE000104A46494600010100000100010000'));
  for (final segment in appSegments) {
    out.add(segment);
  }
  out.add(
    _b(
      'FFDB0043000302020302020303030304030304050805050404050A070706080C0A0C0C0B0A0B0B0D0E12100D0E110E0B0B1016101113141515150C0F171816141812141514',
    ),
  );
  out.add(_b('FFC0000B080001000101011100'));
  // SOS + энтропийные данные (включая FF00 stuffing) + EOI.
  out.add(_b('FFDA0008010100003F00'));
  out.add(entropy ?? Uint8List.fromList(<int>[0x12, 0xFF, 0x00, 0x34, 0x56]));
  out.add(<int>[0xFF, 0xD9]);
  return out.toBytes();
}

Uint8List _pngChunk(String type, List<int> data) {
  final out = BytesBuilder(copy: false)
    ..add(_be32(data.length))
    ..add(ascii.encode(type))
    ..add(data)
    ..add(<int>[0, 0, 0, 0]); // CRC не проверяется санитайзером.
  return out.toBytes();
}

Uint8List _minimalPng({bool withMetadata = false}) {
  final out = BytesBuilder(copy: false)
    ..add(<int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    ..add(_pngChunk('IHDR', <int>[0, 0, 0, 1, 0, 0, 0, 1, 8, 2, 0, 0, 0]));
  if (withMetadata) {
    out.add(_pngChunk('eXIf', _tiffWithGps()));
    out.add(_pngChunk('tEXt', utf8.encode('Comment\x00GPS 55.0 37.0')));
    out.add(
      _pngChunk(
        'iTXt',
        utf8.encode('XML:com.adobe.xmp\x00\x00\x00\x00\x00<x/>'),
      ),
    );
  }
  out.add(
    _pngChunk('IDAT', <int>[0x78, 0x9C, 0x03, 0x00, 0x00, 0x00, 0x00, 0x01]),
  );
  out.add(_pngChunk('IEND', const <int>[]));
  return out.toBytes();
}

Future<void> _writeFile(String path, List<int> bytes) async {
  final file = File(path);
  await file.parent.create(recursive: true);
  await file.writeAsBytes(bytes, flush: true);
}

void main() {
  group('ExifSanitizer', () {
    test('удаляет APP1 EXIF с GPS, сохраняет остальные сегменты и SOS', () {
      final jpeg = _jpegWithSegments(
        appSegments: <Uint8List>[
          _app1Exif(gps: true),
          _b('FFE1000C687474703A2F2F782F'), // второй APP1 (XMP-подобный)
        ],
      );
      expect(ExifSanitizer.isJpeg(jpeg), isTrue);
      expect(ExifSanitizer.hasExifGps(jpeg), isTrue);

      final cleaned = ExifSanitizer.sanitizeJpeg(jpeg);
      expect(ExifSanitizer.hasExifGps(cleaned), isFalse);
      expect(cleaned.sublist(0, 2), <int>[0xFF, 0xD8]);
      // APP0 JFIF и SOS-данные на месте.
      expect(
        _findSubsequence(cleaned, _b('FFE000104A464946')),
        greaterThanOrEqualTo(2),
      );
      final sosIndex = _findSubsequence(cleaned, _b('FFDA0008010100003F00'));
      expect(sosIndex, greaterThan(0));
      expect(cleaned.sublist(sosIndex), <int>[
        ..._b('FFDA0008010100003F00'),
        0x12,
        0xFF,
        0x00,
        0x34,
        0x56,
        0xFF,
        0xD9,
      ]);
      // EOI сохранён.
      expect(cleaned.sublist(cleaned.length - 2), <int>[0xFF, 0xD9]);
      // AP1-сегментов EXIF/XMP не осталось.
      expect(_countApp1(cleaned), 0);
    });

    test('не портит JPEG без EXIF и идемпотентен', () {
      final plain = _jpegWithSegments(appSegments: const <Uint8List>[]);
      expect(ExifSanitizer.hasExifGps(plain), isFalse);
      final once = ExifSanitizer.sanitizeJpeg(plain);
      expect(once, plain);
      final twice = ExifSanitizer.sanitizeJpeg(once);
      expect(twice, once);

      final withExif = _jpegWithSegments(
        appSegments: <Uint8List>[_app1Exif(gps: true)],
      );
      final cleanedOnce = ExifSanitizer.sanitizeJpeg(withExif);
      final cleanedTwice = ExifSanitizer.sanitizeJpeg(cleanedOnce);
      expect(cleanedTwice, cleanedOnce);
    });

    test(
      'APP1 без GPS тоже удаляется, чистый EXIF без GPS не определяется',
      () {
        final jpeg = _jpegWithSegments(
          appSegments: <Uint8List>[_app1Exif(gps: false)],
        );
        expect(ExifSanitizer.hasExifGps(jpeg), isFalse);
        final cleaned = ExifSanitizer.sanitizeJpeg(jpeg);
        expect(_countApp1(cleaned), 0);
        expect(cleaned.length, lessThan(jpeg.length));
      },
    );

    test('sanitizeBytes очищает PNG (eXIf/tEXt/iTXt), сохраняет IDAT', () {
      final png = _minimalPng(withMetadata: true);
      expect(ExifSanitizer.isPng(png), isTrue);
      expect(ExifSanitizer.hasExifGps(png), isTrue);
      final cleaned = ExifSanitizer.sanitizePng(png);
      expect(ExifSanitizer.hasExifGps(cleaned), isFalse);
      final cleanedText = latin1.decode(cleaned);
      expect(cleanedText, isNot(contains('eXIf')));
      expect(cleanedText, isNot(contains('tEXt')));
      expect(cleanedText, isNot(contains('iTXt')));
      expect(_countSubsequence(cleaned, ascii.encode('IDAT')), 1);
      expect(cleanedText, contains('IEND'));
      final plain = _minimalPng();
      expect(ExifSanitizer.sanitizePng(plain), plain);
    });

    test(
      'sanitizeFile потоково очищает JPEG и копирует остальные форматы',
      () async {
        final dir = await Directory.systemTemp.createTemp('lansync_exif_');
        try {
          final input = File(p.join(dir.path, 'in.jpg'));
          final output = File(p.join(dir.path, 'out.jpg'));
          final jpeg = _jpegWithSegments(
            appSegments: <Uint8List>[_app1Exif(gps: true)],
          );
          await input.writeAsBytes(jpeg, flush: true);
          final result = await ExifSanitizer.sanitizeFile(input, output);
          expect(result.format, 'jpeg');
          expect(result.changed, isTrue);
          expect(result.hadGpsExif, isTrue);
          final cleaned = await output.readAsBytes();
          expect(ExifSanitizer.hasExifGps(cleaned), isFalse);
          expect(_countApp1(cleaned), 0);
          expect(cleaned.sublist(cleaned.length - 2), <int>[0xFF, 0xD9]);

          final pngIn = File(p.join(dir.path, 'in.png'));
          final pngOut = File(p.join(dir.path, 'out.png'));
          await pngIn.writeAsBytes(
            _minimalPng(withMetadata: true),
            flush: true,
          );
          final pngResult = await ExifSanitizer.sanitizeFile(pngIn, pngOut);
          expect(pngResult.format, 'png');
          expect(pngResult.changed, isTrue);
          expect(pngResult.hadGpsExif, isTrue);
          expect(ExifSanitizer.hasExifGps(await pngOut.readAsBytes()), isFalse);

          final otherIn = File(p.join(dir.path, 'in.bin'));
          final otherOut = File(p.join(dir.path, 'out.bin'));
          await otherIn.writeAsBytes(<int>[1, 2, 3, 4, 5], flush: true);
          final otherResult = await ExifSanitizer.sanitizeFile(
            otherIn,
            otherOut,
          );
          expect(otherResult.format, 'other');
          expect(otherResult.changed, isFalse);
          expect(await otherOut.readAsBytes(), <int>[1, 2, 3, 4, 5]);
        } finally {
          await dir.delete(recursive: true);
        }
      },
    );
  });

  group('MediaPreviewCache', () {
    test(
      'запись/чтение метаданных и блобов, LRU-вытеснение, очистка',
      () async {
        final dir = await Directory.systemTemp.createTemp('lansync_cache_');
        var now = DateTime.utc(2026, 1, 1, 12);
        try {
          final cache = MediaPreviewCache(
            directory: dir,
            maxBytes: 135,
            maxEntries: 10,
            maxEntryBytes: 90,
            clock: () => now,
          );
          expect(await cache.stats(), isA<MediaPreviewCacheStats>());
          expect(
            await cache.writeMetadata('a', <String, dynamic>{'w': 10}),
            isTrue,
          );
          now = now.add(const Duration(seconds: 1));
          expect(
            await cache.writeBlob('b', Uint8List.fromList(List.filled(60, 7))),
            isTrue,
          );
          now = now.add(const Duration(seconds: 1));
          expect(
            await cache.writeBlob('c', Uint8List.fromList(List.filled(60, 8))),
            isTrue,
          );
          expect((await cache.readBlob('b'))?.length, 60);
          expect((await cache.readMetadata('a'))?['w'], 10);
          expect((await cache.stats()).totalBytes, lessThanOrEqualTo(135));
          expect((await cache.stats()).maxBytes, 135);

          // b и a только что читались; c — самая старая.
          now = now.add(const Duration(seconds: 1));
          // Метаданные d вытесняют c по бюджету.
          expect(
            await cache.writeMetadata('d', <String, dynamic>{'w': 40}),
            isTrue,
          );
          expect(await cache.readMetadata('c'), isNull);
          expect(await cache.readMetadata('a'), isNotNull);
          expect(await cache.readBlob('b'), isNotNull);

          final stats = await cache.stats();
          expect(stats.totalBytes, lessThanOrEqualTo(135));
          expect(stats.entries, lessThanOrEqualTo(10));

          // Превышение лимита одной записи отклоняется.
          expect(await cache.writeBlob('huge', Uint8List(91)), isFalse);

          // Новый экземпляр видит сохранённый индекс.
          final reopened = MediaPreviewCache(
            directory: dir,
            maxBytes: 135,
            maxEntryBytes: 90,
            clock: () => now,
          );
          expect((await reopened.readBlob('b'))?.length, 60);
          expect((await reopened.readMetadata('d'))?['w'], 40);

          final cleared = await reopened.clear();
          expect(cleared.removedEntries, greaterThan(0));
          expect(cleared.freedBytes, greaterThan(0));
          final emptyStats = await reopened.stats();
          expect(emptyStats.entries, 0);
          expect(emptyStats.totalBytes, 0);
          expect(await reopened.readMetadata('a'), isNull);
          expect(await reopened.readBlob('b'), isNull);
        } finally {
          await dir.delete(recursive: true);
        }
      },
    );

    test('лимит числа записей и maxEntries', () async {
      final dir = await Directory.systemTemp.createTemp('lansync_cache_');
      try {
        final cache = MediaPreviewCache(
          directory: dir,
          maxBytes: 1024 * 1024,
          maxEntries: 2,
        );
        await cache.writeMetadata('one', <String, dynamic>{'v': 1});
        await cache.writeMetadata('two', <String, dynamic>{'v': 2});
        await cache.writeMetadata('three', <String, dynamic>{'v': 3});
        final stats = await cache.stats();
        expect(stats.entries, 2);
        expect(await cache.readMetadata('one'), isNull);
        expect(await cache.readMetadata('three'), isNotNull);
      } finally {
        await dir.delete(recursive: true);
      }
    });
  });

  group('MediaGalleryService', () {
    late Directory tempDir;
    late AppDatabase db;
    late MediaPreviewCache cache;
    late MediaGalleryService service;
    late String rootPath;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('lansync_gallery_');
      rootPath = p.join(tempDir.path, 'root');
      await Directory(rootPath).create(recursive: true);
      db = AppDatabase(NativeDatabase.memory());
      cache = MediaPreviewCache(
        directory: Directory(p.join(tempDir.path, 'cache')),
      );
      service = MediaGalleryService(
        db: db,
        cache: cache,
        rootDirectory: rootPath,
        clock: () => DateTime.utc(2026, 6, 1, 12),
      );
    });

    tearDown(() async {
      await db.close();
      await tempDir.delete(recursive: true);
    });

    Future<String> addIndexFile({
      required String relativePath,
      required String category,
      required List<int> bytes,
      required DateTime modifiedAt,
    }) async {
      final absolute = p.joinAll(<String>[
        rootPath,
        ...relativePath.split('/'),
      ]);
      await _writeFile(absolute, bytes);
      final entry = await db.upsertIndexEntry(
        relativePath: relativePath,
        absolutePath: absolute,
        category: category,
        size: bytes.length,
        modifiedAt: modifiedAt,
        sha256: 'sha-$relativePath',
      );
      return entry.id.toString();
    }

    test(
      'лента объединяет фото/скриншоты/видео и чат, сортирует новые сверху',
      () async {
        final png = _minimalPng();
        await addIndexFile(
          relativePath: 'Photos/old.png',
          category: 'photos',
          bytes: png,
          modifiedAt: DateTime.utc(2026, 5, 1, 10),
        );
        await addIndexFile(
          relativePath: 'Screenshots/new.png',
          category: 'screenshots',
          bytes: png,
          modifiedAt: DateTime.utc(2026, 5, 20, 10),
        );
        await addIndexFile(
          relativePath: 'Videos/clip.mp4',
          category: 'videos',
          bytes: List<int>.filled(16, 1),
          modifiedAt: DateTime.utc(2026, 5, 25, 10),
        );
        final voicePath = p.join(tempDir.path, 'voice.ogg');
        await _writeFile(voicePath, List<int>.filled(12, 2));
        await db.upsertChatMessage(
          ChatMessagesCompanion.insert(
            id: 'm-voice',
            peerId: const Value('peer-1'),
            senderName: const Value('Pixel'),
            body: '',
            kind: const Value('voice'),
            voiceDurationMs: const Value(4200),
            waveformJson: const Value('[0.1, 0.5, 0.9, 1.4, "bad"]'),
            attachmentName: const Value('voice.ogg'),
            attachmentPath: Value(voicePath),
            attachmentSize: const Value(12),
            sentAt: DateTime.utc(2026, 5, 28, 10),
          ),
        );
        final imagePath = p.join(tempDir.path, 'chat-image.png');
        await _writeFile(imagePath, png);
        await db.upsertChatMessage(
          ChatMessagesCompanion.insert(
            id: 'm-image',
            peerId: const Value('peer-1'),
            senderName: const Value('Pixel'),
            body: '',
            kind: const Value('image'),
            mediaMime: const Value('image/png'),
            attachmentName: const Value('chat-image.png'),
            attachmentPath: Value(imagePath),
            attachmentSize: Value(png.length),
            sentAt: DateTime.utc(2026, 5, 27, 10),
          ),
        );

        final page = await service.loadItems();
        expect(page.total, 5);
        expect(page.items.map((item) => item.kind).toList(), <MediaKind>[
          MediaKind.voice,
          MediaKind.image,
          MediaKind.video,
          MediaKind.image,
          MediaKind.image,
        ]);
        expect(page.items.first.id, 'chat:m-voice');
        expect(page.items.first.durationMs, 4200);
        expect(page.items.first.waveform, <double>[0.1, 0.5, 0.9, 1.0]);
        expect(page.items.first.chatPeerId, 'peer-1');
        expect(page.items.first.source, MediaItemSource.chat);
        final chatImage = page.items[1];
        expect(chatImage.width, 1);
        expect(chatImage.height, 1);
        final oldest = page.items.last;
        expect(oldest.relativePath, 'Photos/old.png');
        expect(oldest.source, MediaItemSource.indexed);
        expect(oldest.width, 1);
        expect(oldest.mime, 'image/png');
        expect(page.skippedMissing, 0);
        expect(page.skippedUnsafe, 0);
        // Сводка кэша сохранена в KV.
        final summaryRaw = await db.getKv(KvKeys.mediaGalleryCache);
        expect(summaryRaw, isNotNull);
        final summary = jsonDecode(summaryRaw!) as Map<String, dynamic>;
        expect(summary['total'], 5);
      },
    );

    test('фильтры по типу, периоду, источнику и поиск', () async {
      final png = _minimalPng();
      await addIndexFile(
        relativePath: 'Photos/Beach.png',
        category: 'photos',
        bytes: png,
        modifiedAt: DateTime.utc(2026, 5, 1, 10),
      );
      await addIndexFile(
        relativePath: 'Videos/Party.mp4',
        category: 'videos',
        bytes: List<int>.filled(8, 1),
        modifiedAt: DateTime.utc(2026, 5, 20, 10),
      );
      final voicePath = p.join(tempDir.path, 'voice.ogg');
      await _writeFile(voicePath, List<int>.filled(8, 2));
      await db.upsertChatMessage(
        ChatMessagesCompanion.insert(
          id: 'm-voice',
          peerId: const Value('peer-1'),
          body: '',
          kind: const Value('voice'),
          attachmentName: const Value('voice.ogg'),
          attachmentPath: Value(voicePath),
          sentAt: DateTime.utc(2026, 5, 30, 10),
        ),
      );

      final photos = await service.loadItems(
        const MediaGalleryFilter(kind: MediaGalleryKindFilter.photos),
      );
      expect(photos.items.map((item) => item.name), <String>['Beach.png']);

      final videos = await service.loadItems(
        const MediaGalleryFilter(kind: MediaGalleryKindFilter.videos),
      );
      expect(videos.items.map((item) => item.name), <String>['Party.mp4']);

      final voice = await service.loadItems(
        const MediaGalleryFilter(kind: MediaGalleryKindFilter.voice),
      );
      expect(voice.items.map((item) => item.name), <String>['voice.ogg']);

      final indexed = await service.loadItems(
        const MediaGalleryFilter(source: MediaGallerySourceFilter.indexed),
      );
      expect(indexed.items.length, 2);
      expect(
        indexed.items.every((item) => item.source == MediaItemSource.indexed),
        isTrue,
      );

      final chatOnly = await service.loadItems(
        const MediaGalleryFilter(source: MediaGallerySourceFilter.chat),
      );
      expect(chatOnly.items.length, 1);

      final recent = await service.loadItems(
        const MediaGalleryFilter(period: MediaGalleryPeriod.last7Days),
      );
      expect(recent.items.map((item) => item.name), <String>['voice.ogg']);

      final month = await service.loadItems(
        const MediaGalleryFilter(period: MediaGalleryPeriod.last30Days),
      );
      expect(month.items.map((item) => item.name), <String>[
        'voice.ogg',
        'Party.mp4',
      ]);

      final search = await service.loadItems(
        const MediaGalleryFilter(search: 'парти'),
      );
      expect(search.items, isEmpty);
      final search2 = await service.loadItems(
        const MediaGalleryFilter(search: 'party'),
      );
      expect(search2.items.single.name, 'Party.mp4');
      final searchChat = await service.loadItems(
        const MediaGalleryFilter(search: 'peer-1'),
      );
      expect(searchChat.items.single.name, 'voice.ogg');
    });

    test('пагинация limit/offset и hasMore/nextOffset', () async {
      final png = _minimalPng();
      for (var i = 0; i < 5; i++) {
        await addIndexFile(
          relativePath: 'Photos/p$i.png',
          category: 'photos',
          bytes: png,
          modifiedAt: DateTime.utc(2026, 5, i + 1, 10),
        );
      }
      final first = await service.loadItems(
        const MediaGalleryFilter(limit: 2, offset: 0),
      );
      expect(first.items.length, 2);
      expect(first.total, 5);
      expect(first.hasMore, isTrue);
      expect(first.nextOffset, 2);
      expect(first.items.map((item) => item.name), <String>[
        'p4.png',
        'p3.png',
      ]);
      final second = await service.loadItems(
        const MediaGalleryFilter(limit: 2, offset: 2),
      );
      expect(second.items.map((item) => item.name), <String>[
        'p2.png',
        'p1.png',
      ]);
      expect(second.nextOffset, 4);
      final third = await service.loadItems(
        const MediaGalleryFilter(limit: 2, offset: 4),
      );
      expect(third.items.single.name, 'p0.png');
      expect(third.hasMore, isFalse);
      expect(third.nextOffset, isNull);
      final beyond = await service.loadItems(
        const MediaGalleryFilter(limit: 2, offset: 99),
      );
      expect(beyond.items, isEmpty);
      expect(beyond.hasMore, isFalse);
    });

    test(
      'пропускает отсутствующие файлы, небезопасные пути и превышение лимита',
      () async {
        final png = _minimalPng();
        // Нормальный файл.
        await addIndexFile(
          relativePath: 'Photos/ok.png',
          category: 'photos',
          bytes: png,
          modifiedAt: DateTime.utc(2026, 5, 10),
        );
        // Запись в БД без файла.
        await db.upsertIndexEntry(
          relativePath: 'Photos/missing.png',
          absolutePath: p.join(rootPath, 'Photos', 'missing.png'),
          category: 'photos',
          size: 10,
          modifiedAt: DateTime.utc(2026, 5, 11),
          sha256: 'missing',
        );
        // Опасный относительный путь (выход за корень).
        await db.upsertIndexEntry(
          relativePath: '../outside.png',
          absolutePath: p.join(tempDir.path, 'outside.png'),
          category: 'photos',
          size: 10,
          modifiedAt: DateTime.utc(2026, 5, 12),
          sha256: 'outside',
        );
        // Абсолютный путь в relativePath.
        await db.upsertIndexEntry(
          relativePath: p.join(rootPath, 'Photos', 'ok.png'),
          absolutePath: p.join(rootPath, 'Photos', 'ok.png'),
          category: 'photos',
          size: png.length,
          modifiedAt: DateTime.utc(2026, 5, 13),
          sha256: 'abs',
        );
        // Чат без файла и с относительным путём.
        final missingChatPath = p.join(tempDir.path, 'missing-chat.png');
        await db.upsertChatMessage(
          ChatMessagesCompanion.insert(
            id: 'm-missing',
            body: '',
            kind: const Value('image'),
            attachmentPath: Value(missingChatPath),
            attachmentName: const Value('x.png'),
            sentAt: DateTime.utc(2026, 5, 14),
          ),
        );
        await db.upsertChatMessage(
          ChatMessagesCompanion.insert(
            id: 'm-rel',
            body: '',
            kind: const Value('image'),
            attachmentPath: const Value('relative/x.png'),
            attachmentName: const Value('x.png'),
            sentAt: DateTime.utc(2026, 5, 15),
          ),
        );

        final page = await service.loadItems();
        expect(page.items.map((item) => item.name), <String>['ok.png']);
        expect(page.total, 1);
        expect(page.skippedMissing, greaterThanOrEqualTo(2));
        expect(page.skippedUnsafe, greaterThanOrEqualTo(2));

        // Лимит размера: файл больше maxFileSizeBytes пропускается.
        final bigPath = p.join(rootPath, 'Photos', 'big.png');
        await _writeFile(bigPath, List<int>.filled(100, 1));
        await db.upsertIndexEntry(
          relativePath: 'Photos/big.png',
          absolutePath: bigPath,
          category: 'photos',
          size: 100,
          modifiedAt: DateTime.utc(2026, 5, 16),
          sha256: 'big',
        );
        final limited = MediaGalleryService(
          db: db,
          cache: cache,
          rootDirectory: rootPath,
          maxFileSizeBytes: png.length + 10,
          clock: () => DateTime.utc(2026, 6, 1, 12),
        );
        final limitedPage = await limited.loadItems();
        expect(limitedPage.items.map((item) => item.name), <String>['ok.png']);
        expect(limitedPage.skippedOversized, 1);
      },
    );

    test('битый путь чата и удалённые сообщения игнорируются', () async {
      final png = _minimalPng();
      final validPath = p.join(tempDir.path, 'deleted.png');
      await _writeFile(validPath, png);
      await db.upsertChatMessage(
        ChatMessagesCompanion.insert(
          id: 'm-deleted',
          body: '',
          kind: const Value('image'),
          attachmentPath: Value(validPath),
          sentAt: DateTime.utc(2026, 5, 1),
          deletedAt: Value(DateTime.utc(2026, 5, 2)),
        ),
      );
      await db.upsertChatMessage(
        ChatMessagesCompanion.insert(
          id: 'm-text',
          body: 'hello',
          kind: const Value('text'),
          sentAt: DateTime.utc(2026, 5, 1),
        ),
      );
      final page = await service.loadItems();
      expect(page.items, isEmpty);
      expect(page.total, 0);
    });
  });

  group('MediaGalleryDialog UI', () {
    testWidgets(
      'узкий экран 320dp: список, фильтр, поиск, пусто и закрытие без overflow',
      (tester) async {
        tester.view.physicalSize = const Size(320 * 2, 640 * 2);
        tester.view.devicePixelRatio = 2;
        addTearDown(tester.view.reset);

        final items = <MediaItem>[
          MediaItem(
            id: 'chat:clip',
            kind: MediaKind.video,
            path: r'C:\fake\clip.mp4',
            relativePath: 'clip.mp4',
            name: 'clip.mp4',
            size: 2048,
            modifiedAt: DateTime.utc(2026, 5, 21),
            mime: 'video/mp4',
            source: MediaItemSource.chat,
            chatMessageId: 'clip',
            chatPeerId: 'peer-1',
            chatSenderName: 'Pixel',
          ),
          MediaItem(
            id: 'chat:voice',
            kind: MediaKind.voice,
            path: r'C:\fake\voice.ogg',
            relativePath: 'voice.ogg',
            name: 'voice.ogg',
            size: 1024,
            modifiedAt: DateTime.utc(2026, 5, 20),
            mime: 'audio/ogg',
            source: MediaItemSource.chat,
            chatMessageId: 'voice',
            chatPeerId: 'peer-1',
            chatSenderName: 'Pixel',
            durationMs: 3200,
            waveform: const <double>[0.2, 0.8, 0.4],
          ),
        ];
        final service = _FakeGalleryService(items);
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('ru'),
            supportedLocales: const <Locale>[Locale('ru'), Locale('en')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            theme: buildLanSyncTheme(Brightness.light),
            home: Scaffold(
              body: Builder(
                builder: (context) => Center(
                  child: ElevatedButton(
                    onPressed: () {
                      MediaGalleryDialog.show(context, service: service);
                    },
                    child: const Text('open'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.takeException(), isNull);
        expect(find.text('Галерея вложений'), findsOneWidget);
        expect(find.text('clip.mp4'), findsOneWidget);
        expect(find.text('voice.ogg'), findsOneWidget);

        // Фильтр «Видео» оставляет только видео.
        await tester.tap(find.byKey(const Key('media-filter-videos')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.takeException(), isNull);
        expect(find.text('clip.mp4'), findsOneWidget);
        expect(find.text('voice.ogg'), findsNothing);

        // Поиск без совпадений показывает пустое состояние.
        await tester.enterText(
          find.byKey(const Key('media-gallery-search')),
          'no-such-item',
        );
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.takeException(), isNull);
        expect(
          find.text('Вложений по выбранному фильтру нет.'),
          findsOneWidget,
        );

        // Закрытие диалога.
        await tester.tap(find.byKey(const Key('media-gallery-close')));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.takeException(), isNull);
        expect(find.text('Галерея вложений'), findsNothing);
      },
    );

    testWidgets('пустая галерея показывает пустое состояние', (tester) async {
      tester.view.physicalSize = const Size(320 * 2, 640 * 2);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      final service = _FakeGalleryService(const <MediaItem>[]);
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('ru'),
          supportedLocales: const <Locale>[Locale('ru'), Locale('en')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          theme: buildLanSyncTheme(Brightness.light),
          home: Scaffold(body: MediaGalleryDialog(service: service)),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
      expect(find.text('Вложений пока нет.'), findsOneWidget);
    });
  });
}

class _FakeGalleryService implements MediaGalleryService {
  _FakeGalleryService(this._items)
    : cache = MediaPreviewCache(directory: Directory('fake_cache'));

  final List<MediaItem> _items;

  @override
  final MediaPreviewCache cache;

  @override
  final int maxScanItems = 100;

  @override
  final int maxFileSizeBytes = 1024 * 1024;

  @override
  final int maxProbeBytes = 1024;

  @override
  final int maxLimit = 200;

  @override
  final int maxWaveformPoints = 64;

  @override
  Future<MediaGalleryPage> loadItems([
    MediaGalleryFilter filter = const MediaGalleryFilter(),
  ]) async {
    final search = filter.search.trim().toLowerCase();
    final filtered = _items.where((item) {
      if (filter.kind == MediaGalleryKindFilter.photos &&
          item.kind != MediaKind.image) {
        return false;
      }
      if (filter.kind == MediaGalleryKindFilter.videos &&
          item.kind != MediaKind.video) {
        return false;
      }
      if (filter.kind == MediaGalleryKindFilter.voice &&
          item.kind != MediaKind.voice) {
        return false;
      }
      if (filter.source == MediaGallerySourceFilter.indexed &&
          item.source != MediaItemSource.indexed) {
        return false;
      }
      if (filter.source == MediaGallerySourceFilter.chat &&
          item.source != MediaItemSource.chat) {
        return false;
      }
      if (search.isNotEmpty &&
          !item.name.toLowerCase().contains(search) &&
          !item.chatPeerId.toLowerCase().contains(search)) {
        return false;
      }
      return true;
    }).toList()..sort((a, b) => b.modifiedAt.compareTo(a.modifiedAt));
    final total = filtered.length;
    final start = filter.offset.clamp(0, total);
    final end = (start + filter.limit).clamp(0, total);
    final page = start >= total
        ? const <MediaItem>[]
        : filtered.sublist(start, end);
    return MediaGalleryPage(
      items: page,
      total: total,
      offset: start,
      limit: filter.limit,
      hasMore: end < total,
      nextOffset: end < total ? end : null,
      scannedAt: DateTime.utc(2026, 6, 1),
    );
  }
}

int _findSubsequence(Uint8List haystack, List<int> needle) {
  if (needle.isEmpty || haystack.length < needle.length) {
    return -1;
  }
  for (var i = 0; i <= haystack.length - needle.length; i++) {
    var match = true;
    for (var j = 0; j < needle.length; j++) {
      if (haystack[i + j] != needle[j]) {
        match = false;
        break;
      }
    }
    if (match) {
      return i;
    }
  }
  return -1;
}

int _countSubsequence(Uint8List haystack, List<int> needle) {
  var count = 0;
  var start = 0;
  while (start <= haystack.length - needle.length) {
    final index = _findSubsequence(
      Uint8List.sublistView(haystack, start),
      needle,
    );
    if (index < 0) {
      break;
    }
    count++;
    start += index + needle.length;
  }
  return count;
}

int _countApp1(Uint8List bytes) {
  var count = 0;
  for (var i = 0; i + 1 < bytes.length; i++) {
    if (bytes[i] == 0xFF && bytes[i + 1] == 0xE1) {
      count++;
    }
  }
  return count;
}
