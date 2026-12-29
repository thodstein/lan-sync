import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/v2/ai/ai_router_engine.dart';
import 'package:lan_sync/v2/ai/privacy_gate.dart';
import 'package:lan_sync/v2/media/offline_media_repository.dart';
import 'package:lan_sync/v2/pro/pro_modules.dart';
import 'package:lan_sync/v2/telegram/telegram_bridge_service.dart';
import 'package:lan_sync/v2/v2_services.dart';
import 'package:omnicore_sdk/omnicore_sdk.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  test('V2Services собирает все сервисы v2.0 и работает end-to-end', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final store = InMemorySecretStore();
    final v2 = await V2Services.create(
      db: db,
      secretStore: store,
      deviceId: 'device-test-1',
      isAndroid: false,
      isWindows: true,
    );
    addTearDown(() async {
      await v2.dispose();
      await db.close();
    });

    expect(v2.offlineMedia, isNotNull);
    expect(v2.vectorIndex, isNotNull);
    expect(v2.tieredStorage.quotaGb, inInclusiveRange(1, 4096));
    expect(v2.omnicore.manifest.moduleId, 'lansync');
    expect(v2.omnicore.manifest.aiSlotRequest, AiSlotRequest.p2Background);
    expect(v2.omnicore.resolve(), isA<StandaloneModuleHost>());

    // Медиатека + пин.
    final asset = await v2.offlineMedia.upsertMediaAsset(
      MediaAssetDraft(
        blake3: 'a' * 64,
        relativePath: 'photos/2026/07/cat.jpg',
        mimeType: 'image/jpeg',
        sizeBytes: 2048,
        createdAtMs: 1700000000000,
        modifiedAtMs: 1700000000000,
        metadataJson: '{"screenshot":false}',
        syncedVerified: true,
      ),
    );
    await v2.tieredStorage.pin(asset.id);
    final pinned = await v2.offlineMedia.getById(asset.id);
    expect(pinned?.isPinned, isTrue);
    expect(pinned?.tierLevel, 0);

    // AI-провайдер: ключ только в SecretStore.
    final provider = await v2.aiRouter.saveProvider(
      const AiProviderConfig(
        id: 'p1',
        kind: AiProviderKind.gemini,
        name: 'Gemini Flash',
        modelId: AiModelDefaults.geminiFlash,
        supportsVision: true,
        priority: 1,
      ),
      apiKey: 'test-secret-key-123',
    );
    expect(provider.apiKeySecretRef, isNotNull);
    expect(provider.apiKeySecretRef, isNot('test-secret-key-123'));
    expect(await store.read(provider.apiKeySecretRef!), 'test-secret-key-123');
    final rawKv = await db.getKv('ai_key_p1');
    expect(rawKv, isNull);
    expect(await v2.aiRouter.listProviders(), hasLength(1));

    // Privacy Gate: STRICT_LOCAL блокирует облако.
    final decision = await v2.privacyGate.evaluate(
      action: 'ask_gallery',
      requestedLevel: AiPrivacyLevel.strictLocal,
      providerKind: 'gemini',
      providerIsCloud: true,
      prompt: 'Покажи паспорт 4509 123456',
      relativePath: 'Документы/Личное/passport.txt',
    );
    expect(decision.allowed, isFalse);

    // Telegram: без согласия сетевые вызовы запрещены.
    expect(await v2.telegram.hasConsent(), isFalse);
    await expectLater(
      v2.telegram.sendHeartbeat(),
      throwsA(isA<TelegramConsentRequiredException>()),
    );

    // PRO: 7 модулей, паника/разблокировка.
    final statuses = v2.proModules.statuses();
    expect(statuses, hasLength(7));
    expect(statuses.map((s) => s.id), containsAll(ProModuleId.values));
    await v2.proModules.panicLock();
    expect(v2.proModules.isPanicLocked, isTrue);
    await v2.proModules.unlockPanicLock();
    expect(v2.proModules.isPanicLocked, isFalse);

    // Умная очистка: сканирование не падает на пустой/одной записи.
    final plan = await v2.smartCleanup.scan();
    expect(plan.scannedItems, greaterThanOrEqualTo(1));
    expect(plan.candidates, isEmpty);
  });
}
