/// Android Background Collector медиатеки LAN Sync v2.0.
///
/// Контракт платформенного канала `lan_sync/media_v2` (инъектируемый
/// [MediaPlatformBridge]) покрывает:
/// * запрос/проверку прав `READ_MEDIA_IMAGES`, `READ_MEDIA_VIDEO`,
///   `READ_MEDIA_VISUAL_USER_SELECTED` и состояние частичного доступа;
/// * чтение `MediaStore.Images`/`MediaStore.Video` с инкрементальным курсором
///   по `(dateModified, id)`;
/// * ContentObserver-триггер через EventChannel;
/// * расписание WorkManager (период ≥ 15 минут, backoff, зарядка, unmetered
///   Wi-Fi);
/// * сегрегацию Screenshots/Documents (SnapVault/DocRadar) по пути/MIME/EXIF;
/// * дедупликацию по BLAKE3 (хеш передаётся мостом либо считается по байтам
///   встроенной реализацией BLAKE3) и лимиты батчей.
///
/// Без разрешений коллектор не падает: курсор не сдвигается, отчёт помечается
/// `waitingForPermission`, а очередь остаётся в MediaStore до следующего
/// запуска/запроса прав (graceful degradation).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart';

import '../../core/database/app_database.dart';
import '../../core/utils/path_sanitizer.dart';
import 'offline_media_repository.dart';

/// Имена Android-разрешений для доступа к медиа.
class MediaPermissionNames {
  MediaPermissionNames._();

  static const String readMediaImages = 'android.permission.READ_MEDIA_IMAGES';
  static const String readMediaVideo = 'android.permission.READ_MEDIA_VIDEO';
  static const String readMediaVisualUserSelected =
      'android.permission.READ_MEDIA_VISUAL_USER_SELECTED';

  static const List<String> all = <String>[
    readMediaImages,
    readMediaVideo,
    readMediaVisualUserSelected,
  ];
}

/// Состояние доступа к медиа по разрешениям.
enum MediaPermissionState { granted, partial, denied }

/// Снимок разрешений MediaStore.
class MediaPermissions {
  const MediaPermissions({
    required this.readImages,
    required this.readVideo,
    required this.readVisualUserSelected,
  });

  const MediaPermissions.none()
    : readImages = false,
      readVideo = false,
      readVisualUserSelected = false;

  final bool readImages;
  final bool readVideo;
  final bool readVisualUserSelected;

  /// Полный доступ, частичный (Android 14+ selected photos) или отказ.
  MediaPermissionState get state {
    if (readImages && readVideo) {
      return MediaPermissionState.granted;
    }
    if (readVisualUserSelected) {
      return MediaPermissionState.partial;
    }
    if (readImages || readVideo) {
      return MediaPermissionState.partial;
    }
    return MediaPermissionState.denied;
  }

  bool get isPartial => state == MediaPermissionState.partial;

  bool get hasAnyAccess => readImages || readVideo || readVisualUserSelected;

  bool get canAccessImages => readImages || readVisualUserSelected;

  bool get canAccessVideo => readVideo || readVisualUserSelected;

  bool canAccess(MediaStoreCollection collection) {
    switch (collection) {
      case MediaStoreCollection.images:
        return canAccessImages;
      case MediaStoreCollection.video:
        return canAccessVideo;
    }
  }

  Map<String, dynamic> toMap() => <String, dynamic>{
    'images': readImages,
    'video': readVideo,
    'visualUserSelected': readVisualUserSelected,
  };

  factory MediaPermissions.fromMap(Object? raw) {
    if (raw is! Map) {
      return const MediaPermissions.none();
    }
    bool read(String key) => raw[key] == true;
    return MediaPermissions(
      readImages: read('images') || read('readImages'),
      readVideo: read('video') || read('readVideo'),
      readVisualUserSelected:
          read('visualUserSelected') || read('readVisualUserSelected'),
    );
  }
}

/// Коллекция MediaStore.
enum MediaStoreCollection { images, video }

extension MediaStoreCollectionX on MediaStoreCollection {
  String get wireName {
    switch (this) {
      case MediaStoreCollection.images:
        return 'images';
      case MediaStoreCollection.video:
        return 'video';
    }
  }

  String get contentUri {
    switch (this) {
      case MediaStoreCollection.images:
        return 'content://media/external/images/media';
      case MediaStoreCollection.video:
        return 'content://media/external/video/media';
    }
  }

  static MediaStoreCollection? tryParse(String? value) {
    switch (value?.trim().toLowerCase()) {
      case 'images':
      case 'image':
        return MediaStoreCollection.images;
      case 'video':
      case 'videos':
        return MediaStoreCollection.video;
      default:
        return null;
    }
  }
}

/// Элемент MediaStore, полученный через платформенный мост.
class MediaStoreItem {
  const MediaStoreItem({
    required this.id,
    required this.collection,
    required this.uri,
    required this.displayName,
    required this.relativePath,
    required this.mimeType,
    required this.sizeBytes,
    required this.dateModifiedMs,
    required this.dateAddedMs,
    this.width,
    this.height,
    this.blake3,
    this.exifDocumentHint = false,
    this.isScreenshotHint = false,
  });

  final String id;
  final MediaStoreCollection collection;
  final String uri;
  final String displayName;
  final String relativePath;
  final String mimeType;
  final int sizeBytes;
  final int dateModifiedMs;
  final int dateAddedMs;
  final int? width;
  final int? height;

  /// BLAKE3 (64 hex), если мост/нативная часть уже посчитала хеш.
  final String? blake3;

  /// Подсказка из EXIF (DocumentName/UserComment) для DocRadar.
  final bool exifDocumentHint;

  /// Подсказка Screenshot (например, IS_PENDING/RELATIVE_PATH).
  final bool isScreenshotHint;

  /// Разбирает Map из канала; возвращает `null` при повреждённой записи.
  static MediaStoreItem? fromMap(Map<Object?, Object?> map) {
    final id = map['id'];
    final uri = map['uri'];
    if (id == null || uri is! String || uri.trim().isEmpty) {
      return null;
    }
    final collection =
        MediaStoreCollectionX.tryParse('${map['collection']}') ??
        MediaStoreCollection.images;
    int intValue(Object? value, {int fallback = 0}) {
      if (value is int) {
        return value;
      }
      if (value is num) {
        return value.toInt();
      }
      if (value is String) {
        return int.tryParse(value) ?? fallback;
      }
      return fallback;
    }

    final blake = map['blake3'];
    final width = map['width'];
    final height = map['height'];
    return MediaStoreItem(
      id: '$id',
      collection: collection,
      uri: uri.trim(),
      displayName: '${map['displayName'] ?? ''}'.trim(),
      relativePath: '${map['relativePath'] ?? ''}'.trim(),
      mimeType: '${map['mimeType'] ?? ''}'.trim(),
      sizeBytes: intValue(map['sizeBytes']),
      dateModifiedMs: intValue(map['dateModifiedMs']),
      dateAddedMs: intValue(map['dateAddedMs']),
      width: width == null ? null : intValue(width),
      height: height == null ? null : intValue(height),
      blake3: blake is String && blake.trim().isNotEmpty ? blake.trim() : null,
      exifDocumentHint: map['exifDocumentHint'] == true,
      isScreenshotHint: map['isScreenshotHint'] == true,
    );
  }
}

/// Событие ContentObserver (изменение MediaStore).
class MediaChangeEvent {
  const MediaChangeEvent({this.collection, this.timestampMs = 0});

  final MediaStoreCollection? collection;
  final int timestampMs;
}

/// Расписание периодической фоновой синхронизации WorkManager.
class WorkSchedule {
  const WorkSchedule({
    required this.uniqueName,
    required this.intervalMinutes,
    required this.backoffMinutes,
    required this.requiresCharging,
    required this.requiresUnmetered,
    this.backoffPolicy = 'exponential',
  });

  static const String defaultUniqueName = 'lan_sync_media_v2_collector';
  static const int minIntervalMinutes = 15;
  static const int minBackoffMinutes = 10;
  static const int maxIntervalMinutes = 7 * 24 * 60;

  final String uniqueName;
  final int intervalMinutes;
  final int backoffMinutes;
  final bool requiresCharging;
  final bool requiresUnmetered;
  final String backoffPolicy;

  /// Создаёт и валидирует расписание WorkManager.
  factory WorkSchedule.periodic({
    String uniqueName = defaultUniqueName,
    int intervalMinutes = 30,
    int backoffMinutes = 10,
    bool requiresCharging = true,
    bool requiresUnmetered = true,
    String backoffPolicy = 'exponential',
  }) {
    final name = uniqueName.trim();
    if (name.isEmpty || name.length > 128) {
      throw ArgumentError.value(
        uniqueName,
        'uniqueName',
        'Имя задачи WorkManager должно быть 1..128 символов',
      );
    }
    if (intervalMinutes < minIntervalMinutes ||
        intervalMinutes > maxIntervalMinutes) {
      throw ArgumentError.value(
        intervalMinutes,
        'intervalMinutes',
        'Периодическая задача WorkManager: $minIntervalMinutes..$maxIntervalMinutes минут',
      );
    }
    if (backoffMinutes < minBackoffMinutes) {
      throw ArgumentError.value(
        backoffMinutes,
        'backoffMinutes',
        'Backoff WorkManager должен быть >= $minBackoffMinutes минут',
      );
    }
    if (backoffPolicy != 'exponential' && backoffPolicy != 'linear') {
      throw ArgumentError.value(
        backoffPolicy,
        'backoffPolicy',
        'Допустимы exponential или linear',
      );
    }
    return WorkSchedule(
      uniqueName: name,
      intervalMinutes: intervalMinutes,
      backoffMinutes: backoffMinutes,
      requiresCharging: requiresCharging,
      requiresUnmetered: requiresUnmetered,
      backoffPolicy: backoffPolicy,
    );
  }

  Map<String, dynamic> toMap() => <String, dynamic>{
    'uniqueName': uniqueName,
    'intervalMinutes': intervalMinutes,
    'backoffMinutes': backoffMinutes,
    'backoffPolicy': backoffPolicy,
    'requiresCharging': requiresCharging,
    'requiresUnmetered': requiresUnmetered,
  };
}

/// Контракт платформенного моста `lan_sync/media_v2`.
abstract class MediaPlatformBridge {
  /// Текущие разрешения без запроса диалога.
  Future<MediaPermissions> checkPermissions();

  /// Запрос разрешений (Android 13+/14+); возвращает фактическое состояние.
  Future<MediaPermissions> requestPermissions({
    bool images = true,
    bool video = true,
  });

  /// Страница MediaStore по курсору `(dateModifiedMs, id)`.
  Future<List<MediaStoreItem>> queryMedia({
    required MediaStoreCollection collection,
    int? modifiedAfterMs,
    String? afterId,
    int limit = 200,
  });

  /// Читает байты элемента (для расчёта BLAKE3, если мост не передал хеш).
  Future<Uint8List> readMediaBytes(String uri, {required int maxBytes});

  /// Поток изменений ContentObserver.
  Stream<MediaChangeEvent> watchMediaChanges();

  /// Регистрирует периодическую задачу WorkManager.
  Future<void> schedulePeriodicWork(WorkSchedule schedule);

  /// Отменяет периодическую задачу WorkManager.
  Future<void> cancelPeriodicWork(String uniqueName);
}

/// Реализация [MediaPlatformBridge] поверх MethodChannel/EventChannel.
class MediaPlatformChannelBridge implements MediaPlatformBridge {
  MediaPlatformChannelBridge({
    MethodChannel? methodChannel,
    EventChannel? eventChannel,
  }) : _methodChannel =
           methodChannel ??
           const MethodChannel(MediaPlatformChannelBridge.channelName),
       _eventChannel =
           eventChannel ??
           const EventChannel(MediaPlatformChannelBridge.eventsChannelName);

  static const String channelName = 'lan_sync/media_v2';
  static const String eventsChannelName = 'lan_sync/media_v2/events';

  final MethodChannel _methodChannel;
  final EventChannel _eventChannel;

  @override
  Future<MediaPermissions> checkPermissions() async {
    final raw = await _methodChannel.invokeMethod<Object?>(
      'checkMediaPermissions',
    );
    return MediaPermissions.fromMap(raw);
  }

  @override
  Future<MediaPermissions> requestPermissions({
    bool images = true,
    bool video = true,
  }) async {
    final raw = await _methodChannel.invokeMethod<Object?>(
      'requestMediaPermissions',
      <String, dynamic>{'images': images, 'video': video},
    );
    return MediaPermissions.fromMap(raw);
  }

  @override
  Future<List<MediaStoreItem>> queryMedia({
    required MediaStoreCollection collection,
    int? modifiedAfterMs,
    String? afterId,
    int limit = 200,
  }) async {
    final raw = await _methodChannel.invokeMethod<Object?>(
      'queryMedia',
      <String, dynamic>{
        'collection': collection.wireName,
        'modifiedAfterMs': modifiedAfterMs,
        'afterId': afterId,
        'limit': limit,
      },
    );
    if (raw is! List) {
      return const <MediaStoreItem>[];
    }
    final items = <MediaStoreItem>[];
    for (final entry in raw) {
      if (entry is Map) {
        final item = MediaStoreItem.fromMap(entry);
        if (item != null) {
          items.add(item);
        }
      }
    }
    return items;
  }

  @override
  Future<Uint8List> readMediaBytes(String uri, {required int maxBytes}) async {
    final raw = await _methodChannel.invokeMethod<Object?>(
      'readMediaBytes',
      <String, dynamic>{'uri': uri, 'maxBytes': maxBytes},
    );
    if (raw is Uint8List) {
      return raw;
    }
    if (raw is List<int>) {
      return Uint8List.fromList(raw);
    }
    throw StateError('Платформенный мост вернул некорректные байты для $uri');
  }

  @override
  Stream<MediaChangeEvent> watchMediaChanges() {
    return _eventChannel.receiveBroadcastStream().map((event) {
      if (event is Map) {
        final collection = MediaStoreCollectionX.tryParse(
          '${event['collection']}',
        );
        final timestamp = event['timestampMs'];
        return MediaChangeEvent(
          collection: collection,
          timestampMs: timestamp is num ? timestamp.toInt() : 0,
        );
      }
      return const MediaChangeEvent();
    });
  }

  @override
  Future<void> schedulePeriodicWork(WorkSchedule schedule) async {
    await _methodChannel.invokeMethod<void>(
      'schedulePeriodicWork',
      schedule.toMap(),
    );
  }

  @override
  Future<void> cancelPeriodicWork(String uniqueName) async {
    await _methodChannel.invokeMethod<void>(
      'cancelPeriodicWork',
      <String, dynamic>{'uniqueName': uniqueName},
    );
  }
}

/// Сегмент медиатеки для SnapVault/DocRadar.
enum CollectedMediaBucket { photo, video, screenshot, document }

extension CollectedMediaBucketX on CollectedMediaBucket {
  /// Целевой модуль-потребитель.
  String get targetModule {
    switch (this) {
      case CollectedMediaBucket.photo:
      case CollectedMediaBucket.video:
        return 'gallery';
      case CollectedMediaBucket.screenshot:
        return 'snap_vault';
      case CollectedMediaBucket.document:
        return 'doc_radar';
    }
  }
}

/// Классификатор Screenshots/документов по пути, MIME и EXIF-подсказке.
class MediaClassifier {
  MediaClassifier._();

  static const Set<String> _documentExtensions = <String>{
    '.pdf',
    '.doc',
    '.docx',
    '.xls',
    '.xlsx',
    '.ppt',
    '.pptx',
    '.txt',
    '.rtf',
    '.md',
    '.csv',
    '.odt',
    '.ods',
  };

  static const Set<String> _screenshotMarkers = <String>{
    'screenshot',
    'screenshots',
    'screen_shot',
    'screen-shot',
  };

  static const Set<String> _documentFolders = <String>{
    'document',
    'documents',
    'download',
    'downloads',
  };

  static CollectedMediaBucket classify(MediaStoreItem item) {
    final mime = item.mimeType.trim().toLowerCase();
    final combinedPath = '${item.relativePath}/${item.displayName}'
        .replaceAll('\\', '/')
        .toLowerCase();
    final segments = combinedPath
        .split('/')
        .where((segment) => segment.trim().isNotEmpty)
        .toList();
    final fileName = segments.isEmpty ? '' : segments.last;
    final dot = fileName.lastIndexOf('.');
    final extension = dot >= 0 ? fileName.substring(dot) : '';
    final imageMime = mime.startsWith('image/');
    final videoMime = mime.startsWith('video/');
    if (!imageMime && !videoMime) {
      return CollectedMediaBucket.document;
    }
    if (item.exifDocumentHint || _documentExtensions.contains(extension)) {
      return CollectedMediaBucket.document;
    }
    final isScreenshot =
        item.isScreenshotHint ||
        segments.any((segment) => _screenshotMarkers.contains(segment)) ||
        _screenshotMarkers.any(fileName.startsWith);
    if (isScreenshot) {
      return CollectedMediaBucket.screenshot;
    }
    final folderSegments = segments.length > 1
        ? segments.sublist(0, segments.length - 1)
        : const <String>[];
    if (folderSegments.any(_documentFolders.contains)) {
      return CollectedMediaBucket.document;
    }
    if (videoMime ||
        (!imageMime && item.collection == MediaStoreCollection.video)) {
      return CollectedMediaBucket.video;
    }
    return CollectedMediaBucket.photo;
  }
}

/// Параметры запуска коллектора.
class MediaCollectorConfig {
  const MediaCollectorConfig({
    this.batchSize = 100,
    this.maxItemsPerRun = 1000,
    this.maxHashBytes = 32 * 1024 * 1024,
    this.watchDebounce = const Duration(milliseconds: 500),
  });

  /// Размер страницы запроса MediaStore (1..500).
  final int batchSize;

  /// Максимум элементов, обрабатываемых за один запуск.
  final int maxItemsPerRun;

  /// Максимальный размер файла для расчёта BLAKE3 по байтам.
  final int maxHashBytes;

  /// Debounce событий ContentObserver.
  final Duration watchDebounce;

  void validate() {
    if (batchSize < 1 || batchSize > 500) {
      throw ArgumentError.value(batchSize, 'batchSize', 'batchSize: 1..500');
    }
    if (maxItemsPerRun < 1) {
      throw ArgumentError.value(
        maxItemsPerRun,
        'maxItemsPerRun',
        'maxItemsPerRun должен быть >= 1',
      );
    }
    if (maxHashBytes <= 0) {
      throw ArgumentError.value(
        maxHashBytes,
        'maxHashBytes',
        'Должен быть > 0',
      );
    }
    if (watchDebounce < Duration.zero) {
      throw ArgumentError.value(
        watchDebounce,
        'watchDebounce',
        'Не может быть < 0',
      );
    }
  }
}

/// Статус запуска коллектора.
enum CollectionRunStatus {
  completed,
  completedPartial,
  permissionDenied,
  failed,
}

/// Отчёт обработки одной коллекции MediaStore.
class CollectionRunReport {
  const CollectionRunReport({
    required this.collection,
    required this.status,
    required this.permissions,
    required this.itemsScanned,
    required this.imported,
    required this.duplicatesSkipped,
    required this.errors,
    required this.batches,
    this.lastModifiedAtMs,
    this.lastId,
    this.waitingForPermission = false,
  });

  final MediaStoreCollection collection;
  final CollectionRunStatus status;
  final MediaPermissions permissions;
  final int itemsScanned;
  final int imported;
  final int duplicatesSkipped;
  final List<String> errors;
  final int batches;
  final int? lastModifiedAtMs;
  final String? lastId;
  final bool waitingForPermission;

  bool get partialAccess =>
      status == CollectionRunStatus.completedPartial || permissions.isPartial;

  int get errorCount => errors.length;
}

/// Сводный отчёт по всем коллекциям.
class MediaSyncSummary {
  const MediaSyncSummary({
    required this.reports,
    required this.waitingForPermission,
    required this.partialAccess,
  });

  final List<CollectionRunReport> reports;
  final bool waitingForPermission;
  final bool partialAccess;

  int get totalScanned =>
      reports.fold<int>(0, (sum, report) => sum + report.itemsScanned);
  int get totalImported =>
      reports.fold<int>(0, (sum, report) => sum + report.imported);
  int get totalDuplicates =>
      reports.fold<int>(0, (sum, report) => sum + report.duplicatesSkipped);
  int get totalErrors =>
      reports.fold<int>(0, (sum, report) => sum + report.errorCount);
}

class _MediaCursor {
  const _MediaCursor({required this.modifiedAtMs, required this.id});

  final int modifiedAtMs;
  final String id;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'modifiedAtMs': modifiedAtMs,
    'id': id,
  };

  static _MediaCursor? tryParse(String? raw) {
    if (raw == null || raw.trim().isEmpty) {
      return null;
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return null;
      }
      final modified = decoded['modifiedAtMs'];
      final id = decoded['id'];
      if (modified is! int || id is! String) {
        return null;
      }
      return _MediaCursor(modifiedAtMs: modified, id: id);
    } catch (_) {
      return null;
    }
  }

  bool isBefore(_MediaCursor other) {
    if (modifiedAtMs != other.modifiedAtMs) {
      return modifiedAtMs < other.modifiedAtMs;
    }
    return id.compareTo(other.id) < 0;
  }
}

/// Фоновый коллектор Android MediaStore → `media_assets`.
class AndroidMediaCollector {
  AndroidMediaCollector({
    required MediaPlatformBridge bridge,
    required AppDatabase db,
    OfflineMediaRepository? repository,
    DateTime Function()? clock,
    MediaCollectorConfig config = const MediaCollectorConfig(),
  }) : _bridge = bridge,
       _db = db,
       _clock = clock ?? DateTime.now,
       _config = config,
       _repository =
           repository ??
           OfflineMediaRepository(db, clock: clock ?? DateTime.now) {
    config.validate();
  }

  final MediaPlatformBridge _bridge;
  final AppDatabase _db;
  final DateTime Function() _clock;
  final MediaCollectorConfig _config;
  final OfflineMediaRepository _repository;

  final StreamController<CollectionRunReport> _runEvents =
      StreamController<CollectionRunReport>.broadcast();
  StreamSubscription<MediaChangeEvent>? _watchSubscription;
  Timer? _debounceTimer;
  bool _watchRunning = false;
  bool _watchPending = false;
  String? _lastWatchError;

  /// Публичный доступ к репозиторию (для UI/тестов).
  OfflineMediaRepository get repository => _repository;

  /// Конфигурация коллектора.
  MediaCollectorConfig get config => _config;

  /// Поток завершённых запусков коллекций (для наблюдаемости/тестов).
  Stream<CollectionRunReport> get runEvents => _runEvents.stream;

  /// Активен ли ContentObserver.
  bool get isWatching => _watchSubscription != null;

  /// Последняя ошибка фонового запуска по событию (если была).
  String? get lastWatchError => _lastWatchError;

  static String _cursorKey(MediaStoreCollection collection) =>
      'v2_android_media_cursor_${collection.wireName}';

  /// Проверяет разрешения без запроса.
  Future<MediaPermissions> checkPermissions() => _bridge.checkPermissions();

  /// Запрашивает разрешения у пользователя.
  Future<MediaPermissions> requestPermissions({
    bool images = true,
    bool video = true,
  }) => _bridge.requestPermissions(images: images, video: video);

  /// Обрабатывает одну коллекцию MediaStore инкрементально.
  Future<CollectionRunReport> runCollection({
    MediaStoreCollection collection = MediaStoreCollection.images,
    bool requestPermissions = false,
    bool forceFullScan = false,
  }) async {
    MediaPermissions permissions;
    String? permissionError;
    try {
      permissions = requestPermissions
          ? await _bridge.requestPermissions(
              images: collection == MediaStoreCollection.images,
              video: collection == MediaStoreCollection.video,
            )
          : await _bridge.checkPermissions();
    } catch (error) {
      permissions = const MediaPermissions.none();
      permissionError = 'Ошибка проверки разрешений: $error';
    }
    if (permissionError != null) {
      return _emitReport(
        CollectionRunReport(
          collection: collection,
          status: CollectionRunStatus.failed,
          permissions: permissions,
          itemsScanned: 0,
          imported: 0,
          duplicatesSkipped: 0,
          errors: <String>[permissionError],
          batches: 0,
          waitingForPermission: true,
        ),
      );
    }
    if (!permissions.canAccess(collection)) {
      return _emitReport(
        CollectionRunReport(
          collection: collection,
          status: CollectionRunStatus.permissionDenied,
          permissions: permissions,
          itemsScanned: 0,
          imported: 0,
          duplicatesSkipped: 0,
          errors: const <String>[],
          batches: 0,
          waitingForPermission: true,
        ),
      );
    }

    final errors = <String>[];
    var scanned = 0;
    var imported = 0;
    var duplicates = 0;
    var batches = 0;
    var cursor = forceFullScan
        ? null
        : _MediaCursor.tryParse(await _db.getKv(_cursorKey(collection)));

    while (scanned < _config.maxItemsPerRun) {
      final remaining = _config.maxItemsPerRun - scanned;
      final limit = remaining < _config.batchSize
          ? remaining
          : _config.batchSize;
      List<MediaStoreItem> items;
      try {
        items = await _bridge.queryMedia(
          collection: collection,
          modifiedAfterMs: cursor?.modifiedAtMs,
          afterId: cursor?.id,
          limit: limit,
        );
      } catch (error) {
        errors.add('Ошибка запроса ${collection.wireName}: $error');
        break;
      }
      if (items.isEmpty) {
        break;
      }
      batches++;
      final sorted = List<MediaStoreItem>.from(items)
        ..sort((a, b) {
          final byDate = a.dateModifiedMs.compareTo(b.dateModifiedMs);
          return byDate != 0 ? byDate : a.id.compareTo(b.id);
        });
      _MediaCursor? batchCursor;
      for (final item in sorted) {
        if (scanned >= _config.maxItemsPerRun) {
          break;
        }
        final itemCursor = _MediaCursor(
          modifiedAtMs: item.dateModifiedMs,
          id: item.id,
        );
        if (cursor != null && !cursor.isBefore(itemCursor)) {
          // Защита от моста, игнорирующего курсор.
          batchCursor ??= cursor;
          continue;
        }
        scanned++;
        batchCursor = itemCursor;
        try {
          final outcome = await _processItem(collection, item);
          switch (outcome) {
            case _ItemOutcome.imported:
              imported++;
              break;
            case _ItemOutcome.duplicate:
              duplicates++;
              break;
            case _ItemOutcome.error:
              errors.add('Элемент ${item.id}: не удалось обработать');
              break;
          }
        } catch (error) {
          errors.add('Элемент ${item.id}: $error');
        }
      }
      if (batchCursor != null) {
        cursor = batchCursor;
        await _persistCursor(collection, cursor);
      }
      if (items.length < limit) {
        break;
      }
      if (batchCursor == null) {
        // Ни одного нового элемента — курсор не продвинулся.
        break;
      }
    }

    final status = permissions.isPartial
        ? CollectionRunStatus.completedPartial
        : CollectionRunStatus.completed;
    return _emitReport(
      CollectionRunReport(
        collection: collection,
        status: status,
        permissions: permissions,
        itemsScanned: scanned,
        imported: imported,
        duplicatesSkipped: duplicates,
        errors: List<String>.unmodifiable(errors),
        batches: batches,
        lastModifiedAtMs: cursor?.modifiedAtMs,
        lastId: cursor?.id,
        waitingForPermission: false,
      ),
    );
  }

  /// Запускает обработку Images и Video и возвращает сводный отчёт.
  Future<MediaSyncSummary> runAll({
    bool requestPermissions = false,
    bool forceFullScan = false,
  }) async {
    if (requestPermissions) {
      try {
        await _bridge.requestPermissions(images: true, video: true);
      } catch (_) {
        // Ошибка запроса прав будет отражена в отчётах runCollection.
      }
    }
    final reports = <CollectionRunReport>[];
    for (final collection in MediaStoreCollection.values) {
      reports.add(
        await runCollection(
          collection: collection,
          forceFullScan: forceFullScan,
        ),
      );
    }
    return MediaSyncSummary(
      reports: List<CollectionRunReport>.unmodifiable(reports),
      waitingForPermission: reports.any(
        (report) => report.waitingForPermission,
      ),
      partialAccess: reports.any((report) => report.partialAccess),
    );
  }

  /// Подписывается на ContentObserver и запускает синхронизацию с debounce.
  void startWatching() {
    _watchSubscription?.cancel();
    _watchSubscription = _bridge.watchMediaChanges().listen(
      (_) => _scheduleWatchRun(),
      onError: (Object error) {
        _lastWatchError = 'ContentObserver: $error';
      },
      cancelOnError: false,
    );
  }

  /// Останавливает наблюдение за MediaStore.
  Future<void> stopWatching() async {
    _debounceTimer?.cancel();
    _debounceTimer = null;
    final subscription = _watchSubscription;
    _watchSubscription = null;
    await subscription?.cancel();
  }

  void _scheduleWatchRun() {
    _debounceTimer?.cancel();
    final debounce = _config.watchDebounce;
    if (debounce == Duration.zero) {
      unawaited(_runFromWatcher());
      return;
    }
    _debounceTimer = Timer(debounce, () {
      unawaited(_runFromWatcher());
    });
  }

  Future<void> _runFromWatcher() async {
    if (_watchRunning) {
      _watchPending = true;
      return;
    }
    _watchRunning = true;
    try {
      do {
        _watchPending = false;
        try {
          await runAll();
          _lastWatchError = null;
        } catch (error) {
          _lastWatchError = 'Фоновый запуск: $error';
        }
      } while (_watchPending);
    } finally {
      _watchRunning = false;
    }
  }

  /// Регистрирует периодическую задачу WorkManager (≥15 минут, backoff).
  Future<WorkSchedule> scheduleBackgroundSync({
    int intervalMinutes = 30,
    int backoffMinutes = 10,
    bool requiresCharging = true,
    bool requiresUnmetered = true,
    String uniqueName = WorkSchedule.defaultUniqueName,
    String backoffPolicy = 'exponential',
  }) async {
    final schedule = WorkSchedule.periodic(
      uniqueName: uniqueName,
      intervalMinutes: intervalMinutes,
      backoffMinutes: backoffMinutes,
      requiresCharging: requiresCharging,
      requiresUnmetered: requiresUnmetered,
      backoffPolicy: backoffPolicy,
    );
    await _bridge.schedulePeriodicWork(schedule);
    return schedule;
  }

  /// Отменяет периодическую задачу WorkManager.
  Future<void> cancelBackgroundSync({
    String uniqueName = WorkSchedule.defaultUniqueName,
  }) => _bridge.cancelPeriodicWork(uniqueName);

  /// Закрывает поток событий и останавливает наблюдение.
  Future<void> close() async {
    await stopWatching();
    await _runEvents.close();
  }

  Future<_ItemOutcome> _processItem(
    MediaStoreCollection collection,
    MediaStoreItem item,
  ) async {
    var blake3 = item.blake3?.trim() ?? '';
    if (blake3.isEmpty) {
      if (item.sizeBytes > _config.maxHashBytes) {
        throw StateError(
          'Файл ${item.sizeBytes} байт превышает лимит хеширования '
          '${_config.maxHashBytes} без переданного BLAKE3',
        );
      }
      final bytes = await _bridge.readMediaBytes(
        item.uri,
        maxBytes: _config.maxHashBytes,
      );
      if (bytes.isEmpty) {
        throw StateError('Пустые байты элемента ${item.uri}');
      }
      if (bytes.length > _config.maxHashBytes) {
        throw StateError('Мост вернул больше ${_config.maxHashBytes} байт');
      }
      blake3 = Blake3Codec.hex(bytes);
    }
    blake3 = OfflineMediaRepository.normalizeBlake3(blake3);
    final existing = await _repository.getByBlake3(blake3);
    if (existing != null) {
      return _ItemOutcome.duplicate;
    }
    final bucket = MediaClassifier.classify(item);
    final relativePath = _safeRelativePath(item, blake3);
    final mime = _resolveMime(item);
    final modifiedAt = item.dateModifiedMs > 0 ? item.dateModifiedMs : 0;
    final createdSource = item.dateAddedMs > 0
        ? item.dateAddedMs
        : (item.dateModifiedMs > 0 ? item.dateModifiedMs : _nowMs());
    final metadata = <String, dynamic>{
      'source': 'android_media_store',
      'collection': collection.wireName,
      'bucket': bucket.name,
      'targetModule': bucket.targetModule,
      'uri': item.uri,
      if (item.width != null) 'width': item.width,
      if (item.height != null) 'height': item.height,
      if (item.exifDocumentHint) 'exifDocumentHint': true,
    };
    await _repository.upsertMediaAsset(
      MediaAssetDraft(
        blake3: blake3,
        relativePath: relativePath,
        mimeType: mime,
        sizeBytes: item.sizeBytes < 0 ? 0 : item.sizeBytes,
        createdAtMs: createdSource,
        modifiedAtMs: modifiedAt,
        metadataJson: jsonEncode(metadata),
        tierLevel: 2,
        updatedAtMs: _nowMs(),
      ),
    );
    return _ItemOutcome.imported;
  }

  String _safeRelativePath(MediaStoreItem item, String blake3) {
    final rawPath = item.relativePath.trim();
    final rawName = item.displayName.trim();
    final combined = rawName.isEmpty
        ? rawPath
        : (rawPath.isEmpty ? rawName : '$rawPath/$rawName');
    final sanitized = PathSanitizer.sanitizeRelativePath(
      combined.replaceAll('\\', '/'),
      maxLength: 220,
    ).sanitizedPath;
    if (sanitized.isEmpty || sanitized == 'unnamed') {
      final prefix = blake3.substring(0, 2);
      return 'media/$prefix/$blake3';
    }
    return sanitized;
  }

  String _resolveMime(MediaStoreItem item) {
    final raw = item.mimeType.trim().toLowerCase();
    if (raw.contains('/') && raw.length <= 255) {
      return raw;
    }
    final name = item.displayName.toLowerCase();
    if (name.endsWith('.jpg') || name.endsWith('.jpeg')) {
      return 'image/jpeg';
    }
    if (name.endsWith('.png')) {
      return 'image/png';
    }
    if (name.endsWith('.webp')) {
      return 'image/webp';
    }
    if (name.endsWith('.heic') || name.endsWith('.heif')) {
      return 'image/heic';
    }
    if (name.endsWith('.mp4') || name.endsWith('.m4v')) {
      return 'video/mp4';
    }
    if (name.endsWith('.mov')) {
      return 'video/quicktime';
    }
    if (name.endsWith('.mkv')) {
      return 'video/x-matroska';
    }
    if (name.endsWith('.webm')) {
      return 'video/webm';
    }
    if (name.endsWith('.pdf')) {
      return 'application/pdf';
    }
    return item.collection == MediaStoreCollection.video
        ? 'video/mp4'
        : 'image/jpeg';
  }

  Future<void> _persistCursor(
    MediaStoreCollection collection,
    _MediaCursor cursor,
  ) async {
    await _db.setKv(_cursorKey(collection), jsonEncode(cursor.toJson()));
  }

  CollectionRunReport _emitReport(CollectionRunReport report) {
    if (!_runEvents.isClosed) {
      _runEvents.add(report);
    }
    return report;
  }

  int _nowMs() => _clock().toUtc().millisecondsSinceEpoch;
}

enum _ItemOutcome { imported, duplicate, error }

// ---------------------------------------------------------------------------
// BLAKE3 (pure Dart, hash-режим, 256 бит) — fallback, если мост не передал хеш
// ---------------------------------------------------------------------------

/// Реализация BLAKE3 (hash-режим, 32 байта) на чистом Dart.
///
/// Используется как fallback для дедупликации по BLAKE3, когда нативный мост
/// не прислал хеш. Реализован полный Merkle-деревьевый режим для входов
/// любого размера (чанки 1024 байта, блоки 64 байта).
class Blake3Codec {
  Blake3Codec._();

  static const List<int> _iv = <int>[
    0x6A09E667,
    0xBB67AE85,
    0x3C6EF372,
    0xA54FF53A,
    0x510E527F,
    0x9B05688C,
    0x1F83D9AB,
    0x5BE0CD19,
  ];

  static const List<int> _messagePermutation = <int>[
    2,
    6,
    3,
    10,
    7,
    0,
    4,
    13,
    1,
    11,
    12,
    5,
    9,
    14,
    15,
    8,
  ];

  static const int _chunkStart = 1 << 0;
  static const int _chunkEnd = 1 << 1;
  static const int _parent = 1 << 2;
  static const int _root = 1 << 3;
  static const int _blockLen = 64;
  static const int _chunkLen = 1024;
  static const int _mask = 0xFFFFFFFF;

  /// Возвращает 32-байтовый BLAKE3-хеш [data].
  static Uint8List hash(List<int> data) {
    if (data.isEmpty) {
      final output = _outputForChunk(Uint8List(0), chunkCounter: 0);
      return output.rootOutputBytes(32);
    }
    final bytes = data is Uint8List ? data : Uint8List.fromList(data);
    if (bytes.length <= _chunkLen) {
      return _outputForChunk(bytes, chunkCounter: 0).rootOutputBytes(32);
    }
    final chunkCount = (bytes.length + _chunkLen - 1) ~/ _chunkLen;
    final cvStack = <List<int>>[];
    void addChunkChainingValue(List<int> newCv, int totalChunks) {
      var cv = newCv;
      var total = totalChunks;
      while (total & 1 == 0) {
        final left = cvStack.removeLast();
        cv = _parentChainingValue(left, cv);
        total >>= 1;
      }
      cvStack.add(cv);
    }

    for (var chunkIndex = 0; chunkIndex < chunkCount - 1; chunkIndex++) {
      final start = chunkIndex * _chunkLen;
      final end = start + _chunkLen;
      final chunk = Uint8List.sublistView(bytes, start, end);
      final cv = _outputForChunk(
        chunk,
        chunkCounter: chunkIndex,
      ).chainingValue();
      addChunkChainingValue(cv, chunkIndex + 1);
    }
    final lastStart = (chunkCount - 1) * _chunkLen;
    final lastChunk = Uint8List.sublistView(bytes, lastStart);
    var output = _outputForChunk(lastChunk, chunkCounter: chunkCount - 1);
    while (cvStack.isNotEmpty) {
      final left = cvStack.removeLast();
      output = _parentOutput(left, output.chainingValue());
    }
    return output.rootOutputBytes(32);
  }

  /// Возвращает BLAKE3-хеш в нижнем hex (64 символа).
  static String hex(List<int> data) {
    final digest = hash(data);
    final buffer = StringBuffer();
    for (final byte in digest) {
      buffer.write(byte.toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }

  static _Blake3Output _outputForChunk(
    Uint8List chunk, {
    required int chunkCounter,
  }) {
    if (chunk.isEmpty) {
      return _Blake3Output(
        chainingValueInput: _iv,
        blockWords: List<int>.filled(16, 0),
        counter: chunkCounter,
        blockLength: 0,
        flags: _chunkStart | _chunkEnd,
      );
    }
    var cv = _iv;
    var offset = 0;
    var blockIndex = 0;
    while (offset < chunk.length) {
      final remaining = chunk.length - offset;
      final length = remaining < _blockLen ? remaining : _blockLen;
      final isLast = offset + length >= chunk.length;
      final words = List<int>.filled(16, 0);
      for (var i = 0; i < length; i++) {
        words[i >> 2] |= chunk[offset + i] << ((i & 3) * 8);
      }
      var flags = 0;
      if (blockIndex == 0) {
        flags |= _chunkStart;
      }
      if (isLast) {
        flags |= _chunkEnd;
        return _Blake3Output(
          chainingValueInput: cv,
          blockWords: words,
          counter: chunkCounter,
          blockLength: length,
          flags: flags,
        );
      }
      cv = _compress(cv, words, chunkCounter, _blockLen, flags).sublist(0, 8);
      offset += length;
      blockIndex++;
    }
    throw StateError('Недостижимое состояние BLAKE3');
  }

  static List<int> _parentChainingValue(List<int> left, List<int> right) {
    final block = <int>[...left, ...right];
    return _compress(_iv, block, 0, _blockLen, _parent).sublist(0, 8);
  }

  static _Blake3Output _parentOutput(List<int> left, List<int> right) {
    return _Blake3Output(
      chainingValueInput: _iv,
      blockWords: <int>[...left, ...right],
      counter: 0,
      blockLength: _blockLen,
      flags: _parent,
    );
  }

  static List<int> _compress(
    List<int> cv,
    List<int> blockWords,
    int counter,
    int blockLength,
    int flags,
  ) {
    final v = List<int>.filled(16, 0);
    for (var i = 0; i < 8; i++) {
      v[i] = cv[i] & _mask;
    }
    v[8] = _iv[0];
    v[9] = _iv[1];
    v[10] = _iv[2];
    v[11] = _iv[3];
    v[12] = counter & _mask;
    v[13] = (counter >> 32) & _mask;
    v[14] = blockLength & _mask;
    v[15] = flags & _mask;
    var m = List<int>.from(blockWords);
    for (var round = 0; round < 7; round++) {
      _g(v, 0, 4, 8, 12, m[0], m[1]);
      _g(v, 1, 5, 9, 13, m[2], m[3]);
      _g(v, 2, 6, 10, 14, m[4], m[5]);
      _g(v, 3, 7, 11, 15, m[6], m[7]);
      _g(v, 0, 5, 10, 15, m[8], m[9]);
      _g(v, 1, 6, 11, 12, m[10], m[11]);
      _g(v, 2, 7, 8, 13, m[12], m[13]);
      _g(v, 3, 4, 9, 14, m[14], m[15]);
      if (round < 6) {
        final permuted = List<int>.filled(16, 0);
        for (var i = 0; i < 16; i++) {
          permuted[i] = m[_messagePermutation[i]];
        }
        m = permuted;
      }
    }
    for (var i = 0; i < 8; i++) {
      v[i] = (v[i] ^ v[i + 8]) & _mask;
      v[i + 8] = (v[i + 8] ^ cv[i]) & _mask;
    }
    return v;
  }

  static void _g(List<int> v, int a, int b, int c, int d, int mx, int my) {
    v[a] = (v[a] + v[b] + mx) & _mask;
    v[d] = _rotr32((v[d] ^ v[a]) & _mask, 16);
    v[c] = (v[c] + v[d]) & _mask;
    v[b] = _rotr32((v[b] ^ v[c]) & _mask, 12);
    v[a] = (v[a] + v[b] + my) & _mask;
    v[d] = _rotr32((v[d] ^ v[a]) & _mask, 8);
    v[c] = (v[c] + v[d]) & _mask;
    v[b] = _rotr32((v[b] ^ v[c]) & _mask, 7);
  }

  static int _rotr32(int value, int shift) {
    final masked = value & _mask;
    return ((masked >>> shift) | (masked << (32 - shift))) & _mask;
  }
}

class _Blake3Output {
  _Blake3Output({
    required this.chainingValueInput,
    required this.blockWords,
    required this.counter,
    required this.blockLength,
    required this.flags,
  });

  final List<int> chainingValueInput;
  final List<int> blockWords;
  final int counter;
  final int blockLength;
  final int flags;

  List<int> chainingValue() {
    return Blake3Codec._compress(
      chainingValueInput,
      blockWords,
      counter,
      blockLength,
      flags,
    ).sublist(0, 8);
  }

  Uint8List rootOutputBytes(int length) {
    final output = BytesBuilder(copy: false);
    var outputBlockCounter = 0;
    while (output.length < length) {
      final words = Blake3Codec._compress(
        chainingValueInput,
        blockWords,
        outputBlockCounter,
        blockLength,
        flags | Blake3Codec._root,
      );
      for (var i = 0; i < 8 && output.length < length; i++) {
        final word = words[i];
        output.addByte(word & 0xFF);
        output.addByte((word >> 8) & 0xFF);
        output.addByte((word >> 16) & 0xFF);
        output.addByte((word >> 24) & 0xFF);
      }
      outputBlockCounter++;
    }
    return output.takeBytes().sublist(0, length);
  }
}
