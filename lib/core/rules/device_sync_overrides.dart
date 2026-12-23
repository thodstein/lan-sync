/// Per-device переопределения правил синхронизации по категориям.
///
/// Хранятся в KeyValueStore (`KvKeys.deviceSyncOverrides`) в виде JSON:
/// `{deviceId: {category: {enabled?, direction?}}}`. Переопределения
/// применяются поверх глобальных правил синхронизации для конкретного
/// сопряжённого устройства.
library;

import 'dart:convert';

import '../database/app_database.dart';

/// Переопределение категории для одного устройства.
///
/// `null` в поле означает «не переопределено» — берётся значение глобального
/// правила синхронизации.
class DeviceCategoryOverride {
  const DeviceCategoryOverride({this.enabled, this.direction});

  /// Включена ли категория для устройства (`null` — как в общем правиле).
  final bool? enabled;

  /// Направление синхронизации: pcToPhone / phoneToPc / bidirectional
  /// (`null` — как в общем правиле).
  final String? direction;

  bool get isEmpty =>
      enabled == null && (direction == null || direction!.isEmpty);

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      if (enabled != null) 'enabled': enabled,
      if (direction != null && direction!.isNotEmpty) 'direction': direction,
    };
  }

  factory DeviceCategoryOverride.fromJson(Map<String, dynamic> json) {
    final rawEnabled = json['enabled'];
    final rawDirection = json['direction'];
    final directionText = rawDirection is String ? rawDirection.trim() : '';
    return DeviceCategoryOverride(
      enabled: rawEnabled is bool ? rawEnabled : null,
      direction: directionText.isEmpty ? null : directionText,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is DeviceCategoryOverride &&
            other.enabled == enabled &&
            other.direction == direction;
  }

  @override
  int get hashCode => Object.hash(enabled, direction);

  @override
  String toString() =>
      'DeviceCategoryOverride(enabled: $enabled, direction: $direction)';
}

/// Хранилище и применение per-device переопределений категорий.
class DeviceSyncOverrides {
  DeviceSyncOverrides._();

  /// Загружает все переопределения. Повреждённый JSON возвращает пустую карту.
  static Future<Map<String, Map<String, DeviceCategoryOverride>>> load(
    AppDatabase db,
  ) async {
    final raw = await db.getKv(KvKeys.deviceSyncOverrides);
    if (raw == null || raw.trim().isEmpty) {
      return <String, Map<String, DeviceCategoryOverride>>{};
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return <String, Map<String, DeviceCategoryOverride>>{};
      }
      final result = <String, Map<String, DeviceCategoryOverride>>{};
      decoded.forEach((deviceKey, categoriesRaw) {
        final deviceId = '$deviceKey'.trim();
        if (deviceId.isEmpty || categoriesRaw is! Map) {
          return;
        }
        final categories = <String, DeviceCategoryOverride>{};
        categoriesRaw.forEach((categoryKey, overrideRaw) {
          final category = '$categoryKey'.trim();
          if (category.isEmpty || overrideRaw is! Map) {
            return;
          }
          try {
            final override = DeviceCategoryOverride.fromJson(
              Map<String, dynamic>.from(overrideRaw),
            );
            if (!override.isEmpty) {
              categories[category] = override;
            }
          } catch (_) {
            // Повреждённая запись категории пропускается.
          }
        });
        if (categories.isNotEmpty) {
          result[deviceId] = categories;
        }
      });
      return result;
    } catch (_) {
      // Битый JSON — считаем, что переопределений нет.
      return <String, Map<String, DeviceCategoryOverride>>{};
    }
  }

  static Future<void> _save(
    AppDatabase db,
    Map<String, Map<String, DeviceCategoryOverride>> overrides,
  ) async {
    final payload = <String, dynamic>{};
    overrides.forEach((deviceId, categories) {
      if (deviceId.trim().isEmpty || categories.isEmpty) {
        return;
      }
      final encodedCategories = <String, dynamic>{};
      categories.forEach((category, override) {
        if (category.trim().isEmpty || override.isEmpty) {
          return;
        }
        encodedCategories[category] = override.toJson();
      });
      if (encodedCategories.isNotEmpty) {
        payload[deviceId] = encodedCategories;
      }
    });
    if (payload.isEmpty) {
      await db.removeKv(KvKeys.deviceSyncOverrides);
      return;
    }
    await db.setKv(KvKeys.deviceSyncOverrides, jsonEncode(payload));
  }

  /// Устанавливает/обновляет переопределение категории для устройства.
  ///
  /// Непустые [enabled]/[direction] перезаписывают соответствующие поля,
  /// `null` сохраняет прежнее значение поля. Если оба аргумента `null`,
  /// запись категории удаляется; пустая карта устройства тоже удаляется.
  static Future<void> setOverride(
    AppDatabase db,
    String deviceId,
    String category, {
    bool? enabled,
    String? direction,
  }) async {
    final device = deviceId.trim();
    final cat = category.trim();
    if (device.isEmpty || cat.isEmpty) {
      return;
    }
    final overrides = await load(db);
    final deviceMap = overrides.putIfAbsent(
      device,
      () => <String, DeviceCategoryOverride>{},
    );
    if (enabled == null && direction == null) {
      deviceMap.remove(cat);
      if (deviceMap.isEmpty) {
        overrides.remove(device);
      }
      await _save(db, overrides);
      return;
    }
    final existing = deviceMap[cat];
    final normalizedDirection = direction?.trim();
    final next = DeviceCategoryOverride(
      enabled: enabled ?? existing?.enabled,
      direction: (normalizedDirection == null || normalizedDirection.isEmpty)
          ? existing?.direction
          : normalizedDirection,
    );
    if (next.isEmpty) {
      deviceMap.remove(cat);
    } else {
      deviceMap[cat] = next;
    }
    if (deviceMap.isEmpty) {
      overrides.remove(device);
    }
    await _save(db, overrides);
  }

  /// Удаляет переопределение одной категории устройства.
  static Future<void> clearOverride(
    AppDatabase db,
    String deviceId,
    String category,
  ) async {
    final device = deviceId.trim();
    final cat = category.trim();
    if (device.isEmpty || cat.isEmpty) {
      return;
    }
    final overrides = await load(db);
    final deviceMap = overrides[device];
    if (deviceMap == null) {
      return;
    }
    deviceMap.remove(cat);
    if (deviceMap.isEmpty) {
      overrides.remove(device);
    }
    await _save(db, overrides);
  }

  /// Удаляет все переопределения устройства.
  static Future<void> clearDevice(AppDatabase db, String deviceId) async {
    final device = deviceId.trim();
    if (device.isEmpty) {
      return;
    }
    final overrides = await load(db);
    if (overrides.remove(device) == null) {
      return;
    }
    await _save(db, overrides);
  }

  /// Применяет переопределения устройства к списку правил, не мутируя
  /// исходный список и исходные объекты правил.
  ///
  /// [overrides] может быть как полной картой из [load]
  /// (`deviceId → category → override`), так и картой одного устройства
  /// (`category → override`).
  static List<SyncRule> applyToRules(
    List<SyncRule> rules,
    String deviceId,
    Object? overrides,
  ) {
    final deviceOverrides = _resolveOverrides(deviceId, overrides);
    if (deviceOverrides == null || deviceOverrides.isEmpty) {
      return List<SyncRule>.of(rules);
    }
    final result = <SyncRule>[];
    for (final rule in rules) {
      final override = deviceOverrides[rule.category];
      if (override == null || override.isEmpty) {
        result.add(rule);
        continue;
      }
      final overrideDirection = override.direction?.trim() ?? '';
      result.add(
        rule.copyWith(
          enabled: override.enabled ?? rule.enabled,
          direction: overrideDirection.isEmpty
              ? rule.direction
              : overrideDirection,
        ),
      );
    }
    return result;
  }

  static Map<String, DeviceCategoryOverride>? _resolveOverrides(
    String deviceId,
    Object? overrides,
  ) {
    if (overrides is! Map || overrides.isEmpty) {
      return null;
    }
    // Карта одного устройства: значения — DeviceCategoryOverride.
    if (overrides.values.every((value) => value is DeviceCategoryOverride)) {
      return <String, DeviceCategoryOverride>{
        for (final entry in overrides.entries)
          '${entry.key}': entry.value as DeviceCategoryOverride,
      };
    }
    // Полная карта устройств: deviceId → (category → override).
    final device = deviceId.trim();
    if (device.isEmpty) {
      return null;
    }
    final raw = overrides[device];
    if (raw is! Map) {
      return null;
    }
    final result = <String, DeviceCategoryOverride>{};
    for (final entry in raw.entries) {
      final value = entry.value;
      if (value is DeviceCategoryOverride) {
        result['${entry.key}'] = value;
      } else if (value is Map) {
        try {
          final parsed = DeviceCategoryOverride.fromJson(
            Map<String, dynamic>.from(value),
          );
          if (!parsed.isEmpty) {
            result['${entry.key}'] = parsed;
          }
        } catch (_) {
          // Повреждённая запись пропускается.
        }
      }
    }
    return result;
  }
}
