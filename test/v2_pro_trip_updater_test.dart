import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lan_sync/core/updates/update_manifest.dart';
import 'package:lan_sync/v2/pro/pro_modules.dart';

class _FakeTelemetry implements TelemetryProvider {
  TelemetrySnapshot snapshot = TelemetrySnapshot(
    timestamp: DateTime.utc(2026, 1, 1, 12),
  );
  int calls = 0;

  @override
  Future<TelemetrySnapshot> read() async {
    calls++;
    return snapshot;
  }
}

class _FakePowerMonitor implements PowerSessionMonitor {
  final StreamController<PowerSessionEvent> _controller =
      StreamController<PowerSessionEvent>.broadcast();
  int startCount = 0;
  int stopCount = 0;

  @override
  Stream<PowerSessionEvent> get events => _controller.stream;

  void emit(PowerSessionEvent event) {
    _controller.add(event);
  }

  @override
  Future<void> start() async {
    startCount++;
  }

  @override
  Future<void> stop() async {
    stopCount++;
  }

  Future<void> dispose() => _controller.close();
}

class _FakePublisher implements ControlChannelPublisher {
  final List<ControlAlarm> alarms = <ControlAlarm>[];
  final List<Map<String, dynamic>> statuses = <Map<String, dynamic>>[];

  @override
  Future<void> publishAlarm(ControlAlarm alarm) async {
    alarms.add(alarm);
  }

  @override
  Future<void> publishStatus(Map<String, dynamic> status) async {
    statuses.add(Map<String, dynamic>.from(status));
  }
}

class _FakeLockHandler implements PanicLockHandler {
  int calls = 0;

  @override
  Future<void> execute() async {
    calls++;
  }
}

class _FakeHotWatcher implements HotFolderWatcher {
  final StreamController<HotFolderEvent> _controller =
      StreamController<HotFolderEvent>.broadcast();
  final List<String> started = <String>[];
  final List<String> stopped = <String>[];
  bool disposed = false;

  @override
  Stream<HotFolderEvent> get events => _controller.stream;

  void emit(HotFolderEvent event) {
    _controller.add(event);
  }

  @override
  Future<void> startWatching(HotFolderRule rule) async {
    started.add(rule.id);
  }

  @override
  Future<void> stopWatching(String ruleId) async {
    stopped.add(ruleId);
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    if (!_controller.isClosed) {
      await _controller.close();
    }
  }
}

class _FakeDispatcher implements HotFolderDispatcher {
  final List<String> processed = <String>[];
  final Set<String> failingPaths = <String>{};

  @override
  Future<void> dispatch(HotFolderRule rule, String path) async {
    if (failingPaths.contains(path)) {
      throw const TripGuardException('Сбой обработчика');
    }
    processed.add('${rule.id}:${rule.action.name}:$path');
  }
}

TelemetrySnapshot _snapshot({
  double? cpu,
  double? gpu,
  double? nvme,
  bool? smart,
  double? memory,
  double? diskFree,
  double? battery,
  bool? charging,
  List<StuckProcess> stuck = const <StuckProcess>[],
}) {
  return TelemetrySnapshot(
    timestamp: DateTime.utc(2026, 1, 1, 12),
    cpuTempC: cpu,
    gpuTempC: gpu,
    nvmeTempC: nvme,
    smartHealthy: smart,
    memoryUsedPercent: memory,
    diskFreePercent: diskFree,
    batteryPercent: battery,
    batteryCharging: charging,
    stuckProcesses: stuck,
  );
}

class _FakeReleaseClient implements GitHubReleaseClient {
  _FakeReleaseClient({required this.release});

  RemoteRelease release;
  final Map<String, List<int>> assetBytes = <String, List<int>>{};
  final List<String> downloadedNames = <String>[];
  final List<SelfUpdateChannel> requestedChannels = <SelfUpdateChannel>[];

  @override
  Future<RemoteRelease> fetchLatest({
    required String repository,
    required SelfUpdateChannel channel,
  }) async {
    requestedChannels.add(channel);
    return release;
  }

  @override
  Future<Uint8List> downloadAsset(
    RemoteReleaseAsset asset, {
    required int maxBytes,
  }) async {
    downloadedNames.add(asset.name);
    final bytes = assetBytes[asset.name];
    if (bytes == null) {
      throw SelfUpdateException('Нет ассета ${asset.name}');
    }
    if (bytes.length > maxBytes) {
      throw const SelfUpdateException('Ассет превышает лимит');
    }
    return Uint8List.fromList(bytes);
  }
}

class _FakeAtomicFs implements AtomicFs {
  final Map<String, List<int>> files = <String, List<int>>{};
  final Set<String> directories = <String>{};
  String? failRenameContains;
  int renameCalls = 0;

  static String _norm(String path) {
    var value = path.trim().replaceAll('\\', '/');
    while (value.length > 1 && value.endsWith('/')) {
      value = value.substring(0, value.length - 1);
    }
    return value;
  }

  @override
  Future<void> createDirectory(String path) async {
    directories.add(_norm(path));
  }

  @override
  Future<bool> exists(String path) async {
    return files.containsKey(_norm(path));
  }

  @override
  Future<void> writeFile(String path, List<int> bytes) async {
    files[_norm(path)] = List<int>.from(bytes);
  }

  @override
  Future<List<int>> readFile(String path) async {
    final value = files[_norm(path)];
    if (value == null) {
      throw StateError('Нет файла $path');
    }
    return List<int>.from(value);
  }

  @override
  Future<void> rename(String from, String to) async {
    renameCalls++;
    final source = _norm(from);
    final target = _norm(to);
    final fail = failRenameContains;
    if (fail != null && source.contains(fail)) {
      throw StateError('Имитация сбоя rename: $from');
    }
    final data = files.remove(source);
    if (data == null) {
      throw StateError('Нет файла $from');
    }
    files[target] = data;
  }

  @override
  Future<void> delete(String path) async {
    files.remove(_norm(path));
  }

  @override
  Future<void> deleteRecursive(String path) async {
    final normalized = _norm(path);
    final prefix = '$normalized/';
    files.removeWhere((key, _) => key == normalized || key.startsWith(prefix));
    directories.removeWhere(
      (key) => key == normalized || key.startsWith(prefix),
    );
  }
}

class _FakeRestartLauncher implements SelfRestartLauncher {
  int calls = 0;

  @override
  Future<void> restart() async {
    calls++;
  }
}

class _FakeApkInstaller implements AndroidApkInstaller {
  bool ok = true;
  String status = 'started';
  String? message;
  final List<String> paths = <String>[];
  final List<String> expectedHashes = <String>[];

  @override
  Future<AndroidInstallResult> install(
    String path, {
    required String expectedSha256,
  }) async {
    paths.add(path);
    expectedHashes.add(expectedSha256);
    return AndroidInstallResult(
      ok: ok,
      status: status,
      message: message ?? (ok ? 'Системный установщик запущен' : 'Ошибка'),
    );
  }
}

class _FakeFileWriter implements StagedFileWriter {
  String? lastName;
  List<int>? lastBytes;
  int calls = 0;

  @override
  Future<String> writeTempFile(String name, List<int> bytes) async {
    calls++;
    lastName = name;
    lastBytes = List<int>.from(bytes);
    return '/tmp/$name';
  }
}

class _FakeExtractor implements UpdateArchiveExtractor {
  Map<String, List<int>> files = <String, List<int>>{};
  int calls = 0;

  @override
  Map<String, List<int>> extract(List<int> archiveBytes) {
    calls++;
    return files;
  }
}

class _UpdaterFixture {
  _UpdaterFixture({
    required this.keyPair,
    required this.publicKeyBase64,
    required this.manifestMap,
    required this.archiveBytes,
    required this.apkBytes,
    required this.client,
    required this.kv,
    required this.fs,
    required this.restart,
    required this.installer,
    required this.writer,
    required this.extractor,
    required this.service,
  });

  final SimpleKeyPair keyPair;
  final String publicKeyBase64;
  final Map<String, dynamic> manifestMap;
  final Uint8List archiveBytes;
  final Uint8List apkBytes;
  final _FakeReleaseClient client;
  final InMemoryProKvStore kv;
  final _FakeAtomicFs fs;
  final _FakeRestartLauncher restart;
  final _FakeApkInstaller installer;
  final _FakeFileWriter writer;
  final _FakeExtractor extractor;
  final SelfUpdaterService service;

  void seedOldInstall() {
    fs.files['/app/app.exe'] = <int>[1, 1, 1];
    fs.files['/app/service.exe'] = <int>[2, 2, 2];
    fs.files['/app/old-only.txt'] = <int>[3, 3, 3];
  }

  Future<void> dispose() => service.dispose();
}

Future<_UpdaterFixture> _makeUpdater({
  String version = '4.1.0',
  int build = 34,
  int rolloutPercent = 100,
  String manifestChannel = 'stable',
  SelfUpdateChannel clientChannel = SelfUpdateChannel.stable,
  bool prerelease = false,
  bool draft = false,
  bool tamperSignature = false,
  bool omitSignature = false,
  String? windowsShaOverride,
  String? androidShaOverride,
  SelfUpdatePlatform platform = SelfUpdatePlatform.windows,
  DateTime Function()? clock,
}) async {
  final keyPair = await Ed25519().newKeyPair();
  final publicKey = await keyPair.extractPublicKey();
  final archiveBytes = Uint8List.fromList(<int>[10, 20, 30, 40]);
  final apkBytes = Uint8List.fromList(<int>[50, 60, 70, 80, 90]);
  final archiveSha = crypto.sha256.convert(archiveBytes).toString();
  final apkSha = crypto.sha256.convert(apkBytes).toString();
  final manifestMap = <String, dynamic>{
    'version': version,
    'build': build,
    'notes': 'Release $version',
    'channel': manifestChannel,
    'rollout': <String, dynamic>{'percent': rolloutPercent},
    'keyId': 'test-key',
    'assets': <String, dynamic>{
      'windows': <String, dynamic>{
        'name': 'lan-sync-windows-x64.zip',
        'sha256': windowsShaOverride ?? archiveSha,
        'size': archiveBytes.length,
      },
      'android': <String, dynamic>{
        'name': 'lan-sync-android-universal.apk',
        'sha256': androidShaOverride ?? apkSha,
        'size': apkBytes.length,
      },
    },
  };
  if (!omitSignature) {
    final signature = await Ed25519().sign(
      utf8.encode(canonicalUpdateManifestPayload(manifestMap)),
      keyPair: keyPair,
    );
    manifestMap['signature'] = tamperSignature
        ? base64Encode(List<int>.filled(64, 7))
        : base64Encode(signature.bytes);
  }
  final manifestBytes = Uint8List.fromList(
    utf8.encode(jsonEncode(manifestMap)),
  );
  final manifestAsset = RemoteReleaseAsset(
    name: SelfUpdaterService.manifestAssetName,
    downloadUrl:
        'https://github.com/test/repo/releases/download/v$version/${SelfUpdaterService.manifestAssetName}',
    size: manifestBytes.length,
  );
  final winAsset = RemoteReleaseAsset(
    name: 'lan-sync-windows-x64.zip',
    downloadUrl:
        'https://github.com/test/repo/releases/download/v$version/lan-sync-windows-x64.zip',
    size: archiveBytes.length,
  );
  final apkAsset = RemoteReleaseAsset(
    name: 'lan-sync-android-universal.apk',
    downloadUrl:
        'https://github.com/test/repo/releases/download/v$version/lan-sync-android-universal.apk',
    size: apkBytes.length,
  );
  final release = RemoteRelease(
    tagName: 'v$version',
    prerelease: prerelease,
    draft: draft,
    assets: <String, RemoteReleaseAsset>{
      manifestAsset.name: manifestAsset,
      winAsset.name: winAsset,
      apkAsset.name: apkAsset,
    },
  );
  final client = _FakeReleaseClient(release: release)
    ..assetBytes[manifestAsset.name] = manifestBytes
    ..assetBytes[winAsset.name] = archiveBytes
    ..assetBytes[apkAsset.name] = apkBytes;
  final kv = InMemoryProKvStore();
  final fs = _FakeAtomicFs();
  final restart = _FakeRestartLauncher();
  final installer = _FakeApkInstaller();
  final writer = _FakeFileWriter();
  final extractor = _FakeExtractor()
    ..files = <String, List<int>>{
      'app.exe': <int>[9, 9, 9],
      'service.exe': <int>[8, 8, 8],
      'new.dll': <int>[7, 7, 7],
    };
  final service = SelfUpdaterService(
    releaseClient: client,
    kvStore: kv,
    fs: fs,
    apkInstaller: installer,
    fileWriter: writer,
    restartLauncher: restart,
    archiveExtractor: extractor,
    config: SelfUpdaterConfig(
      repository: 'test/repo',
      channel: clientChannel,
      platform: platform,
      manifestPublicKey: base64Encode(publicKey.bytes),
      windowsInstallDir: '/app',
      windowsBackupDir: '/app.old',
      windowsStagingDir: '/app.staging',
    ),
    clock: clock,
  );
  return _UpdaterFixture(
    keyPair: keyPair,
    publicKeyBase64: base64Encode(publicKey.bytes),
    manifestMap: manifestMap,
    archiveBytes: archiveBytes,
    apkBytes: apkBytes,
    client: client,
    kv: kv,
    fs: fs,
    restart: restart,
    installer: installer,
    writer: writer,
    extractor: extractor,
    service: service,
  );
}

void main() {
  group('Trip Guard / телеметрия / hot folders', () {
    test('пороги телеметрии, алерты и cooldown', () async {
      var now = DateTime.utc(2026, 1, 1, 12);
      final telemetry = _FakeTelemetry();
      final monitor = _FakePowerMonitor();
      addTearDown(monitor.dispose);
      final publisher = _FakePublisher();
      final lock = _FakeLockHandler();
      final service = TripGuardService(
        telemetry: telemetry,
        powerMonitor: monitor,
        publisher: publisher,
        panicLockHandler: lock,
        config: const TripGuardConfig(
          pollInterval: Duration(hours: 1),
          alertCooldown: Duration(minutes: 5),
        ),
        clock: () => now,
      );
      addTearDown(service.dispose);

      final healthy = _snapshot(
        cpu: 60,
        gpu: 60,
        nvme: 50,
        smart: true,
        memory: 50,
        diskFree: 40,
        battery: 80,
        charging: false,
      );
      expect(service.evaluate(healthy), isEmpty);
      expect(service.lastSnapshot, isNull);

      final bad = _snapshot(
        cpu: 95,
        gpu: 90,
        nvme: 80,
        smart: false,
        memory: 95,
        diskFree: 3,
        battery: 5,
        charging: false,
        stuck: const <StuckProcess>[
          StuckProcess(
            name: 'chrome.exe',
            pid: 123,
            cpuPercent: 90,
            hungMinutes: 7,
          ),
        ],
      );
      final alerts = service.evaluate(bad);
      expect(alerts, hasLength(8));
      final codes = alerts.map((alert) => alert.code).toSet();
      expect(
        codes,
        containsAll(<String>[
          'cpu_temp',
          'gpu_temp',
          'nvme_temp',
          'smart_health',
          'memory_used',
          'disk_free',
          'battery_low',
          'stuck_process:chrome.exe:123',
        ]),
      );
      expect(
        alerts.firstWhere((alert) => alert.code == 'cpu_temp').severity,
        AlertSeverity.critical,
      );
      expect(
        alerts.firstWhere((alert) => alert.code == 'battery_low').severity,
        AlertSeverity.warning,
      );

      expect(service.evaluate(bad), isEmpty);
      now = now.add(const Duration(minutes: 6));
      expect(service.evaluate(bad), hasLength(8));

      final charging = _snapshot(battery: 5, charging: true);
      expect(
        service
            .evaluate(charging)
            .where((alert) => alert.code == 'battery_low'),
        isEmpty,
      );

      telemetry.snapshot = bad;
      now = now.add(const Duration(minutes: 10));
      final polled = await service.poll();
      expect(polled, hasLength(8));
      expect(service.lastSnapshot, isNotNull);
      expect(service.alerts.length, greaterThanOrEqualTo(8));
    });

    test(
      'тревога в #control при несанкционированном событии и Panic Lock',
      () async {
        var now = DateTime.utc(2026, 1, 1, 12);
        final monitor = _FakePowerMonitor();
        addTearDown(monitor.dispose);
        final publisher = _FakePublisher();
        final lock = _FakeLockHandler();
        final service = TripGuardService(
          telemetry: _FakeTelemetry(),
          powerMonitor: monitor,
          publisher: publisher,
          panicLockHandler: lock,
          config: const TripGuardConfig(
            pollInterval: Duration(hours: 1),
            panicLockOnUnauthorized: false,
          ),
          clock: () => now,
        );
        addTearDown(service.dispose);
        await service.start();
        expect(monitor.startCount, 1);
        expect(service.isRunning, isTrue);

        service.arm();
        monitor.emit(
          PowerSessionEvent(
            type: PowerSessionEventType.unlock,
            timestamp: now,
            userName: 'Intruder',
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(publisher.alarms, hasLength(1));
        expect(publisher.alarms.single.type, 'unauthorized_power_event');
        expect(publisher.alarms.single.details['event'], 'unlock');
        expect(lock.calls, 0);

        service.arm(expectedWindow: const Duration(seconds: 10));
        monitor.emit(
          PowerSessionEvent(
            type: PowerSessionEventType.powerOn,
            timestamp: now,
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(publisher.alarms, hasLength(1));

        monitor.emit(
          PowerSessionEvent(type: PowerSessionEventType.resume, timestamp: now),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(publisher.alarms, hasLength(2));

        service.disarm();
        monitor.emit(
          PowerSessionEvent(type: PowerSessionEventType.login, timestamp: now),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(publisher.alarms, hasLength(2));

        await service.publishStatus();
        expect(publisher.statuses, hasLength(1));
        expect(publisher.statuses.single['armed'], isFalse);

        await service.panicLock();
        expect(service.isPanicLocked, isTrue);
        expect(lock.calls, 1);
        expect(publisher.alarms.last.type, 'panic_lock');
        await expectLater(
          _neverServiceStart(service),
          throwsA(isA<TripGuardException>()),
        );
        await service.unlock();
        expect(service.isPanicLocked, isFalse);

        final panicMonitor = _FakePowerMonitor();
        addTearDown(panicMonitor.dispose);
        final panicPublisher = _FakePublisher();
        final panicLock = _FakeLockHandler();
        final autoPanic = TripGuardService(
          telemetry: _FakeTelemetry(),
          powerMonitor: panicMonitor,
          publisher: panicPublisher,
          panicLockHandler: panicLock,
          config: const TripGuardConfig(
            pollInterval: Duration(hours: 1),
            panicLockOnUnauthorized: true,
          ),
          clock: () => now,
        );
        addTearDown(autoPanic.dispose);
        await autoPanic.start();
        autoPanic.arm();
        panicMonitor.emit(
          PowerSessionEvent(type: PowerSessionEventType.unlock, timestamp: now),
        );
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(panicPublisher.alarms, isNotEmpty);
        expect(
          panicPublisher.alarms.any((alarm) => alarm.type == 'panic_lock'),
          isTrue,
        );
        expect(panicLock.calls, 1);
        expect(autoPanic.isPanicLocked, isTrue);
        await autoPanic.stop();
        expect(panicMonitor.stopCount, greaterThanOrEqualTo(1));
      },
    );

    test('hot folders: фильтры, дебаунс, лимиты и пересылка', () async {
      var now = DateTime.utc(2026, 1, 1, 12);
      final watcher = _FakeHotWatcher();
      final dispatcher = _FakeDispatcher();
      final service = HotFolderService(
        watcher: watcher,
        dispatcher: dispatcher,
        config: const HotFolderConfig(
          maxRules: 2,
          maxEventsPerMinutePerRule: 3,
          maxAuditEntries: 10,
        ),
        clock: () => now,
      );
      addTearDown(service.dispose);

      await service.addRule(
        const HotFolderRule(
          id: 'docs',
          path: 'C:\\Users\\Demo\\Inbox',
          action: HotFolderAction.forwardDocRadar,
          debounce: Duration(milliseconds: 800),
          allowedExtensions: <String>{'.pdf', 'docx'},
          maxFileBytes: 1000,
        ),
      );
      await service.addRule(
        const HotFolderRule(
          id: 'shots',
          path: 'C:/Users/Demo/Shots',
          action: HotFolderAction.ocr,
          debounce: Duration.zero,
        ),
      );
      await expectLater(
        service.addRule(
          const HotFolderRule(
            id: 'docs',
            path: 'C:/Other',
            action: HotFolderAction.indexFile,
          ),
        ),
        throwsA(isA<TripGuardException>()),
      );
      await expectLater(
        service.addRule(
          const HotFolderRule(
            id: 'third',
            path: 'C:/Third',
            action: HotFolderAction.ocr,
          ),
        ),
        throwsA(isA<TripGuardException>()),
      );
      await expectLater(
        service.addRule(
          const HotFolderRule(
            id: 'bad',
            path: 'C:/../Windows',
            action: HotFolderAction.ocr,
          ),
        ),
        throwsA(isA<TripGuardException>()),
      );

      await service.start();
      expect(service.isRunning, isTrue);
      expect(watcher.started, containsAll(<String>['docs', 'shots']));

      watcher.emit(
        HotFolderEvent(
          ruleId: 'docs',
          path: 'C:\\Users\\Demo\\Inbox\\report.pdf',
          timestamp: now,
          sizeBytes: 500,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(dispatcher.processed, <String>[
        'docs:forwardDocRadar:C:\\Users\\Demo\\Inbox\\report.pdf',
      ]);
      expect(service.recentResults.single.status, 'processed');

      final debounced = await service.handleEvent(
        HotFolderEvent(
          ruleId: 'docs',
          path: 'C:\\Users\\Demo\\Inbox\\report.pdf',
          timestamp: now,
        ),
      );
      expect(debounced.status, 'debounced');
      expect(dispatcher.processed, hasLength(1));

      now = now.add(const Duration(milliseconds: 900));
      final afterDebounce = await service.handleEvent(
        HotFolderEvent(
          ruleId: 'docs',
          path: 'C:\\Users\\Demo\\Inbox\\report.pdf',
          timestamp: now,
        ),
      );
      expect(afterDebounce.status, 'processed');
      expect(dispatcher.processed, hasLength(2));

      expect(
        (await service.handleEvent(
          HotFolderEvent(
            ruleId: 'docs',
            path: 'C:\\Users\\Demo\\Inbox\\..\\Secret\\x.pdf',
            timestamp: now,
          ),
        )).status,
        'outside_root',
      );
      expect(
        (await service.handleEvent(
          HotFolderEvent(
            ruleId: 'docs',
            path: 'C:\\Users\\Demo\\InboxOther\\x.pdf',
            timestamp: now,
          ),
        )).status,
        'outside_root',
      );
      expect(
        (await service.handleEvent(
          HotFolderEvent(
            ruleId: 'docs',
            path: 'C:\\Users\\Demo\\Inbox\\virus.exe',
            timestamp: now,
          ),
        )).status,
        'extension_blocked',
      );
      expect(
        (await service.handleEvent(
          HotFolderEvent(
            ruleId: 'docs',
            path: r'C:\Users\Demo\Inbox\~$report.pdf',
            timestamp: now,
          ),
        )).status,
        'temp_file',
      );
      expect(
        (await service.handleEvent(
          HotFolderEvent(
            ruleId: 'docs',
            path: 'C:\\Users\\Demo\\Inbox\\big.pdf',
            timestamp: now,
            sizeBytes: 2000,
          ),
        )).status,
        'too_large',
      );
      expect(
        (await service.handleEvent(
          HotFolderEvent(
            ruleId: 'unknown',
            path: 'C:\\Users\\Demo\\Inbox\\a.pdf',
            timestamp: now,
          ),
        )).status,
        'rule_not_found',
      );

      for (var i = 0; i < 3; i++) {
        final result = await service.handleEvent(
          HotFolderEvent(
            ruleId: 'shots',
            path: 'C:/Users/Demo/Shots/shot$i.png',
            timestamp: now,
          ),
        );
        expect(result.status, 'processed');
      }
      final limited = await service.handleEvent(
        HotFolderEvent(
          ruleId: 'shots',
          path: 'C:/Users/Demo/Shots/shot4.png',
          timestamp: now,
        ),
      );
      expect(limited.status, 'rate_limited');
      now = now.add(const Duration(seconds: 61));
      expect(
        (await service.handleEvent(
          HotFolderEvent(
            ruleId: 'shots',
            path: 'C:/Users/Demo/Shots/shot5.png',
            timestamp: now,
          ),
        )).status,
        'processed',
      );

      dispatcher.failingPaths.add('C:/Users/Demo/Shots/fail.png');
      final failed = await service.handleEvent(
        HotFolderEvent(
          ruleId: 'shots',
          path: 'C:/Users/Demo/Shots/fail.png',
          timestamp: now.add(const Duration(seconds: 2)),
        ),
      );
      expect(failed.status, 'error');
      expect(failed.error, contains('Сбой'));

      await service.panicLock();
      expect(service.isPanicLocked, isTrue);
      final blocked = await service.handleEvent(
        HotFolderEvent(
          ruleId: 'shots',
          path: 'C:/Users/Demo/Shots/after-panic.png',
          timestamp: now.add(const Duration(seconds: 3)),
        ),
      );
      expect(blocked.status, 'panic_locked');
      await expectLater(service.start(), throwsA(isA<TripGuardException>()));
      await service.unlock();
      await service.stop();
      expect(service.isRunning, isFalse);
      expect(watcher.stopped, containsAll(<String>['docs', 'shots']));
    });
  });

  group('Self-Updater', () {
    test('неверная Ed25519-подпись и отсутствие подписи отклоняются', () async {
      final tampered = await _makeUpdater(tamperSignature: true);
      addTearDown(tampered.dispose);
      final tamperedResult = await tampered.service.checkForUpdate(
        currentVersion: '4.0.0',
        currentBuild: 33,
      );
      expect(tamperedResult.status, SelfUpdateCheckStatus.error);
      expect(tamperedResult.error, contains('подпись'));
      expect(tampered.service.state.phase, SelfUpdatePhase.error);
      expect(tampered.client.downloadedNames, <String>[
        SelfUpdaterService.manifestAssetName,
      ]);

      final unsigned = await _makeUpdater(omitSignature: true);
      addTearDown(unsigned.dispose);
      final unsignedResult = await unsigned.service.checkForUpdate(
        currentVersion: '4.0.0',
        currentBuild: 33,
      );
      expect(unsignedResult.status, SelfUpdateCheckStatus.error);
      expect(unsignedResult.error, contains('не подписан'));
    });

    test('неверный SHA-256 ассета отклоняется до установки', () async {
      final fixture = await _makeUpdater(windowsShaOverride: '0' * 64);
      addTearDown(fixture.dispose);
      final check = await fixture.service.checkForUpdate(
        currentVersion: '4.0.0',
        currentBuild: 33,
      );
      expect(check.status, SelfUpdateCheckStatus.available);
      expect(check.asset!.sha256, '0' * 64);
      final download = await fixture.service.downloadAndVerify();
      expect(download.success, isFalse);
      expect(download.phase, SelfUpdatePhase.error);
      expect(download.error, contains('SHA-256'));
      expect(fixture.extractor.calls, 0);
      expect(fixture.restart.calls, 0);
      expect(fixture.fs.files, isEmpty);
    });

    test('успешная атомарная замена Windows на fake-fs и откат', () async {
      final fixture = await _makeUpdater();
      addTearDown(fixture.dispose);
      fixture.seedOldInstall();
      final check = await fixture.service.checkForUpdate(
        currentVersion: '4.0.0',
        currentBuild: 33,
      );
      expect(check.status, SelfUpdateCheckStatus.available);
      expect(check.manifest!.version, '4.1.0');
      expect(fixture.service.state.phase, SelfUpdatePhase.available);

      final download = await fixture.service.downloadAndVerify();
      expect(download.success, isTrue);
      expect(download.phase, SelfUpdatePhase.readyToInstall);
      expect(fixture.service.downloadedBytesCount, fixture.archiveBytes.length);
      expect(fixture.fs.files['/app/app.exe'], <int>[1, 1, 1]);

      final install = await fixture.service.installDownloaded();
      expect(install.success, isTrue);
      expect(install.phase, SelfUpdatePhase.completed);
      expect(install.filesWritten, 3);
      expect(install.restarted, isTrue);
      expect(fixture.restart.calls, 1);
      expect(fixture.fs.files['/app/app.exe'], <int>[9, 9, 9]);
      expect(fixture.fs.files['/app/service.exe'], <int>[8, 8, 8]);
      expect(fixture.fs.files['/app/new.dll'], <int>[7, 7, 7]);
      expect(fixture.fs.files['/app/old-only.txt'], <int>[3, 3, 3]);
      expect(fixture.fs.files['/app.old/app.exe'], <int>[1, 1, 1]);
      expect(fixture.fs.files['/app.old/service.exe'], <int>[2, 2, 2]);
      final journal = jsonDecode(
        fixture.kv.values[WindowsAtomicReplacer.journalKey]!,
      ) as Map<String, dynamic>;
      expect(journal['stage'], 'completed');

      final rollback = await fixture.service.rollbackWindows();
      expect(rollback.success, isTrue);
      expect(rollback.phase, SelfUpdatePhase.rolledBack);
      expect(rollback.rolledBack, isTrue);
      expect(fixture.fs.files['/app/app.exe'], <int>[1, 1, 1]);
      expect(fixture.fs.files['/app/service.exe'], <int>[2, 2, 2]);
      expect(fixture.fs.files.containsKey('/app/new.dll'), isFalse);
      expect(fixture.fs.files['/app/old-only.txt'], <int>[3, 3, 3]);
      final rolledJournal = jsonDecode(
        fixture.kv.values[WindowsAtomicReplacer.journalKey]!,
      ) as Map<String, dynamic>;
      expect(rolledJournal['stage'], 'rolled_back');
    });

    test(
      'сбой замены откатывает файлы, восстановление после перезапуска',
      () async {
        final fixture = await _makeUpdater();
        addTearDown(fixture.dispose);
        fixture.seedOldInstall();
        fixture.fs.failRenameContains = 'app.exe';
        final check = await fixture.service.checkForUpdate(
          currentVersion: '4.0.0',
          currentBuild: 33,
        );
        expect(check.status, SelfUpdateCheckStatus.available);
        expect((await fixture.service.downloadAndVerify()).success, isTrue);
        final install = await fixture.service.installDownloaded();
        expect(install.success, isFalse);
        expect(install.rolledBack, isTrue);
        expect(install.phase, SelfUpdatePhase.rolledBack);
        expect(install.error, contains('откат'));
        expect(fixture.restart.calls, 0);
        expect(fixture.fs.files['/app/app.exe'], <int>[1, 1, 1]);
        expect(fixture.fs.files['/app/service.exe'], <int>[2, 2, 2]);
        expect(fixture.fs.files.containsKey('/app/new.dll'), isFalse);
        final journal = jsonDecode(
          fixture.kv.values[WindowsAtomicReplacer.journalKey]!,
        ) as Map<String, dynamic>;
        expect(journal['stage'], 'rolled_back');

        final recover = await _makeUpdater();
        addTearDown(recover.dispose);
        recover.fs.files['/app/app.exe'] = <int>[9, 9, 9];
        recover.fs.files['/app.old/app.exe'] = <int>[1, 1, 1];
        recover.kv.values[WindowsAtomicReplacer.journalKey] = jsonEncode(
          <String, dynamic>{
            'stage': 'replacing',
            'version': '4.1.0',
            'installDir': '/app',
            'backupDir': '/app.old',
            'stagingDir': '/app.staging',
            'files': <String>['app.exe'],
            'existed': <String>['app.exe'],
            'updatedAt': DateTime.utc(2026, 1, 1).millisecondsSinceEpoch,
          },
        );
        final recovered = await recover.service.recoverAfterRestart();
        expect(recovered, isNotNull);
        expect(recovered!.success, isTrue);
        expect(recovered.recovered, isTrue);
        expect(recovered.rolledBack, isTrue);
        expect(recover.fs.files['/app/app.exe'], <int>[1, 1, 1]);
        final recoveredJournal = jsonDecode(
          recover.kv.values[WindowsAtomicReplacer.journalKey]!,
        ) as Map<String, dynamic>;
        expect(recoveredJournal['stage'], 'rolled_back');
      },
    );

    test('staged rollout и каналы stable/beta', () async {
      String? eligibleId;
      String? blockedId;
      for (
        var i = 0;
        i < 500 && (eligibleId == null || blockedId == null);
        i++
      ) {
        final id = 'device-$i';
        final bucket = SelfUpdateManifest.rolloutBucket(id, '4.1.0', 34);
        if (bucket < 50) {
          eligibleId ??= id;
        } else {
          blockedId ??= id;
        }
      }
      expect(eligibleId, isNotNull);
      expect(blockedId, isNotNull);

      final rollout = await _makeUpdater(rolloutPercent: 50);
      addTearDown(rollout.dispose);
      final skipped = await rollout.service.checkForUpdate(
        currentVersion: '4.0.0',
        currentBuild: 33,
        deviceId: blockedId,
      );
      expect(skipped.status, SelfUpdateCheckStatus.rolloutSkipped);
      final available = await rollout.service.checkForUpdate(
        currentVersion: '4.0.0',
        currentBuild: 33,
        deviceId: eligibleId,
      );
      expect(available.status, SelfUpdateCheckStatus.available);

      final stableBetaManifest = await _makeUpdater(manifestChannel: 'beta');
      addTearDown(stableBetaManifest.dispose);
      final rejected = await stableBetaManifest.service.checkForUpdate(
        currentVersion: '4.0.0',
        currentBuild: 33,
      );
      expect(rejected.status, SelfUpdateCheckStatus.error);
      expect(rejected.error, contains('Beta-манифест'));

      final beta = await _makeUpdater(
        manifestChannel: 'beta',
        clientChannel: SelfUpdateChannel.beta,
        prerelease: true,
      );
      addTearDown(beta.dispose);
      final betaResult = await beta.service.checkForUpdate(
        currentVersion: '4.0.0',
        currentBuild: 33,
      );
      expect(betaResult.status, SelfUpdateCheckStatus.available);
      expect(beta.client.requestedChannels, <SelfUpdateChannel>[
        SelfUpdateChannel.beta,
      ]);
      await beta.service.setChannel(SelfUpdateChannel.stable);
      expect(await beta.service.currentChannel(), SelfUpdateChannel.stable);
      expect(beta.kv.values[SelfUpdaterService.channelKvKey], 'stable');

      final stablePrerelease = await _makeUpdater(prerelease: true);
      addTearDown(stablePrerelease.dispose);
      final rehearsal = await stablePrerelease.service.checkForUpdate(
        currentVersion: '4.0.0',
        currentBuild: 33,
      );
      expect(rehearsal.status, SelfUpdateCheckStatus.error);
      expect(rehearsal.error, contains('pre-release'));

      final upToDate = await _makeUpdater();
      addTearDown(upToDate.dispose);
      final current = await upToDate.service.checkForUpdate(
        currentVersion: '4.1.0',
        currentBuild: 34,
      );
      expect(current.status, SelfUpdateCheckStatus.upToDate);
    });

    test(
      'Android APK по одной кнопке и отклонение неверного SHA-256',
      () async {
        final fixture = await _makeUpdater(
          platform: SelfUpdatePlatform.android,
        );
        addTearDown(fixture.dispose);
        final result = await fixture.service.oneClickUpdate(
          currentVersion: '4.0.0',
          currentBuild: 33,
        );
        expect(result.success, isTrue);
        expect(result.phase, SelfUpdatePhase.completed);
        expect(fixture.installer.paths, <String>[
          '/tmp/lan-sync-android-universal.apk',
        ]);
        expect(fixture.installer.expectedHashes.single, hasLength(64));
        expect(fixture.writer.lastBytes, fixture.apkBytes);
        expect(fixture.writer.lastName, 'lan-sync-android-universal.apk');
        expect(result.path, '/tmp/lan-sync-android-universal.apk');
        expect(fixture.restart.calls, 0);

        final failing = await _makeUpdater(
          platform: SelfUpdatePlatform.android,
        );
        addTearDown(failing.dispose);
        failing.installer
          ..ok = false
          ..status = 'permission_required'
          ..message = 'Нужно разрешение на установку';
        final failed = await failing.service.oneClickUpdate(
          currentVersion: '4.0.0',
          currentBuild: 33,
        );
        expect(failed.success, isFalse);
        expect(failed.phase, SelfUpdatePhase.error);
        expect(failed.error, 'permission_required');

        final badHash = await _makeUpdater(
          platform: SelfUpdatePlatform.android,
        );
        addTearDown(badHash.dispose);
        final check = await badHash.service.checkForUpdate(
          currentVersion: '4.0.0',
          currentBuild: 33,
        );
        expect(check.status, SelfUpdateCheckStatus.available);
        final apk = badHash.apkBytes;
        final wrongAsset = SelfUpdateAsset(
          name: 'lan-sync-android-universal.apk',
          downloadUrl:
              'https://github.com/test/repo/releases/download/v4.1.0/a.apk',
          size: apk.length,
          sha256: '0' * 64,
        );
        final rejected = await badHash.service.installAndroidUpdate(
          asset: wrongAsset,
          apkBytes: apk,
        );
        expect(rejected.success, isFalse);
        expect(rejected.error, contains('SHA-256'));
        expect(badHash.installer.paths, isEmpty);
        expect(badHash.writer.calls, 0);
      },
    );

    test('ZipUpdateArchiveExtractor: безопасная распаковка и zip-slip', () {
      const extractor = ZipUpdateArchiveExtractor();
      final archive = Archive()
        ..add(ArchiveFile.bytes('bin/app.exe', <int>[1, 2, 3]))
        ..add(ArchiveFile.bytes('config/app.json', utf8.encode('{"ok":true}')));
      final zip = ZipEncoder().encode(archive);
      final files = extractor.extract(zip);
      expect(files['bin/app.exe'], <int>[1, 2, 3]);
      expect(files['config/app.json'], utf8.encode('{"ok":true}'));

      final dangerous = Archive()
        ..add(ArchiveFile.bytes('../evil.exe', <int>[4, 5, 6]));
      final badZip = ZipEncoder().encode(dangerous);
      expect(
        () => extractor.extract(badZip),
        throwsA(isA<SelfUpdateException>()),
      );
    });

    test('HttpGitHubReleaseClient: GitHub Releases API и скачивание', () async {
      final requested = <String>[];
      final client = HttpGitHubReleaseClient(
        httpClient: MockClient((request) async {
          requested.add(request.url.toString());
          if (request.url.path.endsWith('/releases/latest')) {
            return http.Response.bytes(
              utf8.encode(
                jsonEncode(<String, dynamic>{
                  'tag_name': 'v4.1.0',
                  'prerelease': false,
                  'draft': false,
                  'assets': <dynamic>[
                    <String, dynamic>{
                      'name': 'lan-sync-update.json',
                      'browser_download_url':
                          'https://example.com/lan-sync-update.json',
                      'size': 12,
                    },
                  ],
                }),
              ),
              200,
            );
          }
          if (request.url.host == 'example.com') {
            return http.Response.bytes(<int>[1, 2, 3], 200);
          }
          return http.Response('not found', 404);
        }),
      );
      final release = await client.fetchLatest(
        repository: 'test/repo',
        channel: SelfUpdateChannel.stable,
      );
      expect(release.tagName, 'v4.1.0');
      expect(release.draft, isFalse);
      expect(release.prerelease, isFalse);
      final asset = release.assets['lan-sync-update.json'];
      expect(asset, isNotNull);
      expect(asset!.downloadUrl, 'https://example.com/lan-sync-update.json');
      final bytes = await client.downloadAsset(asset, maxBytes: 100);
      expect(bytes, <int>[1, 2, 3]);
      expect(requested.first, contains('/repos/test/repo/releases/latest'));
    });

    test('Panic Lock и статус ProModule', () async {
      final fixture = await _makeUpdater();
      addTearDown(fixture.dispose);
      expect(fixture.service.moduleId, ProModuleId.selfUpdater);
      await fixture.service.start();
      expect(fixture.service.isRunning, isTrue);
      await fixture.service.panicLock();
      expect(fixture.service.isPanicLocked, isTrue);
      expect(fixture.service.downloadedBytesCount, isNull);
      final blocked = await fixture.service.checkForUpdate(
        currentVersion: '4.0.0',
        currentBuild: 33,
      );
      expect(blocked.status, SelfUpdateCheckStatus.error);
      expect(blocked.message, contains('Panic Lock'));
      await expectLater(
        fixture.service.start(),
        throwsA(isA<SelfUpdateException>()),
      );
      await fixture.service.unlock();
      await fixture.service.start();
      expect(fixture.service.isRunning, isTrue);
      final status = fixture.service.status();
      expect(status['platform'], 'windows');
      expect(status['panicLocked'], isFalse);
      await fixture.service.stop();
      expect(fixture.service.isRunning, isFalse);
    });
  });

  group('ProModulesController', () {
    test(
      'конфигурация без секретов, вкл/выкл модулей и общий Panic Lock',
      () async {
        final kv = InMemoryProKvStore();
        final module = _FakeProModule(ProModuleId.screenRecall);
        final controller = ProModulesController(
          kvStore: kv,
          modules: <ProModuleId, ProModule>{ProModuleId.screenRecall: module},
        );
        await controller.load();
        expect(controller.isLoaded, isTrue);
        expect(controller.config.isEnabled(ProModuleId.screenRecall), isFalse);

        final enabled = await controller.enableModule(ProModuleId.screenRecall);
        expect(enabled.enabled, isTrue);
        expect(enabled.running, isTrue);
        expect(module.startCount, 1);
        expect(controller.config.isEnabled(ProModuleId.screenRecall), isTrue);

        final stored = kv.values[ProModulesController.configKvKey]!;
        final rawConfig = jsonDecode(stored) as Map<String, dynamic>;
        expect(rawConfig['enabled']['screen_recall'], isTrue);
        expect(rawConfig['panicLocked'], isFalse);

        // Секреты и неизвестные ключи игнорируются при декодировании.
        final withSecrets = ProModulesConfig.fromJson(<String, dynamic>{
          'schemaVersion': 1,
          'enabled': <String, dynamic>{'screen_recall': true, 'unknown': true},
          'panicLocked': false,
          'screenRecallIntervalSeconds': 99,
          'screenRecallRetentionDays': 1,
          'kvmMaxLatencyMs': 999,
          'selfUpdaterChannel': 'beta',
          'apiKey': 'SECRET-API-KEY',
          'token': 'SECRET-TOKEN',
          'password': 'SECRET-PASSWORD',
        });
        expect(withSecrets.screenRecallIntervalSeconds, 5);
        expect(withSecrets.screenRecallRetentionDays, 7);
        expect(withSecrets.kvmMaxLatencyMs, 500);
        expect(withSecrets.selfUpdaterChannel, 'beta');
        final encoded = withSecrets.encode();
        expect(encoded, isNot(contains('SECRET-API-KEY')));
        expect(encoded, isNot(contains('SECRET-TOKEN')));
        expect(encoded, isNot(contains('SECRET-PASSWORD')));
        expect(
          ProModulesConfig.decode(encoded).isEnabled(ProModuleId.screenRecall),
          isTrue,
        );
        expect(
          ProModulesConfig.decode('not-json').isEnabled(ProModuleId.kvm),
          isFalse,
        );

        await controller.panicLock();
        expect(controller.isPanicLocked, isTrue);
        expect(module.panicLockCount, 1);
        final decodedLocked = ProModulesConfig.decode(
          kv.values[ProModulesController.configKvKey],
        );
        expect(decodedLocked.panicLocked, isTrue);
        await expectLater(
          controller.enableModule(ProModuleId.screenRecall),
          throwsA(isA<ProModulesException>()),
        );

        // Перезагрузка из KV сохраняет Panic Lock и применяет его к модулям.
        final reloadedModule = _FakeProModule(ProModuleId.screenRecall);
        final reloaded = ProModulesController(
          kvStore: kv,
          modules: <ProModuleId, ProModule>{
            ProModuleId.screenRecall: reloadedModule,
          },
        );
        await reloaded.load();
        expect(reloaded.isPanicLocked, isTrue);
        expect(reloadedModule.panicLockCount, 1);

        await controller.unlockPanicLock();
        expect(controller.isPanicLocked, isFalse);
        expect(module.unlockCount, 1);
        final disabled = await controller.disableModule(
          ProModuleId.screenRecall,
        );
        expect(disabled.enabled, isFalse);
        expect(disabled.running, isFalse);
        expect(module.stopCount, greaterThanOrEqualTo(1));

        nextModuleStartError = true;
        final failing = _FakeProModule(ProModuleId.screenRecall);
        final failingController = ProModulesController(
          kvStore: InMemoryProKvStore(),
          modules: <ProModuleId, ProModule>{ProModuleId.screenRecall: failing},
        );
        await expectLater(
          failingController.enableModule(ProModuleId.screenRecall),
          throwsA(isA<ProModulesException>()),
        );
        nextModuleStartError = false;

        final statuses = controller.statuses();
        expect(statuses, hasLength(ProModuleId.values.length));
        expect(
          statuses
              .firstWhere((status) => status.id == ProModuleId.screenRecall)
              .enabled,
          isFalse,
        );
        final unregistered = statuses.firstWhere(
          (status) => status.id == ProModuleId.kvm,
        );
        expect(unregistered.enabled, isFalse);
        expect(unregistered.running, isFalse);
      },
    );
  });
}

Future<void> _neverServiceStart(TripGuardService service) async {
  await service.start();
}

bool nextModuleStartError = false;

class _FakeProModule implements ProModule {
  _FakeProModule(this.moduleId);

  @override
  final ProModuleId moduleId;
  int startCount = 0;
  int stopCount = 0;
  int panicLockCount = 0;
  int unlockCount = 0;
  bool _running = false;

  @override
  bool get isRunning => _running;

  @override
  Future<void> start() async {
    startCount++;
    if (nextModuleStartError) {
      throw StateError('Не удалось запустить модуль');
    }
    _running = true;
  }

  @override
  Future<void> stop() async {
    stopCount++;
    _running = false;
  }

  @override
  Future<void> panicLock() async {
    panicLockCount++;
    _running = false;
  }

  @override
  Future<void> unlock() async {
    unlockCount++;
  }

  @override
  Map<String, dynamic> status() => <String, dynamic>{
    'running': _running,
    'starts': startCount,
  };
}
