/// Глобальный поиск по локальным данным LAN Sync (для командной палитры Ctrl+K).
library;

import 'dart:convert';

import '../../vault/passwords/password_vault_service.dart';
import '../database/app_database.dart';
import '../models/enums.dart';
import '../rules/rules_engine.dart';
import 'fuzzy_matcher.dart';
import 'settings_catalog.dart';

/// Результат глобального поиска, сгруппированный по разделам приложения.
class GlobalSearchResults {
  const GlobalSearchResults({
    this.files = const <GlobalSearchFileHit>[],
    this.vaultEntries = const <GlobalSearchVaultHit>[],
    this.contacts = const <GlobalSearchContactHit>[],
    this.messages = const <GlobalSearchMessageHit>[],
    this.logs = const <GlobalSearchLogHit>[],
    this.rules = const <GlobalSearchRuleHit>[],
    this.settings = const <GlobalSearchSettingHit>[],
    this.attachments = const <GlobalSearchAttachmentHit>[],
  });

  final List<GlobalSearchFileHit> files;
  final List<GlobalSearchVaultHit> vaultEntries;
  final List<GlobalSearchContactHit> contacts;
  final List<GlobalSearchMessageHit> messages;
  final List<GlobalSearchLogHit> logs;

  /// Правила автоматизации (Rules Engine), найденные по имени/сообщению/типу.
  final List<GlobalSearchRuleHit> rules;

  /// Разделы и настройки приложения из единого каталога.
  final List<GlobalSearchSettingHit> settings;

  /// Вложения LAN-чата (имя файла и тип вложения).
  final List<GlobalSearchAttachmentHit> attachments;

  /// Ни одной группы с результатами.
  bool get isEmpty =>
      files.isEmpty &&
      vaultEntries.isEmpty &&
      contacts.isEmpty &&
      messages.isEmpty &&
      logs.isEmpty &&
      rules.isEmpty &&
      settings.isEmpty &&
      attachments.isEmpty;

  /// Суммарное количество найденных элементов по всем группам.
  int get totalCount =>
      files.length +
      vaultEntries.length +
      contacts.length +
      messages.length +
      logs.length +
      rules.length +
      settings.length +
      attachments.length;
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

/// Найденное правило автоматизации (без секретов: URL/скрипты не индексируются).
class GlobalSearchRuleHit {
  const GlobalSearchRuleHit({
    required this.id,
    required this.name,
    required this.type,
    required this.action,
    this.typeLabel = '',
    this.actionLabel = '',
    this.message = '',
    this.condition = '',
    this.enabled = true,
  });

  final String id;
  final String name;

  /// Машинное имя типа (`schedule`, `filter`, `cron`, ...).
  final String type;

  /// Машинное имя действия (`pause`, `notify`, `webhook`, ...).
  final String action;

  /// Человекочитаемая подпись типа (для отображения).
  final String typeLabel;

  /// Человекочитаемая подпись действия (для отображения).
  final String actionLabel;
  final String message;

  /// Краткое описание условия срабатывания.
  final String condition;
  final bool enabled;

  /// Строка-подзаголовок для палитры.
  String get subtitle {
    final parts = <String>[
      if (typeLabel.trim().isNotEmpty) typeLabel.trim(),
      if (actionLabel.trim().isNotEmpty) actionLabel.trim(),
      if (condition.trim().isNotEmpty && condition.trim() != typeLabel.trim())
        condition.trim(),
    ];
    return parts.join(' · ');
  }
}

/// Найденный раздел/настройка приложения из каталога.
class GlobalSearchSettingHit {
  const GlobalSearchSettingHit({
    required this.section,
    required this.title,
    required this.subtitle,
    this.keywords = '',
  });

  final String section;
  final String title;
  final String subtitle;
  final String keywords;
}

/// Найденное вложение LAN-чата (имя файла и тип/kind).
class GlobalSearchAttachmentHit {
  const GlobalSearchAttachmentHit({
    required this.id,
    required this.name,
    required this.kind,
    required this.senderName,
    required this.sentAt,
    this.sizeBytes = 0,
    this.outgoing = false,
  });

  /// Идентификатор сообщения-владельца вложения.
  final String id;
  final String name;

  /// Тип вложения/сообщения (`file`, `voice`, `image`, ...).
  final String kind;
  final String senderName;
  final DateTime sentAt;
  final int sizeBytes;
  final bool outgoing;
}

/// Поиск по файлам, Vault, контактам, сообщениям, вложениям, журналу,
/// правилам автоматизации и настройкам.
///
/// Поиск нечувствителен к регистру и `ё/е`, поддерживает несколько слов и
/// нечёткий поиск (fuzzy subsequence) для опечаток. При нескольких словах
/// каждое слово должно встречаться в целевом тексте записи (как подстрока
/// либо как нечёткая подпоследовательность). Внутри группы результаты
/// упорядочены по качеству совпадения (точное > префикс > начало слова >
/// подстрока > слова в поле > слова в разных полях > нечёткое совпадение),
/// при равенстве — сначала более новые. Сбой чтения любой группы не прерывает
/// поиск: такая группа просто остаётся пустой. Пароли Vault никогда не
/// расшифровываются и не попадают в результаты; секреты правил (URL/скрипты)
/// также не индексируются.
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

  /// Максимальная длина одного слова запроса (защита от гигантских строк).
  static const int maxQueryTermLength = 64;

  static const FuzzyMatcher _fuzzy = FuzzyMatcher();

  /// Выполняет поиск по всем группам. Пустой/пробельный запрос возвращает
  /// пустой результат без обращения к БД.
  Future<GlobalSearchResults> search(String rawQuery) async {
    final trimmed = rawQuery.trim();
    if (trimmed.isEmpty) {
      return const GlobalSearchResults();
    }
    final query = FuzzyMatcher.normalize(trimmed);
    final terms = query
        .split(RegExp(r'\s+'))
        .where((term) => term.isNotEmpty)
        .map(
          (term) => term.length > maxQueryTermLength
              ? term.substring(0, maxQueryTermLength)
              : term,
        )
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
    final rulesFuture = _guard(
      () => _searchRules(query, terms),
      const <GlobalSearchRuleHit>[],
    );
    final settingsFuture = _guard(
      () async => _searchSettings(query, terms),
      const <GlobalSearchSettingHit>[],
    );
    final attachmentsFuture = _guard(
      () => _searchAttachments(query, terms),
      const <GlobalSearchAttachmentHit>[],
    );

    return GlobalSearchResults(
      files: await filesFuture,
      vaultEntries: await vaultFuture,
      contacts: await contactsFuture,
      messages: await messagesFuture,
      logs: await logsFuture,
      rules: await rulesFuture,
      settings: await settingsFuture,
      attachments: await attachmentsFuture,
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
      final quality = _matchQuality(
        fields: <String>[entry.relativePath, entry.category],
        query: query,
        terms: terms,
      );
      if (quality == null) {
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
          tier: quality.tier,
          fuzzyScore: quality.score,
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
      final quality = _matchQuality(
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
      if (quality == null) {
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
          tier: quality.tier,
          fuzzyScore: quality.score,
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
      final quality = _matchQuality(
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
      if (quality == null) {
        continue;
      }
      scored.add(
        _Scored<GlobalSearchContactHit>(
          item: GlobalSearchContactHit(
            id: record.id,
            displayName: record.displayName,
            subtitle: _contactSubtitle(record, phones, emails),
          ),
          tier: quality.tier,
          fuzzyScore: quality.score,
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
      final quality = _matchQuality(
        fields: <String>[
          message.body,
          message.attachmentName,
          message.senderName,
        ],
        query: query,
        terms: terms,
      );
      if (quality == null) {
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
          tier: quality.tier,
          fuzzyScore: quality.score,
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
      final quality = _matchQuality(
        fields: <String>[log.fileName, log.message, log.category],
        query: query,
        terms: terms,
      );
      if (quality == null) {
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
          tier: quality.tier,
          fuzzyScore: quality.score,
          timestamp: log.timestamp.toUtc(),
          tieBreaker: '${log.id}',
        ),
      );
    }
    return _rankAndLimit(scored);
  }

  Future<List<GlobalSearchRuleHit>> _searchRules(
    String query,
    List<String> terms,
  ) async {
    final raw = await _db.getKv(KvKeys.automationRules);
    if (raw == null || raw.trim().isEmpty) {
      return const <GlobalSearchRuleHit>[];
    }
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return const <GlobalSearchRuleHit>[];
    }
    if (decoded is! List) {
      return const <GlobalSearchRuleHit>[];
    }
    final scored = <_Scored<GlobalSearchRuleHit>>[];
    for (final item in decoded) {
      if (item is! Map) {
        continue;
      }
      AutomationRule rule;
      try {
        rule = AutomationRule.fromJson(Map<String, dynamic>.from(item));
      } catch (_) {
        continue;
      }
      // Секреты правила (webhookUrl/scriptPath/scriptArgs) намеренно не
      // участвуют в поиске и не попадают в результаты.
      final quality = _matchQuality(
        fields: <String>[
          rule.name,
          rule.message,
          rule.type.name,
          rule.type.label,
          rule.action.name,
          rule.action.label,
          rule.conditionLabel,
          'rules правило',
        ],
        query: query,
        terms: terms,
      );
      if (quality == null) {
        continue;
      }
      scored.add(
        _Scored<GlobalSearchRuleHit>(
          item: GlobalSearchRuleHit(
            id: rule.id,
            name: rule.name,
            type: rule.type.name,
            action: rule.action.name,
            typeLabel: rule.type.label,
            actionLabel: rule.action.label,
            message: rule.message,
            condition: rule.conditionLabel,
            enabled: rule.enabled,
          ),
          tier: quality.tier,
          fuzzyScore: quality.score,
          timestamp: DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
          tieBreaker: rule.name,
        ),
      );
    }
    return _rankAndLimit(scored);
  }

  List<GlobalSearchSettingHit> _searchSettings(
    String query,
    List<String> terms,
  ) {
    final scored = <_Scored<GlobalSearchSettingHit>>[];
    for (var index = 0; index < lanSyncSettingsCatalog.length; index++) {
      final item = lanSyncSettingsCatalog[index];
      final quality = _matchQuality(
        fields: <String>[
          item.title,
          item.subtitle,
          item.keywords,
          item.section,
        ],
        query: query,
        terms: terms,
      );
      if (quality == null) {
        continue;
      }
      scored.add(
        _Scored<GlobalSearchSettingHit>(
          item: GlobalSearchSettingHit(
            section: item.section,
            title: item.title,
            subtitle: item.subtitle,
            keywords: item.keywords,
          ),
          tier: quality.tier,
          fuzzyScore: quality.score,
          timestamp: DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
          tieBreaker: index.toString().padLeft(4, '0'),
        ),
      );
    }
    return _rankAndLimit(scored);
  }

  Future<List<GlobalSearchAttachmentHit>> _searchAttachments(
    String query,
    List<String> terms,
  ) async {
    final messages = await _db.getChatMessages(limit: 2000);
    final scored = <_Scored<GlobalSearchAttachmentHit>>[];
    for (final message in messages) {
      final name = message.attachmentName.trim();
      if (name.isEmpty) {
        continue;
      }
      final kind = message.kind.trim().isEmpty
          ? 'file'
          : message.kind.trim().toLowerCase();
      final quality = _matchQuality(
        fields: <String>[
          name,
          kind,
          _attachmentKindLabel(kind),
          message.mediaMime,
        ],
        query: query,
        terms: terms,
      );
      if (quality == null) {
        continue;
      }
      scored.add(
        _Scored<GlobalSearchAttachmentHit>(
          item: GlobalSearchAttachmentHit(
            id: message.id,
            name: name,
            kind: kind,
            senderName: message.senderName,
            sentAt: message.sentAt.toUtc(),
            sizeBytes: message.attachmentSize,
            outgoing: message.outgoing,
          ),
          tier: quality.tier,
          fuzzyScore: quality.score,
          timestamp: message.sentAt.toUtc(),
          tieBreaker: message.id,
        ),
      );
    }
    return _rankAndLimit(scored);
  }

  static String _attachmentKindLabel(String kind) {
    switch (kind) {
      case 'voice':
        return 'голосовое сообщение voice audio';
      case 'image':
      case 'photo':
        return 'изображение image photo';
      case 'video':
        return 'видео video';
      case 'file':
      case 'document':
        return 'файл file документ document';
      default:
        return kind;
    }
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
      if (a.tier >= 6) {
        final byScore = b.fuzzyScore.compareTo(a.fuzzyScore);
        if (byScore != 0) {
          return byScore;
        }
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

  /// Полное качество совпадения (ранг + оценка fuzzy) либо `null`.
  static _MatchQuality? _matchQuality({
    required List<String> fields,
    required String query,
    required List<String> terms,
  }) {
    final normalizedFields = <String>[
      for (final field in fields)
        if (field.trim().isNotEmpty) FuzzyMatcher.normalize(field),
    ];
    if (normalizedFields.isEmpty) {
      return null;
    }
    final combined = normalizedFields.join('\n');
    var allSubstring = true;
    for (final term in terms) {
      if (!combined.contains(term)) {
        allSubstring = false;
        break;
      }
    }
    if (allSubstring) {
      int? best;
      for (final field in normalizedFields) {
        final tier = _fieldTier(field, query);
        if (tier != null && (best == null || tier < best)) {
          best = tier;
        }
      }
      if (best != null) {
        return _MatchQuality(tier: best);
      }
      if (terms.length > 1) {
        for (final field in normalizedFields) {
          if (terms.every(field.contains)) {
            return const _MatchQuality(tier: 4);
          }
        }
        return const _MatchQuality(tier: 5);
      }
      return const _MatchQuality(tier: 3);
    }

    // Нечёткий фолбэк: каждое слово запроса должно найтись как
    // подпоследовательность хотя бы в одном из полей записи.
    var totalScore = 0.0;
    for (final term in terms) {
      double? bestTermScore;
      for (final field in normalizedFields) {
        final match = _fuzzy.match(term, field);
        if (match == null) {
          continue;
        }
        if (bestTermScore == null || match.score > bestTermScore) {
          bestTermScore = match.score;
        }
      }
      if (bestTermScore == null) {
        return null;
      }
      totalScore += bestTermScore;
    }
    final average = terms.isEmpty ? 0.0 : totalScore / terms.length;
    return _MatchQuality(tier: 6, score: average);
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

  static final Set<int> _separatorCodes = _wordSeparators.codeUnits.toSet();

  static bool _isWordSeparator(int codeUnit) {
    return codeUnit <= 0x20 || _separatorCodes.contains(codeUnit);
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

class _MatchQuality {
  const _MatchQuality({required this.tier, this.score = 0});

  final int tier;
  final double score;
}

class _Scored<T> {
  const _Scored({
    required this.item,
    required this.tier,
    required this.timestamp,
    required this.tieBreaker,
    this.fuzzyScore = 0,
  });

  final T item;
  final int tier;
  final double fuzzyScore;
  final DateTime timestamp;
  final String tieBreaker;
}
