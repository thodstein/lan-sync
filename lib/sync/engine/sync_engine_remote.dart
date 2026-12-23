part of 'sync_engine.dart';

/// Удалённый проводник, офлайн-очередь и проверка файлов на ПК (part).
extension SyncEngineRemotePart on SyncEngine {
  // ---------------------------------------------------------------------------
  // Удалённый проводник: список файлов партнёра и скачивание по требованию
  // ---------------------------------------------------------------------------

  String _normalizeRemoteFolder(String raw) {
    final segments = PathSanitizer.splitRelativeSegments(raw)
        .map(PathSanitizer.sanitizeFileName)
        .toList(growable: false);
    return segments.join('/');
  }

  Future<Map<String, dynamic>> _handleRemoteList(
    Map<String, dynamic> params, {
    String? peerId,
  }) async {
    final query = _paramString(params, 'query').trim().toLowerCase();
    final categoryFilter = _paramString(params, 'category').trim();
    final hasFolder = params.containsKey('folder');
    final folder = _normalizeRemoteFolder(_paramString(params, 'folder'));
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
    matching.sort((a, b) => b.modifiedAt.compareTo(a.modifiedAt));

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

    final folders = <String, ({int count, DateTime modifiedAt})>{};
    final entries = <Map<String, dynamic>>[];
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
        folders[childPath] = (
          count: (existing?.count ?? 0) + 1,
          modifiedAt:
              existing == null || row.modifiedAt.isAfter(existing.modifiedAt)
              ? row.modifiedAt
              : existing.modifiedAt,
        );
      } else if (remainder.isNotEmpty) {
        entries.add(_remoteFileJson(row));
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
            folders.putIfAbsent(
              childPath,
              () => (count: 0, modifiedAt: _clock()),
            );
          }
        }
      }
    } catch (_) {
      // Физический каталог недоступен — показываем только индекс.
    }
    final folderList =
        folders.entries
            .map(
              (entry) => <String, dynamic>{
                'path': entry.key,
                'name': entry.key.contains('/')
                    ? entry.key.substring(entry.key.lastIndexOf('/') + 1)
                    : entry.key,
                'count': entry.value.count,
                'modifiedAt': entry.value.modifiedAt
                    .toUtc()
                    .millisecondsSinceEpoch,
              },
            )
            .toList()
          ..sort(
            (a, b) => '${a['name']}'.toLowerCase().compareTo(
              '${b['name']}'.toLowerCase(),
            ),
          );
    if (entries.length > 1000) {
      entries.removeRange(1000, entries.length);
    }
    return <String, dynamic>{
      'folder': folder,
      'folders': folderList,
      'entries': entries,
      'total': folderList.length + entries.length,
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

  /// Запрашивает содержимое папки на сопряжённом устройстве.
  Future<RemoteListing> browseRemoteDirectory({
    String? peerId,
    String folder = '',
    String query = '',
    String? category,
  }) async {
    final connection = await _ensureServiceConnection(peerId: peerId);
    final response = await connection.request(
      'remote_list',
      params: <String, dynamic>{
        'folder': _normalizeRemoteFolder(folder),
        'query': query.trim(),
        'category': category ?? '',
      },
      timeout: const Duration(seconds: 20),
    );
    final entries = <RemoteFileEntry>[];
    final rawEntries = response['entries'];
    if (rawEntries is List) {
      for (final item in rawEntries) {
        if (item is Map) {
          try {
            final entry = RemoteFileEntry.fromJson(
              Map<String, dynamic>.from(item),
            );
            if (entry.relativePath.isNotEmpty && entry.sha256.isNotEmpty) {
              entries.add(entry);
            }
          } catch (_) {
            // Повреждённая запись пропускается.
          }
        }
      }
    }
    final folders = <RemoteFolderEntry>[];
    final rawFolders = response['folders'];
    if (rawFolders is List) {
      for (final item in rawFolders) {
        if (item is Map) {
          try {
            final folderEntry = RemoteFolderEntry.fromJson(
              Map<String, dynamic>.from(item),
            );
            if (folderEntry.path.isNotEmpty) {
              folders.add(folderEntry);
            }
          } catch (_) {}
        }
      }
    }
    return RemoteListing(
      entries: entries,
      folders: folders,
      total:
          (response['total'] as num?)?.toInt() ??
          entries.length + folders.length,
    );
  }

  /// Запрашивает список файлов на сопряжённом устройстве (плоский список).
  Future<List<RemoteFileEntry>> browseRemoteFiles({
    String? peerId,
    String query = '',
    String? category,
  }) async {
    final connection = await _ensureServiceConnection(peerId: peerId);
    final response = await connection.request(
      'remote_list',
      params: <String, dynamic>{
        'query': query.trim(),
        'category': category ?? '',
      },
      timeout: const Duration(seconds: 20),
    );
    final result = <RemoteFileEntry>[];
    final raw = response['entries'];
    if (raw is List) {
      for (final item in raw) {
        if (item is Map) {
          try {
            final entry = RemoteFileEntry.fromJson(
              Map<String, dynamic>.from(item),
            );
            if (entry.relativePath.isNotEmpty && entry.sha256.isNotEmpty) {
              result.add(entry);
            }
          } catch (_) {
            // Повреждённая запись пропускается.
          }
        }
      }
    }
    return result;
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
    final folder = _normalizeRemoteFolder(_paramString(params, 'folder'));
    final rawName = _paramString(params, 'name').trim();
    if (rawName.isEmpty) {
      return <String, dynamic>{'ok': false, 'error': 'Не указано имя папки'};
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
    final absolutePath = PathSanitizer.joinAbsolute(root, relativeParts);
    try {
      final dir = Directory(_ioPath(absolutePath));
      if (await dir.exists()) {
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
    final relativePath = _paramString(
      params,
      'relativePath',
    ).replaceAll('\\', '/');
    final rawName = _paramString(params, 'newName').trim();
    if (relativePath.isEmpty || rawName.isEmpty) {
      return <String, dynamic>{
        'ok': false,
        'error': 'Не указан файл или новое имя',
      };
    }
    final row = await _findRemoteRow(relativePath);
    if (row == null) {
      return <String, dynamic>{
        'ok': false,
        'error': 'Файл не найден в индексе',
      };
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
    final source = File(_ioPath(row.absolutePath));
    if (!await source.exists()) {
      return <String, dynamic>{
        'ok': false,
        'error': 'Файл отсутствует на диске',
      };
    }
    final newAbsolute = p.join(p.dirname(row.absolutePath), safeName);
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

  Future<Map<String, dynamic>> _handleRemoteDelete(
    Map<String, dynamic> params,
  ) async {
    final relativePath = _paramString(
      params,
      'relativePath',
    ).replaceAll('\\', '/');
    if (relativePath.isEmpty) {
      return <String, dynamic>{'ok': false, 'error': 'Не указан файл'};
    }
    final row = await _findRemoteRow(relativePath);
    if (row == null) {
      return <String, dynamic>{
        'ok': false,
        'error': 'Файл не найден в индексе',
      };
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

  /// Создаёт папку на сопряжённом устройстве через удалённый проводник.
  Future<String> createRemoteFolder({
    required String parentFolder,
    required String name,
    String? peerId,
  }) async {
    final connection = await _ensureServiceConnection(peerId: peerId);
    final response = await connection.request(
      'remote_mkdir',
      params: <String, dynamic>{'folder': parentFolder, 'name': name},
      timeout: const Duration(seconds: 15),
    );
    if (response['ok'] != true) {
      throw SyncException('${response['error'] ?? 'Не удалось создать папку'}');
    }
    return '${response['path'] ?? name}';
  }

  /// Переименовывает файл на сопряжённом устройстве.
  Future<String> renameRemoteEntry({
    required RemoteFileEntry entry,
    required String newName,
    String? peerId,
  }) async {
    final connection = await _ensureServiceConnection(peerId: peerId);
    final response = await connection.request(
      'remote_rename',
      params: <String, dynamic>{
        'relativePath': entry.relativePath,
        'newName': newName,
      },
      timeout: const Duration(seconds: 15),
    );
    if (response['ok'] != true) {
      throw SyncException(
        '${response['error'] ?? 'Не удалось переименовать файл'}',
      );
    }
    return '${response['relativePath'] ?? entry.relativePath}';
  }

  /// Удаляет файл на сопряжённом устройстве (на ПК — в корзину версий).
  Future<void> deleteRemoteEntry(
    RemoteFileEntry entry, {
    String? peerId,
  }) async {
    final connection = await _ensureServiceConnection(peerId: peerId);
    final response = await connection.request(
      'remote_delete',
      params: <String, dynamic>{'relativePath': entry.relativePath},
      timeout: const Duration(seconds: 15),
    );
    if (response['ok'] != true) {
      throw SyncException('${response['error'] ?? 'Не удалось удалить файл'}');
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
