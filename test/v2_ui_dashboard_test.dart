import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/ui/dashboard/dashboard_screen.dart';
import 'package:lan_sync/ui/l10n_ui.dart';
import 'package:lan_sync/ui/providers.dart';
import 'package:lan_sync/ui/theme.dart';
import 'package:lan_sync/v2/v2_services.dart';

import 'helpers/test_services.dart';

AppServices _servicesWithV2(AppServices base, V2Services v2) {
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
    deviceRegistry: base.deviceRegistry,
    cloudMode: base.cloudMode,
    transferRouter: base.transferRouter,
    incrementalBackup: base.incrementalBackup,
    mediaGallery: base.mediaGallery,
    videoCall: base.videoCall,
    backgroundResume: base.backgroundResume,
    v2: v2,
  );
}

Future<void> _flush(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 80));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  await tester.pump(const Duration(milliseconds: 80));
}

void main() {
  setUpAll(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  });

  testWidgets('Дашборд: плитка V2 открывает хаб при наличии сервисов v2', (
    tester,
  ) async {
    final test = await createTestServices(tester, isWindows: true);
    late V2Services v2;
    await tester.runAsync(() async {
      v2 = await V2Services.create(
        db: test.services.db,
        secretStore: test.services.secretStore,
        deviceId: test.services.deviceId,
        isAndroid: false,
        isWindows: true,
      );
    });
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 20));
      await tester.pump(const Duration(milliseconds: 20));
      await tester.runAsync(v2.dispose);
    });
    try {
      final services = _servicesWithV2(test.services, v2);
      tester.view.physicalSize = const Size(1280, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [appServicesProvider.overrideWithValue(services)],
          child: MaterialApp(
            locale: const Locale('ru'),
            supportedLocales: const <Locale>[
              Locale('ru'),
              Locale('en'),
              Locale('de'),
              Locale('es'),
            ],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            theme: buildLanSyncTheme(Brightness.light),
            home: const Scaffold(body: SafeArea(child: DashboardScreen())),
          ),
        ),
      );
      await _flush(tester);
      expect(tester.takeException(), isNull);
      final tile = find.byKey(const Key('v2-hub-quick-action'));
      await tester.scrollUntilVisible(
        tile,
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await _flush(tester);
      expect(tile, findsOneWidget);
      expect(find.text('V2: AI и медиатека'), findsOneWidget);
      await tester.ensureVisible(tile);
      await tester.tap(tile);
      await _flush(tester);
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('v2-hub-dialog')), findsOneWidget);
      expect(find.text('LAN Sync v2.0'), findsOneWidget);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 20));
      await disposeTestServices(tester, test);
    }
  });

  testWidgets('Дашборд без v2 не показывает плитку V2', (tester) async {
    final test = await createTestServices(tester, isWindows: true);
    try {
      tester.view.physicalSize = const Size(1280, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        testApp(test, const Scaffold(body: SafeArea(child: DashboardScreen()))),
      );
      await _flush(tester);
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('v2-hub-quick-action')), findsNothing);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 20));
      await disposeTestServices(tester, test);
    }
  });
}
