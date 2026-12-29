import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/v2/agent/screen_privacy.dart';
import 'package:lan_sync/v2/pro/pro_modules.dart';

Uint8List _rgbaFrame(int seed, {int width = 16, int height = 16}) {
  final bytes = Uint8List(width * height * 4);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final level = (((x ~/ 2) + (y ~/ 2) + seed) % 4) * 55 + 20;
      final offset = (y * width + x) * 4;
      bytes[offset] = level;
      bytes[offset + 1] = level;
      bytes[offset + 2] = level;
      bytes[offset + 3] = 255;
    }
  }
  return bytes;
}

class _FakeRecallCapture implements RecallCaptureSource {
  WindowInfo window = const WindowInfo(
    processName: 'notepad.exe',
    title: 'Документ',
  );
  Uint8List rgba = _rgbaFrame(0);
  int width = 16;
  int height = 16;
  int captureCalls = 0;
  bool returnNull = false;

  @override
  Future<RecallCapture?> capture() async {
    captureCalls++;
    if (returnNull) {
      return null;
    }
    return RecallCapture(
      window: window,
      rgbaBytes: rgba,
      width: width,
      height: height,
      monitorId: 'primary',
    );
  }
}

class _FakeRecallOcr implements RecallOcrAdapter {
  final List<String> queuedTexts = <String>[];
  String fallbackText = 'секретный документ';
  int calls = 0;

  @override
  Future<OcrResult> recognize(
    Uint8List previewBytes, {
    required String mimeType,
  }) async {
    calls++;
    final text = queuedTexts.isNotEmpty
        ? queuedTexts.removeAt(0)
        : fallbackText;
    return OcrResult(text: text, confidence: 0.9, engine: 'fake-ocr');
  }
}

class _FakePreviewEncoder implements RecallPreviewEncoder {
  final List<PreviewFormat> requestedFormats = <PreviewFormat>[];
  final List<int> widths = <int>[];

  @override
  Future<EncodedPreview> encode(
    Uint8List rgbaBytes,
    int width,
    int height,
    PreviewFormat format, {
    int maxWidth = 640,
  }) async {
    requestedFormats.add(format);
    widths.add(width);
    final mime = switch (format) {
      PreviewFormat.webp => 'image/webp',
      PreviewFormat.avif => 'image/avif',
      PreviewFormat.jpeg => 'image/jpeg',
    };
    return EncodedPreview(
      bytes: Uint8List.fromList(utf8.encode('PREVIEW:${format.name}:$width')),
      mimeType: mime,
      format: format,
      width: width,
      height: height,
    );
  }
}

class _RecallHarness {
  _RecallHarness({
    ScreenRecallConfig config = const ScreenRecallConfig(
      retentionDays: 7,
      maxFrames: 100,
      maxStorageBytes: 1024 * 1024,
      maxPreviewBytes: 4096,
    ),
    ScreenPrivacyGate? privacyGate,
  }) {
    store = EncryptedRecallStore(kvStore: kv, cipher: cipher);
    index = EncryptedInMemoryRecallIndex(kvStore: kv, cipher: cipher);
    service = ScreenRecallService(
      capture: capture,
      ocr: ocr,
      store: store,
      index: index,
      previewEncoder: previewEncoder,
      privacyGate: privacyGate,
      config: config,
      clock: () => now,
    );
  }

  final InMemoryProKvStore kv = InMemoryProKvStore();
  final AesGcmProCipher cipher = AesGcmProCipher(
    List<int>.generate(32, (index) => index + 1),
  );
  final _FakeRecallCapture capture = _FakeRecallCapture();
  final _FakeRecallOcr ocr = _FakeRecallOcr();
  final _FakePreviewEncoder previewEncoder = _FakePreviewEncoder();
  late final EncryptedRecallStore store;
  late final EncryptedInMemoryRecallIndex index;
  late final ScreenRecallService service;
  DateTime now = DateTime.utc(2026, 1, 10, 12);
}

void main() {
  group('Screen Recall', () {
    test(
      'перцептивный хеш и дедупликация только при изменении кадра',
      () async {
        final hash0 = PerceptualHash.compute(_rgbaFrame(0), 16, 16);
        final hash2 = PerceptualHash.compute(_rgbaFrame(2), 16, 16);
        expect(PerceptualHash.compute(_rgbaFrame(0), 16, 16), hash0);
        expect(PerceptualHash.hammingDistance(hash0, hash0), 0);
        expect(PerceptualHash.hammingDistance(hash0, hash2), greaterThan(2));

        final h = _RecallHarness();
        addTearDown(h.service.dispose);
        final first = await h.service.tick(now: h.now);
        expect(first.stored, isTrue);
        expect(first.record, isNotNull);
        expect(first.ocrChars, greaterThan(0));
        expect(first.previewBytes, greaterThan(0));
        expect(h.ocr.calls, 1);
        expect(h.store.list, returnsNormally);
        expect(await h.store.list(), hasLength(1));
        // KV не содержит открытый текст OCR и превью.
        final rawValues = h.kv.values.values.join('\n');
        expect(rawValues, isNot(contains('секретный документ')));
        expect(rawValues, isNot(contains('PREVIEW:')));

        final second = await h.service.tick(now: h.now);
        expect(second.stored, isFalse);
        expect(second.skippedReason, 'duplicate');
        expect(await h.store.list(), hasLength(1));
        expect(h.ocr.calls, 1);

        h.capture.rgba = _rgbaFrame(2);
        final third = await h.service.tick(now: h.now);
        expect(third.stored, isTrue);
        expect(await h.store.list(), hasLength(2));
        expect(h.ocr.calls, 2);

        final hits = await h.service.search('секретный');
        expect(hits, hasLength(2));
        expect(hits.first.record.ocrText, contains('секретный'));
        final status = h.service.status();
        expect(h.service.moduleId, ProModuleId.screenRecall);
        expect(status['running'], isFalse);
        expect(status['intervalSeconds'], 4);
      },
    );

    test('ImageRecallPreviewEncoder: реальное JPEG/WebP-кодирование и AVIF fallback', () async {
      final encoder = ImageRecallPreviewEncoder();
      final rgba = _rgbaFrame(0);
      final jpeg = await encoder.encode(rgba, 16, 16, PreviewFormat.jpeg);
      expect(jpeg.bytes, isNotEmpty);
      expect(jpeg.mimeType, 'image/jpeg');
      expect(jpeg.format, PreviewFormat.jpeg);
      final webp = await encoder.encode(rgba, 16, 16, PreviewFormat.webp);
      expect(webp.bytes, isNotEmpty);
      expect(webp.mimeType, 'image/webp');
      expect(webp.format, PreviewFormat.webp);
      final avif = await encoder.encode(rgba, 16, 16, PreviewFormat.avif);
      expect(avif.bytes, isNotEmpty);
      expect(avif.format, PreviewFormat.webp);
    });

    test('форматы превью WebP/AVIF/JPEG и пауза', () async {
      for (final format in PreviewFormat.values) {
        final h = _RecallHarness(
          config: ScreenRecallConfig(
            previewFormat: format,
            maxFrames: 10,
            maxStorageBytes: 1024 * 1024,
          ),
        );
        addTearDown(h.service.dispose);
        final result = await h.service.tick(now: h.now);
        expect(result.stored, isTrue);
        expect(h.previewEncoder.requestedFormats.single, format);
        expect(result.record!.previewMime, 'image/${format.name}');
      }

      final h = _RecallHarness();
      addTearDown(h.service.dispose);
      h.service.pause();
      final paused = await h.service.tick(now: h.now);
      expect(paused.stored, isFalse);
      expect(paused.skippedReason, 'paused');
      expect(h.capture.captureCalls, 0);
      h.service.resume();
      final resumed = await h.service.tick(now: h.now);
      expect(resumed.stored, isTrue);
    });

    test('кольцевой буфер: удаление старых записей и лимит кадров', () async {
      final h = _RecallHarness();
      addTearDown(h.service.dispose);
      h.ocr.queuedTexts.addAll(<String>['старый документ', 'новый документ']);

      final first = await h.service.tick(
        now: h.now.subtract(const Duration(days: 11)),
      );
      expect(first.stored, isTrue);
      expect((await h.service.search('старый')).isNotEmpty, isTrue);

      h.capture.rgba = _rgbaFrame(2);
      final second = await h.service.tick(
        now: h.now.subtract(const Duration(days: 3)),
      );
      expect(second.stored, isTrue);
      expect(second.deletedCount, 1);
      expect(second.totalRecords, 1);
      final remaining = await h.store.list();
      expect(remaining, hasLength(1));
      expect(remaining.single.ocrText, 'новый документ');
      expect(await h.service.search('старый'), isEmpty);
      expect(await h.service.search('новый'), hasLength(1));

      final limited = _RecallHarness(
        config: const ScreenRecallConfig(
          retentionDays: 7,
          maxFrames: 2,
          maxStorageBytes: 1024 * 1024,
          maxPreviewBytes: 4096,
        ),
      );
      addTearDown(limited.service.dispose);
      expect((await limited.service.tick(now: limited.now)).stored, isTrue);
      limited.capture.rgba = _rgbaFrame(1);
      expect((await limited.service.tick(now: limited.now)).stored, isTrue);
      limited.capture.rgba = _rgbaFrame(2);
      final third = await limited.service.tick(now: limited.now);
      expect(third.stored, isTrue);
      expect(third.deletedCount, 1);
      expect(third.totalRecords, 2);
      expect(await limited.store.list(), hasLength(2));
    });

    test(
      'чёрный список окон: KeePassXC пропускается, OCR/превью не вызываются',
      () async {
        final h = _RecallHarness();
        addTearDown(h.service.dispose);
        h.capture.window = const WindowInfo(
          processName: 'KeePassXC.exe',
          title: 'KeePassXC',
        );
        final skipped = await h.service.tick(now: h.now);
        expect(skipped.stored, isFalse);
        expect(skipped.skippedReason, 'blacklisted_window');
        expect(h.ocr.calls, 0);
        expect(h.previewEncoder.requestedFormats, isEmpty);
        expect(await h.store.list(), isEmpty);
        expect(
          h.service.auditLog.any(
            (entry) => entry.reason == 'blacklisted_window',
          ),
          isTrue,
        );

        h.capture.window = const WindowInfo(
          processName: 'notepad.exe',
          title: 'Заметки',
        );
        final stored = await h.service.tick(now: h.now);
        expect(stored.stored, isTrue);
        expect(await h.store.list(), hasLength(1));
      },
    );

    test(
      'Panic Lock: немедленная зачистка и запрет записи до разблокировки',
      () async {
        final h = _RecallHarness();
        addTearDown(h.service.dispose);
        await h.service.tick(now: h.now);
        h.capture.rgba = _rgbaFrame(2);
        await h.service.tick(now: h.now);
        expect(await h.store.list(), hasLength(2));
        expect(await h.service.search('секретный'), isNotEmpty);
        final callsBefore = h.capture.captureCalls;

        await h.service.panicLock();
        expect(h.service.isPanicLocked, isTrue);
        expect(await h.store.list(), isEmpty);
        expect(await h.service.search('секретный'), isEmpty);
        expect(
          h.kv.values.keys
              .where((key) => key.contains('recall_record'))
              .isEmpty,
          isTrue,
        );
        await expectLater(h.service.start(), throwsStateError);

        final blocked = await h.service.tick(now: h.now);
        expect(blocked.stored, isFalse);
        expect(blocked.skippedReason, 'panic_locked');
        expect(blocked.panicLocked, isTrue);
        expect(h.capture.captureCalls, callsBefore);

        await h.service.unlock();
        final resumed = await h.service.tick(now: h.now);
        expect(resumed.stored, isTrue);
        expect(await h.store.list(), hasLength(1));
      },
    );

    test('шифрованное файловое хранилище и векторный индекс', () async {
      final tempDir = await Directory.systemTemp.createTemp('recall_store_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });
      final cipher = AesGcmProCipher(
        List<int>.generate(32, (index) => 50 + index),
      );
      final fileStore = EncryptedFileRecallStore(
        directoryProvider: () async => tempDir,
        cipher: cipher,
      );
      final record = RecallRecord(
        id: 'rec-1',
        capturedAt: DateTime.utc(2026, 1, 1),
        processName: 'notepad.exe',
        titleHash: '0123456789abcdef',
        perceptualHash: '0123456789abcdef',
        previewBytes: Uint8List.fromList(<int>[1, 2, 3, 4]),
        previewMime: 'image/webp',
        ocrText: 'очень секретный текст',
      );
      await fileStore.put(record);
      final files = await tempDir.list().toList();
      expect(files, hasLength(1));
      final raw = latin1.decode(await (files.single as File).readAsBytes());
      expect(raw, isNot(contains('очень секретный текст')));
      final loaded = await fileStore.get('rec-1');
      expect(loaded, isNotNull);
      expect(loaded!.ocrText, 'очень секретный текст');
      expect(await fileStore.list(), hasLength(1));
      expect(await fileStore.totalBytes(), record.sizeBytes);
      await fileStore.clear();
      expect(await fileStore.list(), isEmpty);

      final kv = InMemoryProKvStore();
      final vectors = EncryptedRecallVectorIndex(kvStore: kv, cipher: cipher);
      await vectors.upsert('a', <double>[1, 0, 0]);
      await vectors.upsert('b', <double>[0, 1, 0]);
      final nearest = await vectors.searchNearest(<double>[1, 0, 0]);
      expect(nearest.first, 'a');
      expect(nearest, isNot(contains('b')));
      await vectors.delete('a');
      expect(
        await vectors.searchNearest(<double>[1, 0, 0]),
        isNot(contains('a')),
      );
      await vectors.clear();
    });
  });
}
