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

/// Общий пул фоновых вычислений: ограничивает число одновременно работающих
/// изолятов при параллельных передачах и массовом хешировании.
final BackgroundWorkerPool sharedBackgroundPool = BackgroundWorkerPool(
  concurrency: 4,
  maxQueue: 256,
);

/// SHA-256 файла в фоновом изоляте.
Future<String> sha256FileInBackground(String path) {
  return sharedBackgroundPool.run(() => sha256FileIsolated(path));
}

/// Хеши блоков файла в фоновом изоляте.
Future<List<String>> computeBlockHashesInBackground(
  String path,
  int blockSize,
) {
  return sharedBackgroundPool.run(
    () => computeBlockHashesIsolated(path, blockSize),
  );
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
  return sharedBackgroundPool.run(() => compressChunkIsolated(payload));
}

/// Распаковка чанка в фоновом изоляте для крупных данных.
Future<Uint8List> decompressChunkInBackground(List<int> bytes) {
  if (bytes.length < backgroundChunkIsolateThreshold) {
    return decompressChunkIsolated(bytes);
  }
  final payload = Uint8List.fromList(bytes);
  return sharedBackgroundPool.run(() => decompressChunkIsolated(payload));
}

/// Адаптивный размер чанка передачи.
///
/// Цель — около 0,5 с на один чанк при известной скорости, с ограничением
/// [minChunk]..[maxChunk] и разумным минимумом для небольших файлов.
/// При неизвестной/нулевой скорости возвращается 256 КБ (или размер файла,
/// если он меньше).
int adaptiveChunkSize({
  required int totalBytes,
  required double speedBytesPerSec,
  int minChunk = 64 * 1024,
  int maxChunk = 4 * 1024 * 1024,
}) {
  final lower = minChunk < 1024 ? 1024 : minChunk;
  final upper = maxChunk < lower ? lower : maxChunk;
  var target = 256 * 1024;
  if (speedBytesPerSec.isFinite && speedBytesPerSec > 0) {
    target = (speedBytesPerSec * 0.5).round();
  }
  var result = target.clamp(lower, upper);
  if (totalBytes > 0 && totalBytes < result) {
    result = totalBytes < lower ? totalBytes : totalBytes;
  }
  if (result <= 0) {
    return lower;
  }
  return result;
}

/// Небольшой пул фоновых задач: ограничивает число одновременно работающих
/// `Isolate.run` и очередь ожидания, чтобы не перегружать CPU/память при
/// массовом хешировании и сжатии.
class BackgroundWorkerPool {
  BackgroundWorkerPool({int concurrency = 2, this.maxQueue = 64})
    : assert(concurrency > 0),
      _concurrency = concurrency;

  final int _concurrency;
  final int maxQueue;
  int _active = 0;
  bool _closed = false;
  final List<Completer<void>> _waiters = <Completer<void>>[];

  int get activeTasks => _active;
  int get waitingTasks => _waiters.length;
  bool get isClosed => _closed;

  /// Запускает [task] в изоляте с учётом лимита параллелизма.
  ///
  /// Если очередь ожидания переполнена — бросает [StateError].
  Future<T> run<T>(Future<T> Function() task) async {
    if (_closed) {
      throw StateError('Пул фоновых задач закрыт');
    }
    if (_active >= _concurrency) {
      if (_waiters.length >= maxQueue) {
        throw StateError('Очередь фоновых задач переполнена');
      }
      final completer = Completer<void>();
      _waiters.add(completer);
      await completer.future;
      if (_closed) {
        throw StateError('Пул фоновых задач закрыт');
      }
    }
    _active++;
    try {
      return await Isolate.run(task);
    } finally {
      _active--;
      if (_waiters.isNotEmpty) {
        final next = _waiters.removeAt(0);
        if (!next.isCompleted) {
          next.complete();
        }
      }
    }
  }

  /// Дожидается завершения активных задач и запрещает новые запуски.
  Future<void> close() async {
    _closed = true;
    final pending = List<Completer<void>>.of(_waiters);
    _waiters.clear();
    for (final waiter in pending) {
      if (!waiter.isCompleted) {
        waiter.completeError(StateError('Пул фоновых задач закрыт'));
      }
    }
    while (_active > 0) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }
}
