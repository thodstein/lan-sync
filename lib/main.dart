/// Точка входа LAN Sync: инициализация БД, сервисов, транспорта, фоновых служб и UI.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart' show SystemChrome, SystemUiMode;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;

import 'app.dart';
import 'core/auth/auth_service.dart';
import 'core/crypto/crypto_service.dart';
import 'core/crypto/secret_store.dart';
import 'core/database/app_database.dart';
import 'core/models/enums.dart';
import 'core/models/file_models.dart';
import 'core/updates/update_service.dart';
import 'core/utils/native_bridge.dart';
import 'network/diagnostics/network_diagnostics_service.dart';
import 'network/discovery/discovery_service.dart';
import 'network/discovery/wifi_direct_service.dart';
import 'network/pairing/pairing_service.dart';
import 'network/transport/peer_lookup.dart';
import 'network/transport/protocol.dart';
import 'network/transport/secure_connection.dart';
import 'network/transport/transport_client.dart';
import 'network/transport/transport_server.dart';
import 'sync/background/android_background_service.dart';
import 'sync/background/auto_sync_coordinator.dart';
import 'sync/background/windows_tray_service.dart';
import 'sync/chat/lan_chat_service.dart';
import 'sync/cleaner/duplicate_finder_service.dart';
import 'sync/cleaner/storage_cleaner_service.dart';
import 'sync/clipboard/lan_clipboard_service.dart';
import 'sync/engine/sync_engine.dart';
import 'sync/notifications/notification_mirror_service.dart';
import 'sync/scanner/file_scanner.dart';
import 'ui/providers.dart';
import 'vault/contacts/contacts_sync_service.dart';
import 'vault/passwords/password_vault_service.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!kIsWeb && Platform.isAndroid) {
    try {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    } catch (_) {
      // Режим edge-to-edge поддерживается не всеми прошивками.
    }
  }
  final services = await _bootstrapLanSync(
    startHidden: args.contains('--autostart'),
  );
  runApp(
    ProviderScope(
      overrides: [appServicesProvider.overrideWithValue(services)],
      child: const LanSyncApp(),
    ),
  );
}

Future<AppServices> _bootstrapLanSync({bool startHidden = false}) async {
  final isAndroid = !kIsWeb && Platform.isAndroid;
  final isWindows = !kIsWeb && Platform.isWindows;

  final db = await AppDatabase.open();
  final secretStore = SecureSecretStore();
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
  final chat = LanChatService(db: db, localName: deviceName);
  final notificationMirror = NotificationMirrorService(db: db);
  final wifiDirect = WifiDirectService();
  final cleaner = StorageCleanerService(db: db, crypto: crypto, engine: engine);
  final duplicateFinder = DuplicateFinderService(db: db);
  final updateService = UpdateService(db: db, crypto: crypto);
  final diagnostics = NetworkDiagnosticsService(
    db: db,
    discovery: discovery,
    server: server,
  );
  engine.attachServices(
    passwordVault: vault,
    contactsSync: contacts,
    clipboardService: clipboard,
    chatService: chat,
    notificationMirror: notificationMirror,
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
        body: message.body,
        id: 48750,
      ),
    );
  });

  final autoSync = AutoSyncCoordinator(
    db: db,
    engine: engine,
    discovery: discovery,
  );
  final backgroundService = AndroidBackgroundService(
    onWakeTick: () {
      unawaited(autoSync.tick());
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

  Future<void> shutdown() async {
    autoSync.stop();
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

  if (isWindows) {
    await trayService.initialize();
  }
  if (isAndroid) {
    await backgroundService.initialize();
    await backgroundService.start();
    await shareListener.start();
    await notificationMirror.initialize();
    EnginePhase? lastAlertPhase;
    DateTime lastAlertAt = DateTime.fromMillisecondsSinceEpoch(0);
    engine.stateStream.listen((snapshot) {
      final peerText =
          snapshot.peerName == null ? '' : ' · ${snapshot.peerName}';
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
    update: updateService,
    shareListener: shareListener,
    backgroundService: backgroundService,
    trayService: trayService,
    autoSync: autoSync,
    deviceName: deviceName,
    deviceId: identity.deviceId,
    isAndroid: isAndroid,
    isWindows: isWindows,
    onShutdown: shutdown,
  );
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
