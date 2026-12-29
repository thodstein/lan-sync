/// Трёхуровневое хранилище медиатеки LAN Sync v2.0 (Tier 0/1/2).
///
/// * Tier 0 (pinned) — оригиналы закреплённых ассетов хранятся постоянно
///   (`is_pinned = 1`, `tier_level = 0`) и никогда не вытесняются.
/// * Tier 1 (hot LRU) — кэш оригиналов в пределах квоты (2/5/10/20 ГБ или
///   произвольной); при заполнении выше порога 90% самые давно используемые
///   ассеты вытесняются в Tier 2, но только если у них есть проверенная копия
///   (`synced_verified = 1`) либо копия на ПК/в Telegram (`synced_local_pc`,
///   `synced_tg`).
/// * Tier 2 (cold) — в БД остаются превью и вектор; оригинал запрашивается по
///   требованию.
///
/// Вытеснение никогда не затрагивает pinned- и trashed-ассеты. Файловые
/// операции (удаление оригинала/превью) инъектируются колбэками; по умолчанию
/// менеджер только обновляет БД, не трогая диск.
library;

import 'dart:async';

import 'package:drift/drift.dart';

import '../../core/database/app_database.dart';

/// Итоговая оценка объёма кэша для 30 000 ассетов.
class StorageFootprintEstimate {
  const StorageFootprintEstimate({
    required this.assetCount,
    required this.metadataBytes,
    required this.facesVectorsBytes,
    required this.previewsBytes,
  });

  final int assetCount;
  final int metadataBytes;
  final int facesVectorsBytes;
  final int previewsBytes;

  /// Суммарный объём (метаданные + лица/векторы + превью).
  int get totalBytes => metadataBytes + facesVectorsBytes + previewsBytes;

  double get totalMegabytes => totalBytes / (1024 * 1024);
}

/// Снимок использования хранилища.
class StorageReport {
  const StorageReport({
    required this.quotaGb,
    required this.quotaBytes,
    required this.usedBytes,
    required this.thresholdBytes,
    required this.tier0Bytes,
    required this.tier1Bytes,
    required this.tier2Bytes,
    required this.tier0Count,
    required this.tier1Count,
    required this.tier2Count,
    required this.pinnedCount,
    required this.trashedCount,
    required this.totalAssets,
    required this.evictableBytes,
  });

  final int quotaGb;
  final int quotaBytes;

  /// Занято оригиналами Tier 0 + Tier 1 (не trashed).
  final int usedBytes;

  /// Порог начала вытеснения (`quotaBytes * 0.9`).
  final int thresholdBytes;

  final int tier0Bytes;
  final int tier1Bytes;
  final int tier2Bytes;
  final int tier0Count;
  final int tier1Count;
  final int tier2Count;
  final int pinnedCount;
  final int trashedCount;
  final int totalAssets;

  /// Объём Tier 1, который можно безопасно вытеснить (есть копия).
  final int evictableBytes;

  /// Доля использования квоты (0..1+).
  double get usageFraction => quotaBytes <= 0 ? 0.0 : usedBytes / quotaBytes;

  /// Процент использования квоты.
  double get usagePercent => usageFraction * 100.0;

  bool get overThreshold => usedBytes > thresholdBytes;

  bool get overQuota => usedBytes > quotaBytes;
}

/// Тип события изменения хранилища.
enum StorageEventType {
  initialized,
  quotaChanged,
  pinned,
  unpinned,
  accessed,
  promoted,
  evictedToCold,
  previewDeleted,
  quotaEnforced,
}

/// Событие менеджера хранилища.
class StorageEvent {
  const StorageEvent({
    required this.type,
    required this.timestampMs,
    this.assetId,
    this.freedBytes = 0,
  });

  final StorageEventType type;
  final int timestampMs;
  final String? assetId;
  final int freedBytes;
}

/// Результат принудительного вытеснения по квоте.
class EvictionResult {
  const EvictionResult({
    required this.evictedAssetIds,
    required this.freedBytes,
    required this.usedBytes,
    required this.skippedUnsynced,
  });

  final List<String> evictedAssetIds;
  final int freedBytes;
  final int usedBytes;

  /// Сколько кандидатов Tier 1 пропущено, так как нет подтверждённой копии.
  final int skippedUnsynced;

  int get evictedCount => evictedAssetIds.length;
}

/// Колбэк удаления файла при вытеснении/очистке.
typedef EvictionFileCallback = Future<void> Function(
  String path,
  String assetId,
);

/// Менеджер квот и уровней хранения медиатеки.
class TieredStorageManager {
  TieredStorageManager(
    this._db, {
    DateTime Function()? clock,
    this.onDeleteOriginal,
    this.onDeletePreview,
    this.defaultQuotaGb = defaultQuota,
    this.thresholdFraction = defaultThresholdFraction,
  }) : _clock = clock ?? DateTime.now {
    if (defaultQuotaGb < 1) {
      throw ArgumentError.value(
        defaultQuotaGb,
        'defaultQuotaGb',
        'Квота должна быть >= 1 ГБ',
      );
    }
    if (!thresholdFraction.isFinite ||
        thresholdFraction <= 0 ||
        thresholdFraction > 1) {
      throw ArgumentError.value(
        thresholdFraction,
        'thresholdFraction',
        'Порог должен быть в диапазоне (0..1]',
      );
    }
  }

  final AppDatabase _db;
  final DateTime Function() _clock;

  /// Колбэк удаления оригинала при вытеснении hot → cold.
  final EvictionFileCallback? onDeleteOriginal;

  /// Колбэк удаления файла превью при очистке.
  final EvictionFileCallback? onDeletePreview;

  /// Квота по умолчанию, если в KV ничего не сохранено.
  final int defaultQuotaGb;

  /// Порог заполнения (по умолчанию 0.9 = 90%).
  final double thresholdFraction;

  static const int bytesPerGb = 1024 * 1024 * 1024;
  static const int defaultQuota = 5;
  static const double defaultThresholdFraction = 0.9;

  /// Пресеты квот из плана: 2/5/10/20 ГБ.
  static const List<int> presetQuotaGb = <int>[2, 5, 10, 20];

  static const int tierPinned = 0;
  static const int tierHot = 1;
  static const int tierCold = 2;

  final StreamController<StorageEvent> _events =
      StreamController<StorageEvent>.broadcast();
  bool _initialized = false;
  int _quotaGb = defaultQuota;

  /// Поток событий изменений (broadcast).
  Stream<StorageEvent> get events => _events.stream;

  /// Текущая квота в гигабайтах (после инициализации — из KV).
  int get quotaGb => _quotaGb;

  /// Текущая квота в байтах.
  int get quotaBytes => _quotaGb * bytesPerGb;

  /// Порог вытеснения в байтах.
  int get thresholdBytes => (quotaBytes * thresholdFraction).floor();

  int _nowMs() => _clock().toUtc().millisecondsSinceEpoch;

  /// Загружает квоту из KV (`v2OfflineQuotaGb`) и фиксирует текущий usage.
  Future<StorageReport> initialize() async {
    final raw = await _db.getKv(KvKeys.v2OfflineQuotaGb);
    final parsed = raw == null ? null : int.tryParse(raw.trim());
    _quotaGb = (parsed != null && parsed >= 1 && parsed <= 4096)
        ? parsed
        : defaultQuotaGb;
    await _db.setKv(KvKeys.v2OfflineQuotaGb, '$_quotaGb');
    _initialized = true;
    final report = await buildReport();
    await _persistUsage(report.usedBytes);
    _emit(
      StorageEvent(type: StorageEventType.initialized, timestampMs: _nowMs()),
    );
    return report;
  }

  Future<void> _ensureInitialized() async {
    if (!_initialized) {
      await initialize();
    }
  }

  /// Устанавливает квоту в ГБ (2/5/10/20 или произвольную >= 1) и сохраняет в KV.
  Future<StorageReport> setQuotaGb(int gb) async {
    if (gb < 1 || gb > 4096) {
      throw ArgumentError.value(
        gb,
        'gb',
        'Квота должна быть в диапазоне 1..4096 ГБ',
      );
    }
    if (!_initialized) {
      await initialize();
    }
    _quotaGb = gb;
    await _db.setKv(KvKeys.v2OfflineQuotaGb, '$gb');
    final report = await buildReport();
    await _persistUsage(report.usedBytes);
    _emit(
      StorageEvent(type: StorageEventType.quotaChanged, timestampMs: _nowMs()),
    );
    return report;
  }

  /// Полная сводка по квоте, уровням, типам и объёмам.
  Future<StorageReport> buildReport() async {
    final quota = quotaBytes;
    final threshold = thresholdBytes;
    final tierBytes = <int, int>{0: 0, 1: 0, 2: 0};
    final tierCounts = <int, int>{0: 0, 1: 0, 2: 0};
    for (final tier in tierBytes.keys) {
      final countExpr = _db.mediaAssets.id.count();
      final sumExpr = _db.mediaAssets.sizeBytes.sum();
      final query = _db.selectOnly(_db.mediaAssets)
        ..addColumns(<Expression<Object>>[countExpr, sumExpr])
        ..where(
          _db.mediaAssets.tierLevel.equals(tier) &
              _db.mediaAssets.isTrashed.equals(false),
        );
      final row = await query.getSingle();
      tierCounts[tier] = row.read(countExpr) ?? 0;
      tierBytes[tier] = row.read(sumExpr) ?? 0;
    }
    final pinnedExpr = _db.mediaAssets.id.count();
    final pinnedRow =
        await (_db.selectOnly(_db.mediaAssets)
              ..addColumns(<Expression<Object>>[pinnedExpr])
              ..where(_db.mediaAssets.isPinned.equals(true)))
            .getSingle();
    final trashedExpr = _db.mediaAssets.id.count();
    final trashedRow =
        await (_db.selectOnly(_db.mediaAssets)
              ..addColumns(<Expression<Object>>[trashedExpr])
              ..where(_db.mediaAssets.isTrashed.equals(true)))
            .getSingle();
    final totalExpr = _db.mediaAssets.id.count();
    final totalRow = await (_db.selectOnly(
      _db.mediaAssets,
    )..addColumns(<Expression<Object>>[totalExpr])).getSingle();
    final evictableSum = _db.mediaAssets.sizeBytes.sum();
    final evictableRow =
        await (_db.selectOnly(_db.mediaAssets)
              ..addColumns(<Expression<Object>>[evictableSum])
              ..where(
                _db.mediaAssets.tierLevel.equals(tierHot) &
                    _db.mediaAssets.isPinned.equals(false) &
                    _db.mediaAssets.isTrashed.equals(false) &
                    (_db.mediaAssets.syncedVerified.equals(true) |
                        _db.mediaAssets.syncedLocalPc.equals(true) |
                        _db.mediaAssets.syncedTg.equals(true)),
              ))
            .getSingle();
    final used = (tierBytes[0] ?? 0) + (tierBytes[1] ?? 0);
    return StorageReport(
      quotaGb: _quotaGb,
      quotaBytes: quota,
      usedBytes: used,
      thresholdBytes: threshold,
      tier0Bytes: tierBytes[0] ?? 0,
      tier1Bytes: tierBytes[1] ?? 0,
      tier2Bytes: tierBytes[2] ?? 0,
      tier0Count: tierCounts[0] ?? 0,
      tier1Count: tierCounts[1] ?? 0,
      tier2Count: tierCounts[2] ?? 0,
      pinnedCount: pinnedRow.read(pinnedExpr) ?? 0,
      trashedCount: trashedRow.read(trashedExpr) ?? 0,
      totalAssets: totalRow.read(totalExpr) ?? 0,
      evictableBytes: evictableRow.read(evictableSum) ?? 0,
    );
  }

  /// Закрепляет ассет (Tier 0, оригинал хранится постоянно).
  Future<MediaAsset> pin(String assetId) async {
    await _ensureInitialized();
    final asset = await _requireAsset(assetId);
    if (asset.isTrashed) {
      throw StateError('Нельзя закрепить ассет из корзины: $assetId');
    }
    await _db
        .into(_db.mediaAssets)
        .insertOnConflictUpdate(
          asset
              .toCompanion(true)
              .copyWith(
                isPinned: const Value<bool>(true),
                tierLevel: const Value<int>(tierPinned),
                updatedAtMs: Value(_nowMs()),
              ),
        );
    await _persistUsageAfterChange();
    _emit(
      StorageEvent(
        type: StorageEventType.pinned,
        timestampMs: _nowMs(),
        assetId: assetId,
      ),
    );
    return _requireAsset(assetId);
  }

  /// Снимает закрепление; Tier 0 переводится в Tier 1 (hot LRU).
  Future<MediaAsset> unpin(String assetId) async {
    await _ensureInitialized();
    final asset = await _requireAsset(assetId);
    final newTier = asset.tierLevel == tierPinned ? tierHot : asset.tierLevel;
    await _db
        .into(_db.mediaAssets)
        .insertOnConflictUpdate(
          asset
              .toCompanion(true)
              .copyWith(
                isPinned: const Value<bool>(false),
                tierLevel: Value<int>(newTier),
                updatedAtMs: Value(_nowMs()),
              ),
        );
    await _persistUsageAfterChange();
    _emit(
      StorageEvent(
        type: StorageEventType.unpinned,
        timestampMs: _nowMs(),
        assetId: assetId,
      ),
    );
    return _requireAsset(assetId);
  }

  /// Отмечает доступ к ассету (обновляет LRU-метку `lastAccessedAtMs`).
  Future<MediaAsset> touch(String assetId) async {
    await _ensureInitialized();
    final asset = await _requireAsset(assetId);
    final now = _nowMs();
    final nextAccess = now > asset.lastAccessedAtMs
        ? now
        : asset.lastAccessedAtMs + 1;
    await (_db.update(_db.mediaAssets)..where((t) => t.id.equals(assetId)))
        .write(MediaAssetsCompanion(lastAccessedAtMs: Value(nextAccess)));
    _emit(
      StorageEvent(
        type: StorageEventType.accessed,
        timestampMs: nextAccess,
        assetId: assetId,
      ),
    );
    return _requireAsset(assetId);
  }

  /// Переводит ассет в Tier 1 (hot) для загрузки оригинала.
  Future<MediaAsset> promoteToHot(String assetId) async {
    await _ensureInitialized();
    final asset = await _requireAsset(assetId);
    if (asset.isTrashed) {
      throw StateError('Нельзя загрузить оригинал из корзины: $assetId');
    }
    if (asset.isPinned) {
      return asset;
    }
    await (_db.update(
      _db.mediaAssets,
    )..where((t) => t.id.equals(assetId))).write(
      MediaAssetsCompanion(
        tierLevel: const Value<int>(tierHot),
        lastAccessedAtMs: Value(
          _nowMs() > asset.lastAccessedAtMs
              ? _nowMs()
              : asset.lastAccessedAtMs + 1,
        ),
        updatedAtMs: Value(_nowMs()),
      ),
    );
    await _persistUsageAfterChange();
    _emit(
      StorageEvent(
        type: StorageEventType.promoted,
        timestampMs: _nowMs(),
        assetId: assetId,
      ),
    );
    return _requireAsset(assetId);
  }

  /// Есть ли безопасная копия для вытеснения оригинала.
  static bool isEvictableAsset(MediaAsset asset) {
    if (asset.isPinned || asset.isTrashed || asset.tierLevel != tierHot) {
      return false;
    }
    return asset.syncedVerified || asset.syncedLocalPc || asset.syncedTg;
  }

  /// Вытесняет один hot-ассет в Tier 2 (cold).
  ///
  /// Возвращает `false`, если ассет защищён (pinned/trashed), не в Tier 1 или
  /// не имеет подтверждённой копии. При успехе вызывает [onDeleteOriginal] и
  /// понижает `tier_level` до 2 (превью и вектор остаются).
  Future<bool> evictToCold(String assetId) async {
    await _ensureInitialized();
    final asset = await _requireAsset(assetId);
    if (!isEvictableAsset(asset)) {
      return false;
    }
    final callback = onDeleteOriginal;
    if (callback != null) {
      await callback(asset.relativePath, asset.id);
    }
    await (_db.update(
      _db.mediaAssets,
    )..where((t) => t.id.equals(assetId))).write(
      MediaAssetsCompanion(
        tierLevel: const Value<int>(tierCold),
        updatedAtMs: Value(_nowMs()),
      ),
    );
    await _persistUsageAfterChange();
    _emit(
      StorageEvent(
        type: StorageEventType.evictedToCold,
        timestampMs: _nowMs(),
        assetId: assetId,
        freedBytes: asset.sizeBytes,
      ),
    );
    return true;
  }

  /// Вытесняет LRU hot-ассеты, пока usage не станет <= порога 90% квоты.
  ///
  /// Pinned, trashed и ассеты без копии (по флагам synced) не вытесняются.
  Future<EvictionResult> enforceQuota() async {
    await _ensureInitialized();
    var report = await buildReport();
    final threshold = thresholdBytes;
    if (report.usedBytes <= threshold) {
      await _persistUsage(report.usedBytes);
      return EvictionResult(
        evictedAssetIds: const <String>[],
        freedBytes: 0,
        usedBytes: report.usedBytes,
        skippedUnsynced: 0,
      );
    }
    final hotQuery = _db.select(_db.mediaAssets)
      ..where(
        (t) =>
            t.tierLevel.equals(tierHot) &
            t.isPinned.equals(false) &
            t.isTrashed.equals(false),
      )
      ..orderBy(<OrderClauseGenerator<$MediaAssetsTable>>[
        (t) => OrderingTerm(expression: t.lastAccessedAtMs),
        (t) => OrderingTerm(expression: t.createdAtMs),
        (t) => OrderingTerm(expression: t.id),
      ]);
    final hotAssets = await hotQuery.get();
    var used = report.usedBytes;
    var freed = 0;
    var skippedUnsynced = 0;
    final evicted = <String>[];
    for (final asset in hotAssets) {
      if (used <= threshold) {
        break;
      }
      if (!isEvictableAsset(asset)) {
        skippedUnsynced++;
        continue;
      }
      final callback = onDeleteOriginal;
      if (callback != null) {
        await callback(asset.relativePath, asset.id);
      }
      await (_db.update(
        _db.mediaAssets,
      )..where((t) => t.id.equals(asset.id))).write(
        MediaAssetsCompanion(
          tierLevel: const Value<int>(tierCold),
          updatedAtMs: Value(_nowMs()),
        ),
      );
      used -= asset.sizeBytes;
      freed += asset.sizeBytes;
      evicted.add(asset.id);
      _emit(
        StorageEvent(
          type: StorageEventType.evictedToCold,
          timestampMs: _nowMs(),
          assetId: asset.id,
          freedBytes: asset.sizeBytes,
        ),
      );
    }
    report = await buildReport();
    await _persistUsage(report.usedBytes);
    _emit(
      StorageEvent(
        type: StorageEventType.quotaEnforced,
        timestampMs: _nowMs(),
        freedBytes: freed,
      ),
    );
    return EvictionResult(
      evictedAssetIds: List<String>.unmodifiable(evicted),
      freedBytes: freed,
      usedBytes: report.usedBytes,
      skippedUnsynced: skippedUnsynced,
    );
  }

  /// Удаляет превью ассета (например, при чистке cold-кэша) через колбэк.
  Future<bool> deletePreview(String assetId) async {
    await _ensureInitialized();
    final asset = await _requireAsset(assetId);
    final previewPath = asset.previewPath?.trim() ?? '';
    if (previewPath.isEmpty) {
      return false;
    }
    final callback = onDeletePreview;
    if (callback != null) {
      await callback(previewPath, asset.id);
    }
    await (_db.update(
      _db.mediaAssets,
    )..where((t) => t.id.equals(assetId))).write(
      MediaAssetsCompanion(
        previewPath: const Value<String?>(null),
        updatedAtMs: Value(_nowMs()),
      ),
    );
    _emit(
      StorageEvent(
        type: StorageEventType.previewDeleted,
        timestampMs: _nowMs(),
        assetId: assetId,
      ),
    );
    return true;
  }

  /// Оценка объёма для 30 000 ассетов (~660 МБ):
  /// метаданные ~45 МБ, лица/векторы ~75 МБ, превью ~540 МБ.
  static StorageFootprintEstimate estimateFor30kAssets() {
    const mib = 1024 * 1024;
    return const StorageFootprintEstimate(
      assetCount: 30000,
      metadataBytes: 45 * mib,
      facesVectorsBytes: 75 * mib,
      previewsBytes: 540 * mib,
    );
  }

  /// Влезает ли оценка в квоту [quotaBytes].
  static bool fitsInQuota(StorageFootprintEstimate estimate, int quotaBytes) {
    if (quotaBytes < 0) {
      throw ArgumentError.value(
        quotaBytes,
        'quotaBytes',
        'Квота не может быть < 0',
      );
    }
    return estimate.totalBytes <= quotaBytes;
  }

  /// Влезает ли оценка в квоту [quotaGb] гигабайт.
  static bool fitsQuotaGb(StorageFootprintEstimate estimate, int quotaGb) =>
      fitsInQuota(estimate, quotaGb * bytesPerGb);

  /// Закрывает поток событий.
  Future<void> close() async {
    await _events.close();
  }

  Future<MediaAsset> _requireAsset(String assetId) async {
    final row = await (_db.select(
      _db.mediaAssets,
    )..where((t) => t.id.equals(assetId))).getSingleOrNull();
    if (row == null) {
      throw StateError('Ассет $assetId не найден в media_assets');
    }
    return row;
  }

  Future<void> _persistUsageAfterChange() async {
    final report = await buildReport();
    await _persistUsage(report.usedBytes);
  }

  Future<void> _persistUsage(int usedBytes) {
    return _db.setKv(KvKeys.v2OfflineCacheUsedBytes, '$usedBytes');
  }

  void _emit(StorageEvent event) {
    if (!_events.isClosed) {
      _events.add(event);
    }
  }
}
