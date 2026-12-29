import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/l10n/l10n.dart';
import 'package:lan_sync/ui/l10n_ui.dart';
import 'package:lan_sync/ui/theme.dart';
import 'package:lan_sync/ui/v2/v2_hub_dialog.dart';
import 'package:lan_sync/v2/media/offline_media_repository.dart'
    show MediaAssetDraft;
import 'package:lan_sync/v2/telegram/telegram_bridge_service.dart'
    show TelegramConsentRequiredException;
import 'package:lan_sync/v2/v2_services.dart';

Future<V2Services> _createV2(
  WidgetTester tester, {
  bool isWindows = true,
  bool isAndroid = false,
}) async {
  late V2Services v2;
  await tester.runAsync(() async {
    final db = AppDatabase(NativeDatabase.memory());
    final store = InMemorySecretStore();
    v2 = await V2Services.create(
      db: db,
      secretStore: store,
      deviceId: 'test-device',
      isAndroid: isAndroid,
      isWindows: isWindows,
    );
  });
  addTearDown(() async {
    // Сначала размонтируем дерево, чтобы UI отписался от Drift-потоков.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 20));
    await tester.pump(const Duration(milliseconds: 20));
    await tester.runAsync(() async {
      await v2.dispose();
    });
    // In-memory БД освобождается GC (см. test/helpers/test_services.dart).
  });
  return v2;
}

Future<void> _settle(WidgetTester tester, {int rounds = 5}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.pump(const Duration(milliseconds: 40));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  await tester.pump(const Duration(milliseconds: 40));
}

Future<void> _pumpHub(
  WidgetTester tester,
  V2Services v2, {
  V2HubSection section = V2HubSection.aiCenter,
  Locale locale = const Locale('ru'),
  Size size = const Size(900, 800),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      locale: locale,
      supportedLocales: const <Locale>[
        Locale('ru'),
        Locale('en'),
        Locale('de'),
        Locale('es'),
      ],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: buildLanSyncTheme(Brightness.light),
      home: Scaffold(
        body: V2HubDialog(
          key: UniqueKey(),
          services: v2,
          initialSection: section,
        ),
      ),
    ),
  );
  await _settle(tester);
}

void main() {
  setUpAll(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  });

  testWidgets('V2HubDialog открывается и переключает все разделы', (
    tester,
  ) async {
    final v2 = await _createV2(tester);
    await _pumpHub(tester, v2);
    expect(find.byKey(const Key('v2-hub-dialog')), findsOneWidget);
    expect(find.text('LAN Sync v2.0'), findsOneWidget);
    for (final section in V2HubSection.values) {
      final nav = find.byKey(Key('v2-nav-${section.name}'));
      expect(nav, findsOneWidget, reason: section.name);
      await tester.ensureVisible(nav);
      await tester.tap(nav);
      await _settle(tester);
      expect(
        find.byKey(ValueKey<String>('v2-panel-${section.name}')),
        findsOneWidget,
        reason: section.name,
      );
      expect(tester.takeException(), isNull, reason: section.name);
    }
    // Повторный проход по разделам не должен накапливать ошибки.
    for (final section in V2HubSection.values.reversed) {
      final nav = find.byKey(Key('v2-nav-${section.name}'));
      await tester.ensureVisible(nav);
      await tester.tap(nav);
      await _settle(tester);
      expect(tester.takeException(), isNull, reason: section.name);
    }
  });

  testWidgets('AI-центр добавляет провайдера с ключом без утечки ключа', (
    tester,
  ) async {
    final v2 = await _createV2(tester);
    await _pumpHub(tester, v2);
    await tester.tap(find.byKey(const Key('v2-ai-add-provider')));
    await _settle(tester);
    expect(find.byKey(const Key('v2-provider-save')), findsOneWidget);
    await tester.enterText(
      find.byKey(const Key('v2-provider-name')),
      'My Gemini',
    );
    await tester.enterText(
      find.byKey(const Key('v2-provider-key')),
      'sk-test-secret-123',
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('v2-provider-save')));
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('My Gemini'), findsOneWidget);
    expect(find.textContaining('sk-test-secret-123'), findsNothing);
    expect(find.textContaining('••'), findsNothing);
    expect(find.text('Ключ сохранён'), findsOneWidget);

    late List<AiProvider> rows;
    late Map<String, String> secrets;
    await tester.runAsync(() async {
      rows = await v2.db.select(v2.db.aiProviders).get();
      secrets = (v2.secretStore as InMemorySecretStore).snapshot;
    });
    expect(rows, hasLength(1));
    expect(rows.first.name, 'My Gemini');
    expect(rows.first.encryptedApiKeyRef, isNotNull);
    expect(rows.first.encryptedApiKeyRef, isNot(contains('sk-test')));
    expect(secrets.values, contains('sk-test-secret-123'));
  });

  testWidgets('Privacy Gate: матрица и переключение STRICT_LOCAL', (
    tester,
  ) async {
    final v2 = await _createV2(tester);
    await _pumpHub(tester, v2);
    await tester.tap(find.byKey(const Key('v2-ai-tab-privacy')));
    await _settle(tester);
    expect(
      find.byKey(const Key('v2-privacy-matrix-STRICT_LOCAL')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('v2-privacy-matrix-SANITIZED_CLOUD')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('v2-privacy-matrix-FULL_CLOUD')),
      findsOneWidget,
    );
    final strictChip = find.byKey(const Key('v2-privacy-level-strictLocal'));
    await tester.ensureVisible(strictChip);
    await tester.tap(strictChip);
    await tester.pump();
    expect(tester.widget<ChoiceChip>(strictChip).selected, isTrue);
    final save = find.byKey(const Key('v2-privacy-save'));
    await tester.ensureVisible(save);
    await tester.tap(save);
    await _settle(tester);
    expect(tester.takeException(), isNull);
    late Object? defaultLevel;
    await tester.runAsync(() async {
      final config = await v2.privacyGate.loadConfig();
      defaultLevel = config.defaultLevel;
    });
    expect(defaultLevel.toString(), 'AiPrivacyLevel.strictLocal');
  });

  testWidgets('Offline-First галерея: пустое состояние, пин и квота', (
    tester,
  ) async {
    final v2 = await _createV2(tester);
    await _pumpHub(tester, v2, section: V2HubSection.offlineGallery);
    final offlineScrollable = find.descendant(
      of: find.byKey(const Key('v2-offline-scroll')),
      matching: find.byType(Scrollable),
    );
    await tester.scrollUntilVisible(
      find.byKey(const Key('v2-offline-empty')),
      200,
      scrollable: offlineScrollable,
    );
    await _settle(tester);
    expect(find.byKey(const Key('v2-offline-empty')), findsOneWidget);
    expect(find.text('Ассетов пока нет'), findsOneWidget);

    late MediaAsset asset;
    await tester.runAsync(() async {
      asset = await v2.offlineMedia.upsertMediaAsset(
        MediaAssetDraft(
          blake3: 'a' * 64,
          relativePath: 'photos/cat.jpg',
          mimeType: 'image/jpeg',
          sizeBytes: 2048,
          createdAtMs: 1700000000000,
          modifiedAtMs: 1700000000000,
        ),
      );
    });
    // Пересоздаём раздел, чтобы таймлайн перечитал БД с новым ассетом.
    await _pumpHub(tester, v2, section: V2HubSection.offlineGallery);
    final offlineScrollable2 = find.descendant(
      of: find.byKey(const Key('v2-offline-scroll')),
      matching: find.byType(Scrollable),
    );
    await tester.scrollUntilVisible(
      find.text('cat.jpg'),
      200,
      scrollable: offlineScrollable2,
    );
    await _settle(tester);
    expect(find.text('cat.jpg'), findsOneWidget);
    final pin = find.byKey(Key('v2-offline-pin-${asset.id}'));
    await tester.ensureVisible(pin);
    await tester.tap(pin);
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('Открепить'), findsOneWidget);
    late MediaAsset? stored;
    await tester.runAsync(() async {
      stored = await v2.offlineMedia.getById(asset.id);
    });
    expect(stored?.isPinned, isTrue);

    // Возвращаемся к шапке с квотой, пересоздав раздел.
    await _pumpHub(tester, v2, section: V2HubSection.offlineGallery);
    final quota = find.byKey(const Key('v2-offline-quota-10'));
    await tester.ensureVisible(quota);
    await tester.tap(quota);
    await _settle(tester);
    expect(tester.widget<ChoiceChip>(quota).selected, isTrue);
    late int quotaGb;
    await tester.runAsync(() async {
      final report = await v2.tieredStorage.buildReport();
      quotaGb = report.quotaGb;
    });
    expect(quotaGb, 10);
  });

  testWidgets('Telegram без согласия блокирует подключение', (tester) async {
    final v2 = await _createV2(tester);
    await _pumpHub(tester, v2, section: V2HubSection.telegram);
    expect(
      find.textContaining('Требуется явное согласие на Telegram-мост'),
      findsWidgets,
    );
    final connect = find.byKey(const Key('v2-telegram-connect'));
    await tester.ensureVisible(connect);
    final button = tester.widget<FilledButton>(connect);
    expect(button.onPressed, isNull);
    await tester.runAsync(() async {
      Object? caught;
      try {
        await v2.telegram.connect();
      } catch (error) {
        caught = error;
      }
      expect(caught, isA<TelegramConsentRequiredException>());
    });
  });

  testWidgets('Питание ПК на не-Windows показывает сообщение без кнопок', (
    tester,
  ) async {
    final v2 = await _createV2(tester, isWindows: false);
    await _pumpHub(tester, v2, section: V2HubSection.power);
    expect(find.byKey(const Key('v2-power-unavailable')), findsOneWidget);
    expect(find.text('Доступно на Windows-ПК'), findsOneWidget);
    expect(find.text('Настроить в один клик'), findsNothing);
    expect(find.text('Настроить питание в один клик?'), findsNothing);
  });

  testWidgets('Голосовой помощник: PTT и Kill-Switch не падают', (
    tester,
  ) async {
    final v2 = await _createV2(tester);
    await _pumpHub(tester, v2, section: V2HubSection.voiceAgent);
    final ptt = find.byKey(const Key('v2-voice-ptt'));
    await tester.ensureVisible(ptt);
    final gesture = await tester.startGesture(tester.getCenter(ptt));
    await tester.pump(const Duration(milliseconds: 40));
    await gesture.up();
    await _settle(tester);
    expect(tester.takeException(), isNull);
    final kill = find.byKey(const Key('v2-voice-kill-switch'));
    await tester.ensureVisible(kill);
    await tester.tap(kill);
    await _settle(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Экосистема ПРО: 7 модулей, Panic Lock и разблокировка', (
    tester,
  ) async {
    final v2 = await _createV2(tester);
    await _pumpHub(tester, v2, section: V2HubSection.proModules);
    for (final wire in const <String>[
      'screen_recall',
      'meeting_scribe',
      'kvm',
      'continuity_clipboard',
      'visual_rpa',
      'trip_guard',
      'self_updater',
    ]) {
      expect(
        find.byKey(Key('v2-pro-module-$wire')),
        findsOneWidget,
        reason: wire,
      );
    }
    final panic = find.byKey(const Key('v2-pro-panic'));
    await tester.ensureVisible(panic);
    await tester.tap(panic);
    await _settle(tester);
    expect(find.byKey(const Key('v2-confirm-ok')), findsOneWidget);
    await tester.tap(find.byKey(const Key('v2-confirm-ok')));
    await _settle(tester, rounds: 8);
    expect(tester.takeException(), isNull);
    expect(v2.proModules.isPanicLocked, isTrue);
    expect(find.text('Panic Lock активен'), findsWidgets);

    final unlock = find.byKey(const Key('v2-pro-unlock'));
    await tester.ensureVisible(unlock);
    await tester.tap(unlock);
    await _settle(tester, rounds: 8);
    expect(tester.takeException(), isNull);
    expect(v2.proModules.isPanicLocked, isFalse);
  });

  testWidgets('Широкий экран 1280: NavigationRail без overflow', (
    tester,
  ) async {
    final v2 = await _createV2(tester);
    await _pumpHub(
      tester,
      v2,
      section: V2HubSection.proModules,
      size: const Size(1280, 900),
    );
    expect(find.byType(NavigationRail), findsOneWidget);
    expect(tester.takeException(), isNull);
    final chatNav = find.byKey(const Key('v2-nav-galleryAssistant'));
    await tester.tap(chatNav);
    await _settle(tester);
    expect(
      find.byKey(const ValueKey<String>('v2-panel-galleryAssistant')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('Локализация en/de/es: заголовки разделов и переключатели', (
    tester,
  ) async {
    expect(
      translateRu('AI-центр и провайдеры', languageCode: 'en'),
      'AI center and providers',
    );
    expect(
      translateRu('AI-центр и провайдеры', languageCode: 'de'),
      'KI-Zentrum und Anbieter',
    );
    expect(
      translateRu('AI-центр и провайдеры', languageCode: 'es'),
      'Centro de IA y proveedores',
    );
    expect(translateRu('Telegram-мост', languageCode: 'en'), 'Telegram bridge');
    expect(translateRu('Экосистема ПРО', languageCode: 'de'), 'PRO-Ökosystem');
    expect(
      translateRu('Голосовой помощник', languageCode: 'es'),
      'Asistente de voz',
    );
    expect(
      translateRu('Offline-First галерея', languageCode: 'en'),
      'Offline-First gallery',
    );
    expect(translateRu('Питание ПК', languageCode: 'de'), 'PC-Energie');

    final v2 = await _createV2(tester);
    await _pumpHub(
      tester,
      v2,
      locale: const Locale('en'),
      size: const Size(900, 800),
    );
    expect(find.text('AI center'), findsOneWidget);
    expect(find.text('Library'), findsOneWidget);
    expect(find.text('Voice'), findsOneWidget);
    expect(find.text('Providers'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Узкий экран 320dp: все разделы без overflow', (tester) async {
    final v2 = await _createV2(tester);
    await _pumpHub(tester, v2, size: const Size(320, 640));
    expect(tester.takeException(), isNull);
    for (final section in V2HubSection.values) {
      final nav = find.byKey(Key('v2-nav-${section.name}'));
      await tester.ensureVisible(nav);
      await tester.tap(nav);
      await _settle(tester);
      expect(
        tester.takeException(),
        isNull,
        reason: 'overflow in ${section.name}',
      );
    }
    // Диалог добавления провайдера на узком экране.
    final aiNav = find.byKey(const Key('v2-nav-aiCenter'));
    await tester.ensureVisible(aiNav);
    await tester.tap(aiNav);
    await _settle(tester);
    await tester.ensureVisible(find.byKey(const Key('v2-ai-add-provider')));
    await tester.tap(find.byKey(const Key('v2-ai-add-provider')));
    await _settle(tester);
    expect(tester.takeException(), isNull, reason: 'provider editor 320dp');
    expect(find.byKey(const Key('v2-provider-save')), findsOneWidget);
  });
}
