part of 'sync_engine.dart';

/// RPC-обработчики манифеста и отдачи файлов (part).
extension SyncEngineRpcPart on SyncEngine {
  // ---------------------------------------------------------------------------
  // RPC-обработчики: манифест и отдача файлов
  // ---------------------------------------------------------------------------

  Future<Map<String, dynamic>> _handleManifestRequest(
    Map<String, dynamic> params, {
    String? peerId,
  }) async {
    final requested = <String>{};
    final rawCategories = params['categories'];
    if (rawCategories is List) {
      for (final raw in rawCategories) {
        requested.add('$raw');
      }
    }
    final rules = await _rulesForPeer(peerId);
    final enabledCategories = <String>{
      for (final rule in rules)
        if (rule.enabled) rule.category,
    };
    final rows = await _db.getAllIndexEntries();
    final identity = await _crypto.loadOrCreateIdentity();
    final entries = <Map<String, dynamic>>[];
    final seenDeleted = <String>{};
    for (final row in rows) {
      if (!requested.contains(row.category) ||
          !enabledCategories.contains(row.category)) {
        continue;
      }
      final category = fileCategoryFromWire(row.category);
      if (!category.isFileCategory || row.sha256.isEmpty) {
        continue;
      }
      if (row.syncState == SyncFileState.deleted.name) {
        if (!seenDeleted.add('${row.category}|${row.sha256}')) {
          continue;
        }
        entries.add(
          ManifestEntry(
            relativePath: row.relativePath,
            category: category,
            size: row.size,
            modifiedAt: row.modifiedAt,
            sha256: row.sha256,
            deleted: true,
          ).toJson(),
        );
      } else if (row.syncState != SyncFileState.failed.name) {
        entries.add(
          ManifestEntry(
            relativePath: row.relativePath,
            category: category,
            size: row.size,
            modifiedAt: row.modifiedAt,
            sha256: row.sha256,
          ).toJson(),
        );
      }
    }
    return <String, dynamic>{
      'deviceId': identity.deviceId,
      'deviceName': _localName,
      'devicePlatform': _localPlatform,
      'entries': entries,
      'generatedAt': _clock().toUtc().millisecondsSinceEpoch,
    };
  }

  Future<Map<String, dynamic>> _handleFilePull(
    SecureConnection connection,
    Map<String, dynamic> params,
  ) async {
    final transferId = _paramString(params, 'transferId');
    if (transferId.isEmpty) {
      return <String, dynamic>{'ok': false, 'error': 'Не передан transferId'};
    }
    final sha256 = _paramString(params, 'sha256');
    if (sha256.isEmpty) {
      return <String, dynamic>{'ok': false, 'error': 'Не передан sha256'};
    }
    final category = fileCategoryFromWire(_paramString(params, 'category'));
    final relativePath = _paramString(params, 'relativePath');
    final offset = (params['offset'] as num?)?.toInt() ?? 0;
    final rawChunkSize = (params['chunkSize'] as num?)?.toInt();
    final requestedChunkSize =
        rawChunkSize != null &&
            rawChunkSize >= minTransferChunkSize &&
            rawChunkSize <= maxTransferChunkSize
        ? rawChunkSize
        : _crypto.chunkSize;
    final requestedCompress = params['compress'] != false;
    final delta = params['delta'] == true;
    final rawDeltaBlockSize = (params['deltaBlockSize'] as num?)?.toInt();
    final rawDeltaHashes = params['deltaHashes'];
    List<String>? deltaHashes;
    var deltaBlockSize = 256 * 1024;

    FileIndexEntry? row = await _db.findIndexEntry(relativePath, category.name);
    if (row == null ||
        row.sha256 != sha256 ||
        row.syncState == SyncFileState.deleted.name) {
      row =
          await _db.findActiveBySha(sha256, category: category.name) ??
          await _db.findActiveBySha(sha256);
    }
    if (row == null) {
      return <String, dynamic>{
        'ok': false,
        'error': 'Файл отсутствует в индексе отправителя',
      };
    }
    final file = File(_ioPath(row.absolutePath));
    if (!await file.exists()) {
      return <String, dynamic>{
        'ok': false,
        'error': 'Файл не найден на диске: ${row.relativePath}',
      };
    }
    final actualSize = await file.length();
    if (actualSize != row.size) {
      return <String, dynamic>{
        'ok': false,
        'error':
            'Размер файла изменился после индексации (ожидалось ${row.size}, фактически $actualSize)',
      };
    }
    // Валидация параметров дельты от пира: недопустимый размер блока или
    // завышенный список хешей не должен приводить к OOM/CPU-нагрузке —
    // в таком случае дельта игнорируется и выполняется полная передача.
    if (delta &&
        rawDeltaBlockSize != null &&
        rawDeltaBlockSize >= 64 * 1024 &&
        rawDeltaBlockSize <= 4 * 1024 * 1024 &&
        rawDeltaHashes is List &&
        rawDeltaHashes.length <= 1 << 20) {
      final expectedBlocks = actualSize <= 0
          ? 0
          : (actualSize + rawDeltaBlockSize - 1) ~/ rawDeltaBlockSize;
      if (expectedBlocks > 0 && rawDeltaHashes.length == expectedBlocks) {
        deltaBlockSize = rawDeltaBlockSize;
        deltaHashes = rawDeltaHashes
            .map((item) => '$item')
            .toList(growable: false);
      }
    }
    // Адаптивное сжатие: уже сжатые форматы не пережимаем gzip даже по запросу.
    final compress = shouldCompressFile(row.relativePath, requestedCompress);
    final control = TransferControl(transferId: transferId);
    _registerPullControl(connection, transferId, control);
    final categoryName = row.category;
    final remoteName = PathSanitizer.fileNameOf(row.relativePath);
    final direction = _localIsPc
        ? SyncDirection.pcToPhone.name
        : SyncDirection.phoneToPc.name;
    try {
      final result = await FileTransferSender.sendFile(
        connection: connection,
        transferId: transferId,
        file: file,
        remoteRelativePath: row.relativePath,
        category: category,
        sha256: sha256,
        size: row.size,
        startOffset: offset,
        chunkSize: requestedChunkSize,
        compress: compress,
        deltaBlockHashes: deltaHashes,
        deltaBlockSize: deltaBlockSize,
        control: control,
        onProgress: (sentBytes, totalBytes, chunkIndex) {
          _markControlActivity(control);
          _markCycleProgress();
        },
      );
      final deltaNote = result['deltaUsed'] == true
          ? ', дельта: переиспользовано ${_formatBytes((result['bytesReused'] as num?)?.toInt() ?? 0)}'
          : '';
      await _log(
        category: categoryName,
        fileName: remoteName,
        direction: direction,
        status: SyncLogStatus.success.name,
        message: 'Отправлен файл (${_formatBytes(row.size)})$deltaNote',
      );
      return result;
    } on FileTransferException catch (error) {
      await _log(
        category: categoryName,
        fileName: remoteName,
        direction: direction,
        status: SyncLogStatus.error.name,
        message: 'Ошибка отдачи файла: ${error.message}',
      );
      return <String, dynamic>{'ok': false, 'error': error.message};
    } on LanHandshakeException catch (error) {
      if (!connection.isClosed) {
        await _log(
          category: categoryName,
          fileName: remoteName,
          direction: direction,
          status: SyncLogStatus.error.name,
          message: 'Ошибка отдачи файла: ${error.message}',
        );
      }
      return <String, dynamic>{'ok': false, 'error': error.message};
    } finally {
      _unregisterPullControl(connection, transferId, control);
    }
  }

  String _paramString(Map<String, dynamic> params, String key) {
    final value = params[key];
    return value is String ? value : (value == null ? '' : '$value');
  }
}
