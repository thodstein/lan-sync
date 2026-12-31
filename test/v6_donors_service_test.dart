import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/v2/donors/donor_feature_service.dart';
import 'package:lan_sync/v2/media/offline_media_repository.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late AppDatabase db;
  late FixedClock clock;
  late DonorFeatureService service;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    clock = FixedClock(DateTime.utc(2026, 7, 22, 12));
    service = DonorFeatureService(db, clock: clock.now);
  });

  tearDown(() async {
    await db.close();
  });

  Future<void> seedMedia() async {
    final media = OfflineMediaRepository(db, clock: clock.now);
    Future<MediaAsset> add(
      String blake, {
      required String path,
      required String mime,
      required int createdMs,
      required int size,
      String metadata = '{}',
      bool pinned = false,
      bool localPc = false,
      bool verified = false,
      bool telegram = false,
      bool trashed = false,
      double? lat,
      double? lon,
      String? preview,
      int tier = 2,
    }) {
      return media.upsertMediaAsset(
        MediaAssetDraft(
          blake3: blake,
          relativePath: path,
          mimeType: mime,
          sizeBytes: size,
          createdAtMs: createdMs,
          modifiedAtMs: createdMs,
          metadataJson: metadata,
          isPinned: pinned,
          syncedLocalPc: localPc,
          syncedVerified: verified,
          syncedTg: telegram,
          isTrashed: trashed,
          latitude: lat,
          longitude: lon,
          previewPath: preview,
          tierLevel: tier,
        ),
      );
    }

    await add(
      '1' * 64,
      path: 'photos/beach.jpg',
      mime: 'image/jpeg',
      createdMs: DateTime.utc(2026, 7, 10).millisecondsSinceEpoch,
      size: 1000,
      pinned: true,
      localPc: true,
      verified: true,
      lat: 55.75,
      lon: 37.61,
      preview: '/previews/beach.webp',
      tier: 0,
    );
    await add(
      '2' * 64,
      path: 'photos/forest.jpg',
      mime: 'image/jpeg',
      createdMs: DateTime.utc(2026, 7, 15).millisecondsSinceEpoch,
      size: 2000,
    );
    await add(
      '3' * 64,
      path: 'Screenshots/screen.png',
      mime: 'image/png',
      createdMs: DateTime.utc(2026, 7, 20).millisecondsSinceEpoch,
      size: 3000,
      metadata: '{"screenshot":true}',
    );
    await add(
      '4' * 64,
      path: 'videos/clip.mp4',
      mime: 'video/mp4',
      createdMs: DateTime.utc(2025, 12, 31).millisecondsSinceEpoch,
      size: 4000,
      telegram: true,
      tier: 1,
    );
    await add(
      '5' * 64,
      path: 'docs/receipt.pdf',
      mime: 'application/pdf',
      createdMs: DateTime.utc(2026, 7, 21).millisecondsSinceEpoch,
      size: 5000,
    );
    await add(
      '6' * 64,
      path: 'music/song.mp3',
      mime: 'audio/mpeg',
      createdMs: DateTime.utc(2026, 1, 5).millisecondsSinceEpoch,
      size: 6000,
    );
    await add(
      '7' * 64,
      path: 'photos/old-trashed.jpg',
      mime: 'image/jpeg',
      createdMs: DateTime.utc(2024, 3, 1).millisecondsSinceEpoch,
      size: 7000,
      trashed: true,
    );
  }

  test('smartAlbums: типы, периоды, избранное, гео, синхронизация', () async {
    await seedMedia();
    final albums = await service.smartAlbums(limit: 100);
    final byId = <String, SmartAlbum>{
      for (final album in albums) album.id: album,
    };

    expect(albums.any((album) => album.id == 'year:2024'), isFalse);
    expect(byId['type:photos']?.count, 2);
    expect(byId['type:videos']?.count, 1);
    expect(byId['type:screenshots']?.count, 1);
    expect(byId['type:documents']?.count, 1);
    expect(byId['type:audio']?.count, 1);
    expect(byId['pinned:favorites']?.count, 1);
    expect(byId['geo:geotagged']?.count, 1);
    expect(byId['sync:synced']?.count, 2);
    expect(byId['sync:pending']?.count, 4);
    expect(byId['year:2026']?.count, 5);
    expect(byId['year:2025']?.count, 1);
    expect(byId['month:2026-07']?.count, 4);
    expect(byId['month:2026-07']?.period, '2026-07');
    expect(byId['month:2026-07']?.title, 'Июль 2026');
    expect(byId['month:2026-07']?.titleKey, 'Июль');
    expect(byId['month:2026-07']?.totalBytes, 11000);
    expect(byId['month:2026-07']?.coverAssetId, isNotNull);
    expect(byId['pinned:favorites']?.coverPreviewPath, '/previews/beach.webp');
    expect(byId['type:photos']?.totalBytes, 3000);

    final byCount = await service.smartAlbums(
      sort: SmartAlbumSort.count,
      limit: 3,
    );
    expect(byCount, hasLength(3));
    expect(byCount.first.count, greaterThanOrEqualTo(byCount.last.count));
    expect(byCount.first.count, 5);

    final byName = await service.smartAlbums(sort: SmartAlbumSort.name);
    final names = byName.map((album) => album.title).toList();
    final sorted = List<String>.of(names)..sort();
    expect(names, sorted);

    final withEmpty = await service.smartAlbums(includeEmpty: true, limit: 100);
    expect(withEmpty.map((album) => album.id), contains('type:audio'));

    final limited = await service.smartAlbums(limit: 2);
    expect(limited, hasLength(2));

    final noPeriods = await service.smartAlbums(includePeriods: false);
    expect(
      noPeriods.any((album) => album.kind == SmartAlbumKind.year),
      isFalse,
    );

    // albumAssets: сортировка по дате, пагинация и лимиты.
    final july = byId['month:2026-07']!;
    final page = await service.albumAssets(july, limit: 2);
    expect(page.total, 4);
    expect(page.items, hasLength(2));
    expect(page.hasMore, isTrue);
    expect(page.items.first.relativePath, 'docs/receipt.pdf');
    expect(page.items.last.relativePath, 'Screenshots/screen.png');
    final next = await service.albumAssets(july, limit: 2, offset: 2);
    expect(next.items.map((item) => item.relativePath), <String>[
      'photos/forest.jpg',
      'photos/beach.jpg',
    ]);
    expect(next.hasMore, isFalse);
    await expectLater(
      service.albumAssets(july, limit: 0),
      throwsA(isA<ArgumentError>()),
    );
    await expectLater(
      service.albumAssets(july, offset: -1),
      throwsA(isA<ArgumentError>()),
    );
    final pending = byId['sync:pending']!;
    final pendingPage = await service.albumAssets(pending, limit: 10);
    expect(pendingPage.items, hasLength(4));
    expect(
      pendingPage.items.every(
        (item) =>
            item.isTrashed == false &&
            !item.syncedLocalPc &&
            !item.syncedVerified &&
            !item.syncedTg,
      ),
      isTrue,
    );
  });

  test('mediaInsights: статистика, tier-раскладка и health', () async {
    final empty = await service.mediaInsights();
    expect(empty.totalAssets, 0);
    expect(empty.health.score, 100);
    expect(empty.health.isHealthy, isTrue);

    await seedMedia();
    final insights = await service.mediaInsights();
    expect(insights.totalAssets, 7);
    expect(insights.activeAssets, 6);
    expect(insights.trashedAssets, 1);
    expect(insights.pinnedAssets, 1);
    expect(insights.totalBytes, 28000);
    expect(insights.activeBytes, 21000);
    expect(insights.trashedBytes, 7000);
    expect(insights.photos, 2);
    expect(insights.videos, 1);
    expect(insights.audio, 1);
    expect(insights.documents, 1);
    expect(insights.screenshots, 1);
    expect(insights.syncedLocalPc, 1);
    expect(insights.syncedVerified, 1);
    expect(insights.syncedTelegram, 1);
    expect(insights.syncedAny, 2);
    expect(insights.pendingSync, 4);
    expect(insights.geotagged, 1);
    expect(insights.tierCounts[0], 1);
    expect(insights.tierCounts[1], 1);
    expect(insights.tierCounts[2], 4);
    expect(insights.tierBytes[0], 1000);
    expect(insights.tierBytes[1], 4000);
    expect(insights.health.score, lessThan(100));
    expect(insights.health.level, MediaHealthLevel.warning);
    expect(
      insights.health.issues.map((issue) => issue.code),
      containsAll(<String>['trash_not_empty', 'pending_sync']),
    );

    // Все ассеты без копий — критичное состояние.
    final db2 = AppDatabase(NativeDatabase.memory());
    addTearDown(db2.close);
    final media2 = OfflineMediaRepository(db2, clock: clock.now);
    await media2.upsertMediaAsset(
      MediaAssetDraft(
        blake3: 'a' * 64,
        relativePath: 'photos/only.jpg',
        mimeType: 'image/jpeg',
        sizeBytes: 100,
        createdAtMs: clock.now().millisecondsSinceEpoch,
        modifiedAtMs: clock.now().millisecondsSinceEpoch,
      ),
    );
    final service2 = DonorFeatureService(db2, clock: clock.now);
    final critical = await service2.mediaInsights();
    expect(critical.pendingSync, 1);
    expect(critical.health.level, MediaHealthLevel.critical);
    expect(critical.health.score, lessThan(55));
    expect(
      critical.health.issues.map((issue) => issue.code),
      containsAll(<String>['pending_sync', 'no_backup_copy']),
    );
  });

  test('deviceHealth: онлайн, ошибки, доверие, роли и логи', () async {
    final empty = await service.deviceHealth();
    expect(empty.isEmpty, isTrue);
    expect(empty.level, DeviceHealthLevel.good);
    expect(empty.score, 100);

    final now = clock.now();
    final phone = await db.upsertPairedDevice(
      name: 'Phone',
      platform: 'android',
      publicKey: 'cGhvbmUtcHVibGljLWtleQ==',
      pairedAt: now.subtract(const Duration(days: 30)),
    );
    await db.updatePairedDevicePolicy(
      id: phone.id,
      role: 'trusted',
      groupLabel: 'Семья',
      networkPolicy: 'auto',
      lastRoute: 'lan',
      lastSeenAt: now.subtract(const Duration(minutes: 1)),
    );
    await db.setPairedDeviceLastSync(
      phone.id,
      now.subtract(const Duration(hours: 3)),
    );
    final laptop = await db.upsertPairedDevice(
      name: 'Laptop',
      platform: 'windows',
      publicKey: 'bGFwdG9wLXB1YmxpYy1rZXk=',
      pairedAt: now.subtract(const Duration(days: 90)),
    );
    await db.updatePairedDevicePolicy(
      id: laptop.id,
      role: 'owner',
      lastSeenAt: now.subtract(const Duration(minutes: 1)),
    );
    await db.setPairedDeviceRevoked(
      laptop.id,
      now.subtract(const Duration(days: 2)),
    );
    final tablet = await db.upsertPairedDevice(
      name: 'Tablet',
      platform: 'android',
      publicKey: 'dGFibGV0LXB1YmxpYy1rZXk=',
      pairedAt: now.subtract(const Duration(days: 10)),
    );
    await db.updatePairedDevicePolicy(
      id: tablet.id,
      role: 'guest',
      groupLabel: 'Гости',
    );

    final phoneKeyId = (await db.getPairedDevices())
        .firstWhere((device) => device.id == phone.id)
        .keyId;
    Future<void> transfer(
      String id, {
      required String peerId,
      required String peerName,
      required String status,
      DateTime? updatedAt,
    }) async {
      final at = updatedAt ?? now.subtract(const Duration(minutes: 5));
      await db.upsertTransferHistory(
        TransferHistoryCompanion(
          id: Value(id),
          peerId: Value(peerId),
          peerName: Value(peerName),
          fileName: Value('$id.bin'),
          category: Value('documents'),
          receivedBytes: const Value(100),
          totalBytes: const Value(100),
          incoming: const Value(false),
          status: Value(status),
          startedAt: Value(at),
          updatedAt: Value(at),
        ),
      );
    }

    await transfer(
      't1',
      peerId: phoneKeyId,
      peerName: 'Phone',
      status: 'failed',
      updatedAt: now.subtract(const Duration(minutes: 20)),
    );
    await transfer(
      't2',
      peerId: phoneKeyId,
      peerName: 'Phone',
      status: 'active',
      updatedAt: now.subtract(const Duration(minutes: 2)),
    );
    await transfer(
      't3',
      peerId: phoneKeyId,
      peerName: 'Phone',
      status: 'completed',
      updatedAt: now.subtract(const Duration(hours: 1)),
    );
    await transfer(
      't4',
      peerId: 'other-peer',
      peerName: 'Phone',
      status: 'completed',
      updatedAt: now.subtract(const Duration(hours: 2)),
    );
    await db.addLog(
      category: 'sync',
      fileName: 'a.bin',
      direction: 'out',
      status: 'failed',
      message: 'timeout',
      timestamp: now.subtract(const Duration(minutes: 10)),
    );
    await db.addLog(
      category: 'sync',
      fileName: 'b.bin',
      direction: 'in',
      status: 'error',
      message: 'network',
      timestamp: now.subtract(const Duration(minutes: 5)),
    );
    await db.addLog(
      category: 'sync',
      fileName: 'c.bin',
      direction: 'in',
      status: 'ok',
      message: 'done',
      timestamp: now.subtract(const Duration(minutes: 1)),
    );

    final health = await service.deviceHealth();
    expect(health.totalDevices, 3);
    expect(health.onlineDevices, 1);
    expect(health.revokedDevices, 1);
    expect(health.devicesWithErrors, 1);
    expect(health.activeTransfers, 1);
    expect(health.failedTransfers, 1);
    expect(health.completedTransfers, 2);
    expect(health.recentSyncErrors, 2);
    expect(health.recentLogEntries, 3);
    expect(health.lastLogAt, isNotNull);
    expect(health.level, DeviceHealthLevel.warning);

    final phoneInfo = health.devices.firstWhere((d) => d.id == phone.id);
    expect(phoneInfo.online, isTrue);
    expect(phoneInfo.status, DeviceHealthStatus.attention);
    expect(phoneInfo.trusted, isTrue);
    expect(phoneInfo.role, 'trusted');
    expect(phoneInfo.groupLabel, 'Семья');
    expect(phoneInfo.lastRoute, 'lan');
    expect(phoneInfo.activeTransfers, 1);
    expect(phoneInfo.failedTransfers, 1);
    expect(phoneInfo.completedTransfers, 2);
    expect(phoneInfo.totalTransfers, 4);
    expect(phoneInfo.issues, contains('transfer_failures'));
    expect(phoneInfo.lastSyncAt, isNotNull);

    final laptopInfo = health.devices.firstWhere((d) => d.id == laptop.id);
    expect(laptopInfo.revoked, isTrue);
    expect(laptopInfo.trusted, isFalse);
    expect(laptopInfo.online, isFalse);
    expect(laptopInfo.status, DeviceHealthStatus.revoked);
    expect(laptopInfo.issues, contains('revoked'));
    expect(laptopInfo.healthScore, 0);

    final tabletInfo = health.devices.firstWhere((d) => d.id == tablet.id);
    expect(tabletInfo.online, isFalse);
    expect(tabletInfo.trusted, isFalse);
    expect(tabletInfo.role, 'guest');
    expect(tabletInfo.status, DeviceHealthStatus.offline);
    expect(
      tabletInfo.issues,
      containsAll(<String>['offline', 'never_synced', 'no_route']),
    );
    expect(tabletInfo.healthScore, lessThan(100));

    // Время вышло за окно онлайн — Phone становится offline.
    clock.advance(const Duration(minutes: 6));
    final later = await service.deviceHealth();
    final phoneLater = later.devices.firstWhere((d) => d.id == phone.id);
    expect(phoneLater.online, isFalse);
    expect(phoneLater.issues, contains('offline'));
  });

  test('promptTemplates, hints, quickActions и donorMatrix', () {
    final templates = service.promptTemplates();
    expect(templates.length, greaterThanOrEqualTo(6));
    expect(templates.map((t) => t.id).toSet(), hasLength(templates.length));
    expect(
      templates.map((t) => t.category).toSet(),
      containsAll(<String>[
        'photo',
        'documents',
        'meeting',
        'duplicates',
        'screenshot',
        'video',
      ]),
    );
    for (final template in templates) {
      expect(template.titleKey.trim(), isNotEmpty);
      expect(template.prompt.trim(), isNotEmpty);
      expect(const <String>{
        'Open WebUI',
        'LibreChat',
        'Jan',
      }, contains(template.source));
      final lower = template.prompt.toLowerCase();
      expect(lower, isNot(contains('sk-')));
      expect(lower, isNot(contains('password')));
      expect(lower, isNot(contains('api key')));
    }

    final hints = service.nearbyShareHints();
    expect(hints, isNotEmpty);
    expect(hints.map((h) => h.id).toSet(), hasLength(hints.length));
    expect(
      hints.map((h) => h.donor),
      containsAll(<String>['LocalSend', 'KDE Connect']),
    );
    for (final hint in hints) {
      expect(hint.actionId.trim(), isNotEmpty);
      expect(hint.titleKey.trim(), isNotEmpty);
      expect(hint.descriptionKey.trim(), isNotEmpty);
    }

    final actions = service.quickActions();
    expect(actions.length, greaterThanOrEqualTo(5));
    expect(actions.map((a) => a.id).toSet(), hasLength(actions.length));
    const knownActionIds = <String>{
      'open_gallery',
      'ask_ai',
      'check_local_ai',
      'open_device_health',
      'copy_media_report',
      'open_system',
      'open_pro_clipboard',
    };
    for (final action in actions) {
      expect(knownActionIds, contains(action.id));
      expect(action.iconKey.trim(), isNotEmpty);
      expect(action.donor.trim(), isNotEmpty);
    }

    final matrix = service.donorMatrix();
    expect(matrix.length, greaterThanOrEqualTo(15));
    expect(
      matrix.map((entry) => entry.status).toSet(),
      containsAll(DonorImplementationStatus.values),
    );
    expect(
      matrix.map((entry) => entry.donor).toSet(),
      containsAll(<String>[
        'Immich',
        'Syncthing',
        'LocalSend',
        'KDE Connect',
        'Open WebUI',
        'LibreChat',
        'Jan',
        'Bitwarden / Vaultwarden',
        'KeePassXC',
        'Ollama',
        'LM Studio',
        'llama.cpp',
        'mistral.rs',
      ]),
    );
    expect(
      matrix.map((entry) => entry.donor).any((d) => d.contains('self_replace')),
      isTrue,
    );
    for (final entry in matrix) {
      expect(entry.license.trim(), isNotEmpty, reason: entry.donor);
      expect(entry.featureKey.trim(), isNotEmpty, reason: entry.donor);
      expect(entry.files.trim(), isNotEmpty, reason: entry.donor);
      expect(entry.noteKey == null || entry.noteKey!.trim().isNotEmpty, isTrue);
    }
  });
}

class FixedClock {
  FixedClock(this._value);

  DateTime _value;

  DateTime now() => _value;

  void advance(Duration duration) {
    _value = _value.add(duration);
  }
}
