import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/auth/auth_service.dart';
import 'package:lan_sync/core/backup/backup_scheduler_service.dart';
import 'package:lan_sync/core/backup/backup_service.dart';
import 'package:lan_sync/core/backup/backup_target_service.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/database/db_encryption.dart';
import 'package:lan_sync/core/diagnostics/crash_reporting_service.dart';
import 'package:lan_sync/core/health/health_check_service.dart';
import 'package:lan_sync/core/health/self_healing_service.dart';
import 'package:lan_sync/core/rules/rule_automation_service.dart';
import 'package:lan_sync/core/rules/rule_webhook_client.dart';
import 'package:lan_sync/core/rules/rules_engine.dart';
import 'package:lan_sync/core/security/security_audit_service.dart';
import 'package:lan_sync/core/updates/update_service.dart';
import 'package:lan_sync/core/utils/clipboard_port.dart';
import 'package:lan_sync/network/diagnostics/network_diagnostics_service.dart';
import 'package:lan_sync/network/discovery/discovery_service.dart';
import 'package:lan_sync/network/discovery/wifi_direct_service.dart';
import 'package:lan_sync/network/pairing/pairing_service.dart';
import 'package:lan_sync/network/quickshare/quick_share_service.dart';
import 'package:lan_sync/network/relay/relay_tunnel_service.dart';
import 'package:lan_sync/network/transport/peer_lookup.dart';
import 'package:lan_sync/network/transport/secure_connection.dart';
import 'package:lan_sync/network/transport/transport_client.dart';
import 'package:lan_sync/network/transport/transport_server.dart';
import 'package:lan_sync/network/web/web_access_service.dart';
import 'package:lan_sync/ui/l10n_ui.dart';
import 'package:lan_sync/ui/theme.dart';
import 'package:lan_sync/sync/background/android_background_service.dart';
import 'package:lan_sync/sync/background/auto_sync_coordinator.dart';
import 'package:lan_sync/sync/background/windows_tray_service.dart';
import 'package:lan_sync/sync/backup/photo_backup_service.dart';
import 'package:lan_sync/sync/chat/lan_chat_service.dart';
import 'package:lan_sync/sync/chat/voice_call_service.dart';
import 'package:lan_sync/sync/cleaner/duplicate_finder_service.dart';
import 'package:lan_sync/sync/cleaner/storage_cleaner_service.dart';
import 'package:lan_sync/sync/clipboard/lan_clipboard_service.dart';
import 'package:lan_sync/sync/device/device_control_service.dart';
import 'package:lan_sync/sync/notifications/notification_mirror_service.dart';
import 'package:lan_sync/sync/scanner/file_scanner.dart';
import 'package:lan_sync/ui/providers.dart';
import 'package:lan_sync/vault/contacts/contacts_sync_service.dart';
import 'package:lan_sync/vault/passwords/password_vault_service.dart';
import 'package:lan_sync/vault/vault_bridge_service.dart';

/// Полноценный контейнер сервисов с in-memory БД для виджет-тестов.
class TestServices {
  TestServices._(this.services, this.tempDir, this.clipboardPort);

  final AppServices services;
  final Directory tempDir;
  final InMemoryClipboardPort clipboardPort;

  static Future<TestServices> create({
    bool isWindows = false,
    bool isAndroid = false,
    bool seedVault = false,
  }) async {
    final tempDir = await Directory.systemTemp.createTemp('lansync_ui_test_');
    final db = AppDatabase(NativeDatabase.memory());
    final store = InMemorySecretStore();
    final crypto = CryptoService(secretStore: store);
    final identity = await crypto.loadOrCreateIdentity();
    final localPlatform = isAndroid
        ? 'android'
        : (isWindows ? 'windows' : 'unknown');
    const deviceName = 'Test-PC';
    final scanner = FileScanner(
      db: db,
      crypto: crypto,
      isAndroidOverride: isAndroid,
      isWindowsOverride: isWindows,
      documentsDirProvider: () async => tempDir,
      externalStorageDirProvider: () async => tempDir,
    );
    final pairing = PairingService(
      db: db,
      crypto: crypto,
      localName: deviceName,
      localPlatform: localPlatform,
    );
    final discovery = DiscoveryService(
      db: db,
      crypto: crypto,
      localName: deviceName,
      localPlatform: localPlatform,
    );
    PairedPeerLookup lookup = (deviceId) => lookupPairedPeer(db, deviceId);
    final server = TransportServer(
      crypto: crypto,
      localName: deviceName,
      localPlatform: localPlatform,
      lookupPairedPeer: lookup,
      onPairChannel: pairing.handlePairChannel,
    );
    final client = TransportClient(
      crypto: crypto,
      localName: deviceName,
      localPlatform: localPlatform,
      lookupPairedPeer: lookup,
    );
    final engine = SyncEngine(
      db: db,
      crypto: crypto,
      scanner: scanner,
      server: server,
      client: client,
      discovery: discovery,
      localName: deviceName,
      localPlatform: localPlatform,
    );
    final rules = RulesEngine(db: db);
    final relay = RelayTunnelService(
      db: db,
      crypto: crypto,
      lookupPairedPeer: lookup,
      localName: deviceName,
      localPlatform: localPlatform,
      localDeviceId: identity.deviceId,
      onConnection: engine.attachRelayConnection,
    );
    final auth = AuthService(db: db, crypto: crypto, secretStore: store);
    await auth.initialize();
    final vault = PasswordVaultService(
      db: db,
      crypto: crypto,
      secretStore: store,
      recoveryIterations: 1000,
    );
    if (seedVault) {
      await vault.createVault();
    }
    final contacts = ContactsSyncService(db: db, scanner: scanner);
    final clipboardPort = InMemoryClipboardPort();
    final clipboard = LanClipboardService(db: db, clipboard: clipboardPort);
    final chat = LanChatService(db: db, localName: deviceName);
    final deviceControl = DeviceControlService(
      db: db,
      deviceName: deviceName,
      localPlatform: localPlatform,
    );
    final notificationMirror = NotificationMirrorService(db: db);
    final wifiDirect = WifiDirectService();
    final cleaner = StorageCleanerService(
      db: db,
      crypto: crypto,
      engine: engine,
    );
    final duplicateFinder = DuplicateFinderService(db: db);
    final update = UpdateService(
      db: db,
      crypto: crypto,
      isAndroidOverride: isAndroid,
      isWindowsOverride: isWindows,
      updatesDirProvider: () async => Directory('${tempDir.path}/updates'),
    );
    const dbEncryption = DbEncryptionStatus(encrypted: false);
    final securityAudit = SecurityAuditService(
      db: db,
      vault: vault,
      auth: auth,
      encryptionStatus: dbEncryption,
    );
    final backup = BackupService(
      db: db,
      crypto: crypto,
      deviceName: deviceName,
      appVersion: '3.7.0',
      secretStore: store,
      primaryDirProvider: () async => Directory('${tempDir.path}/backups'),
    );
    final backupTargets = BackupTargetService(
      db: db,
      secretStore: store,
      backup: backup,
    );
    backup.attachTargetUploader(backupTargets);
    final selfHealing = SelfHealingService(
      db: db,
      tempDirProvider: () async => tempDir,
    );
    final backupScheduler = BackupSchedulerService(
      db: db,
      backup: backup,
      secretStore: store,
    );
    final vaultBridge = VaultBridgeService(db: db, vault: vault);
    final diagnostics = NetworkDiagnosticsService(
      db: db,
      discovery: discovery,
      server: server,
    );
    final healthCheck = HealthCheckService(
      db: db,
      diagnostics: diagnostics,
      selfHealing: selfHealing,
      encryption: dbEncryption,
      vault: vault,
      syncStateProvider: () async => engine.snapshot,
    );
    final voiceCall = VoiceCallService(
      db: db,
      localName: deviceName,
      connectionResolver: (_) async => null,
      activeConnectionProvider: () async => null,
    );
    final photoBackup = PhotoBackupService(
      db: db,
      engine: engine,
      scanner: scanner,
      sourceProvider: () async => const <PhotoBackupCandidate>[],
    );
    final quickShare = QuickShareService(
      deviceName: deviceName,
      platform: localPlatform,
    );
    final ruleAutomation = RuleAutomationService(
      db: db,
      webhookClient: RuleWebhookClient(engine: rules),
    );
    engine.attachServices(
      passwordVault: vault,
      contactsSync: contacts,
      clipboardService: clipboard,
      chatService: chat,
      notificationMirror: notificationMirror,
      deviceControl: deviceControl,
      voiceCallService: voiceCall,
    );
    final autoSync = AutoSyncCoordinator(
      db: db,
      engine: engine,
      discovery: discovery,
    );
    final shareLinks = ShareLinkService(db: db, crypto: crypto);
    final webAccess = WebAccessService(
      db: db,
      scanner: scanner,
      localName: deviceName,
      shareLinks: shareLinks,
      portOverride: 0,
      downloadsDirProvider: () async => Directory('${tempDir.path}/web'),
    );
    final backgroundService = AndroidBackgroundService(
      onWakeTick: () {},
      onAction: (_) {},
      onTimeout: () {},
    );
    final shareListener = ShareIntentListener(onPayloads: (_) async {});
    final trayService = WindowsTrayService(
      onSyncNow: () async {},
      onTogglePause: () async {},
      onExitRequested: () async {},
    );
    final crashReporting = CrashReportingService(
      db: db,
      appVersion: '3.7.0',
      reportsDirProvider: () async => Directory('${tempDir.path}/reports'),
    );
    final services = AppServices(
      db: db,
      crypto: crypto,
      secretStore: store,
      discovery: discovery,
      pairing: pairing,
      server: server,
      client: client,
      scanner: scanner,
      engine: engine,
      auth: auth,
      vault: vault,
      contacts: contacts,
      clipboard: clipboard,
      chat: chat,
      notificationMirror: notificationMirror,
      wifiDirect: wifiDirect,
      cleaner: cleaner,
      duplicateFinder: duplicateFinder,
      diagnostics: diagnostics,
      healthCheck: healthCheck,
      update: update,
      shareListener: shareListener,
      backgroundService: backgroundService,
      trayService: trayService,
      autoSync: autoSync,
      webAccess: webAccess,
      deviceControl: deviceControl,
      rules: rules,
      ruleAutomation: ruleAutomation,
      photoBackup: photoBackup,
      quickShare: quickShare,
      voiceCall: voiceCall,
      relay: relay,
      vaultBridge: vaultBridge,
      securityAudit: securityAudit,
      backup: backup,
      backupScheduler: backupScheduler,
      selfHealing: selfHealing,
      crashReporting: crashReporting,
      dbEncryption: dbEncryption,
      deviceName: deviceName,
      deviceId: identity.deviceId,
      isAndroid: isAndroid,
      isWindows: isWindows,
      onShutdown: () async {},
    );
    return TestServices._(services, tempDir, clipboardPort);
  }

  Future<void> dispose() async {
    services.clipboard.stopAutoSendWatcher();
    // Не ждём db.close(): активные StreamProvider'ы Riverpod могут держать
    // подписки Drift до завершения тестового зоны. In-memory БД освободит GC.
    try {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    } catch (_) {}
  }
}

Future<TestServices> createTestServices(
  WidgetTester tester, {
  bool isWindows = false,
  bool isAndroid = false,
  bool seedVault = false,
}) async {
  late TestServices created;
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
        const MethodChannel('com.llfbandit.record/messages'),
        (call) async => null,
      );
  await tester.runAsync(() async {
    created = await TestServices.create(
      isWindows: isWindows,
      isAndroid: isAndroid,
      seedVault: seedVault,
    );
  });
  return created;
}

Future<void> disposeTestServices(WidgetTester tester, TestServices test) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(milliseconds: 1));
  await tester.runAsync(test.dispose);
}

ProviderScope testApp(
  TestServices test,
  Widget child, {
  String languageCode = 'ru',
}) {
  return ProviderScope(
    overrides: [appServicesProvider.overrideWithValue(test.services)],
    child: MaterialApp(
      locale: Locale(languageCode),
      supportedLocales: const <Locale>[
        Locale('ru'),
        Locale('en'),
        Locale('de'),
        Locale('es'),
      ],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: buildLanSyncTheme(Brightness.light),
      home: child,
    ),
  );
}
