/// Настройки и утилиты быстрого транспорта: дельта-синхронизация блоками,
/// сжатие чанков, профили скорости и оценка оставшегося времени (ETA).
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

import '../../core/utils/background_tasks.dart';

/// Размер блока дельта-синхронизации по умолчанию (256 КБ).
const int defaultDeltaBlockSize = 256 * 1024;

/// Расширения файлов, которые уже сжаты: повторное gzip-сжатие не даёт
/// выигрыша, только тратит CPU и время передачи.
const Set<String> _precompressedExtensions = <String>{
  'jpg',
  'jpeg',
  'png',
  'gif',
  'webp',
  'heic',
  'heif',
  'avif',
  'mp4',
  'mkv',
  'mov',
  'avi',
  'webm',
  'mp3',
  'm4a',
  'aac',
  'ogg',
  'opus',
  'flac',
  'zip',
  'rar',
  '7z',
  'gz',
  'xz',
  'bz2',
  'apk',
  'jar',
  'msix',
  'docx',
  'xlsx',
  'pptx',
  'pdf',
};

/// Является ли файл (путь или имя) уже сжатым форматом.
/// Проверка регистронезависима и смотрит только на расширение имени файла.
bool isPrecompressedFile(String pathOrName) {
  final normalized = pathOrName.trim().toLowerCase().replaceAll('\\', '/');
  if (normalized.isEmpty) {
    return false;
  }
  final slash = normalized.lastIndexOf('/');
  final name = slash >= 0 ? normalized.substring(slash + 1) : normalized;
  final dot = name.lastIndexOf('.');
  if (dot < 0 || dot == name.length - 1) {
    return false;
  }
  final extension = name.substring(dot + 1);
  return _precompressedExtensions.contains(extension);
}

/// Нужно ли сжимать файл с учётом глобальной настройки и адаптивного
/// правила для уже сжатых форматов.
bool shouldCompressFile(String pathOrName, bool compressionEnabled) {
  return compressionEnabled && !isPrecompressedFile(pathOrName);
}

/// Профиль скорости передачи.
enum TransportProfile { economy, balanced, max }

extension TransportProfileX on TransportProfile {
  String get label {
    switch (this) {
      case TransportProfile.economy:
        return 'Экономия';
      case TransportProfile.balanced:
        return 'Баланс';
      case TransportProfile.max:
        return 'Максимум';
    }
  }

  String get description {
    switch (this) {
      case TransportProfile.economy:
        return '1 поток, сжатие, ограничение 2 МБ/с';
      case TransportProfile.balanced:
        return '2 потока, сжатие и дельта-синхронизация';
      case TransportProfile.max:
        return '4 потока, сжатие и дельта без ограничений';
    }
  }
}

/// Преобразует строку из настроек в профиль (по умолчанию — «Баланс»).
TransportProfile parseTransportProfile(String? raw) {
  for (final profile in TransportProfile.values) {
    if (profile.name == raw) {
      return profile;
    }
  }
  return TransportProfile.balanced;
}

/// Параметры, которые профиль применяет к настройкам.
class TransportProfileSettings {
  const TransportProfileSettings({
    required this.parallelTransfers,
    required this.bandwidthLimitMbPerSec,
    required this.compressionEnabled,
    required this.deltaEnabled,
  });

  final int parallelTransfers;
  final int bandwidthLimitMbPerSec;
  final bool compressionEnabled;
  final bool deltaEnabled;
}

TransportProfileSettings settingsForProfile(TransportProfile profile) {
  switch (profile) {
    case TransportProfile.economy:
      return const TransportProfileSettings(
        parallelTransfers: 1,
        bandwidthLimitMbPerSec: 2,
        compressionEnabled: true,
        deltaEnabled: true,
      );
    case TransportProfile.balanced:
      return const TransportProfileSettings(
        parallelTransfers: 2,
        bandwidthLimitMbPerSec: 0,
        compressionEnabled: true,
        deltaEnabled: true,
      );
    case TransportProfile.max:
      return const TransportProfileSettings(
        parallelTransfers: 4,
        bandwidthLimitMbPerSec: 0,
        compressionEnabled: true,
        deltaEnabled: true,
      );
  }
}

/// Вычисляет SHA-256 каждого блока файла (последний блок может быть короче).
/// Для больших файлов расчёт выносится в фоновый изолят.
Future<List<String>> computeBlockHashes(File file, int blockSize) async {
  if (blockSize <= 0) {
    throw ArgumentError.value(blockSize, 'blockSize', 'должен быть > 0');
  }
  try {
    final size = await file.length();
    if (size > backgroundBlockHashesThreshold) {
      try {
        return await computeBlockHashesInBackground(file.path, blockSize);
      } catch (_) {
        // Фоновый изолят недоступен — считаем локально.
      }
    }
  } catch (_) {
    // Не удалось определить размер файла — считаем локально.
  }
  final hashes = <String>[];
  final raf = await file.open(mode: FileMode.read);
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

/// Количество блоков, на которые разбивается файл размера [size].
int blockCountForSize(int size, int blockSize) {
  if (size <= 0) {
    return 0;
  }
  return (size + blockSize - 1) ~/ blockSize;
}

/// Минимальный размер чанка передачи (совместим с валидацией на отправителе).
const int minTransferChunkSize = 64 * 1024;

/// Максимальный размер чанка передачи (ограничивает память и буфер паузы).
const int maxTransferChunkSize = 2 * 1024 * 1024;

/// Адаптивный размер чанка для файла [fileSize] при скорости [speedBytesPerSec].
///
/// Используется на принимающей стороне: выбранный размер передаётся
/// отправителю в параметре `chunkSize` запроса `file_pull`, поэтому обе
/// стороны работают на одной сетке смещений. При возобновлении (§ `.part`)
/// приёмник всегда возвращается к базовой сетке `crypto.chunkSize`.
int adaptiveTransferChunkSize({
  required int fileSize,
  double speedBytesPerSec = 0,
}) {
  final raw = adaptiveChunkSize(
    totalBytes: fileSize,
    speedBytesPerSec: speedBytesPerSec,
    minChunk: minTransferChunkSize,
    maxChunk: maxTransferChunkSize,
  );
  return raw.clamp(minTransferChunkSize, maxTransferChunkSize);
}

/// Сжимает чанк gzip, только если это реально уменьшает размер.
/// Возвращает `(payload, compressed)`.
({Uint8List data, bool compressed}) compressChunk(List<int> bytes) {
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

/// Распаковывает gzip-чанк (при повреждении выбрасывает [FormatException]).
Uint8List decompressChunk(List<int> bytes) {
  return Uint8List.fromList(gzip.decode(bytes));
}

/// Оценка оставшегося времени (ETA) по скорости и оставшимся байтам.
Duration? estimateEta({
  required int remainingBytes,
  required double speedBytesPerSecond,
}) {
  if (remainingBytes <= 0) {
    return Duration.zero;
  }
  if (speedBytesPerSecond <= 0) {
    return null;
  }
  final seconds = remainingBytes / speedBytesPerSecond;
  if (seconds.isNaN || seconds.isInfinite || seconds > 7 * 24 * 3600) {
    return null;
  }
  return Duration(milliseconds: (seconds * 1000).round());
}

/// Форматирует ETA в компактный вид (`~2 мин 10 с`).
String formatEta(Duration? eta) {
  if (eta == null) {
    return '';
  }
  if (eta.inSeconds <= 0) {
    return 'осталось < 1 с';
  }
  final hours = eta.inHours;
  final minutes = eta.inMinutes.remainder(60);
  final seconds = eta.inSeconds.remainder(60);
  if (hours > 0) {
    return '~$hours ч $minutes мин';
  }
  if (minutes > 0) {
    return '~$minutes мин $seconds с';
  }
  return '~$seconds с';
}

/// Простая скользящая история скорости для графика в центре передач.
class SpeedHistory {
  SpeedHistory({this.maxPoints = 40});

  final int maxPoints;
  final List<double> _values = <double>[];

  List<double> get values => List<double>.unmodifiable(_values);

  void add(double bytesPerSecond) {
    _values.add(bytesPerSecond <= 0 ? 0 : bytesPerSecond);
    if (_values.length > maxPoints) {
      _values.removeRange(0, _values.length - maxPoints);
    }
  }

  void clear() => _values.clear();

  double get peak {
    var peak = 0.0;
    for (final value in _values) {
      if (value > peak) {
        peak = value;
      }
    }
    return peak;
  }
}
