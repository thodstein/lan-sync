import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/models/enums.dart';
import 'package:lan_sync/core/utils/device_conditions.dart';
import 'package:lan_sync/network/discovery/discovery_service.dart';
import 'package:lan_sync/network/transport/peer_lookup.dart';
import 'package:lan_sync/network/transport/transport_client.dart';
import 'package:lan_sync/network/transport/transport_server.dart';
import 'package:lan_sync/sync/backup/photo_backup_service.dart';
import 'package:lan_sync/sync/engine/sync_engine.dart';
import 'package:lan_sync/sync/scanner/file_scanner.dart';
import 'package:path/path.dart' as p;

class _FakePowerInfo implements PowerInfoProvider {
  _FakePowerInfo();

  bool charging = true;

  @override
  Future<int> batteryLevel() async => charging ? 100 : 50;

  @override
  Future<bool> isCharging() async => charging;
}

class _TestClock {
  _TestClock(this.now);

  DateTime now;

  DateTime call() => now;
}

class _TestEnv {
  _TestEnv._({
    required this.tempDir,
    required this.androidBase,
    required this.db,
    required this.crypto,
    required this.scanner,
    required this.engine,
    required this.power,
    required this.clock,
  });

  final Directory tempDir;
  final Directory androidBase;
  final AppDatabase db;
  final CryptoService crypto;
  final FileScanner scanner;
  final SyncEngine engine;
  final _FakePowerInfo power;
  final _TestClock clock;

  static Future<_TestEnv> create() async {
    final tempDir = await Directory.systemTemp.createTemp(
      'lansync_photo_backup_',
    );
    final androidBase = Directory(p.join(tempDir.path, 'storage'));
    await androidBase.create(recursive: true);
    final db = AppDatabase(NativeDatabase.memory());
    final crypto = CryptoService(secretStore: InMemorySecretStore());
    final scanner = FileScanner(
      db: db,
      crypto: crypto,
      isAndroidOverride: true,
      isWindowsOverride: false,
      externalStorageDirProvider: () async => androidBase,
    );
    final discovery = DiscoveryService(
      db: db,
      crypto: crypto,
      localName: 'Phone',
      localPlatform: 'android',
    );
    final server = TransportServer(
      crypto: crypto,
      localName: 'Phone',
      localPlatform: 'android',
      lookupPairedPeer: (deviceId) => lookupPairedPeer(db, deviceId),
      onPairChannel: (_) async {},
    );
    final client = TransportClient(
      crypto: crypto,
      localName: 'Phone',
      localPlatform: 'android',
      lookupPairedPeer: (deviceId) => lookupPairedPeer(db, deviceId),
    );
    final engine = SyncEngine(
      db: db,
      crypto: crypto,
      scanner: scanner,
      server: server,
      client: client,
      discovery: discovery,
      localName: 'Phone',
      localPlatform: 'android',
      localIsPcOverride: false,
    );
    return _TestEnv._(
      tempDir: tempDir,
      androidBase: androidBase,
      db: db,
      crypto: crypto,
      scanner: scanner,
      engine: engine,
      power: _FakePowerInfo(),
      clock: _TestClock(DateTime.utc(2026, 12, 23, 10)),
    );
  }

  Future<void> dispose() async {
    await engine.dispose();
    await db.close();
    try {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    } catch (_) {
      // Временная папка могла быть уже удалена.
    }
  }
}

class _SeededPaired {
  const _SeededPaired({
    required this.pc,
    required this.phone,
    required this.pcId,
    required this.phoneId,
  });

  final PairedDevice pc;
  final PairedDevice phone;
  final String pcId;
  final String phoneId;
}

class _UploadCall {
  const _UploadCall({
    required this.localPath,
    required this.peerId,
    required this.category,
  });

  final String localPath;
  final String peerId;
  final FileCategory category;
}

class _FakeBackend {
  _FakeBackend(
    this.env, {
    List<PairedDevice> paired = const <PairedDevice>[],
    bool charging = true,
    this.wifi = true,
  }) : paired = List<PairedDevice>.from(paired),
       charging = charging;

  final _TestEnv env;
  List<PairedDevice> paired;
  bool charging;
  bool wifi;
  List<PhotoBackupCandidate> candidates = const <PhotoBackupCandidate>[];
  final List<_UploadCall> uploads = <_UploadCall>[];
  int sourceCalls = 0;
  Future<String> Function(
    _UploadCall call,
    void Function(int sent, int total, double speed)? onProgress,
  )?
  onUpload;

  PhotoBackupService build({
    Duration tickInterval = const Duration(minutes: 2),
  }) {
    env.power.charging = charging;
    return PhotoBackupService(
      db: env.db,
      engine: env.engine,
      scanner: env.scanner,
      powerInfo: env.power,
      wifiChecker: () async => wifi,
      clock: env.clock.call,
      pairedDevicesProvider: () async => List<PairedDevice>.from(paired),
      sourceProvider: () async {
        sourceCalls++;
        return List<PhotoBackupCandidate>.from(candidates);
      },
      uploader:
          ({
            required String localPath,
            required String peerId,
            required FileCategory category,
            void Function(int sent, int total, double speed)? onProgress,
          }) async {
            final call = _UploadCall(
              localPath: localPath,
              peerId: peerId,
              category: category,
            );
            uploads.add(call);
            final handler = onUpload;
            if (handler != null) {
              return handler(call, onProgress);
            }
            final size = await File(localPath).length();
            onProgress?.call(size, size, 1.0);
            return '${category.name}/${p.basename(localPath)}';
          },
      tickInterval: tickInterval,
    );
  }
}

Future<PairedDevice> _addDevice(
  _TestEnv env, {
  required String name,
  required String platform,
  required int seed,
}) {
  final publicKey = base64Encode(
    List<int>.generate(32, (index) => (seed * 37 + index * 7) & 0xFF),
  );
  return env.db.upsertPairedDevice(
    name: name,
    platform: platform,
    publicKey: publicKey,
  );
}

Future<_SeededPaired> _seedPaired(_TestEnv env) async {
  final pc = await _addDevice(env, name: 'My PC', platform: 'windows', seed: 1);
  final phone = await _addDevice(
    env,
    name: 'Phone',
    platform: 'android',
    seed: 2,
  );
  return _SeededPaired(
    pc: pc,
    phone: phone,
    pcId: PhotoBackupService.peerIdForDevice(pc),
    phoneId: PhotoBackupService.peerIdForDevice(phone),
  );
}

Future<PhotoBackupCandidate> _writeCandidate(
  Directory baseDir, {
  required String relativePath,
  required FileCategory category,
  required String content,
}) async {
  final file = File(p.join(baseDir.path, relativePath));
  await file.parent.create(recursive: true);
  await file.writeAsString(content);
  return PhotoBackupCandidate(
    localPath: file.path,
    relativePath: relativePath,
    category: category,
  );
}

Future<Map<String, dynamic>> _readState(_TestEnv env) async {
  final raw = await env.db.getKv(KvKeys.photoBackupState);
  expect(raw, isNotNull);
  return jsonDecode(raw!) as Map<String, dynamic>;
}

Future<PhotoBackupSummary?> _waitIdle(PhotoBackupService service) async {
  final deadline = DateTime.now().add(const Duration(seconds: 4));
  while (DateTime.now().isBefore(deadline)) {
    if (!service.isRunning && service.progress?.running == false) {
      return service.lastSummary;
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  fail('Фото-бэкап не завершился вовремя');
}

void main() {
  late _TestEnv env;

  setUp(() async {
    env = await _TestEnv.create();
  });

  tearDown(() async {
    await env.dispose();
  });

  group('PhotoBackupConfig и состояние', () {
    test('дефолты, copyWith и терпимый JSON', () {
      const defaults = PhotoBackupConfig();
      expect(defaults.enabled, isFalse);
      expect(defaults.chargingOnly, isTrue);
      expect(defaults.wifiOnly, isTrue);
      expect(defaults.targetPeerId, '');
      expect(defaults.includePhotos, isTrue);
      expect(defaults.includeScreenshots, isTrue);
      expect(defaults.includeVideos, isTrue);

      final custom = defaults.copyWith(
        enabled: true,
        chargingOnly: false,
        wifiOnly: false,
        targetPeerId: 'pc-1',
        includePhotos: false,
        includeScreenshots: false,
        includeVideos: false,
      );
      expect(
        PhotoBackupConfig.fromJson(jsonDecode(jsonEncode(custom.toJson()))),
        custom,
      );
      expect(custom.toJson()['targetPeerId'], 'pc-1');

      expect(PhotoBackupConfig.fromJson('не json'), defaults);
      expect(PhotoBackupConfig.fromJson(null), defaults);
      expect(PhotoBackupConfig.fromJson(<String, dynamic>{}), defaults);
      expect(
        PhotoBackupConfig.fromJson(<String, dynamic>{'enabled': 1}),
        isNot(defaults),
      );

      final tolerant = PhotoBackupConfig.fromJson(<String, dynamic>{
        'enabled': 'true',
        'chargingOnly': 0,
        'wifiOnly': 'нет',
        'targetPeerId': '  pc-2  ',
        'includePhotos': null,
        'includeScreenshots': 'false',
        'includeVideos': 1,
      });
      expect(tolerant.enabled, isTrue);
      expect(tolerant.chargingOnly, isFalse);
      expect(tolerant.wifiOnly, isTrue);
      expect(tolerant.targetPeerId, 'pc-2');
      expect(tolerant.includePhotos, isTrue);
      expect(tolerant.includeScreenshots, isFalse);
      expect(tolerant.includeVideos, isTrue);
    });

    test('saveConfig/loadConfig и повреждённый JSON', () async {
      final service = _FakeBackend(env).build();
      expect(await service.loadConfig(), const PhotoBackupConfig());

      const next = PhotoBackupConfig(
        enabled: true,
        chargingOnly: false,
        wifiOnly: false,
        targetPeerId: 'pc-1',
        includeScreenshots: false,
      );
      await service.saveConfig(next);
      expect(await service.loadConfig(), next);
      final raw = await env.db.getKv(KvKeys.photoBackupConfig);
      expect(raw, isNotNull);
      expect(jsonDecode(raw!), isA<Map<String, dynamic>>());

      await env.db.setKv(KvKeys.photoBackupConfig, '{битый json');
      expect(await service.loadConfig(), const PhotoBackupConfig());
      await env.db.setKv(KvKeys.photoBackupConfig, '[]');
      expect(await service.loadConfig(), const PhotoBackupConfig());
      await env.db.removeKv(KvKeys.photoBackupConfig);
      expect(await service.loadConfig(), const PhotoBackupConfig());
    });

    test('сводка: терпимый разбор JSON', () {
      final parsed = PhotoBackupSummary.fromJson(<String, dynamic>{
        'startedAt': 123,
        'finishedAt': '2026-12-23T10:00:00.000Z',
        'uploaded': '3',
        'skipped': 2.0,
        'failed': null,
        'bytesUploaded': '1024',
        'error': '',
        'targetPeerName': 42,
      });
      expect(parsed.startedAt.millisecondsSinceEpoch, 123);
      expect(parsed.finishedAt, DateTime.utc(2026, 12, 23, 10));
      expect(parsed.uploaded, 3);
      expect(parsed.skipped, 2);
      expect(parsed.failed, 0);
      expect(parsed.bytesUploaded, 1024);
      expect(parsed.totalBytes, 0);
      expect(parsed.error, isNull);
      expect(parsed.targetPeerName, isNull);

      final empty = PhotoBackupSummary.fromJson('мусор');
      expect(empty.uploaded, 0);
      expect(empty.error, isNull);
    });

    test('повреждённое состояние не мешает бэкапу', () async {
      final seeded = await _seedPaired(env);
      final candidate = await _writeCandidate(
        env.tempDir,
        relativePath: 'DCIM/Camera/one.jpg',
        category: FileCategory.photos,
        content: 'photo-bytes',
      );
      final backend = _FakeBackend(env, paired: <PairedDevice>[seeded.pc])
        ..candidates = <PhotoBackupCandidate>[candidate];
      final service = backend.build();

      await env.db.setKv(KvKeys.photoBackupState, '{битый json');
      expect(await service.loadLastSummary(), isNull);
      final summary = await service.runBackup(manual: true);
      expect(summary!.uploaded, 1);
      expect(await service.loadLastSummary(), summary);

      await env.db.setKv(
        KvKeys.photoBackupState,
        jsonEncode(<String, dynamic>{
          'backedUp': 'bad',
          'lastSummary': <int>[1, 2, 3],
        }),
      );
      expect(await service.loadLastSummary(), isNull);
      final second = await service.runBackup(manual: true);
      expect(second!.uploaded, 1);
      expect(backend.uploads.length, 2);
    });

    test('лимит записей backedUp в состоянии', () async {
      final seeded = await _seedPaired(env);
      final backedUp = <String, dynamic>{};
      const total = PhotoBackupService.maxBackedUpEntries + 7;
      for (var i = 0; i < total; i++) {
        backedUp['path_$i|1|1'] = i;
      }
      await env.db.setKv(
        KvKeys.photoBackupState,
        jsonEncode(<String, dynamic>{'version': 1, 'backedUp': backedUp}),
      );
      final backend = _FakeBackend(env, paired: <PairedDevice>[seeded.pc]);
      final service = backend.build();
      final summary = await service.runBackup(manual: true);
      expect(summary, isNotNull);
      expect(summary!.error, isNull);
      expect(backend.uploads, isEmpty);

      final saved = await _readState(env);
      final savedBackedUp = saved['backedUp'] as Map<String, dynamic>;
      expect(savedBackedUp.length, PhotoBackupService.maxBackedUpEntries);
      expect(savedBackedUp.containsKey('path_0|1|1'), isFalse);
      expect(
        savedBackedUp.containsKey(
          'path_${PhotoBackupService.maxBackedUpEntries + 6}|1|1',
        ),
        isTrue,
      );
      expect(
        savedBackedUp.containsKey(
          'path_${PhotoBackupService.maxBackedUpEntries}|1|1',
        ),
        isTrue,
      );
    });
  });

  group('Условия запуска и выбор цели', () {
    test(
      'disabled: автозапуск и tick не запускают, manual запускает',
      () async {
        final seeded = await _seedPaired(env);
        final candidate = await _writeCandidate(
          env.tempDir,
          relativePath: 'DCIM/Camera/one.jpg',
          category: FileCategory.photos,
          content: 'hello',
        );
        final backend = _FakeBackend(
          env,
          paired: <PairedDevice>[seeded.pc, seeded.phone],
        )..candidates = <PhotoBackupCandidate>[candidate];
        final service = backend.build();

        await service.saveConfig(const PhotoBackupConfig(enabled: false));
        expect(await service.runBackup(), isNull);
        expect(await service.tick(), isNull);
        expect(backend.uploads, isEmpty);
        expect(backend.sourceCalls, 0);

        env.power.charging = false;
        backend.wifi = false;
        final summary = await service.runBackup(manual: true);
        expect(summary, isNotNull);
        expect(summary!.uploaded, 1);
        expect(summary.error, isNull);
        expect(backend.uploads.length, 1);
      },
    );

    test(
      'chargingOnly и wifiOnly блокируют tick, manual их игнорирует',
      () async {
        final seeded = await _seedPaired(env);
        final candidate = await _writeCandidate(
          env.tempDir,
          relativePath: 'DCIM/Camera/one.jpg',
          category: FileCategory.photos,
          content: 'hello',
        );
        final backend = _FakeBackend(
          env,
          paired: <PairedDevice>[seeded.pc],
          charging: false,
          wifi: true,
        )..candidates = <PhotoBackupCandidate>[candidate];
        final service = backend.build();
        await service.saveConfig(const PhotoBackupConfig(enabled: true));

        expect(await service.tick(), isNull);
        expect(backend.uploads, isEmpty);

        env.power.charging = true;
        backend.wifi = false;
        expect(await service.tick(), isNull);
        expect(backend.uploads, isEmpty);

        backend.wifi = true;
        final summary = await service.tick();
        expect(summary!.uploaded, 1);
        expect(backend.uploads.length, 1);

        env.power.charging = false;
        backend.wifi = false;
        final manual = await service.runBackup(manual: true, force: true);
        expect(manual!.uploaded, 1);
        expect(backend.uploads.length, 2);

        await service.saveConfig(
          const PhotoBackupConfig(
            enabled: true,
            chargingOnly: false,
            wifiOnly: false,
          ),
        );
        final offConditions = await service.runBackup(force: true);
        expect(offConditions!.uploaded, 1);
        expect(backend.uploads.length, 3);
      },
    );

    test('нет сопряжённого ПК: summary с ошибкой, не бросает', () async {
      final candidate = await _writeCandidate(
        env.tempDir,
        relativePath: 'DCIM/Camera/one.jpg',
        category: FileCategory.photos,
        content: 'hello',
      );
      final backend = _FakeBackend(env)
        ..candidates = <PhotoBackupCandidate>[candidate];
      final service = backend.build();
      await service.saveConfig(const PhotoBackupConfig(enabled: true));

      final summary = await service.runBackup();
      expect(summary, isNotNull);
      expect(summary!.error, 'Нет сопряжённого ПК');
      expect(summary.uploaded, 0);
      expect(summary.skipped, 0);
      expect(summary.failed, 0);
      expect(backend.uploads, isEmpty);
      expect(service.lastSummary?.error, 'Нет сопряжённого ПК');
      expect(service.isRunning, isFalse);

      final saved = await _readState(env);
      final savedSummary = PhotoBackupSummary.fromJson(saved['lastSummary']);
      expect(savedSummary.error, 'Нет сопряжённого ПК');

      final manual = await service.runBackup(manual: true);
      expect(manual!.error, 'Нет сопряжённого ПК');
      expect(service.progress?.running, isFalse);
      expect(service.progress?.error, 'Нет сопряжённого ПК');
    });

    test(
      'выбор цели: override, config, первый Windows, иначе первый',
      () async {
        final seeded = await _seedPaired(env);
        final candidate = await _writeCandidate(
          env.tempDir,
          relativePath: 'DCIM/Camera/one.jpg',
          category: FileCategory.photos,
          content: 'hello',
        );
        final backend = _FakeBackend(
          env,
          paired: <PairedDevice>[seeded.pc, seeded.phone],
        )..candidates = <PhotoBackupCandidate>[candidate];
        final service = backend.build();
        await service.saveConfig(
          PhotoBackupConfig(
            enabled: true,
            chargingOnly: false,
            wifiOnly: false,
            targetPeerId: seeded.phoneId,
          ),
        );

        var summary = await service.runBackup(force: true);
        expect(summary!.targetPeerName, 'Phone');
        expect(backend.uploads.last.peerId, seeded.phoneId);

        summary = await service.runBackup(
          force: true,
          peerIdOverride: seeded.pcId,
        );
        expect(summary!.targetPeerName, 'My PC');
        expect(backend.uploads.last.peerId, seeded.pcId);

        await service.saveConfig(
          const PhotoBackupConfig(
            enabled: true,
            chargingOnly: false,
            wifiOnly: false,
            targetPeerId: 'missing-peer',
          ),
        );
        backend.paired = <PairedDevice>[seeded.phone, seeded.pc];
        summary = await service.runBackup(force: true);
        expect(summary!.targetPeerName, 'My PC');
        expect(backend.uploads.last.peerId, seeded.pcId);

        backend.paired = <PairedDevice>[seeded.phone];
        summary = await service.runBackup(force: true);
        expect(summary!.targetPeerName, 'Phone');
        expect(backend.uploads.last.peerId, seeded.phoneId);
      },
    );
  });

  group('Загрузка файлов', () {
    test(
      'успешный бэкап: категории, порядок, прогресс, сводка, состояние, журнал',
      () async {
        final seeded = await _seedPaired(env);
        final files = <PhotoBackupCandidate>[
          await _writeCandidate(
            env.tempDir,
            relativePath: 'DCIM/Camera/IMG_001.jpg',
            category: FileCategory.photos,
            content: 'a' * 10,
          ),
          await _writeCandidate(
            env.tempDir,
            relativePath: 'Pictures/IMG_002.heic',
            category: FileCategory.photos,
            content: 'b' * 20,
          ),
          await _writeCandidate(
            env.tempDir,
            relativePath: 'Pictures/Screenshots/shot_1.png',
            category: FileCategory.screenshots,
            content: 'c' * 30,
          ),
          await _writeCandidate(
            env.tempDir,
            relativePath: 'Movies/clip.mp4',
            category: FileCategory.videos,
            content: 'd' * 40,
          ),
        ];
        final backend = _FakeBackend(
          env,
          paired: <PairedDevice>[seeded.phone, seeded.pc],
        )..candidates = files;
        backend.onUpload = (call, onProgress) async {
          final size = await File(call.localPath).length();
          onProgress?.call(size ~/ 2, size, 5.0);
          onProgress?.call(size, size, 10.0);
          return '${call.category.name}/${p.basename(call.localPath)}';
        };
        final service = backend.build();
        final progressEvents = <PhotoBackupProgress>[];
        final subscription = service.progressStream.listen(progressEvents.add);
        await service.saveConfig(
          const PhotoBackupConfig(
            enabled: true,
            chargingOnly: true,
            wifiOnly: true,
          ),
        );
        env.clock.now = DateTime.utc(2026, 12, 23, 10, 0, 0);

        final summary = await service.runBackup();
        await Future<void>.delayed(Duration.zero);
        await subscription.cancel();

        expect(summary, isNotNull);
        expect(summary!.uploaded, 4);
        expect(summary.skipped, 0);
        expect(summary.failed, 0);
        expect(summary.bytesUploaded, 100);
        expect(summary.totalBytes, 100);
        expect(summary.error, isNull);
        expect(summary.targetPeerName, 'My PC');
        expect(summary.startedAt, DateTime.utc(2026, 12, 23, 10));
        expect(summary.finishedAt, DateTime.utc(2026, 12, 23, 10));

        expect(backend.uploads.length, 4);
        expect(
          backend.uploads.map((call) => call.category).toList(),
          <FileCategory>[
            FileCategory.photos,
            FileCategory.photos,
            FileCategory.screenshots,
            FileCategory.videos,
          ],
        );
        expect(
          backend.uploads.map((call) => p.basename(call.localPath)).toList(),
          <String>['IMG_001.jpg', 'IMG_002.heic', 'shot_1.png', 'clip.mp4'],
        );
        expect(
          backend.uploads.every((call) => call.peerId == seeded.pcId),
          isTrue,
        );

        expect(service.isRunning, isFalse);
        final finalProgress = service.progress!;
        expect(finalProgress.running, isFalse);
        expect(finalProgress.totalFiles, 4);
        expect(finalProgress.doneFiles, 4);
        expect(finalProgress.uploaded, 4);
        expect(finalProgress.skipped, 0);
        expect(finalProgress.failed, 0);
        expect(finalProgress.bytesUploaded, 100);
        expect(finalProgress.totalBytes, 100);
        expect(finalProgress.currentFile, isNull);
        expect(finalProgress.error, isNull);
        expect(finalProgress.fraction, 1.0);

        expect(progressEvents, isNotEmpty);
        expect(progressEvents.first.running, isTrue);
        expect(progressEvents.first.totalFiles, 4);
        expect(progressEvents.first.doneFiles, 0);
        expect(progressEvents.last.running, isFalse);
        expect(
          progressEvents.any(
            (event) => event.currentFile == 'DCIM/Camera/IMG_001.jpg',
          ),
          isTrue,
        );
        expect(
          progressEvents.any(
            (event) =>
                event.running &&
                event.currentFile == 'Pictures/IMG_002.heic' &&
                event.bytesUploaded >= 10,
          ),
          isTrue,
        );

        final saved = await _readState(env);
        final backedUp = saved['backedUp'] as Map<String, dynamic>;
        expect(backedUp.length, 4);
        for (final candidate in files) {
          final stat = await File(candidate.localPath).stat();
          final key =
              '${candidate.relativePath}|${stat.size}|'
              '${stat.modified.toUtc().millisecondsSinceEpoch}';
          expect(backedUp.containsKey(key), isTrue, reason: key);
          expect(backedUp[key], env.clock.now.millisecondsSinceEpoch);
        }
        final savedSummary = PhotoBackupSummary.fromJson(saved['lastSummary']);
        expect(savedSummary, summary);
        expect(service.lastSummary, summary);

        final freshBackend = _FakeBackend(
          env,
          paired: <PairedDevice>[seeded.pc],
        )..candidates = files;
        final freshService = freshBackend.build();
        expect(await freshService.loadLastSummary(), summary);

        final logs = await env.db.getLogs(limit: 50);
        expect(logs.length, 4);
        expect(logs.every((log) => log.direction == 'photo_backup'), isTrue);
        expect(
          logs.every((log) => log.status == SyncLogStatus.success.name),
          isTrue,
        );
        expect(
          logs.every((log) => log.message.startsWith('Фото-бэкап:')),
          isTrue,
        );
        expect(logs.map((log) => log.category).toSet(), <String>{
          'photos',
          'screenshots',
          'videos',
        });
        expect(logs.map((log) => log.fileName).toSet(), <String>{
          'IMG_001.jpg',
          'IMG_002.heic',
          'shot_1.png',
          'clip.mp4',
        });
      },
    );

    test(
      'повторный запуск пропускает уже загруженные файлы, force грузит снова',
      () async {
        final seeded = await _seedPaired(env);
        final files = <PhotoBackupCandidate>[
          await _writeCandidate(
            env.tempDir,
            relativePath: 'DCIM/Camera/a.jpg',
            category: FileCategory.photos,
            content: 'a' * 12,
          ),
          await _writeCandidate(
            env.tempDir,
            relativePath: 'Movies/b.mp4',
            category: FileCategory.videos,
            content: 'b' * 18,
          ),
        ];
        final backend = _FakeBackend(env, paired: <PairedDevice>[seeded.pc])
          ..candidates = files;
        final service = backend.build();

        final first = await service.runBackup(manual: true);
        expect(first!.uploaded, 2);
        expect(first.skipped, 0);
        expect(backend.uploads.length, 2);

        backend.uploads.clear();
        final second = await service.runBackup(manual: true);
        expect(second!.uploaded, 0);
        expect(second.skipped, 2);
        expect(second.failed, 0);
        expect(second.bytesUploaded, 0);
        expect(second.totalBytes, 30);
        expect(second.error, isNull);
        expect(backend.uploads, isEmpty);
        expect(backend.sourceCalls, 2);
        expect(service.progress!.skipped, 2);
        expect(service.progress!.doneFiles, 2);

        final forced = await service.runBackup(manual: true, force: true);
        expect(forced!.uploaded, 2);
        expect(forced.skipped, 0);
        expect(backend.uploads.length, 2);
      },
    );

    test('изменённый файл (размер или mtime) загружается снова', () async {
      final seeded = await _seedPaired(env);
      final fileA = await _writeCandidate(
        env.tempDir,
        relativePath: 'DCIM/Camera/a.jpg',
        category: FileCategory.photos,
        content: 'a' * 10,
      );
      final fileB = await _writeCandidate(
        env.tempDir,
        relativePath: 'DCIM/Camera/b.jpg',
        category: FileCategory.photos,
        content: 'b' * 10,
      );
      final backend = _FakeBackend(env, paired: <PairedDevice>[seeded.pc])
        ..candidates = <PhotoBackupCandidate>[fileA, fileB];
      final service = backend.build();

      final first = await service.runBackup(manual: true);
      expect(first!.uploaded, 2);

      await File(fileA.localPath).writeAsString('a' * 25);
      backend.uploads.clear();
      var summary = await service.runBackup(manual: true);
      expect(summary!.uploaded, 1);
      expect(summary.skipped, 1);
      expect(backend.uploads.single.localPath, fileA.localPath);
      var saved = await _readState(env);
      expect((saved['backedUp'] as Map<String, dynamic>).length, 2);

      await File(fileB.localPath).setLastModified(DateTime.utc(2030, 1, 1, 12));
      backend.uploads.clear();
      summary = await service.runBackup(manual: true);
      expect(summary!.uploaded, 1);
      expect(summary.skipped, 1);
      expect(backend.uploads.single.localPath, fileB.localPath);
      saved = await _readState(env);
      expect((saved['backedUp'] as Map<String, dynamic>).length, 2);
    });

    test(
      'ошибка одного файла не останавливает остальные и не попадает в backedUp',
      () async {
        final seeded = await _seedPaired(env);
        final good1 = await _writeCandidate(
          env.tempDir,
          relativePath: 'DCIM/Camera/good1.jpg',
          category: FileCategory.photos,
          content: 'a' * 10,
        );
        final bad = await _writeCandidate(
          env.tempDir,
          relativePath: 'DCIM/Camera/bad.jpg',
          category: FileCategory.photos,
          content: 'b' * 20,
        );
        final good2 = await _writeCandidate(
          env.tempDir,
          relativePath: 'Pictures/Screenshots/good2.png',
          category: FileCategory.screenshots,
          content: 'c' * 30,
        );
        final backend = _FakeBackend(env, paired: <PairedDevice>[seeded.pc])
          ..candidates = <PhotoBackupCandidate>[good1, bad, good2];
        backend.onUpload = (call, onProgress) async {
          final size = await File(call.localPath).length();
          if (p.basename(call.localPath) == 'bad.jpg') {
            onProgress?.call(5, size, 1.0);
            throw StateError('сеть недоступна');
          }
          onProgress?.call(size, size, 2.0);
          return '${call.category.name}/${p.basename(call.localPath)}';
        };
        final service = backend.build();

        final summary = await service.runBackup(manual: true);
        expect(summary!.uploaded, 2);
        expect(summary.failed, 1);
        expect(summary.skipped, 0);
        expect(summary.bytesUploaded, 40);
        expect(summary.totalBytes, 60);
        expect(summary.error, contains('сеть недоступна'));
        expect(
          backend.uploads.map((call) => p.basename(call.localPath)).toList(),
          <String>['good1.jpg', 'bad.jpg', 'good2.png'],
        );

        final saved = await _readState(env);
        final backedUp = (saved['backedUp'] as Map<String, dynamic>).keys;
        expect(backedUp.length, 2);
        expect(
          backedUp.any((key) => key.startsWith('DCIM/Camera/bad.jpg|')),
          isFalse,
        );
        expect(
          backedUp.any((key) => key.startsWith('DCIM/Camera/good1.jpg|')),
          isTrue,
        );
        expect(
          backedUp.any(
            (key) => key.startsWith('Pictures/Screenshots/good2.png|'),
          ),
          isTrue,
        );

        expect(service.progress!.running, isFalse);
        expect(service.progress!.uploaded, 2);
        expect(service.progress!.failed, 1);
        expect(service.progress!.bytesUploaded, 40);
        expect(service.progress!.error, contains('сеть недоступна'));

        final logs = await env.db.getLogs(limit: 50);
        expect(logs.length, 3);
        final successLogs = logs.where(
          (log) => log.status == SyncLogStatus.success.name,
        );
        final errorLogs = logs.where(
          (log) => log.status == SyncLogStatus.error.name,
        );
        expect(successLogs.length, 2);
        expect(errorLogs.length, 1);
        expect(errorLogs.single.fileName, 'bad.jpg');
        expect(errorLogs.single.message, contains('не удалось загрузить'));
        expect(logs.every((log) => log.direction == 'photo_backup'), isTrue);

        backend.onUpload = (call, onProgress) async {
          final size = await File(call.localPath).length();
          onProgress?.call(size, size, 2.0);
          return '${call.category.name}/${p.basename(call.localPath)}';
        };
        backend.uploads.clear();
        final retry = await service.runBackup(manual: true);
        expect(retry!.uploaded, 1);
        expect(retry.skipped, 2);
        expect(retry.failed, 0);
        expect(retry.error, isNull);
        expect(backend.uploads.single.localPath, bad.localPath);
      },
    );

    test('cancel останавливает после текущего файла', () async {
      final seeded = await _seedPaired(env);
      final files = <PhotoBackupCandidate>[
        await _writeCandidate(
          env.tempDir,
          relativePath: 'DCIM/Camera/1.jpg',
          category: FileCategory.photos,
          content: 'a' * 10,
        ),
        await _writeCandidate(
          env.tempDir,
          relativePath: 'DCIM/Camera/2.jpg',
          category: FileCategory.photos,
          content: 'b' * 20,
        ),
        await _writeCandidate(
          env.tempDir,
          relativePath: 'DCIM/Camera/3.jpg',
          category: FileCategory.photos,
          content: 'c' * 30,
        ),
      ];
      final started = Completer<void>();
      final release = Completer<void>();
      final backend = _FakeBackend(env, paired: <PairedDevice>[seeded.pc])
        ..candidates = files;
      backend.onUpload = (call, onProgress) async {
        if (!started.isCompleted) {
          started.complete();
          await release.future;
        }
        final size = await File(call.localPath).length();
        onProgress?.call(size, size, 1.0);
        return '${call.category.name}/${p.basename(call.localPath)}';
      };
      final service = backend.build();

      final future = service.runBackup(manual: true);
      expect(service.isRunning, isTrue);
      await started.future.timeout(const Duration(seconds: 2));
      service.cancel();
      expect(service.isRunning, isTrue);
      release.complete();

      final summary = await future;
      expect(summary, isNotNull);
      expect(summary!.error, 'Отменено');
      expect(summary.uploaded, 1);
      expect(summary.failed, 0);
      expect(summary.skipped, 0);
      expect(summary.totalBytes, 60);
      expect(backend.uploads.length, 1);
      expect(service.isRunning, isFalse);
      expect(service.progress!.running, isFalse);
      expect(service.progress!.error, 'Отменено');
    });

    test(
      'параллельный запуск возвращает null и не дублирует загрузку',
      () async {
        final seeded = await _seedPaired(env);
        final files = <PhotoBackupCandidate>[
          await _writeCandidate(
            env.tempDir,
            relativePath: 'DCIM/Camera/1.jpg',
            category: FileCategory.photos,
            content: 'a' * 10,
          ),
          await _writeCandidate(
            env.tempDir,
            relativePath: 'DCIM/Camera/2.jpg',
            category: FileCategory.photos,
            content: 'b' * 20,
          ),
        ];
        final started = Completer<void>();
        final release = Completer<void>();
        var firstCall = true;
        final backend = _FakeBackend(env, paired: <PairedDevice>[seeded.pc])
          ..candidates = files;
        backend.onUpload = (call, onProgress) async {
          if (firstCall) {
            firstCall = false;
            started.complete();
            await release.future;
          }
          final size = await File(call.localPath).length();
          onProgress?.call(size, size, 1.0);
          return '${call.category.name}/${p.basename(call.localPath)}';
        };
        final service = backend.build();

        final firstFuture = service.runBackup(manual: true);
        expect(service.isRunning, isTrue);
        await started.future.timeout(const Duration(seconds: 2));
        expect(await service.runBackup(manual: true), isNull);
        expect(await service.tick(), isNull);
        expect(backend.uploads.length, 1);
        release.complete();

        final first = await firstFuture;
        expect(first!.uploaded, 2);
        expect(backend.uploads.length, 2);
        expect(service.isRunning, isFalse);

        final again = await service.runBackup(manual: true);
        expect(again!.skipped, 2);
        expect(again.uploaded, 0);
        expect(backend.uploads.length, 2);
      },
    );

    test(
      'фильтры категорий includePhotos/includeScreenshots/includeVideos',
      () async {
        final seeded = await _seedPaired(env);
        final photo = await _writeCandidate(
          env.tempDir,
          relativePath: 'DCIM/Camera/p.jpg',
          category: FileCategory.photos,
          content: 'a' * 10,
        );
        final screenshot = await _writeCandidate(
          env.tempDir,
          relativePath: 'Pictures/Screenshots/s.png',
          category: FileCategory.screenshots,
          content: 'b' * 20,
        );
        final video = await _writeCandidate(
          env.tempDir,
          relativePath: 'Movies/v.mp4',
          category: FileCategory.videos,
          content: 'c' * 30,
        );
        final backend = _FakeBackend(env, paired: <PairedDevice>[seeded.pc])
          ..candidates = <PhotoBackupCandidate>[photo, screenshot, video];
        final service = backend.build();
        await service.saveConfig(
          const PhotoBackupConfig(
            enabled: true,
            chargingOnly: false,
            wifiOnly: false,
            includePhotos: true,
            includeScreenshots: false,
            includeVideos: true,
          ),
        );

        final summary = await service.runBackup();
        expect(summary!.uploaded, 2);
        expect(summary.totalBytes, 40);
        expect(service.progress!.totalFiles, 2);
        expect(
          backend.uploads.map((call) => call.category).toList(),
          <FileCategory>[FileCategory.photos, FileCategory.videos],
        );

        backend.uploads.clear();
        await service.saveConfig(
          const PhotoBackupConfig(
            enabled: true,
            chargingOnly: false,
            wifiOnly: false,
            includePhotos: false,
            includeScreenshots: false,
            includeVideos: false,
          ),
        );
        final none = await service.runBackup(manual: true);
        expect(none!.uploaded, 0);
        expect(none.failed, 0);
        expect(none.error, isNull);
        expect(service.progress!.totalFiles, 0);
        expect(backend.uploads, isEmpty);
      },
    );

    test('источник по умолчанию: DCIM, Pictures, Screenshots, Movies и классификация', () async {
      final seeded = await _seedPaired(env);
      Future<void> writeBase(String relativePath, String content) async {
        final file = File(p.join(env.androidBase.path, relativePath));
        await file.parent.create(recursive: true);
        await file.writeAsString(content);
      }

      await writeBase('DCIM/Camera/IMG_100.jpg', '1' * 10);
      await writeBase('Pictures/photo.png', '2' * 20);
      await writeBase('Pictures/Screenshots/screen.png', '3' * 30);
      await writeBase('Pictures/screenshot_2.jpg', '4' * 35);
      await writeBase('Screenshots/screenshot_1.gif', '5' * 40);
      await writeBase('Movies/clip.m4v', '6' * 50);
      await writeBase('Pictures/Video.MOV', '7' * 60);
      await writeBase('DCIM/Camera/note.txt', 'ignore');
      await writeBase('DCIM/Camera/.hidden.jpg', 'ignore');
      await writeBase('Pictures/photo.tmp', 'ignore');
      await writeBase('Pictures/Private/.nomedia', '');
      await writeBase('Pictures/Private/secret.jpg', 'ignore');

      final uploads = <_UploadCall>[];
      final service = PhotoBackupService(
        db: env.db,
        engine: env.engine,
        scanner: env.scanner,
        powerInfo: env.power,
        wifiChecker: () async => true,
        clock: env.clock.call,
        pairedDevicesProvider: () async => <PairedDevice>[seeded.pc],
        uploader:
            ({
              required String localPath,
              required String peerId,
              required FileCategory category,
              void Function(int sent, int total, double speed)? onProgress,
            }) async {
              uploads.add(
                _UploadCall(
                  localPath: localPath,
                  peerId: peerId,
                  category: category,
                ),
              );
              final size = await File(localPath).length();
              onProgress?.call(size, size, 1.0);
              return '${category.name}/${p.basename(localPath)}';
            },
      );

      final summary = await service.runBackup(manual: true);
      expect(summary!.uploaded, 7);
      expect(summary.failed, 0);
      expect(summary.skipped, 0);
      expect(summary.totalBytes, 10 + 20 + 30 + 35 + 40 + 50 + 60);
      expect(summary.targetPeerName, 'My PC');

      String relativeFor(_UploadCall call) {
        return p
            .relative(call.localPath, from: env.androidBase.path)
            .replaceAll('\\', '/');
      }

      final byPath = <String, FileCategory>{
        for (final call in uploads) relativeFor(call): call.category,
      };
      expect(byPath.keys.toSet(), <String>{
        'DCIM/Camera/IMG_100.jpg',
        'Pictures/photo.png',
        'Pictures/Screenshots/screen.png',
        'Pictures/screenshot_2.jpg',
        'Screenshots/screenshot_1.gif',
        'Movies/clip.m4v',
        'Pictures/Video.MOV',
      });
      expect(byPath['DCIM/Camera/IMG_100.jpg'], FileCategory.photos);
      expect(byPath['Pictures/photo.png'], FileCategory.photos);
      expect(
        byPath['Pictures/Screenshots/screen.png'],
        FileCategory.screenshots,
      );
      expect(byPath['Pictures/screenshot_2.jpg'], FileCategory.screenshots);
      expect(byPath['Screenshots/screenshot_1.gif'], FileCategory.screenshots);
      expect(byPath['Movies/clip.m4v'], FileCategory.videos);
      expect(byPath['Pictures/Video.MOV'], FileCategory.videos);
    });
  });

  group('Таймер и жизненный цикл', () {
    test(
      'start/stop таймера: tickInterval, идемпотентность, tick уважает условия',
      () async {
        final seeded = await _seedPaired(env);
        final candidate = await _writeCandidate(
          env.tempDir,
          relativePath: 'DCIM/Camera/one.jpg',
          category: FileCategory.photos,
          content: 'timer-bytes',
        );
        final backend = _FakeBackend(
          env,
          paired: <PairedDevice>[seeded.pc],
          charging: true,
          wifi: true,
        )..candidates = <PhotoBackupCandidate>[candidate];
        final service = backend.build(
          tickInterval: const Duration(milliseconds: 50),
        );

        await service.saveConfig(const PhotoBackupConfig(enabled: false));
        expect(await service.tick(), isNull);
        expect(backend.uploads, isEmpty);

        await service.saveConfig(
          const PhotoBackupConfig(
            enabled: true,
            chargingOnly: true,
            wifiOnly: true,
          ),
        );
        final started = Completer<void>();
        final release = Completer<void>();
        backend.onUpload = (call, onProgress) async {
          if (!started.isCompleted) {
            started.complete();
            await release.future;
          }
          final size = await File(call.localPath).length();
          onProgress?.call(size, size, 1.0);
          return '${call.category.name}/${p.basename(call.localPath)}';
        };

        service.start();
        service.start();
        await started.future.timeout(const Duration(seconds: 2));
        expect(service.isRunning, isTrue);
        service.stop();
        release.complete();
        final summary = await _waitIdle(service);
        expect(summary!.uploaded, 1);
        expect(backend.sourceCalls, 1);
        await Future<void>.delayed(const Duration(milliseconds: 150));
        expect(backend.sourceCalls, 1);
        expect(backend.uploads.length, 1);

        await service.dispose();
      },
    );

    test('dispose отменяет таймер и закрывает поток', () async {
      final seeded = await _seedPaired(env);
      final candidate = await _writeCandidate(
        env.tempDir,
        relativePath: 'DCIM/Camera/one.jpg',
        category: FileCategory.photos,
        content: 'dispose',
      );
      final backend = _FakeBackend(env, paired: <PairedDevice>[seeded.pc])
        ..candidates = <PhotoBackupCandidate>[candidate];
      final service = backend.build(
        tickInterval: const Duration(milliseconds: 30),
      );
      await service.saveConfig(const PhotoBackupConfig(enabled: true));
      final subscription = service.progressStream.listen((_) {});
      service.start();
      await service.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(backend.sourceCalls, 0);
      expect(backend.uploads, isEmpty);
      expect(await service.runBackup(manual: true), isNull);
      await service.dispose();
      await subscription.cancel();
    });
  });
}
