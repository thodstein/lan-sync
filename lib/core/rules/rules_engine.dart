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
import '../crypto/crypto_service.dart';
import 'rule_revision_store.dart';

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

  /// Rules Engine 4.0 (v3.10.0): событийные триггеры питания, геозоны и
  /// наступившего времени.
  charging,
  geofence,
  timeReached,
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
      case AutomationRuleType.charging:
        return 'Зарядка';
      case AutomationRuleType.geofence:
        return 'Геозона';
      case AutomationRuleType.timeReached:
        return 'Наступление времени';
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

/// Каноническое JSON-представление значения: ключи объектов сортируются
/// рекурсивно, списки сохраняют порядок. Используется для подписи и хеша
/// ревизий правил, чтобы одинаковые правила давали одинаковый результат.
String canonicalJsonEncode(Object? value) {
  return jsonEncode(_canonicalizeJson(value));
}

Object? _canonicalizeJson(Object? value) {
  if (value is Map) {
    final keys = value.keys.map((key) => '$key').toList(growable: false)
      ..sort();
    return <String, dynamic>{
      for (final key in keys) key: _canonicalizeJson(value[key]),
    };
  }
  if (value is List) {
    return value.map(_canonicalizeJson).toList(growable: false);
  }
  if (value is num || value is bool || value == null || value is String) {
    return value;
  }
  return '$value';
}

/// Состояние сети для условий и триггеров Rules Engine 4.0.
///
/// Не содержит MAC/IP-адресов и иных идентификаторов: только тип сети,
/// SSID (для glob-условий), роуминг, доверенность и признак лимитного
/// трафика.
class NetworkState {
  const NetworkState({
    this.ssid = '',
    this.isWifi = false,
    this.isMobile = false,
    this.roaming = false,
    this.offline = false,
    this.trusted = false,
    this.metered = false,
  });

  const NetworkState.wifi({
    String ssid = '',
    bool trusted = false,
    bool metered = false,
  }) : this(
         ssid: ssid,
         isWifi: true,
         isMobile: false,
         roaming: false,
         offline: false,
         trusted: trusted,
         metered: metered,
       );

  const NetworkState.mobile({
    String ssid = '',
    bool roaming = false,
    bool trusted = false,
    bool metered = true,
  }) : this(
         ssid: ssid,
         isWifi: false,
         isMobile: true,
         roaming: roaming,
         offline: false,
         trusted: trusted,
         metered: metered,
       );

  const NetworkState.offline() : this(offline: true, metered: false);

  final String ssid;
  final bool isWifi;
  final bool isMobile;
  final bool roaming;
  final bool offline;
  final bool trusted;
  final bool metered;

  /// Канонический тип сети: `wifi`, `mobile`, `roaming`, `offline` или `other`.
  String get type {
    if (offline) {
      return 'offline';
    }
    if (roaming) {
      return 'roaming';
    }
    if (isWifi) {
      return 'wifi';
    }
    if (isMobile) {
      return 'mobile';
    }
    return 'other';
  }

  /// Подходит ли состояние под значение условия `networkType`.
  bool matchesType(String raw) {
    switch (raw.trim().toLowerCase()) {
      case 'any':
        return true;
      case 'wifi':
        return !offline && isWifi;
      case 'mobile':
        return !offline && isMobile;
      case 'roaming':
        return !offline && roaming;
      case 'offline':
        return offline;
      default:
        return false;
    }
  }

  /// Сигнатура для обнаружения изменений сети без хранения IP/MAC.
  String get signature =>
      '${ssid.trim().toLowerCase()}|$isWifi|$isMobile|'
      '$roaming|$offline|$trusted|$metered';
}

/// Ссылка на безопасную геозону без точных координат.
///
/// Правило хранит только непрозрачный идентификатор локальной зоны и её
/// метку для интерфейса. Координаты никогда не сохраняются в правилах,
/// истории срабатываний, ревизиях и журналах: проверку выполняет
/// инъектируемый провайдер (`GeofenceProvider.isInsideZone`).
class GeofenceTrigger {
  const GeofenceTrigger({required this.zoneId, this.zoneLabel = ''});

  static const int maxZoneIdLength = 128;
  static const int maxZoneLabelLength = 128;

  final String zoneId;
  final String zoneLabel;

  String get displayLabel {
    final label = zoneLabel.trim();
    return label.isEmpty ? zoneId.trim() : label;
  }

  /// Проверка полей (без координат — их здесь принципиально нет).
  String? validate() {
    final id = zoneId.trim();
    if (id.isEmpty) {
      return 'Не задан идентификатор геозоны';
    }
    if (id.length > maxZoneIdLength) {
      return 'Идентификатор геозоны слишком длинный (максимум 128 символов)';
    }
    if (zoneLabel.trim().length > maxZoneLabelLength) {
      return 'Название геозоны слишком длинное (максимум 128 символов)';
    }
    return null;
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'zoneId': zoneId,
    'zoneLabel': zoneLabel,
  };

  /// Неизвестные поля (включая потенциальные lat/lon) игнорируются.
  factory GeofenceTrigger.fromJson(Map<String, dynamic> json) {
    return GeofenceTrigger(
      zoneId: '${json['zoneId'] ?? ''}'.trim(),
      zoneLabel: '${json['zoneLabel'] ?? ''}'.trim(),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is GeofenceTrigger &&
      other.zoneId == zoneId &&
      other.zoneLabel == zoneLabel;

  @override
  int get hashCode => Object.hash(zoneId, zoneLabel);
}

/// Логическая связка группы условий.
enum RuleConditionCombinator { and, or }

/// Поле условия правила.
enum RuleConditionField {
  batteryLevel,
  charging,
  networkType,
  ssid,
  trustedNetwork,
  deviceOnline,
  peerId,
  timeWindow,
  fileCategory,
  filePattern,
  fileSize,
  chatKind,
  geofenceZone,
  geofenceInside,
}

/// Оператор сравнения условия.
enum RuleConditionOperator {
  eq,
  neq,
  gt,
  gte,
  lt,
  lte,
  contains,
  glob,

  /// Вхождение в список (в JSON сериализуется как `in`).
  inList,
}

extension RuleConditionFieldX on RuleConditionField {
  String get jsonName => name;

  String get label {
    switch (this) {
      case RuleConditionField.batteryLevel:
        return 'Заряд батареи';
      case RuleConditionField.charging:
        return 'Зарядка подключена';
      case RuleConditionField.networkType:
        return 'Тип сети';
      case RuleConditionField.ssid:
        return 'SSID';
      case RuleConditionField.trustedNetwork:
        return 'Доверенная сеть';
      case RuleConditionField.deviceOnline:
        return 'Устройство онлайн';
      case RuleConditionField.peerId:
        return 'ID устройства';
      case RuleConditionField.timeWindow:
        return 'Окно времени';
      case RuleConditionField.fileCategory:
        return 'Категория файла';
      case RuleConditionField.filePattern:
        return 'Маска файла';
      case RuleConditionField.fileSize:
        return 'Размер файла, МБ';
      case RuleConditionField.chatKind:
        return 'Тип сообщения чата';
      case RuleConditionField.geofenceZone:
        return 'Геозона';
      case RuleConditionField.geofenceInside:
        return 'Внутри геозоны';
    }
  }
}

extension RuleConditionOperatorX on RuleConditionOperator {
  String get jsonName => this == RuleConditionOperator.inList ? 'in' : name;

  String get label {
    switch (this) {
      case RuleConditionOperator.eq:
        return '=';
      case RuleConditionOperator.neq:
        return '≠';
      case RuleConditionOperator.gt:
        return '>';
      case RuleConditionOperator.gte:
        return '≥';
      case RuleConditionOperator.lt:
        return '<';
      case RuleConditionOperator.lte:
        return '≤';
      case RuleConditionOperator.contains:
        return 'содержит';
      case RuleConditionOperator.glob:
        return 'glob';
      case RuleConditionOperator.inList:
        return 'в списке';
    }
  }
}

RuleConditionField? parseRuleConditionField(Object? raw) {
  final value = '${raw ?? ''}'.trim();
  for (final field in RuleConditionField.values) {
    if (field.name == value) {
      return field;
    }
  }
  return null;
}

RuleConditionOperator? parseRuleConditionOperator(Object? raw) {
  final value = '${raw ?? ''}'.trim().toLowerCase();
  if (value == 'in' || value == 'inlist') {
    return RuleConditionOperator.inList;
  }
  for (final operator in RuleConditionOperator.values) {
    if (operator.name.toLowerCase() == value) {
      return operator;
    }
  }
  return null;
}

/// Один шаг трассировки условия (для dry-run).
class RuleConditionStep {
  const RuleConditionStep({
    required this.path,
    required this.label,
    required this.satisfied,
    required this.depth,
  });

  final String path;
  final String label;

  /// `true` — условие выполнено, `false` — нет, `null` — недостаточно данных.
  final bool? satisfied;
  final int depth;
}

/// Узел конструктора условий: лист (поле/оператор/значение) или
/// and/or-группа. Поддерживает вложенность с ограничением глубины и числа
/// узлов, сериализацию в JSON и вычисление по контексту события.
class RuleCondition {
  RuleCondition.leaf({
    required RuleConditionField field,
    required RuleConditionOperator operator,
    required Object? value,
  }) : combinator = null,
       children = const <RuleCondition>[],
       field = field,
       operator = operator,
       value = value,
       parseError = null;

  RuleCondition.group({
    required RuleConditionCombinator combinator,
    required List<RuleCondition> children,
  }) : combinator = combinator,
       children = List<RuleCondition>.unmodifiable(children),
       field = null,
       operator = null,
       value = null,
       parseError = null;

  RuleCondition.and(List<RuleCondition> children)
    : this.group(combinator: RuleConditionCombinator.and, children: children);

  RuleCondition.or(List<RuleCondition> children)
    : this.group(combinator: RuleConditionCombinator.or, children: children);

  /// Заведомо некорректный узел (fail-closed при битом JSON).
  const RuleCondition.invalid(this.parseError)
    : combinator = null,
      children = const <RuleCondition>[],
      field = null,
      operator = null,
      value = null;

  static const int maxDepth = 6;
  static const int maxNodes = 64;
  static const int maxChildrenPerGroup = 32;
  static const int maxValueLength = 256;
  static const int maxListValues = 32;

  final RuleConditionCombinator? combinator;
  final List<RuleCondition> children;
  final RuleConditionField? field;
  final RuleConditionOperator? operator;
  final Object? value;
  final String? parseError;

  bool get isGroup => combinator != null;
  bool get isLeaf => combinator == null;

  factory RuleCondition.fromJson(Map<String, dynamic> json) {
    return _parseRuleConditionJson(json, 0, <int>[0]);
  }

  static RuleCondition _parseRuleConditionJson(
    Object? raw,
    int depth,
    List<int> counter,
  ) {
    if (raw is! Map) {
      return const RuleCondition.invalid('Условие должно быть объектом');
    }
    if (depth > maxDepth) {
      return const RuleCondition.invalid(
        'Превышена максимальная глубина условий (максимум 6)',
      );
    }
    counter[0]++;
    if (counter[0] > maxNodes) {
      return const RuleCondition.invalid('Слишком много условий (максимум 64)');
    }
    final map = Map<String, dynamic>.from(raw);
    final type = '${map['type'] ?? ''}'.trim().toLowerCase();
    final hasChildren = map['children'] is List;
    final isGroup =
        type == 'group' ||
        (type.isEmpty &&
            (hasChildren || map['combinator'] != null) &&
            map['field'] == null);
    if (isGroup) {
      final rawCombinator = '${map['combinator'] ?? ''}'.trim().toLowerCase();
      RuleConditionCombinator? combinator;
      if (rawCombinator == 'and') {
        combinator = RuleConditionCombinator.and;
      } else if (rawCombinator == 'or') {
        combinator = RuleConditionCombinator.or;
      }
      if (combinator == null) {
        return const RuleCondition.invalid(
          'Неизвестная логическая связка группы условий',
        );
      }
      final rawChildren = map['children'];
      if (rawChildren is! List || rawChildren.isEmpty) {
        return const RuleCondition.invalid(
          'Группа условий не может быть пустой',
        );
      }
      if (rawChildren.length > maxChildrenPerGroup) {
        return const RuleCondition.invalid(
          'Слишком много условий в группе (максимум 32)',
        );
      }
      final parsed = <RuleCondition>[];
      for (final item in rawChildren) {
        parsed.add(_parseRuleConditionJson(item, depth + 1, counter));
      }
      return RuleCondition.group(combinator: combinator, children: parsed);
    }
    if (type == 'invalid') {
      return RuleCondition.invalid('${map['error'] ?? 'Некорректное условие'}');
    }
    final field = parseRuleConditionField(map['field']);
    if (field == null) {
      return RuleCondition.invalid('Неизвестное поле условия: ${map['field']}');
    }
    final operator = parseRuleConditionOperator(map['operator']);
    if (operator == null) {
      return RuleCondition.invalid(
        'Неизвестный оператор условия: ${map['operator']}',
      );
    }
    final rawValue = map['value'];
    // Значение-список приводим к JSON-совместимому виду.
    if (rawValue is List) {
      return RuleCondition.leaf(
        field: field,
        operator: operator,
        value: List<Object?>.from(rawValue),
      );
    }
    return RuleCondition.leaf(
      field: field,
      operator: operator,
      value: rawValue,
    );
  }

  Map<String, dynamic> toJson() {
    if (isGroup) {
      return <String, dynamic>{
        'type': 'group',
        'combinator': combinator!.name,
        'children': children.map((child) => child.toJson()).toList(),
      };
    }
    if (parseError != null || field == null || operator == null) {
      return <String, dynamic>{
        'type': 'invalid',
        'error': parseError ?? 'Некорректное условие',
      };
    }
    final rawValue = value;
    return <String, dynamic>{
      'type': 'leaf',
      'field': field!.jsonName,
      'operator': operator!.jsonName,
      'value': rawValue is List
          ? rawValue.map((item) => item).toList(growable: false)
          : rawValue,
    };
  }

  /// Текст ошибки валидации или `null`, если дерево корректно.
  static String? validate(RuleCondition? condition) {
    if (condition == null) {
      return null;
    }
    return _validateNode(condition, 0, <int>[0], Set<RuleCondition>.identity());
  }

  static String? _validateNode(
    RuleCondition node,
    int depth,
    List<int> counter,
    Set<RuleCondition> visited,
  ) {
    if (depth > maxDepth) {
      return 'Превышена максимальная глубина условий (максимум 6)';
    }
    if (!visited.add(node)) {
      return 'Обнаружен цикл в условиях правила';
    }
    counter[0]++;
    if (counter[0] > maxNodes) {
      return 'Слишком много условий (максимум 64)';
    }
    final error = node.parseError;
    if (error != null) {
      return error;
    }
    if (node.isGroup) {
      if (node.combinator == null) {
        return 'Не задана логическая связка группы условий';
      }
      if (node.children.isEmpty) {
        return 'Группа условий не может быть пустой';
      }
      if (node.children.length > maxChildrenPerGroup) {
        return 'Слишком много условий в группе (максимум 32)';
      }
      for (final child in node.children) {
        final childError = _validateNode(child, depth + 1, counter, visited);
        if (childError != null) {
          return childError;
        }
      }
      return null;
    }
    final field = node.field;
    final operator = node.operator;
    if (field == null) {
      return 'Не задано поле условия';
    }
    if (operator == null) {
      return 'Не задан оператор условия';
    }
    if (!_allowedOperators[field]!.contains(operator)) {
      return 'Оператор «${operator.label}» не поддерживается для поля '
          '«${field.label}»';
    }
    return _validateLeafValue(field, operator, node.value);
  }

  /// Допустимые операторы для поля условия (для конструктора в UI).
  static Set<RuleConditionOperator> allowedOperators(RuleConditionField field) {
    return _allowedOperators[field] ?? const <RuleConditionOperator>{};
  }

  static const Map<RuleConditionField, Set<RuleConditionOperator>>
  _allowedOperators = <RuleConditionField, Set<RuleConditionOperator>>{
    RuleConditionField.batteryLevel: <RuleConditionOperator>{
      RuleConditionOperator.eq,
      RuleConditionOperator.neq,
      RuleConditionOperator.gt,
      RuleConditionOperator.gte,
      RuleConditionOperator.lt,
      RuleConditionOperator.lte,
      RuleConditionOperator.inList,
    },
    RuleConditionField.charging: <RuleConditionOperator>{
      RuleConditionOperator.eq,
      RuleConditionOperator.neq,
    },
    RuleConditionField.networkType: <RuleConditionOperator>{
      RuleConditionOperator.eq,
      RuleConditionOperator.neq,
      RuleConditionOperator.inList,
    },
    RuleConditionField.ssid: <RuleConditionOperator>{
      RuleConditionOperator.eq,
      RuleConditionOperator.neq,
      RuleConditionOperator.contains,
      RuleConditionOperator.glob,
      RuleConditionOperator.inList,
    },
    RuleConditionField.trustedNetwork: <RuleConditionOperator>{
      RuleConditionOperator.eq,
      RuleConditionOperator.neq,
    },
    RuleConditionField.deviceOnline: <RuleConditionOperator>{
      RuleConditionOperator.eq,
      RuleConditionOperator.neq,
    },
    RuleConditionField.peerId: <RuleConditionOperator>{
      RuleConditionOperator.eq,
      RuleConditionOperator.neq,
      RuleConditionOperator.contains,
      RuleConditionOperator.glob,
      RuleConditionOperator.inList,
    },
    RuleConditionField.timeWindow: <RuleConditionOperator>{
      RuleConditionOperator.eq,
      RuleConditionOperator.neq,
      RuleConditionOperator.inList,
    },
    RuleConditionField.fileCategory: <RuleConditionOperator>{
      RuleConditionOperator.eq,
      RuleConditionOperator.neq,
      RuleConditionOperator.contains,
      RuleConditionOperator.glob,
      RuleConditionOperator.inList,
    },
    RuleConditionField.filePattern: <RuleConditionOperator>{
      RuleConditionOperator.eq,
      RuleConditionOperator.neq,
      RuleConditionOperator.contains,
      RuleConditionOperator.glob,
      RuleConditionOperator.inList,
    },
    RuleConditionField.fileSize: <RuleConditionOperator>{
      RuleConditionOperator.eq,
      RuleConditionOperator.neq,
      RuleConditionOperator.gt,
      RuleConditionOperator.gte,
      RuleConditionOperator.lt,
      RuleConditionOperator.lte,
      RuleConditionOperator.inList,
    },
    RuleConditionField.chatKind: <RuleConditionOperator>{
      RuleConditionOperator.eq,
      RuleConditionOperator.neq,
      RuleConditionOperator.inList,
    },
    RuleConditionField.geofenceZone: <RuleConditionOperator>{
      RuleConditionOperator.eq,
      RuleConditionOperator.neq,
      RuleConditionOperator.contains,
      RuleConditionOperator.glob,
      RuleConditionOperator.inList,
    },
    RuleConditionField.geofenceInside: <RuleConditionOperator>{
      RuleConditionOperator.eq,
      RuleConditionOperator.neq,
    },
  };

  static const Set<String> _networkTypes = <String>{
    'wifi',
    'mobile',
    'roaming',
    'offline',
    'any',
  };
  static const Set<String> _chatKinds = <String>{
    'text',
    'attachment',
    'voice',
    'group',
    'any',
  };
  static final RegExp _timeWindowPattern = RegExp(
    r'^([01]\d|2[0-3]):[0-5]\d-([01]\d|2[0-3]):[0-5]\d$',
  );

  static String? _validateLeafValue(
    RuleConditionField field,
    RuleConditionOperator operator,
    Object? value,
  ) {
    switch (field) {
      case RuleConditionField.batteryLevel:
        return _validateNumeric(
          value,
          operator,
          min: 0,
          max: 100,
          fieldLabel: field.label,
        );
      case RuleConditionField.fileSize:
        return _validateNumeric(
          value,
          operator,
          min: 0,
          max: 1000000000,
          fieldLabel: field.label,
        );
      case RuleConditionField.charging:
      case RuleConditionField.trustedNetwork:
      case RuleConditionField.deviceOnline:
      case RuleConditionField.geofenceInside:
        if (_asBool(value) == null) {
          return 'Для поля «${field.label}» требуется значение да/нет';
        }
        return null;
      case RuleConditionField.networkType:
        return _validateEnumValue(
          value,
          operator,
          _networkTypes,
          field.label,
          maxLength: 16,
        );
      case RuleConditionField.chatKind:
        return _validateEnumValue(
          value,
          operator,
          _chatKinds,
          field.label,
          maxLength: 16,
        );
      case RuleConditionField.timeWindow:
        if (operator == RuleConditionOperator.inList) {
          final list = _asStringList(value);
          if (list == null || list.isEmpty) {
            return 'Для поля «${field.label}» нужен непустой список окон';
          }
          if (list.length > maxListValues) {
            return 'Слишком много значений в списке (максимум 32)';
          }
          for (final item in list) {
            if (!_timeWindowPattern.hasMatch(item.trim())) {
              return 'Окно времени должно быть в формате ЧЧ:ММ-ЧЧ:ММ';
            }
          }
          return null;
        }
        final text = _asString(value);
        if (text == null || !_timeWindowPattern.hasMatch(text.trim())) {
          return 'Окно времени должно быть в формате ЧЧ:ММ-ЧЧ:ММ';
        }
        return null;
      case RuleConditionField.ssid:
      case RuleConditionField.peerId:
      case RuleConditionField.fileCategory:
      case RuleConditionField.filePattern:
      case RuleConditionField.geofenceZone:
        final maxLength = field == RuleConditionField.geofenceZone
            ? GeofenceTrigger.maxZoneIdLength
            : maxValueLength;
        return _validateStringValue(
          value,
          operator,
          field.label,
          maxLength: maxLength,
        );
    }
  }

  static String? _validateNumeric(
    Object? value,
    RuleConditionOperator operator, {
    required num min,
    required num max,
    required String fieldLabel,
  }) {
    if (operator == RuleConditionOperator.inList) {
      final rawList = value;
      if (rawList is! List || rawList.isEmpty) {
        return 'Для поля «$fieldLabel» нужен непустой список чисел';
      }
      if (rawList.length > maxListValues) {
        return 'Слишком много значений в списке (максимум 32)';
      }
      for (final item in rawList) {
        final number = _asNum(item);
        if (number == null || !number.isFinite) {
          return 'Для поля «$fieldLabel» требуется число';
        }
        if (number < min || number > max) {
          return 'Значение поля «$fieldLabel» вне допустимого диапазона';
        }
      }
      return null;
    }
    final number = _asNum(value);
    if (number == null || !number.isFinite) {
      return 'Для поля «$fieldLabel» требуется число';
    }
    if (number < min || number > max) {
      return 'Значение поля «$fieldLabel» вне допустимого диапазона';
    }
    return null;
  }

  static String? _validateEnumValue(
    Object? value,
    RuleConditionOperator operator,
    Set<String> allowed,
    String fieldLabel, {
    required int maxLength,
  }) {
    if (operator == RuleConditionOperator.inList) {
      final list = _asStringList(value);
      if (list == null || list.isEmpty) {
        return 'Для поля «$fieldLabel» нужен непустой список значений';
      }
      if (list.length > maxListValues) {
        return 'Слишком много значений в списке (максимум 32)';
      }
      for (final item in list) {
        if (!allowed.contains(item.trim().toLowerCase())) {
          return 'Недопустимое значение «${item.trim()}» для поля «$fieldLabel»';
        }
      }
      return null;
    }
    final text = _asString(value);
    if (text == null || text.trim().length > maxLength) {
      return 'Для поля «$fieldLabel» требуется строка';
    }
    if (!allowed.contains(text.trim().toLowerCase())) {
      return 'Недопустимое значение «${text.trim()}» для поля «$fieldLabel»';
    }
    return null;
  }

  static String? _validateStringValue(
    Object? value,
    RuleConditionOperator operator,
    String fieldLabel, {
    required int maxLength,
  }) {
    if (operator == RuleConditionOperator.inList) {
      final list = _asStringList(value);
      if (list == null || list.isEmpty) {
        return 'Для поля «$fieldLabel» нужен непустой список значений';
      }
      if (list.length > maxListValues) {
        return 'Слишком много значений в списке (максимум 32)';
      }
      for (final item in list) {
        if (item.trim().isEmpty) {
          return 'Пустое значение в списке поля «$fieldLabel»';
        }
        if (item.length > maxLength) {
          return 'Слишком длинное значение поля «$fieldLabel» '
              '(максимум $maxLength символов)';
        }
      }
      return null;
    }
    final text = _asString(value);
    if (text == null || text.trim().isEmpty) {
      return 'Для поля «$fieldLabel» требуется непустая строка';
    }
    if (text.length > maxLength) {
      return 'Слишком длинное значение поля «$fieldLabel» '
          '(максимум $maxLength символов)';
    }
    return null;
  }

  static String? _asString(Object? value) {
    if (value is String) {
      return value;
    }
    if (value is num || value is bool) {
      return '$value';
    }
    return null;
  }

  static num? _asNum(Object? value) {
    if (value is num) {
      return value;
    }
    if (value is String) {
      return num.tryParse(value.trim());
    }
    return null;
  }

  static bool? _asBool(Object? value) {
    if (value is bool) {
      return value;
    }
    if (value is String) {
      final normalized = value.trim().toLowerCase();
      if (normalized == 'true' || normalized == 'да' || normalized == '1') {
        return true;
      }
      if (normalized == 'false' || normalized == 'нет' || normalized == '0') {
        return false;
      }
    }
    if (value is num) {
      if (value == 1) {
        return true;
      }
      if (value == 0) {
        return false;
      }
    }
    return null;
  }

  static List<String>? _asStringList(Object? value) {
    if (value is! List) {
      return null;
    }
    final result = <String>[];
    for (final item in value) {
      if (item is String) {
        result.add(item);
      } else if (item is num || item is bool) {
        result.add('$item');
      } else {
        return null;
      }
    }
    return result;
  }

  /// Человекочитаемое описание условия (без координат и секретов).
  String explain() {
    if (isGroup) {
      final joiner = combinator == RuleConditionCombinator.or ? ' ИЛИ ' : ' И ';
      final inner = children.map((child) => child.explain()).join(joiner);
      return '($inner)';
    }
    if (parseError != null || field == null || operator == null) {
      return parseError ?? 'Некорректное условие';
    }
    final raw = value;
    final valueText = raw is List
        ? '[${raw.map(_formatConditionValue).join(', ')}]'
        : _formatConditionValue(raw);
    return '${field!.label} ${operator!.label} $valueText';
  }

  static String _formatConditionValue(Object? value) {
    final boolValue = value is bool ? value : null;
    if (boolValue != null) {
      return boolValue ? 'да' : 'нет';
    }
    return '${value ?? ''}';
  }

  /// Идентификаторы геозон, упомянутые в условиях (для локального опроса
  /// провайдера геозон).
  Set<String> referencedGeofenceZones() {
    final result = <String>{};
    void visit(RuleCondition node, int depth) {
      if (depth > maxDepth) {
        return;
      }
      if (node.isGroup) {
        for (final child in node.children) {
          visit(child, depth + 1);
        }
        return;
      }
      if (node.field != RuleConditionField.geofenceZone ||
          node.parseError != null) {
        return;
      }
      final raw = node.value;
      Iterable<Object?> items;
      if (raw is List) {
        items = raw;
      } else {
        items = <Object?>[raw];
      }
      for (final item in items) {
        final text = _asString(item)?.trim() ?? '';
        if (text.isNotEmpty && !text.contains('*') && !text.contains('?')) {
          result.add(text);
        }
      }
    }

    visit(this, 0);
    return result;
  }

  /// Вычисляет условие по контексту события. `null` — недостаточно данных.
  /// Некорректное/слишком глубокое дерево трактуется как `false`
  /// (fail-closed).
  bool? evaluate(RuleEvaluationContext context) {
    return _evaluateNode(context, 0, <int>[0]);
  }

  bool? _evaluateNode(
    RuleEvaluationContext context,
    int depth,
    List<int> counter,
  ) {
    if (depth > maxDepth || counter[0] >= maxNodes) {
      return false;
    }
    counter[0]++;
    if (parseError != null) {
      return false;
    }
    if (isGroup) {
      final comb = combinator;
      if (comb == null || children.isEmpty) {
        return false;
      }
      var sawUnknown = false;
      if (comb == RuleConditionCombinator.and) {
        for (final child in children) {
          final result = child._evaluateNode(context, depth + 1, counter);
          if (result == false) {
            return false;
          }
          if (result == null) {
            sawUnknown = true;
          }
        }
        return sawUnknown ? null : true;
      }
      for (final child in children) {
        final result = child._evaluateNode(context, depth + 1, counter);
        if (result == true) {
          return true;
        }
        if (result == null) {
          sawUnknown = true;
        }
      }
      return sawUnknown ? null : false;
    }
    if (field == null || operator == null) {
      return false;
    }
    return _evaluateLeaf(context);
  }

  bool? _evaluateLeaf(RuleEvaluationContext context) {
    final field = this.field;
    final operator = this.operator;
    if (field == null || operator == null) {
      return false;
    }
    switch (field) {
      case RuleConditionField.batteryLevel:
        return _evalNumeric(context.batteryLevel, operator, value);
      case RuleConditionField.charging:
        return _evalBool(context.charging, operator, value);
      case RuleConditionField.networkType:
        final network = context.network;
        if (network == null) {
          return null;
        }
        if (operator == RuleConditionOperator.inList) {
          final list = _asStringList(value) ?? const <String>[];
          if (list.isEmpty) {
            return false;
          }
          return list.any((item) => network.matchesType(item));
        }
        final match = network.matchesType(_asString(value) ?? '');
        if (operator == RuleConditionOperator.eq) {
          return match;
        }
        if (operator == RuleConditionOperator.neq) {
          return !match;
        }
        return false;
      case RuleConditionField.ssid:
        final ssid = context.ssid ?? context.network?.ssid;
        if (ssid == null) {
          return null;
        }
        return _evalString(ssid, operator, value);
      case RuleConditionField.trustedNetwork:
        final trusted = context.trustedNetwork ?? context.network?.trusted;
        return _evalBool(trusted, operator, value);
      case RuleConditionField.deviceOnline:
        var online = context.deviceOnline;
        if (online == null) {
          final ids = context.connectedPeerIds;
          if (ids != null) {
            final peer = context.peerId?.trim() ?? '';
            online = peer.isEmpty ? ids.isNotEmpty : ids.contains(peer);
          }
        }
        return _evalBool(online, operator, value);
      case RuleConditionField.peerId:
        final peer = context.peerId;
        if (peer == null) {
          return null;
        }
        return _evalString(peer, operator, value);
      case RuleConditionField.timeWindow:
        final minute = context.effectiveMinuteOfDay;
        if (minute == null) {
          return null;
        }
        return _evalTimeWindow(minute, operator, value);
      case RuleConditionField.fileCategory:
        final category = context.file?.category;
        if (category == null) {
          return null;
        }
        return _evalString(category, operator, value);
      case RuleConditionField.filePattern:
        final file = context.file;
        if (file == null) {
          return null;
        }
        return _evalFilePattern(file, operator, value);
      case RuleConditionField.fileSize:
        final file = context.file;
        if (file == null) {
          return null;
        }
        final sizeMb = file.sizeBytes / (1024 * 1024);
        return _evalNumeric(sizeMb, operator, value);
      case RuleConditionField.chatKind:
        final kinds = context.chatKinds;
        if (kinds == null) {
          return null;
        }
        if (operator == RuleConditionOperator.inList) {
          final list = _asStringList(value) ?? const <String>[];
          if (list.isEmpty) {
            return false;
          }
          return list.any((item) => _matchesChatKindCondition(kinds, item));
        }
        final matched = _matchesChatKindCondition(
          kinds,
          _asString(value) ?? '',
        );
        if (operator == RuleConditionOperator.eq) {
          return matched;
        }
        if (operator == RuleConditionOperator.neq) {
          return !matched;
        }
        return false;
      case RuleConditionField.geofenceZone:
        final zone = context.geofenceZoneId;
        if (zone == null) {
          return null;
        }
        return _evalString(zone, operator, value);
      case RuleConditionField.geofenceInside:
        final inside = context.geofenceInside;
        return _evalBool(inside, operator, value);
    }
  }

  static bool? _evalNumeric(
    num? actual,
    RuleConditionOperator operator,
    Object? expected,
  ) {
    if (actual == null) {
      return null;
    }
    if (operator == RuleConditionOperator.inList) {
      final rawList = expected;
      if (rawList is! List) {
        return false;
      }
      for (final item in rawList) {
        final number = _asNum(item);
        if (number != null && actual == number) {
          return true;
        }
      }
      return false;
    }
    final number = _asNum(expected);
    if (number == null) {
      return false;
    }
    switch (operator) {
      case RuleConditionOperator.eq:
        return actual == number;
      case RuleConditionOperator.neq:
        return actual != number;
      case RuleConditionOperator.gt:
        return actual > number;
      case RuleConditionOperator.gte:
        return actual >= number;
      case RuleConditionOperator.lt:
        return actual < number;
      case RuleConditionOperator.lte:
        return actual <= number;
      case RuleConditionOperator.inList:
        return false;
      case RuleConditionOperator.contains:
      case RuleConditionOperator.glob:
        return false;
    }
  }

  static bool? _evalBool(
    bool? actual,
    RuleConditionOperator operator,
    Object? expected,
  ) {
    if (actual == null) {
      return null;
    }
    final wanted = _asBool(expected);
    if (wanted == null) {
      return false;
    }
    if (operator == RuleConditionOperator.eq) {
      return actual == wanted;
    }
    if (operator == RuleConditionOperator.neq) {
      return actual != wanted;
    }
    return false;
  }

  static bool? _evalString(
    String actual,
    RuleConditionOperator operator,
    Object? expected,
  ) {
    final lowerActual = actual.toLowerCase();
    if (operator == RuleConditionOperator.inList) {
      final list = _asStringList(expected);
      if (list == null) {
        return false;
      }
      return list.any((item) => item.trim().toLowerCase() == lowerActual);
    }
    final text = _asString(expected);
    if (text == null) {
      return false;
    }
    final lowerExpected = text.trim().toLowerCase();
    switch (operator) {
      case RuleConditionOperator.eq:
        return lowerActual == lowerExpected;
      case RuleConditionOperator.neq:
        return lowerActual != lowerExpected;
      case RuleConditionOperator.contains:
        return lowerActual.contains(lowerExpected);
      case RuleConditionOperator.glob:
        return ruleGlobMatch(text, actual);
      case RuleConditionOperator.gt:
      case RuleConditionOperator.gte:
      case RuleConditionOperator.lt:
      case RuleConditionOperator.lte:
      case RuleConditionOperator.inList:
        return false;
    }
  }

  static bool? _evalTimeWindow(
    int minuteOfDay,
    RuleConditionOperator operator,
    Object? expected,
  ) {
    bool matchesWindow(String raw) {
      final trimmed = raw.trim();
      final match = _timeWindowPattern.firstMatch(trimmed);
      if (match == null) {
        return false;
      }
      final startParts = trimmed.substring(0, 5).split(':');
      final endParts = trimmed.substring(6).split(':');
      final start = int.parse(startParts[0]) * 60 + int.parse(startParts[1]);
      final end = int.parse(endParts[0]) * 60 + int.parse(endParts[1]);
      return _timeInWindow(minuteOfDay, start, end);
    }

    if (operator == RuleConditionOperator.inList) {
      final list = _asStringList(expected);
      if (list == null) {
        return false;
      }
      return list.any(matchesWindow);
    }
    final text = _asString(expected);
    if (text == null) {
      return false;
    }
    final matched = matchesWindow(text);
    if (operator == RuleConditionOperator.eq) {
      return matched;
    }
    if (operator == RuleConditionOperator.neq) {
      return !matched;
    }
    return false;
  }

  static bool? _evalFilePattern(
    FileRuleContext file,
    RuleConditionOperator operator,
    Object? expected,
  ) {
    final normalizedPath = file.relativePath.replaceAll('\\', '/');
    final fileName = normalizedPath.contains('/')
        ? normalizedPath.substring(normalizedPath.lastIndexOf('/') + 1)
        : normalizedPath;

    bool matchesPattern(String raw) {
      final pattern = raw.trim();
      if (pattern.isEmpty) {
        return false;
      }
      final target = pattern.contains('/') ? normalizedPath : fileName;
      switch (operator) {
        case RuleConditionOperator.eq:
          return target.toLowerCase() == pattern.toLowerCase();
        case RuleConditionOperator.neq:
          return target.toLowerCase() != pattern.toLowerCase();
        case RuleConditionOperator.contains:
          return target.toLowerCase().contains(pattern.toLowerCase());
        case RuleConditionOperator.glob:
          return ruleGlobMatch(pattern, target);
        case RuleConditionOperator.inList:
          return ruleGlobMatch(pattern, target);
        case RuleConditionOperator.gt:
        case RuleConditionOperator.gte:
        case RuleConditionOperator.lt:
        case RuleConditionOperator.lte:
          return false;
      }
    }

    if (operator == RuleConditionOperator.inList) {
      final list = _asStringList(expected);
      if (list == null) {
        return false;
      }
      return list.any(
        (item) =>
            ruleGlobMatch(item, item.contains('/') ? normalizedPath : fileName),
      );
    }
    final text = _asString(expected);
    if (text == null) {
      return false;
    }
    return matchesPattern(text);
  }

  static bool _matchesChatKindCondition(Set<String> kinds, String raw) {
    final value = raw.trim().toLowerCase();
    if (value == 'any') {
      return kinds.isNotEmpty;
    }
    return kinds.contains(value);
  }

  /// Пошаговая трассировка всех узлов условия (для dry-run).
  List<RuleConditionStep> trace(RuleEvaluationContext context) {
    final steps = <RuleConditionStep>[];
    _traceNode(context, 0, <int>[0], steps, '');
    return List<RuleConditionStep>.unmodifiable(steps);
  }

  bool? _traceNode(
    RuleEvaluationContext context,
    int depth,
    List<int> counter,
    List<RuleConditionStep> steps,
    String path,
  ) {
    final nodePath = path.isEmpty ? '1' : path;
    if (depth > maxDepth) {
      steps.add(
        RuleConditionStep(
          path: nodePath,
          label: 'Превышена максимальная глубина условий',
          satisfied: false,
          depth: depth,
        ),
      );
      return false;
    }
    if (counter[0] >= maxNodes) {
      steps.add(
        RuleConditionStep(
          path: nodePath,
          label: 'Слишком много условий',
          satisfied: false,
          depth: depth,
        ),
      );
      return false;
    }
    counter[0]++;
    if (parseError != null) {
      steps.add(
        RuleConditionStep(
          path: nodePath,
          label: parseError!,
          satisfied: false,
          depth: depth,
        ),
      );
      return false;
    }
    if (isGroup) {
      final comb = combinator;
      if (comb == null || children.isEmpty) {
        steps.add(
          RuleConditionStep(
            path: nodePath,
            label: explain(),
            satisfied: false,
            depth: depth,
          ),
        );
        return false;
      }
      final index = steps.length;
      steps.add(
        RuleConditionStep(
          path: nodePath,
          label: explain(),
          satisfied: null,
          depth: depth,
        ),
      );
      final results = <bool?>[];
      for (var i = 0; i < children.length; i++) {
        final childPath = nodePath == '1' && path.isEmpty
            ? '${i + 1}'
            : '$nodePath.${i + 1}';
        results.add(
          children[i]._traceNode(context, depth + 1, counter, steps, childPath),
        );
      }
      bool? combined;
      if (comb == RuleConditionCombinator.and) {
        if (results.any((result) => result == false)) {
          combined = false;
        } else if (results.any((result) => result == null)) {
          combined = null;
        } else {
          combined = true;
        }
      } else {
        if (results.any((result) => result == true)) {
          combined = true;
        } else if (results.any((result) => result == null)) {
          combined = null;
        } else {
          combined = false;
        }
      }
      steps[index] = RuleConditionStep(
        path: nodePath,
        label: steps[index].label,
        satisfied: combined,
        depth: depth,
      );
      return combined;
    }
    final result = _evaluateLeaf(context);
    steps.add(
      RuleConditionStep(
        path: nodePath,
        label: explain(),
        satisfied: result,
        depth: depth,
      ),
    );
    return result;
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
    this.conditionGroup,
    this.geofence,
    this.geofenceInside = true,
    this.chargingConnected = true,
    this.atMinute = -1,
    this.networkType = '',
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

  /// Rules Engine 4.0: дополнительное предусловие (and/or-дерево), которое
  /// проверяется перед выполнением любого действия любого триггера.
  final RuleCondition? conditionGroup;

  /// Геозона без координат: только идентификатор и метка.
  final GeofenceTrigger? geofence;

  /// Для триггера `geofence`: `true` — вход в зону, `false` — выход из зоны.
  final bool geofenceInside;

  /// Для триггера `charging`: `true` — зарядка подключена, `false` — отключена.
  final bool chargingConnected;

  /// Для триггера `timeReached`: время суток в минутах от полуночи
  /// (0–1439), -1 — не задано.
  final int atMinute;

  /// Для сетевых триггеров: `wifi`, `mobile`, `roaming`, `offline`, `any`
  /// или пусто (любая сеть).
  final String networkType;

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
      type == AutomationRuleType.chatEvent ||
      type == AutomationRuleType.charging ||
      type == AutomationRuleType.geofence ||
      type == AutomationRuleType.timeReached;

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
    RuleCondition? conditionGroup,
    GeofenceTrigger? geofence,
    bool clearConditionGroup = false,
    bool clearGeofence = false,
    bool? geofenceInside,
    bool? chargingConnected,
    int? atMinute,
    String? networkType,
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
      conditionGroup: clearConditionGroup
          ? null
          : (conditionGroup ?? this.conditionGroup),
      geofence: clearGeofence ? null : (geofence ?? this.geofence),
      geofenceInside: geofenceInside ?? this.geofenceInside,
      chargingConnected: chargingConnected ?? this.chargingConnected,
      atMinute: atMinute ?? this.atMinute,
      networkType: networkType ?? this.networkType,
    );
  }

  Map<String, dynamic> toJson() {
    final condition = conditionGroup;
    final geo = geofence;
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
      'geofenceInside': geofenceInside,
      'chargingConnected': chargingConnected,
      'atMinute': atMinute,
      'networkType': networkType,
      if (condition != null) 'conditionGroup': condition.toJson(),
      // Геозона сериализуется только как zoneId/zoneLabel (без координат).
      if (geo != null) 'geofence': geo.toJson(),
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
      conditionGroup: _parseRuleConditionGroup(json['conditionGroup']),
      geofence: _parseRuleGeofence(json['geofence']),
      geofenceInside: json['geofenceInside'] != false,
      chargingConnected: json['chargingConnected'] != false,
      atMinute: (json['atMinute'] as num?)?.toInt() ?? -1,
      networkType: _normalizeRuleNetworkType(json['networkType']?.toString()),
    );
  }

  static RuleCondition? _parseRuleConditionGroup(Object? raw) {
    if (raw == null) {
      return null;
    }
    if (raw is Map) {
      return RuleCondition.fromJson(Map<String, dynamic>.from(raw));
    }
    // Битое значение не должно незаметно отключать предусловие (fail-closed).
    return const RuleCondition.invalid('Некорректное условие правила');
  }

  static GeofenceTrigger? _parseRuleGeofence(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    // fromJson читает только zoneId/zoneLabel; lat/lon игнорируются.
    return GeofenceTrigger.fromJson(Map<String, dynamic>.from(raw));
  }

  static String _normalizeRuleNetworkType(String? raw) {
    // Неизвестное значение сохраняем как есть, чтобы валидация его заметила.
    return (raw ?? '').trim().toLowerCase();
  }

  /// Краткое человекочитаемое описание условия.
  String get conditionLabel {
    final base = _baseConditionLabel;
    if (conditionGroup != null) {
      return '$base · условие';
    }
    return base;
  }

  String get _baseConditionLabel {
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
        final parts = <String>[];
        final pattern = ssidPattern.trim();
        if (pattern.isNotEmpty) {
          parts.add('SSID: $pattern');
        }
        final typeText = networkType.trim().toLowerCase();
        if (typeText.isNotEmpty && typeText != 'any') {
          parts.add(_networkTypeLabel(typeText));
        }
        if (requireTrusted) {
          parts.add('только доверенные сети');
        }
        return parts.isEmpty ? 'любая сеть' : parts.join(' · ');
      case AutomationRuleType.charging:
        return chargingConnected ? 'зарядка подключена' : 'зарядка отключена';
      case AutomationRuleType.geofence:
        final zone = geofence;
        if (zone == null || zone.zoneId.trim().isEmpty) {
          return 'геозона не задана';
        }
        return geofenceInside
            ? 'вход в зону «${zone.displayLabel}»'
            : 'выход из зоны «${zone.displayLabel}»';
      case AutomationRuleType.timeReached:
        final minute = atMinute;
        if (minute < 0 || minute > 1439) {
          return 'время не задано';
        }
        final days = <String>[];
        const names = <String>['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Вс'];
        for (var i = 0; i < 7; i++) {
          if ((daysMask & (1 << i)) != 0) {
            days.add(names[i]);
          }
        }
        final dayText = days.length == 7 ? 'ежедневно' : days.join(', ');
        return '$dayText · ${formatMinuteOfDay(minute)}';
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

String _networkTypeLabel(String raw) {
  switch (raw.trim().toLowerCase()) {
    case 'wifi':
      return 'Wi-Fi';
    case 'mobile':
      return 'мобильная сеть';
    case 'roaming':
      return 'роуминг';
    case 'offline':
      return 'офлайн';
    case 'any':
      return 'любая сеть';
    default:
      return raw.trim();
  }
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
    if (trimmed.length > maxCronExpressionLength) {
      throw const FormatException(
        'Cron-выражение слишком длинное (максимум 128 символов)',
      );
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
    this.networkType = '',
  });

  final int weekday;
  final int minuteOfDay;
  final String ssid;
  final bool trustedNetwork;
  final bool charging;
  final int batteryLevel;

  /// Тип сети (`wifi`, `mobile`, `roaming`, `offline`, `any` или пусто).
  final String networkType;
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

/// Контекст вычисления условий [RuleCondition] для события, dry-run и
/// правил автосинхронизации/фильтров.
class RuleEvaluationContext {
  const RuleEvaluationContext({
    this.nowLocal,
    this.minuteOfDay,
    this.weekday,
    this.batteryLevel,
    this.charging,
    this.network,
    this.ssid,
    this.trustedNetwork,
    this.deviceOnline,
    this.peerId,
    this.connectedPeerIds,
    this.file,
    this.chatKinds,
    this.geofenceZoneId,
    this.geofenceInside,
  });

  final DateTime? nowLocal;

  /// Минуты от полуночи (если [nowLocal] не задан).
  final int? minuteOfDay;

  /// День недели 1–7 (если [nowLocal] не задан).
  final int? weekday;

  final int? batteryLevel;
  final bool? charging;
  final NetworkState? network;
  final String? ssid;
  final bool? trustedNetwork;
  final bool? deviceOnline;
  final String? peerId;
  final Set<String>? connectedPeerIds;
  final FileRuleContext? file;

  /// Типы сообщения чата (`text`, `attachment`, `voice`, `group`).
  final Set<String>? chatKinds;

  /// Текущая/событийная зона (только идентификатор, без координат).
  final String? geofenceZoneId;
  final bool? geofenceInside;

  int? get effectiveMinuteOfDay {
    if (minuteOfDay != null) {
      return minuteOfDay;
    }
    final now = nowLocal;
    if (now == null) {
      return null;
    }
    return now.hour * 60 + now.minute;
  }

  int? get effectiveWeekday {
    if (weekday != null) {
      return weekday;
    }
    return nowLocal?.weekday;
  }

  RuleEvaluationContext copyWith({
    DateTime? nowLocal,
    int? minuteOfDay,
    int? weekday,
    int? batteryLevel,
    bool? charging,
    NetworkState? network,
    String? ssid,
    bool? trustedNetwork,
    bool? deviceOnline,
    String? peerId,
    Set<String>? connectedPeerIds,
    FileRuleContext? file,
    Set<String>? chatKinds,
    String? geofenceZoneId,
    bool? geofenceInside,
  }) {
    return RuleEvaluationContext(
      nowLocal: nowLocal ?? this.nowLocal,
      minuteOfDay: minuteOfDay ?? this.minuteOfDay,
      weekday: weekday ?? this.weekday,
      batteryLevel: batteryLevel ?? this.batteryLevel,
      charging: charging ?? this.charging,
      network: network ?? this.network,
      ssid: ssid ?? this.ssid,
      trustedNetwork: trustedNetwork ?? this.trustedNetwork,
      deviceOnline: deviceOnline ?? this.deviceOnline,
      peerId: peerId ?? this.peerId,
      connectedPeerIds: connectedPeerIds ?? this.connectedPeerIds,
      file: file ?? this.file,
      chatKinds: chatKinds ?? this.chatKinds,
      geofenceZoneId: geofenceZoneId ?? this.geofenceZoneId,
      geofenceInside: geofenceInside ?? this.geofenceInside,
    );
  }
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

/// Ошибка валидации/лимитов правил (понятный текст на русском).
class RuleValidationException implements Exception {
  const RuleValidationException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Максимум правил в списке.
const int maxAutomationRules = 200;
const int maxRuleIdLength = 128;
const int maxRuleNameLength = 200;
const int maxRuleMessageLength = 2000;
const int maxRulePatternLength = 512;
const int maxRuleSsidPatternLength = 256;
const int maxRuleDevicePatternLength = 256;
const int maxRuleScriptPathLength = 1024;
const int maxRuleScriptArgsLength = 1024;
const int maxCronExpressionLength = 128;
const int maxRuleChatEventKindLength = 32;
const int maxRulePlatformLength = 32;
const int maxRuleCategoryLength = 64;
const int maxRulesJsonBytes = 512 * 1024;

const Set<String> _allowedRuleNetworkTypes = <String>{
  '',
  'wifi',
  'mobile',
  'roaming',
  'offline',
  'any',
};

/// Проверяет лимиты полей и условия одного правила перед сохранением.
String? validateAutomationRuleForStorage(AutomationRule rule) {
  if (rule.id.length > maxRuleIdLength) {
    return 'ID правила слишком длинный (максимум $maxRuleIdLength символов)';
  }
  if (rule.name.length > maxRuleNameLength) {
    return 'Название правила слишком длинное (максимум $maxRuleNameLength символов)';
  }
  if (rule.message.length > maxRuleMessageLength) {
    return 'Текст правила слишком длинный (максимум $maxRuleMessageLength символов)';
  }
  if (rule.pattern.length > maxRulePatternLength) {
    return 'Маска файла слишком длинная (максимум $maxRulePatternLength символов)';
  }
  if (rule.ssidPattern.length > maxRuleSsidPatternLength) {
    return 'Маска SSID слишком длинная (максимум $maxRuleSsidPatternLength символов)';
  }
  if (rule.devicePattern.length > maxRuleDevicePatternLength) {
    return 'Маска устройства слишком длинная (максимум $maxRuleDevicePatternLength символов)';
  }
  if (rule.scriptPath.length > maxRuleScriptPathLength) {
    return 'Путь к скрипту слишком длинный (максимум $maxRuleScriptPathLength символов)';
  }
  if (rule.scriptArgs.length > maxRuleScriptArgsLength) {
    return 'Аргументы скрипта слишком длинные (максимум $maxRuleScriptArgsLength символов)';
  }
  if (rule.cronExpression.length > maxCronExpressionLength) {
    return 'Cron-выражение слишком длинное (максимум $maxCronExpressionLength символов)';
  }
  if (rule.chatEventKind.length > maxRuleChatEventKindLength) {
    return 'Тип события чата слишком длинный';
  }
  if (rule.platform.length > maxRulePlatformLength) {
    return 'Платформа слишком длинная';
  }
  if (rule.category.length > maxRuleCategoryLength) {
    return 'Категория файла слишком длинная';
  }
  if (rule.webhookUrl.length > maxWebhookUrlLength) {
    return 'URL webhook слишком длинный (максимум $maxWebhookUrlLength символов)';
  }
  if (rule.atMinute < -1 || rule.atMinute > 1439) {
    return 'Время срабатывания должно быть в пределах 00:00–23:59';
  }
  final type = rule.networkType.trim().toLowerCase();
  if (!_allowedRuleNetworkTypes.contains(type)) {
    return 'Неизвестный тип сети в правиле: «${rule.networkType}»';
  }
  final geo = rule.geofence;
  if (geo != null) {
    final geoError = geo.validate();
    if (geoError != null) {
      return geoError;
    }
  } else if (rule.type == AutomationRuleType.geofence) {
    return 'Для правила геозоны не задана зона';
  }
  final conditionError = RuleCondition.validate(rule.conditionGroup);
  if (conditionError != null) {
    return 'Некорректное условие правила: $conditionError';
  }
  return null;
}

/// Проверяет список правил перед сохранением (лимит количества, полей и
/// размера JSON).
String? validateAutomationRulesForStorage(List<AutomationRule> rules) {
  if (rules.length > maxAutomationRules) {
    return 'Слишком много правил: ${rules.length} '
        '(максимум $maxAutomationRules)';
  }
  for (var i = 0; i < rules.length; i++) {
    final error = validateAutomationRuleForStorage(rules[i]);
    if (error != null) {
      final label = rules[i].name.trim().isEmpty
          ? 'правило #${i + 1}'
          : '«${rules[i].name.trim()}»';
      return 'Ошибка в правиле $label: $error';
    }
  }
  final encoded = canonicalJsonEncode(
    rules.map((rule) => rule.toJson()).toList(growable: false),
  );
  if (utf8.encode(encoded).length > maxRulesJsonBytes) {
    return 'Слишком большой размер правил (максимум 512 КБ)';
  }
  return null;
}

/// Движок правил: хранение, сериализация и применение.
class RulesEngine {
  RulesEngine({
    required AppDatabase db,
    DateTime Function()? clock,
    RuleRevisionStore? revisionStore,
  }) : _db = db,
       _clock = clock ?? DateTime.now {
    _revisionStore = revisionStore ?? RuleRevisionStore(db: _db, clock: _clock);
  }

  final AppDatabase _db;
  final DateTime Function() _clock;
  late final RuleRevisionStore _revisionStore;

  /// Максимум правил в списке.
  static const int maxRules = maxAutomationRules;

  /// Максимальный размер JSON правил (байт).
  static const int maxRulesJsonBytesLimit = maxRulesJsonBytes;

  /// Максимум записей истории срабатываний.
  static const int maxHistoryEntries = 100;

  /// Максимальная длина сообщения в записи истории.
  static const int maxHistoryMessageLength = 200;

  /// Очередь записи истории, чтобы параллельные события не теряли записи.
  Future<void> _historyChain = Future<void>.value();

  /// Хранилище ревизий/подписей правил.
  RuleRevisionStore get revisionStore => _revisionStore;

  /// Подключает внешние функции подписи/проверки Ed25519 (например, из
  /// CryptoService) без изменения конструктора движка.
  void attachRevisionSigner({
    required RuleRevisionSigner signer,
    required RuleRevisionVerifier verifier,
  }) {
    _revisionStore.attachSigner(signer: signer, verifier: verifier);
  }

  /// Подключает подпись/проверку через [CryptoService] (ключ устройства).
  void attachCryptoRevisionSigner(CryptoService crypto) {
    _revisionStore.attachCryptoSigner(crypto);
  }

  /// Список ревизий правил (новые первыми, не более 50).
  Future<List<RuleRevision>> listRevisions() => _revisionStore.listRevisions();

  /// Проверка контрольной суммы и подписи ревизии.
  Future<RuleRevisionVerification> verifyRevision(String id) =>
      _revisionStore.verifyRevision(id);

  /// Откат к ревизии [id] с созданием новой ревизии (`rollbackOf`).
  Future<RuleRollbackResult> rollbackRevision(String id) =>
      _revisionStore.rollbackRevision(id);

  /// Загружает правила из KeyValueStore.
  Future<List<AutomationRule>> loadRules() async {
    final raw = await _db.getKv(KvKeys.automationRules);
    if (raw == null || raw.trim().isEmpty) {
      return const <AutomationRule>[];
    }
    if (utf8.encode(raw).length > maxRulesJsonBytes) {
      return const <AutomationRule>[];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        return const <AutomationRule>[];
      }
      final rules = <AutomationRule>[];
      for (final item in decoded) {
        if (rules.length >= maxAutomationRules) {
          break;
        }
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

  /// Сохраняет полный список правил и создаёт подписанную/неподписанную
  /// ревизию в [revisionStore].
  Future<void> saveRules(List<AutomationRule> rules, {String? rollbackOf}) {
    return saveRulesWithRevision(rules, rollbackOf: rollbackOf);
  }

  /// Сохраняет правила с проверкой лимитов и записью ревизии.
  Future<void> saveRulesWithRevision(
    List<AutomationRule> rules, {
    String? rollbackOf,
  }) async {
    final error = validateAutomationRulesForStorage(rules);
    if (error != null) {
      throw RuleValidationException(error);
    }
    await _revisionStore.saveRulesWithRevision(rules, rollbackOf: rollbackOf);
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
      // Rules Engine 4.0: зарядка, наступление времени и мобильная сеть.
      AutomationRule(
        id: 'tpl-v4-charging-notify',
        name: 'Уведомить о подключении зарядки',
        type: AutomationRuleType.charging,
        action: AutomationRuleAction.notify,
        chargingConnected: true,
        message: 'Зарядка подключена',
      ),
      AutomationRule(
        id: 'tpl-v4-time-morning',
        name: 'Утреннее уведомление по времени',
        type: AutomationRuleType.timeReached,
        action: AutomationRuleAction.notify,
        atMinute: 9 * 60,
        daysMask: 0x1f,
        message: 'Доброе утро!',
      ),
      AutomationRule(
        id: 'tpl-v4-mobile-sync',
        name: 'Синхронизировать в мобильной сети',
        type: AutomationRuleType.networkChanged,
        action: AutomationRuleAction.syncNow,
        networkType: 'mobile',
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
        // Событийные триггеры Rules Engine 3.0/4.0 не влияют на автосинхронизацию.
        AutomationRuleType.deviceConnected => false,
        AutomationRuleType.networkChanged => false,
        AutomationRuleType.syncCompleted => false,
        AutomationRuleType.cron => false,
        AutomationRuleType.chatEvent => false,
        AutomationRuleType.charging => false,
        AutomationRuleType.geofence => false,
        AutomationRuleType.timeReached => false,
      };
      if (!matches) {
        continue;
      }
      if (!_syncConditionPasses(rule, ctx)) {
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

  NetworkState? _networkFromSyncContext(SyncRuleContext ctx) {
    final type = ctx.networkType.trim().toLowerCase();
    switch (type) {
      case 'wifi':
        return NetworkState.wifi(ssid: ctx.ssid, trusted: ctx.trustedNetwork);
      case 'mobile':
        return NetworkState.mobile(ssid: ctx.ssid, trusted: ctx.trustedNetwork);
      case 'roaming':
        return NetworkState.mobile(
          ssid: ctx.ssid,
          roaming: true,
          trusted: ctx.trustedNetwork,
        );
      case 'offline':
        return const NetworkState.offline();
      default:
        return null;
    }
  }

  bool _syncConditionPasses(AutomationRule rule, SyncRuleContext ctx) {
    final condition = rule.conditionGroup;
    if (condition == null) {
      return true;
    }
    final context = RuleEvaluationContext(
      minuteOfDay: ctx.minuteOfDay,
      weekday: ctx.weekday,
      batteryLevel: ctx.batteryLevel,
      charging: ctx.charging,
      network: _networkFromSyncContext(ctx),
      ssid: ctx.ssid,
      trustedNetwork: ctx.trustedNetwork,
    );
    return condition.evaluate(context) == true;
  }

  bool _syncNetworkTypeMatches(AutomationRule rule, SyncRuleContext ctx) {
    final wanted = rule.networkType.trim().toLowerCase();
    if (wanted.isEmpty || wanted == 'any') {
      return true;
    }
    final actual = ctx.networkType.trim().toLowerCase();
    if (actual.isEmpty) {
      return false;
    }
    if (wanted == 'mobile') {
      return actual == 'mobile' || actual == 'roaming';
    }
    if (wanted == 'roaming') {
      return actual == 'roaming';
    }
    return actual == wanted;
  }

  bool _matchesNetwork(AutomationRule rule, SyncRuleContext ctx) {
    final pattern = rule.ssidPattern.trim();
    final typeSet =
        rule.networkType.trim().isNotEmpty &&
        rule.networkType.trim().toLowerCase() != 'any';
    final typeMatches = _syncNetworkTypeMatches(rule, ctx);
    if (rule.action == AutomationRuleAction.allow) {
      // Разрешающее правило срабатывает, когда сеть удовлетворяет условиям
      // (например, «Офис» при SSID Office*).
      if (rule.requireTrusted && !ctx.trustedNetwork) {
        return false;
      }
      if (pattern.isNotEmpty && !ruleGlobMatch(pattern, ctx.ssid)) {
        return false;
      }
      if (typeSet && !typeMatches) {
        return false;
      }
      return rule.requireTrusted || pattern.isNotEmpty || typeSet;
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
    if (typeSet) {
      hasRequirement = true;
      if (!typeMatches) {
        violated = true;
      }
    }
    return hasRequirement && violated;
  }

  RuleEvaluationContext _fileConditionContext(FileRuleContext ctx) {
    return RuleEvaluationContext(file: ctx, peerId: ctx.peerName, ssid: null);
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
      if (rule.conditionGroup != null &&
          rule.conditionGroup!.evaluate(_fileConditionContext(ctx)) != true) {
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
      if (rule.conditionGroup != null &&
          rule.conditionGroup!.evaluate(_fileConditionContext(ctx)) != true) {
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
