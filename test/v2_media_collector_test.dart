import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/v2/media/android_media_collector.dart';
import 'package:lan_sync/v2/media/offline_media_repository.dart';

String _blake(int index) => index.toRadixString(16).padLeft(64, '0');

class _FakeMediaBridge implements MediaPlatformBridge {
  MediaPermissions permissions = const MediaPermissions(
    readImages: true,
    readVideo: true,
    readVisualUserSelected: false,
  );
  MediaPermissions requestResult = const MediaPermissions(
    readImages: true,
    readVideo: true,
    readVisualUserSelected: false,
  );
  Object? permissionError;
  bool failQuery = false;
  Object? queryError;
  String? failingUri;

  int checkCalls = 0;
  int requestCalls = 0;
  bool? lastRequestImages;
  bool? lastRequestVideo;

  final Map<MediaStoreCollection, List<MediaStoreItem>> store =
      <MediaStoreCollection, List<MediaStoreItem>>{};
  final Map<String, Uint8List> bytesByUri = <String, Uint8List>{};
  final List<Map<String, Object?>> queryCalls = <Map<String, Object?>>[];
  final List<String> readCalls = <String>[];
  final List<WorkSchedule> scheduled = <WorkSchedule>[];
  final List<String> cancelled = <String>[];
  final StreamController<MediaChangeEvent> events =
      StreamController<MediaChangeEvent>.broadcast();

  @override
  Future<MediaPermissions> checkPermissions() async {
    checkCalls++;
    final error = permissionError;
    if (error != null) {
      throw error;
    }
    return permissions;
  }

  @override
  Future<MediaPermissions> requestPermissions({
    bool images = true,
    bool video = true,
  }) async {
    requestCalls++;
    lastRequestImages = images;
    lastRequestVideo = video;
    final error = permissionError;
    if (error != null) {
      throw error;
    }
    permissions = requestResult;
    return permissions;
  }

  @override
  Future<List<MediaStoreItem>> queryMedia({
    required MediaStoreCollection collection,
    int? modifiedAfterMs,
    String? afterId,
    int limit = 200,
  }) async {
    queryCalls.add(<String, Object?>{
      'collection': collection.wireName,
      'modifiedAfterMs': modifiedAfterMs,
      'afterId': afterId,
      'limit': limit,
    });
    if (failQuery) {
      throw queryError ?? StateError('query failed');
    }
    final items = List<MediaStoreItem>.from(
      store[collection] ?? const <MediaStoreItem>[],
    );
    final filtered = items.where((item) {
      if (modifiedAfterMs == null) {
        return true;
      }
      if (item.dateModifiedMs > modifiedAfterMs) {
        return true;
      }
      if (item.dateModifiedMs < modifiedAfterMs) {
        return false;
      }
      return afterId != null && item.id.compareTo(afterId) > 0;
    }).toList();
    filtered.sort((a, b) {
      final byDate = a.dateModifiedMs.compareTo(b.dateModifiedMs);
      return byDate != 0 ? byDate : a.id.compareTo(b.id);
    });
    return filtered.take(limit).toList();
  }

  @override
  Future<Uint8List> readMediaBytes(String uri, {required int maxBytes}) async {
    readCalls.add(uri);
    if (failingUri == uri) {
      throw StateError('read failed for $uri');
    }
    final data = bytesByUri[uri];
    if (data == null) {
      throw StateError('no bytes for $uri');
    }
    if (data.length > maxBytes) {
      throw StateError('bytes exceed maxBytes');
    }
    return data;
  }

  @override
  Stream<MediaChangeEvent> watchMediaChanges() => events.stream;

  @override
  Future<void> schedulePeriodicWork(WorkSchedule schedule) async {
    scheduled.add(schedule);
  }

  @override
  Future<void> cancelPeriodicWork(String uniqueName) async {
    cancelled.add(uniqueName);
  }

  Future<void> dispose() => events.close();
}

MediaStoreItem _item(
  String id, {
  MediaStoreCollection collection = MediaStoreCollection.images,
  int modified = 1000,
  String relativePath = 'DCIM/Camera',
  String displayName = 'IMG.jpg',
  String mimeType = 'image/jpeg',
  String? blake3,
  int sizeBytes = 100,
  bool exifDocumentHint = false,
  bool isScreenshotHint = false,
}) {
  return MediaStoreItem(
    id: id,
    collection: collection,
    uri: 'content://media/$id',
    displayName: displayName,
    relativePath: relativePath,
    mimeType: mimeType,
    sizeBytes: sizeBytes,
    dateModifiedMs: modified,
    dateAddedMs: modified > 0 ? modified - 1 : 0,
    blake3: blake3,
    exifDocumentHint: exifDocumentHint,
    isScreenshotHint: isScreenshotHint,
  );
}

void main() {
  group('BLAKE3 fallback и контракт моста', () {
    test('BLAKE3 известные векторы (empty/abc)', () {
      expect(
        Blake3Codec.hex(const <int>[]),
        'af1349b9f5f9a1a6a0404dea36dcc9499bcb25c9adc112b7cc9a93cae41f3262',
      );
      expect(
        Blake3Codec.hex(utf8.encode('abc')),
        '6437b3ac38465133ffb63b75273a8db548c558465d79db03fd359c6cd5bd9d85',
      );
      expect(Blake3Codec.hash(utf8.encode('abc')), hasLength(32));
      final oneChunk = Blake3Codec.hex(Uint8List(1024));
      final twoChunks = Blake3Codec.hex(Uint8List(1025));
      expect(oneChunk, hasLength(64));
      expect(twoChunks, hasLength(64));
      expect(oneChunk, isNot(twoChunks));
    });

    test('контракт канала, разрешения и разбор MediaStoreItem', () {
      expect(MediaPlatformChannelBridge.channelName, 'lan_sync/media_v2');
      expect(
        MediaPlatformChannelBridge.eventsChannelName,
        'lan_sync/media_v2/events',
      );
      expect(MediaPermissionNames.all, <String>[
        'android.permission.READ_MEDIA_IMAGES',
        'android.permission.READ_MEDIA_VIDEO',
        'android.permission.READ_MEDIA_VISUAL_USER_SELECTED',
      ]);
      expect(MediaStoreCollection.images.contentUri, contains('/images/'));
      expect(MediaStoreCollection.video.contentUri, contains('/video/'));

      const full = MediaPermissions(
        readImages: true,
        readVideo: true,
        readVisualUserSelected: false,
      );
      expect(full.state, MediaPermissionState.granted);
      expect(full.isPartial, isFalse);
      expect(full.canAccessImages, isTrue);
      expect(full.canAccessVideo, isTrue);
      const partial = MediaPermissions(
        readImages: false,
        readVideo: false,
        readVisualUserSelected: true,
      );
      expect(partial.state, MediaPermissionState.partial);
      expect(partial.isPartial, isTrue);
      expect(partial.canAccessImages, isTrue);
      expect(partial.canAccessVideo, isTrue);
      const imagesOnly = MediaPermissions(
        readImages: true,
        readVideo: false,
        readVisualUserSelected: false,
      );
      expect(imagesOnly.state, MediaPermissionState.partial);
      expect(imagesOnly.canAccessImages, isTrue);
      expect(imagesOnly.canAccessVideo, isFalse);
      const none = MediaPermissions.none();
      expect(none.state, MediaPermissionState.denied);
      expect(none.hasAnyAccess, isFalse);
      expect(
        MediaPermissions.fromMap(<String, dynamic>{
          'images': true,
          'video': false,
          'visualUserSelected': true,
        }).readImages,
        isTrue,
      );
      expect(MediaPermissions.fromMap(null).state, MediaPermissionState.denied);

      final parsed = MediaStoreItem.fromMap(<Object?, Object?>{
        'id': 42,
        'collection': 'video',
        'uri': 'content://media/video/42',
        'displayName': 'clip.mp4',
        'relativePath': 'DCIM/Camera',
        'mimeType': 'video/mp4',
        'sizeBytes': '2048',
        'dateModifiedMs': 123,
        'dateAddedMs': 100,
        'width': 1920.0,
        'height': 1080,
        'blake3': _blake(7),
        'exifDocumentHint': true,
      });
      expect(parsed, isNotNull);
      expect(parsed!.id, '42');
      expect(parsed.collection, MediaStoreCollection.video);
      expect(parsed.sizeBytes, 2048);
      expect(parsed.width, 1920);
      expect(parsed.blake3, _blake(7));
      expect(parsed.exifDocumentHint, isTrue);
      expect(MediaStoreItem.fromMap(<Object?, Object?>{'id': 1}), isNull);
      expect(
        MediaStoreItem.fromMap(<Object?, Object?>{'id': 'x', 'uri': '  '}),
        isNull,
      );
    });
  });

  group('AndroidMediaCollector', () {
    late AppDatabase db;
    late _FakeMediaBridge bridge;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      bridge = _FakeMediaBridge();
    });

    tearDown(() async {
      await db.close();
      await bridge.dispose();
    });

    test('без прав не падает, очередь ждёт; запрос прав продолжает', () async {
      bridge.permissions = const MediaPermissions.none();
      bridge.requestResult = const MediaPermissions(
        readImages: true,
        readVideo: true,
        readVisualUserSelected: false,
      );
      bridge.store[MediaStoreCollection.images] = <MediaStoreItem>[
        _item('1', blake3: _blake(1), modified: 100),
      ];
      final repository = OfflineMediaRepository(db);
      final collector = AndroidMediaCollector(
        bridge: bridge,
        db: db,
        repository: repository,
      );
      final denied = await collector.runCollection();
      expect(denied.status, CollectionRunStatus.permissionDenied);
      expect(denied.waitingForPermission, isTrue);
      expect(denied.itemsScanned, 0);
      expect(denied.imported, 0);
      expect(denied.errors, isEmpty);
      expect(bridge.queryCalls, isEmpty);
      expect(await repository.countAssets(), 0);
      expect(await db.getKv('v2_android_media_cursor_images'), isNull);

      final granted = await collector.runCollection(requestPermissions: true);
      expect(bridge.requestCalls, 1);
      expect(bridge.lastRequestImages, isTrue);
      expect(bridge.lastRequestVideo, isFalse);
      expect(granted.status, CollectionRunStatus.completed);
      expect(granted.imported, 1);
      expect(granted.waitingForPermission, isFalse);
      expect(await repository.countAssets(), 1);
      await collector.close();
    });

    test('частичный доступ READ_MEDIA_VISUAL_USER_SELECTED', () async {
      bridge.permissions = const MediaPermissions(
        readImages: false,
        readVideo: false,
        readVisualUserSelected: true,
      );
      bridge.store[MediaStoreCollection.images] = <MediaStoreItem>[
        _item('img-1', blake3: _blake(1), modified: 100),
      ];
      bridge.store[MediaStoreCollection.video] = <MediaStoreItem>[
        _item(
          'vid-1',
          collection: MediaStoreCollection.video,
          mimeType: 'video/mp4',
          displayName: 'clip.mp4',
          blake3: _blake(2),
          modified: 200,
        ),
      ];
      final collector = AndroidMediaCollector(bridge: bridge, db: db);
      final summary = await collector.runAll();
      expect(summary.waitingForPermission, isFalse);
      expect(summary.partialAccess, isTrue);
      expect(summary.reports, hasLength(2));
      for (final report in summary.reports) {
        expect(report.status, CollectionRunStatus.completedPartial);
        expect(report.partialAccess, isTrue);
        expect(report.imported, 1);
      }
      expect(summary.totalImported, 2);
      expect(summary.totalScanned, 2);
      expect(summary.totalErrors, 0);
      expect(await collector.repository.countAssets(), 2);
      await collector.close();
    });

    test(
      'ошибка платформенного моста при проверке прав не роняет коллектор',
      () async {
        bridge.permissionError = Exception('platform down');
        final collector = AndroidMediaCollector(bridge: bridge, db: db);
        final report = await collector.runCollection();
        expect(report.status, CollectionRunStatus.failed);
        expect(report.waitingForPermission, isTrue);
        expect(report.errors, hasLength(1));
        expect(report.errors.single, contains('platform down'));
        expect(bridge.queryCalls, isEmpty);
        await collector.close();
      },
    );

    test(
      'инкрементальный курсор (dateModified, id), батчи и лимит запуска',
      () async {
        bridge.store[MediaStoreCollection.images] = <MediaStoreItem>[
          _item('id-1', modified: 100, blake3: _blake(1)),
          _item('id-2', modified: 200, blake3: _blake(2)),
          _item('id-3', modified: 300, blake3: _blake(3)),
          _item('id-4', modified: 400, blake3: _blake(4)),
          _item('id-5', modified: 500, blake3: _blake(5)),
        ];
        final collector = AndroidMediaCollector(
          bridge: bridge,
          db: db,
          config: const MediaCollectorConfig(batchSize: 2, maxItemsPerRun: 3),
        );
        final first = await collector.runCollection();
        expect(first.imported, 3);
        expect(first.itemsScanned, 3);
        expect(first.batches, 2);
        expect(first.lastModifiedAtMs, 300);
        expect(first.lastId, 'id-3');
        expect(bridge.queryCalls, hasLength(2));
        expect(bridge.queryCalls[0]['modifiedAfterMs'], isNull);
        expect(bridge.queryCalls[0]['afterId'], isNull);
        expect(bridge.queryCalls[0]['limit'], 2);
        expect(bridge.queryCalls[1]['modifiedAfterMs'], 200);
        expect(bridge.queryCalls[1]['afterId'], 'id-2');
        expect(bridge.queryCalls[1]['limit'], 1);
        final storedCursor = jsonDecode(
          (await db.getKv('v2_android_media_cursor_images'))!,
        ) as Map<String, dynamic>;
        expect(storedCursor['modifiedAtMs'], 300);
        expect(storedCursor['id'], 'id-3');

        final second = await collector.runCollection();
        expect(second.imported, 2);
        expect(second.itemsScanned, 2);
        expect(second.lastModifiedAtMs, 500);
        expect(second.lastId, 'id-5');
        expect(bridge.queryCalls[2]['modifiedAfterMs'], 300);
        expect(bridge.queryCalls[2]['afterId'], 'id-3');
        expect(bridge.queryCalls[2]['limit'], 2);
        expect(await collector.repository.countAssets(), 5);

        bridge.store[MediaStoreCollection.images]!.add(
          _item('id-6', modified: 600, blake3: _blake(6)),
        );
        final callsBefore = bridge.queryCalls.length;
        final third = await collector.runCollection();
        expect(third.imported, 1);
        expect(bridge.queryCalls[callsBefore]['modifiedAfterMs'], 500);
        expect(bridge.queryCalls[callsBefore]['afterId'], 'id-5');

        final callsBeforeFull = bridge.queryCalls.length;
        final full = await collector.runCollection(forceFullScan: true);
        expect(full.imported, 0);
        expect(full.duplicatesSkipped, 3);
        expect(full.itemsScanned, 3);
        expect(bridge.queryCalls[callsBeforeFull]['modifiedAfterMs'], isNull);
        await collector.close();
      },
    );

    test(
      'дедупликация по BLAKE3: мост и расчёт по байтам; ошибки элементов',
      () async {
        bridge.store[MediaStoreCollection.images] = <MediaStoreItem>[
          _item('dup-a', modified: 100, blake3: _blake(1)),
          _item('dup-b', modified: 200, blake3: _blake(1)),
          _item('calc-a', modified: 300, sizeBytes: 3),
          _item('calc-b', modified: 400, sizeBytes: 3),
          _item('bad-hash', modified: 500, blake3: 'not-a-hash'),
          _item('read-fail', modified: 600, sizeBytes: 5),
          _item('too-big', modified: 700, sizeBytes: 100),
          _item('ok', modified: 800, blake3: _blake(8)),
        ];
        final abcBytes = Uint8List.fromList(utf8.encode('abc'));
        bridge.bytesByUri['content://media/calc-a'] = abcBytes;
        bridge.bytesByUri['content://media/calc-b'] = abcBytes;
        bridge.failingUri = 'content://media/read-fail';
        final collector = AndroidMediaCollector(
          bridge: bridge,
          db: db,
          config: const MediaCollectorConfig(maxHashBytes: 10),
        );
        final report = await collector.runCollection();
        expect(report.imported, 3); // dup-a, calc-a, ok
        expect(report.duplicatesSkipped, 2); // dup-b, calc-b
        expect(report.itemsScanned, 8);
        expect(report.errors, hasLength(3)); // bad-hash, read-fail, too-big
        expect(
          report.errors.any((message) => message.contains('bad-hash')),
          isTrue,
        );
        expect(
          report.errors.any((message) => message.contains('read-fail')),
          isTrue,
        );
        expect(
          report.errors.any((message) => message.contains('too-big')),
          isTrue,
        );
        expect(bridge.readCalls, <String>[
          'content://media/calc-a',
          'content://media/calc-b',
          'content://media/read-fail',
        ]);
        expect(
          await collector.repository.getByBlake3(
            '6437b3ac38465133ffb63b75273a8db548c558465d79db03fd359c6cd5bd9d85',
          ),
          isNotNull,
        );
        expect(await collector.repository.getByBlake3(_blake(8)), isNotNull);
        expect(await collector.repository.getByBlake3(_blake(1)), isNotNull);
        expect(await collector.repository.countAssets(), 3);
        await collector.close();
      },
    );

    test('сегрегация Screenshots/Documents и метаданные ассета', () async {
      final screenshot = _item(
        'shot',
        modified: 100,
        relativePath: 'Pictures/Screenshots',
        displayName: 'Screenshot_2026-01-01.png',
        mimeType: 'image/png',
        blake3: _blake(11),
      );
      final docFolder = _item(
        'doc-folder',
        modified: 200,
        relativePath: 'Documents',
        displayName: 'scan.jpg',
        mimeType: 'image/jpeg',
        blake3: _blake(12),
      );
      final pdf = _item(
        'pdf',
        modified: 300,
        relativePath: 'Download',
        displayName: 'invoice.pdf',
        mimeType: 'application/pdf',
        blake3: _blake(13),
      );
      final exifDoc = _item(
        'exif-doc',
        modified: 400,
        relativePath: 'DCIM/Camera',
        displayName: 'receipt.jpg',
        mimeType: 'image/jpeg',
        blake3: _blake(14),
        exifDocumentHint: true,
      );
      final photo = _item(
        'photo',
        modified: 500,
        relativePath: 'DCIM/Camera',
        displayName: 'IMG_1.jpg',
        mimeType: 'image/jpeg',
        blake3: _blake(15),
      );
      final video = _item(
        'video',
        modified: 600,
        collection: MediaStoreCollection.video,
        relativePath: 'DCIM/Camera',
        displayName: 'VID_1.mp4',
        mimeType: 'video/mp4',
        blake3: _blake(16),
      );
      bridge.store[MediaStoreCollection.images] = <MediaStoreItem>[
        screenshot,
        docFolder,
        pdf,
        exifDoc,
        photo,
      ];
      bridge.store[MediaStoreCollection.video] = <MediaStoreItem>[video];
      expect(
        MediaClassifier.classify(screenshot),
        CollectedMediaBucket.screenshot,
      );
      expect(MediaClassifier.classify(screenshot).targetModule, 'snap_vault');
      expect(
        MediaClassifier.classify(docFolder),
        CollectedMediaBucket.document,
      );
      expect(MediaClassifier.classify(pdf).targetModule, 'doc_radar');
      expect(MediaClassifier.classify(exifDoc), CollectedMediaBucket.document);
      expect(MediaClassifier.classify(photo), CollectedMediaBucket.photo);
      expect(MediaClassifier.classify(photo).targetModule, 'gallery');
      expect(MediaClassifier.classify(video), CollectedMediaBucket.video);

      final collector = AndroidMediaCollector(bridge: bridge, db: db);
      final summary = await collector.runAll();
      expect(summary.totalImported, 6);
      final shotAsset = await collector.repository.getByBlake3(_blake(11));
      expect(shotAsset, isNotNull);
      final shotMeta =
          jsonDecode(shotAsset!.metadataJson) as Map<String, dynamic>;
      expect(shotMeta['bucket'], 'screenshot');
      expect(shotMeta['targetModule'], 'snap_vault');
      expect(shotMeta['collection'], 'images');
      final pdfAsset = await collector.repository.getByBlake3(_blake(13));
      final pdfMeta =
          jsonDecode(pdfAsset!.metadataJson) as Map<String, dynamic>;
      expect(pdfMeta['bucket'], 'document');
      expect(pdfMeta['targetModule'], 'doc_radar');
      final videoAsset = await collector.repository.getByBlake3(_blake(16));
      final videoMeta =
          jsonDecode(videoAsset!.metadataJson) as Map<String, dynamic>;
      expect(videoMeta['bucket'], 'video');
      expect(videoAsset.mimeType, 'video/mp4');
      await collector.close();
    });

    test('ContentObserver: запуск, debounce, остановка', () async {
      final collector = AndroidMediaCollector(
        bridge: bridge,
        db: db,
        config: const MediaCollectorConfig(watchDebounce: Duration.zero),
      );
      expect(collector.isWatching, isFalse);
      collector.startWatching();
      expect(collector.isWatching, isTrue);
      bridge.store[MediaStoreCollection.images] = <MediaStoreItem>[
        _item('w-1', modified: 100, blake3: _blake(21)),
      ];
      final firstEvent = collector.runEvents.firstWhere(
        (report) =>
            report.collection == MediaStoreCollection.images &&
            report.imported == 1,
      );
      bridge.events.add(const MediaChangeEvent());
      final firstReport = await firstEvent.timeout(const Duration(seconds: 3));
      expect(firstReport.imported, 1);
      expect(await collector.repository.countAssets(), 1);

      bridge.store[MediaStoreCollection.images]!.add(
        _item('w-2', modified: 200, blake3: _blake(22)),
      );
      final secondEvent = collector.runEvents.firstWhere(
        (report) =>
            report.collection == MediaStoreCollection.images &&
            report.imported == 1 &&
            report.lastId == 'w-2',
      );
      bridge.events.add(const MediaChangeEvent());
      await secondEvent.timeout(const Duration(seconds: 3));
      expect(await collector.repository.countAssets(), 2);
      await collector.stopWatching();
      expect(collector.isWatching, isFalse);
      final callsAfterStop = bridge.queryCalls.length;
      bridge.events.add(const MediaChangeEvent());
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(bridge.queryCalls.length, callsAfterStop);
      await collector.close();
    });

    test(
      'WorkManager-расписание: ≥15 мин, backoff, зарядка и unmetered',
      () async {
        final collector = AndroidMediaCollector(bridge: bridge, db: db);
        await expectLater(
          collector.scheduleBackgroundSync(intervalMinutes: 14),
          throwsArgumentError,
        );
        expect(bridge.scheduled, isEmpty);
        final schedule = await collector.scheduleBackgroundSync();
        expect(schedule.uniqueName, WorkSchedule.defaultUniqueName);
        expect(schedule.intervalMinutes, 30);
        expect(schedule.backoffMinutes, 10);
        expect(schedule.backoffPolicy, 'exponential');
        expect(schedule.requiresCharging, isTrue);
        expect(schedule.requiresUnmetered, isTrue);
        expect(bridge.scheduled, hasLength(1));
        expect(bridge.scheduled.single.toMap()['intervalMinutes'], 30);
        final custom = await collector.scheduleBackgroundSync(
          intervalMinutes: 60,
          backoffMinutes: 20,
          requiresCharging: false,
          requiresUnmetered: false,
          uniqueName: 'custom_media_job',
          backoffPolicy: 'linear',
        );
        expect(custom.uniqueName, 'custom_media_job');
        expect(custom.requiresCharging, isFalse);
        expect(custom.requiresUnmetered, isFalse);
        expect(custom.backoffPolicy, 'linear');
        expect(bridge.scheduled.last.uniqueName, 'custom_media_job');
        await collector.cancelBackgroundSync();
        expect(bridge.cancelled, <String>[WorkSchedule.defaultUniqueName]);

        expect(
          () => WorkSchedule.periodic(intervalMinutes: 14),
          throwsArgumentError,
        );
        expect(
          () => WorkSchedule.periodic(intervalMinutes: 10081),
          throwsArgumentError,
        );
        expect(
          () => WorkSchedule.periodic(backoffMinutes: 5),
          throwsArgumentError,
        );
        expect(
          () => WorkSchedule.periodic(uniqueName: ''),
          throwsArgumentError,
        );
        expect(
          () => WorkSchedule.periodic(backoffPolicy: 'random'),
          throwsArgumentError,
        );
        expect(
          () => AndroidMediaCollector(
            bridge: bridge,
            db: db,
            config: const MediaCollectorConfig(batchSize: 0),
          ),
          throwsArgumentError,
        );
        expect(
          () => AndroidMediaCollector(
            bridge: bridge,
            db: db,
            config: const MediaCollectorConfig(maxItemsPerRun: 0),
          ),
          throwsArgumentError,
        );
        expect(
          () => AndroidMediaCollector(
            bridge: bridge,
            db: db,
            config: const MediaCollectorConfig(maxHashBytes: 0),
          ),
          throwsArgumentError,
        );
        await collector.close();
      },
    );
  });
}
