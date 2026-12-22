/// Глобальный поиск по локальным данным LAN Sync (для командной палитры Ctrl+K).
library;

import 'dart:convert';

import '../../vault/passwords/password_vault_service.dart';
import '../database/app_database.dart';
import '../models/enums.dart';

/// Результат глобального поиска, сгруппированный по разделам приложения.
class GlobalSearchResults {
  const GlobalSearchResults({
    this.files = const <GlobalSearchFileHit>[],
    this.vaultEntries = const <GlobalSearchVaultHit>[],
    this.contacts = const <GlobalSearchContactHit>[],
    this.messages = const <GlobalSearchMessageHit>[],
    this.logs = const <GlobalSearchLogHit>[],
  });

  final List<GlobalSearchFileHit> files;
  final List<GlobalSearchVaultHit> vaultEntries;
  final List<GlobalSearchContactHit> contacts;
  final List<GlobalSearchMessageHit> messages;
  final List<GlobalSearchLogHit> logs;

  /// Ни одной группы с результатами.
  bool get isEmpty =>
      files.isEmpty &&
      vaultEntries.isEmpty &&
      contacts.isEmpty &&
      messages.isEmpty &&
      logs.isEmpty;

  /// Суммарное количество найденных элементов по всем группам.
  int get totalCount =>
      files.length +
      vaultEntries.length +
      contacts.length +
      messages.length +
      logs.length;
}

/// Найденный проиндексированный файл.
class GlobalSearchFileHit {
  const GlobalSearchFileHit({
    required this.relativePath,
    required this.category,
    required this.sizeBytes,
    required this.modifiedAt,
    this.absolutePath = '',
  });

  final String relativePath;
  final String category;
  final int sizeBytes;
  final DateTime modifiedAt;
  final String absolutePath;

  /// Имя файла без каталога.
  String get fileName {
    final normalized = relativePath.replaceAll('\\', '/');
    final slash = normalized.lastIndexOf('/');
    return slash < 0 ? normalized : normalized.substring(slash + 1);
  }
}

/// Найденная запись Vault (метаданные без пароля/секретов).
class GlobalSearchVaultHit {
  const GlobalSearchVaultHit({
    required this.id,
    required this.title,
    required this.username,
    required this.url,
  });

  final String id;
  final String title;
  final String username;
  final String url;

  /// Подзаголовок для отображения: логин и/или URL.
  String get subtitle {
    final parts = <String>[
      if (username.trim().isNotEmpty) username.trim(),
      if (url.trim().isNotEmpty) url.trim(),
    ];
    return parts.join(' • ');
  }
}

/// Найденный контакт.
class GlobalSearchContactHit {
  const GlobalSearchContactHit({
    required this.id,
    required this.displayName,
    required this.subtitle,
  });

  final String id;
  final String displayName;
  final String subtitle;
}

/// Найденное сообщение LAN-чата.
class GlobalSearchMessageHit {
  const GlobalSearchMessageHit({
    required this.id,
    required this.senderName,
    required this.preview,
    required this.sentAt,
    required this.outgoing,
  });

  final String id;
  final String senderName;

  /// Сниппет текста сообщения (или имени вложения), до ~120 символов.
  final String preview;
  final DateTime sentAt;
  final bool outgoing;
}

/// Найденная запись журнала операций.
class GlobalSearchLogHit {
  const GlobalSearchLogHit({
    required this.id,
    required this.fileName,
    required this.preview,
    required this.timestamp,
    required this.status,
  });

  final int id;
  final String fileName;

  /// Сниппет сообщения журнала, до ~120 символов.
  final String preview;
  final DateTime timestamp;
  final String status;
}

/// Поиск по файлам, Vault, контактам, сообщениям и журналу операций.
///
/// Поиск нечувствителен к регистру; при нескольких словах каждое слово должно
/// встречаться в целевом тексте записи. Внутри группы результаты упорядочены по
/// качеству совпадения (точное > префикс > начало слова > подстрока), при
/// равенстве — сначала более новые. Сбой чтения любой группы не прерывает поиск:
/// такая группа просто остаётся пустой. Пароли Vault никогда не расшифровываются
/// и не попадают в результаты.
class GlobalSearchService {
  GlobalSearchService({
    required AppDatabase db,
    PasswordVaultService? vault,
    int perGroupLimit = 8,
    DateTime Function()? clock,
  }) : _db = db,
       _vault = vault,
       perGroupLimit = perGroupLimit < 0 ? 0 : perGroupLimit,
       _clock = clock ?? DateTime.now;

  /// Максимальное количество результатов в каждой группе.
  final int perGroupLimit;

  final AppDatabase _db;
  final PasswordVaultService? _vault;
  final DateTime Function() _clock;

  /// Текущее время (по часам сервиса).
  DateTime now() => _clock();

  /// Длина сниппета по умолчанию для сообщений/логов.
  static const int previewLength = 120;

  /// Выполняет поиск по всем группам. Пустой/пробельный запрос возвращает
  /// пустой результат без обращения к БД.
  Future<GlobalSearchResults> search(String rawQuery) async {
    final trimmed = rawQuery.trim();
    if (trimmed.isEmpty) {
      return const GlobalSearchResults();
    }
    final query = trimmed.toLowerCase();
    final terms = query
        .split(RegExp(r'\s+'))
        .where((term) => term.isNotEmpty)
        .toList(growable: false);
    if (terms.isEmpty) {
      return const GlobalSearchResults();
    }

    final filesFuture = _guard(
      () => _searchFiles(query, terms),
      const <GlobalSearchFileHit>[],
    );
    final vaultFuture = _guard(
      () => _searchVault(query, terms),
      const <GlobalSearchVaultHit>[],
    );
    final contactsFuture = _guard(
      () => _searchContacts(query, terms),
      const <GlobalSearchContactHit>[],
    );
    final messagesFuture = _guard(
      () => _searchMessages(query, terms),
      const <GlobalSearchMessageHit>[],
    );
    final logsFuture = _guard(
      () => _searchLogs(query, terms),
      const <GlobalSearchLogHit>[],
    );

    return GlobalSearchResults(
      files: await filesFuture,
      vaultEntries: await vaultFuture,
      contacts: await contactsFuture,
      messages: await messagesFuture,
      logs: await logsFuture,
    );
  }

  /// Сжимает пробелы/переводы строк и обрезает текст до [maxLength] символов,
  /// стараясь оставить в окне первое совпадение с [query].
  static String buildPreview(
    String text,
    String query, {
    int maxLength = previewLength,
  }) {
    final collapsed = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (collapsed.isEmpty || maxLength <= 0) {
      return '';
    }
    if (collapsed.length <= maxLength) {
      return collapsed;
    }
    final normalizedQuery = query.trim().toLowerCase();
    final terms = normalizedQuery
        .split(RegExp(r'\s+'))
        .where((term) => term.isNotEmpty);
    final lower = collapsed.toLowerCase();
    var matchIndex = -1;
    if (normalizedQuery.isNotEmpty) {
      matchIndex = lower.indexOf(normalizedQuery);
    }
    if (matchIndex < 0) {
      for (final term in terms) {
        final index = lower.indexOf(term);
        if (index >= 0 && (matchIndex < 0 || index < matchIndex)) {
          matchIndex = index;
        }
      }
    }

    const lead = 36;
    var start = 0;
    var end = maxLength;
    if (matchIndex > lead) {
      start = matchIndex - lead;
      end = start + maxLength;
    }
    if (end >= collapsed.length) {
      end = collapsed.length;
      start = end - maxLength;
      if (start < 0) {
        start = 0;
      }
    }
    // Не разрезаем суррогатную пару эмодзи.
    if (start > 0 && _isLowSurrogate(collapsed.codeUnitAt(start))) {
      start -= 1;
    }
    if (end < collapsed.length &&
        end > 0 &&
        _isHighSurrogate(collapsed.codeUnitAt(end - 1))) {
      end -= 1;
    }
    final slice = collapsed.substring(start, end).trim();
    final prefix = start > 0 ? '…' : '';
    final suffix = end < collapsed.length ? '…' : '';
    return '$prefix$slice$suffix';
  }

  // ---------------------------------------------------------------------------
  // Группы поиска
  // ---------------------------------------------------------------------------

  Future<List<GlobalSearchFileHit>> _searchFiles(
    String query,
    List<String> terms,
  ) async {
    final entries = await _db.getAllIndexEntries();
    final scored = <_Scored<GlobalSearchFileHit>>[];
    for (final entry in entries) {
      if (entry.syncState == SyncFileState.deleted.name ||
          entry.syncState == SyncFileState.failed.name) {
        continue;
      }
      final tier = _matchTier(
        fields: <String>[entry.relativePath, entry.category],
        query: query,
        terms: terms,
      );
      if (tier == null) {
        continue;
      }
      scored.add(
        _Scored<GlobalSearchFileHit>(
          item: GlobalSearchFileHit(
            relativePath: entry.relativePath,
            category: entry.category,
            sizeBytes: entry.size,
            modifiedAt: entry.modifiedAt.toUtc(),
            absolutePath: entry.absolutePath,
          ),
          tier: tier,
          timestamp: entry.modifiedAt.toUtc(),
          tieBreaker: entry.relativePath,
        ),
      );
    }
    return _rankAndLimit(scored);
  }

  Future<List<GlobalSearchVaultHit>> _searchVault(
    String query,
    List<String> terms,
  ) async {
    final vault = _vault;
    if (vault == null) {
      return const <GlobalSearchVaultHit>[];
    }
    if (!await vault.isInitialized()) {
      return const <GlobalSearchVaultHit>[];
    }
    final entries = await _db.getPasswordEntries();
    final scored = <_Scored<GlobalSearchVaultHit>>[];
    for (final entry in entries) {
      if (entry.isDeleted) {
        continue;
      }
      // Пароль (encryptedPassword) намеренно не участвует в поиске и не
      // попадает в результат.
      final tier = _matchTier(
        fields: <String>[
          entry.title,
          entry.username,
          entry.url,
          entry.tags,
          entry.category,
        ],
        query: query,
        terms: terms,
      );
      if (tier == null) {
        continue;
      }
      scored.add(
        _Scored<GlobalSearchVaultHit>(
          item: GlobalSearchVaultHit(
            id: entry.id,
            title: entry.title,
            username: entry.username,
            url: entry.url,
          ),
          tier: tier,
          timestamp: entry.updatedAt,
          tieBreaker: entry.title,
        ),
      );
    }
    return _rankAndLimit(scored);
  }

  Future<List<GlobalSearchContactHit>> _searchContacts(
    String query,
    List<String> terms,
  ) async {
    final records = await _db.getContactRecords();
    final scored = <_Scored<GlobalSearchContactHit>>[];
    for (final record in records) {
      if (record.isDeleted) {
        continue;
      }
      final phones = _decodeJsonList(record.phonesJson);
      final emails = _decodeJsonList(record.emailsJson);
      final tier = _matchTier(
        fields: <String>[
          record.displayName,
          ...phones,
          ...emails,
          record.company ?? '',
          record.notes ?? '',
        ],
        query: query,
        terms: terms,
      );
      if (tier == null) {
        continue;
      }
      scored.add(
        _Scored<GlobalSearchContactHit>(
          item: GlobalSearchContactHit(
            id: record.id,
            displayName: record.displayName,
            subtitle: _contactSubtitle(record, phones, emails),
          ),
          tier: tier,
          timestamp: record.updatedAt,
          tieBreaker: record.displayName,
        ),
      );
    }
    return _rankAndLimit(scored);
  }

  Future<List<GlobalSearchMessageHit>> _searchMessages(
    String query,
    List<String> terms,
  ) async {
    final messages = await _db.getChatMessages(limit: 2000);
    final scored = <_Scored<GlobalSearchMessageHit>>[];
    for (final message in messages) {
      final tier = _matchTier(
        fields: <String>[
          message.body,
          message.attachmentName,
          message.senderName,
        ],
        query: query,
        terms: terms,
      );
      if (tier == null) {
        continue;
      }
      final source = message.body.trim().isNotEmpty
          ? message.body
          : message.attachmentName;
      scored.add(
        _Scored<GlobalSearchMessageHit>(
          item: GlobalSearchMessageHit(
            id: message.id,
            senderName: message.senderName,
            preview: buildPreview(source, query),
            sentAt: message.sentAt.toUtc(),
            outgoing: message.outgoing,
          ),
          tier: tier,
          timestamp: message.sentAt.toUtc(),
          tieBreaker: message.id,
        ),
      );
    }
    return _rankAndLimit(scored);
  }

  Future<List<GlobalSearchLogHit>> _searchLogs(
    String query,
    List<String> terms,
  ) async {
    final logs = await _db.getLogs(limit: 2000);
    final scored = <_Scored<GlobalSearchLogHit>>[];
    for (final log in logs) {
      final tier = _matchTier(
        fields: <String>[log.fileName, log.message, log.category],
        query: query,
        terms: terms,
      );
      if (tier == null) {
        continue;
      }
      final source = log.message.trim().isNotEmpty ? log.message : log.fileName;
      scored.add(
        _Scored<GlobalSearchLogHit>(
          item: GlobalSearchLogHit(
            id: log.id,
            fileName: log.fileName,
            preview: buildPreview(source, query),
            timestamp: log.timestamp.toUtc(),
            status: log.status,
          ),
          tier: tier,
          timestamp: log.timestamp.toUtc(),
          tieBreaker: '${log.id}',
        ),
      );
    }
    return _rankAndLimit(scored);
  }

  // ---------------------------------------------------------------------------
  // Вспомогательные функции
  // ---------------------------------------------------------------------------

  Future<List<T>> _guard<T>(
    Future<List<T>> Function() body,
    List<T> fallback,
  ) async {
    try {
      return await body();
    } catch (_) {
      return fallback;
    }
  }

  List<T> _rankAndLimit<T>(List<_Scored<T>> scored) {
    if (perGroupLimit <= 0 || scored.isEmpty) {
      return <T>[];
    }
    scored.sort((a, b) {
      final byTier = a.tier.compareTo(b.tier);
      if (byTier != 0) {
        return byTier;
      }
      final byTime = b.timestamp.compareTo(a.timestamp);
      if (byTime != 0) {
        return byTime;
      }
      return a.tieBreaker.compareTo(b.tieBreaker);
    });
    return scored
        .take(perGroupLimit)
        .map((entry) => entry.item)
        .toList(growable: false);
  }

  /// Возвращает ранг совпадения (0 — лучше) или `null`, если не совпало.
  ///
  /// Ранги: 0 — точное совпадение поля, 1 — префикс поля, 2 — начало слова,
  /// 3 — подстрока, 4 — все слова в одном поле (не подряд), 5 — все слова
  /// разбросаны по разным полям.
  static int? _matchTier({
    required List<String> fields,
    required String query,
    required List<String> terms,
  }) {
    final normalizedFields = <String>[
      for (final field in fields)
        if (field.trim().isNotEmpty) field.toLowerCase(),
    ];
    if (normalizedFields.isEmpty) {
      return null;
    }
    final combined = normalizedFields.join('\n');
    for (final term in terms) {
      if (!combined.contains(term)) {
        return null;
      }
    }
    int? best;
    for (final field in normalizedFields) {
      final tier = _fieldTier(field, query);
      if (tier != null && (best == null || tier < best)) {
        best = tier;
      }
    }
    if (best != null) {
      return best;
    }
    if (terms.length > 1) {
      for (final field in normalizedFields) {
        if (terms.every(field.contains)) {
          return 4;
        }
      }
      return 5;
    }
    return 3;
  }

  static int? _fieldTier(String field, String query) {
    if (field == query) {
      return 0;
    }
    if (field.startsWith(query)) {
      return 1;
    }
    if (_containsAtWordStart(field, query)) {
      return 2;
    }
    if (field.contains(query)) {
      return 3;
    }
    return null;
  }

  static bool _containsAtWordStart(String field, String query) {
    if (query.isEmpty) {
      return false;
    }
    var start = 0;
    while (start < field.length) {
      final index = field.indexOf(query, start);
      if (index < 0) {
        return false;
      }
      if (index == 0 || _isWordSeparator(field.codeUnitAt(index - 1))) {
        return true;
      }
      start = index + 1;
    }
    return false;
  }

  static const String _wordSeparators = ' /\\_.-:,;()[]{}|+@#=&?!\'"';

  static bool _isWordSeparator(int codeUnit) {
    return codeUnit <= 0x20 || _wordSeparators.codeUnits.contains(codeUnit);
  }

  static bool _isLowSurrogate(int codeUnit) =>
      codeUnit >= 0xDC00 && codeUnit <= 0xDFFF;

  static bool _isHighSurrogate(int codeUnit) =>
      codeUnit >= 0xD800 && codeUnit <= 0xDBFF;

  static List<String> _decodeJsonList(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return const <String>[];
    }
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is List) {
        return <String>[
          for (final item in decoded)
            if (item != null && item.toString().trim().isNotEmpty)
              item.toString().trim(),
        ];
      }
    } catch (_) {
      // Не JSON — используем исходную строку как есть.
    }
    return <String>[trimmed];
  }

  static String _contactSubtitle(
    ContactRecordRow record,
    List<String> phones,
    List<String> emails,
  ) {
    final company = record.company?.trim() ?? '';
    if (company.isNotEmpty) {
      return company;
    }
    if (phones.isNotEmpty) {
      return phones.first;
    }
    if (emails.isNotEmpty) {
      return emails.first;
    }
    return '';
  }
}

class _Scored<T> {
  const _Scored({
    required this.item,
    required this.tier,
    required this.timestamp,
    required this.tieBreaker,
  });

  final T item;
  final int tier;
  final DateTime timestamp;
  final String tieBreaker;
}
