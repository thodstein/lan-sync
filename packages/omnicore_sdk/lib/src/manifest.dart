/// OmniCore Module SDK: манифест модуля, уровни приватности и режимы хоста.
library;

import 'dart:convert';

/// Уровень приватности обработки данных (Privacy Gate).
enum PrivacyLevel {
  strictLocal('STRICT_LOCAL'),
  sanitizedCloud('SANITIZED_CLOUD'),
  fullCloud('FULL_CLOUD');

  const PrivacyLevel(this.wireName);

  /// Каноническое строковое значение для JSON/манифеста.
  final String wireName;

  /// Строгий разбор без регистронезависимых/частичных совпадений.
  static PrivacyLevel parse(String raw) {
    for (final value in values) {
      if (value.wireName == raw) {
        return value;
      }
    }
    throw FormatException('Неизвестный PrivacyLevel: $raw');
  }
}

/// Слот запроса AI-ресурсов (VRAM/очередь инференса).
enum AiSlotRequest {
  p0Foreground('P0_FOREGROUND', 0),
  p1Interactive('P1_INTERACTIVE', 1),
  p2Background('P2_BACKGROUND', 2);

  const AiSlotRequest(this.wireName, this.priority);

  final String wireName;

  /// Меньше — важнее (P0 — foreground, P2 — background).
  final int priority;

  static AiSlotRequest parse(String raw) {
    for (final value in values) {
      if (value.wireName == raw) {
        return value;
      }
    }
    throw FormatException('Неизвестный AiSlotRequest: $raw');
  }
}

/// Режим работы модуля: внутри OmniCore-хоста или автономно (Standalone).
enum ModuleHostMode {
  omniCoreHost('omnicore_host'),
  standalone('standalone');

  const ModuleHostMode(this.wireName);

  final String wireName;

  bool get isHostMode => this == ModuleHostMode.omniCoreHost;

  static ModuleHostMode parse(String raw) {
    for (final value in values) {
      if (value.wireName == raw) {
        return value;
      }
    }
    throw FormatException('Неизвестный ModuleHostMode: $raw');
  }
}

/// Канонические значения манифеста LAN Sync.
class LanSyncManifestDefaults {
  const LanSyncManifestDefaults._();

  static const String moduleId = 'lansync';
  static const String cryptoNamespace = 'lansync';
  static const String version = '2.0.0';
  static const List<String> telegramTopics = <String>[
    '#inbox_media',
    '#index_sync',
    '#on_demand',
    '#control',
    '#ai_chat',
  ];
  static const List<String> sensitiveCategories = <String>[
    'Документы',
    'Личное',
    'Семья',
  ];
  static const String regularPhotoCategory = 'Обычные фото';
  static const Map<String, PrivacyLevel> privacyDefault =
      <String, PrivacyLevel>{
        'Документы': PrivacyLevel.strictLocal,
        'Личное': PrivacyLevel.strictLocal,
        'Семья': PrivacyLevel.strictLocal,
        'Обычные фото': PrivacyLevel.sanitizedCloud,
      };
  static const AiSlotRequest aiSlotRequest = AiSlotRequest.p2Background;
  static const List<String> capabilities = <String>[
    'offline_cache',
    'media_server',
    'power_management',
    'telegram_bridge',
    'hybrid_ai',
    'voice_assistant',
  ];
}

/// Манифест модуля OmniCore с жёсткой JSON-валидацией.
///
/// Строгий разбор отклоняет неизвестные/пропущенные поля, неверные типы,
/// неизвестные enum-значения, дубликаты и недопустимые идентификаторы.
class ModuleManifest {
  ModuleManifest({
    required this.moduleId,
    required this.cryptoNamespace,
    required List<String> telegramTopics,
    required Map<String, PrivacyLevel> privacyDefault,
    required this.aiSlotRequest,
    required this.version,
    required List<String> capabilities,
  }) : telegramTopics = List<String>.unmodifiable(telegramTopics),
       privacyDefault = Map<String, PrivacyLevel>.unmodifiable(privacyDefault),
       capabilities = List<String>.unmodifiable(capabilities);

  /// Канонический манифест LAN Sync v2.0.
  factory ModuleManifest.lanSync() {
    return ModuleManifest(
      moduleId: LanSyncManifestDefaults.moduleId,
      cryptoNamespace: LanSyncManifestDefaults.cryptoNamespace,
      telegramTopics: LanSyncManifestDefaults.telegramTopics,
      privacyDefault: LanSyncManifestDefaults.privacyDefault,
      aiSlotRequest: LanSyncManifestDefaults.aiSlotRequest,
      version: LanSyncManifestDefaults.version,
      capabilities: LanSyncManifestDefaults.capabilities,
    );
  }

  static const Set<String> jsonKeys = <String>{
    'moduleId',
    'cryptoNamespace',
    'telegramTopics',
    'privacyDefault',
    'aiSlotRequest',
    'version',
    'capabilities',
  };

  static final RegExp _idPattern = RegExp(r'^[a-z][a-z0-9_]{1,31}$');
  static final RegExp _topicPattern = RegExp(r'^#[a-z][a-z0-9_]{0,31}$');
  static final RegExp _versionPattern = RegExp(
    r'^\d+\.\d+\.\d+(?:[-+][0-9A-Za-z.-]+)?$',
  );
  static final RegExp _capabilityPattern = RegExp(r'^[a-z][a-z0-9_.-]{0,47}$');

  final String moduleId;
  final String cryptoNamespace;
  final List<String> telegramTopics;
  final Map<String, PrivacyLevel> privacyDefault;
  final AiSlotRequest aiSlotRequest;
  final String version;
  final List<String> capabilities;

  /// Список нарушений (пустой — манифест валиден).
  List<String> validate() {
    final errors = <String>[];
    if (!_idPattern.hasMatch(moduleId)) {
      errors.add('moduleId должен соответствовать ^[a-z][a-z0-9_]{1,31}\$');
    }
    if (!_idPattern.hasMatch(cryptoNamespace)) {
      errors.add(
        'cryptoNamespace должен соответствовать ^[a-z][a-z0-9_]{1,31}\$',
      );
    }
    if (telegramTopics.isEmpty) {
      errors.add('telegramTopics не может быть пустым');
    }
    final seenTopics = <String>{};
    for (final topic in telegramTopics) {
      if (!_topicPattern.hasMatch(topic)) {
        errors.add('Некорректный Telegram-топик: "$topic"');
      }
      if (!seenTopics.add(topic)) {
        errors.add('Дубликат Telegram-топика: "$topic"');
      }
    }
    if (privacyDefault.isEmpty) {
      errors.add('privacyDefault не может быть пустым');
    }
    for (final entry in privacyDefault.entries) {
      final key = entry.key;
      if (key.trim().isEmpty ||
          key.length > 64 ||
          key.codeUnits.any((unit) => unit < 0x20)) {
        errors.add('Некорректная категория privacyDefault: "$key"');
      }
    }
    if (!_versionPattern.hasMatch(version)) {
      errors.add('version должна быть в формате semver: "$version"');
    }
    if (capabilities.isEmpty) {
      errors.add('capabilities не может быть пустым');
    }
    final seenCapabilities = <String>{};
    for (final capability in capabilities) {
      if (!_capabilityPattern.hasMatch(capability)) {
        errors.add('Некорректная возможность модуля: "$capability"');
      }
      if (!seenCapabilities.add(capability)) {
        errors.add('Дубликат возможности модуля: "$capability"');
      }
    }
    return List<String>.unmodifiable(errors);
  }

  /// Бросает [FormatException], если манифест невалиден.
  void ensureValid() {
    final errors = validate();
    if (errors.isNotEmpty) {
      throw FormatException('Невалидный ModuleManifest: ${errors.join('; ')}');
    }
  }

  bool get isValid => validate().isEmpty;

  Map<String, Object?> toJson() {
    ensureValid();
    return <String, Object?>{
      'moduleId': moduleId,
      'cryptoNamespace': cryptoNamespace,
      'telegramTopics': List<String>.from(telegramTopics),
      'privacyDefault': <String, Object?>{
        for (final entry in privacyDefault.entries)
          entry.key: entry.value.wireName,
      },
      'aiSlotRequest': aiSlotRequest.wireName,
      'version': version,
      'capabilities': List<String>.from(capabilities),
    };
  }

  /// Строгий разбор JSON-объекта манифеста.
  factory ModuleManifest.fromJson(Map<String, Object?> json) {
    final keys = json.keys.toSet();
    final unknown = keys.difference(jsonKeys);
    if (unknown.isNotEmpty) {
      throw FormatException(
        'Неизвестные поля ModuleManifest: ${unknown.join(', ')}',
      );
    }
    final missing = jsonKeys.difference(keys);
    if (missing.isNotEmpty) {
      throw FormatException(
        'Отсутствуют обязательные поля ModuleManifest: ${missing.join(', ')}',
      );
    }

    final moduleId = json['moduleId'];
    final cryptoNamespace = json['cryptoNamespace'];
    final topicsRaw = json['telegramTopics'];
    final privacyRaw = json['privacyDefault'];
    final slotRaw = json['aiSlotRequest'];
    final version = json['version'];
    final capabilitiesRaw = json['capabilities'];

    if (moduleId is! String) {
      throw const FormatException('moduleId должен быть строкой');
    }
    if (cryptoNamespace is! String) {
      throw const FormatException('cryptoNamespace должен быть строкой');
    }
    if (topicsRaw is! List) {
      throw const FormatException('telegramTopics должен быть массивом');
    }
    final topics = <String>[];
    for (final item in topicsRaw) {
      if (item is! String) {
        throw const FormatException(
          'Элементы telegramTopics должны быть строками',
        );
      }
      topics.add(item);
    }
    if (privacyRaw is! Map) {
      throw const FormatException('privacyDefault должен быть объектом');
    }
    final privacy = <String, PrivacyLevel>{};
    for (final entry in privacyRaw.entries) {
      final key = entry.key;
      if (key is! String) {
        throw const FormatException(
          'Ключи privacyDefault должны быть строками',
        );
      }
      final value = entry.value;
      if (value is! String) {
        throw FormatException(
          'Уровень privacyDefault для "$key" должен быть строкой',
        );
      }
      privacy[key] = PrivacyLevel.parse(value);
    }
    if (slotRaw is! String) {
      throw const FormatException('aiSlotRequest должен быть строкой');
    }
    final slot = AiSlotRequest.parse(slotRaw);
    if (version is! String) {
      throw const FormatException('version должен быть строкой');
    }
    if (capabilitiesRaw is! List) {
      throw const FormatException('capabilities должен быть массивом');
    }
    final capabilities = <String>[];
    for (final item in capabilitiesRaw) {
      if (item is! String) {
        throw const FormatException(
          'Элементы capabilities должны быть строками',
        );
      }
      capabilities.add(item);
    }

    final manifest = ModuleManifest(
      moduleId: moduleId,
      cryptoNamespace: cryptoNamespace,
      telegramTopics: topics,
      privacyDefault: privacy,
      aiSlotRequest: slot,
      version: version,
      capabilities: capabilities,
    );
    manifest.ensureValid();
    return manifest;
  }

  String toJsonString() => _encodeJson(toJson());

  /// Строгий разбор JSON-строки (UTF-8/JSON-ошибки → [FormatException]).
  factory ModuleManifest.fromJsonString(String raw) {
    final decoded = _decodeJsonStrict(raw);
    if (decoded is! Map) {
      throw const FormatException('ModuleManifest JSON должен быть объектом');
    }
    final map = <String, Object?>{};
    for (final entry in decoded.entries) {
      if (entry.key is! String) {
        throw const FormatException(
          'Ключи ModuleManifest должны быть строками',
        );
      }
      map[entry.key as String] = entry.value;
    }
    return ModuleManifest.fromJson(map);
  }

  @override
  String toString() => 'ModuleManifest($moduleId@$version)';

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    if (other is! ModuleManifest) {
      return false;
    }
    if (other.moduleId != moduleId ||
        other.cryptoNamespace != cryptoNamespace ||
        other.aiSlotRequest != aiSlotRequest ||
        other.version != version) {
      return false;
    }
    if (!_listEquals(other.telegramTopics, telegramTopics) ||
        !_listEquals(other.capabilities, capabilities)) {
      return false;
    }
    if (other.privacyDefault.length != privacyDefault.length) {
      return false;
    }
    for (final entry in privacyDefault.entries) {
      if (other.privacyDefault[entry.key] != entry.value) {
        return false;
      }
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
    moduleId,
    cryptoNamespace,
    aiSlotRequest,
    version,
    Object.hashAll(telegramTopics),
    Object.hashAll(capabilities),
    Object.hashAll(
      privacyDefault.entries.map((e) => Object.hash(e.key, e.value)),
    ),
  );
}

bool _listEquals<T>(List<T> a, List<T> b) {
  if (a.length != b.length) {
    return false;
  }
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) {
      return false;
    }
  }
  return true;
}

Object? _decodeJsonStrict(String raw) {
  try {
    return jsonDecode(raw);
  } on FormatException {
    rethrow;
  } catch (error) {
    throw FormatException('Некорректный JSON: $error');
  }
}

String _encodeJson(Object? value) => jsonEncode(value);
