import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/ui/l10n_ui.dart';
import 'package:lan_sync/ui/theme.dart';
import 'package:lan_sync/ui/v2/ai_center_section.dart';
import 'package:lan_sync/ui/v2/v2_hub_dialog.dart';
import 'package:lan_sync/v2/ai/ai_router_engine.dart';
import 'package:lan_sync/v2/v2_services.dart';
import 'package:path/path.dart' as p;
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

const String _modelId = 'qwen2.5-vl-7b-q4_k_m';

class _FakePathProvider extends PathProviderPlatform {
  _FakePathProvider(this.root);

  final String root;

  @override
  Future<String?> getApplicationSupportPath() async => root;

  @override
  Future<String?> getTemporaryPath() async => root;

  @override
  Future<String?> getApplicationDocumentsPath() async => root;
}

class _ControlledDownloader implements ModelArtifactDownloader {
  final StreamController<ModelDownloadProgress> _controller =
      StreamController<ModelDownloadProgress>();
  bool cancelled = false;
  String? lastUrlOverride;
  String? lastDestination;
  String? lastModelId;

  @override
  Stream<ModelDownloadProgress> download(
    LocalModelInfo model, {
    required String destinationPath,
    bool resume = true,
    int? maxBytes,
    String? urlOverride,
  }) {
    lastModelId = model.id;
    lastDestination = destinationPath;
    lastUrlOverride = urlOverride;
    Future<void>.microtask(() {
      if (!_controller.isClosed) {
        _controller.add(
          ModelDownloadProgress(
            modelId: model.id,
            filePath: destinationPath,
            receivedBytes: 512,
            totalBytes: 1024,
          ),
        );
      }
    });
    return _controller.stream;
  }

  @override
  void cancel() {
    cancelled = true;
    if (!_controller.isClosed) {
      _controller.addError(
        const ModelDownloadException('cancelled', 'Загрузка отменена'),
      );
      unawaited(_controller.close());
    }
  }

  void complete() {
    if (_controller.isClosed) {
      return;
    }
    _controller.add(
      ModelDownloadProgress(
        modelId: lastModelId ?? _modelId,
        filePath: lastDestination ?? '',
        receivedBytes: 1024,
        totalBytes: 1024,
        done: true,
      ),
    );
    unawaited(_controller.close());
  }

  void fail(String message) {
    if (_controller.isClosed) {
      return;
    }
    _controller.addError(ModelDownloadException('network', message));
    unawaited(_controller.close());
  }
}

Future<V2Services> _createV2(WidgetTester tester) async {
  late V2Services v2;
  await tester.runAsync(() async {
    final db = AppDatabase(NativeDatabase.memory());
    v2 = await V2Services.create(
      db: db,
      secretStore: InMemorySecretStore(),
      deviceId: 'test-models-device',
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

Future<void> _pumpAiHub(WidgetTester tester, V2Services v2) async {
  tester.view.physicalSize = const Size(1000, 900);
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
      home: Scaffold(
        body: V2HubDialog(services: v2, initialSection: V2HubSection.aiCenter),
      ),
    ),
  );
  await _settle(tester);
  await tester.tap(find.byKey(const Key('v2-ai-tab-models')));
  await _settle(tester);
}

Future<void> _pumpAiSection(
  WidgetTester tester,
  V2Services v2, {
  required ModelArtifactDownloader Function() downloaderFactory,
}) async {
  tester.view.physicalSize = const Size(900, 900);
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
      home: Scaffold(
        body: AiCenterSection(
          services: v2,
          initialTab: 1,
          downloaderFactory: downloaderFactory,
        ),
      ),
    ),
  );
  await _settle(tester);
}

Future<void> _setModelUrl(
  WidgetTester tester,
  String url, {
  bool firstClear = true,
}) async {
  final urlButton = find.byKey(const Key('v2-model-url-$_modelId')).first;
  await tester.scrollUntilVisible(
    urlButton,
    300,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.pump();
  await tester.tap(urlButton);
  await _settle(tester, rounds: 2);
  final input = find.byKey(const Key('v2-model-url-input'));
  if (firstClear) {
    await tester.enterText(input, '');
  }
  await tester.enterText(input, url);
  await tester.tap(find.byKey(const Key('v2-model-url-save')));
  await _settle(tester);
}

void main() {
  setUpAll(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  });

  testWidgets(
    'Менеджер моделей: URL валидируется, сохраняется в KV и сбрасывается',
    (tester) async {
      final v2 = await _createV2(tester);
      await _pumpAiHub(tester, v2);

      // До задания URL показывается понятная подсказка, а не кнопка скачивания.
      final downloadButton = find.byKey(
        const Key('v2-model-download-$_modelId'),
      );
      expect(downloadButton, findsNothing);
      expect(
        find.textContaining('URL загрузки не задан — нажмите «Указать URL»'),
        findsWidgets,
      );
      expect(
        find.byKey(const Key('v2-ai-check-local-servers')),
        findsOneWidget,
      );

      final urlButton = find.byKey(const Key('v2-model-url-$_modelId')).first;
      await tester.scrollUntilVisible(
        urlButton,
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pump();
      await tester.tap(urlButton);
      await _settle(tester, rounds: 2);
      expect(find.text('URL загрузки модели'), findsOneWidget);

      // Невалидная схема отклоняется с ошибкой, диалог не закрывается.
      await tester.enterText(
        find.byKey(const Key('v2-model-url-input')),
        'ftp://example.com/model.gguf',
      );
      await tester.tap(find.byKey(const Key('v2-model-url-save')));
      await tester.pump();
      expect(
        find.textContaining('Укажите корректный URL http(s)://'),
        findsOneWidget,
      );
      expect(find.byKey(const Key('v2-model-url-input')), findsOneWidget);

      // Пустая строка с пробелом тоже невалидна (без http/https).
      await tester.enterText(
        find.byKey(const Key('v2-model-url-input')),
        'not a url',
      );
      await tester.tap(find.byKey(const Key('v2-model-url-save')));
      await tester.pump();
      expect(
        find.textContaining('Укажите корректный URL http(s)://'),
        findsOneWidget,
      );

      // Корректный URL сохраняется в KV и показывается в карточке.
      const validUrl = 'https://example.com/models/qwen.gguf';
      await tester.enterText(
        find.byKey(const Key('v2-model-url-input')),
        validUrl,
      );
      await tester.tap(find.byKey(const Key('v2-model-url-save')));
      await _settle(tester);
      expect(find.byKey(const Key('v2-model-url-input')), findsNothing);
      expect(find.text('URL загрузки модели сохранён'), findsOneWidget);
      expect(
        find.textContaining('Пользовательский URL сохранён в KV'),
        findsWidgets,
      );
      expect(find.textContaining(validUrl), findsWidgets);
      expect(
        find.byKey(const Key('v2-model-download-$_modelId')),
        findsWidgets,
      );
      late String? rawKv;
      await tester.runAsync(() async {
        rawKv = await v2.db.getKv('v2_local_model_urls_v1');
      });
      expect(rawKv, isNotNull);
      expect(rawKv, contains('"$_modelId"'));
      expect(rawKv, contains(validUrl));

      // Сброс URL удаляет его из KV и возвращает подсказку.
      final clear = find.byKey(const Key('v2-model-url-clear-$_modelId')).first;
      await tester.scrollUntilVisible(
        clear,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pump();
      await tester.tap(clear);
      await _settle(tester);
      expect(find.text('URL загрузки сброшен'), findsOneWidget);
      late String? rawKvAfter;
      await tester.runAsync(() async {
        rawKvAfter = await v2.db.getKv('v2_local_model_urls_v1');
      });
      expect(rawKvAfter, isNotNull);
      expect(rawKvAfter, isNot(contains(validUrl)));
      expect(
        find.textContaining('URL загрузки не задан — нажмите «Указать URL»'),
        findsWidgets,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Менеджер моделей: прогресс, отмена и ошибки загрузки', (
    tester,
  ) async {
    final supportDir = Directory.systemTemp.createTempSync(
      'lansync_v6_models_',
    );
    final previousPlatform = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _FakePathProvider(supportDir.path);
    addTearDown(() {
      PathProviderPlatform.instance = previousPlatform;
      if (supportDir.existsSync()) {
        supportDir.deleteSync(recursive: true);
      }
    });

    final downloaders = <_ControlledDownloader>[];
    final v2 = await _createV2(tester);
    await _pumpAiSection(
      tester,
      v2,
      downloaderFactory: () {
        final downloader = _ControlledDownloader();
        downloaders.add(downloader);
        return downloader;
      },
    );

    await _setModelUrl(tester, 'https://example.com/qwen.gguf');
    expect(find.byKey(const Key('v2-model-url-input')), findsNothing);

    // 1) Прогресс и отмена.
    final downloadButton = find
        .byKey(const Key('v2-model-download-$_modelId'))
        .first;
    await tester.scrollUntilVisible(
      downloadButton,
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump();
    await tester.tap(downloadButton);
    await _settle(tester, rounds: 3);
    expect(downloaders, hasLength(1));
    expect(downloaders.first.lastModelId, _modelId);
    expect(downloaders.first.lastUrlOverride, 'https://example.com/qwen.gguf');
    expect(
      downloaders.first.lastDestination,
      p.join(supportDir.path, 'models', '$_modelId.gguf'),
    );
    expect(find.textContaining('Загрузка модели: 50%'), findsWidgets);
    final cancel = find.byKey(const Key('v2-model-download-cancel')).first;
    await tester.ensureVisible(cancel);
    await tester.pump();
    await tester.tap(cancel);
    await _settle(tester, rounds: 3);
    expect(downloaders.first.cancelled, isTrue);
    expect(find.text('Загрузка отменена'), findsWidgets);

    // 2) Успешное завершение.
    await tester.ensureVisible(downloadButton);
    await tester.pump();
    await tester.tap(downloadButton);
    await _settle(tester, rounds: 2);
    expect(downloaders, hasLength(2));
    downloaders[1].complete();
    await _settle(tester, rounds: 4);
    expect(find.textContaining('Модель загружена:'), findsOneWidget);
    expect(find.textContaining('Загрузка модели: 50%'), findsNothing);

    // 3) Сетевая ошибка показывается в карточке.
    await tester.ensureVisible(downloadButton);
    await tester.pump();
    await tester.tap(downloadButton);
    await _settle(tester, rounds: 2);
    expect(downloaders, hasLength(3));
    downloaders[2].fail('HTTP 500 при загрузке модели');
    await _settle(tester, rounds: 4);
    expect(find.textContaining('HTTP 500 при загрузке модели'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'AI-центр: кнопка «Проверить Ollama / LM Studio» показывает результат',
    (tester) async {
      final v2 = await _createV2(tester);
      await _pumpAiHub(tester, v2);
      final check = find.byKey(const Key('v2-ai-check-local-servers'));
      await tester.scrollUntilVisible(
        check,
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(check);
      await tester.pump();
      await tester.tap(check);
      // Даём discovery завершиться (таймаут 2 с на сервер).
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 200));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        if (find
            .byKey(const Key('v2-ai-local-check-result'))
            .evaluate()
            .isNotEmpty) {
          break;
        }
      }
      expect(find.byKey(const Key('v2-ai-local-check-result')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('v2-ai-local-check-result')),
          matching: find.textContaining('Ollama'),
        ),
        findsWidgets,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    '«Доноры» → «Проверить Ollama и LM Studio» открывает вкладку моделей',
    (tester) async {
      final v2 = await _createV2(tester);
      tester.view.physicalSize = const Size(1000, 900);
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
          home: Scaffold(
            body: V2HubDialog(
              services: v2,
              initialSection: V2HubSection.donors,
            ),
          ),
        ),
      );
      await _settle(tester);
      final action = find.byKey(const Key('v2-donor-action-check_local_ai'));
      await tester.ensureVisible(action);
      await tester.pump();
      await tester.tap(action);
      await _settle(tester);
      expect(
        find.byKey(const ValueKey<String>('v2-panel-aiCenter')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('v2-ai-check-local-servers')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
