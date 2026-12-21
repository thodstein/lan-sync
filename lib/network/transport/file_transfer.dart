/// Потоковая чанковая передача файлов с докачкой (.part) и проверкой SHA-256.
library;

import 'dart:async';
import 'dart:io';

import '../../core/crypto/crypto_service.dart';
import '../../core/models/enums.dart';
import '../../core/utils/path_sanitizer.dart';
import 'protocol.dart';
import 'secure_connection.dart';

/// Результат успешного приёма файла.
class ReceivedFile {
  const ReceivedFile({
    required this.path,
    required this.size,
    required this.sha256,
    required this.resumedFromOffset,
  });

  final String path;
  final int size;
  final String sha256;
  final int resumedFromOffset;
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
    void Function(int sentBytes, int totalBytes, int chunkIndex)? onProgress,
  }) async {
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
      var offset = startIndex * chunkSize;
      for (var index = startIndex; index < totalChunks; index++) {
        await raf.setPosition(offset);
        final remaining = size - offset;
        final length = remaining < chunkSize ? remaining : chunkSize;
        final bytes = await raf.read(length);
        if (bytes.length != length) {
          throw FileTransferException(
            'Файл изменился во время передачи: прочитано ${bytes.length} из $length байт',
          );
        }
        final header = <String, dynamic>{
          'transferId': transferId,
          'index': index,
          'offset': offset,
          'length': bytes.length,
          'totalChunks': totalChunks,
          'sha256': sha256,
          'totalSize': size,
          'category': category.name,
          'fileName': PathSanitizer.fileNameOf(remoteRelativePath),
        };
        await connection.sendChunkFrame(header, bytes);
        offset += bytes.length;
        onProgress?.call(offset, size, index);
      }
      return <String, dynamic>{
        'ok': true,
        'sha256': sha256,
        'size': size,
        'totalChunks': totalChunks,
        'startOffset': alignedOffset,
        'chunksSent': totalChunks - startIndex,
      };
    } finally {
      await raf.close();
    }
  }
}

/// Приём файла с докачкой через `.part` и атомарным переименованием.
class FileTransferReceiver {
  FileTransferReceiver._();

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
    Future<void> Function()? beforeFinalize,
    void Function(int receivedBytes, int totalBytes, double speedBytesPerSecond)?
        onProgress,
  }) async {
    final target = File(targetAbsolutePath);
    final partFile = File(partialPath ?? '$targetAbsolutePath.part');
    await target.parent.create(recursive: true);
    await partFile.parent.create(recursive: true);

    var existingLength = await partFile.exists() ? await partFile.length() : 0;
    if (existingLength > expectedSize) {
      // Повреждённый или чужой .part — начинаем заново.
      existingLength = 0;
    }
    final alignedOffset = (existingLength ~/ chunkSize) * chunkSize;

    final raf = await partFile.open(mode: FileMode.append);
    try {
      await raf.truncate(alignedOffset);
      await raf.setPosition(alignedOffset);
    } catch (_) {
      await raf.close();
      rethrow;
    }

    var receivedBytes = alignedOffset;
    String? chunkError;
    final stopwatch = Stopwatch()..start();
    var lastProgressAt = 0;
    StreamSubscription<ChunkFrame>? subscription;

    subscription = connection.incomingChunks.listen(
      (frame) {
        if (frame.transferId != transferId) {
          return;
        }
        if (chunkError != null) {
          return;
        }
        if (frame.sha256 != expectedSha256) {
          chunkError = 'SHA-256 в заголовке чанка не совпадает с ожидаемым';
          return;
        }
        if (frame.offset != receivedBytes) {
          chunkError =
              'Неожиданное смещение чанка: ${frame.offset}, ожидалось $receivedBytes';
          return;
        }
        final declaredLength = (frame.header['length'] as num?)?.toInt();
        if (declaredLength != null && declaredLength != frame.data.length) {
          chunkError = 'Длина чанка не совпадает с заголовком';
          return;
        }
        try {
          raf.writeFromSync(frame.data);
        } catch (error) {
          chunkError = 'Ошибка записи .part: $error';
          return;
        }
        receivedBytes += frame.data.length;
        final nowMicros = stopwatch.elapsedMicroseconds;
        if (onProgress != null &&
            (receivedBytes >= expectedSize || nowMicros - lastProgressAt >= 100000)) {
          lastProgressAt = nowMicros;
          final seconds = nowMicros / 1000000.0;
          final speed = seconds > 0 ? receivedBytes / seconds : 0.0;
          onProgress(receivedBytes, expectedSize, speed);
        }
      },
      onError: (Object error) {
        chunkError ??= 'Ошибка потока чанков: $error';
      },
    );

    Map<String, dynamic> result;
    try {
      result = await connection.request(
        'file_pull',
        params: <String, dynamic>{
          'transferId': transferId,
          'sha256': expectedSha256,
          'category': category.name,
          'relativePath': remoteRelativePath,
          'offset': alignedOffset,
        },
        timeout: null,
      );
    } catch (_) {
      // Обрыв соединения: оставляем .part для докачки при следующем запуске.
      await subscription.cancel();
      try {
        await raf.flush();
        await raf.close();
      } catch (_) {}
      rethrow;
    }

    await subscription.cancel();
    await raf.flush();
    await raf.close();

    if (chunkError != null) {
      throw FileTransferException(chunkError!);
    }
    if (result['ok'] != true) {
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
      throw FileTransferException(
        'Размер собранного файла ($actualLength) не совпадает с ожидаемым ($expectedSize)',
      );
    }
    final actualSha = await crypto.sha256File(partFile.path);
    if (actualSha != expectedSha256) {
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

    return ReceivedFile(
      path: target.path,
      size: expectedSize,
      sha256: actualSha,
      resumedFromOffset: alignedOffset,
    );
  }
}

/// Приём файла, который инициатор отправляет сам (push): подписка на чанки
/// создаётся синхронно до возврата Future, чтобы ни один чанк не был потерян
/// между RPC `begin` и началом передачи. Используется для загрузки файлов на
/// удалённое устройство.
class FilePushReceiver {
  FilePushReceiver._();

  static Future<ReceivedFile> receive({
    required SecureConnection connection,
    required CryptoService crypto,
    required String transferId,
    required String expectedSha256,
    required int expectedSize,
    required String targetAbsolutePath,
    Future<void> Function()? beforeFinalize,
    void Function(int receivedBytes, int totalBytes, double speedBytesPerSecond)?
        onProgress,
    Duration timeout = const Duration(minutes: 5),
  }) {
    final target = File(targetAbsolutePath);
    final partFile = File('$targetAbsolutePath.part');
    target.parent.createSync(recursive: true);
    partFile.parent.createSync(recursive: true);
    final raf = partFile.openSync(mode: FileMode.write);
    final completer = Completer<void>();
    StreamSubscription<ChunkFrame>? subscription;
    Timer? timer;
    var receivedBytes = 0;
    final stopwatch = Stopwatch()..start();
    var lastProgressAt = 0;

    void fail(Object error) {
      if (completer.isCompleted) {
        return;
      }
      timer?.cancel();
      final sub = subscription;
      subscription = null;
      if (sub != null) {
        unawaited(sub.cancel());
      }
      try {
        raf.closeSync();
      } catch (_) {}
      completer.completeError(error);
    }

    void finish() {
      if (completer.isCompleted) {
        return;
      }
      timer?.cancel();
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

    timer = Timer(timeout, () {
      fail(const FileTransferException('Таймаут приёма загружаемого файла'));
    });
    subscription = connection.incomingChunks.listen(
      (frame) {
        if (frame.transferId != transferId || completer.isCompleted) {
          return;
        }
        if (frame.sha256 != expectedSha256) {
          fail(const FileTransferException(
            'SHA-256 в заголовке чанка не совпадает с ожидаемым',
          ));
          return;
        }
        if (frame.offset != receivedBytes) {
          fail(FileTransferException(
            'Неожиданное смещение чанка: ${frame.offset}, ожидалось $receivedBytes',
          ));
          return;
        }
        final declaredLength = (frame.header['length'] as num?)?.toInt();
        if (declaredLength != null && declaredLength != frame.data.length) {
          fail(const FileTransferException('Длина чанка не совпадает с заголовком'));
          return;
        }
        try {
          raf.writeFromSync(frame.data);
        } catch (error) {
          fail(FileTransferException('Ошибка записи .part: $error'));
          return;
        }
        receivedBytes += frame.data.length;
        if (receivedBytes > expectedSize) {
          fail(FileTransferException(
            'Получено больше данных, чем ожидалось ($receivedBytes > $expectedSize)',
          ));
          return;
        }
        final nowMicros = stopwatch.elapsedMicroseconds;
        if (onProgress != null &&
            (receivedBytes >= expectedSize || nowMicros - lastProgressAt >= 100000)) {
          lastProgressAt = nowMicros;
          final seconds = nowMicros / 1000000.0;
          final speed = seconds > 0 ? receivedBytes / seconds : 0.0;
          onProgress(receivedBytes, expectedSize, speed);
        }
        if (receivedBytes >= expectedSize) {
          finish();
        }
      },
      onError: (Object error) {
        fail(FileTransferException('Ошибка потока чанков: $error'));
      },
      onDone: () {
        if (!completer.isCompleted) {
          fail(const FileTransferException(
            'Соединение закрыто до завершения приёма файла',
          ));
        }
      },
    );
    if (expectedSize == 0) {
      finish();
    }

    return completer.future.then((_) async {
      final actualLength = await partFile.exists() ? await partFile.length() : -1;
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
