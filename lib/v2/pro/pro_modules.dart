/// Фасад модулей «Экосистемы ПРО» v2.0: конфигурация без секретов в KV,
/// статусы, включение/выключение и общий Panic Lock.
library;

import 'dart:convert';

import 'pro_common.dart';

export 'continuity_clipboard_service.dart';
export 'kvm_service.dart';
export 'meeting_scribe_service.dart';
export 'pro_common.dart';
export 'screen_recall_service.dart';
export 'self_updater_service.dart';
export 'smart_cleanup_service.dart';
export 'trip_guard_service.dart';
export 'visual_rpa_service.dart';

class ProModulesException implements Exception {
  const ProModulesException(this.message);

  final String message;

  @override
  String toString() => 'ProModulesException: $message';
}

/// Сериализуемая конфигурация ПРО-модулей. Хранит только белый список
/// несекретных параметров; произвольные ключи (apiKey/token/password и т.п.)
/// игнорируются при декодировании и никогда не попадают в KV.
class ProModulesConfig {
  const ProModulesConfig({
    this.enabled = const <ProModuleId, bool>{},
    this.panicLocked = false,
    this.screenRecallIntervalSeconds = 4,
    this.screenRecallRetentionDays = 7,
    this.clipboardSensitiveTtlSeconds = 30,
    this.kvmMaxLatencyMs = 150,
    this.selfUpdaterChannel = 'stable',
    this.tripGuardPollSeconds = 15,
    this.visualRpaMaxStepMs = 2000,
  });

  static const int schemaVersion = 1;

  final Map<ProModuleId, bool> enabled;
  final bool panicLocked;
  final int screenRecallIntervalSeconds;
  final int screenRecallRetentionDays;
  final int clipboardSensitiveTtlSeconds;
  final int kvmMaxLatencyMs;
  final String selfUpdaterChannel;
  final int tripGuardPollSeconds;
  final int visualRpaMaxStepMs;

  bool isEnabled(ProModuleId id) => enabled[id] ?? false;

  ProModulesConfig withModuleEnabled(ProModuleId id, bool value) {
    return copyWith(enabled: <ProModuleId, bool>{...enabled, id: value});
  }

  ProModulesConfig copyWith({
    Map<ProModuleId, bool>? enabled,
    bool? panicLocked,
    int? screenRecallIntervalSeconds,
    int? screenRecallRetentionDays,
    int? clipboardSensitiveTtlSeconds,
    int? kvmMaxLatencyMs,
    String? selfUpdaterChannel,
    int? tripGuardPollSeconds,
    int? visualRpaMaxStepMs,
  }) {
    return ProModulesConfig(
      enabled: enabled ?? this.enabled,
      panicLocked: panicLocked ?? this.panicLocked,
      screenRecallIntervalSeconds:
          screenRecallIntervalSeconds ?? this.screenRecallIntervalSeconds,
      screenRecallRetentionDays:
          screenRecallRetentionDays ?? this.screenRecallRetentionDays,
      clipboardSensitiveTtlSeconds:
          clipboardSensitiveTtlSeconds ?? this.clipboardSensitiveTtlSeconds,
      kvmMaxLatencyMs: kvmMaxLatencyMs ?? this.kvmMaxLatencyMs,
      selfUpdaterChannel: selfUpdaterChannel ?? this.selfUpdaterChannel,
      tripGuardPollSeconds: tripGuardPollSeconds ?? this.tripGuardPollSeconds,
      visualRpaMaxStepMs: visualRpaMaxStepMs ?? this.visualRpaMaxStepMs,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'schemaVersion': schemaVersion,
    'enabled': <String, bool>{
      for (final id in ProModuleId.values) id.wireName: isEnabled(id),
    },
    'panicLocked': panicLocked,
    'screenRecallIntervalSeconds': screenRecallIntervalSeconds,
    'screenRecallRetentionDays': screenRecallRetentionDays,
    'clipboardSensitiveTtlSeconds': clipboardSensitiveTtlSeconds,
    'kvmMaxLatencyMs': kvmMaxLatencyMs,
    'selfUpdaterChannel': selfUpdaterChannel == 'beta' ? 'beta' : 'stable',
    'tripGuardPollSeconds': tripGuardPollSeconds,
    'visualRpaMaxStepMs': visualRpaMaxStepMs,
  };

  static ProModulesConfig fromJson(Map<String, dynamic> json) {
    final enabled = <ProModuleId, bool>{};
    final rawEnabled = json['enabled'];
    if (rawEnabled is Map) {
      for (final entry in rawEnabled.entries) {
        final id = ProModuleId.tryParse('${entry.key}');
        if (id == null) {
          continue;
        }
        enabled[id] = entry.value == true;
      }
    }
    int readInt(String key, int fallback, int min, int max) {
      final raw = json[key];
      int? value;
      if (raw is num) {
        value = raw.toInt();
      } else if (raw is String) {
        value = int.tryParse(raw.trim());
      }
      if (value == null) {
        return fallback;
      }
      return value.clamp(min, max);
    }

    final channelRaw = '${json['selfUpdaterChannel'] ?? 'stable'}'.trim();
    return ProModulesConfig(
      enabled: enabled,
      panicLocked: json['panicLocked'] == true,
      screenRecallIntervalSeconds: readInt(
        'screenRecallIntervalSeconds',
        4,
        3,
        5,
      ),
      screenRecallRetentionDays: readInt('screenRecallRetentionDays', 7, 7, 14),
      clipboardSensitiveTtlSeconds: readInt(
        'clipboardSensitiveTtlSeconds',
        30,
        5,
        600,
      ),
      kvmMaxLatencyMs: readInt('kvmMaxLatencyMs', 150, 50, 500),
      selfUpdaterChannel: channelRaw == 'beta' ? 'beta' : 'stable',
      tripGuardPollSeconds: readInt('tripGuardPollSeconds', 15, 5, 300),
      visualRpaMaxStepMs: readInt('visualRpaMaxStepMs', 2000, 100, 2000),
    );
  }

  String encode() => jsonEncode(toJson());

  static ProModulesConfig decode(String? raw) {
    if (raw == null || raw.trim().isEmpty) {
      return const ProModulesConfig();
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return fromJson(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {
      // Повреждённая конфигурация → значения по умолчанию.
    }
    return const ProModulesConfig();
  }
}

class ProModuleStatus {
  const ProModuleStatus({
    required this.id,
    required this.enabled,
    required this.running,
    required this.panicLocked,
    this.lastError,
    this.details = const <String, dynamic>{},
  });

  final ProModuleId id;
  final bool enabled;
  final bool running;
  final bool panicLocked;
  final String? lastError;
  final Map<String, dynamic> details;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id.wireName,
    'enabled': enabled,
    'running': running,
    'panicLocked': panicLocked,
    if (lastError != null) 'lastError': lastError,
    'details': details,
  };
}

/// Контроллер ПРО-модулей: конфигурация в KV (без секретов), статусы,
/// включение/выключение и общий Panic Lock.
class ProModulesController {
  ProModulesController({
    required ProKvStore kvStore,
    Map<ProModuleId, ProModule> modules = const <ProModuleId, ProModule>{},
    ProModulesConfig? initialConfig,
    DateTime Function()? clock,
  }) : _kv = kvStore,
       _modules = Map<ProModuleId, ProModule>.unmodifiable(modules),
       _config = initialConfig ?? const ProModulesConfig(),
       _clock = clock ?? DateTime.now;

  static const String configKvKey = 'v2_pro_modules_config_v1';

  final ProKvStore _kv;
  final Map<ProModuleId, ProModule> _modules;
  final DateTime Function() _clock;
  final Map<ProModuleId, String> _moduleErrors = <ProModuleId, String>{};
  ProModulesConfig _config;
  bool _loaded = false;

  ProModulesConfig get config => _config;

  bool get isPanicLocked => _config.panicLocked;

  Map<ProModuleId, ProModule> get modules => _modules;

  Map<ProModuleId, String> get moduleErrors =>
      Map<ProModuleId, String>.unmodifiable(_moduleErrors);

  /// Загружает конфигурацию из KV; если сохранён Panic Lock, применяет его
  /// ко всем зарегистрированным модулям (запрет записи до разблокировки).
  Future<void> load() async {
    String? raw;
    try {
      raw = await _kv.read(configKvKey);
    } catch (_) {
      raw = null;
    }
    _config = ProModulesConfig.decode(raw);
    _loaded = true;
    if (_config.panicLocked) {
      await _applyPanicToModules();
    }
  }

  Future<void> saveConfig(ProModulesConfig next) async {
    final sanitized = ProModulesConfig.fromJson(next.toJson());
    _config = sanitized;
    await _kv.write(configKvKey, sanitized.encode());
  }

  Future<ProModuleStatus> setModuleEnabled(ProModuleId id, bool enabled) async {
    if (enabled && _config.panicLocked) {
      throw const ProModulesException(
        'Panic Lock активен: включение модулей запрещено до разблокировки',
      );
    }
    final module = _modules[id];
    if (enabled && module == null) {
      throw ProModulesException(
        'Модуль ${id.wireName} не зарегистрирован в контроллере',
      );
    }
    if (enabled) {
      try {
        await module!.start();
        _moduleErrors.remove(id);
      } catch (error) {
        _moduleErrors[id] = '$error';
        throw ProModulesException(
          'Не удалось запустить модуль ${id.wireName}: $error',
        );
      }
    } else if (module != null) {
      try {
        await module.stop();
        _moduleErrors.remove(id);
      } catch (error) {
        _moduleErrors[id] = '$error';
      }
    }
    await saveConfig(_config.withModuleEnabled(id, enabled));
    return _buildStatus(id, enabled);
  }

  Future<ProModuleStatus> enableModule(ProModuleId id) =>
      setModuleEnabled(id, true);

  Future<ProModuleStatus> disableModule(ProModuleId id) =>
      setModuleEnabled(id, false);

  /// Запускает все включённые в конфигурации модули.
  Future<void> startEnabled() async {
    if (_config.panicLocked) {
      throw const ProModulesException('Panic Lock активен');
    }
    for (final id in ProModuleId.values) {
      if (!_config.isEnabled(id)) {
        continue;
      }
      final module = _modules[id];
      if (module == null) {
        _moduleErrors[id] = 'Модуль не зарегистрирован';
        continue;
      }
      try {
        await module.start();
        _moduleErrors.remove(id);
      } catch (error) {
        _moduleErrors[id] = '$error';
      }
    }
  }

  Future<void> stopAll() async {
    for (final entry in _modules.entries) {
      try {
        await entry.value.stop();
      } catch (error) {
        _moduleErrors[entry.key] = '$error';
      }
    }
  }

  /// Общий Panic Lock: немедленная зачистка/остановка всех модулей,
  /// персистентный флаг в KV и запрет включения до разблокировки.
  Future<void> panicLock() async {
    await saveConfig(_config.copyWith(panicLocked: true));
    await _applyPanicToModules();
  }

  Future<void> _applyPanicToModules() async {
    for (final entry in _modules.entries) {
      try {
        await entry.value.panicLock();
        _moduleErrors.remove(entry.key);
      } catch (error) {
        _moduleErrors[entry.key] = '$error';
      }
    }
  }

  Future<void> unlockPanicLock() async {
    await saveConfig(_config.copyWith(panicLocked: false));
    for (final entry in _modules.entries) {
      try {
        await entry.value.unlock();
        _moduleErrors.remove(entry.key);
      } catch (error) {
        _moduleErrors[entry.key] = '$error';
      }
    }
  }

  ProModuleStatus _buildStatus(ProModuleId id, bool enabled) {
    final module = _modules[id];
    Map<String, dynamic> details = const <String, dynamic>{};
    if (module != null) {
      try {
        details = Map<String, dynamic>.unmodifiable(module.status());
      } catch (error) {
        _moduleErrors[id] = '$error';
      }
    }
    return ProModuleStatus(
      id: id,
      enabled: enabled,
      running: module?.isRunning ?? false,
      panicLocked: _config.panicLocked,
      lastError: _moduleErrors[id],
      details: details,
    );
  }

  List<ProModuleStatus> statuses() {
    return <ProModuleStatus>[
      for (final id in ProModuleId.values)
        _buildStatus(id, _config.isEnabled(id)),
    ];
  }

  ProModuleStatus statusOf(ProModuleId id) =>
      _buildStatus(id, _config.isEnabled(id));

  bool get isLoaded => _loaded;

  DateTime get lastUpdatedAt => _clock();
}
