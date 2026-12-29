/// Репозиторий офлайн-медиатеки LAN Sync v2.0 (`media_assets`).
///
/// Обеспечивает CRUD с upsert по BLAKE3 и UUID v4 через `Random.secure`,
/// виртуализированную timeline-пагинацию (keyset и limit/offset) с
/// сортировкой `createdAtMs DESC, id DESC`, фильтры по типу/корзине/уровню,
/// поиск по `metadata_json` и `ai_asset_annotations`, агрегированные счётчики
/// (SQL GROUP BY без загрузки всех строк), soft delete/restore, privacy
/// override и пометку флагов синхронизации.
///
/// Валидация путей выполняется через [PathSanitizer]: абсолютные пути,
/// `..` и drive-префиксы отклоняются.
library;

import 'dart:convert';
import 'dart:math' as math;

import 'package:drift/drift.dart';

import '../../core/database/app_database.dart';
import '../../core/utils/path_sanitizer.dart';
import 'tiered_storage_manager.dart';

/// Генерирует UUID v4 (RFC 4122) через криптостойкий генератор.
String generateUuidV4({math.Random? random}) {
  final rng = random ?? math.Random.secure();
  final bytes = Uint8List(16);
  for (var i = 0; i < bytes.length; i++) {
    bytes[i] = rng.nextInt(256);
  }
  bytes[6] = (bytes[6] & 0x0F) | 0x40;
  bytes[8] = (bytes[8] & 0x3F) | 0x80;
  String hex(int start, int end) {
    final buffer = StringBuffer();
    for (var i = start; i < end; i++) {
      buffer.write(bytes[i].toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }

  return '${hex(0, 4)}-${hex(4, 6)}-${hex(6, 8)}-${hex(8, 10)}-${hex(10, 16)}';
}

/// Черновик ассета для создания/обновления по BLAKE3.
class MediaAssetDraft {
  const MediaAssetDraft({
    required this.blake3,
    required this.relativePath,
    required this.mimeType,
    required this.sizeBytes,
    required this.createdAtMs,
    required this.modifiedAtMs,
    this.metadataJson = '{}',
    this.latitude,
    this.longitude,
    this.tierLevel = 2,
    this.isPinned = false,
    this.syncedLocalPc = false,
    this.syncedVerified = false,
    this.syncedTg = false,
    this.isTrashed = false,
    this.privacyOverride,
    this.previewPath,
    this.lastAccessedAtMs = 0,
    this.updatedAtMs,
  });

  final String blake3;
  final String relativePath;
  final String mimeType;
  final int sizeBytes;
  final int createdAtMs;
  final int modifiedAtMs;
  final String metadataJson;
  final double? latitude;
  final double? longitude;
  final int tierLevel;
  final bool isPinned;
  final bool syncedLocalPc;
  final bool syncedVerified;
  final bool syncedTg;
  final bool isTrashed;
  final String? privacyOverride;
  final String? previewPath;
  final int lastAccessedAtMs;
  final int? updatedAtMs;
}

/// Фильтр типа медиа в timeline/поиске.
enum MediaTypeFilter { all, images, videos, audio, documents }

/// Курсор keyset-пагинации по `(createdAtMs, id)`.
class MediaTimelineCursor {
  const MediaTimelineCursor({required this.createdAtMs, required this.id});

  final int createdAtMs;
  final String id;
}

/// Параметры виртуализированной выдачи timeline.
class TimelineQuery {
  const TimelineQuery({
    this.type = MediaTypeFilter.all,
    this.includeTrashed = false,
    this.pinnedOnly,
    this.tierLevel,
    this.limit = 60,
    this.offset = 0,
    this.cursor,
  });

  final MediaTypeFilter type;
  final bool includeTrashed;
  final bool? pinnedOnly;
  final int? tierLevel;
  final int limit;
  final int offset;
  final MediaTimelineCursor? cursor;

  TimelineQuery copyWith({
    MediaTypeFilter? type,
    bool? includeTrashed,
    bool? pinnedOnly,
    int? tierLevel,
    int? limit,
    int? offset,
    MediaTimelineCursor? cursor,
  }) {
    return TimelineQuery(
      type: type ?? this.type,
      includeTrashed: includeTrashed ?? this.includeTrashed,
      pinnedOnly: pinnedOnly ?? this.pinnedOnly,
      tierLevel: tierLevel ?? this.tierLevel,
      limit: limit ?? this.limit,
      offset: offset ?? this.offset,
      cursor: cursor ?? this.cursor,
    );
  }
}

/// Страница timeline (виртуализированная выдача).
class MediaTimelinePage {
  const MediaTimelinePage({
    required this.items,
    required this.limit,
    required this.offset,
    required this.hasMore,
    required this.total,
    this.nextCursor,
  });

  final List<MediaAsset> items;
  final int limit;
  final int offset;
  final bool hasMore;

  /// Всего ассетов, подходящих под фильтры (без учёта курсора/offset/limit).
  final int total;
  final MediaTimelineCursor? nextCursor;
}

/// Агрегированные счётчики медиатеки.
class MediaCounts {
  const MediaCounts({
    required this.totalAssets,
    required this.activeAssets,
    required this.trashedAssets,
    required this.pinnedAssets,
    required this.totalBytes,
    required this.activeBytes,
    required this.trashedBytes,
    required this.tierCounts,
    required this.tierBytes,
    required this.typeCounts,
  });

  final int totalAssets;
  final int activeAssets;
  final int trashedAssets;
  final int pinnedAssets;
  final int totalBytes;
  final int activeBytes;
  final int trashedBytes;

  /// Количество активных (не trashed) ассетов по `tier_level` (0/1/2).
  final Map<int, int> tierCounts;
  final Map<int, int> tierBytes;

  /// Количество активных ассетов по категориям: image/video/audio/document.
  final Map<String, int> typeCounts;

  int get images => typeCounts['image'] ?? 0;
  int get videos => typeCounts['video'] ?? 0;
  int get audio => typeCounts['audio'] ?? 0;
  int get documents => typeCounts['document'] ?? 0;
}

/// Репозиторий CRUD/выборок для `media_assets`.
class OfflineMediaRepository {
  OfflineMediaRepository(this._db, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final AppDatabase _db;
  final DateTime Function() _clock;

  static const int maxPageLimit = 500;
  static const int defaultPageLimit = 60;
  static const Set<String> allowedPrivacyOverrides = <String>{
    'STRICT_LOCAL',
    'SANITIZED_CLOUD',
    'FULL_CLOUD',
  };
  static final RegExp _blake3Pattern = RegExp(r'^[0-9a-fA-F]{64}$');
  static final RegExp _uuidPattern = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
  );

  int _nowMs() => _clock().toUtc().millisecondsSinceEpoch;

  /// Проверяет, что строка является UUID v4.
  static bool isUuidV4(String value) => _uuidPattern.hasMatch(value);

  /// Проверяет и нормализует BLAKE3 (64 hex-символа).
  static String normalizeBlake3(String raw) {
    final trimmed = raw.trim();
    if (!_blake3Pattern.hasMatch(trimmed)) {
      throw ArgumentError.value(
        raw,
        'blake3',
        'BLAKE3 должен быть 64 hex-символами',
      );
    }
    return trimmed.toLowerCase();
  }

  /// Проверяет относительный путь ассета.
  static String validateRelativePath(String raw) {
    final normalized = raw.trim().replaceAll('\\', '/');
    if (normalized.isEmpty || normalized.length > 1024) {
      throw ArgumentError.value(
        raw,
        'relativePath',
        'Некорректный относительный путь',
      );
    }
    if (!PathSanitizer.isSafeRelativePath(normalized) ||
        normalized.startsWith('/') ||
        RegExp(r'^[A-Za-z]:').hasMatch(normalized)) {
      throw ArgumentError.value(
        raw,
        'relativePath',
        'Небезопасный путь ассета',
      );
    }
    for (final segment in normalized.split('/')) {
      if (segment.isEmpty || segment == '.' || segment == '..') {
        throw ArgumentError.value(
          raw,
          'relativePath',
          'Путь содержит пустой сегмент или ..',
        );
      }
    }
    return normalized;
  }

  /// Создаёт/обновляет ассет по BLAKE3; при совпадении сохраняет прежний id.
  Future<MediaAsset> upsertMediaAsset(MediaAssetDraft draft) async {
    final companion = await _buildCompanion(draft);
    final blake3 = companion.blake3.value;
    final existing = await getByBlake3(blake3);
    if (existing != null) {
      final updated = companion.copyWith(id: Value<String>(existing.id));
      await _db.into(_db.mediaAssets).insertOnConflictUpdate(updated);
      return _requireById(existing.id);
    }
    final id = generateUuidV4();
    final inserted = companion.copyWith(id: Value<String>(id));
    await _db.into(_db.mediaAssets).insert(inserted);
    return _requireById(id);
  }

  /// Пакетный upsert (в одной транзакции) с дедупликацией по BLAKE3.
  Future<int> upsertMany(List<MediaAssetDraft> drafts) async {
    if (drafts.isEmpty) {
      return 0;
    }
    final normalized = <MediaAssetDraft>[];
    final blakeSet = <String>{};
    for (final draft in drafts) {
      blakeSet.add(normalizeBlake3(draft.blake3));
      normalized.add(draft);
    }
    final existingRows = await (_db.select(
      _db.mediaAssets,
    )..where((t) => t.blake3.isIn(blakeSet))).get();
    final idByBlake = <String, String>{
      for (final row in existingRows) row.blake3: row.id,
    };
    final companions = <MediaAssetsCompanion>[];
    for (final draft in normalized) {
      final companion = await _buildCompanion(draft);
      final key = companion.blake3.value;
      final id = idByBlake[key] ?? generateUuidV4();
      idByBlake[key] = id;
      companions.add(companion.copyWith(id: Value<String>(id)));
    }
    await _db.batch((batch) {
      batch.insertAllOnConflictUpdate(_db.mediaAssets, companions);
    });
    return companions.length;
  }

  /// Возвращает ассет по id или `null`.
  Future<MediaAsset?> getById(String id) {
    return (_db.select(
      _db.mediaAssets,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
  }

  /// Возвращает ассет по BLAKE3 или `null`.
  Future<MediaAsset?> getByBlake3(String blake3) {
    final normalized = normalizeBlake3(blake3);
    return (_db.select(
      _db.mediaAssets,
    )..where((t) => t.blake3.equals(normalized))).getSingleOrNull();
  }

  /// Жёстко удаляет ассет; каскадно удаляются векторы, лица и аннотации.
  Future<bool> deleteHard(String id) async {
    final removed = await (_db.delete(
      _db.mediaAssets,
    )..where((t) => t.id.equals(id))).go();
    return removed > 0;
  }

  /// Мягко удаляет ассет (в корзину).
  Future<MediaAsset> softDelete(String id, {int? atMs}) async {
    final asset = await _requireById(id);
    final timestamp = atMs ?? _nowMs();
    await (_db.update(_db.mediaAssets)..where((t) => t.id.equals(id))).write(
      MediaAssetsCompanion(
        isTrashed: const Value<bool>(true),
        updatedAtMs: Value(timestamp),
      ),
    );
    return asset.copyWith(isTrashed: true, updatedAtMs: timestamp);
  }

  /// Восстанавливает ассет из корзины.
  Future<MediaAsset> restore(String id, {int? atMs}) async {
    final asset = await _requireById(id);
    final timestamp = atMs ?? _nowMs();
    await (_db.update(_db.mediaAssets)..where((t) => t.id.equals(id))).write(
      MediaAssetsCompanion(
        isTrashed: const Value<bool>(false),
        updatedAtMs: Value(timestamp),
      ),
    );
    return asset.copyWith(isTrashed: false, updatedAtMs: timestamp);
  }

  /// Устанавливает privacy override (`STRICT_LOCAL`/`SANITIZED_CLOUD`/
  /// `FULL_CLOUD`) или сбрасывает его (`null`).
  Future<MediaAsset> setPrivacyOverride(String id, String? override) async {
    String? normalized;
    if (override != null) {
      final candidate = override.trim();
      if (candidate.isEmpty) {
        normalized = null;
      } else if (!allowedPrivacyOverrides.contains(candidate)) {
        throw ArgumentError.value(
          override,
          'override',
          'Допустимы: ${allowedPrivacyOverrides.join(', ')}',
        );
      } else {
        normalized = candidate;
      }
    }
    final asset = await _requireById(id);
    final timestamp = _nowMs();
    await (_db.update(_db.mediaAssets)..where((t) => t.id.equals(id))).write(
      MediaAssetsCompanion(
        privacyOverride: Value<String?>(normalized),
        updatedAtMs: Value(timestamp),
      ),
    );
    return asset.copyWith(
      privacyOverride: Value<String?>(normalized),
      updatedAtMs: timestamp,
    );
  }

  /// Обновляет флаги синхронизации с ПК/Telegram и проверки BLAKE3.
  Future<MediaAsset> markSynced(
    String id, {
    bool? localPc,
    bool? verified,
    bool? tg,
    int? atMs,
  }) async {
    if (localPc == null && verified == null && tg == null) {
      throw ArgumentError('Нужно указать хотя бы один флаг синхронизации');
    }
    final asset = await _requireById(id);
    final timestamp = atMs ?? _nowMs();
    final updated = asset.copyWith(
      syncedLocalPc: localPc ?? asset.syncedLocalPc,
      syncedVerified: verified ?? asset.syncedVerified,
      syncedTg: tg ?? asset.syncedTg,
      updatedAtMs: timestamp,
    );
    await (_db.update(_db.mediaAssets)..where((t) => t.id.equals(id))).write(
      MediaAssetsCompanion(
        syncedLocalPc: Value<bool>(updated.syncedLocalPc),
        syncedVerified: Value<bool>(updated.syncedVerified),
        syncedTg: Value<bool>(updated.syncedTg),
        updatedAtMs: Value(timestamp),
      ),
    );
    return updated;
  }

  /// Устанавливает/сбрасывает путь к сгенерированному превью.
  Future<MediaAsset> setPreviewPath(String id, String? previewPath) async {
    final asset = await _requireById(id);
    final normalized = previewPath?.trim();
    final value = (normalized == null || normalized.isEmpty)
        ? null
        : normalized;
    final timestamp = _nowMs();
    await (_db.update(_db.mediaAssets)..where((t) => t.id.equals(id))).write(
      MediaAssetsCompanion(
        previewPath: Value<String?>(value),
        updatedAtMs: Value(timestamp),
      ),
    );
    return asset.copyWith(
      previewPath: Value<String?>(value),
      updatedAtMs: timestamp,
    );
  }

  /// Загружает страницу timeline (keyset по курсору или limit/offset).
  Future<MediaTimelinePage> loadTimeline([
    TimelineQuery query = const TimelineQuery(),
  ]) async {
    _validateTimelineQuery(query);
    final baseCondition = _timelineFilter(query);
    final total = await _countWhere(baseCondition);
    Expression<bool>? condition = baseCondition;
    final cursor = query.cursor;
    if (cursor != null) {
      final cursorCondition =
          _db.mediaAssets.createdAtMs.isSmallerThanValue(cursor.createdAtMs) |
          (_db.mediaAssets.createdAtMs.equals(cursor.createdAtMs) &
              _db.mediaAssets.id.isSmallerThanValue(cursor.id));
      condition = condition == null
          ? cursorCondition
          : (condition & cursorCondition);
    }
    final select = _db.select(_db.mediaAssets)
      ..orderBy(<OrderClauseGenerator<$MediaAssetsTable>>[
        (t) => OrderingTerm(expression: t.createdAtMs, mode: OrderingMode.desc),
        (t) => OrderingTerm(expression: t.id, mode: OrderingMode.desc),
      ])
      ..limit(query.limit + 1, offset: cursor == null ? query.offset : 0);
    if (condition != null) {
      select.where((_) => condition!);
    }
    final rows = await select.get();
    final hasMore = rows.length > query.limit;
    final items = hasMore ? rows.sublist(0, query.limit) : rows;
    final nextCursor = hasMore && items.isNotEmpty
        ? MediaTimelineCursor(
            createdAtMs: items.last.createdAtMs,
            id: items.last.id,
          )
        : null;
    return MediaTimelinePage(
      items: List<MediaAsset>.unmodifiable(items),
      limit: query.limit,
      offset: query.offset,
      hasMore: hasMore,
      total: total,
      nextCursor: nextCursor,
    );
  }

  /// Поиск по метаданным и AI-аннотациям (caption/OCR/категория/JSON).
  Future<MediaTimelinePage> search(
    String query, {
    int limit = defaultPageLimit,
    int offset = 0,
    MediaTypeFilter type = MediaTypeFilter.all,
    bool includeTrashed = false,
    int? tierLevel,
  }) async {
    if (limit < 1 || limit > maxPageLimit) {
      throw ArgumentError.value(
        limit,
        'limit',
        'limit должен быть в диапазоне 1..$maxPageLimit',
      );
    }
    if (offset < 0) {
      throw ArgumentError.value(offset, 'offset', 'offset не может быть < 0');
    }
    if (tierLevel != null && (tierLevel < 0 || tierLevel > 2)) {
      throw ArgumentError.value(
        tierLevel,
        'tierLevel',
        'tierLevel: 0, 1 или 2',
      );
    }
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      return loadTimeline(
        TimelineQuery(
          type: type,
          includeTrashed: includeTrashed,
          tierLevel: tierLevel,
          limit: limit,
          offset: offset,
        ),
      );
    }
    final pattern = '%${_escapeLike(trimmed)}%';
    const escape = r'\';
    final annotationExists = existsQuery(
      _db.select(_db.aiAssetAnnotations)..where(
        (a) =>
            a.assetId.equalsExp(_db.mediaAssets.id) &
            (a.captionRu.like(pattern, escapeChar: escape) |
                a.extractedText.like(pattern, escapeChar: escape) |
                a.detectedCategory.like(pattern, escapeChar: escape) |
                a.structuredJson.like(pattern, escapeChar: escape)),
      ),
    );
    final textCondition =
        _db.mediaAssets.metadataJson.like(pattern, escapeChar: escape) |
        _db.mediaAssets.relativePath.like(pattern, escapeChar: escape) |
        annotationExists;
    final baseFilter = _timelineFilter(
      TimelineQuery(
        type: type,
        includeTrashed: includeTrashed,
        tierLevel: tierLevel,
      ),
    );
    final condition = baseFilter == null
        ? textCondition
        : (baseFilter & textCondition);
    final total = await _countWhere(condition);
    final select = _db.select(_db.mediaAssets)
      ..where((_) => condition)
      ..orderBy(<OrderClauseGenerator<$MediaAssetsTable>>[
        (t) => OrderingTerm(expression: t.createdAtMs, mode: OrderingMode.desc),
        (t) => OrderingTerm(expression: t.id, mode: OrderingMode.desc),
      ])
      ..limit(limit + 1, offset: offset);
    final rows = await select.get();
    final hasMore = rows.length > limit;
    final items = hasMore ? rows.sublist(0, limit) : rows;
    final nextCursor = hasMore && items.isNotEmpty
        ? MediaTimelineCursor(
            createdAtMs: items.last.createdAtMs,
            id: items.last.id,
          )
        : null;
    return MediaTimelinePage(
      items: List<MediaAsset>.unmodifiable(items),
      limit: limit,
      offset: offset,
      hasMore: hasMore,
      total: total,
      nextCursor: nextCursor,
    );
  }

  /// Считает ассеты по фильтрам без загрузки строк.
  Future<int> countAssets({bool includeTrashed = true}) {
    if (includeTrashed) {
      final countExpr = _db.mediaAssets.id.count();
      final query = _db.selectOnly(_db.mediaAssets)
        ..addColumns(<Expression<Object>>[countExpr]);
      return query.map((row) => row.read(countExpr) ?? 0).getSingle();
    }
    return _countWhere(_db.mediaAssets.isTrashed.equals(false));
  }

  /// Агрегированные счётчики по tier/типам/объёму (SQL GROUP BY).
  Future<MediaCounts> counts() async {
    final tierExpr = _db.mediaAssets.tierLevel;
    final trashedExpr = _db.mediaAssets.isTrashed;
    final countExpr = _db.mediaAssets.id.count();
    final bytesExpr = _db.mediaAssets.sizeBytes.sum();
    final tierQuery = _db.selectOnly(_db.mediaAssets)
      ..addColumns(<Expression<Object>>[
        tierExpr,
        trashedExpr,
        countExpr,
        bytesExpr,
      ])
      ..groupBy(<Expression<Object>>[tierExpr, trashedExpr]);
    final tierRows = await tierQuery.get();
    final tierCounts = <int, int>{0: 0, 1: 0, 2: 0};
    final tierBytes = <int, int>{0: 0, 1: 0, 2: 0};
    var active = 0;
    var trashed = 0;
    var activeBytes = 0;
    var trashedBytes = 0;
    var totalBytes = 0;
    for (final row in tierRows) {
      final tier = row.read(tierExpr) ?? 0;
      final isTrashed = row.read(trashedExpr) ?? false;
      final count = row.read(countExpr) ?? 0;
      final bytes = row.read(bytesExpr) ?? 0;
      totalBytes += bytes;
      if (isTrashed) {
        trashed += count;
        trashedBytes += bytes;
      } else {
        active += count;
        activeBytes += bytes;
        tierCounts[tier] = (tierCounts[tier] ?? 0) + count;
        tierBytes[tier] = (tierBytes[tier] ?? 0) + bytes;
      }
    }
    final mimeExpr = _db.mediaAssets.mimeType;
    final typeCountExpr = _db.mediaAssets.id.count();
    final typeQuery = _db.selectOnly(_db.mediaAssets)
      ..addColumns(<Expression<Object>>[mimeExpr, typeCountExpr])
      ..where(_db.mediaAssets.isTrashed.equals(false))
      ..groupBy(<Expression<Object>>[mimeExpr]);
    final typeRows = await typeQuery.get();
    final typeCounts = <String, int>{
      'image': 0,
      'video': 0,
      'audio': 0,
      'document': 0,
    };
    for (final row in typeRows) {
      final mime = row.read(mimeExpr) ?? '';
      final count = row.read(typeCountExpr) ?? 0;
      final category = _categoryForMime(mime);
      typeCounts[category] = (typeCounts[category] ?? 0) + count;
    }
    final pinnedExpr = _db.mediaAssets.id.count();
    final pinned =
        await (_db.selectOnly(_db.mediaAssets)
              ..addColumns(<Expression<Object>>[pinnedExpr])
              ..where(
                _db.mediaAssets.isPinned.equals(true) &
                    _db.mediaAssets.isTrashed.equals(false),
              ))
            .map((row) => row.read(pinnedExpr) ?? 0)
            .getSingle();
    return MediaCounts(
      totalAssets: active + trashed,
      activeAssets: active,
      trashedAssets: trashed,
      pinnedAssets: pinned,
      totalBytes: totalBytes,
      activeBytes: activeBytes,
      trashedBytes: trashedBytes,
      tierCounts: Map<int, int>.unmodifiable(tierCounts),
      tierBytes: Map<int, int>.unmodifiable(tierBytes),
      typeCounts: Map<String, int>.unmodifiable(typeCounts),
    );
  }

  /// Оценка объёма кэша на 30 000 ассетов (делегирует менеджеру хранилища).
  static StorageFootprintEstimate estimateFor30kAssets() =>
      TieredStorageManager.estimateFor30kAssets();

  Future<MediaAssetsCompanion> _buildCompanion(MediaAssetDraft draft) async {
    final blake3 = normalizeBlake3(draft.blake3);
    final relativePath = validateRelativePath(draft.relativePath);
    final mime = draft.mimeType.trim().toLowerCase();
    if (mime.isEmpty || mime.length > 255) {
      throw ArgumentError.value(
        draft.mimeType,
        'mimeType',
        'Некорректный MIME-тип',
      );
    }
    if (draft.sizeBytes < 0) {
      throw ArgumentError.value(
        draft.sizeBytes,
        'sizeBytes',
        'Размер не может быть < 0',
      );
    }
    if (draft.createdAtMs < 0 || draft.modifiedAtMs < 0) {
      throw ArgumentError('Временные метки не могут быть < 0');
    }
    if (draft.lastAccessedAtMs < 0) {
      throw ArgumentError.value(
        draft.lastAccessedAtMs,
        'lastAccessedAtMs',
        'Время доступа не может быть < 0',
      );
    }
    final latitude = draft.latitude;
    final longitude = draft.longitude;
    if (latitude != null &&
        (!latitude.isFinite || latitude < -90 || latitude > 90)) {
      throw ArgumentError.value(latitude, 'latitude', 'Широта: -90..90');
    }
    if (longitude != null &&
        (!longitude.isFinite || longitude < -180 || longitude > 180)) {
      throw ArgumentError.value(longitude, 'longitude', 'Долгота: -180..180');
    }
    final metadata = _validateMetadataJson(draft.metadataJson);
    if (draft.tierLevel < 0 || draft.tierLevel > 2) {
      throw ArgumentError.value(
        draft.tierLevel,
        'tierLevel',
        'tierLevel должен быть 0, 1 или 2',
      );
    }
    final privacy = _validatePrivacyOverride(draft.privacyOverride);
    final preview = draft.previewPath?.trim();
    if (preview != null && preview.contains('\u0000')) {
      throw ArgumentError.value(
        draft.previewPath,
        'previewPath',
        'Недопустимый путь',
      );
    }
    final pinned = draft.isPinned || draft.tierLevel == 0;
    final tier = pinned ? 0 : draft.tierLevel;
    final updatedAt = draft.updatedAtMs ?? _nowMs();
    if (updatedAt < 0) {
      throw ArgumentError.value(
        draft.updatedAtMs,
        'updatedAtMs',
        'Время обновления не может быть < 0',
      );
    }
    return MediaAssetsCompanion(
      blake3: Value<String>(blake3),
      relativePath: Value<String>(relativePath),
      mimeType: Value<String>(mime),
      sizeBytes: Value<int>(draft.sizeBytes),
      createdAtMs: Value<int>(draft.createdAtMs),
      modifiedAtMs: Value<int>(draft.modifiedAtMs),
      metadataJson: Value<String>(metadata),
      latitude: Value<double?>(latitude),
      longitude: Value<double?>(longitude),
      tierLevel: Value<int>(tier),
      isPinned: Value<bool>(pinned),
      syncedLocalPc: Value<bool>(draft.syncedLocalPc),
      syncedVerified: Value<bool>(draft.syncedVerified),
      syncedTg: Value<bool>(draft.syncedTg),
      isTrashed: Value<bool>(draft.isTrashed),
      privacyOverride: Value<String?>(privacy),
      previewPath: Value<String?>(
        preview == null || preview.isEmpty ? null : preview,
      ),
      lastAccessedAtMs: Value<int>(draft.lastAccessedAtMs),
      updatedAtMs: Value<int>(updatedAt),
    );
  }

  Expression<bool>? _timelineFilter(TimelineQuery query) {
    Expression<bool>? condition;
    void add(Expression<bool> expression) {
      condition = condition == null ? expression : (condition! & expression);
    }

    if (!query.includeTrashed) {
      add(_db.mediaAssets.isTrashed.equals(false));
    }
    switch (query.type) {
      case MediaTypeFilter.all:
        break;
      case MediaTypeFilter.images:
        add(_db.mediaAssets.mimeType.like('image/%'));
        break;
      case MediaTypeFilter.videos:
        add(_db.mediaAssets.mimeType.like('video/%'));
        break;
      case MediaTypeFilter.audio:
        add(_db.mediaAssets.mimeType.like('audio/%'));
        break;
      case MediaTypeFilter.documents:
        add(_db.mediaAssets.mimeType.like('image/%').not());
        add(_db.mediaAssets.mimeType.like('video/%').not());
        add(_db.mediaAssets.mimeType.like('audio/%').not());
        break;
    }
    final pinnedOnly = query.pinnedOnly;
    if (pinnedOnly != null) {
      add(_db.mediaAssets.isPinned.equals(pinnedOnly));
    }
    final tier = query.tierLevel;
    if (tier != null) {
      add(_db.mediaAssets.tierLevel.equals(tier));
    }
    return condition;
  }

  void _validateTimelineQuery(TimelineQuery query) {
    if (query.limit < 1 || query.limit > maxPageLimit) {
      throw ArgumentError.value(
        query.limit,
        'limit',
        'limit должен быть в диапазоне 1..$maxPageLimit',
      );
    }
    if (query.offset < 0) {
      throw ArgumentError.value(
        query.offset,
        'offset',
        'offset не может быть < 0',
      );
    }
    if (query.tierLevel != null &&
        (query.tierLevel! < 0 || query.tierLevel! > 2)) {
      throw ArgumentError.value(
        query.tierLevel,
        'tierLevel',
        'tierLevel должен быть 0, 1 или 2',
      );
    }
    if (query.cursor != null && query.offset != 0) {
      throw ArgumentError('Нельзя одновременно использовать cursor и offset');
    }
    final cursor = query.cursor;
    if (cursor != null) {
      if (cursor.createdAtMs < 0 || cursor.id.trim().isEmpty) {
        throw ArgumentError.value(cursor, 'cursor', 'Некорректный курсор');
      }
    }
  }

  Future<int> _countWhere(Expression<bool>? condition) {
    final countExpr = _db.mediaAssets.id.count();
    final query = _db.selectOnly(_db.mediaAssets)
      ..addColumns(<Expression<Object>>[countExpr]);
    if (condition != null) {
      query.where(condition);
    }
    return query.map((row) => row.read(countExpr) ?? 0).getSingle();
  }

  Future<MediaAsset> _requireById(String id) async {
    final asset = await getById(id);
    if (asset == null) {
      throw StateError('Ассет $id не найден');
    }
    return asset;
  }

  String _validateMetadataJson(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return '{}';
    }
    Object? decoded;
    try {
      decoded = jsonDecode(trimmed);
    } catch (_) {
      throw ArgumentError.value(
        raw,
        'metadataJson',
        'Некорректный JSON метаданных',
      );
    }
    if (decoded is! Map) {
      throw ArgumentError.value(
        raw,
        'metadataJson',
        'metadataJson должен быть JSON-объектом',
      );
    }
    return trimmed;
  }

  String? _validatePrivacyOverride(String? raw) {
    if (raw == null) {
      return null;
    }
    final candidate = raw.trim();
    if (candidate.isEmpty) {
      return null;
    }
    if (!allowedPrivacyOverrides.contains(candidate)) {
      throw ArgumentError.value(
        raw,
        'privacyOverride',
        'Допустимы: ${allowedPrivacyOverrides.join(', ')}',
      );
    }
    return candidate;
  }

  static String _escapeLike(String value) => value
      .replaceAll(r'\', r'\\')
      .replaceAll('%', r'\%')
      .replaceAll('_', r'\_');

  static String _categoryForMime(String mime) {
    final lower = mime.toLowerCase();
    if (lower.startsWith('image/')) {
      return 'image';
    }
    if (lower.startsWith('video/')) {
      return 'video';
    }
    if (lower.startsWith('audio/')) {
      return 'audio';
    }
    return 'document';
  }
}
