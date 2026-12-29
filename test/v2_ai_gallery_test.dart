import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show OrderingTerm, Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/sync/media/exif_sanitizer.dart';
import 'package:lan_sync/v2/ai/ai_gallery_service.dart';
import 'package:lan_sync/v2/ai/ai_router_engine.dart';
import 'package:lan_sync/v2/ai/privacy_gate.dart';
import 'package:lan_sync/v2/media/vector_index.dart';

class _TestEmbedder implements TextEmbedder {
  @override
  String get modelId => 'test-siglip';

  @override
  int get dimensions => 512;

  @override
  Future<List<double>> embedText(String text) async {
    final vector = List<double>.filled(512, 0.0);
    final lower = text.toLowerCase();
    if (lower.contains('кот') || lower.contains('кош')) {
      vector[0] = 1;
    } else if (lower.contains('пляж') || lower.contains('море')) {
      vector[1] = 1;
    } else if (lower.contains('машин')) {
      vector[2] = 1;
    } else {
      vector[3] = 1;
    }
    return vector;
  }
}

List<double> _oneHot(int index) {
  final vector = List<double>.filled(512, 0.0);
  vector[index] = 1;
  return vector;
}

class _GalleryFakeAdapter implements AiProviderAdapter {
  String text = 'Ответ по галерее';
  List<String> streamChunks = const <String>['Ответ ', 'по ', 'галерее'];
  Object? error;
  int latencyMs = 12;
  final List<AiRequest> requests = <AiRequest>[];
  final List<String?> apiKeys = <String?>[];

  @override
  Future<AiProviderRawResponse> send(
    AiProviderConfig config,
    AiRequest request, {
    String? apiKey,
  }) async {
    requests.add(request);
    apiKeys.add(apiKey);
    if (error != null) {
      throw error!;
    }
    return AiProviderRawResponse(
      text: text,
      modelId: config.resolvedModelId,
      latencyMs: latencyMs,
      promptTokens: 10,
      completionTokens: 5,
    );
  }

  @override
  Stream<AiAdapterChunk> stream(
    AiProviderConfig config,
    AiRequest request, {
    String? apiKey,
  }) async* {
    requests.add(request);
    apiKeys.add(apiKey);
    if (error != null) {
      throw error!;
    }
    for (final chunk in streamChunks) {
      yield AiAdapterChunk(delta: chunk);
    }
    yield const AiAdapterChunk(
      delta: '',
      done: true,
      promptTokens: 10,
      completionTokens: 5,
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

Uint8List _jpegWithGps(int width, int height) {
  final image = img.Image(width: width, height: height);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      image.setPixelRgb(x, y, 200, (x * 255) ~/ width, (y * 255) ~/ height);
    }
  }
  final jpeg = Uint8List.fromList(img.encodeJpg(image, quality: 80));
  final tiff = BytesBuilder()
    ..add(<int>[0x49, 0x49, 0x2A, 0x00, 0x08, 0x00, 0x00, 0x00])
    ..add(<int>[0x01, 0x00])
    ..add(<int>[0x25, 0x88])
    ..add(<int>[0x04, 0x00, 0x00, 0x00])
    ..add(<int>[0x01, 0x00, 0x00, 0x00])
    ..add(<int>[0x01, 0x00, 0x00, 0x00])
    ..add(<int>[0x00, 0x00, 0x00, 0x00]);
  final payload = <int>[0x45, 0x78, 0x69, 0x66, 0, 0, ...tiff.toBytes()];
  final length = payload.length + 2;
  return (BytesBuilder()
        ..add(<int>[
          0xFF,
          0xD8,
          0xFF,
          0xE1,
          (length >> 8) & 0xFF,
          length & 0xFF,
        ])
        ..add(payload)
        ..add(jpeg.sublist(2)))
      .toBytes();
}

Future<void> _insertAsset(
  AppDatabase db, {
  required String id,
  required String blake3,
  String relativePath = '',
  String mimeType = 'image/jpeg',
  int createdAtMs = 1767225600000,
  int sizeBytes = 1024,
  String metadataJson = '{}',
  String? privacyOverride,
  bool isTrashed = false,
  bool isPinned = false,
  String? caption,
  String? category,
  String? extractedText,
}) async {
  await db
      .into(db.mediaAssets)
      .insert(
        MediaAssetsCompanion.insert(
          id: id,
          blake3: blake3,
          relativePath: Value(relativePath),
          mimeType: Value(mimeType),
          createdAtMs: Value(createdAtMs),
          modifiedAtMs: Value(createdAtMs),
          sizeBytes: Value(sizeBytes),
          metadataJson: Value(metadataJson),
          privacyOverride: Value(privacyOverride),
          isTrashed: Value(isTrashed),
          isPinned: Value(isPinned),
        ),
      );
  if (caption != null || category != null || extractedText != null) {
    await db
        .into(db.aiAssetAnnotations)
        .insert(
          AiAssetAnnotationsCompanion.insert(
            id: 'ann_$id',
            assetId: id,
            captionRu: Value(caption ?? ''),
            extractedText: Value(extractedText ?? ''),
            detectedCategory: Value(category),
            createdAtMs: Value(createdAtMs),
            updatedAtMs: Value(createdAtMs),
          ),
        );
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late AppDatabase db;
  late InMemorySecretStore secrets;
  late _GalleryFakeAdapter fakeAdapter;
  late AiRouterEngine router;
  late VectorIndexService vectorIndex;
  late AskGalleryService service;
  late int tick;

  DateTime clock() =>
      DateTime.fromMillisecondsSinceEpoch(1767225600000 + tick++);

  setUp(() async {
    tick = 0;
    db = AppDatabase(NativeDatabase.memory());
    secrets = InMemorySecretStore();
    fakeAdapter = _GalleryFakeAdapter();
    router = AiRouterEngine(
      db: db,
      secretStore: secrets,
      adapters: <AiProviderKind, AiProviderAdapter>{
        AiProviderKind.ollama: fakeAdapter,
        AiProviderKind.gemini: fakeAdapter,
      },
      now: clock,
    );
    await router.saveProvider(
      const AiProviderConfig(
        id: 'local-llm',
        kind: AiProviderKind.ollama,
        name: 'Local LLM',
        endpoint: 'http://127.0.0.1:11434',
        modelId: 'qwen2.5vl:7b',
        supportsVision: true,
        priority: 10,
      ),
    );
    vectorIndex = VectorIndexService(db, clock: clock);
    service = AskGalleryService(
      db: db,
      router: router,
      embedder: _TestEmbedder(),
      vectorIndex: vectorIndex,
      now: clock,
    );

    await _insertAsset(
      db,
      id: 'a-cat',
      blake3: 'blake3-cat',
      relativePath: 'Фото/кот.jpg',
      caption: 'Рыжий кот на подоконнике',
      category: 'other',
      extractedText: 'кот',
    );
    await _insertAsset(
      db,
      id: 'a-beach',
      blake3: 'blake3-beach',
      relativePath: 'Фото/пляж.jpg',
      caption: 'Пляж и море',
      category: 'other',
    );
    await _insertAsset(
      db,
      id: 'a-car',
      blake3: 'blake3-car',
      relativePath: 'Фото/машина.jpg',
      caption: 'Красная машина',
      category: 'other',
    );
    await vectorIndex.upsertVector(
      assetId: 'a-cat',
      modelId: 'test-siglip',
      vector: _oneHot(0),
    );
    await vectorIndex.upsertVector(
      assetId: 'a-beach',
      modelId: 'test-siglip',
      vector: _oneHot(1),
    );
    await vectorIndex.upsertVector(
      assetId: 'a-car',
      modelId: 'test-siglip',
      vector: _oneHot(2),
    );
  });

  tearDown(() async {
    await db.close();
  });

  group('AskGalleryService: поиск', () {
    test('top-k поиск по vec_clip_embeddings с карточками и порогом', () async {
      final outcome = await service.searchGallery('Покажи кота');
      expect(outcome.hits, isNotEmpty);
      expect(outcome.hits.first.assetId, 'a-cat');
      expect(outcome.hits.first.score, greaterThan(0.9));
      expect(outcome.hits.length, 1);
      final card = outcome.hits.first.card;
      expect(card.blake3, 'blake3-cat');
      expect(card.caption, 'Рыжий кот на подоконнике');
      expect(card.mimeType, 'image/jpeg');

      final lowThreshold = await service.searchGallery(
        'Покажи кота',
        thresholdOverride: -1.0,
      );
      expect(lowThreshold.hits.length, 3);
      final top1 = await service.searchGallery(
        'Покажи кота',
        thresholdOverride: -1.0,
        topKOverride: 1,
      );
      expect(top1.hits.length, 1);
      expect(top1.hits.first.assetId, 'a-cat');

      final noHits = await service.searchGallery('неизвестный запрос');
      expect(noHits.hits, isEmpty);
      final emptyQuery = await service.searchGallery('   ');
      expect(emptyQuery.hits, isEmpty);
    });

    test('buildGalleryPrompt содержит карточки с id/blake3/mime/датой', () {
      final prompt = service.buildGalleryPrompt(
        'Где кот?',
        const <GalleryAssetCard>[
          GalleryAssetCard(
            assetId: 'a-cat',
            blake3: 'blake3-cat',
            mimeType: 'image/jpeg',
            createdAtMs: 1767225600000,
            caption: 'Рыжий кот',
            score: 0.99,
          ),
        ],
      );
      expect(prompt, contains('Где кот?'));
      expect(prompt, contains('a-cat'));
      expect(prompt, contains('blake3-cat'));
      expect(prompt, contains('image/jpeg'));
      expect(prompt, contains('Рыжий кот'));
      expect(prompt, contains('2026-'));
    });
  });

  group('AskGalleryService: ask / сессии / стриминг', () {
    test(
      'ask сохраняет сессию и сообщения, второй вопрос передаёт историю',
      () async {
        fakeAdapter.text = 'На фото рыжий кот';
        final first = await service.ask('Где кот?');
        expect(first.empty, isFalse);
        expect(first.answer, 'На фото рыжий кот');
        expect(first.assetIds, <String>['a-cat']);
        expect(first.cards.single.caption, 'Рыжий кот на подоконнике');
        expect(first.sessionId, isNotEmpty);
        expect(first.providerId, 'local-llm');
        expect(first.providerLabel, contains('Ollama'));
        expect(first.latencyMs, 12);
        expect(first.promptTokens, 10);
        expect(first.completionTokens, 5);
        expect(first.assistantMessageId, isNotNull);

        final session = await (db.select(
          db.aiChatSessions,
        )..where((t) => t.id.equals(first.sessionId))).getSingle();
        expect(session.title, contains('Где кот?'));
        expect(session.providerId, 'local-llm');

        final messages =
            await (db.select(db.aiChatMessages)
                  ..where((t) => t.sessionId.equals(first.sessionId))
                  ..orderBy([(t) => OrderingTerm.asc(t.createdAtMs)]))
                .get();
        expect(messages.length, 2);
        expect(messages[0].role, 'user');
        expect(messages[0].content, 'Где кот?');
        expect(messages[1].role, 'assistant');
        expect(messages[1].content, 'На фото рыжий кот');
        expect(jsonDecode(messages[1].assetIdsJson), <String>['a-cat']);
        expect(messages[1].providerId, 'local-llm');
        expect(messages[1].tokens, 15);

        final sentPrompt = fakeAdapter.requests.single.prompt;
        expect(sentPrompt, contains('a-cat'));
        expect(sentPrompt, contains('Рыжий кот на подоконнике'));
        expect(fakeAdapter.requests.single.modality, AiModality.text);

        fakeAdapter.text = 'Похоже на мейн-куна';
        final second = await service.ask(
          'А какой породы этот кот?',
          sessionId: first.sessionId,
        );
        expect(second.sessionId, first.sessionId);
        expect(fakeAdapter.requests.length, 2);
        final secondRequest = fakeAdapter.requests[1];
        expect(secondRequest.history.length, 2);
        expect(secondRequest.history[0].role, 'user');
        expect(secondRequest.history[0].content, 'Где кот?');
        expect(secondRequest.history[1].role, 'assistant');
        expect(secondRequest.history[1].content, 'На фото рыжий кот');
        final allMessages = await (db.select(
          db.aiChatMessages,
        )..where((t) => t.sessionId.equals(first.sessionId))).get();
        expect(allMessages.length, 4);
      },
    );

    test('пустой результат не вызывает провайдера и сохраняет ответ', () async {
      final result = await service.ask('Найди что-то неизвестное');
      expect(result.empty, isTrue);
      expect(result.assetIds, isEmpty);
      expect(result.cards, isEmpty);
      expect(result.answer, contains('не найдено'));
      expect(fakeAdapter.requests, isEmpty);
      final messages =
          await (db.select(db.aiChatMessages)
                ..where((t) => t.sessionId.equals(result.sessionId))
                ..orderBy([(t) => OrderingTerm.asc(t.createdAtMs)]))
              .get();
      expect(messages.length, 2);
      expect(messages[1].content, result.answer);
    });

    test(
      'стриминг: карточки, дельты, сохранение финального сообщения',
      () async {
        fakeAdapter.streamChunks = const <String>['Рыжий ', 'кот ', 'спит'];
        final events = await service.askStream('Где кот?').toList();
        expect(events.first.cardsReady, isTrue);
        expect(events.first.cards.single.assetId, 'a-cat');
        final deltas = events
            .where((e) => e.delta.isNotEmpty)
            .map((e) => e.delta)
            .join();
        expect(deltas, 'Рыжий кот спит');
        final done = events.last;
        expect(done.done, isTrue);
        final result = done.result!;
        expect(result.answer, 'Рыжий кот спит');
        expect(result.providerId, 'local-llm');
        expect(result.modelId, 'fake-model');
        expect(result.providerLabel, contains('Ollama'));
        expect(fakeAdapter.requests.single.stream, isTrue);

        final assistant = await (db.select(
          db.aiChatMessages,
        )..where((t) => t.id.equals(result.assistantMessageId!))).getSingle();
        expect(assistant.content, 'Рыжий кот спит');
        expect(assistant.providerId, 'local-llm');
        expect(jsonDecode(assistant.assetIdsJson), <String>['a-cat']);
      },
    );

    test('стриминг пустого результата', () async {
      final events = await service.askStream('Найди неизвестное').toList();
      expect(events.first.cardsReady, isTrue);
      expect(events.first.cards, isEmpty);
      expect(events.any((e) => e.delta.contains('не найдено')), isTrue);
      expect(events.last.done, isTrue);
      expect(events.last.result!.empty, isTrue);
      expect(fakeAdapter.requests, isEmpty);
    });
  });

  group('AskGalleryService: ошибки, отмена, Privacy Gate и картинки', () {
    test('ошибка провайдера оборачивается и не содержит ключей', () async {
      fakeAdapter.error = const AiProviderException(
        kind: AiProviderErrorKind.network,
        message: 'network fail sk-secret-123456',
      );
      await expectLater(
        service.ask('Где кот?'),
        throwsA(
          isA<AskGalleryException>().having(
            (e) => e.message,
            'message',
            isNot(contains('sk-secret-123456')),
          ),
        ),
      );
      final sessions = await db.select(db.aiChatSessions).get();
      expect(sessions.length, 1);
      final messages = await (db.select(
        db.aiChatMessages,
      )..where((t) => t.sessionId.equals(sessions.single.id))).get();
      // Сообщение пользователя сохранено, ответа нет.
      expect(messages.length, 1);
      expect(messages.single.role, 'user');
    });

    test('отмена токеном до и во время запроса', () async {
      final token = AiCancellationToken()..cancel();
      await expectLater(
        service.ask('Где кот?', token: token),
        throwsA(isA<AiRequestCancelledException>()),
      );
      await expectLater(
        service.askStream('Где кот?', token: token).toList(),
        throwsA(isA<AiRequestCancelledException>()),
      );
      expect(fakeAdapter.requests, isEmpty);
    });

    test('изображения из rootDirectory передаются в VLM очищенными (SANITIZED_CLOUD)', () async {
      final tempDir = await Directory.systemTemp.createTemp('lansync_gallery_');
      try {
        final imagesDir = Directory(
          '${tempDir.path}${Platform.pathSeparator}Фото',
        );
        await imagesDir.create(recursive: true);
        final file = File('${imagesDir.path}${Platform.pathSeparator}cat.jpg');
        final original = _jpegWithGps(1600, 1200);
        await file.writeAsBytes(original);

        await _insertAsset(
          db,
          id: 'a-cat-file',
          blake3: 'blake3-cat-file',
          relativePath: 'Фото/cat.jpg',
          caption: 'Кот с GPS',
          category: 'other',
          sizeBytes: original.length,
        );
        await (db.delete(
          db.vecClipEmbeddings,
        )..where((t) => t.assetId.equals('a-cat'))).go();
        await vectorIndex.upsertVector(
          assetId: 'a-cat-file',
          modelId: 'test-siglip',
          vector: _oneHot(0),
        );

        fakeAdapter.text = 'Кот на фото';
        final result = await service.ask(
          'Где кот с GPS?',
          rootDirectory: tempDir.path,
          topKOverride: 1,
        );
        expect(result.assetIds, <String>['a-cat-file']);
        final request = fakeAdapter.requests.single;
        expect(request.images.length, 1);
        final sent = request.images.first;
        expect(sent.relativePath, 'Фото/cat.jpg');
        expect(PrivacyGate.containsMetadataMarkers(sent.bytes), isFalse);
        expect(ExifSanitizer.hasExifGps(sent.bytes), isFalse);
        expect(sent.metadata['sanitized'], isTrue);
        expect(request.modality, AiModality.image);
      } finally {
        await tempDir.delete(recursive: true);
      }
    });

    test('чувствительная директория блокирует облачный провайдер', () async {
      await router.deleteProvider('local-llm');
      await router.saveProvider(
        const AiProviderConfig(
          id: 'cloud-gemini',
          kind: AiProviderKind.gemini,
          name: 'Gemini Cloud',
          priority: 10,
          supportsVision: true,
        ),
        apiKey: 'sk-cloud-key-secret',
      );
      await router.privacyGate.setCloudConsent(true);
      await _insertAsset(
        db,
        id: 'a-secret',
        blake3: 'blake3-secret',
        relativePath: 'Документы/Личное/паспорт.jpg',
        caption: 'Мой паспорт',
        category: 'other',
      );
      await (db.delete(
        db.vecClipEmbeddings,
      )..where((t) => t.assetId.equals('a-cat'))).go();
      await vectorIndex.upsertVector(
        assetId: 'a-secret',
        modelId: 'test-siglip',
        vector: _oneHot(0),
      );
      await expectLater(
        service.ask('Где кот?', topKOverride: 1),
        throwsA(isA<AskGalleryException>()),
      );
      expect(fakeAdapter.requests, isEmpty);
      final audit = await router.privacyGate.recentAudit(limit: 10);
      expect(
        audit.any(
          (entry) =>
              entry.decision == 'BLOCKED' &&
              entry.redactedSummary.contains('STRICT_LOCAL'),
        ),
        isTrue,
      );
    });
  });
}
