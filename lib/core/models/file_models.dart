/// Модели файлов, манифестов, прогресса и диагностики.
library;

import 'dart:typed_data';

import '../utils/clipboard_port.dart';
import 'enums.dart';

/// Запись манифеста, которой устройства обмениваются при синхронизации.
class ManifestEntry {
  const ManifestEntry({
    required this.relativePath,
    required this.category,
    required this.size,
    required this.modifiedAt,
    required this.sha256,
    this.deleted = false,
  });

  final String relativePath;
  final FileCategory category;
  final int size;
  final DateTime modifiedAt;
  final String sha256;
  final bool deleted;

  String get fileName {
    final normalized = relativePath.replaceAll('\\', '/');
    final index = normalized.lastIndexOf('/');
    return index == -1 ? normalized : normalized.substring(index + 1);
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'relativePath': relativePath,
      'category': category.name,
      'size': size,
      'modifiedAt': modifiedAt.toUtc().millisecondsSinceEpoch,
      'sha256': sha256,
      'deleted': deleted,
    };
  }

  factory ManifestEntry.fromJson(Map<String, dynamic> json) {
    final modifiedRaw = json['modifiedAt'];
    final modifiedAt = modifiedRaw is int
        ? DateTime.fromMillisecondsSinceEpoch(modifiedRaw, isUtc: true)
        : DateTime.tryParse('${json['modifiedAt']}') ?? DateTime.now().toUtc();
    return ManifestEntry(
      relativePath: '${json['relativePath'] ?? ''}',
      category: fileCategoryFromWire('${json['category'] ?? 'custom'}'),
      size: (json['size'] as num?)?.toInt() ?? 0,
      modifiedAt: modifiedAt,
      sha256: '${json['sha256'] ?? ''}',
      deleted: json['deleted'] == true,
    );
  }
}

/// Файл на сопряжённом устройстве для удалённого проводника.
class RemoteFileEntry {
  const RemoteFileEntry({
    required this.relativePath,
    required this.category,
    required this.size,
    required this.modifiedAt,
    required this.sha256,
  });

  final String relativePath;
  final FileCategory category;
  final int size;
  final DateTime modifiedAt;
  final String sha256;

  String get fileName {
    final normalized = relativePath.replaceAll('\\', '/');
    final index = normalized.lastIndexOf('/');
    return index == -1 ? normalized : normalized.substring(index + 1);
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'relativePath': relativePath,
    'category': category.name,
    'size': size,
    'modifiedAt': modifiedAt.toUtc().millisecondsSinceEpoch,
    'sha256': sha256,
  };

  factory RemoteFileEntry.fromJson(Map<String, dynamic> json) {
    final modifiedRaw = json['modifiedAt'];
    final modifiedAt = modifiedRaw is int
        ? DateTime.fromMillisecondsSinceEpoch(modifiedRaw, isUtc: true)
        : DateTime.tryParse('$modifiedRaw') ?? DateTime.now().toUtc();
    return RemoteFileEntry(
      relativePath: '${json['relativePath'] ?? ''}',
      category: fileCategoryFromWire('${json['category'] ?? 'custom'}'),
      size: (json['size'] as num?)?.toInt() ?? 0,
      modifiedAt: modifiedAt,
      sha256: '${json['sha256'] ?? ''}',
    );
  }
}

/// Папка на сопряжённом устройстве (удалённый проводник 2.0).
class RemoteFolderEntry {
  const RemoteFolderEntry({
    required this.path,
    required this.name,
    required this.count,
    required this.modifiedAt,
  });

  final String path;
  final String name;
  final int count;
  final DateTime modifiedAt;

  factory RemoteFolderEntry.fromJson(Map<String, dynamic> json) {
    final raw = json['modifiedAt'];
    return RemoteFolderEntry(
      path: '${json['path'] ?? ''}',
      name: '${json['name'] ?? ''}',
      count: (json['count'] as num?)?.toInt() ?? 0,
      modifiedAt: raw is num
          ? DateTime.fromMillisecondsSinceEpoch(raw.toInt(), isUtc: true)
          : DateTime.now().toUtc(),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'path': path,
    'name': name,
    'count': count,
    'modifiedAt': modifiedAt.toUtc().millisecondsSinceEpoch,
  };
}

/// Поле сортировки списка удалённого проводника.
enum RemoteSortField {
  name,
  size,
  modified;

  String get wireName {
    switch (this) {
      case RemoteSortField.name:
        return 'name';
      case RemoteSortField.size:
        return 'size';
      case RemoteSortField.modified:
        return 'modified';
    }
  }

  static RemoteSortField parse(String value) {
    switch (value) {
      case 'name':
        return RemoteSortField.name;
      case 'size':
        return RemoteSortField.size;
      case 'modified':
        return RemoteSortField.modified;
    }
    return RemoteSortField.modified;
  }
}

/// Направление сортировки списка удалённого проводника.
enum RemoteSortOrder {
  asc,
  desc;

  String get wireName => name;

  static RemoteSortOrder parse(String value, {RemoteSortOrder? fallback}) {
    for (final order in RemoteSortOrder.values) {
      if (order.name == value) {
        return order;
      }
    }
    return fallback ?? RemoteSortOrder.asc;
  }
}

/// Содержимое одной папки удалённого проводника.
class RemoteListing {
  const RemoteListing({
    required this.entries,
    required this.folders,
    required this.total,
    this.foldersTotal = 0,
    this.entriesTotal = 0,
    this.offset = 0,
    this.limit = 200,
    this.hasMore = false,
    this.nextCursor,
    this.sort = RemoteSortField.modified,
    this.order = RemoteSortOrder.desc,
  });

  final List<RemoteFileEntry> entries;
  final List<RemoteFolderEntry> folders;

  /// Всего элементов (папок и файлов) в текущей выдаче с учётом фильтров.
  final int total;

  /// Всего папок в текущей выдаче с учётом фильтров.
  final int foldersTotal;

  /// Всего файлов в текущей выдаче с учётом фильтров.
  final int entriesTotal;

  /// Смещение, с которого получена текущая страница.
  final int offset;

  /// Максимальный размер страницы, запрошенный у сервера.
  final int limit;

  /// Есть ли ещё элементы после текущей страницы.
  final bool hasMore;

  /// Смещение следующей страницы (null, если элементов больше нет).
  final int? nextCursor;

  /// Активное поле сортировки.
  final RemoteSortField sort;

  /// Активное направление сортировки.
  final RemoteSortOrder order;
}

/// Политика разрешения конфликта при скачивании файла с удалённого устройства.
enum RemoteDownloadConflictPolicy {
  overwrite,
  rename,
  skip;

  String get wireName => name;

  static RemoteDownloadConflictPolicy parse(String value) {
    for (final policy in RemoteDownloadConflictPolicy.values) {
      if (policy.name == value) {
        return policy;
      }
    }
    return RemoteDownloadConflictPolicy.overwrite;
  }
}

/// Результат скачивания файла из удалённого проводника.
class RemoteDownloadResult {
  const RemoteDownloadResult({
    required this.path,
    required this.requestedPath,
    this.skipped = false,
    this.conflict = false,
    this.renamed = false,
  });

  /// Фактический локальный путь файла (для skipped — путь существующего файла).
  final String path;

  /// Путь, в который файл был бы сохранён без разрешения конфликта.
  final String requestedPath;

  /// Скачивание пропущено, потому что файл уже существует (политика skip).
  final bool skipped;

  /// В целевом пути уже был файл до начала операции.
  final bool conflict;

  /// Файл сохранён под уникальным именем конфликта (политика rename).
  final bool renamed;
}

/// Результат проверки локального пути перед скачиванием (для диалога конфликта).
class RemoteDownloadProbe {
  const RemoteDownloadProbe({
    required this.targetPath,
    required this.conflictPath,
    required this.exists,
  });

  /// Обычный целевой путь скачивания.
  final String targetPath;

  /// Уникальное имя конфликта (актуально, когда [exists] == true).
  final String conflictPath;

  /// Существует ли уже файл по [targetPath].
  final bool exists;
}

/// Метаданные ожидающей операции очереди удалённого проводника.
class RemoteQueueMeta {
  const RemoteQueueMeta({
    this.attempts = 0,
    this.nextAttemptAt,
    this.lastError = '',
  });

  /// Количество неудачных попыток (для backoff).
  final int attempts;

  /// Время, раньше которого не нужно повторять операцию автоматически.
  final DateTime? nextAttemptAt;

  /// Последняя причина задержки/ошибки.
  final String lastError;
}

/// Статус передачи в центре передач.
enum TransferRecordStatus { active, completed, failed, cancelled }

extension TransferRecordStatusX on TransferRecordStatus {
  String get label {
    switch (this) {
      case TransferRecordStatus.active:
        return 'Передача…';
      case TransferRecordStatus.completed:
        return 'Завершено';
      case TransferRecordStatus.failed:
        return 'Ошибка';
      case TransferRecordStatus.cancelled:
        return 'Отменено';
    }
  }

  static TransferRecordStatus parse(String raw) {
    for (final value in TransferRecordStatus.values) {
      if (value.name == raw) {
        return value;
      }
    }
    return TransferRecordStatus.failed;
  }
}

/// Запись центра передач (активные, завершённые и ошибочные файлы).
class TransferRecord {
  const TransferRecord({
    required this.id,
    required this.peerName,
    required this.fileName,
    required this.category,
    required this.receivedBytes,
    required this.totalBytes,
    required this.speedBytesPerSecond,
    required this.incoming,
    required this.startedAt,
    required this.updatedAt,
    required this.status,
    this.error,
    this.paused = false,
    this.localPath = '',
    this.peerId = '',
    this.sha256 = '',
    this.remoteRelativePath = '',
  });

  final String id;
  final String peerName;
  final String fileName;
  final FileCategory category;
  final int receivedBytes;
  final int totalBytes;
  final double speedBytesPerSecond;
  final bool incoming;
  final DateTime startedAt;
  final DateTime updatedAt;
  final TransferRecordStatus status;
  final String? error;

  /// Передача приостановлена пользователем (при статусе active).
  final bool paused;

  /// Локальный путь файла: итоговый путь для входящих, исходный — для исходящих.
  final String localPath;

  /// Идентификатор сопряжённого устройства (для повтора передачи).
  final String peerId;

  /// SHA-256 передаваемого файла (для повтора и диагностики).
  final String sha256;

  /// Относительный путь файла на удалённом устройстве (для точечного повтора).
  final String remoteRelativePath;

  double get fraction {
    if (totalBytes <= 0) {
      return status == TransferRecordStatus.completed ? 1 : 0;
    }
    return (receivedBytes / totalBytes).clamp(0.0, 1.0).toDouble();
  }

  TransferRecord copyWith({
    int? receivedBytes,
    int? totalBytes,
    double? speedBytesPerSecond,
    DateTime? updatedAt,
    TransferRecordStatus? status,
    Object? error = _transferUnset,
    bool? paused,
    String? localPath,
    String? peerId,
    String? sha256,
    String? remoteRelativePath,
  }) {
    return TransferRecord(
      id: id,
      peerName: peerName,
      fileName: fileName,
      category: category,
      receivedBytes: receivedBytes ?? this.receivedBytes,
      totalBytes: totalBytes ?? this.totalBytes,
      speedBytesPerSecond: speedBytesPerSecond ?? this.speedBytesPerSecond,
      incoming: incoming,
      startedAt: startedAt,
      updatedAt: updatedAt ?? this.updatedAt,
      status: status ?? this.status,
      error: identical(error, _transferUnset) ? this.error : error as String?,
      paused: paused ?? this.paused,
      localPath: localPath ?? this.localPath,
      peerId: peerId ?? this.peerId,
      sha256: sha256 ?? this.sha256,
      remoteRelativePath: remoteRelativePath ?? this.remoteRelativePath,
    );
  }

  static const Object _transferUnset = Object();
}

/// Прогресс передачи файла для UI.
class TransferProgress {
  const TransferProgress({
    required this.transferId,
    required this.fileName,
    required this.category,
    required this.bytesTransferred,
    required this.totalBytes,
    required this.speedBytesPerSecond,
    required this.filesRemaining,
    required this.totalFiles,
    required this.outgoing,
    this.currentOffset = 0,
    this.totalChunks = 1,
  });

  final String transferId;
  final String fileName;
  final FileCategory category;
  final int bytesTransferred;
  final int totalBytes;
  final double speedBytesPerSecond;
  final int filesRemaining;
  final int totalFiles;
  final bool outgoing;
  final int currentOffset;
  final int totalChunks;

  double get fraction {
    if (totalBytes <= 0) {
      return 0;
    }
    final value = bytesTransferred / totalBytes;
    return value.clamp(0.0, 1.0).toDouble();
  }
}

/// Снимок состояния движка синхронизации.
class SyncEngineSnapshot {
  const SyncEngineSnapshot({
    this.phase = EnginePhase.idle,
    this.peerId,
    this.peerName,
    this.peerIp,
    this.peerPlatform,
    this.currentFile,
    this.currentCategory,
    this.filesTransferred = 0,
    this.filesTotal = 0,
    this.filesRemaining = 0,
    this.bytesTransferred = 0,
    this.totalBytes = 0,
    this.speedBytesPerSecond = 0,
    this.paused = false,
    this.pauseReason,
    this.limitNotice,
    this.lastSyncAt,
    this.lastError,
    this.lastProgressAt,
    this.stalled = false,
    this.stallReason,
  });

  final EnginePhase phase;
  final String? peerId;
  final String? peerName;
  final String? peerIp;
  final String? peerPlatform;
  final String? currentFile;
  final FileCategory? currentCategory;
  final int filesTransferred;
  final int filesTotal;
  final int filesRemaining;
  final int bytesTransferred;
  final int totalBytes;
  final double speedBytesPerSecond;
  final bool paused;
  final String? pauseReason;
  final String? limitNotice;
  final DateTime? lastSyncAt;
  final String? lastError;

  /// Время последнего зафиксированного прогресса цикла/передачи.
  final DateTime? lastProgressAt;

  /// Watchdog зафиксировал зависание (нет прогресса дольше таймаута).
  final bool stalled;

  /// Причина зависания для отображения в UI и диагностике.
  final String? stallReason;

  bool get isBusy =>
      phase == EnginePhase.scanning ||
      phase == EnginePhase.connecting ||
      phase == EnginePhase.syncing;

  double get fraction {
    if (totalBytes > 0) {
      return (bytesTransferred / totalBytes).clamp(0.0, 1.0).toDouble();
    }
    if (filesTotal > 0) {
      return (filesTransferred / filesTotal).clamp(0.0, 1.0).toDouble();
    }
    return 0;
  }

  SyncEngineSnapshot copyWith({
    EnginePhase? phase,
    Object? peerId = _unset,
    Object? peerName = _unset,
    Object? peerIp = _unset,
    Object? peerPlatform = _unset,
    Object? currentFile = _unset,
    Object? currentCategory = _unset,
    int? filesTransferred,
    int? filesTotal,
    int? filesRemaining,
    int? bytesTransferred,
    int? totalBytes,
    double? speedBytesPerSecond,
    bool? paused,
    Object? pauseReason = _unset,
    Object? limitNotice = _unset,
    Object? lastSyncAt = _unset,
    Object? lastError = _unset,
    Object? lastProgressAt = _unset,
    bool? stalled,
    Object? stallReason = _unset,
  }) {
    return SyncEngineSnapshot(
      phase: phase ?? this.phase,
      peerId: identical(peerId, _unset) ? this.peerId : peerId as String?,
      peerName: identical(peerName, _unset)
          ? this.peerName
          : peerName as String?,
      peerIp: identical(peerIp, _unset) ? this.peerIp : peerIp as String?,
      peerPlatform: identical(peerPlatform, _unset)
          ? this.peerPlatform
          : peerPlatform as String?,
      currentFile: identical(currentFile, _unset)
          ? this.currentFile
          : currentFile as String?,
      currentCategory: identical(currentCategory, _unset)
          ? this.currentCategory
          : currentCategory as FileCategory?,
      filesTransferred: filesTransferred ?? this.filesTransferred,
      filesTotal: filesTotal ?? this.filesTotal,
      filesRemaining: filesRemaining ?? this.filesRemaining,
      bytesTransferred: bytesTransferred ?? this.bytesTransferred,
      totalBytes: totalBytes ?? this.totalBytes,
      speedBytesPerSecond: speedBytesPerSecond ?? this.speedBytesPerSecond,
      paused: paused ?? this.paused,
      pauseReason: identical(pauseReason, _unset)
          ? this.pauseReason
          : pauseReason as String?,
      limitNotice: identical(limitNotice, _unset)
          ? this.limitNotice
          : limitNotice as String?,
      lastSyncAt: identical(lastSyncAt, _unset)
          ? this.lastSyncAt
          : lastSyncAt as DateTime?,
      lastError: identical(lastError, _unset)
          ? this.lastError
          : lastError as String?,
      lastProgressAt: identical(lastProgressAt, _unset)
          ? this.lastProgressAt
          : lastProgressAt as DateTime?,
      stalled: stalled ?? this.stalled,
      stallReason: identical(stallReason, _unset)
          ? this.stallReason
          : stallReason as String?,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    return other is SyncEngineSnapshot &&
        other.phase == phase &&
        other.peerId == peerId &&
        other.peerName == peerName &&
        other.peerIp == peerIp &&
        other.peerPlatform == peerPlatform &&
        other.currentFile == currentFile &&
        other.currentCategory == currentCategory &&
        other.filesTransferred == filesTransferred &&
        other.filesTotal == filesTotal &&
        other.filesRemaining == filesRemaining &&
        other.bytesTransferred == bytesTransferred &&
        other.totalBytes == totalBytes &&
        other.speedBytesPerSecond == speedBytesPerSecond &&
        other.paused == paused &&
        other.pauseReason == pauseReason &&
        other.limitNotice == limitNotice &&
        other.lastSyncAt == lastSyncAt &&
        other.lastError == lastError &&
        other.lastProgressAt == lastProgressAt &&
        other.stalled == stalled &&
        other.stallReason == stallReason;
  }

  @override
  int get hashCode => Object.hashAll(<Object?>[
    phase,
    peerId,
    peerName,
    peerIp,
    peerPlatform,
    currentFile,
    currentCategory,
    filesTransferred,
    filesTotal,
    filesRemaining,
    bytesTransferred,
    totalBytes,
    speedBytesPerSecond,
    paused,
    pauseReason,
    limitNotice,
    lastSyncAt,
    lastError,
    lastProgressAt,
    stalled,
    stallReason,
  ]);

  static const Object _unset = Object();
}

/// Найденное в локальной сети устройство или точка подключения.
class DiscoveredPeer {
  const DiscoveredPeer({
    required this.deviceId,
    required this.name,
    required this.platform,
    required this.ip,
    required this.port,
    this.paired = false,
    this.fromMdns = false,
  });

  final String deviceId;
  final String name;
  final String platform;
  final String ip;
  final int port;
  final bool paired;
  final bool fromMdns;

  DiscoveredPeer copyWith({
    String? deviceId,
    String? name,
    String? platform,
    String? ip,
    int? port,
    bool? paired,
    bool? fromMdns,
  }) {
    return DiscoveredPeer(
      deviceId: deviceId ?? this.deviceId,
      name: name ?? this.name,
      platform: platform ?? this.platform,
      ip: ip ?? this.ip,
      port: port ?? this.port,
      paired: paired ?? this.paired,
      fromMdns: fromMdns ?? this.fromMdns,
    );
  }
}

/// Состояние доверенной Wi-Fi сети.
class TrustedNetworkStatus {
  const TrustedNetworkStatus({
    required this.wifiConnected,
    required this.trustedOnlyMode,
    required this.trusted,
    this.ssid,
    this.bssid,
    this.ip,
    this.message = '',
  });

  final bool wifiConnected;
  final bool trustedOnlyMode;
  final bool trusted;
  final String? ssid;
  final String? bssid;
  final String? ip;
  final String message;

  bool get allowed => !trustedOnlyMode || (wifiConnected && trusted);
}

/// Уровень проверки диагностики сети.
enum DiagnosticLevel { ok, warning, error }

/// Один пункт чек-листа диагностики.
class DiagnosticItem {
  const DiagnosticItem({
    required this.title,
    required this.level,
    required this.details,
    this.hint,
  });

  final String title;
  final DiagnosticLevel level;
  final String details;
  final String? hint;
}

/// Итоговый отчёт диагностики сети.
class NetworkDiagnosticReport {
  const NetworkDiagnosticReport({
    required this.generatedAt,
    required this.items,
    required this.summary,
  });

  final DateTime generatedAt;
  final List<DiagnosticItem> items;
  final String summary;

  bool get hasErrors =>
      items.any((item) => item.level == DiagnosticLevel.error);
}

/// Кандидат на очистку на смартфоне.
class CleanupCandidate {
  const CleanupCandidate({
    required this.indexId,
    required this.relativePath,
    required this.absolutePath,
    required this.category,
    required this.size,
    required this.modifiedAt,
    required this.sha256,
    required this.verifiedOnPc,
  });

  final int indexId;
  final String relativePath;
  final String absolutePath;
  final FileCategory category;
  final int size;
  final DateTime modifiedAt;
  final String sha256;
  final bool verifiedOnPc;
}

/// Результат поиска файлов для очистки.
class CleanupPlan {
  const CleanupPlan({
    required this.generatedAt,
    required this.olderThanDays,
    required this.candidates,
    required this.skippedUnverified,
    required this.remoteChecked,
    this.note,
  });

  final DateTime generatedAt;
  final int olderThanDays;
  final List<CleanupCandidate> candidates;
  final int skippedUnverified;
  final bool remoteChecked;
  final String? note;

  int get totalBytes => candidates.fold<int>(0, (sum, item) => sum + item.size);

  int get verifiedCount => candidates.where((item) => item.verifiedOnPc).length;
}

/// Результат удаления подтверждённых файлов.
class CleanupResult {
  const CleanupResult({
    required this.deletedCount,
    required this.freedBytes,
    required this.failedPaths,
  });

  final int deletedCount;
  final int freedBytes;
  final List<String> failedPaths;
}

/// Событие зашифрованного буфера обмена.
class ClipboardEvent {
  const ClipboardEvent({
    required this.text,
    required this.receivedAt,
    required this.outgoing,
    this.senderName,
    required this.autoClearedAfterSeconds,
    this.kind = ClipboardPayloadKind.text,
    this.imageName,
    this.fileName,
    this.fileCount = 0,
    this.size,
  });

  final String text;
  final DateTime receivedAt;
  final bool outgoing;
  final String? senderName;
  final int autoClearedAfterSeconds;
  final ClipboardPayloadKind kind;
  final String? imageName;
  final String? fileName;
  final int fileCount;
  final int? size;

  bool get isUrl {
    if (kind != ClipboardPayloadKind.text) {
      return false;
    }
    final lower = text.trim().toLowerCase();
    return lower.startsWith('http://') || lower.startsWith('https://');
  }
}

/// Тип полезной нагрузки, принятой через системное меню «Поделиться».
enum SharedPayloadKind { text, url, file, image, video }

/// Элемент, полученный из Share Intent.
class SharedPayload {
  const SharedPayload({required this.kind, required this.value, this.mimeType});

  final SharedPayloadKind kind;

  /// Текст, ссылка или абсолютный путь к файлу.
  final String value;
  final String? mimeType;
}

/// Элемент локальной корзины версий .lansync_trash на ПК.
class TrashItem {
  const TrashItem({
    required this.batchName,
    required this.relativePath,
    required this.size,
    required this.deletedAt,
    required this.originalPath,
    this.legacy = false,
  });

  /// Имя каталога-пакета внутри .lansync_trash (или пусто для старого формата).
  final String batchName;

  /// Путь файла относительно каталога-пакета (обычно совпадает с исходным
  /// путём относительно корневой папки ПК).
  final String relativePath;
  final int size;
  final DateTime deletedAt;

  /// Путь, куда файл будет восстановлен.
  final String originalPath;

  /// Файл старого плоского формата (без сохранённого пути).
  final bool legacy;

  String get fileName {
    final normalized = relativePath.replaceAll('\\', '/');
    final index = normalized.lastIndexOf('/');
    return index == -1 ? normalized : normalized.substring(index + 1);
  }
}

/// Ссылка на файл в группе дубликатов.
class DuplicateFileRef {
  const DuplicateFileRef({
    required this.relativePath,
    required this.absolutePath,
    required this.category,
  });

  final String relativePath;
  final String absolutePath;
  final String category;
}

/// Группа файлов с одинаковым содержимым (SHA-256).
class DuplicateGroup {
  const DuplicateGroup({
    required this.sha256,
    required this.size,
    required this.entries,
  });

  final String sha256;
  final int size;
  final List<DuplicateFileRef> entries;

  int get count => entries.length;

  /// Объём, который можно освободить, оставив одну копию из группы.
  int get wastedBytes => size * (entries.length - 1);
}

/// Отчёт о дубликатах файлов в локальном индексе.
class DuplicateReport {
  const DuplicateReport({required this.generatedAt, required this.groups});

  final DateTime generatedAt;
  final List<DuplicateGroup> groups;

  int get totalGroups => groups.length;
  int get totalDuplicateFiles =>
      groups.fold<int>(0, (sum, group) => sum + group.count - 1);
  int get reclaimableBytes =>
      groups.fold<int>(0, (sum, group) => sum + group.wastedBytes);
  bool get isEmpty => groups.isEmpty;
}

/// Вспомогательные байтовые утилиты.
class ByteUtils {
  static String toHex(List<int> bytes) {
    final buffer = StringBuffer();
    for (final byte in bytes) {
      buffer.write((byte & 0xff).toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }

  static Uint8List fromHex(String hex) {
    final normalized = hex.trim();
    if (normalized.length.isOdd) {
      throw const FormatException('Hex-строка должна иметь чётную длину');
    }
    final result = Uint8List(normalized.length ~/ 2);
    for (var i = 0; i < result.length; i++) {
      final value = int.tryParse(
        normalized.substring(i * 2, i * 2 + 2),
        radix: 16,
      );
      if (value == null) {
        throw const FormatException('Некорректная hex-строка');
      }
      result[i] = value;
    }
    return result;
  }
}
