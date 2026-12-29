/// Точка входа LAN Sync: инициализация БД, сервисов, транспорта, фоновых служб и UI.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart' show SystemChrome, SystemUiMode;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;

import 'app.dart';
import 'core/auth/auth_service.dart';
import 'core/backup/backup_service.dart';
import 'core/backup/backup_scheduler_service.dart';
import 'core/backup/backup_target_service.dart';
import 'core/backup/incremental_backup_service.dart';
import 'core/crypto/crypto_service.dart';
import 'core/crypto/secret_store.dart';
import 'core/database/app_database.dart';
import 'core/diagnostics/crash_reporting_service.dart';
import 'core/health/health_check_service.dart';
import 'core/health/self_healing_service.dart';
import 'core/models/enums.dart';
import 'core/models/file_models.dart' hide TransferProgress;
import 'core/rules/device_geofence_provider.dart';
import 'core/rules/rule_automation_service.dart';
import 'core/rules/rule_webhook_client.dart';
import 'core/rules/rules_engine.dart';
import 'core/security/security_audit_service.dart';
import 'core/updates/update_service.dart';
import 'core/utils/device_conditions.dart';
import 'core/utils/native_bridge.dart';
import 'core/utils/windows_integration.dart';
import 'network/diagnostics/network_diagnostics_service.dart';
import 'network/discovery/discovery_service.dart';
import 'network/discovery/wifi_direct_service.dart';
import 'network/pairing/pairing_service.dart';
import 'network/quickshare/quick_share_service.dart';
import 'network/relay/cloud_mode_service.dart';
import 'network/relay/relay_tunnel_service.dart';
import 'network/transport/peer_lookup.dart';
import 'network/transport/protocol.dart';
import 'network/transport/secure_connection.dart';
import 'network/transport/transport_client.dart';
import 'network/transport/transport_server.dart';
import 'network/web/web_access_service.dart';
import 'sync/background/android_background_service.dart';
import 'sync/background/auto_sync_coordinator.dart';
import 'sync/background/background_resume_service.dart';
import 'sync/background/windows_tray_service.dart';
import 'sync/backup/photo_backup_service.dart';
import 'sync/chat/lan_chat_service.dart';
import 'sync/chat/video_call_service.dart';
import 'sync/chat/voice_call_service.dart';
import 'sync/chat/webrtc_gateway.dart';
import 'sync/cleaner/duplicate_finder_service.dart';
import 'sync/cleaner/storage_cleaner_service.dart';
import 'sync/clipboard/lan_clipboard_service.dart';
import 'sync/device/device_control_service.dart';
import 'sync/device/device_registry_service.dart';
import 'sync/device/transfer_router_service.dart';
import 'sync/media/media_gallery_service.dart';
import 'sync/notifications/notification_mirror_service.dart';
import 'sync/scanner/file_scanner.dart';
import 'ui/providers.dart';
import 'v2/v2_services.dart';
import 'vault/contacts/contacts_sync_service.dart';
import 'vault/passwords/password_vault_service.dart';
import 'vault/vault_bridge_service.dart';

List<String> _extractSendPaths(List<String> args) {
  final paths = <String>[];
  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    if (arg == '--send' && i + 1 < args.length) {
      paths.add(args[++i]);
    } else if (arg.startsWith('--send=')) {
      final value = arg.substring('--send='.length).trim();
      if (value.isNotEmpty) {
        paths.add(value);
      }
    }
  }
  return paths;
}

/// Извлекает ссылку lansync:// или `--action=...` из аргументов запуска.
String? _extractLaunchAction(List<String> args) {
  for (final raw in args) {
    final arg = raw.trim();
    if (arg.isEmpty) {
      continue;
    }
    if (arg.toLowerCase().startsWith('lansync:')) {
      return arg;
    }
    if (arg.startsWith('--action=')) {
      final value = arg.substring('--action='.length).trim();
      if (value.isNotEmpty) {
        return value;
      }
    }
  }
  return null;
}

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  NativeBridge.setInitialLaunchAction(_extractLaunchAction(args));
  if (!kIsWeb && Platform.isAndroid) {
    try {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    } catch (_) {
      // Режим edge-to-edge поддерживается не всеми прошивками.
    }
  }
  final services = await _bootstrapLanSync(
    startHidden: args.contains('--autostart'),
    sendPaths: _extractSendPaths(args),
  );
  runApp(
    ProviderScope(
      overrides: [appServicesProvider.overrideWithValue(services)],
      child: const LanSyncApp(),
    ),
  );
}

Future<AppServices> _bootstrapLanSync({
  bool startHidden = false,
  List<String> sendPaths = const <String>[],
}) async {
  final isAndroid = !kIsWeb && Platform.isAndroid;
  final isWindows = !kIsWeb && Platform.isWindows;

  final secretStore = SecureSecretStore();
  final dbOpen = await AppDatabase.openWithEncryption(secretStore: secretStore);
  final db = dbOpen.db;
  final dbEncryption = dbOpen.encryption;
  final crashReporting = CrashReportingService(
    db: db,
    appVersion: AppVersion.version,
  );
  crashReporting.initialize();
  final crypto = CryptoService(secretStore: secretStore);
  final identity = await crypto.loadOrCreateIdentity();

  final hostname = Platform.localHostname.trim();
  final deviceName = isAndroid
      ? 'Android-${identity.deviceId.substring(0, 4).toUpperCase()}'
      : (hostname.isNotEmpty && hostname.toLowerCase() != 'localhost'
            ? hostname
            : 'Windows-ПК');
  final localPlatform = isAndroid
      ? DevicePlatform.android.name
      : (isWindows ? DevicePlatform.windows.name : DevicePlatform.unknown.name);

  final scanner = FileScanner(db: db, crypto: crypto);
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
  PairedPeerLookup lookup = (String deviceId) => lookupPairedPeer(db, deviceId);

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
  rules.attachCryptoRevisionSigner(crypto);
  final deviceRegistry = DeviceRegistryService(db: db);
  final relay = RelayTunnelService(
    db: db,
    crypto: crypto,
    lookupPairedPeer: lookup,
    localName: deviceName,
    localPlatform: localPlatform,
    localDeviceId: identity.deviceId,
    onConnection: engine.attachRelayConnection,
    allowedPeerFilter: (peerId) async =>
        !await deviceRegistry.isRevoked(peerId),
  );
  Future<CloudNetworkInfo> cloudNetworkInfo() async {
    if (!isAndroid) {
      // На Windows считаем сеть неметрированной (Ethernet/Wi-Fi).
      return const CloudNetworkInfo.wifi();
    }
    try {
      final info = await NativeBridge.getNetworkTransport();
      if (info == null) {
        return const CloudNetworkInfo.unknown();
      }
      final online = info['online'] == true;
      final wifi = info['wifi'] == true;
      final cellular = info['cellular'] == true;
      if (!online) {
        return const CloudNetworkInfo.offline();
      }
      if (cellular && !wifi) {
        return const CloudNetworkInfo.mobile();
      }
      return const CloudNetworkInfo.wifi();
    } catch (_) {
      return const CloudNetworkInfo.unknown();
    }
  }

  final cloudMode = CloudModeService(
    db: db,
    crypto: crypto,
    tunnel: relay,
    registry: deviceRegistry,
    localDeviceId: identity.deviceId,
    networkInfoProvider: cloudNetworkInfo,
    lanAvailableProvider: () async {
      final relayPeers = relay.connectedPeerIds.toSet();
      for (final connection in engine.activeConnections) {
        final id = connection.remoteDeviceId ?? '';
        if (id.isNotEmpty && !relayPeers.contains(id)) {
          return true;
        }
      }
      return discovery.mdnsPeers.any((peer) => peer.paired);
    },
  );

  final auth = AuthService(db: db, crypto: crypto, secretStore: secretStore);
  await auth.initialize();

  final vault = PasswordVaultService(
    db: db,
    crypto: crypto,
    secretStore: secretStore,
    // На ПК Vault автоматически сохраняет зашифрованную копию .lsyncvault
    // в системную подпапку [КорневаяПапка]/Vault/.
    backupDirectoryProvider: isWindows
        ? () async {
            final root = await scanner.resolveRootFolderPath();
            if (root.trim().isEmpty) {
              return null;
            }
            return Directory(p.join(root, 'Vault'));
          }
        : null,
  );
  final contacts = ContactsSyncService(db: db, scanner: scanner);
  final clipboard = LanClipboardService(db: db);
  final chat = LanChatService(db: db, localName: deviceName, crypto: crypto);
  final deviceControl = DeviceControlService(
    db: db,
    deviceName: deviceName,
    localPlatform: localPlatform,
  );
  final notificationMirror = NotificationMirrorService(db: db);
  final wifiDirect = WifiDirectService();
  final cleaner = StorageCleanerService(db: db, crypto: crypto, engine: engine);
  final duplicateFinder = DuplicateFinderService(db: db);
  final updateService = UpdateService(db: db, crypto: crypto);
  unawaited(updateService.recordLaunchVersion());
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
    appVersion: AppVersion.version,
    secretStore: secretStore,
  );
  final backupTargets = BackupTargetService(
    db: db,
    secretStore: secretStore,
    backup: backup,
  );
  backup.attachTargetUploader(backupTargets);
  final incrementalBackup = IncrementalBackupService(
    db: db,
    crypto: crypto,
    backupService: backup,
    deviceName: deviceName,
    appVersion: AppVersion.version,
    secretStore: secretStore,
  );
  final mediaRoot = (await scanner.resolveRootFolderPath()).trim();
  final mediaGallery = MediaGalleryService(
    db: db,
    rootDirectory: mediaRoot.isEmpty ? null : mediaRoot,
  );
  final selfHealing = SelfHealingService(db: db);
  final backupScheduler = BackupSchedulerService(
    db: db,
    backup: backup,
    secretStore: secretStore,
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

  Future<PairedPeer?> resolveRulePeer({String? peerId, String? pattern}) async {
    final peers = await listPairedPeers(db);
    final id = (peerId ?? '').trim();
    if (id.isNotEmpty) {
      for (final peer in peers) {
        if (peer.deviceId == id) {
          return peer;
        }
      }
      return null;
    }
    final glob = (pattern ?? '').trim();
    if (glob.isNotEmpty) {
      for (final peer in peers) {
        if (ruleGlobMatch(glob, peer.name) ||
            ruleGlobMatch(glob, peer.deviceId)) {
          return peer;
        }
      }
      return null;
    }
    return peers.isEmpty ? null : peers.first;
  }

  final voiceCall = VoiceCallService(
    db: db,
    localName: deviceName,
    connectionResolver: (peerId) async {
      try {
        return await engine.ensureConnection(peerId: peerId);
      } catch (_) {
        return null;
      }
    },
    activeConnectionProvider: () async => engine.activeConnection,
  );
  final turnUrl = Platform.environment['LAN_SYNC_TURN_URL']?.trim() ?? '';
  final turnUser = Platform.environment['LAN_SYNC_TURN_USERNAME']?.trim() ?? '';
  final turnCredential =
      Platform.environment['LAN_SYNC_TURN_CREDENTIAL']?.trim() ?? '';
  final videoIceServers = <WebRtcIceServer>[
    ...defaultVideoIceServers,
    if (turnUrl.isNotEmpty)
      WebRtcIceServer(
        urls: turnUrl
            .split(',')
            .map((item) => item.trim())
            .where((item) => item.isNotEmpty)
            .toList(growable: false),
        username: turnUser.isEmpty ? null : turnUser,
        credential: turnCredential.isEmpty ? null : turnCredential,
      ),
  ];
  final videoCall = VideoCallService(
    db: db,
    localName: deviceName,
    iceServers: videoIceServers,
    connectionResolver: (peerId) async {
      try {
        return await engine.ensureConnection(peerId: peerId);
      } catch (_) {
        return null;
      }
    },
    activeConnectionProvider: () async => engine.activeConnection,
  );
  final photoBackup = PhotoBackupService(
    db: db,
    engine: engine,
    scanner: scanner,
  );
  final quickShare = QuickShareService(
    deviceName: deviceName,
    platform: localPlatform,
  );
  final ruleAutomation = RuleAutomationService(
    db: db,
    engine: rules,
    powerInfoProvider: BatteryPowerInfoProvider(),
    networkStateProvider: () async {
      var ssid = '';
      var trusted = false;
      try {
        final status = await discovery.getTrustedNetworkStatus();
        ssid = status.ssid ?? '';
        trusted = status.allowed;
      } catch (_) {}
      final type = cloudMode.status.networkType;
      if (type == CloudNetworkType.offline) {
        return const NetworkState.offline();
      }
      if (type == CloudNetworkType.roaming) {
        return NetworkState.mobile(ssid: ssid, roaming: true, trusted: trusted);
      }
      if (type == CloudNetworkType.mobile) {
        return NetworkState.mobile(ssid: ssid, trusted: trusted);
      }
      if (type == CloudNetworkType.wifi || trusted || ssid.isNotEmpty) {
        return NetworkState.wifi(ssid: ssid, trusted: trusted);
      }
      return const NetworkState(metered: true);
    },
    webhookClient: RuleWebhookClient(engine: rules),
    geofenceProvider: DeviceGeofenceProvider(db: db),
    notify: ({required String title, required String body, int id = 48721}) =>
        NativeBridge.showSystemNotification(title: title, body: body, id: id),
    findDevice:
        ({String? peerId, String? peerName, String? devicePattern}) async {
          final target = await resolveRulePeer(
            peerId: peerId,
            pattern: devicePattern ?? peerName,
          );
          if (target == null) {
            return false;
          }
          final result = await deviceControl.ringRemote(
            peerId: target.deviceId,
          );
          return result.ok;
        },
    syncNow: () async {
      await engine.syncAllPeers();
    },
    sendChat: (String text, {String? peerId, String? devicePattern}) async {
      final target = await resolveRulePeer(
        peerId: peerId,
        pattern: devicePattern,
      );
      if (target != null) {
        try {
          await engine.ensureConnection(peerId: target.deviceId);
        } catch (_) {
          // Отправка уйдёт в очередь чата при следующем подключении.
        }
      }
      await chat.sendMessage(text);
    },
    sendClipboard: (String text) async {
      await clipboard.sendText(text);
    },
    cleanup: () async {
      final removed = await engine.clearFinishedTransfers();
      final heal = await selfHealing.run();
      final issues = heal.issues.isEmpty
          ? ''
          : ', замечаний: ${heal.issues.length}';
      return 'Очищено передач: $removed; исправлено проблем: ${heal.repaired}$issues';
    },
    connectionIdsProvider: () async {
      final ids = <String>{};
      for (final connection in engine.activeConnections) {
        final id = (connection.remoteDeviceId ?? '').trim();
        if (id.isNotEmpty) {
          ids.add(id);
        }
      }
      return ids;
    },
    ssidProvider: () async {
      try {
        final status = await discovery.getTrustedNetworkStatus();
        return status.ssid;
      } catch (_) {
        return null;
      }
    },
    chatEvents: chat.events,
    engineStates: engine.stateStream,
  );

  Future<TransferSendResult> sendRoutedPayload(
    String peerId,
    RoutedTransferPayload payload,
    TransferProgressCallback onProgress,
  ) async {
    if (await deviceRegistry.isRevoked(peerId)) {
      throw DeviceRevokedException(peerId);
    }
    switch (payload.type) {
      case TransferPayloadType.files:
      case TransferPayloadType.folders:
      case TransferPayloadType.photoBackup:
        final rawPath = payload.data['path'] ?? payload.data['localPath'] ?? '';
        final localPath = '$rawPath'.trim();
        if (localPath.isEmpty) {
          throw const TransferRouterException('Не указан путь к файлу');
        }
        final file = File(localPath);
        if (!await file.exists()) {
          throw TransferRouterException('Файл не найден: $localPath');
        }
        final size = await file.length();
        final folderRaw = payload.data['targetFolder'];
        final folder = folderRaw is String ? folderRaw.trim() : null;
        final relative = await engine.uploadFileToRemote(
          localPath: localPath,
          peerId: peerId,
          targetFolder: folder == null || folder.isEmpty ? null : folder,
          onProgress: (sent, total, _) {
            onProgress(TransferProgress(bytesSent: sent, totalBytes: total));
          },
        );
        await onProgress(TransferProgress(bytesSent: size, totalBytes: size));
        return TransferSendResult(
          bytesSent: size,
          totalBytes: size,
          messageId: relative,
        );
      case TransferPayloadType.clipboard:
      case TransferPayloadType.text:
      case TransferPayloadType.link:
        final text = '${payload.data['text'] ?? payload.data['url'] ?? ''}'
            .trim();
        if (text.isEmpty) {
          throw const TransferRouterException('Пустой текст для отправки');
        }
        final connection = await engine.ensureConnection(peerId: peerId);
        final autoClear =
            int.tryParse('${payload.data['autoClearSeconds'] ?? ''}') ?? 30;
        await connection.request(
          'clipboard_push',
          params: <String, dynamic>{
            'text': text,
            'autoClearSeconds': autoClear,
            'sentAt': DateTime.now().toUtc().millisecondsSinceEpoch,
          },
          timeout: const Duration(seconds: 10),
        );
        final bytes = utf8.encode(text).length;
        await onProgress(TransferProgress(bytesSent: bytes, totalBytes: bytes));
        return TransferSendResult(bytesSent: bytes, totalBytes: bytes);
      case TransferPayloadType.chat:
        final text = '${payload.data['text'] ?? payload.data['body'] ?? ''}'
            .trim();
        if (text.isEmpty) {
          throw const TransferRouterException('Пустой текст сообщения');
        }
        final connection = await engine.ensureConnection(peerId: peerId);
        final messageId =
            'route-${DateTime.now().toUtc().microsecondsSinceEpoch}-${crypto.randomHex(4)}';
        await connection.request(
          'chat_push',
          params: <String, dynamic>{
            'id': messageId,
            'senderName': deviceName,
            'body': text,
            'sentAt': DateTime.now().toUtc().millisecondsSinceEpoch,
            if (payload.data['replyToId'] is String &&
                '${payload.data['replyToId']}'.isNotEmpty)
              'replyToId': '${payload.data['replyToId']}',
            if (payload.data['replyPreview'] is String &&
                '${payload.data['replyPreview']}'.isNotEmpty)
              'replyPreview': '${payload.data['replyPreview']}',
          },
          timeout: const Duration(seconds: 12),
        );
        final bytes = utf8.encode(text).length;
        await onProgress(TransferProgress(bytesSent: bytes, totalBytes: bytes));
        return TransferSendResult(
          bytesSent: bytes,
          totalBytes: bytes,
          messageId: messageId,
        );
      case TransferPayloadType.contact:
      case TransferPayloadType.vaultItem:
        await engine.syncNow(peerId: peerId);
        return const TransferSendResult();
    }
  }

  Future<bool> lanReachable(String peerId) async {
    final relayPeers = relay.connectedPeerIds.toSet();
    for (final connection in engine.activeConnections) {
      if (connection.remoteDeviceId == peerId && !relayPeers.contains(peerId)) {
        return true;
      }
    }
    return discovery.peers.any(
          (peer) =>
              peer.paired && peer.deviceId == peerId && peer.ip.isNotEmpty,
        ) ||
        discovery.mdnsPeers.any(
          (peer) => peer.paired && peer.deviceId == peerId,
        );
  }

  Future<bool> ensureCloudPeer(String peerId) async {
    if (!cloudMode.status.enabled) {
      return false;
    }
    if (relay.isPeerConnected(peerId)) {
      return true;
    }
    try {
      await relay.refreshNow();
    } catch (_) {}
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (DateTime.now().isBefore(deadline)) {
      if (relay.isPeerConnected(peerId)) {
        return true;
      }
      await Future<void>.delayed(const Duration(milliseconds: 120));
    }
    return relay.isPeerConnected(peerId);
  }

  TransferNetworkType mapTransferNetwork(CloudNetworkType type) {
    switch (type) {
      case CloudNetworkType.wifi:
        return TransferNetworkType.wifi;
      case CloudNetworkType.mobile:
        return TransferNetworkType.mobile;
      case CloudNetworkType.roaming:
        return TransferNetworkType.roaming;
      case CloudNetworkType.offline:
        return TransferNetworkType.offline;
      case CloudNetworkType.unknown:
        return TransferNetworkType.unknown;
    }
  }

  final transferRouter = TransferRouterService(
    db: db,
    registry: deviceRegistry,
    sendViaLan: sendRoutedPayload,
    sendViaCloud: sendRoutedPayload,
    isLanAvailable: lanReachable,
    isCloudConnected: (peerId) async =>
        cloudMode.status.enabled && relay.isPeerConnected(peerId),
    ensureCloudConnection: ensureCloudPeer,
    currentNetworkInfo: () async =>
        TransferNetworkInfo(mapTransferNetwork(cloudMode.status.networkType)),
    mobileDataConsentProvider: () async {
      final settings = cloudMode.status.settings;
      return settings.consentAccepted && settings.mobileDataAllowed;
    },
    roamingAllowedProvider: () async =>
        cloudMode.status.settings.roamingAllowed,
    killSwitchActiveProvider: () async => cloudMode.status.settings.killSwitch,
  );

  engine.attachServices(
    passwordVault: vault,
    contactsSync: contacts,
    clipboardService: clipboard,
    chatService: chat,
    notificationMirror: notificationMirror,
    deviceControl: deviceControl,
    voiceCallService: voiceCall,
    videoCallService: videoCall,
  );
  // Автозаполнение Android: кэш расшифрованных записей живёт только пока
  // приложение разблокировано; при блокировке немедленно очищается.
  final autofillSubscription = auth.stateStream.listen((state) {
    if (state.isLocked) {
      unawaited(NativeBridge.clearAutofillEntries());
    } else if (!state.initializing) {
      unawaited(vault.refreshAutofillCache());
    }
  });
  final chatAlertSubscription = chat.events.listen((message) {
    if (message.outgoing) {
      return;
    }
    unawaited(
      NativeBridge.showSystemNotification(
        title: 'LAN-чат · ${message.senderName}',
        body: message.body.isNotEmpty
            ? message.body
            : (message.attachmentName.isNotEmpty
                  ? 'Вложение: ${message.attachmentName}'
                  : 'Новое сообщение'),
        id: 48750,
        actions: const <NativeToastAction>[
          NativeToastAction(label: 'Открыть чат', arguments: 'lansync://chat'),
        ],
      ),
    );
    unawaited(() async {
      try {
        final current =
            int.tryParse(await db.getKv(KvKeys.chatUnread) ?? '') ?? 0;
        await db.setKv(KvKeys.chatUnread, '${current + 1}');
      } catch (_) {
        // Счётчик непрочитанных не критичен.
      }
    }());
  });

  final autoSync = AutoSyncCoordinator(
    db: db,
    engine: engine,
    discovery: discovery,
  );
  final shareLinkService = ShareLinkService(db: db, crypto: crypto);
  final webAccess = WebAccessService(
    db: db,
    scanner: scanner,
    localName: deviceName,
    shareLinks: shareLinkService,
  );
  final backgroundService = AndroidBackgroundService(
    onWakeTick: () {
      unawaited(autoSync.tick());
    },
    onAction: (action) {
      NativeBridge.pushLaunchAction(action);
    },
    onTimeout: () {
      // Android 15: dataSync-служба остановлена системой по лимиту 6 ч/24 ч.
      unawaited(
        NativeBridge.showSystemNotification(
          title: 'Фоновая синхронизация приостановлена',
          body: 'Android ограничил фоновую службу (лимит 6 ч за 24 ч). Откройте LAN Sync, чтобы продолжить синхронизацию — таймер сбросится.',
          id: 48731,
        ),
      );
    },
  );
  videoCall.attachForegroundPort(
    AndroidBackgroundCallForegroundPort(backgroundService),
  );
  final backgroundResume = BackgroundResumeService(
    db: db,
    hasConnection: (peerId) async {
      for (final connection in engine.activeConnections) {
        if (connection.remoteDeviceId == peerId) {
          return true;
        }
      }
      return false;
    },
    retryTransfer: engine.retryTransfer,
    networkAllowed: () async {
      try {
        final status = await discovery.getTrustedNetworkStatus();
        return status.allowed;
      } catch (_) {
        return false;
      }
    },
  );
  final v2 = await V2Services.create(
    db: db,
    secretStore: secretStore,
    deviceId: identity.deviceId,
    isAndroid: isAndroid,
    isWindows: isWindows,
  );
  final shareListener = ShareIntentListener(
    onPayloads: (List<SharedPayload> payloads) =>
        _handleSharedPayloads(db, engine, payloads),
  );
  late final WindowsTrayService trayService;
  trayService = WindowsTrayService(
    onSyncNow: () async {
      await engine.syncAllPeers();
    },
    onTogglePause: () async {
      engine.togglePause();
      await trayService.setPaused(engine.isPaused);
    },
    onExitRequested: () async {
      // Завершение процесса выполняет exitApplication(); сервисы останавливаются ОС.
    },
    startHidden: startHidden,
  );

  Timer? pendingSendTimer;
  Timer? maintenanceTimer;

  Future<void> runMaintenance() async {
    try {
      final now = DateTime.now().toUtc();
      final lastHeal = await selfHealing.lastRunAt();
      if (lastHeal == null ||
          now.difference(lastHeal) > const Duration(hours: 24)) {
        await selfHealing.run();
      }
      // Плановое резервное копирование и напоминания о свежей копии.
      try {
        await backupScheduler.tick();
      } catch (_) {
        // Планировщик не должен ломать обслуживание.
      }
      try {
        await backup.flushExternalOutbox();
      } catch (_) {
        // Очередь внешних хранилищ повторяется при следующем обслуживании.
      }
      try {
        await webAccess.pruneShareLinks();
      } catch (_) {
        // Очистка временных ссылок не должна ломать обслуживание.
      }
      try {
        await backgroundResume.resumeInterrupted();
      } catch (_) {
        // Возобновление прерванных передач повторится при следующем проходе.
      }
      try {
        await cloudMode.keepAlive();
      } catch (_) {
        // Облачный режим сам повторит подключение по таймеру.
      }
      try {
        await mediaGallery.cache.evict();
      } catch (_) {
        // LRU-очистка кэша галереи не критична.
      }
      try {
        await v2.tieredStorage.enforceQuota();
      } catch (_) {
        // Вытеснение Offline-First кэша повторится при следующем проходе.
      }
      if (await vault.isBreachMonitorEnabled()) {
        final lastCheck = await vault.lastBreachCheckAt();
        if (lastCheck == null ||
            now.difference(lastCheck) > const Duration(hours: 24)) {
          try {
            await vault.runBackgroundBreachCheck();
          } catch (_) {
            // Нет сети или HIBP недоступен — повторим при следующей проверке.
          }
        }
      }
    } catch (_) {
      // Обслуживание не должно влиять на работу приложения.
    }
  }

  Future<void> shutdown() async {
    autoSync.stop();
    await v2.dispose();
    await backupTargets.dispose();
    await ruleAutomation.dispose();
    await voiceCall.dispose();
    await videoCall.dispose();
    await transferRouter.dispose();
    await cloudMode.dispose();
    await photoBackup.dispose();
    await quickShare.dispose();
    maintenanceTimer?.cancel();
    maintenanceTimer = null;
    pendingSendTimer?.cancel();
    pendingSendTimer = null;
    await autofillSubscription.cancel();
    await NativeBridge.clearAutofillEntries();
    await chatAlertSubscription.cancel();
    await shareListener.dispose();
    if (isWindows) {
      await trayService.dispose();
    }
    if (isAndroid) {
      await backgroundService.stop();
    }
    await relay.dispose();
    await deviceRegistry.dispose();
    await vaultBridge.dispose();
    await webAccess.dispose();
    deviceControl.dispose();
    await discovery.dispose();
    await engine.dispose();
    await updateService.dispose();
    await chat.dispose();
    await clipboard.dispose();
    await notificationMirror.dispose();
    vault.dispose();
    await server.dispose();
    await auth.dispose();
    await db.close();
  }

  // Запуск сервера, обнаружения, автосинхронизации и платформенных служб.
  try {
    await server.start();
  } catch (error) {
    try {
      await db.addLog(
        category: 'system',
        fileName: 'Сервер',
        direction: 'local',
        status: SyncLogStatus.error.name,
        message:
            'Не удалось запустить локальный сервер на порту ${LanSyncProtocol.port}: $error',
      );
    } catch (_) {
      // База может быть недоступна — приложение продолжит работу без сервера.
    }
  }
  await engine.initialize();
  try {
    await discovery.start();
  } catch (_) {
    // Ошибки mDNS отображаются в диагностике сети.
  }
  autoSync.start();
  clipboard.startAutoSendWatcher();
  photoBackup.start();
  ruleAutomation.start();
  try {
    await v2.start();
  } catch (_) {
    // Фоновые сервисы v2.0 не должны блокировать запуск приложения.
  }
  try {
    await webAccess.initialize();
  } catch (_) {
    // Веб-доступ не критичен для основной синхронизации.
  }
  try {
    await vaultBridge.initialize();
  } catch (_) {
    // Мост автозаполнения Vault не критичен при старте.
  }
  try {
    await relay.initialize();
  } catch (_) {
    // Relay-туннель не критичен при старте (настройки можно изменить позже).
  }
  try {
    await cloudMode.initialize();
  } catch (_) {
    // Облачный режим можно включить позже из настроек/дашборда.
  }
  try {
    await transferRouter.initialize();
  } catch (_) {
    // Офлайн-очередь маршрутизатора загрузится при первой отправке.
  }
  maintenanceTimer = Timer.periodic(const Duration(hours: 1), (_) {
    unawaited(runMaintenance());
  });
  Timer(const Duration(seconds: 15), () {
    unawaited(runMaintenance());
  });

  if (isWindows) {
    await trayService.initialize();
    unawaited(WindowsIntegration.ensureConfigured(db: db));
    engine.stateStream.listen((snapshot) {
      final peer = snapshot.peerName == null ? '' : ' · ${snapshot.peerName}';
      final progress =
          snapshot.phase == EnginePhase.syncing && snapshot.totalBytes > 0
          ? ' · ${(snapshot.bytesTransferred / snapshot.totalBytes * 100).clamp(0, 100).round()}%'
                '${snapshot.currentFile == null ? '' : ' (${snapshot.currentFile})'}'
          : '';
      unawaited(
        trayService.setStatusText('${snapshot.phase.label}$peer$progress'),
      );
    });
  }
  if (sendPaths.isNotEmpty) {
    unawaited(_processCliSend(engine: engine, db: db, paths: sendPaths));
  }
  if (isWindows) {
    // Приём файлов из контекстного меню Проводника при уже запущенном LAN Sync:
    // второй экземпляр процесса складывает пути в pending_sends.txt.
    var pollingPendingSends = false;
    pendingSendTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
      if (pollingPendingSends) {
        return;
      }
      pollingPendingSends = true;
      try {
        final localAppData = Platform.environment['LOCALAPPDATA'];
        if (localAppData == null || localAppData.isEmpty) {
          return;
        }
        final queueFile = File(
          p.join(localAppData, 'LAN Sync', 'pending_sends.txt'),
        );
        if (await queueFile.exists()) {
          final content = await queueFile.readAsString();
          try {
            await queueFile.delete();
          } catch (_) {}
          final queuedPaths = content
              .split(RegExp(r'\r?\n'))
              .map((line) => line.trim())
              .where((line) => line.isNotEmpty)
              .toList(growable: false);
          if (queuedPaths.isNotEmpty) {
            await _processCliSend(engine: engine, db: db, paths: queuedPaths);
          }
        }
        // Ссылки lansync:// из второго экземпляра (протокол, Jump List,
        // кнопки toast-уведомлений) складываются в pending_actions.txt.
        final actionsFile = File(
          p.join(localAppData, 'LAN Sync', 'pending_actions.txt'),
        );
        if (await actionsFile.exists()) {
          final content = await actionsFile.readAsString();
          try {
            await actionsFile.delete();
          } catch (_) {}
          for (final line in content.split(RegExp(r'\r?\n'))) {
            final action = line.trim();
            if (action.isNotEmpty) {
              NativeBridge.pushLaunchAction(action);
            }
          }
        }
      } catch (_) {
        // Очередь контекстного меню не должна влиять на работу приложения.
      } finally {
        pollingPendingSends = false;
      }
    });
  }

  if (isAndroid) {
    await backgroundService.initialize();
    await backgroundService.start();
    await shareListener.start();
    await notificationMirror.initialize();
    EnginePhase? lastAlertPhase;
    DateTime lastAlertAt = DateTime.fromMillisecondsSinceEpoch(0);
    engine.stateStream.listen((snapshot) {
      final peerText = snapshot.peerName == null
          ? ''
          : ' · ${snapshot.peerName}';
      final isPausedByCondition =
          snapshot.phase == EnginePhase.waitingForCharge ||
          snapshot.phase == EnginePhase.lowDisk;
      final reason = snapshot.pauseReason;
      unawaited(
        backgroundService.updateNotification(
          title: 'LAN Sync — ${snapshot.phase.label}',
          text: isPausedByCondition && reason != null
              ? reason
              : 'LAN Sync активен$peerText',
        ),
      );
      if (isPausedByCondition) {
        // Отдельное системное уведомление о паузе по батарее / нехватке места
        // (с защитой от повторного спама при периодических автопроверках).
        final now = DateTime.now();
        final isNewPhase = lastAlertPhase != snapshot.phase;
        final stale = now.difference(lastAlertAt) > const Duration(minutes: 10);
        if (isNewPhase || stale) {
          lastAlertPhase = snapshot.phase;
          lastAlertAt = now;
          unawaited(
            NativeBridge.showSystemNotification(
              title: snapshot.phase == EnginePhase.waitingForCharge
                  ? 'Синхронизация приостановлена'
                  : 'Синхронизация остановлена',
              body: reason ?? 'Причина: ${snapshot.phase.label}',
            ),
          );
        }
      } else if (snapshot.phase == EnginePhase.syncing ||
          snapshot.phase == EnginePhase.scanning) {
        lastAlertPhase = snapshot.phase;
      }
    });
  }

  return AppServices(
    db: db,
    crypto: crypto,
    secretStore: secretStore,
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
    update: updateService,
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
    onShutdown: shutdown,
    deviceRegistry: deviceRegistry,
    cloudMode: cloudMode,
    transferRouter: transferRouter,
    incrementalBackup: incrementalBackup,
    mediaGallery: mediaGallery,
    videoCall: videoCall,
    backgroundResume: backgroundResume,
    v2: v2,
  );
}

Future<void> _processCliSend({
  required SyncEngine engine,
  required AppDatabase db,
  required List<String> paths,
}) async {
  for (final path in paths) {
    final fileName = p.basename(path);
    try {
      final relative = await engine.uploadFileToRemote(localPath: path);
      try {
        await db.addLog(
          category: FileCategory.documents.name,
          fileName: fileName,
          direction: 'upload',
          status: SyncLogStatus.success.name,
          message:
              'Файл отправлен по команде --send на сопряжённое устройство: $relative',
        );
      } catch (_) {}
      unawaited(
        NativeBridge.showSystemNotification(
          title: 'LAN Sync — файл отправлен',
          body: '$fileName → $relative',
          id: 48760,
        ),
      );
    } catch (error) {
      try {
        await db.addLog(
          category: FileCategory.documents.name,
          fileName: fileName,
          direction: 'upload',
          status: SyncLogStatus.error.name,
          message: 'Не удалось отправить файл по команде --send: $error',
        );
      } catch (_) {}
      unawaited(
        NativeBridge.showSystemNotification(
          title: 'LAN Sync — ошибка отправки',
          body: '$fileName: $error',
          id: 48761,
        ),
      );
    }
  }
}

Future<void> _handleSharedPayloads(
  AppDatabase db,
  SyncEngine engine,
  List<SharedPayload> payloads,
) async {
  final files = <String>[];
  String? text;
  for (final payload in payloads) {
    if (payload.kind == SharedPayloadKind.text ||
        payload.kind == SharedPayloadKind.url) {
      text ??= payload.value;
    } else {
      files.add(payload.value);
    }
  }
  try {
    if (files.isNotEmpty) {
      await engine.handleSharedFiles(files, senderHint: 'Share Intent');
    }
    if (text != null && text.trim().isNotEmpty) {
      await engine.handleSharedText(text);
    }
  } catch (error) {
    try {
      await db.addLog(
        category: FileCategory.custom.name,
        fileName: 'Поделиться',
        direction: 'share',
        status: SyncLogStatus.error.name,
        message: 'Ошибка обработки Share Intent: $error',
      );
    } catch (_) {}
  }
}
