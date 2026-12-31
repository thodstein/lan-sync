import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/network/relay/cloud_mode_service.dart';
import 'package:lan_sync/network/relay/relay_tunnel_service.dart';
import 'package:lan_sync/sync/device/device_registry_service.dart';
import 'package:lan_sync/sync/device/transfer_router_service.dart';
import 'package:lan_sync/ui/dashboard/cloud_mode_dialog.dart';
import 'package:lan_sync/ui/dashboard/send_to_device_dialog.dart';
import 'package:lan_sync/ui/l10n_ui.dart';
import 'package:lan_sync/ui/providers.dart';
import 'package:lan_sync/ui/theme.dart';

import 'helpers/test_services.dart';

class _FakeCloudTunnel implements CloudTunnel {
  bool running = false;
  RelayTunnelStatus _status = const RelayTunnelStatus(
    running: false,
    url: '',
    activePeers: 0,
  );
  final StreamController<RelayTunnelStatus> _statusController =
      StreamController<RelayTunnelStatus>.broadcast();
  RelayTokenProvider? tokenProvider;
  RelayPeerFilter? allowedPeerFilter;
  RelayTrafficCallback? onTraffic;
  int keepAliveCalls = 0;
  int refreshCalls = 0;
  int stopCalls = 0;
  int startCalls = 0;

  @override
  bool get isRunning => running;

  @override
  RelayTunnelStatus get status => _status;

  @override
  Stream<RelayTunnelStatus> get statusStream => _statusController.stream;

  @override
  Future<void> start(String url) async {
    startCalls++;
    running = true;
    _status = RelayTunnelStatus(running: true, url: url, activePeers: 0);
    _statusController.add(_status);
  }

  @override
  Future<void> stop() async {
    stopCalls++;
    running = false;
    _status = const RelayTunnelStatus(running: false, url: '', activePeers: 0);
    _statusController.add(_status);
  }

  @override
  Future<void> keepAlive() async {
    keepAliveCalls++;
  }

  @override
  Future<void> refreshNow() async {
    refreshCalls++;
  }

  @override
  Future<void> disconnectPeer(String peerId) async {}

  void dispose() {
    unawaited(_statusController.close());
  }
}

AppServices _extendServices(
  AppServices base, {
  CloudModeService? cloudMode,
  TransferRouterService? transferRouter,
  DeviceRegistryService? deviceRegistry,
}) {
  return AppServices(
    db: base.db,
    crypto: base.crypto,
    secretStore: base.secretStore,
    discovery: base.discovery,
    pairing: base.pairing,
    server: base.server,
    client: base.client,
    scanner: base.scanner,
    engine: base.engine,
    auth: base.auth,
    vault: base.vault,
    contacts: base.contacts,
    clipboard: base.clipboard,
    chat: base.chat,
    notificationMirror: base.notificationMirror,
    wifiDirect: base.wifiDirect,
    cleaner: base.cleaner,
    duplicateFinder: base.duplicateFinder,
    diagnostics: base.diagnostics,
    healthCheck: base.healthCheck,
    update: base.update,
    shareListener: base.shareListener,
    backgroundService: base.backgroundService,
    trayService: base.trayService,
    autoSync: base.autoSync,
    webAccess: base.webAccess,
    deviceControl: base.deviceControl,
    rules: base.rules,
    ruleAutomation: base.ruleAutomation,
    photoBackup: base.photoBackup,
    quickShare: base.quickShare,
    voiceCall: base.voiceCall,
    relay: base.relay,
    vaultBridge: base.vaultBridge,
    securityAudit: base.securityAudit,
    backup: base.backup,
    backupScheduler: base.backupScheduler,
    selfHealing: base.selfHealing,
    crashReporting: base.crashReporting,
    dbEncryption: base.dbEncryption,
    deviceName: base.deviceName,
    deviceId: base.deviceId,
    isAndroid: base.isAndroid,
    isWindows: base.isWindows,
    onShutdown: base.onShutdown,
    cloudMode: cloudMode,
    transferRouter: transferRouter,
    deviceRegistry: deviceRegistry,
  );
}

Future<void> _settle(WidgetTester tester, {int rounds = 4}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 40)),
    );
    await tester.pump(const Duration(milliseconds: 120));
  }
}

void main() {
  testWidgets(
    'CloudModeDialog: согласие, включение, лимит, relay, kill switch',
    (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.625;
      addTearDown(tester.view.reset);
      final test = await createTestServices(tester, isAndroid: true);
      final tunnel = _FakeCloudTunnel();
      late CloudModeService cloud;
      try {
        cloud = CloudModeService(
          db: test.services.db,
          crypto: test.services.crypto,
          tunnel: tunnel,
          localDeviceId: test.services.deviceId,
          relayUrlOverride: 'wss://relay.test/ws',
          networkInfoProvider: () async => const CloudNetworkInfo.wifi(),
          powerInfoProvider: () async =>
              const CloudPowerInfo(isCharging: true, batteryLevel: 90),
          lanAvailableProvider: () async => false,
          monitorInterval: Duration.zero,
        );
        await tester.runAsync(() async {
          await cloud.initialize();
        });
        final services = _extendServices(test.services, cloudMode: cloud);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [appServicesProvider.overrideWithValue(services)],
            child: MaterialApp(
              theme: buildLanSyncTheme(Brightness.light),
              locale: const Locale('ru'),
              supportedLocales: const <Locale>[Locale('ru'), Locale('en')],
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              home: const Scaffold(body: CloudModeDialog()),
            ),
          ),
        );
        await _settle(tester);
        expect(find.text('Облачный режим'), findsWidgets);
        expect(find.text('Нужно явное согласие'), findsOneWidget);

        // Включаем тумблером: появляется явное согласие.
        await tester.tap(find.byType(Switch).first);
        await _settle(tester);
        expect(find.text('Включить облачный режим?'), findsOneWidget);
        await tester.tap(find.text('Согласен, включить'));
        await _settle(tester, rounds: 6);
        expect(tunnel.startCalls, greaterThanOrEqualTo(1));
        expect(find.text('Облако активно'), findsOneWidget);

        // Прокручиваем к настройкам лимита/relay/kill switch.
        await tester.drag(find.byType(ListView), const Offset(0, -320));
        await _settle(tester);

        // Сохраняем лимит трафика.
        final limitField = find.byWidgetPredicate(
          (widget) =>
              widget is TextField &&
              widget.decoration?.labelText?.contains('Лимит трафика') == true,
        );
        await tester.enterText(limitField, '250');
        await tester.tap(find.widgetWithText(FilledButton, 'Сохранить').first);
        await _settle(tester);
        var settings = (await tester.runAsync(() => cloud.loadSettings()))!;
        expect(settings.monthlyLimitMb, 250);

        // Роуминг/мобильные данные переключаются.
        await tester.ensureVisible(find.text('Роуминг разрешён'));
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(find.text('Роуминг разрешён'));
        await _settle(tester);
        settings = (await tester.runAsync(() => cloud.loadSettings()))!;
        expect(settings.roamingAllowed, isTrue);

        // Некорректный relay URL отклоняется.
        final relayField = find.byWidgetPredicate(
          (widget) =>
              widget is TextField &&
              widget.decoration?.labelText?.contains('Адрес relay') == true,
        );
        await tester.enterText(relayField, 'http://bad');
        await tester.tap(find.widgetWithText(FilledButton, 'Сохранить').last);
        await _settle(tester);
        await tester.enterText(relayField, 'wss://relay2.test/ws');
        await tester.tap(find.widgetWithText(FilledButton, 'Сохранить').last);
        await _settle(tester);

        // Kill switch и сброс.
        await tester.drag(find.byType(ListView), const Offset(0, -320));
        await _settle(tester);
        expect(find.text('Квитанций пока нет.'), findsOneWidget);
        await tester.tap(find.text('Kill switch'));
        await _settle(tester, rounds: 5);
        expect(cloud.status.settings.killSwitch, isTrue);
        expect(find.text('Сбросить kill switch'), findsOneWidget);
        await tester.tap(find.text('Сбросить kill switch'));
        await _settle(tester, rounds: 5);
        expect(cloud.status.settings.killSwitch, isFalse);

        // Проверка подключения и закрытие.
        await tester.tap(find.text('Проверить подключение'));
        await _settle(tester);
        await tester.tap(find.text('Закрыть'));
        await _settle(tester);
        expect(find.byType(CloudModeDialog), findsNothing);
      } finally {
        await tester.runAsync(() async {
          await cloud.dispose();
        });
        tunnel.dispose();
        await disposeTestServices(tester, test);
      }
    },
  );

  testWidgets('SendToDeviceDialog: выбор получателя, текст, сеть и отчёт', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    final test = await createTestServices(tester, isAndroid: true);
    try {
      final db = test.services.db;
      final key = base64Encode(List<int>.filled(32, 7));
      final deviceId = CryptoService.deviceIdFromPublicKey(base64Decode(key));
      await db.upsertPairedDevice(
        name: 'Pixel',
        platform: 'android',
        publicKey: key,
      );
      final registry = DeviceRegistryService(db: db);
      final sent = <String>[];
      final router = TransferRouterService(
        db: db,
        registry: registry,
        sendViaLan: (peerId, payload, onProgress) async {
          sent.add('lan:$peerId:${payload.type.name}');
          await onProgress(const TransferProgress(bytesSent: 4, totalBytes: 4));
          return const TransferSendResult(
            bytesSent: 4,
            totalBytes: 4,
            messageId: 'm1',
          );
        },
        sendViaCloud: (peerId, payload, onProgress) async {
          sent.add('cloud:$peerId:${payload.type.name}');
          return const TransferSendResult(bytesSent: 4, totalBytes: 4);
        },
        isLanAvailable: (_) async => true,
        isCloudConnected: (_) async => true,
        ensureCloudConnection: (_) async => true,
        currentNetworkInfo: () async =>
            const TransferNetworkInfo(TransferNetworkType.wifi),
        mobileDataConsentProvider: () async => true,
        roamingAllowedProvider: () async => true,
        killSwitchActiveProvider: () async => false,
        sleep: (_) async {},
      );
      final services = _extendServices(
        test.services,
        transferRouter: router,
        deviceRegistry: registry,
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [appServicesProvider.overrideWithValue(services)],
          child: MaterialApp(
            theme: buildLanSyncTheme(Brightness.light),
            locale: const Locale('ru'),
            supportedLocales: const <Locale>[Locale('ru'), Locale('en')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            home: const Scaffold(body: SendToDeviceDialog()),
          ),
        ),
      );
      await _settle(tester);
      expect(find.text('Нет активных сопряжённых устройств.'), findsNothing);
      expect(find.textContaining('Pixel'), findsOneWidget);
      // Если устройство не выбрано — ошибка.
      await tester.tap(find.text('Отправить'));
      await _settle(tester);
      expect(find.text('Выберите хотя бы одно устройство'), findsOneWidget);

      // Выбираем получателя и тип «Текст».
      await tester.tap(find.textContaining('Pixel'));
      await _settle(tester);
      await tester.tap(find.text('Файлы и папки'));
      await _settle(tester);
      await tester.tap(find.text('Текст').last);
      await _settle(tester);
      final textField = find.byWidgetPredicate(
        (widget) =>
            widget is TextField && widget.decoration?.labelText == 'Текст',
      );
      await tester.enterText(textField, 'Привет через маршрутизатор');
      await tester.tap(find.text('Отправить'));
      await _settle(tester, rounds: 6);
      await tester.drag(find.byType(ListView), const Offset(0, -400));
      await _settle(tester);
      expect(sent, hasLength(1));
      expect(sent.single, startsWith('lan:$deviceId:text'));
      expect(find.text('Отчёт об отправке'), findsOneWidget);
      expect(find.textContaining('Доставлено'), findsOneWidget);
      expect(find.textContaining('LAN'), findsWidgets);

      // Закрытие.
      await tester.tap(find.text('Закрыть'));
      await _settle(tester);
      expect(find.byType(SendToDeviceDialog), findsNothing);
    } finally {
      await disposeTestServices(tester, test);
    }
  });
}
