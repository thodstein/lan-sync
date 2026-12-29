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

Uint8List _makeJpeg(int width, int height) {
  final image = img.Image(width: width, height: height);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      image.setPixelRgb(x, y, (x * 255) ~/ width, 120, (y * 255) ~/ height);
    }
  }
  return Uint8List.fromList(img.encodeJpg(image, quality: 80));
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
  bool isPinned = false,
  bool isTrashed = false,
  String? privacyOverride,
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
  String structuredJson = '{}',
}) async {
  await db
      .into(db.aiAssetAnnotations)
      .insert(
        AiAssetAnnotationsCompanion.insert(
          id: id,
          assetId: assetId,
          captionRu: Value(caption),
          detectedCategory: Value(category),
          structuredJson: Value(structuredJson),
          createdAtMs: const Value(1767225600000),
          updatedAtMs: const Value(1767225600000),
        ),
      );
}

class _FakeOcr implements OcrAdapter {
  _FakeOcr(this.text);

  String text;
  int calls = 0;
  Uint8List? lastBytes;

  @override
  Future<OcrResult> recognize(
    Uint8List bytes, {
    String? mimeType,
    String? path,
  }) async {
    calls++;
    lastBytes = bytes;
    return OcrResult(text: text, confidence: 0.95, engine: 'fake-ocr');
  }
}

class _FakeVideoExtractor implements VideoFrameExtractor {
  List<VideoFrame> frames = <VideoFrame>[];
  Object? error;
  int calls = 0;
  int? lastMaxFrames;

  @override
  Future<List<VideoFrame>> extractKeyFrames(
    String filePath, {
    int maxFrames = 6,
    Duration? maxDuration,
  }) async {
    calls++;
    lastMaxFrames = maxFrames;
    if (error != null) {
      throw error!;
    }
    return frames.take(maxFrames).toList();
  }
}

class _VideoFakeAdapter implements AiProviderAdapter {
  String text = 'В видео показан кот на подоконнике.';
  Object? error;
  final List<AiRequest> requests = <AiRequest>[];

  @override
  Future<AiProviderRawResponse> send(
    AiProviderConfig config,
    AiRequest request, {
    String? apiKey,
  }) async {
    requests.add(request);
    if (error != null) {
      throw error!;
    }
    return AiProviderRawResponse(
      text: text,
      modelId: config.resolvedModelId,
      latencyMs: 15,
      promptTokens: 11,
      completionTokens: 7,
    );
  }

  @override
  Stream<AiAdapterChunk> stream(
    AiProviderConfig config,
    AiRequest request, {
    String? apiKey,
  }) async* {
    requests.add(request);
    if (error != null) {
      throw error!;
    }
    yield AiAdapterChunk(delta: text, done: true);
  }

  @override
  Future<AiProviderHealth> checkHealth(
    AiProviderConfig config, {
    String? apiKey,
  }) async {
    return AiProviderHealth(providerId: config.id, status: AiHealthStatus.ok);
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  const dayMs = Duration.millisecondsPerDay;

  group('DocRadarService / SnapVaultService', () {
    late AppDatabase db;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
    });

    tearDown(() async {
      await db.close();
    });

    test(
      'классификация чека и structured JSON: сумма/дата/магазин/валюта',
      () async {
        await _insertAsset(
          db,
          id: 'check-1',
          blake3: 'b-check-1',
          relativePath: 'Чеки/check_2026.jpg',
        );
        final ocr = _FakeOcr(
          'Кассовый чек\nМагазин: Пятёрочка\nИтого: 1234.50 ₽\n12.03.2026',
        );
        final service = DocRadarService(
          db: db,
          ocr: ocr,
          now: () => DateTime.utc(2026, 12, 30),
        );
        final result = await service.analyzeAsset(
          'check-1',
          bytes: Uint8List.fromList(<int>[1, 2, 3]),
        );
        expect(result.category, DocRadarCategory.check);
        expect(result.structuredJson['amount'], 1234.5);
        expect(result.structuredJson['currency'], 'RUB');
        expect(result.structuredJson['date'], '2026-03-12');
        expect(result.structuredJson['merchant'], contains('Пятёрочка'));
        expect(result.extractedText, contains('Кассовый чек'));
        expect(ocr.calls, 1);
        expect(result.annotationId, isNotNull);

        final annotation = await (db.select(
          db.aiAssetAnnotations,
        )..where((t) => t.id.equals(result.annotationId!))).getSingle();
        expect(annotation.detectedCategory, 'check');
        expect(annotation.extractedText, contains('Итого'));
        expect(annotation.captionRu, 'Чек');
        final stored = jsonDecode(annotation.structuredJson) as Map;
        expect(stored['amount'], 1234.5);
        expect(stored['currency'], 'RUB');
        expect(stored['date'], '2026-03-12');

        final receiptFields = DocRadarService.extractReceiptFields(
          'Квитанция ЖКУ\nСумма: 5000 руб\n05.02.2026',
        );
        expect(receiptFields['amount'], 5000.0);
        expect(receiptFields['currency'], 'RUB');
        expect(receiptFields['date'], '2026-02-05');
        expect(
          DocRadarService.extractReceiptFields('Total: 99.99 \$'),
          containsPair('currency', 'USD'),
        );
      },
    );

    test(
      'пароль: сервис и логин, пароль не попадает в structured_json',
      () async {
        await _insertAsset(
          db,
          id: 'pass-1',
          blake3: 'b-pass-1',
          relativePath: 'Passwords/github.png',
        );
        final ocr = _FakeOcr(
          'Сервис: GitHub\nЛогин: user@example.com\nПароль: super-secret-123',
        );
        final service = DocRadarService(db: db, ocr: ocr);
        final result = await service.analyzeAsset(
          'pass-1',
          bytes: Uint8List.fromList(<int>[9, 8, 7]),
        );
        expect(result.category, DocRadarCategory.password);
        expect(result.structuredJson['service'], 'GitHub');
        expect(result.structuredJson['login'], 'user@example.com');
        expect(
          result.structuredJson.values.join(' '),
          isNot(contains('super-secret')),
        );
        expect(jsonEncode(result.structuredJson), isNot(contains('Пароль')));
        expect(result.captionRu, contains('учётные'));
      },
    );

    test(
      'эвристики: скриншот, документ, рецепт, мем, other; чтение файла',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('lansync_doc_');
        try {
          final scanFile = File(
            '${tempDir.path}${Platform.pathSeparator}scan.png',
          );
          final imageBytes = Uint8List.fromList(
            img.encodePng(img.Image(width: 8, height: 8)),
          );
          await scanFile.writeAsBytes(imageBytes);
          final ocr = _FakeOcr(
            'Квитанция на оплату\nСумма: 750.00 руб\n01.01.2026',
          );
          final service = DocRadarService(
            db: db,
            ocr: ocr,
            rootDirectory: tempDir.path,
          );
          await _insertAsset(
            db,
            id: 'shot-1',
            blake3: 'b-shot-1',
            relativePath: 'Screenshots/Screenshot_2026.png',
            metadataJson: '{"category":"screenshots"}',
          );
          final shot = await service.classifyAsset(
            await (db.select(
              db.mediaAssets,
            )..where((t) => t.id.equals('shot-1'))).getSingle(),
          );
          expect(shot.category, DocRadarCategory.screenshot);

          await _insertAsset(
            db,
            id: 'doc-1',
            blake3: 'b-doc-1',
            relativePath: 'Документы/паспорт.jpg',
          );
          final doc = await service.classifyAsset(
            await (db.select(
              db.mediaAssets,
            )..where((t) => t.id.equals('doc-1'))).getSingle(),
          );
          expect(doc.category, DocRadarCategory.document);

          await _insertAsset(
            db,
            id: 'recipe-1',
            blake3: 'b-recipe-1',
            relativePath: 'Фото/борщ.jpg',
            metadataJson: '{"category":"recipe"}',
          );
          final recipe = await service.classifyAsset(
            await (db.select(
              db.mediaAssets,
            )..where((t) => t.id.equals('recipe-1'))).getSingle(),
          );
          expect(recipe.category, DocRadarCategory.recipe);

          await _insertAsset(
            db,
            id: 'meme-1',
            blake3: 'b-meme-1',
            relativePath: 'Memes/cat_meme.png',
          );
          final meme = await service.classifyAsset(
            await (db.select(
              db.mediaAssets,
            )..where((t) => t.id.equals('meme-1'))).getSingle(),
          );
          expect(meme.category, DocRadarCategory.meme);

          await _insertAsset(
            db,
            id: 'other-1',
            blake3: 'b-other-1',
            relativePath: 'Фото/просто.jpg',
          );
          final other = await service.classifyAsset(
            await (db.select(
              db.mediaAssets,
            )..where((t) => t.id.equals('other-1'))).getSingle(),
          );
          expect(other.category, DocRadarCategory.other);

          // Чтение файла из rootDirectory и OCR.
          await _insertAsset(
            db,
            id: 'scan-1',
            blake3: 'b-scan-1',
            relativePath: 'scan.png',
            mimeType: 'image/png',
            sizeBytes: imageBytes.length,
          );
          final scan = await service.analyzeAsset('scan-1');
          expect(ocr.calls, 1);
          expect(ocr.lastBytes, equals(imageBytes));
          expect(scan.category, DocRadarCategory.receipt);
          expect(scan.structuredJson['amount'], 750.0);

          // Опасный путь не читается.
          await _insertAsset(
            db,
            id: 'evil-1',
            blake3: 'b-evil-1',
            relativePath: '../secret.png',
          );
          final evil = await service.classifyAsset(
            await (db.select(
              db.mediaAssets,
            )..where((t) => t.id.equals('evil-1'))).getSingle(),
          );
          expect(evil.category, DocRadarCategory.other);
          expect(ocr.calls, 1);
        } finally {
          await tempDir.delete(recursive: true);
        }
      },
    );

    test('AI-классификация через AiRouterEngine (fake адаптер)', () async {
      final secrets = InMemorySecretStore();
      final fake = _VideoFakeAdapter()
        ..text = '{"category":"recipe","note":"борщ"}';
      final router = AiRouterEngine(
        db: db,
        secretStore: secrets,
        adapters: <AiProviderKind, AiProviderAdapter>{
          AiProviderKind.ollama: fake,
        },
      );
      await router.saveProvider(
        const AiProviderConfig(
          id: 'local-ai',
          kind: AiProviderKind.ollama,
          name: 'Local',
          endpoint: 'http://127.0.0.1:11434',
        ),
      );
      await _insertAsset(
        db,
        id: 'ai-doc',
        blake3: 'b-ai-doc',
        relativePath: 'Фото/photo.jpg',
      );
      final service = DocRadarService(
        db: db,
        router: router,
        ocr: _FakeOcr(''),
      );
      final result = await service.analyzeAsset(
        'ai-doc',
        bytes: _makeJpeg(32, 24),
        useAi: true,
      );
      expect(fake.requests.length, 1);
      expect(fake.requests.single.images.length, 1);
      expect(result.category, DocRadarCategory.recipe);
      expect(result.structuredJson['category'], 'recipe');
      expect(result.structuredJson['note'], 'борщ');
      expect(result.providerId, 'local-ai');
    });

    test(
      'SnapVault: план старше 30 дней и выполнение только с consent',
      () async {
        final now = DateTime.utc(2026, 12, 30, 12);
        final nowMs = now.millisecondsSinceEpoch;
        await _insertAsset(
          db,
          id: 'old-shot',
          blake3: 'b-old-shot',
          relativePath: 'Screenshots/Screenshot_old.png',
          createdAtMs: nowMs - 40 * dayMs,
          sizeBytes: 1000,
          mimeType: 'image/png',
        );
        await _insertAsset(
          db,
          id: 'categorized-shot',
          blake3: 'b-cat-shot',
          relativePath: 'Фото/scan.jpg',
          createdAtMs: nowMs - 35 * dayMs,
          sizeBytes: 500,
        );
        await _insertAnnotation(
          db,
          id: 'ann-cat-shot',
          assetId: 'categorized-shot',
          category: 'screenshot',
        );
        await _insertAsset(
          db,
          id: 'new-shot',
          blake3: 'b-new-shot',
          relativePath: 'Screenshots/Screenshot_new.png',
          createdAtMs: nowMs - 10 * dayMs,
          sizeBytes: 600,
        );
        await _insertAsset(
          db,
          id: 'old-photo',
          blake3: 'b-old-photo',
          relativePath: 'Фото/beach.jpg',
          createdAtMs: nowMs - 50 * dayMs,
          sizeBytes: 700,
        );
        await _insertAsset(
          db,
          id: 'pinned-shot',
          blake3: 'b-pinned-shot',
          relativePath: 'Screenshots/pinned.png',
          createdAtMs: nowMs - 50 * dayMs,
          sizeBytes: 800,
          isPinned: true,
        );
        await _insertAsset(
          db,
          id: 'trashed-shot',
          blake3: 'b-trashed-shot',
          relativePath: 'Screenshots/trashed.png',
          createdAtMs: nowMs - 50 * dayMs,
          sizeBytes: 900,
          isTrashed: true,
        );

        final service = SnapVaultService(db: db, now: () => now);
        final plan = await service.planTemporaryScreenshots(
          consentGranted: true,
        );
        expect(plan.executable, isTrue);
        expect(plan.items.map((i) => i.assetId).toSet(), <String>{
          'old-shot',
          'categorized-shot',
        });
        expect(plan.totalBytes, 1500);
        expect(plan.items.first.ageDays, greaterThanOrEqualTo(30));

        final deleted = <String>[];
        final noConsent = await service.executePlan(
          plan,
          consentGranted: false,
          deleteFile: (asset) async {
            deleted.add(asset.id);
            return true;
          },
        );
        expect(noConsent.executed, isFalse);
        expect(noConsent.reason, 'consent_required');
        expect(deleted, isEmpty);
        var row = await (db.select(
          db.mediaAssets,
        )..where((t) => t.id.equals('old-shot'))).getSingle();
        expect(row.isTrashed, isFalse);

        final result = await service.executePlan(
          plan,
          consentGranted: true,
          deleteFile: (asset) async {
            deleted.add(asset.id);
            return asset.id == 'old-shot';
          },
        );
        expect(result.executed, isTrue);
        expect(result.deletedIds, <String>['old-shot']);
        expect(result.failedIds, <String>['categorized-shot']);
        expect(result.reclaimedBytes, 1000);
        row = await (db.select(
          db.mediaAssets,
        )..where((t) => t.id.equals('old-shot'))).getSingle();
        expect(row.isTrashed, isTrue);
        final failedRow = await (db.select(
          db.mediaAssets,
        )..where((t) => t.id.equals('categorized-shot'))).getSingle();
        expect(failedRow.isTrashed, isFalse);

        final denied = await service.cleanupTemporaryScreenshots(
          consentGranted: false,
          deleteFile: (_) async => true,
        );
        expect(denied.executed, isFalse);
        expect(denied.reason, 'consent_required');

        // План без consent не исполним.
        final unconsentedPlan = await service.planTemporaryScreenshots(
          consentGranted: false,
        );
        expect(unconsentedPlan.executable, isFalse);
      },
    );
  });

  group('AutoCuratorService — «Умная очистка»', () {
    late AppDatabase db;
    final now = DateTime.utc(2026, 12, 30, 12);
    final nowMs = now.millisecondsSinceEpoch;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
    });

    tearDown(() async {
      await db.close();
    });

    test('конфигурация сохраняется в KV без секретов', () async {
      final service = AutoCuratorService(db: db, now: () => now);
      final defaults = await service.loadConfig();
      expect(defaults.screenshotRetention, const Duration(days: 30));
      expect(defaults.perceptualDistance, 8);
      const custom = SmartCleanupConfig(
        seriesWindow: Duration(minutes: 5),
        perceptualDistance: 4,
        blurryDarkRetention: Duration(days: 3),
        screenshotRetention: Duration(days: 14),
        maxActions: 20,
      );
      await service.saveConfig(custom);
      final raw = await db.getKv(KvKeys.v2SmartCleanupConfig);
      expect(raw, isNotNull);
      expect(raw!.toLowerCase(), isNot(contains('secret')));
      final loaded = await service.loadConfig();
      expect(loaded.seriesWindow, const Duration(minutes: 5));
      expect(loaded.perceptualDistance, 4);
      expect(loaded.screenshotRetention, const Duration(days: 14));
      expect(loaded.maxActions, 20);
    });

    test(
      'дубли, серии, лучший кадр, размытые/тёмные и скриншоты с таймерами',
      () async {
        // Перцептивные дубли (расстояние 1 <= 1).
        await _insertAsset(
          db,
          id: 'd1',
          blake3: 'b-d1',
          relativePath: 'Фото/dup1.jpg',
          createdAtMs: nowMs - 60 * dayMs,
          metadataJson:
              '{"perceptualHash":"ffffffffffffffff","qualityScore":0.9}',
        );
        await _insertAsset(
          db,
          id: 'd2',
          blake3: 'b-d2',
          relativePath: 'Фото/dup2.jpg',
          createdAtMs: nowMs - 60 * dayMs,
          metadataJson:
              '{"perceptualHash":"fffffffffffffffe","qualityScore":0.3}',
        );

        // Серия из 3 кадров (попарные расстояния >1, но <=20).
        await _insertAsset(
          db,
          id: 's1',
          blake3: 'b-s1',
          relativePath: 'Фото/s1.jpg',
          createdAtMs: nowMs - 40 * dayMs,
          metadataJson:
              '{"perceptualHash":"0000000000000000","qualityScore":0.4}',
        );
        await _insertAsset(
          db,
          id: 's2',
          blake3: 'b-s2',
          relativePath: 'Фото/s2.jpg',
          createdAtMs: nowMs - 40 * dayMs + 60000,
          metadataJson: '{"perceptualHash":"00000000000003ff","qualityScore":0.95,"eyesOpen":true}',
        );
        await _insertAsset(
          db,
          id: 's3',
          blake3: 'b-s3',
          relativePath: 'Фото/s3.jpg',
          createdAtMs: nowMs - 40 * dayMs + 120000,
          metadataJson: '{"perceptualHash":"000000000003ffff","qualityScore":0.5,"eyesOpen":false}',
        );

        // Размытое (старше 7 дней) и тёмное (свежее — не eligible).
        await _insertAsset(
          db,
          id: 'blur',
          blake3: 'b-blur',
          relativePath: 'Фото/blur.jpg',
          createdAtMs: nowMs - 10 * dayMs,
          sizeBytes: 200,
          metadataJson: '{"blurred":true}',
        );
        await _insertAsset(
          db,
          id: 'dark-new',
          blake3: 'b-dark',
          relativePath: 'Фото/dark.jpg',
          createdAtMs: nowMs - 2 * dayMs,
          sizeBytes: 300,
          metadataJson: '{"dark":true}',
        );

        // Скриншоты: старый (eligible), свежий (не eligible), закреплённый.
        await _insertAsset(
          db,
          id: 'shot-old',
          blake3: 'b-shot-old',
          relativePath: 'Screenshots/old.png',
          createdAtMs: nowMs - 40 * dayMs + 5 * 3600 * 1000,
          sizeBytes: 400,
        );
        await _insertAsset(
          db,
          id: 'shot-new',
          blake3: 'b-shot-new',
          relativePath: 'Screenshots/new.png',
          createdAtMs: nowMs - 5 * dayMs,
          sizeBytes: 450,
        );
        await _insertAsset(
          db,
          id: 'shot-pinned',
          blake3: 'b-shot-pinned',
          relativePath: 'Screenshots/pin.png',
          createdAtMs: nowMs - 50 * dayMs,
          sizeBytes: 460,
          isPinned: true,
        );
        await _insertAsset(
          db,
          id: 'shot-cat',
          blake3: 'b-shot-cat',
          relativePath: 'Фото/scan.jpg',
          createdAtMs: nowMs - 31 * dayMs,
          sizeBytes: 470,
        );
        await _insertAnnotation(
          db,
          id: 'ann-shot-cat',
          assetId: 'shot-cat',
          category: 'screenshot',
        );

        final service = AutoCuratorService(db: db, now: () => now);
        const config = SmartCleanupConfig(
          perceptualDistance: 1,
          seriesDistance: 20,
          includeSeriesExtras: true,
        );
        final plan = await service.buildPlan(
          config: config,
          computeHashesFromFiles: false,
        );
        expect(plan.requiresConfirmation, isTrue);
        expect(plan.scannedAssets, 11);
        expect(plan.truncated, isFalse);

        final dup = plan.duplicateGroups.where(
          (g) => g.assetIds.contains('d1') && g.assetIds.contains('d2'),
        );
        expect(dup, isNotEmpty);
        expect(dup.first.kind, 'perceptual');
        expect(dup.first.keepAssetId, 'd1');

        final series = plan.photoSeries.where((s) => s.assetIds.contains('s2'));
        expect(series, isNotEmpty);
        expect(series.first.bestAssetId, 's2');
        expect(series.first.assetIds, containsAll(<String>['s1', 's2', 's3']));

        CleanupAction? actionFor(String id) {
          for (final action in plan.actions) {
            if (action.assetId == id) {
              return action;
            }
          }
          return null;
        }

        final d2 = actionFor('d2')!;
        expect(d2.reason, 'duplicate_perceptual');
        expect(d2.keepAssetId, 'd1');
        expect(d2.eligibleNow, isTrue);

        final seriesExtra = actionFor('s1')!;
        expect(seriesExtra.reason, 'series_extra');
        expect(seriesExtra.keepAssetId, 's2');
        expect(seriesExtra.eligibleNow, isTrue);
        expect(actionFor('s3')!.keepAssetId, 's2');

        final blur = actionFor('blur')!;
        expect(blur.reason, contains('blurry'));
        expect(blur.eligibleNow, isTrue);
        final darkNew = actionFor('dark-new')!;
        expect(darkNew.reason, contains('dark'));
        expect(darkNew.eligibleNow, isFalse);

        final shotOld = actionFor('shot-old')!;
        expect(shotOld.reason, 'screenshot_timer');
        expect(shotOld.eligibleNow, isTrue);
        expect(actionFor('shot-new')!.eligibleNow, isFalse);
        expect(actionFor('shot-cat')!.eligibleNow, isTrue);
        expect(actionFor('shot-pinned'), isNull);
        expect(actionFor('s2'), isNull);

        expect(plan.eligibleActions.every((a) => a.eligibleNow), isTrue);
        expect(
          plan.eligibleActions.any((a) => a.assetId == 'dark-new'),
          isFalse,
        );
        expect(plan.totalBytesReclaimable, greaterThan(0));

        final calls = <String>[];
        final denied = await service.executePlan(
          plan,
          confirm: false,
          deleteFile: (asset) async {
            calls.add(asset.id);
            return true;
          },
        );
        expect(denied.executed, isFalse);
        expect(denied.reason, 'confirmation_required');
        expect(calls, isEmpty);
        var d2Row = await (db.select(
          db.mediaAssets,
        )..where((t) => t.id.equals('d2'))).getSingle();
        expect(d2Row.isTrashed, isFalse);

        final executed = await service.executePlan(
          plan,
          confirm: true,
          deleteFile: (asset) async {
            calls.add(asset.id);
            return asset.id != 's3';
          },
        );
        expect(executed.executed, isTrue);
        expect(executed.deletedIds, contains('d2'));
        expect(executed.deletedIds, contains('blur'));
        expect(executed.deletedIds, contains('shot-old'));
        expect(executed.deletedIds, contains('shot-cat'));
        expect(executed.deletedIds, isNot(contains('dark-new')));
        expect(executed.deletedIds, isNot(contains('shot-pinned')));
        expect(executed.deletedIds, isNot(contains('s2')));
        expect(executed.failedIds, contains('s3'));
        expect(calls, isNot(contains('dark-new')));
        expect(calls, isNot(contains('shot-pinned')));
        d2Row = await (db.select(
          db.mediaAssets,
        )..where((t) => t.id.equals('d2'))).getSingle();
        expect(d2Row.isTrashed, isTrue);
        final darkRow = await (db.select(
          db.mediaAssets,
        )..where((t) => t.id.equals('dark-new'))).getSingle();
        expect(darkRow.isTrashed, isFalse);
        final failedRow = await (db.select(
          db.mediaAssets,
        )..where((t) => t.id.equals('s3'))).getSingle();
        expect(failedRow.isTrashed, isFalse);
      },
    );

    test('лимит maxActions и ImageQualityAnalyzer', () async {
      await _insertAsset(
        db,
        id: 'x1',
        blake3: 'b-x1',
        relativePath: 'Фото/x1.jpg',
        createdAtMs: nowMs - 40 * dayMs,
        metadataJson: '{"dark":true}',
      );
      await _insertAsset(
        db,
        id: 'x2',
        blake3: 'b-x2',
        relativePath: 'Фото/x2.jpg',
        createdAtMs: nowMs - 40 * dayMs + 1000,
        metadataJson: '{"blurred":true}',
      );
      final service = AutoCuratorService(db: db, now: () => now);
      final plan = await service.buildPlan(
        config: const SmartCleanupConfig(maxActions: 1),
      );
      expect(plan.actions.length, 1);
      expect(plan.truncated, isTrue);

      final bytesA = _makeJpeg(64, 48);
      final metrics = ImageQualityAnalyzer.analyze(bytesA);
      expect(metrics, isNotNull);
      expect(metrics!.width, 64);
      expect(metrics.perceptualHash.length, 16);
      expect(metrics.brightness, greaterThan(0));
      expect(
        ImageQualityAnalyzer.hammingDistance(
          'ffffffffffffffff',
          'fffffffffffffffe',
        ),
        1,
      );
      expect(ImageQualityAnalyzer.hammingDistance('bad', 'hash'), 64);
      expect(
        ImageQualityAnalyzer.analyze(Uint8List.fromList(<int>[1, 2])),
        isNull,
      );
    });
  });

  group('VideoAnalysisService', () {
    late AppDatabase db;
    late InMemorySecretStore secrets;
    late _VideoFakeAdapter adapter;
    late _FakeVideoExtractor extractor;
    late AiRouterEngine router;
    late VideoAnalysisService service;
    late Directory tempDir;
    late File videoFile;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      secrets = InMemorySecretStore();
      adapter = _VideoFakeAdapter();
      extractor = _FakeVideoExtractor()
        ..frames = <VideoFrame>[
          VideoFrame(timestampMs: 0, bytes: _makeJpeg(64, 48)),
          VideoFrame(timestampMs: 500, bytes: _makeJpeg(64, 48)),
        ];
      router = AiRouterEngine(
        db: db,
        secretStore: secrets,
        adapters: <AiProviderKind, AiProviderAdapter>{
          AiProviderKind.ollama: adapter,
        },
      );
      await router.saveProvider(
        const AiProviderConfig(
          id: 'local-video',
          kind: AiProviderKind.ollama,
          name: 'Local VLM',
          endpoint: 'http://127.0.0.1:11434',
          supportsVision: true,
        ),
      );
      service = VideoAnalysisService(
        db: db,
        router: router,
        frameExtractor: extractor,
        now: () => DateTime.utc(2026, 12, 30),
      );
      tempDir = await Directory.systemTemp.createTemp('lansync_video_test_');
      videoFile = File('${tempDir.path}${Platform.pathSeparator}clip.mp4');
      await videoFile.writeAsBytes(<int>[0, 1, 2, 3, 4, 5]);
      await _insertAsset(
        db,
        id: 'video-1',
        blake3: 'b-video-1',
        relativePath: 'clip.mp4',
        mimeType: 'video/mp4',
        sizeBytes: 6,
        metadataJson: '{"durationMs":60000}',
      );
    });

    tearDown(() async {
      await db.close();
      await tempDir.delete(recursive: true);
    });

    test('анализ видео: кадры → VLM → аннотация', () async {
      final result = await service.analyzeAsset(
        'video-1',
        rootDirectory: tempDir.path,
      );
      expect(extractor.calls, 1);
      expect(extractor.lastMaxFrames, 6);
      expect(result.summary, contains('кот'));
      expect(result.providerId, 'local-video');
      expect(result.modelId, 'qwen2.5vl:7b');
      expect(result.framesUsed, 2);
      expect(result.timestampsMs, <int>[0, 500]);
      expect(result.latencyMs, 15);
      expect(result.promptTokens, 11);
      expect(result.completionTokens, 7);
      expect(result.annotationId, isNotNull);

      final request = adapter.requests.single;
      expect(request.modality, AiModality.video);
      expect(request.images.length, 2);
      expect(request.images.first.relativePath, 'clip.mp4');
      expect(request.prompt, contains('clip.mp4'));
      expect(request.prompt, contains('0, 500'));

      final annotation = await (db.select(
        db.aiAssetAnnotations,
      )..where((t) => t.id.equals(result.annotationId!))).getSingle();
      expect(annotation.assetId, 'video-1');
      expect(annotation.detectedCategory, 'video');
      expect(annotation.captionRu, contains('кот'));
      expect(annotation.providerId, 'local-video');
      final structured = jsonDecode(annotation.structuredJson) as Map;
      expect(structured['summary'], result.summary);
      expect(structured['frameCount'], 2);
      expect(structured['timestampsMs'], <int>[0, 500]);
      expect(structured['durationMs'], 60000);
    });

    test('лимиты размера/длительности, пустые кадры и ошибки', () async {
      // Лимит размера в БД.
      await _insertAsset(
        db,
        id: 'video-big',
        blake3: 'b-video-big',
        relativePath: 'clip.mp4',
        mimeType: 'video/mp4',
        sizeBytes: 3 * 1024 * 1024 * 1024,
        metadataJson: '{"durationMs":60000}',
      );
      await expectLater(
        service.analyzeAsset('video-big', filePath: videoFile.path),
        throwsA(
          isA<VideoAnalysisException>().having(
            (e) => e.code,
            'code',
            'file_too_large',
          ),
        ),
      );

      // Лимит длительности.
      await _insertAsset(
        db,
        id: 'video-long',
        blake3: 'b-video-long',
        relativePath: 'clip.mp4',
        mimeType: 'video/mp4',
        sizeBytes: 6,
        metadataJson: '{"durationMs":10800000}',
      );
      await expectLater(
        service.analyzeAsset('video-long', filePath: videoFile.path),
        throwsA(
          isA<VideoAnalysisException>().having(
            (e) => e.code,
            'code',
            'duration_limit_exceeded',
          ),
        ),
      );

      // Нет файла.
      await expectLater(
        service.analyzeAsset(
          'video-1',
          filePath: '${tempDir.path}${Platform.pathSeparator}missing.mp4',
        ),
        throwsA(
          isA<VideoAnalysisException>().having(
            (e) => e.code,
            'code',
            'file_not_found',
          ),
        ),
      );

      // Пустые кадры.
      extractor.frames = <VideoFrame>[];
      await expectLater(
        service.analyzeAsset('video-1', filePath: videoFile.path),
        throwsA(
          isA<VideoAnalysisException>().having(
            (e) => e.code,
            'code',
            'no_frames_extracted',
          ),
        ),
      );

      // Ошибка экстрактора.
      extractor.error = const VideoAnalysisException(
        'ffmpeg_not_available',
        'нет ffmpeg',
      );
      await expectLater(
        service.analyzeAsset('video-1', filePath: videoFile.path),
        throwsA(
          isA<VideoAnalysisException>().having(
            (e) => e.code,
            'code',
            'ffmpeg_not_available',
          ),
        ),
      );

      // Ошибка VLM.
      extractor.error = null;
      extractor.frames = <VideoFrame>[
        VideoFrame(timestampMs: 0, bytes: _makeJpeg(64, 48)),
      ];
      adapter.error = const AiProviderException(
        kind: AiProviderErrorKind.network,
        message: 'network down',
      );
      await expectLater(
        service.analyzeAsset('video-1', filePath: videoFile.path),
        throwsA(
          isA<VideoAnalysisException>().having(
            (e) => e.code,
            'code',
            'ai_failed',
          ),
        ),
      );
      adapter.error = null;

      // Лимит кадров и отключение сохранения аннотации.
      extractor.frames = <VideoFrame>[
        VideoFrame(timestampMs: 0, bytes: _makeJpeg(64, 48)),
        VideoFrame(timestampMs: 100, bytes: _makeJpeg(64, 48)),
        VideoFrame(timestampMs: 200, bytes: _makeJpeg(64, 48)),
      ];
      final limited = await service.analyzeAsset(
        'video-1',
        filePath: videoFile.path,
        maxFramesOverride: 1,
        saveAnnotation: false,
      );
      expect(extractor.lastMaxFrames, 1);
      expect(limited.framesUsed, 1);
      expect(limited.annotationId, isNull);
      final annotations = await db.select(db.aiAssetAnnotations).get();
      expect(annotations.where((a) => a.assetId == 'video-1'), isEmpty);
    });

    test('отмена и FfmpegVideoFrameExtractor ошибки процесса', () async {
      final token = AiCancellationToken()..cancel();
      await expectLater(
        service.analyzeAsset('video-1', filePath: videoFile.path, token: token),
        throwsA(isA<AiRequestCancelledException>()),
      );
      expect(extractor.calls, 0);

      final fakeFailed = FfmpegVideoFrameExtractor(
        processRunner: (executable, args, cwd) async =>
            ProcessResult(0, 1, '', 'err'),
      );
      await expectLater(
        fakeFailed.extractKeyFrames(videoFile.path),
        throwsA(
          isA<VideoAnalysisException>().having(
            (e) => e.code,
            'code',
            'ffmpeg_failed',
          ),
        ),
      );
      final noBinary = FfmpegVideoFrameExtractor(
        processRunner: (executable, args, cwd) async {
          throw ProcessException(executable, args, 'not found');
        },
      );
      await expectLater(
        noBinary.extractKeyFrames(videoFile.path),
        throwsA(
          isA<VideoAnalysisException>().having(
            (e) => e.code,
            'code',
            'ffmpeg_not_available',
          ),
        ),
      );
    });
  });
}
