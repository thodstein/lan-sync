/// Сканер файлов, классификатор категорий, Ignore-фильтр и мониторинг изменений.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../core/crypto/crypto_service.dart';
import '../../core/database/app_database.dart';
import '../../core/models/enums.dart';
import '../../core/utils/path_sanitizer.dart';

/// Классификатор категорий по пути и расширению.
class CategoryClassifier {
  CategoryClassifier._();

  static const Set<String> photoExtensions = <String>{
    '.jpg',
    '.jpeg',
    '.png',
    '.heic',
    '.webp',
    '.dng',
    '.raw',
  };

  static const Set<String> videoExtensions = <String>{
    '.mp4',
    '.mov',
    '.mkv',
    '.avi',
    '.webm',
    '.3gp',
  };

  static const Set<String> documentExtensions = <String>{
    '.pdf',
    '.doc',
    '.docx',
    '.xls',
    '.xlsx',
    '.pptx',
    '.txt',
    '.md',
    '.csv',
    '.rtf',
    '.odt',
  };

  static final RegExp _screenshotName = RegExp(
    r'^(screenshot|screen_shot|screen-shot|screencapture)[_\-\s.]',
  );

  /// Классифицирует файл. Скриншоты определяются по пути/имени раньше фото.
  static FileCategory classify(String relativePath, {FileCategory? override}) {
    if (override != null) {
      return override;
    }
    final normalized = relativePath.replaceAll('\\', '/').toLowerCase();
    final segments = normalized.split('/').where((s) => s.isNotEmpty).toList();
    final fileName = segments.isEmpty ? normalized : segments.last;
    final extension = p.extension(fileName).toLowerCase();
    const categoryFolders = <String, FileCategory>{
      'photos': FileCategory.photos,
      'screenshots': FileCategory.screenshots,
      'videos': FileCategory.videos,
      'documents': FileCategory.documents,
      'custom': FileCategory.custom,
    };
    // Раскладка ПК: [КорневаяПапка]/[Категория]/[ГГГГ]/[ММ]/файл.
    if (segments.length >= 2 && categoryFolders.containsKey(segments.first)) {
      return categoryFolders[segments.first]!;
    }
    // Раскладка Android: .../LAN Sync/<категория>/...
    final lanSyncIndex = segments.indexOf('lan sync');
    if (lanSyncIndex != -1 && lanSyncIndex + 1 < segments.length) {
      final mapped = categoryFolders[segments[lanSyncIndex + 1]];
      if (mapped != null) {
        return mapped;
      }
    }
    final inScreenshotFolder = segments.any(
      (segment) =>
          segment == 'screenshots' ||
          segment == 'screenshot' ||
          segment == 'screen_shots' ||
          segment == 'screen-shots' ||
          segment == 'screencaptures',
    );
    final looksLikeScreenshotName =
        _screenshotName.hasMatch(fileName) ||
        fileName.startsWith('screenshot_');
    final isImage = photoExtensions.contains(extension);
    final isVideo = videoExtensions.contains(extension);
    if ((inScreenshotFolder || looksLikeScreenshotName) &&
        (isImage || isVideo)) {
      return FileCategory.screenshots;
    }
    if (isImage) {
      return FileCategory.photos;
    }
    if (isVideo) {
      return FileCategory.videos;
    }
    if (documentExtensions.contains(extension)) {
      return FileCategory.documents;
    }
    return FileCategory.custom;
  }
}

class _IgnoreRule {
  _IgnoreRule(this.pattern, this.hasSlash, this.regex);

  final String pattern;
  final bool hasSlash;
  final RegExp regex;
}

/// Фильтр Ignore-списка (glob-шаблоны: `*`, `?`, `**/`).
class IgnoreMatcher {
  IgnoreMatcher(Iterable<String> patterns)
    : _rules = patterns
          .map((pattern) => pattern.trim())
          .where((pattern) => pattern.isNotEmpty)
          .map(_compile)
          .toList(growable: false);

  final List<_IgnoreRule> _rules;

  static _IgnoreRule _compile(String rawPattern) {
    final pattern = rawPattern.replaceAll('\\', '/').toLowerCase();
    final hasSlash = pattern.contains('/');
    final buffer = StringBuffer('^');
    var i = 0;
    while (i < pattern.length) {
      final char = pattern[i];
      if (char == '*') {
        if (i + 1 < pattern.length && pattern[i + 1] == '*') {
          if (i + 2 < pattern.length && pattern[i + 2] == '/') {
            buffer.write('(?:.*/)?');
            i += 3;
            continue;
          }
          buffer.write('.*');
          i += 2;
          continue;
        }
        buffer.write('[^/]*');
        i++;
        continue;
      }
      if (char == '?') {
        buffer.write('[^/]');
        i++;
        continue;
      }
      buffer.write(RegExp.escape(char));
      i++;
    }
    buffer.write(r'$');
    return _IgnoreRule(pattern, hasSlash, RegExp(buffer.toString()));
  }

  bool isIgnored(String relativePath, {bool isDirectory = false}) {
    var normalized = relativePath.replaceAll('\\', '/').toLowerCase();
    while (normalized.startsWith('/')) {
      normalized = normalized.substring(1);
    }
    if (normalized.isEmpty) {
      return false;
    }
    final segments = normalized.split('/').where((s) => s.isNotEmpty).toList();
    final baseName = segments.isEmpty ? normalized : segments.last;
    final candidates = <String>[normalized];
    if (isDirectory) {
      candidates.add('$normalized/');
    }
    for (final rule in _rules) {
      if (rule.hasSlash) {
        for (final candidate in candidates) {
          if (rule.regex.hasMatch(candidate)) {
            return true;
          }
        }
      } else {
        if (rule.regex.hasMatch(baseName)) {
          return true;
        }
      }
    }
    return false;
  }
}

/// Описание корня сканирования.
class ScanRoot {
  const ScanRoot({
    required this.path,
    required this.relativeBase,
    this.categoryOverride,
    this.explicitRule = false,
  });

  final String path;
  final String relativeBase;
  final FileCategory? categoryOverride;
  final bool explicitRule;
}

/// Результат одного прохода сканирования.
class ScanResult {
  const ScanResult({
    required this.scannedAt,
    required this.scannedFiles,
    required this.added,
    required this.updated,
    required this.unchanged,
    required this.removed,
    required this.duration,
    this.errors = const <String>[],
  });

  final DateTime scannedAt;
  final int scannedFiles;
  final int added;
  final int updated;
  final int unchanged;
  final int removed;
  final Duration duration;
  final List<String> errors;

  int get changed => added + updated + removed;
}

/// Сканер файлов с инкрементальным обновлением FileIndex.
class FileScanner {
  FileScanner({
    required AppDatabase db,
    required CryptoService crypto,
    bool? isAndroidOverride,
    bool? isWindowsOverride,
    Future<Directory> Function()? documentsDirProvider,
    Future<Directory> Function()? externalStorageDirProvider,
    DateTime Function()? clock,
  }) : _db = db,
       _crypto = crypto,
       _isAndroidOverride = isAndroidOverride,
       _isWindowsOverride = isWindowsOverride,
       _documentsDirProvider = documentsDirProvider,
       _externalStorageDirProvider = externalStorageDirProvider,
       _clock = clock ?? DateTime.now;

  final AppDatabase _db;
  final CryptoService _crypto;
  final bool? _isAndroidOverride;
  final bool? _isWindowsOverride;
  final Future<Directory> Function()? _documentsDirProvider;
  final Future<Directory> Function()? _externalStorageDirProvider;
  final DateTime Function() _clock;

  bool get isAndroidPlatform => _isAndroidOverride ?? Platform.isAndroid;
  bool get isWindowsPlatform => _isWindowsOverride ?? Platform.isWindows;

  static const int retryAttempts = 5;
  static const Duration retryDelay = Duration(milliseconds: 500);

  // ---------------------------------------------------------------------------
  // Корневые папки и настройки сканирования
  // ---------------------------------------------------------------------------

  /// Корневая папка ПК (настраивается в UI; по умолчанию «Документы»).
  Future<String> resolveRootFolderPath() async {
    final stored = await _db.getKv(KvKeys.rootFolderPath);
    if (stored != null && stored.trim().isNotEmpty) {
      return stored.trim();
    }
    if (!isAndroidPlatform) {
      try {
        final dir =
            await (_documentsDirProvider ?? getApplicationDocumentsDirectory)();
        return dir.path;
      } catch (_) {
        final profile =
            Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'];
        if (profile != null && profile.isNotEmpty) {
          return p.join(profile, 'Documents');
        }
      }
    }
    return '';
  }

  /// Базовый путь на Android (/storage/emulated/0).
  Future<String> resolveAndroidBasePath() async {
    if (_externalStorageDirProvider != null) {
      try {
        final dir = await _externalStorageDirProvider();
        if (dir.path.isNotEmpty) {
          return dir.path;
        }
      } catch (_) {
        // Используем стандартный путь ниже.
      }
    }
    return '/storage/emulated/0';
  }

  /// Включённые категории (по умолчанию — все файловые).
  Future<Set<FileCategory>> loadEnabledCategories() async {
    final raw = await _db.getKv(KvKeys.enabledCategories);
    if (raw == null || raw.isEmpty) {
      return <FileCategory>{
        FileCategory.photos,
        FileCategory.screenshots,
        FileCategory.videos,
        FileCategory.documents,
        FileCategory.custom,
      };
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded
            .map((item) => fileCategoryFromWire('$item'))
            .where((category) => category.isFileCategory)
            .toSet();
      }
    } catch (_) {
      // Повреждённое значение — возвращаем набор по умолчанию.
    }
    return <FileCategory>{
      FileCategory.photos,
      FileCategory.screenshots,
      FileCategory.videos,
      FileCategory.documents,
      FileCategory.custom,
    };
  }

  Future<void> saveEnabledCategories(Set<FileCategory> categories) {
    return _db.setKv(
      KvKeys.enabledCategories,
      jsonEncode(categories.map((c) => c.name).toList()),
    );
  }

  Future<ScanMode> loadScanMode() async {
    final raw = await _db.getKv(KvKeys.scanMode, defaultValue: 'default');
    return ScanModeX.parse(raw ?? 'default');
  }

  Future<void> saveScanMode(ScanMode mode) =>
      _db.setKv(KvKeys.scanMode, mode.wireName);

  /// Определяет корни сканирования согласно режиму «По умолчанию / Выборочно».
  Future<List<ScanRoot>> resolveScanRoots() async {
    final mode = await loadScanMode();
    final rules = await _db.getRules();
    final roots = <ScanRoot>[];
    final seen = <String>{};

    void addRoot(ScanRoot root, {bool checkExists = true}) {
      final key =
          '${p.normalize(root.path)}|${root.categoryOverride?.name ?? '*'}';
      if (!seen.add(key)) {
        return;
      }
      roots.add(root);
    }

    if (mode == ScanMode.defaultAll) {
      if (isAndroidPlatform) {
        final base = await resolveAndroidBasePath();
        for (final sub in const <String>[
          'DCIM',
          'Pictures',
          'Movies',
          'Download',
          'Documents',
        ]) {
          final dir = Directory(p.join(base, sub));
          if (await dir.exists()) {
            addRoot(ScanRoot(path: dir.path, relativeBase: base));
          }
        }
      } else {
        final rootPath = await resolveRootFolderPath();
        if (rootPath.isNotEmpty) {
          final dir = Directory(rootPath);
          if (await dir.exists()) {
            addRoot(ScanRoot(path: rootPath, relativeBase: rootPath));
          }
        }
      }
    }

    // Явно добавленные пользователем папки (в обоих режимах).
    for (final rule in rules) {
      if (!rule.enabled) {
        continue;
      }
      final rawPath = rule.sourcePath.trim();
      if (rawPath.isEmpty) {
        continue;
      }
      final category = fileCategoryFromWire(rule.category);
      if (!category.isFileCategory) {
        continue;
      }
      final dir = Directory(rawPath);
      if (!await dir.exists()) {
        continue;
      }
      addRoot(
        ScanRoot(
          path: rawPath,
          relativeBase: rawPath,
          categoryOverride: category,
          explicitRule: true,
        ),
      );
    }
    return roots;
  }

  Future<IgnoreMatcher> loadIgnoreMatcher() async {
    final rows = await _db.getIgnorePatterns();
    return IgnoreMatcher(
      rows.where((row) => row.enabled).map((row) => row.pattern),
    );
  }

  // ---------------------------------------------------------------------------
  // Сканирование
  // ---------------------------------------------------------------------------

  /// Полный/инкрементальный проход сканирования.
  Future<ScanResult> scan() async {
    final stopwatch = Stopwatch()..start();
    final scannedAt = _clock();
    final errors = <String>[];
    final matcher = await loadIgnoreMatcher();
    final enabledCategories = await loadEnabledCategories();
    final roots = await resolveScanRoots();
    final explicitRootPaths = roots
        .where((root) => root.explicitRule)
        .map((root) => _normalizePath(root.path))
        .toSet();

    var scannedFiles = 0;
    var added = 0;
    var updated = 0;
    var unchanged = 0;
    final seenKeys = <String>{};
    final scannedCategories = <String>{};
    final scannedRootPaths = <String>[];

    for (final root in roots) {
      scannedRootPaths.add(_normalizePath(root.path));
      await _walkDirectory(
        directory: Directory(root.path),
        root: root,
        matcher: matcher,
        enabledCategories: enabledCategories,
        explicitRootPaths: explicitRootPaths,
        isRootDir: true,
        seenKeys: seenKeys,
        scannedCategories: scannedCategories,
        errors: errors,
        onFile: (file, relativePath) async {
          scannedFiles++;
          final category =
              root.categoryOverride ??
              CategoryClassifier.classify(relativePath);
          final categoryAllowed =
              root.explicitRule || enabledCategories.contains(category);
          if (!categoryAllowed) {
            return;
          }
          final result = await _indexFile(
            file: file,
            relativePath: relativePath,
            category: category,
          );
          switch (result) {
            case _IndexOutcome.added:
              added++;
            case _IndexOutcome.updated:
              updated++;
            case _IndexOutcome.unchanged:
              unchanged++;
            case _IndexOutcome.skipped:
              break;
          }
        },
      );
    }

    // Удалённые/перемещённые файлы: синхронизированные становятся tombstones.
    var removed = 0;
    final allRows = await _db.getAllIndexEntries();
    for (final row in allRows) {
      if (!scannedCategories.contains(row.category)) {
        // Категория не сканировалась в этом проходе — не трогаем её записи.
        continue;
      }
      final key = _seenKey(row.category, row.relativePath);
      if (seenKeys.contains(key)) {
        continue;
      }
      if (!_isUnderAnyRoot(row.absolutePath, scannedRootPaths)) {
        continue;
      }
      if (row.syncState == SyncFileState.deleted.name) {
        continue;
      }
      if (row.lastSyncedAt != null) {
        await _db.markIndexDeleted(row.id);
        removed++;
      } else {
        await _db.deleteIndexEntry(row.id);
        removed++;
      }
    }

    stopwatch.stop();
    return ScanResult(
      scannedAt: scannedAt,
      scannedFiles: scannedFiles,
      added: added,
      updated: updated,
      unchanged: unchanged,
      removed: removed,
      duration: stopwatch.elapsed,
      errors: List<String>.unmodifiable(errors),
    );
  }

  Future<void> _walkDirectory({
    required Directory directory,
    required ScanRoot root,
    required IgnoreMatcher matcher,
    required Set<FileCategory> enabledCategories,
    required Set<String> explicitRootPaths,
    required bool isRootDir,
    required Set<String> seenKeys,
    required Set<String> scannedCategories,
    required List<String> errors,
    required Future<void> Function(File file, String relativePath) onFile,
  }) async {
    if (!isRootDir) {
      final normalizedDir = _normalizePath(directory.path);
      if (explicitRootPaths.contains(normalizedDir)) {
        // Папка обрабатывается отдельным явным правилом.
        return;
      }
    }
    // Каталоги с файлом .nomedia игнорируются целиком.
    try {
      if (await File(p.join(directory.path, '.nomedia')).exists()) {
        return;
      }
    } catch (_) {
      // Если проверить нельзя — продолжаем.
    }

    List<FileSystemEntity> entries;
    try {
      entries = await directory.list(followLinks: false).toList();
    } on FileSystemException catch (error) {
      errors.add(
        'Не удалось прочитать папку ${directory.path}: ${error.message}',
      );
      return;
    }
    for (final entity in entries) {
      final entityPath = entity.path;
      final name = p.basename(entityPath);
      if (entity is Directory) {
        if (name.startsWith('.') || name == 'Android') {
          if (name == 'Android') {
            // На Android системная папка /storage/emulated/0/Android исключается,
            // но пользовательская папка с именем Android на ПК может быть нужна.
            if (isAndroidPlatform) {
              continue;
            }
          } else {
            continue;
          }
        }
        final relativeDir = _relativePath(entityPath, root.relativeBase);
        if (matcher.isIgnored(relativeDir, isDirectory: true)) {
          continue;
        }
        await _walkDirectory(
          directory: entity,
          root: root,
          matcher: matcher,
          enabledCategories: enabledCategories,
          explicitRootPaths: explicitRootPaths,
          isRootDir: false,
          seenKeys: seenKeys,
          scannedCategories: scannedCategories,
          errors: errors,
          onFile: onFile,
        );
      } else if (entity is File) {
        if (name.startsWith('.')) {
          continue;
        }
        final relativePath = _relativePath(entityPath, root.relativeBase);
        if (relativePath.isEmpty) {
          continue;
        }
        final sanitized = PathSanitizer.sanitizeRelativePath(relativePath)
            .sanitizedPath;
        if (matcher.isIgnored(relativePath)) {
          continue;
        }
        final category =
            root.categoryOverride ?? CategoryClassifier.classify(relativePath);
        if (!root.explicitRule && !enabledCategories.contains(category)) {
          continue;
        }
        scannedCategories.add(category.name);
        seenKeys.add(_seenKey(category.name, sanitized));
        try {
          await onFile(entity, sanitized);
        } catch (error) {
          errors.add('Ошибка обработки $relativePath: $error');
        }
      }
    }
  }

  Future<_IndexOutcome> _indexFile({
    required File file,
    required String relativePath,
    required FileCategory category,
  }) async {
    final absolutePath = file.path;
    FileStat stat;
    try {
      stat = await _withRetry(() => file.stat());
    } on FileSystemException {
      return _IndexOutcome.skipped;
    }
    if (stat.type != FileSystemEntityType.file) {
      return _IndexOutcome.skipped;
    }
    final size = stat.size;
    final modifiedAtUtc = stat.modified.toUtc();
    final existing = await _db.findIndexEntry(relativePath, category.name);
    if (existing != null &&
        existing.absolutePath == absolutePath &&
        existing.size == size &&
        _sameSecond(existing.modifiedAt, modifiedAtUtc) &&
        existing.sha256.isNotEmpty &&
        existing.syncState != SyncFileState.deleted.name &&
        existing.syncState != SyncFileState.failed.name) {
      return _IndexOutcome.unchanged;
    }
    String sha256;
    try {
      sha256 = await _withRetry(() => _crypto.sha256File(absolutePath));
    } on FileSystemException {
      // Файл занят другим процессом даже после повторов — пропускаем до следующего прохода.
      return _IndexOutcome.skipped;
    }
    if (existing == null) {
      await _db.upsertIndexEntry(
        relativePath: relativePath,
        absolutePath: absolutePath,
        category: category.name,
        size: size,
        modifiedAt: modifiedAtUtc,
        sha256: sha256,
        syncState: SyncFileState.pending.name,
        clearLastSyncedAt: true,
      );
      return _IndexOutcome.added;
    }
    final contentUnchanged =
        existing.sha256 == sha256 && existing.absolutePath == absolutePath;
    final wasDeleted = existing.syncState == SyncFileState.deleted.name;
    final keepSynced =
        contentUnchanged &&
        existing.syncState == SyncFileState.synced.name &&
        !wasDeleted;
    await _db.upsertIndexEntry(
      relativePath: relativePath,
      absolutePath: absolutePath,
      category: category.name,
      size: size,
      modifiedAt: modifiedAtUtc,
      sha256: sha256,
      syncState: keepSynced
          ? SyncFileState.synced.name
          : SyncFileState.pending.name,
      lastSyncedAt: existing.lastSyncedAt,
      clearLastSyncedAt: wasDeleted || !contentUnchanged,
    );
    return _IndexOutcome.updated;
  }

  /// Повторные попытки при занятом файле (до 5 попыток с паузой 500 мс).
  Future<T> _withRetry<T>(
    Future<T> Function() action, {
    int attempts = retryAttempts,
    Duration delay = retryDelay,
  }) async {
    Object? lastError;
    for (var attempt = 1; attempt <= attempts; attempt++) {
      try {
        return await action();
      } on FileSystemException catch (error) {
        lastError = error;
        if (attempt < attempts) {
          await Future<void>.delayed(delay);
        }
      }
    }
    throw lastError is FileSystemException
        ? lastError
        : FileSystemException('Не удалось выполнить операцию: $lastError');
  }

  /// Мониторинг изменений через Directory.watch(recursive: true) с дебаунсом.
  Stream<ScanResult> watch({
    Duration debounce = const Duration(milliseconds: 800),
  }) {
    late StreamController<ScanResult> controller;
    final subscriptions = <StreamSubscription<FileSystemEvent>>[];
    Timer? timer;
    var scanning = false;
    var dirty = false;

    Future<void> runScan() async {
      if (scanning) {
        dirty = true;
        return;
      }
      scanning = true;
      try {
        do {
          dirty = false;
          try {
            final result = await scan();
            if (!controller.isClosed) {
              controller.add(result);
            }
          } catch (error) {
            if (!controller.isClosed) {
              controller.addError(error);
            }
          }
        } while (dirty);
      } finally {
        scanning = false;
      }
    }

    controller = StreamController<ScanResult>(
      onListen: () async {
        final roots = await resolveScanRoots();
        for (final root in roots) {
          final dir = Directory(root.path);
          try {
            if (!await dir.exists()) {
              continue;
            }
            final subscription = dir
                .watch(recursive: true)
                .listen(
                  (_) {
                    timer?.cancel();
                    timer = Timer(debounce, () {
                      unawaited(runScan());
                    });
                  },
                  onError: (Object _) {
                    // Ошибки наблюдателя не прерывают поток; следующий проход подхватит изменения.
                  },
                );
            subscriptions.add(subscription);
          } catch (_) {
            // Некоторые файловые системы не поддерживают наблюдение — игнорируем.
          }
        }
      },
      onCancel: () async {
        timer?.cancel();
        for (final subscription in subscriptions) {
          await subscription.cancel();
        }
        subscriptions.clear();
      },
    );
    return controller.stream;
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
    return relative.replaceAll('\\', '/');
  }

  String _normalizePath(String path) {
    return p.normalize(path).replaceAll('\\', '/').toLowerCase();
  }

  bool _isUnderAnyRoot(String absolutePath, List<String> rootPaths) {
    final normalized = _normalizePath(absolutePath);
    for (final root in rootPaths) {
      if (normalized == root || normalized.startsWith('$root/')) {
        return true;
      }
    }
    return false;
  }

  bool _sameSecond(DateTime a, DateTime b) {
    return a.toUtc().millisecondsSinceEpoch ~/ 1000 ==
        b.toUtc().millisecondsSinceEpoch ~/ 1000;
  }

  String _seenKey(String category, String relativePath) {
    return '$category|${relativePath.replaceAll('\\', '/').toLowerCase()}';
  }
}

enum _IndexOutcome { added, updated, unchanged, skipped }
