import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/v2/media/offline_media_repository.dart';
import 'package:lan_sync/v2/media/tiered_storage_manager.dart';
import 'package:lan_sync/v2/media/vector_index.dart';

const int _gb = 1024 * 1024 * 1024;
const int _mib = 1024 * 1024;

String _blake(int index) => index.toRadixString(16).padLeft(64, '0');

int _gbBytes(double value) => (value * _gb).round();

MediaAssetDraft _draft(
  int index, {
  int sizeBytes = 1000,
  int tier = 2,
  bool pinned = false,
  bool verified = false,
  bool localPc = false,
  bool tg = false,
  bool trashed = false,
  String path = 'photos/img.jpg',
  String mime = 'image/jpeg',
  int createdAtMs = 1000,
  int modifiedAtMs = 1000,
  int lastAccessedAtMs = 0,
  String metadataJson = '{}',
  String? previewPath,
  double? latitude,
  double? longitude,
}) {
  return MediaAssetDraft(
    blake3: _blake(index),
    relativePath: path,
    mimeType: mime,
    sizeBytes: sizeBytes,
    createdAtMs: createdAtMs,
    modifiedAtMs: modifiedAtMs,
    metadataJson: metadataJson,
    latitude: latitude,
    longitude: longitude,
    tierLevel: tier,
    isPinned: pinned,
    syncedLocalPc: localPc,
    syncedVerified: verified,
    syncedTg: tg,
    isTrashed: trashed,
    lastAccessedAtMs: lastAccessedAtMs,
    previewPath: previewPath,
    updatedAtMs: modifiedAtMs,
  );
}

Future<MediaAsset> _insert(
  OfflineMediaRepository repository,
  int index, {
  int sizeBytes = 1000,
  int tier = 2,
  bool pinned = false,
  bool verified = false,
  bool localPc = false,
  bool tg = false,
  bool trashed = false,
  String? path,
  String? previewPath,
  int createdAtMs = 1000,
  int lastAccessedAtMs = 0,
}) {
  return repository.upsertMediaAsset(
    _draft(
      index,
      sizeBytes: sizeBytes,
      tier: tier,
      pinned: pinned,
      verified: verified,
      localPc: localPc,
      tg: tg,
      trashed: trashed,
      path: path ?? 'photos/img_$index.jpg',
      createdAtMs: createdAtMs,
      modifiedAtMs: createdAtMs,
      lastAccessedAtMs: lastAccessedAtMs,
      previewPath: previewPath,
    ),
  );
}

void main() {
  group('Оценка 30 000 ассетов', () {
    test('~660 МБ: метаданные 45, лица/векторы 75, превью 540', () {
      final estimate = TieredStorageManager.estimateFor30kAssets();
      expect(estimate.assetCount, 30000);
      expect(estimate.metadataBytes, 45 * _mib);
      expect(estimate.facesVectorsBytes, 75 * _mib);
      expect(estimate.previewsBytes, 540 * _mib);
      expect(estimate.totalBytes, 660 * _mib);
      expect(estimate.totalMegabytes, closeTo(660, 1e-9));
      for (final gb in TieredStorageManager.presetQuotaGb) {
        expect(
          TieredStorageManager.fitsQuotaGb(estimate, gb),
          isTrue,
          reason: 'квота $gb ГБ должна вмещать 660 МБ',
        );
      }
      expect(TieredStorageManager.fitsInQuota(estimate, 500 * _mib), isFalse);
      expect(
        TieredStorageManager.fitsInQuota(estimate, estimate.totalBytes),
        isTrue,
      );
      expect(
        () => TieredStorageManager.fitsInQuota(estimate, -1),
        throwsArgumentError,
      );
      final viaRepository = OfflineMediaRepository.estimateFor30kAssets();
      expect(viaRepository.totalBytes, estimate.totalBytes);
    });
  });

  group('TieredStorageManager', () {
    late AppDatabase db;
    late OfflineMediaRepository repository;
    late DateTime now;
    late List<String> deletedOriginals;
    late List<String> deletedPreviews;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repository = OfflineMediaRepository(db, clock: () => DateTime.utc(2026));
      now = DateTime.utc(2026, 1, 1);
      deletedOriginals = <String>[];
      deletedPreviews = <String>[];
    });

    tearDown(() async {
      await db.close();
    });

    TieredStorageManager createManager({AppDatabase? database}) {
      return TieredStorageManager(
        database ?? db,
        clock: () => now,
        onDeleteOriginal: (path, assetId) async {
          deletedOriginals.add('$assetId:$path');
        },
        onDeletePreview: (path, assetId) async {
          deletedPreviews.add('$assetId:$path');
        },
      );
    }

    test('квоты 2/5/10/20 и произвольные, персист в KV', () async {
      expect(TieredStorageManager.presetQuotaGb, <int>[2, 5, 10, 20]);
      final manager = createManager();
      var report = await manager.initialize();
      expect(manager.quotaGb, TieredStorageManager.defaultQuota);
      expect(report.quotaBytes, TieredStorageManager.defaultQuota * _gb);
      expect(
        await db.getKv(KvKeys.v2OfflineQuotaGb),
        '${TieredStorageManager.defaultQuota}',
      );
      await _insert(
        repository,
        1,
        sizeBytes: _gbBytes(0.5),
        tier: 1,
        verified: true,
      );
      await _insert(repository, 2, sizeBytes: _gbBytes(0.25), tier: 2);
      report = await manager.setQuotaGb(2);
      expect(report.quotaGb, 2);
      expect(report.quotaBytes, 2 * _gb);
      expect(report.usedBytes, _gbBytes(0.5));
      expect(report.thresholdBytes, (2 * _gb * 0.9).floor());
      expect(await db.getKv(KvKeys.v2OfflineQuotaGb), '2');
      expect(
        await db.getKv(KvKeys.v2OfflineCacheUsedBytes),
        '${_gbBytes(0.5)}',
      );
      expect(manager.quotaBytes, 2 * _gb);
      for (final gb in TieredStorageManager.presetQuotaGb) {
        await manager.setQuotaGb(gb);
        expect(manager.quotaGb, gb);
      }
      await manager.setQuotaGb(7);
      expect(manager.quotaGb, 7);
      expect(() => manager.setQuotaGb(0), throwsArgumentError);
      expect(() => manager.setQuotaGb(5000), throwsArgumentError);

      final reopened = createManager();
      final loaded = await reopened.initialize();
      expect(reopened.quotaGb, 7);
      expect(loaded.usedBytes, _gbBytes(0.5));
      await reopened.close();
      await manager.close();
    });

    test('pin/unpin/touch/promote и запрет действий с корзиной', () async {
      final manager = createManager();
      await manager.initialize();
      final cold = await _insert(repository, 1, tier: 2);
      expect(cold.tierLevel, 2);
      final pinned = await manager.pin(cold.id);
      expect(pinned.isPinned, isTrue);
      expect(pinned.tierLevel, TieredStorageManager.tierPinned);
      final unpinned = await manager.unpin(cold.id);
      expect(unpinned.isPinned, isFalse);
      expect(unpinned.tierLevel, TieredStorageManager.tierHot);
      final touched = await manager.touch(cold.id);
      final firstAccess = touched.lastAccessedAtMs;
      expect(firstAccess, now.millisecondsSinceEpoch);
      final touchedAgain = await manager.touch(cold.id);
      expect(touchedAgain.lastAccessedAtMs, greaterThan(firstAccess));
      final promoted = await manager.promoteToHot(cold.id);
      expect(promoted.tierLevel, TieredStorageManager.tierHot);

      final trashed = await _insert(repository, 2, tier: 1, trashed: true);
      await expectLater(manager.pin(trashed.id), throwsStateError);
      await expectLater(manager.promoteToHot(trashed.id), throwsStateError);
      await expectLater(manager.pin('missing'), throwsStateError);
      expect(await manager.evictToCold(trashed.id), isFalse);
      await manager.close();
    });

    test('LRU: touch меняет порядок вытеснения, pinned защищён', () async {
      final manager = createManager();
      await manager.initialize();
      await manager.setQuotaGb(2);
      await _insert(
        repository,
        1,
        sizeBytes: _gbBytes(1.1),
        tier: 0,
        pinned: true,
        createdAtMs: 10,
      );
      await _insert(
        repository,
        2,
        sizeBytes: _gbBytes(0.4),
        tier: 1,
        verified: true,
        createdAtMs: 20,
        lastAccessedAtMs: 100,
      );
      await _insert(
        repository,
        3,
        sizeBytes: _gbBytes(0.4),
        tier: 1,
        verified: true,
        createdAtMs: 30,
        lastAccessedAtMs: 200,
      );
      final x = await repository.getByBlake3(_blake(2));
      final y = await repository.getByBlake3(_blake(3));
      final pinned = await repository.getByBlake3(_blake(1));
      expect(x, isNotNull);
      expect(y, isNotNull);
      expect(pinned, isNotNull);

      await manager.touch(x!.id);
      final result = await manager.enforceQuota();
      expect(result.evictedAssetIds, <String>[y!.id]);
      expect(result.freedBytes, _gbBytes(0.4));
      expect(deletedOriginals, <String>['${y.id}:photos/img_3.jpg']);
      final xAfter = await repository.getById(x.id);
      final yAfter = await repository.getById(y.id);
      final pinnedAfter = await repository.getById(pinned!.id);
      expect(xAfter!.tierLevel, TieredStorageManager.tierHot);
      expect(yAfter!.tierLevel, TieredStorageManager.tierCold);
      expect(pinnedAfter!.tierLevel, TieredStorageManager.tierPinned);
      expect(pinnedAfter.isPinned, isTrue);
      expect(await manager.evictToCold(pinnedAfter.id), isFalse);
      expect(
        deletedOriginals.where((entry) => entry.startsWith(pinnedAfter.id)),
        isEmpty,
      );
      await manager.close();
    });

    test('вытеснение только при syncedVerified/ПК/Telegram', () async {
      final manager = createManager();
      await manager.initialize();
      await manager.setQuotaGb(2);
      final unsynced = await _insert(
        repository,
        1,
        sizeBytes: _gbBytes(1.0),
        tier: 1,
        createdAtMs: 10,
        lastAccessedAtMs: 1,
      );
      final synced = await _insert(
        repository,
        2,
        sizeBytes: _gbBytes(0.9),
        tier: 1,
        verified: true,
        createdAtMs: 20,
        lastAccessedAtMs: 2,
      );
      final result = await manager.enforceQuota();
      expect(result.evictedAssetIds, <String>[synced.id]);
      expect(result.skippedUnsynced, 1);
      expect(deletedOriginals, <String>['${synced.id}:photos/img_2.jpg']);
      final unsyncedAfter = await repository.getById(unsynced.id);
      expect(unsyncedAfter!.tierLevel, TieredStorageManager.tierHot);

      final allUnsyncedManager = createManager();
      await db.delete(db.mediaAssets).go();
      await _insert(
        repository,
        3,
        sizeBytes: _gbBytes(1.0),
        tier: 1,
        createdAtMs: 1,
      );
      await _insert(
        repository,
        4,
        sizeBytes: _gbBytes(1.0),
        tier: 1,
        createdAtMs: 2,
      );
      final blocked = await allUnsyncedManager.enforceQuota();
      expect(blocked.evictedAssetIds, isEmpty);
      expect(blocked.skippedUnsynced, 2);
      expect(blocked.usedBytes, _gbBytes(2.0));
      final report = await allUnsyncedManager.buildReport();
      expect(report.overThreshold, isTrue);
      expect(report.evictableBytes, 0);
      await allUnsyncedManager.close();
      await manager.close();
    });

    test(
      'syncedLocalPc/syncedTg дают право на вытеснение, trashed — нет',
      () async {
        final manager = createManager();
        await manager.initialize();
        await manager.setQuotaGb(2);
        final trashed = await _insert(
          repository,
          1,
          sizeBytes: _gbBytes(0.8),
          tier: 1,
          verified: true,
          trashed: true,
          createdAtMs: 1,
          lastAccessedAtMs: 1,
        );
        final localPc = await _insert(
          repository,
          2,
          sizeBytes: _gbBytes(0.5),
          tier: 1,
          localPc: true,
          createdAtMs: 2,
          lastAccessedAtMs: 2,
        );
        final tg = await _insert(
          repository,
          3,
          sizeBytes: _gbBytes(0.5),
          tier: 1,
          tg: true,
          createdAtMs: 3,
          lastAccessedAtMs: 3,
        );
        await _insert(
          repository,
          4,
          sizeBytes: _gbBytes(1.4),
          tier: 0,
          pinned: true,
          createdAtMs: 4,
          lastAccessedAtMs: 4,
        );
        // active usage = 1.4 pinned + 0.5 + 0.5 = 2.4 > 1.8 ГБ.
        final result = await manager.enforceQuota();
        expect(result.evictedAssetIds, <String>[localPc.id, tg.id]);
        expect(result.freedBytes, _gbBytes(1.0));
        expect(deletedOriginals, hasLength(2));
        final trashedAfter = await repository.getById(trashed.id);
        expect(trashedAfter!.tierLevel, TieredStorageManager.tierHot);
        final report = await manager.buildReport();
        expect(report.usedBytes, _gbBytes(1.4));
        expect(report.tier0Count, 1);
        expect(report.tier2Count, 2);
        expect(report.trashedCount, 1);
        expect(TieredStorageManager.isEvictableAsset(trashedAfter), isFalse);
        await manager.close();
      },
    );

    test(
      'pinned сверх квоты не вытесняется, отчёт показывает превышение',
      () async {
        final manager = createManager();
        await manager.initialize();
        await manager.setQuotaGb(2);
        final pinned = await _insert(
          repository,
          1,
          sizeBytes: _gbBytes(2.1),
          tier: 0,
          pinned: true,
        );
        final report = await manager.buildReport();
        expect(report.usedBytes, _gbBytes(2.1));
        expect(report.overThreshold, isTrue);
        expect(report.overQuota, isTrue);
        expect(report.usageFraction, closeTo(1.05, 1e-6));
        expect(report.usagePercent, closeTo(105, 1e-4));
        final result = await manager.enforceQuota();
        expect(result.evictedAssetIds, isEmpty);
        expect(deletedOriginals, isEmpty);
        final remaining = await repository.getById(pinned.id);
        expect(remaining!.tierLevel, TieredStorageManager.tierPinned);
        expect(remaining.isPinned, isTrue);
        await manager.close();
      },
    );

    test('колбэк превью, ошибки колбэка и поток событий', () async {
      final manager = createManager();
      await manager.initialize();
      final events = <StorageEventType>[];
      final subscription = manager.events.listen(
        (event) => events.add(event.type),
      );
      final asset = await _insert(
        repository,
        1,
        tier: 2,
        previewPath: 'previews/1.webp',
      );
      await manager.pin(asset.id);
      await manager.unpin(asset.id);
      await manager.touch(asset.id);
      expect(await manager.deletePreview(asset.id), isTrue);
      expect(deletedPreviews, <String>['${asset.id}:previews/1.webp']);
      expect(await manager.deletePreview(asset.id), isFalse);
      final afterPreview = await repository.getById(asset.id);
      expect(afterPreview!.previewPath, isNull);

      await db.delete(db.mediaAssets).go();
      await manager.setQuotaGb(2);
      await _insert(
        repository,
        2,
        sizeBytes: _gbBytes(1.9),
        tier: 1,
        verified: true,
      );
      await manager.enforceQuota();
      await Future<void>.delayed(Duration.zero);
      expect(events, contains(StorageEventType.pinned));
      expect(events, contains(StorageEventType.unpinned));
      expect(events, contains(StorageEventType.accessed));
      expect(events, contains(StorageEventType.previewDeleted));
      expect(events, contains(StorageEventType.evictedToCold));
      expect(events, contains(StorageEventType.quotaEnforced));
      await subscription.cancel();

      final failing = TieredStorageManager(
        db,
        clock: () => now,
        onDeleteOriginal: (path, id) async {
          throw StateError('диск занят');
        },
      );
      await failing.initialize();
      await db.delete(db.mediaAssets).go();
      final victim = await _insert(
        repository,
        3,
        sizeBytes: _gbBytes(1.9),
        tier: 1,
        verified: true,
      );
      await expectLater(failing.enforceQuota(), throwsStateError);
      final stillHot = await repository.getById(victim.id);
      expect(stillHot!.tierLevel, TieredStorageManager.tierHot);
      await failing.close();
      await manager.close();
    });
  });

  group('OfflineMediaRepository', () {
    late AppDatabase db;
    late OfflineMediaRepository repository;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repository = OfflineMediaRepository(
        db,
        clock: () => DateTime.utc(2026, 1, 1),
      );
    });

    tearDown(() async {
      await db.close();
    });

    test(
      'CRUD: upsert по blake3, UUID v4, soft delete/restore, privacy, synced',
      () async {
        final first = await repository.upsertMediaAsset(
          MediaAssetDraft(
            blake3: _blake(1).toUpperCase(),
            relativePath: 'DCIM\\2026\\photo.jpg',
            mimeType: 'IMAGE/JPEG',
            sizeBytes: 100,
            createdAtMs: 10,
            modifiedAtMs: 20,
            metadataJson: '{"camera":"Pixel"}',
            latitude: 55.75,
            longitude: 37.61,
            tierLevel: 1,
            updatedAtMs: 30,
          ),
        );
        expect(OfflineMediaRepository.isUuidV4(first.id), isTrue);
        expect(first.blake3, _blake(1));
        expect(first.relativePath, 'DCIM/2026/photo.jpg');
        expect(first.mimeType, 'image/jpeg');
        expect(first.latitude, 55.75);
        expect(first.longitude, 37.61);
        final same = await repository.upsertMediaAsset(
          MediaAssetDraft(
            blake3: _blake(1),
            relativePath: 'DCIM/2026/photo.jpg',
            mimeType: 'image/jpeg',
            sizeBytes: 200,
            createdAtMs: 10,
            modifiedAtMs: 25,
            tierLevel: 2,
            updatedAtMs: 40,
          ),
        );
        expect(same.id, first.id);
        expect(same.sizeBytes, 200);
        expect(same.metadataJson, '{}');
        expect(await repository.getById(first.id), isNotNull);
        expect((await repository.getByBlake3(_blake(1)))!.id, first.id);
        expect(await repository.getById('missing'), isNull);
        expect(await repository.getByBlake3(_blake(999)), isNull);

        final trashed = await repository.softDelete(first.id, atMs: 100);
        expect(trashed.isTrashed, isTrue);
        expect(trashed.updatedAtMs, 100);
        expect((await repository.getById(first.id))!.isTrashed, isTrue);
        final restored = await repository.restore(first.id, atMs: 110);
        expect(restored.isTrashed, isFalse);
        expect(restored.updatedAtMs, 110);

        final strict = await repository.setPrivacyOverride(
          first.id,
          'STRICT_LOCAL',
        );
        expect(strict.privacyOverride, 'STRICT_LOCAL');
        final cleared = await repository.setPrivacyOverride(first.id, null);
        expect(cleared.privacyOverride, isNull);
        expect(
          () => repository.setPrivacyOverride(first.id, 'BAD'),
          throwsArgumentError,
        );
        final synced = await repository.markSynced(
          first.id,
          localPc: true,
          verified: true,
          atMs: 200,
        );
        expect(synced.syncedLocalPc, isTrue);
        expect(synced.syncedVerified, isTrue);
        expect(synced.syncedTg, isFalse);
        expect(synced.updatedAtMs, 200);
        final syncedTg = await repository.markSynced(first.id, tg: true);
        expect(syncedTg.syncedTg, isTrue);
        expect(syncedTg.syncedLocalPc, isTrue);
        await expectLater(repository.markSynced(first.id), throwsArgumentError);
        final withPreview = await repository.setPreviewPath(
          first.id,
          'previews/photo.webp',
        );
        expect(withPreview.previewPath, 'previews/photo.webp');
        final withoutPreview = await repository.setPreviewPath(first.id, '  ');
        expect(withoutPreview.previewPath, isNull);

        expect(await repository.deleteHard(first.id), isTrue);
        expect(await repository.deleteHard(first.id), isFalse);
        expect(await repository.getById(first.id), isNull);
      },
    );

    test('валидация полей и путей', () async {
      Future<void> expectInvalid(MediaAssetDraft draft) async {
        await expectLater(
          repository.upsertMediaAsset(draft),
          throwsArgumentError,
        );
      }

      await expectInvalid(_draft(1, path: '../evil.jpg'));
      await expectInvalid(_draft(1, path: '/absolute/evil.jpg'));
      await expectInvalid(_draft(1, path: 'C:/Windows/evil.jpg'));
      await expectInvalid(_draft(1, path: 'photos//a.jpg'));
      await expectInvalid(
        MediaAssetDraft(
          blake3: 'short',
          relativePath: 'photos/a.jpg',
          mimeType: 'image/jpeg',
          sizeBytes: 1,
          createdAtMs: 1,
          modifiedAtMs: 1,
        ),
      );
      await expectInvalid(
        MediaAssetDraft(
          blake3: _blake(2),
          relativePath: 'photos/a.jpg',
          mimeType: '',
          sizeBytes: 1,
          createdAtMs: 1,
          modifiedAtMs: 1,
        ),
      );
      await expectInvalid(
        MediaAssetDraft(
          blake3: _blake(2),
          relativePath: 'photos/a.jpg',
          mimeType: 'image/jpeg',
          sizeBytes: -1,
          createdAtMs: 1,
          modifiedAtMs: 1,
        ),
      );
      await expectInvalid(
        MediaAssetDraft(
          blake3: _blake(2),
          relativePath: 'photos/a.jpg',
          mimeType: 'image/jpeg',
          sizeBytes: 1,
          createdAtMs: -1,
          modifiedAtMs: 1,
        ),
      );
      await expectInvalid(
        MediaAssetDraft(
          blake3: _blake(2),
          relativePath: 'photos/a.jpg',
          mimeType: 'image/jpeg',
          sizeBytes: 1,
          createdAtMs: 1,
          modifiedAtMs: 1,
          latitude: 95,
        ),
      );
      await expectInvalid(
        MediaAssetDraft(
          blake3: _blake(2),
          relativePath: 'photos/a.jpg',
          mimeType: 'image/jpeg',
          sizeBytes: 1,
          createdAtMs: 1,
          modifiedAtMs: 1,
          longitude: 181,
        ),
      );
      await expectInvalid(_draft(2, metadataJson: 'not-json'));
      await expectInvalid(_draft(2, metadataJson: '[1,2]'));
      await expectInvalid(_draft(2, tier: 3));
      await expectInvalid(_draft(2, pinned: false, tier: 2).copyWithTier(-1));
      expect(await repository.countAssets(), 0);
      // Валидный pinned принудительно переводится в Tier 0.
      final pinned = await repository.upsertMediaAsset(
        _draft(3, tier: 2, pinned: true),
      );
      expect(pinned.tierLevel, 0);
      expect(pinned.isPinned, isTrue);
      expect(
        () => OfflineMediaRepository.normalizeBlake3('x'),
        throwsArgumentError,
      );
      expect(
        () => OfflineMediaRepository.validateRelativePath('..'),
        throwsArgumentError,
      );
    });

    test(
      'timeline 1050 элементов: keyset/offset, фильтры и виртуализация',
      () async {
        const total = 1050;
        final drafts = <MediaAssetDraft>[];
        var expectedActive = 0;
        var expectedTrashed = 0;
        var expectedPinned = 0;
        final expectedTierCounts = <int, int>{0: 0, 1: 0, 2: 0};
        final expectedTypeCounts = <String, int>{
          'image': 0,
          'video': 0,
          'audio': 0,
          'document': 0,
        };
        var expectedTotalBytes = 0;
        var expectedActiveBytes = 0;
        var expectedTrashedBytes = 0;
        for (var i = 0; i < total; i++) {
          final trashed = i % 23 == 0;
          final pinned = !trashed && i % 17 == 0;
          final tier = pinned ? 0 : (i % 2 == 0 ? 1 : 2);
          final mime = switch (i % 4) {
            0 => 'image/jpeg',
            1 => 'video/mp4',
            2 => 'audio/mpeg',
            _ => 'application/pdf',
          };
          final size = 1000 + i;
          final category = switch (i % 4) {
            0 => 'image',
            1 => 'video',
            2 => 'audio',
            _ => 'document',
          };
          final createdAt = 1000000 - (i ~/ 3);
          drafts.add(
            MediaAssetDraft(
              blake3: _blake(10000 + i),
              relativePath: 'photos/item_$i.jpg',
              mimeType: mime,
              sizeBytes: size,
              createdAtMs: createdAt,
              modifiedAtMs: createdAt,
              metadataJson: jsonEncode(<String, dynamic>{
                'index': i,
                'caption': 'item $i',
              }),
              tierLevel: tier,
              isPinned: pinned,
              isTrashed: trashed,
              updatedAtMs: createdAt,
            ),
          );
          expectedTotalBytes += size;
          if (trashed) {
            expectedTrashed++;
            expectedTrashedBytes += size;
          } else {
            expectedActive++;
            expectedActiveBytes += size;
            expectedTierCounts[tier] = (expectedTierCounts[tier] ?? 0) + 1;
            expectedTypeCounts[category] =
                (expectedTypeCounts[category] ?? 0) + 1;
            if (pinned) {
              expectedPinned++;
            }
          }
        }
        expect(await repository.upsertMany(drafts), total);
        expect(await repository.countAssets(includeTrashed: true), total);
        expect(
          await repository.countAssets(includeTrashed: false),
          expectedActive,
        );

        final counts = await repository.counts();
        expect(counts.totalAssets, total);
        expect(counts.activeAssets, expectedActive);
        expect(counts.trashedAssets, expectedTrashed);
        expect(counts.pinnedAssets, expectedPinned);
        expect(counts.totalBytes, expectedTotalBytes);
        expect(counts.activeBytes, expectedActiveBytes);
        expect(counts.trashedBytes, expectedTrashedBytes);
        expect(counts.tierCounts, expectedTierCounts);
        expect(counts.typeCounts, expectedTypeCounts);
        expect(counts.images, expectedTypeCounts['image']);
        expect(counts.videos, expectedTypeCounts['video']);
        expect(counts.audio, expectedTypeCounts['audio']);
        expect(counts.documents, expectedTypeCounts['document']);

        // Page 1 и page 2: keyset и offset дают одинаковый порядок.
        final page1 = await repository.loadTimeline(
          const TimelineQuery(limit: 100),
        );
        expect(page1.items, hasLength(100));
        expect(page1.total, expectedActive);
        expect(page1.hasMore, isTrue);
        expect(page1.nextCursor, isNotNull);
        final offsetPage2 = await repository.loadTimeline(
          const TimelineQuery(limit: 100, offset: 100),
        );
        final keysetPage2 = await repository.loadTimeline(
          TimelineQuery(limit: 100, cursor: page1.nextCursor),
        );
        expect(
          keysetPage2.items.map((item) => item.id).toList(),
          offsetPage2.items.map((item) => item.id).toList(),
        );
        expect(
          page1.items
              .map((item) => item.id)
              .toSet()
              .intersection(keysetPage2.items.map((item) => item.id).toSet()),
          isEmpty,
        );

        // Полный keyset-обход: без дублей, порядок createdAt DESC, id DESC.
        final seen = <String>{};
        MediaTimelineCursor? cursor;
        var pageCount = 0;
        while (true) {
          final page = await repository.loadTimeline(
            TimelineQuery(limit: 100, cursor: cursor),
          );
          pageCount++;
          expect(page.items.length, lessThanOrEqualTo(100));
          for (final item in page.items) {
            expect(seen.add(item.id), isTrue);
            expect(item.isTrashed, isFalse);
          }
          for (var i = 1; i < page.items.length; i++) {
            final previous = page.items[i - 1];
            final current = page.items[i];
            final byTime = previous.createdAtMs.compareTo(current.createdAtMs);
            expect(
              byTime > 0 ||
                  (byTime == 0 && previous.id.compareTo(current.id) > 0),
              isTrue,
            );
          }
          if (!page.hasMore) {
            break;
          }
          cursor = page.nextCursor;
          expect(cursor, isNotNull);
          expect(pageCount, lessThan(20));
        }
        expect(seen, hasLength(expectedActive));
        expect(pageCount, (expectedActive / 100).ceil());

        // includeTrashed и фильтры.
        final allTrashedPage = await repository.loadTimeline(
          const TimelineQuery(includeTrashed: true, limit: 500),
        );
        expect(allTrashedPage.total, total);
        final images = await _collectAll(
          repository,
          const TimelineQuery(type: MediaTypeFilter.images, limit: 120),
        );
        expect(images, hasLength(expectedTypeCounts['image']));
        expect(
          images.every((item) => item.mimeType.startsWith('image/')),
          isTrue,
        );
        final videos = await _collectAll(
          repository,
          const TimelineQuery(type: MediaTypeFilter.videos, limit: 120),
        );
        expect(videos, hasLength(expectedTypeCounts['video']));
        final audio = await _collectAll(
          repository,
          const TimelineQuery(type: MediaTypeFilter.audio, limit: 120),
        );
        expect(audio, hasLength(expectedTypeCounts['audio']));
        final documents = await _collectAll(
          repository,
          const TimelineQuery(type: MediaTypeFilter.documents, limit: 120),
        );
        expect(documents, hasLength(expectedTypeCounts['document']));
        final pinnedOnly = await _collectAll(
          repository,
          const TimelineQuery(pinnedOnly: true, limit: 120),
        );
        expect(pinnedOnly, hasLength(expectedPinned));
        expect(pinnedOnly.every((item) => item.isPinned), isTrue);
        final tierTwo = await _collectAll(
          repository,
          const TimelineQuery(tierLevel: 2, limit: 120),
        );
        expect(tierTwo, hasLength(expectedTierCounts[2]));
        expect(tierTwo.every((item) => item.tierLevel == 2), isTrue);

        expect(
          () => repository.loadTimeline(const TimelineQuery(limit: 0)),
          throwsArgumentError,
        );
        expect(
          () => repository.loadTimeline(
            const TimelineQuery(limit: OfflineMediaRepository.maxPageLimit + 1),
          ),
          throwsArgumentError,
        );
        expect(
          () => repository.loadTimeline(const TimelineQuery(offset: -1)),
          throwsArgumentError,
        );
        expect(
          () => repository.loadTimeline(const TimelineQuery(tierLevel: 4)),
          throwsArgumentError,
        );
        expect(
          () => repository.loadTimeline(
            const TimelineQuery(
              cursor: MediaTimelineCursor(createdAtMs: 1, id: 'x'),
              offset: 5,
            ),
          ),
          throwsArgumentError,
        );
      },
    );

    test(
      'поиск по метаданным и ai_asset_annotations, экранирование LIKE',
      () async {
        final metadataAsset = await repository.upsertMediaAsset(
          MediaAssetDraft(
            blake3: _blake(1),
            relativePath: 'photos/sunset.jpg',
            mimeType: 'image/jpeg',
            sizeBytes: 10,
            createdAtMs: 10,
            modifiedAtMs: 10,
            metadataJson: jsonEncode(<String, dynamic>{
              'caption': 'Sunset Beach',
              'tags': <String>['море', '100%'],
            }),
            updatedAtMs: 10,
          ),
        );
        final annotationAsset = await repository.upsertMediaAsset(
          MediaAssetDraft(
            blake3: _blake(2),
            relativePath: 'docs/receipt.jpg',
            mimeType: 'image/jpeg',
            sizeBytes: 20,
            createdAtMs: 20,
            modifiedAtMs: 20,
            updatedAtMs: 20,
          ),
        );
        await db
            .into(db.aiAssetAnnotations)
            .insert(
              AiAssetAnnotationsCompanion.insert(
                id: 'ann-1',
                assetId: annotationAsset.id,
                captionRu: const Value<String>('Квитанция за интернет'),
                extractedText: const Value<String>('Итого 1234.56 руб.'),
                detectedCategory: const Value<String?>('receipt'),
                structuredJson: const Value<String>('{"total":1234.56}'),
              ),
            );
        final byMetadata = await repository.search('Sunset');
        expect(byMetadata.items.map((item) => item.id).toList(), <String>[
          metadataAsset.id,
        ]);
        expect(byMetadata.total, 1);
        final byCaption = await repository.search('Квитанция');
        expect(byCaption.items.map((item) => item.id).toList(), <String>[
          annotationAsset.id,
        ]);
        final byOcr = await repository.search('1234.56');
        expect(byOcr.items.map((item) => item.id).toList(), <String>[
          annotationAsset.id,
        ]);
        final byCategory = await repository.search('receipt');
        expect(byCategory.items.map((item) => item.id).toList(), <String>[
          annotationAsset.id,
        ]);
        final byWildcard = await repository.search('%');
        expect(byWildcard.items.map((item) => item.id).toList(), <String>[
          metadataAsset.id,
        ]);
        final noMatch = await repository.search('nonexistent-query');
        expect(noMatch.items, isEmpty);
        expect(noMatch.total, 0);
        final filtered = await repository.search(
          'Sunset',
          type: MediaTypeFilter.videos,
        );
        expect(filtered.items, isEmpty);
        final emptyQuery = await repository.search('   ');
        expect(emptyQuery.total, 2);
        expect(() => repository.search('x', limit: 0), throwsArgumentError);
        expect(() => repository.search('x', limit: 501), throwsArgumentError);
        expect(() => repository.search('x', offset: -1), throwsArgumentError);
        expect(() => repository.search('x', tierLevel: 7), throwsArgumentError);
      },
    );

    test('каскадное удаление векторов, лиц и аннотаций', () async {
      final asset = await repository.upsertMediaAsset(_draft(1));
      await db
          .into(db.vecClipEmbeddings)
          .insert(
            VecClipEmbeddingsCompanion.insert(
              assetId: asset.id,
              dimensions: 512,
              vectorInt8: Uint8List(512),
              scale: const Value<double>(0.01),
            ),
          );
      await db
          .into(db.faceClusters)
          .insert(
            FaceClustersCompanion.insert(
              id: 'cluster-1',
              memberCount: const Value<int>(1),
              centroid: Value<Uint8List?>(Uint8List(512 * 4)),
            ),
          );
      await db
          .into(db.faceDetections)
          .insert(
            FaceDetectionsCompanion.insert(
              id: 'det-1',
              assetId: asset.id,
              clusterId: const Value<String?>('cluster-1'),
              embedding: Uint8List(512 * 4),
            ),
          );
      await db
          .into(db.aiAssetAnnotations)
          .insert(
            AiAssetAnnotationsCompanion.insert(id: 'ann-1', assetId: asset.id),
          );
      expect(await db.select(db.vecClipEmbeddings).get(), hasLength(1));
      expect(await db.select(db.faceDetections).get(), hasLength(1));
      expect(await db.select(db.aiAssetAnnotations).get(), hasLength(1));
      expect(await repository.deleteHard(asset.id), isTrue);
      expect(await db.select(db.vecClipEmbeddings).get(), isEmpty);
      expect(await db.select(db.faceDetections).get(), isEmpty);
      expect(await db.select(db.aiAssetAnnotations).get(), isEmpty);
      expect(await db.select(db.faceClusters).get(), hasLength(1));
      expect(await db.select(db.mediaAssets).get(), isEmpty);
    });

    test(
      'VectorIndex влияет на tier/trashed при поиске (интеграция)',
      () async {
        final asset = await repository.upsertMediaAsset(
          _draft(1, tier: 1, path: 'photos/a.jpg'),
        );
        final vector = List<double>.filled(512, 0.0)..[0] = 1.0;
        final index = VectorIndexService(db);
        await index.upsertVector(
          assetId: asset.id,
          modelId: 'siglip',
          vector: vector,
        );
        expect((await index.search(vector, minScore: 0.9)).hits, hasLength(1));
        await repository.softDelete(asset.id);
        expect((await index.search(vector, minScore: 0.9)).hits, isEmpty);
        expect(
          (await index.search(
            vector,
            minScore: 0.9,
            includeTrashed: true,
          )).hits,
          hasLength(1),
        );
      },
    );
  });
}

extension on MediaAssetDraft {
  MediaAssetDraft copyWithTier(int tier) => MediaAssetDraft(
    blake3: blake3,
    relativePath: relativePath,
    mimeType: mimeType,
    sizeBytes: sizeBytes,
    createdAtMs: createdAtMs,
    modifiedAtMs: modifiedAtMs,
    metadataJson: metadataJson,
    latitude: latitude,
    longitude: longitude,
    tierLevel: tier,
    isPinned: isPinned,
    syncedLocalPc: syncedLocalPc,
    syncedVerified: syncedVerified,
    syncedTg: syncedTg,
    isTrashed: isTrashed,
    privacyOverride: privacyOverride,
    previewPath: previewPath,
    lastAccessedAtMs: lastAccessedAtMs,
    updatedAtMs: updatedAtMs,
  );
}

Future<List<MediaAsset>> _collectAll(
  OfflineMediaRepository repository,
  TimelineQuery query,
) async {
  final result = <MediaAsset>[];
  MediaTimelineCursor? cursor = query.cursor;
  while (true) {
    final page = await repository.loadTimeline(
      TimelineQuery(
        type: query.type,
        includeTrashed: query.includeTrashed,
        pinnedOnly: query.pinnedOnly,
        tierLevel: query.tierLevel,
        limit: query.limit,
        cursor: cursor,
      ),
    );
    result.addAll(page.items);
    if (!page.hasMore) {
      break;
    }
    cursor = page.nextCursor;
  }
  return result;
}
