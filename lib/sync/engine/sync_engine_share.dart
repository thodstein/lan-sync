part of 'sync_engine.dart';

/// «Поделиться» с Android: внеочередная отправка (part).
extension SyncEngineSharePart on SyncEngine {
  // ---------------------------------------------------------------------------
  // «Поделиться» с Android: мгновенная внеочередная отправка
  // ---------------------------------------------------------------------------

  /// Добавляет файлы из Share Intent в индекс и немедленно запускает синхронизацию.
  Future<int> handleSharedFiles(
    List<String> paths, {
    String? senderHint,
  }) async {
    if (paths.isEmpty) {
      return 0;
    }
    final supportDir = await getApplicationSupportDirectory();
    final inbox = Directory(p.join(supportDir.path, 'ShareInbox'));
    await inbox.create(recursive: true);
    var added = 0;
    for (final rawPath in paths) {
      final source = File(rawPath);
      if (!await source.exists()) {
        continue;
      }
      final originalName = PathSanitizer.sanitizeFileName(p.basename(rawPath));
      var classified = CategoryClassifier.classify(rawPath);
      if (!classified.isFileCategory) {
        classified = FileCategory.documents;
      }
      var targetName = originalName;
      var target = File(p.join(inbox.path, targetName));
      var counter = 1;
      while (await target.exists()) {
        targetName = '${counter}_$originalName';
        target = File(p.join(inbox.path, targetName));
        counter++;
      }
      await source.copy(target.path);
      try {
        final sourceStat = await source.stat();
        await target.setLastModified(sourceStat.modified);
      } catch (_) {}
      final stat = await target.stat();
      final sha256 = await _crypto.sha256File(target.path);
      final relativePath = 'ShareInbox/$targetName';
      await _db.upsertIndexEntry(
        relativePath: relativePath,
        absolutePath: target.path,
        category: classified.name,
        size: stat.size,
        modifiedAt: stat.modified.toUtc(),
        sha256: sha256,
        syncState: SyncFileState.pending.name,
        clearLastSyncedAt: true,
        originalRelativePath: rawPath,
      );
      added++;
    }
    if (added > 0) {
      await _log(
        category: 'custom',
        fileName: 'Поделиться',
        direction: 'share',
        status: SyncLogStatus.success.name,
        message:
            'Получено файлов через «Поделиться»: $added. Запуск внеочередной отправки${senderHint == null ? '' : ' ($senderHint)'}.',
      );
      unawaited(syncNow().catchError((Object _) {}));
    }
    return added;
  }

  /// Отправляет текст из Share Intent через LAN Clipboard (с внеочередным подключением).
  Future<void> handleSharedText(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      return;
    }
    final clipboard = _clipboardService;
    if (clipboard == null) {
      throw const SyncException('Сервис LAN Clipboard не инициализирован');
    }
    try {
      await clipboard.sendText(trimmed);
    } catch (_) {
      await syncNow();
      await clipboard.sendText(trimmed);
    }
    await _log(
      category: 'custom',
      fileName: 'Текст',
      direction: 'clipboard',
      status: SyncLogStatus.success.name,
      message: 'Текст из «Поделиться» отправлен на сопряжённое устройство',
    );
  }
}
