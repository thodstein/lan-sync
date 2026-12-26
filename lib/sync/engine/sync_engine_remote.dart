part of 'sync_engine.dart';

class _RemoteFolderInfo {
  _RemoteFolderInfo({
    required this.path,
    required this.name,
    required this.count,
    required this.modifiedAt,
  });

  final String path;
  final String name;
  final int count;
  final DateTime modifiedAt;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'path': path,
    'name': name,
    'count': count,
    'modifiedAt': modifiedAt.toUtc().millisecondsSinceEpoch,
  };
}

/// Удалённый проводник, офлайн-очередь и проверка файлов на ПК (part).
extension SyncEngineRemotePart on SyncEngine {
  // ---------------------------------------------------------------------------
  // Удалённый проводник: список файлов партнёра и скачивание по требованию
  // ---------------------------------------------------------------------------

  /// Строгая валидация относительного пути папки/файла из RPC: запрещает
  /// абсолютные пути, `..`, пустые сегменты и выход за пределы корня.
  String? _safeRemoteFolderOrNull(String raw, {bool allowEmpty = true}) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return allowEmpty ? '' : null;
    }
    final normalized = trimmed.replaceAll('\\', '/');
    if (!PathSanitizer.isSafeRelativePath(normalized)) {
      return null;
    }
    final segments = <String>[];
    for (final rawSegment in normalized.split('/')) {
      final segment = rawSegment.trim();
      if (segment.isEmpty || segment == '.') {
        continue;
      }
      if (segment == '..') {
        return null;
      }
      final safe = PathSanitizer.sanitizeFileName(segment);
      if (safe.isEmpty || safe == 'unnamed') {
        return null;
      }
      segments.add(safe);
    }
    if (segments.isEmpty) {
      return allowEmpty ? '' : null;
    }
    return segments.join('/');
  }

  /// Валидация относительного пути существующего файла/папки (без
  /// переименования сегментов, чтобы совпадать с записями индекса).
  String? _safeRemoteRelativePathOrNull(String raw, {bool allowEmpty = false}) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return allowEmpty ? '' : null;
    }
    final normalized = trimmed.replaceAll('\\', '/');
    if (!PathSanitizer.isSafeRelativePath(normalized)) {
      return null;
    }
    final segments = <String>[];
    for (final segment in normalized.split('/')) {
      if (segment.isEmpty || segment == '.') {
        continue;
      }
      if (segment == '..') {
        return null;
      }
      segments.add(segment);
    }
    if (segments.isEmpty) {
      return allowEmpty ? '' : null;
    }
    return segments.join('/');
  }

  String _normalizeForPathCompare(String path) {
    final normalized = p.normalize(path).replaceAll('\\', '/');
    return Platform.isWindows ? normalized.toLowerCase() : normalized;
  }

  bool _isRemotePathInsideRoot(String root, String absolutePath) {
    if (root.trim().isEmpty) {
      return false;
    }
    final normalizedRoot = _normalizeForPathCompare(root);
    final normalizedTarget = _normalizeForPathCompare(absolutePath);
    if (normalizedRoot == normalizedTarget) {
      return true;
    }
    final prefix = normalizedRoot.endsWith('/')
        ? normalizedRoot
        : '$normalizedRoot/';
    return normalizedTarget.startsWith(prefix);
  }

  bool _isProtectedRemoteFolder(String folder) {
    final normalized = folder.replaceAll('\\', '/').toLowerCase();
    return normalized == '.lansync_trash' ||
        normalized.startsWith('.lansync_trash/');
  }

  int _paramInt(Map<String, dynamic> params, String key, {int? fallback}) {
    final raw = params[key];
    if (raw is num) {
      return raw.toInt();
    }
    if (raw is String) {
      return int.tryParse(raw.trim()) ?? fallback ?? 0;
    }
    return fallback ?? 0;
  }

  Future<Map<String, dynamic>> _handleRemoteList(
    Map<String, dynamic> params, {
    String? peerId,
  }) async {
    final query = _paramString(params, 'query').trim().toLowerCase();
    final categoryFilter = _paramString(params, 'category').trim();
    final hasFolder = params.containsKey('folder');
    final folder = _normalizeRemoteFolder(_paramString(params, 'folder'));
    final sortRaw = _paramString(params, 'sort').trim().toLowerCase();
    final sort = sortRaw.isEmpty
        ? RemoteSortField.modified
        : RemoteSortField.parse(sortRaw);
    final defaultOrder = sort == RemoteSortField.modified
        ? RemoteSortOrder.desc
        : RemoteSortOrder.asc;
    final orderRaw = _paramString(params, 'order').trim().toLowerCase();
    final order = orderRaw.isEmpty
        ? defaultOrder
        : RemoteSortOrder.parse(orderRaw, fallback: defaultOrder);
    final rawOffset = _paramInt(params, 'offset');
    final offset = rawOffset < 0 ? 0 : rawOffset;
    final rawLimit = _paramInt(params, 'limit', fallback: 200);
    final limit = rawLimit < 1 ? 1 : (rawLimit > 200 ? 200 : rawLimit);

    final rules = await _rulesForPeer(peerId);
    final enabledCategories = <String>{
      for (final rule in rules)
        if (rule.enabled) rule.category,
    };
    final rows = await _db.getAllIndexEntries();
    final matching = <FileIndexEntry>[];
    for (final row in rows) {
      if (row.syncState == SyncFileState.deleted.name ||
          row.syncState == SyncFileState.failed.name ||
          row.sha256.isEmpty) {
        continue;
      }
      if (!enabledCategories.contains(row.category)) {
        continue;
      }
      if (categoryFilter.isNotEmpty && row.category != categoryFilter) {
        continue;
      }
      if (query.isNotEmpty && !row.relativePath.toLowerCase().contains(query)) {
        continue;
      }
      matching.add(row);
    }

    int compareRows(FileIndexEntry a, FileIndexEntry b) {
      int cmp;
      switch (sort) {
        case RemoteSortField.name:
          cmp = PathSanitizer.fileNameOf(a.relativePath)
              .toLowerCase()
              .compareTo(
                PathSanitizer.fileNameOf(b.relativePath).toLowerCase(),
              );
        case RemoteSortField.size:
          cmp = a.size.compareTo(b.size);
        case RemoteSortField.modified:
          cmp = a.modifiedAt.compareTo(b.modifiedAt);
      }
      if (cmp == 0) {
        cmp = a.relativePath.toLowerCase().compareTo(
          b.relativePath.toLowerCase(),
        );
      }
      return order == RemoteSortOrder.asc ? cmp : -cmp;
    }

    matching.sort(compareRows);

    // Старый формат (без параметра folder): плоский список всех файлов.
    if (!hasFolder) {
      final limited = matching.length > 1000
          ? matching.sublist(0, 1000)
          : matching;
      return <String, dynamic>{
        'entries': limited.map(_remoteFileJson).toList(growable: false),
        'total': matching.length,
      };
    }

    final folders = <String, _RemoteFolderInfo>{};
    final entries = <FileIndexEntry>[];
    for (final row in matching) {
      final relative = row.relativePath.replaceAll('\\', '/');
      String remainder;
      if (folder.isEmpty) {
        remainder = relative;
      } else if (relative == folder) {
        continue;
      } else if (relative.startsWith('$folder/')) {
        remainder = relative.substring(folder.length + 1);
      } else {
        continue;
      }
      final slash = remainder.indexOf('/');
      if (slash > 0) {
        final childName = remainder.substring(0, slash);
        final childPath = folder.isEmpty ? childName : '$folder/$childName';
        final existing = folders[childPath];
        if (existing == null) {
          folders[childPath] = _RemoteFolderInfo(
            path: childPath,
            name: childName,
            count: 1,
            modifiedAt: row.modifiedAt,
          );
        } else {
          folders[childPath] = _RemoteFolderInfo(
            path: childPath,
            name: existing.name,
            count: existing.count + 1,
            modifiedAt: row.modifiedAt.isAfter(existing.modifiedAt)
                ? row.modifiedAt
                : existing.modifiedAt,
          );
        }
      } else if (remainder.isNotEmpty) {
        entries.add(row);
      }
    }
    // Физические подпапки (включая только что созданные пустые).
    try {
      final root = await _scanner.resolveRootFolderPath();
      if (root.trim().isNotEmpty) {
        final basePath = folder.isEmpty
            ? root
            : p.joinAll(<String>[root, ...folder.split('/')]);
        final dir = Directory(_ioPath(basePath));
        if (await dir.exists()) {
          await for (final entity in dir.list(followLinks: false)) {
            if (entity is! Directory) {
              continue;
            }
            final name = p.basename(entity.path);
            if (name.isEmpty || name.startsWith('.')) {
              continue;
            }
            final childPath = folder.isEmpty ? name : '$folder/$name';
            if (folders.containsKey(childPath)) {
              continue;
            }
            if (categoryFilter.isNotEmpty) {
              continue;
            }
            if (query.isNotEmpty && !name.toLowerCase().contains(query)) {
              continue;
            }
            folders[childPath] = _RemoteFolderInfo(
              path: childPath,
              name: name,
              count: 0,
              modifiedAt: _clock(),
            );
          }
        }
      }
    } catch (_) {
      // Физический каталог недоступен — показываем только индекс.
    }

    final folderList = folders.values.toList(growable: false);
    folderList.sort((a, b) {
      int cmp;
      switch (sort) {
        case RemoteSortField.name:
          cmp = a.name.toLowerCase().compareTo(b.name.toLowerCase());
        case RemoteSortField.size:
          cmp = a.count.compareTo(b.count);
        case RemoteSortField.modified:
          cmp = a.modifiedAt.compareTo(b.modifiedAt);
      }
      if (cmp == 0) {
        cmp = a.path.toLowerCase().compareTo(b.path.toLowerCase());
      }
      return order == RemoteSortOrder.asc ? cmp : -cmp;
    });

    final foldersTotal = folderList.length;
    final entriesTotal = entries.length;
    final total = foldersTotal + entriesTotal;
    final pageFolders = <Map<String, dynamic>>[];
    final pageEntries = <Map<String, dynamic>>[];
    if (offset < total) {
      var remaining = limit;
      if (offset < foldersTotal) {
        final folderEnd = offset + remaining > foldersTotal
            ? foldersTotal
            : offset + remaining;
        for (var i = offset; i < folderEnd; i++) {
          pageFolders.add(folderList[i].toJson());
        }
        remaining -= folderEnd - offset;
      }
      if (remaining > 0) {
        final entryStart = offset <= foldersTotal ? 0 : offset - foldersTotal;
        final entryEnd = entryStart + remaining > entriesTotal
            ? entriesTotal
            : entryStart + remaining;
        for (var i = entryStart; i < entryEnd; i++) {
          pageEntries.add(_remoteFileJson(entries[i]));
        }
      }
    }
    final pageCount = pageFolders.length + pageEntries.length;
    final hasMore = offset + pageCount < total;
    return <String, dynamic>{
      'folder': folder,
      'folders': pageFolders,
      'entries': pageEntries,
      'total': total,
      'foldersTotal': foldersTotal,
      'entriesTotal': entriesTotal,
      'offset': offset,
      'limit': limit,
      'sort': sort.wireName,
      'order': order.wireName,
      'hasMore': hasMore,
      'nextCursor': hasMore ? offset + pageCount : null,
    };
  }

  Map<String, dynamic> _remoteFileJson(FileIndexEntry row) {
    return <String, dynamic>{
      'relativePath': row.relativePath,
      'category': row.category,
      'size': row.size,
      'modifiedAt': row.modifiedAt.toUtc().millisecondsSinceEpoch,
      'sha256': row.sha256,
    };
  }

  Future<FileIndexEntry?> _findRemoteRow(String relativePath) async {
    final normalized = relativePath.replaceAll('\\', '/');
    final rows = await _db.getAllIndexEntries();
    for (final row in rows) {
      if (row.syncState != SyncFileState.deleted.name &&
          row.relativePath.replaceAll('\\', '/') == normalized) {
        return row;
      }
    }
    return null;
  }

  Future<Map<String, dynamic>> _handleRemoteMkdir(
    Map<String, dynamic> params,
  ) async {
    final folder = _safeRemoteFolderOrNull(_paramString(params, 'folder'));
    if (folder == null) {
      return <String, dynamic>{'ok': false, 'error': 'Недопустимый путь папки'};
    }
    final rawName = _paramString(params, 'name').trim();
    if (rawName.isEmpty) {
      return <String, dynamic>{'ok': false, 'error': 'Не указано имя папки'};
    }
    if (!PathSanitizer.isSafeRelativePath(rawName)) {
      return <String, dynamic>{'ok': false, 'error': 'Недопустимое имя папки'};
    }
    final safeName = PathSanitizer.sanitizeFileName(rawName);
    if (safeName.isEmpty || safeName == 'unnamed') {
      return <String, dynamic>{'ok': false, 'error': 'Недопустимое имя папки'};
    }
    final root = await _scanner.resolveRootFolderPath();
    if (root.trim().isEmpty) {
      return <String, dynamic>{
        'ok': false,
        'error': 'Корневая папка не выбрана',
      };
    }
    final relativeParts = <String>[
      if (folder.isNotEmpty) ...folder.split('/'),
      safeName,
    ];
    final relativePath = relativeParts.join('/');
    if (_isProtectedRemoteFolder(relativePath)) {
      return <String, dynamic>{'ok': false, 'error': 'Недопустимое имя папки'};
    }
    final absolutePath = PathSanitizer.joinAbsolute(root, relativeParts);
    if (!_isRemotePathInsideRoot(root, absolutePath)) {
      return <String, dynamic>{'ok': false, 'error': 'Недопустимый путь папки'};
    }
    try {
      final dir = Directory(_ioPath(absolutePath));
      final file = File(_ioPath(absolutePath));
      if (await dir.exists() || await file.exists()) {
        return <String, dynamic>{'ok': false, 'error': 'Папка уже существует'};
      }
      await dir.create(recursive: true);
      await _log(
        category: FileCategory.custom.name,
        fileName: safeName,
        direction: 'remote',
        status: SyncLogStatus.success.name,
        message: 'Создана папка через удалённый проводник: $relativePath',
      );
      return <String, dynamic>{'ok': true, 'path': relativePath};
    } catch (error) {
      return <String, dynamic>{'ok': false, 'error': '$error'};
    }
  }

  Future<Map<String, dynamic>> _handleRemoteRename(
    Map<String, dynamic> params,
  ) async {
    final relativePath = _safeRemoteRelativePathOrNull(
      _paramString(params, 'relativePath'),
    );
    final rawName = _paramString(params, 'newName').trim();
    if (relativePath == null || rawName.isEmpty) {
      return <String, dynamic>{
        'ok': false,
        'error': relativePath == null
            ? 'Недопустимый путь файла'
            : 'Не указан файл или новое имя',
      };
    }
    final kind = _paramString(params, 'kind').trim().toLowerCase();
    if (kind == 'folder') {
      return _handleRemoteFolderRename(relativePath, rawName);
    }
    final row = await _findRemoteRow(relativePath);
    if (row == null) {
      if (kind.isEmpty) {
        final root = await _scanner.resolveRootFolderPath();
        if (root.trim().isNotEmpty) {
          final candidate = PathSanitizer.joinAbsolute(
            root,
            relativePath.split('/'),
          );
          if (_isRemotePathInsideRoot(root, candidate) &&
              await Directory(_ioPath(candidate)).exists()) {
            return _handleRemoteFolderRename(relativePath, rawName);
          }
        }
      }
      return <String, dynamic>{
        'ok': false,
        'error': 'Файл не найден в индексе',
      };
    }
    if (!PathSanitizer.isSafeRelativePath(rawName)) {
      return <String, dynamic>{'ok': false, 'error': 'Недопустимое имя файла'};
    }
    final safeName = PathSanitizer.sanitizeFileName(rawName);
    if (safeName.isEmpty || safeName == 'unnamed') {
      return <String, dynamic>{'ok': false, 'error': 'Недопустимое имя файла'};
    }
    final dirRelative = PathSanitizer.directoryOf(relativePath);
    final newRelative = dirRelative.isEmpty
        ? safeName
        : '$dirRelative/$safeName';
    if (newRelative == relativePath) {
      return <String, dynamic>{'ok': true, 'relativePath': relativePath};
    }
    final duplicate = await _db.findIndexEntry(newRelative, row.category);
    if (duplicate != null && duplicate.id != row.id) {
      return <String, dynamic>{
        'ok': false,
        'error': 'Файл с таким именем уже существует в индексе',
      };
    }
    final root = await _scanner.resolveRootFolderPath();
    if (root.trim().isEmpty) {
      return <String, dynamic>{
        'ok': false,
        'error': 'Корневая папка не выбрана',
      };
    }
    if (!_isRemotePathInsideRoot(root, row.absolutePath)) {
      return <String, dynamic>{'ok': false, 'error': 'Недопустимый путь файла'};
    }
    final source = File(_ioPath(row.absolutePath));
    if (!await source.exists()) {
      return <String, dynamic>{
        'ok': false,
        'error': 'Файл отсутствует на диске',
      };
    }
    final newAbsolute = p.join(p.dirname(row.absolutePath), safeName);
    if (!_isRemotePathInsideRoot(root, newAbsolute)) {
      return <String, dynamic>{'ok': false, 'error': 'Недопустимый путь файла'};
    }
    if (await File(_ioPath(newAbsolute)).exists()) {
      return <String, dynamic>{
        'ok': false,
        'error': 'Файл с таким именем уже существует',
      };
    }
    try {
      await source.rename(_ioPath(newAbsolute));
      await _db.renameIndexEntry(
        row.id,
        relativePath: newRelative,
        absolutePath: newAbsolute,
        category: row.category,
      );
      await _log(
        category: row.category,
        fileName: safeName,
        direction: 'remote',
        status: SyncLogStatus.success.name,
        message:
            'Файл переименован через удалённый проводник: $relativePath → $newRelative',
      );
      return <String, dynamic>{
        'ok': true,
        'relativePath': newRelative,
        'absolutePath': newAbsolute,
      };
    } catch (error) {
      return <String, dynamic>{'ok': false, 'error': '$error'};
    }
  }

  Future<Map<String, dynamic>> _handleRemoteFolderRename(
    String relativePath,
    String rawName,
  ) async {
    if (!PathSanitizer.isSafeRelativePath(rawName)) {
      return <String, dynamic>{'ok': false, 'error': 'Недопустимое имя папки'};
    }
    final safeName = PathSanitizer.sanitizeFileName(rawName);
    if (safeName.isEmpty || safeName == 'unnamed') {
      return <String, dynamic>{'ok': false, 'error': 'Недопустимое имя папки'};
    }
    final root = await _scanner.resolveRootFolderPath();
    if (root.trim().isEmpty) {
      return <String, dynamic>{
        'ok': false,
        'error': 'Корневая папка не выбрана',
      };
    }
    if (_isProtectedRemoteFolder(relativePath)) {
      return <String, dynamic>{'ok': false, 'error': 'Недопустимый путь папки'};
    }
    final sourcePath = PathSanitizer.joinAbsolute(
      root,
      relativePath.split('/'),
    );
    if (!_isRemotePathInsideRoot(root, sourcePath)) {
      return <String, dynamic>{'ok': false, 'error': 'Недопустимый путь папки'};
    }
    final parentRelative = PathSanitizer.directoryOf(relativePath);
    final newRelative = parentRelative.isEmpty
        ? safeName
        : '$parentRelative/$safeName';
    if (newRelative == relativePath) {
      return <String, dynamic>{'ok': true, 'relativePath': relativePath};
    }
    if (_isProtectedRemoteFolder(newRelative)) {
      return <String, dynamic>{'ok': false, 'error': 'Недопустимое имя папки'};
    }
    final targetPath = PathSanitizer.joinAbsolute(root, newRelative.split('/'));
    if (!_isRemotePathInsideRoot(root, targetPath)) {
      return <String, dynamic>{'ok': false, 'error': 'Недопустимый путь папки'};
    }
    try {
      if (await FileSystemEntity.isLink(sourcePath) ||
          await FileSystemEntity.isLink(targetPath)) {
        return <String, dynamic>{
          'ok': false,
          'error': 'Символические ссылки не поддерживаются',
        };
      }
      final sourceDir = Directory(_ioPath(sourcePath));
      if (!await sourceDir.exists()) {
        return <String, dynamic>{'ok': false, 'error': 'Папка не найдена'};
      }
      if (await Directory(_ioPath(targetPath)).exists() ||
          await File(_ioPath(targetPath)).exists()) {
        return <String, dynamic>{
          'ok': false,
          'error': 'Папка с таким именем уже существует',
        };
      }
      final allRows = await _db.getAllIndexEntries();
      final newPrefix = '$newRelative/';
      final oldPrefix = '$relativePath/';
      final affected = <FileIndexEntry>[];
      for (final row in allRows) {
        if (row.syncState == SyncFileState.deleted.name) {
          continue;
        }
        final rel = row.relativePath.replaceAll('\\', '/');
        if (rel == newRelative || rel.startsWith(newPrefix)) {
          return <String, dynamic>{
            'ok': false,
            'error': 'Папка с таким именем уже существует в индексе',
          };
        }
        if (rel == relativePath || rel.startsWith(oldPrefix)) {
          affected.add(row);
        }
      }
      await sourceDir.rename(_ioPath(targetPath));
      final updated =
          <({FileIndexEntry row, String oldRelative, String oldAbsolute})>[];
      try {
        for (final row in affected) {
          final oldRelative = row.relativePath.replaceAll('\\', '/');
          final suffix = oldRelative == relativePath
              ? ''
              : oldRelative.substring(oldPrefix.length);
          final newRel = suffix.isEmpty ? newRelative : '$newRelative/$suffix';
          final newAbsolute = PathSanitizer.joinAbsolute(
            root,
            newRel.split('/'),
          );
          updated.add((
            row: row,
            oldRelative: row.relativePath,
            oldAbsolute: row.absolutePath,
          ));
          await _db.renameIndexEntry(
            row.id,
            relativePath: newRel,
            absolutePath: newAbsolute,
            category: row.category,
          );
        }
      } catch (error) {
        for (final item in updated.reversed) {
          try {
            await _db.renameIndexEntry(
              item.row.id,
              relativePath: item.oldRelative,
              absolutePath: item.oldAbsolute,
              category: item.row.category,
            );
          } catch (_) {}
        }
        try {
          await Directory(_ioPath(targetPath)).rename(_ioPath(sourcePath));
        } catch (_) {}
        return <String, dynamic>{'ok': false, 'error': '$error'};
      }
      await _log(
        category: FileCategory.custom.name,
        fileName: safeName,
        direction: 'remote',
        status: SyncLogStatus.success.name,
        message:
            'Папка переименована через удалённый проводник: $relativePath → $newRelative',
      );
      return <String, dynamic>{
        'ok': true,
        'relativePath': newRelative,
        'absolutePath': targetPath,
        'movedEntries': affected.length,
      };
    } catch (error) {
      return <String, dynamic>{'ok': false, 'error': '$error'};
    }
  }

  Future<Map<String, dynamic>> _handleRemoteDelete(
    Map<String, dynamic> params,
  ) async {
    final relativePath = _safeRemoteRelativePathOrNull(
      _paramString(params, 'relativePath'),
    );
    if (relativePath == null) {
      return <String, dynamic>{'ok': false, 'error': 'Недопустимый путь файла'};
    }
    final kind = _paramString(params, 'kind').trim().toLowerCase();
    if (kind == 'folder') {
      return _handleRemoteFolderDelete(
        relativePath,
        recursive: params['recursive'] == true,
      );
    }
    final row = await _findRemoteRow(relativePath);
    if (row == null) {
      if (kind.isEmpty) {
        final root = await _scanner.resolveRootFolderPath();
        if (root.trim().isNotEmpty) {
          final candidate = PathSanitizer.joinAbsolute(
            root,
            relativePath.split('/'),
          );
          if (_isRemotePathInsideRoot(root, candidate) &&
              await Directory(_ioPath(candidate)).exists()) {
            return _handleRemoteFolderDelete(
              relativePath,
              recursive: params['recursive'] == true,
            );
          }
        }
      }
      return <String, dynamic>{
        'ok': false,
        'error': 'Файл не найден в индексе',
      };
    }
    final root = await _scanner.resolveRootFolderPath();
    if (root.trim().isEmpty) {
      return <String, dynamic>{
        'ok': false,
        'error': 'Корневая папка не выбрана',
      };
    }
    if (!_isRemotePathInsideRoot(root, row.absolutePath)) {
      return <String, dynamic>{'ok': false, 'error': 'Недопустимый путь файла'};
    }
    try {
      final absolute = row.absolutePath;
      final file = File(_ioPath(absolute));
      if (await file.exists()) {
        if (_localIsPc) {
          await _moveToTrash(absolute);
        } else {
          await file.delete();
        }
      }
      await _db.markIndexDeleted(row.id);
      await _log(
        category: row.category,
        fileName: PathSanitizer.fileNameOf(row.relativePath),
        direction: 'remote',
        status: SyncLogStatus.success.name,
        message:
            'Файл удалён через удалённый проводник: $relativePath${_localIsPc ? ' (перемещён в корзину версий)' : ''}',
      );
      return <String, dynamic>{'ok': true};
    } catch (error) {
      return <String, dynamic>{'ok': false, 'error': '$error'};
    }
  }

  Future<Map<String, dynamic>> _handleRemoteFolderDelete(
    String relativePath, {
    required bool recursive,
  }) async {
    if (_isProtectedRemoteFolder(relativePath)) {
      return <String, dynamic>{'ok': false, 'error': 'Недопустимый путь папки'};
    }
    final root = await _scanner.resolveRootFolderPath();
    if (root.trim().isEmpty) {
      return <String, dynamic>{
        'ok': false,
        'error': 'Корневая папка не выбрана',
      };
    }
    final sourcePath = PathSanitizer.joinAbsolute(
      root,
      relativePath.split('/'),
    );
    if (!_isRemotePathInsideRoot(root, sourcePath)) {
      return <String, dynamic>{'ok': false, 'error': 'Недопустимый путь папки'};
    }
    try {
      if (await FileSystemEntity.isLink(sourcePath)) {
        return <String, dynamic>{
          'ok': false,
          'error': 'Символические ссылки не поддерживаются',
        };
      }
      final sourceDir = Directory(_ioPath(sourcePath));
      if (!await sourceDir.exists()) {
        return <String, dynamic>{'ok': false, 'error': 'Папка не найдена'};
      }
      final allRows = await _db.getAllIndexEntries();
      final prefix = '$relativePath/';
      final affectedRows = <FileIndexEntry>[];
      for (final row in allRows) {
        if (row.syncState == SyncFileState.deleted.name ||
            row.syncState == SyncFileState.failed.name) {
          continue;
        }
        final rel = row.relativePath.replaceAll('\\', '/');
        if (rel == relativePath || rel.startsWith(prefix)) {
          affectedRows.add(row);
        }
      }
      var hasPhysicalChildren = false;
      await for (final _ in sourceDir.list(followLinks: false)) {
        hasPhysicalChildren = true;
        break;
      }
      final nonEmpty = hasPhysicalChildren || affectedRows.isNotEmpty;
      if (nonEmpty && !recursive) {
        return <String, dynamic>{
          'ok': false,
          'error': 'Папка не пуста. Подтвердите удаление со всем содержимым',
          'code': 'folder_not_empty',
        };
      }
      if (recursive && hasPhysicalChildren) {
        final files = <FileSystemEntity>[];
        final dirs = <Directory>[];
        await for (final entity in sourceDir.list(
          recursive: true,
          followLinks: false,
        )) {
          if (entity is Directory) {
            dirs.add(entity);
          } else {
            files.add(entity);
          }
        }
        for (final entity in files) {
          if (entity is Link) {
            await entity.delete();
            continue;
          }
          if (entity is File) {
            if (_localIsPc) {
              await _moveToTrash(
                PathSanitizer.stripWindowsLongPathPrefix(entity.path),
              );
            } else {
              await entity.delete();
            }
          }
        }
        dirs.sort((a, b) => b.path.length.compareTo(a.path.length));
        for (final dir in dirs) {
          if (await dir.exists()) {
            await dir.delete();
          }
        }
      }
      await sourceDir.delete();
      for (final row in affectedRows) {
        await _db.markIndexDeleted(row.id);
      }
      await _log(
        category: FileCategory.custom.name,
        fileName: PathSanitizer.fileNameOf(relativePath),
        direction: 'remote',
        status: SyncLogStatus.success.name,
        message:
            'Папка удалена через удалённый проводник: $relativePath${_localIsPc ? ' (содержимое перемещено в корзину версий)' : ''}',
      );
      return <String, dynamic>{
        'ok': true,
        'deletedEntries': affectedRows.length,
      };
    } catch (error) {
      return <String, dynamic>{'ok': false, 'error': '$error'};
    }
  }

  // ---------------------------------------------------------------------------
  // Проверка наличия файлов на ПК (для безопасной очистки телефона)
  // ---------------------------------------------------------------------------

  /// Запрашивает манифест сопряжённого устройства и возвращает SHA-256
  /// активных файлов (для подтверждения наличия копии перед очисткой).
  Future<Set<String>> fetchRemoteActiveHashes({
    Set<FileCategory> categories = const <FileCategory>{
      FileCategory.photos,
      FileCategory.screenshots,
      FileCategory.videos,
    },
  }) async {
    var connection = activeConnection;
    connection ??= (await _obtainConnection()).connection;
    final response = await connection.request(
      'manifest_request',
      params: <String, dynamic>{
        'categories': categories.map((category) => category.name).toList(),
      },
      timeout: const Duration(seconds: 20),
    );
    final result = <String>{};
    final rawEntries = response['entries'];
    if (rawEntries is List) {
      for (final raw in rawEntries) {
        if (raw is Map) {
          try {
            final entry = ManifestEntry.fromJson(
              Map<String, dynamic>.from(raw),
            );
            if (!entry.deleted && entry.sha256.isNotEmpty) {
              result.add(entry.sha256);
            }
          } catch (_) {
            // Повреждённая запись пропускается.
          }
        }
      }
    }
    return result;
  }
}
