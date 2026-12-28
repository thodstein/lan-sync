/// Дисковый LRU-кэш метаданных предпросмотра медиа-галереи.
///
/// Каталог кэша — подпапка кэша приложения (`lan_sync_media_preview`),
/// ограничен бюджетом [MediaPreviewCache.maxBytes] (по умолчанию 128 МиБ) и
/// числом записей [MediaPreviewCache.maxEntries]. При переполнении удаляются
/// самые давно использованные записи. Содержимое кэша не является секретами:
/// это производные метаданные (MIME, размеры, длительность) и, при
/// необходимости, уменьшенные превью-блобы; исходные файлы не копируются.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Запись индекса кэша.
class MediaPreviewCacheEntry {
  const MediaPreviewCacheEntry({
    required this.key,
    required this.blobSize,
    required this.metadata,
    required this.lastAccessMs,
  });

  final String key;
  final int blobSize;
  final Map<String, dynamic> metadata;
  final int lastAccessMs;

  /// Сериализованный размер метаданных (учитывается в бюджете диска).
  int get metadataSize => utf8.encode(jsonEncode(metadata)).length;

  /// Полный учитываемый размер записи на диске.
  int get size => blobSize + metadataSize;

  bool get hasBlob => blobSize > 0;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'blobSize': blobSize,
    'metadata': metadata,
    'lastAccess': lastAccessMs,
  };

  static MediaPreviewCacheEntry? fromJson(String key, Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final blobSizeRaw = raw['blobSize'];
    final lastAccessRaw = raw['lastAccess'];
    final blobSize = blobSizeRaw is num
        ? blobSizeRaw.toInt()
        : int.tryParse('$blobSizeRaw') ?? 0;
    final lastAccess = lastAccessRaw is num
        ? lastAccessRaw.toInt()
        : int.tryParse('$lastAccessRaw') ?? 0;
    final metadataRaw = raw['metadata'];
    final metadata = metadataRaw is Map
        ? Map<String, dynamic>.from(metadataRaw)
        : <String, dynamic>{};
    if (key.isEmpty || blobSize < 0) {
      return null;
    }
    return MediaPreviewCacheEntry(
      key: key,
      blobSize: blobSize,
      metadata: metadata,
      lastAccessMs: lastAccess < 0 ? 0 : lastAccess,
    );
  }
}

/// Сводка использования кэша.
class MediaPreviewCacheStats {
  const MediaPreviewCacheStats({
    required this.entries,
    required this.blobs,
    required this.totalBytes,
    required this.maxBytes,
    required this.maxEntries,
  });

  final int entries;
  final int blobs;
  final int totalBytes;
  final int maxBytes;
  final int maxEntries;

  double get usageFraction =>
      maxBytes <= 0 ? 0 : (totalBytes / maxBytes).clamp(0.0, 1.0);
}

/// Результат очистки кэша.
class MediaPreviewCacheClearResult {
  const MediaPreviewCacheClearResult({
    required this.removedEntries,
    required this.freedBytes,
  });

  final int removedEntries;
  final int freedBytes;
}

/// LRU-кэш превью и метаданных с ограничением дискового бюджета.
class MediaPreviewCache {
  MediaPreviewCache({
    Directory? directory,
    Future<Directory> Function()? directoryProvider,
    this.maxBytes = 128 * 1024 * 1024,
    this.maxEntries = 2000,
    this.maxEntryBytes = 32 * 1024 * 1024,
    DateTime Function()? clock,
  }) : _directory = directory,
       _directoryProvider = directoryProvider,
       _clock = clock ?? DateTime.now;

  final Directory? _directory;
  final Future<Directory> Function()? _directoryProvider;
  final int maxBytes;
  final int maxEntries;
  final int maxEntryBytes;
  final DateTime Function() _clock;

  final Map<String, MediaPreviewCacheEntry> _entries =
      <String, MediaPreviewCacheEntry>{};
  Future<void> _queue = Future<void>.value();
  Directory? _root;
  bool _loaded = false;
  int _maxAccessMs = 0;

  /// Текущий каталог кэша (после первой инициализации).
  Directory? get directory => _root;

  Future<T> _synchronized<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _queue = _queue.then((_) async {
      try {
        completer.complete(await action());
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }

  Future<Directory> _ensureLoaded() async {
    if (_loaded && _root != null) {
      return _root!;
    }
    Directory root;
    final injected = _directory;
    if (injected != null) {
      root = injected;
    } else {
      final provider = _directoryProvider;
      if (provider != null) {
        root = await provider();
      } else {
        Directory base;
        try {
          base = await getApplicationCacheDirectory();
        } catch (_) {
          try {
            base = await getTemporaryDirectory();
          } catch (_) {
            base = Directory(p.join(Directory.systemTemp.path, 'lan_sync'));
          }
        }
        root = Directory(p.join(base.path, 'lan_sync_media_preview'));
      }
    }
    if (!await root.exists()) {
      await root.create(recursive: true);
    }
    _root = root;
    _entries.clear();
    _maxAccessMs = 0;
    final indexFile = _indexFile(root);
    if (await indexFile.exists()) {
      try {
        final decoded = jsonDecode(await indexFile.readAsString());
        if (decoded is Map) {
          final rawEntries = decoded['entries'];
          if (rawEntries is Map) {
            for (final item in rawEntries.entries) {
              final key = '${item.key}';
              final entry = MediaPreviewCacheEntry.fromJson(key, item.value);
              if (entry == null) {
                continue;
              }
              if (entry.blobSize > 0) {
                final blob = _blobFile(root, key);
                if (!await blob.exists()) {
                  continue;
                }
              }
              _entries[key] = entry;
              if (entry.lastAccessMs > _maxAccessMs) {
                _maxAccessMs = entry.lastAccessMs;
              }
            }
          }
        }
      } catch (_) {
        // Повреждённый индекс кэша безопасно пересоздаётся.
        _entries.clear();
      }
    }
    _loaded = true;
    return root;
  }

  File _indexFile(Directory root) => File(p.join(root.path, 'index.json'));

  Directory _blobsDir(Directory root) => Directory(p.join(root.path, 'blobs'));

  File _blobFile(Directory root, String key) =>
      File(p.join(_blobsDir(root).path, '${_hashKey(key)}.bin'));

  static String _hashKey(String key) =>
      crypto.sha256.convert(utf8.encode(key)).toString();

  int _nextAccessMs() {
    var now = _clock().millisecondsSinceEpoch;
    if (now <= _maxAccessMs) {
      now = _maxAccessMs + 1;
    }
    _maxAccessMs = now;
    return now;
  }

  Future<void> _persistIndex(Directory root) async {
    final payload = <String, dynamic>{
      'version': 1,
      'entries': <String, dynamic>{
        for (final entry in _entries.entries) entry.key: entry.value.toJson(),
      },
    };
    final indexFile = _indexFile(root);
    final temp = File('${indexFile.path}.tmp');
    try {
      await temp.writeAsString(jsonEncode(payload), flush: true);
      if (await indexFile.exists()) {
        await indexFile.delete();
      }
      await temp.rename(indexFile.path);
    } catch (_) {
      try {
        if (await temp.exists()) {
          await temp.delete();
        }
      } catch (_) {
        // Игнорируем ошибку очистки временного индекса.
      }
    }
  }

  Future<bool> _writeBlobFile(
    Directory root,
    String key,
    Uint8List bytes,
  ) async {
    try {
      final dir = _blobsDir(root);
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      final blob = _blobFile(root, key);
      final temp = File('${blob.path}.tmp');
      await temp.writeAsBytes(bytes, flush: true);
      if (await blob.exists()) {
        await blob.delete();
      }
      await temp.rename(blob.path);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> _deleteBlob(Directory root, String key) async {
    try {
      final blob = _blobFile(root, key);
      if (await blob.exists()) {
        await blob.delete();
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<int> _evictLocked(Directory root, {String? protectedKey}) async {
    final limitBytes = maxBytes < 0 ? 0 : maxBytes;
    final limitEntries = maxEntries < 0 ? 0 : maxEntries;
    var removed = 0;
    int totalBytes() =>
        _entries.values.fold<int>(0, (sum, entry) => sum + entry.size);
    while (_entries.length > limitEntries || totalBytes() > limitBytes) {
      final candidates = _entries.entries
          .where((item) => item.key != protectedKey)
          .toList();
      if (candidates.isEmpty) {
        // Защищённая запись сама превышает новые лимиты — удаляем и её.
        final only = _entries.entries
            .where((item) => item.key == protectedKey)
            .toList();
        if (only.isEmpty) {
          break;
        }
        candidates.addAll(only);
      }
      candidates.sort((a, b) {
        final byAccess = a.value.lastAccessMs.compareTo(b.value.lastAccessMs);
        if (byAccess != 0) {
          return byAccess;
        }
        return a.key.compareTo(b.key);
      });
      final victim = candidates.first;
      _entries.remove(victim.key);
      if (victim.value.hasBlob) {
        await _deleteBlob(root, victim.key);
      }
      removed++;
      if (victim.key == protectedKey) {
        break;
      }
    }
    return removed;
  }

  /// Сохраняет бинарное превью (или уменьшенную копию) под ключом [key].
  ///
  /// Возвращает `false`, если запись превышает лимит одной записи/бюджет или
  /// файл не удалось записать.
  Future<bool> writeBlob(String key, Uint8List bytes) {
    return _synchronized(() async {
      final normalizedKey = key.trim();
      if (normalizedKey.isEmpty || bytes.isEmpty) {
        return false;
      }
      if (bytes.length > maxEntryBytes || bytes.length > maxBytes) {
        return false;
      }
      final root = await _ensureLoaded();
      if (!await _writeBlobFile(root, normalizedKey, bytes)) {
        return false;
      }
      final existing = _entries[normalizedKey];
      final metadata = existing == null
          ? <String, dynamic>{}
          : Map<String, dynamic>.from(existing.metadata);
      final entry = MediaPreviewCacheEntry(
        key: normalizedKey,
        blobSize: bytes.length,
        metadata: metadata,
        lastAccessMs: _nextAccessMs(),
      );
      if (entry.size > maxBytes) {
        await _deleteBlob(root, normalizedKey);
        return false;
      }
      _entries[normalizedKey] = entry;
      await _evictLocked(root, protectedKey: normalizedKey);
      await _persistIndex(root);
      return _entries.containsKey(normalizedKey);
    });
  }

  /// Читает бинарное превью по ключу [key] и обновляет LRU-метку.
  Future<Uint8List?> readBlob(String key) {
    return _synchronized(() async {
      final root = await _ensureLoaded();
      final entry = _entries[key];
      if (entry == null || !entry.hasBlob) {
        return null;
      }
      final blob = _blobFile(root, key);
      try {
        if (!await blob.exists()) {
          _entries.remove(key);
          await _persistIndex(root);
          return null;
        }
        final bytes = await blob.readAsBytes();
        _entries[key] = MediaPreviewCacheEntry(
          key: entry.key,
          blobSize: entry.blobSize,
          metadata: entry.metadata,
          lastAccessMs: _nextAccessMs(),
        );
        await _persistIndex(root);
        return bytes;
      } catch (_) {
        return null;
      }
    });
  }

  /// Сохраняет метаданные превью под ключом [key] (без блоба).
  Future<bool> writeMetadata(String key, Map<String, dynamic> metadata) {
    return _synchronized(() async {
      final normalizedKey = key.trim();
      if (normalizedKey.isEmpty) {
        return false;
      }
      final root = await _ensureLoaded();
      final existing = _entries[normalizedKey];
      final copy = Map<String, dynamic>.from(metadata);
      final candidate = MediaPreviewCacheEntry(
        key: normalizedKey,
        blobSize: existing?.blobSize ?? 0,
        metadata: copy,
        lastAccessMs: _nextAccessMs(),
      );
      if (candidate.size > maxEntryBytes || candidate.size > maxBytes) {
        return false;
      }
      _entries[normalizedKey] = candidate;
      await _evictLocked(root, protectedKey: normalizedKey);
      await _persistIndex(root);
      return _entries.containsKey(normalizedKey);
    });
  }

  /// Читает метаданные по ключу [key] и обновляет LRU-метку.
  Future<Map<String, dynamic>?> readMetadata(String key) {
    return _synchronized(() async {
      final root = await _ensureLoaded();
      final entry = _entries[key];
      if (entry == null) {
        return null;
      }
      if (entry.hasBlob) {
        final blob = _blobFile(root, key);
        if (!await blob.exists()) {
          _entries.remove(key);
          await _persistIndex(root);
          return null;
        }
      }
      _entries[key] = MediaPreviewCacheEntry(
        key: entry.key,
        blobSize: entry.blobSize,
        metadata: entry.metadata,
        lastAccessMs: _nextAccessMs(),
      );
      await _persistIndex(root);
      return Map<String, dynamic>.from(entry.metadata);
    });
  }

  /// Возвращает запись кэша (с обновлением LRU) или `null`.
  Future<MediaPreviewCacheEntry?> lookup(String key) {
    return _synchronized(() async {
      final root = await _ensureLoaded();
      final entry = _entries[key];
      if (entry == null) {
        return null;
      }
      if (entry.hasBlob) {
        final blob = _blobFile(root, key);
        if (!await blob.exists()) {
          _entries.remove(key);
          await _persistIndex(root);
          return null;
        }
      }
      final updated = MediaPreviewCacheEntry(
        key: entry.key,
        blobSize: entry.blobSize,
        metadata: entry.metadata,
        lastAccessMs: _nextAccessMs(),
      );
      _entries[key] = updated;
      await _persistIndex(root);
      return updated;
    });
  }

  /// Абсолютный путь к блобу записи или `null`.
  Future<String?> blobPath(String key) {
    return _synchronized(() async {
      final root = await _ensureLoaded();
      final entry = _entries[key];
      if (entry == null || !entry.hasBlob) {
        return null;
      }
      final blob = _blobFile(root, key);
      if (!await blob.exists()) {
        return null;
      }
      return blob.path;
    });
  }

  /// Удаляет одну запись кэша.
  Future<bool> remove(String key) {
    return _synchronized(() async {
      final root = await _ensureLoaded();
      final existed = _entries.remove(key) != null;
      if (existed) {
        await _deleteBlob(root, key);
        await _persistIndex(root);
      }
      return existed;
    });
  }

  /// Принудительно применяет LRU-очистку к текущим лимитам.
  Future<int> evict() {
    return _synchronized(() async {
      final root = await _ensureLoaded();
      final removed = await _evictLocked(root);
      if (removed > 0) {
        await _persistIndex(root);
      }
      return removed;
    });
  }

  /// Текущая статистика кэша.
  Future<MediaPreviewCacheStats> stats() {
    return _synchronized(() async {
      await _ensureLoaded();
      final totalBytes = _entries.values.fold<int>(
        0,
        (sum, entry) => sum + entry.size,
      );
      final blobs = _entries.values.where((entry) => entry.hasBlob).length;
      return MediaPreviewCacheStats(
        entries: _entries.length,
        blobs: blobs,
        totalBytes: totalBytes,
        maxBytes: maxBytes,
        maxEntries: maxEntries,
      );
    });
  }

  /// Полностью очищает кэш (индекс и блобы) и возвращает освобождённый объём.
  Future<MediaPreviewCacheClearResult> clear() {
    return _synchronized(() async {
      final root = await _ensureLoaded();
      final removedEntries = _entries.length;
      final freedBytes = _entries.values.fold<int>(
        0,
        (sum, entry) => sum + entry.size,
      );
      _entries.clear();
      try {
        final blobs = _blobsDir(root);
        if (await blobs.exists()) {
          await blobs.delete(recursive: true);
        }
        final indexFile = _indexFile(root);
        if (await indexFile.exists()) {
          await indexFile.delete();
        }
      } catch (_) {
        // Ошибка удаления отдельных файлов не должна ломать очистку.
      }
      _maxAccessMs = 0;
      return MediaPreviewCacheClearResult(
        removedEntries: removedEntries,
        freedBytes: freedBytes,
      );
    });
  }
}
