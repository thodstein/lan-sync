/// Rules Engine 2.0: автоматизация синхронизации по расписанию, сети,
/// устройству и фильтрам файлов.
///
/// Правила хранятся в KeyValueStore (`automation_rules`) в виде JSON-массива
/// и применяются:
///  * перед автосинхронизацией — правила `schedule` / `network` могут
///    отложить запуск (тихие часы, ограниченная сеть, только доверенные сети);
///  * при получении манифеста — правила `filter` / `device` исключают файлы
///    (по категории, glob-маске имени/пути и размеру);
///  * в настройках — готовые шаблоны и собственные правила пользователя.
library;

import 'dart:convert';

import '../../core/database/app_database.dart';

/// Тип правила автоматизации.
enum AutomationRuleType { schedule, network, device, filter }

/// Действие правила.
enum AutomationRuleAction {
  /// Запретить автосинхронизацию (отложить) / пропустить файл или пира.
  pause,

  /// Явно разрешить (перекрывает более ранние запреты), либо пометить файл
  /// как «только уведомление» (без передачи).
  allow,

  /// Пропустить файл/устройство.
  skip,
}

extension AutomationRuleTypeX on AutomationRuleType {
  String get label {
    switch (this) {
      case AutomationRuleType.schedule:
        return 'Расписание';
      case AutomationRuleType.network:
        return 'Сеть';
      case AutomationRuleType.device:
        return 'Устройство';
      case AutomationRuleType.filter:
        return 'Фильтр файлов';
    }
  }
}

extension AutomationRuleActionX on AutomationRuleAction {
  String get label {
    switch (this) {
      case AutomationRuleAction.pause:
        return 'Отложить / запретить';
      case AutomationRuleAction.allow:
        return 'Разрешить';
      case AutomationRuleAction.skip:
        return 'Пропускать';
    }
  }
}

/// Одно правило автоматизации.
class AutomationRule {
  const AutomationRule({
    required this.id,
    required this.name,
    required this.type,
    required this.action,
    this.enabled = true,
    this.daysMask = 127,
    this.startMinute = -1,
    this.endMinute = -1,
    this.ssidPattern = '',
    this.requireTrusted = false,
    this.devicePattern = '',
    this.platform = '',
    this.category = '',
    this.pattern = '',
    this.minSizeMb = 0,
    this.maxSizeMb = 0,
  });

  final String id;
  final String name;
  final AutomationRuleType type;
  final AutomationRuleAction action;
  final bool enabled;

  /// Битовая маска дней недели (бит 0 — понедельник, бит 6 — воскресенье).
  final int daysMask;

  /// Окно времени в минутах от полуночи; -1 — без ограничения.
  final int startMinute;
  final int endMinute;

  /// Сеть: glob-маска SSID (пусто — любая) и/или требование доверенной сети.
  final String ssidPattern;
  final bool requireTrusted;

  /// Устройство: glob-маска имени устройства и/или платформа (android/windows).
  final String devicePattern;
  final String platform;

  /// Фильтр: категория (пусто — любая), glob-маска имени/относительного пути,
  /// диапазон размера в мегабайтах (0 — без ограничения).
  final String category;
  final String pattern;
  final int minSizeMb;
  final int maxSizeMb;

  bool get isSchedule => type == AutomationRuleType.schedule;
  bool get isNetwork => type == AutomationRuleType.network;
  bool get isDevice => type == AutomationRuleType.device;
  bool get isFilter => type == AutomationRuleType.filter;

  AutomationRule copyWith({
    String? id,
    String? name,
    bool? enabled,
    int? daysMask,
    int? startMinute,
    int? endMinute,
    String? ssidPattern,
    bool? requireTrusted,
    String? devicePattern,
    String? platform,
    String? category,
    String? pattern,
    int? minSizeMb,
    int? maxSizeMb,
  }) {
    return AutomationRule(
      id: id ?? this.id,
      name: name ?? this.name,
      type: type,
      action: action,
      enabled: enabled ?? this.enabled,
      daysMask: daysMask ?? this.daysMask,
      startMinute: startMinute ?? this.startMinute,
      endMinute: endMinute ?? this.endMinute,
      ssidPattern: ssidPattern ?? this.ssidPattern,
      requireTrusted: requireTrusted ?? this.requireTrusted,
      devicePattern: devicePattern ?? this.devicePattern,
      platform: platform ?? this.platform,
      category: category ?? this.category,
      pattern: pattern ?? this.pattern,
      minSizeMb: minSizeMb ?? this.minSizeMb,
      maxSizeMb: maxSizeMb ?? this.maxSizeMb,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'name': name,
      'type': type.name,
      'action': action.name,
      'enabled': enabled,
      'daysMask': daysMask,
      'startMinute': startMinute,
      'endMinute': endMinute,
      'ssidPattern': ssidPattern,
      'requireTrusted': requireTrusted,
      'devicePattern': devicePattern,
      'platform': platform,
      'category': category,
      'pattern': pattern,
      'minSizeMb': minSizeMb,
      'maxSizeMb': maxSizeMb,
    };
  }

  factory AutomationRule.fromJson(Map<String, dynamic> json) {
    AutomationRuleType type = AutomationRuleType.schedule;
    for (final candidate in AutomationRuleType.values) {
      if (candidate.name == '${json['type']}') {
        type = candidate;
      }
    }
    AutomationRuleAction action = AutomationRuleAction.pause;
    for (final candidate in AutomationRuleAction.values) {
      if (candidate.name == '${json['action']}') {
        action = candidate;
      }
    }
    return AutomationRule(
      id: '${json['id'] ?? ''}',
      name: '${json['name'] ?? 'Правило'}',
      type: type,
      action: action,
      enabled: json['enabled'] != false,
      daysMask: (json['daysMask'] as num?)?.toInt() ?? 127,
      startMinute: (json['startMinute'] as num?)?.toInt() ?? -1,
      endMinute: (json['endMinute'] as num?)?.toInt() ?? -1,
      ssidPattern: '${json['ssidPattern'] ?? ''}',
      requireTrusted: json['requireTrusted'] == true,
      devicePattern: '${json['devicePattern'] ?? ''}',
      platform: '${json['platform'] ?? ''}',
      category: '${json['category'] ?? ''}',
      pattern: '${json['pattern'] ?? ''}',
      minSizeMb: (json['minSizeMb'] as num?)?.toInt() ?? 0,
      maxSizeMb: (json['maxSizeMb'] as num?)?.toInt() ?? 0,
    );
  }

  /// Краткое человекочитаемое описание условия.
  String get conditionLabel {
    switch (type) {
      case AutomationRuleType.schedule:
        final days = <String>[];
        const names = <String>['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Вс'];
        for (var i = 0; i < 7; i++) {
          if ((daysMask & (1 << i)) != 0) {
            days.add(names[i]);
          }
        }
        final dayText = days.length == 7 ? 'ежедневно' : days.join(', ');
        if (startMinute < 0 || endMinute < 0) {
          return dayText;
        }
        return '$dayText · ${formatMinuteOfDay(startMinute)}–${formatMinuteOfDay(endMinute)}';
      case AutomationRuleType.network:
        final parts = <String>[];
        if (requireTrusted) {
          parts.add('только доверенные сети');
        }
        if (ssidPattern.trim().isNotEmpty) {
          parts.add('SSID: ${ssidPattern.trim()}');
        }
        return parts.isEmpty ? 'любая сеть' : parts.join(' · ');
      case AutomationRuleType.device:
        final parts = <String>[];
        if (devicePattern.trim().isNotEmpty) {
          parts.add('устройство: ${devicePattern.trim()}');
        }
        if (platform.trim().isNotEmpty) {
          parts.add('платформа: ${platform.trim()}');
        }
        return parts.isEmpty ? 'любое устройство' : parts.join(' · ');
      case AutomationRuleType.filter:
        final parts = <String>[];
        if (category.trim().isNotEmpty) {
          parts.add('категория: ${category.trim()}');
        }
        if (pattern.trim().isNotEmpty) {
          parts.add('маска: ${pattern.trim()}');
        }
        if (minSizeMb > 0) {
          parts.add('от $minSizeMb МБ');
        }
        if (maxSizeMb > 0) {
          parts.add('до $maxSizeMb МБ');
        }
        return parts.isEmpty ? 'все файлы' : parts.join(' · ');
    }
  }
}

String formatMinuteOfDay(int minute) {
  final normalized = ((minute % 1440) + 1440) % 1440;
  final hours = (normalized ~/ 60).toString().padLeft(2, '0');
  final minutes = (normalized % 60).toString().padLeft(2, '0');
  return '$hours:$minutes';
}

/// Контекст для проверки правил автосинхронизации.
class SyncRuleContext {
  const SyncRuleContext({
    required this.weekday,
    required this.minuteOfDay,
    this.ssid = '',
    this.trustedNetwork = false,
    this.charging = false,
    this.batteryLevel = 100,
  });

  final int weekday;
  final int minuteOfDay;
  final String ssid;
  final bool trustedNetwork;
  final bool charging;
  final int batteryLevel;
}

/// Контекст проверки файла/устройства при приёме манифеста.
class FileRuleContext {
  const FileRuleContext({
    required this.peerName,
    required this.peerPlatform,
    this.category = '',
    this.relativePath = '',
    this.sizeBytes = 0,
  });

  final String peerName;
  final String peerPlatform;
  final String category;
  final String relativePath;
  final int sizeBytes;
}

/// Решение по автосинхронизации.
class AutoSyncRuleDecision {
  const AutoSyncRuleDecision({
    required this.allowed,
    this.reason,
    this.matchedRuleId,
  });

  final bool allowed;
  final String? reason;
  final String? matchedRuleId;
}

/// Поиск совпадения glob-маски (`*` — любые символы, `?` — один символ).
/// Регистр не учитывается.
bool ruleGlobMatch(String pattern, String value) {
  final trimmed = pattern.trim().toLowerCase();
  if (trimmed.isEmpty) {
    return true;
  }
  final input = value.toLowerCase();
  final regex = StringBuffer('^');
  for (var i = 0; i < trimmed.length; i++) {
    final char = trimmed[i];
    if (char == '*') {
      regex.write('.*');
    } else if (char == '?') {
      regex.write('.');
    } else {
      regex.write(RegExp.escape(char));
    }
  }
  regex.write(r'$');
  return RegExp(regex.toString()).hasMatch(input);
}

bool _timeInWindow(int minuteOfDay, int start, int end) {
  if (start < 0 || end < 0 || start == end) {
    return true;
  }
  final m = ((minuteOfDay % 1440) + 1440) % 1440;
  if (start < end) {
    return m >= start && m < end;
  }
  // Окно через полночь (например, 23:00–07:00).
  return m >= start || m < end;
}

/// Движок правил: хранение, сериализация и применение.
class RulesEngine {
  RulesEngine({required AppDatabase db, DateTime Function()? clock})
    : _db = db,
      _clock = clock ?? DateTime.now;

  final AppDatabase _db;
  final DateTime Function() _clock;

  /// Загружает правила из KeyValueStore.
  Future<List<AutomationRule>> loadRules() async {
    final raw = await _db.getKv(KvKeys.automationRules);
    if (raw == null || raw.trim().isEmpty) {
      return const <AutomationRule>[];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        return const <AutomationRule>[];
      }
      final rules = <AutomationRule>[];
      for (final item in decoded) {
        if (item is Map) {
          final rule = AutomationRule.fromJson(Map<String, dynamic>.from(item));
          if (rule.id.isNotEmpty) {
            rules.add(rule);
          }
        }
      }
      return rules;
    } catch (_) {
      return const <AutomationRule>[];
    }
  }

  /// Сохраняет полный список правил.
  Future<void> saveRules(List<AutomationRule> rules) async {
    await _db.setKv(
      KvKeys.automationRules,
      jsonEncode(rules.map((rule) => rule.toJson()).toList(growable: false)),
    );
  }

  Future<List<AutomationRule>> addRule(AutomationRule rule) async {
    final rules = List<AutomationRule>.of(await loadRules());
    final existing = rules.indexWhere((candidate) => candidate.id == rule.id);
    if (existing >= 0) {
      rules[existing] = rule;
    } else {
      rules.add(rule);
    }
    await saveRules(rules);
    return rules;
  }

  Future<List<AutomationRule>> removeRule(String id) async {
    final rules = List<AutomationRule>.of(await loadRules())
      ..removeWhere((rule) => rule.id == id);
    await saveRules(rules);
    return rules;
  }

  Future<List<AutomationRule>> setRuleEnabled(String id, bool enabled) async {
    final rules = List<AutomationRule>.of(await loadRules());
    final index = rules.indexWhere((rule) => rule.id == id);
    if (index >= 0) {
      rules[index] = rules[index].copyWith(enabled: enabled);
      await saveRules(rules);
    }
    return rules;
  }

  String newRuleId(AutomationRuleType type) =>
      'rule-${type.name}-${_clock().microsecondsSinceEpoch}';

  /// Готовые шаблоны правил (добавляются кнопкой в настройках).
  List<AutomationRule> templates() {
    return <AutomationRule>[
      AutomationRule(
        id: 'tpl-night',
        name: 'Тихая ночь без автосинхронизации',
        type: AutomationRuleType.schedule,
        action: AutomationRuleAction.pause,
        startMinute: 23 * 60,
        endMinute: 7 * 60,
        daysMask: 127,
      ),
      AutomationRule(
        id: 'tpl-workdays',
        name: 'Без автосинхронизации по выходным',
        type: AutomationRuleType.schedule,
        action: AutomationRuleAction.pause,
        daysMask: 0x60,
      ),
      AutomationRule(
        id: 'tpl-trusted-only',
        name: 'Только доверенные Wi-Fi сети',
        type: AutomationRuleType.network,
        action: AutomationRuleAction.pause,
        requireTrusted: true,
      ),
      AutomationRule(
        id: 'tpl-skip-videos',
        name: 'Пропускать видео больше 500 МБ',
        type: AutomationRuleType.filter,
        action: AutomationRuleAction.skip,
        category: 'videos',
        minSizeMb: 500,
      ),
      AutomationRule(
        id: 'tpl-skip-temp',
        name: 'Пропускать временные файлы',
        type: AutomationRuleType.filter,
        action: AutomationRuleAction.skip,
        pattern: '*.tmp',
      ),
      AutomationRule(
        id: 'tpl-skip-installers',
        name: 'Пропускать установщики (.exe/.msi/.apk)',
        type: AutomationRuleType.filter,
        action: AutomationRuleAction.skip,
        pattern: '*.exe, *.msi, *.apk',
      ),
    ];
  }

  /// Применяет правила расписания/сети к запуску автосинхронизации.
  AutoSyncRuleDecision evaluateAutoSyncRules(
    List<AutomationRule> rules,
    SyncRuleContext ctx,
  ) {
    return _evaluateAutoSync(rules, ctx);
  }

  /// Асинхронная версия: загружает правила из БД и оценивает запуск.
  Future<AutoSyncRuleDecision> evaluateAutoSyncFromDb(
    SyncRuleContext ctx, {
    List<AutomationRule>? rules,
  }) async {
    final loaded = rules ?? await loadRules();
    return _evaluateAutoSync(loaded, ctx);
  }

  AutoSyncRuleDecision _evaluateAutoSync(
    List<AutomationRule> rules,
    SyncRuleContext ctx,
  ) {
    String? blockedReason;
    String? blockedRuleId;
    String? allowedRuleId;
    String? allowedReason;
    for (final rule in rules) {
      if (!rule.enabled) {
        continue;
      }
      final matches = switch (rule.type) {
        AutomationRuleType.schedule => _matchesSchedule(rule, ctx),
        AutomationRuleType.network => _matchesNetwork(rule, ctx),
        AutomationRuleType.filter => false,
        AutomationRuleType.device => false,
      };
      if (!matches) {
        continue;
      }
      if (rule.action == AutomationRuleAction.allow) {
        // Разрешающее правило — исключение; результат не зависит от порядка
        // правил в списке (allow перекрывает любые pause).
        allowedRuleId ??= rule.id;
        allowedReason ??= 'Разрешено правилом «${rule.name}»';
      } else if (rule.action == AutomationRuleAction.pause &&
          blockedReason == null) {
        blockedReason =
            'Автосинхронизация отложена правилом «${rule.name}» (${rule.conditionLabel})';
        blockedRuleId = rule.id;
      }
    }
    if (allowedRuleId != null) {
      return AutoSyncRuleDecision(
        allowed: true,
        reason: allowedReason,
        matchedRuleId: allowedRuleId,
      );
    }
    if (blockedReason != null) {
      return AutoSyncRuleDecision(
        allowed: false,
        reason: blockedReason,
        matchedRuleId: blockedRuleId,
      );
    }
    return const AutoSyncRuleDecision(allowed: true);
  }

  bool _matchesSchedule(AutomationRule rule, SyncRuleContext ctx) {
    final weekday = ctx.weekday.clamp(1, 7);
    if ((rule.daysMask & (1 << (weekday - 1))) == 0) {
      return false;
    }
    return _timeInWindow(ctx.minuteOfDay, rule.startMinute, rule.endMinute);
  }

  bool _matchesNetwork(AutomationRule rule, SyncRuleContext ctx) {
    final pattern = rule.ssidPattern.trim();
    if (rule.action == AutomationRuleAction.allow) {
      // Разрешающее правило срабатывает, когда сеть удовлетворяет условиям
      // (например, «Офис» при SSID Office*).
      if (rule.requireTrusted && !ctx.trustedNetwork) {
        return false;
      }
      if (pattern.isNotEmpty && !ruleGlobMatch(pattern, ctx.ssid)) {
        return false;
      }
      return rule.requireTrusted || pattern.isNotEmpty;
    }
    // Запрещающее правило описывает требования к сети и срабатывает при их
    // нарушении: «только доверенные сети» → блокировка в недоверенной сети;
    // маска SSID → блокировка вне разрешённых сетей.
    var hasRequirement = false;
    var violated = false;
    if (rule.requireTrusted) {
      hasRequirement = true;
      if (!ctx.trustedNetwork) {
        violated = true;
      }
    }
    if (pattern.isNotEmpty) {
      hasRequirement = true;
      if (!ruleGlobMatch(pattern, ctx.ssid)) {
        violated = true;
      }
    }
    return hasRequirement && violated;
  }

  /// Проверяет, разрешено ли синхронизировать конкретное устройство
  /// правилами типа `device` (действие skip/pause запрещает).
  bool allowsPeer(List<AutomationRule> rules, FileRuleContext ctx) {
    for (final rule in rules) {
      if (!rule.enabled || !rule.isDevice) {
        continue;
      }
      if (rule.platform.trim().isNotEmpty &&
          rule.platform.trim().toLowerCase() !=
              ctx.peerPlatform.toLowerCase()) {
        continue;
      }
      if (rule.devicePattern.trim().isNotEmpty &&
          !ruleGlobMatch(rule.devicePattern, ctx.peerName)) {
        continue;
      }
      if (rule.action == AutomationRuleAction.skip ||
          rule.action == AutomationRuleAction.pause) {
        return false;
      }
      if (rule.action == AutomationRuleAction.allow) {
        return true;
      }
    }
    return true;
  }

  /// Применяет правила-фильтры к записи манифеста. Возвращает true, если
  /// файл нужно пропустить.
  bool shouldSkipFile(List<AutomationRule> rules, FileRuleContext ctx) {
    var skip = false;
    for (final rule in rules) {
      if (!rule.enabled || !rule.isFilter) {
        continue;
      }
      if (!_matchesFile(rule, ctx)) {
        continue;
      }
      if (rule.action == AutomationRuleAction.skip ||
          rule.action == AutomationRuleAction.pause) {
        skip = true;
      } else if (rule.action == AutomationRuleAction.allow) {
        skip = false;
      }
    }
    return skip;
  }

  bool _matchesFile(AutomationRule rule, FileRuleContext ctx) {
    if (rule.category.trim().isNotEmpty &&
        rule.category.trim().toLowerCase() != ctx.category.toLowerCase()) {
      return false;
    }
    if (rule.pattern.trim().isNotEmpty) {
      final normalizedPath = ctx.relativePath.replaceAll('\\', '/');
      final fileName = normalizedPath.contains('/')
          ? normalizedPath.substring(normalizedPath.lastIndexOf('/') + 1)
          : normalizedPath;
      // Несколько масок через запятую: маска без `/` проверяется по имени
      // файла, с `/` — по всему относительному пути.
      final patterns = rule.pattern
          .split(',')
          .map((item) => item.trim())
          .where((item) => item.isNotEmpty)
          .toList(growable: false);
      var matchedAny = false;
      for (final pattern in patterns) {
        final target = pattern.contains('/') ? normalizedPath : fileName;
        if (ruleGlobMatch(pattern, target)) {
          matchedAny = true;
          break;
        }
      }
      if (!matchedAny) {
        return false;
      }
    }
    final sizeMb = ctx.sizeBytes / (1024 * 1024);
    if (rule.minSizeMb > 0 && sizeMb < rule.minSizeMb) {
      return false;
    }
    if (rule.maxSizeMb > 0 && sizeMb > rule.maxSizeMb) {
      return false;
    }
    // Правило без условий не должно пропускать всё подряд.
    return rule.category.trim().isNotEmpty ||
        rule.pattern.trim().isNotEmpty ||
        rule.minSizeMb > 0 ||
        rule.maxSizeMb > 0;
  }
}
