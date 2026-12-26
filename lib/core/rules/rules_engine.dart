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
import 'dart:io' show InternetAddress, Platform;

import 'package:path/path.dart' as p;

import '../../core/database/app_database.dart';

/// KV-ключ списка разрешённых origin для действия `webhook` (JSON-массив
/// строк вида `https://host`). Не является переносимым параметром и не входит
/// в `SettingsBackupService.portableKvKeys`.
const String automationWebhookAllowlistKey = 'automation_webhook_allowlist_v1';

/// Максимальная длина URL webhook (символов).
const int maxWebhookUrlLength = 2048;

/// Нормализует HTTP-метод webhook: `PUT` или `POST` (по умолчанию).
String normalizeWebhookMethod(String? raw) {
  final normalized = (raw ?? '').trim().toUpperCase();
  return normalized == 'PUT' ? 'PUT' : 'POST';
}

/// Возвращает текст ошибки для метода webhook или `null`, если метод корректен.
String? validateWebhookMethod(String? raw) {
  final normalized = (raw ?? '').trim().toUpperCase();
  if (normalized.isEmpty || normalized == 'POST' || normalized == 'PUT') {
    return null;
  }
  return 'Метод webhook должен быть POST или PUT';
}

/// Тип правила автоматизации.
enum AutomationRuleType {
  schedule,
  network,
  device,
  filter,

  /// Rules Engine 3.0: событийные триггеры (обрабатываются
  /// [RuleAutomationService], а не автосинхронизацией).
  deviceConnected,
  networkChanged,
  syncCompleted,
  cron,
  chatEvent,
}

/// Действие правила.
enum AutomationRuleAction {
  /// Запретить автосинхронизацию (отложить) / пропустить файл или пира.
  pause,

  /// Явно разрешить (перекрывает более ранние запреты), либо пометить файл
  /// как «только уведомление» (без передачи).
  allow,

  /// Пропустить файл/устройство.
  skip,

  /// Rules Engine 3.0: показать системное уведомление.
  notify,

  /// Найти/подсветить устройство (ring).
  findDevice,

  /// Запустить синхронизацию со всеми устройствами.
  syncNow,

  /// Отправить сообщение в LAN-чат.
  sendChat,

  /// Отправить текст в LAN-буфер обмена.
  sendClipboard,

  /// Очистить завершённые передачи и временные файлы.
  cleanup,

  /// Запустить внешний скрипт (только Windows, после явного разрешения).
  runScript,

  /// Rules Engine 3.0: отправить HTTPS-запрос (webhook) на домен из
  /// разрешённого списка. Секреты и заголовки в правиле не хранятся.
  webhook,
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
      case AutomationRuleType.deviceConnected:
        return 'Подключение устройства';
      case AutomationRuleType.networkChanged:
        return 'Смена сети';
      case AutomationRuleType.syncCompleted:
        return 'Завершение синхронизации';
      case AutomationRuleType.cron:
        return 'Cron-расписание';
      case AutomationRuleType.chatEvent:
        return 'Событие LAN-чата';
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
      case AutomationRuleAction.notify:
        return 'Уведомление';
      case AutomationRuleAction.findDevice:
        return 'Найти устройство';
      case AutomationRuleAction.syncNow:
        return 'Синхронизировать сейчас';
      case AutomationRuleAction.sendChat:
        return 'Отправить в чат';
      case AutomationRuleAction.sendClipboard:
        return 'Отправить в буфер обмена';
      case AutomationRuleAction.cleanup:
        return 'Очистить временные файлы';
      case AutomationRuleAction.runScript:
        return 'Запустить скрипт';
      case AutomationRuleAction.webhook:
        return 'HTTP-запрос (webhook)';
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
    this.cronExpression = '',
    this.message = '',
    this.scriptPath = '',
    this.scriptArgs = '',
    this.cooldownSeconds = 0,
    this.chatEventKind = '',
    this.webhookUrl = '',
    this.webhookMethod = 'POST',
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

  /// Устройство: glob-маска имени устройства/ID и/или платформа (android/windows).
  final String devicePattern;
  final String platform;

  /// Фильтр: категория (пусто — любая), glob-маска имени/относительного пути,
  /// диапазон размера в мегабайтах (0 — без ограничения).
  final String category;
  final String pattern;
  final int minSizeMb;
  final int maxSizeMb;

  /// Rules Engine 3.0: cron-выражение из 5 полей для триггера `cron`.
  final String cronExpression;

  /// Текст уведомления / сообщения в чат / буфера обмена (пусто — дефолт).
  final String message;

  /// Скрипт для действия `runScript`: путь и строка аргументов (без оболочки).
  final String scriptPath;
  final String scriptArgs;

  /// Минимальная пауза между срабатываниями правила, секунды (0 — без паузы).
  final int cooldownSeconds;

  /// Тип события чата для триггера `chatEvent`:
  /// '' — любое, 'text', 'attachment', 'voice', 'group'.
  final String chatEventKind;

  /// URL webhook для действия `webhook` (только HTTPS, origin из allowlist;
  /// query/fragment/userinfo запрещены, поэтому токены в правиле не хранятся).
  final String webhookUrl;

  /// HTTP-метод webhook: `POST` (по умолчанию) или `PUT`.
  final String webhookMethod;

  bool get isSchedule => type == AutomationRuleType.schedule;
  bool get isNetwork => type == AutomationRuleType.network;
  bool get isDevice => type == AutomationRuleType.device;
  bool get isFilter => type == AutomationRuleType.filter;

  /// Событийный триггер Rules Engine 3.0 (не участвует в автосинхронизации).
  bool get isEventTrigger =>
      type == AutomationRuleType.deviceConnected ||
      type == AutomationRuleType.networkChanged ||
      type == AutomationRuleType.syncCompleted ||
      type == AutomationRuleType.cron ||
      type == AutomationRuleType.chatEvent;

  AutomationRule copyWith({
    String? id,
    String? name,
    AutomationRuleType? type,
    AutomationRuleAction? action,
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
    String? cronExpression,
    String? message,
    String? scriptPath,
    String? scriptArgs,
    int? cooldownSeconds,
    String? chatEventKind,
    String? webhookUrl,
    String? webhookMethod,
  }) {
    return AutomationRule(
      id: id ?? this.id,
      name: name ?? this.name,
      type: type ?? this.type,
      action: action ?? this.action,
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
      cronExpression: cronExpression ?? this.cronExpression,
      message: message ?? this.message,
      scriptPath: scriptPath ?? this.scriptPath,
      scriptArgs: scriptArgs ?? this.scriptArgs,
      cooldownSeconds: cooldownSeconds ?? this.cooldownSeconds,
      chatEventKind: chatEventKind ?? this.chatEventKind,
      webhookUrl: webhookUrl ?? this.webhookUrl,
      webhookMethod: webhookMethod ?? this.webhookMethod,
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
      'cronExpression': cronExpression,
      'message': message,
      'scriptPath': scriptPath,
      'scriptArgs': scriptArgs,
      'cooldownSeconds': cooldownSeconds,
      'chatEventKind': chatEventKind,
      'webhookUrl': webhookUrl,
      'webhookMethod': webhookMethod,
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
      cronExpression: '${json['cronExpression'] ?? ''}',
      message: '${json['message'] ?? ''}',
      scriptPath: '${json['scriptPath'] ?? ''}',
      scriptArgs: '${json['scriptArgs'] ?? ''}',
      cooldownSeconds: (json['cooldownSeconds'] as num?)?.toInt() ?? 0,
      chatEventKind: '${json['chatEventKind'] ?? ''}',
      webhookUrl: '${json['webhookUrl'] ?? ''}',
      webhookMethod: normalizeWebhookMethod(json['webhookMethod']?.toString()),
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
      case AutomationRuleType.deviceConnected:
        final parts = <String>[];
        if (devicePattern.trim().isNotEmpty) {
          parts.add('устройство: ${devicePattern.trim()}');
        }
        if (platform.trim().isNotEmpty) {
          parts.add('платформа: ${platform.trim()}');
        }
        return parts.isEmpty ? 'любое устройство' : parts.join(' · ');
      case AutomationRuleType.networkChanged:
        final pattern = ssidPattern.trim();
        return pattern.isEmpty ? 'любая сеть' : 'SSID: $pattern';
      case AutomationRuleType.syncCompleted:
        return 'после завершения синхронизации';
      case AutomationRuleType.cron:
        final expression = cronExpression.trim();
        return expression.isEmpty ? 'cron не задан' : 'cron: $expression';
      case AutomationRuleType.chatEvent:
        final parts = <String>[];
        final kind = chatEventKind.trim().toLowerCase();
        final kindLabel = switch (kind) {
          '' => 'любое сообщение',
          'text' => 'текстовые сообщения',
          'attachment' => 'вложения',
          'voice' => 'голосовые сообщения',
          'group' => 'групповые сообщения',
          _ => 'тип «$kind»',
        };
        parts.add(kindLabel);
        if (devicePattern.trim().isNotEmpty) {
          parts.add('от: ${devicePattern.trim()}');
        }
        if (platform.trim().isNotEmpty) {
          parts.add('платформа: ${platform.trim()}');
        }
        return parts.join(' · ');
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

final RegExp _webhookHostLabel = RegExp(
  r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$',
);
final RegExp _webhookForbiddenChars = RegExp(r'[\s\x00-\x1F\x7F]');
final RegExp _webhookTldLetter = RegExp(r'[a-z]');

bool _isAsciiText(String value) {
  for (final code in value.codeUnits) {
    if (code > 127) {
      return false;
    }
  }
  return true;
}

String _rawWebhookAuthority(String raw) {
  final schemeIndex = raw.indexOf('://');
  if (schemeIndex < 0) {
    return '';
  }
  final rest = raw.substring(schemeIndex + 3);
  var end = rest.length;
  for (final separator in const <String>['/', '?', '#']) {
    final index = rest.indexOf(separator);
    if (index >= 0 && index < end) {
      end = index;
    }
  }
  return rest.substring(0, end);
}

String? _webhookHostError(String host) {
  if (host.isEmpty) {
    return 'URL webhook содержит недопустимый домен';
  }
  if (host.contains(':') || host.contains('[') || host.contains(']')) {
    return 'URL webhook не может использовать IP-адрес';
  }
  if (InternetAddress.tryParse(host) != null) {
    return 'URL webhook не может использовать IP-адрес';
  }
  if (!_isAsciiText(host) || host.contains('%') || host.contains('*')) {
    return 'URL webhook содержит недопустимый домен';
  }
  final lower = host.toLowerCase();
  if (lower == 'localhost' ||
      lower.endsWith('.localhost') ||
      lower == 'local' ||
      lower.endsWith('.local')) {
    return 'URL webhook не может указывать на localhost или локальный домен';
  }
  if (lower.endsWith('.') || lower.length > 253) {
    return 'URL webhook содержит недопустимый домен';
  }
  final labels = lower.split('.');
  if (labels.length < 2) {
    return 'URL webhook содержит недопустимый домен';
  }
  for (final label in labels) {
    if (!_webhookHostLabel.hasMatch(label)) {
      return 'URL webhook содержит недопустимый домен';
    }
  }
  final tld = labels.last;
  if (tld.length < 2 || !_webhookTldLetter.hasMatch(tld)) {
    return 'URL webhook содержит недопустимый домен';
  }
  return null;
}

/// Результат проверки URL webhook и его origin по allowlist.
class WebhookUrlValidation {
  const WebhookUrlValidation._({
    required this.valid,
    this.normalizedUrl,
    this.origin,
    this.host,
    this.error,
  });

  const WebhookUrlValidation.valid({
    required String normalizedUrl,
    required String origin,
    required String host,
  }) : this._(
         valid: true,
         normalizedUrl: normalizedUrl,
         origin: origin,
         host: host,
       );

  const WebhookUrlValidation.invalid(String error)
    : this._(valid: false, error: error);

  final bool valid;

  /// Нормализованный URL для отправки (host в нижнем регистре, без порта 443,
  /// с путём `/` по умолчанию).
  final String? normalizedUrl;

  /// Нормализованный origin (`https://host`).
  final String? origin;

  /// Нормализованный host без пути/порта.
  final String? host;

  /// Текст ошибки на русском (без URL query/fragment).
  final String? error;
}

/// Чистая проверка URL webhook.
///
/// Требования: HTTPS, длина ≤ [maxWebhookUrlLength], без userinfo, query,
/// fragment и обратного слэша; порт только 443 (нормализуется к отсутствию);
/// домен только ASCII (без IP-литералов, localhost и `.local`); origin должен
/// точно входить в [allowlist] (элементы нормализуются через
/// [RulesEngine.normalizeWebhookOrigin]).
WebhookUrlValidation validateWebhookUrl(
  String raw, {
  required List<String> allowlist,
}) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    return const WebhookUrlValidation.invalid('Укажите URL webhook');
  }
  if (raw.length > maxWebhookUrlLength ||
      trimmed.length > maxWebhookUrlLength) {
    return const WebhookUrlValidation.invalid(
      'URL webhook слишком длинный (максимум 2048 символов)',
    );
  }
  if (_webhookForbiddenChars.hasMatch(trimmed) || trimmed.contains('\\')) {
    return const WebhookUrlValidation.invalid(
      'URL webhook содержит недопустимые символы',
    );
  }
  final Uri? uri;
  try {
    uri = Uri.tryParse(trimmed);
  } catch (_) {
    return const WebhookUrlValidation.invalid('Некорректный URL webhook');
  }
  if (uri == null) {
    return const WebhookUrlValidation.invalid('Некорректный URL webhook');
  }
  if (uri.scheme != 'https') {
    return const WebhookUrlValidation.invalid(
      'URL webhook должен начинаться с https://',
    );
  }
  if (uri.userInfo.isNotEmpty || _rawWebhookAuthority(trimmed).contains('@')) {
    return const WebhookUrlValidation.invalid(
      'URL webhook не должен содержать имя пользователя или пароль',
    );
  }
  if (uri.hasQuery) {
    return const WebhookUrlValidation.invalid(
      'URL webhook не должен содержать query-параметры',
    );
  }
  if (uri.hasFragment) {
    return const WebhookUrlValidation.invalid(
      'URL webhook не должен содержать fragment (#...)',
    );
  }
  if (uri.hasPort && uri.port != 443) {
    return const WebhookUrlValidation.invalid(
      'URL webhook должен использовать стандартный порт 443',
    );
  }
  final host = uri.host.toLowerCase();
  final hostError = _webhookHostError(host);
  if (hostError != null) {
    return WebhookUrlValidation.invalid(hostError);
  }
  final origin = 'https://$host';
  final normalizedPath = uri.path.isEmpty ? '/' : uri.path;
  final normalizedUrl = '$origin$normalizedPath';

  final normalizedAllowlist = <String>{};
  for (final item in allowlist) {
    final normalized = RulesEngine.normalizeWebhookOrigin(item);
    if (normalized != null) {
      normalizedAllowlist.add(normalized);
    }
  }
  if (!normalizedAllowlist.contains(origin)) {
    return const WebhookUrlValidation.invalid(
      'URL webhook не входит в список разрешённых адресов',
    );
  }
  return WebhookUrlValidation.valid(
    normalizedUrl: normalizedUrl,
    origin: origin,
    host: host,
  );
}

String formatMinuteOfDay(int minute) {
  final normalized = ((minute % 1440) + 1440) % 1440;
  final hours = (normalized ~/ 60).toString().padLeft(2, '0');
  final minutes = (normalized % 60).toString().padLeft(2, '0');
  return '$hours:$minutes';
}

/// Cron-выражение из 5 полей: минута, час, день месяца, месяц, день недели.
///
/// Поддерживаются: `*`, списки `,`, диапазоны `a-b`, шаги `*/n`, `a-b/n`,
/// `a/n` (от `a` до максимума поля с шагом `n`). День недели: 0 и 7 —
/// воскресенье, 1 — понедельник. Имена месяцев/дней не поддерживаются.
///
/// Семантика дня месяца и дня недели (как в классическом cron): если оба
/// поля ограничены (не покрывают все допустимые значения), день совпадает
/// при выполнении ЛЮБОГО из условий (ИЛИ); если одно из полей не ограничено
/// (`*`), проверяется только второе; если оба `*` — подходит любой день.
class CronExpression {
  CronExpression._({
    required this.expression,
    required Set<int> minutes,
    required Set<int> hours,
    required Set<int> daysOfMonth,
    required Set<int> months,
    required Set<int> daysOfWeek,
    required bool domRestricted,
    required bool dowRestricted,
  }) : minutes = Set<int>.unmodifiable(minutes),
       hours = Set<int>.unmodifiable(hours),
       daysOfMonth = Set<int>.unmodifiable(daysOfMonth),
       months = Set<int>.unmodifiable(months),
       daysOfWeek = Set<int>.unmodifiable(daysOfWeek),
       _domRestricted = domRestricted,
       _dowRestricted = dowRestricted;

  /// Нормализованное (обрезанное по краям) исходное выражение.
  final String expression;
  final Set<int> minutes;
  final Set<int> hours;
  final Set<int> daysOfMonth;
  final Set<int> months;
  final Set<int> daysOfWeek;
  final bool _domRestricted;
  final bool _dowRestricted;

  static final RegExp _whitespace = RegExp(r'\s+');

  /// Разбирает выражение; при невалидном выражении бросает [FormatException].
  factory CronExpression.parse(String expression) {
    final trimmed = expression.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('Cron-выражение пустое');
    }
    final fields = trimmed.split(_whitespace);
    if (fields.length != 5) {
      throw FormatException(
        'Ожидается 5 полей cron (минута час день месяц день недели), '
        'получено ${fields.length}',
      );
    }
    final parsedMinutes = _parseField(fields[0], 0, 59, 'минуты');
    final parsedHours = _parseField(fields[1], 0, 23, 'часы');
    final parsedDom = _parseField(fields[2], 1, 31, 'день месяца');
    final parsedMonths = _parseField(fields[3], 1, 12, 'месяц');
    final parsedDowRaw = _parseField(fields[4], 0, 7, 'день недели');
    final parsedDow = parsedDowRaw.map((day) => day == 7 ? 0 : day).toSet();
    return CronExpression._(
      expression: trimmed,
      minutes: parsedMinutes,
      hours: parsedHours,
      daysOfMonth: parsedDom,
      months: parsedMonths,
      daysOfWeek: parsedDow,
      domRestricted: parsedDom.length != 31,
      dowRestricted: parsedDow.length != 7,
    );
  }

  /// Возвращает текст ошибки или `null`, если выражение корректно.
  static String? validate(String expression) {
    try {
      CronExpression.parse(expression);
      return null;
    } on FormatException catch (error) {
      return error.message;
    }
  }

  /// Совпадает ли локальная дата и время [local] с выражением.
  bool matches(DateTime local) {
    if (!minutes.contains(local.minute)) {
      return false;
    }
    if (!hours.contains(local.hour)) {
      return false;
    }
    if (!months.contains(local.month)) {
      return false;
    }
    final domMatch = daysOfMonth.contains(local.day);
    // DateTime.weekday: 1 — понедельник ... 7 — воскресенье; в cron 0 — вс.
    final dow = local.weekday % 7;
    final dowMatch = daysOfWeek.contains(dow);
    if (_domRestricted && _dowRestricted) {
      return domMatch || dowMatch;
    }
    return domMatch && dowMatch;
  }

  static Set<int> _parseField(String raw, int min, int max, String name) {
    if (raw.isEmpty) {
      throw FormatException('Пустое поле «$name»');
    }
    final result = <int>{};
    for (final item in raw.split(',')) {
      if (item.isEmpty) {
        throw FormatException('Пустой элемент списка в поле «$name»');
      }
      _parseItem(item, min, max, name, result);
    }
    if (result.isEmpty) {
      throw FormatException('Поле «$name» не содержит значений');
    }
    return result;
  }

  static void _parseItem(
    String item,
    int min,
    int max,
    String name,
    Set<int> out,
  ) {
    var base = item;
    int? step;
    final slashIndex = item.indexOf('/');
    if (slashIndex >= 0) {
      if (item.indexOf('/', slashIndex + 1) >= 0) {
        throw FormatException('Некорректный шаг в поле «$name»: $item');
      }
      base = item.substring(0, slashIndex);
      final stepRaw = item.substring(slashIndex + 1);
      final parsedStep = _parseNumber(stepRaw);
      if (parsedStep == null || parsedStep <= 0) {
        throw FormatException(
          'Шаг должен быть положительным числом в поле «$name»: $item',
        );
      }
      step = parsedStep;
    }
    final int start;
    final int end;
    if (base == '*') {
      start = min;
      end = max;
    } else if (base.contains('-')) {
      final bounds = base.split('-');
      if (bounds.length != 2) {
        throw FormatException('Некорректный диапазон в поле «$name»: $item');
      }
      final a = _parseNumber(bounds[0]);
      final b = _parseNumber(bounds[1]);
      if (a == null || b == null) {
        throw FormatException('Некорректный диапазон в поле «$name»: $item');
      }
      if (a < min || a > max || b < min || b > max) {
        throw FormatException(
          'Значение вне диапазона $min–$max в поле «$name»: $item',
        );
      }
      if (a > b) {
        throw FormatException(
          'Диапазон начинается с большего значения в поле «$name»: $item',
        );
      }
      start = a;
      end = b;
    } else {
      final value = _parseNumber(base);
      if (value == null) {
        throw FormatException('Некорректное значение в поле «$name»: $item');
      }
      if (value < min || value > max) {
        throw FormatException(
          'Значение вне диапазона $min–$max в поле «$name»: $item',
        );
      }
      if (step != null) {
        start = value;
        end = max;
      } else {
        start = value;
        end = value;
      }
    }
    final increment = step ?? 1;
    for (var value = start; value <= end; value += increment) {
      out.add(value);
    }
  }

  static int? _parseNumber(String raw) {
    if (raw.isEmpty) {
      return null;
    }
    for (var i = 0; i < raw.length; i++) {
      final code = raw.codeUnitAt(i);
      if (code < 48 || code > 57) {
        return null;
      }
    }
    return int.tryParse(raw);
  }
}

/// Запись истории срабатываний правил (Rules Engine 3.0).
///
/// Хранится в KeyValueStore (`automation_history`) как JSON-массив,
/// новые записи первыми, не более [RulesEngine.maxHistoryEntries] штук.
class RuleHistoryEntry {
  const RuleHistoryEntry({
    required this.id,
    required this.ruleId,
    required this.ruleName,
    required this.trigger,
    required this.action,
    required this.status,
    required this.message,
    required this.at,
  });

  final String id;
  final String ruleId;
  final String ruleName;

  /// Тип триггера (`AutomationRuleType.name`).
  final String trigger;

  /// Действие (`AutomationRuleAction.name`).
  final String action;

  /// Статус: `ok`, `error` или `skipped`.
  final String status;

  /// Краткое описание результата (без секретов и аргументов скриптов).
  final String message;

  /// Время срабатывания, миллисекунды UTC.
  final int at;

  DateTime get atLocal =>
      DateTime.fromMillisecondsSinceEpoch(at, isUtc: true).toLocal();

  bool get isOk => status == 'ok';
  bool get isError => status == 'error';
  bool get isSkipped => status == 'skipped';

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'ruleId': ruleId,
      'ruleName': ruleName,
      'trigger': trigger,
      'action': action,
      'status': status,
      'message': message,
      'at': at,
    };
  }

  factory RuleHistoryEntry.fromJson(Map<String, dynamic> json) {
    final rawAt = json['at'];
    var at = 0;
    if (rawAt is num) {
      at = rawAt.toInt();
    } else if (rawAt is String) {
      at = int.tryParse(rawAt) ?? 0;
    }
    final rawStatus = '${json['status'] ?? 'ok'}';
    final status =
        rawStatus == 'ok' || rawStatus == 'error' || rawStatus == 'skipped'
        ? rawStatus
        : 'ok';
    return RuleHistoryEntry(
      id: '${json['id'] ?? ''}',
      ruleId: '${json['ruleId'] ?? ''}',
      ruleName: '${json['ruleName'] ?? ''}',
      trigger: '${json['trigger'] ?? ''}',
      action: '${json['action'] ?? ''}',
      status: status,
      message: '${json['message'] ?? ''}',
      at: at,
    );
  }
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

  /// Максимум записей истории срабатываний.
  static const int maxHistoryEntries = 100;

  /// Максимальная длина сообщения в записи истории.
  static const int maxHistoryMessageLength = 200;

  /// Очередь записи истории, чтобы параллельные события не теряли записи.
  Future<void> _historyChain = Future<void>.value();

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

  // ---------------------------------------------------------------------------
  // Rules Engine 3.0: история срабатываний
  // ---------------------------------------------------------------------------

  /// Загружает историю срабатываний (новые записи первыми).
  Future<List<RuleHistoryEntry>> loadHistory() async {
    final raw = await _db.getKv(KvKeys.automationHistory);
    if (raw == null || raw.trim().isEmpty) {
      return const <RuleHistoryEntry>[];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        return const <RuleHistoryEntry>[];
      }
      final entries = <RuleHistoryEntry>[];
      for (final item in decoded) {
        if (item is Map) {
          final entry = RuleHistoryEntry.fromJson(
            Map<String, dynamic>.from(item),
          );
          if (entry.id.isNotEmpty) {
            entries.add(entry);
          }
        }
      }
      if (entries.length > maxHistoryEntries) {
        entries.removeRange(maxHistoryEntries, entries.length);
      }
      return entries;
    } catch (_) {
      return const <RuleHistoryEntry>[];
    }
  }

  /// Добавляет запись в начало истории (максимум [maxHistoryEntries]).
  Future<void> recordHistory(RuleHistoryEntry entry) {
    final task = _historyChain.then((_) => _recordHistoryNow(entry));
    _historyChain = task.catchError((Object _) {});
    return task;
  }

  Future<void> _recordHistoryNow(RuleHistoryEntry entry) async {
    final existing = await loadHistory();
    final next = <RuleHistoryEntry>[entry, ...existing];
    if (next.length > maxHistoryEntries) {
      next.removeRange(maxHistoryEntries, next.length);
    }
    await _db.setKv(
      KvKeys.automationHistory,
      jsonEncode(next.map((item) => item.toJson()).toList(growable: false)),
    );
  }

  /// Очищает историю срабатываний.
  Future<void> clearHistory() async {
    await _historyChain.catchError((Object _) {});
    await _db.removeKv(KvKeys.automationHistory);
  }

  // ---------------------------------------------------------------------------
  // Rules Engine 3.0: разрешённые скрипты (только явное подтверждение)
  // ---------------------------------------------------------------------------

  /// Нормализует путь скрипта: абсолютный, без `..`; на Windows — нижний регистр.
  static String normalizeScriptPath(String path) {
    var normalized = p.normalize(p.absolute(path.trim()));
    if (Platform.isWindows) {
      normalized = normalized.toLowerCase();
    }
    return normalized;
  }

  /// Загружает список разрешённых путей скриптов. Битый JSON → пустой список.
  Future<List<String>> loadApprovedScripts() async {
    final raw = await _db.getKv(KvKeys.automationApprovedScripts);
    if (raw == null || raw.trim().isEmpty) {
      return <String>[];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        return <String>[];
      }
      final result = <String>[];
      for (final item in decoded) {
        if (item is! String || item.trim().isEmpty) {
          continue;
        }
        final normalized = normalizeScriptPath(item);
        if (normalized.isNotEmpty && !result.contains(normalized)) {
          result.add(normalized);
        }
      }
      return result;
    } catch (_) {
      return <String>[];
    }
  }

  Future<void> _saveApprovedScripts(List<String> scripts) async {
    await _db.setKv(KvKeys.automationApprovedScripts, jsonEncode(scripts));
  }

  /// Явно разрешает запуск скрипта по пути (никакого автоодобрения из правил).
  Future<void> approveScript(String path) async {
    if (path.trim().isEmpty) {
      return;
    }
    final normalized = normalizeScriptPath(path);
    final scripts = await loadApprovedScripts();
    if (!scripts.contains(normalized)) {
      scripts.add(normalized);
      await _saveApprovedScripts(scripts);
    }
  }

  /// Отзывает разрешение на запуск скрипта.
  Future<void> revokeScript(String path) async {
    if (path.trim().isEmpty) {
      return;
    }
    final normalized = normalizeScriptPath(path);
    final scripts = await loadApprovedScripts();
    final before = scripts.length;
    scripts.removeWhere((item) => item == normalized);
    if (scripts.length != before) {
      await _saveApprovedScripts(scripts);
    }
  }

  /// Разрешён ли запуск скрипта по пути.
  Future<bool> isScriptApproved(String path) async {
    if (path.trim().isEmpty) {
      return false;
    }
    final normalized = normalizeScriptPath(path);
    final scripts = await loadApprovedScripts();
    return scripts.contains(normalized);
  }

  // ---------------------------------------------------------------------------
  // Rules Engine 3.0: allowlist origin для webhook
  // ---------------------------------------------------------------------------

  /// Нормализует origin webhook: строго `https://host` (нижний регистр,
  /// порт 443 опускается, без пути/query/fragment/userinfo/wildcard, только
  /// ASCII-домен, не IP и не localhost/.local). Возвращает `null`, если
  /// значение не является допустимым origin. Принимает [String] или [Uri].
  static String? normalizeWebhookOrigin(Object input) {
    final Uri? uri;
    if (input is Uri) {
      uri = input;
    } else if (input is String) {
      final trimmed = input.trim();
      if (trimmed.isEmpty) {
        return null;
      }
      if (_webhookForbiddenChars.hasMatch(trimmed) || trimmed.contains('\\')) {
        return null;
      }
      final authority = _rawWebhookAuthority(trimmed);
      if (authority.isEmpty || authority.contains('@')) {
        return null;
      }
      uri = Uri.tryParse(trimmed);
    } else {
      return null;
    }
    if (uri == null) {
      return null;
    }
    if (uri.scheme != 'https') {
      return null;
    }
    if (uri.userInfo.isNotEmpty) {
      return null;
    }
    if (uri.hasQuery || uri.hasFragment) {
      return null;
    }
    if (uri.path.isNotEmpty && uri.path != '/') {
      return null;
    }
    if (uri.hasPort && uri.port != 443) {
      return null;
    }
    final host = uri.host.toLowerCase();
    if (_webhookHostError(host) != null) {
      return null;
    }
    return 'https://$host';
  }

  /// Проверяет, входит ли origin из [url] в [allowlist] (точное сравнение
  /// `https` + host + порт 443; элементы allowlist нормализуются).
  static bool isWebhookOriginAllowed(Object url, List<String> allowlist) {
    final Uri? uri;
    if (url is Uri) {
      uri = url;
    } else if (url is String) {
      final trimmed = url.trim();
      if (trimmed.isEmpty) {
        return false;
      }
      if (_webhookForbiddenChars.hasMatch(trimmed) || trimmed.contains('\\')) {
        return false;
      }
      final authority = _rawWebhookAuthority(trimmed);
      if (authority.isEmpty || authority.contains('@')) {
        return false;
      }
      uri = Uri.tryParse(trimmed);
    } else {
      return false;
    }
    if (uri == null || uri.scheme != 'https') {
      return false;
    }
    if (uri.userInfo.isNotEmpty) {
      return false;
    }
    if (uri.hasPort && uri.port != 443) {
      return false;
    }
    final host = uri.host.toLowerCase();
    if (_webhookHostError(host) != null) {
      return false;
    }
    final origin = 'https://$host';
    for (final item in allowlist) {
      if (normalizeWebhookOrigin(item) == origin) {
        return true;
      }
    }
    return false;
  }

  /// Загружает список разрешённых origin webhook. Битый JSON → пустой список.
  Future<List<String>> loadWebhookAllowlist() async {
    final raw = await _db.getKv(automationWebhookAllowlistKey);
    if (raw == null || raw.trim().isEmpty) {
      return <String>[];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        return <String>[];
      }
      final result = <String>[];
      for (final item in decoded) {
        if (item is! String) {
          continue;
        }
        final normalized = normalizeWebhookOrigin(item);
        if (normalized != null && !result.contains(normalized)) {
          result.add(normalized);
        }
      }
      return result;
    } catch (_) {
      return <String>[];
    }
  }

  /// Сохраняет список разрешённых origin webhook (нормализует и отбрасывает
  /// некорректные/дублирующиеся значения).
  Future<void> saveWebhookAllowlist(List<String> origins) async {
    final normalized = <String>[];
    for (final item in origins) {
      final origin = normalizeWebhookOrigin(item);
      if (origin != null && !normalized.contains(origin)) {
        normalized.add(origin);
      }
    }
    await _db.setKv(automationWebhookAllowlistKey, jsonEncode(normalized));
  }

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
      // Rules Engine 3.0: событийные шаблоны.
      AutomationRule(
        id: 'tpl-v3-notify-device',
        name: 'Уведомить о подключении устройства',
        type: AutomationRuleType.deviceConnected,
        action: AutomationRuleAction.notify,
        message: 'К LAN Sync подключилось новое устройство',
      ),
      AutomationRule(
        id: 'tpl-v3-sync-device',
        name: 'Синхронизировать при подключении устройства',
        type: AutomationRuleType.deviceConnected,
        action: AutomationRuleAction.syncNow,
      ),
      AutomationRule(
        id: 'tpl-v3-notify-network',
        name: 'Уведомить о смене сети',
        type: AutomationRuleType.networkChanged,
        action: AutomationRuleAction.notify,
        message: 'Сеть Wi-Fi изменилась',
      ),
      AutomationRule(
        id: 'tpl-v3-notify-sync-done',
        name: 'Уведомить о завершении синхронизации',
        type: AutomationRuleType.syncCompleted,
        action: AutomationRuleAction.notify,
        message: 'Синхронизация завершена',
      ),
      AutomationRule(
        id: 'tpl-v3-cron-notify',
        name: 'Cron: утреннее уведомление',
        type: AutomationRuleType.cron,
        action: AutomationRuleAction.notify,
        cronExpression: '0 9 * * *',
        message: 'Плановая проверка LAN Sync',
      ),
      AutomationRule(
        id: 'tpl-v3-cron-morning-chat',
        name: 'Cron: утреннее сообщение в чат',
        type: AutomationRuleType.cron,
        action: AutomationRuleAction.sendChat,
        cronExpression: '0 9 * * 1-5',
        message: 'Доброе утро!',
      ),
      AutomationRule(
        id: 'tpl-v3-cron-cleanup',
        name: 'Cron: ночная очистка временных файлов',
        type: AutomationRuleType.cron,
        action: AutomationRuleAction.cleanup,
        cronExpression: '0 3 * * *',
      ),
      AutomationRule(
        id: 'tpl-v3-chat-notify',
        name: 'Событие чата: уведомление',
        type: AutomationRuleType.chatEvent,
        action: AutomationRuleAction.notify,
        message: 'Новое сообщение в LAN-чате',
      ),
      AutomationRule(
        id: 'tpl-v3-find-device',
        name: 'Найти устройство при подключении',
        type: AutomationRuleType.deviceConnected,
        action: AutomationRuleAction.findDevice,
      ),
      AutomationRule(
        id: 'tpl-v3-cron-sync-night',
        name: 'Cron: ночная синхронизация',
        type: AutomationRuleType.cron,
        action: AutomationRuleAction.syncNow,
        cronExpression: '0 2 * * *',
      ),
      AutomationRule(
        id: 'tpl-v3-network-sync',
        name: 'Синхронизировать при смене сети',
        type: AutomationRuleType.networkChanged,
        action: AutomationRuleAction.syncNow,
      ),
      AutomationRule(
        id: 'tpl-v3-sync-done-cleanup',
        name: 'Очистка после завершения синхронизации',
        type: AutomationRuleType.syncCompleted,
        action: AutomationRuleAction.cleanup,
      ),
      AutomationRule(
        id: 'tpl-v3-chat-clipboard',
        name: 'Событие чата: отправить текст в буфер',
        type: AutomationRuleType.chatEvent,
        action: AutomationRuleAction.sendClipboard,
        chatEventKind: 'text',
        message: 'LAN Sync на связи',
      ),
      AutomationRule(
        id: 'tpl-v3-notify-new-file-photo',
        name: 'Уведомить о новом фото в чате',
        type: AutomationRuleType.chatEvent,
        action: AutomationRuleAction.notify,
        chatEventKind: 'attachment',
        message: 'В LAN-чат добавлено вложение',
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
        // Событийные триггеры Rules Engine 3.0 не влияют на автосинхронизацию.
        AutomationRuleType.deviceConnected => false,
        AutomationRuleType.networkChanged => false,
        AutomationRuleType.syncCompleted => false,
        AutomationRuleType.cron => false,
        AutomationRuleType.chatEvent => false,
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
