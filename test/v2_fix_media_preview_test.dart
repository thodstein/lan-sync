import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/sync/media/media_gallery_service.dart';
import 'package:lan_sync/sync/media/media_preview_cache.dart';
import 'package:lan_sync/ui/l10n_ui.dart';
import 'package:lan_sync/ui/media/media_gallery_dialog.dart';
import 'package:lan_sync/ui/theme.dart';
import 'package:video_player/video_player.dart';

class _StubGalleryService implements MediaGalleryService {
  _StubGalleryService(this.items)
    : cache = MediaPreviewCache(directory: Directory('fake_cache'));

  final List<MediaItem> items;

  @override
  final MediaPreviewCache cache;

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
  ]) async {
    return MediaGalleryPage(
      items: items,
      total: items.length,
      offset: filter.offset,
      limit: filter.limit,
      hasMore: false,
      scannedAt: DateTime.utc(2026, 12, 30),
    );
  }
}

MediaItem _videoItem() {
  return MediaItem(
    id: 'video-1',
    kind: MediaKind.video,
    path: r'C:\fake\clip.mp4',
    relativePath: 'clip.mp4',
    name: 'clip.mp4',
    size: 2048,
    modifiedAt: DateTime.utc(2026, 12, 30),
    mime: 'video/mp4',
    source: MediaItemSource.indexed,
  );
}

/// Контроллер с синхронным исключением в initialize/play и «зависающим»
/// dispose: проверяет, что ошибка показывается без ожидания dispose.
class _SyncThrowingVideoController extends VideoPlayerController {
  // ignore: use_super_parameters
  _SyncThrowingVideoController(
    File file, {
    this.failOnPlay = false,
    this.hangDispose = true,
    this.initializeCompleter,
  }) : super.file(file);

  final bool failOnPlay;
  final bool hangDispose;
  final Completer<void>? initializeCompleter;
  int initializeCalls = 0;
  int playCalls = 0;
  int disposeCalls = 0;

  @override
  Future<void> initialize() {
    initializeCalls++;
    if (initializeCompleter != null) {
      return initializeCompleter!.future;
    }
    if (failOnPlay) {
      return Future<void>.value();
    }
    throw StateError('sync initialize failure');
  }

  @override
  Future<void> play() {
    playCalls++;
    throw StateError('sync play failure');
  }

  @override
  Future<void> dispose() {
    disposeCalls++;
    unawaited(super.dispose());
    if (hangDispose) {
      return Completer<void>().future;
    }
    return Future<void>.value();
  }
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() predicate, {
  int rounds = 20,
}) async {
  for (var i = 0; i < rounds && !predicate(); i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

void main() {
  testWidgets(
    'sync initialize error shows video error screen immediately and retry works',
    (tester) async {
      final controllers = <_SyncThrowingVideoController>[];
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('ru'),
          supportedLocales: const <Locale>[Locale('ru'), Locale('en')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          theme: buildLanSyncTheme(Brightness.light),
          home: Scaffold(
            body: MediaGalleryDialog(
              service: _StubGalleryService(<MediaItem>[_videoItem()]),
              videoControllerFactory: (file) {
                final controller = _SyncThrowingVideoController(file);
                controllers.add(controller);
                return controller;
              },
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      await tester.tap(
        find.byKey(const ValueKey<String>('media-tile-video-1')),
      );
      await _pumpUntil(
        tester,
        () => find
            .byKey(const Key('media-preview-video-error'))
            .evaluate()
            .isNotEmpty,
      );
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const Key('media-preview-video-error')),
        findsOneWidget,
      );
      expect(
        find.textContaining('Видео-предпросмотр недоступен'),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('media-preview-video-retry')),
        findsOneWidget,
      );
      expect(find.text('Повторить'), findsOneWidget);
      expect(controllers, hasLength(1));
      expect(controllers.single.initializeCalls, 1);
      expect(controllers.single.disposeCalls, 1);
      expect(find.text('Загрузка…'), findsNothing);

      // Повтор создаёт новый контроллер и снова приводит к экрану ошибки.
      await tester.tap(find.byKey(const Key('media-preview-video-retry')));
      await _pumpUntil(tester, () => controllers.length == 2);
      await _pumpUntil(
        tester,
        () => find
            .byKey(const Key('media-preview-video-error'))
            .evaluate()
            .isNotEmpty,
      );
      expect(tester.takeException(), isNull);
      expect(controllers, hasLength(2));
      expect(controllers[1].initializeCalls, 1);
      expect(controllers[1].disposeCalls, 1);

      // Закрытие диалога освобождает последний контроллер.
      await tester.tap(find.byKey(const Key('media-preview-close')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('media-preview-video-error')), findsNothing);
    },
  );

  testWidgets('sync play error also transitions to error screen', (
    tester,
  ) async {
    final controllers = <_SyncThrowingVideoController>[];
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ru'),
        supportedLocales: const <Locale>[Locale('ru'), Locale('en')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        theme: buildLanSyncTheme(Brightness.light),
        home: Scaffold(
          body: MediaGalleryDialog(
            service: _StubGalleryService(<MediaItem>[_videoItem()]),
            videoControllerFactory: (file) {
              final controller = _SyncThrowingVideoController(
                file,
                failOnPlay: true,
              );
              controllers.add(controller);
              return controller;
            },
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(find.byKey(const ValueKey<String>('media-tile-video-1')));
    await _pumpUntil(
      tester,
      () => find
          .byKey(const Key('media-preview-video-error'))
          .evaluate()
          .isNotEmpty,
    );
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('media-preview-video-error')), findsOneWidget);
    expect(find.textContaining('sync play failure'), findsOneWidget);
    expect(controllers.single.initializeCalls, 1);
    expect(controllers.single.playCalls, 1);
    expect(controllers.single.disposeCalls, 1);
  });

  testWidgets(
    'unmount during initialize disposes controller without setState',
    (tester) async {
      final completer = Completer<void>();
      final controllers = <_SyncThrowingVideoController>[];
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('ru'),
          supportedLocales: const <Locale>[Locale('ru'), Locale('en')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          theme: buildLanSyncTheme(Brightness.light),
          home: Scaffold(
            body: MediaGalleryDialog(
              service: _StubGalleryService(<MediaItem>[_videoItem()]),
              videoControllerFactory: (file) {
                final controller = _SyncThrowingVideoController(
                  file,
                  hangDispose: false,
                  initializeCompleter: completer,
                );
                controllers.add(controller);
                return controller;
              },
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(
        find.byKey(const ValueKey<String>('media-tile-video-1')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Загрузка…'), findsOneWidget);

      await tester.tap(find.byKey(const Key('media-preview-close')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Предпросмотр'), findsNothing);

      // Завершаем init после unmount: setState не вызывается, контроллер
      // освобождается.
      completer.complete();
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.takeException(), isNull);
      expect(controllers.single.disposeCalls, 1);
    },
  );
}
