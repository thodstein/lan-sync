/// Фото-бэкап Android → ПК: периодическая загрузка новых фото, скриншотов и
/// видео с Android-устройства на сопряжённый ПК по E2EE-каналу.
///
/// Конфигурация хранится в [KvKeys.photoBackupConfig] (переносимый JSON),
/// состояние (карта уже загруженных файлов и сводка последнего запуска) — в
/// [KvKeys.photoBackupState]. Уже загруженные файлы определяются по ключу
/// `relativePath|size|modifiedAtMs`, поэтому изменённый файл загружается заново.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:network_info_plus/network_info_plus.dart';
import 'package:path/path.dart' as p;

import '../../core/crypto/crypto_service.dart';
import '../../core/database/app_database.dart';
import '../../core/models/enums.dart';
import '../../core/utils/device_conditions.dart';
import '../engine/sync_engine.dart';
import '../scanner/file_scanner.dart';

/// Загрузчик одного файла на удалённое устройство.
typedef PhotoBackupUploader = Future<String> Function({
  required String localPath,
  required String peerId,
  required FileCategory category,
  void Function(int sent, int total, double speed)? onProgress,
});

/// Источник кандидатов для фото-бэкапа.
typedef PhotoBackupSourceProvider =
    Future<List<PhotoBackupCandidate>> Function();

/// Конфигурация фото-бэкапа Android → ПК.
class PhotoBackupConfig {
  const PhotoBackupConfig({
    this.enabled = false,
    this.chargingOnly = true,
    this.wifiOnly = true,
    this.targetPeerId = '',
    this.includePhotos = true,
    this.includeScreenshots = true,
    this.includeVideos = true,
  });

  /// Автоматический запуск по таймеру.
  final bool enabled;

  /// Запускать автоматически только при подключении к зарядке.
  final bool chargingOnly;

  /// Запускать автоматически только при подключении по Wi-Fi.
  final bool wifiOnly;

  /// Идентификатор целевого устройства (deviceId из ключа Ed25519).
  /// Пустая строка — выбирать первый сопряжённый ПК.
  final String targetPeerId;

  final bool includePhotos;
  final bool includeScreenshots;
  final bool includeVideos;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'enabled': enabled,
    'chargingOnly': chargingOnly,
    'wifiOnly': wifiOnly,
    'targetPeerId': targetPeerId,
    'includePhotos': includePhotos,
    'includeScreenshots': includeScreenshots,
    'includeVideos': includeVideos,
  };

  /// Терпимый разбор JSON: пропуски и мусор заменяются значениями по умолчанию.
  factory PhotoBackupConfig.fromJson(Object? json) {
    if (json is! Map) {
      return const PhotoBackupConfig();
    }
    final rawPeer = json['targetPeerId'];
    return PhotoBackupConfig(
      enabled: _readBool(json['enabled'], false),
      chargingOnly: _readBool(json['chargingOnly'], true),
      wifiOnly: _readBool(json['wifiOnly'], true),
      targetPeerId: rawPeer is String ? rawPeer.trim() : '',
      includePhotos: _readBool(json['includePhotos'], true),
      includeScreenshots: _readBool(json['includeScreenshots'], true),
      includeVideos: _readBool(json['includeVideos'], true),
    );
  }

  PhotoBackupConfig copyWith({
    bool? enabled,
    bool? chargingOnly,
    bool? wifiOnly,
    String? targetPeerId,
    bool? includePhotos,
    bool? includeScreenshots,
    bool? includeVideos,
  }) {
    return PhotoBackupConfig(
      enabled: enabled ?? this.enabled,
      chargingOnly: chargingOnly ?? this.chargingOnly,
      wifiOnly: wifiOnly ?? this.wifiOnly,
      targetPeerId: targetPeerId ?? this.targetPeerId,
      includePhotos: includePhotos ?? this.includePhotos,
      includeScreenshots: includeScreenshots ?? this.includeScreenshots,
      includeVideos: includeVideos ?? this.includeVideos,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is PhotoBackupConfig &&
        other.enabled == enabled &&
        other.chargingOnly == chargingOnly &&
        other.wifiOnly == wifiOnly &&
        other.targetPeerId == targetPeerId &&
        other.includePhotos == includePhotos &&
        other.includeScreenshots == includeScreenshots &&
        other.includeVideos == includeVideos;
  }

  @override
  int get hashCode => Object.hash(
    enabled,
    chargingOnly,
    wifiOnly,
    targetPeerId,
    includePhotos,
    includeScreenshots,
    includeVideos,
  );
}

/// Кандидат на загрузку: локальный файл и его относительный путь/категория.
class PhotoBackupCandidate {
  const PhotoBackupCandidate({
    required this.localPath,
    required this.relativePath,
    required this.category,
  });

  final String localPath;
  final String relativePath;
  final FileCategory category;

  @override
  bool operator ==(Object other) {
    return other is PhotoBackupCandidate &&
        other.localPath == localPath &&
        other.relativePath == relativePath &&
        other.category == category;
  }

  @override
  int get hashCode => Object.hash(localPath, relativePath, category);
}

/// Текущий прогресс фото-бэкапа (для UI и потока [PhotoBackupService.progressStream]).
class PhotoBackupProgress {
  const PhotoBackupProgress({
    this.totalFiles = 0,
    this.doneFiles = 0,
    this.uploaded = 0,
    this.skipped = 0,
    this.failed = 0,
    this.bytesUploaded = 0,
    this.totalBytes = 0,
    this.currentFile,
    this.running = false,
    this.error,
  });

  final int totalFiles;
  final int doneFiles;
  final int uploaded;
  final int skipped;
  final int failed;
  final int bytesUploaded;
  final int totalBytes;
  final String? currentFile;
  final bool running;
  final String? error;

  /// Доля обработанных файлов от 0 до 1 (0, если файлов нет).
  double get fraction {
    if (totalFiles <= 0) {
      return 0;
    }
    return (doneFiles / totalFiles).clamp(0.0, 1.0).toDouble();
  }
}

/// Итог одного запуска фото-бэкапа (сохраняется в состоянии).
class PhotoBackupSummary {
  const PhotoBackupSummary({
    required this.startedAt,
    required this.finishedAt,
    required this.uploaded,
    required this.skipped,
    required this.failed,
    required this.bytesUploaded,
    required this.totalBytes,
    this.error,
    this.targetPeerName,
  });

  final DateTime startedAt;
  final DateTime finishedAt;
  final int uploaded;
  final int skipped;
  final int failed;
  final int bytesUploaded;
  final int totalBytes;
  final String? error;
  final String? targetPeerName;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'startedAt': startedAt.toUtc().toIso8601String(),
    'finishedAt': finishedAt.toUtc().toIso8601String(),
    'uploaded': uploaded,
    'skipped': skipped,
    'failed': failed,
    'bytesUploaded': bytesUploaded,
    'totalBytes': totalBytes,
    'error': error,
    'targetPeerName': targetPeerName,
  };

  /// Терпимый разбор JSON: отсутствующие/битые поля заменяются дефолтами.
  factory PhotoBackupSummary.fromJson(Object? json) {
    if (json is! Map) {
      return PhotoBackupSummary(
        startedAt: _epochUtc,
        finishedAt: _epochUtc,
        uploaded: 0,
        skipped: 0,
        failed: 0,
        bytesUploaded: 0,
        totalBytes: 0,
      );
    }
    final rawError = json['error'];
    final error = rawError is String && rawError.trim().isNotEmpty
        ? rawError
        : null;
    final rawPeerName = json['targetPeerName'];
    final peerName = rawPeerName is String && rawPeerName.trim().isNotEmpty
        ? rawPeerName.trim()
        : null;
    return PhotoBackupSummary(
      startedAt: _readDate(json['startedAt']),
      finishedAt: _readDate(json['finishedAt']),
      uploaded: _readInt(json['uploaded'], 0),
      skipped: _readInt(json['skipped'], 0),
      failed: _readInt(json['failed'], 0),
      bytesUploaded: _readInt(json['bytesUploaded'], 0),
      totalBytes: _readInt(json['totalBytes'], 0),
      error: error,
      targetPeerName: peerName,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is PhotoBackupSummary &&
        other.startedAt == startedAt &&
        other.finishedAt == finishedAt &&
        other.uploaded == uploaded &&
        other.skipped == skipped &&
        other.failed == failed &&
        other.bytesUploaded == bytesUploaded &&
        other.totalBytes == totalBytes &&
        other.error == error &&
        other.targetPeerName == targetPeerName;
  }

  @override
  int get hashCode => Object.hash(
    startedAt,
    finishedAt,
    uploaded,
    skipped,
    failed,
    bytesUploaded,
    totalBytes,
    error,
    targetPeerName,
  );
}

/// Сервис фото-бэкапа Android → ПК.
class PhotoBackupService {
  PhotoBackupService({
    required AppDatabase db,
    required SyncEngine engine,
    required FileScanner scanner,
    PowerInfoProvider? powerInfo,
    Future<bool> Function()? wifiChecker,
    DateTime Function()? clock,
    PhotoBackupUploader? uploader,
    Future<List<PairedDevice>> Function()? pairedDevicesProvider,
    PhotoBackupSourceProvider? sourceProvider,
    Duration tickInterval = const Duration(minutes: 2),
  }) : _db = db,
       _engine = engine,
       _scanner = scanner,
       _powerInfo = powerInfo ?? BatteryPowerInfoProvider(),
       _wifiChecker = wifiChecker,
       _clock = clock ?? DateTime.now,
       _uploader = uploader,
       _pairedDevicesProvider = pairedDevicesProvider,
       _sourceProvider = sourceProvider,
       _tickInterval = tickInterval;

  /// Максимальное число записей в карте уже загруженных файлов.
  static const int maxBackedUpEntries = 5000;

  static const Set<String> _photoExtensions = <String>{
    '.jpg',
    '.jpeg',
    '.png',
    '.heic',
    '.heif',
    '.webp',
    '.gif',
  };

  static const Set<String> _videoExtensions = <String>{
    '.mp4',
    '.mkv',
    '.mov',
    '.avi',
    '.webm',
    '.3gp',
    '.m4v',
  };

  static final RegExp _screenshotNamePattern = RegExp(
    r'^(screenshot|screen_shot|screen-shot|screencapture)[_\-\s.]',
  );

  final AppDatabase _db;
  final SyncEngine _engine;
  final FileScanner _scanner;
  final PowerInfoProvider _powerInfo;
  final Future<bool> Function()? _wifiChecker;
  final DateTime Function() _clock;
  final PhotoBackupUploader? _uploader;
  final Future<List<PairedDevice>> Function()? _pairedDevicesProvider;
  final PhotoBackupSourceProvider? _sourceProvider;
  final Duration _tickInterval;

  final StreamController<PhotoBackupProgress> _progressController =
      StreamController<PhotoBackupProgress>.broadcast();

  PhotoBackupProgress? _progress;
  PhotoBackupSummary? _lastSummary;
  Timer? _timer;
  bool _running = false;
  bool _cancelRequested = false;
  bool _disposed = false;

  /// Поток обновлений прогресса фото-бэкапа.
  Stream<PhotoBackupProgress> get progressStream => _progressController.stream;

  /// Последнее отправленное значение прогресса.
  PhotoBackupProgress? get progress => _progress;

  /// Сводка последнего завершённого запуска (в памяти или загруженная из БД).
  PhotoBackupSummary? get lastSummary => _lastSummary;

  /// Выполняется ли сейчас фото-бэкап.
  bool get isRunning => _running;

  /// Вычисляет deviceId сопряжённого устройства из его публичного ключа.
  ///
  /// Если ключ повреждён, возвращает исходную строку ключа как непрозрачный
  /// идентификатор (пустую строку — для пустого ключа).
  static String peerIdForDevice(PairedDevice device) {
    final raw = device.publicKey.trim();
    if (raw.isEmpty) {
      return '';
    }
    try {
      final bytes = base64Decode(raw);
      if (bytes.length == 32) {
        return CryptoService.deviceIdFromPublicKey(bytes);
      }
    } catch (_) {
      // Ключ не base64 — используем исходную строку как идентификатор.
    }
    return raw;
  }

  // ---------------------------------------------------------------------------
  // Конфигурация и состояние
  // ---------------------------------------------------------------------------

  /// Загружает конфигурацию из KV; при отсутствии/повреждении — дефолты.
  Future<PhotoBackupConfig> loadConfig() async {
    try {
      final raw = await _db.getKv(KvKeys.photoBackupConfig);
      if (raw == null || raw.trim().isEmpty) {
        return const PhotoBackupConfig();
      }
      return PhotoBackupConfig.fromJson(jsonDecode(raw));
    } catch (_) {
      return const PhotoBackupConfig();
    }
  }

  /// Сохраняет конфигурацию в KV (JSON).
  Future<void> saveConfig(PhotoBackupConfig config) async {
    await _db.setKv(KvKeys.photoBackupConfig, jsonEncode(config.toJson()));
  }

  /// Загружает сводку последнего запуска из состояния в памяти/БД.
  Future<PhotoBackupSummary?> loadLastSummary() async {
    final state = await _loadState();
    _lastSummary = state.lastSummary;
    return _lastSummary;
  }

  Future<_PhotoBackupState> _loadState() async {
    try {
      final raw = await _db.getKv(KvKeys.photoBackupState);
      if (raw == null || raw.trim().isEmpty) {
        return _PhotoBackupState.empty();
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return _PhotoBackupState.empty();
      }
      final backedUp = <String, int>{};
      final rawBackedUp = decoded['backedUp'];
      if (rawBackedUp is Map) {
        rawBackedUp.forEach((key, value) {
          final normalizedKey = '$key'.trim();
          if (normalizedKey.isEmpty) {
            return;
          }
          backedUp[normalizedKey] = _readInt(value, 0);
        });
      }
      PhotoBackupSummary? summary;
      final rawSummary = decoded['lastSummary'];
      if (rawSummary is Map) {
        summary = PhotoBackupSummary.fromJson(rawSummary);
      }
      return _PhotoBackupState(
        backedUp: _pruneBackedUp(backedUp),
        lastSummary: summary,
      );
    } catch (_) {
      return _PhotoBackupState.empty();
    }
  }

  Future<void> _saveState(_PhotoBackupState state) async {
    try {
      final pruned = _pruneBackedUp(state.backedUp);
      await _db.setKv(
        KvKeys.photoBackupState,
        jsonEncode(<String, dynamic>{
          'version': 1,
          'backedUp': pruned,
          'lastSummary': state.lastSummary?.toJson(),
        }),
      );
    } catch (_) {
      // Ошибка сохранения состояния не должна ронять бэкап.
    }
  }

  Map<String, int> _pruneBackedUp(Map<String, int> source) {
    if (source.length <= maxBackedUpEntries) {
      return Map<String, int>.from(source);
    }
    final list = source.entries.toList(growable: false);
    final order = List<int>.generate(list.length, (index) => index);
    order.sort((a, b) {
      final byTime = list[b].value.compareTo(list[a].value);
      if (byTime != 0) {
        return byTime;
      }
      return b.compareTo(a);
    });
    final kept = order.take(maxBackedUpEntries).toList()..sort();
    return <String, int>{
      for (final index in kept) list[index].key: list[index].value,
    };
  }

  // ---------------------------------------------------------------------------
  // Таймер и запуск
  // ---------------------------------------------------------------------------

  /// Запускает периодический таймер авто-бэкапа (идемпотентно).
  void start() {
    if (_disposed || _timer != null) {
      return;
    }
    _timer = Timer.periodic(_tickInterval, (_) {
      unawaited(tick());
    });
  }

  /// Останавливает периодический таймер.
  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  /// Освобождает ресурсы сервиса: отменяет таймер, текущий запуск и поток.
  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _cancelRequested = true;
    stop();
    if (!_progressController.isClosed) {
      await _progressController.close();
    }
  }

  /// Один автоматический проход по таймеру (уважает условия конфигурации).
  Future<PhotoBackupSummary?> tick() => runBackup(manual: false);

  /// Отменяет текущий запуск после завершения текущего файла.
  void cancel() {
    if (_running) {
      _cancelRequested = true;
    }
  }

  /// Запускает фото-бэкап.
  ///
  /// [manual] = true игнорирует `enabled`, `chargingOnly` и `wifiOnly` (запуск
  /// по кнопке), но проверяет цель и защиту от параллельного запуска.
  /// [force] = true повторно загружает даже уже загруженные неизменённые файлы.
  /// Если запуск уже идёт, возвращает `null`.
  Future<PhotoBackupSummary?> runBackup({
    bool manual = false,
    bool force = false,
    String? peerIdOverride,
  }) {
    if (_disposed || _running) {
      return Future<PhotoBackupSummary?>.value(null);
    }
    _running = true;
    _cancelRequested = false;
    final future =
        _runBackupInternal(
          manual: manual,
          force: force,
          peerIdOverride: peerIdOverride,
        ).whenComplete(() {
          _running = false;
          _cancelRequested = false;
        });
    return future;
  }

  Future<PhotoBackupSummary?> _runBackupInternal({
    required bool manual,
    required bool force,
    String? peerIdOverride,
  }) async {
    final config = await loadConfig();
    if (!manual) {
      if (!config.enabled) {
        return null;
      }
      if (config.chargingOnly && !await _isCharging()) {
        return null;
      }
      if (config.wifiOnly && !await _isWifiAvailable()) {
        return null;
      }
    }

    final state = await _loadState();
    _lastSummary = state.lastSummary ?? _lastSummary;

    List<PairedDevice> paired;
    try {
      paired = await _loadPairedDevices();
    } catch (_) {
      paired = const <PairedDevice>[];
    }
    final target = _selectTarget(paired, config, peerIdOverride);
    if (target == null) {
      const error = 'Нет сопряжённого ПК';
      final now = _clock();
      final summary = PhotoBackupSummary(
        startedAt: now,
        finishedAt: _clock(),
        uploaded: 0,
        skipped: 0,
        failed: 0,
        bytesUploaded: 0,
        totalBytes: 0,
        error: error,
      );
      _lastSummary = summary;
      await _saveState(
        _PhotoBackupState(backedUp: state.backedUp, lastSummary: summary),
      );
      _emitProgress(const PhotoBackupProgress(running: false, error: error));
      return summary;
    }

    final startedAt = _clock();
    List<PhotoBackupCandidate> rawCandidates;
    try {
      rawCandidates = await _getCandidates();
    } catch (error) {
      final message = 'Не удалось получить список файлов: $error';
      final summary = PhotoBackupSummary(
        startedAt: startedAt,
        finishedAt: _clock(),
        uploaded: 0,
        skipped: 0,
        failed: 0,
        bytesUploaded: 0,
        totalBytes: 0,
        error: message,
        targetPeerName: target.name,
      );
      _lastSummary = summary;
      await _saveState(
        _PhotoBackupState(backedUp: state.backedUp, lastSummary: summary),
      );
      _emitProgress(PhotoBackupProgress(running: false, error: message));
      return summary;
    }

    final resolved = <_ResolvedCandidate>[];
    final seenPaths = <String>{};
    for (final candidate in rawCandidates) {
      if (!_categoryIncluded(candidate.category, config)) {
        continue;
      }
      if (!seenPaths.add(_pathKey(candidate.localPath))) {
        continue;
      }
      FileStat stat;
      try {
        stat = await File(candidate.localPath).stat();
      } catch (_) {
        continue;
      }
      if (stat.type != FileSystemEntityType.file) {
        continue;
      }
      resolved.add(
        _ResolvedCandidate(
          candidate: candidate,
          size: stat.size,
          modifiedAtMs: stat.modified.toUtc().millisecondsSinceEpoch,
        ),
      );
    }

    final totalFiles = resolved.length;
    final totalBytes = resolved.fold<int>(0, (sum, item) => sum + item.size);
    final backedUp = Map<String, int>.from(state.backedUp);
    var doneFiles = 0;
    var uploaded = 0;
    var skipped = 0;
    var failed = 0;
    var bytesUploaded = 0;
    var currentSent = 0;
    String? currentFile;
    String? lastError;
    var cancelled = false;

    _emitProgress(
      PhotoBackupProgress(
        totalFiles: totalFiles,
        totalBytes: totalBytes,
        running: true,
      ),
    );

    for (final item in resolved) {
      if (_cancelRequested) {
        cancelled = true;
        break;
      }
      final candidate = item.candidate;
      final relativePath =
          _normalizeRelativePath(candidate.relativePath).isEmpty
          ? p.basename(candidate.localPath)
          : _normalizeRelativePath(candidate.relativePath);
      final key = _backupKey(relativePath, item.size, item.modifiedAtMs);
      if (!force && backedUp.containsKey(key)) {
        skipped++;
        doneFiles++;
        _emitProgress(
          PhotoBackupProgress(
            totalFiles: totalFiles,
            doneFiles: doneFiles,
            uploaded: uploaded,
            skipped: skipped,
            failed: failed,
            bytesUploaded: bytesUploaded,
            totalBytes: totalBytes,
            running: true,
          ),
        );
        continue;
      }

      currentFile = relativePath;
      currentSent = 0;
      _emitProgress(
        PhotoBackupProgress(
          totalFiles: totalFiles,
          doneFiles: doneFiles,
          uploaded: uploaded,
          skipped: skipped,
          failed: failed,
          bytesUploaded: bytesUploaded,
          totalBytes: totalBytes,
          currentFile: currentFile,
          running: true,
        ),
      );

      try {
        await _upload(
          localPath: candidate.localPath,
          peerId: target.peerId,
          category: candidate.category,
          onProgress: (sent, total, speed) {
            currentSent = sent < 0 ? 0 : (sent > item.size ? item.size : sent);
            if (_disposed) {
              return;
            }
            _emitProgress(
              PhotoBackupProgress(
                totalFiles: totalFiles,
                doneFiles: doneFiles,
                uploaded: uploaded,
                skipped: skipped,
                failed: failed,
                bytesUploaded: bytesUploaded + currentSent,
                totalBytes: totalBytes,
                currentFile: currentFile,
                running: true,
              ),
            );
          },
        );
        uploaded++;
        bytesUploaded += item.size;
        currentSent = 0;
        final uploadedAtMs = _clock().millisecondsSinceEpoch;
        final prefix = '$relativePath|';
        backedUp.removeWhere(
          (existingKey, _) =>
              existingKey != key && existingKey.startsWith(prefix),
        );
        backedUp[key] = uploadedAtMs;
        await _addLog(
          category: candidate.category,
          fileName: p.basename(candidate.localPath),
          success: true,
          message:
              'Фото-бэкап: «$relativePath» загружен на «${target.name ?? 'ПК'}» '
              '(${_formatBytes(item.size)})',
        );
      } catch (error) {
        failed++;
        currentSent = 0;
        lastError = '$error';
        await _addLog(
          category: candidate.category,
          fileName: p.basename(candidate.localPath),
          success: false,
          message: 'Фото-бэкап: не удалось загрузить «$relativePath»: $error',
        );
      }
      doneFiles++;
      currentFile = null;
      _emitProgress(
        PhotoBackupProgress(
          totalFiles: totalFiles,
          doneFiles: doneFiles,
          uploaded: uploaded,
          skipped: skipped,
          failed: failed,
          bytesUploaded: bytesUploaded,
          totalBytes: totalBytes,
          running: true,
        ),
      );
    }

    if (_cancelRequested) {
      cancelled = true;
    }
    final summary = PhotoBackupSummary(
      startedAt: startedAt,
      finishedAt: _clock(),
      uploaded: uploaded,
      skipped: skipped,
      failed: failed,
      bytesUploaded: bytesUploaded,
      totalBytes: totalBytes,
      error: cancelled ? 'Отменено' : lastError,
      targetPeerName: target.name,
    );
    final pruned = _pruneBackedUp(backedUp);
    _lastSummary = summary;
    await _saveState(_PhotoBackupState(backedUp: pruned, lastSummary: summary));
    _emitProgress(
      PhotoBackupProgress(
        totalFiles: totalFiles,
        doneFiles: doneFiles,
        uploaded: uploaded,
        skipped: skipped,
        failed: failed,
        bytesUploaded: bytesUploaded,
        totalBytes: totalBytes,
        running: false,
        error: summary.error,
      ),
    );
    return summary;
  }

  void _emitProgress(PhotoBackupProgress next) {
    _progress = next;
    if (!_disposed && !_progressController.isClosed) {
      _progressController.add(next);
    }
  }

  Future<bool> _isCharging() async {
    try {
      return await _powerInfo.isCharging();
    } catch (_) {
      return true;
    }
  }

  Future<bool> _isWifiAvailable() async {
    try {
      final checker = _wifiChecker;
      if (checker != null) {
        return await checker();
      }
      if (!(_scanner.isAndroidPlatform || Platform.isAndroid)) {
        return true;
      }
      final ip = await NetworkInfo().getWifiIP();
      return ip != null && ip.trim().isNotEmpty;
    } catch (_) {
      return true;
    }
  }

  Future<List<PairedDevice>> _loadPairedDevices() {
    final provider = _pairedDevicesProvider;
    if (provider != null) {
      return provider();
    }
    return _db.getPairedDevices();
  }

  Future<String> _upload({
    required String localPath,
    required String peerId,
    required FileCategory category,
    void Function(int sent, int total, double speed)? onProgress,
  }) {
    final custom = _uploader;
    if (custom != null) {
      return custom(
        localPath: localPath,
        peerId: peerId,
        category: category,
        onProgress: onProgress,
      );
    }
    return _engine.uploadFileToRemote(
      localPath: localPath,
      peerId: peerId,
      category: category,
      onProgress: onProgress,
    );
  }

  _ResolvedTarget? _selectTarget(
    List<PairedDevice> paired,
    PhotoBackupConfig config,
    String? peerIdOverride,
  ) {
    if (paired.isEmpty) {
      return null;
    }
    final entries = <_PairedEntry>[
      for (final device in paired)
        _PairedEntry(device: device, peerId: peerIdForDevice(device)),
    ];
    _PairedEntry? findByPeerId(String? rawId) {
      final id = (rawId ?? '').trim();
      if (id.isEmpty) {
        return null;
      }
      for (final entry in entries) {
        if (entry.peerId == id) {
          return entry;
        }
      }
      for (final entry in entries) {
        if (entry.device.publicKey.trim() == id) {
          return entry;
        }
      }
      return null;
    }

    var chosen =
        findByPeerId(peerIdOverride) ?? findByPeerId(config.targetPeerId);
    if (chosen == null) {
      for (final entry in entries) {
        final platform = entry.device.platform.trim().toLowerCase();
        final parsed = DevicePlatformX.parse(entry.device.platform);
        if (parsed == DevicePlatform.windows ||
            platform.contains('windows') ||
            platform == 'win' ||
            platform == 'pc') {
          chosen = entry;
          break;
        }
      }
    }
    chosen ??= entries.first;
    final name = chosen.device.name.trim();
    return _ResolvedTarget(
      peerId: chosen.peerId,
      name: name.isEmpty ? null : name,
    );
  }

  Future<void> _addLog({
    required FileCategory category,
    required String fileName,
    required bool success,
    required String message,
  }) async {
    try {
      await _db.addLog(
        category: category.name,
        fileName: fileName,
        direction: 'photo_backup',
        status: success ? SyncLogStatus.success.name : SyncLogStatus.error.name,
        message: message,
      );
    } catch (_) {
      // Журнал не должен прерывать фото-бэкап.
    }
  }

  bool _categoryIncluded(FileCategory category, PhotoBackupConfig config) {
    if (category == FileCategory.photos) {
      return config.includePhotos;
    }
    if (category == FileCategory.screenshots) {
      return config.includeScreenshots;
    }
    if (category == FileCategory.videos) {
      return config.includeVideos;
    }
    return false;
  }

  // ---------------------------------------------------------------------------
  // Сканирование источников по умолчанию
  // ---------------------------------------------------------------------------

  Future<List<PhotoBackupCandidate>> _getCandidates() {
    final provider = _sourceProvider;
    if (provider != null) {
      return provider();
    }
    return _defaultSources();
  }

  Future<List<PhotoBackupCandidate>> _defaultSources() async {
    final matcher = await _scanner.loadIgnoreMatcher();
    final rootCandidates = <_SourceRoot>[];
    try {
      final scanRoots = await _scanner.resolveScanRoots();
      for (final root in scanRoots) {
        final path = root.path.trim();
        if (path.isEmpty) {
          continue;
        }
        rootCandidates.add(
          _SourceRoot(
            path: path,
            relativeBase: root.relativeBase,
            categoryOverride: root.categoryOverride,
          ),
        );
      }
    } catch (_) {
      // Используем платформенные корни ниже.
    }
    if (_scanner.isAndroidPlatform) {
      var base = '/storage/emulated/0';
      try {
        final resolved = (await _scanner.resolveAndroidBasePath()).trim();
        if (resolved.isNotEmpty) {
          base = resolved;
        }
      } catch (_) {
        // Стандартный путь Android.
      }
      for (final sub in const <String>[
        'DCIM',
        'Pictures',
        'Screenshots',
        'Movies',
      ]) {
        rootCandidates.add(
          _SourceRoot(path: p.join(base, sub), relativeBase: base),
        );
      }
    } else {
      var rootFolder = '';
      try {
        rootFolder = (await _scanner.resolveRootFolderPath()).trim();
      } catch (_) {
        rootFolder = '';
      }
      if (rootFolder.isNotEmpty) {
        for (final sub in const <String>[
          'DCIM',
          'Pictures',
          'Screenshots',
          'Movies',
        ]) {
          rootCandidates.add(
            _SourceRoot(
              path: p.join(rootFolder, sub),
              relativeBase: rootFolder,
            ),
          );
        }
      }
    }

    // Оставляем только минимальные по вложенности корни.
    final sortedRoots = List<_SourceRoot>.from(rootCandidates)
      ..sort(
        (a, b) =>
            _normalizePath(a.path).length
                .compareTo(_normalizePath(b.path).length),
      );
    final roots = <_SourceRoot>[];
    final keptPaths = <String>[];
    for (final root in sortedRoots) {
      final normalized = _normalizePath(root.path);
      if (normalized.isEmpty) {
        continue;
      }
      final covered = keptPaths.any(
        (existing) =>
            normalized == existing || normalized.startsWith('$existing/'),
      );
      if (covered) {
        continue;
      }
      keptPaths.add(normalized);
      roots.add(root);
    }

    final seenPaths = <String>{};
    final result = <PhotoBackupCandidate>[];
    for (final root in roots) {
      final directory = Directory(root.path);
      bool exists;
      try {
        exists = await directory.exists();
      } catch (_) {
        exists = false;
      }
      if (!exists) {
        continue;
      }
      final stack = <Directory>[directory];
      while (stack.isNotEmpty) {
        final current = stack.removeLast();
        try {
          if (await File(p.join(current.path, '.nomedia')).exists()) {
            continue;
          }
        } catch (_) {
          // Если проверить нельзя — продолжаем обход.
        }
        List<FileSystemEntity> entries;
        try {
          entries = await current.list(followLinks: false).toList();
        } catch (_) {
          continue;
        }
        for (final entity in entries) {
          final name = p.basename(entity.path);
          if (entity is Directory) {
            if (name.startsWith('.')) {
              continue;
            }
            if (name == 'Android' && _scanner.isAndroidPlatform) {
              continue;
            }
            final relativeDir = _relativePath(entity.path, root.relativeBase);
            if (relativeDir.isNotEmpty &&
                matcher.isIgnored(relativeDir, isDirectory: true)) {
              continue;
            }
            stack.add(entity);
          } else if (entity is File) {
            if (name.startsWith('.')) {
              continue;
            }
            final relativePath = _relativePath(entity.path, root.relativeBase);
            if (relativePath.isEmpty) {
              continue;
            }
            if (matcher.isIgnored(relativePath)) {
              continue;
            }
            final category = _classifyMedia(
              relativePath,
              override: root.categoryOverride,
            );
            if (category == null) {
              continue;
            }
            if (!seenPaths.add(_pathKey(entity.path))) {
              continue;
            }
            result.add(
              PhotoBackupCandidate(
                localPath: entity.path,
                relativePath: relativePath,
                category: category,
              ),
            );
          }
        }
      }
    }
    result.sort((a, b) {
      final byPath = a.relativePath.toLowerCase().compareTo(
        b.relativePath.toLowerCase(),
      );
      return byPath != 0 ? byPath : a.localPath.compareTo(b.localPath);
    });
    return result;
  }

  FileCategory? _classifyMedia(String relativePath, {FileCategory? override}) {
    final normalized = relativePath.replaceAll('\\', '/').toLowerCase();
    final segments = normalized.split('/').where((s) => s.isNotEmpty).toList();
    if (segments.isEmpty) {
      return null;
    }
    final fileName = segments.last;
    final extension = p.posix.extension(fileName);
    final isImage =
        _photoExtensions.contains(extension) ||
        CategoryClassifier.photoExtensions.contains(extension);
    final isVideo =
        _videoExtensions.contains(extension) ||
        CategoryClassifier.videoExtensions.contains(extension);
    if (!isImage && !isVideo) {
      return null;
    }
    if (override != null) {
      if (override == FileCategory.photos) {
        return isImage ? FileCategory.photos : null;
      }
      if (override == FileCategory.screenshots) {
        return FileCategory.screenshots;
      }
      if (override == FileCategory.videos) {
        return isVideo ? FileCategory.videos : null;
      }
      return null;
    }
    final inScreenshotFolder = segments.any(
      (segment) =>
          segment == 'screenshots' ||
          segment == 'screenshot' ||
          segment == 'screen_shots' ||
          segment == 'screen-shots' ||
          segment == 'screencaptures',
    );
    final looksLikeScreenshot = _screenshotNamePattern.hasMatch(fileName);
    if (inScreenshotFolder || looksLikeScreenshot) {
      return FileCategory.screenshots;
    }
    final classified = CategoryClassifier.classify(relativePath);
    if (classified == FileCategory.screenshots) {
      return FileCategory.screenshots;
    }
    return isImage ? FileCategory.photos : FileCategory.videos;
  }

  String _relativePath(String absolutePath, String basePath) {
    final normalizedBase = p.normalize(basePath);
    final normalizedPath = p.normalize(absolutePath);
    String relative;
    try {
      relative = p.relative(normalizedPath, from: normalizedBase);
    } catch (_) {
      relative = p.basename(normalizedPath);
    }
    if (relative.isEmpty || relative == '.') {
      relative = p.basename(normalizedPath);
    }
    if (relative.startsWith('..')) {
      relative = p.basename(normalizedPath);
    }
    return relative.replaceAll('\\', '/');
  }

  String _normalizePath(String path) {
    var normalized = p.normalize(path).replaceAll('\\', '/');
    while (normalized.length > 1 && normalized.endsWith('/')) {
      normalized = normalized.substring(0, normalized.length - 1);
    }
    return Platform.isWindows ? normalized.toLowerCase() : normalized;
  }

  String _pathKey(String path) => _normalizePath(path);

  String _normalizeRelativePath(String path) {
    var normalized = path.trim().replaceAll('\\', '/');
    while (normalized.startsWith('./')) {
      normalized = normalized.substring(2);
    }
    while (normalized.startsWith('/')) {
      normalized = normalized.substring(1);
    }
    return normalized;
  }

  String _backupKey(String relativePath, int size, int modifiedAtMs) {
    return '${_normalizeRelativePath(relativePath)}|$size|$modifiedAtMs';
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) {
      return '$bytes Б';
    }
    final kb = bytes / 1024;
    if (kb < 1024) {
      return '${kb.toStringAsFixed(1)} КБ';
    }
    final mb = kb / 1024;
    if (mb < 1024) {
      return '${mb.toStringAsFixed(1)} МБ';
    }
    final gb = mb / 1024;
    return '${gb.toStringAsFixed(2)} ГБ';
  }
}

final DateTime _epochUtc = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);

bool _readBool(Object? value, bool fallback) {
  if (value is bool) {
    return value;
  }
  if (value is num) {
    return value != 0;
  }
  if (value is String) {
    final normalized = value.trim().toLowerCase();
    if (normalized == 'true' || normalized == '1' || normalized == 'yes') {
      return true;
    }
    if (normalized == 'false' || normalized == '0' || normalized == 'no') {
      return false;
    }
  }
  return fallback;
}

int _readInt(Object? value, int fallback) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  if (value is String) {
    final parsed = int.tryParse(value.trim());
    if (parsed != null) {
      return parsed;
    }
    final asDouble = double.tryParse(value.trim());
    if (asDouble != null) {
      return asDouble.toInt();
    }
  }
  return fallback;
}

DateTime _readDate(Object? value) {
  if (value is num) {
    return DateTime.fromMillisecondsSinceEpoch(value.toInt(), isUtc: true);
  }
  if (value is String) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      return _epochUtc;
    }
    final asInt = int.tryParse(trimmed);
    if (asInt != null) {
      return DateTime.fromMillisecondsSinceEpoch(asInt, isUtc: true);
    }
    return DateTime.tryParse(trimmed) ?? _epochUtc;
  }
  return _epochUtc;
}

class _PhotoBackupState {
  const _PhotoBackupState({required this.backedUp, this.lastSummary});

  factory _PhotoBackupState.empty() {
    return const _PhotoBackupState(backedUp: <String, int>{});
  }

  final Map<String, int> backedUp;
  final PhotoBackupSummary? lastSummary;
}

class _ResolvedCandidate {
  const _ResolvedCandidate({
    required this.candidate,
    required this.size,
    required this.modifiedAtMs,
  });

  final PhotoBackupCandidate candidate;
  final int size;
  final int modifiedAtMs;
}

class _ResolvedTarget {
  const _ResolvedTarget({required this.peerId, this.name});

  final String peerId;
  final String? name;
}

class _PairedEntry {
  const _PairedEntry({required this.device, required this.peerId});

  final PairedDevice device;
  final String peerId;
}

class _SourceRoot {
  const _SourceRoot({
    required this.path,
    required this.relativeBase,
    this.categoryOverride,
  });

  final String path;
  final String relativeBase;
  final FileCategory? categoryOverride;
}
