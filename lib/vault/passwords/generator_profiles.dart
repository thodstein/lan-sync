/// Профили генератора Vault Pro (пароли и парольные фразы).
///
/// Профили хранятся в переносимом KV-ключе [KvKeys.vaultGeneratorProfiles]
/// (JSON-список, не более [GeneratorProfilesStore.maxProfiles] записей).
library;

import 'dart:convert';

import '../../core/database/app_database.dart';
import 'passphrase_generator.dart';
import 'password_generator.dart';

/// Тип профиля генератора.
enum GeneratorProfileKind { password, passphrase }

/// Сериализация параметров генератора паролей (все поля сохраняются).
Map<String, dynamic> passwordGeneratorOptionsToJson(
  PasswordGeneratorOptions options,
) => <String, dynamic>{
  'length': options.length,
  'includeUppercase': options.includeUppercase,
  'includeLowercase': options.includeLowercase,
  'includeDigits': options.includeDigits,
  'includeSymbols': options.includeSymbols,
  'excludeAmbiguous': options.excludeAmbiguous,
};

/// Терпимый разбор параметров генератора паролей.
PasswordGeneratorOptions passwordGeneratorOptionsFromJson(
  Map<String, dynamic> json,
) {
  int parseLength(dynamic raw) {
    if (raw is num) {
      return raw.toInt();
    }
    if (raw is String) {
      return int.tryParse(raw.trim()) ?? 20;
    }
    return 20;
  }

  bool parseBool(dynamic raw, {required bool fallback}) {
    if (raw is bool) {
      return raw;
    }
    if (raw is num) {
      return raw != 0;
    }
    if (raw is String) {
      final normalized = raw.trim().toLowerCase();
      if (normalized == 'true' || normalized == '1') {
        return true;
      }
      if (normalized == 'false' || normalized == '0') {
        return false;
      }
    }
    return fallback;
  }

  return PasswordGeneratorOptions(
    length: parseLength(json['length'])
        .clamp(PasswordGenerator.minLength, PasswordGenerator.maxLength),
    includeUppercase: parseBool(json['includeUppercase'], fallback: true),
    includeLowercase: parseBool(json['includeLowercase'], fallback: true),
    includeDigits: parseBool(json['includeDigits'], fallback: true),
    includeSymbols: parseBool(json['includeSymbols'], fallback: true),
    excludeAmbiguous: parseBool(json['excludeAmbiguous'], fallback: true),
  );
}

/// Сохранённый профиль генератора.
class GeneratorProfile {
  const GeneratorProfile({
    required this.id,
    required this.name,
    required this.kind,
    this.passwordOptions,
    this.passphraseOptions,
  });

  final String id;
  final String name;
  final GeneratorProfileKind kind;
  final PasswordGeneratorOptions? passwordOptions;
  final PassphraseOptions? passphraseOptions;

  GeneratorProfile copyWith({
    String? id,
    String? name,
    GeneratorProfileKind? kind,
    PasswordGeneratorOptions? passwordOptions,
    PassphraseOptions? passphraseOptions,
  }) {
    return GeneratorProfile(
      id: id ?? this.id,
      name: name ?? this.name,
      kind: kind ?? this.kind,
      passwordOptions: passwordOptions ?? this.passwordOptions,
      passphraseOptions: passphraseOptions ?? this.passphraseOptions,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'name': name,
    'kind': kind.name,
    if (passwordOptions != null)
      'passwordOptions': passwordGeneratorOptionsToJson(passwordOptions!),
    if (passphraseOptions != null)
      'passphraseOptions': passphraseOptions!.toJson(),
  };

  factory GeneratorProfile.fromJson(Map<String, dynamic> json) {
    final rawKind = '${json['kind'] ?? ''}'.trim().toLowerCase();
    final GeneratorProfileKind kind;
    if (rawKind == 'passphrase' || rawKind == 'phrase') {
      kind = GeneratorProfileKind.passphrase;
    } else if (rawKind == 'password') {
      kind = GeneratorProfileKind.password;
    } else {
      throw const FormatException('Неизвестный тип профиля генератора');
    }
    PasswordGeneratorOptions? passwordOptions;
    final rawPassword = json['passwordOptions'];
    if (rawPassword is Map) {
      passwordOptions = passwordGeneratorOptionsFromJson(
        Map<String, dynamic>.from(rawPassword),
      );
    } else if (kind == GeneratorProfileKind.password) {
      passwordOptions = const PasswordGeneratorOptions();
    }
    PassphraseOptions? passphraseOptions;
    final rawPassphrase = json['passphraseOptions'];
    if (rawPassphrase is Map) {
      passphraseOptions = PassphraseOptions.fromJson(
        Map<String, dynamic>.from(rawPassphrase),
      );
    } else if (kind == GeneratorProfileKind.passphrase) {
      passphraseOptions = const PassphraseOptions();
    }
    return GeneratorProfile(
      id: '${json['id'] ?? ''}'.trim(),
      name: '${json['name'] ?? ''}'.trim(),
      kind: kind,
      passwordOptions: passwordOptions,
      passphraseOptions: passphraseOptions,
    );
  }
}

/// Хранилище профилей генератора в KV-таблице (переносится резервной копией).
class GeneratorProfilesStore {
  GeneratorProfilesStore({required AppDatabase db, DateTime Function()? clock})
    : _db = db,
      _clock = clock ?? DateTime.now;

  static const int maxProfiles = 20;
  static const String defaultProfileName = 'Профиль';

  final AppDatabase _db;
  final DateTime Function() _clock;

  /// Загружает профили. Битый JSON/не-список или отсутствие ключа → пустой
  /// список; невалидные записи пропускаются; имена и id нормализуются.
  Future<List<GeneratorProfile>> load() async {
    try {
      final raw = await _db.getKv(KvKeys.vaultGeneratorProfiles);
      if (raw == null || raw.trim().isEmpty) {
        return const <GeneratorProfile>[];
      }
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        return const <GeneratorProfile>[];
      }
      final result = <GeneratorProfile>[];
      final usedIds = <String>{};
      for (final item in decoded) {
        if (result.length >= maxProfiles) {
          break;
        }
        if (item is! Map) {
          continue;
        }
        GeneratorProfile parsed;
        try {
          parsed = GeneratorProfile.fromJson(Map<String, dynamic>.from(item));
        } catch (_) {
          continue;
        }
        var id = parsed.id.trim();
        if (id.isEmpty) {
          continue;
        }
        if (usedIds.contains(id)) {
          id = _uniqueId(usedIds);
        }
        usedIds.add(id);
        final rawName = parsed.name.trim();
        final name = rawName.isEmpty ? defaultProfileName : rawName;
        result.add(parsed.copyWith(id: id, name: name));
      }
      return result;
    } catch (_) {
      return const <GeneratorProfile>[];
    }
  }

  /// Сохраняет профили (не более [maxProfiles], уникальные id и имена).
  Future<void> save(List<GeneratorProfile> profiles) async {
    final sanitized = <GeneratorProfile>[];
    final usedIds = <String>{};
    for (final profile in profiles) {
      if (sanitized.length >= maxProfiles) {
        break;
      }
      var id = profile.id.trim();
      if (id.isEmpty || usedIds.contains(id)) {
        id = _uniqueId(usedIds);
      }
      usedIds.add(id);
      final rawName = profile.name.trim();
      final name = rawName.isEmpty ? defaultProfileName : rawName;
      sanitized.add(profile.copyWith(id: id, name: name));
    }
    await _db.setKv(
      KvKeys.vaultGeneratorProfiles,
      jsonEncode(
        sanitized.map((item) => item.toJson()).toList(growable: false),
      ),
    );
  }

  /// Добавляет профиль с id `profile-<micros>` (при совпадении — суффикс).
  Future<GeneratorProfile> add({
    required String name,
    required GeneratorProfileKind kind,
    PasswordGeneratorOptions? passwordOptions,
    PassphraseOptions? passphraseOptions,
  }) async {
    final profiles = (await load()).toList();
    if (profiles.length >= maxProfiles) {
      profiles.removeRange(0, profiles.length - maxProfiles + 1);
    }
    final usedIds = profiles.map((item) => item.id).toSet();
    final id = _uniqueId(usedIds);
    final rawName = name.trim();
    final profile = GeneratorProfile(
      id: id,
      name: rawName.isEmpty ? defaultProfileName : rawName,
      kind: kind,
      passwordOptions: kind == GeneratorProfileKind.password
          ? (passwordOptions ?? const PasswordGeneratorOptions())
          : null,
      passphraseOptions: kind == GeneratorProfileKind.passphrase
          ? (passphraseOptions ?? const PassphraseOptions())
          : null,
    );
    profiles.add(profile);
    await save(profiles);
    return profile;
  }

  /// Удаляет профиль по id.
  Future<void> remove(String id) async {
    final profiles = await load();
    final next = profiles.where((item) => item.id != id).toList();
    if (next.length == profiles.length) {
      return;
    }
    await save(next);
  }

  /// Переименовывает профиль (пустое имя заменяется на «Профиль»).
  Future<void> rename(String id, String name) async {
    final profiles = await load();
    final rawName = name.trim();
    final normalized = rawName.isEmpty ? defaultProfileName : rawName;
    var changed = false;
    final next = profiles.map((item) {
      if (item.id == id) {
        changed = true;
        return item.copyWith(name: normalized);
      }
      return item;
    }).toList();
    if (changed) {
      await save(next);
    }
  }

  String _uniqueId(Set<String> usedIds) {
    final base = 'profile-${_clock().microsecondsSinceEpoch}';
    var candidate = base;
    var suffix = 0;
    while (usedIds.contains(candidate)) {
      suffix++;
      candidate = '$base-$suffix';
    }
    return candidate;
  }
}
