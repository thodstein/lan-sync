/// Временные одноразовые ссылки для безопасного скачивания файлов из индекса.
///
/// Ссылка хранится в KeyValueStore (`KvKeys.shareLinks`) как JSON-список и
/// открывает доступ к файлу по адресу `/s/<token>` без постоянного токена
/// веб-доступа. Токен генерируется криптографически стойким генератором
/// (16 байт → 32 hex-символа), сравнение выполняется за постоянное время.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../../core/database/app_database.dart';
import '../../core/models/enums.dart';
import '../../core/utils/path_sanitizer.dart';

/// Ошибка работы с временными ссылками (валидация, лимиты, отсутствие файла).
class ShareLinkException implements Exception {
  const ShareLinkException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Временная ссылка на файл из индекса синхронизации.
class ShareLink {
  const ShareLink({
    required this.id,
    required this.token,
    required this.relativePath,
    required this.category,
    required this.fileName,
    required this.sizeBytes,
    required this.createdAt,
    required this.expiresAt,
    this.maxDownloads = 0,
    this.downloadCount = 0,
    this.revoked = false,
    this.lastDownloadedAt,
  });

  final String id;
  final String token;
  final String relativePath;
  final String category;
  final String fileName;
  final int sizeBytes;
  final DateTime createdAt;
  final DateTime expiresAt;

  /// Максимальное число скачиваний; 0 — без ограничения.
  final int maxDownloads;
  final int downloadCount;
  final bool revoked;
  final DateTime? lastDownloadedAt;

  /// Путь ссылки на встроенном HTTP-сервере веб-доступа.
  String get urlPath => '/s/$token';

  /// Без ограничения по числу скачиваний.
  bool get isUnlimited => maxDownloads <= 0;

  /// Осталось скачиваний или null, если лимит не задан.
  int? get remainingDownloads {
    if (isUnlimited) {
      return null;
    }
    final left = maxDownloads - downloadCount;
    return left < 0 ? 0 : left;
  }

  bool isExpired(DateTime now) => !now.toUtc().isBefore(expiresAt.toUtc());

  bool isActive(DateTime now) {
    if (revoked || isExpired(now)) {
      return false;
    }
    if (!isUnlimited && downloadCount >= maxDownloads) {
      return false;
    }
    return true;
  }

  ShareLink copyWith({
    int? downloadCount,
    bool? revoked,
    DateTime? lastDownloadedAt,
  }) {
    return ShareLink(
      id: id,
      token: token,
      relativePath: relativePath,
      category: category,
      fileName: fileName,
      sizeBytes: sizeBytes,
      createdAt: createdAt,
      expiresAt: expiresAt,
      maxDownloads: maxDownloads,
      downloadCount: downloadCount ?? this.downloadCount,
      revoked: revoked ?? this.revoked,
      lastDownloadedAt: lastDownloadedAt ?? this.lastDownloadedAt,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'token': token,
      'relativePath': relativePath,
      'category': category,
      'fileName': fileName,
      'sizeBytes': sizeBytes,
      'createdAt': createdAt.toUtc().toIso8601String(),
      'expiresAt': expiresAt.toUtc().toIso8601String(),
      'maxDownloads': maxDownloads,
      'downloadCount': downloadCount,
      'revoked': revoked,
      'lastDownloadedAt': lastDownloadedAt?.toUtc().toIso8601String(),
    };
  }

  factory ShareLink.fromJson(Map<String, dynamic> json) {
    final lastRaw = json['lastDownloadedAt'];
    return ShareLink(
      id: json['id'] as String? ?? '',
      token: json['token'] as String? ?? '',
      relativePath: json['relativePath'] as String? ?? '',
      category: json['category'] as String? ?? '',
      fileName: json['fileName'] as String? ?? '',
      sizeBytes: (json['sizeBytes'] as num?)?.toInt() ?? 0,
      createdAt: DateTime.parse(json['createdAt'] as String? ?? '').toUtc(),
      expiresAt: DateTime.parse(json['expiresAt'] as String? ?? '').toUtc(),
      maxDownloads: (json['maxDownloads'] as num?)?.toInt() ?? 0,
      downloadCount: (json['downloadCount'] as num?)?.toInt() ?? 0,
      revoked: json['revoked'] as bool? ?? false,
      lastDownloadedAt: lastRaw is String && lastRaw.isNotEmpty
          ? DateTime.parse(lastRaw).toUtc()
          : null,
    );
  }
}

/// Результат проверки токена временной ссылки.
enum ShareLinkAccessStatus {
  ok,
  notFound,
  expired,
  revoked,
  downloadLimitReached,
  fileMissing,
}

/// Результат авторизации по токену ссылки.
class ShareLinkAccess {
  const ShareLinkAccess({
    required this.status,
    this.link,
    this.absolutePath = '',
    this.fileName = '',
    this.sizeBytes = 0,
  });

  final ShareLinkAccessStatus status;
  final ShareLink? link;
  final String absolutePath;
  final String fileName;
  final int sizeBytes;

  bool get isOk => status == ShareLinkAccessStatus.ok;
}

/// Сервис временных одноразовых ссылок на файлы из индекса синхронизации.
class ShareLinkService {
  ShareLinkService({required AppDatabase db, DateTime Function()? clock})
    : _db = db,
      _clock = clock ?? DateTime.now;

  static const int maxActiveLinks = 50;
  static const Duration maxTtl = Duration(days: 30);
  static const Duration minTtl = Duration(minutes: 1);
  static const int maxDownloadsLimit = 100;
  static const int tokenLength = 32;

  static final RegExp _tokenPattern = RegExp(r'^[0-9a-f]{32}$');

  final AppDatabase _db;
  final DateTime Function() _clock;
  final Random _random = Random.secure();

  /// Очередь последовательных операций чтения-изменения-записи KV.
  Future<void> _tail = Future<void>.value();

  /// Проверяет формат токена: ровно 32 hex-символа в нижнем регистре.
  static bool isWellFormedToken(String token) => _tokenPattern.hasMatch(token);

  Future<T> _synchronized<T>(Future<T> Function() action) async {
    final previous = _tail;
    final gate = Completer<void>();
    _tail = gate.future;
    await previous;
    try {
      return await action();
    } finally {
      gate.complete();
    }
  }

  String _randomHex(int bytes) {
    final buffer = StringBuffer();
    for (var i = 0; i < bytes; i++) {
      buffer.write(_random.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }

  Future<List<ShareLink>> _loadLinks() async {
    final raw = await _db.getKv(KvKeys.shareLinks);
    if (raw == null || raw.trim().isEmpty) {
      return <ShareLink>[];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        return <ShareLink>[];
      }
      final result = <ShareLink>[];
      for (final item in decoded) {
        try {
          if (item is Map<String, dynamic>) {
            result.add(ShareLink.fromJson(item));
          } else if (item is Map) {
            result.add(ShareLink.fromJson(Map<String, dynamic>.from(item)));
          }
        } catch (_) {
          // Повреждённую запись пропускаем, остальные ссылки сохраняем.
        }
      }
      return result;
    } catch (_) {
      // Битый JSON — считаем список пустым.
      return <ShareLink>[];
    }
  }

  Future<void> _saveLinks(List<ShareLink> links) {
    final payload = jsonEncode(
      links.map((link) => link.toJson()).toList(growable: false),
    );
    return _db.setKv(KvKeys.shareLinks, payload);
  }

  List<ShareLink> _pruned(List<ShareLink> links, DateTime now, Duration grace) {
    return links.where((link) {
      if (link.isActive(now)) {
        return true;
      }
      // Неактивную ссылку удаляем, когда expiresAt + grace < now.
      return !link.expiresAt.add(grace).isBefore(now);
    }).toList();
  }

  bool _isActiveEntry(FileIndexEntry entry) {
    return entry.syncState != SyncFileState.deleted.name &&
        entry.syncState != SyncFileState.failed.name;
  }

  Future<FileIndexEntry?> _findActiveEntry(
    String relativePath,
    String category,
  ) async {
    if (category.isNotEmpty) {
      final row = await _db.findIndexEntry(relativePath, category);
      if (row != null && _isActiveEntry(row)) {
        return row;
      }
      return null;
    }
    final rows = await _db.getAllIndexEntries();
    for (final row in rows) {
      if (row.relativePath == relativePath && _isActiveEntry(row)) {
        return row;
      }
    }
    return null;
  }

  /// Создаёт временную ссылку на файл из индекса синхронизации.
  Future<ShareLink> create({
    required String relativePath,
    String category = '',
    Duration ttl = const Duration(hours: 24),
    int maxDownloads = 0,
  }) async {
    if (ttl < minTtl || ttl > maxTtl) {
      throw const ShareLinkException(
        'Срок действия ссылки должен быть от 1 минуты до 30 дней.',
      );
    }
    if (maxDownloads < 0 || maxDownloads > maxDownloadsLimit) {
      throw const ShareLinkException(
        'Лимит скачиваний должен быть от 0 до 100 (0 — без ограничения).',
      );
    }
    final entry = await _findActiveEntry(relativePath, category);
    if (entry == null) {
      throw const ShareLinkException('Файл не найден в индексе синхронизации');
    }
    final file = File(entry.absolutePath);
    if (!await file.exists()) {
      throw const ShareLinkException('Файл недоступен на диске');
    }
    return _synchronized(() async {
      final now = _clock().toUtc();
      final links = await _loadLinks();
      final kept = _pruned(links, now, const Duration(hours: 24));
      final activeCount = kept.where((link) => link.isActive(now)).length;
      if (activeCount >= maxActiveLinks) {
        throw ShareLinkException(
          'Достигнут лимит активных ссылок ($maxActiveLinks) — отзовите старые.',
        );
      }
      final id = 'link-${_randomHex(8)}';
      final token = _randomHex(16);
      final fileName = PathSanitizer.fileNameOf(entry.relativePath);
      final sizeBytes = entry.size > 0 ? entry.size : await file.length();
      final link = ShareLink(
        id: id,
        token: token,
        relativePath: entry.relativePath,
        category: entry.category,
        fileName: fileName.isEmpty ? entry.relativePath : fileName,
        sizeBytes: sizeBytes,
        createdAt: now,
        expiresAt: now.add(ttl),
        maxDownloads: maxDownloads,
      );
      kept.add(link);
      await _saveLinks(kept);
      return link;
    });
  }

  /// Список ссылок: по умолчанию только активные; сначала активные, затем
  /// по времени создания (новые выше).
  Future<List<ShareLink>> list({bool includeInactive = false}) async {
    final now = _clock().toUtc();
    final links = await _loadLinks();
    final filtered = includeInactive
        ? links
        : links.where((link) => link.isActive(now)).toList();
    filtered.sort((a, b) {
      final aActive = a.isActive(now);
      final bActive = b.isActive(now);
      if (aActive != bActive) {
        return aActive ? -1 : 1;
      }
      return b.createdAt.compareTo(a.createdAt);
    });
    return filtered;
  }

  /// Отзывает ссылку по id. Возвращает true, если ссылка найдена и была активна.
  Future<bool> revoke(String id) {
    return _synchronized(() async {
      final now = _clock().toUtc();
      final links = await _loadLinks();
      final index = links.indexWhere((link) => link.id == id);
      if (index < 0) {
        return false;
      }
      final link = links[index];
      final wasActive = link.isActive(now);
      if (!link.revoked) {
        links[index] = link.copyWith(revoked: true);
        await _saveLinks(links);
      }
      return wasActive;
    });
  }

  /// Отзывает все активные ссылки; возвращает количество отозванных.
  Future<int> revokeAll() {
    return _synchronized(() async {
      final now = _clock().toUtc();
      final links = await _loadLinks();
      var count = 0;
      final updated = <ShareLink>[];
      for (final link in links) {
        if (link.isActive(now)) {
          updated.add(link.copyWith(revoked: true));
          count++;
        } else {
          updated.add(link);
        }
      }
      if (count > 0) {
        await _saveLinks(updated);
      }
      return count;
    });
  }

  /// Удаляет неактивные ссылки, у которых `expiresAt + grace < now`.
  Future<void> prune({Duration grace = const Duration(hours: 24)}) {
    return _synchronized(() async {
      final now = _clock().toUtc();
      final links = await _loadLinks();
      final kept = _pruned(links, now, grace);
      if (kept.length != links.length) {
        await _saveLinks(kept);
      }
    });
  }

  bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) {
      return false;
    }
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }

  /// Проверяет токен и доступность файла, не увеличивая счётчик скачиваний.
  Future<ShareLinkAccess> authorize(String token) async {
    if (!isWellFormedToken(token)) {
      return const ShareLinkAccess(status: ShareLinkAccessStatus.notFound);
    }
    final now = _clock().toUtc();
    final links = await _loadLinks();
    ShareLink? match;
    for (final link in links) {
      if (_constantTimeEquals(link.token, token)) {
        match = link;
      }
    }
    if (match == null) {
      return const ShareLinkAccess(status: ShareLinkAccessStatus.notFound);
    }
    if (match.revoked) {
      return ShareLinkAccess(
        status: ShareLinkAccessStatus.revoked,
        link: match,
        fileName: match.fileName,
      );
    }
    if (match.isExpired(now)) {
      return ShareLinkAccess(
        status: ShareLinkAccessStatus.expired,
        link: match,
        fileName: match.fileName,
      );
    }
    if (!match.isUnlimited && match.downloadCount >= match.maxDownloads) {
      return ShareLinkAccess(
        status: ShareLinkAccessStatus.downloadLimitReached,
        link: match,
        fileName: match.fileName,
      );
    }
    final entry = await _findActiveEntry(match.relativePath, match.category);
    if (entry == null) {
      return ShareLinkAccess(
        status: ShareLinkAccessStatus.fileMissing,
        link: match,
        fileName: match.fileName,
      );
    }
    final file = File(entry.absolutePath);
    if (!await file.exists()) {
      return ShareLinkAccess(
        status: ShareLinkAccessStatus.fileMissing,
        link: match,
        fileName: match.fileName,
      );
    }
    final length = await file.length();
    final sizeBytes = entry.size > 0 ? entry.size : length;
    final entryName = PathSanitizer.fileNameOf(entry.relativePath);
    return ShareLinkAccess(
      status: ShareLinkAccessStatus.ok,
      link: match,
      absolutePath: entry.absolutePath,
      fileName: entryName.isEmpty ? match.fileName : entryName,
      sizeBytes: sizeBytes,
    );
  }

  /// Учитывает скачивание, если ссылка активна до инкремента; иначе null.
  Future<ShareLink?> recordDownload(String id) {
    return _synchronized(() async {
      final now = _clock().toUtc();
      final links = await _loadLinks();
      final index = links.indexWhere((link) => link.id == id);
      if (index < 0) {
        return null;
      }
      final link = links[index];
      if (!link.isActive(now)) {
        return null;
      }
      final updated = link.copyWith(
        downloadCount: link.downloadCount + 1,
        lastDownloadedAt: now,
      );
      links[index] = updated;
      await _saveLinks(links);
      return updated;
    });
  }

  /// Есть ли хотя бы одна активная ссылка (без проверки файла на диске).
  Future<bool> hasActiveLinks() async {
    final now = _clock().toUtc();
    final links = await _loadLinks();
    return links.any((link) => link.isActive(now));
  }
}
