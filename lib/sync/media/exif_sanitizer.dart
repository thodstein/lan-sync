/// Безопасная очистка метаданных изображений (EXIF/GPS/XMP/IPTC) перед
/// экспортом и шарингом.
///
/// Поддерживаются JPEG (удаление APP1-сегментов EXIF/XMP), PNG (удаление
/// текстовых/eXIf/tIME-чанков) и WebP (удаление EXIF/XMP-чанков). Пиксельные
/// данные (SOS/IDAT/VP8) не изменяются; проверка JPEG не декодирует и не
/// пересжимает изображение. Операции идемпотентны: повторная очистка уже
/// очищенного файла даёт те же байты.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

/// Результат очистки файла.
class ExifSanitizeResult {
  const ExifSanitizeResult({
    required this.format,
    required this.inputBytes,
    required this.outputBytes,
    required this.changed,
    required this.hadGpsExif,
  });

  /// Формат: `jpeg`, `png`, `webp` или `other`.
  final String format;
  final int inputBytes;
  final int outputBytes;
  final bool changed;

  /// Был ли у исходного JPEG/PNG/WebP EXIF с GPS-секцией.
  final bool hadGpsExif;
}

/// Санитайзер метаданных изображений.
class ExifSanitizer {
  ExifSanitizer._();

  static const int _maxSegmentPayload = 65533;
  static const int _copyChunk = 64 * 1024;
  static const List<int> _pngSignature = <int>[
    0x89,
    0x50,
    0x4E,
    0x47,
    0x0D,
    0x0A,
    0x1A,
    0x0A,
  ];

  /// Является ли буфер JPEG-файлом (SOI `FF D8`).
  static bool isJpeg(Uint8List bytes) =>
      bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xD8;

  /// Является ли буфер PNG-файлом.
  static bool isPng(Uint8List bytes) {
    if (bytes.length < _pngSignature.length) {
      return false;
    }
    for (var i = 0; i < _pngSignature.length; i++) {
      if (bytes[i] != _pngSignature[i]) {
        return false;
      }
    }
    return true;
  }

  /// Является ли буфер WebP-файлом (RIFF....WEBP).
  static bool isWebp(Uint8List bytes) {
    if (bytes.length < 12) {
      return false;
    }
    return bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50;
  }

  /// Проверяет наличие EXIF с GPS-секцией (тег GPSInfoIFDPointer `0x8825`).
  ///
  /// Читает только заголовки сегментов/чанков, не декодируя изображение.
  static bool hasExifGps(Uint8List bytes) {
    if (isJpeg(bytes)) {
      return _jpegHasGps(bytes);
    }
    if (isPng(bytes)) {
      return _pngHasGps(bytes);
    }
    if (isWebp(bytes)) {
      return _webpHasGps(bytes);
    }
    return false;
  }

  /// Удаляет APP1-сегменты (EXIF/XMP) из JPEG без изменения SOS-данных.
  ///
  /// Для не-JPEG или повреждённого заголовка возвращает копию исходных байт.
  static Uint8List sanitizeJpeg(Uint8List bytes) {
    if (!isJpeg(bytes) || bytes.length < 4) {
      return Uint8List.fromList(bytes);
    }
    final out = BytesBuilder(copy: false)..add(const <int>[0xFF, 0xD8]);
    var pos = 2;
    while (pos < bytes.length) {
      if (bytes[pos] != 0xFF) {
        // Повреждённый маркер: сохраняем остаток без изменений.
        out.add(bytes.sublist(pos));
        break;
      }
      final markerStart = pos;
      while (pos < bytes.length && bytes[pos] == 0xFF) {
        pos++;
      }
      if (pos >= bytes.length) {
        out.add(bytes.sublist(markerStart));
        break;
      }
      final marker = bytes[pos++];
      if (marker == 0xD9) {
        // EOI — сохраняем маркер и возможные хвостовые байты.
        out.add(<int>[0xFF, 0xD9]);
        if (pos < bytes.length) {
          out.add(bytes.sublist(pos));
        }
        break;
      }
      if (marker == 0xDA) {
        // SOS и сжатые данные копируются побайтно без изменений.
        out.add(<int>[0xFF, 0xDA]);
        out.add(bytes.sublist(pos));
        break;
      }
      if (marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7)) {
        out.add(<int>[0xFF, marker]);
        continue;
      }
      if (pos + 2 > bytes.length) {
        out.add(bytes.sublist(markerStart));
        break;
      }
      final length = (bytes[pos] << 8) | bytes[pos + 1];
      if (length < 2 || pos + length > bytes.length) {
        out.add(bytes.sublist(markerStart));
        break;
      }
      final payloadEnd = pos + length;
      if (marker == 0xE1) {
        // APP1: EXIF и XMP удаляются целиком.
      } else {
        out.add(<int>[0xFF, marker]);
        out.add(bytes.sublist(pos, payloadEnd));
      }
      pos = payloadEnd;
    }
    return out.takeBytes();
  }

  /// Удаляет метаданные-чанки (eXIf, tEXt, iTXt, zTXt, tIME) из PNG.
  static Uint8List sanitizePng(Uint8List bytes) {
    if (!isPng(bytes)) {
      return Uint8List.fromList(bytes);
    }
    final out = BytesBuilder(copy: false)..add(_pngSignature);
    var pos = _pngSignature.length;
    while (pos + 12 <= bytes.length) {
      final length = _readUint32Be(bytes, pos);
      final total = 12 + length;
      if (length < 0 || pos + total > bytes.length) {
        out.add(bytes.sublist(pos));
        return out.takeBytes();
      }
      final type = String.fromCharCodes(bytes, pos + 4, pos + 8);
      final skip = _pngMetadataChunks.contains(type);
      if (!skip) {
        out.add(bytes.sublist(pos, pos + total));
      }
      pos += total;
      if (type == 'IEND') {
        break;
      }
    }
    if (pos < bytes.length) {
      out.add(bytes.sublist(pos));
    }
    return out.takeBytes();
  }

  /// Удаляет чанки EXIF/XMP из WebP и корректно пересчитывает размер RIFF.
  static Uint8List sanitizeWebp(Uint8List bytes) {
    if (!isWebp(bytes)) {
      return Uint8List.fromList(bytes);
    }
    final out = BytesBuilder(copy: false)..add(bytes.sublist(0, 12));
    var pos = 12;
    var changed = false;
    while (pos + 8 <= bytes.length) {
      final fourcc = String.fromCharCodes(bytes, pos, pos + 4);
      final size = _readUint32Le(bytes, pos + 4);
      final dataStart = pos + 8;
      final dataEnd = dataStart + size;
      if (dataEnd > bytes.length) {
        out.add(bytes.sublist(pos));
        break;
      }
      final padded = size.isOdd ? size + 1 : size;
      if (fourcc == 'EXIF' || fourcc == 'XMP ') {
        changed = true;
        pos = (dataStart + padded).clamp(0, bytes.length);
        continue;
      }
      if (fourcc == 'VP8X' && size >= 1) {
        // Сбрасываем флаги EXIF (0x08) и XMP (0x04) в VP8X-заголовке.
        final header = Uint8List.fromList(bytes.sublist(pos, dataStart + size));
        final flagsIndex = 8;
        final flags = header[flagsIndex];
        final cleared = flags & ~0x0C;
        if (cleared != flags) {
          header[flagsIndex] = cleared;
          changed = true;
        }
        out.add(header);
        if (size.isOdd && dataStart + size < bytes.length) {
          out.add(<int>[bytes[dataStart + size]]);
        }
        pos = dataStart + padded;
        continue;
      }
      final endWithPad = (dataStart + padded).clamp(0, bytes.length);
      out.add(bytes.sublist(pos, endWithPad));
      pos = endWithPad;
    }
    if (pos < bytes.length) {
      out.add(bytes.sublist(pos));
    }
    final result = out.takeBytes();
    if (!changed) {
      return Uint8List.fromList(bytes);
    }
    final riffSize = result.length - 8;
    result[4] = riffSize & 0xFF;
    result[5] = (riffSize >> 8) & 0xFF;
    result[6] = (riffSize >> 16) & 0xFF;
    result[7] = (riffSize >> 24) & 0xFF;
    return result;
  }

  /// Очищает изображение по сигнатуре; неизвестные форматы не изменяются.
  static Uint8List sanitizeBytes(Uint8List bytes) {
    if (isJpeg(bytes)) {
      return sanitizeJpeg(bytes);
    }
    if (isPng(bytes)) {
      return sanitizePng(bytes);
    }
    if (isWebp(bytes)) {
      return sanitizeWebp(bytes);
    }
    return Uint8List.fromList(bytes);
  }

  /// Потоково очищает [input] в [output] (без загрузки больших файлов в RAM).
  ///
  /// Для неизвестных форматов файл копируется без изменений. Запись идёт во
  /// временный файл рядом с [output] с последующей атомарной заменой.
  static Future<ExifSanitizeResult> sanitizeFile(
    File input,
    File output,
  ) async {
    if (!await input.exists()) {
      throw FileSystemException('Исходный файл не найден', input.path);
    }
    final parent = output.parent;
    if (!await parent.exists()) {
      await parent.create(recursive: true);
    }
    final inputLength = await input.length();
    final source = await input.open();
    final temp = File(
      '${output.path}.tmp_${DateTime.now().microsecondsSinceEpoch}',
    );
    RandomAccessFile? sink;
    try {
      sink = await temp.open(mode: FileMode.write);
      final head = await _readUpTo(source, 12);
      String format;
      bool changed;
      bool hadGps;
      if (_looksLikeJpeg(head)) {
        format = 'jpeg';
        hadGps = await _fileJpegHasGps(input);
        await source.setPosition(0);
        changed = await _streamSanitizeJpeg(source, sink);
      } else if (_looksLikePng(head)) {
        format = 'png';
        hadGps = await _filePngHasGps(input);
        await source.setPosition(0);
        changed = await _streamSanitizePng(source, sink);
      } else if (_looksLikeWebp(head)) {
        format = 'webp';
        hadGps = await _fileWebpHasGps(input);
        await source.setPosition(0);
        changed = await _streamSanitizeWebp(source, sink);
      } else {
        format = 'other';
        hadGps = false;
        changed = false;
        await source.setPosition(0);
        await _copyStream(source, sink, inputLength);
      }
      final outputLength = await sink.length();
      await sink.flush();
      await sink.close();
      sink = null;
      await source.close();
      if (await output.exists()) {
        await output.delete();
      }
      await temp.rename(output.path);
      return ExifSanitizeResult(
        format: format,
        inputBytes: inputLength,
        outputBytes: outputLength,
        changed: changed,
        hadGpsExif: hadGps,
      );
    } catch (_) {
      try {
        await sink?.close();
      } catch (_) {
        // Игнорируем ошибку закрытия временного файла.
      }
      try {
        await source.close();
      } catch (_) {
        // Игнорируем ошибку закрытия исходного файла.
      }
      try {
        if (await temp.exists()) {
          await temp.delete();
        }
      } catch (_) {
        // Игнорируем ошибку удаления временного файла.
      }
      rethrow;
    }
  }

  // ---------------------------------------------------------------------------
  // Внутренние помощники JPEG/PNG/WebP
  // ---------------------------------------------------------------------------

  static const Set<String> _pngMetadataChunks = <String>{
    'eXIf',
    'tEXt',
    'iTXt',
    'zTXt',
    'tIME',
  };

  static bool _looksLikeJpeg(Uint8List head) =>
      head.length >= 2 && head[0] == 0xFF && head[1] == 0xD8;

  static bool _looksLikePng(Uint8List head) {
    if (head.length < _pngSignature.length) {
      return false;
    }
    for (var i = 0; i < _pngSignature.length; i++) {
      if (head[i] != _pngSignature[i]) {
        return false;
      }
    }
    return true;
  }

  static bool _looksLikeWebp(Uint8List head) {
    if (head.length < 12) {
      return false;
    }
    return head[0] == 0x52 &&
        head[1] == 0x49 &&
        head[2] == 0x46 &&
        head[3] == 0x46 &&
        head[8] == 0x57 &&
        head[9] == 0x45 &&
        head[10] == 0x42 &&
        head[11] == 0x50;
  }

  static bool _jpegHasGps(Uint8List bytes) {
    if (!isJpeg(bytes)) {
      return false;
    }
    var pos = 2;
    while (pos < bytes.length) {
      if (bytes[pos] != 0xFF) {
        return false;
      }
      while (pos < bytes.length && bytes[pos] == 0xFF) {
        pos++;
      }
      if (pos >= bytes.length) {
        return false;
      }
      final marker = bytes[pos++];
      if (marker == 0xD9 || marker == 0xDA) {
        return false;
      }
      if (marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7)) {
        continue;
      }
      if (pos + 2 > bytes.length) {
        return false;
      }
      final length = (bytes[pos] << 8) | bytes[pos + 1];
      if (length < 2 || pos + length > bytes.length) {
        return false;
      }
      if (marker == 0xE1) {
        final payload = Uint8List.fromList(
          bytes.sublist(pos + 2, pos + length),
        );
        if (_exifPayloadHasGps(payload)) {
          return true;
        }
      }
      pos += length;
    }
    return false;
  }

  static bool _exifPayloadHasGps(Uint8List payload) {
    if (payload.length < 6 + 8) {
      return false;
    }
    // Префикс "Exif\0\0".
    if (payload[0] != 0x45 ||
        payload[1] != 0x78 ||
        payload[2] != 0x69 ||
        payload[3] != 0x66 ||
        payload[4] != 0x00 ||
        payload[5] != 0x00) {
      return false;
    }
    final tiff = Uint8List.sublistView(payload, 6);
    return _tiffHasGps(tiff);
  }

  static bool _tiffHasGps(Uint8List tiff) {
    if (tiff.length < 8) {
      return false;
    }
    final little = tiff[0] == 0x49 && tiff[1] == 0x49;
    final big = tiff[0] == 0x4D && tiff[1] == 0x4D;
    if (!little && !big) {
      return false;
    }
    int read16(int offset) => little
        ? tiff[offset] | (tiff[offset + 1] << 8)
        : (tiff[offset] << 8) | tiff[offset + 1];
    int read32(int offset) => little
        ? tiff[offset] |
              (tiff[offset + 1] << 8) |
              (tiff[offset + 2] << 16) |
              (tiff[offset + 3] << 24)
        : (tiff[offset] << 24) |
              (tiff[offset + 1] << 16) |
              (tiff[offset + 2] << 8) |
              tiff[offset + 3];
    if (read16(2) != 42) {
      return false;
    }
    final ifd0 = read32(4);
    bool scanIfd(int offset, Set<int> visited) {
      if (offset < 8 || offset + 2 > tiff.length || !visited.add(offset)) {
        return false;
      }
      final count = read16(offset);
      if (count > 512) {
        return false;
      }
      final entriesStart = offset + 2;
      if (entriesStart + count * 12 > tiff.length) {
        return false;
      }
      for (var i = 0; i < count; i++) {
        final entry = entriesStart + i * 12;
        final tag = read16(entry);
        final valueOffset = read32(entry + 8);
        if (tag == 0x8825 && valueOffset != 0) {
          return true;
        }
        if (tag == 0x8769 && valueOffset != 0) {
          if (scanIfd(valueOffset, visited)) {
            return true;
          }
        }
      }
      return false;
    }

    return scanIfd(ifd0, <int>{});
  }

  static bool _pngHasGps(Uint8List bytes) {
    if (!isPng(bytes)) {
      return false;
    }
    var pos = _pngSignature.length;
    while (pos + 12 <= bytes.length) {
      final length = _readUint32Be(bytes, pos);
      if (length < 0 || pos + 12 + length > bytes.length) {
        return false;
      }
      final type = String.fromCharCodes(bytes, pos + 4, pos + 8);
      if (type == 'eXIf') {
        final tiff = Uint8List.fromList(
          bytes.sublist(pos + 8, pos + 8 + length),
        );
        if (_tiffHasGps(tiff)) {
          return true;
        }
      }
      pos += 12 + length;
      if (type == 'IEND') {
        break;
      }
    }
    return false;
  }

  static bool _webpHasGps(Uint8List bytes) {
    if (!isWebp(bytes)) {
      return false;
    }
    var pos = 12;
    while (pos + 8 <= bytes.length) {
      final fourcc = String.fromCharCodes(bytes, pos, pos + 4);
      final size = _readUint32Le(bytes, pos + 4);
      final dataStart = pos + 8;
      if (dataStart + size > bytes.length) {
        return false;
      }
      if (fourcc == 'EXIF') {
        final payload = Uint8List.fromList(
          bytes.sublist(dataStart, dataStart + size),
        );
        final tiff =
            payload.length >= 6 &&
                payload[0] == 0x45 &&
                payload[1] == 0x78 &&
                payload[2] == 0x69 &&
                payload[3] == 0x66 &&
                payload[4] == 0x00 &&
                payload[5] == 0x00
            ? Uint8List.sublistView(payload, 6)
            : payload;
        if (_tiffHasGps(tiff)) {
          return true;
        }
      }
      final padded = size.isOdd ? size + 1 : size;
      pos = dataStart + padded;
    }
    return false;
  }

  static int _readUint32Be(Uint8List bytes, int offset) {
    return ((bytes[offset] << 24) |
            (bytes[offset + 1] << 16) |
            (bytes[offset + 2] << 8) |
            bytes[offset + 3]) &
        0xFFFFFFFF;
  }

  static int _readUint32Le(Uint8List bytes, int offset) {
    return (bytes[offset] |
            (bytes[offset + 1] << 8) |
            (bytes[offset + 2] << 16) |
            (bytes[offset + 3] << 24)) &
        0xFFFFFFFF;
  }

  // ---------------------------------------------------------------------------
  // Потоковые операции sanitizeFile
  // ---------------------------------------------------------------------------

  static Future<Uint8List> _readUpTo(RandomAccessFile file, int count) async {
    await file.setPosition(0);
    final data = await file.read(count);
    return Uint8List.fromList(data);
  }

  static Future<void> _copyStream(
    RandomAccessFile source,
    RandomAccessFile sink,
    int remaining,
  ) async {
    var left = remaining;
    while (left > 0) {
      final chunk = await source.read(left > _copyChunk ? _copyChunk : left);
      if (chunk.isEmpty) {
        break;
      }
      await sink.writeFrom(chunk);
      left -= chunk.length;
    }
  }

  static Future<void> _copyRemaining(
    RandomAccessFile source,
    RandomAccessFile sink,
  ) async {
    while (true) {
      final chunk = await source.read(_copyChunk);
      if (chunk.isEmpty) {
        break;
      }
      await sink.writeFrom(chunk);
    }
  }

  static Future<bool> _fileJpegHasGps(File file) async {
    final handle = await file.open();
    try {
      final soi = await handle.read(2);
      if (soi.length < 2 || soi[0] != 0xFF || soi[1] != 0xD8) {
        return false;
      }
      while (true) {
        final first = await handle.readByte();
        if (first != 0xFF) {
          return false;
        }
        var marker = await handle.readByte();
        while (marker == 0xFF) {
          marker = await handle.readByte();
        }
        if (marker == -1 || marker == 0xD9 || marker == 0xDA) {
          return false;
        }
        if (marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7)) {
          continue;
        }
        final lenBytes = await handle.read(2);
        if (lenBytes.length < 2) {
          return false;
        }
        final length = (lenBytes[0] << 8) | lenBytes[1];
        if (length < 2 || length > _maxSegmentPayload + 2) {
          return false;
        }
        final payloadLength = length - 2;
        if (marker == 0xE1) {
          final payload = await handle.read(payloadLength);
          if (payload.length == payloadLength &&
              _exifPayloadHasGps(Uint8List.fromList(payload))) {
            return true;
          }
        } else {
          await handle.setPosition((await handle.position()) + payloadLength);
        }
      }
    } catch (_) {
      return false;
    } finally {
      await handle.close();
    }
  }

  static Future<bool> _filePngHasGps(File file) async {
    // eXIf-чанк обычно расположен в начале; читаем разумный предел.
    final handle = await file.open();
    try {
      final length = await handle.length();
      final limit = length > 2 * 1024 * 1024 ? 2 * 1024 * 1024 : length;
      final head = Uint8List.fromList(await handle.read(limit));
      return _pngHasGps(head);
    } finally {
      await handle.close();
    }
  }

  static Future<bool> _fileWebpHasGps(File file) async {
    final handle = await file.open();
    try {
      final length = await handle.length();
      final limit = length > 2 * 1024 * 1024 ? 2 * 1024 * 1024 : length;
      final head = Uint8List.fromList(await handle.read(limit));
      return _webpHasGps(head);
    } finally {
      await handle.close();
    }
  }

  static Future<bool> _streamSanitizeJpeg(
    RandomAccessFile source,
    RandomAccessFile sink,
  ) async {
    // SOI уже проверен и записан; пропускаем его в исходном потоке.
    await source.setPosition(2);
    await sink.writeFrom(const <int>[0xFF, 0xD8]);
    var changed = false;
    while (true) {
      final first = await source.readByte();
      if (first == -1) {
        break;
      }
      if (first != 0xFF) {
        // Повреждённый маркер: дописываем байт и остаток без изменений.
        await sink.writeByte(first);
        await _copyRemaining(source, sink);
        break;
      }
      var marker = await source.readByte();
      while (marker == 0xFF) {
        marker = await source.readByte();
      }
      if (marker == -1) {
        await sink.writeByte(0xFF);
        break;
      }
      if (marker == 0xD9) {
        await sink.writeFrom(<int>[0xFF, 0xD9]);
        await _copyRemaining(source, sink);
        break;
      }
      if (marker == 0xDA) {
        await sink.writeFrom(<int>[0xFF, 0xDA]);
        await _copyRemaining(source, sink);
        break;
      }
      if (marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7)) {
        await sink.writeFrom(<int>[0xFF, marker]);
        continue;
      }
      final lenBytes = await source.read(2);
      if (lenBytes.length < 2) {
        await sink.writeFrom(<int>[0xFF, marker, ...lenBytes]);
        break;
      }
      final length = (lenBytes[0] << 8) | lenBytes[1];
      if (length < 2) {
        await sink.writeFrom(<int>[0xFF, marker, ...lenBytes]);
        await _copyRemaining(source, sink);
        break;
      }
      final payloadLength = length - 2;
      if (marker == 0xE1 && payloadLength <= _maxSegmentPayload) {
        // APP1 (EXIF/XMP) удаляем; читаем payload, чтобы проверить префикс.
        final payload = await source.read(payloadLength);
        if (payload.length < payloadLength) {
          changed = true;
          break;
        }
        changed = true;
        continue;
      }
      await sink.writeFrom(<int>[0xFF, marker, ...lenBytes]);
      await _copyStreamBytes(source, sink, payloadLength);
    }
    return changed;
  }

  static Future<void> _copyStreamBytes(
    RandomAccessFile source,
    RandomAccessFile sink,
    int remaining,
  ) async {
    var left = remaining;
    while (left > 0) {
      final chunk = await source.read(left > _copyChunk ? _copyChunk : left);
      if (chunk.isEmpty) {
        break;
      }
      await sink.writeFrom(chunk);
      left -= chunk.length;
    }
  }

  static Future<bool> _streamSanitizePng(
    RandomAccessFile source,
    RandomAccessFile sink,
  ) async {
    await sink.writeFrom(_pngSignature);
    await source.setPosition(_pngSignature.length);
    var changed = false;
    while (true) {
      final header = await source.read(8);
      if (header.length < 8) {
        if (header.isNotEmpty) {
          await sink.writeFrom(header);
        }
        break;
      }
      final length =
          (header[0] << 24) | (header[1] << 16) | (header[2] << 8) | header[3];
      final type = String.fromCharCodes(header, 4, 8);
      final skip = _pngMetadataChunks.contains(type);
      if (skip) {
        changed = true;
        await _skipBytes(source, length);
        final crc = await source.read(4);
        if (crc.length < 4) {
          break;
        }
      } else {
        await sink.writeFrom(header);
        await _copyStreamBytes(source, sink, length);
        final crc = await source.read(4);
        if (crc.length < 4) {
          await sink.writeFrom(crc);
          break;
        }
        await sink.writeFrom(crc);
      }
      if (type == 'IEND') {
        await _copyRemaining(source, sink);
        break;
      }
    }
    return changed;
  }

  static Future<void> _skipBytes(RandomAccessFile source, int count) async {
    var left = count;
    while (left > 0) {
      final chunk = await source.read(left > _copyChunk ? _copyChunk : left);
      if (chunk.isEmpty) {
        break;
      }
      left -= chunk.length;
    }
  }

  static Future<bool> _streamSanitizeWebp(
    RandomAccessFile source,
    RandomAccessFile sink,
  ) async {
    final head = await source.read(12);
    if (head.length < 12) {
      await sink.writeFrom(head);
      return false;
    }
    await sink.writeFrom(head);
    var changed = false;
    while (true) {
      final chunkHeader = await source.read(8);
      if (chunkHeader.length < 8) {
        if (chunkHeader.isNotEmpty) {
          await sink.writeFrom(chunkHeader);
        }
        break;
      }
      final fourcc = String.fromCharCodes(chunkHeader, 0, 4);
      final size =
          (chunkHeader[4] |
              (chunkHeader[5] << 8) |
              (chunkHeader[6] << 16) |
              (chunkHeader[7] << 24)) &
          0xFFFFFFFF;
      final pad = size.isOdd ? 1 : 0;
      if (fourcc == 'EXIF' || fourcc == 'XMP ') {
        changed = true;
        await _skipBytes(source, size + pad);
        continue;
      }
      await sink.writeFrom(chunkHeader);
      if (fourcc == 'VP8X' && size >= 1) {
        final payload = await source.read(size);
        if (payload.length < size) {
          await sink.writeFrom(payload);
          break;
        }
        final flags = payload[0];
        final cleared = flags & ~0x0C;
        if (cleared != flags) {
          payload[0] = cleared;
          changed = true;
        }
        await sink.writeFrom(payload);
        if (pad == 1) {
          final padBytes = await source.read(1);
          await sink.writeFrom(padBytes);
        }
      } else {
        await _copyStreamBytes(source, sink, size);
        if (pad == 1) {
          final padBytes = await source.read(1);
          await sink.writeFrom(padBytes);
        }
      }
    }
    if (changed) {
      final end = await sink.length();
      await sink.setPosition(4);
      final riffSize = (end - 8) & 0xFFFFFFFF;
      await sink.writeFrom(<int>[
        riffSize & 0xFF,
        (riffSize >> 8) & 0xFF,
        (riffSize >> 16) & 0xFF,
        (riffSize >> 24) & 0xFF,
      ]);
      await sink.setPosition(end);
    }
    return changed;
  }
}
