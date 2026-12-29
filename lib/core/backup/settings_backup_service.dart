/// Резервное копирование и восстановление настроек LAN Sync (JSON):
/// параметры лимитов, правила категорий, Ignore-список, доверенные сети и
/// пользовательские настройки KeyValueStore (без секретов и ключей Vault).
library;

import 'dart:convert';

import 'package:drift/drift.dart' show Value;

import '../database/app_database.dart';

class SettingsBackupException implements Exception {
  const SettingsBackupException(this.message);

  final String message;

  @override
  String toString() => 'SettingsBackupException: $message';
}

class SettingsBackupService {
  SettingsBackupService({required AppDatabase db, DateTime Function()? clock})
    : _db = db,
      _clock = clock ?? DateTime.now;

  static const String format = 'lansync-settings';
  static const int formatVersion = 1;

  /// Разрешённые для переноса ключи KeyValueStore (без служебных меток времени
  /// и без секретов — секреты Vault хранятся вне БД).
  static const List<String> portableKvKeys = <String>[
    KvKeys.scanMode,
    KvKeys.enabledCategories,
    KvKeys.rootFolderPath,
    KvKeys.layoutByDate,
    KvKeys.trustedOnlyMode,
    KvKeys.lockTimeoutMinutes,
    KvKeys.biometricsEnabled,
    KvKeys.clipboardAutoReceive,
    KvKeys.clipboardAutoReceiveFiles,
    KvKeys.androidAutoStart,
    KvKeys.autoCheckUpdates,
    KvKeys.appLanguage,
    KvKeys.appThemeMode,
    KvKeys.appAccent,
    KvKeys.notificationMirroring,
    KvKeys.notificationIgnores,
    KvKeys.notificationImportantOnly,
    KvKeys.autofillEnabled,
    KvKeys.conflictPolicy,
    KvKeys.quietHoursEnabled,
    KvKeys.quietHoursStart,
    KvKeys.quietHoursEnd,
    KvKeys.maxReceiveFileSizeMb,
    KvKeys.syncDaysMask,
    KvKeys.syncOnlyWhileCharging,
    KvKeys.automationRules,
    KvKeys.transportProfile,
    KvKeys.compressionEnabled,
    KvKeys.breachMonitorEnabled,
    KvKeys.remoteQueueAuto,
    KvKeys.deviceSyncOverrides,
    KvKeys.backupSecondaryDir,
    KvKeys.backupTertiaryDir,
    KvKeys.backupRetentionCount,
    KvKeys.backupScheduleEnabled,
    KvKeys.backupScheduleDaysMask,
    KvKeys.backupScheduleMinuteOfDay,
    KvKeys.backupReminderEnabled,
    KvKeys.updateChannel,
    KvKeys.updateCustomMirror,
    KvKeys.chatGroups,
    KvKeys.relayUrl,
    KvKeys.relayEnabled,
    KvKeys.photoBackupConfig,
    KvKeys.vaultGeneratorProfiles,
    KvKeys.webAccessTlsEnabled,
    KvKeys.cloudEnabled,
    KvKeys.cloudConsentAccepted,
    KvKeys.cloudMobileDataAllowed,
    KvKeys.cloudRoamingAllowed,
    KvKeys.cloudWifiOnly,
    KvKeys.cloudMonthlyLimitMb,
    KvKeys.cloudKillSwitch,
    KvKeys.appIconVariant,
    KvKeys.appMotionEnabled,
    KvKeys.automationRuleRevisions,
    KvKeys.vaultAutofillOriginPolicy,
    KvKeys.v2OfflineCacheEnabled,
    KvKeys.v2OfflineQuotaGb,
    KvKeys.v2PowerProfiles,
    KvKeys.v2PowerActiveProfile,
    KvKeys.v2TelegramConfig,
    KvKeys.v2AiActiveProviderId,
    KvKeys.v2AiRoutingMode,
    KvKeys.v2PrivacyGateConfig,
    KvKeys.v2VoiceAssistantConfig,
    KvKeys.v2ScreenPrivacyRules,
    KvKeys.v2ProModulesConfig,
    KvKeys.v2SmartCleanupConfig,
    KvKeys.v2HotFolders,
    KvKeys.v2OemBackgroundConfig,
    KvKeys.v2LauncherIconStyle,
  ];

  /// Ключи, привязанные к конкретному устройству: при импорте настроек их не
  /// удаляем, даже если в файле экспорта они отсутствуют.
  static const Set<String> deviceSpecificKvKeys = <String>{
    KvKeys.rootFolderPath,
    KvKeys.androidAutoStart,
    KvKeys.webTlsCertPem,
    KvKeys.webTlsKeyPem,
    KvKeys.windowsIntegrationConfigured,
  };

  final AppDatabase _db;
  final DateTime Function() _clock;

  Future<String> exportJson({String? deviceName}) async {
    final settings = await _db.getSettings();
    final rules = await _db.getRules();
    final ignores = await _db.getIgnorePatterns();
    final networks = await _db.getTrustedNetworks();
    final kv = <String, String>{};
    for (final key in portableKvKeys) {
      final value = await _db.getKv(key);
      if (value != null) {
        kv[key] = value;
      }
    }
    final payload = <String, dynamic>{
      'format': format,
      'version': formatVersion,
      'exportedAt': _clock().toUtc().toIso8601String(),
      if (deviceName != null && deviceName.isNotEmpty) 'deviceName': deviceName,
      'settings': <String, dynamic>{
        'batteryThreshold': settings.batteryThreshold,
        'syncVideoOnlyWhileCharging': settings.syncVideoOnlyWhileCharging,
        'diskSpaceThresholdMb': settings.diskSpaceThresholdMb,
        'bandwidthLimitMbPerSec': settings.bandwidthLimitMbPerSec,
        'trashRetentionDays': settings.trashRetentionDays,
        'clipboardAutoClearSeconds': settings.clipboardAutoClearSeconds,
        'parallelTransfers': settings.parallelTransfers,
      },
      'rules': rules
          .map(
            (rule) => <String, dynamic>{
              'category': rule.category,
              'sourcePath': rule.sourcePath,
              'targetSubpath': rule.targetSubpath,
              'direction': rule.direction,
              'enabled': rule.enabled,
              'syncDeletions': rule.syncDeletions,
            },
          )
          .toList(growable: false),
      'ignorePatterns': ignores
          .map(
            (row) => <String, dynamic>{
              'pattern': row.pattern,
              'isDefault': row.isDefault,
              'enabled': row.enabled,
            },
          )
          .toList(growable: false),
      'trustedNetworks': networks
          .map((row) => <String, dynamic>{'ssid': row.ssid, 'bssid': row.bssid})
          .toList(growable: false),
      'kv': kv,
    };
    return const JsonEncoder.withIndent('  ').convert(payload);
  }

  /// Восстанавливает настройки из JSON. Заменяет правила, Ignore-список,
  /// доверенные сети и переносимые ключи KV; возвращает число восстановленных
  /// разделов для отчёта в UI.
  Future<int> importJson(String content) async {
    final Map<String, dynamic> map;
    try {
      final decoded = jsonDecode(content);
      if (decoded is! Map) {
        throw const FormatException('Ожидался JSON-объект');
      }
      map = Map<String, dynamic>.from(decoded);
    } catch (_) {
      throw const SettingsBackupException(
        'Файл резервной копии настроек повреждён',
      );
    }
    if (map['format'] != format) {
      throw const SettingsBackupException(
        'Это не файл резервной копии настроек LAN Sync',
      );
    }
    final version = (map['version'] as num?)?.toInt() ?? 0;
    if (version <= 0 || version > formatVersion) {
      throw SettingsBackupException(
        'Неподдерживаемая версия файла настроек: $version',
      );
    }
    final settingsRaw = map['settings'];
    if (settingsRaw is! Map) {
      throw const SettingsBackupException('В файле отсутствуют настройки');
    }
    final settings = Map<String, dynamic>.from(settingsRaw);
    int intOf(String key, int fallback) {
      final raw = settings[key];
      if (raw is num) {
        return raw.toInt();
      }
      return int.tryParse('$raw') ?? fallback;
    }

    await _db.transaction(() async {
      final current = await _db.getSettings();
      await _db.updateSettings(
        AppSettingsCompanion(
          batteryThreshold: Value(
            intOf('batteryThreshold', current.batteryThreshold).clamp(0, 100),
          ),
          syncVideoOnlyWhileCharging: Value(
            settings.containsKey('syncVideoOnlyWhileCharging')
                ? settings['syncVideoOnlyWhileCharging'] == true
                : current.syncVideoOnlyWhileCharging,
          ),
          diskSpaceThresholdMb: Value(
            intOf(
              'diskSpaceThresholdMb',
              current.diskSpaceThresholdMb,
            ).clamp(64, 1024 * 1024),
          ),
          bandwidthLimitMbPerSec: Value(
            intOf(
              'bandwidthLimitMbPerSec',
              current.bandwidthLimitMbPerSec,
            ).clamp(0, 10000),
          ),
          trashRetentionDays: Value(
            intOf(
              'trashRetentionDays',
              current.trashRetentionDays,
            ).clamp(1, 3650),
          ),
          clipboardAutoClearSeconds: Value(
            intOf(
              'clipboardAutoClearSeconds',
              current.clipboardAutoClearSeconds,
            ).clamp(5, 3600),
          ),
          parallelTransfers: Value(
            intOf('parallelTransfers', current.parallelTransfers).clamp(1, 4),
          ),
        ),
      );

      final rulesRaw = map['rules'];
      if (rulesRaw is List) {
        await _db.clearRules();
        for (final item in rulesRaw) {
          if (item is! Map) {
            continue;
          }
          final rule = Map<String, dynamic>.from(item);
          final category = '${rule['category'] ?? ''}'.trim();
          if (category.isEmpty) {
            continue;
          }
          await _db.insertRule(
            SyncRulesCompanion.insert(
              category: category,
              sourcePath: Value('${rule['sourcePath'] ?? ''}'),
              targetSubpath: Value('${rule['targetSubpath'] ?? ''}'),
              direction: Value('${rule['direction'] ?? 'bidirectional'}'),
              enabled: Value(rule['enabled'] != false),
              syncDeletions: Value(rule['syncDeletions'] == true),
            ),
          );
        }
      }

      final ignoresRaw = map['ignorePatterns'];
      if (ignoresRaw is List) {
        await _db.clearIgnorePatterns();
        for (final item in ignoresRaw) {
          if (item is! Map) {
            continue;
          }
          final row = Map<String, dynamic>.from(item);
          final pattern = '${row['pattern'] ?? ''}'.trim();
          if (pattern.isEmpty) {
            continue;
          }
          await _db.insertIgnorePattern(
            pattern: pattern,
            isDefault: row['isDefault'] == true,
            enabled: row['enabled'] != false,
          );
        }
      }

      final networksRaw = map['trustedNetworks'];
      if (networksRaw is List) {
        await _db.clearTrustedNetworks();
        for (final item in networksRaw) {
          if (item is! Map) {
            continue;
          }
          final row = Map<String, dynamic>.from(item);
          final ssid = '${row['ssid'] ?? ''}'.trim();
          if (ssid.isEmpty) {
            continue;
          }
          await _db.addTrustedNetwork(
            ssid: ssid,
            bssid: '${row['bssid'] ?? ''}'.trim().toLowerCase(),
          );
        }
      }

      final kvRaw = map['kv'];
      if (kvRaw is Map) {
        final kv = Map<String, dynamic>.from(kvRaw);
        for (final key in portableKvKeys) {
          if (kv.containsKey(key)) {
            await _db.setKv(key, '${kv[key]}');
          } else if (!deviceSpecificKvKeys.contains(key)) {
            await _db.removeKv(key);
          }
        }
      }
    });
    return 4 + ((map['kv'] is Map) ? 1 : 0);
  }
}
