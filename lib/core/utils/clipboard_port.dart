/// Абстракция системного буфера обмена (для тестируемости и автоочистки).
library;

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

/// Ошибка LAN Clipboard.
class ClipboardException implements Exception {
  const ClipboardException(this.message);

  final String message;

  @override
  String toString() => 'ClipboardException: $message';
}

/// Тип содержимого буфера обмена.
enum ClipboardPayloadKind { text, image, files }

/// Лимиты rich-буфера обмена (изображения/файлы).
class ClipboardLimits {
  const ClipboardLimits({
    this.maxImageBytes = 16 * 1024 * 1024,
    this.maxFiles = 20,
    this.maxFileBytes = 100 * 1024 * 1024,
    this.maxTotalBytes = 200 * 1024 * 1024,
  });

  final int maxImageBytes;
  final int maxFiles;
  final int maxFileBytes;
  final int maxTotalBytes;
}

/// Ссылка на изображение в буфере обмена (локальный временный файл).
class ClipboardImagePayload {
  const ClipboardImagePayload({
    required this.path,
    this.mime,
    this.width,
    this.height,
    this.size,
  });

  final String path;
  final String? mime;
  final int? width;
  final int? height;
  final int? size;
}

/// Ссылка на файл в буфере обмена.
class ClipboardFilePayload {
  const ClipboardFilePayload({
    required this.path,
    required this.name,
    this.size,
  });

  final String path;
  final String name;
  final int? size;
}

/// Снимок содержимого системного буфера обмена.
class ClipboardSnapshot {
  const ClipboardSnapshot({
    required this.kind,
    this.text,
    this.image,
    this.files = const <ClipboardFilePayload>[],
    this.availableKinds = const <ClipboardPayloadKind>{},
  });

  final ClipboardPayloadKind? kind;
  final String? text;
  final ClipboardImagePayload? image;
  final List<ClipboardFilePayload> files;
  final Set<ClipboardPayloadKind> availableKinds;

  bool get isEmpty => kind == null;
}

/// Порт буфера обмена (текст).
abstract class ClipboardPort {
  Future<void> write(String text);
  Future<String?> read();
}

/// Расширенный порт буфера обмена: текст, изображения и файлы.
abstract class RichClipboardPort {
  /// Читает текущее содержимое буфера обмена. Возвращает `null`, если буфер
  /// пуст или платформа не поддерживает чтение rich-содержимого.
  Future<ClipboardSnapshot?> readRich({
    ClipboardLimits limits = const ClipboardLimits(),
  });

  /// Записывает обычный текст.
  Future<void> writeText(String text);

  /// Записывает изображение из локального файла [path] (mime — опционально).
  Future<void> writeImage(String path, [String? mime]);

  /// Записывает список локальных файлов.
  Future<void> writeFiles(List<String> paths);

  /// Очищает системный буфер обмена.
  Future<void> clear();
}

/// Системный буфер обмена Flutter + нативный канал `lan_sync/clipboard`
/// (Android MainActivity.kt / Windows flutter_window.cpp) для rich-форматов.
class SystemClipboardPort implements ClipboardPort, RichClipboardPort {
  const SystemClipboardPort();

  static const MethodChannel _richChannel = MethodChannel('lan_sync/clipboard');

  @override
  Future<void> write(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
  }

  @override
  Future<String?> read() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    return data?.text;
  }

  @override
  Future<void> writeText(String text) => write(text);

  @override
  Future<ClipboardSnapshot?> readRich({
    ClipboardLimits limits = const ClipboardLimits(),
  }) async {
    dynamic raw;
    try {
      raw = await _richChannel.invokeMethod<dynamic>('readClipboard');
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    } catch (_) {
      return null;
    }
    if (raw is! Map) {
      return null;
    }
    final kindRaw = raw['kind'];
    if (kindRaw == 'text') {
      final text = raw['text'];
      if (text is String && text.isNotEmpty) {
        return ClipboardSnapshot(
          kind: ClipboardPayloadKind.text,
          text: text,
          availableKinds: const <ClipboardPayloadKind>{
            ClipboardPayloadKind.text,
          },
        );
      }
      return null;
    }
    if (kindRaw == 'image') {
      final imageRaw = raw['image'];
      if (imageRaw is! Map) {
        return null;
      }
      final path = imageRaw['path'];
      if (path is! String || path.trim().isEmpty) {
        return null;
      }
      final size = _asInt(imageRaw['size']);
      if (size != null && size > limits.maxImageBytes) {
        return null;
      }
      return ClipboardSnapshot(
        kind: ClipboardPayloadKind.image,
        image: ClipboardImagePayload(
          path: path,
          mime: imageRaw['mime'] is String ? imageRaw['mime'] as String : null,
          width: _asInt(imageRaw['width']),
          height: _asInt(imageRaw['height']),
          size: size,
        ),
        availableKinds: const <ClipboardPayloadKind>{
          ClipboardPayloadKind.image,
        },
      );
    }
    if (kindRaw == 'files') {
      final filesRaw = raw['files'];
      if (filesRaw is! List) {
        return null;
      }
      final files = <ClipboardFilePayload>[];
      var total = 0;
      for (final item in filesRaw) {
        if (files.length >= limits.maxFiles) {
          break;
        }
        if (item is! Map) {
          continue;
        }
        final path = item['path'];
        if (path is! String || path.trim().isEmpty) {
          continue;
        }
        final size = _asInt(item['size']);
        if (size != null) {
          if (size > limits.maxFileBytes) {
            continue;
          }
          if (total + size > limits.maxTotalBytes) {
            break;
          }
          total += size;
        }
        final nameRaw = item['name'];
        final name = nameRaw is String && nameRaw.trim().isNotEmpty
            ? nameRaw
            : p.basename(path);
        files.add(ClipboardFilePayload(path: path, name: name, size: size));
      }
      if (files.isEmpty) {
        return null;
      }
      return ClipboardSnapshot(
        kind: ClipboardPayloadKind.files,
        files: List<ClipboardFilePayload>.unmodifiable(files),
        availableKinds: const <ClipboardPayloadKind>{
          ClipboardPayloadKind.files,
        },
      );
    }
    return null;
  }

  @override
  Future<void> writeImage(String path, [String? mime]) async {
    try {
      await _richChannel.invokeMethod<bool>('writeClipboardImage', {
        'path': path,
        if (mime != null && mime.isNotEmpty) 'mime': mime,
      });
    } on MissingPluginException {
      throw const ClipboardException(
        'Буфер обмена с файлами недоступен на этой платформе',
      );
    } on PlatformException catch (error) {
      throw ClipboardException(
        error.message?.trim().isNotEmpty == true
            ? error.message!
            : 'Не удалось записать изображение в буфер обмена',
      );
    }
  }

  @override
  Future<void> writeFiles(List<String> paths) async {
    try {
      await _richChannel.invokeMethod<bool>('writeClipboardFiles', {
        'paths': paths,
      });
    } on MissingPluginException {
      throw const ClipboardException(
        'Буфер обмена с файлами недоступен на этой платформе',
      );
    } on PlatformException catch (error) {
      throw ClipboardException(
        error.message?.trim().isNotEmpty == true
            ? error.message!
            : 'Не удалось записать файлы в буфер обмена',
      );
    }
  }

  @override
  Future<void> clear() async {
    try {
      await _richChannel.invokeMethod<bool>('clearClipboard');
    } on MissingPluginException {
      try {
        await Clipboard.setData(const ClipboardData(text: ''));
      } catch (_) {
        // Платформа может запрещать доступ к буферу из фона.
      }
    } on PlatformException {
      try {
        await Clipboard.setData(const ClipboardData(text: ''));
      } catch (_) {
        // Платформа может запрещать доступ к буферу из фона.
      }
    }
  }

  static int? _asInt(dynamic value) {
    if (value is int) {
      return value;
    }
    if (value is num) {
      return value.toInt();
    }
    return null;
  }
}

/// Оперативный буфер для unit-тестов (текст, изображения и файлы в памяти).
class InMemoryClipboardPort implements ClipboardPort, RichClipboardPort {
  String? _value;
  ClipboardSnapshot? _snapshot;

  /// Текущий снимок rich-буфера (для проверок в тестах).
  ClipboardSnapshot? get snapshot => _snapshot;

  @override
  Future<void> write(String text) async {
    _value = text;
    _snapshot = text.isEmpty
        ? null
        : ClipboardSnapshot(
            kind: ClipboardPayloadKind.text,
            text: text,
            availableKinds: const <ClipboardPayloadKind>{
              ClipboardPayloadKind.text,
            },
          );
  }

  @override
  Future<String?> read() async => _value;

  @override
  Future<void> writeText(String text) => write(text);

  @override
  Future<ClipboardSnapshot?> readRich({
    ClipboardLimits limits = const ClipboardLimits(),
  }) async => _snapshot;

  @override
  Future<void> writeImage(String path, [String? mime]) async {
    int? size;
    try {
      final file = File(path);
      if (await file.exists()) {
        size = await file.length();
      }
    } catch (_) {
      size = null;
    }
    _value = null;
    _snapshot = ClipboardSnapshot(
      kind: ClipboardPayloadKind.image,
      image: ClipboardImagePayload(path: path, mime: mime, size: size),
      availableKinds: const <ClipboardPayloadKind>{ClipboardPayloadKind.image},
    );
  }

  @override
  Future<void> writeFiles(List<String> paths) async {
    if (paths.isEmpty) {
      await clear();
      return;
    }
    final files = <ClipboardFilePayload>[];
    for (final path in paths) {
      int? size;
      try {
        final file = File(path);
        if (await file.exists()) {
          size = await file.length();
        }
      } catch (_) {
        size = null;
      }
      files.add(
        ClipboardFilePayload(path: path, name: p.basename(path), size: size),
      );
    }
    _value = null;
    _snapshot = ClipboardSnapshot(
      kind: ClipboardPayloadKind.files,
      files: List<ClipboardFilePayload>.unmodifiable(files),
      availableKinds: const <ClipboardPayloadKind>{ClipboardPayloadKind.files},
    );
  }

  /// Позволяет тестам подменить снимок буфера произвольным содержимым.
  void setSnapshot(ClipboardSnapshot? snapshot) {
    _snapshot = snapshot;
    _value = snapshot?.kind == ClipboardPayloadKind.text
        ? snapshot?.text
        : null;
  }

  @override
  Future<void> clear() async {
    _value = null;
    _snapshot = null;
  }
}
