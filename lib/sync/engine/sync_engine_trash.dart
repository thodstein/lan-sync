part of 'sync_engine.dart';

/// Локальная корзина версий .lansync_trash (машина времени, part).
extension SyncEngineTrashPart on SyncEngine {
  // ---------------------------------------------------------------------------
  // Локальная корзина версий .lansync_trash (ПК)
  // ---------------------------------------------------------------------------

  /// Путь к скрытой корзине версий на ПК.
  Future<String?> trashDirectoryPath() async {
    if (!_localIsPc) {
      return null;
    }
    final root = await _scanner.resolveRootFolderPath();
    if (root.isEmpty) {
      return null;
    }
    return p.join(root, '.lansync_trash');
  }

  Future<String?> _moveToTrash(String absolutePath) async {
    if (!_localIsPc) {
      return null;
    }
    final source = File(_ioPath(absolutePath));
    if (!await source.exists()) {
      return null;
    }
    final root = await _scanner.resolveRootFolderPath();
    if (root.isEmpty) {
      return null;
    }
    final trashPath = p.join(root, '.lansync_trash');
    final normalizedTrash = p.normalize(trashPath).toLowerCase();
    final normalizedSource = p.normalize(absolutePath).toLowerCase();
    if (normalizedSource.startsWith(normalizedTrash)) {
      return null;
    }
    final trashDir = Directory(_ioPath(trashPath));
    await trashDir.create(recursive: true);
    // Сохраняем исходный путь относительно корневой папки внутри пакета-каталога
    // .lansync_trash/<timestamp>/<relativePath>, чтобы файл можно было восстановить
    // на прежнее место (см. listTrashItems / restoreTrashItem).
    var relativeFromRoot = p.relative(absolutePath, from: root);
    if (relativeFromRoot.startsWith('..') || p.isAbsolute(relativeFromRoot)) {
      relativeFromRoot = p.basename(absolutePath);
    }
    final safeSegments = PathSanitizer.sanitizeRelativePath(
      relativeFromRoot.replaceAll('\\', '/'),
    ).sanitizedPath.split('/');
    final stamp = _clock().millisecondsSinceEpoch;
    var batchPath = p.join(trashDir.path, '$stamp');
    var counter = 1;
    while (await Directory(batchPath).exists()) {
      batchPath = p.join(trashDir.path, '${stamp}_$counter');
      counter++;
    }
    final target = File(p.joinAll(<String>[batchPath, ...safeSegments]));
    await target.parent.create(recursive: true);
    try {
      await source.rename(target.path);
    } on FileSystemException {
      await source.copy(target.path);
      await source.delete();
    }
    return target.path;
  }

  /// Список файлов в локальной корзине версий .lansync_trash (только ПК).
  Future<List<TrashItem>> listTrashItems({int limit = 300}) async {
    if (!_localIsPc) {
      return const <TrashItem>[];
    }
    final root = await _scanner.resolveRootFolderPath();
    if (root.isEmpty) {
      return const <TrashItem>[];
    }
    final trashDir = Directory(_ioPath(p.join(root, '.lansync_trash')));
    if (!await trashDir.exists()) {
      return const <TrashItem>[];
    }
    final items = <TrashItem>[];
    try {
      await for (final batchEntity in trashDir.list(followLinks: false)) {
        if (batchEntity is Directory) {
          final batchName = p.basename(
            PathSanitizer.stripWindowsLongPathPrefix(batchEntity.path),
          );
          final stamp = int.tryParse(batchName.split('_').first);
          final DateTime deletedAt;
          if (stamp != null && stamp > 0) {
            deletedAt = DateTime.fromMillisecondsSinceEpoch(stamp);
          } else {
            deletedAt = (await batchEntity.stat()).modified;
          }
          await for (final entity in batchEntity.list(
            recursive: true,
            followLinks: false,
          )) {
            if (entity is! File) {
              continue;
            }
            try {
              final entityPath = PathSanitizer.stripWindowsLongPathPrefix(
                entity.path,
              );
              final batchPath = PathSanitizer.stripWindowsLongPathPrefix(
                batchEntity.path,
              );
              final relative = p.relative(entityPath, from: batchPath);
              final stat = await entity.stat();
              items.add(
                TrashItem(
                  batchName: batchName,
                  relativePath: relative.replaceAll('\\', '/'),
                  size: stat.size,
                  deletedAt: deletedAt,
                  originalPath: p.join(root, relative),
                ),
              );
            } catch (_) {
              // Отдельный повреждённый элемент корзины пропускаем.
            }
          }
        } else if (batchEntity is File) {
          // Файл старого плоского формата: восстановление в [Корень]/Restored.
          try {
            final stat = await batchEntity.stat();
            final name = p.basename(
              PathSanitizer.stripWindowsLongPathPrefix(batchEntity.path),
            );
            items.add(
              TrashItem(
                batchName: '',
                relativePath: name,
                size: stat.size,
                deletedAt: stat.modified,
                originalPath: p.join(root, 'Restored', name),
                legacy: true,
              ),
            );
          } catch (_) {}
        }
      }
    } catch (_) {
      // Корзина недоступна — возвращаем то, что успели прочитать.
    }
    items.sort((a, b) => b.deletedAt.compareTo(a.deletedAt));
    if (items.length > limit) {
      return items.sublist(0, limit);
    }
    return items;
  }

  /// Возвращает абсолютный путь к файлу конкретной версии в .lansync_trash
  /// (для предпросмотра в «Машине времени»).
  Future<String> trashItemFilePath(TrashItem item) async {
    final root = await _scanner.resolveRootFolderPath();
    if (root.isEmpty) {
      throw const SyncException('Не выбрана корневая папка ПК');
    }
    final trashPath = p.join(root, '.lansync_trash');
    final String path;
    if (item.legacy || item.batchName.isEmpty) {
      path = p.join(trashPath, item.relativePath);
    } else {
      path = p.joinAll(<String>[
        trashPath,
        item.batchName,
        ...item.relativePath.split('/'),
      ]);
    }
    final file = File(_ioPath(path));
    if (!await file.exists()) {
      throw const SyncException('Файл уже отсутствует в корзине');
    }
    return path;
  }

  /// Восстанавливает файл из .lansync_trash на исходное место (или в Restored/
  /// для старого формата). При занятом пути создаётся копия с суффиксом конфликта.
  Future<String> restoreTrashItem(TrashItem item) async {
    if (!_localIsPc) {
      throw const SyncException(
        'Восстановление из корзины доступно только на ПК',
      );
    }
    final root = await _scanner.resolveRootFolderPath();
    if (root.isEmpty) {
      throw const SyncException('Не выбрана корневая папка ПК');
    }
    final trashPath = p.join(root, '.lansync_trash');
    final File source;
    final String targetOriginal;
    if (item.legacy || item.batchName.isEmpty) {
      source = File(_ioPath(p.join(trashPath, item.relativePath)));
      targetOriginal = p.join(root, 'Restored', item.relativePath);
    } else {
      final batchDir = p.join(trashPath, item.batchName);
      source = File(
        _ioPath(p.joinAll(<String>[batchDir, ...item.relativePath.split('/')])),
      );
      targetOriginal = p.joinAll(<String>[
        root,
        ...item.relativePath.split('/'),
      ]);
    }
    if (!await source.exists()) {
      throw const SyncException('Файл уже отсутствует в корзине');
    }
    var targetPath = targetOriginal;
    if (await File(_ioPath(targetPath)).exists()) {
      final conflictName = PathSanitizer.sanitizeFileName(
        PathSanitizer.conflictFileName(
          p.basename(targetPath),
          'Restored',
          _clock().toLocal(),
        ),
      );
      targetPath = p.join(p.dirname(targetPath), conflictName);
    }
    final targetFile = File(_ioPath(targetPath));
    await targetFile.parent.create(recursive: true);
    try {
      await source.rename(targetFile.path);
    } on FileSystemException {
      await source.copy(targetFile.path);
      await source.delete();
    }
    if (!item.legacy && item.batchName.isNotEmpty) {
      try {
        final batchDir = Directory(_ioPath(p.join(trashPath, item.batchName)));
        if (await batchDir.exists() && await batchDir.list().isEmpty) {
          await batchDir.delete();
        }
      } catch (_) {
        // Пустой каталог-пакет удалится при следующей очистке корзины.
      }
    }
    await _log(
      category: 'system',
      fileName: PathSanitizer.fileNameOf(targetPath),
      direction: 'local',
      status: SyncLogStatus.success.name,
      message: 'Файл восстановлен из .lansync_trash: $targetPath',
    );
    return targetPath;
  }

  /// Удаляет из .lansync_trash файлы старше срока хранения (14/30 дней).
  Future<int> cleanupTrash() async {
    if (!_localIsPc) {
      return 0;
    }
    final trashPath = await trashDirectoryPath();
    if (trashPath == null) {
      return 0;
    }
    final dir = Directory(_ioPath(trashPath));
    if (!await dir.exists()) {
      return 0;
    }
    final settings = await _db.getSettings();
    final cutoff = _clock().subtract(
      Duration(days: settings.trashRetentionDays),
    );
    var removed = 0;
    try {
      await for (final entity in dir.list(followLinks: false)) {
        try {
          final stat = await entity.stat();
          if (stat.modified.toUtc().isBefore(cutoff.toUtc())) {
            await entity.delete(recursive: entity is Directory);
            removed++;
          }
        } catch (_) {
          // Отдельные занятые файлы пропускаем до следующего запуска.
        }
      }
    } catch (_) {
      // Корзина недоступна — не мешаем синхронизации.
    }
    return removed;
  }
}
