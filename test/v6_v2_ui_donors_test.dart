import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/l10n/l10n.dart';
import 'package:lan_sync/ui/l10n_ui.dart';
import 'package:lan_sync/ui/theme.dart';
import 'package:lan_sync/ui/v2/v2_hub_dialog.dart';
import 'package:lan_sync/v2/media/offline_media_repository.dart';
import 'package:lan_sync/v2/v2_services.dart';

Future<V2Services> _createV2(WidgetTester tester) async {
  late V2Services v2;
  await tester.runAsync(() async {
    final db = AppDatabase(NativeDatabase.memory());
    final store = InMemorySecretStore();
    v2 = await V2Services.create(
      db: db,
      secretStore: store,
      deviceId: 'test-donors-device',
      isAndroid: false,
      isWindows: true,
      clock: () => DateTime.utc(2026, 7, 22, 12),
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

Future<void> _seed(WidgetTester tester, V2Services v2) async {
  await tester.runAsync(() async {
    final media = OfflineMediaRepository(
      v2.db,
      clock: () => DateTime.utc(2026, 7, 22, 12),
    );
    Future<void> add(
      String blake,
      String path,
      String mime,
      int size,
      DateTime created, {
      bool pinned = false,
      bool verified = false,
      bool tg = false,
      double? lat,
      double? lon,
    }) async {
      await media.upsertMediaAsset(
        MediaAssetDraft(
          blake3: blake * 64,
          relativePath: path,
          mimeType: mime,
          sizeBytes: size,
          createdAtMs: created.millisecondsSinceEpoch,
          modifiedAtMs: created.millisecondsSinceEpoch,
          isPinned: pinned,
          syncedVerified: verified,
          syncedTg: tg,
          latitude: lat,
          longitude: lon,
        ),
      );
    }

    await add(
      '1',
      'photos/lake.jpg',
      'image/jpeg',
      2048,
      DateTime.utc(2026, 7, 10),
      pinned: true,
      verified: true,
      lat: 55.0,
      lon: 37.0,
    );
    await add(
      '2',
      'videos/clip.mp4',
      'video/mp4',
      4096,
      DateTime.utc(2026, 6, 5),
      tg: true,
    );
    await add(
      '3',
      'docs/receipt.pdf',
      'application/pdf',
      1024,
      DateTime.utc(2026, 7, 15),
    );
    final phone = await v2.db.upsertPairedDevice(
      name: 'Pixel Phone',
      platform: 'android',
      publicKey: 'cGl4ZWwtcHVibGljLWtleQ==',
      pairedAt: DateTime.utc(2026, 1, 1),
    );
    await v2.db.updatePairedDevicePolicy(
      id: phone.id,
      role: 'trusted',
      lastRoute: 'lan',
      lastSeenAt: DateTime.utc(2026, 7, 22, 11, 58),
    );
    await v2.db.addLog(
      category: 'sync',
      fileName: 'lake.jpg',
      direction: 'in',
      status: 'failed',
      message: 'timeout',
      timestamp: DateTime.utc(2026, 7, 22, 11, 50),
    );
  });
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

Future<void> _pumpHub(
  WidgetTester tester,
  V2Services v2, {
  V2HubSection section = V2HubSection.donors,
  Locale locale = const Locale('ru'),
  Size size = const Size(900, 800),
  double textScale = 1.0,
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
      builder: (context, child) {
        final media = MediaQuery.of(context);
        return MediaQuery(
          data: media.copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        );
      },
      home: Scaffold(
        body: V2HubDialog(services: v2, initialSection: section),
      ),
    ),
  );
  await _settle(tester);
}

void main() {
  setUpAll(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  });

  testWidgets('Раздел «Доноры»: матрица, альбомы, инсайты и здоровье', (
    tester,
  ) async {
    final v2 = await _createV2(tester);
    await _seed(tester, v2);
    await _pumpHub(tester, v2);

    expect(find.byKey(const Key('v2-panel-donors')), findsOneWidget);
    expect(find.byKey(const Key('v2-donor-matrix')), findsOneWidget);
    expect(find.byKey(const Key('v2-donor-albums')), findsOneWidget);
    expect(find.byKey(const Key('v2-donor-insights')), findsOneWidget);
    expect(find.byKey(const Key('v2-donor-templates')), findsOneWidget);
    expect(
      find.byKey(const Key('v2-donor-action-open_gallery')),
      findsOneWidget,
    );
    expect(find.byKey(const Key('v2-donor-hint-quick_send')), findsOneWidget);

    // Матрица: все три честных статуса и поиск/фильтр.
    expect(
      find.descendant(
        of: find.byKey(const Key('v2-donor-matrix')),
        matching: find.text('Immich'),
      ),
      findsWidgets,
    );
    expect(find.text('Реализовано'), findsWidgets);
    expect(find.text('Адаптер'), findsWidgets);
    expect(find.text('Внешний слой'), findsWidgets);
    await tester.ensureVisible(find.byKey(const Key('v2-donor-matrix-search')));
    await tester.pump();
    await tester.enterText(
      find.byKey(const Key('v2-donor-matrix-search')),
      'mistral',
    );
    await tester.pump();
    expect(
      find.descendant(
        of: find.byKey(const Key('v2-donor-matrix')),
        matching: find.textContaining('mistral.rs'),
      ),
      findsWidgets,
    );
    expect(
      find.descendant(
        of: find.byKey(const Key('v2-donor-matrix')),
        matching: find.text('LocalSend'),
      ),
      findsNothing,
    );
    final clear = find.byKey(const Key('v2-donor-matrix-clear'));
    await tester.ensureVisible(clear);
    await tester.pump();
    await tester.tap(clear);
    await tester.pump();
    final externalFilter = find.byKey(const Key('v2-donor-filter-external'));
    await tester.ensureVisible(externalFilter);
    await tester.pump();
    await tester.tap(externalFilter);
    await tester.pump();
    expect(
      find.descendant(
        of: find.byKey(const Key('v2-donor-matrix')),
        matching: find.text('LocalSend'),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byKey(const Key('v2-donor-matrix')),
        matching: find.text('FFmpeg'),
      ),
      findsWidgets,
    );

    // Умные альбомы: месяц 2026-07 содержит 2 ассета (фото + документ).
    expect(
      find.descendant(
        of: find.byKey(const Key('v2-donor-albums')),
        matching: find.textContaining('Июль 2026'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const Key('v2-donor-insights')),
        matching: find.text('Объём медиатеки'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const Key('v2-donor-insights')),
        matching: find.text('Скриншоты'),
      ),
      findsOneWidget,
    );
    expect(find.text('Pixel Phone'), findsOneWidget);
    expect(find.text('Онлайн'), findsWidgets);
    expect(find.text('Ещё не синхронизировалось'), findsOneWidget);
    expect(find.textContaining('Ошибки журнала: 1'), findsOneWidget);
  });

  testWidgets('Доноры → альбом открывает галерею с фильтром альбома', (
    tester,
  ) async {
    final v2 = await _createV2(tester);
    await _seed(tester, v2);
    await _pumpHub(tester, v2);

    final open = find.byKey(const Key('v2-donor-album-open-month:2026-07'));
    await tester.ensureVisible(open);
    await tester.pump();
    await tester.tap(open);
    await _settle(tester);
    expect(find.byKey(const Key('v2-panel-offlineGallery')), findsOneWidget);
    expect(find.byKey(const Key('v2-offline-album-banner')), findsOneWidget);
    expect(find.textContaining('Альбом:'), findsWidgets);
    expect(find.textContaining('Июль 2026'), findsWidgets);
    final scrollable = find.descendant(
      of: find.byKey(const Key('v2-offline-scroll')),
      matching: find.byType(Scrollable),
    );
    await tester.scrollUntilVisible(
      find.text('receipt.pdf'),
      200,
      scrollable: scrollable,
    );
    expect(find.text('receipt.pdf'), findsOneWidget);
    expect(find.text('lake.jpg'), findsOneWidget);
    expect(find.text('clip.mp4'), findsNothing);

    final clearAlbum = find.byKey(const Key('v2-offline-album-clear'));
    await tester.ensureVisible(clearAlbum);
    await tester.pump();
    await tester.tap(clearAlbum);
    await _settle(tester);
    expect(find.byKey(const Key('v2-offline-album-banner')), findsNothing);
    // После сброса альбома доступен и июньский видео-ассет.
    final scrollable2 = find.descendant(
      of: find.byKey(const Key('v2-offline-scroll')),
      matching: find.byType(Scrollable),
    );
    await tester.scrollUntilVisible(
      find.text('clip.mp4'),
      200,
      scrollable: scrollable2,
    );
    expect(find.text('clip.mp4'), findsOneWidget);
  });

  testWidgets('Шаблон промпта из «Доноров» переходит в AI-помощник', (
    tester,
  ) async {
    final v2 = await _createV2(tester);
    await _pumpHub(tester, v2);
    final use = find.byKey(const Key('v2-donor-template-use-describe_photo'));
    await tester.ensureVisible(use);
    await tester.pump();
    await tester.tap(use);
    await _settle(tester);
    expect(find.byKey(const Key('v2-panel-galleryAssistant')), findsOneWidget);
    final field = tester.widget<TextField>(
      find.byKey(const Key('v2-chat-input')),
    );
    expect(
      field.controller?.text,
      contains('Опиши, что изображено на этом фото'),
    );
    // Чипы шаблонов в самом AI-помощнике.
    expect(
      find.byKey(const Key('v2-chat-template-find_documents')),
      findsOneWidget,
    );
    final before = field.controller!.text;
    final nextTemplate = find.byKey(
      const Key('v2-chat-template-find_documents'),
    );
    await tester.ensureVisible(nextTemplate);
    await tester.pump();
    await tester.tap(nextTemplate);
    await tester.pump();
    expect(field.controller!.text, isNot(before));
    expect(field.controller!.text, contains('документы'));
  });

  testWidgets('Быстрые действия: переход в «Систему» и копирование сводки', (
    tester,
  ) async {
    final v2 = await _createV2(tester);
    await _seed(tester, v2);
    String? copied;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            copied =
                (call.arguments as Map<Object?, Object?>)['text'] as String?;
          }
          return null;
        });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });
    await _pumpHub(tester, v2);

    final copy = find.byKey(const Key('v2-donor-action-copy_media_report'));
    await tester.ensureVisible(copy);
    await tester.pump();
    await tester.tap(copy);
    await _settle(tester);
    expect(copied, isNotNull);
    expect(copied, contains('Всего ассетов: 3'));
    expect(copied, contains('Здоровье медиатеки'));

    final system = find.byKey(const Key('v2-donor-action-open_system'));
    await tester.ensureVisible(system);
    await tester.pump();
    await tester.tap(system);
    await _settle(tester);
    expect(find.byKey(const Key('v2-panel-system')), findsOneWidget);
    expect(find.byKey(const Key('v2-system-android-only')), findsOneWidget);

    final checkLocal = v2.donors.quickActions();
    expect(checkLocal.map((a) => a.id), contains('check_local_ai'));
  });

  testWidgets(
    'Локализация en/de/es: «Доноры», «Система» и ключевые заголовки',
    (tester) async {
      expect(translateRu('Доноры', languageCode: 'en'), 'Donors');
      expect(translateRu('Доноры', languageCode: 'de'), 'Spenderprojekte');
      expect(translateRu('Доноры', languageCode: 'es'), 'Donantes');
      expect(translateRu('Система', languageCode: 'en'), 'System');
      expect(translateRu('Умные альбомы', languageCode: 'en'), 'Smart albums');
      expect(
        translateRu('Умные альбомы', languageCode: 'de'),
        'Intelligente Alben',
      );
      expect(
        translateRu('Умные альбомы', languageCode: 'es'),
        'Álbumes inteligentes',
      );
      expect(
        translateRu('Матрица доноров', languageCode: 'en'),
        'Donor matrix',
      );
      expect(
        translateRu('Матрица доноров', languageCode: 'de'),
        'Spender-Matrix',
      );
      expect(
        translateRu('Матрица доноров', languageCode: 'es'),
        'Matriz de donantes',
      );
      expect(
        translateRu('Доступно на Android', languageCode: 'en'),
        'Available on Android',
      );
      expect(
        translateRu('Доступно на Android', languageCode: 'de'),
        'Verfügbar auf Android',
      );
      expect(
        translateRu('Доступно на Android', languageCode: 'es'),
        'Disponible en Android',
      );
      expect(translateRu('Опиши фото', languageCode: 'en'), 'Describe photo');
      expect(translateRu('Опиши фото', languageCode: 'de'), 'Foto beschreiben');
      expect(translateRu('Опиши фото', languageCode: 'es'), 'Describe la foto');
      expect(
        translateRu('Здоровье устройств', languageCode: 'en'),
        'Device health',
      );
      expect(
        translateRu('Здоровье устройств', languageCode: 'de'),
        'Gerätezustand',
      );
      expect(
        translateRu('Здоровье устройств', languageCode: 'es'),
        'Salud de dispositivos',
      );

      expect(
        translateRu('Проверить Ollama / LM Studio', languageCode: 'en'),
        'Check Ollama / LM Studio',
      );
      expect(
        translateRu('Проверить Ollama / LM Studio', languageCode: 'de'),
        'Ollama / LM Studio prüfen',
      );
      expect(
        translateRu('Проверить Ollama / LM Studio', languageCode: 'es'),
        'Comprobar Ollama / LM Studio',
      );

      final v2 = await _createV2(tester);
      await _pumpHub(tester, v2, locale: const Locale('en'));
      expect(find.text('Donors'), findsWidgets);
      expect(find.text('Donors and capabilities'), findsOneWidget);
      expect(find.text('Smart albums'), findsWidgets);
      expect(find.text('Smart albums and search'), findsNothing);
      expect(find.text('Library insights'), findsOneWidget);
      expect(find.text('Donor matrix'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('320dp и textScale 2.0: «Доноры» без overflow', (tester) async {
    final v2 = await _createV2(tester);
    await _seed(tester, v2);
    await _pumpHub(tester, v2, size: const Size(320, 640), textScale: 2.0);
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('v2-panel-donors')), findsOneWidget);
    expect(find.byKey(const Key('v2-donor-matrix')), findsOneWidget);
    // Прокручиваем вниз до матрицы и шаблонов, чтобы отрисовались длинные строки.
    final scroll = find
        .descendant(
          of: find.byKey(const Key('v2-donors-scroll')),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(
      find.byKey(const Key('v2-donor-templates')),
      300,
      scrollable: scroll,
    );
    await _settle(tester, rounds: 2);
    expect(tester.takeException(), isNull);
    await tester.scrollUntilVisible(
      find.byKey(const Key('v2-donor-matrix')),
      300,
      scrollable: scroll,
    );
    await _settle(tester, rounds: 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Все разделы V2 при textScale 2.0 и 1280px: NavigationRail без overflow',
    (tester) async {
      final v2 = await _createV2(tester);
      await _pumpHub(
        tester,
        v2,
        section: V2HubSection.donors,
        size: const Size(1280, 900),
        textScale: 2.0,
      );
      expect(find.byType(NavigationRail), findsOneWidget);
      expect(tester.takeException(), isNull);
      for (final section in V2HubSection.values) {
        final nav = find.byKey(Key('v2-nav-${section.name}'));
        await tester.ensureVisible(nav);
        await tester.pump();
        await tester.tap(nav);
        await _settle(tester, rounds: 3);
        expect(
          find.byKey(ValueKey<String>('v2-panel-${section.name}')),
          findsOneWidget,
          reason: section.name,
        );
        expect(
          tester.takeException(),
          isNull,
          reason: 'textScale 2.0 overflow in ${section.name}',
        );
      }
    },
  );

  testWidgets('Все разделы V2 при 320dp и textScale 1.6 без overflow', (
    tester,
  ) async {
    final v2 = await _createV2(tester);
    await _pumpHub(
      tester,
      v2,
      section: V2HubSection.aiCenter,
      size: const Size(320, 640),
      textScale: 1.6,
    );
    for (final section in V2HubSection.values) {
      final nav = find.byKey(Key('v2-nav-${section.name}'));
      await tester.ensureVisible(nav);
      await tester.pump();
      await tester.tap(nav);
      await _settle(tester, rounds: 3);
      expect(
        tester.takeException(),
        isNull,
        reason: '320dp textScale 1.6 overflow in ${section.name}',
      );
    }
  });
}
