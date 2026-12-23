/// Потоковая чанковая передача файлов с докачкой (.part), дельта-синхронизацией
/// блоками, сжатием чанков и проверкой SHA-256.
library;

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart' as crypto;

import '../../core/crypto/crypto_service.dart';
import '../../core/models/enums.dart';
import '../../core/utils/background_tasks.dart';
import '../../core/utils/path_sanitizer.dart';
import 'protocol.dart';
import 'secure_connection.dart';
import 'transfer_tuning.dart';

/// Результат успешного приёма файла.
class ReceivedFile {
  const ReceivedFile({
    required this.path,
    required this.size,
    required this.sha256,
    required this.resumedFromOffset,
    this.deltaSkippedBlocks = 0,
    this.deltaReusedBytes = 0,
  });

  final String path;
  final int size;
  final String sha256;
  final int resumedFromOffset;

  /// Количество блоков, переиспользованных из локальной версии (дельта).
  final int deltaSkippedBlocks;

  /// Сколько байт не пришлось передавать по сети благодаря дельте.
  final int deltaReusedBytes;
}

/// Текст ошибки при отмене передачи пользователем.
const String _transferCancelledMessage = 'Передача отменена';

/// Кооперативное управление одной передачей: пауза и отмена.
class TransferControl {
  TransferControl({this.transferId});

  /// Идентификатор передачи (для диагностики).
  final String? transferId;
  final Completer<void> _cancelCompleter = Completer<void>();
  bool _paused = false;
  bool _cancelled = false;
  Completer<void>? _resumeCompleter;

  bool get isPaused => _paused;
  bool get isCancelled => _cancelled;

  /// Завершается при отмене передачи (позволяет прервать ожидания).
  Future<void> get whenCancelled => _cancelCompleter.future;

  /// Ставит передачу на паузу.
  void pause() {
    if (_cancelled || _paused) {
      return;
    }
    _paused = true;
    _resumeCompleter ??= Completer<void>();
  }

  /// Снимает паузу. Безопасно вызывать без активной паузы.
  void resume() {
    if (!_paused) {
      return;
    }
    _paused = false;
    final completer = _resumeCompleter;
    _resumeCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }

  /// Отменяет передачу и снимает паузу, чтобы ожидающие не зависли.
  void cancel() {
    if (_cancelled) {
      return;
    }
    _cancelled = true;
    _paused = false;
    final completer = _resumeCompleter;
    _resumeCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
    if (!_cancelCompleter.isCompleted) {
      _cancelCompleter.complete();
    }
  }

  /// Ждёт снятия паузы; бросает [FileTransferException], если отменено.
  Future<void> waitIfPaused() async {
    while (_paused && !_cancelled) {
      final completer = _resumeCompleter ??= Completer<void>();
      await completer.future;
    }
    throwIfCancelled();
  }

  /// Бросает [FileTransferException], если передача отменена.
  void throwIfCancelled() {
    if (_cancelled) {
      throw const FileTransferException(_transferCancelledMessage);
    }
  }
}

/// Отправка файла по защищённому соединению (вызывается на стороне-источнике).
class FileTransferSender {
  FileTransferSender._();

  static Future<Map<String, dynamic>> sendFile({
    required SecureConnection connection,
    required String transferId,
    required File file,
    required String remoteRelativePath,
    required FileCategory category,
    required String sha256,
    required int size,
    int startOffset = 0,
    int chunkSize = CryptoService.defaultChunkSize,
    bool compress = true,
    List<String>? deltaBlockHashes,
    int deltaBlockSize = defaultDeltaBlockSize,
    void Function(int sentBytes, int totalBytes, int chunkIndex)? onProgress,
    TransferControl? control,
  }) async {
    if (control != null) {
      control.throwIfCancelled();
      await control.waitIfPaused();
      control.throwIfCancelled();
    }
    var alignedOffset = startOffset < 0 ? 0 : startOffset;
    alignedOffset = (alignedOffset ~/ chunkSize) * chunkSize;
    if (alignedOffset > size) {
      alignedOffset = 0;
    }
    final totalChunks = size <= 0 ? 0 : (size + chunkSize - 1) ~/ chunkSize;
    var startIndex = size <= 0 ? 0 : alignedOffset ~/ chunkSize;
    if (startIndex > totalChunks) {
      startIndex = totalChunks;
    }
    final raf = await file.open(mode: FileMode.read);
    try {
      // Адаптивное сжатие: уже сжатые форматы (фото/видео/архивы/PDF и т.п.)
      // повторно не сжимаем, даже если сжатие включено в настройках.
      final compressFile = shouldCompressFile(
        remoteRelativePath.isNotEmpty ? remoteRelativePath : file.path,
        compress,
      );
      final ranges = <({int index, int offset, int length})>[];
      final safeBlockSize =
          deltaBlockSize >= 64 * 1024 && deltaBlockSize <= 4 * 1024 * 1024
          ? deltaBlockSize
          : 0;
      final safeHashes =
          safeBlockSize > 0 &&
              deltaBlockHashes != null &&
              deltaBlockHashes.length <= 1 << 20
          ? deltaBlockHashes
          : null;
      final expectedBlocks = safeBlockSize > 0
          ? blockCountForSize(size, safeBlockSize)
          : 0;
      final useDelta =
          safeHashes != null && size > 0 && safeHashes.length == expectedBlocks;
      var skippedBlocks = 0;
      var bytesReused = 0;
      var deltaTotalBytes = 0;
      if (useDelta) {
        var covered = 0;
        for (var block = 0; block < expectedBlocks; block++) {
          if (control != null) {
            control.throwIfCancelled();
            await control.waitIfPaused();
          }
          final blockOffset = block * safeBlockSize;
          final blockLength = math.min(safeBlockSize, size - blockOffset);
          await raf.setPosition(blockOffset);
          final blockBytes = await raf.read(blockLength);
          if (blockBytes.length != blockLength) {
            throw FileTransferException(
              'Файл изменился во время передачи: прочитано ${blockBytes.length} из $blockLength байт',
            );
          }
          final blockHash = crypto.sha256.convert(blockBytes).toString();
          covered += blockLength;
          if (blockHash == safeHashes[block]) {
            skippedBlocks++;
            bytesReused += blockLength;
            onProgress?.call(covered, size, blockOffset ~/ chunkSize);
            continue;
          }
          var inner = 0;
          while (inner < blockLength) {
            final length = math.min(chunkSize, blockLength - inner);
            final offset = blockOffset + inner;
            ranges.add((
              index: offset ~/ chunkSize,
              offset: offset,
              length: length,
            ));
            deltaTotalBytes += length;
            inner += length;
          }
        }
      } else {
        var offset = startIndex * chunkSize;
        for (var index = startIndex; index < totalChunks; index++) {
          final remaining = size - offset;
          final length = remaining < chunkSize ? remaining : chunkSize;
          ranges.add((index: index, offset: offset, length: length));
          offset += length;
        }
      }

      var bytesSent = 0;
      for (final range in ranges) {
        if (control != null) {
          control.throwIfCancelled();
          await control.waitIfPaused();
          control.throwIfCancelled();
        }
        await raf.setPosition(range.offset);
        final bytes = await raf.read(range.length);
        if (bytes.length != range.length) {
          throw FileTransferException(
            'Файл изменился во время передачи: прочитано ${bytes.length} из ${range.length} байт',
          );
        }
        final header = <String, dynamic>{
          'transferId': transferId,
          'index': range.index,
          'offset': range.offset,
          'length': bytes.length,
          'totalChunks': totalChunks,
          'sha256': sha256,
          'totalSize': size,
          'category': category.name,
          'fileName': PathSanitizer.fileNameOf(remoteRelativePath),
        };
        if (useDelta) {
          header['delta'] = true;
          header['deltaTotalBytes'] = deltaTotalBytes;
        }
        var payload = bytes;
        if (compressFile) {
          if (bytes.length >= backgroundChunkIsolateThreshold) {
            final result = await compressChunkInBackground(bytes);
            if (result.compressed) {
              payload = result.data;
              header['encoding'] = 'gzip';
            }
          } else {
            final result = compressChunk(bytes);
            if (result.compressed) {
              payload = result.data;
              header['encoding'] = 'gzip';
            }
          }
        }
        await connection.sendChunkFrame(header, payload);
        bytesSent += bytes.length;
        final done = useDelta
            ? (bytesReused + bytesSent).clamp(0, size)
            : range.offset + bytes.length;
        onProgress?.call(done, size, range.index);
      }
      return <String, dynamic>{
        'ok': true,
        'sha256': sha256,
        'size': size,
        'totalChunks': totalChunks,
        'startOffset': useDelta ? 0 : alignedOffset,
        'chunksSent': ranges.length,
        'deltaUsed': useDelta,
        'skippedBlocks': skippedBlocks,
        'bytesReused': bytesReused,
        'bytesSent': bytesSent,
      };
    } finally {
      await raf.close();
    }
  }
}

/// Приём файла с докачкой через `.part`, дельта-блоками и атомарным
/// переименованием.
class FileTransferReceiver {
  FileTransferReceiver._();

  /// Максимальный объём кадров, буферизуемых в памяти во время паузы (32 МБ).
  /// При превышении приём завершается ошибкой, чтобы не копить данные бесконечно.
  static int maxPausedBufferBytes = 32 * 1024 * 1024;

  static Future<ReceivedFile> receive({
    required SecureConnection connection,
    required CryptoService crypto,
    required String transferId,
    required String remoteRelativePath,
    required FileCategory category,
    required String expectedSha256,
    required int expectedSize,
    required String targetAbsolutePath,
    String? partialPath,
    int chunkSize = CryptoService.defaultChunkSize,
    bool allowDelta = true,
    bool compress = true,
    int deltaBlockSize = defaultDeltaBlockSize,
    bool adaptiveChunk = false,
    Future<void> Function()? beforeFinalize,
    void Function(
      int receivedBytes,
      int totalBytes,
      double speedBytesPerSecond,
    )?
    onProgress,
    TransferControl? control,
  }) async {
    final target = File(targetAbsolutePath);
    final partFile = File(partialPath ?? '$targetAbsolutePath.part');
    var tryDelta = allowDelta && expectedSize > 0 && deltaBlockSize > 0;
    if (tryDelta) {
      final partHasData =
          await partFile.exists() && await partFile.length() > 0;
      if (partHasData) {
        tryDelta = false;
      } else if (!await target.exists() ||
          await target.length() != expectedSize) {
        tryDelta = false;
      }
    }
    if (tryDelta) {
      try {
        return await _receiveInternal(
          connection: connection,
          crypto: crypto,
          transferId: transferId,
          remoteRelativePath: remoteRelativePath,
          category: category,
          expectedSha256: expectedSha256,
          expectedSize: expectedSize,
          target: target,
          partFile: partFile,
          chunkSize: chunkSize,
          compress: compress,
          deltaBlockSize: deltaBlockSize,
          useDelta: true,
          adaptiveChunk: adaptiveChunk,
          beforeFinalize: beforeFinalize,
          onProgress: onProgress,
          control: control,
        );
      } on FileTransferException catch (error) {
        if (control?.isCancelled == true ||
            error.message == _transferCancelledMessage ||
            error.message.contains('Буфер паузы переполнен')) {
          rethrow;
        }
        // Дельта не сошлась по контрольной сумме — .part удалён, повторяем
        // обычной полной передачей с докачкой.
        if (await partFile.exists()) {
          try {
            await partFile.delete();
          } catch (_) {}
        }
      }
    }
    return _receiveInternal(
      connection: connection,
      crypto: crypto,
      transferId: transferId,
      remoteRelativePath: remoteRelativePath,
      category: category,
      expectedSha256: expectedSha256,
      expectedSize: expectedSize,
      target: target,
      partFile: partFile,
      chunkSize: chunkSize,
      compress: compress,
      deltaBlockSize: deltaBlockSize,
      useDelta: false,
      adaptiveChunk: adaptiveChunk,
      beforeFinalize: beforeFinalize,
      onProgress: onProgress,
      control: control,
    );
  }

  static Future<ReceivedFile> _receiveInternal({
    required SecureConnection connection,
    required CryptoService crypto,
    required String transferId,
    required String remoteRelativePath,
    required FileCategory category,
    required String expectedSha256,
    required int expectedSize,
    required File target,
    required File partFile,
    required int chunkSize,
    required bool compress,
    required int deltaBlockSize,
    required bool useDelta,
    required bool adaptiveChunk,
    Future<void> Function()? beforeFinalize,
    void Function(
      int receivedBytes,
      int totalBytes,
      double speedBytesPerSecond,
    )?
    onProgress,
    TransferControl? control,
  }) async {
    if (control != null) {
      control.throwIfCancelled();
      await control.waitIfPaused();
      control.throwIfCancelled();
    }
    await target.parent.create(recursive: true);
    await partFile.parent.create(recursive: true);

    List<String>? deltaHashes;
    int alignedOffset;
    var effectiveChunkSize = chunkSize > 0 ? chunkSize : crypto.chunkSize;
    if (effectiveChunkSize <= 0) {
      effectiveChunkSize = CryptoService.defaultChunkSize;
    }
    if (useDelta) {
      await target.copy(partFile.path);
      deltaHashes = await computeBlockHashes(partFile, deltaBlockSize);
      alignedOffset = 0;
    } else {
      var existingLength = await partFile.exists()
          ? await partFile.length()
          : 0;
      if (existingLength > expectedSize) {
        // Повреждённый или чужой .part — начинаем заново.
        existingLength = 0;
      }
      if (existingLength > 0 && adaptiveChunk) {
        // Возобновление адаптивной передачи идёт по базовой сетке
        // crypto.chunkSize: это совместимо со старыми версиями и исключает
        // рассинхрон смещений, если предыдущая попытка использовала
        // адаптивный чанк.
        effectiveChunkSize = crypto.chunkSize > 0
            ? crypto.chunkSize
            : effectiveChunkSize;
      }
      alignedOffset =
          (existingLength ~/ effectiveChunkSize) * effectiveChunkSize;
    }

    final raf = await partFile.open(mode: FileMode.append);
    try {
      if (useDelta) {
        await raf.setPosition(0);
      } else {
        await raf.truncate(alignedOffset);
        await raf.setPosition(alignedOffset);
      }
    } catch (_) {
      await raf.close();
      rethrow;
    }

    var receivedBytes = useDelta ? 0 : alignedOffset;
    var deltaWireBytes = 0;
    int? deltaTotalBytes;
    String? chunkError;
    final stopwatch = Stopwatch()..start();
    var lastProgressAt = 0;
    final pendingFrames = <ChunkFrame>[];
    var pendingBytes = 0;
    final abortProcess = Completer<void>();
    var processingFrames = false;
    StreamSubscription<ChunkFrame>? subscription;

    Future<void> handleFrame(ChunkFrame frame) async {
      if (chunkError != null) {
        return;
      }
      if (frame.sha256 != expectedSha256) {
        chunkError = 'SHA-256 в заголовке чанка не совпадает с ожидаемым';
        return;
      }
      var payload = frame.data;
      if (frame.header['encoding'] == 'gzip') {
        try {
          final declared = (frame.header['length'] as num?)?.toInt();
          if (frame.data.length >= backgroundChunkIsolateThreshold ||
              (declared != null &&
                  declared >= backgroundChunkIsolateThreshold)) {
            payload = await decompressChunkInBackground(frame.data);
          } else {
            payload = decompressChunk(frame.data);
          }
        } catch (_) {
          chunkError ??= 'Не удалось распаковать сжатый чанк';
          return;
        }
        if (chunkError != null) {
          return;
        }
      }
      final declaredLength = (frame.header['length'] as num?)?.toInt();
      if (declaredLength != null && declaredLength != payload.length) {
        chunkError = 'Длина чанка не совпадает с заголовком';
        return;
      }
      if (useDelta) {
        final headerTotal = (frame.header['deltaTotalBytes'] as num?)?.toInt();
        if (headerTotal != null && headerTotal >= 0) {
          deltaTotalBytes = headerTotal;
        }
        if (frame.offset < 0 || frame.offset + payload.length > expectedSize) {
          chunkError = 'Чанк дельты выходит за пределы файла';
          return;
        }
        try {
          raf.setPositionSync(frame.offset);
          raf.writeFromSync(payload);
        } catch (error) {
          chunkError = 'Ошибка записи .part: $error';
          return;
        }
        deltaWireBytes += payload.length;
        final totalWire = deltaTotalBytes ?? 0;
        // Переиспользованные блоки считаются прогрессом сразу; по сети
        // передаётся только разница (totalWire), поэтому прогресс =
        // reusedBytes + уже принятые байты дельты.
        final virtualReceived = totalWire > 0
            ? (expectedSize - totalWire + deltaWireBytes.clamp(0, totalWire))
                  .clamp(0, expectedSize)
            : 0;
        final nowMicros = stopwatch.elapsedMicroseconds;
        if (onProgress != null &&
            (nowMicros - lastProgressAt >= 100000 ||
                deltaWireBytes >= totalWire)) {
          lastProgressAt = nowMicros;
          final seconds = nowMicros / 1000000.0;
          final speed = seconds > 0 ? deltaWireBytes / seconds : 0.0;
          onProgress(virtualReceived, expectedSize, speed);
        }
        return;
      }
      if (frame.offset != receivedBytes) {
        chunkError =
            'Неожиданное смещение чанка: ${frame.offset}, ожидалось $receivedBytes';
        return;
      }
      try {
        raf.writeFromSync(payload);
      } catch (error) {
        chunkError = 'Ошибка записи .part: $error';
        return;
      }
      receivedBytes += payload.length;
      if (receivedBytes > expectedSize) {
        chunkError =
            'Получено больше данных, чем ожидалось ($receivedBytes > $expectedSize)';
        return;
      }
      final nowMicros = stopwatch.elapsedMicroseconds;
      if (onProgress != null &&
          (receivedBytes >= expectedSize ||
              nowMicros - lastProgressAt >= 100000)) {
        lastProgressAt = nowMicros;
        final seconds = nowMicros / 1000000.0;
        final speed = seconds > 0 ? receivedBytes / seconds : 0.0;
        onProgress(receivedBytes, expectedSize, speed);
      }
    }

    Future<void> processFrames() async {
      if (processingFrames) {
        return;
      }
      processingFrames = true;
      try {
        while (pendingFrames.isNotEmpty) {
          if (chunkError != null) {
            pendingFrames.clear();
            pendingBytes = 0;
            break;
          }
          if (control != null) {
            try {
              control.throwIfCancelled();
              await Future.any<void>(<Future<void>>[
                control.waitIfPaused(),
                abortProcess.future,
              ]);
              if (abortProcess.isCompleted) {
                pendingFrames.clear();
                pendingBytes = 0;
                break;
              }
              control.throwIfCancelled();
            } on FileTransferException catch (error) {
              chunkError ??= error.message;
              pendingFrames.clear();
              pendingBytes = 0;
              break;
            }
          }
          final frame = pendingFrames.removeAt(0);
          pendingBytes -= frame.data.length;
          if (pendingBytes < 0) {
            pendingBytes = 0;
          }
          await handleFrame(frame);
        }
      } finally {
        processingFrames = false;
        if (pendingFrames.isNotEmpty && chunkError == null) {
          unawaited(processFrames());
        }
      }
    }

    subscription = connection.incomingChunks.listen(
      (frame) {
        if (frame.transferId != transferId) {
          return;
        }
        if (chunkError != null) {
          return;
        }
        final paused = control?.isPaused == true;
        pendingFrames.add(frame);
        pendingBytes += frame.data.length;
        if (paused && pendingBytes > maxPausedBufferBytes) {
          // Буфер паузы переполнен: не копим кадры бесконечно, а завершаем
          // приём ошибкой (абонент должен снять паузу/повторить передачу).
          chunkError = 'Буфер паузы переполнен — передача остановлена';
          pendingFrames.clear();
          pendingBytes = 0;
          if (!abortProcess.isCompleted) {
            abortProcess.complete();
          }
          unawaited(subscription?.cancel());
          return;
        }
        if (!processingFrames) {
          unawaited(processFrames());
        }
      },
      onError: (Object error) {
        chunkError ??= 'Ошибка потока чанков: $error';
      },
    );

    if (control != null) {
      try {
        control.throwIfCancelled();
        await control.waitIfPaused();
        control.throwIfCancelled();
      } on FileTransferException {
        await subscription.cancel();
        try {
          await raf.flush();
          await raf.close();
        } catch (_) {}
        if (useDelta) {
          try {
            await partFile.delete();
          } catch (_) {}
        }
        rethrow;
      }
    }
    Map<String, dynamic> result;
    try {
      final requestFuture = connection.request(
        'file_pull',
        params: <String, dynamic>{
          'transferId': transferId,
          'sha256': expectedSha256,
          'category': category.name,
          'relativePath': remoteRelativePath,
          'offset': alignedOffset,
          'chunkSize': effectiveChunkSize,
          'compress': compress,
          if (useDelta && deltaHashes != null) ...<String, dynamic>{
            'delta': true,
            'deltaBlockSize': deltaBlockSize,
            'deltaHashes': deltaHashes,
          },
        },
        timeout: null,
      );
      if (control == null) {
        result = await requestFuture;
      } else {
        // Поздняя ошибка requestFuture после гонки не должна стать unhandled.
        unawaited(requestFuture.then<void>((_) {}, onError: (Object _) {}));
        result = await Future.any<Map<String, dynamic>>(
          <Future<Map<String, dynamic>>>[
            requestFuture,
            control.whenCancelled.then<Map<String, dynamic>>((_) {
              throw const FileTransferException(_transferCancelledMessage);
            }),
            abortProcess.future.then<Map<String, dynamic>>((_) {
              throw FileTransferException(chunkError ?? 'Приём файла прерван');
            }),
          ],
        );
      }
    } catch (_) {
      // Обрыв соединения или отмена: оставляем .part для докачки при следующем запуске.
      pendingFrames.clear();
      pendingBytes = 0;
      if (!abortProcess.isCompleted) {
        abortProcess.complete();
      }
      await subscription.cancel();
      try {
        await raf.flush();
        await raf.close();
      } catch (_) {}
      if (useDelta) {
        try {
          await partFile.delete();
        } catch (_) {}
      }
      rethrow;
    }

    if (control != null && chunkError == null) {
      if (control.isPaused) {
        try {
          await control.waitIfPaused();
        } on FileTransferException catch (error) {
          chunkError ??= error.message;
        }
      }
    }
    while (processingFrames || pendingFrames.isNotEmpty) {
      await Future<void>.delayed(Duration.zero);
    }
    await subscription.cancel();
    try {
      await raf.flush();
      await raf.close();
    } catch (_) {}

    if (chunkError != null) {
      if (useDelta) {
        try {
          await partFile.delete();
        } catch (_) {}
      }
      throw FileTransferException(chunkError!);
    }
    if (control != null) {
      control.throwIfCancelled();
    }
    if (result['ok'] != true) {
      if (useDelta) {
        try {
          await partFile.delete();
        } catch (_) {}
      }
      throw FileTransferException(
        'Отправитель не подтвердил передачу: ${result['error'] ?? result}',
      );
    }
    final remoteSize = (result['size'] as num?)?.toInt();
    if (remoteSize != null && remoteSize != expectedSize) {
      throw FileTransferException(
        'Размер файла у отправителя ($remoteSize) не совпадает с ожидаемым ($expectedSize)',
      );
    }
    final actualLength = await partFile.exists() ? await partFile.length() : -1;
    if (actualLength != expectedSize) {
      if (useDelta) {
        try {
          await partFile.delete();
        } catch (_) {}
      }
      throw FileTransferException(
        'Размер собранного файла ($actualLength) не совпадает с ожидаемым ($expectedSize)',
      );
    }
    final actualSha = await crypto.sha256File(partFile.path);
    if (actualSha.toLowerCase() != expectedSha256.toLowerCase()) {
      // Повреждённые данные нельзя использовать для докачки — удаляем .part.
      await partFile.delete();
      throw const FileTransferException(
        'Контрольная сумма SHA-256 собранного файла не совпадает',
      );
    }

    // Перед финализацией вызывающая сторона может сохранить старую версию в корзину.
    if (beforeFinalize != null) {
      await beforeFinalize();
    }

    // Атомарное перемещение в целевую папку (на Windows rename не перезаписывает файл).
    try {
      if (await target.exists()) {
        await target.delete();
      }
      await partFile.rename(target.path);
    } on FileSystemException {
      await partFile.copy(target.path);
      await partFile.delete();
    }

    final skippedBlocks = (result['skippedBlocks'] as num?)?.toInt() ?? 0;
    final bytesReused = (result['bytesReused'] as num?)?.toInt() ?? 0;
    if (useDelta && onProgress != null) {
      final seconds = stopwatch.elapsedMicroseconds / 1000000.0;
      onProgress(
        expectedSize,
        expectedSize,
        seconds > 0 ? math.max(deltaWireBytes, bytesReused) / seconds : 0.0,
      );
    }
    return ReceivedFile(
      path: target.path,
      size: expectedSize,
      sha256: actualSha,
      resumedFromOffset: useDelta ? 0 : alignedOffset,
      deltaSkippedBlocks: skippedBlocks,
      deltaReusedBytes: bytesReused,
    );
  }
}

/// Приём файла, который инициатор отправляет сам (push): подписка на чанки
/// создаётся синхронно до возврата Future, чтобы ни один чанк не был потерян
/// между RPC `begin` и началом передачи. Используется для загрузки файлов на
/// удалённое устройство.
class FilePushReceiver {
  FilePushReceiver._();

  /// Максимальный объём кадров, буферизуемых в памяти во время паузы (32 МБ).
  /// При превышении приём завершается ошибкой, чтобы не копить данные бесконечно.
  static int maxPauseBufferBytes = 32 * 1024 * 1024;

  /// Псевдоним для единообразия с [FileTransferReceiver.maxPausedBufferBytes].
  static int get maxPausedBufferBytes => maxPauseBufferBytes;
  static set maxPausedBufferBytes(int value) => maxPauseBufferBytes = value;

  static Future<ReceivedFile> receive({
    required SecureConnection connection,
    required CryptoService crypto,
    required String transferId,
    required String expectedSha256,
    required int expectedSize,
    required String targetAbsolutePath,
    Future<void> Function()? beforeFinalize,
    void Function(
      int receivedBytes,
      int totalBytes,
      double speedBytesPerSecond,
    )?
    onProgress,
    Duration timeout = const Duration(minutes: 5),
    TransferControl? control,
  }) {
    if (control != null && control.isCancelled) {
      return Future<ReceivedFile>.error(
        const FileTransferException(_transferCancelledMessage),
      );
    }
    final target = File(targetAbsolutePath);
    final partFile = File('$targetAbsolutePath.part');
    target.parent.createSync(recursive: true);
    partFile.parent.createSync(recursive: true);
    final raf = partFile.openSync(mode: FileMode.write);
    final completer = Completer<void>();
    StreamSubscription<ChunkFrame>? subscription;
    Timer? timer;
    var receivedBytes = 0;
    var controlPaused = false;
    var pauseWaitInFlight = false;
    final pausedFrames = <ChunkFrame>[];
    var pausedBytes = 0;
    final pendingFrames = <ChunkFrame>[];
    var processingFrames = false;
    final stopwatch = Stopwatch()..start();
    var lastProgressAt = 0;

    void fail(Object error) {
      if (completer.isCompleted) {
        return;
      }
      timer?.cancel();
      pausedFrames.clear();
      pausedBytes = 0;
      pendingFrames.clear();
      final sub = subscription;
      subscription = null;
      if (sub != null) {
        unawaited(sub.cancel());
      }
      try {
        raf.closeSync();
      } catch (_) {}
      try {
        if (partFile.existsSync()) {
          partFile.deleteSync();
        }
      } catch (_) {}
      completer.completeError(error);
    }

    void finish() {
      if (completer.isCompleted) {
        return;
      }
      timer?.cancel();
      pausedFrames.clear();
      pausedBytes = 0;
      pendingFrames.clear();
      final sub = subscription;
      subscription = null;
      if (sub != null) {
        unawaited(sub.cancel());
      }
      try {
        raf.flushSync();
        raf.closeSync();
      } catch (error) {
        completer.completeError(
          FileTransferException('Ошибка завершения записи .part: $error'),
        );
        return;
      }
      completer.complete();
    }

    // Idle-тайм-аут: сбрасывается на каждом принятом чанке, поэтому долгие
    // загрузки с прогрессом не обрываются, а зависшие — завершаются.
    void resetIdleTimer() {
      timer?.cancel();
      timer = Timer(timeout, () {
        fail(FileTransferException('Таймаут приёма загружаемого файла'));
      });
    }

    Future<void> handleFrame(ChunkFrame frame) async {
      if (completer.isCompleted) {
        return;
      }
      if (!controlPaused) {
        resetIdleTimer();
      }
      if (frame.sha256 != expectedSha256) {
        fail(
          const FileTransferException(
            'SHA-256 в заголовке чанка не совпадает с ожидаемым',
          ),
        );
        return;
      }
      if (frame.offset != receivedBytes) {
        fail(
          FileTransferException(
            'Неожиданное смещение чанка: ${frame.offset}, ожидалось $receivedBytes',
          ),
        );
        return;
      }
      var payload = frame.data;
      if (frame.header['encoding'] == 'gzip') {
        try {
          final declared = (frame.header['length'] as num?)?.toInt();
          if (frame.data.length >= backgroundChunkIsolateThreshold ||
              (declared != null &&
                  declared >= backgroundChunkIsolateThreshold)) {
            payload = await decompressChunkInBackground(frame.data);
          } else {
            payload = decompressChunk(frame.data);
          }
        } catch (_) {
          fail(
            const FileTransferException('Не удалось распаковать сжатый чанк'),
          );
          return;
        }
        if (completer.isCompleted) {
          return;
        }
      }
      final declaredLength = (frame.header['length'] as num?)?.toInt();
      if (declaredLength != null && declaredLength != payload.length) {
        fail(
          const FileTransferException('Длина чанка не совпадает с заголовком'),
        );
        return;
      }
      try {
        raf.writeFromSync(payload);
      } catch (error) {
        fail(FileTransferException('Ошибка записи .part: $error'));
        return;
      }
      receivedBytes += payload.length;
      if (receivedBytes > expectedSize) {
        fail(
          FileTransferException(
            'Получено больше данных, чем ожидалось ($receivedBytes > $expectedSize)',
          ),
        );
        return;
      }
      final nowMicros = stopwatch.elapsedMicroseconds;
      if (onProgress != null &&
          (receivedBytes >= expectedSize ||
              nowMicros - lastProgressAt >= 100000)) {
        lastProgressAt = nowMicros;
        final seconds = nowMicros / 1000000.0;
        final speed = seconds > 0 ? receivedBytes / seconds : 0.0;
        onProgress(receivedBytes, expectedSize, speed);
      }
      if (receivedBytes >= expectedSize) {
        finish();
      }
    }

    Future<void> processFrames() async {
      if (processingFrames) {
        return;
      }
      processingFrames = true;
      try {
        while (!completer.isCompleted && !controlPaused) {
          final ChunkFrame frame;
          if (pausedFrames.isNotEmpty) {
            frame = pausedFrames.removeAt(0);
            pausedBytes -= frame.data.length;
            if (pausedBytes < 0) {
              pausedBytes = 0;
            }
          } else if (pendingFrames.isNotEmpty) {
            frame = pendingFrames.removeAt(0);
          } else {
            break;
          }
          await handleFrame(frame);
        }
      } finally {
        processingFrames = false;
        if (!completer.isCompleted &&
            !controlPaused &&
            (pausedFrames.isNotEmpty || pendingFrames.isNotEmpty)) {
          unawaited(processFrames());
        }
      }
    }

    // Переводит приём в режим паузы: подписка остаётся активной, но кадры
    // складываются в локальную очередь pausedFrames (с ограничением объёма).
    // При возобновлении очередь обрабатывается в исходном порядке.
    void enterPauseIfNeeded() {
      final ctrl = control;
      if (ctrl == null || controlPaused) {
        return;
      }
      if (ctrl.isCancelled) {
        fail(const FileTransferException(_transferCancelledMessage));
        return;
      }
      if (!ctrl.isPaused) {
        return;
      }
      controlPaused = true;
      timer?.cancel();
      if (pauseWaitInFlight) {
        return;
      }
      pauseWaitInFlight = true;
      unawaited(
        ctrl.waitIfPaused().then(
          (_) {
            pauseWaitInFlight = false;
            if (completer.isCompleted) {
              return;
            }
            controlPaused = false;
            if (expectedSize == 0 &&
                pausedFrames.isEmpty &&
                pendingFrames.isEmpty) {
              finish();
              return;
            }
            resetIdleTimer();
            if (pausedFrames.isNotEmpty || pendingFrames.isNotEmpty) {
              unawaited(processFrames());
            }
          },
          onError: (Object _) {
            pauseWaitInFlight = false;
            controlPaused = false;
            fail(const FileTransferException(_transferCancelledMessage));
          },
        ),
      );
    }

    void enqueueFrame(ChunkFrame frame) {
      final ctrl = control;
      if (controlPaused || (ctrl != null && ctrl.isPaused)) {
        pausedFrames.add(frame);
        pausedBytes += frame.data.length;
        if (pausedBytes > maxPauseBufferBytes) {
          fail(
            const FileTransferException(
              'Буфер паузы переполнен — передача остановлена',
            ),
          );
        }
        return;
      }
      pendingFrames.add(frame);
      if (!processingFrames) {
        unawaited(processFrames());
      }
    }

    resetIdleTimer();
    subscription = connection.incomingChunks.listen(
      (frame) {
        if (frame.transferId != transferId || completer.isCompleted) {
          return;
        }
        enterPauseIfNeeded();
        if (completer.isCompleted) {
          return;
        }
        enqueueFrame(frame);
      },
      onError: (Object error) {
        fail(FileTransferException('Ошибка потока чанков: $error'));
      },
      onDone: () {
        if (!completer.isCompleted) {
          fail(
            const FileTransferException(
              'Соединение закрыто до завершения приёма файла',
            ),
          );
        }
      },
    );
    if (control != null) {
      unawaited(
        control.whenCancelled.then((_) {
          if (!completer.isCompleted) {
            controlPaused = false;
            fail(const FileTransferException(_transferCancelledMessage));
          }
        }),
      );
      enterPauseIfNeeded();
    }
    if (expectedSize == 0 &&
        !controlPaused &&
        pausedFrames.isEmpty &&
        pendingFrames.isEmpty) {
      finish();
    }

    return completer.future.then((_) async {
      final actualLength = await partFile.exists()
          ? await partFile.length()
          : -1;
      if (actualLength != expectedSize) {
        try {
          await partFile.delete();
        } catch (_) {}
        throw FileTransferException(
          'Размер собранного файла ($actualLength) не совпадает с ожидаемым ($expectedSize)',
        );
      }
      final actualSha = await crypto.sha256File(partFile.path);
      if (expectedSha256.isNotEmpty &&
          actualSha.toLowerCase() != expectedSha256.toLowerCase()) {
        try {
          await partFile.delete();
        } catch (_) {}
        throw const FileTransferException(
          'Контрольная сумма SHA-256 собранного файла не совпадает',
        );
      }
      if (beforeFinalize != null) {
        await beforeFinalize();
      }
      try {
        if (await target.exists()) {
          await target.delete();
        }
        await partFile.rename(target.path);
      } on FileSystemException {
        await partFile.copy(target.path);
        await partFile.delete();
      }
      return ReceivedFile(
        path: target.path,
        size: expectedSize,
        sha256: actualSha,
        resumedFromOffset: 0,
      );
    });
  }
}
