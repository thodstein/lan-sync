/// Шаблоны LAN Clipboard: сохранённые тексты и ссылки для быстрой отправки.
///
/// Хранятся локально в шифрованной БД (KeyValueStore, ключ
/// [KvKeys.clipboardSnippets]). В переносимые настройки и журнал не попадают:
/// содержимое шаблонов не логируется и не покидает устройство без явной
/// отправки пользователем.
library;

import 'dart:convert';
import 'dart:math';

import '../../core/database/app_database.dart';

/// Ошибка валидации шаблона LAN Clipboard.
class ClipboardSnippetException implements Exception {
  const ClipboardSnippetException(this.message);

  final String message;

  @override
  String toString() => 'ClipboardSnippetException: $message';
}

/// Сохранённый шаблон текста/ссылки.
class ClipboardSnippet {
  const ClipboardSnippet({
    required this.id,
    required this.title,
    required this.text,
    required this.createdAt,
  });

  final String id;
  final String title;
  final String text;
  final DateTime createdAt;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'title': title,
    'text': text,
    'createdAt': createdAt.toUtc().millisecondsSinceEpoch,
  };
}

/// Хранилище шаблонов LAN Clipboard поверх [AppDatabase] (KV-ключ).
class ClipboardSnippetStore {
  ClipboardSnippetStore({required AppDatabase db, DateTime Function()? clock})
    : _db = db,
      _clock = clock ?? DateTime.now;

  /// Максимальное число сохраняемых шаблонов.
  static const int maxSnippets = 20;

  /// Максимальная длина текста шаблона (символов).
  static const int maxTextLength = 2000;

  /// Максимальная длина заголовка шаблона (символов).
  static const int maxTitleLength = 40;

  final AppDatabase _db;
  final DateTime Function() _clock;

  /// Загружает шаблоны из KV. Битый JSON и повреждённые записи игнорируются.
  Future<List<ClipboardSnippet>> load() async {
    try {
      final raw = await _db.getKv(KvKeys.clipboardSnippets);
      return decode(raw);
    } catch (_) {
      return const <ClipboardSnippet>[];
    }
  }

  /// Безопасно разбирает JSON-список шаблонов.
  ///
  /// Неизвестные/повреждённые элементы пропускаются, дубликаты id и текста
  /// отбрасываются, итоговый список ограничен [maxSnippets] (новые первыми).
  static List<ClipboardSnippet> decode(String? raw) {
    if (raw == null || raw.trim().isEmpty) {
      return const <ClipboardSnippet>[];
    }
    dynamic decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return const <ClipboardSnippet>[];
    }
    if (decoded is! List) {
      return const <ClipboardSnippet>[];
    }
    final result = <ClipboardSnippet>[];
    final seenIds = <String>{};
    final seenTexts = <String>{};
    for (final item in decoded) {
      if (result.length >= maxSnippets) {
        break;
      }
      if (item is! Map) {
        continue;
      }
      final map = Map<String, dynamic>.from(item);
      final id = '${map['id'] ?? ''}'.trim();
      final text = '${map['text'] ?? ''}'.trim();
      if (id.isEmpty ||
          text.isEmpty ||
          text.length > maxTextLength ||
          seenIds.contains(id) ||
          seenTexts.contains(text)) {
        continue;
      }
      final rawCreatedAt = map['createdAt'];
      int? createdAtMs;
      if (rawCreatedAt is num) {
        createdAtMs = rawCreatedAt.toInt();
      } else if (rawCreatedAt is String) {
        createdAtMs = int.tryParse(rawCreatedAt.trim());
      }
      if (createdAtMs == null || createdAtMs <= 0) {
        continue;
      }
      final rawTitle = '${map['title'] ?? ''}'.trim();
      final title = _normalizeTitle(rawTitle.isEmpty ? text : rawTitle);
      result.add(
        ClipboardSnippet(
          id: id,
          title: title,
          text: text,
          createdAt: DateTime.fromMillisecondsSinceEpoch(
            createdAtMs,
            isUtc: true,
          ),
        ),
      );
      seenIds.add(id);
      seenTexts.add(text);
    }
    return result;
  }

  /// Сериализует шаблоны в JSON (не более [maxSnippets] записей).
  static String encode(List<ClipboardSnippet> snippets) {
    return jsonEncode(
      snippets
          .take(maxSnippets)
          .map((snippet) => snippet.toJson())
          .toList(growable: false),
    );
  }

  /// Сохраняет текст как шаблон.
  ///
  /// Возвращает `true`, если добавлен новый шаблон, и `false`, если точно
  /// такой же текст уже сохранён (дубликат не создаётся). Бросает
  /// [ClipboardSnippetException] при пустом или слишком длинном тексте.
  Future<bool> saveText(String text, {String? title}) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      throw const ClipboardSnippetException('Введите текст для шаблона');
    }
    if (trimmed.length > maxTextLength) {
      throw const ClipboardSnippetException(
        'Текст шаблона длиннее 2000 символов',
      );
    }
    final existing = await load();
    if (existing.any((snippet) => snippet.text == trimmed)) {
      return false;
    }
    final now = _clock().toUtc();
    final usedIds = existing.map((snippet) => snippet.id).toSet();
    final id = _newId(now, usedIds);
    final normalizedTitle = _normalizeTitle(
      (title == null || title.trim().isEmpty) ? trimmed : title,
    );
    final updated = <ClipboardSnippet>[
      ClipboardSnippet(
        id: id,
        title: normalizedTitle,
        text: trimmed,
        createdAt: now,
      ),
      ...existing,
    ];
    if (updated.length > maxSnippets) {
      updated.removeRange(maxSnippets, updated.length);
    }
    await _db.setKv(KvKeys.clipboardSnippets, encode(updated));
    return true;
  }

  /// Удаляет шаблон по id. Возвращает `true`, если запись была удалена.
  Future<bool> remove(String id) async {
    final trimmedId = id.trim();
    if (trimmedId.isEmpty) {
      return false;
    }
    final existing = await load();
    final updated = existing
        .where((snippet) => snippet.id != trimmedId)
        .toList(growable: false);
    if (updated.length == existing.length) {
      return false;
    }
    await _db.setKv(KvKeys.clipboardSnippets, encode(updated));
    return true;
  }

  /// Очищает все сохранённые шаблоны.
  Future<void> clear() async {
    try {
      await _db.removeKv(KvKeys.clipboardSnippets);
    } catch (_) {
      // Некритично: повреждённый или отсутствующий ключ не мешает работе.
    }
  }

  String _newId(DateTime now, Set<String> usedIds) {
    final random = Random.secure();
    final base = now.millisecondsSinceEpoch.toRadixString(36);
    for (var attempt = 0; attempt < 8; attempt++) {
      final suffix = random.nextInt(0xFFFFFFFF).toRadixString(36);
      final candidate = '$base-$suffix';
      if (!usedIds.contains(candidate)) {
        return candidate;
      }
    }
    // Практически недостижимый запасной вариант: уникальность по времени.
    return '$base-${usedIds.length}';
  }

  static String _normalizeTitle(String raw) {
    final singleLine = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (singleLine.isEmpty) {
      return '';
    }
    if (singleLine.length <= maxTitleLength) {
      return singleLine;
    }
    return '${singleLine.substring(0, maxTitleLength - 1).trimRight()}…';
  }
}
