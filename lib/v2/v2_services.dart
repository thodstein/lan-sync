/// Контейнер сервисов LAN Sync v2.0: Offline-First медиатека, локальный
/// компьютерный интеллект, Privacy Gate/AI-роутер, питание ПК, E2EE
/// Telegram-мост, голосовой/экранный агент и модули «Экосистемы ПРО».
///
/// Секреты (API-ключи, BIP-39, Telegram-сессия, ключи шифрования модулей)
/// живут только в [SecretStore]; в БД/KV пишется несекретная конфигурация.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../core/crypto/secret_store.dart';
import '../core/database/app_database.dart';
import 'agent/kill_switch.dart';
import 'agent/screen_privacy.dart';
import 'agent/voice_screen_agent.dart';
import 'ai/ai_gallery_service.dart';
import 'ai/ai_router_engine.dart';
import 'ai/hashing_text_embedder.dart';
import 'ai/privacy_gate.dart';
import 'donors/donor_feature_service.dart';
import 'media/android_media_collector.dart';
import 'media/media_derivatives_service.dart';
import 'media/offline_media_repository.dart';
import 'media/tiered_storage_manager.dart';
import 'media/vector_index.dart';
import 'native/native_donor_bridge.dart';
import 'omnicore/ipc_hosts.dart';
import 'omnicore/omnicore_container.dart';
import 'power/power_management_service.dart';
import 'power/power_models.dart';
import 'pro/pro_modules.dart';
import 'platform/platform_v2_bridge.dart';
import 'telegram/native_telegram_transport.dart';
import 'telegram/telegram_bridge_service.dart';

class V2Services {
  V2Services._({
    required this.db,
    required this.secretStore,
    required this.deviceId,
    required this.isAndroid,
    required this.isWindows,
    required this.offlineMedia,
    required this.vectorIndex,
    required this.faceClustering,
    required this.tieredStorage,
    required this.derivatives,
    required this.androidCollector,
    required this.privacyGate,
    required this.aiRouter,
    required this.askGallery,
    required this.docRadar,
    required this.snapVault,
    required this.autoCurator,
    required this.videoAnalysis,
    required this.power,
    required this.telegram,
    required this.voiceAgent,
    required this.proModules,
    required this.smartCleanup,
    required this.donors,
    required this.nativeDonors,
    required this.platformBridge,
    required this.omnicoreStartup,
  });

  final AppDatabase db;
  final SecretStore secretStore;
  final String deviceId;
  final bool isAndroid;
  final bool isWindows;

  final OfflineMediaRepository offlineMedia;
  final VectorIndexService vectorIndex;
  final FaceClusteringService faceClustering;
  final TieredStorageManager tieredStorage;
  final MediaDerivativesService derivatives;
  final AndroidMediaCollector androidCollector;
  final PrivacyGate privacyGate;
  final AiRouterEngine aiRouter;
  final AskGalleryService askGallery;
  final DocRadarService docRadar;
  final SnapVaultService snapVault;
  final AutoCuratorService autoCurator;
  final VideoAnalysisService videoAnalysis;
  final PowerServiceController power;
  final TelegramBridgeService telegram;
  final VoiceScreenAgent voiceAgent;
  final ProModulesController proModules;
  final SmartCleanupService smartCleanup;
  final DonorFeatureService donors;
  final NativeDonorBridge? nativeDonors;
  final PlatformV2Bridge platformBridge;
  final OmniCoreStartup omnicoreStartup;

  /// Контейнер OmniCore (в текущем Contract Freeze v1.0 — Standalone).
  OmniCoreContainer get omnicore => omnicoreStartup.container;

  /// Диагностика доступности OmniCore-хоста (раздел «Система»).
  OmniCoreAvailability get omnicoreAvailability => omnicoreStartup.availability;

  Timer? _powerTimer;
  bool _started = false;
  bool _disposed = false;

  static Future<V2Services> create({
    required AppDatabase db,
    required SecretStore secretStore,
    required String deviceId,
    required bool isAndroid,
    required bool isWindows,
    DateTime Function()? clock,
    PlatformV2Bridge? platformBridge,
  }) async {
    final now = clock ?? DateTime.now;
    final paired = await db.getPairedDevices();
    final authorizedIds = <String>{
      for (final device in paired)
        if (device.revokedAt == null)
          (device.keyId.trim().isNotEmpty
              ? device.keyId.trim()
              : device.publicKey.trim()),
    };

    final offlineMedia = OfflineMediaRepository(db, clock: now);
    final vectorIndex = VectorIndexService(db, clock: now);
    await vectorIndex.initialize();
    final faceClustering = FaceClusteringService(db, clock: now);
    final tieredStorage = TieredStorageManager(db, clock: now);
    await tieredStorage.initialize();
    final derivatives = MediaDerivativesService(clock: now);
    final androidCollector = AndroidMediaCollector(
      bridge: MediaPlatformChannelBridge(),
      db: db,
      repository: offlineMedia,
      clock: now,
    );

    final privacyGate = PrivacyGate(db: db, now: now);
    final aiRouter = AiRouterEngine(
      db: db,
      secretStore: secretStore,
      privacyGate: privacyGate,
      now: now,
    );
    final askGallery = AskGalleryService(
      db: db,
      router: aiRouter,
      embedder: HashingTextEmbedder(),
      now: now,
    );
    final docRadar = DocRadarService(db: db, router: aiRouter, now: now);
    final snapVault = SnapVaultService(db: db, now: now);
    final autoCurator = AutoCuratorService(db: db, now: now);
    final videoAnalysis = VideoAnalysisService(
      db: db,
      router: aiRouter,
      frameExtractor: FfmpegVideoFrameExtractor(),
      now: now,
    );

    final powerAdapter = NativeBridgePowerAdapter();
    final power = PowerServiceController(
      db: db,
      adapter: powerAdapter,
      clock: now,
    );

    final telegramTransport = NativeTelegramTransport();
    final telegram = TelegramBridgeService(
      db: db,
      secretStore: secretStore,
      transport: telegramTransport,
      clock: now,
    );

    final recorder = MethodChannelAudioRecorderAdapter();
    final localWhisperPath =
        Platform.environment['LAN_SYNC_WHISPER_BIN'] ?? 'whisper-cli';
    final localWhisperModel =
        Platform.environment['LAN_SYNC_WHISPER_MODEL'] ?? '';
    final stt = FallbackSpeechToTextAdapter(
      primary: LocalWhisperSttAdapter(
        executablePath: localWhisperPath,
        modelPath: localWhisperModel,
        clock: now,
      ),
      fallback: CloudSpeechToTextAdapter(
        provider: CloudSttProvider.groq,
        apiKeyProvider: () => secretStore.read('voice_stt_groq_api_key_v1'),
        clock: now,
      ),
    );
    final tts = WinRtSpeechSynthesisAdapter();
    final voiceAgent = VoiceScreenAgent(
      recorder: recorder,
      stt: stt,
      tts: tts,
      capture: XcapScreenCaptureAdapter(clock: now),
      uia: MethodChannelUiaTreeAdapter(),
      windowInfo: MethodChannelWindowInfoProvider(),
      input: EnigoInputExecutor(),
      systemCommands: SystemCommandExecutor(),
      remoteVlm: null,
      localVlm: LocalVlmAdapter(),
      privacyGate: ScreenPrivacyGate(),
      killSwitch: KillSwitchDetector(),
      confirmationHandler: DualConfirmationHandler.adapters(
        windowAdapter: WindowConfirmationAdapter(),
        voiceAdapter: VoiceConfirmationAdapter(
          recorder: recorder,
          stt: stt,
          tts: tts,
        ),
      ),
      wakeWordDetector: OpenWakeWordDetector(),
      clock: now,
    );

    final proCipher = await AesGcmProCipher.fromSecretStore(secretStore);
    final proKv = AppDatabaseProKvStore(db);
    final screenRecall = ScreenRecallService(
      capture: MethodChannelRecallCaptureSource(),
      ocr: MethodChannelOcrAdapter(),
      store: EncryptedFileRecallStore(
        directoryProvider: () async {
          final base = await getApplicationSupportDirectory();
          return Directory(p.join(base.path, 'screen_recall'));
        },
        cipher: proCipher,
      ),
      index: EncryptedInMemoryRecallIndex(kvStore: proKv, cipher: proCipher),
      clock: now,
    );
    final scribe = MeetingScribeService(
      audio: WasapiLoopbackMethodChannelAdapter(),
      stt: ProcessScribeSttAdapter(
        executablePath: localWhisperPath,
        modelPath: localWhisperModel,
      ),
      store: EncryptedScribeStore(kvStore: proKv, cipher: proCipher),
      clock: now,
    );
    final kvm = KvmService(
      capture: XcapKvmCaptureSource(clock: now),
      encoder: NvencMediaFoundationEncoder(),
      transport: IrohQuicKvmTransport(),
      sessions: KvmSessionManager(
        authorizedDeviceIds: authorizedIds,
        clock: now,
      ),
      curtain: PlatformPrivacyCurtain(),
      inputSink: EnigoKvmInputSink(),
      clock: now,
    );
    final clipboardCipher = AesGcmClipboardCipher(
      await _loadOrCreateKey(secretStore, 'pro_continuity_clipboard_key_v1'),
    );
    final clipboardAdapter = isAndroid
        ? AndroidClipboardAdapter()
        : Win32ClipboardAdapter();
    final clipboard = ContinuityClipboardService(
      senderDeviceId: deviceId,
      authorizedDeviceIds: authorizedIds,
      cipher: clipboardCipher,
      transport: ChannelClipboardTransport(kind: ClipboardTransportKind.iroh),
      clipboard: clipboardAdapter,
      history: ClipboardHistoryStore(
        kvStore: proKv,
        cipher: clipboardCipher,
        clock: now,
      ),
      clock: now,
    );
    final visualRpa = VisualRpaService(
      input: EnigoInputExecutor(),
      lookup: MethodChannelRpaWindowLookup(),
      eventSource: MethodChannelRpaEventSource(),
      killSwitch: KillSwitchDetector(),
      clock: now,
    );
    final tripGuard = TripGuardService(
      telemetry: MethodChannelTelemetryProvider(clock: now),
      panicLockHandler: MethodChannelPanicLockHandler(),
      clock: now,
    );
    final selfUpdater = SelfUpdaterService(
      releaseClient: HttpGitHubReleaseClient(),
      kvStore: proKv,
      fs: const IoAtomicFs(),
      config: SelfUpdaterConfig(
        platform: isAndroid
            ? SelfUpdatePlatform.android
            : SelfUpdatePlatform.windows,
      ),
      clock: now,
    );
    final proModules = ProModulesController(
      kvStore: proKv,
      modules: <ProModuleId, ProModule>{
        ProModuleId.screenRecall: screenRecall,
        ProModuleId.meetingScribe: scribe,
        ProModuleId.kvm: kvm,
        ProModuleId.continuityClipboard: clipboard,
        ProModuleId.visualRpa: visualRpa,
        ProModuleId.tripGuard: tripGuard,
        ProModuleId.selfUpdater: selfUpdater,
      },
      clock: now,
    );
    await proModules.load();

    final smartCleanup = SmartCleanupService(
      source: _DbGalleryMediaSource(db),
      deleter: _DbMediaDeleter(db, now),
      clock: now,
    );
    final nativeDonors = NativeDonorBridge.tryOpen();
    final donors = DonorFeatureService(
      db,
      offlineMedia: offlineMedia,
      clock: now,
      nativeDonors: nativeDonors,
    );

    // Probe OmniCore named pipe (Windows): режим omnicore_host выбирается
    // только если доступны все 8 хостов, иначе полноценный Standalone.
    final omnicoreStartup = await OmniCoreModeResolver(clock: now)
        .resolveStartup();

    return V2Services._(
      db: db,
      secretStore: secretStore,
      deviceId: deviceId,
      isAndroid: isAndroid,
      isWindows: isWindows,
      offlineMedia: offlineMedia,
      vectorIndex: vectorIndex,
      faceClustering: faceClustering,
      tieredStorage: tieredStorage,
      derivatives: derivatives,
      androidCollector: androidCollector,
      privacyGate: privacyGate,
      aiRouter: aiRouter,
      askGallery: askGallery,
      docRadar: docRadar,
      snapVault: snapVault,
      autoCurator: autoCurator,
      videoAnalysis: videoAnalysis,
      power: power,
      telegram: telegram,
      voiceAgent: voiceAgent,
      proModules: proModules,
      smartCleanup: smartCleanup,
      donors: donors,
      nativeDonors: nativeDonors,
      platformBridge: platformBridge ?? PlatformV2Bridge.shared,
      omnicoreStartup: omnicoreStartup,
    );
  }

  static Future<Uint8List> _loadOrCreateKey(
    SecretStore store,
    String keyName,
  ) async {
    final existing = await store.read(keyName);
    if (existing != null && existing.trim().isNotEmpty) {
      try {
        final decoded = base64Decode(existing.trim());
        if (decoded.length == 32) {
          return Uint8List.fromList(decoded);
        }
      } catch (_) {
        // Повреждённый ключ заменяется новым (старые данные недоступны).
      }
    }
    final random = Random.secure();
    final fresh = Uint8List.fromList(
      List<int>.generate(32, (_) => random.nextInt(256)),
    );
    await store.write(keyName, base64Encode(fresh));
    return fresh;
  }

  /// Запускает фоновые части v2.0 (таймер питания Windows, включённые ПРО).
  Future<void> start() async {
    if (_started || _disposed) {
      return;
    }
    _started = true;
    if (isWindows) {
      await power.tick().catchError(
        (_) => PowerDecision.none(
          at: DateTime.now(),
          reason: 'Питание недоступно при старте',
        ),
      );
      _powerTimer = Timer.periodic(const Duration(minutes: 1), (_) {
        unawaited(
          power.tick().catchError(
            (_) => PowerDecision.none(
              at: DateTime.now(),
              reason: 'Ошибка тика питания',
            ),
          ),
        );
      });
    }
    try {
      await proModules.startEnabled();
    } catch (_) {
      // Ошибки отдельных модулей сохраняются в proModules.moduleErrors.
    }
  }

  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _powerTimer?.cancel();
    _powerTimer = null;
    await omnicoreStartup.dispose();
    await proModules.stopAll();
    await telegram.dispose();
    voiceAgent.dispose();
    await androidCollector.close();
    await tieredStorage.close();
  }
}

class _DbGalleryMediaSource implements GalleryMediaSource {
  _DbGalleryMediaSource(this._db);

  final AppDatabase _db;

  @override
  Future<List<GalleryMediaItem>> listItems() async {
    final rows = await (_db.select(
      _db.mediaAssets,
    )..where((table) => table.isTrashed.equals(false))).get();
    final items = <GalleryMediaItem>[];
    for (final row in rows) {
      final metadata = _decodeMetadata(row.metadataJson);
      final mime = row.mimeType.toLowerCase();
      final isVideo = mime.startsWith('video/');
      final kind = isVideo
          ? GalleryMediaKind.video
          : (_isScreenshot(row.relativePath, metadata)
                ? GalleryMediaKind.screenshot
                : GalleryMediaKind.photo);
      items.add(
        GalleryMediaItem(
          id: row.id,
          path: row.relativePath,
          sizeBytes: row.sizeBytes,
          createdAt: DateTime.fromMillisecondsSinceEpoch(
            row.createdAtMs,
            isUtc: true,
          ),
          kind: kind,
          contentHash: row.blake3,
          perceptualHash: '${metadata['perceptualHash'] ?? ''}',
          blurScore: _asDouble(metadata['blurScore']),
          brightness: _asDouble(metadata['brightness']),
          isProtected: row.isPinned,
          appLabel: 'LAN Sync',
        ),
      );
    }
    return items;
  }

  static Map<String, dynamic> _decodeMetadata(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return Map<String, dynamic>.from(decoded);
      }
    } catch (_) {
      // Повреждённые метаданные не ломают список.
    }
    return const <String, dynamic>{};
  }

  static bool _isScreenshot(String relativePath, Map<String, dynamic> meta) {
    if (meta['screenshot'] == true) {
      return true;
    }
    final lower = relativePath.toLowerCase();
    return lower.contains('screenshot') || lower.contains('скриншот');
  }

  static double? _asDouble(Object? value) {
    if (value is num) {
      return value.toDouble();
    }
    if (value is String) {
      return double.tryParse(value);
    }
    return null;
  }
}

class _DbMediaDeleter implements MediaDeleter {
  _DbMediaDeleter(this._db, this._clock);

  final AppDatabase _db;
  final DateTime Function() _clock;

  @override
  Future<bool> delete(GalleryMediaItem item) async {
    final updated =
        await (_db.update(
          _db.mediaAssets,
        )..where((table) => table.id.equals(item.id))).write(
          MediaAssetsCompanion(
            isTrashed: const Value(true),
            updatedAtMs: Value(_clock().toUtc().millisecondsSinceEpoch),
          ),
        );
    return updated > 0;
  }
}
