/// Сервис донорских возможностей LAN Sync v2.0.
///
/// Объединяет UX-паттерны и идеи открытых проектов (Immich, Syncthing,
/// LocalSend, KDE Connect, Open WebUI, LibreChat, Jan, Ollama, LM Studio,
/// llama.cpp и др.) поверх реальных данных приложения: `media_assets`,
/// `paired_devices`, `transfer_history`, `sync_logs`. Никакие фрагменты кода
/// доноров не копируются — только идеи и форматы (см. `docs/DONORS.md` и
/// `docs/DONOR_INTEGRATION.md`).
///
/// Сервис не хранит и не возвращает секреты: в результатах нет публичных
/// ключей, токенов и содержимого защищённых полей.
library;

import 'dart:convert';
import 'dart:math' as math;

import 'package:drift/drift.dart';

import '../../core/database/app_database.dart';
import '../media/offline_media_repository.dart'
    show MediaCounts, OfflineMediaRepository;
import '../native/native_donor_bridge.dart';

// ---------------------------------------------------------------------------
// Умные альбомы (Immich-inspired)
// ---------------------------------------------------------------------------

/// Вид умного альбома.
enum SmartAlbumKind {
  year('year'),
  month('month'),
  photos('photos'),
  videos('videos'),
  screenshots('screenshots'),
  documents('documents'),
  audio('audio'),
  pinned('pinned'),
  geotagged('geotagged'),
  synced('synced'),
  pending('pending');

  const SmartAlbumKind(this.wireName);

  final String wireName;
}

/// Сортировка списка умных альбомов.
enum SmartAlbumSort { date, count, name }

/// Описание умного альбома медиатеки.
class SmartAlbum {
  const SmartAlbum({
    required this.id,
    required this.kind,
    required this.title,
    required this.titleKey,
    required this.count,
    required this.totalBytes,
    this.period,
    this.coverAssetId,
    this.coverPreviewPath,
    this.latestAtMs = 0,
  });

  /// Стабильный идентификатор (`type:photos`, `year:2026`, `month:2026-07`…).
  final String id;

  final SmartAlbumKind kind;

  /// Готовая русская подпись для документов/тестов; UI локализует по
  /// [titleKey] и [period].
  final String title;

  /// Исходная русская строка для перевода (`Фото`, `Июль`, `Год`…).
  final String titleKey;

  /// Период альбома: `2026` для года или `2026-07` для месяца.
  final String? period;

  final int count;
  final int totalBytes;

  /// Обложка: последний ассет (по возможности с превью).
  final String? coverAssetId;
  final String? coverPreviewPath;

  /// Время самого свежего ассета альбома (UTC, мс).
  final int latestAtMs;

  bool get isEmpty => count <= 0;
}

/// Страница ассетов умного альбома.
class SmartAlbumPage {
  const SmartAlbumPage({
    required this.items,
    required this.total,
    required this.hasMore,
    required this.limit,
    required this.offset,
  });

  final List<MediaAsset> items;
  final int total;
  final bool hasMore;
  final int limit;
  final int offset;
}

// ---------------------------------------------------------------------------
// Инсайты медиатеки и health
// ---------------------------------------------------------------------------

enum MediaHealthLevel { healthy, warning, critical }

class MediaHealthIssue {
  const MediaHealthIssue({
    required this.code,
    required this.count,
    required this.level,
  });

  /// Код проблемы для локализации в UI (`trash_not_empty`, `pending_sync`…).
  final String code;

  final int count;
  final MediaHealthLevel level;
}

class MediaHealthReport {
  const MediaHealthReport({
    required this.score,
    required this.level,
    required this.issues,
  });

  /// 0..100.
  final int score;
  final MediaHealthLevel level;
  final List<MediaHealthIssue> issues;

  bool get isHealthy => level == MediaHealthLevel.healthy;
}

/// Агрегированная статистика медиатеки (Immich/Syncthing-style).
class MediaInsights {
  const MediaInsights({
    required this.totalAssets,
    required this.activeAssets,
    required this.trashedAssets,
    required this.pinnedAssets,
    required this.totalBytes,
    required this.activeBytes,
    required this.trashedBytes,
    required this.tierCounts,
    required this.tierBytes,
    required this.photos,
    required this.videos,
    required this.audio,
    required this.documents,
    required this.screenshots,
    required this.syncedLocalPc,
    required this.syncedVerified,
    required this.syncedTelegram,
    required this.syncedAny,
    required this.pendingSync,
    required this.geotagged,
    required this.health,
  });

  final int totalAssets;
  final int activeAssets;
  final int trashedAssets;
  final int pinnedAssets;
  final int totalBytes;
  final int activeBytes;
  final int trashedBytes;
  final Map<int, int> tierCounts;
  final Map<int, int> tierBytes;
  final int photos;
  final int videos;
  final int audio;
  final int documents;
  final int screenshots;
  final int syncedLocalPc;
  final int syncedVerified;
  final int syncedTelegram;

  /// Активные ассеты, у которых есть хотя бы одна подтверждённая копия.
  final int syncedAny;

  /// Активные ассеты, ещё не получившие ни одной копии.
  final int pendingSync;

  final int geotagged;
  final MediaHealthReport health;
}

// ---------------------------------------------------------------------------
// Здоровье устройств (KDE Connect/Syncthing-inspired)
// ---------------------------------------------------------------------------

enum DeviceHealthStatus { online, offline, attention, revoked }

enum DeviceHealthLevel { good, warning, critical }

/// Безопасная сводка по сопряжённому устройству (без ключей и адресов).
class DeviceHealthInfo {
  const DeviceHealthInfo({
    required this.id,
    required this.name,
    required this.platform,
    required this.role,
    required this.groupLabel,
    required this.networkPolicy,
    required this.lastRoute,
    required this.revoked,
    required this.trusted,
    required this.pairedAt,
    required this.lastSeenAt,
    required this.lastSyncAt,
    required this.online,
    required this.activeTransfers,
    required this.failedTransfers,
    required this.completedTransfers,
    required this.totalTransfers,
    required this.issues,
    required this.status,
    required this.healthScore,
  });

  final int id;
  final String name;
  final String platform;
  final String role;
  final String groupLabel;
  final String networkPolicy;
  final String lastRoute;
  final bool revoked;
  final bool trusted;
  final DateTime? pairedAt;
  final DateTime? lastSeenAt;
  final DateTime? lastSyncAt;
  final bool online;
  final int activeTransfers;
  final int failedTransfers;
  final int completedTransfers;
  final int totalTransfers;

  /// Коды проблем: `revoked`, `offline`, `transfer_failures`, `sync_stale`,
  /// `no_route`.
  final List<String> issues;

  final DeviceHealthStatus status;

  /// 0..100.
  final int healthScore;
}

/// Сводка здоровья всех сопряжённых устройств.
class DeviceHealthSummary {
  const DeviceHealthSummary({
    required this.devices,
    required this.totalDevices,
    required this.onlineDevices,
    required this.revokedDevices,
    required this.devicesWithErrors,
    required this.activeTransfers,
    required this.failedTransfers,
    required this.completedTransfers,
    required this.recentSyncErrors,
    required this.recentLogEntries,
    required this.lastLogAt,
    required this.score,
    required this.level,
  });

  final List<DeviceHealthInfo> devices;
  final int totalDevices;
  final int onlineDevices;
  final int revokedDevices;
  final int devicesWithErrors;
  final int activeTransfers;
  final int failedTransfers;
  final int completedTransfers;
  final int recentSyncErrors;
  final int recentLogEntries;
  final DateTime? lastLogAt;
  final int score;
  final DeviceHealthLevel level;

  bool get isEmpty => devices.isEmpty;
}

// ---------------------------------------------------------------------------
// Шаблоны промптов (Open WebUI / LibreChat / Jan-inspired)
// ---------------------------------------------------------------------------

class PromptTemplate {
  const PromptTemplate({
    required this.id,
    required this.category,
    required this.titleKey,
    required this.prompt,
    required this.source,
  });

  final String id;

  /// Категория: `photo`, `documents`, `meeting`, `duplicates`, `screenshot`,
  /// `video`.
  final String category;

  /// Русский заголовок для перевода в UI.
  final String titleKey;

  /// Готовый безопасный промпт для AI-помощника галереи (без секретов).
  final String prompt;

  /// Проект-вдохновитель UX (Open WebUI, LibreChat, Jan).
  final String source;
}

// ---------------------------------------------------------------------------
// Подсказки Nearby Share и быстрые действия (LocalSend / KDE Connect)
// ---------------------------------------------------------------------------

class DonorHint {
  const DonorHint({
    required this.id,
    required this.titleKey,
    required this.descriptionKey,
    required this.actionId,
    required this.donor,
  });

  final String id;
  final String titleKey;
  final String descriptionKey;

  /// Идентификатор действия, которое UI мапит на реальный переход/диалог.
  final String actionId;
  final String donor;
}

class DonorQuickAction {
  const DonorQuickAction({
    required this.id,
    required this.titleKey,
    required this.descriptionKey,
    required this.iconKey,
    required this.donor,
  });

  final String id;
  final String titleKey;
  final String descriptionKey;
  final String iconKey;
  final String donor;
}

// ---------------------------------------------------------------------------
// Матрица доноров
// ---------------------------------------------------------------------------

enum DonorImplementationStatus {
  implemented('implemented'),
  adapter('adapter'),
  external('external');

  const DonorImplementationStatus(this.wireName);

  final String wireName;
}

class DonorMatrixEntry {
  const DonorMatrixEntry({
    required this.donor,
    required this.license,
    required this.featureKey,
    required this.files,
    required this.status,
    this.noteKey,
  });

  final String donor;
  final String license;

  /// Русское описание фичи/UX (переводится в UI).
  final String featureKey;

  /// Файлы/сервисы, где отражена идея.
  final String files;
  final DonorImplementationStatus status;

  /// Необязательное уточнение (русская строка для перевода).
  final String? noteKey;
}

// ---------------------------------------------------------------------------
// Сервис
// ---------------------------------------------------------------------------

/// Донорские фичи поверх [AppDatabase] и репозитория медиатеки.
class DonorFeatureService {
  DonorFeatureService(
    this._db, {
    OfflineMediaRepository? offlineMedia,
    DateTime Function()? clock,
    this.onlineWindow = const Duration(minutes: 5),
    this.staleSyncAfter = const Duration(days: 7),
    this.nativeDonors,
  }) : _offlineMedia =
           offlineMedia ?? OfflineMediaRepository(_db, clock: clock),
       _clock = clock ?? DateTime.now;

  final AppDatabase _db;
  final OfflineMediaRepository _offlineMedia;
  final DateTime Function() _clock;

  /// Нативный FFI-мост к донорским Rust-крейтам (arboard/sysinfo/notify/
  /// self_replace); `null`, если библиотека не собрана для платформы.
  final NativeDonorBridge? nativeDonors;

  /// Версия нативной донорской библиотеки или `null`.
  String? get nativeDonorVersion => nativeDonors?.version;

  /// Телеметрия ОС из Rust `sysinfo` (CPU/RAM/диски/процессы) или `null`.
  NativeTelemetry? nativeTelemetry() => nativeDonors?.telemetry();

  /// Чтение/запись системного буфера обмена через Rust `arboard`.
  String? nativeClipboardRead() => nativeDonors?.readClipboardText();

  bool nativeClipboardWrite(String text) =>
      nativeDonors?.writeClipboardText(text) ?? false;

  /// Окно «устройство онлайн» по `lastSeenAt`.
  final Duration onlineWindow;

  /// После какого срока без синхронизации устройство считается отставшим.
  final Duration staleSyncAfter;

  static const int minAlbumLimit = 1;
  static const int maxAlbumLimit = 200;
  static const int maxAlbumPageLimit = 500;

  // -------------------------------------------------------------------------
  // Умные альбомы
  // -------------------------------------------------------------------------

  /// Строит умные альбомы по активным ассетам медиатеки.
  ///
  /// Группирует по годам/месяцам (UTC), типам (фото/видео/скриншоты/
  /// документы/аудио), избранному, геолокации и состоянию синхронизации.
  /// Пустые альбомы скрываются, если [includeEmpty] = false.
  Future<List<SmartAlbum>> smartAlbums({
    SmartAlbumSort sort = SmartAlbumSort.date,
    int limit = 40,
    bool includeEmpty = false,
    bool includePeriods = true,
  }) async {
    final safeLimit = limit.clamp(minAlbumLimit, maxAlbumLimit);
    final rows = await (_db.select(
      _db.mediaAssets,
    )..where((table) => table.isTrashed.equals(false))).get();
    final accumulators = <String, _AlbumAccumulator>{};
    void add(
      String id,
      SmartAlbumKind kind,
      String title,
      String titleKey,
      MediaAsset asset, {
      String? period,
    }) {
      final acc = accumulators.putIfAbsent(
        id,
        () => _AlbumAccumulator(
          id: id,
          kind: kind,
          title: title,
          titleKey: titleKey,
          period: period,
        ),
      );
      acc.add(asset);
    }

    const monthNames = <String>[
      'Январь',
      'Февраль',
      'Март',
      'Апрель',
      'Май',
      'Июнь',
      'Июль',
      'Август',
      'Сентябрь',
      'Октябрь',
      'Ноябрь',
      'Декабрь',
    ];

    for (final asset in rows) {
      final klass = _classifyAsset(asset);
      switch (klass) {
        case _AssetClass.photo:
          add('type:photos', SmartAlbumKind.photos, 'Фото', 'Фото', asset);
        case _AssetClass.video:
          add('type:videos', SmartAlbumKind.videos, 'Видео', 'Видео', asset);
        case _AssetClass.screenshot:
          add(
            'type:screenshots',
            SmartAlbumKind.screenshots,
            'Скриншоты',
            'Скриншоты',
            asset,
          );
        case _AssetClass.document:
          add(
            'type:documents',
            SmartAlbumKind.documents,
            'Документы',
            'Документы',
            asset,
          );
        case _AssetClass.audio:
          add('type:audio', SmartAlbumKind.audio, 'Аудио', 'Аудио', asset);
        case _AssetClass.other:
          break;
      }
      if (asset.isPinned) {
        add(
          'pinned:favorites',
          SmartAlbumKind.pinned,
          'Избранное',
          'Избранное',
          asset,
        );
      }
      if (asset.latitude != null && asset.longitude != null) {
        add(
          'geo:geotagged',
          SmartAlbumKind.geotagged,
          'С геолокацией',
          'С геолокацией',
          asset,
        );
      }
      final synced =
          asset.syncedLocalPc || asset.syncedVerified || asset.syncedTg;
      if (synced) {
        add(
          'sync:synced',
          SmartAlbumKind.synced,
          'Синхронизировано',
          'Синхронизировано',
          asset,
        );
      } else {
        add(
          'sync:pending',
          SmartAlbumKind.pending,
          'Ожидают синхронизации',
          'Ожидают синхронизации',
          asset,
        );
      }
      if (includePeriods) {
        final created = DateTime.fromMillisecondsSinceEpoch(
          asset.createdAtMs,
          isUtc: true,
        );
        final year = created.year.toString();
        add(
          'year:$year',
          SmartAlbumKind.year,
          year,
          'Год',
          asset,
          period: year,
        );
        final month = created.month.toString().padLeft(2, '0');
        final monthKey = '$year-$month';
        final monthName = monthNames[created.month - 1];
        add(
          'month:$monthKey',
          SmartAlbumKind.month,
          '$monthName $year',
          monthName,
          asset,
          period: monthKey,
        );
      }
    }

    if (includeEmpty) {
      for (final entry in const <(String, SmartAlbumKind, String)>[
        ('type:photos', SmartAlbumKind.photos, 'Фото'),
        ('type:videos', SmartAlbumKind.videos, 'Видео'),
        ('type:screenshots', SmartAlbumKind.screenshots, 'Скриншоты'),
        ('type:documents', SmartAlbumKind.documents, 'Документы'),
        ('type:audio', SmartAlbumKind.audio, 'Аудио'),
        ('pinned:favorites', SmartAlbumKind.pinned, 'Избранное'),
        ('geo:geotagged', SmartAlbumKind.geotagged, 'С геолокацией'),
        ('sync:synced', SmartAlbumKind.synced, 'Синхронизировано'),
        ('sync:pending', SmartAlbumKind.pending, 'Ожидают синхронизации'),
      ]) {
        accumulators.putIfAbsent(
          entry.$1,
          () => _AlbumAccumulator(
            id: entry.$1,
            kind: entry.$2,
            title: entry.$3,
            titleKey: entry.$3,
          ),
        );
      }
    }

    final albums = accumulators.values.map((acc) => acc.build()).toList();
    int kindRank(SmartAlbum album) {
      // Периоды идут после базовых типов при равной дате.
      switch (album.kind) {
        case SmartAlbumKind.photos:
          return 0;
        case SmartAlbumKind.videos:
          return 1;
        case SmartAlbumKind.screenshots:
          return 2;
        case SmartAlbumKind.documents:
          return 3;
        case SmartAlbumKind.audio:
          return 4;
        case SmartAlbumKind.pinned:
          return 5;
        case SmartAlbumKind.geotagged:
          return 6;
        case SmartAlbumKind.synced:
          return 7;
        case SmartAlbumKind.pending:
          return 8;
        case SmartAlbumKind.year:
          return 9;
        case SmartAlbumKind.month:
          return 10;
      }
    }

    albums.sort((left, right) {
      switch (sort) {
        case SmartAlbumSort.count:
          final byCount = right.count.compareTo(left.count);
          if (byCount != 0) {
            return byCount;
          }
          final byDate = right.latestAtMs.compareTo(left.latestAtMs);
          if (byDate != 0) {
            return byDate;
          }
        case SmartAlbumSort.name:
          final byName = left.title.compareTo(right.title);
          if (byName != 0) {
            return byName;
          }
        case SmartAlbumSort.date:
          final byDate = right.latestAtMs.compareTo(left.latestAtMs);
          if (byDate != 0) {
            return byDate;
          }
          final byKind = kindRank(left).compareTo(kindRank(right));
          if (byKind != 0) {
            return byKind;
          }
      }
      return left.id.compareTo(right.id);
    });
    return List<SmartAlbum>.unmodifiable(albums.take(safeLimit));
  }

  /// Загружает страницу ассетов выбранного умного альбома.
  Future<SmartAlbumPage> albumAssets(
    SmartAlbum album, {
    int limit = 60,
    int offset = 0,
  }) async {
    if (limit < 1 || limit > maxAlbumPageLimit) {
      throw ArgumentError.value(
        limit,
        'limit',
        'limit должен быть в диапазоне 1..$maxAlbumPageLimit',
      );
    }
    if (offset < 0) {
      throw ArgumentError.value(offset, 'offset', 'offset не может быть < 0');
    }
    final rows =
        await (_db.select(_db.mediaAssets)
              ..where((table) => table.isTrashed.equals(false))
              ..orderBy(<OrderClauseGenerator<$MediaAssetsTable>>[
                (table) => OrderingTerm(
                  expression: table.createdAtMs,
                  mode: OrderingMode.desc,
                ),
                (table) =>
                    OrderingTerm(expression: table.id, mode: OrderingMode.desc),
              ]))
            .get();
    final matched = rows.where((asset) => _matchesAlbum(asset, album)).toList();
    final start = math.min(offset, matched.length);
    final end = math.min(start + limit, matched.length);
    return SmartAlbumPage(
      items: List<MediaAsset>.unmodifiable(matched.sublist(start, end)),
      total: matched.length,
      hasMore: end < matched.length,
      limit: limit,
      offset: offset,
    );
  }

  bool _matchesAlbum(MediaAsset asset, SmartAlbum album) {
    if (asset.isTrashed) {
      return false;
    }
    switch (album.kind) {
      case SmartAlbumKind.year:
        return DateTime.fromMillisecondsSinceEpoch(
              asset.createdAtMs,
              isUtc: true,
            ).year.toString() ==
            album.period;
      case SmartAlbumKind.month:
        final created = DateTime.fromMillisecondsSinceEpoch(
          asset.createdAtMs,
          isUtc: true,
        );
        final key =
            '${created.year}-${created.month.toString().padLeft(2, '0')}';
        return key == album.period;
      case SmartAlbumKind.photos:
        return _classifyAsset(asset) == _AssetClass.photo;
      case SmartAlbumKind.videos:
        return _classifyAsset(asset) == _AssetClass.video;
      case SmartAlbumKind.screenshots:
        return _classifyAsset(asset) == _AssetClass.screenshot;
      case SmartAlbumKind.documents:
        return _classifyAsset(asset) == _AssetClass.document;
      case SmartAlbumKind.audio:
        return _classifyAsset(asset) == _AssetClass.audio;
      case SmartAlbumKind.pinned:
        return asset.isPinned;
      case SmartAlbumKind.geotagged:
        return asset.latitude != null && asset.longitude != null;
      case SmartAlbumKind.synced:
        return asset.syncedLocalPc || asset.syncedVerified || asset.syncedTg;
      case SmartAlbumKind.pending:
        return !(asset.syncedLocalPc || asset.syncedVerified || asset.syncedTg);
    }
  }

  // -------------------------------------------------------------------------
  // Инсайты медиатеки
  // -------------------------------------------------------------------------

  /// Статистика медиатеки и health-отчёт (Immich/Syncthing-style).
  Future<MediaInsights> mediaInsights() async {
    final counts = await _offlineMedia.counts();
    final screenshots = await _countActive(
      _db.mediaAssets.mimeType.like('image/%') &
          (_db.mediaAssets.relativePath.like('%screenshot%') |
              _db.mediaAssets.relativePath.like('%скриншот%') |
              _db.mediaAssets.metadataJson.like('%"screenshot":true%') |
              _db.mediaAssets.metadataJson.like('%"screenshot": true%')),
    );
    final syncedLocalPc = await _countActive(
      _db.mediaAssets.syncedLocalPc.equals(true),
    );
    final syncedVerified = await _countActive(
      _db.mediaAssets.syncedVerified.equals(true),
    );
    final syncedTelegram = await _countActive(
      _db.mediaAssets.syncedTg.equals(true),
    );
    final syncedAny = await _countActive(
      _db.mediaAssets.syncedLocalPc.equals(true) |
          _db.mediaAssets.syncedVerified.equals(true) |
          _db.mediaAssets.syncedTg.equals(true),
    );
    final geotagged = await _countActive(
      _db.mediaAssets.latitude.isNotNull() &
          _db.mediaAssets.longitude.isNotNull(),
    );
    final photos = math.max(0, counts.images - screenshots);
    final pendingSync = math.max(0, counts.activeAssets - syncedAny);
    final health = _buildMediaHealth(
      counts: counts,
      syncedAny: syncedAny,
      syncedVerified: syncedVerified,
      pendingSync: pendingSync,
    );
    return MediaInsights(
      totalAssets: counts.totalAssets,
      activeAssets: counts.activeAssets,
      trashedAssets: counts.trashedAssets,
      pinnedAssets: counts.pinnedAssets,
      totalBytes: counts.totalBytes,
      activeBytes: counts.activeBytes,
      trashedBytes: counts.trashedBytes,
      tierCounts: counts.tierCounts,
      tierBytes: counts.tierBytes,
      photos: photos,
      videos: counts.videos,
      audio: counts.audio,
      documents: counts.documents,
      screenshots: screenshots,
      syncedLocalPc: syncedLocalPc,
      syncedVerified: syncedVerified,
      syncedTelegram: syncedTelegram,
      syncedAny: syncedAny,
      pendingSync: pendingSync,
      geotagged: geotagged,
      health: health,
    );
  }

  MediaHealthReport _buildMediaHealth({
    required MediaCounts counts,
    required int syncedAny,
    required int syncedVerified,
    required int pendingSync,
  }) {
    if (counts.activeAssets <= 0 && counts.trashedAssets <= 0) {
      return const MediaHealthReport(
        score: 100,
        level: MediaHealthLevel.healthy,
        issues: <MediaHealthIssue>[],
      );
    }
    final issues = <MediaHealthIssue>[];
    var deduction = 0;
    if (counts.activeAssets == 0) {
      // Все ассеты в корзине — библиотека требует внимания.
      issues.add(
        MediaHealthIssue(
          code: 'all_trashed',
          count: counts.trashedAssets,
          level: MediaHealthLevel.critical,
        ),
      );
      deduction += 60;
      return MediaHealthReport(
        score: 40,
        level: MediaHealthLevel.critical,
        issues: List<MediaHealthIssue>.unmodifiable(issues),
      );
    }
    if (counts.trashedAssets > 0) {
      issues.add(
        MediaHealthIssue(
          code: 'trash_not_empty',
          count: counts.trashedAssets,
          level: MediaHealthLevel.warning,
        ),
      );
      deduction += 5;
    }
    if (pendingSync > 0) {
      final share = pendingSync * 25 ~/ counts.activeAssets;
      final penalty = share.clamp(5, 25);
      deduction += penalty;
      issues.add(
        MediaHealthIssue(
          code: 'pending_sync',
          count: pendingSync,
          level: pendingSync * 2 >= counts.activeAssets
              ? MediaHealthLevel.critical
              : MediaHealthLevel.warning,
        ),
      );
    }
    if (syncedAny == 0) {
      issues.add(
        MediaHealthIssue(
          code: 'no_backup_copy',
          count: counts.activeAssets,
          level: MediaHealthLevel.critical,
        ),
      );
      deduction += 25;
    } else if (syncedVerified == 0) {
      issues.add(
        MediaHealthIssue(
          code: 'verified_missing',
          count: syncedAny,
          level: MediaHealthLevel.warning,
        ),
      );
      deduction += 10;
    }
    final score = (100 - deduction).clamp(0, 100);
    final level = score >= 85
        ? MediaHealthLevel.healthy
        : (score >= 55 ? MediaHealthLevel.warning : MediaHealthLevel.critical);
    issues.sort((a, b) => b.level.index.compareTo(a.level.index));
    return MediaHealthReport(
      score: score,
      level: level,
      issues: List<MediaHealthIssue>.unmodifiable(issues),
    );
  }

  Future<int> _countActive(Expression<bool> condition) async {
    final countExpr = _db.mediaAssets.id.count();
    final query = _db.selectOnly(_db.mediaAssets)
      ..addColumns(<Expression<Object>>[countExpr])
      ..where(_db.mediaAssets.isTrashed.equals(false) & condition);
    return query.map((row) => row.read(countExpr) ?? 0).getSingle();
  }

  // -------------------------------------------------------------------------
  // Здоровье устройств
  // -------------------------------------------------------------------------

  /// Здоровье сопряжённых устройств по `PairedDevices`, `TransferHistory`
  /// и `SyncLogs` (без ключей, IP-адресов и секретов).
  Future<DeviceHealthSummary> deviceHealth() async {
    final now = _clock().toUtc();
    final paired = await _db.getPairedDevices();
    final transfers = await _db.getTransferHistory(limit: 300);
    final logs = await _db.getLogs(limit: 200);

    final recentSyncErrors = logs.where((entry) {
      final status = entry.status.toLowerCase();
      return status == 'failed' || status == 'error' || status == 'failure';
    }).length;
    final lastLogAt = logs.isEmpty ? null : logs.first.timestamp;

    final devices = <DeviceHealthInfo>[];
    for (final device in paired) {
      final matched = transfers.where((row) {
        if (row.peerId.isNotEmpty) {
          final peerId = row.peerId.trim();
          if (device.keyId.isNotEmpty && peerId == device.keyId.trim()) {
            return true;
          }
          if (device.publicKey.isNotEmpty && peerId == device.publicKey) {
            return true;
          }
          if (peerId == '${device.id}') {
            return true;
          }
        }
        return row.peerName.trim().isNotEmpty &&
            row.peerName.trim().toLowerCase() ==
                device.name.trim().toLowerCase();
      }).toList();
      var active = 0;
      var failed = 0;
      var completed = 0;
      DateTime? latestTransferAt;
      for (final row in matched) {
        final status = row.status.toLowerCase();
        if (status == 'active' || status == 'queued' || status == 'pending') {
          active++;
        } else if (status == 'failed' ||
            status == 'error' ||
            status == 'cancelled') {
          failed++;
        } else if (status == 'completed' || status == 'done') {
          completed++;
        }
        if (latestTransferAt == null ||
            row.updatedAt.toUtc().isAfter(latestTransferAt)) {
          latestTransferAt = row.updatedAt.toUtc();
        }
      }
      final revoked = device.revokedAt != null;
      final lastSeen = device.lastSeenAt?.toUtc();
      final lastSyncCandidate = device.lastSyncAt?.toUtc();
      DateTime? lastSyncAt;
      if (lastSyncCandidate != null) {
        lastSyncAt = lastSyncCandidate;
      }
      if (latestTransferAt != null &&
          (lastSyncAt == null || latestTransferAt.isAfter(lastSyncAt))) {
        lastSyncAt = latestTransferAt;
      }
      final online =
          !revoked &&
          lastSeen != null &&
          now.difference(lastSeen).abs() <= onlineWindow;
      final issues = <String>[];
      var score = 100;
      if (revoked) {
        issues.add('revoked');
        score = 0;
      } else {
        if (failed > 0) {
          issues.add('transfer_failures');
          score -= math.min(30, 10 + failed * 5);
        }
        if (!online) {
          issues.add('offline');
          score -= 25;
        }
        if (lastSyncAt == null) {
          issues.add('never_synced');
          score -= 10;
        } else if (now.difference(lastSyncAt) > staleSyncAfter) {
          issues.add('sync_stale');
          score -= 15;
        }
        if (device.lastRoute.trim().isEmpty && lastSeen == null) {
          issues.add('no_route');
          score -= 5;
        }
      }
      final clampedScore = score.clamp(0, 100);
      final DeviceHealthStatus status;
      if (revoked) {
        status = DeviceHealthStatus.revoked;
      } else if (failed > 0) {
        status = DeviceHealthStatus.attention;
      } else if (online) {
        status = DeviceHealthStatus.online;
      } else {
        status = DeviceHealthStatus.offline;
      }
      final role = device.role.trim().isEmpty
          ? 'trusted'
          : device.role.trim().toLowerCase();
      devices.add(
        DeviceHealthInfo(
          id: device.id,
          name: device.name,
          platform: device.platform,
          role: role,
          groupLabel: device.groupLabel,
          networkPolicy: device.networkPolicy,
          lastRoute: device.lastRoute,
          revoked: revoked,
          trusted: !revoked && (role == 'owner' || role == 'trusted'),
          pairedAt: device.pairedAt.toUtc(),
          lastSeenAt: lastSeen,
          lastSyncAt: lastSyncAt,
          online: online,
          activeTransfers: active,
          failedTransfers: failed,
          completedTransfers: completed,
          totalTransfers: matched.length,
          issues: List<String>.unmodifiable(issues),
          status: status,
          healthScore: clampedScore,
        ),
      );
    }

    final onlineCount = devices.where((device) => device.online).length;
    final revokedCount = devices.where((device) => device.revoked).length;
    final withErrors = devices
        .where((device) => device.failedTransfers > 0)
        .length;
    final activeTransfers = devices.fold<int>(
      0,
      (sum, device) => sum + device.activeTransfers,
    );
    final failedTransfers = devices.fold<int>(
      0,
      (sum, device) => sum + device.failedTransfers,
    );
    final completedTransfers = devices.fold<int>(
      0,
      (sum, device) => sum + device.completedTransfers,
    );
    final score = devices.isEmpty
        ? 100
        : (devices.fold<int>(0, (sum, device) => sum + device.healthScore) /
                  devices.length)
              .round();
    final DeviceHealthLevel level;
    if (devices.isEmpty) {
      level = DeviceHealthLevel.good;
    } else if (revokedCount > 0 ||
        failedTransfers > 0 ||
        (onlineCount == 0 && devices.any((device) => !device.revoked))) {
      level = score >= 60 && failedTransfers == 0 && revokedCount == 0
          ? DeviceHealthLevel.warning
          : DeviceHealthLevel.warning;
    } else {
      level = DeviceHealthLevel.good;
    }
    return DeviceHealthSummary(
      devices: List<DeviceHealthInfo>.unmodifiable(devices),
      totalDevices: devices.length,
      onlineDevices: onlineCount,
      revokedDevices: revokedCount,
      devicesWithErrors: withErrors,
      activeTransfers: activeTransfers,
      failedTransfers: failedTransfers,
      completedTransfers: completedTransfers,
      recentSyncErrors: recentSyncErrors,
      recentLogEntries: logs.length,
      lastLogAt: lastLogAt,
      score: score,
      level: level,
    );
  }

  // -------------------------------------------------------------------------
  // Шаблоны промптов, подсказки, быстрые действия, матрица доноров
  // -------------------------------------------------------------------------

  /// Библиотека безопасных шаблонов промптов для AI-помощника галереи.
  List<PromptTemplate> promptTemplates() {
    return const <PromptTemplate>[
      PromptTemplate(
        id: 'describe_photo',
        category: 'photo',
        titleKey: 'Опиши фото',
        prompt: 'Опиши, что изображено на этом фото, и выдели ключевые детали.',
        source: 'Open WebUI',
      ),
      PromptTemplate(
        id: 'find_documents',
        category: 'documents',
        titleKey: 'Найди документы и квитанции',
        prompt:
            'Найди в галерее документы, квитанции и чеки за последний месяц.',
        source: 'LibreChat',
      ),
      PromptTemplate(
        id: 'meeting_protocol',
        category: 'meeting',
        titleKey: 'Составь протокол встречи',
        prompt: 'Составь краткий протокол встречи: решения, задачи и сроки.',
        source: 'Jan',
      ),
      PromptTemplate(
        id: 'find_duplicates',
        category: 'duplicates',
        titleKey: 'Найди дубликаты и серии',
        prompt: 'Найди дубликаты и похожие серии снимков в галерее.',
        source: 'Jan',
      ),
      PromptTemplate(
        id: 'what_on_screenshot',
        category: 'screenshot',
        titleKey: 'Что на скриншоте?',
        prompt: 'Что изображено на скриншоте? Извлеки основной текст и смысл.',
        source: 'Open WebUI',
      ),
      PromptTemplate(
        id: 'summarize_video',
        category: 'video',
        titleKey: 'Суммаризируй видео',
        prompt: 'Кратко перескажи содержание видео и выдели главные моменты.',
        source: 'LibreChat',
      ),
    ];
  }

  /// Подсказки в стиле LocalSend / KDE Connect с реальными actionId.
  List<DonorHint> nearbyShareHints() {
    return const <DonorHint>[
      DonorHint(
        id: 'quick_send',
        titleKey: 'Быстрая отправка файлов',
        descriptionKey: 'Отправьте выбранные файлы соседнему устройству по LAN без настройки.',
        actionId: 'open_gallery',
        donor: 'LocalSend',
      ),
      DonorHint(
        id: 'clipboard_sync',
        titleKey: 'Буфер между устройствами',
        descriptionKey:
            'Синхронизируйте текст и ссылки с ПК и смартфоном через E2EE.',
        actionId: 'open_pro_clipboard',
        donor: 'KDE Connect',
      ),
      DonorHint(
        id: 'device_trust',
        titleKey: 'Доверенные устройства',
        descriptionKey: 'Проверьте роли, сетевые политики и здоровье сопряжённых устройств.',
        actionId: 'open_device_health',
        donor: 'KDE Connect',
      ),
    ];
  }

  /// Быстрые действия донорского раздела. UI мапит [DonorQuickAction.id] на
  /// реальные переходы, диалоги и буфер обмена.
  List<DonorQuickAction> quickActions() {
    return const <DonorQuickAction>[
      DonorQuickAction(
        id: 'open_gallery',
        titleKey: 'Открыть медиатеку',
        descriptionKey: 'Таймлайн, поиск и умные альбомы офлайн.',
        iconKey: 'gallery',
        donor: 'Immich',
      ),
      DonorQuickAction(
        id: 'ask_ai',
        titleKey: 'Спросить AI о галерее',
        descriptionKey: 'Шаблоны промптов и ответы с Privacy Gate.',
        iconKey: 'ai',
        donor: 'Open WebUI',
      ),
      DonorQuickAction(
        id: 'check_local_ai',
        titleKey: 'Проверить Ollama и LM Studio',
        descriptionKey: 'Найти локальные AI-серверы на 127.0.0.1.',
        iconKey: 'radar',
        donor: 'Jan',
      ),
      DonorQuickAction(
        id: 'open_device_health',
        titleKey: 'Здоровье устройств',
        descriptionKey: 'Онлайн, ошибки передач и доверие устройств.',
        iconKey: 'devices',
        donor: 'KDE Connect',
      ),
      DonorQuickAction(
        id: 'copy_media_report',
        titleKey: 'Скопировать сводку медиатеки',
        descriptionKey: 'Текстовая сводка инсайтов в буфер обмена.',
        iconKey: 'copy',
        donor: 'Syncthing',
      ),
      DonorQuickAction(
        id: 'open_system',
        titleKey: 'Системные остатки',
        descriptionKey: 'Launcher-иконка, OEM-фон и FGS звонка.',
        iconKey: 'system',
        donor: 'Android',
      ),
    ];
  }

  /// Матрица донор → фича/UX → файлы → статус (честно: implemented/adapter/
  /// external). Используется UI и `docs/DONOR_INTEGRATION.md`.
  List<DonorMatrixEntry> donorMatrix() {
    return const <DonorMatrixEntry>[
      DonorMatrixEntry(
        donor: 'Immich',
        license: 'AGPL-3.0',
        featureKey: 'Умные альбомы, инсайты медиатеки и поиск по галерее',
        files: 'lib/v2/donors/donor_feature_service.dart, lib/ui/v2/donor_section.dart, lib/ui/v2/offline_gallery_section.dart',
        status: DonorImplementationStatus.implemented,
        noteKey: 'Код AGPL не заимствован — только UX-идеи',
      ),
      DonorMatrixEntry(
        donor: 'Syncthing',
        license: 'MPL-2.0',
        featureKey: 'Докачка, конфликтные копии и health медиатеки',
        files: 'lib/v2/media/offline_media_repository.dart, lib/sync/engine/sync_engine.dart, lib/v2/donors/donor_feature_service.dart',
        status: DonorImplementationStatus.implemented,
      ),
      DonorMatrixEntry(
        donor: 'LocalSend',
        license: 'MIT',
        featureKey: 'Быстрая отправка файлов и подсказки Nearby',
        files: 'lib/v2/donors/donor_feature_service.dart, lib/ui/v2/donor_section.dart',
        status: DonorImplementationStatus.adapter,
        noteKey: 'Протокол LocalSend не встроен; действия ведут к LAN-передаче',
      ),
      DonorMatrixEntry(
        donor: 'KDE Connect',
        license: 'GPL-2.0',
        featureKey: 'Буфер обмена, уведомления и здоровье устройств',
        files: 'lib/v2/pro/continuity_clipboard_service.dart, lib/v2/donors/donor_feature_service.dart',
        status: DonorImplementationStatus.adapter,
        noteKey: 'Только идеи и UX; транспорт — собственный E2EE',
      ),
      DonorMatrixEntry(
        donor: 'Open WebUI',
        license: 'BSD-3-Clause',
        featureKey: 'AI-центр, шаблоны промптов и провайдеры',
        files: 'lib/ui/v2/ai_center_section.dart, lib/ui/v2/gallery_assistant_section.dart, lib/v2/donors/donor_feature_service.dart',
        status: DonorImplementationStatus.implemented,
      ),
      DonorMatrixEntry(
        donor: 'LibreChat',
        license: 'MIT',
        featureKey: 'SSE-стриминг, fallback-цепочка и шаблоны',
        files: 'lib/v2/ai/ai_router_engine.dart, lib/ui/v2/gallery_assistant_section.dart',
        status: DonorImplementationStatus.implemented,
      ),
      DonorMatrixEntry(
        donor: 'Jan',
        license: 'Apache-2.0',
        featureKey: 'Локальный AI-хаб, подбор моделей и проверка серверов',
        files:
            'lib/v2/ai/ai_router_engine.dart, lib/ui/v2/ai_center_section.dart',
        status: DonorImplementationStatus.implemented,
      ),
      DonorMatrixEntry(
        donor: 'Bitwarden / Vaultwarden',
        license: 'GPL-3.0',
        featureKey: 'Zero-knowledge Vault, passkeys и автозаполнение',
        files:
            'lib/vault/, lib/vault/vault_bridge_service.dart, lib/ui/vault_ui/',
        status: DonorImplementationStatus.implemented,
        noteKey: 'Идеи модели; исходный код не копировался',
      ),
      DonorMatrixEntry(
        donor: 'KeePassXC',
        license: 'GPL-2.0/GPL-3.0',
        featureKey: 'Автоочистка буфера и защита окон с паролями',
        files: 'lib/v2/pro/continuity_clipboard_service.dart, lib/v2/agent/screen_privacy.dart',
        status: DonorImplementationStatus.adapter,
      ),
      DonorMatrixEntry(
        donor: 'Ollama',
        license: 'MIT',
        featureKey: 'Автообнаружение и проверка 127.0.0.1:11434',
        files:
            'lib/v2/ai/ai_router_engine.dart, lib/ui/v2/ai_center_section.dart',
        status: DonorImplementationStatus.implemented,
      ),
      DonorMatrixEntry(
        donor: 'LM Studio',
        license: 'Proprietary (freeware)',
        featureKey: 'Проверка локального сервера 127.0.0.1:1234',
        files:
            'lib/v2/ai/ai_router_engine.dart, lib/ui/v2/ai_center_section.dart',
        status: DonorImplementationStatus.external,
        noteKey: 'Закрытый внешний продукт; проверка только по HTTP',
      ),
      DonorMatrixEntry(
        donor: 'llama.cpp',
        license: 'MIT',
        featureKey: 'Каталог GGUF Q4_K_M, план VRAM/RAM и загрузка по URL',
        files:
            'lib/v2/ai/ai_router_engine.dart, lib/ui/v2/ai_center_section.dart',
        status: DonorImplementationStatus.adapter,
        noteKey: 'Инференс-рантайм не встроен; доступен локальный сервер',
      ),
      DonorMatrixEntry(
        donor: 'mistral.rs',
        license: 'MIT',
        featureKey: 'Провайдер и бюджет VRAM',
        files: 'lib/v2/ai/ai_router_engine.dart',
        status: DonorImplementationStatus.external,
        noteKey: 'Внешний локальный сервер, код не заимствовался',
      ),
      DonorMatrixEntry(
        donor: 'sqlite-vec',
        license: 'MIT OR Apache-2.0',
        featureKey: 'Векторный индекс и int8-эмбеддинги',
        files: 'lib/v2/media/vector_index.dart, lib/v2/media/offline_media_repository.dart',
        status: DonorImplementationStatus.implemented,
        noteKey: 'При отсутствии расширения — точный int8-fallback',
      ),
      DonorMatrixEntry(
        donor: 'FFmpeg',
        license: 'LGPL/GPL (зависит от сборки)',
        featureKey: 'Видео-превью и извлечение кадров',
        files: 'lib/v2/ai/ai_gallery_service.dart, lib/v2/media/media_derivatives_service.dart',
        status: DonorImplementationStatus.external,
        noteKey: 'Внешний бинарник не входит в поставку',
      ),
      DonorMatrixEntry(
        donor: 'libvips',
        license: 'LGPL-2.1',
        featureKey: 'WebP-превью 360px и дедупликация',
        files: 'lib/v2/media/media_derivatives_service.dart',
        status: DonorImplementationStatus.adapter,
        noteKey: 'Контракт производных; libvips-адаптер — следующий слой',
      ),
      DonorMatrixEntry(
        donor: 'Tantivy',
        license: 'MIT',
        featureKey: 'Поиск по OCR и истории Screen Recall',
        files: 'lib/v2/pro/screen_recall_service.dart',
        status: DonorImplementationStatus.adapter,
      ),
      DonorMatrixEntry(
        donor: 'tauri-plugin-updater / self_replace',
        license: 'MIT OR Apache-2.0',
        featureKey: 'Self-updater: Ed25519, SHA-256 и атомарная замена',
        files:
            'lib/v2/pro/self_updater_service.dart, lib/v2/pro/pro_modules.dart',
        status: DonorImplementationStatus.adapter,
        noteKey: 'OS-адаптер замены бинарника — следующий слой',
      ),
      DonorMatrixEntry(
        donor: 'grammers',
        license: 'MIT OR Apache-2.0',
        featureKey: 'E2EE Telegram-мост: очередь, топики и крипто',
        files: 'lib/v2/telegram/telegram_bridge_service.dart, lib/v2/telegram/telegram_protocol.dart',
        status: DonorImplementationStatus.adapter,
        noteKey:
            'Реальный MTProto-транспорт — контракт NativeTelegramTransport',
      ),
      DonorMatrixEntry(
        donor: 'iroh',
        license: 'MIT OR Apache-2.0',
        featureKey: 'P2P-транспорт для Clipboard и KVM',
        files: 'lib/v2/pro/continuity_clipboard_service.dart, lib/v2/pro/kvm_service.dart',
        status: DonorImplementationStatus.adapter,
      ),
      DonorMatrixEntry(
        donor: 'whisper.cpp',
        license: 'MIT',
        featureKey: 'Локальный STT голосового агента',
        files: 'lib/v2/agent/voice_screen_agent.dart',
        status: DonorImplementationStatus.adapter,
      ),
      DonorMatrixEntry(
        donor: 'Windows Session 0 service',
        license: 'MIT OR Apache-2.0',
        featureKey: 'Автономное питание ПК и пробуждение по расписанию',
        files: 'lib/v2/power/power_management_service.dart, lib/v2/platform/windows_power_bridge.dart',
        status: DonorImplementationStatus.adapter,
      ),
      DonorMatrixEntry(
        donor: 'RustCrypto',
        license: 'Apache-2.0 OR MIT',
        featureKey: 'ChaCha20-Poly1305, HKDF и BLAKE3',
        files:
            'lib/v2/telegram/telegram_crypto.dart, lib/v2/telegram/blake3.dart',
        status: DonorImplementationStatus.implemented,
      ),
    ];
  }

  // -------------------------------------------------------------------------
  // Классификация ассетов
  // -------------------------------------------------------------------------

  _AssetClass _classifyAsset(MediaAsset asset) {
    final mime = asset.mimeType.trim().toLowerCase();
    final lowerPath = asset.relativePath.trim().toLowerCase();
    final metadata = _decodeMetadata(asset.metadataJson);
    if (mime.startsWith('video/')) {
      return _AssetClass.video;
    }
    if (mime.startsWith('audio/')) {
      return _AssetClass.audio;
    }
    final screenshot =
        metadata['screenshot'] == true ||
        metadata['screenshot'] == 'true' ||
        (metadata['category'] is String &&
            (metadata['category'] as String).trim().toLowerCase() ==
                'screenshot') ||
        _pathHasMarker(lowerPath, 'screenshot') ||
        _pathHasMarker(lowerPath, 'скриншот');
    if (mime.startsWith('image/')) {
      if (screenshot) {
        return _AssetClass.screenshot;
      }
      if (_looksLikeDocument(asset, lowerPath, metadata)) {
        return _AssetClass.document;
      }
      return _AssetClass.photo;
    }
    if (_looksLikeDocument(asset, lowerPath, metadata)) {
      return _AssetClass.document;
    }
    return _AssetClass.other;
  }

  bool _looksLikeDocument(
    MediaAsset asset,
    String lowerPath,
    Map<String, dynamic> metadata,
  ) {
    if (metadata['document'] == true) {
      return true;
    }
    final category = metadata['category'];
    if (category is String) {
      final normalized = category.trim().toLowerCase();
      if (const <String>{
        'document',
        'documents',
        'receipt',
        'check',
        'password',
        'recipe',
      }.contains(normalized)) {
        return true;
      }
    }
    final mime = asset.mimeType.trim().toLowerCase();
    if (mime.startsWith('text/') ||
        mime.startsWith('application/pdf') ||
        mime.startsWith('application/msword') ||
        mime.startsWith('application/vnd.') ||
        mime.startsWith('application/rtf')) {
      return true;
    }
    final dot = lowerPath.lastIndexOf('.');
    if (dot >= 0 && dot < lowerPath.length - 1) {
      final ext = lowerPath.substring(dot + 1);
      if (const <String>{
        'pdf',
        'doc',
        'docx',
        'xls',
        'xlsx',
        'ppt',
        'pptx',
        'txt',
        'rtf',
        'odt',
        'ods',
        'csv',
        'md',
      }.contains(ext)) {
        return true;
      }
    }
    return false;
  }

  bool _pathHasMarker(String lowerPath, String marker) {
    final normalized = lowerPath.replaceAll('\\', '/');
    final segments = normalized.split('/');
    for (final segment in segments) {
      if (segment.contains(marker)) {
        return true;
      }
    }
    return false;
  }

  static Map<String, dynamic> _decodeMetadata(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return Map<String, dynamic>.from(decoded);
      }
    } catch (_) {
      // Повреждённые метаданные не ломают классификацию.
    }
    return const <String, dynamic>{};
  }
}

enum _AssetClass { photo, video, screenshot, document, audio, other }

class _AlbumAccumulator {
  _AlbumAccumulator({
    required this.id,
    required this.kind,
    required this.title,
    required this.titleKey,
    this.period,
  });

  final String id;
  final SmartAlbumKind kind;
  final String title;
  final String titleKey;
  final String? period;

  int count = 0;
  int totalBytes = 0;
  int latestAtMs = 0;
  String? coverAssetId;
  String? coverPreviewPath;
  int coverAtMs = -1;
  bool coverHasPreview = false;

  void add(MediaAsset asset) {
    count++;
    totalBytes += math.max(0, asset.sizeBytes);
    if (asset.createdAtMs > latestAtMs) {
      latestAtMs = asset.createdAtMs;
    }
    final preview = (asset.previewPath ?? '').trim();
    final hasPreview = preview.isNotEmpty;
    final newer = asset.createdAtMs > coverAtMs;
    final betterPreview =
        asset.createdAtMs == coverAtMs && hasPreview && !coverHasPreview;
    if (coverAssetId == null || newer || betterPreview) {
      coverAssetId = asset.id;
      coverPreviewPath = hasPreview ? preview : null;
      coverAtMs = asset.createdAtMs;
      coverHasPreview = hasPreview;
    }
  }

  SmartAlbum build() {
    return SmartAlbum(
      id: id,
      kind: kind,
      title: title,
      titleKey: titleKey,
      period: period,
      count: count,
      totalBytes: totalBytes,
      coverAssetId: coverAssetId,
      coverPreviewPath: coverPreviewPath,
      latestAtMs: latestAtMs,
    );
  }
}
