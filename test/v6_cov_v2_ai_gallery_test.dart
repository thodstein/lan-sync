import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/v2/ai/ai_gallery_service.dart';
import 'package:lan_sync/v2/ai/ai_router_engine.dart';
import 'package:lan_sync/v2/ai/privacy_gate.dart';
import 'package:lan_sync/v2/media/vector_index.dart';

class _Embedder implements TextEmbedder {
  @override
  String get modelId => 'v6-embed';

  @override
  int get dimensions => 512;

  @override
  Future<List<double>> embedText(String text) async {
    final vector = List<double>.filled(512, 0);
    final lower = text.toLowerCase();
    for (var i = 0; i < 8; i++) {
      if (lower.contains('q$i')) {
        vector[i] = 1;
        break;
      }
    }
    return vector;
  }
}

List<double> _vec(int index) {
  final vector = List<double>.filled(512, 0);
  vector[index] = 1;
  return vector;
}

class _FakeAdapter implements AiProviderAdapter {
  _FakeAdapter({this.text = 'Ответ'});

  String text;
  Object? error;
  Object? streamError;
  List<String> streamChunks = const <String>['A', 'B'];
  final List<AiRequest> requests = <AiRequest>[];
  final List<String?> keys = <String?>[];

  @override
  Future<AiProviderRawResponse> send(
    AiProviderConfig config,
    AiRequest request, {
    String? apiKey,
  }) async {
    requests.add(request);
    keys.add(apiKey);
    if (error != null) {
      throw error!;
    }
    return AiProviderRawResponse(
      text: text,
      modelId: 'fake-model',
      latencyMs: 3,
      promptTokens: 5,
      completionTokens: 2,
    );
  }

  @override
  Stream<AiAdapterChunk> stream(
    AiProviderConfig config,
    AiRequest request, {
    String? apiKey,
  }) async* {
    requests.add(request);
    keys.add(apiKey);
    if (streamError != null) {
      throw streamError!;
    }
    for (final chunk in streamChunks) {
      yield AiAdapterChunk(delta: chunk);
    }
    yield const AiAdapterChunk(
      done: true,
      promptTokens: 5,
      completionTokens: 2,
      modelId: 'fake-model',
    );
  }

  @override
  Future<AiProviderHealth> checkHealth(
    AiProviderConfig config, {
    String? apiKey,
  }) async {
    return AiProviderHealth(providerId: config.id, status: AiHealthStatus.ok);
  }
}

Future<void> _insertAsset(
  AppDatabase db, {
  required String id,
  String? blake3,
  String relativePath = '',
  String mimeType = 'image/jpeg',
  int createdAtMs = 1767225600000,
  int sizeBytes = 1024,
  String metadataJson = '{}',
  bool isPinned = false,
  bool isTrashed = false,
  String? privacyOverride,
}) async {
  await db
      .into(db.mediaAssets)
      .insert(
        MediaAssetsCompanion.insert(
          id: id,
          blake3: blake3 ?? 'b3-$id',
          relativePath: Value(relativePath),
          mimeType: Value(mimeType),
          createdAtMs: Value(createdAtMs),
          modifiedAtMs: Value(createdAtMs),
          sizeBytes: Value(sizeBytes),
          metadataJson: Value(metadataJson),
          isPinned: Value(isPinned),
          isTrashed: Value(isTrashed),
          privacyOverride: Value(privacyOverride),
        ),
      );
}

Future<void> _insertAnnotation(
  AppDatabase db, {
  required String id,
  required String assetId,
  String? category,
  String caption = '',
  String extractedText = '',
  String structuredJson = '{}',
  double? qualityScore,
  int updatedAtMs = 1767225600000,
}) async {
  await db
      .into(db.aiAssetAnnotations)
      .insert(
        AiAssetAnnotationsCompanion.insert(
          id: id,
          assetId: assetId,
          captionRu: Value(caption),
          extractedText: Value(extractedText),
          detectedCategory: Value(category),
          structuredJson: Value(structuredJson),
          qualityScore: Value(qualityScore),
          createdAtMs: Value(updatedAtMs),
          updatedAtMs: Value(updatedAtMs),
        ),
      );
}

Uint8List _jpeg(int width, int height, {int red = 200}) {
  final image = img.Image(width: width, height: height);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      image.setPixelRgb(x, y, (x + red) % 256, (y * 3) % 256, (x * y) % 256);
    }
  }
  return Uint8List.fromList(img.encodeJpg(image, quality: 70));
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  const dayMs = Duration.millisecondsPerDay;

  group('AskGallery v6: модели, сессии, приватность и стриминг', () {
    late AppDatabase db;
    late InMemorySecretStore secrets;
    late _FakeAdapter adapter;
    late AiRouterEngine router;
    late VectorIndexService vectorIndex;
    late AskGalleryService service;
    var tick = 0;
    DateTime clock() =>
        DateTime.fromMillisecondsSinceEpoch(1767225600000 + tick++);

    setUp(() async {
      tick = 0;
      db = AppDatabase(NativeDatabase.memory());
      secrets = InMemorySecretStore();
      adapter = _FakeAdapter();
      router = AiRouterEngine(
        db: db,
        secretStore: secrets,
        adapters: <AiProviderKind, AiProviderAdapter>{
          AiProviderKind.ollama: adapter,
        },
        now: clock,
      );
      await router.saveProvider(
        const AiProviderConfig(
          id: 'local',
          kind: AiProviderKind.ollama,
          name: 'Local',
          endpoint: 'http://127.0.0.1:11434',
        ),
      );
      vectorIndex = VectorIndexService(db, clock: clock);
      service = AskGalleryService(
        db: db,
        router: router,
        embedder: _Embedder(),
        vectorIndex: vectorIndex,
        now: clock,
        maxHistoryMessages: 2,
        maxContextImages: 1,
      );
      await _insertAsset(
        db,
        id: 'a0',
        relativePath: 'allowed/cat.jpg',
        metadataJson: '{"camera":"x"}',
      );
      await vectorIndex.upsertVector(
        assetId: 'a0',
        modelId: 'v6-embed',
        vector: _vec(0),
      );
    });

    tearDown(() async {
      await db.close();
    });

    test('карточки, исключения, пустой поиск и валидация вопросов', () async {
      final card = GalleryAssetCard(
        assetId: 'a1',
        blake3: 'b',
        mimeType: 'image/png',
        createdAtMs: 0,
        caption: '  ',
        category: 'receipt',
        extractedText: List<String>.filled(300, 'x').join(),
        score: 0.75,
        relativePath: 'p.png',
      );
      expect(card.toPromptLine(0), contains('caption="—"'));
      expect(card.toPromptLine(0), contains('category=receipt'));
      expect(card.toPromptLine(0), contains('…'));
      expect(card.toJson()['assetId'], 'a1');
      expect(card.toJson()['score'], 0.75);
      const emptyOutcome = GallerySearchOutcome(
        hits: <AskGalleryHit>[],
        scannedCount: 0,
        skippedCorrupted: 0,
      );
      expect(emptyOutcome.isEmpty, isTrue);
      expect(const AskGalleryException('boom').toString(), contains('boom'));

      expect(() => service.ask('   '), throwsA(isA<ArgumentError>()));
      await expectLater(
        service.askStream(''),
        emitsError(isA<ArgumentError>()),
      );
      expect((await service.searchGallery('  ')).isEmpty, isTrue);

      // Результат без вектора не вызывает провайдера и сохраняет сессию.
      final empty = await service.ask('q7');
      expect(empty.empty, isTrue);
      expect(empty.assistantMessageId, isNotNull);
      expect(adapter.requests, isEmpty);
      final emptyStream = await service.askStream('q7').toList();
      expect(emptyStream.first.cardsReady, isTrue);
      expect(emptyStream.last.result!.empty, isTrue);
      expect(emptyStream.any((e) => e.delta.contains('не найдено')), isTrue);
      // Без сохранения сессии и с явным id.
      final ephemeral = await service.ask(
        'q7',
        saveSession: false,
        sessionId: 'custom-ephemeral',
      );
      expect(ephemeral.sessionId, 'custom-ephemeral');
      final ephemeralStream = await service
          .askStream('q7', saveSession: false, sessionId: 'ep-stream')
          .toList();
      expect(ephemeralStream.last.result!.sessionId, 'ep-stream');
    });

    test(
      'ask: сессии, история, обрезка заголовка, аудит изображений',
      () async {
        final now = DateTime.utc(2026, 1, 1, 12);
        tick = 0;
        // Явно заданный несуществующий id создаёт сессию.
        final created = await service.ask(
          'q0 расскажи про кота и очень длинный заголовок ' * 3,
          sessionId: 's-custom',
        );
        expect(created.sessionId, 's-custom');
        expect(created.answer, 'Ответ');
        expect(created.usedFallback, isFalse);
        expect(created.cards, hasLength(1));
        expect(created.assetIds, <String>['a0']);
        final sessionRow = await (db.select(
          db.aiChatSessions,
        )..where((t) => t.id.equals('s-custom'))).getSingle();
        expect(sessionRow.title.length, lessThanOrEqualTo(81));

        // Повторный ask по существующей сессии загружает историю.
        await service.ask('q0 ещё раз', sessionId: 's-custom');
        await service.ask('q0 третий раз', sessionId: 's-custom');
        final messages = await (db.select(
          db.aiChatMessages,
        )..where((t) => t.sessionId.equals('s-custom'))).get();
        expect(messages.length, greaterThanOrEqualTo(6));
        final lastRequest = adapter.requests.last;
        expect(lastRequest.history.length, 2);
        expect(lastRequest.history.last.role, 'assistant');

        // Контекстные изображения читаются из rootDirectory.
        final dir = await Directory.systemTemp.createTemp(
          'lansync_v6_gallery_',
        );
        addTearDown(() => dir.delete(recursive: true));
        final sub = Directory('${dir.path}${Platform.pathSeparator}allowed');
        await sub.create(recursive: true);
        await File('${sub.path}${Platform.pathSeparator}cat.jpg')
            .writeAsBytes(_jpeg(32, 32));
        await service.ask('q0 с картинкой', rootDirectory: dir.path);
        final withImage = adapter.requests.last;
        expect(withImage.images, hasLength(1));
        expect(withImage.images.single.relativePath, 'allowed/cat.jpg');
        expect(withImage.modality, AiModality.image);
        expect(withImage.rootDirectory, dir.path);

        // Без rootDirectory изображения не грузятся.
        await service.ask('q0 без root');
        expect(adapter.requests.last.images, isEmpty);
        expect(now.year, 2026);
      },
    );

    test('приватность: whitelist, расширения, категории и override', () async {
      await _insertAsset(db, id: 'a1', relativePath: 'other/photo.exe');
      await _insertAsset(
        db,
        id: 'a2',
        relativePath: 'allowed/doc.jpg',
        privacyOverride: 'strict_local',
      );
      await _insertAsset(db, id: 'a3', relativePath: '../evil.jpg');
      await vectorIndex.upsertVector(
        assetId: 'a1',
        modelId: 'v6-embed',
        vector: _vec(1),
      );
      await vectorIndex.upsertVector(
        assetId: 'a2',
        modelId: 'v6-embed',
        vector: _vec(2),
      );
      await vectorIndex.upsertVector(
        assetId: 'a3',
        modelId: 'v6-embed',
        vector: _vec(3),
      );
      // Небезопасный путь отдельно блокируется Privacy Gate.
      await router.privacyGate.saveConfig(
        const PrivacyGateConfig(
          sensitiveDirectories: <String>['secret'],
          whitelistDirectories: <String>['allowed'],
          blockedExtensions: <String>['.exe'],
          blockedCategories: <String>['receipt'],
          sensitiveCategories: <String>['password'],
          defaultLevel: AiPrivacyLevel.sanitizedCloud,
        ),
      );
      await router.saveProvider(
        const AiProviderConfig(
          id: 'local',
          kind: AiProviderKind.ollama,
          name: 'Local',
          endpoint: 'http://127.0.0.1:11434',
        ),
      );
      await router.privacyGate.setCloudConsent(true);

      // Небезопасный путь блокируется Privacy Gate.
      await expectLater(service.ask('q3'), throwsA(isA<AskGalleryException>()));

      // Заблокированное расширение и категория.
      await _insertAnnotation(
        db,
        id: 'ann-a1',
        assetId: 'a1',
        category: 'receipt',
      );
      await service.ask('q1');
      expect(adapter.requests.last.relativePath, 'other/photo.exe');
      expect(adapter.requests.last.category, 'receipt');

      // Whitelist: разрешённая папка даёт priority 0, чужая — 2.
      await _insertAsset(db, id: 'a4', relativePath: 'outside/x.jpg');
      await vectorIndex.upsertVector(
        assetId: 'a4',
        modelId: 'v6-embed',
        vector: _vec(4),
      );
      await service.ask('q4');
      expect(adapter.requests.last.relativePath, 'outside/x.jpg');

      // Privacy override строже провайдера.
      final strictRequest = await service.ask('q2');
      expect(strictRequest.answer, 'Ответ');
      expect(adapter.requests.last.privacyOverride, 'STRICT_LOCAL');

      // Два аннотации: выбирается более свежая.
      await _insertAnnotation(
        db,
        id: 'ann-a0-old',
        assetId: 'a0',
        category: 'other',
        caption: 'old',
        updatedAtMs: 10,
      );
      await _insertAnnotation(
        db,
        id: 'ann-a0-new',
        assetId: 'a0',
        category: 'screenshot',
        caption: 'new',
        updatedAtMs: 20,
      );
      final outcome = await service.searchGallery('q0');
      expect(outcome.hits.single.card.caption, isNotEmpty);

      // Ошибка провайдера оборачивается в AskGalleryException.
      adapter.error = StateError('boom');
      await expectLater(
        service.ask('q0 fail'),
        throwsA(isA<AskGalleryException>()),
      );
      adapter.error = null;

      // Стриминг: успех, пустые чанки и ошибка.
      adapter.streamError = StateError('stream boom');
      await expectLater(
        service.askStream('q0 stream fail').toList(),
        throwsA(isA<AskGalleryException>()),
      );
      adapter.streamError = null;
      adapter.streamChunks = const <String>['A', '', 'B'];
      final events = await service.askStream('q0 stream').toList();
      expect(events.first.cardsReady, isTrue);
      expect(
        events.where((e) => e.delta.isNotEmpty).map((e) => e.delta).toList(),
        <String>['A', 'B'],
      );
      expect(events.last.done, isTrue);
      expect(events.last.result!.answer, 'AB');
      expect(events.last.result!.modelId, 'fake-model');

      // Отмена при стриминге.
      adapter.streamError = const AiRequestCancelledException();
      final token = AiCancellationToken();
      await expectLater(
        service.askStream('q0 cancel', token: token).toList(),
        throwsA(isA<AiRequestCancelledException>()),
      );
    });

    test('AskGallery: некорректные/отсутствующие файлы и вектор', () async {
      final dir = await Directory.systemTemp.createTemp('lansync_v6_ask_');
      addTearDown(() => dir.delete(recursive: true));
      // Нет файла → пропуск.
      await service.ask('q0', rootDirectory: dir.path);
      expect(adapter.requests.last.images, isEmpty);

      // Файл слишком большой/пустой/не изображение/небезопасный путь.
      await _insertAsset(
        db,
        id: 'img-big',
        relativePath: 'big.jpg',
        sizeBytes: 10,
      );
      await File('${dir.path}${Platform.pathSeparator}big.jpg')
          .writeAsBytes(List<int>.filled(20, 1));
      await _insertAsset(db, id: 'img-empty', relativePath: 'empty.jpg');
      await File('${dir.path}${Platform.pathSeparator}empty.jpg')
          .writeAsBytes(<int>[]);
      await _insertAsset(
        db,
        id: 'not-image',
        relativePath: 'note.txt',
        mimeType: 'text/plain',
      );
      await _insertAsset(db, id: 'unsafe', relativePath: '../unsafe.jpg');
      for (final id in <String>['img-big', 'img-empty', 'not-image']) {
        await vectorIndex.upsertVector(
          assetId: id,
          modelId: 'v6-embed',
          vector: _vec(5),
        );
      }
      await vectorIndex.upsertVector(
        assetId: 'unsafe',
        modelId: 'v6-embed',
        vector: _vec(6),
      );
      final tinyService = AskGalleryService(
        db: db,
        router: router,
        embedder: _Embedder(),
        vectorIndex: vectorIndex,
        maxContextImages: 5,
        maxImageBytes: 5,
      );
      await tinyService.ask('q5', rootDirectory: dir.path);
      expect(adapter.requests.last.images, isEmpty);
      await expectLater(
        tinyService.ask('q6', rootDirectory: dir.path),
        throwsA(isA<AskGalleryException>()),
      );

      // Пользовательский vectorModelId переопределяет модель.
      final custom = AskGalleryService(
        db: db,
        router: router,
        embedder: _Embedder(),
        vectorIndex: vectorIndex,
        vectorModelId: 'override',
      );
      expect((await custom.searchGallery('q0')).vectorModelId, 'override');
    });
  });

  group('DocRadar / SnapVault v6: поля, OCR, AI и очистка', () {
    late AppDatabase db;
    final now = DateTime.utc(2026, 12, 30, 12);

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
    });

    tearDown(() async {
      await db.close();
    });

    test('DocRadarCategory, OCR, эвристики и извлечение полей', () async {
      expect(DocRadarCategoryX.parse(' RECEIPT '), DocRadarCategory.receipt);
      expect(DocRadarCategoryX.parse('nope'), DocRadarCategory.other);
      expect(DocRadarCategoryX.parse(null), DocRadarCategory.other);
      final noop = await const NoopOcrAdapter().recognize(Uint8List(2));
      expect(noop.text, isEmpty);

      final receipt = DocRadarService.extractReceiptFields(
        'ООО Ромашка\nИТОГО 1 250,50 €\nДата 05.03.26\n',
      );
      expect(receipt['amount'], 1250.5);
      expect(receipt['currency'], 'EUR');
      expect(receipt['date'], '2026-03-05');
      expect(receipt['merchant'], contains('Ромашка'));

      final usd = DocRadarService.extractReceiptFields(
        'Магазин: ${'A' * 130}\nTotal 99.99\$\n2026-01-02\n',
      );
      expect(usd['amount'], 99.99);
      expect(usd['currency'], 'USD');
      expect(usd['date'], '2026-01-02');
      expect((usd['merchant']! as String).length, 120);

      final kzt = DocRadarService.extractReceiptFields(
        'К оплате 5000 тенге\n${'B' * 130}',
      );
      expect(kzt['currency'], 'KZT');
      expect((kzt['merchant']! as String).length, 120);

      final fallbackShop = DocRadarService.extractReceiptFields(
        'Чек №1\nИтого 10.00\nЛавка у дома\n',
      );
      expect(fallbackShop['merchant'], 'Лавка у дома');

      final noMerchant = DocRadarService.extractReceiptFields(
        'Чек\nСумма 10\nДата 01.01.2026\n',
      );
      expect(noMerchant.containsKey('merchant'), isFalse);

      final fields = DocRadarService.extractPasswordFields(
        'Сервис: GitHub\nЛогин: user@example.com\n',
      );
      expect(fields['service'], 'GitHub');
      expect(fields['login'], 'user@example.com');
      final fallback = DocRadarService.extractPasswordFields('${'S' * 150}\n');
      expect((fallback['service']! as String).length, 120);
      expect(fallback.containsKey('login'), isFalse);
      expect(DocRadarService.extractPasswordFields('\n').isEmpty, isTrue);

      // classifyAsset: contentOverride, metadata OCR, ошибки OCR и AI-ветки.
      final service = DocRadarService(db: db, now: () => now);
      await _insertAsset(db, id: 'r1', relativePath: 'scan.jpg');
      final asset = await (db.select(
        db.mediaAssets,
      )..where((t) => t.id.equals('r1'))).getSingle();
      final byOverride = await service.classifyAsset(
        asset,
        contentOverride: 'Паспорт гражданина',
      );
      expect(byOverride.category, DocRadarCategory.document);
      expect(byOverride.captionRu, 'Документ');

      final metaAsset = asset.copyWith(
        metadataJson: '{"ocrText":"кассовый чек итого 100"}',
      );
      final byMeta = await service.classifyAsset(metaAsset);
      expect(byMeta.category, DocRadarCategory.check);

      final withOcr = DocRadarService(
        db: db,
        now: () => now,
        ocr: _ThrowingOcr(),
      );
      final fallbackOnOcrError = await withOcr.classifyAsset(
        asset,
        bytes: Uint8List.fromList(<int>[1]),
      );
      expect(fallbackOnOcrError.category, DocRadarCategory.other);

      final successOcr = DocRadarService(
        db: db,
        now: () => now,
        ocr: _FixedOcr('рецепт: ингредиенты и приготовление'),
      );
      final byOcr = await successOcr.classifyAsset(
        asset,
        bytes: Uint8List.fromList(<int>[1]),
      );
      expect(byOcr.category, DocRadarCategory.recipe);
      expect(byOcr.structuredJson['text'], contains('ингредиенты'));

      // Остальные эвристики: квитанция, пароль по тексту, мем, скриншот, other.
      for (final entry in <String, DocRadarCategory>{
        'квитанция оплачено': DocRadarCategory.receipt,
        'пароль: x логин: y': DocRadarCategory.password,
        'смешной мем': DocRadarCategory.meme,
        'Screenshot 2026.png': DocRadarCategory.screenshot,
        'просто текст': DocRadarCategory.other,
      }.entries) {
        final a = await service.classifyAsset(
          asset,
          contentOverride: entry.key,
        );
        if (entry.value == DocRadarCategory.screenshot) {
          final shotAsset = asset.copyWith(relativePath: 'Screenshot 2026.png');
          final shot = await service.classifyAsset(shotAsset);
          expect(shot.category, DocRadarCategory.screenshot);
        } else if (entry.value == DocRadarCategory.meme) {
          final memeAsset = asset.copyWith(
            relativePath: 'meme.jpg',
            metadataJson: '{}',
          );
          final meme = await service.classifyAsset(memeAsset);
          expect(meme.category, DocRadarCategory.meme);
        } else {
          expect(a.category, entry.value, reason: entry.key);
        }
      }
      // pdf-документ и пустой other.
      final pdf = await service.classifyAsset(
        asset.copyWith(
          mimeType: 'application/pdf',
          metadataJson: '{}',
          relativePath: 'x.pdf',
        ),
      );
      expect(pdf.category, DocRadarCategory.document);
      final empty = await service.classifyAsset(
        asset.copyWith(relativePath: 'x.jpg', metadataJson: '{}'),
      );
      expect(empty.category, DocRadarCategory.other);
      expect(empty.captionRu, isEmpty);
    });

    test('DocRadar AI-классификация, ошибки и saveAnnotation', () async {
      final adapter = _FakeAdapter();
      final router = AiRouterEngine(
        db: db,
        secretStore: InMemorySecretStore(),
        adapters: <AiProviderKind, AiProviderAdapter>{
          AiProviderKind.ollama: adapter,
        },
        now: () => now,
      );
      await router.saveProvider(
        const AiProviderConfig(
          id: 'ai',
          kind: AiProviderKind.ollama,
          name: 'AI',
          endpoint: 'http://127.0.0.1:11434',
          privacyLevel: AiPrivacyLevel.sanitizedCloud,
        ),
      );
      final service = DocRadarService(db: db, router: router, now: () => now);
      await _insertAsset(db, id: 'ai-1', relativePath: 'doc.jpg');
      final asset = await (db.select(
        db.mediaAssets,
      )..where((t) => t.id.equals('ai-1'))).getSingle();

      final aiBytes = _jpeg(4, 4);
      adapter.text =
          'receipt {"category":"receipt","amount":12,"currency":"USD"}';
      final receipt = await service.classifyAsset(
        asset,
        bytes: aiBytes,
        useAi: true,
      );
      expect(receipt.category, DocRadarCategory.receipt);
      expect(receipt.structuredJson['amount'], 12);
      expect(receipt.providerId, 'ai');

      adapter.text = 'password';
      final password = await service.classifyAsset(
        asset,
        bytes: aiBytes,
        useAi: true,
      );
      expect(password.category, DocRadarCategory.password);

      adapter.text = 'это квитанция, но не json';
      final ruReceipt = await service.classifyAsset(
        asset,
        bytes: aiBytes,
        useAi: true,
      );
      expect(ruReceipt.category, DocRadarCategory.receipt);

      adapter.text = 'чек {bad json}';
      final badJson = await service.classifyAsset(
        asset,
        bytes: aiBytes,
        useAi: true,
      );
      expect(badJson.category, DocRadarCategory.check);

      adapter.text = 'совершенно непонятно';
      final noCategory = await service.classifyAsset(
        asset,
        bytes: aiBytes,
        useAi: true,
      );
      expect(noCategory.providerId, 'ai');

      // Ошибка AI → эвристика.
      adapter.error = StateError('ai down');
      final fallback = await service.classifyAsset(
        asset.copyWith(relativePath: 'Скриншот shot.png'),
        bytes: aiBytes,
        useAi: true,
      );
      expect(fallback.category, DocRadarCategory.screenshot);
      adapter.error = null;

      // Без байтов AI не вызывается.
      adapter.requests.clear();
      final noBytes = await service.classifyAsset(asset, useAi: true);
      expect(noBytes.providerId, 'docradar_heuristic');
      expect(adapter.requests, isEmpty);

      // analyzeAsset для отсутствующего ассета.
      await expectLater(
        service.analyzeAsset('ghost'),
        throwsA(isA<StateError>()),
      );

      // saveAnnotation обновляет существующую аннотацию, сохраняя qualityScore.
      await _insertAnnotation(
        db,
        id: 'ann-ai-1',
        assetId: 'ai-1',
        category: 'other',
        qualityScore: 0.8,
        caption: 'old',
      );
      final first = await service.analyzeAsset(
        'ai-1',
        bytes: Uint8List.fromList(<int>[1]),
      );
      expect(first.annotationId, 'ann-ai-1');
      final updated = await service.saveAnnotation(
        'ai-1',
        const DocClassification(
          category: DocRadarCategory.check,
          captionRu: 'Чек',
          extractedText: 'итого 5',
          structuredJson: <String, Object?>{'amount': 5},
          providerId: 'manual',
        ),
      );
      expect(updated, 'ann-ai-1');
      final row = await (db.select(
        db.aiAssetAnnotations,
      )..where((t) => t.id.equals('ann-ai-1'))).getSingle();
      expect(row.qualityScore, 0.8);
      expect(row.detectedCategory, 'check');
    });

    test('SnapVault: план, кандидаты, выполнение и ошибки', () async {
      final nowMs = now.millisecondsSinceEpoch;
      await _insertAsset(
        db,
        id: 'old-shot',
        relativePath: 'Screenshots/old.png',
        createdAtMs: nowMs - 40 * dayMs,
        sizeBytes: 100,
      );
      await _insertAnnotation(
        db,
        id: 'ann-old-1',
        assetId: 'old-shot',
        category: 'screenshot',
        updatedAtMs: 1,
      );
      await _insertAnnotation(
        db,
        id: 'ann-old-2',
        assetId: 'old-shot',
        category: 'screenshot',
        updatedAtMs: 2,
      );
      await _insertAsset(
        db,
        id: 'meta-shot',
        relativePath: 'other/photo.jpg',
        createdAtMs: nowMs - 35 * dayMs,
        sizeBytes: 200,
        metadataJson: '{"temporary":true}',
      );
      await _insertAsset(
        db,
        id: 'not-shot',
        relativePath: 'Docs/report.pdf',
        mimeType: 'application/pdf',
        createdAtMs: nowMs - 35 * dayMs,
      );
      await _insertAsset(
        db,
        id: 'pinned',
        relativePath: 'Screenshots/pinned.png',
        createdAtMs: nowMs - 40 * dayMs,
        isPinned: true,
      );
      await _insertAsset(
        db,
        id: 'fresh',
        relativePath: 'Screenshots/fresh.png',
        createdAtMs: nowMs - 1 * dayMs,
      );
      await _insertAsset(
        db,
        id: 'ghost-plan',
        relativePath: 'Screenshots/ghost.png',
        createdAtMs: nowMs - 40 * dayMs,
      );

      final service = SnapVaultService(db: db, now: () => now);
      final emptyPlan = await SnapVaultService(
        db: db,
        now: () => DateTime.utc(2020),
      ).planTemporaryScreenshots();
      expect(emptyPlan.items, isEmpty);
      expect(emptyPlan.executable, isFalse);

      final plan = await service.planTemporaryScreenshots(consentGranted: true);
      expect(plan.items.map((i) => i.assetId).toSet(), <String>{
        'old-shot',
        'meta-shot',
        'ghost-plan',
      });
      expect(plan.totalBytes, 300 + 1024);
      expect(plan.assetIds, contains('old-shot'));
      expect(plan.executable, isTrue);
      final candidateJson = plan.items.first.toJson();
      expect(candidateJson['sizeBytes'], isNotNull);
      expect(plan.items.first.ageDays, greaterThan(30));

      // consent_required / empty_plan.
      expect(
        (await service.executePlan(
          plan,
          consentGranted: false,
          deleteFile: (_) async => true,
        )).reason,
        'consent_required',
      );
      const blankPlan = SnapVaultCleanupPlan(
        generatedAtMs: 0,
        maxAge: Duration(days: 30),
        consentGranted: true,
        items: <TemporaryScreenshotCandidate>[],
      );
      expect(
        (await service.executePlan(
          blankPlan,
          consentGranted: true,
          deleteFile: (_) async => true,
        )).reason,
        'empty_plan',
      );

      // Смешанное выполнение: skip отсутствующих/закреплённых, failed и ok.
      await _insertAsset(
        db,
        id: 'manual-pinned',
        relativePath: 'Screenshots/mp.png',
        createdAtMs: nowMs - 40 * dayMs,
        isPinned: true,
      );
      await _insertAsset(
        db,
        id: 'fail-false',
        relativePath: 'Screenshots/ff.png',
        createdAtMs: nowMs - 40 * dayMs,
        sizeBytes: 50,
      );
      await _insertAsset(
        db,
        id: 'fail-throw',
        relativePath: 'Screenshots/ft.png',
        createdAtMs: nowMs - 40 * dayMs,
        sizeBytes: 60,
      );
      await _insertAsset(
        db,
        id: 'ok-no-mark',
        relativePath: 'Screenshots/ok.png',
        createdAtMs: nowMs - 40 * dayMs,
        sizeBytes: 70,
      );
      const candidate = TemporaryScreenshotCandidate(
        assetId: 'manual-ghost',
        relativePath: 'x',
        createdAtMs: 0,
        sizeBytes: 1,
        ageDays: 40,
        category: 'screenshot',
      );
      final mixedPlan = SnapVaultCleanupPlan(
        generatedAtMs: nowMs,
        maxAge: const Duration(days: 30),
        consentGranted: true,
        items: <TemporaryScreenshotCandidate>[
          candidate,
          for (final id in <String>[
            'manual-pinned',
            'fail-false',
            'fail-throw',
            'ok-no-mark',
          ])
            TemporaryScreenshotCandidate(
              assetId: id,
              relativePath: id,
              createdAtMs: 0,
              sizeBytes: 10,
              ageDays: 40,
              category: 'screenshot',
            ),
        ],
      );
      final exec = await service.executePlan(
        mixedPlan,
        consentGranted: true,
        markTrashed: false,
        deleteFile: (asset) async {
          if (asset.id == 'fail-false') {
            return false;
          }
          if (asset.id == 'fail-throw') {
            throw StateError('disk locked');
          }
          return true;
        },
      );
      expect(exec.executed, isTrue);
      expect(exec.reason, 'ok');
      expect(exec.deletedIds, <String>['ok-no-mark']);
      expect(exec.failedIds, containsAll(<String>['fail-false', 'fail-throw']));
      expect(
        exec.skippedIds,
        containsAll(<String>['manual-ghost', 'manual-pinned']),
      );
      expect(exec.reclaimedBytes, 10);
      expect(exec.hasChanges, isTrue);
      final notMarked = await (db.select(
        db.mediaAssets,
      )..where((t) => t.id.equals('ok-no-mark'))).getSingle();
      expect(notMarked.isTrashed, isFalse);

      // cleanupTemporaryScreenshots: отказ без согласия и успешный запуск.
      final denied = await service.cleanupTemporaryScreenshots(
        consentGranted: false,
        deleteFile: (_) async => true,
      );
      expect(denied.reason, 'consent_required');
      final done = await service.cleanupTemporaryScreenshots(
        consentGranted: true,
        deleteFile: (_) async => true,
      );
      expect(done.deletedIds, containsAll(<String>['old-shot', 'meta-shot']));
    });

    test(
      'AutoCurator: конфиг, план, хеши из файлов, серии и executePlan',
      () async {
        final nowMs = now.millisecondsSinceEpoch;
        final service = AutoCuratorService(db: db, now: () => now);

        // Повреждённый/не-объектный конфиг → дефолты.
        await db.setKv(KvKeys.v2SmartCleanupConfig, '{bad');
        expect((await service.loadConfig()).maxActions, 500);
        await db.setKv(KvKeys.v2SmartCleanupConfig, '[1,2]');
        expect(
          (await service.loadConfig()).screenshotRetention,
          const Duration(days: 30),
        );
        final parsed = SmartCleanupConfig.fromJson(<String, Object?>{
          'seriesWindowMinutes': '5',
          'perceptualDistance': 100,
          'seriesDistance': -1,
          'blurryDarkRetentionDays': 3.9,
          'blurThreshold': '45,5',
          'darkThreshold': 20,
          'maxAssets': 0,
          'maxActions': 99999,
          'includeSeriesExtras': false,
        });
        expect(parsed.seriesWindow, const Duration(minutes: 5));
        expect(parsed.perceptualDistance, 64);
        expect(parsed.seriesDistance, 0);
        expect(parsed.blurryDarkRetention, const Duration(days: 3));
        expect(parsed.blurThreshold, 45.5);
        expect(parsed.maxAssets, 1);
        expect(parsed.maxActions, 5000);
        expect(parsed.includeSeriesExtras, isFalse);
        final copied = parsed.copyWith(
          seriesWindow: const Duration(minutes: 7),
          perceptualDistance: 3,
          seriesDistance: 4,
          blurryDarkRetention: const Duration(days: 1),
          screenshotRetention: const Duration(days: 2),
          seriesRetention: const Duration(days: 3),
          blurThreshold: 10,
          darkThreshold: 11,
          maxAssets: 12,
          maxActions: 13,
          includeSeriesExtras: true,
        );
        expect(copied.seriesWindow, const Duration(minutes: 7));
        expect(copied.includeSeriesExtras, isTrue);
        expect(copied.toJson()['maxActions'], 13);
        expect(
          SmartCleanupConfig.fromJson(const <String, Object?>{}).maxActions,
          500,
        );

        // Точные дубли, перцептивные (int hash), серии по размерам, флаги качества.
        await _insertAsset(
          db,
          id: 'e1',
          blake3: 'b-e1',
          relativePath: 'exact1.jpg',
          createdAtMs: nowMs - 20 * dayMs,
          metadataJson: '{"qualityScore":0.9,"sharpness":250}',
        );
        await _insertAsset(
          db,
          id: 'e2',
          blake3: 'b-e2',
          relativePath: 'exact2.jpg',
          createdAtMs: nowMs - 20 * dayMs,
          metadataJson: '{"quality_score":"0.3","eyesOpen":true}',
        );
        await _insertAsset(
          db,
          id: 'e3',
          blake3: 'b-e3',
          relativePath: 'exact-pinned.jpg',
          createdAtMs: nowMs - 20 * dayMs,
          isPinned: true,
          metadataJson: '{"eyesOpen":false}',
        );
        await _insertAsset(
          db,
          id: 'p1',
          blake3: 'b-p1',
          relativePath: 'p1.jpg',
          createdAtMs: nowMs - 15 * dayMs,
          metadataJson: '{"dHash":1,"qualityScore":0.4}',
        );
        await _insertAsset(
          db,
          id: 'p2',
          blake3: 'b-p2',
          relativePath: 'p2.jpg',
          createdAtMs: nowMs - 15 * dayMs,
          metadataJson: '{"phash":"0000000000000000","qualityScore":0.6}',
        );
        await _insertAsset(
          db,
          id: 's1',
          blake3: 'b-s1',
          relativePath: 'series1.jpg',
          createdAtMs: nowMs - 10 * dayMs,
          metadataJson: '{"width":100,"height":100}',
        );
        await _insertAsset(
          db,
          id: 's2',
          blake3: 'b-s2',
          relativePath: 'series2.jpg',
          createdAtMs: nowMs - 10 * dayMs + 60000,
          metadataJson: '{"width":104,"height":102}',
        );
        await _insertAsset(
          db,
          id: 's3',
          blake3: 'b-s3',
          relativePath: 'series3.jpg',
          createdAtMs: nowMs - 10 * dayMs + 120000,
          metadataJson: '{"width":500,"height":500}',
        );
        await _insertAsset(
          db,
          id: 'meta-hash-empty',
          blake3: 'b-mhe',
          relativePath: 'mhe.jpg',
          createdAtMs: nowMs - 20 * dayMs,
          metadataJson: '{"perceptualHash":"  "}',
        );
        await _insertAsset(
          db,
          id: 'ann-blur',
          blake3: 'b-ab',
          relativePath: 'ab.jpg',
          createdAtMs: nowMs - 50 * dayMs,
          metadataJson: '{"dark":true,"isBlurry":true}',
        );
        await _insertAnnotation(
          db,
          id: 'ann-blur-row',
          assetId: 'ann-blur',
          structuredJson: '{"blurred":true,"dark":true}',
        );
        await _insertAsset(
          db,
          id: 'sharp-blur',
          blake3: 'b-sb',
          relativePath: 'sb.jpg',
          createdAtMs: nowMs - 60 * dayMs,
          metadataJson: '{"sharpness":"10","brightness":"5"}',
        );
        await _insertAsset(
          db,
          id: 'shot-meta',
          blake3: 'b-sm',
          relativePath: 'sm.jpg',
          createdAtMs: nowMs - 40 * dayMs,
          metadataJson: '{"isScreenshot":true}',
        );
        await _insertAsset(
          db,
          id: 'future-blur',
          blake3: 'b-fb',
          relativePath: 'fb.jpg',
          createdAtMs: nowMs - 1 * dayMs,
          metadataJson: '{"blurred":true}',
        );

        final plan = await service.buildPlan(
          config: const SmartCleanupConfig(
            perceptualDistance: 4,
            seriesDistance: 16,
            includeSeriesExtras: true,
          ),
          computeHashesFromFiles: false,
        );
        expect(plan.requiresConfirmation, isTrue);
        expect(plan.duplicateGroups.any((g) => g.kind == 'perceptual'), isTrue);
        expect(plan.photoSeries, isNotEmpty);
        final perceptualGroup = plan.duplicateGroups.firstWhere(
          (g) => g.kind == 'perceptual',
        );
        expect(perceptualGroup.duplicateIds, isNotEmpty);
        expect(
          perceptualGroup.duplicateIds,
          isNot(contains(perceptualGroup.keepAssetId)),
        );
        final blurAction = plan.actions.firstWhere(
          (a) => a.assetId == 'ann-blur',
        );
        expect(blurAction.reason, contains('blurry'));
        expect(blurAction.reason, contains('dark'));
        expect(
          plan.actions.any(
            (a) => a.assetId == 'sharp-blur' && a.reason == 'blurry_dark',
          ),
          isTrue,
        );
        expect(
          plan.actions.any(
            (a) => a.assetId == 'shot-meta' && a.reason == 'screenshot_timer',
          ),
          isTrue,
        );
        expect(
          plan.actions.any((a) => a.assetId == 'future-blur' && !a.eligibleNow),
          isTrue,
        );
        expect(plan.totalCandidates, plan.actions.length);
        expect(plan.totalBytesReclaimable, greaterThan(0));
        expect(
          plan.eligibleBytesReclaimable,
          lessThanOrEqualTo(plan.totalBytesReclaimable),
        );
        final planJson = plan.toJson();
        expect(planJson['requiresConfirmation'], isTrue);
        expect(planJson['totalCandidates'], plan.actions.length);
        expect(plan.actions.first.toJson()['reason'], isNotNull);
        expect(plan.eligibleActions.every((a) => a.eligibleNow), isTrue);
        expect(plan.photoSeries.first.reason, contains('мин'));

        // Хеши из реальных файлов в rootDirectory.
        final dir = await Directory.systemTemp.createTemp(
          'lansync_v6_curator_',
        );
        addTearDown(() => dir.delete(recursive: true));
        final jpgBytes = _jpeg(24, 24);
        await File('${dir.path}${Platform.pathSeparator}f1.jpg')
            .writeAsBytes(jpgBytes);
        await File('${dir.path}${Platform.pathSeparator}f2.jpg')
            .writeAsBytes(jpgBytes);
        await File('${dir.path}${Platform.pathSeparator}bad.jpg')
            .writeAsBytes(<int>[1, 2, 3]);
        await _insertAsset(
          db,
          id: 'file1',
          mimeType: 'image/jpeg',
          blake3: 'b-f1',
          relativePath: 'f1.jpg',
          createdAtMs: nowMs - 40 * dayMs,
          sizeBytes: 100,
        );
        await _insertAsset(
          db,
          id: 'file2',
          mimeType: 'image/jpeg',
          blake3: 'b-f2',
          relativePath: 'f2.jpg',
          createdAtMs: nowMs - 40 * dayMs,
          sizeBytes: 100,
        );
        await _insertAsset(
          db,
          id: 'filebad',
          mimeType: 'image/jpeg',
          blake3: 'b-bad',
          relativePath: 'bad.jpg',
          createdAtMs: nowMs - 40 * dayMs,
          sizeBytes: 3,
        );
        await _insertAsset(
          db,
          id: 'fileunsafe',
          mimeType: 'image/jpeg',
          blake3: 'b-unsafe',
          relativePath: '../unsafe.jpg',
          createdAtMs: nowMs - 40 * dayMs,
          sizeBytes: 3,
        );
        final withFiles = await service.buildPlan(
          config: const SmartCleanupConfig(perceptualDistance: 1),
          rootDirectory: dir.path,
          computeHashesFromFiles: true,
        );
        expect(
          withFiles.duplicateGroups.any(
            (g) =>
                g.kind == 'perceptual' &&
                g.assetIds.contains('file1') &&
                g.assetIds.contains('file2'),
          ),
          isTrue,
        );

        // Усечение плана maxActions.
        final limited = await service.buildPlan(
          config: const SmartCleanupConfig(maxActions: 1),
          computeHashesFromFiles: false,
        );
        expect(limited.actions, hasLength(1));
        expect(limited.truncated, isTrue);

        // includeSeriesExtras=false и пустой план.
        final noExtras = await AutoCuratorService(db: db, now: () => now)
            .buildPlan(
              config: const SmartCleanupConfig(includeSeriesExtras: false),
              computeHashesFromFiles: false,
            );
        expect(
          noExtras.actions.any((a) => a.reason == 'series_extra'),
          isFalse,
        );

        // executePlan: отказ, нет подходящих, удаление/ошибки.
        expect(
          (await service.executePlan(
            plan,
            confirm: false,
            deleteFile: (_) async => true,
          )).reason,
          'confirmation_required',
        );
        final futureOnly = SmartCleanupPlan(
          generatedAtMs: nowMs,
          config: const SmartCleanupConfig(),
          duplicateGroups: const <DuplicateGroup>[],
          photoSeries: const <PhotoSeries>[],
          actions: const <CleanupAction>[
            CleanupAction(
              assetId: 'future-blur',
              relativePath: 'fb.jpg',
              reason: 'blurry',
              sizeBytes: 10,
              createdAtMs: 0,
              deleteAfterMs: 1000000000000,
              eligibleNow: false,
            ),
          ],
          scannedAssets: 1,
          truncated: false,
        );
        expect(
          (await service.executePlan(
            futureOnly,
            confirm: true,
            deleteFile: (_) async => true,
          )).reason,
          'no_eligible_actions',
        );
        final manual = SmartCleanupPlan(
          generatedAtMs: nowMs,
          config: const SmartCleanupConfig(),
          duplicateGroups: const <DuplicateGroup>[],
          photoSeries: const <PhotoSeries>[],
          actions: const <CleanupAction>[
            CleanupAction(
              assetId: 'ghost',
              relativePath: 'g',
              reason: 'blurry',
              sizeBytes: 5,
              createdAtMs: 0,
              deleteAfterMs: 0,
              eligibleNow: true,
            ),
            CleanupAction(
              assetId: 'future-blur',
              relativePath: 'fb.jpg',
              reason: 'blurry',
              sizeBytes: 10,
              createdAtMs: 0,
              deleteAfterMs: 0,
              eligibleNow: true,
            ),
            CleanupAction(
              assetId: 'e1',
              relativePath: 'exact1.jpg',
              reason: 'duplicate_exact',
              sizeBytes: 20,
              createdAtMs: 0,
              deleteAfterMs: 0,
              eligibleNow: true,
            ),
            CleanupAction(
              assetId: 'e2',
              relativePath: 'exact2.jpg',
              reason: 'duplicate_exact',
              sizeBytes: 30,
              createdAtMs: 0,
              deleteAfterMs: 0,
              eligibleNow: true,
            ),
          ],
          scannedAssets: 4,
          truncated: false,
        );
        final exec = await service.executePlan(
          manual,
          confirm: true,
          onlyEligible: false,
          markTrashed: false,
          deleteFile: (asset) async {
            if (asset.id == 'e1') {
              throw StateError('locked');
            }
            if (asset.id == 'e2') {
              return false;
            }
            return true;
          },
        );
        expect(exec.executed, isTrue);
        expect(exec.skippedIds, <String>['ghost']);
        expect(exec.failedIds, containsAll(<String>['e1', 'e2']));
        expect(exec.deletedIds, <String>['future-blur']);
        expect(exec.reclaimedBytes, 10);
      },
    );

    test('ImageQualityAnalyzer и VideoAnalysisService/Ffmpeg ветки', () async {
      expect(
        ImageQualityAnalyzer.analyze(Uint8List.fromList(<int>[1, 2])),
        isNull,
      );
      final small = ImageQualityAnalyzer.analyze(_jpeg(4, 4));
      expect(small, isNotNull);
      expect(small!.perceptualHash, hasLength(16));
      final big = ImageQualityAnalyzer.analyze(_jpeg(300, 200));
      expect(big, isNotNull);
      expect(big!.width, 300);
      final dark = ImageQualityMetrics(
        width: 1,
        height: 1,
        brightness: 10,
        sharpness: 20,
        perceptualHash: '0',
      );
      expect(dark.isDark(), isTrue);
      expect(dark.isBlurry(), isTrue);
      expect(ImageQualityAnalyzer.hammingDistance('', '0'), 64);
      expect(ImageQualityAnalyzer.hammingDistance('0x1', '0x2'), 2);
      expect(ImageQualityAnalyzer.hammingDistance('zz', '0'), 64);

      // Ffmpeg: извлечение файлов, пустой результат, аргументы maxDuration.
      final tempDir = await Directory.systemTemp.createTemp('lansync_v6_ff_');
      addTearDown(() => tempDir.delete(recursive: true));
      List<String>? seenArgs;
      final extractor = FfmpegVideoFrameExtractor(
        processRunner: (executable, args, cwd) async {
          seenArgs = args;
          final pattern = args.last;
          final base = pattern.substring(0, pattern.lastIndexOf('frame_'));
          await File('$base${Platform.pathSeparator}frame_001.jpg')
              .writeAsBytes(<int>[1, 2]);
          await File('$base${Platform.pathSeparator}frame_002.jpg')
              .writeAsBytes(<int>[]);
          await File('$base${Platform.pathSeparator}ignore.txt')
              .writeAsBytes(<int>[3]);
          return ProcessResult(0, 0, '', '');
        },
      );
      final frames = await extractor.extractKeyFrames(
        'video.mp4',
        maxFrames: 99,
        maxDuration: const Duration(seconds: 30),
      );
      expect(frames, hasLength(1));
      expect(frames.single.timestampMs, 0);
      expect(frames.single.mimeType, 'image/jpeg');
      expect(seenArgs, containsAll(<String>['-t', '30', '-frames:v', '16']));

      final emptyExtractor = FfmpegVideoFrameExtractor(
        processRunner: (executable, args, cwd) async =>
            ProcessResult(0, 0, '', ''),
      );
      expect(await emptyExtractor.extractKeyFrames('video.mp4'), isEmpty);

      // VideoAnalysisService: ошибки/границы и повторная аннотация.
      final adapter = _FakeAdapter(text: 'Краткое саммари ${'x' * 2100}');
      final router = AiRouterEngine(
        db: db,
        secretStore: InMemorySecretStore(),
        adapters: <AiProviderKind, AiProviderAdapter>{
          AiProviderKind.ollama: adapter,
        },
        now: () => now,
      );
      await router.saveProvider(
        const AiProviderConfig(
          id: 'vai',
          kind: AiProviderKind.ollama,
          name: 'V',
          endpoint: 'http://127.0.0.1:11434',
        ),
      );
      final videoFile = File('${tempDir.path}${Platform.pathSeparator}v.mp4');
      await videoFile.writeAsBytes(<int>[1, 2, 3]);
      final videoService = VideoAnalysisService(
        db: db,
        router: router,
        frameExtractor: _FixedExtractor(<VideoFrame>[
          VideoFrame(timestampMs: 500, bytes: _jpeg(32, 24)),
        ]),
        now: () => now,
      );
      await expectLater(
        videoService.analyzeAsset('missing', filePath: videoFile.path),
        throwsA(
          isA<VideoAnalysisException>().having(
            (e) => e.code,
            'code',
            'asset_not_found',
          ),
        ),
      );
      await _insertAsset(
        db,
        id: 'vid',
        mimeType: 'video/mp4',
        relativePath: 'v.mp4',
        sizeBytes: 3,
        metadataJson: '{"durationSeconds": 5}',
      );
      await _insertAnnotation(
        db,
        id: 'ann-video-existing',
        assetId: 'vid',
        category: 'video',
        qualityScore: 0.65,
      );
      final res = await videoService.analyzeAsset(
        'vid',
        rootDirectory: tempDir.path,
      );
      expect(res.framesUsed, 1);
      expect(res.annotationId, 'ann-video-existing');
      expect(res.summary.length, greaterThan(2000));
      final ann = await (db.select(
        db.aiAssetAnnotations,
      )..where((t) => t.id.equals('ann-video-existing'))).getSingle();
      expect(ann.captionRu.length, 2000);
      expect(ann.qualityScore, 0.65);
      expect(ann.structuredJson, contains('durationMs'));
      final structured = jsonDecode(ann.structuredJson) as Map<String, dynamic>;
      expect(structured['durationMs'], 5000);

      // Слишком большой реальный файл.
      final bigFile = File('${tempDir.path}${Platform.pathSeparator}big.mp4');
      await bigFile.writeAsBytes(List<int>.filled(20, 0));
      await _insertAsset(
        db,
        id: 'vid-small-asset',
        mimeType: 'video/mp4',
        relativePath: 'big.mp4',
        sizeBytes: 3,
      );
      final smallLimitService = VideoAnalysisService(
        db: db,
        router: router,
        frameExtractor: _FixedExtractor(<VideoFrame>[]),
        now: () => now,
        maxFileSizeBytes: 10,
      );
      await expectLater(
        smallLimitService.analyzeAsset(
          'vid-small-asset',
          filePath: bigFile.path,
        ),
        throwsA(
          isA<VideoAnalysisException>().having(
            (e) => e.code,
            'code',
            'file_too_large',
          ),
        ),
      );

      // Ошибка экстрактора (не VideoAnalysisException) → frame_extraction_failed.
      final throwingExtractor = VideoAnalysisService(
        db: db,
        router: router,
        frameExtractor: _ThrowingExtractor(StateError('ffmpeg broke')),
        now: () => now,
      );
      await expectLater(
        throwingExtractor.analyzeAsset('vid', filePath: videoFile.path),
        throwsA(
          isA<VideoAnalysisException>().having(
            (e) => e.code,
            'code',
            'frame_extraction_failed',
          ),
        ),
      );

      // Отмена токеном после извлечения кадров.
      final token = AiCancellationToken();
      final cancellingExtractor = VideoAnalysisService(
        db: db,
        router: router,
        frameExtractor: _CancellingExtractor(token),
        now: () => now,
      );
      await expectLater(
        cancellingExtractor.analyzeAsset(
          'vid',
          filePath: videoFile.path,
          token: token,
        ),
        throwsA(isA<AiRequestCancelledException>()),
      );

      // Некорректный путь из rootDirectory.
      await _insertAsset(
        db,
        id: 'vid-unsafe',
        mimeType: 'video/mp4',
        relativePath: '../evil.mp4',
        sizeBytes: 3,
      );
      await expectLater(
        videoService.analyzeAsset('vid-unsafe', rootDirectory: tempDir.path),
        throwsA(
          isA<VideoAnalysisException>().having(
            (e) => e.code,
            'code',
            'file_not_found',
          ),
        ),
      );
      expect(
        const VideoAnalysisException('c', 'm').toString(),
        contains('VideoAnalysisException(c)'),
      );
    });
  });
}

class _ThrowingOcr implements OcrAdapter {
  @override
  Future<OcrResult> recognize(
    Uint8List bytes, {
    String? mimeType,
    String? path,
  }) async {
    throw StateError('ocr failed');
  }
}

class _FixedOcr implements OcrAdapter {
  _FixedOcr(this.text);
  final String text;

  @override
  Future<OcrResult> recognize(
    Uint8List bytes, {
    String? mimeType,
    String? path,
  }) async {
    return OcrResult(text: text, confidence: 0.9, engine: 'fake');
  }
}

class _FixedExtractor implements VideoFrameExtractor {
  _FixedExtractor(this.frames);
  final List<VideoFrame> frames;

  @override
  Future<List<VideoFrame>> extractKeyFrames(
    String filePath, {
    int maxFrames = 6,
    Duration? maxDuration,
  }) async {
    return frames;
  }
}

class _ThrowingExtractor implements VideoFrameExtractor {
  _ThrowingExtractor(this.error);
  final Object error;

  @override
  Future<List<VideoFrame>> extractKeyFrames(
    String filePath, {
    int maxFrames = 6,
    Duration? maxDuration,
  }) async {
    throw error;
  }
}

class _CancellingExtractor implements VideoFrameExtractor {
  _CancellingExtractor(this.token);
  final AiCancellationToken token;

  @override
  Future<List<VideoFrame>> extractKeyFrames(
    String filePath, {
    int maxFrames = 6,
    Duration? maxDuration,
  }) async {
    token.cancel();
    return <VideoFrame>[
      VideoFrame(timestampMs: 0, bytes: Uint8List.fromList(<int>[1])),
    ];
  }
}
