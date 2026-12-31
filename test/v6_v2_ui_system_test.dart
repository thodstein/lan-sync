import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/utils/native_bridge.dart';
import 'package:lan_sync/ui/l10n_ui.dart';
import 'package:lan_sync/ui/theme.dart';
import 'package:lan_sync/ui/v2/v2_hub_dialog.dart';
import 'package:lan_sync/v2/platform/platform_v2_bridge.dart';
import 'package:lan_sync/v2/v2_services.dart';

final TestDefaultBinaryMessenger _messenger =
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

Future<V2Services> _createV2(
  WidgetTester tester, {
  required bool isAndroid,
  PlatformV2Bridge? bridge,
}) async {
  late V2Services v2;
  await tester.runAsync(() async {
    final db = AppDatabase(NativeDatabase.memory());
    v2 = await V2Services.create(
      db: db,
      secretStore: InMemorySecretStore(),
      deviceId: 'test-system-device',
      isAndroid: isAndroid,
      isWindows: !isAndroid,
      platformBridge: bridge,
    );
  });
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 20));
    await tester.pump(const Duration(milliseconds: 20));
    await tester.runAsync(v2.dispose);
  });
  return v2;
}

Future<void> _settle(WidgetTester tester, {int rounds = 6}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.pump(const Duration(milliseconds: 40));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  await tester.pump(const Duration(milliseconds: 40));
}

Future<void> _ensureCentered(WidgetTester tester, Finder finder) async {
  await Scrollable.ensureVisible(tester.element(finder), alignment: 0.5);
  await tester.pump();
}

Future<void> _pumpSystem(
  WidgetTester tester,
  V2Services v2, {
  Size size = const Size(900, 800),
  double textScale = 1.0,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('ru'),
      supportedLocales: const <Locale>[
        Locale('ru'),
        Locale('en'),
        Locale('de'),
        Locale('es'),
      ],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: buildLanSyncTheme(Brightness.light),
      builder: (context, child) {
        return MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        );
      },
      home: Scaffold(
        body: V2HubDialog(services: v2, initialSection: V2HubSection.system),
      ),
    ),
  );
  await _settle(tester);
}

void main() {
  setUpAll(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  });

  tearDown(() {
    _messenger.setMockMethodCallHandler(NativeBridge.channel, null);
    PlatformV2Bridge.resetSharedForTesting();
  });

  testWidgets('Не-Android: «Система» показывает «Доступно на Android»', (
    tester,
  ) async {
    final v2 = await _createV2(tester, isAndroid: false);
    await _pumpSystem(tester, v2);
    expect(find.byKey(const Key('v2-panel-system')), findsOneWidget);
    expect(find.byKey(const Key('v2-system-android-only')), findsOneWidget);
    expect(find.text('Доступно на Android'), findsWidgets);
    expect(find.byKey(const Key('v2-system-launcher')), findsNothing);
    expect(find.byKey(const Key('v2-system-oem')), findsNothing);
    expect(find.byKey(const Key('v2-system-fgs')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Не-Android 320dp textScale 2.0: без overflow', (tester) async {
    final v2 = await _createV2(tester, isAndroid: false);
    await _pumpSystem(tester, v2, size: const Size(320, 640), textScale: 2.0);
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('v2-system-android-only')), findsOneWidget);
  });

  testWidgets('Android mock-каналы: launcher, OEM-фон, FGS и ошибки', (
    tester,
  ) async {
    final calls = <MethodCall>[];
    var currentStyle = 'teal';
    var scheduled = false;
    var intervalMinutes = 60;
    var requireCharging = false;
    var requireUnmetered = false;
    var failSetStyle = false;
    var fgsRunning = true;

    _messenger.setMockMethodCallHandler(NativeBridge.channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'getLauncherIconStyle':
          return currentStyle;
        case 'setLauncherIconStyle':
          if (failSetStyle) {
            throw PlatformException(code: 'UNSUPPORTED', message: 'no alias');
          }
          final args = Map<String, dynamic>.from(call.arguments as Map);
          currentStyle = '${args['style']}';
          return currentStyle;
        case 'getOemBackgroundStatus':
          return <String, dynamic>{
            'scheduled': scheduled,
            'intervalMinutes': intervalMinutes,
            'requireCharging': requireCharging,
            'requireUnmetered': requireUnmetered,
            'requireNetwork': true,
            'lastRunMs': 0,
            'lastScheduleMs': scheduled
                ? DateTime.utc(2026, 7, 22, 12).millisecondsSinceEpoch
                : 0,
            'jobId': 42,
          };
        case 'scheduleOemBackground':
          final args = Map<String, dynamic>.from(call.arguments as Map);
          intervalMinutes = (args['intervalMinutes'] as num).toInt();
          requireCharging = args['requireCharging'] == true;
          requireUnmetered = args['requireUnmetered'] == true;
          scheduled = true;
          return true;
        case 'cancelOemBackground':
          scheduled = false;
          return true;
        case 'getOemBackgroundHints':
          return <String, dynamic>{
            'brand': 'xiaomi',
            'brandRaw': 'Xiaomi',
            'manufacturer': 'Xiaomi',
            'model': '13T',
            'exactAlarmsRecommended': true,
            'steps': <Map<String, dynamic>>[
              <String, dynamic>{
                'id': 'autostart',
                'title': 'Автозапуск',
                'description': 'Включите автозапуск LAN Sync',
              },
              <String, dynamic>{
                'id': 'battery_unrestricted',
                'title': 'Батарея без ограничений',
                'description': 'Разрешите работу в фоне',
              },
            ],
          };
        case 'isCallForegroundServiceRunning':
          return fgsRunning;
        case 'openOemAutostartSettings':
        case 'openBatteryOptimizationSettings':
        case 'requestIgnoreBatteryOptimization':
          return true;
        default:
          return null;
      }
    });

    final bridge = PlatformV2Bridge(
      channel: NativeBridge.channel,
      androidOverride: true,
      windowsOverride: false,
    );
    final v2 = await _createV2(tester, isAndroid: true, bridge: bridge);
    await _pumpSystem(tester, v2);
    expect(find.byKey(const Key('v2-system-launcher')), findsOneWidget);
    expect(find.byKey(const Key('v2-system-oem')), findsOneWidget);
    expect(find.byKey(const Key('v2-system-fgs')), findsOneWidget);
    expect(find.textContaining('Teal'), findsWidgets);
    expect(find.text('Xiaomi / Redmi / POCO'), findsOneWidget);
    expect(find.text('Автозапуск'), findsWidgets);
    expect(find.text('Запущена'), findsOneWidget);

    // Смена иконки через подтверждение (launcher может перезапуститься).
    final classic = find.byKey(const Key('v2-system-icon-classic'));
    await _ensureCentered(tester, classic);
    await tester.tap(classic);
    await _settle(tester);
    expect(find.text('Сменить иконку лаунчера?'), findsOneWidget);
    await tester.tap(find.byKey(const Key('v2-confirm-ok')));
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(
      calls.where((c) => c.method == 'setLauncherIconStyle').last.arguments,
      <String, dynamic>{'style': 'classic'},
    );
    expect(find.text('Иконка лаунчера обновлена'), findsOneWidget);
    expect(tester.widget<ChoiceChip>(classic).selected, isTrue);

    // Ошибка платформы при смене иконки показывается понятно.
    failSetStyle = true;
    final dark = find.byKey(const Key('v2-system-icon-dark'));
    await _ensureCentered(tester, dark);
    await tester.tap(dark);
    await _settle(tester);
    await tester.tap(find.byKey(const Key('v2-confirm-ok')));
    await _settle(tester);
    expect(
      find.text('Смена иконки не поддерживается этой сборкой'),
      findsWidgets,
    );
    expect(tester.takeException(), isNull);

    // OEM: невалидный интервал отклоняется локально.
    final intervalField = find.byKey(const Key('v2-system-oem-interval'));
    await _ensureCentered(tester, intervalField);
    await tester.enterText(intervalField, '5');
    final schedule = find.byKey(const Key('v2-system-oem-schedule'));
    await _ensureCentered(tester, schedule);
    final beforeInvalid = calls
        .where((c) => c.method == 'scheduleOemBackground')
        .length;
    await tester.tap(schedule);
    await _settle(tester);
    expect(
      find.text('Интервал: целое число от 15 до 1440 минут'),
      findsOneWidget,
    );
    expect(
      calls.where((c) => c.method == 'scheduleOemBackground').length,
      beforeInvalid,
    );

    // Валидное планирование с зарядкой.
    await tester.enterText(intervalField, '120');
    final charging = find.byKey(const Key('v2-system-oem-charging'));
    await _ensureCentered(tester, charging);
    await tester.tap(charging);
    await tester.pump();
    await _ensureCentered(tester, schedule);
    await tester.tap(schedule);
    await _settle(tester);
    final scheduleCall = calls
        .where((c) => c.method == 'scheduleOemBackground')
        .last;
    final args = Map<String, dynamic>.from(scheduleCall.arguments as Map);
    expect(args['intervalMinutes'], 120);
    expect(args['requireCharging'], isTrue);
    expect(args['requireUnmetered'], isFalse);
    expect(find.text('OEM-фон запланирован'), findsOneWidget);
    expect(find.text('Запланирован'), findsOneWidget);
    expect(find.text('Интервал: 120 мин'), findsOneWidget);

    // Отмена расписания.
    final cancel = find.byKey(const Key('v2-system-oem-cancel'));
    await _ensureCentered(tester, cancel);
    await tester.tap(cancel);
    await _settle(tester);
    expect(calls.where((c) => c.method == 'cancelOemBackground'), hasLength(1));
    expect(find.text('Не запланирован'), findsOneWidget);

    // Настройки автозапуска/батареи и запрос исключения.
    final autostart = find.byKey(const Key('v2-system-oem-autostart'));
    await _ensureCentered(tester, autostart);
    await tester.tap(autostart);
    await _settle(tester, rounds: 6);
    expect(
      calls.where((c) => c.method == 'openOemAutostartSettings'),
      hasLength(1),
    );
    final batterySettings = find.byKey(
      const Key('v2-system-oem-battery-settings'),
    );
    await _ensureCentered(tester, batterySettings);
    expect(
      tester.widget<OutlinedButton>(batterySettings).onPressed,
      isNotNull,
      reason: 'battery settings button must be enabled',
    );
    await tester.tap(batterySettings);
    await _settle(tester, rounds: 6);
    expect(
      calls.where((c) => c.method == 'openBatteryOptimizationSettings'),
      hasLength(1),
    );
    final exempt = find.byKey(const Key('v2-system-oem-battery-exempt'));
    await _ensureCentered(tester, exempt);
    await tester.tap(exempt);
    await _settle(tester, rounds: 6);
    expect(
      calls.where((c) => c.method == 'requestIgnoreBatteryOptimization'),
      hasLength(1),
    );

    // FGS: только чтение статуса, без запуска службы.
    final fgsRefresh = find.byKey(const Key('v2-system-fgs-refresh'));
    await _ensureCentered(tester, fgsRefresh);
    final beforeFgs = calls
        .where((c) => c.method == 'isCallForegroundServiceRunning')
        .length;
    fgsRunning = false;
    await tester.tap(fgsRefresh);
    await _settle(tester, rounds: 6);
    expect(
      calls.where((c) => c.method == 'isCallForegroundServiceRunning').length,
      beforeFgs + 1,
    );
    expect(find.text('Не запущена'), findsOneWidget);
    expect(
      calls.where((c) => c.method == 'startCallForegroundService'),
      isEmpty,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('Android 320dp textScale 2.0: раздел «Система» без overflow', (
    tester,
  ) async {
    _messenger.setMockMethodCallHandler(NativeBridge.channel, (call) async {
      switch (call.method) {
        case 'getLauncherIconStyle':
          return 'classic';
        case 'getOemBackgroundStatus':
          return <String, dynamic>{
            'scheduled': true,
            'intervalMinutes': 240,
            'requireCharging': true,
            'requireUnmetered': false,
            'requireNetwork': true,
            'lastRunMs': 0,
            'lastScheduleMs': 0,
            'jobId': 1,
          };
        case 'getOemBackgroundHints':
          return <String, dynamic>{
            'brand': 'samsung',
            'brandRaw': 'Samsung',
            'manufacturer': 'Samsung',
            'model': 'S24',
            'exactAlarmsRecommended': true,
            'steps': <Map<String, dynamic>>[
              <String, dynamic>{
                'id': 'autostart',
                'title': 'Автозапуск',
                'description': 'Отключите ограничение фоновой активности',
              },
            ],
          };
        case 'isCallForegroundServiceRunning':
          return false;
        default:
          return null;
      }
    });
    final bridge = PlatformV2Bridge(
      channel: NativeBridge.channel,
      androidOverride: true,
      windowsOverride: false,
    );
    final v2 = await _createV2(tester, isAndroid: true, bridge: bridge);
    await _pumpSystem(tester, v2, size: const Size(320, 640), textScale: 2.0);
    expect(tester.takeException(), isNull);
    final scroll = find
        .descendant(
          of: find.byKey(const Key('v2-system-scroll')),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(
      find.byKey(const Key('v2-system-oem')),
      250,
      scrollable: scroll,
    );
    await _settle(tester, rounds: 6);
    expect(tester.takeException(), isNull);
    await tester.scrollUntilVisible(
      find.byKey(const Key('v2-system-fgs')),
      250,
      scrollable: scroll,
    );
    await _settle(tester, rounds: 6);
    expect(tester.takeException(), isNull);
  });
}
