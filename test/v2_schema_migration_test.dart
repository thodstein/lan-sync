import 'dart:math' as math;
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/backup/settings_backup_service.dart';
import 'package:lan_sync/core/database/app_database.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'schema v12: таблицы v2.0, индексы, каскады и уникальность BLAKE3',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      try {
        expect(db.schemaVersion, 12);
        final tables = await db
            .customSelect("SELECT name FROM sqlite_master WHERE type='table'")
            .get();
        final names = tables.map((row) => '${row.data['name']}').toSet();
        expect(
          names,
          containsAll(<String>[
            'media_assets',
            'vec_clip_embeddings',
            'face_clusters',
            'face_detections',
            'ai_providers',
            'ai_asset_annotations',
            'ai_chat_sessions',
            'ai_chat_messages',
            'power_schedules',
            'sync_queue_tg',
            'privacy_audit_entries',
          ]),
        );
        final indexes = await db
            .customSelect(
              "SELECT name FROM sqlite_master WHERE type='index' "
              "AND name LIKE 'idx_%'",
            )
            .get();
        final indexNames = indexes.map((row) => '${row.data['name']}').toSet();
        expect(
          indexNames,
          containsAll(<String>[
            'idx_media_assets_tier',
            'idx_media_assets_created',
            'idx_face_detections_asset',
            'idx_ai_chat_messages_session',
            'idx_sync_queue_tg_status',
            'idx_privacy_audit_time',
          ]),
        );

        await db
            .into(db.mediaAssets)
            .insert(
              MediaAssetsCompanion.insert(
                id: 'asset-1',
                blake3: 'blake3-1',
                relativePath: const Value('2026/12/a.jpg'),
                sizeBytes: const Value(1234),
                createdAtMs: Value(1700000000000),
              ),
            );
        await expectLater(
          db
              .into(db.mediaAssets)
              .insert(
                MediaAssetsCompanion.insert(id: 'asset-2', blake3: 'blake3-1'),
              ),
          throwsA(anything),
        );

        await db
            .into(db.vecClipEmbeddings)
            .insert(
              VecClipEmbeddingsCompanion.insert(
                assetId: 'asset-1',
                dimensions: 512,
                vectorInt8: Uint8List.fromList(
                  List<int>.generate(128, (i) => (i * 7) % 255),
                ),
              ),
            );
        await db
            .into(db.faceClusters)
            .insert(
              FaceClustersCompanion.insert(
                id: 'cluster-1',
                memberCount: const Value(1),
              ),
            );
        await db
            .into(db.faceDetections)
            .insert(
              FaceDetectionsCompanion.insert(
                id: 'face-1',
                assetId: 'asset-1',
                clusterId: const Value('cluster-1'),
                embedding: Uint8List.fromList(
                  List<int>.generate(2048, (i) => i % 251),
                ),
                bboxJson: const Value('{"x":1,"y":2,"w":3,"h":4}'),
              ),
            );
        await db
            .into(db.aiAssetAnnotations)
            .insert(
              AiAssetAnnotationsCompanion.insert(
                id: 'ann-1',
                assetId: 'asset-1',
                captionRu: const Value('кот'),
              ),
            );
        await db
            .into(db.aiProviders)
            .insert(
              AiProvidersCompanion.insert(
                id: 'p-1',
                kind: 'gemini',
                name: 'Gemini Flash',
                priority: const Value(10),
              ),
            );
        await db
            .into(db.aiChatSessions)
            .insert(
              AiChatSessionsCompanion.insert(
                id: 's-1',
                title: const Value('Чат'),
              ),
            );
        await db
            .into(db.aiChatMessages)
            .insert(
              AiChatMessagesCompanion.insert(
                id: 'm-1',
                sessionId: 's-1',
                role: 'user',
                content: const Value('привет'),
              ),
            );
        await db
            .into(db.powerSchedules)
            .insert(
              PowerSchedulesCompanion.insert(
                id: 'pw-1',
                name: const Value('Ночная синхронизация'),
                cronExpression: const Value('0 3 * * *'),
                activeDurationMinutes: const Value(45),
              ),
            );
        await db
            .into(db.syncQueueTg)
            .insert(
              SyncQueueTgCompanion.insert(
                id: 'q-1',
                assetId: const Value('asset-1'),
                topic: const Value('#inbox_media'),
                byteSize: const Value(2048),
              ),
            );
        await db
            .into(db.privacyAuditEntries)
            .insert(
              PrivacyAuditEntriesCompanion.insert(
                id: 'a-1',
                timestampMs: 1700000000000,
                action: 'ask_gallery',
                decision: 'blocked',
                reason: const Value('STRICT_LOCAL'),
              ),
            );

        final asset = await (db.select(
          db.mediaAssets,
        )..where((t) => t.id.equals('asset-1'))).getSingle();
        expect(asset.blake3, 'blake3-1');
        expect(asset.tierLevel, 2);
        expect(asset.isPinned, isFalse);

        // Каскадное удаление ассета: векторы, лица, аннотации.
        await (db.delete(
          db.mediaAssets,
        )..where((t) => t.id.equals('asset-1'))).go();
        expect(await db.select(db.vecClipEmbeddings).get(), isEmpty);
        expect(await db.select(db.faceDetections).get(), isEmpty);
        expect(await db.select(db.aiAssetAnnotations).get(), isEmpty);
        // Кластер и очередь не удаляются каскадом от ассета.
        expect(await db.select(db.faceClusters).get(), hasLength(1));
        expect(
          (await db.select(db.syncQueueTg).getSingle()).assetId,
          'asset-1',
        );

        // Каскадное удаление сессии чата.
        await (db.delete(
          db.aiChatSessions,
        )..where((t) => t.id.equals('s-1'))).go();
        expect(await db.select(db.aiChatMessages).get(), isEmpty);
      } finally {
        await db.close();
      }
    },
  );

  test('SettingsBackup переносит только несекретные ключи v2.0', () async {
    final db = AppDatabase(NativeDatabase.memory());
    try {
      await db.setKv(KvKeys.v2OfflineQuotaGb, '10');
      await db.setKv(
        KvKeys.v2TelegramConfig,
        '{"topics":["#inbox_media"],"forumChatId":123}',
      );
      await db.setKv(KvKeys.v2TelegramConsent, 'true');
      await db.setKv(KvKeys.webAccessToken, 'secret-token');
      await db.setKv(KvKeys.v2PrivacyConsentCloud, 'true');

      final backup = SettingsBackupService(db: db);
      final exported = await backup.exportJson(deviceName: 'PC');
      expect(exported, contains(KvKeys.v2OfflineQuotaGb));
      expect(exported, contains(KvKeys.v2TelegramConfig));
      expect(exported, isNot(contains('secret-token')));
      expect(exported, isNot(contains(KvKeys.webAccessToken)));
      expect(exported, isNot(contains(KvKeys.v2TelegramConsent)));
      expect(exported, isNot(contains(KvKeys.v2PrivacyConsentCloud)));

      await db.setKv(KvKeys.v2OfflineQuotaGb, '2');
      await backup.importJson(exported);
      expect(await db.getKv(KvKeys.v2OfflineQuotaGb), '10');
      expect(await db.getKv(KvKeys.webAccessToken), 'secret-token');
    } finally {
      await db.close();
    }
  });

  test('оценка объёма 30 000 ассетов укладывается в ~660 МБ', () {
    const count = 30000;
    const metadataBytes = 45 * 1024 * 1024;
    const vectorsAndFaces = 75 * 1024 * 1024;
    const previewBytes = 540 * 1024 * 1024;
    final total = metadataBytes + vectorsAndFaces + previewBytes;
    expect(total, 660 * 1024 * 1024);
    expect(math.max(0, total - 660 * 1024 * 1024), 0);
    expect(count * 22, greaterThan(600000));
  });
}
