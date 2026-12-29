/// Riverpod-провайдеры и контейнер сервисов приложения.
library;

import 'dart:async';

// Реэкспорт движка (включая part-расширения публичных методов) для UI-слоя.
export '../sync/engine/sync_engine.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/auth/auth_service.dart';
import '../core/backup/backup_service.dart';
import '../core/backup/backup_scheduler_service.dart';
import '../core/backup/incremental_backup_service.dart';
import '../core/crypto/crypto_service.dart';
import '../core/crypto/secret_store.dart';
import '../core/database/app_database.dart';
import '../core/database/db_encryption.dart';
import '../core/diagnostics/crash_reporting_service.dart';
import '../core/health/health_check_service.dart';
import '../core/health/self_healing_service.dart';
import '../core/models/enums.dart';
import '../core/models/file_models.dart';
import '../core/rules/rule_automation_service.dart';
import '../core/rules/rules_engine.dart';
import '../core/security/security_audit_service.dart';
import '../core/updates/update_service.dart';
import '../network/diagnostics/network_diagnostics_service.dart';
import '../network/discovery/discovery_service.dart';
import '../network/discovery/wifi_direct_service.dart';
import '../network/pairing/pairing_service.dart';
import '../network/quickshare/quick_share_service.dart';
import '../network/relay/cloud_mode_service.dart';
import '../network/relay/relay_tunnel_service.dart';
import '../network/transport/transport_client.dart';
import '../network/web/web_access_service.dart';
import '../network/transport/transport_server.dart';
import '../sync/background/android_background_service.dart';
import '../sync/background/auto_sync_coordinator.dart';
import '../sync/background/background_resume_service.dart';
import '../sync/background/windows_tray_service.dart';
import '../sync/backup/photo_backup_service.dart';
import '../sync/chat/lan_chat_service.dart';
import '../sync/chat/video_call_service.dart';
import '../sync/chat/voice_call_service.dart';
import '../sync/cleaner/duplicate_finder_service.dart';
import '../sync/cleaner/storage_cleaner_service.dart';
import '../sync/clipboard/clipboard_snippet_store.dart';
import '../sync/clipboard/lan_clipboard_service.dart';
import '../sync/device/device_control_service.dart';
import '../sync/device/device_registry_service.dart';
import '../sync/device/paired_devices_service.dart';
import '../sync/device/transfer_router_service.dart';
import '../sync/engine/sync_engine.dart';
import '../sync/media/media_gallery_service.dart';
import '../sync/notifications/notification_mirror_service.dart';
import '../sync/scanner/file_scanner.dart';
import '../v2/v2_services.dart';
import '../vault/contacts/contacts_sync_service.dart';
import '../vault/passwords/password_vault_service.dart';
import '../vault/vault_bridge_service.dart';

/// Контейнер всех долгоживущих сервисов LAN Sync.
class AppServices {
  AppServices({
    required this.db,
    required this.crypto,
    required this.secretStore,
    required this.discovery,
    required this.pairing,
    required this.server,
    required this.client,
    required this.scanner,
    required this.engine,
    required this.auth,
    required this.vault,
    required this.contacts,
    required this.clipboard,
    required this.chat,
    required this.notificationMirror,
    required this.wifiDirect,
    required this.cleaner,
    required this.duplicateFinder,
    required this.diagnostics,
    required this.healthCheck,
    required this.update,
    required this.shareListener,
    required this.backgroundService,
    required this.trayService,
    required this.autoSync,
    required this.webAccess,
    required this.deviceControl,
    required this.rules,
    required this.ruleAutomation,
    required this.photoBackup,
    required this.quickShare,
    required this.voiceCall,
    required this.relay,
    required this.vaultBridge,
    required this.securityAudit,
    required this.backup,
    required this.backupScheduler,
    required this.selfHealing,
    required this.crashReporting,
    required this.dbEncryption,
    required this.deviceName,
    required this.deviceId,
    required this.isAndroid,
    required this.isWindows,
    required this.onShutdown,
    this.deviceRegistry,
    this.cloudMode,
    this.transferRouter,
    this.incrementalBackup,
    this.mediaGallery,
    this.videoCall,
    this.backgroundResume,
    this.v2,
  });

  final AppDatabase db;
  final CryptoService crypto;
  final SecretStore secretStore;
  final DiscoveryService discovery;
  final PairingService pairing;
  final TransportServer server;
  final TransportClient client;
  final FileScanner scanner;
  final SyncEngine engine;
  final AuthService auth;
  final PasswordVaultService vault;
  final ContactsSyncService contacts;
  final LanClipboardService clipboard;
  final LanChatService chat;
  final NotificationMirrorService notificationMirror;
  final WifiDirectService wifiDirect;
  final StorageCleanerService cleaner;
  final DuplicateFinderService duplicateFinder;
  final NetworkDiagnosticsService diagnostics;
  final HealthCheckService healthCheck;
  final UpdateService update;
  final ShareIntentListener shareListener;
  final AndroidBackgroundService backgroundService;
  final WindowsTrayService trayService;
  final AutoSyncCoordinator autoSync;
  final WebAccessService webAccess;
  final DeviceControlService deviceControl;
  final RulesEngine rules;
  final RuleAutomationService ruleAutomation;
  final PhotoBackupService photoBackup;
  final QuickShareService quickShare;
  final VoiceCallService voiceCall;
  final RelayTunnelService relay;
  final VaultBridgeService vaultBridge;
  final SecurityAuditService securityAudit;
  final BackupService backup;
  final BackupSchedulerService backupScheduler;
  final SelfHealingService selfHealing;
  final CrashReportingService crashReporting;
  final DbEncryptionStatus dbEncryption;
  final String deviceName;
  final String deviceId;
  final bool isAndroid;
  final bool isWindows;
  final Future<void> Function() onShutdown;

  /// Реестр устройств мультиустройства (v3.10.0+).
  final DeviceRegistryService? deviceRegistry;

  /// Облачный режим «в одно нажатие» (v3.10.0+).
  final CloudModeService? cloudMode;

  /// Маршрутизатор адресных передач (v3.10.0+).
  final TransferRouterService? transferRouter;

  /// Инкрементальные резервные копии (v3.10.0+).
  final IncrementalBackupService? incrementalBackup;

  /// Медиа-галерея (v3.10.0+).
  final MediaGalleryService? mediaGallery;

  /// Видеозвонки 1:1 (v3.11.0+).
  final VideoCallService? videoCall;

  /// Возобновление прерванных передач после перезапуска.
  final BackgroundResumeService? backgroundResume;

  /// Сервисы LAN Sync v2.0 (медиатека Offline-First, AI/Privacy Gate,
  /// питание, Telegram-мост, агент и ПРО-модули).
  final V2Services? v2;

  Future<void> shutdown() => onShutdown();
}

/// Провайдер контейнера сервисов (переопределяется в main через ProviderScope).
final appServicesProvider = Provider<AppServices>((ref) {
  throw StateError(
    'appServicesProvider должен быть переопределён в ProviderScope',
  );
});

/// Сервисы LAN Sync v2.0 (nullable для тестовых контейнеров без v2).
final v2ServicesProvider = Provider<V2Services?>((ref) {
  return ref.watch(appServicesProvider).v2;
});

/// Поток снимков движка синхронизации (начинается с текущего значения).
final engineStateProvider = StreamProvider<SyncEngineSnapshot>((ref) async* {
  final engine = ref.watch(appServicesProvider).engine;
  yield engine.snapshot;
  yield* engine.stateStream;
});

/// Поток состояния авторизации (начинается с текущего значения).
final authStateProvider = StreamProvider<AuthState>((ref) async* {
  final auth = ref.watch(appServicesProvider).auth;
  yield auth.state;
  yield* auth.stateStream;
});

/// Правила синхронизации из Drift.
final rulesProvider = StreamProvider<List<SyncRule>>((ref) {
  return ref.watch(appServicesProvider).db.watchRules();
});

/// Настройки приложения из Drift.
final settingsProvider = StreamProvider<AppSetting>((ref) {
  return ref.watch(appServicesProvider).db.watchSettings();
});

/// Сопряжённые устройства.
final pairedDevicesProvider = StreamProvider<List<PairedDevice>>((ref) {
  return ref.watch(appServicesProvider).db.watchPairedDevices();
});

/// Шаблоны Ignore-списка.
final ignorePatternsProvider = StreamProvider<List<IgnorePatternRow>>((ref) {
  return ref.watch(appServicesProvider).db.watchIgnorePatterns();
});

/// Доверенные Wi-Fi сети.
final trustedNetworksProvider = StreamProvider<List<TrustedNetwork>>((ref) {
  return ref.watch(appServicesProvider).db.watchTrustedNetworks();
});

/// Журнал операций.
final logsProvider = StreamProvider<List<SyncLogEntry>>((ref) {
  return ref.watch(appServicesProvider).db.watchLogs(limit: 400);
});

/// Центр передач: активные, завершённые и ошибочные файлы.
final transfersProvider = StreamProvider<List<TransferRecord>>((ref) async* {
  final engine = ref.watch(appServicesProvider).engine;
  yield engine.transfers;
  yield* engine.transfersStream;
});

/// События LAN Clipboard (для перерисовки истории и уведомлений).
final clipboardEventsProvider = StreamProvider<ClipboardEvent>((ref) {
  return ref.watch(appServicesProvider).clipboard.events;
});

/// Сохранённые шаблоны LAN Clipboard (JSON в KV, локально).
final clipboardSnippetsProvider = StreamProvider<List<ClipboardSnippet>>((ref) {
  return ref
      .watch(appServicesProvider)
      .db
      .watchKv(KvKeys.clipboardSnippets)
      .map(ClipboardSnippetStore.decode);
});

/// Кэш последних статусов сопряжённых устройств (батарея, диск, версия).
final deviceStatusCacheProvider =
    StreamProvider<Map<String, DeviceStatusCacheEntry>>((ref) {
      return ref
          .watch(appServicesProvider)
          .db
          .watchKv(KvKeys.deviceStatusCache)
          .map(PairedDevicesService.parseStatusCache);
    });

/// История LAN-чата из Drift (новые сообщения в конце).
final chatMessagesProvider = StreamProvider<List<ChatMessageRow>>((ref) {
  return ref.watch(appServicesProvider).db.watchChatMessages();
});

/// Количество непрочитанных входящих сообщений LAN-чата.
final chatUnreadProvider = StreamProvider<int>((ref) {
  return ref
      .watch(appServicesProvider)
      .db
      .watchKv(KvKeys.chatUnread)
      .map((value) => int.tryParse(value ?? '') ?? 0);
});

/// Выбранный язык интерфейса ('system' | 'ru' | 'en').
final appLanguageProvider = StreamProvider<String?>((ref) {
  return ref.watch(appServicesProvider).db.watchKv(KvKeys.appLanguage);
});

/// Выбранный режим темы ('system' | 'light' | 'dark').
final appThemeModeProvider = StreamProvider<String?>((ref) {
  return ref.watch(appServicesProvider).db.watchKv(KvKeys.appThemeMode);
});

/// Выбранный акцентный цвет ('teal' | 'blue' | 'indigo' | 'violet' | 'orange').
final appAccentProvider = StreamProvider<String?>((ref) {
  return ref.watch(appServicesProvider).db.watchKv(KvKeys.appAccent);
});

/// Состояние встроенной системы обновлений (начинается с текущего значения).
final updateStateProvider = StreamProvider<UpdateState>((ref) async* {
  final update = ref.watch(appServicesProvider).update;
  yield update.state;
  yield* update.stateStream;
});

/// Выбранная вкладка корневой навигации (0 — дашборд, 1 — категории, 2 — Vault,
/// 3 — чат, 4 — устройства и безопасность, 5 — журнал).
class SelectedTabNotifier extends Notifier<int> {
  @override
  int build() => 0;

  void select(int index) {
    state = index.clamp(0, 5);
  }
}

final selectedTabProvider = NotifierProvider<SelectedTabNotifier, int>(
  SelectedTabNotifier.new,
);

/// Запрос прокрутки к разделу настроек на экране «Устройства и безопасность».
class SettingsFocusRequest {
  const SettingsFocusRequest({required this.section, required this.token});

  final String section;
  final int token;
}

class SettingsFocusNotifier extends Notifier<SettingsFocusRequest?> {
  int _token = 0;

  @override
  SettingsFocusRequest? build() => null;

  void focus(String section) {
    final normalized = section.trim();
    if (normalized.isEmpty) {
      return;
    }
    state = SettingsFocusRequest(section: normalized, token: ++_token);
  }

  void clear() {
    state = null;
  }
}

final settingsFocusProvider =
    NotifierProvider<SettingsFocusNotifier, SettingsFocusRequest?>(
      SettingsFocusNotifier.new,
    );

/// Индекс проиндексированных файлов (для обзорной панели дашборда).
final indexEntriesProvider = StreamProvider<List<FileIndexEntry>>((ref) {
  return ref.watch(appServicesProvider).db.watchIndexEntries();
});

/// Количество активных записей Vault (без расшифровки паролей).
final vaultEntryCountProvider = StreamProvider<int>((ref) {
  return ref
      .watch(appServicesProvider)
      .vault
      .watchEntries()
      .map((entries) => entries.length);
});

/// Время последней резервной копии 3-2-1 (UTC ms в KV), null — копий ещё не было.
final backupLastAtProvider = StreamProvider<DateTime?>((ref) {
  return ref.watch(appServicesProvider).db.watchKv(KvKeys.backupLastAt).map((
    raw,
  ) {
    final ms = int.tryParse(raw ?? '');
    return ms == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
  });
});

/// Правило для конкретной категории (первое из списка) или null.
SyncRule? findRuleForCategory(List<SyncRule> rules, FileCategory category) {
  for (final rule in rules) {
    if (rule.category == category.name) {
      return rule;
    }
  }
  return null;
}
