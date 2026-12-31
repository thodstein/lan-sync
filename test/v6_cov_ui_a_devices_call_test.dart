import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/models/enums.dart';
import 'package:lan_sync/core/rules/device_sync_overrides.dart';
import 'package:lan_sync/sync/chat/voice_call_service.dart';
import 'package:lan_sync/sync/device/device_control_service.dart';
import 'package:lan_sync/sync/device/paired_devices_service.dart';
import 'package:lan_sync/ui/chat/call_screen.dart';
import 'package:lan_sync/ui/devices/devices_hub_dialog.dart';
import 'package:lan_sync/ui/l10n_ui.dart';
import 'package:lan_sync/ui/providers.dart';
import 'package:lan_sync/ui/theme.dart';

import 'helpers/test_services.dart';

Future<void> _flush(WidgetTester tester, {int rounds = 5}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 120));
  }
}

Future<void> _pumpDialog(
  WidgetTester tester,
  AppServices services,
  Widget dialog, {
  double width = 411,
  double height = 915,
}) async {
  tester.view.physicalSize = Size(width * 2.625, height * 2.625);
  tester.view.devicePixelRatio = 2.625;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [appServicesProvider.overrideWithValue(services)],
      child: MaterialApp(
        locale: const Locale('ru'),
        supportedLocales: const <Locale>[
          Locale('ru'),
          Locale('en'),
          Locale('de'),
          Locale('es'),
        ],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        theme: buildLanSyncTheme(Brightness.light),
        home: Scaffold(body: dialog),
      ),
    ),
  );
  await _flush(tester);
}

class _FakeDeviceControl extends DeviceControlService {
  _FakeDeviceControl(AppDatabase db)
    : super(db: db, deviceName: 'Test-PC', localPlatform: 'windows');

  DeviceStatus? statusResult;
  Object? statusError;
  final List<String?> fetchedStatusPeers = <String?>[];
  DeviceControlResult ringResult = const DeviceControlResult(ok: true);
  Object? ringError;
  final List<String?> ringPeers = <String?>[];

  @override
  Future<DeviceStatus?> fetchRemoteStatus({
    Duration timeout = const Duration(seconds: 8),
    String? peerId,
  }) async {
    fetchedStatusPeers.add(peerId);
    final error = statusError;
    if (error != null) {
      throw error;
    }
    return statusResult;
  }

  @override
  Future<DeviceControlResult> ringRemote({
    String? peerId,
    int durationSeconds = DeviceControlService.ringDefaultSeconds,
    bool stop = false,
  }) async {
    ringPeers.add(peerId);
    final error = ringError;
    if (error != null) {
      throw error;
    }
    return ringResult;
  }
}

class _FakeEngine extends SyncEngine {
  _FakeEngine(AppServices s)
    : dbRef = s.db,
      super(
        db: s.db,
        crypto: s.crypto,
        scanner: s.scanner,
        server: s.server,
        client: s.client,
        discovery: s.discovery,
        localName: s.deviceName,
        localPlatform: s.isAndroid ? 'android' : 'windows',
      );

  final AppDatabase dbRef;
  int syncCalls = 0;
  final List<String?> syncedPeers = <String?>[];
  bool syncAsyncThrows = false;
  bool processThrows = false;
  int processResult = 0;
  bool processDeletesRows = false;
  int processCalls = 0;
  bool clearThrows = false;
  int clearCalls = 0;
  bool uploadThrows = false;
  Completer<void>? uploadGate;
  final List<String> uploadPaths = <String>[];
  final List<int> processedRowIds = <int>[];

  @override
  Future<void> syncNow({
    String? peerId,
    String? manualHost,
    int? manualPort,
    bool auto = false,
  }) async {
    syncCalls++;
    syncedPeers.add(peerId);
    if (syncAsyncThrows) {
      throw SyncException('нет связи');
    }
  }

  @override
  Future<int> pendingRemoteQueueCount({String? peerId}) async {
    final rows = await dbRef.getRemoteQueueEntries(
      status: 'pending',
      peerId: peerId,
    );
    return rows.length;
  }

  @override
  Future<int> processRemoteQueue({
    String? peerId,
    bool includeFailed = false,
    bool ignoreBackoff = false,
  }) async {
    processCalls++;
    if (processThrows) {
      throw SyncException('очередь недоступна');
    }
    if (processDeletesRows) {
      final rows = await dbRef.getRemoteQueueEntries();
      for (final row in rows) {
        if (peerId != null && row.peerId != peerId) {
          continue;
        }
        if (row.status != 'pending' && row.status != 'failed') {
          continue;
        }
        processedRowIds.add(row.id);
        await dbRef.deleteRemoteQueueEntry(row.id);
      }
    }
    return processResult;
  }

  @override
  Future<void> clearRemoteQueue({String? peerId}) async {
    clearCalls++;
    if (clearThrows) {
      throw SyncException('очистка недоступна');
    }
    await dbRef.clearRemoteQueueEntries(peerId: peerId);
  }

  @override
  Future<String> uploadFileToRemote({
    required String localPath,
    String? peerId,
    FileCategory? category,
    String? targetFolder,
    void Function(int sentBytes, int totalBytes, double speed)? onProgress,
  }) async {
    uploadPaths.add(localPath);
    onProgress?.call(40, 100, 2 * 1024 * 1024);
    final gate = uploadGate;
    if (gate != null) {
      await gate.future;
    }
    if (uploadThrows) {
      throw SyncException('обрыв канала');
    }
    onProgress?.call(100, 100, 2 * 1024 * 1024);
    return 'documents/photo.jpg';
  }
}

base class _FakePlatformFile extends PlatformFile {
  _FakePlatformFile(this.name, {this.pathValue});

  @override
  final String name;
  final String? pathValue;

  @override
  String? get path => pathValue;

  @override
  Uri get uri => path == null
      ? Uri.parse('content://media/${Uri.encodeComponent(name)}')
      : Uri.file(path!);

  @override
  get xFile => throw UnimplementedError();

  @override
  int? lengthSync() => 42;

  @override
  Future<int?> length() async => 42;

  @override
  Future<Uint8List> readAsBytes() async => Uint8List.fromList(<int>[1, 2, 3]);

  @override
  Stream<Uint8List> readAsByteStream() =>
      Stream<Uint8List>.value(Uint8List.fromList(<int>[1, 2, 3]));
}

class _FakeFilePicker extends FilePickerPlatform {
  PlatformFile? pickFileResult;
  List<PlatformFile> pickFilesResult = const <PlatformFile>[];
  Object? pickError;
  Uri? saveFileResult;
  Object? saveError;
  final List<String?> pickTitles = <String?>[];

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
    pickTitles.add(dialogTitle);
    final error = pickError;
    if (error != null) {
      throw error;
    }
    return pickFileResult;
  }

  @override
  Future<List<PlatformFile>> pickFiles({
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
    pickTitles.add(dialogTitle);
    final error = pickError;
    if (error != null) {
      throw error;
    }
    return pickFilesResult;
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
    final error = saveError;
    if (error != null) {
      throw error;
    }
    return saveFileResult;
  }
}

AppServices _copyServices(
  AppServices base, {
  AppDatabase? db,
  SyncEngine? engine,
  DeviceControlService? deviceControl,
  VoiceCallService? voiceCall,
}) {
  return AppServices(
    db: db ?? base.db,
    crypto: base.crypto,
    secretStore: base.secretStore,
    discovery: base.discovery,
    pairing: base.pairing,
    server: base.server,
    client: base.client,
    scanner: base.scanner,
    engine: engine ?? base.engine,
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
    update: base.update,
    shareListener: base.shareListener,
    backgroundService: base.backgroundService,
    trayService: base.trayService,
    autoSync: base.autoSync,
    webAccess: base.webAccess,
    deviceControl: deviceControl ?? base.deviceControl,
    rules: base.rules,
    ruleAutomation: base.ruleAutomation,
    photoBackup: base.photoBackup,
    quickShare: base.quickShare,
    voiceCall: voiceCall ?? base.voiceCall,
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
  );
}

class _FlakyDb extends AppDatabase {
  _FlakyDb() : super(NativeDatabase.memory());
  bool failPaired = true;

  @override
  Future<List<PairedDevice>> getPairedDevices() async {
    if (failPaired) {
      throw StateError('db unavailable');
    }
    return super.getPairedDevices();
  }
}

Finder _cardOf(String name) =>
    find.ancestor(of: find.text(name), matching: find.byType(Card)).first;

Finder _inCard(String name, Finder finder) =>
    find.descendant(of: _cardOf(name), matching: finder);

Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump(const Duration(milliseconds: 80));
  await tester.tap(finder);
  await tester.pump();
}

Future<void> _waitForSnack(WidgetTester tester, String text) async {
  for (var i = 0; i < 30; i++) {
    await tester.pump(const Duration(milliseconds: 300));
    if (find.textContaining(text).evaluate().isNotEmpty) {
      return;
    }
  }
}

DeviceStatus _status({
  int? battery = 78,
  bool? charging = true,
  int? storage = 1024 * 1024 * 1024,
  String version = '5.0.0',
  DateTime? at,
}) {
  return DeviceStatus(
    deviceName: 'Pixel 8',
    platform: 'android',
    appVersion: version,
    batteryLevel: battery,
    isCharging: charging,
    freeStorageBytes: storage,
    timestamp: at ?? DateTime.utc(2026, 12, 31, 8),
  );
}

class _FakeVoiceCallService extends VoiceCallService {
  _FakeVoiceCallService(AppDatabase db)
    : super(
        db: db,
        localName: 'Test-PC',
        connectionResolver: (_) async => null,
        activeConnectionProvider: () async => null,
      );

  final StreamController<CallSession?> _controller =
      StreamController<CallSession?>.broadcast();
  CallSession? _current;
  int acceptCalls = 0;
  int rejectCalls = 0;
  int endCalls = 0;
  int muteCalls = 0;
  int dismissCalls = 0;
  final List<bool> speakerCalls = <bool>[];

  @override
  Stream<CallSession?> get stateStream => _controller.stream;

  @override
  CallSession? get currentCall => _current;

  @override
  bool get hasActiveCall => _current?.isActive ?? false;

  void emit(CallSession? session) {
    _current = session;
    _controller.add(session);
  }

  @override
  Future<void> acceptCall() async {
    acceptCalls++;
  }

  @override
  Future<void> rejectCall() async {
    rejectCalls++;
  }

  @override
  Future<void> endCall() async {
    endCalls++;
  }

  @override
  void toggleMute() {
    muteCalls++;
  }

  @override
  Future<void> setSpeaker(bool enabled) async {
    speakerCalls.add(enabled);
  }

  @override
  void dismissEndedCall() {
    dismissCalls++;
  }

  @override
  Future<void> dispose() async {
    await _controller.close();
  }
}

class _HistoryFakeService extends VoiceCallService {
  _HistoryFakeService(AppDatabase db)
    : super(
        db: db,
        localName: 'Test-PC',
        connectionResolver: (_) async => null,
        activeConnectionProvider: () async => null,
      );

  bool failLoad = true;
  bool failClear = false;
  int loadCalls = 0;
  int clearCalls = 0;
  List<CallHistoryEntry> entries = <CallHistoryEntry>[];

  @override
  Future<List<CallHistoryEntry>> loadHistory() async {
    loadCalls++;
    if (failLoad) {
      throw StateError('history load boom');
    }
    return entries;
  }

  @override
  Future<void> clearHistory() async {
    clearCalls++;
    if (failClear) {
      throw StateError('history clear boom');
    }
    entries = <CallHistoryEntry>[];
  }
}

CallSession _session({
  String callId = 'call-1',
  String peerId = 'peer-1',
  String peerName = 'Pixel',
  bool incoming = false,
  CallPhase phase = CallPhase.outgoingRinging,
  DateTime? startedAt,
  DateTime? connectedAt,
  DateTime? endedAt,
  bool muted = false,
  bool speakerOn = false,
  CallOutcome? outcome,
  String? error,
}) {
  final now = DateTime.utc(2026, 12, 31, 10);
  return CallSession(
    callId: callId,
    peerId: peerId,
    peerName: peerName,
    incoming: incoming,
    phase: phase,
    startedAt: startedAt ?? now,
    connectedAt: connectedAt,
    endedAt: endedAt,
    muted: muted,
    speakerOn: speakerOn,
    outcome: outcome,
    error: error,
  );
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  TestWidgetsFlutterBinding.ensureInitialized();

  group('DevicesHubDialog', () {
    testWidgets(
      'список устройств: статусы, проверка, синхронизация, сигнал, файл, правила, переименование и отвязка',
      (tester) async {
        final test = await createTestServices(tester, isWindows: true);
        final previousPicker = FilePickerPlatform.instance;
        final picker = _FakeFilePicker();
        FilePickerPlatform.instance = picker;
        addTearDown(() => FilePickerPlatform.instance = previousPicker);
        try {
          final s = test.services;
          final db = s.db;
          final pixelKey = base64Encode(List<int>.filled(32, 11));
          final pcKey = base64Encode(List<int>.filled(32, 22));
          final pixelId = CryptoService.deviceIdFromPublicKey(
            List<int>.filled(32, 11),
          );
          final pcId = CryptoService.deviceIdFromPublicKey(
            List<int>.filled(32, 22),
          );
          final file = File('${test.tempDir.path}/photo.jpg');
          await tester.runAsync(() async {
            final pixel = await db.upsertPairedDevice(
              name: 'Pixel 8',
              platform: 'android',
              publicKey: pixelKey,
              lastIp: '192.168.1.20',
              port: 48720,
            );
            await db.setPairedDeviceLastSync(
              pixel.id,
              DateTime.utc(2026, 12, 30, 12),
            );
            await db.upsertPairedDevice(
              name: 'Office PC',
              platform: 'windows',
              publicKey: pcKey,
              lastIp: '',
              port: 50000,
            );
            await db.upsertPairedDevice(
              name: 'Broken',
              platform: 'unknown',
              publicKey: 'corrupted-key',
            );
            await db.clearRules();
            await db.addRule(
              category: FileCategory.documents,
              direction: SyncDirection.bidirectional.name,
              enabled: true,
            );
            await db.addRule(
              category: FileCategory.photos,
              direction: SyncDirection.phoneToPc.name,
              enabled: false,
            );
            await PairedDevicesService(db: db).cacheStatus(pixelId, _status());
            await file.writeAsString('img');
          });

          final control = _FakeDeviceControl(db);
          final engine = _FakeEngine(s);
          final services = _copyServices(
            s,
            engine: engine,
            deviceControl: control,
          );
          await _pumpDialog(tester, services, const DevicesHubDialog());

          expect(tester.takeException(), isNull);
          expect(find.text('Мои устройства'), findsOneWidget);
          expect(find.text('Pixel 8'), findsOneWidget);
          expect(find.text('Office PC'), findsOneWidget);
          expect(find.text('Broken'), findsOneWidget);
          // Кэшированный статус Pixel 8.
          expect(find.textContaining('78% · зарядка'), findsOneWidget);
          expect(find.textContaining('Свободно:'), findsOneWidget);
          expect(find.text('v5.0.0'), findsOneWidget);
          expect(find.textContaining('Последние данные:'), findsOneWidget);
          expect(find.textContaining('Последняя синхронизация:'), findsWidgets);
          // Повреждённый ключ.
          expect(
            find.text(
              'Ключ устройства повреждён — сетевые действия недоступны.',
            ),
            findsOneWidget,
          );
          expect(find.textContaining('IP не определён'), findsWidgets);

          // Сетевые действия для повреждённого устройства отключены.
          final brokenSync = tester.widget<OutlinedButton>(
            find.ancestor(
              of: _inCard('Broken', find.text('Синхронизировать')),
              matching: find.byType(OutlinedButton),
            ),
          );
          expect(brokenSync.onPressed, isNull);

          // Проверка статуса без кэша: ошибка → успех.
          control.statusResult = null;
          await _tapVisible(
            tester,
            _inCard('Office PC', find.byTooltip('Проверить статус')),
          );
          await _flush(tester);
          expect(
            find.textContaining('Не удалось получить статус устройства'),
            findsWidgets,
          );
          expect(control.fetchedStatusPeers.last, pcId);
          expect(
            _inCard(
              'Office PC',
              find.textContaining('Не удалось получить статус'),
            ),
            findsOneWidget,
          );

          control.statusResult = _status(
            battery: 55,
            charging: false,
            storage: 2 * 1024 * 1024 * 1024,
            version: 'v5.1.0',
            at: DateTime.utc(2026, 12, 31, 9),
          );
          await _tapVisible(
            tester,
            _inCard('Office PC', find.byTooltip('Проверить статус')),
          );
          await _flush(tester);
          expect(find.textContaining('55% · от батареи'), findsOneWidget);
          expect(find.text('v5.1.0'), findsOneWidget);
          expect(
            _inCard(
              'Office PC',
              find.textContaining('Не удалось получить статус'),
            ),
            findsNothing,
          );

          // Ошибка обновления при наличии кэша показывает последние данные.
          control.statusResult = null;
          await _tapVisible(
            tester,
            _inCard('Pixel 8', find.byTooltip('Проверить статус')),
          );
          await _flush(tester);
          expect(
            find.textContaining(
              'Не удалось обновить статус устройства (устройство не в сети?)',
            ),
            findsWidgets,
          );
          expect(find.textContaining('78% · зарядка'), findsOneWidget);
          control.statusResult = _status(battery: 90, charging: true);
          await _tapVisible(
            tester,
            _inCard('Pixel 8', find.byTooltip('Проверить статус')),
          );
          await _flush(tester);
          expect(find.textContaining('90% · зарядка'), findsOneWidget);

          // Синхронизация: ошибка и успех.
          engine.syncAsyncThrows = true;
          await _tapVisible(
            tester,
            _inCard('Office PC', find.text('Синхронизировать')),
          );
          await _flush(tester);
          expect(engine.syncCalls, 1);
          await _waitForSnack(
            tester,
            'Не удалось синхронизировать с «Office PC»',
          );
          expect(
            find.textContaining('Не удалось синхронизировать с «Office PC»'),
            findsOneWidget,
          );
          expect(engine.syncedPeers.last, pcId);
          engine.syncAsyncThrows = false;
          await _tapVisible(
            tester,
            _inCard('Office PC', find.text('Синхронизировать')),
          );
          await _waitForSnack(tester, 'Синхронизация с «Office PC» запущена');
          expect(
            find.text('Синхронизация с «Office PC» запущена'),
            findsOneWidget,
          );

          // «Найти устройство»: успех, ошибка контроллера и исключение.
          control.ringResult = const DeviceControlResult(ok: true);
          await _tapVisible(
            tester,
            _inCard('Pixel 8', find.text('Найти устройство')),
          );
          await _waitForSnack(tester, 'Сигнал отправлен на устройство');
          expect(find.text('Сигнал отправлен на устройство'), findsOneWidget);
          control.ringResult = const DeviceControlResult(
            ok: false,
            error: 'динамик занят',
          );
          await _tapVisible(
            tester,
            _inCard('Pixel 8', find.text('Найти устройство')),
          );
          await _waitForSnack(tester, 'динамик занят');
          expect(find.text('динамик занят'), findsOneWidget);
          control.ringError = StateError('сеть');
          await _tapVisible(
            tester,
            _inCard('Pixel 8', find.text('Найти устройство')),
          );
          await _waitForSnack(
            tester,
            'Не удалось отправить сигнал на устройство',
          );
          expect(
            find.text('Не удалось отправить сигнал на устройство'),
            findsOneWidget,
          );
          expect(control.ringPeers, everyElement(pixelId));

          // Отправка файла: прогресс, успех, ошибка, отсутствие пути.
          picker.pickFileResult = _FakePlatformFile(
            'photo.jpg',
            pathValue: file.path,
          );
          engine.uploadGate = Completer<void>();
          await _tapVisible(
            tester,
            _inCard('Office PC', find.text('Отправить файл')),
          );
          await _flush(tester, rounds: 3);
          expect(find.textContaining('Отправка файла:'), findsOneWidget);
          expect(find.byType(LinearProgressIndicator), findsWidgets);
          engine.uploadGate!.complete();
          await _waitForSnack(tester, 'Файл отправлен: photo.jpg');
          expect(find.text('Файл отправлен: photo.jpg'), findsOneWidget);
          expect(engine.uploadPaths.last, file.path);

          engine.uploadThrows = true;
          await _tapVisible(
            tester,
            _inCard('Office PC', find.text('Отправить файл')),
          );
          await _waitForSnack(tester, 'Не удалось отправить файл:');
          expect(
            find.textContaining('Не удалось отправить файл:'),
            findsOneWidget,
          );
          engine.uploadThrows = false;

          picker.pickFileResult = _FakePlatformFile('no-path.txt');
          await _tapVisible(
            tester,
            _inCard('Office PC', find.text('Отправить файл')),
          );
          await _waitForSnack(
            tester,
            'Не удалось получить путь к выбранному файлу',
          );
          expect(
            find.text('Не удалось получить путь к выбранному файлу'),
            findsOneWidget,
          );
          picker.pickFileResult = null;
          await _tapVisible(
            tester,
            _inCard('Office PC', find.text('Отправить файл')),
          );
          await _flush(tester, rounds: 2);

          // Правила синхронизации: открытие, изменение, сохранение.
          await _tapVisible(
            tester,
            _inCard('Pixel 8', find.text('Правила синхронизации')),
          );
          await _flush(tester);
          expect(find.text('Правила синхронизации'), findsWidgets);
          expect(find.text('Устройство: Pixel 8'), findsOneWidget);
          expect(find.text('Переопределено'), findsNothing);
          expect(find.textContaining('Документы'), findsWidgets);
          // Меняем направление первого правила и отключаем второе.
          await tester.tap(find.byType(DropdownButton<SyncDirection>).first);
          await tester.pump(const Duration(milliseconds: 250));
          await tester.tap(find.text(SyncDirection.pcToPhone.label).last);
          await tester.pump(const Duration(milliseconds: 250));
          await tester.tap(find.byType(Switch).last);
          await tester.pump(const Duration(milliseconds: 100));
          expect(find.text('Переопределено'), findsWidgets);
          expect(
            find.textContaining('Общее правило: выключено'),
            findsOneWidget,
          );
          await tester.tap(find.text('Сохранить'));
          await _waitForSnack(tester, 'Правила для устройства сохранены');
          expect(find.text('Правила для устройства сохранены'), findsOneWidget);
          final overrides = await tester.runAsync(
            () => DeviceSyncOverrides.load(db),
          );
          final pixelOverrides = overrides![pixelId]!;
          expect(pixelOverrides['documents']!.direction, 'pcToPhone');
          expect(pixelOverrides['photos']!.enabled, isTrue);

          // Повторное открытие: переопределения загружены, сброс и сохранение.
          await _tapVisible(
            tester,
            _inCard('Pixel 8', find.text('Правила синхронизации')),
          );
          await _flush(tester);
          expect(find.text('Переопределено'), findsWidgets);
          expect(
            find.textContaining('Общее правило: включено'),
            findsOneWidget,
          );
          await tester.tap(find.text('Сбросить переопределения'));
          await _flush(tester);
          expect(find.text('Сбросить переопределения?'), findsOneWidget);
          await tester.tap(find.text('Сбросить'));
          await _waitForSnack(
            tester,
            'Переопределения для устройства сброшены',
          );
          expect(
            find.text('Переопределения для устройства сброшены'),
            findsOneWidget,
          );
          expect(find.text('Переопределено'), findsNothing);
          await tester.tap(find.text('Отмена').last);
          await _flush(tester);

          // Переименование: пустое имя, затем валидное.
          await _tapVisible(
            tester,
            _inCard('Office PC', find.text('Переименовать')),
          );
          await _flush(tester);
          expect(find.text('Переименовать устройство'), findsOneWidget);
          await tester.enterText(find.byType(TextField).last, '   ');
          await tester.pump(const Duration(milliseconds: 100));
          expect(find.text('Имя не может быть пустым'), findsOneWidget);
          final disabledSave = tester.widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Сохранить'),
          );
          expect(disabledSave.onPressed, isNull);
          await tester.enterText(find.byType(TextField).last, 'Office PC 2');
          await tester.pump(const Duration(milliseconds: 100));
          await tester.tap(find.text('Сохранить'));
          await _waitForSnack(tester, 'Устройство переименовано');
          await _flush(tester, rounds: 8);
          expect(find.text('Устройство переименовано'), findsOneWidget);
          expect(find.text('Office PC 2'), findsOneWidget);
          final renamed = await tester.runAsync(() => db.getPairedDevices());
          expect(renamed!.map((d) => d.name), contains('Office PC 2'));

          // Отвязка: отмена, затем подтверждение.
          await _tapVisible(tester, _inCard('Broken', find.text('Отвязать')));
          await _flush(tester);
          expect(find.text('Отвязать устройство?'), findsOneWidget);
          await tester.tap(find.text('Отмена').last);
          await _flush(tester);
          expect(find.text('Broken'), findsOneWidget);
          await _tapVisible(tester, _inCard('Broken', find.text('Отвязать')));
          await _flush(tester);
          await tester.tap(find.text('Отвязать').last);
          await _waitForSnack(tester, 'Доступ устройства «Broken» отозван.');
          await _flush(tester, rounds: 8);
          expect(
            find.textContaining('Доступ устройства «Broken» отозван.'),
            findsOneWidget,
          );
          expect(find.text('Broken'), findsNothing);
          final remaining = await tester.runAsync(() => db.getPairedDevices());
          expect(remaining!.length, 2);

          // Закрытие диалога кнопкой «Закрыть».
          await tester.tap(find.text('Закрыть'));
          await _flush(tester);
          expect(tester.takeException(), isNull);
        } finally {
          await disposeTestServices(tester, test);
        }
      },
    );

    testWidgets(
      'очередь устройства: выполнение, ошибки, очистка и подтверждение',
      (tester) async {
        final test = await createTestServices(tester, isWindows: true);
        try {
          final s = test.services;
          final db = s.db;
          final key = base64Encode(List<int>.filled(32, 33));
          final peerId = CryptoService.deviceIdFromPublicKey(
            List<int>.filled(32, 33),
          );
          final ids = await tester.runAsync(() async {
            await db.upsertPairedDevice(
              name: 'Queue PC',
              platform: 'windows',
              publicKey: key,
            );
            final first = await db.insertRemoteQueueEntry(
              peerId: peerId,
              type: 'upload',
              payloadJson: '{}',
            );
            final failed = await db.insertRemoteQueueEntry(
              peerId: peerId,
              type: 'download',
              payloadJson: '{}',
            );
            await db.updateRemoteQueueEntry(
              failed,
              status: 'failed',
              error: 'нет связи',
            );
            return <String, int>{'pending': first, 'failed': failed};
          });

          final control = _FakeDeviceControl(db);
          final engine = _FakeEngine(s);
          final services = _copyServices(
            s,
            engine: engine,
            deviceControl: control,
          );
          await _pumpDialog(tester, services, const DevicesHubDialog());
          expect(find.text('Операций в очереди: 1'), findsOneWidget);

          // Выполнение очереди без результата.
          engine.processResult = 0;
          await _tapVisible(
            tester,
            _inCard('Queue PC', find.text('Выполнить очередь')),
          );
          await _waitForSnack(
            tester,
            'Очередь пуста или операции не выполнены',
          );
          expect(engine.processCalls, 1);
          expect(
            find.text('Очередь пуста или операции не выполнены'),
            findsOneWidget,
          );

          // Выполнение с удалением записей.
          engine.processResult = 2;
          engine.processDeletesRows = true;
          await _tapVisible(
            tester,
            _inCard('Queue PC', find.text('Выполнить очередь')),
          );
          await _waitForSnack(
            tester,
            'Очередь устройства обработана: выполнено 2',
          );
          expect(
            find.text('Очередь устройства обработана: выполнено 2'),
            findsOneWidget,
          );
          expect(engine.processedRowIds, containsAll(ids!.values));
          expect(find.text('Операций в очереди: 0'), findsOneWidget);

          // Ошибка выполнения.
          engine.processThrows = true;
          await _tapVisible(
            tester,
            _inCard('Queue PC', find.text('Выполнить очередь')),
          );
          await _waitForSnack(tester, 'Не удалось обработать очередь:');
          expect(
            find.textContaining('Не удалось обработать очередь:'),
            findsOneWidget,
          );
          engine.processThrows = false;

          // Очистка: сначала пополняем очередь и открываем подтверждение.
          await tester.runAsync(() async {
            await db.insertRemoteQueueEntry(
              peerId: peerId,
              type: 'rename',
              payloadJson: '{}',
            );
          });
          await _tapVisible(
            tester,
            _inCard('Queue PC', find.text('Очистить очередь')),
          );
          await _flush(tester);
          expect(find.text('Очистить очередь устройства?'), findsOneWidget);
          await tester.tap(find.text('Отмена').last);
          await _flush(tester);
          expect(engine.clearCalls, 0);

          engine.clearThrows = true;
          await _tapVisible(
            tester,
            _inCard('Queue PC', find.text('Очистить очередь')),
          );
          await _flush(tester);
          await tester.tap(find.text('Очистить'));
          await _waitForSnack(tester, 'Не удалось очистить очередь:');
          expect(
            find.textContaining('Не удалось очистить очередь:'),
            findsOneWidget,
          );
          engine.clearThrows = false;

          await _tapVisible(
            tester,
            _inCard('Queue PC', find.text('Очистить очередь')),
          );
          await _flush(tester);
          await tester.tap(find.text('Очистить'));
          await _waitForSnack(tester, 'Очередь устройства очищена');
          expect(find.text('Очередь устройства очищена'), findsOneWidget);
          expect(engine.clearCalls, 2);
          final rows = await tester.runAsync(() => db.getRemoteQueueEntries());
          expect(rows, isEmpty);
        } finally {
          await disposeTestServices(tester, test);
        }
      },
    );

    testWidgets('пустое состояние и ошибка загрузки списка с повтором', (
      tester,
    ) async {
      final test = await createTestServices(tester, isWindows: true);
      final flaky = _FlakyDb();
      try {
        final engine = _FakeEngine(test.services);
        final services = _copyServices(
          test.services,
          db: flaky,
          engine: engine,
          deviceControl: _FakeDeviceControl(flaky),
        );
        await _pumpDialog(tester, services, const DevicesHubDialog());
        expect(
          find.textContaining('Не удалось загрузить устройства:'),
          findsOneWidget,
        );
        expect(find.textContaining('db unavailable'), findsOneWidget);
        expect(find.text('Повторить'), findsOneWidget);

        flaky.failPaired = false;
        await tester.tap(find.text('Повторить'));
        await _flush(tester, rounds: 6);
        expect(
          find.textContaining('Нет сопряжённых устройств'),
          findsOneWidget,
        );
        await tester.tap(find.text('Закрыть'));
        await _flush(tester);
        expect(tester.takeException(), isNull);
      } finally {
        await disposeTestServices(tester, test);
      }
    });

    testWidgets('правила: пустой список категорий', (tester) async {
      final test = await createTestServices(tester, isWindows: true);
      try {
        final s = test.services;
        final key = base64Encode(List<int>.filled(32, 44));
        await tester.runAsync(() async {
          await s.db.upsertPairedDevice(
            name: 'EmptyRules PC',
            platform: 'android',
            publicKey: key,
          );
          await s.db.clearRules();
        });
        final engine = _FakeEngine(s);
        final services = _copyServices(
          s,
          engine: engine,
          deviceControl: _FakeDeviceControl(s.db),
        );
        await _pumpDialog(tester, services, const DevicesHubDialog());
        await _tapVisible(
          tester,
          _inCard('EmptyRules PC', find.text('Правила синхронизации')),
        );
        await _flush(tester);
        expect(find.text('Нет категорий синхронизации'), findsOneWidget);
        await tester.tap(find.text('Отмена').last);
        await _flush(tester);
      } finally {
        await disposeTestServices(tester, test);
      }
    });
  });

  group('CallOverlay', () {
    testWidgets('фазы звонка, действия, таймер и завершение', (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final test = await createTestServices(tester, isWindows: true);
      final fake = _FakeVoiceCallService(test.services.db);
      try {
        final now = DateTime.now().toUtc();
        fake.emit(
          _session(
            callId: 'active-1',
            peerName: '  ',
            phase: CallPhase.active,
            connectedAt: now.subtract(const Duration(seconds: 65)),
            muted: false,
            speakerOn: false,
          ),
        );
        await tester.pumpWidget(
          testApp(
            test,
            CallOverlay(service: fake, child: const Text('app-child')),
          ),
        );
        await tester.pump();
        expect(find.text('app-child'), findsOneWidget);
        expect(find.text('LAN Sync · E2EE-звонок'), findsOneWidget);
        expect(find.text('Устройство'), findsOneWidget);
        expect(find.text('Разговор'), findsOneWidget);
        expect(find.textContaining(':0'), findsWidgets);
        expect(find.text('Без звука'), findsOneWidget);
        expect(find.text('Динамик'), findsOneWidget);
        await tester.pump(const Duration(seconds: 1));
        expect(tester.takeException(), isNull);

        await tester.tap(find.byIcon(Icons.mic_rounded));
        await tester.pump();
        expect(fake.muteCalls, 1);
        fake.emit(fake.currentCall!.copyWith(muted: true, speakerOn: true));
        await tester.pump();
        expect(find.text('Включить микрофон'), findsOneWidget);
        final speakerInk = tester.widget<InkWell>(
          find
              .ancestor(
                of: find.byIcon(Icons.volume_up_rounded),
                matching: find.byType(InkWell),
              )
              .first,
        );
        expect(speakerInk.onTap, isNull);
        expect(fake.speakerCalls, isEmpty);
        await tester.tap(find.byIcon(Icons.call_end_rounded));
        await tester.pump();
        expect(fake.endCalls, 1);

        // Входящий вызов.
        fake.emit(
          _session(
            callId: 'incoming-1',
            peerName: 'Pixel',
            incoming: true,
            phase: CallPhase.incomingRinging,
          ),
        );
        await tester.pump();
        expect(find.text('Pixel'), findsOneWidget);
        expect(find.text('Входящий звонок'), findsOneWidget);
        await tester.tap(find.byIcon(Icons.call_end_rounded));
        await tester.pump();
        expect(fake.rejectCalls, 1);
        await tester.tap(find.byIcon(Icons.call_rounded));
        await tester.pump();
        expect(fake.acceptCalls, 1);

        // Исходящий вызов и соединение.
        fake.emit(
          _session(callId: 'outgoing-1', phase: CallPhase.outgoingRinging),
        );
        await tester.pump();
        expect(find.text('Исходящий вызов…'), findsOneWidget);
        await tester.tap(find.byIcon(Icons.call_end_rounded));
        await tester.pump();
        expect(fake.endCalls, 2);

        fake.emit(
          _session(callId: 'connecting-1', phase: CallPhase.connecting),
        );
        await tester.pump();
        expect(find.text('Соединение…'), findsOneWidget);

        // Активный вызов без connectedAt: без таймера и длительности.
        fake.emit(_session(callId: 'active-2', phase: CallPhase.active));
        await tester.pump();
        expect(find.text('Разговор'), findsOneWidget);
        expect(find.text('Длительность:'), findsNothing);

        // Завершённые вызовы: все исходы, ошибка и длительность.
        final outcomes = <CallOutcome?, String>{
          CallOutcome.missed: 'Пропущенный звонок',
          CallOutcome.rejected: 'Вызов отклонён',
          CallOutcome.declined: 'Вызов отклонён',
          CallOutcome.busy: 'Абонент занят',
          CallOutcome.failed: 'Не удалось позвонить',
          CallOutcome.answered: 'Звонок завершён',
          CallOutcome.ended: 'Звонок завершён',
          null: 'Звонок завершён',
        };
        for (final entry in outcomes.entries) {
          fake.emit(
            _session(
              callId: 'ended-${entry.key?.name ?? 'none'}',
              peerName: 'Pixel',
              incoming: true,
              phase: CallPhase.ended,
              connectedAt: now.subtract(const Duration(seconds: 125)),
              endedAt: now,
              outcome: entry.key,
              error: entry.key == CallOutcome.failed
                  ? 'Таймаут соединения'
                  : null,
            ),
          );
          await tester.pump();
          expect(find.text(entry.value), findsOneWidget);
          expect(find.text('Длительность: 02:05'), findsOneWidget);
          if (entry.key == CallOutcome.failed) {
            expect(find.text('Таймаут соединения'), findsOneWidget);
          }
        }
        // Пропущенный исходящий = «Нет ответа», нулевая длительность скрыта.
        fake.emit(
          _session(
            callId: 'missed-out',
            incoming: false,
            phase: CallPhase.ended,
            outcome: CallOutcome.missed,
            connectedAt: now,
            endedAt: now.subtract(const Duration(seconds: 5)),
          ),
        );
        await tester.pump();
        expect(find.text('Нет ответа'), findsOneWidget);
        expect(find.textContaining('Длительность:'), findsNothing);
        await tester.tap(find.text('Закрыть'));
        await tester.pump();
        expect(fake.dismissCalls, 1);

        // Idle и null скрывают оверлей.
        fake.emit(_session(callId: 'idle-1', phase: CallPhase.idle));
        await tester.pump();
        expect(find.text('LAN Sync · E2EE-звонок'), findsNothing);
        expect(find.text('app-child'), findsOneWidget);
        fake.emit(null);
        await tester.pump();
        expect(find.text('LAN Sync · E2EE-звонок'), findsNothing);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        await fake.dispose();
        await disposeTestServices(tester, test);
      }
    });

    testWidgets('смена сервиса в didUpdateWidget переподписывает поток', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final test = await createTestServices(tester, isWindows: true);
      final first = _FakeVoiceCallService(test.services.db);
      final second = _FakeVoiceCallService(test.services.db);
      try {
        await tester.pumpWidget(
          testApp(
            test,
            CallOverlay(service: first, child: const Text('child')),
          ),
        );
        first.emit(_session(callId: 'first', phase: CallPhase.outgoingRinging));
        await tester.pump();
        expect(find.text('Отменить'), findsOneWidget);
        await tester.pumpWidget(
          testApp(
            test,
            CallOverlay(
              key: const ValueKey<String>('second-overlay'),
              service: second,
              child: const Text('child'),
            ),
          ),
        );
        await tester.pump();
        expect(find.text('Отменить'), findsNothing);
        first.emit(_session(callId: 'first-2', phase: CallPhase.connecting));
        await tester.pump();
        expect(find.text('Соединение…'), findsNothing);
        second.emit(
          _session(
            callId: 'second',
            incoming: true,
            phase: CallPhase.incomingRinging,
          ),
        );
        await tester.pump();
        expect(find.text('Принять'), findsOneWidget);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        await first.dispose();
        await second.dispose();
        await disposeTestServices(tester, test);
      }
    });
  });

  group('CallHistoryDialog', () {
    testWidgets('история, длительности, ошибки, очистка и пустое состояние', (
      tester,
    ) async {
      final test = await createTestServices(tester, isWindows: true);
      try {
        final base = DateTime.utc(2026, 12, 31, 9);
        final entries = <CallHistoryEntry>[
          CallHistoryEntry(
            id: 'h1',
            callId: 'c1',
            peerId: 'p1',
            peerName: 'Pixel',
            incoming: true,
            outcome: CallOutcome.missed,
            startedAt: base,
            endedAt: base,
            durationMs: 0,
            error: 'Не ответил',
          ),
          CallHistoryEntry(
            id: 'h2',
            callId: 'c2',
            peerId: 'p2',
            peerName: 'Office PC',
            incoming: false,
            outcome: CallOutcome.answered,
            startedAt: base,
            connectedAt: base.add(const Duration(seconds: 1)),
            endedAt: base.add(const Duration(seconds: 66)),
            durationMs: 65000,
          ),
          CallHistoryEntry(
            id: 'h3',
            callId: 'c3',
            peerId: 'p1',
            peerName: '  ',
            incoming: true,
            outcome: CallOutcome.rejected,
            startedAt: base,
            endedAt: base,
            durationMs: 0,
          ),
          CallHistoryEntry(
            id: 'h4',
            callId: 'c4',
            peerId: 'p3',
            peerName: 'Tablet',
            incoming: false,
            outcome: CallOutcome.failed,
            startedAt: base,
            endedAt: base,
            durationMs: 0,
            error: 'Таймаут',
          ),
          CallHistoryEntry(
            id: 'h5',
            callId: 'c5',
            peerId: 'p4',
            peerName: 'Laptop',
            incoming: false,
            outcome: CallOutcome.busy,
            startedAt: base,
            endedAt: base,
            durationMs: 0,
          ),
        ];
        await tester.runAsync(
          () => test.services.db.setKv(
            KvKeys.callHistory,
            jsonEncode(entries.map((e) => e.toJson()).toList()),
          ),
        );
        await tester.pumpWidget(
          testApp(
            test,
            Scaffold(body: CallHistoryDialog(service: test.services.voiceCall)),
          ),
        );
        await _flush(tester);
        expect(find.text('Журнал звонков'), findsOneWidget);
        expect(find.text('Pixel'), findsOneWidget);
        expect(find.text('Office PC'), findsOneWidget);
        expect(find.text('Устройство'), findsOneWidget);
        expect(find.text('Пропущен'), findsOneWidget);
        expect(find.text('Отвечен'), findsOneWidget);
        expect(find.text('Отклонён'), findsWidgets);
        expect(find.text('Ошибка'), findsOneWidget);
        expect(find.text('Занято'), findsOneWidget);
        expect(find.text('Не ответил'), findsOneWidget);
        expect(find.text('Таймаут'), findsOneWidget);
        expect(find.text('01:05'), findsOneWidget);

        await tester.tap(find.text('Очистить журнал'));
        await _flush(tester);
        expect(find.text('Очистить журнал звонков?'), findsOneWidget);
        await tester.tap(find.text('Отмена').last);
        await _flush(tester);
        expect(find.text('Pixel'), findsOneWidget);

        await tester.tap(find.text('Очистить журнал'));
        await _flush(tester);
        await tester.tap(find.text('Очистить').last);
        await _flush(tester);
        expect(find.text('Звонков пока нет'), findsOneWidget);
        expect(find.text('Очистить журнал'), findsNothing);
        await tester.tap(find.text('Закрыть'));
        await _flush(tester);
        expect(tester.takeException(), isNull);
      } finally {
        await disposeTestServices(tester, test);
      }
    });

    testWidgets('ошибки загрузки/очистки и повтор', (tester) async {
      final test = await createTestServices(tester, isWindows: true);
      final fake = _HistoryFakeService(test.services.db);
      fake.entries = <CallHistoryEntry>[
        CallHistoryEntry(
          id: 'h1',
          callId: 'c1',
          peerId: 'p1',
          peerName: 'Pixel',
          incoming: true,
          outcome: CallOutcome.declined,
          startedAt: DateTime.utc(2026, 12, 31, 10),
          endedAt: DateTime.utc(2026, 12, 31, 10),
          durationMs: 0,
        ),
      ];
      try {
        await tester.pumpWidget(
          testApp(test, Scaffold(body: CallHistoryDialog(service: fake))),
        );
        await _flush(tester);
        expect(
          find.textContaining('Не удалось загрузить журнал звонков'),
          findsOneWidget,
        );
        fake.failLoad = false;
        await tester.tap(find.text('Повторить'));
        await _flush(tester);
        expect(find.text('Pixel'), findsOneWidget);
        expect(find.text('Отклонён'), findsOneWidget);
        expect(find.text('Очистить журнал'), findsOneWidget);

        fake.failClear = true;
        await tester.tap(find.text('Очистить журнал'));
        await _flush(tester);
        await tester.tap(find.text('Очистить').last);
        await _flush(tester);
        expect(
          find.textContaining('Не удалось очистить журнал звонков'),
          findsOneWidget,
        );
        fake.failClear = false;
        await tester.tap(find.text('Повторить'));
        await _flush(tester);
        expect(find.text('Pixel'), findsOneWidget);
        expect(fake.loadCalls, greaterThanOrEqualTo(3));
        expect(fake.clearCalls, 1);
      } finally {
        await disposeTestServices(tester, test);
      }
    });

    testWidgets('пустая история без кнопки очистки', (tester) async {
      final test = await createTestServices(tester, isWindows: true);
      try {
        await tester.pumpWidget(
          testApp(
            test,
            Scaffold(body: CallHistoryDialog(service: test.services.voiceCall)),
          ),
        );
        await _flush(tester);
        expect(find.text('Звонков пока нет'), findsOneWidget);
        expect(find.text('Очистить журнал'), findsNothing);
        expect(find.text('Закрыть'), findsOneWidget);
      } finally {
        await disposeTestServices(tester, test);
      }
    });
  });
}
