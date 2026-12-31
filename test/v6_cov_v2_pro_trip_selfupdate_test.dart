import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lan_sync/core/updates/update_manifest.dart';
import 'package:lan_sync/v2/pro/pro_common.dart';
import 'package:lan_sync/v2/pro/self_updater_service.dart';
import 'package:lan_sync/v2/pro/trip_guard_service.dart';

class _FakeTelemetry implements TelemetryProvider {
  TelemetrySnapshot snapshot = TelemetrySnapshot(
    timestamp: DateTime.utc(2026, 1, 1, 12),
  );
  Object? error;
  int calls = 0;

  @override
  Future<TelemetrySnapshot> read() async {
    calls++;
    if (error != null) {
      throw error!;
    }
    return snapshot;
  }
}

class _FakePowerMonitor implements PowerSessionMonitor {
  final StreamController<PowerSessionEvent> controller =
      StreamController<PowerSessionEvent>.broadcast();
  int startCount = 0;
  int stopCount = 0;
  bool throwOnStart = false;
  bool throwOnStop = false;

  @override
  Stream<PowerSessionEvent> get events => controller.stream;

  @override
  Future<void> start() async {
    startCount++;
    if (throwOnStart) {
      throw const TripGuardException('start failed');
    }
  }

  @override
  Future<void> stop() async {
    stopCount++;
    if (throwOnStop) {
      throw const TripGuardException('stop failed');
    }
  }

  Future<void> dispose() => controller.close();
}

class _FakePublisher implements ControlChannelPublisher {
  final List<ControlAlarm> alarms = <ControlAlarm>[];
  final List<Map<String, dynamic>> statuses = <Map<String, dynamic>>[];
  bool throwAlarms = false;
  bool throwStatus = false;

  @override
  Future<void> publishAlarm(ControlAlarm alarm) async {
    if (throwAlarms) {
      throw StateError('publish alarm failed');
    }
    alarms.add(alarm);
  }

  @override
  Future<void> publishStatus(Map<String, dynamic> status) async {
    if (throwStatus) {
      throw StateError('publish status failed');
    }
    statuses.add(Map<String, dynamic>.from(status));
  }
}

class _FakeLockHandler implements PanicLockHandler {
  int calls = 0;
  bool fail = false;

  @override
  Future<void> execute() async {
    calls++;
    if (fail) {
      throw StateError('lock failed');
    }
  }
}

class _FakeWatcher implements HotFolderWatcher {
  final StreamController<HotFolderEvent> controller =
      StreamController<HotFolderEvent>.broadcast();
  final List<String> started = <String>[];
  final List<String> stopped = <String>[];
  bool disposed = false;
  bool failStart = false;
  bool failStop = false;

  @override
  Stream<HotFolderEvent> get events => controller.stream;

  @override
  Future<void> startWatching(HotFolderRule rule) async {
    if (failStart) {
      throw const TripGuardException('watch failed');
    }
    started.add(rule.id);
  }

  @override
  Future<void> stopWatching(String ruleId) async {
    if (failStop) {
      throw const TripGuardException('stop watch failed');
    }
    stopped.add(ruleId);
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    if (!controller.isClosed) {
      await controller.close();
    }
  }
}

class _FakeDispatcher implements HotFolderDispatcher {
  final List<String> dispatched = <String>[];
  Object? error;

  @override
  Future<void> dispatch(HotFolderRule rule, String path) async {
    if (error != null) {
      throw error!;
    }
    dispatched.add('${rule.id}|$path');
  }
}

class _MemFs implements AtomicFs {
  final Map<String, List<int>> files = <String, List<int>>{};
  final Set<String> dirs = <String>{};
  bool failStagingWrite = false;
  bool failBackupWrite = false;
  bool failBackupRead = false;
  String? failRenameContains;

  static String _norm(String path) {
    var value = path.trim().replaceAll('\\', '/');
    while (value.length > 1 && value.endsWith('/')) {
      value = value.substring(0, value.length - 1);
    }
    return value;
  }

  @override
  Future<void> createDirectory(String path) async {
    dirs.add(_norm(path));
  }

  @override
  Future<bool> exists(String path) async {
    final key = _norm(path);
    return files.containsKey(key) || dirs.contains(key);
  }

  @override
  Future<void> writeFile(String path, List<int> bytes) async {
    if (failStagingWrite && path.contains('staging')) {
      throw StateError('staging write failed');
    }
    if (failBackupWrite && path.contains('.old')) {
      throw StateError('backup write failed');
    }
    files[_norm(path)] = List<int>.from(bytes);
  }

  @override
  Future<List<int>> readFile(String path) async {
    if (failBackupRead && path.contains('/app/')) {
      throw StateError('backup read failed');
    }
    final value = files[_norm(path)];
    if (value == null) {
      throw StateError('missing $path');
    }
    return List<int>.from(value);
  }

  @override
  Future<void> rename(String from, String to) async {
    final source = _norm(from);
    if (failRenameContains != null && source.contains(failRenameContains!)) {
      throw StateError('rename failed: $from');
    }
    final data = files.remove(source);
    if (data == null) {
      throw StateError('missing $from');
    }
    files[_norm(to)] = data;
  }

  @override
  Future<void> delete(String path) async {
    files.remove(_norm(path));
    dirs.remove(_norm(path));
  }

  @override
  Future<void> deleteRecursive(String path) async {
    final key = _norm(path);
    files.removeWhere((k, _) => k == key || k.startsWith('$key/'));
    dirs.removeWhere((k) => k == key || k.startsWith('$key/'));
  }
}

class _ReleaseClient implements GitHubReleaseClient {
  _ReleaseClient(this.release, this.assets);

  RemoteRelease release;
  final Map<String, List<int>> assets;
  Object? fetchError;
  Object? downloadError;
  int fetchCalls = 0;
  int downloadCalls = 0;
  SelfUpdateChannel? lastChannel;

  @override
  Future<RemoteRelease> fetchLatest({
    required String repository,
    required SelfUpdateChannel channel,
  }) async {
    fetchCalls++;
    lastChannel = channel;
    if (fetchError != null) {
      throw fetchError!;
    }
    return release;
  }

  @override
  Future<Uint8List> downloadAsset(
    RemoteReleaseAsset asset, {
    required int maxBytes,
  }) async {
    downloadCalls++;
    if (downloadError != null) {
      throw downloadError!;
    }
    final bytes = assets[asset.name];
    if (bytes == null) {
      throw SelfUpdateException('Нет ассета ${asset.name}');
    }
    if (bytes.length > maxBytes) {
      throw const SelfUpdateException('Ассет превышает лимит');
    }
    return Uint8List.fromList(bytes);
  }
}

class _Extractor implements UpdateArchiveExtractor {
  Map<String, List<int>> files = <String, List<int>>{
    'a.exe': <int>[1],
  };
  Object? error;
  int calls = 0;

  @override
  Map<String, List<int>> extract(List<int> archiveBytes) {
    calls++;
    if (error != null) {
      throw error!;
    }
    return files;
  }
}

class _Installer implements AndroidApkInstaller {
  AndroidInstallResult result = const AndroidInstallResult(
    ok: true,
    status: 'started',
    message: 'started',
  );
  Object? error;
  int calls = 0;

  @override
  Future<AndroidInstallResult> install(
    String path, {
    required String expectedSha256,
  }) async {
    calls++;
    if (error != null) {
      throw error!;
    }
    return result;
  }
}

class _Writer implements StagedFileWriter {
  String? name;
  List<int>? bytes;
  Object? error;

  @override
  Future<String> writeTempFile(String name, List<int> bytes) async {
    if (error != null) {
      throw error!;
    }
    this.name = name;
    this.bytes = List<int>.from(bytes);
    return '/tmp/$name';
  }
}

class _Restart implements SelfRestartLauncher {
  int calls = 0;
  Object? error;

  @override
  Future<void> restart() async {
    calls++;
    if (error != null) {
      throw error!;
    }
  }
}

class _Fixture {
  _Fixture({
    required this.service,
    required this.client,
    required this.fs,
    required this.kv,
    required this.extractor,
    required this.installer,
    required this.writer,
    required this.restart,
    required this.manifest,
    required this.archiveBytes,
    required this.apkBytes,
  });

  final SelfUpdaterService service;
  final _ReleaseClient client;
  final _MemFs fs;
  final InMemoryProKvStore kv;
  final _Extractor extractor;
  final _Installer installer;
  final _Writer writer;
  final _Restart restart;
  final Map<String, dynamic> manifest;
  final Uint8List archiveBytes;
  final Uint8List apkBytes;
}

Future<_Fixture> _fixture({
  Map<String, dynamic> Function(Map<String, dynamic>)? mutate,
  List<int>? manifestBytesOverride,
  List<int>? archiveBytesOverride,
  List<int>? apkBytesOverride,
  bool addManifestAsset = true,
  bool addWindowsAsset = true,
  bool addAndroidAsset = true,
  int? manifestAssetSize,
  SelfUpdatePlatform platform = SelfUpdatePlatform.windows,
  DateTime Function()? clock,
  bool draft = false,
  bool prerelease = false,
}) async {
  final keyPair = await Ed25519().newKeyPair();
  final publicKey = await keyPair.extractPublicKey();
  final archiveBytes = Uint8List.fromList(
    archiveBytesOverride ?? <int>[1, 2, 3, 4],
  );
  final apkBytes = Uint8List.fromList(apkBytesOverride ?? <int>[5, 6, 7]);
  final archiveSha = crypto.sha256.convert(archiveBytes).toString();
  final apkSha = crypto.sha256.convert(apkBytes).toString();
  final manifest = <String, dynamic>{
    'version': '4.1.0',
    'build': 34,
    'notes': 'notes',
    'channel': 'stable',
    'rollout': <String, dynamic>{'percent': 100},
    'keyId': 'k1',
    'assets': <String, dynamic>{
      'windows': <String, dynamic>{
        'name': 'lan-sync-windows-x64.zip',
        'sha256': archiveSha,
        'size': archiveBytes.length,
      },
      'android': <String, dynamic>{
        'name': 'lan-sync-android-universal.apk',
        'sha256': apkSha,
        'size': apkBytes.length,
      },
    },
  };
  if (mutate != null) {
    mutate(manifest);
  }
  final signature = await Ed25519().sign(
    utf8.encode(canonicalUpdateManifestPayload(manifest)),
    keyPair: keyPair,
  );
  manifest.putIfAbsent('signature', () => base64Encode(signature.bytes));
  final manifestBytes = Uint8List.fromList(
    manifestBytesOverride ?? utf8.encode(jsonEncode(manifest)),
  );
  final assets = <String, RemoteReleaseAsset>{
    if (addManifestAsset)
      SelfUpdaterService.manifestAssetName: RemoteReleaseAsset(
        name: SelfUpdaterService.manifestAssetName,
        downloadUrl: 'https://example.test/manifest.json',
        size: manifestAssetSize ?? manifestBytes.length,
      ),
    if (addWindowsAsset)
      'lan-sync-windows-x64.zip': RemoteReleaseAsset(
        name: 'lan-sync-windows-x64.zip',
        downloadUrl: 'https://example.test/win.zip',
        size: archiveBytes.length,
      ),
    if (addAndroidAsset)
      'lan-sync-android-universal.apk': RemoteReleaseAsset(
        name: 'lan-sync-android-universal.apk',
        downloadUrl: 'https://example.test/app.apk',
        size: apkBytes.length,
      ),
  };
  final release = RemoteRelease(
    tagName: 'v4.1.0',
    prerelease: prerelease,
    draft: draft,
    assets: assets,
  );
  final client = _ReleaseClient(release, <String, List<int>>{
    SelfUpdaterService.manifestAssetName: manifestBytes,
    'lan-sync-windows-x64.zip': archiveBytes,
    'lan-sync-android-universal.apk': apkBytes,
  });
  final kv = InMemoryProKvStore();
  final fs = _MemFs();
  final extractor = _Extractor();
  final installer = _Installer();
  final writer = _Writer();
  final restart = _Restart();
  final config = SelfUpdaterConfig(
    repository: 'test/repo',
    platform: platform,
    manifestPublicKey: base64Encode(publicKey.bytes),
    windowsInstallDir: '/app',
    windowsBackupDir: '/app.old',
    windowsStagingDir: '/app.staging',
  );
  final service = SelfUpdaterService(
    releaseClient: client,
    kvStore: kv,
    fs: fs,
    apkInstaller: installer,
    fileWriter: writer,
    restartLauncher: restart,
    archiveExtractor: extractor,
    config: config,
    clock: clock,
  );
  return _Fixture(
    service: service,
    client: client,
    fs: fs,
    kv: kv,
    extractor: extractor,
    installer: installer,
    writer: writer,
    restart: restart,
    manifest: manifest,
    archiveBytes: archiveBytes,
    apkBytes: apkBytes,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Trip Guard v6: модели, каналы и адаптеры', () {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    test('модели/JSON и TripGuardException', () {
      expect(const TripGuardException('boom').toString(), contains('boom'));
      const process = StuckProcess(
        name: 'app',
        pid: 5,
        cpuPercent: 90,
        hungMinutes: 12,
      );
      expect(process.toJson()['name'], 'app');
      expect(StuckProcess.tryFromMap(<String, dynamic>{'name': '  '}), isNull);
      final parsed = StuckProcess.tryFromMap(<String, dynamic>{
        'name': ' app ',
        'pid': 7,
        'cpuPercent': 10,
        'hungMinutes': 6,
      });
      expect(parsed!.name, 'app');
      expect(parsed.cpuPercent, 10.0);

      final snapshot = TelemetrySnapshot(
        timestamp: DateTime.utc(2026, 1, 1),
        cpuTempC: 70,
        gpuTempC: 71,
        nvmeTempC: 50,
        smartHealthy: true,
        memoryUsedPercent: 40,
        diskFreePercent: 30,
        diskFreeBytes: 1000,
        batteryPercent: 90,
        batteryCharging: true,
        stuckProcesses: const <StuckProcess>[process],
      );
      final json = snapshot.toJson();
      expect(json['cpuTempC'], 70);
      expect((json['stuckProcesses'] as List).single['pid'], 5);
      final fromMap = TelemetrySnapshot.fromMap(<String, dynamic>{
        'timestampMs': DateTime.utc(2026, 2, 2).millisecondsSinceEpoch,
        'cpuTempC': '65.5',
        'gpuTempC': 70,
        'nvmeTempC': 'bad',
        'smartHealthy': 'yes',
        'memoryUsedPercent': '55',
        'diskFreePercent': 12.5,
        'diskFreeBytes': 42,
        'batteryPercent': '15',
        'batteryCharging': true,
        'stuckProcesses': <dynamic>[
          'bad',
          <String, dynamic>{'name': ''},
          <String, dynamic>{'name': 'p', 'pid': 2, 'hungMinutes': 6},
        ],
      }, fallbackTimestamp: DateTime.utc(2020));
      expect(fromMap.timestamp, DateTime.utc(2026, 2, 2));
      expect(fromMap.cpuTempC, 65.5);
      expect(fromMap.nvmeTempC, isNull);
      expect(fromMap.smartHealthy, isNull);
      expect(fromMap.memoryUsedPercent, 55);
      expect(fromMap.diskFreeBytes, 42);
      expect(fromMap.batteryCharging, isTrue);
      expect(fromMap.stuckProcesses.single.name, 'p');
      final fallback = TelemetrySnapshot.fromMap(<String, dynamic>{
        'timestamp': 0,
        'batteryCharging': 'no',
      }, fallbackTimestamp: DateTime.utc(2020));
      expect(fallback.timestamp, DateTime.utc(2020));
      expect(fallback.batteryCharging, isNull);

      final alert = TelemetryAlert(
        code: 'cpu',
        severity: AlertSeverity.critical,
        message: 'hot',
        metric: 'cpuTempC',
        value: 95,
        threshold: 90,
        timestamp: DateTime.utc(2026),
      );
      expect(alert.toJson()['severity'], 'critical');
      final alarm = ControlAlarm(
        type: 't',
        message: 'm',
        timestamp: DateTime.utc(2026),
        details: const <String, dynamic>{'a': 1},
      );
      expect(alarm.toJson()['details'], <String, dynamic>{'a': 1});
      final result = HotFolderEventResult(
        ruleId: 'r',
        path: 'p',
        status: 'processed',
        at: DateTime.utc(2026),
        action: HotFolderAction.ocr,
      );
      expect(result.processed, isTrue);
      expect(result.toJson()['action'], 'ocr');
      const rule = HotFolderRule(
        id: 'r',
        path: 'C:/Hot',
        action: HotFolderAction.indexFile,
      );
      expect(rule.recursive, isTrue);
      expect(rule.maxFileBytes, 100 * 1024 * 1024);
      expect(rule.allowedExtensions, isEmpty);
      expect(
        PowerSessionEvent(
          type: PowerSessionEventType.lock,
          timestamp: DateTime.utc(2026),
        ).isUnauthorizedCandidate,
        isFalse,
      );
      expect(
        PowerSessionEvent(
          type: PowerSessionEventType.unlock,
          timestamp: DateTime.utc(2026),
        ).isUnauthorizedCandidate,
        isTrue,
      );
    });

    test('MethodChannelTelemetryProvider и Iroh/Panic каналы', () async {
      const telemetryChannel = MethodChannel('lan_sync/v6_telemetry');
      const controlChannel = MethodChannel('lan_sync/v6_control');
      const lockChannel = MethodChannel('lan_sync/v6_lock');
      messenger.setMockMethodCallHandler(telemetryChannel, (call) async {
        if (call.method == 'readTelemetry') {
          return <dynamic, dynamic>{'cpuTempC': 66, 'memoryUsedPercent': 50};
        }
        return null;
      });
      messenger.setMockMethodCallHandler(controlChannel, (call) async => null);
      messenger.setMockMethodCallHandler(lockChannel, (call) async {
        if (call.method == 'panicLock') {
          return null;
        }
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(telemetryChannel, null);
        messenger.setMockMethodCallHandler(controlChannel, null);
        messenger.setMockMethodCallHandler(lockChannel, null);
      });

      final provider = MethodChannelTelemetryProvider(
        channel: telemetryChannel,
        clock: () => DateTime.utc(2026, 3, 3),
      );
      final snap = await provider.read();
      expect(snap.cpuTempC, 66);
      expect(snap.timestamp, DateTime.utc(2026, 3, 3));

      messenger.setMockMethodCallHandler(
        telemetryChannel,
        (call) async => null,
      );
      await expectLater(provider.read(), throwsA(isA<TripGuardException>()));
      messenger.setMockMethodCallHandler(
        telemetryChannel,
        (call) async => throw PlatformException(code: 'E', message: 'oops'),
      );
      await expectLater(
        provider.read(),
        throwsA(
          isA<TripGuardException>().having(
            (e) => e.message,
            'message',
            contains('oops'),
          ),
        ),
      );
      final missingProvider = MethodChannelTelemetryProvider(
        channel: const MethodChannel('lan_sync/v6_missing_telemetry'),
      );
      await expectLater(
        missingProvider.read(),
        throwsA(isA<TripGuardException>()),
      );

      final publisher = IrohControlPublisher(channel: controlChannel);
      await publisher.publishAlarm(alarm());
      await publisher.publishStatus(<String, dynamic>{'ok': true});
      final lock = MethodChannelPanicLockHandler(channel: lockChannel);
      await lock.execute();
      messenger.setMockMethodCallHandler(
        controlChannel,
        (call) async => throw PlatformException(code: 'E', message: 'denied'),
      );
      await expectLater(
        publisher.publishStatus(<String, dynamic>{'ok': false}),
        throwsA(isA<TripGuardException>()),
      );
      await expectLater(
        MethodChannelPanicLockHandler(
          channel: const MethodChannel('lan_sync/v6_missing_lock'),
        ).execute(),
        throwsA(isA<TripGuardException>()),
      );
    });

    test('PowerSessionMonitor: события, алиасы и ошибки', () async {
      const methodChannel = MethodChannel('lan_sync/v6_power');
      final events = StreamController<dynamic>.broadcast();
      addTearDown(events.close);
      final monitor = MethodChannelPowerSessionMonitor(
        methodChannel: methodChannel,
        eventStream: events.stream,
      );
      final received = <PowerSessionEvent>[];
      final sub = monitor.events.listen(received.add);
      addTearDown(sub.cancel);
      messenger.setMockMethodCallHandler(methodChannel, (call) async => null);

      await monitor.start();
      await monitor.start();
      events.add('not-a-map');
      events.add(<String, dynamic>{'type': 'unknown'});
      for (final entry in <String, PowerSessionEventType>{
        'startup': PowerSessionEventType.powerOn,
        'resume_from_sleep': PowerSessionEventType.resume,
        'unlock': PowerSessionEventType.unlock,
        'logon': PowerSessionEventType.login,
        'lock': PowerSessionEventType.lock,
        'sleep': PowerSessionEventType.suspend,
      }.entries) {
        events.add(<String, dynamic>{
          'type': entry.key,
          'timestampMs': 1000,
          'user': 'alice',
          'source': 'win',
        });
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(received.map((e) => e.type).toList(), <PowerSessionEventType>[
        PowerSessionEventType.powerOn,
        PowerSessionEventType.resume,
        PowerSessionEventType.unlock,
        PowerSessionEventType.login,
        PowerSessionEventType.lock,
        PowerSessionEventType.suspend,
      ]);
      expect(received.first.userName, 'alice');
      expect(
        received.first.timestamp,
        DateTime.fromMillisecondsSinceEpoch(1000, isUtc: true),
      );

      await monitor.stop();
      await monitor.stop();
      await monitor.dispose();
      expect(monitor.events, isA<Stream<PowerSessionEvent>>());

      messenger.setMockMethodCallHandler(
        methodChannel,
        (call) async => throw PlatformException(code: 'E', message: 'bad'),
      );
      await expectLater(monitor.start(), throwsA(isA<TripGuardException>()));
      final missing = MethodChannelPowerSessionMonitor(
        methodChannel: const MethodChannel('lan_sync/v6_missing_power'),
      );
      await expectLater(missing.start(), throwsA(isA<TripGuardException>()));
      await missing.stop();
      await missing.dispose();
      messenger.setMockMethodCallHandler(methodChannel, null);
    });

    test('NotifyHotFolderWatcher и MethodChannelHotFolderDispatcher', () async {
      const methodChannel = MethodChannel('lan_sync/v6_hot_watch');
      const dispatchChannel = MethodChannel('lan_sync/v6_hot_dispatch');
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(methodChannel, (call) async {
        calls.add(call);
        return null;
      });
      messenger.setMockMethodCallHandler(dispatchChannel, (call) async {
        calls.add(call);
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(methodChannel, null);
        messenger.setMockMethodCallHandler(dispatchChannel, null);
      });

      final events = StreamController<dynamic>.broadcast();
      addTearDown(events.close);
      final watcher = NotifyHotFolderWatcher(
        methodChannel: methodChannel,
        eventStream: events.stream,
      );
      final received = <HotFolderEvent>[];
      final sub = watcher.events.listen(received.add);
      addTearDown(sub.cancel);
      const rule = HotFolderRule(
        id: 'r1',
        path: 'C:/Hot',
        action: HotFolderAction.ocr,
        recursive: false,
      );
      await watcher.startWatching(rule);
      await watcher.startWatching(rule);
      events.add('bad');
      events.add(<String, dynamic>{'ruleId': '', 'path': 'x'});
      events.add(<String, dynamic>{'ruleId': 'r1', 'path': ' '});
      events.add(<String, dynamic>{
        'ruleId': 'r1',
        'path': 'C:/Hot/a.jpg',
        'timestampMs': 5000,
        'sizeBytes': 10,
      });
      events.add(<String, dynamic>{'ruleId': 'r1', 'path': 'C:/Hot/b.jpg'});
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(received, hasLength(2));
      expect(
        received.first.timestamp,
        DateTime.fromMillisecondsSinceEpoch(5000, isUtc: true),
      );
      expect(received.first.sizeBytes, 10);
      expect(calls.where((c) => c.method == 'startWatch'), hasLength(2));
      await watcher.stopWatching('r1');
      await watcher.dispose();
      expect(watcher.events, isA<Stream<HotFolderEvent>>());

      final dispatcher = MethodChannelHotFolderDispatcher(
        channel: dispatchChannel,
      );
      await dispatcher.dispatch(rule, 'C:/Hot/a.jpg');
      final dispatchCall = calls.firstWhere((c) => c.method == 'processFile');
      expect(dispatchCall.arguments['action'], 'ocr');
      expect(dispatchCall.arguments['ruleId'], 'r1');
      expect(dispatchCall.arguments['path'], 'C:/Hot/a.jpg');

      messenger.setMockMethodCallHandler(
        methodChannel,
        (call) async =>
            throw PlatformException(code: 'E', message: 'watch boom'),
      );
      messenger.setMockMethodCallHandler(
        dispatchChannel,
        (call) async =>
            throw PlatformException(code: 'E', message: 'dispatch boom'),
      );
      final w2 = NotifyHotFolderWatcher(methodChannel: methodChannel);
      await expectLater(
        w2.startWatching(rule),
        throwsA(isA<TripGuardException>()),
      );
      await w2.stopWatching('r1');
      await w2.dispose();
      await expectLater(
        dispatcher.dispatch(rule, 'p'),
        throwsA(isA<TripGuardException>()),
      );
      final missingWatcher = NotifyHotFolderWatcher(
        methodChannel: const MethodChannel('lan_sync/v6_missing_watch'),
      );
      await expectLater(
        missingWatcher.startWatching(rule),
        throwsA(isA<TripGuardException>()),
      );
      await missingWatcher.dispose();
      final missingDispatcher = MethodChannelHotFolderDispatcher(
        channel: const MethodChannel('lan_sync/v6_missing_dispatch'),
      );
      await expectLater(
        missingDispatcher.dispatch(rule, 'p'),
        throwsA(isA<TripGuardException>()),
      );
      messenger.setMockMethodCallHandler(methodChannel, null);
      messenger.setMockMethodCallHandler(dispatchChannel, null);
    });

    test(
      'HotFolderService: правила, фильтры, лимиты, аудит и ошибки',
      () async {
        var now = DateTime.utc(2026, 5, 1, 12);
        final watcher = _FakeWatcher();
        final dispatcher = _FakeDispatcher();
        final service = HotFolderService(
          watcher: watcher,
          dispatcher: dispatcher,
          config: const HotFolderConfig(
            maxRules: 2,
            maxEventsPerMinutePerRule: 2,
            maxAuditEntries: 2,
          ),
          clock: () => now,
        );
        final streamed = <HotFolderEventResult>[];
        final sub = service.results.listen(streamed.add);
        addTearDown(sub.cancel);
        addTearDown(service.dispose);

        await expectLater(
          service.addRule(
            const HotFolderRule(
              id: ' ',
              path: 'C:/Hot',
              action: HotFolderAction.ocr,
            ),
          ),
          throwsA(isA<TripGuardException>()),
        );
        await expectLater(
          service.addRule(
            const HotFolderRule(
              id: 'r1',
              path: 'C:/Hot/../evil',
              action: HotFolderAction.ocr,
            ),
          ),
          throwsA(isA<TripGuardException>()),
        );
        await expectLater(
          service.addRule(
            const HotFolderRule(
              id: 'r1',
              path: '  ',
              action: HotFolderAction.ocr,
            ),
          ),
          throwsA(isA<TripGuardException>()),
        );
        const rule = HotFolderRule(
          id: 'r1',
          path: 'C:\\Hot',
          action: HotFolderAction.ocr,
          debounce: Duration(milliseconds: 500),
          allowedExtensions: <String>{'jpg', '.PNG'},
          maxFileBytes: 100,
        );
        await service.addRule(rule);
        await expectLater(
          service.addRule(rule),
          throwsA(isA<TripGuardException>()),
        );
        await service.addRule(
          const HotFolderRule(
            id: 'r2',
            path: 'C:/Hot2',
            action: HotFolderAction.indexFile,
            enabled: false,
          ),
        );
        await expectLater(
          service.addRule(
            const HotFolderRule(
              id: 'r3',
              path: 'C:/Hot3',
              action: HotFolderAction.ocr,
            ),
          ),
          throwsA(isA<TripGuardException>()),
        );

        // start: отключённое правило не запускается; повторный start — no-op.
        await service.start();
        expect(service.isRunning, isTrue);
        expect(watcher.started, <String>['r1']);
        await service.start();
        expect(watcher.started, <String>['r1']);
        expect(service.rules, hasLength(2));
        expect(service.status()['active'], isTrue);
        expect(service.isPanicLocked, isFalse);

        // Добавление активного правила запускает наблюдение.
        const activeRule = HotFolderRule(
          id: 'r-active',
          path: 'C:/Active',
          action: HotFolderAction.forwardDocRadar,
        );
        await service.removeRule('r2');
        expect(watcher.stopped, contains('r2'));
        await service.addRule(activeRule);
        expect(watcher.started, contains('r-active'));
        await service.removeRule('r-active');
        expect(watcher.stopped, contains('r-active'));
        await service.removeRule('unknown');
        // После удаления лимит снова позволяет 2 правила.
        await service.addRule(
          const HotFolderRule(
            id: 'r2',
            path: 'C:/Hot2',
            action: HotFolderAction.indexFile,
            enabled: false,
          ),
        );

        // Обработка событий.
        final missing = await service.handleEvent(
          HotFolderEvent(ruleId: 'none', path: 'C:/Hot/a.jpg', timestamp: now),
        );
        expect(missing.status, 'rule_not_found');

        final outside = await service.handleEvent(
          HotFolderEvent(
            ruleId: 'r1',
            path: 'C:/Hot/../secret.jpg',
            timestamp: now,
          ),
        );
        expect(outside.status, 'outside_root');
        final outsideRoot = await service.handleEvent(
          HotFolderEvent(ruleId: 'r1', path: 'D:/Hot/a.jpg', timestamp: now),
        );
        expect(outsideRoot.status, 'outside_root');

        for (final path in <String>[
          'C:/Hot/~\$tmp.jpg',
          'C:/Hot/a.tmp',
          'C:/Hot/a.part',
          'C:/Hot/a.crdownload',
          'C:/Hot/a~',
        ]) {
          final res = await service.handleEvent(
            HotFolderEvent(ruleId: 'r1', path: path, timestamp: now),
          );
          expect(res.status, 'temp_file', reason: path);
        }
        for (final path in <String>[
          'C:/Hot/noext',
          'C:/Hot/.hidden',
          'C:/Hot/trailing.',
          'C:/Hot/file.exe',
        ]) {
          final res = await service.handleEvent(
            HotFolderEvent(ruleId: 'r1', path: path, timestamp: now),
          );
          expect(res.status, 'extension_blocked', reason: path);
        }
        final tooLarge = await service.handleEvent(
          HotFolderEvent(
            ruleId: 'r1',
            path: 'C:/Hot/big.jpg',
            timestamp: now,
            sizeBytes: 101,
          ),
        );
        expect(tooLarge.status, 'too_large');

        final processed = await service.handleEvent(
          HotFolderEvent(
            ruleId: 'r1',
            path: 'C:\\Hot\\Photo.PNG',
            timestamp: now,
            sizeBytes: 10,
          ),
        );
        expect(processed.status, 'processed');
        expect(dispatcher.dispatched, <String>['r1|C:\\Hot\\Photo.PNG']);

        final debounced = await service.handleEvent(
          HotFolderEvent(
            ruleId: 'r1',
            path: 'c:/hot/photo.png',
            timestamp: now,
          ),
        );
        expect(debounced.status, 'debounced');

        now = now.add(const Duration(seconds: 1));
        final second = await service.handleEvent(
          HotFolderEvent(
            ruleId: 'r1',
            path: 'C:/Hot/second.jpg',
            timestamp: now,
          ),
        );
        expect(second.status, 'processed');
        final third = await service.handleEvent(
          HotFolderEvent(
            ruleId: 'r1',
            path: 'C:/Hot/third.jpg',
            timestamp: now,
          ),
        );
        expect(third.status, 'deferred'.replaceAll('deferred', 'rate_limited'));

        now = now.add(const Duration(minutes: 2));
        dispatcher.error = StateError('dispatch down');
        final failed = await service.handleEvent(
          HotFolderEvent(
            ruleId: 'r1',
            path: 'C:/Hot/error.jpg',
            timestamp: now,
          ),
        );
        expect(failed.status, 'error');
        expect(failed.error, contains('dispatch down'));
        dispatcher.error = null;

        // Аудит ограничен maxAuditEntries=2.
        expect(service.recentResults.length, lessThanOrEqualTo(2));
        expect(
          service.recentResults.every(
            (r) => r.processed || r.status == 'error',
          ),
          isTrue,
        );

        // События из watcher доходят до handleEvent.
        dispatcher.error = null;
        now = now.add(const Duration(minutes: 3));
        watcher.controller.add(
          HotFolderEvent(
            ruleId: 'r1',
            path: 'C:/Hot/watched.jpg',
            timestamp: now,
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(
          dispatcher.dispatched.any((d) => d.contains('watched.jpg')),
          isTrue,
        );
        expect(streamed, isNotEmpty);

        // Panic Lock блокирует start и события.
        await service.panicLock();
        expect(service.isPanicLocked, isTrue);
        expect(
          (await service.handleEvent(
            HotFolderEvent(ruleId: 'r1', path: 'C:/Hot/a.jpg', timestamp: now),
          )).status,
          'panic_locked',
        );
        await expectLater(service.start(), throwsA(isA<TripGuardException>()));
        await service.unlock();
        expect(service.isPanicLocked, isFalse);

        watcher.failStop = true;
        await service.stop();
        expect(service.isRunning, isFalse);
        await service.stop();
        watcher.failStart = true;
        await expectLater(
          service.addRule(
            const HotFolderRule(
              id: 'r-fail',
              path: 'C:/Fail',
              action: HotFolderAction.ocr,
            ),
          ),
          throwsA(isA<TripGuardException>()),
        );
        await service.stop();
        watcher.failStart = false;
        watcher.failStop = false;
        await service.dispose();
        expect(watcher.disposed, isTrue);
      },
    );
  });

  group('TripGuardService v6: опрос, питание, паника и статусы', () {
    late _FakeTelemetry telemetry;
    late _FakePowerMonitor monitor;
    late _FakePublisher publisher;
    late _FakeLockHandler lock;
    var now = DateTime.utc(2026, 6, 1, 12);

    TripGuardService makeService({
      TripGuardConfig config = const TripGuardConfig(
        pollInterval: Duration(hours: 1),
        alertCooldown: Duration(minutes: 5),
      ),
      _FakeWatcher? watcher,
      _FakeDispatcher? dispatcher,
    }) {
      HotFolderService? folders;
      if (watcher != null && dispatcher != null) {
        folders = HotFolderService(
          watcher: watcher,
          dispatcher: dispatcher,
          clock: () => now,
        );
      }
      return TripGuardService(
        telemetry: telemetry,
        powerMonitor: monitor,
        publisher: publisher,
        panicLockHandler: lock,
        hotFolders: folders,
        config: config,
        clock: () => now,
      );
    }

    setUp(() {
      now = DateTime.utc(2026, 6, 1, 12);
      telemetry = _FakeTelemetry();
      monitor = _FakePowerMonitor();
      publisher = _FakePublisher();
      lock = _FakeLockHandler();
    });

    tearDown(() async {
      await monitor.dispose();
    });

    test('start/stop/poll, ошибки телеметрии и статусы', () async {
      final watcher = _FakeWatcher();
      final dispatcher = _FakeDispatcher();
      final service = makeService(watcher: watcher, dispatcher: dispatcher);
      final alerts = <TelemetryAlert>[];
      final alarms = <ControlAlarm>[];
      final alertSub = service.alertStream.listen(alerts.add);
      final alarmSub = service.alarmStream.listen(alarms.add);
      addTearDown(alertSub.cancel);
      addTearDown(alarmSub.cancel);
      addTearDown(service.dispose);

      expect(service.moduleId, ProModuleId.tripGuard);
      expect(service.isRunning, isFalse);
      expect(service.hotFolders, isNotNull);
      expect(service.status()['hotFolderRules'], 0);
      await service.start();
      expect(service.isRunning, isTrue);
      expect(service.hotFolders!.isRunning, isTrue);
      await service.start();
      expect(monitor.startCount, 1);

      telemetry.error = StateError('sensor offline');
      expect(await service.poll(), isEmpty);
      expect(service.lastError, contains('sensor offline'));
      expect(service.lastSnapshot, isNull);

      telemetry.error = null;
      telemetry.snapshot = TelemetrySnapshot(
        timestamp: now,
        cpuTempC: 95,
        memoryUsedPercent: 94,
        diskFreePercent: 2,
        batteryPercent: 5,
        batteryCharging: false,
        smartHealthy: false,
        stuckProcesses: const <StuckProcess>[
          StuckProcess(name: 'hang', pid: 1, cpuPercent: 50, hungMinutes: 9),
        ],
      );
      final emitted = await service.poll();
      expect(emitted, isNotEmpty);
      expect(service.lastError, isNull);
      expect(service.lastSnapshot, isNotNull);
      expect(service.alerts, isNotEmpty);
      await Future<void>.delayed(Duration.zero);
      expect(alerts, isNotEmpty);
      final status = service.status();
      expect(status['lastCpuTempC'], 95);
      expect(status['alerts'], service.alerts.length);
      expect(status['hotFolderRules'], 0);

      // Cooldown подавляет повторные алерты.
      expect(service.evaluate(telemetry.snapshot), isEmpty);
      now = now.add(const Duration(minutes: 6));
      expect(service.evaluate(telemetry.snapshot), isNotEmpty);

      // Заряжаемая батарея не даёт алерт; пустые значения не падают.
      final charged = service.evaluate(
        TelemetrySnapshot(
          timestamp: now,
          batteryPercent: 3,
          batteryCharging: true,
        ),
      );
      expect(charged, isEmpty);
      expect(service.evaluate(TelemetrySnapshot(timestamp: now)), isEmpty);

      // Ограничение истории алертов 100.
      final stuck = List<StuckProcess>.generate(
        105,
        (i) =>
            StuckProcess(name: 'p$i', pid: i, cpuPercent: 1, hungMinutes: 10),
      );
      now = now.add(const Duration(minutes: 10));
      service.evaluate(
        TelemetrySnapshot(timestamp: now, stuckProcesses: stuck),
      );
      expect(service.alerts.length, 100);

      // Пользовательские флаги и publishStatus.
      await service.publishStatus();
      expect(publisher.statuses, hasLength(1));
      publisher.throwStatus = true;
      await service.publishStatus();
      expect(service.lastError, contains('publish status failed'));
      publisher.throwStatus = false;

      // stop + ошибки монитора.
      monitor.throwOnStop = true;
      await service.stop();
      expect(service.isRunning, isFalse);
      expect(service.hotFolders!.isRunning, isFalse);
      monitor.throwOnStop = false;

      // Паника блокирует start и poll, паника-лок выполняется.
      lock.fail = true;
      await service.triggerPanicLock(reason: 'test');
      expect(service.isPanicLocked, isTrue);
      expect(service.lastError, contains('lock failed'));
      expect(service.hotFolders!.isPanicLocked, isTrue);
      telemetry.calls = 0;
      expect(await service.poll(), isEmpty);
      expect(telemetry.calls, 0);
      await expectLater(service.start(), throwsA(isA<TripGuardException>()));
      lock.fail = false;
      await service.unlock();
      expect(service.isPanicLocked, isFalse);
      expect(service.hotFolders!.isPanicLocked, isFalse);
      // После unlock cooldown очищен.
      expect(service.evaluate(telemetry.snapshot), isNotEmpty);
    });

    test('события питания: окно, cooldown, паника и лимиты', () async {
      final service = makeService(
        config: const TripGuardConfig(
          pollInterval: Duration(hours: 1),
          alertCooldown: Duration(minutes: 5),
          panicLockOnUnauthorized: true,
        ),
      );
      addTearDown(service.dispose);
      await service.start();
      final alarms = <ControlAlarm>[];
      final sub = service.alarmStream.listen(alarms.add);
      addTearDown(sub.cancel);
      await service.publishStatus();
      expect(publisher.statuses, hasLength(1));

      // Не вооружён — только запись в историю.
      monitor.controller.add(
        PowerSessionEvent(
          type: PowerSessionEventType.unlock,
          timestamp: now,
          userName: 'bob',
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(service.controlAlarms, isEmpty);
      expect(service.sessionEvents, hasLength(1));

      // Запланированное окно поглощает первое событие.
      service.arm(expectedWindow: const Duration(minutes: 10));
      expect(service.isArmed, isTrue);
      monitor.controller.add(
        PowerSessionEvent(type: PowerSessionEventType.resume, timestamp: now),
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(service.controlAlarms, isEmpty);

      // Следующее событие вне окна поднимает тревогу и панику.
      monitor.controller.add(
        PowerSessionEvent(
          type: PowerSessionEventType.powerOn,
          timestamp: now,
          source: 'acpi',
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 15));
      expect(service.controlAlarms, isNotEmpty);
      final unauthorized = service.controlAlarms.firstWhere(
        (alarm) => alarm.type == 'unauthorized_power_event',
      );
      expect(unauthorized.details['source'], 'acpi');
      expect(
        service.controlAlarms.any((alarm) => alarm.type == 'panic_lock'),
        isTrue,
      );
      expect(service.isPanicLocked, isTrue);
      expect(lock.calls, 1);
      expect(publisher.alarms, isNotEmpty);

      // Пока паника — события не поднимают тревог.
      await service.unlock();
      await service.triggerPanicLock(reason: 'manual');
      final alarmsBefore = service.controlAlarms.length;
      monitor.controller.add(
        PowerSessionEvent(type: PowerSessionEventType.unlock, timestamp: now),
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(service.controlAlarms.length, alarmsBefore);
      await service.unlock();

      // disarm + lock/suspend не считаются несанкционированными.
      service.disarm();
      expect(service.isArmed, isFalse);
      monitor.controller.add(
        PowerSessionEvent(type: PowerSessionEventType.lock, timestamp: now),
      );
      monitor.controller.add(
        PowerSessionEvent(type: PowerSessionEventType.suspend, timestamp: now),
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(service.controlAlarms.length, alarmsBefore);

      // Ошибка публикатора сохраняет lastError.
      publisher.throwAlarms = true;
      service.arm();
      monitor.controller.add(
        PowerSessionEvent(type: PowerSessionEventType.login, timestamp: now),
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(service.lastError, contains('publish alarm failed'));
      publisher.throwAlarms = false;

      // Лимит истории событий 50 и тревог 100.
      for (var i = 0; i < 60; i++) {
        monitor.controller.add(
          PowerSessionEvent(type: PowerSessionEventType.lock, timestamp: now),
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(service.sessionEvents.length, 50);

      for (var i = 0; i < 101; i++) {
        await service.triggerPanicLock(reason: 'r$i');
        await service.unlock();
      }
      expect(service.controlAlarms.length, 100);
      expect(alarms, isNotEmpty);
    });

    test('dispose закрывает потоки и не падает', () async {
      final service = makeService();
      await service.start();
      await service.dispose();
      await service.dispose();
      expect(service.isRunning, isFalse);
    });
  });

  group('Self-Updater v6: клиент, манифест, fs и сервис', () {
    test(
      'HttpGitHubReleaseClient: beta-выборка, ошибки API и downloadAsset',
      () async {
        var mode = 'beta';
        final client = HttpGitHubReleaseClient(
          timeout: const Duration(milliseconds: 80),
          apiBase: 'https://api.test',
          httpClient: MockClient((request) async {
            if (request.url.path.contains('/releases')) {
              switch (mode) {
                case 'not-list':
                  return http.Response('{}', 200);
                case 'no-manifest':
                  return http.Response(
                    jsonEncode(<dynamic>[
                      'bad',
                      <String, dynamic>{
                        'tag_name': 'v1',
                        'draft': true,
                        'assets': <dynamic>[],
                      },
                      <String, dynamic>{
                        'tag_name': 'v2',
                        'assets': <dynamic>[
                          <String, dynamic>{
                            'name': 'other.zip',
                            'browser_download_url': 'https://x/y',
                          },
                        ],
                      },
                    ]),
                    200,
                  );
                case 'timeout':
                  await Future<void>.delayed(const Duration(milliseconds: 200));
                  return http.Response('[]', 200);
                case 'network':
                  throw StateError('network down');
                case 'stable404':
                  return http.Response('', 404);
                case 'stable500':
                  return http.Response('', 500);
                case 'stable-bad-json':
                  return http.Response('not-json', 200);
                case 'stable-nonmap':
                  return http.Response('[]', 200);
                case 'stable-prerelease':
                  return http.Response(
                    jsonEncode(<String, dynamic>{
                      'tag_name': 'v3',
                      'prerelease': true,
                      'assets': <dynamic>[],
                    }),
                    200,
                  );
                default:
                  return http.Response(
                    jsonEncode(<dynamic>[
                      <String, dynamic>{
                        'tag_name': 'v2',
                        'assets': <dynamic>[
                          <String, dynamic>{
                            'name': 'lan-sync-update.json',
                            'browser_download_url': 'https://x/manifest.json',
                            'size': 5,
                          },
                          <String, dynamic>{
                            'name': 'bad',
                            'browser_download_url': 'http://insecure/x',
                          },
                          'skip',
                        ],
                      },
                    ]),
                    200,
                  );
              }
            }
            // downloadAsset
            switch (mode) {
              case 'dl-404':
                return http.Response('', 404);
              case 'dl-timeout':
                await Future<void>.delayed(const Duration(milliseconds: 200));
                return http.Response.bytes(<int>[1], 200);
              case 'dl-error':
                throw const SocketException('download failed');
              default:
                return http.Response.bytes(<int>[1, 2, 3], 200);
            }
          }),
        );

        final beta = await client.fetchLatest(
          repository: 'a/b',
          channel: SelfUpdateChannel.beta,
        );
        expect(beta.tagName, 'v2');
        expect(
          beta.assets.keys,
          contains(SelfUpdaterService.manifestAssetName),
        );
        expect(beta.assets.keys, isNot(contains('bad')));

        mode = 'not-list';
        await expectLater(
          client.fetchLatest(
            repository: 'a/b',
            channel: SelfUpdateChannel.beta,
          ),
          throwsA(isA<SelfUpdateException>()),
        );
        mode = 'no-manifest';
        await expectLater(
          client.fetchLatest(
            repository: 'a/b',
            channel: SelfUpdateChannel.beta,
          ),
          throwsA(isA<SelfUpdateException>()),
        );
        mode = 'timeout';
        await expectLater(
          client.fetchLatest(
            repository: 'a/b',
            channel: SelfUpdateChannel.beta,
          ),
          throwsA(
            isA<SelfUpdateException>().having(
              (e) => e.message,
              'message',
              contains('Тайм'),
            ),
          ),
        );
        mode = 'network';
        await expectLater(
          client.fetchLatest(
            repository: 'a/b',
            channel: SelfUpdateChannel.beta,
          ),
          throwsA(
            isA<SelfUpdateException>().having(
              (e) => e.message,
              'message',
              contains('Не удалось получить релиз'),
            ),
          ),
        );
        for (final entry in <String, Type>{
          'stable404': SelfUpdateException,
          'stable500': SelfUpdateException,
          'stable-bad-json': SelfUpdateException,
          'stable-nonmap': SelfUpdateException,
          'stable-prerelease': SelfUpdateException,
        }.entries) {
          mode = entry.key;
          await expectLater(
            client.fetchLatest(
              repository: 'a/b',
              channel: SelfUpdateChannel.stable,
            ),
            throwsA(isA<SelfUpdateException>()),
            reason: entry.key,
          );
        }

        const asset = RemoteReleaseAsset(
          name: 'a',
          downloadUrl: 'https://example.test/a',
          size: 1,
        );
        await expectLater(
          client.downloadAsset(
            const RemoteReleaseAsset(
              name: 'a',
              downloadUrl: 'http://insecure/a',
              size: 1,
            ),
            maxBytes: 10,
          ),
          throwsA(isA<SelfUpdateException>()),
        );
        mode = 'dl-404';
        await expectLater(
          client.downloadAsset(asset, maxBytes: 10),
          throwsA(isA<SelfUpdateException>()),
        );
        mode = 'dl-timeout';
        await expectLater(
          client.downloadAsset(asset, maxBytes: 10),
          throwsA(
            isA<SelfUpdateException>().having(
              (e) => e.message,
              'message',
              contains('Тайм'),
            ),
          ),
        );
        mode = 'dl-error';
        await expectLater(
          client.downloadAsset(asset, maxBytes: 10),
          throwsA(isA<SelfUpdateException>()),
        );
        mode = 'dl-ok';
        expect(await client.downloadAsset(asset, maxBytes: 10), <int>[1, 2, 3]);
        await expectLater(
          client.downloadAsset(asset, maxBytes: 2),
          throwsA(isA<SelfUpdateException>()),
        );
      },
    );

    test(
      'SelfUpdateManifest.parse: версии, rollout, ассеты и rollout-eligibility',
      () {
        final baseSha = 'a' * 64;
        Map<String, dynamic> base() => <String, dynamic>{
          'version': '1.2.3',
          'build': 5,
          'notes': ' n ',
          'channel': 'beta',
          'rollout': <String, dynamic>{'percent': 30},
          'keyId': 'key',
          'signature': 'sig',
          'assets': <String, dynamic>{
            'windows': <String, dynamic>{
              'name': 'win.zip',
              'sha256': baseSha.toUpperCase(),
              'size': -5,
            },
            'android': <String, dynamic>{
              'name': 'app.apk',
              'sha256': baseSha,
              'url': 'https://cdn/app.apk',
              'size': 10,
            },
          },
        };
        final manifest = SelfUpdateManifest.parse(
          base(),
          repository: 'repo/x',
          releaseAssets: <String, RemoteReleaseAsset>{
            'win.zip': const RemoteReleaseAsset(
              name: 'win.zip',
              downloadUrl: 'https://cdn/win.zip',
              size: 42,
            ),
          },
        );
        expect(manifest.version, '1.2.3');
        expect(manifest.channel, SelfUpdateChannel.beta);
        expect(manifest.rolloutPercent, 30);
        expect(manifest.notes, 'n');
        expect(manifest.windowsAsset!.downloadUrl, 'https://cdn/win.zip');
        expect(manifest.windowsAsset!.size, 0);
        expect(manifest.androidAsset!.downloadUrl, 'https://cdn/app.apk');
        expect(manifest.assetFor(SelfUpdatePlatform.android)!.name, 'app.apk');
        expect(manifest.assetFor(SelfUpdatePlatform.windows)!.name, 'win.zip');
        expect(manifest.isEligibleForRollout('any'), anyOf(isTrue, isFalse));
        final parsedNumRollout = SelfUpdateManifest.parse(
          base()..['rollout'] = 50,
          repository: 'r',
        );
        expect(parsedNumRollout.rolloutPercent, 50);
        final noRollout = SelfUpdateManifest.parse(
          base()..remove('rollout'),
          repository: 'r',
        );
        expect(noRollout.rolloutPercent, 100);
        expect(noRollout.isEligibleForRollout('device'), isTrue);
        final zeroRollout = SelfUpdateManifest.parse(
          base()..['rollout'] = <String, dynamic>{'percent': 0},
          repository: 'r',
        );
        expect(zeroRollout.isEligibleForRollout('device'), isFalse);
        final defaultUrl = SelfUpdateManifest.parse(
          base(),
          repository: 'repo/x',
        );
        expect(
          defaultUrl.windowsAsset!.downloadUrl,
          'https://github.com/repo/x/releases/download/v1.2.3/win.zip',
        );
        expect(defaultUrl.channel, SelfUpdateChannel.beta);

        for (final version in <String>['', '..', 'a' * 41, 'bad/version']) {
          final map = base()..['version'] = version;
          expect(
            () => SelfUpdateManifest.parse(map, repository: 'r'),
            throwsA(isA<SelfUpdateException>()),
            reason: version,
          );
        }
        for (final rollout in <Object>[
          <String, dynamic>{'percent': -1},
          101,
        ]) {
          final map = base()..['rollout'] = rollout;
          expect(
            () => SelfUpdateManifest.parse(map, repository: 'r'),
            throwsA(isA<SelfUpdateException>()),
          );
        }
        expect(
          () => SelfUpdateManifest.parse(
            base()..['signature'] = '  ',
            repository: 'r',
          ),
          throwsA(isA<SelfUpdateException>()),
        );
        final noAssets = SelfUpdateManifest.parse(
          base()..['assets'] = 'bad',
          repository: 'r',
        );
        expect(noAssets.windowsAsset, isNull);

        Map<String, dynamic> withWindows(Map<String, dynamic> asset) =>
            base()..['assets'] = <String, dynamic>{'windows': asset};
        expect(
          () => SelfUpdateManifest.parse(
            withWindows(<String, dynamic>{
              'name': '../evil.zip',
              'sha256': baseSha,
            }),
            repository: 'r',
          ),
          throwsA(isA<SelfUpdateException>()),
        );
        expect(
          () => SelfUpdateManifest.parse(
            withWindows(<String, dynamic>{
              'name': 'win.zip',
              'sha256': 'short',
            }),
            repository: 'r',
          ),
          throwsA(isA<SelfUpdateException>()),
        );
        expect(
          () => SelfUpdateManifest.parse(
            withWindows(<String, dynamic>{
              'name': 'win.zip',
              'sha256': baseSha,
              'url': 'http://bad/win.zip',
            }),
            repository: 'r',
          ),
          throwsA(isA<SelfUpdateException>()),
        );
        expect(
          () => SelfUpdateManifest.parse(
            withWindows(<String, dynamic>{
              'name': 'bad name.zip',
              'sha256': baseSha,
            }),
            repository: 'r',
          ),
          throwsA(isA<SelfUpdateException>()),
        );
        expect(
          SelfUpdateManifest.rolloutBucket('d', '1.0', 1),
          inInclusiveRange(0, 99),
        );
        expect(
          SelfUpdateManifest.rolloutBucket('d', '1.0', 1),
          SelfUpdateManifest.rolloutBucket('d', '1.0', 1),
        );
        expect(const SelfUpdateException('boom').toString(), contains('boom'));
        final stateJson = const SelfUpdaterState(
          phase: SelfUpdatePhase.available,
          message: 'm',
          progress: 0.5,
          downloadedBytes: 3,
        ).toJson();
        expect(stateJson['phase'], 'available');
        final opJson = const SelfUpdateOperationResult(
          success: true,
          phase: SelfUpdatePhase.completed,
          message: 'ok',
          filesWritten: 2,
        ).toJson();
        expect(opJson['filesWritten'], 2);
      },
    );

    test('IoAtomicFs, IoStagedFileWriter, restart launcher и APK installer', () async {
      final dir = await Directory.systemTemp.createTemp('lansync_v6_fs_');
      addTearDown(() => dir.delete(recursive: true));
      const fs = IoAtomicFs();
      final nested =
          '${dir.path}${Platform.pathSeparator}a${Platform.pathSeparator}b.txt';
      await fs.createDirectory('${dir.path}${Platform.pathSeparator}a');
      await fs.writeFile(nested, <int>[1, 2, 3]);
      expect(await fs.exists(nested), isTrue);
      expect(await fs.exists('${dir.path}${Platform.pathSeparator}a'), isTrue);
      expect(
        await fs.exists('${dir.path}${Platform.pathSeparator}missing'),
        isFalse,
      );
      expect(await fs.readFile(nested), <int>[1, 2, 3]);
      final target = '${dir.path}${Platform.pathSeparator}target.bin';
      await fs.writeFile(target, <int>[9]);
      await fs.rename(nested, target);
      expect(await File(nested).exists(), isFalse);
      expect(await fs.readFile(target), <int>[1, 2, 3]);
      await fs.delete(target);
      expect(await fs.exists(target), isFalse);
      final subDir = '${dir.path}${Platform.pathSeparator}del_dir';
      await fs.writeFile('$subDir${Platform.pathSeparator}x.txt', <int>[1]);
      await fs.delete(subDir);
      expect(await fs.exists(subDir), isFalse);
      await fs.writeFile(
        '${dir.path}${Platform.pathSeparator}rec${Platform.pathSeparator}y.txt',
        <int>[1],
      );
      await fs.deleteRecursive('${dir.path}${Platform.pathSeparator}rec');
      expect(
        await fs.exists('${dir.path}${Platform.pathSeparator}rec'),
        isFalse,
      );
      final single = '${dir.path}${Platform.pathSeparator}single.txt';
      await fs.writeFile(single, <int>[1]);
      await fs.deleteRecursive(single);
      await fs.deleteRecursive('${dir.path}${Platform.pathSeparator}nope');
      await fs.delete('${dir.path}${Platform.pathSeparator}nope2');

      final stageDir = Directory('${dir.path}${Platform.pathSeparator}stage');
      final writer = IoStagedFileWriter(
        directoryProvider: () async => stageDir,
      );
      final writtenPath = await writer.writeTempFile('a b/c?.bin', <int>[4, 5]);
      expect(writtenPath, endsWith('a_b_c_.bin'));
      expect(await File(writtenPath).readAsBytes(), <int>[4, 5]);
      final defaultWriter = IoStagedFileWriter();
      final defaultPath = await defaultWriter.writeTempFile(
        'v6_test_tmp.bin',
        <int>[1],
      );
      expect(await File(defaultPath).exists(), isTrue);
      await File(defaultPath).delete();

      TestWidgetsFlutterBinding.ensureInitialized();
      const channel = MethodChannel('lan_sync/v6_restart');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var restartCalls = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        restartCalls++;
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final launcher = PlatformSelfRestartLauncher(channel: channel);
      await launcher.restart();
      expect(restartCalls, 1);
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => throw PlatformException(code: 'E', message: 'boom'),
      );
      await expectLater(
        launcher.restart(),
        throwsA(
          isA<SelfUpdateException>().having(
            (e) => e.message,
            'message',
            contains('boom'),
          ),
        ),
      );
      final missingLauncher = PlatformSelfRestartLauncher(
        channel: const MethodChannel('lan_sync/v6_missing_restart'),
      );
      await expectLater(
        missingLauncher.restart(),
        throwsA(isA<SelfUpdateException>()),
      );

      const installer = PlatformAndroidApkInstaller();
      final missingApk = await installer.install(
        '${dir.path}${Platform.pathSeparator}missing.apk',
        expectedSha256: 'abc',
      );
      expect(missingApk.status, 'missing');
      final apkPath = '${dir.path}${Platform.pathSeparator}app.apk';
      final apkBytes = <int>[7, 8, 9];
      await File(apkPath).writeAsBytes(apkBytes);
      final badHash = await installer.install(apkPath, expectedSha256: '00');
      expect(badHash.status, 'sha256_mismatch');
      final goodHash = crypto.sha256.convert(apkBytes).toString();
      final notAndroid = await installer.install(
        apkPath,
        expectedSha256: goodHash.toUpperCase(),
      );
      expect(notAndroid.ok, isFalse);
      expect(notAndroid.status, 'signature_invalid');
    });

    test('WindowsAtomicReplacer: ошибки, журнал и восстановление', () async {
      final kv = InMemoryProKvStore();
      final fs = _MemFs();
      final replacer = WindowsAtomicReplacer(
        fs: fs,
        kvStore: kv,
        clock: () => DateTime.utc(2026, 1, 1),
      );
      Future<SelfReplaceResult> apply({
        Map<String, List<int>> files = const <String, List<int>>{
          'app.exe': <int>[9],
        },
        String installDir = '/app',
        String backupDir = '/app.old',
        String stagingDir = '/app.staging',
      }) => replacer.apply(
        files: files,
        installDir: installDir,
        backupDir: backupDir,
        stagingDir: stagingDir,
        version: '1.0',
      );

      expect(
        (await apply(files: const <String, List<int>>{})).error,
        contains('Нет файлов'),
      );
      expect(
        (await apply(installDir: '  ')).error,
        contains('Не заданы каталоги'),
      );
      expect(
        (await apply(
          files: const <String, List<int>>{
            '../evil': <int>[1],
          },
        )).error,
        contains('Небезопасный путь'),
      );
      // Ошибка записи в staging.
      fs.failStagingWrite = true;
      final stageErr = await apply();
      expect(stageErr.success, isFalse);
      expect(stageErr.error, contains('Не удалось подготовить'));
      fs.failStagingWrite = false;

      // Ошибка резервного копирования.
      fs.files['/app/app.exe'] = <int>[1];
      fs.failBackupWrite = true;
      final backupErr = await apply();
      expect(backupErr.success, isFalse);
      expect(backupErr.error, contains('Не удалось создать резервную копию'));
      fs.failBackupWrite = false;

      // Ошибка чтения резервной копии.
      fs.failBackupRead = true;
      final readErr = await apply();
      expect(readErr.error, contains('Не удалось создать резервную копию'));
      fs.failBackupRead = false;

      // Ошибка замены + ошибка отката (удаляем бэкап перед восстановлением).
      fs.files.clear();
      fs.files['/app/app.exe'] = <int>[1];
      fs.failRenameContains = 'staging';
      final failApply = await apply();
      expect(failApply.success, isFalse);
      // rename падает на staging/app.exe после записи журнала — откат идёт
      // по бэкапу, который существует, но deleteRecursive бэкапа не трогали.
      expect(failApply.rolledBack, isTrue);
      fs.failRenameContains = null;

      // Откат без журнала.
      kv.values.remove(WindowsAtomicReplacer.journalKey);
      final noJournal = await replacer.rollbackLastUpdate();
      expect(noJournal.success, isFalse);
      expect(noJournal.error, contains('Нет журнала'));
      expect(await replacer.recoverIfNeeded(), isNull);

      // Повреждённый журнал игнорируется.
      kv.values[WindowsAtomicReplacer.journalKey] = '{bad';
      expect(await replacer.rollbackLastUpdate(), isNotNull);
      kv.values[WindowsAtomicReplacer.journalKey] = '[]';
      expect((await replacer.rollbackLastUpdate()).success, isFalse);
      kv.values[WindowsAtomicReplacer.journalKey] = jsonEncode(
        <String, dynamic>{'stage': 'replacing'},
      );
      expect((await replacer.rollbackLastUpdate()).success, isFalse);

      // Журнал completed/rolled_back не требует восстановления.
      kv.values[WindowsAtomicReplacer.journalKey] = jsonEncode(
        <String, dynamic>{
          'stage': 'completed',
          'version': '1',
          'installDir': '/app',
          'backupDir': '/app.old',
          'stagingDir': '/app.staging',
          'files': <String>['app.exe'],
          'existed': <String>['app.exe'],
          'updatedAt': 1,
        },
      );
      expect(await replacer.recoverIfNeeded(), isNull);

      // Восстановление с отсутствующим бэкапом возвращает ошибку.
      kv.values[WindowsAtomicReplacer.journalKey] = jsonEncode(
        <String, dynamic>{
          'stage': 'replacing',
          'version': '1',
          'installDir': '/app',
          'backupDir': '/app.old',
          'stagingDir': '/app.staging',
          'files': <String>['app.exe'],
          'existed': <String>['app.exe'],
          'updatedAt': 1,
        },
      );
      fs.files.remove('/app.old/app.exe');
      final badRecover = await replacer.recoverIfNeeded();
      expect(badRecover, isNotNull);
      expect(badRecover!.success, isFalse);
      expect(badRecover.error, contains('Нет резервной копии'));
      final badRollback = await replacer.rollbackLastUpdate();
      expect(badRollback.success, isFalse);
      expect(badRollback.error, contains('Нет резервной копии'));
    });

    test(
      'SelfUpdaterService: проверка обновлений и граничные ошибки',
      () async {
        final fixture = await _fixture();
        addTearDown(fixture.service.dispose);

        // start/stop/status/getters.
        await fixture.service.start();
        expect(fixture.service.isRunning, isTrue);
        expect(fixture.service.moduleId, ProModuleId.selfUpdater);
        expect(fixture.service.status()['active'], isTrue);
        await fixture.service.stop();
        expect(fixture.service.isRunning, isFalse);
        expect(fixture.service.latestManifest, isNull);
        expect(fixture.service.latestAsset, isNull);
        expect(fixture.service.downloadedBytesCount, isNull);
        expect(fixture.service.lastError, isNull);
        final states = <SelfUpdaterState>[];
        final stateSub = fixture.service.stateStream.listen(states.add);
        addTearDown(stateSub.cancel);

        // Нет обновления / build=0 с другой версией.
        final upToDate = await fixture.service.checkForUpdate(
          currentVersion: '4.1.0',
          currentBuild: 34,
        );
        expect(upToDate.status, SelfUpdateCheckStatus.upToDate);
        expect(upToDate.hasUpdate, isFalse);
        final available = await fixture.service.checkForUpdate(
          currentVersion: '4.0.0',
          currentBuild: 33,
        );
        expect(available.status, SelfUpdateCheckStatus.available);
        final buildZero = await _fixture(
          mutate: (m) {
            m['build'] = 0;
            return m;
          },
        );
        addTearDown(buildZero.service.dispose);
        expect(
          (await buildZero.service.checkForUpdate(
            currentVersion: '0.0.0',
            currentBuild: 1,
          )).hasUpdate,
          isTrue,
        );
        expect(states, isNotEmpty);

        // Каналы: setChannel/currentChannel.
        await fixture.service.setChannel(SelfUpdateChannel.beta);
        expect(await fixture.service.currentChannel(), SelfUpdateChannel.beta);
        await fixture.service.setChannel(SelfUpdateChannel.stable);
        expect(
          await fixture.service.currentChannel(),
          SelfUpdateChannel.stable,
        );

        // Draft / prerelease / missing asset / huge manifest / bad JSON / non-map.
        final draft = await _fixture(draft: true);
        addTearDown(draft.service.dispose);
        expect(
          (await draft.service.checkForUpdate(
            currentVersion: '1',
            currentBuild: 1,
          )).error,
          contains('черновик'),
        );
        final pre = await _fixture(prerelease: true);
        addTearDown(pre.service.dispose);
        expect(
          (await pre.service.checkForUpdate(
            currentVersion: '1',
            currentBuild: 1,
          )).error,
          contains('pre-release'),
        );
        final noManifest = await _fixture(addManifestAsset: false);
        addTearDown(noManifest.service.dispose);
        expect(
          (await noManifest.service.checkForUpdate(
            currentVersion: '1',
            currentBuild: 1,
          )).error,
          contains('отсутствует'),
        );
        final huge = await _fixture(manifestAssetSize: 10 * 1024 * 1024);
        addTearDown(huge.service.dispose);
        expect(
          (await huge.service.checkForUpdate(
            currentVersion: '1',
            currentBuild: 1,
          )).error,
          contains('слишком большой'),
        );
        for (final bytes in <List<int>>[
          utf8.encode('not-json'),
          utf8.encode('[1,2]'),
        ]) {
          final bad = await _fixture(manifestBytesOverride: bytes);
          addTearDown(bad.service.dispose);
          final res = await bad.service.checkForUpdate(
            currentVersion: '1',
            currentBuild: 1,
          );
          expect(res.status, SelfUpdateCheckStatus.error);
        }

        // Beta-манифест на stable и отсутствие платформенного ассета.
        final betaManifest = await _fixture(
          mutate: (m) {
            m['channel'] = 'beta';
            return m;
          },
        );
        addTearDown(betaManifest.service.dispose);
        expect(
          (await betaManifest.service.checkForUpdate(
            currentVersion: '1',
            currentBuild: 1,
          )).error,
          contains('Beta-манифест'),
        );
        final noPlatform = await _fixture(
          mutate: (m) {
            (m['assets'] as Map).remove('windows');
            return m;
          },
        );
        addTearDown(noPlatform.service.dispose);
        expect(
          (await noPlatform.service.checkForUpdate(
            currentVersion: '1',
            currentBuild: 1,
          )).error,
          contains('windows'),
        );

        // Исключение клиента → error с сообщением.
        final failing = await _fixture();
        addTearDown(failing.service.dispose);
        failing.client.fetchError = StateError('api down');
        final failed = await failing.service.checkForUpdate(
          currentVersion: '1',
          currentBuild: 1,
        );
        expect(failed.status, SelfUpdateCheckStatus.error);
        expect(failed.message, contains('Не удалось проверить'));
        expect(failing.service.lastError, contains('api down'));

        // downloadAndVerify без check → no_update.
        final noUpdate = await _fixture();
        addTearDown(noUpdate.service.dispose);
        expect((await noUpdate.service.downloadAndVerify()).error, 'no_update');
        expect(
          (await noUpdate.service.installDownloaded()).error,
          'not_downloaded',
        );

        // Ошибка generic при скачивании.
        final dl = await _fixture();
        addTearDown(dl.service.dispose);
        await dl.service.checkForUpdate(currentVersion: '1', currentBuild: 1);
        dl.client.downloadError = StateError('disk offline');
        final dlErr = await dl.service.downloadAndVerify();
        expect(dlErr.success, isFalse);
        expect(dlErr.message, contains('Ошибка скачивания'));

        // Размер не совпал с манифестом.
        final sizeMismatch = await _fixture(
          mutate: (m) {
            (((m['assets'] as Map)['windows']) as Map)['size'] = 999;
            return m;
          },
        );
        addTearDown(sizeMismatch.service.dispose);
        await sizeMismatch.service.checkForUpdate(
          currentVersion: '1',
          currentBuild: 1,
        );
        final mismatchResult = await sizeMismatch.service.downloadAndVerify();
        expect(mismatchResult.success, isFalse);
        expect(mismatchResult.error, contains('не совпадает с манифестом'));
      },
    );

    test(
      'SelfUpdaterService: установка, паника, откат и восстановление',
      () async {
        final fixture = await _fixture();
        addTearDown(fixture.service.dispose);
        await fixture.service.panicLock();
        expect(fixture.service.isPanicLocked, isTrue);
        expect(
          (await fixture.service.checkForUpdate(
            currentVersion: '1',
            currentBuild: 1,
          )).error,
          'panic_locked',
        );
        expect(
          (await fixture.service.downloadAndVerify()).error,
          'panic_locked',
        );
        expect(
          (await fixture.service.installWindowsUpdate(
            asset: const SelfUpdateAsset(
              name: 'a',
              downloadUrl: 'https://x',
              size: 1,
              sha256: '00',
            ),
            archiveBytes: <int>[1],
            version: '1',
          )).error,
          'panic_locked',
        );
        await expectLater(
          fixture.service.start(),
          throwsA(isA<SelfUpdateException>()),
        );
        expect(
          (await fixture.service.installAndroidUpdate(
            asset: const SelfUpdateAsset(
              name: 'a',
              downloadUrl: 'https://x',
              size: 1,
              sha256: '00',
            ),
            apkBytes: <int>[1],
          )).error,
          'panic_locked',
        );
        await fixture.service.unlock();
        expect(fixture.service.isPanicLocked, isFalse);
        expect(fixture.service.status()['panicLocked'], isFalse);

        // Windows: checksum mismatch / пустой installDir / ошибка экстрактора.
        await fixture.service.checkForUpdate(
          currentVersion: '1',
          currentBuild: 1,
        );
        await fixture.service.downloadAndVerify();
        final asset = fixture.service.latestAsset!;
        final badHash = await fixture.service.installWindowsUpdate(
          asset: SelfUpdateAsset(
            name: asset.name,
            downloadUrl: asset.downloadUrl,
            size: asset.size,
            sha256: '0' * 64,
          ),
          archiveBytes: fixture.archiveBytes,
          version: '4.1.0',
        );
        expect(badHash.error, contains('SHA-256'));
        final emptyDir = await _fixture(mutate: (m) => m);
        addTearDown(emptyDir.service.dispose);
        final noDir = await emptyDir.service.installWindowsUpdate(
          asset: SelfUpdateAsset(
            name: 'a',
            downloadUrl: 'https://x',
            size: 1,
            sha256: crypto.sha256.convert(<int>[1]).toString(),
          ),
          archiveBytes: <int>[1],
          version: '1',
          installDir: '  ',
        );
        expect(noDir.error, contains('каталог установки'));

        fixture.extractor.error = const SelfUpdateException('bad zip');
        final badZip = await fixture.service.installDownloaded();
        expect(badZip.success, isFalse);
        expect(badZip.error, contains('bad zip'));
        fixture.extractor.error = StateError('unzip crash');
        final crashZip = await fixture.service.installDownloaded();
        expect(crashZip.error, contains('Не удалось распаковать'));

        // Успешная установка с ошибкой рестарта.
        fixture.extractor.error = null;
        fixture.restart.error = StateError('restart failed');
        final noRestart = await fixture.service.installDownloaded();
        expect(noRestart.success, isTrue);
        expect(noRestart.restarted, isFalse);
        expect(noRestart.error, contains('restart failed'));

        // Ошибка применения (пустой архив → нет файлов) и откат.
        await fixture.service.checkForUpdate(
          currentVersion: '1',
          currentBuild: 1,
        );
        final reDownload = await fixture.service.downloadAndVerify();
        expect(reDownload.success, isTrue);
        fixture.extractor.files = <String, List<int>>{};
        final applyFail = await fixture.service.installDownloaded();
        expect(applyFail.success, isFalse);
        expect(applyFail.phase, SelfUpdatePhase.error);
        expect(applyFail.rolledBack, isFalse);

        // rollbackWindows без журнала.
        fixture.kv.values.remove(WindowsAtomicReplacer.journalKey);
        final rollbackNone = await fixture.service.rollbackWindows();
        expect(rollbackNone.success, isFalse);
        expect(rollbackNone.error, contains('Нет журнала'));
        expect(await fixture.service.recoverAfterRestart(), isNull);

        // Ошибка восстановления после перезапуска.
        fixture.kv.values[WindowsAtomicReplacer.journalKey] = jsonEncode(
          <String, dynamic>{
            'stage': 'replacing',
            'version': '4.1.0',
            'installDir': '/app',
            'backupDir': '/app.old',
            'stagingDir': '/app.staging',
            'files': <String>['missing.exe'],
            'existed': <String>['missing.exe'],
            'updatedAt': 1,
          },
        );
        final badRecovery = await fixture.service.recoverAfterRestart();
        expect(badRecovery, isNotNull);
        expect(badRecovery!.success, isFalse);
        expect(badRecovery.phase, SelfUpdatePhase.error);

        // Android: успешный сценарий, ошибка установщика и исключение.
        final android = await _fixture(platform: SelfUpdatePlatform.android);
        addTearDown(android.service.dispose);
        await android.service.checkForUpdate(
          currentVersion: '1',
          currentBuild: 1,
        );
        await android.service.downloadAndVerify();
        final androidOk = await android.service.installDownloaded();
        expect(androidOk.success, isTrue);
        expect(androidOk.phase, SelfUpdatePhase.completed);
        expect(android.writer.bytes, android.apkBytes);
        final badApkHash = await android.service.installAndroidUpdate(
          asset: SelfUpdateAsset(
            name: 'a',
            downloadUrl: 'https://x',
            size: 1,
            sha256: '0' * 64,
          ),
          apkBytes: android.apkBytes,
        );
        expect(badApkHash.success, isFalse);
        final apkSha = crypto.sha256.convert(android.apkBytes).toString();
        android.installer.result = const AndroidInstallResult(
          ok: false,
          status: 'installer_error',
          message: 'Пользователь отменил',
        );
        final installFail = await android.service.installAndroidUpdate(
          asset: SelfUpdateAsset(
            name: 'a',
            downloadUrl: 'https://x',
            size: android.apkBytes.length,
            sha256: apkSha,
          ),
          apkBytes: android.apkBytes,
        );
        expect(installFail.success, isFalse);
        expect(installFail.error, 'installer_error');
        android.installer.error = StateError('installer crash');
        final installCrash = await android.service.installAndroidUpdate(
          asset: SelfUpdateAsset(
            name: 'a',
            downloadUrl: 'https://x',
            size: android.apkBytes.length,
            sha256: apkSha,
          ),
          apkBytes: android.apkBytes,
        );
        expect(installCrash.message, contains('Ошибка установки APK'));
        android.installer.error = null;
        android.installer.result = const AndroidInstallResult(
          ok: true,
          status: 'started',
        );
        android.writer.error = StateError('no space');
        final writerFail = await android.service.installAndroidUpdate(
          asset: SelfUpdateAsset(
            name: 'a',
            downloadUrl: 'https://x',
            size: android.apkBytes.length,
            sha256: apkSha,
          ),
          apkBytes: android.apkBytes,
        );
        expect(writerFail.error, contains('no space'));
        android.writer.error = null;
        android.writer.name = null;
        // oneClick: уже установлено → не скачивает и не ставит.
        final oneClick = await android.service.oneClickUpdate(
          currentVersion: '4.1.0',
          currentBuild: 99,
        );
        expect(oneClick.success, isFalse);
        expect(oneClick.phase, SelfUpdatePhase.upToDate);
      },
    );
  });
}

ControlAlarm alarm() =>
    ControlAlarm(type: 'test', message: 'msg', timestamp: DateTime.utc(2026));
