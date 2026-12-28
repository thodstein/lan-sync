import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/backup/incremental_backup_service.dart';
import 'package:lan_sync/sync/background/battery_diagnostics_service.dart';
import 'package:lan_sync/ui/l10n_ui.dart';
import 'package:lan_sync/ui/providers.dart';
import 'package:lan_sync/ui/settings/backup_chain_dialog.dart';
import 'package:lan_sync/ui/settings/battery_diagnostics_dialog.dart';
import 'package:lan_sync/ui/theme.dart';

import 'helpers/test_services.dart';

AppServices _withBackup(AppServices base, IncrementalBackupService service) {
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
    incrementalBackup: service,
  );
}

Future<void> _settle(WidgetTester tester, {int rounds = 4}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 40)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  int maxRounds = 40,
}) async {
  for (var i = 0; i < maxRounds && !condition(); i++) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 60)),
    );
    await tester.pump(const Duration(milliseconds: 80));
  }
}

void main() {
  testWidgets('BatteryDiagnosticsDialog: читаемая и нечитаемая среда', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    final test = await createTestServices(tester, isAndroid: true);
    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [appServicesProvider.overrideWithValue(test.services)],
          child: MaterialApp(
            theme: buildLanSyncTheme(Brightness.light),
            locale: const Locale('ru'),
            supportedLocales: const <Locale>[Locale('ru'), Locale('en')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            home: Scaffold(
              body: BatteryDiagnosticsDialog(
                service: BatteryDiagnosticsService(
                  nativeReader: () async => <String, dynamic>{
                    'manufacturer': 'Xiaomi',
                    'brand': 'Redmi',
                    'model': 'Note 12',
                    'sdkInt': 35,
                    'ignoringBatteryOptimizations': false,
                    'powerSaveMode': true,
                    'backgroundRestricted': true,
                  },
                ),
              ),
            ),
          ),
        ),
      );
      await _settle(tester);
      expect(find.text('Фоновая работа и батарея'), findsOneWidget);
      expect(find.textContaining('Надёжность фоновой работы'), findsOneWidget);
      expect(find.text('Фон ограничен системой'), findsOneWidget);
      expect(find.text('Режим экономии заряда'), findsOneWidget);
      expect(
        find.textContaining('Оптимизация батареи включена'),
        findsOneWidget,
      );
      await tester.tap(find.text('Разрешить фон'));
      await _settle(tester);

      // Нечитаемая среда (Windows/тесты).
      await tester.pumpWidget(
        ProviderScope(
          overrides: [appServicesProvider.overrideWithValue(test.services)],
          child: MaterialApp(
            key: const ValueKey<String>('battery-second'),
            theme: buildLanSyncTheme(Brightness.light),
            locale: const Locale('ru'),
            supportedLocales: const <Locale>[Locale('ru'), Locale('en')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            home: Scaffold(
              body: BatteryDiagnosticsDialog(
                key: const ValueKey<String>('battery-second-dialog'),
                service: BatteryDiagnosticsService(androidOverride: false),
              ),
            ),
          ),
        ),
      );
      await _settle(tester);
      expect(
        find.textContaining('Диагностика фоновых ограничений доступна'),
        findsOneWidget,
      );
      expect(
        find.textContaining('На Windows и в тестовой среде'),
        findsOneWidget,
      );
    } finally {
      await disposeTestServices(tester, test);
    }
  });

  testWidgets(
    'BackupChainDialog: цепочка, проверка, ретенция, восстановление',
    (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.625;
      addTearDown(tester.view.reset);
      final test = await createTestServices(tester, isAndroid: false);
      late IncrementalBackupService chain;
      try {
        chain = IncrementalBackupService(
          db: test.services.db,
          crypto: test.services.crypto,
          backupService: test.services.backup,
          deviceName: test.services.deviceName,
          appVersion: '4.0.0',
          secretStore: test.services.secretStore,
        );
        await tester.runAsync(() async {
          await chain.createIncrementalBackup(passphrase: 'backup-pass-123');
          await test.services.db.setKv('chain_key', 'v');
          await chain.createIncrementalBackup(passphrase: 'backup-pass-123');
        });
        final services = _withBackup(test.services, chain);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [appServicesProvider.overrideWithValue(services)],
            child: MaterialApp(
              theme: buildLanSyncTheme(Brightness.light),
              locale: const Locale('ru'),
              supportedLocales: const <Locale>[Locale('ru'), Locale('en')],
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              home: const Scaffold(body: BackupChainDialog()),
            ),
          ),
        );
        await _pumpUntil(
          tester,
          () => find.textContaining('Инкремент ·').evaluate().isNotEmpty,
        );
        expect(find.text('Инкрементальные резервные копии'), findsOneWidget);
        expect(find.textContaining('Полная ·'), findsOneWidget);

        // Создание инкремента: открываем диалог парольной фразы и отменяем.
        await tester.tap(find.text('Инкремент'));
        await _settle(tester);
        expect(find.text('Новый инкремент'), findsOneWidget);
        await tester.tap(find.text('Отмена'));
        await _settle(tester);

        // Проверка цепочки.
        await tester.tap(find.text('Проверить цепочку'));
        await _settle(tester);
        await tester.enterText(find.byType(TextField).last, 'backup-pass-123');
        await tester.tap(find.text('Продолжить'));
        await _pumpUntil(
          tester,
          () => find.textContaining('Цепочка цела').evaluate().isNotEmpty,
        );
        expect(find.textContaining('Цепочка цела'), findsOneWidget);

        // Ретенция и временные файлы.
        await tester.tap(find.text('Очистить старые'));
        await _pumpUntil(
          tester,
          () => find.textContaining('Удалено точек').evaluate().isNotEmpty,
        );
        expect(find.textContaining('Удалено точек'), findsOneWidget);
        await tester.tap(find.text('Временные файлы'));
        await _pumpUntil(
          tester,
          () => find
              .textContaining('Удалено временных файлов')
              .evaluate()
              .isNotEmpty,
        );
        expect(find.textContaining('Удалено временных файлов'), findsOneWidget);

        // Восстановление на точку (диалог пароля + подтверждение).
        await tester.drag(find.byType(ListView), const Offset(0, -400));
        await _settle(tester);
        await tester.tap(find.byTooltip('Восстановить').first);
        await _settle(tester);
        await tester.enterText(find.byType(TextField).last, 'backup-pass-123');
        await tester.tap(find.text('Продолжить'));
        await _settle(tester);
        expect(find.text('Восстановить базу данных?'), findsOneWidget);
        await tester.tap(find.widgetWithText(FilledButton, 'Восстановить'));
        await _pumpUntil(
          tester,
          () => find
              .textContaining('Восстановлено на точку')
              .evaluate()
              .isNotEmpty,
        );
        expect(find.textContaining('Восстановлено на точку'), findsOneWidget);

        // Ротация ключа (та же фраза).
        await tester.drag(find.byType(ListView), const Offset(0, 500));
        await _settle(tester);
        await tester.tap(find.text('Ротация ключа'));
        await _settle(tester);
        await tester.enterText(find.byType(TextField).last, 'backup-pass-123');
        await tester.tap(find.text('Продолжить'));
        await _settle(tester);
        expect(
          find.text('Новая парольная фраза (можно оставить прежней)'),
          findsOneWidget,
        );
        await tester.tap(find.text('Продолжить'));
        await _pumpUntil(
          tester,
          () => find
              .textContaining('Ключ цепочки ротирован')
              .evaluate()
              .isNotEmpty,
          maxRounds: 80,
        );
        expect(find.textContaining('Ключ цепочки ротирован'), findsOneWidget);
      } finally {
        await disposeTestServices(tester, test);
      }
    },
  );
}
