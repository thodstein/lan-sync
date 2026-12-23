/// Фоновые вычисления (SHA-256 файлов, хеши блоков, сжатие/распаковка
/// чанков) в отдельных изолятах, чтобы не блокировать UI-поток на больших
/// файлах и чанках.
library;

import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

/// Минимальный размер чанка, для которого сжатие/распаковка выполняется
/// в фоновом изоляте (меньшие чанки обрабатываются синхронно).
const int backgroundChunkIsolateThreshold = 1024 * 1024;

/// Минимальный размер файла, для которого SHA-256 считается в изоляте.
const int backgroundShaFileThreshold = 512 * 1024;

/// Минимальный размер файла, для которого хеши блоков считаются в изоляте.
const int backgroundBlockHashesThreshold = 1024 * 1024;

class _DigestSink implements Sink<crypto.Digest> {
  crypto.Digest? _value;

  crypto.Digest get value {
    final digest = _value;
    if (digest == null) {
      throw StateError('Поток хеширования не был завершён');
    }
    return digest;
  }

  @override
  void add(crypto.Digest data) {
    _value = data;
  }

  @override
  void close() {}
}

/// Потоковый SHA-256 файла (чтение порциями по [bufferSize] байт).
/// Топ-левельная функция для запуска через `Isolate.run`.
Future<String> sha256FileIsolated(String path, {int bufferSize = 65536}) async {
  final chunkBytes = bufferSize >= 1024 ? bufferSize : 65536;
  final file = File(path);
  final output = _DigestSink();
  final input = crypto.sha256.startChunkedConversion(output);
  final raf = await file.open(mode: FileMode.read);
  try {
    while (true) {
      final chunk = await raf.read(chunkBytes);
      if (chunk.isEmpty) {
        break;
      }
      input.add(chunk);
    }
    input.close();
    return output.value.toString();
  } catch (_) {
    try {
      input.close();
    } catch (_) {}
    rethrow;
  } finally {
    await raf.close();
  }
}

/// Вычисляет SHA-256 каждого блока файла (алгоритм совпадает с
/// `computeBlockHashes` в `transfer_tuning.dart`).
Future<List<String>> computeBlockHashesIsolated(
  String path,
  int blockSize,
) async {
  if (blockSize <= 0) {
    throw ArgumentError.value(blockSize, 'blockSize', 'должен быть > 0');
  }
  final hashes = <String>[];
  final raf = await File(path).open(mode: FileMode.read);
  try {
    while (true) {
      final block = await raf.read(blockSize);
      if (block.isEmpty) {
        break;
      }
      hashes.add(crypto.sha256.convert(block).toString());
      if (block.length < blockSize) {
        break;
      }
    }
  } finally {
    await raf.close();
  }
  return hashes;
}

/// gzip-сжатие чанка с тем же порогом выгоды 2%, что и `compressChunk`.
Future<({Uint8List data, bool compressed})> compressChunkIsolated(
  List<int> bytes,
) async {
  if (bytes.length < 64) {
    return (data: Uint8List.fromList(bytes), compressed: false);
  }
  try {
    final compressed = Uint8List.fromList(gzip.encode(bytes));
    // Небольшой запас: если выигрыш меньше 2%, отправляем исходные данные.
    if (compressed.length + compressed.length ~/ 50 >= bytes.length) {
      return (data: Uint8List.fromList(bytes), compressed: false);
    }
    return (data: compressed, compressed: true);
  } catch (_) {
    return (data: Uint8List.fromList(bytes), compressed: false);
  }
}

/// gzip-распаковка чанка (при повреждении выбрасывает [FormatException]).
Future<Uint8List> decompressChunkIsolated(List<int> bytes) async {
  return Uint8List.fromList(gzip.decode(bytes));
}

/// SHA-256 файла в фоновом изоляте.
Future<String> sha256FileInBackground(String path) {
  return Isolate.run(() => sha256FileIsolated(path));
}

/// Хеши блоков файла в фоновом изоляте.
Future<List<String>> computeBlockHashesInBackground(
  String path,
  int blockSize,
) {
  return Isolate.run(() => computeBlockHashesIsolated(path, blockSize));
}

/// Сжатие чанка в фоновом изоляте для крупных данных; мелкие данные
/// сжимаются синхронно, чтобы не тратить время на запуск изолята.
Future<({Uint8List data, bool compressed})> compressChunkInBackground(
  List<int> bytes,
) {
  if (bytes.length < backgroundChunkIsolateThreshold) {
    return compressChunkIsolated(bytes);
  }
  final payload = Uint8List.fromList(bytes);
  return Isolate.run(() => compressChunkIsolated(payload));
}

/// Распаковка чанка в фоновом изоляте для крупных данных.
Future<Uint8List> decompressChunkInBackground(List<int> bytes) {
  if (bytes.length < backgroundChunkIsolateThreshold) {
    return decompressChunkIsolated(bytes);
  }
  final payload = Uint8List.fromList(bytes);
  return Isolate.run(() => decompressChunkIsolated(payload));
}
