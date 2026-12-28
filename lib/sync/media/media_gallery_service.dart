/// Единая медиа-галерея LAN Sync: фото/скриншоты/видео из индекса файлов и
/// голосовые/видео/изображения из LAN-чата.
///
/// Сервис не читает файлы целиком: для проверки существования используется
/// `stat`, для размеров изображений — ограниченное чтение заголовка
/// ([maxProbeBytes]), а производные метаданные кэшируются в
/// [MediaPreviewCache]. Отсутствующие файлы, небезопасные/повреждённые пути и
/// превышающие лимит файлы пропускаются со счётчиками в [MediaGalleryPage].
library;

import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;

import '../../core/database/app_database.dart';
import '../../core/utils/path_sanitizer.dart';
import 'media_preview_cache.dart';

/// Тип медиа-элемента.
enum MediaKind { image, video, voice }

extension MediaKindX on MediaKind {
  String get wireName => name;

  static MediaKind? tryParse(String value) {
    switch (value.trim().toLowerCase()) {
      case 'image':
      case 'photo':
      case 'photo_asset':
        return MediaKind.image;
      case 'video':
        return MediaKind.video;
      case 'voice':
      case 'audio':
        return MediaKind.voice;
      default:
        return null;
    }
  }
}

/// Фильтр по типу медиа в галерее.
enum MediaGalleryKindFilter { all, photos, videos, voice }

/// Фильтр по периоду (по дате изменения/отправки).
enum MediaGalleryPeriod { all, last7Days, last30Days, last90Days }

extension MediaGalleryPeriodX on MediaGalleryPeriod {
  int? get days {
    switch (this) {
      case MediaGalleryPeriod.all:
        return null;
      case MediaGalleryPeriod.last7Days:
        return 7;
      case MediaGalleryPeriod.last30Days:
        return 30;
      case MediaGalleryPeriod.last90Days:
        return 90;
    }
  }
}

/// Источник элементов галереи.
enum MediaGallerySourceFilter { all, indexed, chat }

/// Источник конкретного элемента.
enum MediaItemSource { indexed, chat }

extension MediaItemSourceX on MediaItemSource {
  String get wireName {
    switch (this) {
      case MediaItemSource.indexed:
        return 'index';
      case MediaItemSource.chat:
        return 'chat';
    }
  }
}

/// Параметры запроса ленты галереи.
class MediaGalleryFilter {
  const MediaGalleryFilter({
    this.kind = MediaGalleryKindFilter.all,
    this.period = MediaGalleryPeriod.all,
    this.source = MediaGallerySourceFilter.all,
    this.search = '',
    this.limit = 60,
    this.offset = 0,
  });

  final MediaGalleryKindFilter kind;
  final MediaGalleryPeriod period;
  final MediaGallerySourceFilter source;
  final String search;
  final int limit;
  final int offset;

  MediaGalleryFilter copyWith({
    MediaGalleryKindFilter? kind,
    MediaGalleryPeriod? period,
    MediaGallerySourceFilter? source,
    String? search,
    int? limit,
    int? offset,
  }) {
    return MediaGalleryFilter(
      kind: kind ?? this.kind,
      period: period ?? this.period,
      source: source ?? this.source,
      search: search ?? this.search,
      limit: limit ?? this.limit,
      offset: offset ?? this.offset,
    );
  }
}

/// Нормализованный элемент медиа-галереи.
class MediaItem {
  const MediaItem({
    required this.id,
    required this.kind,
    required this.path,
    required this.relativePath,
    required this.name,
    required this.size,
    required this.modifiedAt,
    required this.mime,
    required this.source,
    this.durationMs,
    this.width,
    this.height,
    this.chatMessageId = '',
    this.chatPeerId = '',
    this.chatSenderName = '',
    this.waveform = const <double>[],
    this.thumbnailPath,
    this.category = '',
  });

  final String id;
  final MediaKind kind;

  /// Абсолютный проверенный путь к локальному файлу.
  final String path;

  /// Относительный путь (для индекса) или имя вложения (для чата).
  final String relativePath;
  final String name;
  final int size;
  final DateTime modifiedAt;
  final String mime;

  /// Длительность видео/голосового в миллисекундах (если известна).
  final int? durationMs;

  /// Размеры изображения/видео в пикселях (если удалось определить).
  final int? width;
  final int? height;
  final MediaItemSource source;
  final String chatMessageId;
  final String chatPeerId;
  final String chatSenderName;

  /// Нормализованная волна голосового сообщения (0..1).
  final List<double> waveform;

  /// Путь к кэшированной миниатюре (если есть в кэше).
  final String? thumbnailPath;

  /// Категория индекса (`photos`/`screenshots`/`videos`) или `chat`.
  final String category;

  /// Ключ кэша метаданных для текущей версии файла.
  String get metadataCacheKey =>
      'media-meta|$id|$size|${modifiedAt.toUtc().millisecondsSinceEpoch}|v1';
}

/// Страница ленты медиа-галереи.
class MediaGalleryPage {
  const MediaGalleryPage({
    required this.items,
    required this.total,
    required this.offset,
    required this.limit,
    required this.hasMore,
    this.nextOffset,
    this.skippedMissing = 0,
    this.skippedUnsafe = 0,
    this.skippedOversized = 0,
    required this.scannedAt,
  });

  final List<MediaItem> items;

  /// Всего подходящих элементов (после фильтров, до пагинации).
  final int total;
  final int offset;
  final int limit;
  final bool hasMore;
  final int? nextOffset;
  final int skippedMissing;
  final int skippedUnsafe;
  final int skippedOversized;
  final DateTime scannedAt;
}

class _ProbeResult {
  const _ProbeResult({this.width, this.height, this.mime, this.durationMs});

  final int? width;
  final int? height;
  final String? mime;
  final int? durationMs;
}

/// Сервис формирования единой ленты фото/видео/голосовых.
class MediaGalleryService {
  MediaGalleryService({
    required AppDatabase db,
    MediaPreviewCache? cache,
    String? rootDirectory,
    DateTime Function()? clock,
    this.maxScanItems = 5000,
    this.maxFileSizeBytes = 4 * 1024 * 1024 * 1024,
    this.maxProbeBytes = 128 * 1024,
    this.maxLimit = 200,
    this.maxWaveformPoints = 64,
  }) : _db = db,
       cache = cache ?? MediaPreviewCache(),
       _rootDirectory = _normalizeRoot(rootDirectory),
       _clock = clock ?? DateTime.now;

  final AppDatabase _db;
  final MediaPreviewCache cache;
  final String? _rootDirectory;
  final DateTime Function() _clock;

  /// Максимум записей каждого источника, рассматриваемых за один запрос.
  final int maxScanItems;

  /// Максимальный размер файла, попадающего в ленту.
  final int maxFileSizeBytes;

  /// Максимум байт заголовка файла для определения размеров изображения.
  final int maxProbeBytes;

  /// Максимальный размер страницы.
  final int maxLimit;

  /// Максимум точек волны голосового сообщения.
  final int maxWaveformPoints;

  static const List<String> _indexMediaCategories = <String>[
    'photos',
    'screenshots',
    'videos',
  ];

  static const Set<String> _videoExtensions = <String>{
    '.mp4',
    '.m4v',
    '.mov',
    '.mkv',
    '.webm',
    '.avi',
    '.3gp',
    '.mpeg',
    '.mpg',
    '.ts',
  };

  static String? _normalizeRoot(String? value) {
    final trimmed = value?.trim() ?? '';
    if (trimmed.isEmpty) {
      return null;
    }
    return p.normalize(trimmed);
  }

  /// Загружает страницу ленты с фильтрами, поиском и пагинацией.
  Future<MediaGalleryPage> loadItems([
    MediaGalleryFilter filter = const MediaGalleryFilter(),
  ]) async {
    final limit = filter.limit < 1
        ? 1
        : (filter.limit > maxLimit ? maxLimit : filter.limit);
    final offset = filter.offset < 0 ? 0 : filter.offset;
    final search = filter.search.trim().toLowerCase();
    final now = _clock().toUtc();
    final periodDays = filter.period.days;
    final cutoff = periodDays == null
        ? null
        : now.subtract(Duration(days: periodDays));

    final candidates = <MediaItem>[];
    var skippedMissing = 0;
    var skippedUnsafe = 0;
    var skippedOversized = 0;

    bool matchesPeriod(DateTime value) {
      if (cutoff == null) {
        return true;
      }
      return !value.toUtc().isBefore(cutoff);
    }

    bool matchesSearch(Iterable<String> fields) {
      if (search.isEmpty) {
        return true;
      }
      for (final field in fields) {
        if (field.toLowerCase().contains(search)) {
          return true;
        }
      }
      return false;
    }

    // --- Индекс файлов (фото, скриншоты, видео) -------------------------------
    if (filter.source != MediaGallerySourceFilter.chat &&
        filter.kind != MediaGalleryKindFilter.voice) {
      final query = _db.select(_db.fileIndex)
        ..where(
          (t) =>
              t.category.isIn(_indexMediaCategories) &
              t.syncState.equals('deleted').not(),
        )
        ..orderBy(<OrderClauseGenerator<$FileIndexTable>>[
          (t) =>
              OrderingTerm(expression: t.modifiedAt, mode: OrderingMode.desc),
          (t) => OrderingTerm(expression: t.id, mode: OrderingMode.desc),
        ])
        ..limit(maxScanItems);
      final rows = await query.get();
      for (final row in rows) {
        final relativeSegments = _safeRelativeSegments(row.relativePath);
        if (relativeSegments == null) {
          skippedUnsafe++;
          continue;
        }
        final relativePath = relativeSegments.join('/');
        final name = relativeSegments.last;
        final kind = _classifyIndexKind(row.category, name);
        if (filter.kind == MediaGalleryKindFilter.photos &&
            kind != MediaKind.image) {
          continue;
        }
        if (filter.kind == MediaGalleryKindFilter.videos &&
            kind != MediaKind.video) {
          continue;
        }
        if (!matchesPeriod(row.modifiedAt)) {
          continue;
        }
        if (!matchesSearch(<String>[name, relativePath, row.category])) {
          continue;
        }
        final resolved = _resolveIndexPath(
          relativePath: relativeSegments,
          absolutePath: row.absolutePath,
        );
        if (resolved == null) {
          skippedUnsafe++;
          continue;
        }
        final stat = await _statFile(resolved);
        if (stat == null) {
          skippedMissing++;
          continue;
        }
        final size = stat.size > 0 ? stat.size : row.size;
        if (size > maxFileSizeBytes) {
          skippedOversized++;
          continue;
        }
        final base = MediaItem(
          id: 'index:${row.id}',
          kind: kind,
          path: resolved,
          relativePath: relativePath,
          name: name,
          size: size,
          modifiedAt: row.modifiedAt,
          mime: _mimeForPath(name),
          source: MediaItemSource.indexed,
          category: row.category,
        );
        final item = await _withProbe(base);
        candidates.add(item);
      }
    }

    // --- LAN-чат (голосовые, видео, изображения) -----------------------------
    if (filter.source != MediaGallerySourceFilter.indexed) {
      final chatQuery = _db.select(_db.chatMessages)
        ..where(
          (t) =>
              t.deletedAt.isNull() &
              (t.kind.isIn(<String>['voice', 'video', 'image']) |
                  t.mediaMime.like('image/%') |
                  t.mediaMime.like('video/%') |
                  t.mediaMime.like('audio/%')),
        )
        ..orderBy(<OrderClauseGenerator<$ChatMessagesTable>>[
          (t) => OrderingTerm(expression: t.sentAt, mode: OrderingMode.desc),
          (t) => OrderingTerm(expression: t.id, mode: OrderingMode.desc),
        ])
        ..limit(maxScanItems);
      final rows = await chatQuery.get();
      for (final row in rows) {
        final kind = _classifyChatKind(row.kind, row.mediaMime);
        if (kind == null) {
          continue;
        }
        if (filter.kind == MediaGalleryKindFilter.photos &&
            kind != MediaKind.image) {
          continue;
        }
        if (filter.kind == MediaGalleryKindFilter.videos &&
            kind != MediaKind.video) {
          continue;
        }
        if (filter.kind == MediaGalleryKindFilter.voice &&
            kind != MediaKind.voice) {
          continue;
        }
        if (!matchesPeriod(row.sentAt)) {
          continue;
        }
        final rawPath = row.attachmentPath.trim();
        final fallbackName = row.attachmentName.trim().isNotEmpty
            ? row.attachmentName.trim()
            : (rawPath.isEmpty
                  ? ''
                  : p.basename(rawPath.replaceAll('\\', '/')));
        if (!matchesSearch(<String>[
          fallbackName,
          rawPath,
          row.peerId,
          row.senderName,
        ])) {
          continue;
        }
        if (rawPath.isEmpty) {
          skippedMissing++;
          continue;
        }
        final resolved = _safeAbsolutePath(rawPath);
        if (resolved == null) {
          skippedUnsafe++;
          continue;
        }
        final stat = await _statFile(resolved);
        if (stat == null) {
          skippedMissing++;
          continue;
        }
        final size = stat.size > 0 ? stat.size : row.attachmentSize;
        if (size > maxFileSizeBytes) {
          skippedOversized++;
          continue;
        }
        final name = fallbackName.isEmpty ? p.basename(resolved) : fallbackName;
        final mime = row.mediaMime.trim().isNotEmpty
            ? row.mediaMime.trim()
            : _mimeForPath(name);
        final base = MediaItem(
          id: 'chat:${row.id}',
          kind: kind,
          path: resolved,
          relativePath: name,
          name: name,
          size: size,
          modifiedAt: row.sentAt,
          mime: mime,
          source: MediaItemSource.chat,
          durationMs: row.voiceDurationMs > 0 ? row.voiceDurationMs : null,
          chatMessageId: row.id,
          chatPeerId: row.peerId,
          chatSenderName: row.senderName,
          waveform: kind == MediaKind.voice
              ? _parseWaveform(row.waveformJson)
              : const <double>[],
          category: 'chat',
        );
        final item = await _withProbe(base);
        candidates.add(item);
      }
    }

    candidates.sort((a, b) {
      final byTime = b.modifiedAt.compareTo(a.modifiedAt);
      if (byTime != 0) {
        return byTime;
      }
      return b.id.compareTo(a.id);
    });

    final total = candidates.length;
    final start = offset >= total ? total : offset;
    final end = start + limit > total ? total : start + limit;
    final pageItems = start == end
        ? const <MediaItem>[]
        : candidates.sublist(start, end);
    final hasMore = end < total;
    final page = MediaGalleryPage(
      items: pageItems,
      total: total,
      offset: offset,
      limit: limit,
      hasMore: hasMore,
      nextOffset: hasMore ? end : null,
      skippedMissing: skippedMissing,
      skippedUnsafe: skippedUnsafe,
      skippedOversized: skippedOversized,
      scannedAt: now,
    );
    await _recordSummary(page);
    return page;
  }

  Future<void> _recordSummary(MediaGalleryPage page) async {
    try {
      final stats = await cache.stats();
      await _db.setKv(
        KvKeys.mediaGalleryCache,
        jsonEncode(<String, dynamic>{
          'version': 1,
          'updatedAtMs': page.scannedAt.millisecondsSinceEpoch,
          'total': page.total,
          'skippedMissing': page.skippedMissing,
          'skippedUnsafe': page.skippedUnsafe,
          'skippedOversized': page.skippedOversized,
          'cacheEntries': stats.entries,
          'cacheBytes': stats.totalBytes,
          'cacheMaxBytes': stats.maxBytes,
        }),
      );
    } catch (_) {
      // Сводка кэша не должна ломать загрузку галереи.
    }
  }

  Future<MediaItem> _withProbe(MediaItem item) async {
    if (item.kind == MediaKind.voice) {
      return item;
    }
    if (item.kind == MediaKind.image) {
      final probe = await _probeCached(item);
      if (probe == null) {
        return item;
      }
      return MediaItem(
        id: item.id,
        kind: item.kind,
        path: item.path,
        relativePath: item.relativePath,
        name: item.name,
        size: item.size,
        modifiedAt: item.modifiedAt,
        mime: probe.mime ?? item.mime,
        durationMs: probe.durationMs ?? item.durationMs,
        width: probe.width ?? item.width,
        height: probe.height ?? item.height,
        source: item.source,
        chatMessageId: item.chatMessageId,
        chatPeerId: item.chatPeerId,
        chatSenderName: item.chatSenderName,
        waveform: item.waveform,
        thumbnailPath: item.thumbnailPath,
        category: item.category,
      );
    }
    return item;
  }

  Future<_ProbeResult?> _probeCached(MediaItem item) async {
    final key = item.metadataCacheKey;
    try {
      final cached = await cache.readMetadata(key);
      if (cached != null) {
        final width = _readInt(cached['width']);
        final height = _readInt(cached['height']);
        final mime = cached['mime'] is String ? cached['mime'] as String : null;
        final duration = _readInt(cached['durationMs']);
        if (width != null || height != null || mime != null) {
          return _ProbeResult(
            width: width,
            height: height,
            mime: mime,
            durationMs: duration,
          );
        }
      }
    } catch (_) {
      // Ошибка кэша не должна мешать чтению заголовка файла.
    }
    final probe = await _probeFile(item);
    if (probe != null) {
      try {
        await cache.writeMetadata(key, <String, dynamic>{
          if (probe.width != null) 'width': probe.width,
          if (probe.height != null) 'height': probe.height,
          if (probe.mime != null) 'mime': probe.mime,
          if (probe.durationMs != null) 'durationMs': probe.durationMs,
        });
      } catch (_) {
        // Игнорируем ошибки записи в кэш.
      }
    }
    return probe;
  }

  Future<_ProbeResult?> _probeFile(MediaItem item) async {
    if (item.kind != MediaKind.image) {
      return null;
    }
    RandomAccessFile? handle;
    try {
      handle = await File(item.path).open();
      final length = await handle.length();
      final toRead = length > maxProbeBytes ? maxProbeBytes : length;
      if (toRead <= 0) {
        return null;
      }
      final bytes = Uint8List.fromList(await handle.read(toRead));
      final dims = _parseImageDimensions(bytes);
      if (dims == null) {
        return null;
      }
      return _ProbeResult(width: dims.$1, height: dims.$2, mime: item.mime);
    } catch (_) {
      return null;
    } finally {
      try {
        await handle?.close();
      } catch (_) {
        // Игнорируем ошибку закрытия.
      }
    }
  }

  Future<FileStat?> _statFile(String path) async {
    try {
      final stat = await File(path).stat();
      if (stat.type != FileSystemEntityType.file) {
        return null;
      }
      return stat;
    } catch (_) {
      return null;
    }
  }

  List<String>? _safeRelativeSegments(String raw) {
    final normalized = raw.trim().replaceAll('\\', '/');
    if (normalized.isEmpty || normalized.length > 1024) {
      return null;
    }
    if (!PathSanitizer.isSafeRelativePath(normalized)) {
      return null;
    }
    if (normalized.startsWith('/') ||
        RegExp(r'^[A-Za-z]:').hasMatch(normalized)) {
      return null;
    }
    final segments = <String>[];
    for (final segment in normalized.split('/')) {
      if (segment.isEmpty || segment == '.' || segment == '..') {
        return null;
      }
      segments.add(segment);
    }
    if (segments.isEmpty) {
      return null;
    }
    return segments;
  }

  String? _safeAbsolutePath(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    // Проверяем сегменты «..» до normalize(), иначе они схлопнутся.
    for (final segment in trimmed.split(RegExp(r'[\\/]'))) {
      if (segment == '..') {
        return null;
      }
    }
    final normalized = p.normalize(trimmed);
    if (normalized.isEmpty || !p.isAbsolute(normalized)) {
      return null;
    }
    return normalized;
  }

  String? _resolveIndexPath({
    required List<String> relativePath,
    required String absolutePath,
  }) {
    final root = _rootDirectory;
    if (root != null) {
      final candidate = p.normalize(p.joinAll(<String>[root, ...relativePath]));
      if (!_isWithinRoot(root, candidate)) {
        return null;
      }
      if (absolutePath.trim().isNotEmpty) {
        final absolute = _safeAbsolutePath(absolutePath);
        if (absolute == null || !_isWithinRoot(root, absolute)) {
          return null;
        }
      }
      return candidate;
    }
    final absolute = _safeAbsolutePath(absolutePath);
    if (absolute != null) {
      return absolute;
    }
    // Без корня и без абсолютного пути не рискуем читать относительный путь.
    return null;
  }

  bool _isWithinRoot(String root, String candidate) {
    var normalizedRoot = p.normalize(root);
    var normalizedCandidate = p.normalize(candidate);
    if (Platform.isWindows) {
      normalizedRoot = normalizedRoot.toLowerCase();
      normalizedCandidate = normalizedCandidate.toLowerCase();
    }
    if (normalizedCandidate == normalizedRoot) {
      return true;
    }
    final prefix = normalizedRoot.endsWith(p.separator)
        ? normalizedRoot
        : '$normalizedRoot${p.separator}';
    return normalizedCandidate.startsWith(prefix);
  }

  MediaKind _classifyIndexKind(String category, String name) {
    final ext = p.posix.extension(name.toLowerCase());
    if (category == 'videos' || _videoExtensions.contains(ext)) {
      return MediaKind.video;
    }
    return MediaKind.image;
  }

  MediaKind? _classifyChatKind(String rawKind, String mime) {
    final kind = rawKind.trim().toLowerCase();
    if (kind == 'voice') {
      return MediaKind.voice;
    }
    if (kind == 'video') {
      return MediaKind.video;
    }
    if (kind == 'image') {
      return MediaKind.image;
    }
    final normalizedMime = mime.trim().toLowerCase();
    if (normalizedMime.startsWith('image/')) {
      return MediaKind.image;
    }
    if (normalizedMime.startsWith('video/')) {
      return MediaKind.video;
    }
    if (normalizedMime.startsWith('audio/')) {
      return MediaKind.voice;
    }
    return null;
  }

  List<double> _parseWaveform(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return const <double>[];
    }
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is! List) {
        return const <double>[];
      }
      final values = <double>[];
      for (final entry in decoded) {
        if (values.length >= maxWaveformPoints) {
          break;
        }
        double? value;
        if (entry is num) {
          value = entry.toDouble();
        } else if (entry is String) {
          value = double.tryParse(entry);
        }
        if (value == null || value.isNaN || value.isInfinite) {
          continue;
        }
        values.add(value.clamp(0.0, 1.0).toDouble());
      }
      return values;
    } catch (_) {
      return const <double>[];
    }
  }

  static int? _readInt(Object? value) {
    if (value is int) {
      return value;
    }
    if (value is num) {
      return value.toInt();
    }
    if (value is String) {
      return int.tryParse(value);
    }
    return null;
  }

  static String _mimeForPath(String name) {
    final ext = p.posix.extension(name.toLowerCase());
    switch (ext) {
      case '.jpg':
      case '.jpeg':
      case '.jpe':
        return 'image/jpeg';
      case '.png':
        return 'image/png';
      case '.gif':
        return 'image/gif';
      case '.webp':
        return 'image/webp';
      case '.bmp':
        return 'image/bmp';
      case '.heic':
        return 'image/heic';
      case '.heif':
        return 'image/heif';
      case '.tif':
      case '.tiff':
        return 'image/tiff';
      case '.dng':
        return 'image/x-adobe-dng';
      case '.raw':
        return 'image/x-raw';
      case '.mp4':
      case '.m4v':
        return 'video/mp4';
      case '.mov':
        return 'video/quicktime';
      case '.mkv':
        return 'video/x-matroska';
      case '.webm':
        return 'video/webm';
      case '.avi':
        return 'video/x-msvideo';
      case '.3gp':
        return 'video/3gpp';
      case '.mpeg':
      case '.mpg':
        return 'video/mpeg';
      case '.ts':
        return 'video/mp2t';
      case '.mp3':
        return 'audio/mpeg';
      case '.m4a':
        return 'audio/mp4';
      case '.aac':
        return 'audio/aac';
      case '.wav':
        return 'audio/wav';
      case '.ogg':
        return 'audio/ogg';
      case '.opus':
        return 'audio/opus';
      case '.flac':
        return 'audio/flac';
      case '.amr':
        return 'audio/amr';
      case '.3ga':
        return 'audio/3gpp';
      default:
        return 'application/octet-stream';
    }
  }

  /// Определяет ширину/высоту изображения по первым байтам заголовка.
  static (int, int)? _parseImageDimensions(Uint8List bytes) {
    if (bytes.length >= 24 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      final width = _u32be(bytes, 16);
      final height = _u32be(bytes, 20);
      if (width > 0 && height > 0) {
        return (width, height);
      }
      return null;
    }
    if (bytes.length >= 10 &&
        bytes[0] == 0x47 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46) {
      final width = bytes[6] | (bytes[7] << 8);
      final height = bytes[8] | (bytes[9] << 8);
      if (width > 0 && height > 0) {
        return (width, height);
      }
      return null;
    }
    if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xD8) {
      var pos = 2;
      while (pos + 4 <= bytes.length) {
        if (bytes[pos] != 0xFF) {
          pos++;
          continue;
        }
        while (pos < bytes.length && bytes[pos] == 0xFF) {
          pos++;
        }
        if (pos >= bytes.length) {
          break;
        }
        final marker = bytes[pos++];
        if (marker == 0xD8 ||
            marker == 0x01 ||
            (marker >= 0xD0 && marker <= 0xD9)) {
          continue;
        }
        if (pos + 2 > bytes.length) {
          break;
        }
        final length = (bytes[pos] << 8) | bytes[pos + 1];
        if (length < 2) {
          break;
        }
        final isSof =
            marker == 0xC0 ||
            marker == 0xC1 ||
            marker == 0xC2 ||
            marker == 0xC3 ||
            marker == 0xC5 ||
            marker == 0xC6 ||
            marker == 0xC7 ||
            marker == 0xC9 ||
            marker == 0xCA ||
            marker == 0xCB ||
            marker == 0xCD ||
            marker == 0xCE ||
            marker == 0xCF;
        if (isSof) {
          if (pos + 7 <= bytes.length && pos + length <= bytes.length) {
            final height = (bytes[pos + 3] << 8) | bytes[pos + 4];
            final width = (bytes[pos + 5] << 8) | bytes[pos + 6];
            if (width > 0 && height > 0) {
              return (width, height);
            }
          }
          return null;
        }
        if (marker == 0xDA || marker == 0xD9) {
          break;
        }
        pos += length;
      }
      return null;
    }
    if (bytes.length >= 30 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      final fourcc = String.fromCharCodes(bytes, 12, 16);
      if (fourcc == 'VP8X' && bytes.length >= 30) {
        final width = 1 + bytes[24] + (bytes[25] << 8) + (bytes[26] << 16);
        final height = 1 + bytes[27] + (bytes[28] << 8) + (bytes[29] << 16);
        if (width > 0 && height > 0) {
          return (width, height);
        }
      }
    }
    if (bytes.length >= 26 && bytes[0] == 0x42 && bytes[1] == 0x4D) {
      final width =
          bytes[18] | (bytes[19] << 8) | (bytes[20] << 16) | (bytes[21] << 24);
      final rawHeight =
          bytes[22] | (bytes[23] << 8) | (bytes[24] << 16) | (bytes[25] << 24);
      final height = rawHeight < 0 ? -rawHeight : rawHeight;
      if (width > 0 && height > 0) {
        return (width, height);
      }
    }
    return null;
  }

  static int _u32be(Uint8List bytes, int offset) {
    return ((bytes[offset] << 24) |
            (bytes[offset + 1] << 16) |
            (bytes[offset + 2] << 8) |
            bytes[offset + 3]) &
        0xFFFFFFFF;
  }
}
