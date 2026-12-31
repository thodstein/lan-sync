import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/v2/media/vector_index.dart';

Future<void> _seedAsset(
  AppDatabase db,
  String id, {
  String mime = 'image/jpeg',
  int tier = 2,
  bool trashed = false,
}) {
  return db
      .into(db.mediaAssets)
      .insert(
        MediaAssetsCompanion.insert(
          id: id,
          blake3: 'blake-$id',
          mimeType: Value(mime),
          tierLevel: Value(tier),
          isTrashed: Value(trashed),
        ),
      );
}

Future<void> _rawVector(
  AppDatabase db,
  String assetId, {
  int dimensions = 512,
  Uint8List? bytes,
  double scale = 1.0,
  String modelId = 'siglip',
  int updatedAtMs = 100,
}) {
  return db
      .into(db.vecClipEmbeddings)
      .insert(
        VecClipEmbeddingsCompanion.insert(
          assetId: assetId,
          dimensions: dimensions,
          modelId: Value(modelId),
          vectorInt8:
              bytes ?? Uint8List.fromList(List<int>.filled(dimensions, 1)),
          scale: Value(scale),
          updatedAtMs: Value(updatedAtMs),
        ),
      );
}

List<double> _unitVector({int dimensions = 512, int hot = 0}) {
  final list = List<double>.filled(dimensions, 0);
  list[hot] = 1;
  return list;
}

void main() {
  group('Int8VectorCodec and models', () {
    test('validation, normalize, quantize and similarity edge cases', () {
      expect(
        const VectorSyncException('x').toString(),
        'VectorSyncException: x',
      );
      expect(Int8VectorCodec.supportedDimensions, <int>[512, 768]);
      expect(Int8VectorCodec.isSupportedDimensions(512), isTrue);
      expect(Int8VectorCodec.isSupportedDimensions(256), isFalse);
      expect(Int8VectorCodec.validateDimensions(768), 768);
      expect(
        () => Int8VectorCodec.validateDimensions(100),
        throwsArgumentError,
      );
      expect(Int8VectorCodec.expectedByteLength(512), 512);
      expect(
        () => Int8VectorCodec.expectedByteLength(100),
        throwsArgumentError,
      );
      expect(
        () => Int8VectorCodec.normalize(<double>[1, double.nan]),
        throwsArgumentError,
      );
      expect(Int8VectorCodec.normalize(<double>[0, 0]), <double>[0, 0]);
      final normalized = Int8VectorCodec.normalize(<double>[3, 4]);
      expect(normalized[0], closeTo(0.6, 1e-9));
      expect(normalized[1], closeTo(0.8, 1e-9));

      final vector = List<double>.filled(512, 0.0);
      vector[0] = -1.0;
      vector[1] = 0.5;
      final quantized = Int8VectorCodec.quantize(vector);
      expect(quantized.dimensions, 512);
      expect(quantized.bytes, hasLength(512));
      expect(quantized.scale, greaterThan(0));
      final decoded = quantized.toDoubleVector();
      expect(decoded, hasLength(512));
      expect(decoded[0], closeTo(-0.8944, 0.02));
      expect(decoded[1], closeTo(0.4472, 0.02));
      expect(
        () => Int8VectorCodec.normalize(const <double>[]),
        throwsArgumentError,
      );
      expect(
        () => Int8VectorCodec.quantize(const <double>[]),
        throwsArgumentError,
      );

      expect(
        () => Int8VectorCodec.quantize(vector, expectedDimensions: 768),
        throwsArgumentError,
      );
      expect(
        () => Int8VectorCodec.quantize(const <double>[
          1,
          2,
        ], expectedDimensions: 512),
        throwsArgumentError,
      );
      expect(
        () => Int8VectorCodec.dequantize(Uint8List(10), 1, dimensions: 512),
        throwsArgumentError,
      );
      expect(
        () => Int8VectorCodec.dequantize(
          Uint8List(512),
          double.nan,
          dimensions: 512,
        ),
        throwsArgumentError,
      );
      expect(
        () => Int8VectorCodec.cosineSimilarity(<double>[1], <double>[1, 2]),
        throwsArgumentError,
      );
      expect(Int8VectorCodec.cosineSimilarity(<double>[0], <double>[1]), 0.0);
      expect(
        Int8VectorCodec.int8CosineSimilarity(Uint8List(4), Uint8List(2)),
        isNull,
      );
      expect(
        Int8VectorCodec.int8CosineSimilarity(
          Uint8List.fromList(<int>[0, 0]),
          Uint8List.fromList(<int>[1, 2]),
        ),
        0.0,
      );
      expect(
        Int8VectorCodec.int8CosineSimilarity(
          Uint8List.fromList(<int>[1, 0]),
          Uint8List.fromList(<int>[1, 0]),
        ),
        closeTo(1.0, 1e-9),
      );
      expect(
        Int8VectorCodec.isValidStoredVector(
          dimensions: 512,
          bytes: Uint8List(512),
          scale: 1,
        ),
        isTrue,
      );
      expect(
        Int8VectorCodec.isValidStoredVector(
          dimensions: 512,
          bytes: Uint8List(512),
          scale: double.nan,
        ),
        isFalse,
      );
      expect(
        Int8VectorCodec.isValidStoredVector(
          dimensions: 512,
          bytes: Uint8List(100),
          scale: 1,
        ),
        isFalse,
      );

      final quantizedZero = Int8VectorCodec.quantize(
        List<double>.filled(512, 0),
      );
      expect(quantizedZero.scale, 0);
      expect(quantizedZero.toDoubleVector().every((v) => v == 0), isTrue);
    });

    test('SqliteVecSupport initialization branches', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      expect(
        () => SqliteVecSupport(db, vectorDimensions: 100),
        throwsArgumentError,
      );
      final support = SqliteVecSupport(db, vectorDimensions: 512);
      expect(support.isInitialized, isFalse);
      expect(await support.initialize(), isFalse);
      expect(support.isInitialized, isTrue);
      expect(support.isAvailable, isFalse);
      expect(support.vecVersion, isNull);
      expect(support.hasVirtualTable, isFalse);
      // Second call uses cached result.
      expect(await support.initialize(), isFalse);

      var loaderCalls = 0;
      final throwingLoader = SqliteVecSupport(
        db,
        vectorDimensions: 512,
        extensionPath: '/tmp/vec.so',
        extensionLoader: (path) async {
          loaderCalls++;
          expect(path, '/tmp/vec.so');
          throw StateError('missing extension');
        },
      );
      expect(await throwingLoader.initialize(), isFalse);
      expect(loaderCalls, 1);

      final noopLoader = SqliteVecSupport(
        db,
        vectorDimensions: 512,
        extensionPath: '/tmp/vec2.so',
        extensionLoader: (_) async {},
      );
      expect(await noopLoader.initialize(), isFalse);

      final sqlLoader = SqliteVecSupport(
        db,
        vectorDimensions: 512,
        extensionPath: '/tmp/vec3.so',
      );
      expect(await sqlLoader.initialize(), isFalse);
      final blankPath = SqliteVecSupport(
        db,
        vectorDimensions: 512,
        extensionPath: '   ',
      );
      expect(await blankPath.initialize(), isFalse);
    });
  });

  group('VectorIndexService coverage', () {
    late AppDatabase db;
    late VectorIndexService service;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      service = VectorIndexService(
        db,
        clock: () => DateTime.utc(2026, 12, 30, 12),
      );
      await _seedAsset(db, 'a1', mime: 'image/jpeg', tier: 1);
      await _seedAsset(db, 'a2', mime: 'image/png', tier: 2, trashed: true);
      await _seedAsset(db, 'a3', mime: 'video/mp4', tier: 2);
    });

    tearDown(() async {
      await db.close();
    });

    test('initialize, upsert and delete validation', () async {
      await service.initialize();
      await service.initialize();
      expect(service.support.isInitialized, isTrue);

      await expectLater(
        service.upsertVector(
          assetId: ' ',
          modelId: 'siglip',
          vector: _unitVector(),
        ),
        throwsArgumentError,
      );
      await expectLater(
        service.upsertVector(
          assetId: 'missing',
          modelId: 'siglip',
          vector: _unitVector(),
        ),
        throwsStateError,
      );
      await expectLater(
        service.upsertVector(
          assetId: 'a1',
          modelId: '  ',
          vector: _unitVector(),
        ),
        throwsArgumentError,
      );
      await expectLater(
        service.upsertVector(
          assetId: 'a1',
          modelId: 'siglip',
          vector: _unitVector(),
          updatedAtMs: -1,
        ),
        throwsArgumentError,
      );
      await expectLater(
        service.upsertVector(
          assetId: 'a1',
          modelId: 'siglip',
          vector: List<double>.filled(512, double.nan),
        ),
        throwsArgumentError,
      );
      final q = await service.upsertVector(
        assetId: 'a1',
        modelId: ' siglip ',
        vector: _unitVector(),
        updatedAtMs: 50,
      );
      expect(q.dimensions, 512);
      expect(await service.deleteVector('missing'), isFalse);
      expect(await service.deleteVector('a1'), isTrue);

      expect(await service.upsertBatch(const <VectorRecord>[]), 0);
      await expectLater(
        service.upsertBatch(const <VectorRecord>[
          VectorRecord(assetId: 'a1', modelId: ' ', vector: <double>[]),
        ]),
        throwsArgumentError,
      );
      await expectLater(
        service.upsertBatch(<VectorRecord>[
          VectorRecord(
            assetId: 'a1',
            modelId: 'siglip',
            vector: _unitVector(),
            updatedAtMs: -5,
          ),
        ]),
        throwsArgumentError,
      );
      expect(
        await service.upsertBatch(<VectorRecord>[
          VectorRecord(
            assetId: 'a1',
            modelId: 'siglip',
            vector: _unitVector(hot: 1),
            updatedAtMs: 200,
          ),
          VectorRecord(
            assetId: 'a3',
            modelId: 'clip',
            vector: _unitVector(hot: 2),
            updatedAtMs: 250,
          ),
        ]),
        2,
      );
      await expectLater(service.deleteByModel(' '), throwsArgumentError);
      expect(await service.deleteByModel('clip'), 1);
      expect(await service.deleteByModel('siglip'), 1);
    });

    test('search validates arguments and handles corrupted vectors', () async {
      await expectLater(
        service.search(_unitVector(), topK: 0),
        throwsArgumentError,
      );
      await expectLater(
        service.search(_unitVector(), topK: 2000),
        throwsArgumentError,
      );
      await expectLater(
        service.search(_unitVector(), minScore: double.nan),
        throwsArgumentError,
      );
      await expectLater(
        service.search(_unitVector(), minScore: 2),
        throwsArgumentError,
      );
      await expectLater(
        service.search(_unitVector(), tierLevel: 3),
        throwsArgumentError,
      );

      await service.upsertVector(
        assetId: 'a1',
        modelId: 'siglip',
        vector: _unitVector(),
        updatedAtMs: 300,
      );
      await service.upsertVector(
        assetId: 'a2',
        modelId: 'siglip',
        vector: _unitVector(),
        updatedAtMs: 300,
      );
      await service.upsertVector(
        assetId: 'a3',
        modelId: 'other',
        vector: _unitVector(hot: 3),
        updatedAtMs: 300,
      );
      // Corrupted row: wrong vector length for declared dimensions.
      await _seedAsset(db, 'bad1', mime: 'image/jpeg');
      await _rawVector(
        db,
        'bad1',
        dimensions: 512,
        bytes: Uint8List.fromList(<int>[1, 2, 3]),
        scale: 1,
      );
      await _seedAsset(db, 'bad2', mime: 'image/jpeg');
      await _rawVector(
        db,
        'bad2',
        dimensions: 512,
        bytes: Uint8List(512),
        scale: -1,
      );

      final result = await service.search(_unitVector(), modelId: 'siglip');
      expect(result.backend, VectorSearchBackend.exactInt8);
      expect(result.hits.map((h) => h.assetId).toList(), <String>['a1']);
      expect(result.skippedCorrupted, 2);
      expect(result.corruptedAssetIds, containsAll(<String>['bad1', 'bad2']));
      expect(result.scannedCount, 3);
      // Unspecified model sees all valid dimensions, including a3 and trashed.
      final allModels = await service.search(
        _unitVector(),
        includeTrashed: true,
      );
      expect(allModels.hits.map((h) => h.assetId), contains('a3'));
      final noTrashed = await service.search(_unitVector());
      expect(noTrashed.hits.map((h) => h.assetId), isNot(contains('a2')));
      final excluded = await service.search(
        _unitVector(),
        excludeAssetIds: <String>{'a1'},
        includeTrashed: true,
      );
      expect(excluded.hits.map((h) => h.assetId), isNot(contains('a1')));
      final mimeFiltered = await service.search(
        _unitVector(),
        mimePrefix: 'video/',
        includeTrashed: true,
      );
      expect(mimeFiltered.hits.single.assetId, 'a3');
      final tierFiltered = await service.search(_unitVector(), tierLevel: 1);
      expect(tierFiltered.hits.single.assetId, 'a1');
      final minScoreHigh = await service.search(
        _unitVector(hot: 100),
        minScore: 0.99,
      );
      expect(minScoreHigh.hits, isEmpty);
      final repaired = await service.search(
        _unitVector(),
        modelId: 'siglip',
        repairCorrupted: true,
      );
      expect(repaired.skippedCorrupted, 2);
      expect(await service.findCorrupted(), isEmpty);
      expect(await service.findCorrupted(modelId: 'siglip'), isEmpty);
      expect(await service.deleteCorrupted(), 0);

      // Reinsert one corrupted and test model-filtered find/delete.
      await _rawVector(
        db,
        'bad1',
        dimensions: 512,
        bytes: Uint8List.fromList(<int>[1]),
        scale: 1,
        modelId: 'siglip',
      );
      expect(await service.findCorrupted(modelId: 'siglip'), <String>['bad1']);
      expect(await service.deleteCorrupted(modelId: 'siglip'), 1);
      expect(await service.deleteCorrupted(), 0);
    });

    test(
      'rebuildIndex and export/import delta with corrupted entries',
      () async {
        await service.upsertVector(
          assetId: 'a1',
          modelId: 'siglip',
          vector: _unitVector(hot: 1),
          updatedAtMs: 1000,
        );
        await service.upsertVector(
          assetId: 'a3',
          modelId: 'clip',
          vector: _unitVector(hot: 2),
          updatedAtMs: 1500,
        );
        await _seedAsset(db, 'bad1');
        await _rawVector(
          db,
          'bad1',
          bytes: Uint8List.fromList(<int>[1, 2]),
          modelId: 'siglip',
          updatedAtMs: 2000,
        );
        final report = await service.rebuildIndex();
        expect(report.scanned, 3);
        expect(report.valid, 2);
        expect(report.corruptedRemoved, 1);
        expect(report.mirrored, 0);
        final filtered = await service.rebuildIndex(modelId: 'siglip');
        expect(filtered.scanned, 1);
        expect(filtered.valid, 1);

        await expectLater(
          service.exportDelta(sinceMs: -1, modelId: 'siglip'),
          throwsArgumentError,
        );
        await expectLater(
          service.exportDelta(sinceMs: 0, modelId: '  '),
          throwsArgumentError,
        );
        // Add another corrupt siglip row that export must skip.
        await _rawVector(
          db,
          'bad1',
          bytes: Uint8List.fromList(<int>[1]),
          modelId: 'siglip',
          updatedAtMs: 3000,
        );
        final package = await service.exportDelta(
          sinceMs: 0,
          modelId: 'siglip',
          deletedAssetIds: const <String>[' z ', 'a', '', 'a'],
          exportedAtMs: 777,
        );
        expect(package.schemaVersion, VectorSyncPackage.currentSchemaVersion);
        expect(package.exportedAtMs, 777);
        expect(package.vectors, hasLength(1));
        expect(package.vectors.single.assetId, 'a1');
        expect(package.deletedAssetIds, <String>['a', 'z']);
        final roundTrip = VectorSyncPackage.fromJson(package.toJson());
        expect(
          roundTrip.vectors.single.vectorBase64,
          package.vectors.single.vectorBase64,
        );
        expect(roundTrip.deletedAssetIds, <String>['a', 'z']);

        // Model and schema validation errors.
        expect(
          () => VectorSyncPackage.fromJson(<String, dynamic>{
            'schemaVersion': 2,
            'modelId': 'siglip',
            'exportedAtMs': 1,
            'vectors': <dynamic>[],
          }),
          throwsA(isA<VectorSyncException>()),
        );
        expect(
          () => VectorSyncPackage.fromJson(<String, dynamic>{
            'schemaVersion': 1,
            'modelId': ' ',
            'exportedAtMs': 1,
            'vectors': <dynamic>[],
          }),
          throwsA(isA<VectorSyncException>()),
        );
        expect(
          () => VectorSyncPackage.fromJson(<String, dynamic>{
            'schemaVersion': 1,
            'modelId': 'siglip',
            'exportedAtMs': -1,
            'vectors': <dynamic>[],
          }),
          throwsA(isA<VectorSyncException>()),
        );
        expect(
          () => VectorSyncPackage.fromJson(<String, dynamic>{
            'schemaVersion': 1,
            'modelId': 'siglip',
            'exportedAtMs': 1,
            'vectors': 'bad',
          }),
          throwsA(isA<VectorSyncException>()),
        );
        expect(
          () => VectorSyncPackage.fromJson(<String, dynamic>{
            'schemaVersion': 1,
            'modelId': 'siglip',
            'exportedAtMs': 1,
            'vectors': <dynamic>[
              <String, dynamic>{'assetId': 'x'},
            ],
          }),
          throwsA(isA<VectorSyncException>()),
        );
        expect(
          () => VectorSyncPackage.fromJson(<String, dynamic>{
            'schemaVersion': 1,
            'modelId': 'siglip',
            'exportedAtMs': 1,
            'vectors': <dynamic>[],
            'deletedAssetIds': 'bad',
          }),
          throwsA(isA<VectorSyncException>()),
        );
        expect(VectorSyncEntry.fromJson('bad'), isNull);
        expect(VectorSyncEntry.fromJson(<String, dynamic>{}), isNull);
        expect(
          VectorSyncEntry.fromJson(<String, dynamic>{
            'assetId': 'a',
            'modelId': 'm',
            'dimensions': 512,
            'vectorBase64': '',
            'scale': double.nan,
            'updatedAtMs': 1,
          }),
          isNull,
        );
        expect(
          VectorSyncEntry.fromJson(<String, dynamic>{
            'assetId': 'a',
            'modelId': 'm',
            'dimensions': 512,
            'vectorBase64': '',
            'scale': -1,
            'updatedAtMs': 1,
          }),
          isNull,
        );

        final validBytes = base64Encode(Uint8List(512));
        final invalidPackage = VectorSyncPackage(
          modelId: 'siglip',
          exportedAtMs: 1,
          vectors: <VectorSyncEntry>[
            VectorSyncEntry(
              assetId: ' ',
              modelId: 'siglip',
              dimensions: 512,
              vectorBase64: validBytes,
              scale: 1,
              updatedAtMs: 1,
            ),
            VectorSyncEntry(
              assetId: 'a1',
              modelId: 'other',
              dimensions: 512,
              vectorBase64: validBytes,
              scale: 1,
              updatedAtMs: 1,
            ),
            VectorSyncEntry(
              assetId: 'a1',
              modelId: 'siglip',
              dimensions: 100,
              vectorBase64: validBytes,
              scale: 1,
              updatedAtMs: 1,
            ),
            VectorSyncEntry(
              assetId: 'a1',
              modelId: 'siglip',
              dimensions: 512,
              vectorBase64: 'not base64!',
              scale: 1,
              updatedAtMs: 1,
            ),
            VectorSyncEntry(
              assetId: 'a1',
              modelId: 'siglip',
              dimensions: 512,
              vectorBase64: base64Encode(Uint8List(10)),
              scale: 1,
              updatedAtMs: 1,
            ),
            VectorSyncEntry(
              assetId: 'a1',
              modelId: 'siglip',
              dimensions: 512,
              vectorBase64: base64Encode(Uint8List(512)),
              scale: double.nan,
              updatedAtMs: 1,
            ),
            VectorSyncEntry(
              assetId: 'missing-asset',
              modelId: 'siglip',
              dimensions: 512,
              vectorBase64: validBytes,
              scale: 1,
              updatedAtMs: 1,
            ),
            VectorSyncEntry(
              assetId: 'a1',
              modelId: 'siglip',
              dimensions: 512,
              vectorBase64: validBytes,
              scale: 1,
              updatedAtMs: 1,
            ),
          ],
          deletedAssetIds: const <String>[' ', 'a3', 'unknown'],
        );
        await expectLater(
          service.importDelta(
            VectorSyncPackage(
              modelId: 'siglip',
              exportedAtMs: 1,
              vectors: const <VectorSyncEntry>[],
              schemaVersion: 9,
            ),
          ),
          throwsA(isA<VectorSyncException>()),
        );
        await expectLater(
          service.importDelta(package, expectedModelId: 'other'),
          throwsA(isA<VectorSyncException>()),
        );
        await expectLater(
          service.importDelta(package, nowMs: -1),
          throwsArgumentError,
        );
        final imported = await service.importDelta(invalidPackage, nowMs: 500);
        expect(imported.skippedCorrupted, 6);
        expect(imported.skippedMissingAssets, 1);
        expect(imported.imported, 1);
        expect(imported.deleted, 1);
        final allowed = await service.importDelta(
          VectorSyncPackage(
            modelId: 'siglip',
            exportedAtMs: 1,
            vectors: <VectorSyncEntry>[
              VectorSyncEntry(
                assetId: 'a2',
                modelId: 'siglip',
                dimensions: 512,
                vectorBase64: validBytes,
                scale: 1,
                updatedAtMs: 1,
              ),
            ],
          ),
          allowMissingAssets: true,
        );
        expect(allowed.imported, 1);
        expect(allowed.skippedMissingAssets, 0);
        // Imported vector is searchable.
        final found = await service.search(_unitVector(), modelId: 'siglip');
        expect(found.hits, isNotEmpty);
      },
    );
  });

  group('Face clustering and geometry', () {
    late AppDatabase db;
    late FaceClusteringService faces;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      faces = FaceClusteringService(
        db,
        clock: () => DateTime.utc(2026, 12, 30, 12),
      );
      await _seedAsset(db, 'asset-1');
      await _seedAsset(db, 'asset-2');
    });

    tearDown(() async {
      await db.close();
    });

    test('bbox, embedding and config validation', () {
      const box = BoundingBox(x: 10, y: 20, width: 30, height: 40);
      expect(box.right, 40);
      expect(box.bottom, 60);
      expect(box.area, 1200);
      expect(BoundingBox.fromJsonString('{"x":1,"y":2,"w":3,"h":4}').width, 3);
      expect(BoundingBox.fromJsonValue(<dynamic>[1, 2, 3, 4]).height, 4);
      expect(
        BoundingBox.fromJsonValue(<String, dynamic>{
          'x1': 1,
          'y1': 2,
          'x2': 5,
          'y2': 8,
        }).width,
        4,
      );
      expect(
        BoundingBox.fromJsonValue(<String, dynamic>{
          'left': 2,
          'top': 4,
          'right': 7,
          'bottom': 9,
        }).height,
        5,
      );
      expect(() => BoundingBox.fromJsonString('{bad'), throwsFormatException);
      expect(
        () => BoundingBox.fromJsonValue(<String, dynamic>{
          'x': 1,
          'y': 2,
          'w': 0,
          'h': 4,
        }),
        throwsFormatException,
      );
      expect(() => BoundingBox.fromJsonValue('bad'), throwsFormatException);
      expect(BoundingBox.fromJsonString(box.toJsonString()).x, 10);
      expect(BoundingBox.iou(box, box), closeTo(1.0, 1e-9));
      expect(
        BoundingBox.iou(
          box,
          const BoundingBox(x: 100, y: 100, width: 5, height: 5),
        ),
        0.0,
      );
      expect(
        BoundingBox.iou(
          const BoundingBox(x: 0, y: 0, width: 0, height: 0),
          box,
        ),
        0.0,
      );

      expect(
        () => FaceClusteringConfig(cosineThreshold: double.nan).validate(),
        throwsArgumentError,
      );
      expect(
        () => const FaceClusteringConfig(cosineThreshold: 2).validate(),
        throwsArgumentError,
      );
      expect(
        () => const FaceClusteringConfig(minPts: 0).validate(),
        throwsArgumentError,
      );
      expect(
        () => const FaceClusteringConfig(minScore: -1).validate(),
        throwsArgumentError,
      );
      expect(
        () => const FaceClusteringConfig(minScore: 2).validate(),
        throwsArgumentError,
      );

      final embedding = List<double>.filled(512, 0.0);
      embedding[0] = 3;
      embedding[1] = 4;
      final normalized = FaceClusteringService.normalizeEmbedding(embedding);
      expect(normalized[0], closeTo(0.6, 1e-9));
      expect(normalized[1], closeTo(0.8, 1e-9));
      expect(
        () => FaceClusteringService.normalizeEmbedding(<double>[1, 2]),
        throwsArgumentError,
      );
      final nanEmbedding = List<double>.filled(512, 0.0);
      nanEmbedding[0] = double.nan;
      expect(
        () => FaceClusteringService.normalizeEmbedding(nanEmbedding),
        throwsArgumentError,
      );
      expect(
        () => FaceClusteringService.normalizeEmbedding(
          List<double>.filled(512, 0.0),
        ),
        throwsArgumentError,
      );
      final blob = FaceClusteringService.embeddingToBlob(normalized);
      expect(blob, hasLength(FaceClusteringService.embeddingByteLength));
      final restored = FaceClusteringService.blobToEmbedding(blob);
      expect(restored[0], closeTo(0.6, 1e-6));
      expect(
        () => FaceClusteringService.embeddingToBlob(<double>[1]),
        throwsArgumentError,
      );
      expect(
        () => FaceClusteringService.embeddingToBlob(nanEmbedding),
        throwsArgumentError,
      );
      expect(
        () => FaceClusteringService.blobToEmbedding(Uint8List(10)),
        throwsArgumentError,
      );

      expect(
        () => FaceClusteringService.nonMaximumSuppression(
          const <FaceCandidate>[],
          iouThreshold: 2,
        ),
        throwsArgumentError,
      );
      final candidates = <FaceCandidate>[
        const FaceCandidate(
          bbox: BoundingBox(x: 0, y: 0, width: 10, height: 10),
          score: 0.9,
          embedding: <double>[1],
          eyesOpen: true,
        ),
        const FaceCandidate(
          bbox: BoundingBox(x: 1, y: 1, width: 10, height: 10),
          score: 0.8,
          embedding: <double>[1],
          eyesOpen: false,
        ),
        const FaceCandidate(
          bbox: BoundingBox(x: 20, y: 20, width: 10, height: 10),
          score: 0.8,
          embedding: <double>[1],
          eyesOpen: true,
        ),
        const FaceCandidate(
          bbox: BoundingBox(x: 30, y: 30, width: 10, height: 10),
          score: 0.7,
          embedding: <double>[1],
        ),
        const FaceCandidate(
          bbox: BoundingBox(x: 40, y: 40, width: 10, height: 10),
          score: double.nan,
          embedding: <double>[1],
        ),
      ];
      final nms = FaceClusteringService.nonMaximumSuppression(
        candidates,
        requireEyesOpen: true,
      );
      expect(nms, hasLength(2));
      final nmsTie = FaceClusteringService.nonMaximumSuppression(
        candidates.sublist(1, 4),
        minScore: 0.75,
      );
      expect(nmsTie.map((c) => c.bbox.x).toList(), <double>[1, 20]);
    });

    test('dbscan validation and clustering', () {
      expect(
        () => FaceClusteringService.dbscanCosine(
          const <List<double>>[],
          cosineThreshold: 2,
        ),
        throwsArgumentError,
      );
      expect(
        () => FaceClusteringService.dbscanCosine(
          const <List<double>>[],
          minPts: 0,
        ),
        throwsArgumentError,
      );
      expect(
        FaceClusteringService.dbscanCosine(const <List<double>>[]).labels,
        isEmpty,
      );
      expect(
        () => FaceClusteringService.dbscanCosine(const <List<double>>[
          <double>[],
        ]),
        throwsArgumentError,
      );
      expect(
        () => FaceClusteringService.dbscanCosine(const <List<double>>[
          <double>[1, 0],
          <double>[1],
        ]),
        throwsArgumentError,
      );
      final result = FaceClusteringService.dbscanCosine(
        const <List<double>>[
          <double>[1, 0],
          <double>[0.99, 0.01],
          <double>[0, 1],
        ],
        cosineThreshold: 0.9,
        minPts: 2,
      );
      expect(result.clusterCount, 1);
      expect(result.labels[0], 0);
      expect(result.labels[1], 0);
      expect(result.labels[2], -1);
      expect(result.noiseCount, 1);
    });

    test(
      'detections, clustering lifecycle and merge/recluster edge cases',
      () async {
        final emb = List<double>.filled(512, 0.0)..[0] = 1;
        await expectLater(
          faces.addDetection(
            assetId: 'asset-1',
            bbox: const BoundingBox(x: 0, y: 0, width: 10, height: 10),
            score: 2,
            embedding: emb,
          ),
          throwsArgumentError,
        );
        await expectLater(
          faces.addDetection(
            assetId: 'missing',
            bbox: const BoundingBox(x: 0, y: 0, width: 10, height: 10),
            score: 0.8,
            embedding: emb,
          ),
          throwsStateError,
        );
        final det1 = await faces.addDetection(
          id: ' det-1 ',
          assetId: 'asset-1',
          bbox: const BoundingBox(x: 0, y: 0, width: 10, height: 10),
          score: 0.9,
          embedding: emb,
          eyesOpen: true,
        );
        expect(det1.id, 'det-1');
        // addDetectionsForAsset: NMS disabled filtering and auto cluster.
        final candidates = <FaceCandidate>[
          FaceCandidate(
            bbox: const BoundingBox(x: 1, y: 1, width: 10, height: 10),
            score: 0.95,
            embedding: emb,
            eyesOpen: true,
          ),
          FaceCandidate(
            bbox: const BoundingBox(x: 1, y: 1, width: 10, height: 10),
            score: 0.4,
            embedding: emb,
            eyesOpen: true,
          ),
          FaceCandidate(
            bbox: const BoundingBox(x: 2, y: 2, width: 10, height: 10),
            score: 0.85,
            embedding: emb,
            eyesOpen: false,
          ),
        ];
        await expectLater(
          faces.addDetectionsForAsset(
            'asset-2',
            candidates,
            config: const FaceClusteringConfig(minPts: 0),
          ),
          throwsArgumentError,
        );
        final saved = await faces.addDetectionsForAsset(
          'asset-2',
          candidates,
          config: const FaceClusteringConfig(
            requireEyesOpen: true,
            minScore: 0.5,
          ),
          applyNms: false,
        );
        expect(saved, hasLength(1));
        expect(saved.single.score, 0.95);

        // Auto-cluster across two assets with identical embeddings.
        final pair = <FaceCandidate>[
          FaceCandidate(
            bbox: const BoundingBox(x: 0, y: 0, width: 10, height: 10),
            score: 0.9,
            embedding: emb,
            eyesOpen: true,
          ),
          FaceCandidate(
            bbox: const BoundingBox(x: 30, y: 0, width: 10, height: 10),
            score: 0.85,
            embedding: emb,
            eyesOpen: true,
          ),
        ];
        final clustered = await faces.addDetectionsForAsset(
          'asset-2',
          pair,
          config: const FaceClusteringConfig(minPts: 2),
          autoCluster: true,
        );
        expect(clustered, hasLength(2));
        final clusters = await faces.listClusters();
        expect(clusters, isNotEmpty);
        final firstCluster = clusters.first;
        expect(firstCluster.memberCount, greaterThanOrEqualTo(2));
        expect(await faces.detectionsForCluster(firstCluster.id), isNotEmpty);
        await faces.setClusterLabel(firstCluster.id, '  Alice  ');
        expect((await faces.listClusters()).first.label, 'Alice');
        await faces.setClusterLabel(firstCluster.id, '   ');
        expect((await faces.listClusters()).first.label, isNull);

        await expectLater(faces.clusterDetection('missing'), throwsStateError);
        // Low score detection returns null without throwing.
        final low = await faces.addDetection(
          assetId: 'asset-1',
          bbox: const BoundingBox(x: 0, y: 0, width: 5, height: 5),
          score: 0.1,
          embedding: emb,
        );
        expect(await faces.clusterDetection(low.id), isNull);
        // requires eyesOpen filters closed-eye detection.
        final closed = await faces.addDetection(
          assetId: 'asset-1',
          bbox: const BoundingBox(x: 0, y: 0, width: 5, height: 5),
          score: 0.9,
          embedding: emb,
          eyesOpen: false,
        );
        expect(
          await faces.clusterDetection(
            closed.id,
            config: const FaceClusteringConfig(requireEyesOpen: true),
          ),
          isNull,
        );
        // Detection with orthogonal embedding keeps preassigned manual id.
        final orth = List<double>.filled(512, 0.0)..[5] = 1;
        await db
            .into(db.faceClusters)
            .insert(
              FaceClustersCompanion.insert(
                id: 'manual-cluster',
                createdAtMs: const Value(1),
                updatedAtMs: const Value(1),
              ),
            );
        final manual = await faces.addDetection(
          assetId: 'asset-1',
          bbox: const BoundingBox(x: 0, y: 0, width: 5, height: 5),
          score: 0.9,
          embedding: orth,
          clusterId: 'manual-cluster',
        );
        expect(await faces.clusterDetection(manual.id), 'manual-cluster');

        // Recluster all reuses/removes old clusters and skips corrupted rows.
        await _seedAsset(db, 'asset-3');
        await db
            .into(db.faceDetections)
            .insert(
              FaceDetectionsCompanion.insert(
                id: 'corrupt-face',
                assetId: 'asset-3',
                bboxJson: const Value('{}'),
                score: const Value(0.9),
                embedding: Uint8List.fromList(<int>[1, 2, 3]),
              ),
            );
        final recluster = await faces.reclusterAll(
          config: const FaceClusteringConfig(minPts: 2),
        );
        expect(recluster.membersAssigned, greaterThanOrEqualTo(2));
        expect(recluster.totalClusters, greaterThanOrEqualTo(1));

        // mergeClusters validation and merge.
        final listBeforeMerge = await faces.listClusters();
        expect(() => faces.mergeClusters('x', 'x'), throwsArgumentError);
        await expectLater(
          faces.mergeClusters('missing', 'x'),
          throwsStateError,
        );
        await expectLater(
          faces.mergeClusters(listBeforeMerge.first.id, 'missing'),
          throwsStateError,
        );
        if (listBeforeMerge.length >= 2) {
          final merged = await faces.mergeClusters(
            listBeforeMerge[0].id,
            listBeforeMerge[1].id,
          );
          expect(merged.id, listBeforeMerge[0].id);
          expect(
            (await faces.listClusters()).length,
            listBeforeMerge.length - 1,
          );
        }
        // Merge empty clusters falls back to stored centroid/representative.
        await db
            .into(db.faceClusters)
            .insert(
              FaceClustersCompanion.insert(
                id: 'empty-keep',
                centroid: Value(FaceClusteringService.embeddingToBlob(emb)),
                representativeAssetId: const Value('asset-1'),
                memberCount: const Value(0),
                createdAtMs: const Value(1),
                updatedAtMs: const Value(1),
              ),
            );
        await db
            .into(db.faceClusters)
            .insert(
              FaceClustersCompanion.insert(
                id: 'empty-merge',
                centroid: Value(FaceClusteringService.embeddingToBlob(emb)),
                memberCount: const Value(0),
                createdAtMs: const Value(1),
                updatedAtMs: const Value(1),
              ),
            );
        final emptyMerged = await faces.mergeClusters(
          'empty-keep',
          'empty-merge',
        );
        expect(emptyMerged.representativeAssetId, 'asset-1');
        expect(emptyMerged.memberCount, 0);
        expect(
          (await faces.listClusters()).any((c) => c.id == 'empty-merge'),
          isFalse,
        );
      },
    );
  });

  group('VectorIndexService virtual-table mirror paths', () {
    test(
      'mirror upsert/delete, rebuild, import/export and vec fallback',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        await _seedAsset(db, 'a1');
        await _seedAsset(db, 'a2');
        await db.customStatement(
          'CREATE TABLE vec_clip_index ('
          'asset_id TEXT PRIMARY KEY, model_id TEXT, embedding BLOB)',
        );
        final support = _FakeVecSupport(db);
        final service = VectorIndexService(
          db,
          vecSupport: support,
          clock: () => DateTime.utc(2026, 12, 30, 12),
        );
        await service.initialize();
        expect(service.support.hasVirtualTable, isTrue);

        final emb = List<double>.filled(512, 0.0)..[1] = 1;
        await service.upsertVector(
          assetId: 'a1',
          modelId: 'siglip',
          vector: emb,
        );
        var mirrorRows = await db
            .customSelect(
              'SELECT asset_id FROM vec_clip_index ORDER BY asset_id',
            )
            .get();
        expect(mirrorRows.map((r) => r.data['asset_id']), <String>['a1']);

        expect(
          await service.upsertBatch(<VectorRecord>[
            VectorRecord(assetId: 'a2', modelId: 'siglip', vector: emb),
          ]),
          1,
        );
        mirrorRows = await db
            .customSelect(
              'SELECT asset_id FROM vec_clip_index ORDER BY asset_id',
            )
            .get();
        expect(mirrorRows, hasLength(2));

        expect(await service.deleteVector('a1'), isTrue);
        mirrorRows = await db
            .customSelect('SELECT asset_id FROM vec_clip_index')
            .get();
        expect(mirrorRows, hasLength(1));

        expect(await service.deleteByModel('siglip'), 1);
        mirrorRows = await db
            .customSelect('SELECT asset_id FROM vec_clip_index')
            .get();
        expect(mirrorRows, isEmpty);

        // Reinsert valid + corrupted rows and rebuild mirrors valid only.
        await service.upsertVector(
          assetId: 'a1',
          modelId: 'siglip',
          vector: emb,
        );
        await _seedAsset(db, 'bad1');
        await _rawVector(
          db,
          'bad1',
          bytes: Uint8List.fromList(<int>[1]),
          modelId: 'siglip',
        );
        final report = await service.rebuildIndex(modelId: 'siglip');
        expect(report.scanned, 2);
        expect(report.valid, 1);
        expect(report.corruptedRemoved, 1);
        expect(report.mirrored, 1);
        final reportAll = await service.rebuildIndex();
        expect(reportAll.scanned, 1);
        expect(reportAll.mirrored, 1);

        final exported = await service.exportDelta(
          sinceMs: 0,
          modelId: 'siglip',
        );
        expect(
          exported.exportedAtMs,
          DateTime.utc(2026, 12, 30, 12).millisecondsSinceEpoch,
        );
        final package = VectorSyncPackage(
          modelId: 'siglip',
          exportedAtMs: 1,
          vectors: <VectorSyncEntry>[
            VectorSyncEntry(
              assetId: 'a2',
              modelId: 'siglip',
              dimensions: 512,
              vectorBase64: base64Encode(Uint8List(512)),
              scale: 1,
              updatedAtMs: 1,
            ),
          ],
        );
        final imported = await service.importDelta(package);
        expect(imported.imported, 1);
        mirrorRows = await db
            .customSelect(
              'SELECT asset_id FROM vec_clip_index ORDER BY asset_id',
            )
            .get();
        expect(mirrorRows.map((r) => r.data['asset_id']), <String>['a1', 'a2']);

        // hasVirtualTable triggers _searchViaVec; missing vec functions/columns
        // make it return null and fall back to exact int8 search.
        final searchResult = await service.search(
          emb,
          modelId: 'siglip',
          topK: 5,
        );
        expect(searchResult.backend, VectorSearchBackend.exactInt8);
        expect(searchResult.hits, isNotEmpty);

        // Invalid empty asset ids.
        await expectLater(
          service.upsertVector(assetId: ' ', modelId: 'siglip', vector: emb),
          throwsArgumentError,
        );
      },
    );

    test('extra geometry, dbscan and face edge branches', () async {
      expect(
        BoundingBox.fromJsonValue(<String, dynamic>{
          'x': '1.5',
          'y': '2',
          'w': '3',
          'h': '4',
        }).x,
        1.5,
      );
      expect(
        () => BoundingBox.fromJsonValue(<String, dynamic>{
          'x': 'bad',
          'y': '2',
          'w': '3',
          'h': '4',
        }),
        throwsFormatException,
      );
      expect(
        () => Int8VectorCodec.cosineSimilarity(<double>[], <double>[]),
        throwsArgumentError,
      );
      // Equal score + equal x coordinates sorts by y.
      final candidates = <FaceCandidate>[
        const FaceCandidate(
          bbox: BoundingBox(x: 0, y: 5, width: 2, height: 2),
          score: 0.8,
          embedding: <double>[1],
        ),
        const FaceCandidate(
          bbox: BoundingBox(x: 0, y: 1, width: 2, height: 2),
          score: 0.8,
          embedding: <double>[1],
        ),
      ];
      final sorted = FaceClusteringService.nonMaximumSuppression(candidates);
      expect(sorted.first.bbox.y, 1);

      // DBSCAN: earlier noise point later claimed by a core cluster and seed
      // expansion adding a new candidate.
      double rad(double deg) => deg * 3.141592653589793 / 180;
      List<double> dir(double deg) => <double>[1, 0];
      final points = <List<double>>[
        <double>[0.64, -0.77], // C: similar to A only
        <double>[1, 0], // A: core with C and D
        <double>[0.64, 0.77], // D: similar to A and B
        <double>[-0.17, 0.98], // B: similar to D only
      ];
      // Verify helper math not needed; run clustering.
      final dbscan = FaceClusteringService.dbscanCosine(
        points,
        cosineThreshold: 0.5,
        minPts: 3,
      );
      expect(dbscan.labels.first, 0);
      expect(dbscan.labels[1], 0);
      expect(dbscan.labels[2], 0);
      expect(dbscan.labels[3], 0);
      expect(dir(0), <double>[1, 0]);
      expect(rad(180), closeTo(3.141592653589793, 1e-9));

      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final faces = FaceClusteringService(db);
      final emb512 = List<double>.filled(512, 0.0)..[0] = 1;
      await expectLater(
        faces.addDetection(
          assetId: ' ',
          bbox: const BoundingBox(x: 0, y: 0, width: 1, height: 1),
          score: 0.9,
          embedding: emb512,
        ),
        throwsArgumentError,
      );
    });
  });
}

class _FakeVecSupport extends SqliteVecSupport {
  _FakeVecSupport(super.db) : super(vectorDimensions: 512);

  @override
  bool get hasVirtualTable => true;

  @override
  bool get isAvailable => true;

  @override
  bool get isInitialized => true;

  @override
  String? get vecVersion => '0.1.6';

  @override
  Future<bool> initialize() async => true;
}
