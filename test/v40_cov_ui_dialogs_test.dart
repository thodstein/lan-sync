import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

// ignore: depend_on_referenced_packages
import 'package:cross_file/cross_file.dart';
import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart'
    show MethodChannel, MissingPluginException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/backup/incremental_backup_service.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/models/file_models.dart';
import 'package:lan_sync/network/diagnostics/network_diagnostics_service.dart';
import 'package:lan_sync/network/relay/cloud_mode_service.dart';
import 'package:lan_sync/network/relay/relay_tunnel_service.dart';
import 'package:lan_sync/sync/background/battery_diagnostics_service.dart';
import 'package:lan_sync/sync/chat/group_key_service.dart';
import 'package:lan_sync/sync/chat/lan_chat_service.dart';
import 'package:lan_sync/sync/device/device_registry_service.dart';
import 'package:lan_sync/sync/device/transfer_router_service.dart';
import 'package:lan_sync/sync/media/media_gallery_service.dart';
import 'package:lan_sync/sync/media/media_preview_cache.dart';
import 'package:lan_sync/ui/chat/chat_threads_dialog.dart';
import 'package:lan_sync/ui/dashboard/cloud_mode_dialog.dart';
import 'package:lan_sync/ui/dashboard/duplicates_dialog.dart';
import 'package:lan_sync/ui/dashboard/send_to_device_dialog.dart';
import 'package:lan_sync/ui/media/media_gallery_dialog.dart';
import 'package:lan_sync/ui/l10n_ui.dart' hide DiagnosticLevel;
import 'package:lan_sync/ui/providers.dart';
import 'package:lan_sync/ui/settings/backup_chain_dialog.dart';
import 'package:lan_sync/ui/settings/battery_diagnostics_dialog.dart';
import 'package:lan_sync/ui/settings/devices_security_screen.dart';
import 'package:lan_sync/ui/theme.dart';
import 'package:lan_sync/ui/vault_ui/passwords_contacts_screen.dart';
import 'package:path/path.dart' as p;

import 'helpers/test_services.dart';

// ---------------------------------------------------------------------------
// Общие помощники
// ---------------------------------------------------------------------------

Future<void> _settle(WidgetTester tester, {int rounds = 4}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  int maxRounds = 80,
}) async {
  for (var i = 0; i < maxRounds && !condition(); i++) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 40)),
    );
    await tester.pump(const Duration(milliseconds: 80));
  }
}

Widget _app(Widget home) {
  return MaterialApp(
    theme: buildLanSyncTheme(Brightness.light),
    locale: const Locale('ru'),
    supportedLocales: const <Locale>[Locale('ru'), Locale('en')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    home: home,
  );
}

Widget _scopeApp(TestServices test, Widget home, {AppServices? services}) {
  return ProviderScope(
    overrides: [
      appServicesProvider.overrideWithValue(services ?? test.services),
    ],
    child: _app(home),
  );
}

AppServices _cloneServices(
  AppServices base, {
  NetworkDiagnosticsService? diagnostics,
  CloudModeService? cloudMode,
  DeviceRegistryService? deviceRegistry,
  TransferRouterService? transferRouter,
  IncrementalBackupService? incrementalBackup,
}) {
  return AppServices(
    db: base.db,
    crypto: base.crypto,
    secretStore: base.secretStore,
    discovery: base.discovery,
    pairing: base.pairing,
    server: base.server,
    client: base.client,
    scanner: base.scanner,
    engine: base.engine,
    auth: base.auth,
    vault: base.vault,
    contacts: base.contacts,
    clipboard: base.clipboard,
    chat: base.chat,
    notificationMirror: base.notificationMirror,
    wifiDirect: base.wifiDirect,
    cleaner: base.cleaner,
    duplicateFinder: base.duplicateFinder,
    diagnostics: diagnostics ?? base.diagnostics,
    healthCheck: base.healthCheck,
    update: base.update,
    shareListener: base.shareListener,
    backgroundService: base.backgroundService,
    trayService: base.trayService,
    autoSync: base.autoSync,
    webAccess: base.webAccess,
    deviceControl: base.deviceControl,
    rules: base.rules,
    ruleAutomation: base.ruleAutomation,
    photoBackup: base.photoBackup,
    quickShare: base.quickShare,
    voiceCall: base.voiceCall,
    relay: base.relay,
    vaultBridge: base.vaultBridge,
    securityAudit: base.securityAudit,
    backup: base.backup,
    backupScheduler: base.backupScheduler,
    selfHealing: base.selfHealing,
    crashReporting: base.crashReporting,
    dbEncryption: base.dbEncryption,
    deviceName: base.deviceName,
    deviceId: base.deviceId,
    isAndroid: base.isAndroid,
    isWindows: base.isWindows,
    onShutdown: base.onShutdown,
    deviceRegistry: deviceRegistry ?? base.deviceRegistry,
    cloudMode: cloudMode ?? base.cloudMode,
    transferRouter: transferRouter ?? base.transferRouter,
    incrementalBackup: incrementalBackup ?? base.incrementalBackup,
    mediaGallery: base.mediaGallery,
    videoCall: base.videoCall,
    backgroundResume: base.backgroundResume,
  );
}

// ---------------------------------------------------------------------------
// Медиа-галерея: стабы
// ---------------------------------------------------------------------------

class _FakeMediaCache extends MediaPreviewCache {
  _FakeMediaCache() : super(directory: Directory('fake_media_cache'));

  bool failClear = false;
  int clearCalls = 0;

  @override
  Future<MediaPreviewCacheClearResult> clear() async {
    clearCalls++;
    if (failClear) {
      throw StateError('cache boom');
    }
    return const MediaPreviewCacheClearResult(
      removedEntries: 2,
      freedBytes: 128,
    );
  }
}

class _StubGalleryService implements MediaGalleryService {
  _StubGalleryService(this.handler);

  final List<MediaGalleryFilter> requests = <MediaGalleryFilter>[];
  final _FakeMediaCache fakeCache = _FakeMediaCache();
  Future<MediaGalleryPage> Function(MediaGalleryFilter filter) handler;

  @override
  MediaPreviewCache get cache => fakeCache;

  @override
  int get maxScanItems => 100;

  @override
  int get maxFileSizeBytes => 4 * 1024 * 1024 * 1024;

  @override
  int get maxProbeBytes => 128 * 1024;

  @override
  int get maxLimit => 200;

  @override
  int get maxWaveformPoints => 64;

  @override
  Future<MediaGalleryPage> loadItems([
    MediaGalleryFilter filter = const MediaGalleryFilter(),
  ]) {
    requests.add(filter);
    return handler(filter);
  }
}

MediaGalleryPage _galleryPage(
  List<MediaItem> items, {
  int? total,
  bool hasMore = false,
  int? nextOffset,
  int offset = 0,
}) {
  return MediaGalleryPage(
    items: items,
    total: total ?? items.length,
    offset: offset,
    limit: 60,
    hasMore: hasMore,
    nextOffset: nextOffset,
    scannedAt: DateTime.utc(2026, 6, 1),
  );
}

MediaItem _mediaItem({
  required String id,
  required MediaKind kind,
  required String name,
  int size = 100,
  int? durationMs,
  List<double> waveform = const <double>[],
  MediaItemSource source = MediaItemSource.indexed,
  String chatSenderName = '',
  String? path,
  DateTime? modifiedAt,
}) {
  return MediaItem(
    id: id,
    kind: kind,
    path: path ?? 'C:\\missing\\$name',
    relativePath: name,
    name: name,
    size: size,
    modifiedAt: modifiedAt ?? DateTime.utc(2026, 5, 20, 10, 30),
    mime: kind == MediaKind.image
        ? 'image/png'
        : kind == MediaKind.video
        ? 'video/mp4'
        : 'audio/ogg',
    source: source,
    durationMs: durationMs,
    waveform: waveform,
    chatSenderName: chatSenderName,
  );
}

// ---------------------------------------------------------------------------
// Медиа-галерея: тесты
// ---------------------------------------------------------------------------

void _mediaGalleryTests() {
  testWidgets(
    'MediaGalleryDialog: ошибка/повтор, фильтры, кэш, догрузка и ошибка догрузки',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 1700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final items = <MediaItem>[
        _mediaItem(id: 'img', kind: MediaKind.image, name: 'photo.png'),
        _mediaItem(id: 'vid', kind: MediaKind.video, name: 'clip.mp4'),
        _mediaItem(
          id: 'voice',
          kind: MediaKind.voice,
          name: 'memo.ogg',
          durationMs: 3200,
          waveform: const <double>[0.2, 0.8],
        ),
      ];
      final extra = _mediaItem(
        id: 'extra',
        kind: MediaKind.image,
        name: 'extra.png',
      );
      var attempts = 0;
      var loadMoreFails = false;
      late _StubGalleryService stub;
      stub = _StubGalleryService((filter) async {
        attempts++;
        if (attempts == 1) {
          throw StateError('load boom');
        }
        if (filter.offset > 0) {
          if (loadMoreFails) {
            throw StateError('loadmore boom');
          }
          // Возвращаем дубликат (img) и новую запись.
          return _galleryPage(
            <MediaItem>[items.first, extra],
            total: 4,
            offset: filter.offset,
          );
        }
        return _galleryPage(items, total: 4, hasMore: true);
      });

      await tester.pumpWidget(
        _app(Scaffold(body: MediaGalleryDialog(service: stub))),
      );
      await _settle(tester);
      expect(
        find.textContaining('Не удалось загрузить вложения:'),
        findsOneWidget,
      );

      // Повтор после ошибки.
      await tester.tap(find.byKey(const Key('media-gallery-retry')));
      await _settle(tester);
      expect(find.text('photo.png'), findsOneWidget);
      expect(find.text('clip.mp4'), findsOneWidget);
      expect(find.text('memo.ogg'), findsOneWidget);
      expect(find.text('Всего записей: 4'), findsOneWidget);
      expect(find.byKey(const Key('media-gallery-load-more')), findsOneWidget);

      // Догрузка: nextOffset == null → используется _items.length.
      await tester.tap(find.byKey(const Key('media-gallery-load-more')));
      await _settle(tester);
      expect(stub.requests.last.offset, 3);
      expect(find.text('extra.png'), findsOneWidget);
      // Дубликат не задвоился.
      expect(find.text('photo.png'), findsOneWidget);
      expect(find.byKey(const Key('media-gallery-load-more')), findsNothing);

      // Ошибка догрузки: обновляем список (hasMore=true) и падаем на offset>0.
      loadMoreFails = true;
      await tester.tap(find.byKey(const Key('media-gallery-refresh')));
      await _settle(tester);
      expect(find.byKey(const Key('media-gallery-load-more')), findsOneWidget);
      await tester.tap(find.byKey(const Key('media-gallery-load-more')));
      await _settle(tester);
      expect(find.textContaining('loadmore boom'), findsWidgets);
      expect(
        find.textContaining('Не удалось загрузить вложения'),
        findsOneWidget,
      );
      loadMoreFails = false;

      // Фильтр периода.
      await tester.tap(find.byType(DropdownButton<MediaGalleryPeriod>));
      await _settle(tester, rounds: 2);
      await tester.tap(find.text('7 дней').last);
      await _settle(tester);
      expect(stub.requests.last.period, MediaGalleryPeriod.last7Days);
      expect(stub.requests.last.offset, 0);

      // Фильтр источника.
      await tester.tap(find.byType(DropdownButton<MediaGallerySourceFilter>));
      await _settle(tester, rounds: 2);
      await tester.tap(find.text('LAN-чат').last);
      await _settle(tester);
      expect(stub.requests.last.source, MediaGallerySourceFilter.chat);

      // Очистка кэша: успех и ошибка.
      stub.fakeCache.failClear = false;
      final beforeClear = stub.fakeCache.clearCalls;
      await tester.tap(find.byKey(const Key('media-gallery-clear-cache')));
      await _settle(tester);
      expect(stub.fakeCache.clearCalls, beforeClear + 1);
      expect(find.text('Очистка выполнена'), findsOneWidget);

      stub.fakeCache.failClear = true;
      await tester.tap(find.byKey(const Key('media-gallery-clear-cache')));
      await _settle(tester);
      expect(stub.fakeCache.clearCalls, beforeClear + 2);
      expect(
        find.textContaining('Ошибка: Bad state: cache boom'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'MediaGalleryDialog: миниатюры, предпросмотр, сохранение без EXIF и аудио',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 1700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const audioChannels = <String>[
        'xyz.luan/audioplayers',
        'xyz.luan/audioplayers.global',
        'xyz.luan/audioplayers.global/events',
      ];
      for (final name in audioChannels) {
        messenger.setMockMethodCallHandler(
          MethodChannel(name),
          (call) async => null,
        );
      }
      addTearDown(() {
        for (final name in audioChannels) {
          messenger.setMockMethodCallHandler(MethodChannel(name), null);
        }
      });

      late Directory tempDir;
      await tester.runAsync(() async {
        tempDir = await Directory.systemTemp.createTemp('lansync_cov_media_');
        await File(p.join(tempDir.path, 'pic.png'))
            .writeAsBytes(<int>[1, 2, 3, 4, 5], flush: true);
        await File(p.join(tempDir.path, 'memo.ogg'))
            .writeAsBytes(<int>[6, 7, 8], flush: true);
        await Directory(p.join(tempDir.path, 'export')).create();
      });
      addTearDown(() async {
        try {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        } catch (_) {}
      });

      final items = <MediaItem>[
        _mediaItem(
          id: 'img',
          kind: MediaKind.image,
          name: 'pic.png',
          size: 100,
          path: p.join(tempDir.path, 'pic.png'),
        ),
        _mediaItem(
          id: 'vid',
          kind: MediaKind.video,
          name: 'clip.mp4',
          size: 2000000,
          path: p.join(tempDir.path, 'clip.mp4'),
        ),
        _mediaItem(
          id: 'voice',
          kind: MediaKind.voice,
          name: 'memo.ogg',
          size: 3000000000,
          durationMs: 65000,
          waveform: const <double>[0.2, 0.8, 0.4],
          path: p.join(tempDir.path, 'memo.ogg'),
        ),
        _mediaItem(
          id: 'voice-missing',
          kind: MediaKind.voice,
          name: 'gone.ogg',
          path: p.join(tempDir.path, 'gone.ogg'),
        ),
        _mediaItem(
          id: 'chatimg',
          kind: MediaKind.image,
          name: 'chat.png',
          size: 2048,
          source: MediaItemSource.chat,
          path: p.join(tempDir.path, 'chat-missing.png'),
        ),
      ];
      final stub = _StubGalleryService(
        (filter) async => _galleryPage(items, total: items.length),
      );
      await tester.pumpWidget(
        _app(
          Scaffold(
            body: MediaGalleryDialog(
              service: stub,
              exportDirectoryProvider: () async =>
                  Directory(p.join(tempDir.path, 'export')),
            ),
          ),
        ),
      );
      await _settle(tester);
      expect(find.textContaining('100 Б'), findsWidgets);
      expect(find.textContaining('1.9 МБ'), findsWidgets);
      // 3_000_000_000 / 1024^3 ≈ 2.79 ГБ.
      expect(find.textContaining('2.79 ГБ'), findsWidgets);
      expect(find.text('01:05'), findsOneWidget);
      expect(find.text('00:00'), findsOneWidget);
      expect(find.textContaining('2.0 КБ'), findsWidgets);
      expect(find.textContaining('Фото ·'), findsWidgets);

      // Предпросмотр изображения и сохранение без EXIF (дважды → счётчик).
      await tester.tap(find.byKey(const ValueKey<String>('media-tile-img')));
      await _settle(tester);
      expect(find.text('Предпросмотр'), findsOneWidget);
      expect(find.text('pic.png · 100 Б'), findsOneWidget);
      await tester.tap(find.byKey(const Key('media-preview-save')));
      final firstExport = File(p.join(tempDir.path, 'export', 'pic_clean.png'));
      await _pumpUntil(tester, () => firstExport.existsSync());
      await _settle(tester, rounds: 3);
      expect(firstExport.existsSync(), isTrue);
      expect(find.textContaining('Файл сохранён'), findsOneWidget);
      await tester.tap(find.byKey(const Key('media-preview-save')));
      final secondExport = File(
        p.join(tempDir.path, 'export', 'pic_clean_1.png'),
      );
      await _pumpUntil(tester, () => secondExport.existsSync());
      await _settle(tester, rounds: 3);
      expect(secondExport.existsSync(), isTrue);
      await tester.tap(find.byKey(const Key('media-preview-close')));
      await _settle(tester);
      expect(find.text('Предпросмотр'), findsNothing);

      // Ошибка сохранения: исходного файла нет.
      await tester.tap(
        find.byKey(const ValueKey<String>('media-tile-chatimg')),
      );
      await _settle(tester);
      await tester.tap(find.byKey(const Key('media-preview-save')));
      await _pumpUntil(
        tester,
        () => find
            .textContaining('Не удалось сохранить вложение')
            .evaluate()
            .isNotEmpty,
      );
      expect(
        find.textContaining('Не удалось сохранить вложение'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('media-preview-close')));
      await _settle(tester);

      // Видео: плагин video_player в тесте недоступен — предпросмотр
      // переходит в состояние ошибки (не зависает в «Загрузка…»),
      // закрытие корректно освобождает диалог.
      await tester.tap(find.byKey(const ValueKey<String>('media-tile-vid')));
      await _settle(tester);
      expect(find.text('Предпросмотр'), findsOneWidget);
      expect(
        find.byKey(const Key('media-preview-video-error')),
        findsOneWidget,
      );
      expect(find.text('Загрузка…'), findsNothing);
      await tester.tap(find.byKey(const Key('media-preview-close')));
      await _settle(tester);
      expect(find.text('Предпросмотр'), findsNothing);

      // Голосовое: файл есть → попытка воспроизведения (ошибка плагина).
      await tester.tap(find.byKey(const ValueKey<String>('media-tile-voice')));
      await _settle(tester);
      expect(find.text('01:05'), findsWidgets);
      await tester.tap(find.byKey(const Key('media-preview-audio-toggle')));
      await _pumpUntil(
        tester,
        () =>
            find
                .textContaining('Не удалось воспроизвести аудио')
                .evaluate()
                .isNotEmpty ||
            find.text('Пауза').evaluate().isNotEmpty,
      );
      // В тестовой среде у audioplayers нет платформенного event-канала.
      final audioException = tester.takeException();
      expect(audioException, anyOf(isNull, isA<MissingPluginException>()));
      await tester.tap(find.byKey(const Key('media-preview-close')));
      await _settle(tester);

      // Голосовое без файла: подсказка и пустая волна.
      await tester.tap(
        find.byKey(const ValueKey<String>('media-tile-voice-missing')),
      );
      await _settle(tester);
      expect(find.text('00:00'), findsWidgets);
      await tester.tap(find.byKey(const Key('media-preview-audio-toggle')));
      await _pumpUntil(
        tester,
        () => find
            .text('Аудиофайл ещё не получен или отсутствует.')
            .evaluate()
            .isNotEmpty,
      );
      expect(
        find.text('Аудиофайл ещё не получен или отсутствует.'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('media-preview-close')));
      await _settle(tester);
      final tailException = tester.takeException();
      expect(tailException, anyOf(isNull, isA<MissingPluginException>()));
    },
  );
}

// ---------------------------------------------------------------------------
// Дубликаты
// ---------------------------------------------------------------------------

void _duplicatesTests() {
  testWidgets('DuplicatesDialog: пустой отчёт и группы дубликатов', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);

    final report = DuplicateReport(
      generatedAt: DateTime.utc(2026, 6, 1),
      groups: const <DuplicateGroup>[
        DuplicateGroup(
          sha256: '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
          size: 2048,
          entries: <DuplicateFileRef>[
            DuplicateFileRef(
              relativePath: 'Photos/a.png',
              absolutePath: 'C:\\Photos\\a.png',
              category: 'photos',
            ),
            DuplicateFileRef(
              relativePath: 'Documents/a.png',
              absolutePath: 'C:\\Documents\\a.png',
              category: 'documents',
            ),
          ],
        ),
        DuplicateGroup(
          sha256: 'short-sha',
          size: 10,
          entries: <DuplicateFileRef>[
            DuplicateFileRef(
              relativePath: 'x.bin',
              absolutePath: 'C:\\x.bin',
              category: 'unknown-cat',
            ),
            DuplicateFileRef(
              relativePath: 'y.bin',
              absolutePath: 'C:\\y.bin',
              category: 'documents',
            ),
          ],
        ),
      ],
    );

    await tester.pumpWidget(
      _app(
        Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  ElevatedButton(
                    onPressed: () {
                      showDialog<void>(
                        context: context,
                        builder: (_) => DuplicatesDialog(
                          report: DuplicateReport(
                            generatedAt: DateTime.utc(2026),
                            groups: const <DuplicateGroup>[],
                          ),
                        ),
                      );
                    },
                    child: const Text('empty'),
                  ),
                  ElevatedButton(
                    onPressed: () {
                      showDialog<void>(
                        context: context,
                        builder: (_) => DuplicatesDialog(report: report),
                      );
                    },
                    child: const Text('filled'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('empty'));
    await _settle(tester);
    expect(find.text('Дубликатов нет'), findsOneWidget);
    expect(find.textContaining('Дубликатов не найдено'), findsOneWidget);
    await tester.tap(find.text('Закрыть'));
    await _settle(tester);
    expect(find.text('Дубликатов нет'), findsNothing);

    await tester.tap(find.text('filled'));
    await _settle(tester);
    expect(find.textContaining('Групп дубликатов: 2'), findsOneWidget);
    expect(find.textContaining('2 копии'), findsWidgets);
    expect(
      find.textContaining('SHA-256: 0123456789abcdef01234567…'),
      findsOneWidget,
    );
    expect(find.textContaining('SHA-256: short-sha'), findsOneWidget);
    expect(find.textContaining('Photos/a.png  ·  Фото'), findsOneWidget);
    expect(find.textContaining('x.bin  ·  Произвольные папки'), findsOneWidget);
    await tester.tap(find.text('Закрыть'));
    await _settle(tester);
    expect(find.textContaining('Групп дубликатов'), findsNothing);
  });
}

// ---------------------------------------------------------------------------
// Диагностика сети (devices_security_widgets)
// ---------------------------------------------------------------------------

class _StubDiagnosticsService extends NetworkDiagnosticsService {
  _StubDiagnosticsService({
    required super.db,
    required super.discovery,
    required super.server,
    required this.reports,
  });

  final List<NetworkDiagnosticReport> reports;
  int calls = 0;

  @override
  Future<NetworkDiagnosticReport> runDiagnostics() async {
    final report = reports[calls % reports.length];
    calls++;
    return report;
  }
}

void _diagnosticsReportTests() {
  testWidgets('DiagnosticsReportView: ошибки/предупреждения и полностью ok', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 1900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final test = await createTestServices(tester, isWindows: true);
    try {
      final reports = <NetworkDiagnosticReport>[
        NetworkDiagnosticReport(
          generatedAt: DateTime.utc(2026, 6, 1, 12, 30),
          summary: 'Обнаружены ошибки (1) — следуйте подсказкам.',
          items: const <DiagnosticItem>[
            DiagnosticItem(
              title: 'Wi-Fi подключение',
              level: DiagnosticLevel.error,
              details: 'Нет подключения к Wi-Fi',
              hint: 'Подключитесь к локальной сети.',
            ),
            DiagnosticItem(
              title: 'MulticastLock',
              level: DiagnosticLevel.warning,
              details: 'Не захвачен',
              hint: 'Перезапустите приложение.',
            ),
            DiagnosticItem(
              title: 'TCP-порт',
              level: DiagnosticLevel.ok,
              details: 'Порт свободен',
            ),
          ],
        ),
        NetworkDiagnosticReport(
          generatedAt: DateTime.utc(2026),
          summary: 'Сеть готова к защищённой синхронизации.',
          items: const <DiagnosticItem>[
            DiagnosticItem(
              title: 'Wi-Fi подключение',
              level: DiagnosticLevel.ok,
              details: 'IP: 127.0.0.1',
            ),
          ],
        ),
      ];
      final stub = _StubDiagnosticsService(
        db: test.services.db,
        discovery: test.services.discovery,
        server: test.services.server,
        reports: reports,
      );
      final services = _cloneServices(test.services, diagnostics: stub);
      await tester.pumpWidget(
        _scopeApp(
          test,
          const Scaffold(body: SafeArea(child: DevicesSecurityScreen())),
          services: services,
        ),
      );
      await _settle(tester);
      final list = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(
        find.text('Диагностика сети'),
        300,
        scrollable: list,
        maxScrolls: 80,
      );
      await _settle(tester, rounds: 2);
      await tester.tap(find.text('Диагностика сети'));
      await _pumpUntil(
        tester,
        () => find
            .textContaining('Чек-лист диагностики сети')
            .evaluate()
            .isNotEmpty,
      );
      expect(find.textContaining('Чек-лист диагностики сети'), findsOneWidget);
      expect(find.text('Wi-Fi подключение'), findsWidgets);
      expect(
        find.textContaining('Подключитесь к локальной сети'),
        findsOneWidget,
      );
      expect(find.textContaining('Перезапустите приложение'), findsOneWidget);
      expect(find.textContaining('Обнаружены ошибки'), findsWidgets);

      // Повторный запуск: все пункты ok, без ошибок и без подсказок.
      await tester.tap(find.text('Диагностика сети'));
      await _pumpUntil(
        tester,
        () => find
            .textContaining('Сеть готова к защищённой синхронизации')
            .evaluate()
            .isNotEmpty,
      );
      expect(
        find.textContaining('Сеть готова к защищённой синхронизации'),
        findsOneWidget,
      );
      expect(find.text('TCP-порт'), findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      await disposeTestServices(tester, test);
    }
  });
}

// ---------------------------------------------------------------------------
// Vault: мастер Recovery Key (vault_pro_dialogs)
// ---------------------------------------------------------------------------

void _vaultRecoveryWizardTests() {
  testWidgets(
    'RecoveryKeyWizard: ввод, неверная/верная фраза, подтверждение и «Готово»',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 1900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final test = await createTestServices(tester, seedVault: true);
      late String phrase;
      try {
        await tester.runAsync(() async {
          phrase = (await test.services.vault.regenerateRecoveryKey()).phrase;
          await test.services.auth.setPin('1234');
        });
        await tester.pumpWidget(
          _scopeApp(
            test,
            const Scaffold(body: SafeArea(child: PasswordsContactsScreen())),
          ),
        );
        await _pumpUntil(
          tester,
          () => find.text('Проверить Recovery Key').evaluate().isNotEmpty,
        );
        await _settle(tester);

        Future<void> openWizard() async {
          await tester.ensureVisible(find.text('Проверить Recovery Key'));
          await tester.pump(const Duration(milliseconds: 50));
          await tester.tap(find.text('Проверить Recovery Key'));
          await _pumpUntil(
            tester,
            () => find.text('Подтвердите личность').evaluate().isNotEmpty,
          );
          expect(find.text('Подтвердите личность'), findsOneWidget);
          final pinField = find.descendant(
            of: find.byType(AlertDialog),
            matching: find.byType(TextField),
          );
          await tester.enterText(pinField, '1234');
          await tester.tap(find.text('Подтвердить PIN'));
          await _pumpUntil(
            tester,
            () => find.text('Шаг 1 из 3 · Введение').evaluate().isNotEmpty,
          );
        }

        await openWizard();
        expect(find.text('Шаг 1 из 3 · Введение'), findsOneWidget);
        await tester.tap(find.text('Начать'));
        await _settle(tester);
        expect(find.text('Шаг 2 из 3 · Ввод фразы'), findsOneWidget);
        final phraseField = find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        );
        await tester.enterText(phraseField, 'one two three');
        await _settle(tester, rounds: 2);
        expect(find.text('Слов: 3 из 25'), findsOneWidget);
        // Назад к шагу 1 и снова вперёд.
        await tester.tap(find.text('Назад'));
        await _settle(tester, rounds: 2);
        expect(find.text('Шаг 1 из 3 · Введение'), findsOneWidget);
        await tester.tap(find.text('Начать'));
        await _settle(tester, rounds: 2);

        // Неверная фраза → шаг 3 с ошибкой, затем «Повторить».
        await tester.enterText(phraseField, 'not a valid recovery phrase');
        await tester.tap(find.text('Проверить'));
        await _pumpUntil(
          tester,
          () => find.text('Фраза не прошла проверку').evaluate().isNotEmpty,
          maxRounds: 120,
        );
        expect(find.text('Фраза не прошла проверку'), findsOneWidget);
        expect(find.text('Шаг 3 из 3 · Результат'), findsOneWidget);
        await tester.tap(find.text('Повторить'));
        await _settle(tester, rounds: 2);
        expect(find.text('Шаг 2 из 3 · Ввод фразы'), findsOneWidget);

        // Верная фраза → подтверждение сохранения.
        await tester.enterText(phraseField, phrase);
        await tester.tap(find.text('Проверить'));
        await _pumpUntil(
          tester,
          () => find.text('Recovery Key подтверждён').evaluate().isNotEmpty,
          maxRounds: 120,
        );
        expect(find.text('Recovery Key подтверждён'), findsOneWidget);
        expect(find.text('Подтвердить сохранение'), findsOneWidget);
        await tester.tap(find.text('Подтвердить сохранение'));
        await _pumpUntil(
          tester,
          () => find.text('Шаг 3 из 3 · Результат').evaluate().isEmpty,
        );
        final confirmed = await tester.runAsync(
          () => test.services.vault.isRecoveryKeyConfirmed(),
        );
        expect(confirmed, isTrue);
        await _settle(tester);

        // Повторное открытие: ключ уже подтверждён → кнопка «Готово».
        await openWizard();
        await tester.tap(find.text('Начать'));
        await _settle(tester, rounds: 2);
        await tester.enterText(phraseField, phrase);
        await tester.tap(find.text('Проверить'));
        await _pumpUntil(
          tester,
          () => find.text('Готово').evaluate().isNotEmpty,
          maxRounds: 120,
        );
        expect(find.text('Готово'), findsOneWidget);
        await tester.tap(find.text('Готово'));
        await _pumpUntil(
          tester,
          () => find.text('Шаг 3 из 3 · Результат').evaluate().isEmpty,
        );
        expect(tester.takeException(), isNull);
      } finally {
        await disposeTestServices(tester, test);
      }
    },
  );
}

// ---------------------------------------------------------------------------
// Чат: ветки, история, групповые ключи
// ---------------------------------------------------------------------------

class _StubChat extends LanChatService {
  _StubChat(this.testDb) : super(db: testDb, localName: 'Test-PC');

  final AppDatabase testDb;
  Future<ChatMessagePage> Function(String rootId, ChatMessageCursor? before)?
  onLoadThread;
  Future<List<ChatMessageHistoryRow>> Function(String messageId)? onLoadHistory;
  Object? revertError;
  int threadCalls = 0;

  @override
  Future<ChatMessagePage> loadThreadMessages(
    String rootId, {
    int limit = 50,
    ChatMessageCursor? before,
  }) async {
    threadCalls++;
    return onLoadThread!(rootId, before);
  }

  @override
  Future<List<ChatMessageHistoryRow>> loadMessageHistory(String messageId) {
    return onLoadHistory!(messageId);
  }

  @override
  Future<ChatMessageRow> revertMessageEdit(
    String messageId, {
    int? historyId,
  }) async {
    if (revertError != null) {
      throw revertError!;
    }
    final row = await testDb.getChatMessage(messageId);
    return row!;
  }
}

Future<void> _seedChatRows(AppDatabase db) async {
  final now = DateTime.utc(2026, 12, 29, 10);
  await db.upsertChatMessage(
    ChatMessagesCompanion.insert(
      id: 't-root',
      body: 'Корень',
      sentAt: now,
      outgoing: const Value(true),
      senderName: const Value('Test-PC'),
    ),
  );
  await db.upsertChatMessage(
    ChatMessagesCompanion.insert(
      id: 't-reply1',
      body: 'Ответ в ветке',
      sentAt: now.add(const Duration(seconds: 5)),
      senderName: const Value('Pixel'),
      threadRootId: const Value('t-root'),
    ),
  );
  await db.upsertChatMessage(
    ChatMessagesCompanion.insert(
      id: 't-reply2',
      body: '',
      kind: const Value('file'),
      attachmentName: const Value('doc.pdf'),
      sentAt: now.add(const Duration(seconds: 6)),
      threadRootId: const Value('t-root'),
    ),
  );
  await db.upsertChatMessage(
    ChatMessagesCompanion.insert(
      id: 't-reply3',
      body: '',
      kind: const Value('location'),
      sentAt: now.add(const Duration(seconds: 7)),
      threadRootId: const Value('t-root'),
    ),
  );
  await db.upsertChatMessage(
    ChatMessagesCompanion.insert(
      id: 't-reply-deleted',
      body: 'Удалённый ответ',
      sentAt: now.add(const Duration(seconds: 8)),
      deletedAt: Value(now.add(const Duration(seconds: 9))),
      threadRootId: const Value('t-root'),
    ),
  );
  await db.upsertChatMessage(
    ChatMessagesCompanion.insert(
      id: 't-older',
      body: 'Старый ответ',
      sentAt: now.subtract(const Duration(minutes: 5)),
      senderName: const Value('Pixel'),
      threadRootId: const Value('t-root'),
    ),
  );
  await db.upsertChatMessage(
    ChatMessagesCompanion.insert(
      id: 't-edit',
      body: 'Новый текст',
      sentAt: now.add(const Duration(minutes: 1)),
      outgoing: const Value(true),
      senderName: const Value('Test-PC'),
    ),
  );
  await db.addChatMessageHistory(
    ChatMessageHistoriesCompanion.insert(
      messageId: 't-edit',
      action: 'edit',
      previousBody: const Value('Старый текст'),
      newBody: const Value('Новый текст'),
      timestamp: now.add(const Duration(minutes: 2)),
      actorName: const Value(''),
    ),
  );
  await db.addChatMessageHistory(
    ChatMessageHistoriesCompanion.insert(
      messageId: 't-edit',
      action: 'revert',
      previousBody: const Value('Обратный текст'),
      timestamp: now.add(const Duration(minutes: 3)),
      actorName: const Value('LAN-Actor'),
    ),
  );
  await db.addChatMessageHistory(
    ChatMessageHistoriesCompanion.insert(
      messageId: 't-edit',
      action: 'delete',
      previousBody: const Value('Удалённый текст'),
      newBody: const Value(''),
      timestamp: now.add(const Duration(minutes: 4)),
    ),
  );
}

void _chatDialogTests() {
  testWidgets(
    'ChatThreadDialog: пагинация, поля сообщений и открытие истории',
    (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.625;
      addTearDown(tester.view.reset);
      final test = await createTestServices(tester);
      try {
        await tester.runAsync(() async {
          await _seedChatRows(test.services.db);
        });
        final stub = _StubChat(test.services.db);
        final rows = <ChatMessageRow>[];
        await tester.runAsync(() async {
          for (final id in <String>[
            't-reply1',
            't-reply2',
            't-reply3',
            't-reply-deleted',
            't-older',
          ]) {
            rows.add((await stub.testDb.getChatMessage(id))!);
          }
        });
        final firstPage = rows.take(4).toList(growable: false);
        final older = rows.last;
        stub.onLoadThread = (rootId, before) async {
          if (before == null) {
            return ChatMessagePage(
              messages: firstPage,
              hasMore: true,
              totalCount: 5,
              nextCursor: ChatMessageCursor(
                sentAt: firstPage.first.sentAt,
                id: firstPage.first.id,
              ),
            );
          }
          return ChatMessagePage(
            messages: <ChatMessageRow>[older],
            hasMore: false,
            totalCount: 5,
          );
        };
        stub.onLoadHistory = (_) async => const <ChatMessageHistoryRow>[];

        await tester.pumpWidget(
          _app(
            Scaffold(
              body: ChatThreadDialog(
                chat: stub,
                rootId: 't-root',
                rootPreview: 'Корень сообщения',
              ),
            ),
          ),
        );
        await _settle(tester);
        expect(find.text('Корень сообщения'), findsOneWidget);
        expect(find.text('Ответ в ветке'), findsOneWidget);
        expect(find.text('doc.pdf'), findsOneWidget);
        expect(find.text('#location'), findsOneWidget);
        expect(find.text('Сообщение удалено'), findsOneWidget);
        expect(find.text('LAN'), findsWidgets);
        expect(find.text('Pixel'), findsOneWidget);

        // Догрузка старых ответов.
        await tester.tap(find.text('Загрузка…'));
        await _settle(tester);
        expect(find.text('Старый ответ'), findsOneWidget);
        expect(find.text('Загрузка…'), findsNothing);

        // Открытие истории по нажатию на сообщение.
        await tester.tap(find.text('Ответ в ветке'));
        await _settle(tester);
        expect(find.text('Нет записей'), findsOneWidget);
        await tester.tap(find.text('Закрыть').last);
        await _settle(tester);
        expect(find.byType(ChatThreadDialog), findsOneWidget);
        await tester.tap(find.text('Закрыть').last);
        await _settle(tester);
        expect(find.byType(ChatThreadDialog), findsNothing);
      } finally {
        await disposeTestServices(tester, test);
      }
    },
  );

  testWidgets('ChatThreadDialog: ошибки загрузки и догрузки с повтором', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    final test = await createTestServices(tester);
    try {
      await tester.runAsync(() async {
        await _seedChatRows(test.services.db);
      });
      final stub = _StubChat(test.services.db);
      var failFirst = true;
      stub.onLoadThread = (rootId, before) async {
        if (failFirst) {
          failFirst = false;
          throw StateError('thread boom');
        }
        if (before != null) {
          throw StateError('more boom');
        }
        final row = (await stub.testDb.getChatMessage('t-reply1'))!;
        return ChatMessagePage(
          messages: <ChatMessageRow>[row],
          hasMore: true,
          totalCount: 2,
          nextCursor: ChatMessageCursor(sentAt: row.sentAt, id: row.id),
        );
      };
      stub.onLoadHistory = (_) async => const <ChatMessageHistoryRow>[];

      await tester.pumpWidget(
        _app(
          Scaffold(
            body: ChatThreadDialog(chat: stub, rootId: 't-root'),
          ),
        ),
      );
      await _settle(tester);
      expect(find.text('Ошибка'), findsOneWidget);
      expect(find.textContaining('thread boom'), findsOneWidget);
      await tester.tap(find.text('Повторить'));
      await _settle(tester);
      expect(find.text('Ответ в ветке'), findsOneWidget);

      // Ошибка догрузки → экран ошибки.
      await tester.tap(find.text('Загрузка…'));
      await _settle(tester);
      expect(find.textContaining('more boom'), findsOneWidget);
      expect(find.text('Повторить'), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      await disposeTestServices(tester, test);
    }
  });

  testWidgets(
    'ChatMessageHistoryDialog: ошибка загрузки/восстановления, действия и иконки',
    (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.625;
      addTearDown(tester.view.reset);
      final test = await createTestServices(tester);
      try {
        await tester.runAsync(() async {
          await _seedChatRows(test.services.db);
        });
        final stub = _StubChat(test.services.db);
        var failFirst = true;
        stub.onLoadHistory = (messageId) async {
          if (failFirst) {
            failFirst = false;
            throw StateError('hist boom');
          }
          return stub.testDb.getChatMessageHistory(messageId);
        };
        stub.revertError = StateError('restore boom');

        await tester.pumpWidget(
          _app(
            Scaffold(
              body: ChatMessageHistoryDialog(
                chat: stub,
                messageId: 't-edit',
                messagePreview: 'Новый текст',
              ),
            ),
          ),
        );
        await _settle(tester);
        expect(find.text('Ошибка'), findsOneWidget);
        expect(find.textContaining('hist boom'), findsOneWidget);
        await tester.tap(find.text('Повторить'));
        await _settle(tester);
        expect(find.text('edit · LAN'), findsOneWidget);
        expect(find.textContaining('− Старый текст'), findsOneWidget);
        expect(find.textContaining('+ Новый текст'), findsOneWidget);
        expect(find.byIcon(Icons.edit_outlined), findsOneWidget);

        Future<void> scrollHistory(String text) async {
          await tester.scrollUntilVisible(
            find.text(text),
            90,
            scrollable: find.byType(Scrollable).last,
          );
          await _settle(tester, rounds: 1);
        }

        await scrollHistory('revert · LAN-Actor');
        expect(find.text('revert · LAN-Actor'), findsOneWidget);
        expect(find.byIcon(Icons.undo_rounded), findsOneWidget);
        await scrollHistory('delete · LAN');
        expect(find.text('delete · LAN'), findsOneWidget);
        expect(find.byIcon(Icons.delete_outline_rounded), findsOneWidget);

        // Возврат к первой записи и ошибка восстановления при непустом списке.
        await tester.drag(find.byType(ListView), const Offset(0, 400));
        await _settle(tester);
        expect(find.text('edit · LAN'), findsOneWidget);
        await tester.tap(find.text('Восстановить'));
        await _settle(tester);
        expect(find.textContaining('restore boom'), findsOneWidget);
        expect(find.text('edit · LAN'), findsOneWidget);

        // Закрытие.
        await tester.tap(find.text('Закрыть'));
        await _settle(tester);
        expect(find.byType(ChatMessageHistoryDialog), findsNothing);
      } finally {
        await disposeTestServices(tester, test);
      }
    },
  );

  testWidgets(
    'ChatGroupKeysDialog: ошибка загрузки, эпохи, ошибка ротации и onKeyChanged',
    (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.625;
      addTearDown(tester.view.reset);
      final test = await createTestServices(tester);
      try {
        final stub = _StubGroupKeys(test.services.db, test.services.crypto);
        stub.epochs = const <GroupKeyInfo>[
          GroupKeyInfo(
            groupId: 'grp',
            epoch: 1,
            keyId: 'key-one:abc',
            createdAt: null,
            envelopeMemberIds: <String>['dev-a'],
            missingMemberIds: <String>['missing-1'],
          ),
          GroupKeyInfo(
            groupId: 'grp',
            epoch: 2,
            keyId: 'key-two:def',
            createdAt: null,
            envelopeMemberIds: <String>['dev-a', 'dev-b'],
            missingMemberIds: <String>[],
          ),
        ];
        stub.nextInfo = GroupKeyInfo(
          groupId: 'grp',
          epoch: 3,
          keyId: 'key-three:ghi',
          createdAt: DateTime.utc(2026, 6, 1, 12),
          envelopeMemberIds: const <String>['dev-a'],
          missingMemberIds: const <String>[],
        );
        await tester.pumpWidget(
          _app(
            Scaffold(
              body: ChatGroupKeysDialog(
                service: stub,
                groupId: 'grp',
                memberIds: const <String>['dev-a', 'dev-b'],
                memberNames: const <String, String>{'dev-a': 'Pixel'},
                onKeyChanged: () async {
                  throw StateError('envelope fail');
                },
              ),
            ),
          ),
        );
        await _settle(tester);
        expect(find.text('Ошибка'), findsOneWidget);
        expect(find.textContaining('epochs boom'), findsOneWidget);

        // Повтор успешен: отображаются эпохи и отсутствующие ключи.
        await tester.tap(find.text('Повторить'));
        await _settle(tester);
        expect(find.text('Группа'), findsOneWidget);
        expect(find.textContaining('epoch 1'), findsOneWidget);
        expect(find.text('Pixel (dev-a)'), findsOneWidget);
        expect(find.text('missing: missing-1'), findsOneWidget);

        // Ошибка ротации при непустом списке → баннер ошибки в списке.
        stub.failRotate = true;
        await tester.tap(find.text('Создать новый ключ'));
        await _settle(tester);
        expect(find.textContaining('rotate boom'), findsOneWidget);
        expect(find.textContaining('epoch 1'), findsOneWidget);

        // Успешная ротация; исключение в onKeyChanged игнорируется.
        stub.failRotate = false;
        await tester.tap(find.text('Создать новый ключ'));
        await _pumpUntil(
          tester,
          () => find.textContaining('epoch 3').evaluate().isNotEmpty,
        );
        expect(find.textContaining('epoch 3'), findsOneWidget);
        expect(find.textContaining('key-three'), findsOneWidget);

        await tester.tap(find.text('Закрыть'));
        await _settle(tester);
        expect(find.byType(ChatGroupKeysDialog), findsNothing);
      } finally {
        await disposeTestServices(tester, test);
      }
    },
  );
}

class _StubGroupKeys extends GroupKeyService {
  _StubGroupKeys(AppDatabase db, CryptoService crypto)
    : super(db: db, crypto: crypto);

  List<GroupKeyInfo> epochs = const <GroupKeyInfo>[];
  GroupKeyInfo? nextInfo;
  bool failRotate = false;
  int listCalls = 0;

  @override
  Future<List<GroupKeyInfo>> listGroupKeyEpochs(
    String groupId, {
    Iterable<String> memberIds = const <String>[],
  }) async {
    listCalls++;
    if (listCalls == 1) {
      throw StateError('epochs boom');
    }
    return epochs;
  }

  @override
  Future<GroupKeyInfo> ensureGroupKey(
    String groupId,
    Iterable<String> memberIds,
  ) async {
    if (failRotate) {
      throw StateError('rotate boom');
    }
    final info =
        nextInfo ??
        const GroupKeyInfo(
          groupId: 'grp',
          epoch: 1,
          keyId: 'key-one',
          createdAt: null,
          envelopeMemberIds: <String>[],
          missingMemberIds: <String>[],
        );
    epochs = <GroupKeyInfo>[...epochs, info];
    return info;
  }

  @override
  Future<GroupKeyInfo> rotateGroupKey(
    String groupId,
    Iterable<String> memberIds,
  ) async {
    if (failRotate) {
      throw StateError('rotate boom');
    }
    final info =
        nextInfo ??
        const GroupKeyInfo(
          groupId: 'grp',
          epoch: 99,
          keyId: 'key-new',
          createdAt: null,
          envelopeMemberIds: <String>[],
          missingMemberIds: <String>[],
        );
    epochs = <GroupKeyInfo>[...epochs, info];
    return info;
  }
}

// ---------------------------------------------------------------------------
// Облачный режим
// ---------------------------------------------------------------------------

class _FakeCloudTunnel implements CloudTunnel {
  bool running = false;
  RelayTunnelStatus _status = const RelayTunnelStatus(
    running: false,
    url: '',
    activePeers: 0,
  );
  final StreamController<RelayTunnelStatus> _statusController =
      StreamController<RelayTunnelStatus>.broadcast();

  RelayTokenProvider? tokenProvider;
  RelayPeerFilter? allowedPeerFilter;
  RelayTrafficCallback? onTraffic;

  @override
  bool get isRunning => running;

  @override
  RelayTunnelStatus get status => _status;

  @override
  Stream<RelayTunnelStatus> get statusStream => _statusController.stream;

  @override
  Future<void> start(String url) async {
    running = true;
    _status = RelayTunnelStatus(running: true, url: url, activePeers: 0);
    _statusController.add(_status);
  }

  @override
  Future<void> stop() async {
    running = false;
    _status = const RelayTunnelStatus(running: false, url: '', activePeers: 0);
    _statusController.add(_status);
  }

  @override
  Future<void> keepAlive() async {}

  @override
  Future<void> refreshNow() async {}

  @override
  Future<void> disconnectPeer(String peerId) async {}

  void dispose() {
    unawaited(_statusController.close());
  }
}

CloudModeStatus _cloudStatus({
  bool enabled = false,
  CloudModeState state = CloudModeState.disabled,
  bool consentAccepted = false,
  bool mobileDataAllowed = false,
  bool roamingAllowed = false,
  bool wifiOnly = false,
  int monthlyLimitMb = 0,
  bool killSwitch = false,
  int usageBytes = 0,
  CloudRoute route = CloudRoute.none,
  String? reason,
  CloudNetworkType networkType = CloudNetworkType.wifi,
}) {
  return CloudModeStatus(
    enabled: enabled,
    state: state,
    settings: CloudModeSettings(
      enabled: enabled,
      consentAccepted: consentAccepted,
      mobileDataAllowed: mobileDataAllowed,
      roamingAllowed: roamingAllowed,
      wifiOnly: wifiOnly,
      monthlyLimitMb: monthlyLimitMb,
      killSwitch: killSwitch,
    ),
    usageBytes: usageBytes,
    usagePeriod: '2026-12',
    activeRoute: route,
    tunnelRunning: state == CloudModeState.active,
    connectedPeerIds: const <String>{},
    pausedForPowerSave: false,
    networkType: networkType,
    reason: reason,
  );
}

class _StubCloud extends CloudModeService {
  _StubCloud({required super.db, required super.crypto, required super.tunnel});

  CloudModeStatus initStatus = _cloudStatus();
  Object? initError;
  CloudModeStatus enableStatus = _cloudStatus(
    enabled: true,
    state: CloudModeState.active,
  );
  CloudModeStatus disableStatus = _cloudStatus();
  CloudModeStatus acceptStatus = _cloudStatus(consentAccepted: true);
  CloudModeStatus mobileStatus = _cloudStatus(mobileDataAllowed: true);
  CloudModeStatus roamingStatus = _cloudStatus(
    mobileDataAllowed: true,
    roamingAllowed: true,
  );
  CloudModeStatus wifiOnlyStatus = _cloudStatus(wifiOnly: true);
  CloudModeStatus refreshStatus = _cloudStatus();
  CloudModeStatus killStatus = _cloudStatus(killSwitch: true);
  CloudModeStatus resetKillStatus = _cloudStatus();
  Object? runError;
  List<CloudReceipt> receipts = const <CloudReceipt>[];
  List<String> logs = const <String>[];
  int disableCalls = 0;
  int enableCalls = 0;
  int acceptCalls = 0;
  int mobileCalls = 0;
  int roamingCalls = 0;
  int wifiCalls = 0;
  int refreshCalls = 0;
  int killCalls = 0;
  int resetKillCalls = 0;
  final StreamController<CloudModeStatus> _stream =
      StreamController<CloudModeStatus>.broadcast();

  @override
  Stream<CloudModeStatus> get statusStream => _stream.stream;

  @override
  List<CloudReceipt> get cachedReceipts => receipts;

  @override
  List<String> get connectionLog => logs;

  @override
  Future<CloudModeStatus> initialize() async {
    if (initError != null) {
      throw initError!;
    }
    return initStatus;
  }

  @override
  Future<CloudModeStatus> enable() async {
    enableCalls++;
    return enableStatus;
  }

  @override
  Future<CloudModeStatus> disable() async {
    disableCalls++;
    return disableStatus;
  }

  @override
  Future<CloudModeStatus> acceptConsent({
    bool allowMobileData = true,
    bool allowRoaming = false,
  }) async {
    acceptCalls++;
    return acceptStatus;
  }

  @override
  Future<CloudModeStatus> setMobileDataAllowed(bool allowed) async {
    mobileCalls++;
    return mobileStatus;
  }

  @override
  Future<CloudModeStatus> setRoamingAllowed(bool allowed) async {
    roamingCalls++;
    return roamingStatus;
  }

  @override
  Future<CloudModeStatus> setWifiOnly(bool wifiOnly) async {
    wifiCalls++;
    return wifiOnlyStatus;
  }

  @override
  Future<CloudModeStatus> refreshNow() async {
    refreshCalls++;
    if (runError != null) {
      throw runError!;
    }
    return refreshStatus;
  }

  @override
  Future<CloudModeStatus> activateKillSwitch() async {
    killCalls++;
    return killStatus;
  }

  @override
  Future<CloudModeStatus> resetKillSwitch() async {
    resetKillCalls++;
    return resetKillStatus;
  }

  void disposeStream() {
    unawaited(_stream.close());
  }
}

class _ToggleCloudButton extends ConsumerWidget {
  const _ToggleCloudButton();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Scaffold(
      body: Center(
        child: ElevatedButton(
          onPressed: () => unawaited(toggleCloudMode(context, ref)),
          child: const Text('toggle-cloud'),
        ),
      ),
    );
  }
}

void _cloudModeTests() {
  testWidgets(
    'CloudModeDialog: облачный режим недоступен + toggle без сервиса',
    (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.625;
      addTearDown(tester.view.reset);
      final test = await createTestServices(tester, isAndroid: true);
      try {
        await tester.pumpWidget(
          _scopeApp(test, const Scaffold(body: CloudModeDialog())),
        );
        await _settle(tester);
        expect(
          find.text('Облачный режим недоступен в этой сборке'),
          findsOneWidget,
        );

        await tester.pumpWidget(_scopeApp(test, const _ToggleCloudButton()));
        await _settle(tester);
        await tester.tap(find.text('toggle-cloud'));
        await _settle(tester);
        expect(
          find.text('Облачный режим недоступен в этой сборке'),
          findsOneWidget,
        );
      } finally {
        await disposeTestServices(tester, test);
      }
    },
  );

  testWidgets(
    'CloudModeDialog: ошибка инициализации/повтор, согласие, тумблеры, квитанции и журнал',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 1900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final test = await createTestServices(tester, isAndroid: true);
      final tunnel = _FakeCloudTunnel();
      final stub = _StubCloud(
        db: test.services.db,
        crypto: test.services.crypto,
        tunnel: tunnel,
      );
      try {
        stub.initError = StateError('init boom');
        stub.initStatus = _cloudStatus(
          enabled: false,
          state: CloudModeState.needsConsent,
        );
        stub.acceptStatus = _cloudStatus(
          enabled: false,
          state: CloudModeState.needsConsent,
          consentAccepted: true,
          mobileDataAllowed: true,
        );
        stub.receipts = <CloudReceipt>[
          CloudReceipt(
            id: 'r1',
            at: DateTime.utc(2026, 12, 1, 10),
            peerId: 'Pixel',
            bytes: 2048,
            route: 'cloud',
            period: '2026-12',
          ),
        ];
        stub.logs = const <String>['2026-12-01 cloud connected'];
        final services = _cloneServices(test.services, cloudMode: stub);
        await tester.pumpWidget(
          _scopeApp(
            test,
            const Scaffold(body: CloudModeDialog()),
            services: services,
          ),
        );
        await _pumpUntil(
          tester,
          () => find.textContaining('init boom').evaluate().isNotEmpty,
        );
        expect(find.textContaining('init boom'), findsOneWidget);
        expect(find.text('Повторить'), findsOneWidget);

        // Повтор инициализации успешен → показывается согласие и настройки.
        stub.initError = null;
        await tester.tap(find.text('Повторить'));
        await _pumpUntil(
          tester,
          () => find.text('Нужно явное согласие').evaluate().isNotEmpty,
        );
        expect(find.text('Нужно явное согласие'), findsOneWidget);
        await tester.drag(find.byType(ListView), const Offset(0, -700));
        await _settle(tester);
        expect(find.textContaining('Pixel · cloud'), findsOneWidget);
        expect(
          find.textContaining('2026-12-01 cloud connected'),
          findsOneWidget,
        );

        // Согласие: чекбоксы и подтверждение.
        await tester.drag(find.byType(ListView), const Offset(0, 700));
        await _settle(tester);
        await tester.tap(find.text('Согласиться'));
        await _settle(tester);
        expect(find.text('Включить облачный режим?'), findsOneWidget);
        await tester.tap(find.text('Разрешить роуминг'));
        await _settle(tester, rounds: 2);
        await tester.tap(find.text('Согласен, включить'));
        await _pumpUntil(tester, () => stub.acceptCalls == 1);
        expect(stub.acceptCalls, 1);
        // Ждём закрытия диалога согласия и перестройки списка.
        await _settle(tester, rounds: 5);

        // Тумблеры мобильных данных, роуминга и «Только Wi-Fi».
        await tester.ensureVisible(find.text('Мобильные данные разрешены'));
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(find.text('Мобильные данные разрешены'));
        await _settle(tester);
        expect(stub.mobileCalls, 1);
        await tester.tap(find.text('Роуминг разрешён'));
        await _settle(tester);
        expect(stub.roamingCalls, 1);
        await tester.tap(find.text('Только Wi-Fi'));
        await _settle(tester);
        expect(stub.wifiCalls, 1);

        // Ошибка операции _run и её отображение в UI.
        stub.runError = StateError('run boom');
        await tester.tap(find.text('Проверить подключение'));
        await _pumpUntil(
          tester,
          () => find.textContaining('run boom').evaluate().isNotEmpty,
        );
        expect(find.textContaining('run boom'), findsOneWidget);
        stub.runError = null;
        await tester.tap(find.text('Проверить подключение'));
        await _settle(tester);
        expect(stub.refreshCalls, 2);
        expect(tester.takeException(), isNull);
      } finally {
        stub.disposeStream();
        tunnel.dispose();
        await disposeTestServices(tester, test);
      }
    },
  );

  testWidgets(
    'toggleCloudMode: kill switch, выключение, согласие и состояния',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 1900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final test = await createTestServices(tester, isAndroid: true);
      final tunnel = _FakeCloudTunnel();
      final stub = _StubCloud(
        db: test.services.db,
        crypto: test.services.crypto,
        tunnel: tunnel,
      );
      try {
        final services = _cloneServices(test.services, cloudMode: stub);
        await tester.pumpWidget(
          _scopeApp(test, const _ToggleCloudButton(), services: services),
        );
        await _settle(tester);
        Future<void> toggle() async {
          await tester.tap(find.text('toggle-cloud'));
          await _settle(tester);
        }

        // Исключение из initialize.
        stub.initError = StateError('toggle boom');
        await toggle();
        expect(
          find.textContaining('Не удалось переключить облако'),
          findsOneWidget,
        );
        stub.initError = null;

        // Kill switch активен → снек и открытие диалога.
        stub.initStatus = _cloudStatus(
          state: CloudModeState.killSwitch,
          killSwitch: true,
        );
        await toggle();
        expect(
          find.textContaining('откройте настройки облака'),
          findsOneWidget,
        );
        await _pumpUntil(
          tester,
          () => find.byType(CloudModeDialog).evaluate().isNotEmpty,
        );
        expect(find.byType(CloudModeDialog), findsOneWidget);
        await tester.tap(find.text('Закрыть'));
        await _settle(tester);

        // Уже включён → выключение.
        stub.initStatus = _cloudStatus(
          enabled: true,
          state: CloudModeState.active,
          consentAccepted: true,
        );
        stub.disableStatus = _cloudStatus();
        await toggle();
        expect(stub.disableCalls, 1);
        expect(find.text('Облачный режим выключен'), findsOneWidget);

        // Ошибка при выключении (состояние error).
        stub.disableStatus = _cloudStatus(
          state: CloudModeState.error,
          reason: 'off fail',
        );
        await toggle();
        expect(stub.disableCalls, 2);

        // Согласие: отмена, затем принятие и включение.
        stub.initStatus = _cloudStatus();
        stub.acceptStatus = _cloudStatus(consentAccepted: true);
        stub.enableStatus = _cloudStatus(
          enabled: true,
          state: CloudModeState.active,
          consentAccepted: true,
        );
        await toggle();
        expect(find.text('Включить облачный режим?'), findsOneWidget);
        await tester.tap(find.text('Отмена'));
        await _settle(tester);
        expect(stub.enableCalls, 0);

        await toggle();
        expect(find.text('Включить облачный режим?'), findsOneWidget);
        await tester.tap(find.text('Согласен, включить'));
        await _pumpUntil(
          tester,
          () => find.text('Облачный режим включён').evaluate().isNotEmpty,
        );
        expect(stub.enableCalls, 1);
        expect(stub.acceptCalls, 1);
        expect(find.text('Облачный режим включён'), findsOneWidget);

        // Различные состояния enable().
        stub.initStatus = _cloudStatus(consentAccepted: true);
        stub.enableStatus = _cloudStatus(state: CloudModeState.needsConsent);
        await toggle();
        expect(
          find.text('Нужно подтвердить согласие на облачный режим'),
          findsOneWidget,
        );

        stub.enableStatus = _cloudStatus(
          enabled: true,
          state: CloudModeState.error,
          reason: 'нет сети',
          consentAccepted: true,
        );
        await toggle();
        expect(find.text('нет сети'), findsOneWidget);

        stub.enableStatus = _cloudStatus(
          enabled: false,
          state: CloudModeState.error,
          consentAccepted: true,
        );
        await toggle();
        expect(find.text('Облачный режим включён'), findsOneWidget);

        stub.enableStatus = _cloudStatus(
          enabled: true,
          state: CloudModeState.blocked,
          reason: 'net down',
          consentAccepted: true,
        );
        await toggle();
        expect(find.text('Облачный режим включён: net down'), findsOneWidget);
      } finally {
        stub.disposeStream();
        tunnel.dispose();
        await disposeTestServices(tester, test);
      }
    },
  );
}

// ---------------------------------------------------------------------------
// Отправка на устройство
// ---------------------------------------------------------------------------

class _StubRegistry extends DeviceRegistryService {
  _StubRegistry(AppDatabase db)
    : super(db: db, clock: () => DateTime.utc(2026));

  List<DeviceRegistryEntry> devices = <DeviceRegistryEntry>[];
  bool failList = false;

  @override
  Future<List<DeviceRegistryEntry>> listDevices({
    Set<String>? activePeerIds,
    bool includeRevoked = true,
  }) async {
    if (failList) {
      throw StateError('registry down');
    }
    return devices
        .where((device) => includeRevoked || !device.revoked)
        .toList(growable: false);
  }
}

DeviceRegistryEntry _registryEntry({
  required String deviceId,
  required String name,
  bool online = true,
}) {
  return DeviceRegistryEntry(
    dbId: 1,
    deviceId: deviceId,
    name: name,
    platform: 'android',
    publicKey: 'pk',
    role: DeviceRole.trusted,
    groupLabel: '',
    keyId: 'key',
    fingerprint: 'fp',
    x25519PublicKey: 'xk',
    networkPolicy: NetworkPolicy.auto,
    revoked: false,
    revokedAt: null,
    lastSeenAt: null,
    lastRoute: DeviceRoute.lan,
    online: online,
  );
}

class _StubRouter extends TransferRouterService {
  _StubRouter(AppDatabase db, DeviceRegistryService registry)
    : super(
        db: db,
        registry: registry,
        sendViaLan: (_, _, _) async => const TransferSendResult(),
        sendViaCloud: (_, _, _) async => const TransferSendResult(),
        isLanAvailable: (_) async => true,
        isCloudConnected: (_) async => true,
        ensureCloudConnection: (_) async => true,
        currentNetworkInfo: () async =>
            const TransferNetworkInfo(TransferNetworkType.wifi),
      );

  List<RoutedTransferJob> fakeJobs = const <RoutedTransferJob>[];
  RoutedTransferRequest? lastRequest;
  Future<RoutedTransferReport> Function(RoutedTransferRequest request)? onSend;
  final List<String> paused = <String>[];
  final List<String> resumed = <String>[];
  final List<String> cancelled = <String>[];

  @override
  List<RoutedTransferJob> get jobs => fakeJobs;

  @override
  Future<RoutedTransferReport> send(RoutedTransferRequest request) async {
    lastRequest = request;
    final handler = onSend;
    if (handler != null) {
      return handler(request);
    }
    return const RoutedTransferReport(
      requestId: 'req',
      receipts: <RoutedTransferReceipt>[],
    );
  }

  @override
  Future<void> pauseJob(String jobId) async {
    paused.add(jobId);
  }

  @override
  Future<void> resumeJob(String jobId) async {
    resumed.add(jobId);
  }

  @override
  Future<void> cancelJob(String jobId) async {
    cancelled.add(jobId);
  }
}

RoutedTransferJob _routedJob({
  required String id,
  required String peerId,
  required TransferJobStatus status,
  required TransferRoute route,
  String? error,
}) {
  return RoutedTransferJob(
    id: id,
    requestId: 'req',
    peerId: peerId,
    payload: const RoutedTransferPayload(type: TransferPayloadType.text),
    preferenceOverride: null,
    preference: NetworkPreference.auto,
    speedLimitBytesPerSecond: 0,
    maxAttempts: 1,
    status: status,
    route: route,
    progress: 0.5,
    bytesSent: 5,
    totalBytes: 10,
    attempts: 1,
    createdAt: DateTime.utc(2026, 12, 29),
    updatedAt: DateTime.utc(2026, 12, 29),
    error: error,
  );
}

RoutedTransferReceipt _receipt({
  required String peerId,
  required TransferRoute route,
  required TransferJobStatus status,
  String? error,
}) {
  return RoutedTransferReceipt(
    jobId: 'job-$peerId',
    requestId: 'req',
    peerId: peerId,
    payloadType: TransferPayloadType.text,
    route: route,
    reason: 'auto',
    preference: NetworkPreference.auto,
    status: status,
    bytesSent: 10,
    totalBytes: 10,
    attempts: 1,
    createdAt: DateTime.utc(2026, 12, 29),
    error: error,
  );
}

class _FakePickerPlatform extends FilePickerPlatform {
  PlatformFile? nextFile;
  Uri? nextDirectory;
  Object? error;

  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    if (error != null) {
      throw error!;
    }
    return nextFile;
  }

  @override
  Future<Uri?> pickDirectory({
    String? dialogTitle,
    String? initialDirectory,
    AndroidOptions androidOptions = const AndroidOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    if (error != null) {
      throw error!;
    }
    return nextDirectory;
  }
}

final class _FakePlatformFile extends PlatformFile {
  _FakePlatformFile(this._path);

  final String _path;

  @override
  String get name => p.basename(_path);

  @override
  Uri get uri => Uri.file(_path);

  @override
  XFile get xFile => XFile(_path);

  @override
  int? lengthSync() => 0;

  @override
  Future<int?> length() async => 0;

  @override
  Future<Uint8List> readAsBytes() async => Uint8List(0);

  @override
  Stream<Uint8List> readAsByteStream() => const Stream<Uint8List>.empty();
}

void _sendToDeviceTests() {
  testWidgets('SendToDeviceDialog: без реестра и маршрутизатора', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    final test = await createTestServices(tester, isAndroid: true);
    try {
      await tester.pumpWidget(
        _scopeApp(test, const Scaffold(body: SendToDeviceDialog())),
      );
      await _settle(tester);
      expect(find.text('Реестр устройств недоступен'), findsOneWidget);
      expect(find.text('Нет активных сопряжённых устройств.'), findsOneWidget);
      await tester.tap(find.text('Отправить'));
      await _settle(tester);
      expect(find.text('Маршрутизатор передач недоступен'), findsOneWidget);
      await tester.tap(find.text('Закрыть'));
      await _settle(tester);
      expect(find.byType(SendToDeviceDialog), findsNothing);
    } finally {
      await disposeTestServices(tester, test);
    }
  });

  testWidgets(
    'SendToDeviceDialog: получатели, режимы, выбор файлов/папок, отчёт и ошибки',
    (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.625;
      addTearDown(tester.view.reset);
      final test = await createTestServices(tester, isAndroid: true);
      final oldPicker = FilePickerPlatform.instance;
      final picker = _FakePickerPlatform();
      FilePickerPlatform.instance = picker;
      addTearDown(() => FilePickerPlatform.instance = oldPicker);
      late Directory tempDir;
      await tester.runAsync(() async {
        tempDir = await Directory.systemTemp.createTemp('lansync_cov_send_');
        await File(p.join(tempDir.path, 'report.txt'))
            .writeAsString('hello', flush: true);
      });
      addTearDown(() async {
        try {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        } catch (_) {}
      });

      final registry = _StubRegistry(test.services.db);
      registry.devices = <DeviceRegistryEntry>[
        _registryEntry(deviceId: 'dev-pixel', name: 'Pixel'),
        _registryEntry(deviceId: 'dev-tablet', name: 'Tablet', online: false),
      ];
      final router = _StubRouter(test.services.db, registry);
      router.fakeJobs = <RoutedTransferJob>[
        _routedJob(
          id: 'j-paused',
          peerId: 'dev-pixel',
          status: TransferJobStatus.paused,
          route: TransferRoute.lan,
          error: 'stalled',
        ),
        _routedJob(
          id: 'j-queued',
          peerId: 'unknown-peer',
          status: TransferJobStatus.queued,
          route: TransferRoute.offline,
        ),
        _routedJob(
          id: 'j-running',
          peerId: 'dev-tablet',
          status: TransferJobStatus.running,
          route: TransferRoute.cloud,
        ),
      ];
      final services = _cloneServices(
        test.services,
        deviceRegistry: registry,
        transferRouter: router,
      );
      await tester.pumpWidget(
        _scopeApp(
          test,
          const Scaffold(body: SendToDeviceDialog()),
          services: services,
        ),
      );
      await _settle(tester);
      expect(find.textContaining('Pixel · онлайн'), findsOneWidget);
      expect(find.textContaining('Tablet · офлайн'), findsOneWidget);

      // Активные задания: paused/running/queued, resume/pause/cancel.
      await tester.drag(find.byType(ListView), const Offset(0, -600));
      await _settle(tester);
      expect(find.text('Активные задания'), findsOneWidget);
      expect(find.textContaining('Pixel · LAN'), findsOneWidget);
      expect(
        find.textContaining('unknown-peer · Офлайн-очередь'),
        findsOneWidget,
      );
      expect(find.textContaining('Tablet · Облако'), findsOneWidget);
      expect(find.textContaining('stalled'), findsOneWidget);
      await tester.tap(find.byTooltip('Продолжить'));
      await _settle(tester);
      expect(router.resumed, contains('j-paused'));
      await tester.tap(find.byTooltip('Пауза').first);
      await _settle(tester);
      expect(router.paused, isNotEmpty);
      await tester.tap(find.byTooltip('Отмена').first);
      await _settle(tester);
      expect(router.cancelled, isNotEmpty);

      Finder payloadModeDropdown() => find
          .byWidgetPredicate((widget) => widget is DropdownButtonFormField)
          .first;

      Future<void> selectMode(String next) async {
        await tester.tap(payloadModeDropdown());
        await _settle(tester, rounds: 2);
        await tester.tap(find.text(next).last);
        await _settle(tester);
      }

      // Обратно к выбору получателя.
      await tester.drag(find.byType(ListView), const Offset(0, 600));
      await _settle(tester);
      await tester.tap(find.textContaining('Pixel · онлайн'));
      await _settle(tester);
      await tester.tap(find.textContaining('Tablet · офлайн'));
      await _settle(tester);
      // Снятие выбора Tablet.
      await tester.tap(find.textContaining('Tablet · офлайн'));
      await _settle(tester);

      // Режим «Текст»: пустой → ошибка, затем отправка с лимитом скорости.
      await selectMode('Текст');
      await tester.tap(find.text('Отправить'));
      await _settle(tester);
      expect(find.text('Введите текст для отправки'), findsOneWidget);
      final textField = find.byWidgetPredicate(
        (widget) =>
            widget is TextField && widget.decoration?.labelText == 'Текст',
      );
      await tester.enterText(textField, 'Привет');
      final speedField = find.byWidgetPredicate(
        (widget) =>
            widget is TextField &&
            (widget.decoration?.labelText?.contains('Лимит скорости') ?? false),
      );
      await tester.enterText(speedField, '0,5');
      // Смена предпочтительной сети.
      await tester.tap(find.text('Авто (LAN, затем облако)'));
      await _settle(tester, rounds: 2);
      await tester.tap(find.text('Только облако').last);
      await _settle(tester);

      router.onSend = (request) async => RoutedTransferReport(
        requestId: 'req',
        receipts: <RoutedTransferReceipt>[
          _receipt(
            peerId: 'dev-pixel',
            route: TransferRoute.cloud,
            status: TransferJobStatus.completed,
          ),
          _receipt(
            peerId: 'dev-pixel',
            route: TransferRoute.offline,
            status: TransferJobStatus.queued,
            error: 'later',
          ),
          _receipt(
            peerId: 'dev-tablet',
            route: TransferRoute.lan,
            status: TransferJobStatus.failed,
            error: 'failed hard',
          ),
          _receipt(
            peerId: 'dev-tablet',
            route: TransferRoute.cloud,
            status: TransferJobStatus.paused,
          ),
          _receipt(
            peerId: 'dev-pixel',
            route: TransferRoute.lan,
            status: TransferJobStatus.running,
          ),
          _receipt(
            peerId: 'dev-pixel',
            route: TransferRoute.offline,
            status: TransferJobStatus.cancelled,
          ),
        ],
      );
      await tester.tap(find.text('Отправить'));
      await _settle(tester, rounds: 2);
      expect(router.lastRequest, isNotNull);
      expect(router.lastRequest!.payload.type, TransferPayloadType.text);
      expect(router.lastRequest!.payload.data['text'], 'Привет');
      expect(
        router.lastRequest!.networkPreference,
        NetworkPreference.cloudOnly,
      );
      expect(router.lastRequest!.speedLimitBytesPerSecond, 524288);
      expect(router.lastRequest!.recipients, <String>['dev-pixel']);
      await tester.drag(find.byType(ListView), const Offset(0, -600));
      await _settle(tester);
      expect(find.text('Отчёт об отправке'), findsOneWidget);
      Future<void> scrollToReportText(String text) async {
        await tester.scrollUntilVisible(
          find.textContaining(text).first,
          120,
          scrollable: find.byType(Scrollable).last,
        );
        await _settle(tester, rounds: 1);
      }

      await scrollToReportText('Доставлено');
      await scrollToReportText('В очереди');
      await scrollToReportText('Ошибка ·');
      await scrollToReportText('failed hard');
      await scrollToReportText('Пауза');
      await scrollToReportText('Отменено');

      // Ошибка TransferRouterException и общая ошибка.
      await tester.drag(find.byType(ListView), const Offset(0, 2000));
      await _settle(tester);
      router.onSend = (_) async =>
          throw const TransferRouterException('нет маршрута');
      await tester.tap(find.text('Отправить'));
      await _settle(tester);
      expect(find.text('нет маршрута'), findsOneWidget);
      router.onSend = (_) async => throw StateError('send boom');
      await tester.tap(find.text('Отправить'));
      await _settle(tester);
      expect(find.textContaining('send boom'), findsOneWidget);

      // Режим ссылки/контакта/Vault: подписи и типы payload.
      router.onSend = (_) async => const RoutedTransferReport(
        requestId: 'req',
        receipts: <RoutedTransferReceipt>[],
      );
      await selectMode('Ссылка');
      final linkField = find.byWidgetPredicate(
        (widget) =>
            widget is TextField && widget.decoration?.labelText == 'Ссылка',
      );
      await tester.enterText(linkField, 'https://example.com');
      await tester.tap(find.text('Отправить'));
      await _settle(tester);
      expect(router.lastRequest!.payload.type, TransferPayloadType.link);
      expect(router.lastRequest!.payload.data['url'], 'https://example.com');

      await selectMode('Сообщение в чат');
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is TextField &&
              widget.decoration?.labelText == 'Текст сообщения',
        ),
        findsOneWidget,
      );

      await selectMode('Контакт');
      expect(
        find.textContaining('адресная E2EE-синхронизация'),
        findsOneWidget,
      );
      await tester.tap(find.text('Отправить'));
      await _settle(tester);
      expect(router.lastRequest!.payload.type, TransferPayloadType.contact);

      await selectMode('Элемент Vault');
      await tester.tap(find.text('Отправить'));
      await _settle(tester);
      expect(router.lastRequest!.payload.type, TransferPayloadType.vaultItem);

      await selectMode('Файлы и папки');

      // Файл через FilePicker: успех.
      picker.nextFile = _FakePlatformFile(p.join(tempDir.path, 'report.txt'));
      await tester.tap(find.text('Выбрать'));
      await _settle(tester);
      expect(find.textContaining('report.txt'), findsWidgets);
      await tester.tap(find.text('Отправить'));
      await _settle(tester);
      expect(router.lastRequest!.payload.type, TransferPayloadType.files);
      expect(
        router.lastRequest!.payload.data['path'],
        p.join(tempDir.path, 'report.txt'),
      );

      // Папка целиком: чекбокс и выбор каталога.
      await tester.drag(find.byType(ListView), const Offset(0, 400));
      await _settle(tester);
      await tester.tap(find.text('Отправить папку целиком'));
      await _settle(tester);
      final dirUri = Uri.directory(tempDir.path);
      picker.nextDirectory = dirUri;
      await tester.tap(find.text('Выбрать'));
      await _settle(tester);
      await tester.tap(find.text('Отправить'));
      await _settle(tester);
      expect(router.lastRequest!.payload.type, TransferPayloadType.folders);
      expect(router.lastRequest!.payload.data['path'], dirUri.toFilePath());

      // Ошибка выбора файла.
      picker.error = StateError('picker boom');
      await tester.tap(find.text('Отправить папку целиком'));
      await _settle(tester);
      await tester.tap(find.text('Выбрать'));
      await _settle(tester);
      expect(find.textContaining('picker boom'), findsOneWidget);
      picker.error = null;

      // Ошибка реестра при обновлении и очистка выбранных устройств.
      registry.failList = true;
      await tester.tap(find.text('Обновить'));
      await _settle(tester);
      expect(find.textContaining('registry down'), findsOneWidget);
      registry.failList = false;
      registry.devices = <DeviceRegistryEntry>[];
      await tester.tap(find.text('Обновить'));
      await _settle(tester);
      expect(find.text('Нет активных сопряжённых устройств.'), findsOneWidget);
      // Выбор Pixel был сброшен → ошибка выбора получателя.
      await tester.tap(find.text('Отправить'));
      await _settle(tester);
      expect(find.text('Выберите хотя бы одно устройство'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}

// ---------------------------------------------------------------------------
// Инкрементальные бэкапы (остаточные ветки)
// ---------------------------------------------------------------------------

class _StubChain extends IncrementalBackupService {
  _StubChain(TestServices test)
    : super(
        db: test.services.db,
        crypto: test.services.crypto,
        backupService: test.services.backup,
        deviceName: test.services.deviceName,
        appVersion: '4.0.0',
        secretStore: test.services.secretStore,
      );

  List<BackupChainPoint> points = <BackupChainPoint>[];
  bool failList = false;
  int listCalls = 0;
  bool failFirstList = false;
  BackupChainVerifyReport verifyReport = const BackupChainVerifyReport(
    valid: true,
    points: 0,
    brokenPointId: null,
    error: null,
    counts: <String, int>{},
    totalRows: 0,
    pointIds: <String>[],
  );

  @override
  Future<List<BackupChainPoint>> listPoints() async {
    listCalls++;
    if (failList || (failFirstList && listCalls == 1)) {
      throw StateError('list boom');
    }
    return points;
  }

  @override
  Future<BackupChainPoint> createIncrementalBackup({
    required String passphrase,
    bool forceFull = false,
  }) async {
    final point = BackupChainPoint(
      id: 'p-${points.length + 1}',
      kind: forceFull
          ? BackupChainPointKind.full
          : BackupChainPointKind.incremental,
      sequence: points.length + 1,
      parentId: points.isEmpty ? null : points.last.id,
      keyEpoch: 1,
      createdAt: DateTime.utc(2026, 12, 29, 10),
      deviceName: 'Test-PC',
      appVersion: '4.0.0',
      fileName: 'p.lsyncfull',
      filePath: '/tmp/p.lsyncfull',
      sizeBytes: 2048,
      fileSha256: 'sha',
      cipherSha256: 'csha',
      counts: const <String, int>{},
      upsertedRows: 0,
      deletedRows: 0,
    );
    points = <BackupChainPoint>[...points, point];
    return point;
  }

  @override
  Future<BackupChainVerifyReport> verifyChain({
    required String passphrase,
  }) async {
    return verifyReport;
  }
}

void _backupChainTests() {
  testWidgets('BackupChainDialog: сервис недоступен и закрытие', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    final test = await createTestServices(tester);
    try {
      await tester.pumpWidget(
        _scopeApp(test, const Scaffold(body: BackupChainDialog())),
      );
      await _settle(tester);
      expect(
        find.text('Сервис инкрементальных копий недоступен'),
        findsOneWidget,
      );
      await tester.tap(find.text('Обновить'));
      await _settle(tester);
      expect(
        find.text('Сервис инкрементальных копий недоступен'),
        findsOneWidget,
      );
      await tester.tap(find.text('Закрыть'));
      await _settle(tester);
      expect(find.byType(BackupChainDialog), findsNothing);
    } finally {
      await disposeTestServices(tester, test);
    }
  });

  testWidgets(
    'BackupChainDialog: пустая цепочка, создание, ошибка проверки, отмена восстановления',
    (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.625;
      addTearDown(tester.view.reset);
      final test = await createTestServices(tester);
      final chain = _StubChain(test);
      final services = _cloneServices(test.services, incrementalBackup: chain);
      try {
        chain.failFirstList = true;
        await tester.pumpWidget(
          _scopeApp(
            test,
            const Scaffold(body: BackupChainDialog()),
            services: services,
          ),
        );
        await _settle(tester);
        expect(find.textContaining('list boom'), findsOneWidget);

        // Повтор загрузки: точек нет.
        await tester.tap(find.text('Обновить'));
        await _settle(tester);
        expect(find.textContaining('Точек пока нет'), findsOneWidget);

        // Создание полной точки через диалог пароля (onSubmitted).
        await tester.tap(find.text('Полная точка'));
        await _settle(tester);
        expect(find.text('Новая полная точка цепочки'), findsOneWidget);
        final passField = find.byType(TextField).last;
        await tester.enterText(passField, 'backup-pass-123');
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await _pumpUntil(
          tester,
          () => find.textContaining('Создана точка').evaluate().isNotEmpty,
        );
        expect(find.textContaining('Создана точка p-1'), findsOneWidget);
        expect(find.textContaining('Полная · p-1'), findsOneWidget);

        // Проверка цепочки: отчёт невалиден → баннер ошибки.
        chain.verifyReport = const BackupChainVerifyReport(
          valid: false,
          points: 1,
          brokenPointId: 'p-1',
          error: 'повреждено',
          counts: <String, int>{},
          totalRows: 0,
          pointIds: <String>[],
        );
        await tester.tap(find.text('Проверить цепочку'));
        await _settle(tester);
        await tester.enterText(find.byType(TextField).last, 'backup-pass-123');
        await tester.tap(find.text('Продолжить'));
        await _pumpUntil(
          tester,
          () => find.textContaining('Цепочка повреждена').evaluate().isNotEmpty,
        );
        expect(
          find.textContaining('Цепочка повреждена на точке p-1'),
          findsOneWidget,
        );

        // Восстановление: отмена на подтверждении.
        final restoreButton = find.byTooltip('Восстановить').first;
        await tester.ensureVisible(restoreButton);
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(restoreButton);
        await _settle(tester);
        expect(find.textContaining('Восстановление на точку'), findsOneWidget);
        await tester.enterText(find.byType(TextField).last, 'backup-pass-123');
        await tester.tap(find.text('Продолжить'));
        await _settle(tester);
        expect(find.text('Восстановить базу данных?'), findsOneWidget);
        await tester.tap(find.text('Отмена'));
        await _settle(tester);
        expect(find.text('Восстановить базу данных?'), findsNothing);

        // Закрытие.
        await tester.tap(find.text('Закрыть'));
        await _settle(tester);
        expect(find.byType(BackupChainDialog), findsNothing);
      } finally {
        await disposeTestServices(tester, test);
      }
    },
  );
}

// ---------------------------------------------------------------------------
// Фоновая работа и батарея (остаточные ветки)
// ---------------------------------------------------------------------------

class _StubBattery extends BatteryDiagnosticsService {
  Object? error;
  BackgroundDiagnosticsReport? report;

  @override
  Future<BackgroundDiagnosticsReport> diagnose() async {
    if (error != null) {
      throw error!;
    }
    return report!;
  }
}

void _batteryDiagnosticsTests() {
  testWidgets(
    'BatteryDiagnosticsDialog: ошибка/повтор, настройки, разрешение и закрытие',
    (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.625;
      addTearDown(tester.view.reset);
      final test = await createTestServices(tester, isAndroid: true);
      final stub = _StubBattery();
      try {
        stub.error = StateError('battery boom');
        stub.report = const BackgroundDiagnosticsReport(
          info: BackgroundRestrictionInfo(
            manufacturer: 'Xiaomi',
            brand: 'Redmi',
            model: 'Note 12',
            sdkInt: 35,
            ignoringBatteryOptimizations: true,
            powerSaveMode: false,
            backgroundRestricted: false,
            isAndroid: true,
            readable: true,
          ),
          issues: <BackgroundIssueCode>[],
          recommendations: <BackgroundRecommendation>[],
          score: 100,
        );
        await tester.pumpWidget(
          _scopeApp(
            test,
            Scaffold(body: BatteryDiagnosticsDialog(service: stub)),
          ),
        );
        await _settle(tester);
        expect(
          find.text('Не удалось проверить фоновые ограничения'),
          findsOneWidget,
        );
        expect(find.textContaining('battery boom'), findsOneWidget);

        // Повтор успешен.
        stub.error = null;
        await tester.tap(find.text('Повторить'));
        await _pumpUntil(
          tester,
          () => find
              .textContaining('Надёжность фоновой работы')
              .evaluate()
              .isNotEmpty,
        );
        expect(
          find.textContaining('Надёжность фоновой работы: 100%'),
          findsOneWidget,
        );
        expect(find.text('Оптимизация батареи отключена'), findsOneWidget);
        expect(find.text('Обычный режим питания'), findsOneWidget);

        // Кнопки действий Android.
        await tester.tap(find.text('Настройки приложения'));
        await _settle(tester);
        expect(
          find.textContaining('Откройте настройки приложения'),
          findsOneWidget,
        );
        await tester.tap(find.text('Разрешить фон'));
        await _settle(tester);
        // Даём снекбару скрыться, чтобы он не перекрывал кнопку «Закрыть».
        await tester.pump(const Duration(seconds: 5));
        await tester.pump(const Duration(milliseconds: 300));

        await tester.tap(find.text('Закрыть'));
        await _settle(tester);
        expect(find.byType(BatteryDiagnosticsDialog), findsNothing);
      } finally {
        await disposeTestServices(tester, test);
      }
    },
  );

  testWidgets('BatteryDiagnosticsDialog: сервис по умолчанию (Windows)', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    final test = await createTestServices(tester, isWindows: true);
    try {
      await tester.pumpWidget(
        _scopeApp(test, const Scaffold(body: BatteryDiagnosticsDialog())),
      );
      await _settle(tester);
      expect(
        find.textContaining('Диагностика фоновых ограничений доступна'),
        findsOneWidget,
      );
      expect(
        find.textContaining('На Windows и в тестовой среде'),
        findsOneWidget,
      );
      await tester.tap(find.text('Закрыть'));
      await _settle(tester);
      expect(find.byType(BatteryDiagnosticsDialog), findsNothing);
    } finally {
      await disposeTestServices(tester, test);
    }
  });
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  group('MediaGalleryDialog', _mediaGalleryTests);
  group('DuplicatesDialog', _duplicatesTests);
  group('DiagnosticsReportView', _diagnosticsReportTests);
  group('Vault recovery wizard', _vaultRecoveryWizardTests);
  group('Chat dialogs', _chatDialogTests);
  group('Cloud mode', _cloudModeTests);
  group('SendToDeviceDialog', _sendToDeviceTests);
  group('BackupChainDialog', _backupChainTests);
  group('BatteryDiagnosticsDialog', _batteryDiagnosticsTests);
}
