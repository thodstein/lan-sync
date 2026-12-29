import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/v2/media/offline_media_repository.dart';
import 'package:lan_sync/v2/media/vector_index.dart';

String _blake(int index) => index.toRadixString(16).padLeft(64, '0');

List<double> _vec(int dimensions, Map<int, double> entries) {
  final vector = List<double>.filled(dimensions, 0.0);
  entries.forEach((index, value) => vector[index] = value);
  return vector;
}

List<double> _face(double first, double second, {double third = 0.0}) =>
    _vec(512, <int, double>{0: first, 1: second, 2: third});

BoundingBox _box(double x, double y, [double size = 10]) =>
    BoundingBox(x: x, y: y, width: size, height: size);

Future<MediaAsset> _addAsset(
  AppDatabase db,
  int index, {
  String? id,
  String mime = 'image/jpeg',
  bool trashed = false,
  int tier = 1,
  String? relativePath,
}) async {
  await db
      .into(db.mediaAssets)
      .insert(
        MediaAssetsCompanion.insert(
          id: id ?? 'asset-$index',
          blake3: _blake(index),
          relativePath: Value<String>(relativePath ?? 'photos/img_$index.jpg'),
          mimeType: Value<String>(mime),
          sizeBytes: Value<int>(1000 + index),
          createdAtMs: Value<int>(1000 + index),
          modifiedAtMs: Value<int>(1000 + index),
          tierLevel: Value<int>(tier),
          isTrashed: Value<bool>(trashed),
          updatedAtMs: Value<int>(1000 + index),
        ),
      );
  return (db.select(
    db.mediaAssets,
  )..where((t) => t.id.equals(id ?? 'asset-$index'))).getSingle();
}

void main() {
  group('Int8VectorCodec', () {
    test('размеры 512/768 → int8 байты и проверка размерностей', () {
      expect(Int8VectorCodec.isSupportedDimensions(512), isTrue);
      expect(Int8VectorCodec.isSupportedDimensions(768), isTrue);
      expect(Int8VectorCodec.isSupportedDimensions(128), isFalse);
      expect(Int8VectorCodec.expectedByteLength(512), 512);
      expect(Int8VectorCodec.expectedByteLength(768), 768);
      expect(
        () => Int8VectorCodec.expectedByteLength(128),
        throwsArgumentError,
      );
      expect(
        () => Int8VectorCodec.quantize(_vec(256, <int, double>{0: 1})),
        throwsArgumentError,
      );
      final q512 = Int8VectorCodec.quantize(
        _vec(512, <int, double>{0: 0.5, 10: -0.25}),
      );
      expect(q512.dimensions, 512);
      expect(q512.bytes.length, 512);
      expect(q512.scale, greaterThan(0));
      final q768 = Int8VectorCodec.quantize(
        _vec(768, <int, double>{0: 0.5, 100: -0.25}),
      );
      expect(q768.dimensions, 768);
      expect(q768.bytes.length, 768);
    });

    test('симметричная квантизация scale=maxAbs/127 и clamp', () {
      final raw = List<double>.filled(512, 0.0);
      raw[0] = 127;
      raw[1] = -32;
      raw[2] = 63.5;
      final q = Int8VectorCodec.quantize(raw, normalize: false);
      expect(q.scale, closeTo(1.0, 1e-9));
      expect(q.bytes[0], 127);
      expect(q.bytes[1], 224); // -32 в дополнительном коде int8
      expect(q.bytes[2], 64); // 63.5 округляется до 64
      final decoded = q.toDoubleVector();
      expect(decoded[0], closeTo(127, 1e-9));
      expect(decoded[1], closeTo(-32, 1e-9));
      expect(decoded[2], closeTo(64, 1e-9));
    });

    test('roundtrip косинус и L2-нормализация', () {
      final vector = List<double>.generate(
        512,
        (i) => math.sin(i * 0.37) + math.cos(i * 0.11) * 0.5,
      );
      final normalized = Int8VectorCodec.normalize(vector);
      final norm = math.sqrt(
        normalized.fold<double>(0.0, (sum, value) => sum + value * value),
      );
      expect(norm, closeTo(1.0, 1e-9));
      final quantized = Int8VectorCodec.quantize(vector);
      final decoded = Int8VectorCodec.dequantize(
        quantized.bytes,
        quantized.scale,
        dimensions: 512,
      );
      expect(decoded.length, 512);
      final similarity = Int8VectorCodec.cosineSimilarity(decoded, normalized);
      expect(similarity, greaterThan(0.999));
      for (var i = 0; i < 512; i++) {
        expect((decoded[i] - normalized[i]).abs(), lessThan(0.001));
      }
      expect(
        Int8VectorCodec.cosineSimilarity(
          normalized,
          Int8VectorCodec.normalize(vector),
        ),
        closeTo(1.0, 1e-9),
      );
    });

    test('zero-safe и валидация NaN/бесконечности', () {
      final zero = List<double>.filled(512, 0.0);
      expect(Int8VectorCodec.normalize(zero).every((v) => v == 0.0), isTrue);
      final q = Int8VectorCodec.quantize(zero);
      expect(q.scale, 0.0);
      expect(q.bytes.every((byte) => byte == 0), isTrue);
      expect(q.toDoubleVector().every((value) => value == 0.0), isTrue);
      expect(Int8VectorCodec.cosineSimilarity(zero, zero), 0.0);
      final bad = List<double>.filled(512, 0.0);
      bad[5] = double.nan;
      expect(() => Int8VectorCodec.quantize(bad), throwsArgumentError);
      bad[5] = double.infinity;
      expect(() => Int8VectorCodec.quantize(bad), throwsArgumentError);
      expect(
        () => Int8VectorCodec.quantize(const <double>[]),
        throwsArgumentError,
      );
      final other = List<double>.filled(512, 0.0);
      other[0] = 1;
      expect(
        () => Int8VectorCodec.cosineSimilarity(zero, other.sublist(0, 10)),
        throwsArgumentError,
      );
    });

    test('cosineSimilarity/int8CosineSimilarity граничные случаи', () {
      final e1 = _vec(512, <int, double>{0: 1});
      final e2 = _vec(512, <int, double>{1: 1});
      final neg = _vec(512, <int, double>{0: -1});
      expect(Int8VectorCodec.cosineSimilarity(e1, e1), closeTo(1.0, 1e-9));
      expect(Int8VectorCodec.cosineSimilarity(e1, e2), closeTo(0.0, 1e-9));
      expect(Int8VectorCodec.cosineSimilarity(e1, neg), closeTo(-1.0, 1e-9));
      final q1 = Int8VectorCodec.quantize(e1);
      final q2 = Int8VectorCodec.quantize(e2);
      final qNeg = Int8VectorCodec.quantize(neg);
      expect(
        Int8VectorCodec.int8CosineSimilarity(q1.bytes, q1.bytes),
        closeTo(1.0, 1e-9),
      );
      expect(
        Int8VectorCodec.int8CosineSimilarity(q1.bytes, q2.bytes),
        closeTo(0.0, 1e-9),
      );
      expect(
        Int8VectorCodec.int8CosineSimilarity(q1.bytes, qNeg.bytes),
        closeTo(-1.0, 1e-9),
      );
      expect(
        Int8VectorCodec.int8CosineSimilarity(
          q1.bytes,
          Uint8List.fromList(<int>[1]),
        ),
        isNull,
      );
      expect(
        Int8VectorCodec.int8CosineSimilarity(Uint8List(0), Uint8List(0)),
        isNull,
      );
      final zeros = Uint8List(512);
      expect(Int8VectorCodec.int8CosineSimilarity(zeros, zeros), 0.0);
    });

    test('валидация сохранённого BLOB', () {
      final q = Int8VectorCodec.quantize(_vec(512, <int, double>{0: 1}));
      expect(
        Int8VectorCodec.isValidStoredVector(
          dimensions: 512,
          bytes: q.bytes,
          scale: q.scale,
        ),
        isTrue,
      );
      expect(
        Int8VectorCodec.isValidStoredVector(
          dimensions: 512,
          bytes: Uint8List(10),
          scale: q.scale,
        ),
        isFalse,
      );
      expect(
        Int8VectorCodec.isValidStoredVector(
          dimensions: 512,
          bytes: q.bytes,
          scale: -1,
        ),
        isFalse,
      );
      expect(
        Int8VectorCodec.isValidStoredVector(
          dimensions: 512,
          bytes: q.bytes,
          scale: double.nan,
        ),
        isFalse,
      );
      expect(
        Int8VectorCodec.isValidStoredVector(
          dimensions: 123,
          bytes: q.bytes,
          scale: q.scale,
        ),
        isFalse,
      );
      expect(
        () => Int8VectorCodec.dequantize(q.bytes, q.scale, dimensions: 768),
        throwsArgumentError,
      );
      expect(
        () => Int8VectorCodec.dequantize(q.bytes, -0.1),
        throwsArgumentError,
      );
    });
  });

  group('VectorIndexService', () {
    late AppDatabase db;
    late VectorIndexService index;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      index = VectorIndexService(
        db,
        clock: () => DateTime.utc(2026, 1, 1, 0, 0, 1),
      );
    });

    tearDown(() async {
      await db.close();
    });

    Future<void> seedAssets() async {
      await _addAsset(db, 1);
      await _addAsset(db, 2, trashed: true);
      await _addAsset(db, 3, mime: 'video/mp4', tier: 2);
      await _addAsset(db, 4, mime: 'audio/mpeg', tier: 1);
      await _addAsset(db, 5, tier: 1);
      await _addAsset(db, 6, tier: 0);
    }

    test('sqlite-vec недоступен → честный exact int8 fallback', () async {
      final support = SqliteVecSupport(
        db,
        extensionLoader: (_) async {
          throw StateError('нет библиотеки sqlite-vec');
        },
      );
      final service = VectorIndexService(db, vecSupport: support);
      await service.initialize();
      expect(support.isInitialized, isTrue);
      expect(support.isAvailable, isFalse);
      expect(support.hasVirtualTable, isFalse);
      expect(support.vecVersion, isNull);
      await seedAssets();
      await service.upsertVector(
        assetId: 'asset-1',
        modelId: 'siglip',
        vector: _vec(512, <int, double>{0: 1}),
      );
      final result = await service.search(
        _vec(512, <int, double>{0: 1}),
        topK: 5,
      );
      expect(result.backend, VectorSearchBackend.exactInt8);
      expect(result.hits.single.assetId, 'asset-1');
      expect(result.hits.single.score, closeTo(1.0, 1e-6));
    });

    test('upsertBatch, top-k, порог и фильтры по media_assets', () async {
      await seedAssets();
      final e1 = _vec(512, <int, double>{0: 1});
      final near = _vec(512, <int, double>{0: 0.99, 1: 0.1});
      final e2 = _vec(512, <int, double>{1: 1});
      final neg = _vec(512, <int, double>{0: -1});
      final batch = <VectorRecord>[
        VectorRecord(
          assetId: 'asset-1',
          modelId: 'siglip',
          vector: e1,
          updatedAtMs: 100,
        ),
        VectorRecord(
          assetId: 'asset-2',
          modelId: 'siglip',
          vector: e1,
          updatedAtMs: 100,
        ),
        VectorRecord(
          assetId: 'asset-3',
          modelId: 'siglip',
          vector: near,
          updatedAtMs: 200,
        ),
        VectorRecord(
          assetId: 'asset-4',
          modelId: 'clip',
          vector: e2,
          updatedAtMs: 300,
        ),
        VectorRecord(
          assetId: 'asset-5',
          modelId: 'siglip',
          vector: neg,
          updatedAtMs: 400,
        ),
      ];
      expect(await index.upsertBatch(batch), 5);
      await index.upsertVector(
        assetId: 'asset-6',
        modelId: 'siglip',
        vector: _vec(768, <int, double>{0: 1}),
        updatedAtMs: 500,
      );
      final result = await index.search(e1, topK: 10, minScore: 0.5);
      expect(result.backend, VectorSearchBackend.exactInt8);
      expect(result.skippedCorrupted, 0);
      expect(result.scannedCount, 4);
      expect(result.hits.map((hit) => hit.assetId).toList(), <String>[
        'asset-1',
        'asset-3',
      ]);
      expect(result.hits[0].score, closeTo(1.0, 1e-5));
      expect(result.hits[1].score, greaterThan(0.98));
      expect(result.hits[1].dimensions, 512);
      expect(result.hits[1].modelId, 'siglip');

      final withTrash = await index.search(
        e1,
        topK: 10,
        minScore: 0.999,
        includeTrashed: true,
      );
      expect(withTrash.hits.map((hit) => hit.assetId).toSet(), <String>{
        'asset-1',
        'asset-2',
      });
      final videoOnly = await index.search(
        e1,
        topK: 10,
        minScore: 0.5,
        mimePrefix: 'video/',
      );
      expect(videoOnly.hits.map((hit) => hit.assetId).toList(), <String>[
        'asset-3',
      ]);
      final tierTwo = await index.search(
        e1,
        topK: 10,
        minScore: 0.5,
        tierLevel: 2,
      );
      expect(tierTwo.hits.map((hit) => hit.assetId).toList(), <String>[
        'asset-3',
      ]);
      final clipModel = await index.search(
        e2,
        topK: 10,
        minScore: 0.5,
        modelId: 'clip',
      );
      expect(clipModel.hits.map((hit) => hit.assetId).toList(), <String>[
        'asset-4',
      ]);
      final excluded = await index.search(
        e1,
        topK: 10,
        minScore: 0.5,
        excludeAssetIds: <String>{'asset-1'},
      );
      expect(excluded.hits.map((hit) => hit.assetId).toList(), <String>[
        'asset-3',
      ]);
      final topOne = await index.search(e1, topK: 1, minScore: 0.5);
      expect(topOne.hits, hasLength(1));

      expect(await index.deleteVector('asset-1'), isTrue);
      expect(await index.deleteVector('asset-1'), isFalse);
      expect(await index.deleteByModel('clip'), 1);
      expect(() => index.search(e1, topK: 0), throwsArgumentError);
      expect(() => index.search(e1, minScore: 2), throwsArgumentError);
      expect(() => index.search(e1, tierLevel: 5), throwsArgumentError);
      expect(
        () => index.upsertVector(
          assetId: 'missing',
          modelId: 'siglip',
          vector: e1,
        ),
        throwsStateError,
      );
      expect(
        () => index.upsertVector(assetId: 'asset-1', modelId: ' ', vector: e1),
        throwsArgumentError,
      );
    });

    test(
      'повреждённые BLOB исключаются, находятся и переиндексируются',
      () async {
        await seedAssets();
        final e1 = _vec(512, <int, double>{0: 1});
        await index.upsertBatch(<VectorRecord>[
          VectorRecord(assetId: 'asset-1', modelId: 'siglip', vector: e1),
          VectorRecord(assetId: 'asset-3', modelId: 'siglip', vector: e1),
          VectorRecord(assetId: 'asset-4', modelId: 'siglip', vector: e1),
        ]);
        await (db.update(
          db.vecClipEmbeddings,
        )..where((t) => t.assetId.equals('asset-3'))).write(
          VecClipEmbeddingsCompanion(
            vectorInt8: Value<Uint8List>(Uint8List(10)),
          ),
        );
        await (db.update(db.vecClipEmbeddings)
              ..where((t) => t.assetId.equals('asset-4')))
            .write(const VecClipEmbeddingsCompanion(scale: Value<double>(-1)));
        final found = await index.findCorrupted();
        expect(found.toSet(), <String>{'asset-3', 'asset-4'});
        final result = await index.search(e1, topK: 5);
        expect(result.hits.map((hit) => hit.assetId).toList(), <String>[
          'asset-1',
        ]);
        expect(result.skippedCorrupted, 2);
        expect(result.corruptedAssetIds.toSet(), <String>{
          'asset-3',
          'asset-4',
        });
        final repair = await index.search(e1, topK: 5, repairCorrupted: true);
        expect(repair.hits, hasLength(1));
        expect(await index.findCorrupted(), isEmpty);

        await (db.update(
          db.vecClipEmbeddings,
        )..where((t) => t.assetId.equals('asset-1'))).write(
          VecClipEmbeddingsCompanion(
            vectorInt8: Value<Uint8List>(Uint8List(7)),
          ),
        );
        final report = await index.rebuildIndex();
        expect(report.scanned, 1);
        expect(report.valid, 0);
        expect(report.corruptedRemoved, 1);
        expect(report.mirrored, 0);
        expect(await index.deleteCorrupted(), 0);
      },
    );

    test(
      'экспорт/импорт инкрементальной синхронизации и версия модели',
      () async {
        await seedAssets();
        final e1 = _vec(512, <int, double>{0: 1});
        final e2 = _vec(512, <int, double>{1: 1});
        await index.upsertVector(
          assetId: 'asset-1',
          modelId: 'siglip',
          vector: e1,
          updatedAtMs: 100,
        );
        await index.upsertVector(
          assetId: 'asset-5',
          modelId: 'siglip',
          vector: e2,
          updatedAtMs: 200,
        );
        final delta = await index.exportDelta(
          sinceMs: 150,
          modelId: 'siglip',
          deletedAssetIds: <String>['old-asset', 'old-asset', ''],
          exportedAtMs: 500,
        );
        expect(delta.vectors, hasLength(1));
        expect(delta.vectors.single.assetId, 'asset-5');
        expect(delta.deletedAssetIds, <String>['old-asset']);
        final package = VectorSyncPackage.fromJson(
          jsonDecode(jsonEncode(delta.toJson())) as Map<String, dynamic>,
        );
        expect(package.modelId, 'siglip');
        expect(package.vectors.single.assetId, 'asset-5');
        expect(
          () => index.exportDelta(sinceMs: -1, modelId: 'siglip'),
          throwsArgumentError,
        );
        expect(
          () => index.exportDelta(sinceMs: 0, modelId: ''),
          throwsArgumentError,
        );

        final validBytes = Int8VectorCodec.quantize(e1).bytes;
        final importPackage = VectorSyncPackage(
          modelId: 'siglip',
          exportedAtMs: 500,
          vectors: <VectorSyncEntry>[
            VectorSyncEntry(
              assetId: 'asset-5',
              modelId: 'siglip',
              dimensions: 512,
              vectorBase64: base64Encode(validBytes),
              scale: 0.01,
              updatedAtMs: 100,
            ),
            VectorSyncEntry(
              assetId: 'asset-5',
              modelId: 'siglip',
              dimensions: 512,
              vectorBase64: base64Encode(Uint8List(10)),
              scale: 0.01,
              updatedAtMs: 100,
            ),
            VectorSyncEntry(
              assetId: 'missing-asset',
              modelId: 'siglip',
              dimensions: 512,
              vectorBase64: base64Encode(validBytes),
              scale: 0.01,
              updatedAtMs: 100,
            ),
          ],
          deletedAssetIds: const <String>['asset-1'],
        );
        final result = await index.importDelta(
          importPackage,
          expectedModelId: 'siglip',
          nowMs: 900,
        );
        expect(result.imported, 1);
        expect(result.deleted, 1);
        expect(result.skippedCorrupted, 1);
        expect(result.skippedMissingAssets, 1);
        final search = await index.search(e1, topK: 5, minScore: 0.9);
        expect(search.hits.map((hit) => hit.assetId).toList(), <String>[
          'asset-5',
        ]);
        expect(
          () =>
              index.importDelta(importPackage, expectedModelId: 'other-model'),
          throwsA(isA<VectorSyncException>()),
        );
        expect(
          () => VectorSyncPackage.fromJson(<String, dynamic>{
            'schemaVersion': 99,
            'modelId': 'siglip',
            'exportedAtMs': 1,
            'vectors': <dynamic>[],
          }),
          throwsA(isA<VectorSyncException>()),
        );
        expect(
          () => VectorSyncPackage.fromJson(<String, dynamic>{
            'schemaVersion': 1,
            'modelId': '',
            'exportedAtMs': 1,
            'vectors': <dynamic>[],
          }),
          throwsA(isA<VectorSyncException>()),
        );
      },
    );
  });

  group('BoundingBox / NMS', () {
    test('парсинг bbox JSON и IoU', () {
      final variants = <String>[
        '{"x":1,"y":2,"w":10,"h":20}',
        '{"x1":1,"y1":2,"x2":11,"y2":22}',
        '{"left":1,"top":2,"right":11,"bottom":22}',
        '[1,2,10,20]',
      ];
      for (final source in variants) {
        final box = BoundingBox.fromJsonString(source);
        expect(box.x, 1);
        expect(box.y, 2);
        expect(box.width, 10);
        expect(box.height, 20);
        expect(box.right, 11);
        expect(box.bottom, 22);
        expect(box.toJsonString(), contains('"w":10.0'));
      }
      expect(
        () => BoundingBox.fromJsonString('not json'),
        throwsFormatException,
      );
      expect(
        () => BoundingBox.fromJsonString('{"x":0,"y":0,"w":0,"h":10}'),
        throwsFormatException,
      );
      expect(
        () => BoundingBox.fromJsonString('[1,2,3]'),
        throwsFormatException,
      );
      final a = _box(0, 0, 10);
      expect(BoundingBox.iou(a, a), closeTo(1.0, 1e-9));
      expect(BoundingBox.iou(a, _box(50, 50, 10)), 0.0);
      final shifted = _box(5, 0, 10);
      expect(BoundingBox.iou(a, shifted), closeTo(50 / 150, 1e-9));
    });

    test('NMS IoU 0.4, фильтр score и eyesOpen', () {
      final candidates = <FaceCandidate>[
        FaceCandidate(
          bbox: _box(0, 0),
          score: 0.9,
          embedding: _face(1, 0),
          eyesOpen: true,
        ),
        FaceCandidate(
          bbox: _box(1, 1),
          score: 0.8,
          embedding: _face(1, 0),
          eyesOpen: true,
        ),
        FaceCandidate(
          bbox: _box(50, 50),
          score: 0.7,
          embedding: _face(0, 1),
          eyesOpen: true,
        ),
        FaceCandidate(
          bbox: _box(90, 90),
          score: 0.3,
          embedding: _face(0, 1),
          eyesOpen: true,
        ),
        FaceCandidate(
          bbox: _box(0, 0, 5),
          score: 0.95,
          embedding: _face(1, 0),
          eyesOpen: false,
        ),
      ];
      final kept = FaceClusteringService.nonMaximumSuppression(
        candidates,
        iouThreshold: 0.4,
        minScore: 0.5,
        requireEyesOpen: true,
      );
      expect(kept, hasLength(2));
      expect(kept[0].score, 0.9);
      expect(kept[1].score, 0.7);
      final withoutEyes = FaceClusteringService.nonMaximumSuppression(
        candidates,
        minScore: 0.5,
      );
      expect(withoutEyes, hasLength(3));
      expect(withoutEyes.first.score, 0.95);
      expect(
        () => FaceClusteringService.nonMaximumSuppression(
          candidates,
          iouThreshold: 2,
        ),
        throwsArgumentError,
      );
    });
  });

  group('DBSCAN cosine', () {
    test('кластеры, шум, minPts и валидация', () {
      final embeddings = <List<double>>[
        <double>[1, 0, 0, 0],
        <double>[0.99, 0.05, 0, 0],
        <double>[0, 1, 0, 0],
        <double>[0.02, 0.99, 0, 0],
        <double>[0, 0, 1, 0],
      ];
      final result = FaceClusteringService.dbscanCosine(
        embeddings,
        cosineThreshold: 0.62,
        minPts: 2,
      );
      expect(result.clusterCount, 2);
      expect(result.noiseCount, 1);
      expect(result.labels, <int>[0, 0, 1, 1, -1]);
      final strict = FaceClusteringService.dbscanCosine(
        embeddings,
        cosineThreshold: 0.62,
        minPts: 3,
      );
      expect(strict.clusterCount, 0);
      expect(strict.noiseCount, 5);
      final empty = FaceClusteringService.dbscanCosine(const <List<double>>[]);
      expect(empty.labels, isEmpty);
      expect(
        () =>
            FaceClusteringService.dbscanCosine(embeddings, cosineThreshold: 2),
        throwsArgumentError,
      );
      expect(
        () => FaceClusteringService.dbscanCosine(embeddings, minPts: 0),
        throwsArgumentError,
      );
      expect(
        () => FaceClusteringService.dbscanCosine(<List<double>>[
          <double>[1, 0],
          <double>[1, 0, 0],
        ]),
        throwsArgumentError,
      );
    });
  });

  group('FaceClusteringService', () {
    late AppDatabase db;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      for (var i = 1; i <= 5; i++) {
        await _addAsset(db, i);
      }
    });

    tearDown(() async {
      await db.close();
    });

    test('нормализация/float32 BLOB ArcFace-эмбеддинга', () {
      final raw = _face(3, 4);
      final normalized = FaceClusteringService.normalizeEmbedding(raw);
      expect(normalized[0], closeTo(0.6, 1e-9));
      expect(normalized[1], closeTo(0.8, 1e-9));
      final blob = FaceClusteringService.embeddingToBlob(normalized);
      expect(blob.length, 512 * 4);
      final decoded = FaceClusteringService.blobToEmbedding(blob);
      expect(decoded.length, 512);
      expect(decoded[0], closeTo(0.6, 1e-6));
      expect(decoded[1], closeTo(0.8, 1e-6));
      expect(
        () => FaceClusteringService.normalizeEmbedding(<double>[1, 2]),
        throwsArgumentError,
      );
      expect(
        () => FaceClusteringService.normalizeEmbedding(
          List<double>.filled(512, 0),
        ),
        throwsArgumentError,
      );
      expect(
        () => FaceClusteringService.blobToEmbedding(Uint8List(10)),
        throwsArgumentError,
      );
    });

    test('addDetectionsForAsset применяет NMS и фильтры', () async {
      final service = FaceClusteringService(
        db,
        clock: () => DateTime.utc(2026, 1, 1),
      );
      final saved = await service.addDetectionsForAsset(
        'asset-1',
        <FaceCandidate>[
          FaceCandidate(
            bbox: _box(0, 0),
            score: 0.9,
            embedding: _face(1, 0),
            eyesOpen: true,
          ),
          FaceCandidate(
            bbox: _box(1, 1),
            score: 0.8,
            embedding: _face(1, 0),
            eyesOpen: true,
          ),
          FaceCandidate(
            bbox: _box(50, 50),
            score: 0.7,
            embedding: _face(0, 1),
            eyesOpen: true,
          ),
          FaceCandidate(
            bbox: _box(100, 100),
            score: 0.95,
            embedding: _face(0, 1),
            eyesOpen: false,
          ),
          FaceCandidate(
            bbox: _box(150, 150),
            score: 0.4,
            embedding: _face(1, 0),
            eyesOpen: true,
          ),
        ],
        config: const FaceClusteringConfig(
          minScore: 0.5,
          requireEyesOpen: true,
        ),
      );
      expect(saved, hasLength(2));
      final stored = await (db.select(
        db.faceDetections,
      )..where((t) => t.assetId.equals('asset-1'))).get();
      expect(stored, hasLength(2));
      expect(stored.every((row) => row.clusterId == null), isTrue);
      expect(stored.first.embedding.length, 512 * 4);
      await expectLater(
        service.addDetection(
          assetId: 'asset-1',
          bbox: _box(0, 0),
          score: 1.5,
          embedding: _face(1, 0),
        ),
        throwsArgumentError,
      );
      await expectLater(
        service.addDetection(
          assetId: 'missing',
          bbox: _box(0, 0),
          score: 0.9,
          embedding: _face(1, 0),
        ),
        throwsStateError,
      );
      expect(
        await service.addDetectionsForAsset('asset-1', const <FaceCandidate>[]),
        isEmpty,
      );
    });

    test('инкрементальное назначение: шум → пара → рост кластера', () async {
      final service = FaceClusteringService(
        db,
        clock: () => DateTime.utc(2026, 1, 1),
      );
      final d1 = await service.addDetection(
        assetId: 'asset-1',
        bbox: _box(0, 0),
        score: 0.9,
        embedding: _face(1, 0),
        eyesOpen: true,
      );
      expect(await service.clusterDetection(d1.id), isNull);
      final d2 = await service.addDetection(
        assetId: 'asset-2',
        bbox: _box(0, 0),
        score: 0.95,
        embedding: _face(0.98, 0.2),
        eyesOpen: true,
      );
      final clusterId = await service.clusterDetection(d2.id);
      expect(clusterId, isNotNull);
      var clusters = await service.listClusters();
      expect(clusters, hasLength(1));
      expect(clusters.single.memberCount, 2);
      expect(clusters.single.representativeAssetId, 'asset-2');
      final centroid = FaceClusteringService.blobToEmbedding(
        clusters.single.centroid!,
      );
      expect(centroid[0], greaterThan(0.9));
      final clusterMembers = await service.detectionsForCluster(clusterId!);
      expect(clusterMembers.map((row) => row.id).toSet(), <String>{
        d1.id,
        d2.id,
      });

      final d3 = await service.addDetection(
        assetId: 'asset-3',
        bbox: _box(0, 0),
        score: 0.8,
        embedding: _face(0.96, 0.15),
        eyesOpen: true,
      );
      expect(await service.clusterDetection(d3.id), clusterId);
      final unrelated = await service.addDetection(
        assetId: 'asset-4',
        bbox: _box(100, 100),
        score: 0.9,
        embedding: _face(0, 1),
        eyesOpen: true,
      );
      expect(await service.clusterDetection(unrelated.id), isNull);
      clusters = await service.listClusters();
      expect(clusters.single.memberCount, 3);
      final detections = await service.detectionsForCluster(clusterId);
      expect(detections, hasLength(3));
      expect(detections.any((row) => row.id == unrelated.id), isFalse);

      await service.setClusterLabel(clusterId, '  Мама  ');
      final labeled = (await service.listClusters()).single;
      expect(labeled.label, 'Мама');
      await service.setClusterLabel(clusterId, '   ');
      expect((await service.listClusters()).single.label, isNull);
    });

    test('reclusterAll сохраняет метки и удаляет пустые кластеры', () async {
      final service = FaceClusteringService(
        db,
        clock: () => DateTime.utc(2026, 1, 1),
      );
      final detections = <FaceDetection>[];
      for (final pair in <(String, List<double>)>[
        ('asset-1', _face(1, 0)),
        ('asset-2', _face(0.98, 0.15)),
        ('asset-3', _face(0, 1)),
        ('asset-4', _face(0.12, 0.99)),
        ('asset-5', _face(0, 0, third: 1)),
      ]) {
        detections.add(
          await service.addDetection(
            assetId: pair.$1,
            bbox: _box(0, 0),
            score: 0.9,
            embedding: pair.$2,
            eyesOpen: true,
          ),
        );
      }
      final first = await service.reclusterAll(
        config: const FaceClusteringConfig(cosineThreshold: 0.62, minPts: 2),
      );
      expect(first.clustersCreated, 2);
      expect(first.membersAssigned, 4);
      expect(first.noiseCount, 1);
      expect(first.totalClusters, 2);
      var clusters = await service.listClusters();
      expect(clusters.every((cluster) => cluster.memberCount == 2), isTrue);
      final noise = await (db.select(
        db.faceDetections,
      )..where((t) => t.id.equals(detections[4].id))).getSingle();
      expect(noise.clusterId, isNull);

      final asset1Cluster = await (db.select(
        db.faceDetections,
      )..where((t) => t.id.equals(detections[0].id))).getSingle();
      final labelTarget = asset1Cluster.clusterId!;
      await service.setClusterLabel(labelTarget, 'Alice');
      await service.addDetection(
        assetId: 'asset-1',
        bbox: _box(0, 0),
        score: 0.85,
        embedding: _face(0.97, 0.1),
        eyesOpen: true,
      );
      final second = await service.reclusterAll(
        config: const FaceClusteringConfig(cosineThreshold: 0.62, minPts: 2),
      );
      expect(second.clustersCreated, 0);
      expect(second.totalClusters, 2);
      expect(second.membersAssigned, 5);
      expect(second.noiseCount, 1);
      clusters = await service.listClusters();
      final alice = clusters.firstWhere((cluster) => cluster.id == labelTarget);
      expect(alice.label, 'Alice');
      expect(alice.memberCount, 3);

      final strict = await service.reclusterAll(
        config: const FaceClusteringConfig(cosineThreshold: 0.62, minPts: 10),
      );
      expect(strict.totalClusters, 0);
      expect(strict.clustersRemoved, 2);
      expect(strict.noiseCount, 6);
      expect(await service.listClusters(), isEmpty);
    });

    test('слияние кластеров и каскадное удаление детекций', () async {
      final service = FaceClusteringService(
        db,
        clock: () => DateTime.utc(2026, 1, 1),
      );
      final d1 = await service.addDetection(
        assetId: 'asset-1',
        bbox: _box(0, 0),
        score: 0.9,
        embedding: _face(1, 0),
        eyesOpen: true,
      );
      final d2 = await service.addDetection(
        assetId: 'asset-2',
        bbox: _box(0, 0),
        score: 0.8,
        embedding: _face(0.98, 0.1),
        eyesOpen: true,
      );
      final d3 = await service.addDetection(
        assetId: 'asset-3',
        bbox: _box(0, 0),
        score: 0.95,
        embedding: _face(0, 1),
        eyesOpen: true,
      );
      final d4 = await service.addDetection(
        assetId: 'asset-4',
        bbox: _box(0, 0),
        score: 0.85,
        embedding: _face(0.1, 0.98),
        eyesOpen: true,
      );
      await service.clusterDetection(d1.id);
      final firstCluster = (await service.clusterDetection(d2.id))!;
      await service.clusterDetection(d3.id);
      final secondCluster = (await service.clusterDetection(d4.id))!;
      expect(firstCluster, isNot(secondCluster));
      final merged = await service.mergeClusters(firstCluster, secondCluster);
      expect(merged.id, firstCluster);
      expect(merged.memberCount, 4);
      expect(merged.representativeAssetId, 'asset-3');
      final mergedDetections = await service.detectionsForCluster(firstCluster);
      expect(mergedDetections, hasLength(4));
      final remaining = await service.listClusters();
      expect(remaining.map((cluster) => cluster.id).toList(), <String>[
        firstCluster,
      ]);
      expect(
        () => service.mergeClusters(firstCluster, firstCluster),
        throwsArgumentError,
      );
      await expectLater(
        service.mergeClusters(firstCluster, 'missing'),
        throwsStateError,
      );
      final d5 = await service.addDetection(
        assetId: 'asset-5',
        bbox: _box(0, 0),
        score: 0.9,
        embedding: _face(0.99, 0.05),
        eyesOpen: true,
      );
      expect(await service.clusterDetection(d5.id), firstCluster);

      await OfflineMediaRepository(db).deleteHard('asset-1');
      final remainingDetections = await db.select(db.faceDetections).get();
      expect(
        remainingDetections.any((row) => row.assetId == 'asset-1'),
        isFalse,
      );
    });
  });
}
