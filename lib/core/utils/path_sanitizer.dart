/// Санитайзер имён файлов, путей и длинных путей Windows.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart' as crypto;
import 'package:path/path.dart' as p;

/// Результат санитайзинга относительного пути.
class SanitizedPath {
  const SanitizedPath({
    required this.originalPath,
    required this.sanitizedPath,
    required this.changed,
    required this.shortened,
  });

  final String originalPath;
  final String sanitizedPath;
  final bool changed;
  final bool shortened;
}

/// Санитайзер путей для обмена между Android и Windows.
class PathSanitizer {
  PathSanitizer._();

  /// Максимальная длина относительного пути (оставляем запас под корень).
  static const int defaultMaxRelativeLength = 220;

  /// Предел длины имени файла в Windows.
  static const int maxSegmentLength = 200;

  static final RegExp _invalidChars = RegExp(r'[<>:"/\\|?*\x00-\x1F]');
  static final RegExp _whitespace = RegExp(r'\s+');

  static const Set<String> _reservedNames = <String>{
    'CON',
    'PRN',
    'AUX',
    'NUL',
    'COM1',
    'COM2',
    'COM3',
    'COM4',
    'COM5',
    'COM6',
    'COM7',
    'COM8',
    'COM9',
    'LPT1',
    'LPT2',
    'LPT3',
    'LPT4',
    'LPT5',
    'LPT6',
    'LPT7',
    'LPT8',
    'LPT9',
  };

  /// Санитайзит один сегмент имени файла или папки.
  static String sanitizeFileName(String input) {
    var name = input.replaceAll(_invalidChars, '_');
    name = name.replaceAll(RegExp(r'[\x7F]'), '_');
    // В Windows имена не могут заканчиваться точкой или пробелом.
    name = _trimTrailingDotsAndSpaces(name);
    // Схлопываем повторяющиеся пробелы и управляющие последовательности.
    name = name.replaceAll(_whitespace, ' ').trim();
    if (name.isEmpty || name == '.' || name == '..') {
      return 'unnamed';
    }
    // Windows считает зарезервированным устройство до первой точки:
    // `AUX`, `AUX.txt` и `AUX.txt.extra` эквивалентны устройству AUX.
    final firstDot = name.indexOf('.');
    final deviceCandidate = firstDot > 0 ? name.substring(0, firstDot) : name;
    if (_reservedNames.contains(deviceCandidate.toUpperCase())) {
      name = '_$name';
    }
    var extension = '';
    var stem = name;
    final lastDot = name.lastIndexOf('.');
    if (lastDot > 0 && lastDot < name.length - 1) {
      stem = name.substring(0, lastDot);
      extension = name.substring(lastDot);
    }
    if (extension.length > 24) {
      extension = _trimTrailingDotsAndSpaces(extension.substring(0, 24));
      if (extension == '.') {
        extension = '';
      }
    }
    final maxStem = math.max(1, maxSegmentLength - extension.length);
    if (stem.length > maxStem) {
      stem = stem.substring(0, maxStem);
    }
    stem = _trimTrailingDotsAndSpaces(stem);
    if (stem.isEmpty) {
      stem = 'unnamed';
    }
    final result = _trimTrailingDotsAndSpaces('$stem$extension');
    return result.isEmpty ? 'unnamed' : result;
  }

  static String _trimTrailingDotsAndSpaces(String value) {
    var end = value.length;
    while (end > 0) {
      final code = value.codeUnitAt(end - 1);
      if (code == 0x2E || code == 0x20) {
        end--;
      } else {
        break;
      }
    }
    return value.substring(0, end);
  }

  /// Нормализует относительный путь: прямые слэши, без пустых сегментов и «..».
  static List<String> splitRelativeSegments(String relativePath) {
    final normalized = relativePath.replaceAll('\\', '/');
    final segments = <String>[];
    for (final raw in normalized.split('/')) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty || trimmed == '.' || trimmed == '..') {
        continue;
      }
      segments.add(trimmed);
    }
    return segments;
  }

  /// Санитайзит относительный путь и при необходимости укорачивает его.
  static SanitizedPath sanitizeRelativePath(
    String relativePath, {
    int maxLength = defaultMaxRelativeLength,
  }) {
    final original = relativePath.replaceAll('\\', '/');
    final rawSegments = splitRelativeSegments(original);
    final sanitizedSegments = rawSegments.map(sanitizeFileName).toList();
    if (sanitizedSegments.isEmpty) {
      return SanitizedPath(
        originalPath: original,
        sanitizedPath: 'unnamed',
        changed: original != 'unnamed',
        shortened: false,
      );
    }
    var candidate = sanitizedSegments.join('/');
    if (candidate.length <= maxLength) {
      return SanitizedPath(
        originalPath: original,
        sanitizedPath: candidate,
        changed: candidate != original,
        shortened: false,
      );
    }
    return _shortenRelative(original, sanitizedSegments, maxLength);
  }

  static SanitizedPath _shortenRelative(
    String original,
    List<String> sanitizedSegments,
    int maxLength,
  ) {
    final hash = crypto.sha256
        .convert(utf8.encode(original))
        .toString()
        .substring(0, 8);
    final fileName = sanitizedSegments.last;
    final dot = fileName.lastIndexOf('.');
    final stem = dot > 0 ? fileName.substring(0, dot) : fileName;
    final extension = dot > 0 ? fileName.substring(dot) : '';
    final directories = sanitizedSegments.sublist(
      0,
      sanitizedSegments.length - 1,
    );

    String build(List<String> dirs, int stemLimit) {
      final limitedStem = stem.substring(0, math.min(stemLimit, stem.length));
      final shortName = '${limitedStem}_$hash$extension';
      final parts = <String>[...dirs, shortName];
      return parts.join('/');
    }

    // Сначала пробуем сохранить структуру папок, укорачивая только имя файла.
    var dirs = List<String>.from(directories);
    var result = build(dirs, 24);
    while (result.length > maxLength && dirs.isNotEmpty) {
      dirs.removeAt(0);
      result = build(dirs, 24);
    }
    if (result.length > maxLength) {
      final availableStem = maxLength - hash.length - 1 - extension.length;
      final limited = math.max(1, availableStem);
      result = build(const <String>[], limited);
    }
    if (result.length > maxLength) {
      result = 'f_$hash$extension';
    }
    return SanitizedPath(
      originalPath: original,
      sanitizedPath: result,
      changed: true,
      shortened: true,
    );
  }

  /// Безопасно собирает абсолютный путь из корня и сегментов.
  static String joinAbsolute(String root, List<String> segments) {
    return p.joinAll(<String>[root, ...segments]);
  }

  /// Добавляет префикс длинного пути Windows (\\?\ или \\?\UNC\).
  static String applyWindowsLongPathPrefix(String absolutePath) {
    if (!Platform.isWindows) {
      return absolutePath;
    }
    if (absolutePath.startsWith('\\\\?\\')) {
      return absolutePath;
    }
    if (absolutePath.startsWith('\\\\')) {
      return '\\\\?\\UNC\\' + absolutePath.substring(2);
    }
    if (absolutePath.length >= 240) {
      return '\\\\?\\' + absolutePath;
    }
    return absolutePath;
  }

  /// Убирает префикс длинного пути Windows для отображения пользователю.
  static String stripWindowsLongPathPrefix(String path) {
    if (path.startsWith('\\\\?\\UNC\\')) {
      return '\\\\' + path.substring(8);
    }
    if (path.startsWith('\\\\?\\')) {
      return path.substring(4);
    }
    return path;
  }

  /// Формирует имя файла конфликта: имя.conflict_[Device]_[YYYYMMDD_HHMMSS].ext.
  static String conflictFileName(
    String originalFileName,
    String deviceName,
    DateTime timestamp,
  ) {
    final safeDevice = sanitizeFileName(deviceName)
        .replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    final two = (int value) => value.toString().padLeft(2, '0');
    final stamp =
        '${timestamp.year}${two(timestamp.month)}${two(timestamp.day)}'
        '_${two(timestamp.hour)}${two(timestamp.minute)}${two(timestamp.second)}';
    final baseName = sanitizeFileName(originalFileName);
    final dot = baseName.lastIndexOf('.');
    final stem = dot > 0 ? baseName.substring(0, dot) : baseName;
    final extension = dot > 0 ? baseName.substring(dot) : '';
    final suffix = '.conflict_${safeDevice}_$stamp$extension';
    final maxStem = math.max(1, 255 - suffix.length);
    final limitedStem = stem.substring(0, math.min(stem.length, maxStem));
    return '$limitedStem$suffix';
  }

  /// Извлекает имя файла из пути (поддерживает оба вида слэшей).
  static String fileNameOf(String path) {
    final normalized = path.replaceAll('\\', '/');
    final index = normalized.lastIndexOf('/');
    return index == -1 ? normalized : normalized.substring(index + 1);
  }

  /// Каталог файла в нормализованном виде.
  static String directoryOf(String path) {
    final normalized = path.replaceAll('\\', '/');
    final index = normalized.lastIndexOf('/');
    return index <= 0 ? '' : normalized.substring(0, index);
  }

  /// Проверяет, является ли путь потенциально опасным (выход за пределы корня).
  static bool isSafeRelativePath(String relativePath) {
    final normalized = relativePath.replaceAll('\\', '/');
    if (normalized.startsWith('/') ||
        RegExp(r'^[A-Za-z]:').hasMatch(normalized)) {
      return false;
    }
    for (final segment in normalized.split('/')) {
      if (segment == '..') {
        return false;
      }
    }
    return true;
  }
}
