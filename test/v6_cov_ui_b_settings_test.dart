import 'dart:async';
import 'dart:io';

// ignore: depend_on_referenced_packages
import 'package:cross_file/cross_file.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/models/enums.dart';
import 'package:lan_sync/core/updates/update_service.dart';
import 'package:lan_sync/network/transport/transfer_tuning.dart';
import 'package:lan_sync/ui/l10n_ui.dart';
import 'package:lan_sync/ui/providers.dart';
import 'package:lan_sync/ui/settings/backup_chain_dialog.dart';
import 'package:lan_sync/ui/settings/backup_schedule_section.dart';
import 'package:lan_sync/ui/settings/backup_targets_dialog.dart';
import 'package:lan_sync/ui/settings/categories_screen.dart';
import 'package:lan_sync/ui/settings/reliability_sections.dart';
import 'package:lan_sync/ui/settings/trash_dialog.dart';
import 'package:lan_sync/ui/settings/update_section.dart';
import 'package:lan_sync/ui/theme.dart';

import 'helpers/test_services.dart';

Future<void> _settle(WidgetTester tester, {int rounds = 4}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _until(
  WidgetTester tester,
  bool Function() condition, {
  int maxRounds = 180,
}) async {
  for (var i = 0; i < maxRounds && !condition(); i++) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  if (condition()) {
    await tester.pump(const Duration(milliseconds: 220));
  }
}

Future<void> _tap(
  WidgetTester tester,
  Finder finder, {
  bool settle = true,
}) async {
  await tester.ensureVisible(finder);
  await tester.pump(const Duration(milliseconds: 80));
  await tester.tap(finder);
  if (settle) {
    await _settle(tester);
  } else {
    await tester.pump(const Duration(milliseconds: 250));
  }
}

Future<void> _pump(
  WidgetTester tester,
  TestServices test,
  Widget child, {
  Size size = const Size(2200, 5200),
  bool scroll = false,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final content = scroll
      ? SingleChildScrollView(padding: const EdgeInsets.all(12), child: child)
      : child;
  await tester.pumpWidget(
    testApp(test, Scaffold(body: SafeArea(child: content))),
  );
  await _settle(tester);
  expect(tester.takeException(), isNull);
}

final class _FakePlatformFile extends PlatformFile {
  _FakePlatformFile({
    required String name,
    Uint8List? bytes,
    String? path,
    int? syncLength,
  }) : _name = name,
       _bytes = bytes,
       _path = path,
       _syncLength = syncLength;

  final String _name;
  final Uint8List? _bytes;
  final String? _path;
  final int? _syncLength;

  @override
  String get name => _name;

  @override
  Uri get uri => Uri.file(_path ?? _name);

  @override
  String? get path => _path;

  @override
  XFile get xFile => XFile(_path ?? _name);

  @override
  int? lengthSync() => _syncLength ?? _bytes?.length;

  @override
  Future<int?> length() async => _syncLength ?? _bytes?.length;

  @override
  Future<Uint8List> readAsBytes() async {
    if (_bytes != null) {
      return _bytes;
    }
    if (_path != null) {
      return File(_path).readAsBytes();
    }
    return Uint8List(0);
  }

  @override
  Stream<Uint8List> readAsByteStream() => const Stream<Uint8List>.empty();
}

class _FakePicker extends FilePickerPlatform {
  PlatformFile? nextFile;
  Uri? nextDirectory;
  Uri? nextSaveUri;
  Object? error;
  int pickCalls = 0;
  int dirCalls = 0;
  int saveCalls = 0;
  String? lastSaveName;
  Uint8List? lastSaveBytes;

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
    pickCalls++;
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
    dirCalls++;
    if (error != null) {
      throw error!;
    }
    return nextDirectory;
  }

  @override
  Future<Uri?> saveFile({
    required String fileName,
    required Uint8List bytes,
    required String mimeType,
    String? dialogTitle,
    String? initialDirectory,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileSaving,
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    saveCalls++;
    if (error != null) {
      throw error!;
    }
    lastSaveName = fileName;
    lastSaveBytes = bytes;
    return nextSaveUri;
  }
}

_FakePicker _installPicker() {
  final old = FilePickerPlatform.instance;
  final picker = _FakePicker();
  FilePickerPlatform.instance = picker;
  addTearDown(() => FilePickerPlatform.instance = old);
  return picker;
}

Future<void> _installPlatform() async {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
}

AppServices _cloneServices(TestServices test, {UpdateService? update}) {
  final base = test.services;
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
    diagnostics: base.diagnostics,
    healthCheck: base.healthCheck,
    update: update ?? base.update,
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
    deviceRegistry: base.deviceRegistry,
    cloudMode: base.cloudMode,
    transferRouter: base.transferRouter,
    incrementalBackup: base.incrementalBackup,
    mediaGallery: base.mediaGallery,
    videoCall: base.videoCall,
    backgroundResume: base.backgroundResume,
  );
}

Widget _appWithServices(TestServices test, AppServices services, Widget child) {
  return ProviderScope(
    overrides: [appServicesProvider.overrideWithValue(services)],
    child: MaterialApp(
      locale: const Locale('ru'),
      supportedLocales: const <Locale>[Locale('ru'), Locale('en')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: buildLanSyncTheme(Brightness.light),
      home: Scaffold(body: SafeArea(child: child)),
    ),
  );
}

UpdateInfo _updateInfo({bool signed = true}) {
  return UpdateInfo(
    version: '9.9.9',
    build: 99,
    notes: 'Новые функции',
    releasedAt: DateTime.utc(2026, 12, 30),
    androidAsset: const UpdateAsset(
      name: 'app.apk',
      downloadUrl: 'https://example.com/app.apk',
      size: 1024,
      sha256: 'abc',
    ),
    windowsAsset: const UpdateAsset(
      name: 'app.zip',
      downloadUrl: 'https://example.com/app.zip',
      size: 1024,
      sha256: 'abc',
    ),
    manifestSigned: signed,
  );
}

class _FakeUpdateService extends UpdateService {
  _FakeUpdateService({
    required super.db,
    required super.crypto,
    required super.isAndroidOverride,
    required super.isWindowsOverride,
    required this.base,
  });

  final AppServices base;
  final StreamController<UpdateState> _controller =
      StreamController<UpdateState>.broadcast();
  UpdateState _fakeState = const UpdateState();
  final List<String> calls = <String>[];
  UpdateState autoResult = const UpdateState();
  UpdateState checkResult = const UpdateState();
  UpdateState downloadResult = const UpdateState();
  UpdateState rollbackResult = const UpdateState();

  void emit(UpdateState next) {
    _fakeState = next;
    if (!_controller.isClosed) {
      _controller.add(next);
    }
  }

  @override
  UpdateState get state => _fakeState;

  @override
  Stream<UpdateState> get stateStream => _controller.stream;

  Future<void> close() => _controller.close();

  @override
  Future<void> maybeAutoCheck() async {
    calls.add('maybeAutoCheck');
  }

  @override
  Future<UpdateState> autoUpdate() async {
    calls.add('autoUpdate');
    emit(autoResult);
    return _fakeState;
  }

  @override
  Future<UpdateState> checkForUpdates() async {
    calls.add('checkForUpdates');
    if (checkResult != const UpdateState()) {
      emit(checkResult);
    }
    return _fakeState;
  }

  @override
  Future<UpdateState> downloadLatest() async {
    calls.add('downloadLatest');
    if (downloadResult != const UpdateState()) {
      emit(downloadResult);
    }
    return _fakeState;
  }

  @override
  Future<UpdateState> prepareRollback() async {
    calls.add('prepareRollback');
    if (rollbackResult != const UpdateState()) {
      emit(rollbackResult);
    }
    return _fakeState;
  }

  @override
  Future<UpdateState> installDownloaded({
    Future<void> Function()? beforeExit,
  }) async {
    calls.add('installDownloaded');
    if (beforeExit != null) {
      await beforeExit();
    }
    return _fakeState;
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  testWidgets('CategoriesScreen (Windows): режимы, папки, лимиты и корзина', (
    tester,
  ) async {
    final test = await createTestServices(
      tester,
      isWindows: true,
      isAndroid: false,
    );
    try {
      await _installPlatform();
      final picker = _installPicker();
      late Directory tempDir;
      await tester.runAsync(() async {
        tempDir = await Directory.systemTemp.createTemp('v6_categories_');
      });
      addTearDown(() async {
        try {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        } catch (_) {}
      });
      await _pump(tester, test, const CategoriesScreen());
      expect(find.text('Режим сканирования и корневая папка'), findsOneWidget);
      expect(find.text('Корневая папка ПК'), findsOneWidget);
      expect(find.text('Категории и направления'), findsOneWidget);
      expect(find.text('Политика удаления и корзина версий'), findsOneWidget);
      expect(find.text('Ignore-список (фильтры исключений)'), findsOneWidget);
      expect(find.text('Пороговые значения и лимиты'), findsOneWidget);

      await _tap(tester, find.text('Выборочно'));
      expect(
        await tester.runAsync(() => test.services.scanner.loadScanMode()),
        ScanMode.selective,
      );
      await _tap(tester, find.text('По умолчанию (Всё)'));
      expect(
        await tester.runAsync(() => test.services.scanner.loadScanMode()),
        ScanMode.defaultAll,
      );

      // Корневая папка.
      picker.error = StateError('dir boom');
      await _tap(tester, find.text('Выбрать папку…'));
      expect(find.textContaining('Не удалось выбрать папку'), findsOneWidget);
      picker.error = null;
      picker.nextDirectory = Uri.directory(tempDir.path);
      await _tap(tester, find.text('Выбрать папку…'));
      await _settle(tester);
      expect(
        find.textContaining('Корневая папка ПК сохранена'),
        findsOneWidget,
      );
      expect(
        await tester.runAsync(
          () => test.services.db.getKv(KvKeys.rootFolderPath),
        ),
        startsWith(tempDir.path),
      );
      await _tap(tester, find.text('Раскладывать файлы по датам [ГГГГ]/[ММ]'));
      expect(
        await tester.runAsync(
          () => test.services.db.getKv(KvKeys.layoutByDate),
        ),
        'false',
      );
      await _tap(tester, find.text('Раскладывать файлы по датам [ГГГГ]/[ММ]'));

      // Категории и направления.
      await _tap(tester, find.text(FileCategory.photos.label).first);
      await _settle(tester);
      final firstDir = find.byType(SegmentedButton<SyncDirection>).first;
      await _tap(
        tester,
        find.descendant(of: firstDir, matching: find.text('ПК → Телефон')),
      );
      await _settle(tester);
      final rules = await tester.runAsync(() => test.services.db.getRules());
      expect(
        rules!.any(
          (rule) =>
              rule.category == FileCategory.photos.name &&
              rule.direction == SyncDirection.pcToPhone.name,
        ),
        isTrue,
      );
      await _tap(tester, find.text('Синхронизировать удаления'));
      await _settle(tester);
      final rules2 = await tester.runAsync(() => test.services.db.getRules());
      expect(
        rules2!
            .where(
              (rule) =>
                  rule.category != FileCategory.contacts.name &&
                  rule.category != FileCategory.passwords.name,
            )
            .every((rule) => rule.syncDeletions),
        isTrue,
      );
      await _tap(tester, find.text('Синхронизировать удаления'));

      // Корзина.
      await _tap(tester, find.text('Открыть корзину версий (.lansync_trash)'));
      await _until(
        tester,
        () => find.byType(TrashDialog).evaluate().isNotEmpty,
      );
      await _settle(tester, rounds: 4);
      await _tap(tester, find.text('Закрыть').last);
      await _until(tester, () => find.byType(TrashDialog).evaluate().isEmpty);

      // Ignore-паттерн.
      final patternField = find.byType(TextField).first;
      await tester.enterText(patternField, '*.bak');
      await _tap(tester, find.text('Добавить'));
      await _until(tester, () => find.text('*.bak').evaluate().isNotEmpty);
      expect(
        find.textContaining('Шаблон добавлен в Ignore-список'),
        findsOneWidget,
      );
      final addedTile = find.ancestor(
        of: find.text('*.bak').first,
        matching: find.byType(ListTile),
      );
      await _tap(
        tester,
        find.descendant(
          of: addedTile,
          matching: find.byTooltip('Удалить шаблон'),
        ),
      );
      await _settle(tester, rounds: 4);

      // Произвольная папка.
      picker.error = StateError('folder boom');
      await _tap(tester, find.text('Добавить папку…'));
      expect(find.textContaining('Не удалось добавить папку'), findsOneWidget);
      picker.error = null;
      picker.nextDirectory = Uri.directory(tempDir.path);
      await _tap(tester, find.text('Добавить папку…'));
      await _until(
        tester,
        () => find.text('Параметры папки').evaluate().isNotEmpty,
      );
      await _tap(tester, find.byType(DropdownButtonFormField<FileCategory>));
      await _tap(tester, find.text(FileCategory.videos.label).last);
      final subField = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      await tester.enterText(subField, 'Incoming');
      await _tap(
        tester,
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Добавить'),
        ),
      );
      await _settle(tester, rounds: 5);
      expect(find.textContaining('Папка добавлена'), findsOneWidget);
      expect(find.textContaining('Incoming'), findsWidgets);
      await _tap(tester, find.byType(DropdownButton<SyncDirection>).last);
      await _tap(tester, find.text(SyncDirection.bidirectional.label).last);
      await _settle(tester, rounds: 3);
      await _tap(tester, find.byTooltip('Удалить папку из синхронизации').last);
      await _settle(tester, rounds: 4);

      // Лимиты.
      Future<void> chooseInt(int index, String label) async {
        await _tap(tester, find.byType(DropdownButton<int>).at(index));
        await _settle(tester, rounds: 2);
        await _tap(tester, find.text(label).last);
        await _settle(tester, rounds: 2);
      }

      await chooseInt(0, '50%');
      await chooseInt(1, '8 ГБ (8192 МБ)');
      await chooseInt(2, '10 МБ/с');
      await chooseInt(3, '30 дней');
      await chooseInt(4, '60 секунд');
      await chooseInt(5, '5 минут');
      final settings = await tester.runAsync(
        () => test.services.db.getSettings(),
      );
      expect(settings?.batteryThreshold, 50);
      expect(settings?.diskSpaceThresholdMb, 8192);
      expect(settings?.bandwidthLimitMbPerSec, 10);
      expect(settings?.trashRetentionDays, 30);
      expect(settings?.clipboardAutoClearSeconds, 60);
      expect(test.services.auth.lockTimeoutMinutes, 5);
      await _tap(tester, find.text('Синхронизировать видео только на зарядке'));
      await _settle(tester);
      expect(
        (await tester.runAsync(() => test.services.db.getSettings()))
            ?.syncVideoOnlyWhileCharging,
        isTrue,
      );
      expect(tester.takeException(), isNull);
    } finally {
      await disposeTestServices(tester, test);
    }
  });

  testWidgets('BackupScheduleSection: проверка копии, время и дни', (
    tester,
  ) async {
    final test = await createTestServices(
      tester,
      isWindows: true,
      isAndroid: false,
    );
    try {
      await _installPlatform();
      final picker = _installPicker();
      final backupResult = await tester.runAsync(
        () => test.services.backup.createBackup(passphrase: 'BackupPass123!'),
      );
      await _pump(
        tester,
        test,
        const BackupScheduleSection(),
        size: const Size(2200, 5200),
        scroll: true,
      );
      await _until(
        tester,
        () => find.text('Хранилища 3-2-1').evaluate().isNotEmpty,
      );
      await _settle(tester, rounds: 4);
      expect(find.text('Расписание резервного копирования'), findsOneWidget);
      await _tap(
        tester,
        find.text('Автоматическое резервное копирование по расписанию'),
      );
      await _settle(tester, rounds: 3);
      for (final day in <String>['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Вс']) {
        await _tap(tester, find.text(day));
        await _settle(tester, rounds: 2);
      }
      expect(find.text('Выберите хотя бы один день недели.'), findsOneWidget);

      // Время: открыть и отменить, затем подтвердить.
      await _tap(tester, find.text('Изменить'));
      await _until(
        tester,
        () => find.byType(TimePickerDialog).evaluate().isNotEmpty,
      );
      if (find.text('Отмена').evaluate().isNotEmpty) {
        await tester.tap(find.text('Отмена').last);
      } else {
        await tester.tap(find.byTooltip('Закрыть').last);
      }
      await _settle(tester, rounds: 2);
      await _tap(tester, find.text('Изменить'));
      await _until(
        tester,
        () => find.byType(TimePickerDialog).evaluate().isNotEmpty,
      );
      if (find.text('ОК').evaluate().isNotEmpty) {
        await tester.tap(find.text('ОК').last);
      } else if (find.text('Отмена').evaluate().isNotEmpty) {
        await tester.tap(find.text('Отмена').last);
      }
      await _settle(tester, rounds: 3);

      // Проверка резервной копии.
      picker.error = StateError('pick boom');
      await _tap(tester, find.text('Проверить резервную копию'));
      await _settle(tester, rounds: 3);
      expect(find.textContaining('Не удалось выбрать файл'), findsOneWidget);
      picker.error = null;
      picker.nextFile = null;
      await _tap(tester, find.text('Проверить резервную копию'));
      picker.nextFile = _FakePlatformFile(
        name: backupResult!.fileName,
        path: backupResult.primaryPath,
        bytes: Uint8List(0),
      );
      await _tap(tester, find.text('Проверить резервную копию'));
      await _until(
        tester,
        () => find.text('Проверка резервной копии').evaluate().isNotEmpty,
      );
      await tester.tap(find.text('Проверить').last);
      await _settle(tester, rounds: 2);
      expect(
        find.text('Введите парольную фразу от резервной копии.'),
        findsOneWidget,
      );
      final verifyField = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      await tester.enterText(verifyField, 'WrongPass123!');
      final verifyDialog = find.byType(AlertDialog);
      await _tap(
        tester,
        find.descendant(
          of: verifyDialog,
          matching: find.byTooltip('Показать фразу'),
        ),
      );
      await _tap(
        tester,
        find.descendant(
          of: verifyDialog,
          matching: find.byTooltip('Скрыть фразу'),
        ),
      );
      await tester.tap(find.text('Проверить').last);
      await _settle(tester, rounds: 5);
      expect(find.text('Проверка резервной копии'), findsOneWidget);
      await tester.enterText(verifyField, 'BackupPass123!');
      await tester.tap(find.text('Проверить').last);
      await _until(
        tester,
        () => find
            .textContaining('Резервная копия корректна')
            .evaluate()
            .isNotEmpty,
      );
      expect(find.textContaining('Резервная копия корректна'), findsOneWidget);
      expect(find.textContaining('Версия формата'), findsOneWidget);
      await tester.tap(find.text('Закрыть').last);
      await _settle(tester, rounds: 2);
      expect(tester.takeException(), isNull);
    } finally {
      await disposeTestServices(tester, test);
    }
  });

  testWidgets('ReliabilitySection: профиль, аудит, бэкапы 3-2-1 и отчёты', (
    tester,
  ) async {
    final test = await createTestServices(
      tester,
      isWindows: true,
      isAndroid: false,
    );
    try {
      await _installPlatform();
      tester.platformDispatcher.textScaleFactorTestValue = 0.75;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final picker = _installPicker();
      late Directory tempDir;
      await tester.runAsync(() async {
        tempDir = await Directory.systemTemp.createTemp('v6_reliability_');
        await test.services.crashReporting.setEnabled(true);
        await test.services.crashReporting.capture(
          StateError('test crash'),
          StackTrace.current,
        );
      });
      addTearDown(() async {
        try {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        } catch (_) {}
      });
      await _pump(
        tester,
        test,
        const ReliabilitySection(),
        size: const Size(2200, 7000),
        scroll: true,
      );
      await _until(
        tester,
        () => find.textContaining('База данных:').evaluate().isNotEmpty,
      );
      await _settle(tester, rounds: 3);

      await _tap(
        tester,
        find.byType(DropdownButtonFormField<TransportProfile>),
      );
      await _settle(tester, rounds: 2);
      await _tap(tester, find.textContaining('Максимум').last);
      await _settle(tester, rounds: 3);
      expect(
        find.textContaining('Профиль скорости «Максимум»'),
        findsOneWidget,
      );

      await _tap(tester, find.text('Аудит безопасности'));
      await _until(
        tester,
        () =>
            find.text('Аудит безопасности и надёжности').evaluate().isNotEmpty,
      );
      expect(find.textContaining('Оценка:'), findsOneWidget);
      await tester.tap(find.text('Закрыть').last);
      await _settle(tester, rounds: 2);

      await _tap(tester, find.text('Самовосстановление'));
      await _settle(tester, rounds: 5);
      expect(find.textContaining('Самовосстановление:'), findsWidgets);

      // Диалог бэкапов 3-2-1.
      await _tap(tester, find.text('Резервные копии 3-2-1'));
      await _until(
        tester,
        () => find.text('Резервные копии 3-2-1').evaluate().length > 1,
      );
      await _settle(tester, rounds: 4);
      picker.error = StateError('dir boom');
      await _tap(tester, find.byTooltip('Выбрать папку').first);
      await _settle(tester, rounds: 3);
      expect(find.textContaining('Не удалось выбрать папку'), findsOneWidget);
      picker.error = null;
      picker.nextDirectory = Uri.directory(tempDir.path);
      await _tap(tester, find.byTooltip('Выбрать папку').first);
      await _tap(tester, find.byTooltip('Выбрать папку').last);
      picker.nextDirectory = Uri.parse('content://test/path%20name');
      await _tap(tester, find.byTooltip('Выбрать папку').last);
      await _tap(tester, find.byType(DropdownButton<int>));
      await _tap(tester, find.text('10').last);
      await _tap(tester, find.text('Сохранить настройки'));
      await _settle(tester, rounds: 3);

      // Создание копии: отмена и успех.
      await _tap(tester, find.text('Создать копию'));
      await _until(
        tester,
        () => find.text('Создание резервной копии 3-2-1').evaluate().isNotEmpty,
      );
      await tester.tap(find.text('Отмена').last);
      await _settle(tester, rounds: 2);
      await _tap(tester, find.text('Создать копию'));
      await _until(
        tester,
        () => find.text('Создание резервной копии 3-2-1').evaluate().isNotEmpty,
      );
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog).last,
          matching: find.byType(TextField),
        ),
        'BackupPass123!',
      );
      await tester.tap(find.text('Создать').last);
      await _until(
        tester,
        () => find
            .textContaining('Резервная копия создана')
            .evaluate()
            .isNotEmpty,
        maxRounds: 350,
      );
      await _settle(tester, rounds: 4);
      expect(find.textContaining('Резервная копия создана'), findsOneWidget);
      expect(find.byTooltip('Восстановить'), findsWidgets);

      // Восстановление: отмена, отмена ввода фразы, ошибка фразы.
      await _tap(tester, find.byTooltip('Восстановить').first);
      await _until(
        tester,
        () => find.text('Восстановить данные из копии?').evaluate().isNotEmpty,
      );
      await tester.tap(find.text('Отмена').last);
      await _settle(tester, rounds: 2);
      await _tap(tester, find.byTooltip('Восстановить').first);
      await _until(
        tester,
        () => find.text('Восстановить данные из копии?').evaluate().isNotEmpty,
      );
      await tester.tap(find.text('Восстановить').last);
      await _until(
        tester,
        () =>
            find.text('Парольная фраза резервной копии').evaluate().isNotEmpty,
      );
      await tester.tap(find.text('Отмена').last);
      await _settle(tester, rounds: 2);
      await _tap(tester, find.byTooltip('Восстановить').first);
      await _until(
        tester,
        () => find.text('Восстановить данные из копии?').evaluate().isNotEmpty,
      );
      await tester.tap(find.text('Восстановить').last);
      await _until(
        tester,
        () =>
            find.text('Парольная фраза резервной копии').evaluate().isNotEmpty,
      );
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog).last,
          matching: find.byType(TextField),
        ),
        'WrongPass123!',
      );
      await tester.tap(find.text('Восстановить').last);
      await _settle(tester, rounds: 5);
      if (find.text('Отмена').evaluate().isNotEmpty) {
        await tester.tap(find.text('Отмена').last);
        await _settle(tester, rounds: 2);
      }

      // Удаление копии.
      await _tap(tester, find.byTooltip('Удалить').first);
      await _settle(tester, rounds: 4);
      expect(find.textContaining('Резервных копий пока нет'), findsOneWidget);

      // Дочерние диалоги.
      await _tap(tester, find.text('Цепочка и инкременты'));
      await _until(
        tester,
        () => find.byType(BackupChainDialog).evaluate().isNotEmpty,
      );
      await _settle(tester, rounds: 3);
      await tester.tap(find.text('Закрыть').last);
      await _settle(tester, rounds: 2);
      await _tap(tester, find.text('Внешние хранилища'));
      await _until(
        tester,
        () => find.byType(BackupTargetsManagerDialog).evaluate().isNotEmpty,
      );
      await _settle(tester, rounds: 3);
      await tester.tap(find.text('Закрыть').last);
      await _settle(tester, rounds: 2);
      final closeBackup = find.text('Закрыть');
      if (closeBackup.evaluate().isNotEmpty) {
        await tester.tap(closeBackup.last);
      }
      await _settle(tester, rounds: 3);

      // Отчёты о сбоях.
      await _tap(tester, find.text('Открыть отчёты о сбоях'));
      await _until(
        tester,
        () =>
            find.text('Локальные отчёты о сбоях (opt-in)').evaluate().length >
            1,
      );
      await _settle(tester, rounds: 4);
      expect(find.byTooltip('Копировать отчёт'), findsOneWidget);
      await _tap(tester, find.byTooltip('Копировать отчёт'));
      await _settle(tester, rounds: 3);
      expect(find.textContaining('Текст отчёта скопирован'), findsOneWidget);
      await _tap(tester, find.byTooltip('Удалить').last);
      await _settle(tester, rounds: 4);
      if (find.text('Очистить все').evaluate().isNotEmpty) {
        await _tap(tester, find.text('Очистить все'));
        await _settle(tester, rounds: 4);
      }
      expect(find.textContaining('Отчётов пока нет'), findsOneWidget);
      await tester.tap(find.text('Закрыть').last);
      await _settle(tester, rounds: 2);
      expect(tester.takeException(), isNull);
    } finally {
      await disposeTestServices(tester, test);
    }
  });

  testWidgets('UpdateSection и UpdateBanner: фазы, канал, зеркало, установка', (
    tester,
  ) async {
    final test = await createTestServices(
      tester,
      isWindows: true,
      isAndroid: false,
    );
    _FakeUpdateService? fake;
    try {
      await _installPlatform();
      final info = _updateInfo(signed: false);
      final asset = info.windowsAsset!;
      fake = _FakeUpdateService(
        db: test.services.db,
        crypto: test.services.crypto,
        isAndroidOverride: false,
        isWindowsOverride: true,
        base: test.services,
      );
      await tester.runAsync(() async {
        await test.services.db.setKv(KvKeys.updatePreviousVersion, '4.9.0');
        await test.services.db.setKv(KvKeys.autoCheckUpdates, 'false');
        await test.services.db.setKv(KvKeys.updateCustomMirror, '');
      });
      fake.emit(
        UpdateState(
          phase: UpdatePhase.available,
          latest: info,
          asset: asset,
          message: 'Доступно обновление',
          manifestSigned: false,
          source: 'GitHub',
          checkedAt: DateTime.utc(2026, 12, 30, 12),
        ),
      );
      final services = _cloneServices(test, update: fake);
      tester.view.physicalSize = const Size(2200, 5200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _appWithServices(
          test,
          services,
          const SingleChildScrollView(
            child: Column(
              children: <Widget>[
                UpdateBanner(),
                UpdateSection(),
                AutoUpdateRailButton(extended: true),
                AutoUpdateRailButton(extended: false),
              ],
            ),
          ),
        ),
      );
      await _settle(tester, rounds: 6);
      expect(tester.takeException(), isNull);
      expect(find.textContaining('Текущая версия:'), findsOneWidget);
      expect(find.textContaining('Доступно обновление'), findsWidgets);
      expect(find.byKey(const Key('update-unsigned-warning')), findsOneWidget);
      expect(
        find.byKey(const Key('update-banner-unsigned-warning')),
        findsOneWidget,
      );
      expect(find.textContaining('Что нового в v9.9.9'), findsOneWidget);
      expect(find.textContaining('Источник: GitHub'), findsOneWidget);
      expect(find.text('Скачать v9.9.9 (1.0 КБ)'), findsOneWidget);
      expect(find.text('Скачать обновление (1.0 КБ)'), findsOneWidget);

      await _tap(
        tester,
        find.text('Проверять обновления автоматически при запуске'),
      );
      await _settle(tester, rounds: 3);
      expect(await tester.runAsync(() => fake!.isAutoCheckEnabled()), isTrue);

      await _tap(tester, find.text('Стабильный (stable)'));
      await _settle(tester, rounds: 2);
      await _tap(tester, find.text('Бета-канал (beta, пре-релизы)').last);
      await _settle(tester, rounds: 3);
      expect(await tester.runAsync(() => fake!.updateChannel()), 'beta');

      final mirrorField = find.byType(TextField).first;
      await tester.enterText(mirrorField, 'http://insecure.example');
      await _tap(tester, find.text('Сохранить зеркало'));
      await _settle(tester, rounds: 3);
      expect(
        find.textContaining('Укажите корректный HTTPS-адрес зеркала'),
        findsOneWidget,
      );
      await tester.enterText(mirrorField, 'https://mirror.example');
      await _tap(tester, find.text('Сохранить зеркало'));
      await _settle(tester, rounds: 3);
      expect(
        find.textContaining('Зеркало обновлений сохранено'),
        findsOneWidget,
      );
      await _tap(tester, find.text('Сбросить'));
      await _settle(tester, rounds: 3);

      // Откат.
      fake.rollbackResult = UpdateState(
        phase: UpdatePhase.available,
        latest: info,
        asset: asset,
        message: 'Откат готов',
      );
      await _tap(tester, find.text('Откатить к v4.9.0'));
      await _settle(tester, rounds: 3);
      expect(find.textContaining('Откат к v9.9.9 готов'), findsOneWidget);
      fake.rollbackResult = const UpdateState(
        phase: UpdatePhase.error,
        message: 'Откат недоступен',
      );
      await _tap(tester, find.text('Откатить к v4.9.0'));
      await _settle(tester, rounds: 3);
      expect(find.textContaining('Откат недоступен'), findsWidgets);

      // Проверка обновлений.
      fake.checkResult = const UpdateState(
        phase: UpdatePhase.upToDate,
        message: 'Установлена последняя версия',
      );
      await _tap(tester, find.text('Проверить обновления'));
      await _settle(tester, rounds: 3);
      expect(fake.calls, contains('checkForUpdates'));

      // Установка из фазы readyToInstall.
      fake.emit(
        UpdateState(
          phase: UpdatePhase.readyToInstall,
          latest: info,
          asset: asset,
          message: 'Готово к установке',
          manifestSigned: false,
        ),
      );
      await _settle(tester, rounds: 4);
      expect(find.text('Установить обновление'), findsWidgets);
      await _tap(tester, find.text('Установить обновление').last);
      await _until(
        tester,
        () => find.text('Установить обновление v9.9.9?').evaluate().isNotEmpty,
      );
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.textContaining('без Ed25519-подписи'),
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Отмена').last);
      await _settle(tester, rounds: 2);
      await _tap(tester, find.text('Установить обновление').last);
      await _until(
        tester,
        () => find.text('Установить обновление v9.9.9?').evaluate().isNotEmpty,
      );
      await tester.tap(find.text('Установить').last);
      await _settle(tester, rounds: 4);
      expect(fake.calls, contains('installDownloaded'));

      // Загрузка и установка фазы.
      fake.emit(
        UpdateState(
          phase: UpdatePhase.downloading,
          latest: info,
          asset: asset,
          message: 'Загрузка…',
          progress: 0.5,
          receivedBytes: 512,
          totalBytes: 1024,
          manifestSigned: true,
        ),
      );
      await _settle(tester, rounds: 4);
      expect(find.textContaining('50%'), findsWidgets);
      expect(find.textContaining('Загрузка обновления…'), findsOneWidget);
      fake.emit(
        UpdateState(
          phase: UpdatePhase.installing,
          latest: info,
          asset: asset,
          message: 'Установка…',
          manifestSigned: true,
        ),
      );
      await _settle(tester, rounds: 4);
      expect(find.text('Подготовка установки…'), findsWidgets);

      // Скачивание с ошибкой.
      fake.emit(
        UpdateState(
          phase: UpdatePhase.available,
          latest: info,
          asset: asset,
          message: 'Доступно обновление',
          manifestSigned: true,
        ),
      );
      await _settle(tester, rounds: 4);
      fake.downloadResult = const UpdateState(
        phase: UpdatePhase.error,
        message: 'Ошибка загрузки',
      );
      await _tap(tester, find.text('Скачать обновление (1.0 КБ)'));
      await _settle(tester, rounds: 4);
      expect(find.textContaining('Ошибка загрузки'), findsWidgets);

      // runAutoUpdate ветки.
      fake.autoResult = const UpdateState(
        phase: UpdatePhase.upToDate,
        message: 'Установлена последняя версия',
      );
      await _tap(tester, find.text('Автообновление').first);
      await _settle(tester, rounds: 4);
      expect(find.textContaining('Установлена последняя версия'), findsWidgets);
      fake.autoResult = const UpdateState(
        phase: UpdatePhase.error,
        message: 'Нет сети',
      );
      await _tap(tester, find.text('Автообновление').first);
      await _settle(tester, rounds: 4);
      expect(find.textContaining('Нет сети'), findsWidgets);
      fake.autoResult = UpdateState(
        phase: UpdatePhase.available,
        latest: info,
        asset: asset,
        message: 'Есть обновление',
      );
      await _tap(tester, find.text('Автообновление').first);
      await _settle(tester, rounds: 4);
      expect(find.textContaining('Есть обновление'), findsWidgets);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.runAsync(() async => await fake?.close());
      await disposeTestServices(tester, test);
    }
  });
}
