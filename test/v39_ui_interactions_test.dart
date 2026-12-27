import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/network/quickshare/quick_share_service.dart';
import 'package:lan_sync/sync/backup/photo_backup_service.dart';
import 'package:lan_sync/ui/l10n_ui.dart';
import 'package:lan_sync/ui/dashboard/photo_backup_dialog.dart';
import 'package:lan_sync/ui/dashboard/quick_share_dialog.dart';
import 'package:lan_sync/ui/settings/diagnostics_dialog.dart';
import 'package:lan_sync/ui/settings/trash_dialog.dart';
import 'package:path/path.dart' as p;

import 'helpers/test_services.dart';

class _FakeQuickShare extends QuickShareService {
  _FakeQuickShare() : super(deviceName: 'Test');

  final StreamController<QuickShareEvent> _events =
      StreamController<QuickShareEvent>.broadcast();
  bool _disposed = false;
  QuickShareReceivingSession? _session;

  Object? openError;
  Object? discoverError;
  Object? sendError;
  List<QuickShareReceiver> receivers = <QuickShareReceiver>[];
  QuickShareSendResult sendResult = const QuickShareSendResult(
    sentFiles: <String>[],
    sentBytes: 0,
    sentText: true,
  );
  final List<QuickShareTarget> sentTargets = <QuickShareTarget>[];
  final List<String> sentTexts = <String>[];
  int closeCalls = 0;

  void emit(
    String type, [
    Map<String, dynamic> data = const <String, dynamic>{},
  ]) {
    _events.add(QuickShareEvent(type, data));
  }

  @override
  Stream<QuickShareEvent> get events => _events.stream;

  @override
  bool get isDisposed => _disposed;

  @override
  bool get isReceiving => _session != null;

  @override
  QuickShareReceivingSession? get receivingSession => _session;

  @override
  Future<QuickShareReceivingSession> openForReceiving({
    Duration ttl = const Duration(minutes: 5),
    bool enableMdns = true,
  }) async {
    final error = openError;
    if (error != null) {
      throw error;
    }
    final session = QuickShareReceivingSession(
      sessionId: 'sid-1',
      pin: '123456',
      port: 48740,
      urls: const <String>['http://192.168.1.5:48740/'],
      localUrl: 'http://127.0.0.1:48740/',
      qrPayload: buildQrPayload(
        host: '192.168.1.5',
        port: 48740,
        sessionId: 'sid-1',
        pin: '123456',
      ),
      expiresAt: DateTime.now().toUtc().add(const Duration(minutes: 5)),
      deviceName: 'Test',
      iterations: 120000,
      mdnsError: 'mDNS недоступен',
    );
    _session = session;
    return session;
  }

  @override
  Future<void> closeReceiving({String? reason}) async {
    closeCalls++;
    _session = null;
  }

  @override
  Future<List<QuickShareReceiver>> discover({
    Duration timeout = const Duration(seconds: 4),
  }) async {
    final error = discoverError;
    if (error != null) {
      throw error;
    }
    return receivers;
  }

  @override
  Future<QuickShareSendResult> send({
    required QuickShareTarget target,
    List<String> filePaths = const <String>[],
    String text = '',
    String? senderName,
    String? senderPlatform,
    void Function(QuickShareSendProgress progress)? onProgress,
  }) async {
    final error = sendError;
    if (error != null) {
      throw error;
    }
    sentTargets.add(target);
    sentTexts.add(text);
    onProgress?.call(
      const QuickShareSendProgress(
        name: 'file.txt',
        sentBytes: 50,
        totalBytes: 100,
        completedFiles: 0,
        totalFiles: 1,
      ),
    );
    return sendResult;
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    await _events.close();
  }
}

class _FakePhotoBackup extends PhotoBackupService {
  _FakePhotoBackup(TestServices test)
    : super(
        db: test.services.db,
        engine: test.services.engine,
        scanner: test.services.scanner,
      );

  final StreamController<PhotoBackupProgress> _progress =
      StreamController<PhotoBackupProgress>.broadcast();
  PhotoBackupConfig config = const PhotoBackupConfig();
  PhotoBackupSummary? summary;
  PhotoBackupProgress? progressValue;
  bool running = false;
  bool failLoad = false;
  bool failSave = false;
  bool failRun = false;
  bool runReturnsNull = false;
  bool holdRun = false;
  int saveCalls = 0;
  int runCalls = 0;
  int cancelCalls = 0;
  String? lastPeerIdOverride;
  Completer<PhotoBackupSummary?>? holdCompleter;

  @override
  Stream<PhotoBackupProgress> get progressStream => _progress.stream;

  @override
  PhotoBackupProgress? get progress => progressValue;

  @override
  PhotoBackupSummary? get lastSummary => summary;

  @override
  bool get isRunning => running;

  @override
  Future<PhotoBackupConfig> loadConfig() async {
    if (failLoad) {
      throw StateError('config load failed');
    }
    return config;
  }

  @override
  Future<void> saveConfig(PhotoBackupConfig next) async {
    saveCalls++;
    if (failSave) {
      throw StateError('config save failed');
    }
    config = next;
  }

  @override
  Future<PhotoBackupSummary?> loadLastSummary() async => summary;

  @override
  Future<PhotoBackupSummary?> runBackup({
    bool manual = false,
    bool force = false,
    String? peerIdOverride,
  }) async {
    runCalls++;
    lastPeerIdOverride = peerIdOverride;
    if (failRun) {
      throw StateError('run failed');
    }
    if (runReturnsNull) {
      return null;
    }
    if (holdRun) {
      running = true;
      holdCompleter = Completer<PhotoBackupSummary?>();
      progressValue = const PhotoBackupProgress(
        running: true,
        totalFiles: 2,
        doneFiles: 1,
        uploaded: 1,
        bytesUploaded: 1024,
        totalBytes: 2048,
        currentFile: 'photo1.jpg',
      );
      _progress.add(progressValue!);
      final result = await holdCompleter!.future;
      running = false;
      return result;
    }
    return summary;
  }

  @override
  void cancel() {
    cancelCalls++;
  }

  void emitProgress(PhotoBackupProgress value) {
    progressValue = value;
    _progress.add(value);
  }
}

Future<void> _openDialog(
  WidgetTester tester,
  TestServices test,
  Widget dialog, {
  Size size = const Size(430, 1100),
}) async {
  tester.view.physicalSize = Size(size.width * 2.625, size.height * 2.625);
  tester.view.devicePixelRatio = 2.625;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    testApp(
      test,
      Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: ElevatedButton(
              onPressed: () {
                showDialog<void>(
                  context: context,
                  barrierDismissible: false,
                  builder: (_) => dialog,
                );
              },
              child: const Text('OPEN_DIALOG'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('OPEN_DIALOG'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _flush(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 300));
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 60)),
  );
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _waitFor(
  WidgetTester tester,
  Finder finder, {
  int attempts = 60,
}) async {
  for (var i = 0; i < attempts; i++) {
    if (finder.evaluate().isNotEmpty) {
      return;
    }
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  await tester.pump(const Duration(milliseconds: 100));
}

Future<void> _clearSnacks(WidgetTester tester) async {
  final messengerFinder = find.byType(ScaffoldMessenger);
  if (messengerFinder.evaluate().isNotEmpty) {
    tester
        .state<ScaffoldMessengerState>(messengerFinder.first)
        .clearSnackBars();
    await tester.pump();
  }
}

Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
  await _clearSnacks(tester);
  await tester.ensureVisible(finder);
  await tester.pump(const Duration(milliseconds: 100));
  await tester.tap(finder);
  await _flush(tester);
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  testWidgets('QuickShareDialog: приём, события, отправка, ошибки и QR-код', (
    tester,
  ) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async => null,
        );
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null),
    );
    final test = await createTestServices(tester, isWindows: true);
    final fake = _FakeQuickShare();
    try {
      await _openDialog(tester, test, QuickShareDialog(service: fake));

      // Приём: ошибки запуска (QuickShareException и общая).
      fake.openError = const QuickShareException('Сессия уже открыта');
      await _tapVisible(tester, find.text('Открыт для приёма · 5:00'));
      expect(find.text('Сессия уже открыта'), findsWidgets);
      fake.openError = StateError('bind failed');
      await _tapVisible(tester, find.text('Открыт для приёма · 5:00'));
      expect(find.textContaining('bind failed'), findsWidgets);
      fake.openError = null;

      // Успешный приём: QR, PIN, URL, mDNS-ошибка.
      await _tapVisible(tester, find.text('Открыт для приёма · 5:00'));
      expect(find.textContaining('Приём открыт ·'), findsOneWidget);
      expect(find.text('123456'), findsOneWidget);
      expect(find.text('http://192.168.1.5:48740/'), findsOneWidget);
      expect(find.textContaining('mDNS недоступен'), findsOneWidget);
      expect(find.text('Копировать PIN'), findsOneWidget);
      await _tapVisible(tester, find.text('Копировать PIN'));
      expect(find.text('PIN скопирован'), findsOneWidget);

      // События: прогресс, файл, текст, ошибка, закрытие по таймауту.
      fake.emit('progress', <String, dynamic>{
        'direction': 'receive',
        'name': 'a.jpg',
        'sentBytes': 50,
        'totalBytes': 100,
        'completedFiles': 1,
        'totalFiles': 2,
      });
      await tester.pump();
      expect(find.textContaining('Приём: a.jpg'), findsOneWidget);
      fake.emit('progress', <String, dynamic>{
        'direction': 'receive',
        'done': true,
      });
      await tester.pump();
      expect(find.textContaining('Приём: a.jpg'), findsNothing);
      fake.emit('fileReceived', <String, dynamic>{
        'name': 'photo.jpg',
        'size': 2048,
        'path': '/tmp/photo.jpg',
      });
      await tester.pump();
      expect(find.text('Полученные файлы (1)'), findsOneWidget);
      expect(find.text('photo.jpg'), findsOneWidget);
      fake.emit('textReceived', <String, dynamic>{'text': 'привет'});
      await tester.pump();
      expect(find.text('Полученный текст'), findsOneWidget);
      expect(find.text('привет'), findsOneWidget);
      fake.emit('error', <String, dynamic>{'message': 'Сеть недоступна'});
      await tester.pump();
      expect(find.text('Сеть недоступна'), findsWidgets);
      fake.emit('sessionClosed', <String, dynamic>{'reason': 'timeout'});
      await tester.pump();
      expect(
        find.text('Время приёма истекло — сессия закрыта.'),
        findsOneWidget,
      );
      expect(find.text('Открыт для приёма · 5:00'), findsOneWidget);

      // Повторный приём и остановка вручную.
      await _tapVisible(tester, find.text('Открыт для приёма · 5:00'));
      await _tapVisible(tester, find.text('Остановить'));
      expect(fake.closeCalls, greaterThanOrEqualTo(1));
      expect(find.text('Открыт для приёма · 5:00'), findsOneWidget);

      // Вкладка «Отправить».
      await _tapVisible(tester, find.text('Отправить').first);
      expect(find.text('Найти рядом'), findsOneWidget);

      // QR-сканер на Windows недоступен.
      await _tapVisible(tester, find.text('Сканировать QR'));
      expect(find.text('Сканер QR доступен на Android'), findsOneWidget);

      // Отправка без цели и неверный код.
      final sendButton = find.widgetWithText(FilledButton, 'Отправить');
      await _tapVisible(tester, sendButton);
      expect(
        find.text('Выберите устройство или вставьте код из QR'),
        findsOneWidget,
      );
      await tester.enterText(find.byType(TextField).at(0), 'просто текст');
      await _tapVisible(tester, find.byTooltip('Заполнить из кода'));
      expect(find.textContaining('Ожидается ссылка вида'), findsOneWidget);

      // Валидный код из QR заполняет цель и PIN.
      final code = buildQrPayload(
        host: '192.168.1.42',
        port: 48740,
        sessionId: 'sid-1',
        pin: '654321',
      );
      await tester.enterText(find.byType(TextField).at(0), code);
      await _tapVisible(tester, find.byTooltip('Заполнить из кода'));
      expect(find.text('Данные получателя заполнены'), findsOneWidget);
      expect(find.textContaining('Цель: 192.168.1.42:48740'), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField).at(1)).controller?.text,
        '654321',
      );

      // Поиск: пусто → уведомление; ошибка → текст ошибки; найденное устройство.
      await _tapVisible(tester, find.text('Найти рядом'));
      expect(
        find.text('Открытые для приёма устройства не найдены'),
        findsOneWidget,
      );
      fake.discoverError = StateError('mdns failure');
      await _tapVisible(tester, find.text('Найти рядом'));
      expect(find.textContaining('mdns failure'), findsOneWidget);
      fake.discoverError = null;
      fake.receivers = const <QuickShareReceiver>[
        QuickShareReceiver(
          sessionId: 'sid-2',
          name: 'Phone',
          platform: 'android',
          host: '192.168.1.77',
          port: 48741,
        ),
      ];
      await _tapVisible(tester, find.text('Найти рядом'));
      expect(find.text('Phone'), findsOneWidget);
      expect(find.text('android · 192.168.1.77:48741'), findsOneWidget);
      await _tapVisible(tester, find.text('Phone'));
      expect(find.textContaining('Цель: 192.168.1.77:48741'), findsOneWidget);

      // Валидация PIN и пустого содержимого.
      await tester.enterText(find.byType(TextField).at(1), '12');
      await _tapVisible(tester, sendButton);
      expect(find.text('Введите PIN из 6 цифр'), findsOneWidget);
      await tester.enterText(find.byType(TextField).at(1), '123456');
      await tester.enterText(find.byType(TextField).at(2), '   ');
      await _tapVisible(tester, sendButton);
      expect(find.text('Выберите файлы или введите текст'), findsOneWidget);

      // Успешная отправка текста.
      fake.sendResult = const QuickShareSendResult(
        sentFiles: <String>[],
        sentBytes: 0,
        sentText: true,
      );
      await tester.enterText(find.byType(TextField).at(2), 'hello');
      await _tapVisible(tester, sendButton);
      expect(find.textContaining('Отправлено (текст)'), findsOneWidget);
      expect(fake.sentTargets.last.sessionId, 'sid-2');
      expect(fake.sentTexts.last, 'hello');

      // Ошибки отправки: QuickShareException и общая.
      fake.sendError = const QuickShareException('Нет соединения');
      await tester.enterText(find.byType(TextField).at(2), 'again');
      await _tapVisible(tester, sendButton);
      expect(find.text('Нет соединения'), findsOneWidget);
      fake.sendError = StateError('socket closed');
      await tester.enterText(find.byType(TextField).at(2), 'again');
      await _tapVisible(tester, sendButton);
      expect(find.textContaining('socket closed'), findsOneWidget);
      fake.sendError = null;

      // Выбор файлов: без плагина FilePicker — понятное сообщение.
      await _tapVisible(tester, find.text('Выбрать файлы'));

      // Закрытие диалога и dispose с активной сессией.
      await tester.tap(find.text('Закрыть'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
    } finally {
      await disposeTestServices(tester, test);
    }
  });

  testWidgets(
    'QuickShareDialog: dispose закрывает приём у переданного сервиса',
    (tester) async {
      final test = await createTestServices(tester, isWindows: true);
      final fake = _FakeQuickShare();
      try {
        await _openDialog(tester, test, QuickShareDialog(service: fake));
        await _tapVisible(tester, find.text('Открыт для приёма · 5:00'));
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 100));
        expect(fake.closeCalls, greaterThanOrEqualTo(1));
      } finally {
        await disposeTestServices(tester, test);
      }
    },
  );

  testWidgets(
    'PhotoBackupDialog: настройки, ошибки сохранения/запуска, прогресс и отмена',
    (tester) async {
      final test = await createTestServices(tester, isWindows: true);
      final fake = _FakePhotoBackup(test);
      final key = base64Encode(List<int>.filled(32, 7));
      final device = await test.services.db.upsertPairedDevice(
        name: 'Phone',
        platform: 'android',
        publicKey: key,
        lastIp: '127.0.0.1',
      );
      final peerId = PhotoBackupService.peerIdForDevice(device);
      fake.config = PhotoBackupConfig(
        enabled: true,
        chargingOnly: false,
        wifiOnly: true,
        targetPeerId: peerId,
        includePhotos: true,
        includeScreenshots: false,
        includeVideos: true,
      );
      final summary = PhotoBackupSummary(
        startedAt: DateTime.utc(2026, 12, 27, 12),
        finishedAt: DateTime.utc(2026, 12, 27, 12, 5),
        uploaded: 3,
        skipped: 1,
        failed: 0,
        bytesUploaded: 2048,
        totalBytes: 4096,
        targetPeerName: 'Phone',
      );
      fake.summary = summary;
      try {
        await _openDialog(tester, test, PhotoBackupDialog(service: fake));
        await _flush(tester);
        expect(find.text('Фото-бэкап Android → ПК'), findsOneWidget);
        expect(
          find.textContaining('Фото-бэкап настраивается на Android-устройстве'),
          findsOneWidget,
        );
        expect(find.text('Последний бэкап'), findsOneWidget);
        expect(find.text('Загружено: 3'), findsOneWidget);
        expect(find.text('Целевой ПК: Phone'), findsOneWidget);
        expect(find.textContaining('Phone ·'), findsOneWidget);

        // Переключение настроек сохраняет конфигурацию.
        await _tapVisible(tester, find.text('Автоматический фото-бэкап'));
        expect(fake.config.enabled, isFalse);
        await _tapVisible(tester, find.text('Только по Wi-Fi'));
        expect(fake.config.wifiOnly, isFalse);
        await _tapVisible(tester, find.text('Только при зарядке'));
        expect(fake.config.chargingOnly, isTrue);
        await _tapVisible(tester, find.text('Скриншоты'));
        expect(fake.config.includeScreenshots, isTrue);
        await _tapVisible(tester, find.text('Фото'));
        expect(fake.config.includePhotos, isFalse);
        await _tapVisible(tester, find.text('Видео'));
        expect(fake.config.includeVideos, isFalse);
        expect(fake.saveCalls, greaterThanOrEqualTo(6));

        // Ошибка сохранения: откат значения и snackbar.
        fake.failSave = true;
        await _tapVisible(tester, find.text('Только по Wi-Fi'));
        expect(
          find.textContaining('Не удалось сохранить настройки фото-бэкапа'),
          findsOneWidget,
        );
        expect(fake.config.wifiOnly, isFalse);
        fake.failSave = false;

        // Запуск: успешный отчёт.
        final runButton = find.widgetWithText(FilledButton, 'Запустить сейчас');
        await _tapVisible(tester, runButton);
        expect(find.textContaining('Фото-бэкап завершён'), findsOneWidget);
        expect(fake.runCalls, 1);
        expect(fake.lastPeerIdOverride, isNotEmpty);

        // Отчёт с ошибкой.
        fake.summary = PhotoBackupSummary(
          startedAt: summary.startedAt,
          finishedAt: summary.finishedAt,
          uploaded: 0,
          skipped: 0,
          failed: 1,
          bytesUploaded: 0,
          totalBytes: 0,
          error: 'нет связи с ПК',
        );
        await _tapVisible(tester, runButton);
        expect(
          find.textContaining('Фото-бэкап: нет связи с ПК'),
          findsOneWidget,
        );
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('нет связи с ПК'), findsOneWidget);

        // Уже выполняется.
        fake.runReturnsNull = true;
        await _tapVisible(tester, runButton);
        expect(find.text('Фото-бэкап уже выполняется'), findsOneWidget);
        fake.runReturnsNull = false;

        // Исключение при запуске.
        fake.failRun = true;
        await _tapVisible(tester, runButton);
        expect(
          find.textContaining('Не удалось выполнить фото-бэкап'),
          findsOneWidget,
        );
        fake.failRun = false;

        // Долгий запуск: карточка прогресса и отмена.
        fake.holdRun = true;
        await _tapVisible(tester, runButton);
        expect(find.text('Фото-бэкап выполняется'), findsOneWidget);
        expect(find.textContaining('1 из 2'), findsWidgets);
        expect(find.text('Остановить'), findsOneWidget);
        await _tapVisible(tester, find.text('Остановить'));
        expect(fake.cancelCalls, 1);
        expect(
          find.text('Фото-бэкап будет остановлен после текущего файла'),
          findsOneWidget,
        );
        fake.holdCompleter?.complete(null);
        await _flush(tester);
        fake.holdRun = false;
        fake.emitProgress(
          const PhotoBackupProgress(running: false, uploaded: 2, totalFiles: 2),
        );
        await _flush(tester);
        expect(find.text('Запустить сейчас'), findsOneWidget);

        // Пустой прогресс без текущего файла (форматирование).
        await tester.pump(const Duration(milliseconds: 100));
        fake.progressValue = const PhotoBackupProgress(
          running: true,
          totalFiles: 0,
          doneFiles: 0,
        );
        await tester.pumpWidget(const SizedBox.shrink());
        expect(tester.takeException(), isNull);
      } finally {
        await disposeTestServices(tester, test);
      }
    },
  );

  testWidgets('PhotoBackupDialog: ошибка загрузки настроек и повтор', (
    tester,
  ) async {
    final test = await createTestServices(tester, isWindows: true);
    final fake = _FakePhotoBackup(test)..failLoad = true;
    try {
      await _openDialog(tester, test, PhotoBackupDialog(service: fake));
      await _flush(tester);
      expect(
        find.textContaining('Не удалось загрузить настройки фото-бэкапа'),
        findsOneWidget,
      );
      expect(find.text('Повторить'), findsOneWidget);
      fake.failLoad = false;
      await tester.tap(find.text('Повторить'));
      await _flush(tester);
      expect(find.text('Автоматический фото-бэкап'), findsOneWidget);
      expect(
        find.text('Последний фото-бэкап ещё не выполнялся.'),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    } finally {
      await disposeTestServices(tester, test);
    }
  });

  testWidgets(
    'TrashDialog: версии, предпросмотр текста/изображения, восстановление и ретенция',
    (tester) async {
      final test = await createTestServices(tester, isWindows: true);
      final root = test.tempDir;
      final trash = Directory(p.join(root.path, '.lansync_trash'));
      Future<File> seed(String rel, String content) async {
        final file = File(p.join(trash.path, rel));
        await file.parent.create(recursive: true);
        await file.writeAsString(content);
        return file;
      }

      try {
        final expired = (await tester.runAsync(() async {
          await seed('1700000000000/docs/report.txt', 'первая версия');
          await seed('1700000001000/docs/report.txt', 'вторая версия');
          await seed(
            '1700000002000/photo.jpg',
            String.fromCharCodes(<int>[0xFF, 0xD8, 0xFF, 0x00, 0x01]),
          );
          await seed('legacy.bin', String.fromCharCodes(<int>[1, 2, 3]));
          final expiredFile = await seed('expired.txt', 'устаревшая версия');
          await expiredFile.setLastModified(
            DateTime.now().subtract(const Duration(days: 40)),
          );
          return expiredFile;
        }))!;
        await test.services.db.updateSettings(
          const AppSettingsCompanion(trashRetentionDays: Value(14)),
        );

        await _openDialog(tester, test, const TrashDialog());
        await _waitFor(tester, find.textContaining('Версий:'));
        expect(
          find.text('Машина времени: версии файлов (.lansync_trash)'),
          findsOneWidget,
        );
        expect(find.textContaining('Версий:'), findsWidgets);
        expect(find.text('legacy.bin'), findsOneWidget);
        expect(find.text('expired.txt'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.text('report.txt'),
          120,
          scrollable: find.byType(Scrollable).last,
        );
        await _flush(tester);
        expect(find.text('report.txt'), findsOneWidget);

        // Раскрываем группу report.txt — две версии.
        await _tapVisible(tester, find.text('report.txt'));
        await _waitFor(tester, find.textContaining('Версия от'));
        expect(find.textContaining('Версия от'), findsNWidgets(2));
        expect(find.byTooltip('Предпросмотр'), findsWidgets);

        // Предпросмотр текстовой версии.
        await _tapVisible(tester, find.byTooltip('Предпросмотр').first);
        await _waitFor(tester, find.text('вторая версия'));
        expect(find.text('вторая версия'), findsOneWidget);
        expect(find.textContaining('docs/report.txt'), findsWidgets);
        await tester.tap(find.text('Закрыть').last);
        await tester.pump(const Duration(milliseconds: 300));
        await _tapVisible(tester, find.text('report.txt'));

        // Предпросмотр изображения (битый файл → errorBuilder).
        await tester.scrollUntilVisible(
          find.text('photo.jpg'),
          -120,
          scrollable: find.byType(Scrollable).last,
        );
        await _flush(tester);
        await _tapVisible(tester, find.text('photo.jpg'));
        await _waitFor(tester, find.byTooltip('Предпросмотр'));
        await _tapVisible(tester, find.byTooltip('Предпросмотр').first);
        await _waitFor(tester, find.text('Не удалось отобразить изображение'));
        expect(find.text('Не удалось отобразить изображение'), findsOneWidget);
        await tester.tap(find.text('Закрыть').last);
        await tester.pump(const Duration(milliseconds: 300));
        await _tapVisible(tester, find.text('photo.jpg').first);

        // Восстановление последней версии report.txt.
        await tester.scrollUntilVisible(
          find.text('report.txt').first,
          120,
          scrollable: find.byType(Scrollable).last,
        );
        await _flush(tester);
        await _tapVisible(tester, find.text('report.txt').first);
        await _waitFor(tester, find.widgetWithText(OutlinedButton, 'Вернуть'));
        final restoreButtons = find.widgetWithText(OutlinedButton, 'Вернуть');
        expect(restoreButtons, findsWidgets);
        await _tapVisible(tester, restoreButtons.first);
        await _waitFor(tester, find.textContaining('Файл восстановлен'));
        final restoredContent = await tester.runAsync(
          () => File(p.join(root.path, 'docs', 'report.txt')).readAsString(),
        );
        expect(restoredContent, 'вторая версия');
        expect(find.textContaining('Файл восстановлен'), findsOneWidget);

        // Смена срока хранения: очищает устаревшую версию и сохраняет настройку.
        await tester.tap(find.byType(DropdownButton<int>));
        await tester.pump(const Duration(milliseconds: 200));
        await tester.tap(find.text('7 дн.').last);
        await _waitFor(tester, find.textContaining('Срок хранения: 7 дн.'));
        final settings = await test.services.db.getSettings();
        expect(settings.trashRetentionDays, 7);
        final expiredExists = await tester.runAsync(() => expired.exists());
        expect(expiredExists, isFalse);
        expect(
          find.textContaining('Срок хранения: 7 дн. Удалено старых версий: 1'),
          findsOneWidget,
        );

        // Повторная загрузка и закрытие.
        await _tapVisible(tester, find.text('Обновить'));
        await tester.tap(find.text('Закрыть').last);
        await tester.pump(const Duration(milliseconds: 300));
        await _clearSnacks(tester);
        // Фоновый syncNow после восстановления опрашивает discovery до таймаута:
        // прокручиваем fake-таймеры и реальное время, чтобы он завершился.
        for (var i = 0; i < 60; i++) {
          await tester.pump(const Duration(milliseconds: 250));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)),
          );
        }
        await tester.runAsync(() async {
          await test.services.engine.dispose();
          await Future<void>.delayed(const Duration(milliseconds: 100));
        });
        await tester.pump();
        expect(tester.takeException(), isNull);
      } finally {
        await disposeTestServices(tester, test);
      }
    },
  );

  testWidgets('TrashDialog: пустая корзина', (tester) async {
    final test = await createTestServices(tester, isWindows: true);
    try {
      final emptyDir = Directory(p.join(test.tempDir.path, '.lansync_trash'));
      await tester.runAsync(() async {
        if (await emptyDir.exists()) {
          await emptyDir.delete(recursive: true);
        }
      });
      await _openDialog(tester, test, const TrashDialog());
      await _waitFor(tester, find.text('Корзина пуста'));
      expect(find.text('Корзина пуста'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    } finally {
      await disposeTestServices(tester, test);
    }
  });

  testWidgets(
    'DiagnosticsDialog: отчёт, самовосстановление, копирование и повтор',
    (tester) async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            SystemChannels.platform,
            (call) async => null,
          );
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null),
      );
      final test = await createTestServices(
        tester,
        isWindows: true,
        seedVault: true,
      );
      try {
        await _openDialog(tester, test, const DiagnosticsDialog());
        await _waitFor(tester, find.textContaining('Проверено:'));
        expect(find.text('Диагностика и здоровье'), findsOneWidget);
        expect(find.text('Повторить'), findsWidgets);
        expect(find.text('Самовосстановление'), findsOneWidget);
        expect(find.text('Копировать отчёт'), findsOneWidget);
        expect(find.textContaining('Проверено:'), findsOneWidget);
        expect(find.textContaining('В порядке:'), findsWidgets);

        await _tapVisible(tester, find.text('Копировать отчёт'));
        expect(find.text('Отчёт скопирован в буфер обмена.'), findsOneWidget);

        await _tapVisible(tester, find.text('Самовосстановление'));
        await _waitFor(tester, find.textContaining('Самовосстановление:'));
        expect(find.textContaining('Самовосстановление:'), findsOneWidget);
        await _waitFor(tester, find.textContaining('Проверено:'));

        await _tapVisible(tester, find.text('Повторить').last);
        await _waitFor(tester, find.textContaining('Проверено:'));
        await tester.tap(find.text('Закрыть'));
        await tester.pump(const Duration(milliseconds: 300));
        await _clearSnacks(tester);
        await tester.pump(const Duration(seconds: 5));
        expect(tester.takeException(), isNull);
      } finally {
        await disposeTestServices(tester, test);
      }
    },
  );
}
