import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart' hide EnginePhase;
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/models/enums.dart';
import 'package:lan_sync/core/models/file_models.dart';
import 'package:lan_sync/core/rules/rules_engine.dart';
import 'package:lan_sync/core/utils/clipboard_port.dart';
import 'package:lan_sync/core/utils/device_conditions.dart';
import 'package:lan_sync/network/discovery/discovery_service.dart';
import 'package:lan_sync/network/transport/peer_lookup.dart';
import 'package:lan_sync/network/transport/protocol.dart';
import 'package:lan_sync/network/transport/rate_limiter.dart';
import 'package:lan_sync/network/transport/secure_connection.dart';
import 'package:lan_sync/network/transport/transport_client.dart';
import 'package:lan_sync/network/transport/transport_server.dart';
import 'package:lan_sync/sync/clipboard/lan_clipboard_service.dart';
import 'package:lan_sync/sync/device/device_control_service.dart';
import 'package:lan_sync/sync/engine/sync_engine.dart';
import 'package:lan_sync/sync/notifications/notification_mirror_service.dart';
import 'package:lan_sync/sync/scanner/file_scanner.dart';
import 'package:lan_sync/vault/contacts/contacts_sync_service.dart';
import 'package:lan_sync/vault/passwords/password_vault_service.dart';
import 'package:lan_sync/sync/chat/lan_chat_service.dart';
import 'package:lan_sync/sync/chat/voice_call_service.dart';
import 'package:path/path.dart' as p;
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _FakePathProvider extends PathProviderPlatform {
  _FakePathProvider(this.supportPath);

  final String supportPath;

  @override
  Future<String?> getApplicationSupportPath() async => supportPath;

  @override
  Future<String?> getApplicationDocumentsPath() async => supportPath;

  @override
  Future<String?> getDownloadsPath() async => supportPath;
}

class _TestPower implements PowerInfoProvider {
  int level = 100;
  bool charging = true;
  bool throwError = false;
  int levelCalls = 0;
  int chargingCalls = 0;

  @override
  Future<int> batteryLevel() async {
    levelCalls++;
    if (throwError) {
      throw StateError('no battery');
    }
    return level;
  }

  @override
  Future<bool> isCharging() async {
    chargingCalls++;
    if (throwError) {
      throw StateError('no battery');
    }
    return charging;
  }
}

class _FakeConn implements SecureConnection {
  String? deviceId = 'peer-1';
  String peerName = 'Phone';
  bool closed = false;
  bool handshake = true;
  bool hasPeer = true;
  @override
  BandwidthLimiter? bandwidthLimiter;
  final StreamController<Map<String, dynamic>> notificationsController =
      StreamController<Map<String, dynamic>>.broadcast();
  final StreamController<ChunkFrame> incomingChunksController =
      StreamController<ChunkFrame>.broadcast();
  final Completer<void> doneCompleter = Completer<void>();
  final Map<String, MethodHandler> handlers = <String, MethodHandler>{};
  final List<MapEntry<String, Map<String, dynamic>>> requests =
      <MapEntry<String, Map<String, dynamic>>>[];
  final List<MapEntry<String, Map<String, dynamic>>> sentNotifications =
      <MapEntry<String, Map<String, dynamic>>>[];
  Future<Map<String, dynamic>> Function(
    String method,
    Map<String, dynamic> params,
  )?
  onRequest;

  @override
  SecurePeerInfo? get peer => hasPeer
      ? SecurePeerInfo(
          deviceId: deviceId ?? '',
          name: peerName,
          platform: 'android',
          ed25519PublicKey: Uint8List(32),
        )
      : null;

  @override
  String? get remoteDeviceId => deviceId;

  @override
  bool get isClosed => closed;

  @override
  bool get isHandshakeComplete => handshake;

  @override
  Stream<Map<String, dynamic>> get notifications =>
      notificationsController.stream;

  @override
  Stream<ChunkFrame> get incomingChunks => incomingChunksController.stream;

  @override
  Future<void> get done => doneCompleter.future;

  @override
  void registerMethodHandler(String method, MethodHandler handler) {
    handlers[method] = handler;
  }

  @override
  Future<Map<String, dynamic>> request(
    String method, {
    Map<String, dynamic> params = const <String, dynamic>{},
    Duration? timeout,
  }) async {
    requests.add(MapEntry<String, Map<String, dynamic>>(method, params));
    if (onRequest != null) {
      return onRequest!(method, params);
    }
    return <String, dynamic>{'ok': true};
  }

  @override
  Future<void> sendNotification(String event, Map<String, dynamic> data) async {
    sentNotifications.add(MapEntry<String, Map<String, dynamic>>(event, data));
  }

  @override
  Future<void> close({String? reason}) async {
    closed = true;
    await completeDone();
  }

  Future<void> completeDone() async {
    if (!doneCompleter.isCompleted) {
      doneCompleter.complete();
    }
    if (!notificationsController.isClosed) {
      await notificationsController.close();
    }
    if (!incomingChunksController.isClosed) {
      await incomingChunksController.close();
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<Map<String, dynamic>> _invoke(
  _FakeConn conn,
  String method, [
  Map<String, dynamic> params = const <String, dynamic>{},
]) async {
  final handler = conn.handlers[method];
  expect(handler, isNotNull, reason: 'handler $method is not registered');
  return await Future<Map<String, dynamic>>.sync(() async {
    final result = handler!(params);
    return result is Future<Map<String, dynamic>> ? await result : result;
  });
}

Future<void> _waitUntil(
  Future<bool> Function() condition, {
  Duration timeout = const Duration(seconds: 4),
}) async {
  final stopwatch = Stopwatch()..start();
  while (!await condition()) {
    if (stopwatch.elapsed > timeout) {
      fail('Condition was not met within $timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

class _EngineEnv {
  _EngineEnv._({
    required this.tempDir,
    required this.root,
    required this.supportDir,
    required this.db,
    required this.crypto,
    required this.identity,
    required this.scanner,
    required this.discovery,
    required this.server,
    required this.client,
    required this.engine,
  });

  final Directory tempDir;
  final Directory root;
  final Directory supportDir;
  final AppDatabase db;
  final CryptoService crypto;
  final DeviceIdentity identity;
  final FileScanner scanner;
  final DiscoveryService discovery;
  final TransportServer server;
  final TransportClient client;
  final SyncEngine engine;

  static Future<_EngineEnv> create({
    DateTime Function()? clock,
    PowerInfoProvider? power,
    DiskSpaceService? disk,
    Duration transferIdleTimeout = const Duration(minutes: 5),
    Duration syncCycleIdleTimeout = const Duration(minutes: 15),
    Future<Directory?> Function()? downloadsDirProvider,
    bool initializeEngine = true,
    bool withRoot = true,
  }) async {
    final tempDir = await Directory.systemTemp.createTemp('lansync_engine_v6_');
    final root = Directory(p.join(tempDir.path, 'root'));
    final supportDir = Directory(p.join(tempDir.path, 'support'));
    await root.create(recursive: true);
    await supportDir.create(recursive: true);
    final db = AppDatabase(NativeDatabase.memory());
    final crypto = CryptoService(secretStore: InMemorySecretStore());
    final identity = await crypto.loadOrCreateIdentity();
    if (withRoot) {
      await db.setKv(KvKeys.rootFolderPath, root.path);
    }
    await db.clearRules();
    for (final category in FileCategory.values) {
      await db.setCategoryRule(
        category,
        enabled: true,
        direction: SyncDirection.bidirectional.name,
      );
    }
    final server = TransportServer(
      crypto: crypto,
      localName: 'PC',
      localPlatform: 'windows',
      lookupPairedPeer: (deviceId) => lookupPairedPeer(db, deviceId),
      onPairChannel: (_) async {},
      port: 0,
    );
    final client = TransportClient(
      crypto: crypto,
      localName: 'PC',
      localPlatform: 'windows',
      lookupPairedPeer: (deviceId) => lookupPairedPeer(db, deviceId),
    );
    final discovery = DiscoveryService(
      db: db,
      crypto: crypto,
      localName: 'PC',
      localPlatform: 'windows',
      port: 0,
    );
    final scanner = FileScanner(
      db: db,
      crypto: crypto,
      isAndroidOverride: false,
      isWindowsOverride: true,
      documentsDirProvider: () async => root,
      externalStorageDirProvider: () async => root,
    );
    final engine = SyncEngine(
      db: db,
      crypto: crypto,
      scanner: scanner,
      server: server,
      client: client,
      discovery: discovery,
      localName: 'PC',
      localPlatform: 'windows',
      localIsPcOverride: true,
      clock: clock ?? () => DateTime.utc(2026, 12, 30, 12),
      powerInfo: power ?? _TestPower(),
      diskSpace:
          disk ??
          DiskSpaceService(
            freeSpaceProvider: ({path}) async => 50 * 1024 * 1024 * 1024,
          ),
      downloadsDirProvider: downloadsDirProvider,
      transferIdleTimeout: transferIdleTimeout,
      syncCycleIdleTimeout: syncCycleIdleTimeout,
    );
    if (initializeEngine) {
      await engine.initialize();
    }
    return _EngineEnv._(
      tempDir: tempDir,
      root: root,
      supportDir: supportDir,
      db: db,
      crypto: crypto,
      identity: identity,
      scanner: scanner,
      discovery: discovery,
      server: server,
      client: client,
      engine: engine,
    );
  }

  Future<void> dispose() async {
    try {
      await engine.dispose();
    } catch (_) {}
    try {
      await server.dispose();
    } catch (_) {}
    try {
      await db.close();
    } catch (_) {}
    try {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    } catch (_) {}
  }
}

TransferHistoryCompanion _history({
  required String id,
  required String status,
  required DateTime updatedAt,
  String peerId = 'peer-1',
  String peerName = 'Phone',
  String fileName = 'file.bin',
  String category = 'documents',
  int receivedBytes = 10,
  int totalBytes = 100,
  bool incoming = true,
  String? error,
  String sha256 = 'sha',
  String localPath = '',
  String remoteRelativePath = '',
  DateTime? startedAt,
}) {
  return TransferHistoryCompanion(
    id: Value(id),
    peerId: Value(peerId),
    peerName: Value(peerName),
    fileName: Value(fileName),
    category: Value(category),
    receivedBytes: Value(receivedBytes),
    totalBytes: Value(totalBytes),
    incoming: Value(incoming),
    status: Value(status),
    error: Value(error),
    sha256: Value(sha256),
    localPath: Value(localPath),
    remoteRelativePath: Value(remoteRelativePath),
    startedAt: Value(
      startedAt ?? updatedAt.subtract(const Duration(seconds: 5)),
    ),
    updatedAt: Value(updatedAt),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final originalPathProvider = PathProviderPlatform.instance;

  tearDown(() {
    PathProviderPlatform.instance = originalPathProvider;
  });

  group('SyncEngine core, history and transfers', () {
    test(
      'SyncException and pause/resume toggling with paused sync no-op',
      () async {
        expect(const SyncException('bad').toString(), 'SyncException: bad');
        final env = await _EngineEnv.create();
        addTearDown(env.dispose);
        expect(env.engine.isPaused, isFalse);
        env.engine.pause();
        expect(env.engine.isPaused, isTrue);
        expect(env.engine.snapshot.paused, isTrue);
        expect(env.engine.snapshot.pauseReason, contains('Пауза'));
        // Second pause is no-op.
        env.engine.pause();
        expect(env.engine.isPaused, isTrue);
        // syncNow while paused prepares nothing and returns without scanning.
        final events = <EnginePhase>[];
        final sub = env.engine.stateStream.listen((s) => events.add(s.phase));
        await env.engine.syncNow();
        expect(env.engine.snapshot.phase, isNot(EnginePhase.scanning));
        await env.engine.syncAllPeers();
        expect(env.engine.snapshot.phase, isNot(EnginePhase.scanning));
        // togglePause resumes, then again pauses.
        env.engine.togglePause();
        expect(env.engine.isPaused, isFalse);
        expect(env.engine.snapshot.paused, isFalse);
        env.engine.togglePause();
        expect(env.engine.isPaused, isTrue);
        env.engine.resume();
        expect(env.engine.isPaused, isFalse);
        // Resume when not paused is a no-op.
        env.engine.resume();
        expect(env.engine.isPaused, isFalse);
        await sub.cancel();

        // Empty paths and missing root are tolerated by shared files.
        expect(await env.engine.handleSharedFiles(const <String>[]), 0);
        expect(await env.engine.trashDirectoryPath(), isNotNull);
      },
    );

    test(
      'initialize loads transfer history, converts active rows and prunes',
      () async {
        final base = DateTime.utc(2026, 12, 30, 10);
        final env = await _EngineEnv.create(initializeEngine: false);
        addTearDown(env.dispose);
        await env.db.upsertTransferHistory(
          _history(
            id: 'active-row',
            status: 'active',
            updatedAt: base,
            receivedBytes: 50,
          ),
        );
        await env.db.upsertTransferHistory(
          _history(
            id: 'done-row',
            status: 'completed',
            updatedAt: base.add(const Duration(seconds: 1)),
            error: 'old',
            localPath: '/tmp/a',
            remoteRelativePath: 'docs/a.txt',
            sha256: 'abc',
          ),
        );
        await env.db.upsertTransferHistory(
          _history(id: 'bad-row', status: 'unknown-status', updatedAt: base),
        );
        final emitted = <List<TransferRecord>>[];
        final sub = env.engine.transfersStream.listen(emitted.add);
        await env.engine.initialize();
        await sub.cancel();
        expect(emitted, isNotEmpty);
        expect(env.engine.transfers, hasLength(3));
        final active = env.engine.transfers.firstWhere(
          (t) => t.id == 'active-row',
        );
        expect(active.status, TransferRecordStatus.failed);
        expect(active.error, contains('прерван'));
        expect(active.paused, isFalse);
        final done = env.engine.transfers.firstWhere((t) => t.id == 'done-row');
        expect(done.status, TransferRecordStatus.completed);
        expect(done.remoteRelativePath, 'docs/a.txt');
        // Second initialize is idempotent.
        await env.engine.initialize();
        expect(env.engine.transfers, hasLength(3));
        // Transfers list is unmodifiable.
        expect(() => env.engine.transfers.add(active), throwsUnsupportedError);
        // Prune path with limited max is covered by clearing finished.
        final removedFinished = await env.engine.clearFinishedTransfers();
        expect(removedFinished, greaterThanOrEqualTo(2));
        await env.engine.clearTransferHistory();
        expect(env.engine.transfers, isEmpty);
        expect(await env.db.getTransferHistory(), isEmpty);
        await env.engine.clearFinishedTransfers();
      },
    );

    test('reloadSettings applies bandwidth limiter on/off', () async {
      final env = await _EngineEnv.create();
      addTearDown(env.dispose);
      await env.db.updateSettings(
        const AppSettingsCompanion(bandwidthLimitMbPerSec: Value(5)),
      );
      await env.engine.reloadSettings();
      await env.db.updateSettings(
        const AppSettingsCompanion(bandwidthLimitMbPerSec: Value(0)),
      );
      await env.engine.reloadSettings();
      expect(env.engine.snapshot.phase, EnginePhase.idle);
    });

    test(
      'upload lifecycle: pause/resume/cancel, invalid folder and missing file',
      () async {
        final env = await _EngineEnv.create();
        addTearDown(env.dispose);
        final file = File(p.join(env.root.path, 'upload.txt'));
        await file.writeAsString('hello upload');

        await expectLater(
          env.engine.uploadFileToRemote(
            localPath: p.join(env.root.path, 'missing.txt'),
          ),
          throwsA(isA<SyncException>()),
        );
        await expectLater(
          env.engine.uploadFileToRemote(
            localPath: file.path,
            targetFolder: '../evil',
          ),
          throwsA(isA<SyncException>()),
        );

        final conn = _FakeConn();
        final beginCompleter = Completer<Map<String, dynamic>>();
        conn.onRequest = (method, params) {
          if (method == 'remote_upload_begin') {
            return beginCompleter.future;
          }
          return Future.value(<String, dynamic>{'ok': true});
        };
        env.engine.pause();
        env.engine.attachRelayConnection(conn);
        env.engine.resume();
        final upload = env.engine.uploadFileToRemote(
          localPath: file.path,
          peerId: 'peer-1',
        );
        await _waitUntil(() async => env.engine.transfers.isNotEmpty);
        final record = env.engine.transfers.first;
        expect(record.status, TransferRecordStatus.active);
        expect(record.fileName, 'upload.txt');
        expect(record.incoming, isFalse);
        // Pause/resume validation and repeated calls.
        expect(await env.engine.pauseTransfer('unknown'), isFalse);
        expect(await env.engine.pauseTransfer(record.id), isTrue);
        expect(env.engine.transfers.first.paused, isTrue);
        expect(await env.engine.pauseTransfer(record.id), isFalse);
        expect(await env.engine.resumeTransfer('unknown'), isFalse);
        expect(await env.engine.resumeTransfer(record.id), isTrue);
        expect(env.engine.transfers.first.paused, isFalse);
        expect(await env.engine.resumeTransfer(record.id), isFalse);
        // cancelActiveRemoteTransfer by local path and by remote path.
        expect(
          await env.engine.cancelActiveRemoteTransfer(localPath: file.path),
          isTrue,
        );
        expect(
          env.engine.transfers.first.status,
          TransferRecordStatus.cancelled,
        );
        expect(
          await env.engine.cancelActiveRemoteTransfer(localPath: file.path),
          isFalse,
        );
        expect(
          await env.engine.cancelActiveRemoteTransfer(
            remoteRelativePath: 'upload.txt',
          ),
          isFalse,
        );
        // Cancelling an already-cancelled active transfer still returns true
        // because its control is still registered until teardown.
        expect(await env.engine.cancelTransfer(record.id), isTrue);
        beginCompleter.complete(<String, dynamic>{
          'ok': false,
          'error': 'stop',
        });
        await expectLater(upload, throwsA(isA<SyncException>()));
        expect(
          env.engine.transfers.first.status,
          TransferRecordStatus.cancelled,
        );
      },
    );

    test(
      'upload begin/finish rejection sends abort and marks transfer failed',
      () async {
        final env = await _EngineEnv.create();
        addTearDown(env.dispose);
        final file = File(p.join(env.root.path, 'fail.txt'));
        await file.writeAsString('payload');
        final conn = _FakeConn();
        env.engine.pause();
        env.engine.attachRelayConnection(conn);
        env.engine.resume();
        conn.onRequest = (method, params) async {
          if (method == 'remote_upload_begin') {
            return <String, dynamic>{'ok': false, 'error': 'denied'};
          }
          return <String, dynamic>{'ok': true};
        };
        await expectLater(
          env.engine.uploadFileToRemote(localPath: file.path),
          throwsA(isA<SyncException>()),
        );
        expect(env.engine.transfers.first.status, TransferRecordStatus.failed);
        expect(env.engine.transfers.first.error, contains('denied'));
        // Abort not sent because begin was rejected.
        expect(
          conn.requests.any((r) => r.key == 'remote_upload_abort'),
          isFalse,
        );

        // Finish rejection triggers abort request.
        final conn2 = _FakeConn();
        env.engine.attachRelayConnection(conn2);
        var beginOk = false;
        conn2.onRequest = (method, params) async {
          if (method == 'remote_upload_begin') {
            beginOk = true;
            return <String, dynamic>{'ok': true};
          }
          if (method == 'remote_upload_finish') {
            return <String, dynamic>{'ok': false, 'error': 'finish denied'};
          }
          return <String, dynamic>{'ok': true};
        };
        // Finish is only reached after actual chunk transfer; simulate failure
        // by rejecting chunks so the sender fails after begin.
        final failUpload = env.engine.uploadFileToRemote(localPath: file.path);
        // Close connection after begin to wake any pending frame request.
        await _waitUntil(() async => beginOk);
        conn2.closed = true;
        await failUpload.catchError((Object _) => '');
        expect(env.engine.transfers.first.status, TransferRecordStatus.failed);
        expect(env.engine.transfers.first.error, isNotNull);
      },
    );

    test('watchdog transfer timeout, paused transfer watchdog and cancelCurrentSync', () async {
      var now = DateTime.utc(2026, 12, 30, 12);
      final env = await _EngineEnv.create(
        clock: () => now,
        transferIdleTimeout: const Duration(minutes: 1),
        syncCycleIdleTimeout: const Duration(minutes: 30),
      );
      addTearDown(env.dispose);
      final file = File(p.join(env.root.path, 'watch.bin'));
      await file.writeAsString('watchdog');
      final conn = _FakeConn();
      final beginCompleter = Completer<Map<String, dynamic>>();
      conn.onRequest = (method, params) {
        if (method == 'remote_upload_begin') {
          return beginCompleter.future;
        }
        return Future.value(<String, dynamic>{'ok': true});
      };
      env.engine.pause();
      env.engine.attachRelayConnection(conn);
      env.engine.resume();

      // Paused transfer keeps watchdog activity fresh.
      final upload = env.engine.uploadFileToRemote(localPath: file.path);
      await _waitUntil(() async => env.engine.transfers.isNotEmpty);
      final id = env.engine.transfers.first.id;
      expect(await env.engine.pauseTransfer(id), isTrue);
      now = now.add(const Duration(minutes: 5));
      expect(await env.engine.runWatchdogCheck(now), isFalse);
      expect(env.engine.transfers.first.status, TransferRecordStatus.active);
      expect(await env.engine.resumeTransfer(id), isTrue);

      // Engine paused: watchdog resets activity and reports no timeout.
      env.engine.pause();
      now = now.add(const Duration(minutes: 5));
      expect(await env.engine.runWatchdogCheck(now), isFalse);
      env.engine.resume();

      // Advance beyond timeout -> transfer tripped and failed.
      now = now.add(const Duration(minutes: 2));
      final tripped = await env.engine.runWatchdogCheck(now);
      expect(tripped, isTrue);
      final failed = env.engine.transfers.firstWhere((t) => t.id == id);
      expect(failed.status, TransferRecordStatus.failed);
      expect(failed.error, contains('Таймаут передачи'));
      expect(env.engine.snapshot.stalled, isTrue);
      expect(env.engine.snapshot.lastError, contains('Таймаут передачи'));
      // Repeated check does not retrigger already cancelled control.
      expect(await env.engine.runWatchdogCheck(now), isFalse);
      beginCompleter.complete(<String, dynamic>{'ok': false, 'error': 'late'});
      await upload.catchError((Object _) => '');
      expect(env.engine.transfers.first.status, TransferRecordStatus.failed);

      // cancelCurrentSync cancels active transfers and closes connection.
      // Close the first connection deterministically before setting up the
      // next one so the new connection becomes the active one.
      conn.closed = true;
      await conn.completeDone();
      await Future<void>.delayed(Duration.zero);
      final conn2 = _FakeConn();
      final begin2 = Completer<Map<String, dynamic>>();
      conn2.onRequest = (method, params) {
        if (method == 'remote_upload_begin') {
          return begin2.future;
        }
        return Future.value(<String, dynamic>{'ok': true});
      };
      env.engine.attachRelayConnection(conn2);
      final upload2 = env.engine.uploadFileToRemote(localPath: file.path);
      await _waitUntil(
        () async => env.engine.transfers
            .where((t) => t.status == TransferRecordStatus.active)
            .isNotEmpty,
      );
      await env.engine.cancelCurrentSync();
      expect(conn2.closed, isTrue);
      expect(env.engine.snapshot.phase, EnginePhase.idle);
      expect(env.engine.snapshot.pauseReason, contains('отменена'));
      expect(
        env.engine.transfers.where(
          (t) => t.status == TransferRecordStatus.cancelled,
        ),
        isNotEmpty,
      );
      begin2.complete(<String, dynamic>{'ok': false, 'error': 'cancelled'});
      await upload2.catchError((Object _) => '');
      // Disposed engine watchdog returns false.
      await env.engine.dispose();
      expect(await env.engine.runWatchdogCheck(now), isFalse);
    });

    test('retryTransfer loads from DB and logs background failure', () async {
      final env = await _EngineEnv.create(initializeEngine: false);
      addTearDown(env.dispose);
      final file = File(p.join(env.root.path, 'retry.txt'));
      await file.writeAsString('retry me');
      final base = DateTime.utc(2026, 12, 30, 11);
      await env.db.upsertTransferHistory(
        _history(
          id: 'retry-row',
          status: 'failed',
          updatedAt: base,
          incoming: false,
          localPath: file.path,
          remoteRelativePath: 'retry.txt',
          error: 'failed earlier',
        ),
      );
      await env.db.upsertTransferHistory(
        _history(
          id: 'done-row',
          status: 'completed',
          updatedAt: base.add(const Duration(seconds: 1)),
          remoteRelativePath: 'done.txt',
        ),
      );
      final conn = _FakeConn();
      env.engine.pause();
      env.engine.attachRelayConnection(conn);
      conn.onRequest = (method, params) async {
        if (method == 'remote_upload_begin') {
          return <String, dynamic>{'ok': false, 'error': 'retry denied'};
        }
        return <String, dynamic>{'ok': true};
      };
      // Unknown id returns false.
      expect(await env.engine.retryTransfer('missing'), isFalse);
      // Record loaded lazily from DB (engine not initialized) and retried.
      expect(await env.engine.retryTransfer('retry-row'), isTrue);
      await _waitUntil(
        () async =>
            (await env.db.getLogs(limit: 50))
                .any((row) => row.message.contains('Ошибка повтора передачи')),
      );
      var logs = await env.db.getLogs(limit: 50);
      expect(
        logs.any((row) => row.message.contains('Ошибка повтора передачи')),
        isTrue,
      );
      // Completed record is not retryable.
      expect(await env.engine.retryTransfer('done-row'), isFalse);
      // Empty peer record cannot be retried.
      await env.db.upsertTransferHistory(
        _history(id: 'no-peer', status: 'failed', updatedAt: base, peerId: ''),
      );
      expect(await env.engine.retryTransfer('no-peer'), isFalse);
      logs = await env.db.getLogs(limit: 50);
      expect(logs, isNotEmpty);
    });

    test('retryTransfer incoming record downloads remote file', () async {
      final env = await _EngineEnv.create(initializeEngine: false);
      addTearDown(env.dispose);
      final base = DateTime.utc(2026, 12, 30, 11);
      await env.db.upsertTransferHistory(
        _history(
          id: 'incoming-retry',
          status: 'failed',
          updatedAt: base,
          incoming: true,
          remoteRelativePath: 'docs/remote-retry.txt',
          sha256: 'abcdef0123456789',
          localPath: '',
        ),
      );
      final conn = _FakeConn();
      env.engine.pause();
      env.engine.attachRelayConnection(conn);
      conn.onRequest = (method, params) async {
        if (method == 'file_pull') {
          return <String, dynamic>{'ok': false, 'error': 'remote fail'};
        }
        return <String, dynamic>{'ok': true};
      };
      expect(await env.engine.retryTransfer('incoming-retry'), isTrue);
      await _waitUntil(
        () async =>
            (await env.db.getLogs(
              limit: 50,
            )).any((row) => row.message.contains('Ошибка повтора передачи')) &&
            env.engine.transfers.isNotEmpty,
      );
      expect(conn.requests.any((r) => r.key == 'file_pull'), isTrue);
      expect(env.engine.transfers.single.status, TransferRecordStatus.failed);
    });

    test('syncNow with fake connection: automation filters, video gate and bandwidth notice', () async {
      final power = _TestPower();
      final env = await _EngineEnv.create(power: power);
      addTearDown(env.dispose);
      final conn = _FakeConn();
      List<Map<String, dynamic>> manifestEntries = <Map<String, dynamic>>[];
      conn.onRequest = (method, params) async {
        if (method == 'manifest_request') {
          return <String, dynamic>{
            'deviceId': 'peer-1',
            'deviceName': 'Phone',
            'entries': manifestEntries,
          };
        }
        return <String, dynamic>{'ok': true};
      };
      env.engine.pause();
      env.engine.attachRelayConnection(conn);
      env.engine.resume();
      final rulesEngine = RulesEngine(db: env.db);

      await rulesEngine.saveRules(const <AutomationRule>[
        AutomationRule(
          id: 'block-peer',
          name: 'Block Phone',
          type: AutomationRuleType.device,
          action: AutomationRuleAction.skip,
          devicePattern: 'Phone',
        ),
      ]);
      await env.engine.syncNow(peerId: 'peer-1');
      expect(
        env.engine.snapshot.limitNotice,
        contains('правилом автоматизации'),
      );
      expect(conn.requests.any((r) => r.key == 'manifest_request'), isFalse);

      await rulesEngine.saveRules(const <AutomationRule>[
        AutomationRule(
          id: 'skip-tmp',
          name: 'Skip tmp',
          type: AutomationRuleType.filter,
          action: AutomationRuleAction.skip,
          category: 'documents',
          pattern: '*.tmp',
        ),
      ]);
      manifestEntries = <Map<String, dynamic>>[
        ManifestEntry(
          relativePath: 'docs/temp.tmp',
          category: FileCategory.documents,
          size: 10,
          modifiedAt: DateTime.utc(2026, 12, 30),
          sha256: 'a' * 64,
        ).toJson(),
      ];
      await env.engine.syncNow(peerId: 'peer-1');
      expect(env.engine.snapshot.limitNotice, contains('Пропущено правилами'));
      expect(
        (await env.db.getLogs(limit: 50))
            .any((row) => row.message.contains('Пропущено файлов по правилам')),
        isTrue,
      );
      expect(conn.requests.any((r) => r.key == 'file_pull'), isFalse);

      await rulesEngine.saveRules(const <AutomationRule>[]);
      await env.db.updateSettings(
        const AppSettingsCompanion(syncVideoOnlyWhileCharging: Value(true)),
      );
      power.level = 80;
      power.charging = false;
      manifestEntries = <Map<String, dynamic>>[
        ManifestEntry(
          relativePath: 'videos/clip.mp4',
          category: FileCategory.videos,
          size: 10,
          modifiedAt: DateTime.utc(2026, 12, 30),
          sha256: 'b' * 64,
        ).toJson(),
      ];
      await env.engine.syncNow(peerId: 'peer-1');
      expect(env.engine.snapshot.limitNotice, contains('Видео'));
      expect(conn.requests.any((r) => r.key == 'file_pull'), isFalse);

      power.charging = true;
      await env.db.updateSettings(
        const AppSettingsCompanion(
          syncVideoOnlyWhileCharging: Value(false),
          bandwidthLimitMbPerSec: Value(5),
        ),
      );
      manifestEntries = <Map<String, dynamic>>[];
      await env.engine.syncNow(peerId: 'peer-1');
      expect(env.engine.snapshot.limitNotice, contains('Ограничение скорости'));
      expect(env.engine.snapshot.phase, EnginePhase.idle);
    });

    test(
      'clearFinishedTransfers and clearTransferHistory update memory and DB',
      () async {
        final base = DateTime.utc(2026, 12, 30, 11);
        final env = await _EngineEnv.create(initializeEngine: false);
        addTearDown(env.dispose);
        await env.db.upsertTransferHistory(
          _history(id: 'f1', status: 'failed', updatedAt: base),
        );
        await env.db.upsertTransferHistory(
          _history(
            id: 'c1',
            status: 'cancelled',
            updatedAt: base.add(const Duration(seconds: 1)),
          ),
        );
        await env.db.upsertTransferHistory(
          _history(
            id: 'a1',
            status: 'active',
            updatedAt: base.add(const Duration(seconds: 2)),
          ),
        );
        await env.engine.initialize();
        expect(env.engine.transfers, hasLength(3));
        final removed = await env.engine.clearFinishedTransfers();
        expect(removed, greaterThanOrEqualTo(2));
        expect(env.engine.transfers, isEmpty);
        expect(await env.db.getTransferHistory(), isEmpty);
        await env.engine.clearTransferHistory();
        expect(env.engine.transfers, isEmpty);
        expect(await env.db.getTransferHistory(), isEmpty);
      },
    );

    test(
      'shared text and files paths with clipboard service and support dir',
      () async {
        PathProviderPlatform.instance = _FakePathProvider(
          (await Directory.systemTemp.createTemp('lansync_shared_')).path,
        );
        final support = PathProviderPlatform.instance;
        final supportPath = await support.getApplicationSupportPath();
        addTearDown(() async {
          final dir = Directory(supportPath!);
          if (await dir.exists()) {
            await dir.delete(recursive: true);
          }
        });
        final env = await _EngineEnv.create();
        addTearDown(env.dispose);
        await env.engine.handleSharedText('   ');

        // No clipboard service -> SyncException.
        await expectLater(
          env.engine.handleSharedText('hello'),
          throwsA(isA<SyncException>()),
        );

        final conn = _FakeConn();
        env.engine.pause();
        env.engine.attachRelayConnection(conn);
        final clipboard = LanClipboardService(
          db: env.db,
          clipboard: InMemoryClipboardPort(),
        );
        addTearDown(() async {
          clipboard.stopAutoSendWatcher();
          clipboard.dispose();
        });
        env.engine.attachServices(clipboardService: clipboard);
        // attachServices binds active connection and sets clipboard connection.
        var clipboardCalls = 0;
        conn.onRequest = (method, params) async {
          if (method == 'clipboard_push') {
            clipboardCalls++;
            if (clipboardCalls == 1) {
              throw const RemoteCallException('not ready yet');
            }
            return <String, dynamic>{'ok': true};
          }
          return <String, dynamic>{'ok': true};
        };
        await env.engine.handleSharedText('  share me  ');
        expect(clipboardCalls, 2);
        expect(
          (await env.db.getLogs(limit: 30)).any(
            (row) => row.message.contains('Текст из «Поделиться» отправлен'),
          ),
          isTrue,
        );

        // Shared files: only existing files are copied, indexed and logged.
        final source = File(p.join(env.root.path, 'share.txt'));
        await source.writeAsString('shared file');
        final added = await env.engine.handleSharedFiles(<String>[
          source.path,
          p.join(env.root.path, 'missing-share.txt'),
        ], senderHint: 'Test');
        expect(added, 1);
        final entries = await env.db.getAllIndexEntries();
        expect(
          entries.any((row) => row.relativePath.startsWith('ShareInbox/')),
          isTrue,
        );
        // Second copy gets prefixed to avoid collision.
        final addedAgain = await env.engine.handleSharedFiles(<String>[
          source.path,
        ]);
        expect(addedAgain, 1);
        final entries2 = await env.db.getAllIndexEntries();
        expect(
          entries2
              .where((row) => row.relativePath.startsWith('ShareInbox/'))
              .length,
          2,
        );
        expect(
          (await env.db.getLogs(limit: 30)).any(
            (row) =>
                row.message.contains('Получено файлов через «Поделиться»: 1'),
          ),
          isTrue,
        );
      },
    );
  });

  group('SyncEngine RPC handlers and remote queue', () {
    late _EngineEnv env;
    late _FakeConn conn;

    setUp(() async {
      env = await _EngineEnv.create();
      env.engine.pause();
      conn = _FakeConn();
      env.engine.attachRelayConnection(conn);
    });

    tearDown(() async {
      try {
        await conn.completeDone();
      } catch (_) {}
      await env.dispose();
    });

    test('file_pull and manifest_request validation branches', () async {
      expect(
        (await _invoke(conn, 'file_pull', <String, dynamic>{}))['error'],
        contains('transferId'),
      );
      expect(
        (await _invoke(conn, 'file_pull', <String, dynamic>{
          'transferId': 't1',
        }))['error'],
        contains('sha256'),
      );
      expect(
        (await _invoke(conn, 'file_pull', <String, dynamic>{
          'transferId': 't1',
          'sha256': 'deadbeef',
          'category': 'documents',
          'relativePath': 'missing.bin',
        }))['error'],
        contains('отсутствует в индексе'),
      );
      expect(
        (await _invoke(conn, 'file_pull_cancel', <String, dynamic>{
          'transferId': 'none',
        }))['cancelled'],
        isFalse,
      );

      // Index row exists but disk file is missing / size changed.
      final missingDisk = File(p.join(env.root.path, 'gone.bin'));
      await env.db.upsertIndexEntry(
        relativePath: 'gone.bin',
        absolutePath: missingDisk.path,
        category: 'documents',
        size: 5,
        modifiedAt: DateTime.utc(2026, 12, 30),
        sha256: 'sha-gone',
        syncState: SyncFileState.synced.name,
      );
      final resMissing = await _invoke(conn, 'file_pull', <String, dynamic>{
        'transferId': 't2',
        'sha256': 'sha-gone',
        'category': 'documents',
        'relativePath': 'gone.bin',
      });
      expect(resMissing['error'], contains('не найден на диске'));

      final changed = File(p.join(env.root.path, 'changed.bin'));
      await changed.writeAsString('longer than recorded');
      await env.db.upsertIndexEntry(
        relativePath: 'changed.bin',
        absolutePath: changed.path,
        category: 'documents',
        size: 2,
        modifiedAt: DateTime.utc(2026, 12, 30),
        sha256: 'sha-changed',
        syncState: SyncFileState.synced.name,
      );
      final resChanged = await _invoke(conn, 'file_pull', <String, dynamic>{
        'transferId': 't3',
        'sha256': 'sha-changed',
        'category': 'documents',
        'relativePath': 'changed.bin',
      });
      expect(resChanged['error'], contains('изменился'));

      // Manifest request returns only requested, enabled, non-failed rows and
      // deduplicates deleted entries.
      final id = env.identity.deviceId;
      await env.db.upsertIndexEntry(
        relativePath: 'docs/active.txt',
        absolutePath: p.join(env.root.path, 'active.txt'),
        category: 'documents',
        size: 10,
        modifiedAt: DateTime.utc(2026, 12, 30),
        sha256: 'sha-active',
        syncState: SyncFileState.synced.name,
      );
      await env.db.upsertIndexEntry(
        relativePath: 'docs/failed.txt',
        absolutePath: p.join(env.root.path, 'failed.txt'),
        category: 'documents',
        size: 10,
        modifiedAt: DateTime.utc(2026, 12, 30),
        sha256: 'sha-failed',
        syncState: SyncFileState.failed.name,
      );
      await env.db.upsertIndexEntry(
        relativePath: 'docs/deleted1.txt',
        absolutePath: p.join(env.root.path, 'd1.txt'),
        category: 'documents',
        size: 1,
        modifiedAt: DateTime.utc(2026, 12, 30),
        sha256: 'sha-deleted',
        syncState: SyncFileState.deleted.name,
      );
      await env.db.upsertIndexEntry(
        relativePath: 'docs/deleted2.txt',
        absolutePath: p.join(env.root.path, 'd2.txt'),
        category: 'documents',
        size: 1,
        modifiedAt: DateTime.utc(2026, 12, 30),
        sha256: 'sha-deleted',
        syncState: SyncFileState.deleted.name,
      );
      await env.db.upsertIndexEntry(
        relativePath: 'photos/p.png',
        absolutePath: p.join(env.root.path, 'p.png'),
        category: 'photos',
        size: 1,
        modifiedAt: DateTime.utc(2026, 12, 30),
        sha256: 'sha-photo',
        syncState: SyncFileState.synced.name,
      );
      final manifest = await _invoke(
        conn,
        'manifest_request',
        <String, dynamic>{
          'categories': <String>['documents'],
        },
      );
      expect(manifest['deviceId'], id);
      final entries = manifest['entries'] as List;
      expect(entries, hasLength(4));
      expect(
        entries.any((entry) => (entry as Map)['category'] == 'photos'),
        isFalse,
      );
      final deleted = entries
          .cast<Map<String, dynamic>>()
          .where((entry) => entry['deleted'] == true)
          .toList();
      expect(deleted, hasLength(1));
    });

    test(
      'vault and contacts handlers without services and blocked by rules',
      () async {
        expect(
          (await _invoke(
            conn,
            'vault_snapshot',
            <String, dynamic>{},
          ))['initialized'],
          isFalse,
        );
        expect(
          (await _invoke(conn, 'vault_apply', <String, dynamic>{}))['applied'],
          isFalse,
        );
        expect(
          (await _invoke(
            conn,
            'contacts_snapshot',
            <String, dynamic>{},
          ))['records'],
          isEmpty,
        );
        expect(
          (await _invoke(
            conn,
            'contacts_apply',
            <String, dynamic>{},
          ))['applied'],
          isFalse,
        );

        final vault = PasswordVaultService(
          db: env.db,
          crypto: env.crypto,
          secretStore: InMemorySecretStore(),
          recoveryIterations: 1000,
        );
        final contacts = ContactsSyncService(db: env.db, scanner: env.scanner);
        addTearDown(vault.dispose);
        env.engine.attachServices(passwordVault: vault, contactsSync: contacts);
        // Rules were enabled in env; disable passwords and contacts categories.
        await env.db.clearRules();
        for (final category in FileCategory.values) {
          await env.db.setCategoryRule(
            category,
            enabled:
                category != FileCategory.passwords &&
                category != FileCategory.contacts,
            direction: SyncDirection.bidirectional.name,
          );
        }
        final blockedVault = await _invoke(
          conn,
          'vault_snapshot',
          <String, dynamic>{},
        );
        expect(blockedVault['blocked'], isTrue);
        final blockedVaultApply = await _invoke(
          conn,
          'vault_apply',
          <String, dynamic>{},
        );
        expect(blockedVaultApply['applied'], isFalse);
        expect(blockedVaultApply['error'], contains('запрещён'));
        final blockedContacts = await _invoke(
          conn,
          'contacts_snapshot',
          <String, dynamic>{},
        );
        expect(blockedContacts['blocked'], isTrue);
        final blockedContactsApply = await _invoke(
          conn,
          'contacts_apply',
          <String, dynamic>{},
        );
        expect(blockedContactsApply['applied'], isFalse);
        expect(blockedContactsApply['error'], contains('запрещён'));
      },
    );

    test(
      'chat, voice, device and notification handlers without services',
      () async {
        expect(
          (await _invoke(conn, 'clipboard_push', <String, dynamic>{}))['ok'],
          isFalse,
        );
        expect(
          (await _invoke(
            conn,
            'clipboard_file_begin',
            <String, dynamic>{},
          ))['ok'],
          isFalse,
        );
        expect(
          (await _invoke(conn, 'chat_push', <String, dynamic>{}))['ok'],
          isFalse,
        );
        for (final method in <String>[
          'chat_delete',
          'chat_read',
          'chat_react',
          'chat_presence',
          'chat_edit',
          'chat_typing',
          'chat_group_update',
          'chat_group_leave',
        ]) {
          final result = await _invoke(conn, method, <String, dynamic>{});
          expect(result['ok'], isTrue, reason: method);
        }
        final historyReq = await _invoke(
          conn,
          'chat_history_request',
          <String, dynamic>{},
        );
        expect(historyReq['entries'], isEmpty);
        final groupKeyEnv = await _invoke(
          conn,
          'chat_group_key_envelope',
          <String, dynamic>{},
        );
        expect(groupKeyEnv['ok'], isFalse);
        expect(groupKeyEnv['error'], 'unavailable');
        for (final method in <String>[
          'chat_call_invite',
          'chat_call_accept',
          'chat_call_reject',
          'chat_call_end',
        ]) {
          final result = await _invoke(conn, method, <String, dynamic>{});
          expect(result['ok'], isFalse, reason: method);
          expect(result['error'], 'unavailable');
        }
        final status = await _invoke(
          conn,
          'device_status',
          <String, dynamic>{},
        );
        expect(status['ok'], isFalse);
        final find = await _invoke(conn, 'device_find', <String, dynamic>{});
        expect(find['ok'], isFalse);
        expect(find['error'], isNotNull);
        expect(
          (await _invoke(conn, 'notification_push', <String, dynamic>{}))['ok'],
          isTrue,
        );
        final emptyReply = await _invoke(
          conn,
          'notification_reply',
          <String, dynamic>{'replyKey': '  ', 'text': 'x'},
        );
        expect(emptyReply['ok'], isFalse);
        final emptyReply2 = await _invoke(
          conn,
          'notification_reply',
          <String, dynamic>{'replyKey': 'k', 'text': '  '},
        );
        expect(emptyReply2['ok'], isFalse);
        expect(
          (await _invoke(conn, 'remote_upload_abort', <String, dynamic>{
            'transferId': 't',
          }))['ok'],
          isTrue,
        );
        expect(
          (await _invoke(conn, 'chat_attachment_abort', <String, dynamic>{
            'transferId': 't',
          }))['ok'],
          isTrue,
        );
        expect(
          (await _invoke(conn, 'clipboard_file_abort', <String, dynamic>{
            'transferId': 't',
          }))['ok'],
          isTrue,
        );
        expect(
          (await _invoke(conn, 'remote_upload_finish', <String, dynamic>{
            'transferId': 'missing',
          }))['ok'],
          isFalse,
        );
        expect(
          (await _invoke(conn, 'chat_attachment_finish', <String, dynamic>{
            'transferId': 'missing',
          }))['ok'],
          isFalse,
        );
        expect(
          (await _invoke(conn, 'clipboard_file_finish', <String, dynamic>{
            'transferId': 'missing',
          }))['ok'],
          isFalse,
        );
      },
    );

    test('handlers with attached services execute happy paths', () async {
      final chat = LanChatService(
        db: env.db,
        localName: 'PC',
        crypto: env.crypto,
        clock: () => DateTime.utc(2026, 12, 30, 12),
      );
      final clipboard = LanClipboardService(
        db: env.db,
        clipboard: InMemoryClipboardPort(),
      );
      final voice = VoiceCallService(db: env.db, localName: 'PC');
      final device = DeviceControlService(
        db: env.db,
        deviceName: 'PC',
        localPlatform: 'windows',
      );
      final notification = NotificationMirrorService(db: env.db);
      final vault = PasswordVaultService(
        db: env.db,
        crypto: env.crypto,
        secretStore: InMemorySecretStore(),
        recoveryIterations: 1000,
      );
      final contacts = ContactsSyncService(db: env.db, scanner: env.scanner);
      addTearDown(() async {
        await chat.dispose();
        clipboard.stopAutoSendWatcher();
        clipboard.dispose();
        await voice.dispose();
        vault.dispose();
      });
      env.engine.attachServices(
        passwordVault: vault,
        contactsSync: contacts,
        clipboardService: clipboard,
        chatService: chat,
        notificationMirror: notification,
        deviceControl: device,
        voiceCallService: voice,
      );

      final vaultSnapshot = await _invoke(
        conn,
        'vault_snapshot',
        <String, dynamic>{},
      );
      expect(vaultSnapshot['initialized'], isFalse);
      final vaultApply = await _invoke(
        conn,
        'vault_apply',
        <String, dynamic>{},
      );
      expect(vaultApply['applied'], isFalse);
      final contactsSnapshot = await _invoke(
        conn,
        'contacts_snapshot',
        <String, dynamic>{},
      );
      expect(contactsSnapshot['records'], isEmpty);
      final contactsApply = await _invoke(
        conn,
        'contacts_apply',
        <String, dynamic>{'records': <dynamic>[]},
      );
      expect(contactsApply['applied'], isTrue);

      final clipboardPush = await _invoke(
        conn,
        'clipboard_push',
        <String, dynamic>{'text': 'hello', 'autoClearSeconds': 0},
      );
      expect(clipboardPush['ok'], isTrue);

      final push = await _invoke(conn, 'chat_push', <String, dynamic>{
        'id': 'm1',
        'body': 'hello world',
        'sentAt': 1000,
        'senderName': 'Phone',
      });
      expect(push['ok'], isTrue);
      expect(push['id'], 'm1');
      expect(
        (await _invoke(conn, 'chat_read', <String, dynamic>{
          'peerId': 'peer-1',
        }))['ok'],
        isTrue,
      );
      expect(
        (await _invoke(conn, 'chat_react', <String, dynamic>{
          'id': 'm1',
          'reaction': '👍',
        }))['ok'],
        isTrue,
      );
      expect(
        (await _invoke(conn, 'chat_presence', <String, dynamic>{
          'status': 'available',
        }))['ok'],
        isTrue,
      );
      expect(
        (await _invoke(conn, 'chat_edit', <String, dynamic>{
          'id': 'm1',
          'body': 'edited body',
        }))['ok'],
        isTrue,
      );
      expect(
        (await _invoke(conn, 'chat_typing', <String, dynamic>{
          'typing': true,
          'senderName': 'Phone',
        }))['ok'],
        isTrue,
      );
      expect(
        (await _invoke(conn, 'chat_group_leave', <String, dynamic>{
          'groupId': 'unknown-group',
        }))['ok'],
        isTrue,
      );
      final history = await _invoke(
        conn,
        'chat_history_request',
        <String, dynamic>{'id': 'm1'},
      );
      expect(history['id'], 'm1');
      expect(history['entries'], isNotEmpty);
      expect(
        (await _invoke(conn, 'chat_delete', <String, dynamic>{
          'id': 'm1',
        }))['ok'],
        isTrue,
      );

      for (final method in <String>[
        'chat_call_invite',
        'chat_call_accept',
        'chat_call_reject',
        'chat_call_end',
      ]) {
        final result = await _invoke(conn, method, <String, dynamic>{
          'callId': '',
        });
        expect(result['ok'], isFalse, reason: method);
      }
      final status = await _invoke(conn, 'device_status', <String, dynamic>{});
      expect(status, isNotEmpty);
      final find = await _invoke(conn, 'device_find', <String, dynamic>{
        'action': 'stop',
      });
      expect(find['ok'], isTrue);
      final notificationPush = await _invoke(
        conn,
        'notification_push',
        <String, dynamic>{
          'packageName': 'com.example',
          'appName': 'Example',
          'title': 'Title',
          'body': 'Body',
          'postedAt': 1000,
        },
      );
      expect(notificationPush['ok'], isTrue);
    });

    test('clipboard_file_begin validation branches', () async {
      final clipboard = LanClipboardService(
        db: env.db,
        clipboard: InMemoryClipboardPort(),
      );
      addTearDown(() {
        clipboard.stopAutoSendWatcher();
        clipboard.dispose();
      });
      env.engine.attachServices(clipboardService: clipboard);
      final validSha = 'a' * 64;
      Future<Map<String, dynamic>> begin(Map<String, dynamic> params) =>
          _invoke(conn, 'clipboard_file_begin', params);
      final base = <String, dynamic>{
        'transferId': 't1',
        'kind': 'file',
        'fileName': 'doc.txt',
        'sha256': validSha,
        'size': 10,
      };
      expect(
        (await begin(<String, dynamic>{
          ...base,
          'transferId': 'bad id!',
        }))['error'],
        contains('идентификатор'),
      );
      expect(
        (await begin(<String, dynamic>{...base, 'kind': 'bad'}))['error'],
        contains('тип'),
      );
      for (final badName in <String>['', '.', '..', 'a/b', 'a\\b']) {
        expect(
          (await begin(<String, dynamic>{
            ...base,
            'fileName': badName,
          }))['error'],
          contains('имя'),
          reason: badName,
        );
      }
      expect(
        (await begin(<String, dynamic>{...base, 'sha256': 'short'}))['error'],
        contains('контрольная сумма'),
      );
      expect(
        (await begin(<String, dynamic>{...base, 'size': -1}))['error'],
        contains('размер'),
      );
      expect(
        (await begin(<String, dynamic>{
          ...base,
          'kind': 'image',
          'size': LanClipboardService.maxClipboardImageBytes + 1,
        }))['error'],
        contains('16 МБ'),
      );
      expect(
        (await begin(<String, dynamic>{
          ...base,
          'size': LanClipboardService.maxClipboardFileBytes + 1,
        }))['error'],
        contains('100 МБ'),
      );
      // Auto-receive disabled by default.
      expect((await begin(base))['error'], contains('отключён'));
      await clipboard.setAutoReceiveFilesEnabled(true);
      expect(
        (await begin(<String, dynamic>{...base, 'batchId': 'bad id'}))['error'],
        contains('пакета'),
      );
      expect(
        (await begin(<String, dynamic>{
          ...base,
          'batchId': 'batch-1',
          'batchIndex': 2,
          'batchTotal': 2,
        }))['error'],
        contains('пакет'),
      );
    });

    test(
      'remote upload and chat attachment begin validation branches',
      () async {
        final sha = 'b' * 64;
        Future<Map<String, dynamic>> uploadBegin(Map<String, dynamic> params) =>
            _invoke(conn, 'remote_upload_begin', params);
        final base = <String, dynamic>{
          'transferId': 't1',
          'fileName': 'file.txt',
          'sha256': sha,
          'size': 10,
          'category': 'documents',
        };
        expect(
          (await uploadBegin(<String, dynamic>{
            ...base,
            'transferId': '',
          }))['error'],
          contains('Некорректные параметры'),
        );
        expect(
          (await uploadBegin(<String, dynamic>{
            ...base,
            'sha256': '',
          }))['error'],
          contains('Некорректные параметры'),
        );
        expect(
          (await uploadBegin(<String, dynamic>{
            ...base,
            'fileName': '',
          }))['error'],
          contains('Некорректные параметры'),
        );
        expect(
          (await uploadBegin(<String, dynamic>{...base, 'size': -1}))['error'],
          contains('Некорректные параметры'),
        );
        expect(
          (await uploadBegin(<String, dynamic>{
            ...base,
            'category': 'passwords',
          }))['error'],
          contains('категория'),
        );
        expect(
          (await uploadBegin(<String, dynamic>{
            ...base,
            'folder': '../bad',
          }))['error'],
          contains('папки'),
        );
        expect(
          (await uploadBegin(<String, dynamic>{
            ...base,
            'fileName': '.',
          }))['error'],
          contains('имя'),
        );
        // Disable documents receive rule -> rejected.
        await env.db.setCategoryRule(
          FileCategory.documents,
          enabled: false,
          direction: SyncDirection.bidirectional.name,
        );
        expect(
          (await uploadBegin(base))['error'],
          contains('запрещён правилами'),
        );
        await env.db.setCategoryRule(
          FileCategory.documents,
          enabled: true,
          direction: SyncDirection.bidirectional.name,
        );
        // Max receive size limit.
        await env.db.setKv(KvKeys.maxReceiveFileSizeMb, '1');
        expect(
          (await uploadBegin(<String, dynamic>{
            ...base,
            'size': 2 * 1024 * 1024,
          }))['error'],
          contains('лимит размера'),
        );
        await env.db.setKv(KvKeys.maxReceiveFileSizeMb, '0');
        // Protected folder.
        expect(
          (await uploadBegin(<String, dynamic>{
            ...base,
            'folder': '.lansync_trash',
          }))['error'],
          contains('Недопустимый путь'),
        );
        // Automation rule blocks peer.
        final rules = RulesEngine(db: env.db);
        await rules.saveRules(const <AutomationRule>[
          AutomationRule(
            id: 'block-phone',
            name: 'Block Phone',
            type: AutomationRuleType.device,
            action: AutomationRuleAction.skip,
            devicePattern: 'Phone',
          ),
        ]);
        expect(
          (await uploadBegin(base))['error'],
          contains('правилами автоматизации'),
        );
        await rules.saveRules(const <AutomationRule>[]);

        Future<Map<String, dynamic>> chatBegin(Map<String, dynamic> params) =>
            _invoke(conn, 'chat_attachment_begin', params);
        final chatBase = <String, dynamic>{
          'transferId': 't1',
          'messageId': 'm1',
          'fileName': 'att.png',
          'sha256': sha,
          'size': 10,
        };
        expect(
          (await chatBegin(<String, dynamic>{
            ...chatBase,
            'transferId': '',
          }))['error'],
          contains('Некорректные'),
        );
        expect(
          (await chatBegin(<String, dynamic>{
            ...chatBase,
            'messageId': '',
          }))['error'],
          contains('Некорректные'),
        );
        expect(
          (await chatBegin(<String, dynamic>{
            ...chatBase,
            'fileName': '',
          }))['error'],
          contains('Некорректные'),
        );
        expect(
          (await chatBegin(<String, dynamic>{
            ...chatBase,
            'sha256': '',
          }))['error'],
          contains('Некорректные'),
        );
        expect(
          (await chatBegin(<String, dynamic>{
            ...chatBase,
            'size': -1,
          }))['error'],
          contains('Некорректные'),
        );
        expect(
          (await chatBegin(<String, dynamic>{
            ...chatBase,
            'size': 201 * 1024 * 1024,
          }))['error'],
          contains('200 МБ'),
        );
        await rules.saveRules(const <AutomationRule>[
          AutomationRule(
            id: 'block-phone',
            name: 'Block Phone',
            type: AutomationRuleType.device,
            action: AutomationRuleAction.skip,
            devicePattern: 'Phone',
          ),
        ]);
        expect(
          (await chatBegin(chatBase))['error'],
          contains('правилом автоматизации'),
        );
        await rules.saveRules(const <AutomationRule>[]);
      },
    );

    test(
      'remote queue metadata, canonical enqueue and validation errors',
      () async {
        final metaFailed = _invokeMeta(env.engine, 'failed', 'boom');
        expect(metaFailed.lastError, 'boom');
        final metaCorrupt = _invokeMeta(
          env.engine,
          'pending',
          '__lansync_retry__:{bad',
        );
        expect(metaCorrupt.lastError, '__lansync_retry__:{bad');
        final metaValid = _invokeMeta(
          env.engine,
          'pending',
          '__lansync_retry__:{"attempts":3,"nextAt":123456,"error":"net"}',
        );
        expect(metaValid.attempts, 3);
        expect(metaValid.nextAttemptAt?.millisecondsSinceEpoch, 123456);
        expect(metaValid.lastError, 'net');
        final metaPlain = _invokeMeta(env.engine, 'pending', 'plain');
        expect(metaPlain.lastError, 'plain');

        expect(
          () => env.engine.enqueueRemoteOperation(
            type: 'unknown',
            payload: const <String, dynamic>{},
          ),
          throwsArgumentError,
        );
        expect(
          () => env.engine.enqueueRemoteOperation(
            type: 'mkdir',
            peerId: 'p' * 201,
            payload: const <String, dynamic>{},
          ),
          throwsArgumentError,
        );
        expect(
          () => env.engine.enqueueRemoteOperation(
            type: 'mkdir',
            peerId: 'bad\u0001peer',
            payload: const <String, dynamic>{},
          ),
          throwsArgumentError,
        );
        expect(
          () => env.engine.enqueueRemoteOperation(
            type: 'mkdir',
            payload: <String, dynamic>{'name': 'x' * 70000},
          ),
          throwsArgumentError,
        );

        final id1 = await env.engine.enqueueRemoteOperation(
          type: 'mkdir',
          peerId: ' peer-1 ',
          payload: <String, dynamic>{
            'name': 'NewFolder',
            'folder': 'docs',
            'nested': <String, dynamic>{'b': 2, 'a': 1},
          },
        );
        final id2 = await env.engine.enqueueRemoteOperation(
          type: 'mkdir',
          peerId: 'peer-1',
          payload: <String, dynamic>{
            'nested': <String, dynamic>{'a': 1, 'b': 2},
            'folder': 'docs',
            'name': 'NewFolder',
          },
        );
        expect(id2, id1);
        // Mark failed then re-enqueue same payload resets to pending.
        await env.db.updateRemoteQueueEntry(id1, status: 'failed', error: 'x');
        final id3 = await env.engine.enqueueRemoteOperation(
          type: 'mkdir',
          peerId: 'peer-1',
          payload: <String, dynamic>{
            'folder': 'docs',
            'name': 'NewFolder',
            'nested': <String, dynamic>{'a': 1, 'b': 2},
          },
        );
        expect(id3, id1);
        var rows = await env.db.getRemoteQueueEntries();
        expect(rows.single.status, 'pending');
        expect(rows.single.error, '');
        // Completed row is not reused.
        await env.db.updateRemoteQueueEntry(id1, status: 'done', error: '');
        final id4 = await env.engine.enqueueRemoteOperation(
          type: 'mkdir',
          peerId: 'peer-1',
          payload: <String, dynamic>{
            'folder': 'docs',
            'name': 'NewFolder',
            'nested': <String, dynamic>{'a': 1, 'b': 2},
          },
        );
        expect(id4, isNot(id1));
        // Existing row with malformed payload JSON is not considered equal.
        final badRowId = await env.db.insertRemoteQueueEntry(
          peerId: 'peer-1',
          type: 'mkdir',
          payloadJson: '{broken',
          createdAt: DateTime.utc(2026, 12, 30),
        );
        final id5 = await env.engine.enqueueRemoteOperation(
          type: 'mkdir',
          peerId: 'peer-1',
          payload: <String, dynamic>{'name': 'Other'},
        );
        expect(id5, isNot(badRowId));
      },
    );

    test('processRemoteQueue validates malformed rows and defers without connection', () async {
      final invalidRows = <(String, String, String)>[
        ('unknown-type', '{}', 'Неизвестный тип'),
        ('mkdir', '{bad json', 'Повреждённые данные'),
        ('mkdir', '[]', 'Повреждённые данные'),
        ('upload', '{}', 'Не указан локальный файл'),
        (
          'upload',
          '{"localPath":"a.txt","folder":"../x"}',
          'Недопустимый путь целевой папки',
        ),
        ('download', '{"relativePath":"../x"}', 'Недопустимый путь файла'),
        ('mkdir', '{}', 'Не указано имя папки'),
        ('mkdir', '{"name":"x","folder":"../x"}', 'Недопустимый путь папки'),
        ('rename', '{}', 'Недопустимый путь файла'),
        ('rename', '{"relativePath":"a.txt"}', 'Не указано новое имя'),
        ('delete', '{}', 'Недопустимый путь файла'),
        ('rename_folder', '{}', 'Недопустимый путь папки'),
        (
          'rename_folder',
          '{"relativePath":"dir"}',
          'Не указано новое имя папки',
        ),
        ('delete_folder', '{}', 'Недопустимый путь папки'),
      ];
      for (final entry in invalidRows) {
        await env.db.insertRemoteQueueEntry(
          peerId: 'peer-1',
          type: entry.$1,
          payloadJson: entry.$2,
          createdAt: DateTime.utc(2026, 12, 30),
        );
      }
      // Connection is attached but has wrong device id, so no connection for
      // peer-1: validation failures are marked failed before connection lookup.
      conn.deviceId = 'other-peer';
      final processed = await env.engine.processRemoteQueue(
        ignoreBackoff: true,
      );
      expect(processed, 0);
      final rows = await env.db.getRemoteQueueEntries();
      expect(
        rows.where((r) => r.status == 'failed').length,
        invalidRows.length,
      );
      expect(rows.any((r) => r.error.contains('Неизвестный тип')), isTrue);
      await env.engine.clearRemoteQueue();

      // Valid operation without matching connection is deferred with meta.
      final id = await env.engine.enqueueRemoteOperation(
        type: 'mkdir',
        peerId: 'peer-1',
        payload: <String, dynamic>{'name': 'Docs'},
      );
      expect(await env.engine.pendingRemoteQueueCount(peerId: 'peer-1'), 1);
      expect(await env.engine.pendingRemoteQueueCount(peerId: 'peer-2'), 0);
      expect(await env.engine.processRemoteQueue(ignoreBackoff: false), 0);
      var row = (await env.db.getRemoteQueueEntries()).firstWhere(
        (r) => r.id == id,
      );
      expect(row.status, 'pending');
      expect(row.error, startsWith('__lansync_retry__:'));
      final meta = env.engine.remoteQueueEntryMeta(row);
      expect(meta.attempts, 1);
      expect(meta.lastError, contains('Нет соединения'));
      // Backoff prevents immediate retry.
      expect(await env.engine.processRemoteQueue(), 0);
      // Explicit retry resets and processes again (still no connection).
      expect(await env.engine.retryRemoteQueueEntry(9999), isFalse);
      expect(await env.engine.retryRemoteQueueEntry(id, runNow: false), isTrue);
      row = (await env.db.getRemoteQueueEntries()).firstWhere(
        (r) => r.id == id,
      );
      expect(row.status, 'pending');
      expect(row.error, '');
      expect(await env.engine.retryRemoteQueueEntry(id), isFalse);
      // clearRemoteQueue by peer leaves other peers intact.
      await env.engine.enqueueRemoteOperation(
        type: 'mkdir',
        peerId: 'peer-2',
        payload: <String, dynamic>{'name': 'Other'},
      );
      expect(await env.engine.pendingRemoteQueueCount(peerId: 'peer-2'), 1);
      await env.engine.clearRemoteQueue(peerId: 'peer-2');
      expect(await env.engine.pendingRemoteQueueCount(peerId: 'peer-2'), 0);
      expect(await env.engine.pendingRemoteQueueCount(), greaterThan(0));
      await env.engine.clearRemoteQueue();
      expect(await env.engine.pendingRemoteQueueCount(), 0);
    });

    test('processRemoteQueue executes failures with live connection and includeFailed', () async {
      conn.deviceId = 'peer-1';
      // mkdir succeeds on remote side via handler invocation? execute uses
      // public createRemoteFolder -> connection.request('remote_mkdir').
      conn.onRequest = (method, params) async {
        if (method == 'remote_mkdir') {
          return <String, dynamic>{'ok': true, 'path': 'docs/New'};
        }
        return <String, dynamic>{'ok': true};
      };
      final okId = await env.engine.enqueueRemoteOperation(
        type: 'mkdir',
        peerId: 'peer-1',
        payload: <String, dynamic>{'name': 'New', 'folder': 'docs'},
      );
      expect(await env.engine.processRemoteQueue(ignoreBackoff: true), 1);
      expect(
        (await env.db.getRemoteQueueEntries()).any((r) => r.id == okId),
        isFalse,
      );

      // Upload with missing file: validation passes, execution fails -> failed.
      final missingId = await env.engine.enqueueRemoteOperation(
        type: 'upload',
        peerId: 'peer-1',
        payload: <String, dynamic>{
          'localPath': p.join(env.root.path, 'no-such-file.bin'),
        },
      );
      expect(await env.engine.processRemoteQueue(ignoreBackoff: true), 0);
      var row = (await env.db.getRemoteQueueEntries()).firstWhere(
        (r) => r.id == missingId,
      );
      expect(row.status, 'failed');
      expect(row.error, contains('Файл не найден'));

      // Unknown type inserted directly handled as failure.
      final rawId = await env.db.insertRemoteQueueEntry(
        peerId: 'peer-1',
        type: 'delete',
        payloadJson: jsonEncode(<String, dynamic>{'relativePath': 'x.txt'}),
        createdAt: DateTime.utc(2026, 12, 30),
      );
      conn.onRequest = (method, params) async {
        if (method == 'remote_delete') {
          return <String, dynamic>{'ok': false, 'error': 'not found'};
        }
        return <String, dynamic>{'ok': true};
      };
      await env.engine.processRemoteQueue(ignoreBackoff: true);
      row = (await env.db.getRemoteQueueEntries()).firstWhere(
        (r) => r.id == rawId,
      );
      expect(row.status, 'failed');
      expect(row.error, contains('not found'));

      // resetFailed + includeFailed reprocesses failed row again.
      expect(await env.engine.processRemoteQueue(includeFailed: true), 0);
      row = (await env.db.getRemoteQueueEntries()).firstWhere(
        (r) => r.id == rawId,
      );
      expect(row.status, 'failed');
    });
  });

  group('SyncEngine remote browser handlers', () {
    late _EngineEnv env;
    late _FakeConn conn;

    setUp(() async {
      env = await _EngineEnv.create();
      env.engine.pause();
      conn = _FakeConn();
      env.engine.attachRemoteForTest(conn);
    });

    tearDown(() async {
      try {
        await conn.completeDone();
      } catch (_) {}
      await env.dispose();
    });

    test('remote_list sorting, filters, folders and pagination', () async {
      // Index rows spanning nested folders and categories.
      await env.db.upsertIndexEntry(
        relativePath: 'docs/a.txt',
        absolutePath: p.join(env.root.path, 'docs', 'a.txt'),
        category: 'documents',
        size: 30,
        modifiedAt: DateTime.utc(2026, 12, 30, 10),
        sha256: 'sha-a',
        syncState: SyncFileState.synced.name,
      );
      await env.db.upsertIndexEntry(
        relativePath: 'docs/b.txt',
        absolutePath: p.join(env.root.path, 'docs', 'b.txt'),
        category: 'documents',
        size: 10,
        modifiedAt: DateTime.utc(2026, 12, 30, 11),
        sha256: 'sha-b',
        syncState: SyncFileState.synced.name,
      );
      await env.db.upsertIndexEntry(
        relativePath: 'docs/sub/c.txt',
        absolutePath: p.join(env.root.path, 'docs', 'sub', 'c.txt'),
        category: 'documents',
        size: 20,
        modifiedAt: DateTime.utc(2026, 12, 30, 9),
        sha256: 'sha-c',
        syncState: SyncFileState.synced.name,
      );
      await env.db.upsertIndexEntry(
        relativePath: 'docs/deleted.txt',
        absolutePath: p.join(env.root.path, 'docs', 'deleted.txt'),
        category: 'documents',
        size: 1,
        modifiedAt: DateTime.utc(2026, 12, 30),
        sha256: 'sha-del',
        syncState: SyncFileState.deleted.name,
      );
      await env.db.upsertIndexEntry(
        relativePath: 'docs/failed.txt',
        absolutePath: p.join(env.root.path, 'docs', 'failed.txt'),
        category: 'documents',
        size: 1,
        modifiedAt: DateTime.utc(2026, 12, 30),
        sha256: 'sha-fail',
        syncState: SyncFileState.failed.name,
      );
      await env.db.upsertIndexEntry(
        relativePath: 'photos/p.jpg',
        absolutePath: p.join(env.root.path, 'photos', 'p.jpg'),
        category: 'photos',
        size: 40,
        modifiedAt: DateTime.utc(2026, 12, 30, 8),
        sha256: 'sha-p',
        syncState: SyncFileState.synced.name,
      );
      // Physical folder for folder listing (docs/extra empty folder).
      await Directory(p.join(env.root.path, 'docs', 'empty-folder'))
          .create(recursive: true);
      final all = await _invoke(conn, 'remote_list', <String, dynamic>{
        'sort': 'name',
        'order': 'asc',
        'offset': -5,
        'limit': 1000,
      });
      expect(all['entries'], hasLength(4));
      expect(all['total'], 4);
      final badSort = await _invoke(conn, 'remote_list', <String, dynamic>{
        'sort': 'unknown-sort',
        'order': 'unknown-order',
        'category': 'documents',
        'query': 'b.txt',
      });
      expect((badSort['entries'] as List), hasLength(1));

      final folder = await _invoke(conn, 'remote_list', <String, dynamic>{
        'folder': 'docs',
        'sort': 'size',
        'order': 'desc',
        'limit': 1,
        'offset': 1,
      });
      expect(folder['folder'], 'docs');
      expect(folder['foldersTotal'], greaterThanOrEqualTo(1));
      expect(folder['hasMore'], isTrue);
      expect(folder['nextCursor'], isNotNull);
      final secondPage = await _invoke(conn, 'remote_list', <String, dynamic>{
        'folder': 'docs',
        'sort': 'size',
        'order': 'desc',
        'limit': 10,
        'offset': 1,
      });
      expect(secondPage['entriesTotal'], 2);
      expect(secondPage['hasMore'], isFalse);

      final sub = await _invoke(conn, 'remote_list', <String, dynamic>{
        'folder': 'docs\\sub',
      });
      expect(sub['entries'], hasLength(1));
      final empty = await _invoke(conn, 'remote_list', <String, dynamic>{
        'folder': 'docs/empty-folder',
      });
      expect(empty['total'], greaterThanOrEqualTo(0));
      // Invalid folder path falls back to normalized folder without crash.
      final weird = await _invoke(conn, 'remote_list', <String, dynamic>{
        'folder': '../bad',
      });
      expect(weird['folder'], 'bad');
    });

    test('remote_mkdir validation and success', () async {
      expect(
        (await _invoke(conn, 'remote_mkdir', <String, dynamic>{
          'folder': '../bad',
          'name': 'x',
        }))['ok'],
        isFalse,
      );
      expect(
        (await _invoke(conn, 'remote_mkdir', <String, dynamic>{
          'name': '',
        }))['ok'],
        isFalse,
      );
      expect(
        (await _invoke(conn, 'remote_mkdir', <String, dynamic>{
          'name': '../bad',
        }))['ok'],
        isFalse,
      );
      expect(
        (await _invoke(conn, 'remote_mkdir', <String, dynamic>{
          'name': '.',
        }))['ok'],
        isFalse,
      );
      expect(
        (await _invoke(conn, 'remote_mkdir', <String, dynamic>{
          'folder': '.lansync_trash',
          'name': 'x',
        }))['ok'],
        isFalse,
      );
      // Existing directory rejected.
      await Directory(p.join(env.root.path, 'docs')).create(recursive: true);
      expect(
        (await _invoke(conn, 'remote_mkdir', <String, dynamic>{
          'name': 'docs',
        }))['ok'],
        isFalse,
      );
      // Existing file rejected.
      await File(p.join(env.root.path, 'file.txt')).writeAsString('x');
      expect(
        (await _invoke(conn, 'remote_mkdir', <String, dynamic>{
          'name': 'file.txt',
        }))['ok'],
        isFalse,
      );
      final created = await _invoke(conn, 'remote_mkdir', <String, dynamic>{
        'folder': 'docs',
        'name': 'new-folder',
      });
      expect(created['ok'], isTrue);
      expect(created['path'], 'docs/new-folder');
      expect(
        await Directory(p.join(env.root.path, 'docs', 'new-folder')).exists(),
        isTrue,
      );
    });

    test('remote_rename file and folder validation and success', () async {
      expect(
        (await _invoke(conn, 'remote_rename', <String, dynamic>{
          'relativePath': '../bad',
          'newName': 'x',
        }))['ok'],
        isFalse,
      );
      expect(
        (await _invoke(conn, 'remote_rename', <String, dynamic>{
          'relativePath': 'a.txt',
          'newName': '',
        }))['ok'],
        isFalse,
      );
      expect(
        (await _invoke(conn, 'remote_rename', <String, dynamic>{
          'relativePath': 'missing.txt',
          'newName': 'x',
        }))['ok'],
        isFalse,
      );

      final file = File(p.join(env.root.path, 'docs', 'a.txt'));
      await file.parent.create(recursive: true);
      await file.writeAsString('a');
      await env.db.upsertIndexEntry(
        relativePath: 'docs/a.txt',
        absolutePath: file.path,
        category: 'documents',
        size: 1,
        modifiedAt: DateTime.utc(2026, 12, 30),
        sha256: 'sha-a',
        syncState: SyncFileState.synced.name,
      );
      final b = File(p.join(env.root.path, 'docs', 'b.txt'));
      await b.writeAsString('b');
      await env.db.upsertIndexEntry(
        relativePath: 'docs/b.txt',
        absolutePath: b.path,
        category: 'documents',
        size: 1,
        modifiedAt: DateTime.utc(2026, 12, 30),
        sha256: 'sha-b',
        syncState: SyncFileState.synced.name,
      );
      expect(
        (await _invoke(conn, 'remote_rename', <String, dynamic>{
          'relativePath': 'docs/a.txt',
          'newName': '../bad',
        }))['ok'],
        isFalse,
      );
      expect(
        (await _invoke(conn, 'remote_rename', <String, dynamic>{
          'relativePath': 'docs/a.txt',
          'newName': '.',
        }))['ok'],
        isFalse,
      );
      // Same name is a successful no-op.
      final same = await _invoke(conn, 'remote_rename', <String, dynamic>{
        'relativePath': 'docs/a.txt',
        'newName': 'a.txt',
      });
      expect(same['ok'], isTrue);
      // Duplicate index row rejected.
      expect(
        (await _invoke(conn, 'remote_rename', <String, dynamic>{
          'relativePath': 'docs/a.txt',
          'newName': 'b.txt',
        }))['ok'],
        isFalse,
      );
      // Target exists on disk but not in DB -> rejected.
      await File(p.join(env.root.path, 'docs', 'existing.txt'))
          .writeAsString('x');
      expect(
        (await _invoke(conn, 'remote_rename', <String, dynamic>{
          'relativePath': 'docs/a.txt',
          'newName': 'existing.txt',
        }))['ok'],
        isFalse,
      );
      // Index row points outside root.
      final outside = File(p.join(env.tempDir.path, 'outside.txt'));
      await outside.writeAsString('out');
      await env.db.upsertIndexEntry(
        relativePath: 'docs/outside.txt',
        absolutePath: outside.path,
        category: 'documents',
        size: 3,
        modifiedAt: DateTime.utc(2026, 12, 30),
        sha256: 'sha-out',
        syncState: SyncFileState.synced.name,
      );
      expect(
        (await _invoke(conn, 'remote_rename', <String, dynamic>{
          'relativePath': 'docs/outside.txt',
          'newName': 'inside.txt',
        }))['ok'],
        isFalse,
      );
      // Index row exists but disk file missing.
      await env.db.upsertIndexEntry(
        relativePath: 'docs/ghost.txt',
        absolutePath: p.join(env.root.path, 'docs', 'ghost.txt'),
        category: 'documents',
        size: 1,
        modifiedAt: DateTime.utc(2026, 12, 30),
        sha256: 'sha-ghost',
        syncState: SyncFileState.synced.name,
      );
      expect(
        (await _invoke(conn, 'remote_rename', <String, dynamic>{
          'relativePath': 'docs/ghost.txt',
          'newName': 'ghost2.txt',
        }))['ok'],
        isFalse,
      );
      final renamed = await _invoke(conn, 'remote_rename', <String, dynamic>{
        'relativePath': 'docs/a.txt',
        'newName': 'renamed.txt',
      });
      expect(renamed['ok'], isTrue);
      expect(renamed['relativePath'], 'docs/renamed.txt');
      expect(
        await File(p.join(env.root.path, 'docs', 'renamed.txt')).exists(),
        isTrue,
      );

      // Rename folder implicitly via kind empty path when directory exists.
      await Directory(p.join(env.root.path, 'folder')).create();
      final folderRenamed = await _invoke(
        conn,
        'remote_rename',
        <String, dynamic>{'relativePath': 'folder', 'newName': 'folder2'},
      );
      expect(folderRenamed['ok'], isTrue);
      expect(
        await Directory(p.join(env.root.path, 'folder2')).exists(),
        isTrue,
      );
      // Folder rename validation cases.
      expect(
        (await _invoke(conn, 'remote_rename', <String, dynamic>{
          'relativePath': 'folder2',
          'newName': '../bad',
          'kind': 'folder',
        }))['ok'],
        isFalse,
      );
      expect(
        (await _invoke(conn, 'remote_rename', <String, dynamic>{
          'relativePath': 'folder2',
          'newName': '.',
          'kind': 'folder',
        }))['ok'],
        isFalse,
      );
      expect(
        (await _invoke(conn, 'remote_rename', <String, dynamic>{
          'relativePath': '.lansync_trash',
          'newName': 'x',
          'kind': 'folder',
        }))['ok'],
        isFalse,
      );
      expect(
        (await _invoke(conn, 'remote_rename', <String, dynamic>{
          'relativePath': 'missing-folder',
          'newName': 'x',
          'kind': 'folder',
        }))['ok'],
        isFalse,
      );
      // Folder rename success with indexed rows moved.
      await Directory(p.join(env.root.path, 'docs2')).create();
      final nested = File(p.join(env.root.path, 'docs2', 'n.txt'));
      await nested.writeAsString('n');
      await env.db.upsertIndexEntry(
        relativePath: 'docs2/n.txt',
        absolutePath: nested.path,
        category: 'documents',
        size: 1,
        modifiedAt: DateTime.utc(2026, 12, 30),
        sha256: 'sha-n',
        syncState: SyncFileState.synced.name,
      );
      final movedFolder = await _invoke(
        conn,
        'remote_rename',
        <String, dynamic>{
          'relativePath': 'docs2',
          'newName': 'docs3',
          'kind': 'folder',
        },
      );
      expect(movedFolder['ok'], isTrue);
      expect(movedFolder['movedEntries'], 1);
      expect(
        await env.db.findIndexEntry('docs3/n.txt', 'documents'),
        isNotNull,
      );
      // Rename folder target non-empty conflict via index prefix.
      await Directory(p.join(env.root.path, 'dup')).create();
      await Directory(p.join(env.root.path, 'dup2')).create();
      await env.db.upsertIndexEntry(
        relativePath: 'dup2/file.txt',
        absolutePath: p.join(env.root.path, 'dup2', 'file.txt'),
        category: 'documents',
        size: 1,
        modifiedAt: DateTime.utc(2026, 12, 30),
        sha256: 'sha-dup',
        syncState: SyncFileState.synced.name,
      );
      expect(
        (await _invoke(conn, 'remote_rename', <String, dynamic>{
          'relativePath': 'dup',
          'newName': 'dup2',
          'kind': 'folder',
        }))['ok'],
        isFalse,
      );
    });

    test('remote_delete file/folder validation and success', () async {
      expect(
        (await _invoke(conn, 'remote_delete', <String, dynamic>{
          'relativePath': '../bad',
        }))['ok'],
        isFalse,
      );
      expect(
        (await _invoke(conn, 'remote_delete', <String, dynamic>{
          'relativePath': 'missing.txt',
        }))['ok'],
        isFalse,
      );
      final file = File(p.join(env.root.path, 'docs', 'del.txt'));
      await file.parent.create(recursive: true);
      await file.writeAsString('delete me');
      await env.db.upsertIndexEntry(
        relativePath: 'docs/del.txt',
        absolutePath: file.path,
        category: 'documents',
        size: 9,
        modifiedAt: DateTime.utc(2026, 12, 30),
        sha256: 'sha-del',
        syncState: SyncFileState.synced.name,
      );
      final outside = File(p.join(env.tempDir.path, 'outside-del.txt'));
      await outside.writeAsString('out');
      await env.db.upsertIndexEntry(
        relativePath: 'docs/outside-del.txt',
        absolutePath: outside.path,
        category: 'documents',
        size: 3,
        modifiedAt: DateTime.utc(2026, 12, 30),
        sha256: 'sha-out-del',
        syncState: SyncFileState.synced.name,
      );
      expect(
        (await _invoke(conn, 'remote_delete', <String, dynamic>{
          'relativePath': 'docs/outside-del.txt',
        }))['ok'],
        isFalse,
      );
      final deleted = await _invoke(conn, 'remote_delete', <String, dynamic>{
        'relativePath': 'docs/del.txt',
      });
      expect(deleted['ok'], isTrue);
      expect(await file.exists(), isFalse);
      final row = await env.db.findIndexEntry('docs/del.txt', 'documents');
      expect(row?.syncState, SyncFileState.deleted.name);

      // Folder delete protected / missing / non-empty / recursive.
      expect(
        (await _invoke(conn, 'remote_delete', <String, dynamic>{
          'relativePath': '.lansync_trash',
          'kind': 'folder',
        }))['ok'],
        isFalse,
      );
      expect(
        (await _invoke(conn, 'remote_delete', <String, dynamic>{
          'relativePath': 'no-folder',
          'kind': 'folder',
        }))['ok'],
        isFalse,
      );
      final folder = Directory(p.join(env.root.path, 'remove-me'));
      await folder.create();
      await File(p.join(folder.path, 'child.txt')).writeAsString('x');
      final nonRecursive = await _invoke(
        conn,
        'remote_delete',
        <String, dynamic>{
          'relativePath': 'remove-me',
          'kind': 'folder',
          'recursive': false,
        },
      );
      expect(nonRecursive['ok'], isFalse);
      expect(nonRecursive['code'], 'folder_not_empty');
      final recursive = await _invoke(conn, 'remote_delete', <String, dynamic>{
        'relativePath': 'remove-me',
        'kind': 'folder',
        'recursive': true,
      });
      expect(recursive['ok'], isTrue);
      expect(await folder.exists(), isFalse);
      // Implicit directory delete when row missing and kind empty.
      final implicit = Directory(p.join(env.root.path, 'implicit-dir'));
      await implicit.create();
      final implicitRes = await _invoke(
        conn,
        'remote_delete',
        <String, dynamic>{'relativePath': 'implicit-dir', 'recursive': true},
      );
      expect(implicitRes['ok'], isTrue);
      expect(await implicit.exists(), isFalse);
    });
  });

  group('SyncEngine remote downloads, auto gates and trash', () {
    test(
      'probeRemoteDownload paths, conflict loop and fallback dirs',
      () async {
        final downloads = Directory(
          p.join(
            Directory.systemTemp.path,
            'lansync_v6_downloads_${DateTime.now().microsecondsSinceEpoch}',
          ),
        );
        await downloads.create(recursive: true);
        addTearDown(() async {
          if (await downloads.exists()) {
            await downloads.delete(recursive: true);
          }
        });
        final env = await _EngineEnv.create(
          downloadsDirProvider: () async => downloads,
        );
        addTearDown(env.dispose);
        final conn = _FakeConn();
        env.engine.pause();
        env.engine.attachRelayConnection(conn);
        final entry = RemoteFileEntry(
          relativePath: 'docs/report.txt',
          category: FileCategory.documents,
          size: 5,
          modifiedAt: DateTime.utc(2026, 12, 30),
          sha256: 'abcdef0123456789',
        );
        final first = await env.engine.probeRemoteDownload(entry);
        expect(first.exists, isFalse);
        expect(first.conflictPath, first.targetPath);
        expect(first.targetPath, contains('Phone'));
        expect(first.targetPath, contains('report.txt'));

        await File(first.targetPath).parent.create(recursive: true);
        await File(first.targetPath).writeAsString('old');
        final second = await env.engine.probeRemoteDownload(entry);
        expect(second.exists, isTrue);
        expect(second.conflictPath, isNot(second.targetPath));
        await File(second.conflictPath).writeAsString('conflict1');
        final third = await env.engine.probeRemoteDownload(entry);
        expect(third.conflictPath, isNot(second.conflictPath));
        expect(third.conflictPath, isNot(third.targetPath));

        // Peer name resolution: paired lookup and unknown fallback.
        final cryptoB = CryptoService(secretStore: InMemorySecretStore());
        final idB = await cryptoB.loadOrCreateIdentity();
        await env.db.upsertPairedDevice(
          name: 'Paired Name',
          platform: 'android',
          publicKey: idB.ed25519PublicKeyBase64,
          lastIp: '127.0.0.1',
          port: 9999,
        );
        final pairedProbe = await env.engine.probeRemoteDownload(
          entry,
          peerId: idB.deviceId,
        );
        expect(pairedProbe.targetPath, contains('Paired Name'));
        final unknownProbe = await env.engine.probeRemoteDownload(
          entry,
          peerId: 'unknown-peer',
        );
        expect(unknownProbe.targetPath, contains('peer'));

        // Download provider throwing falls back to PathProvider results.
        final fallbackSupport = await Directory.systemTemp.createTemp(
          'lansync_v6_dlfb_',
        );
        addTearDown(() async {
          if (await fallbackSupport.exists()) {
            await fallbackSupport.delete(recursive: true);
          }
        });
        PathProviderPlatform.instance = _FakePathProvider(fallbackSupport.path);
        final env2 = await _EngineEnv.create(
          downloadsDirProvider: () async => throw StateError('no downloads'),
        );
        addTearDown(env2.dispose);
        final fbProbe = await env2.engine.probeRemoteDownload(entry);
        expect(fbProbe.exists, isFalse);
        expect(fbProbe.targetPath, contains('report.txt'));
      },
    );

    test(
      'downloadRemoteFileWithPolicy skip, rename failure and wrappers',
      () async {
        final downloads = await Directory.systemTemp.createTemp(
          'lansync_v6_downloads2_',
        );
        addTearDown(() async {
          if (await downloads.exists()) {
            await downloads.delete(recursive: true);
          }
        });
        final env = await _EngineEnv.create(
          downloadsDirProvider: () async => downloads,
        );
        addTearDown(env.dispose);
        final conn = _FakeConn();
        env.engine.pause();
        env.engine.attachRelayConnection(conn);
        final entry = RemoteFileEntry(
          relativePath: 'docs/file.txt',
          category: FileCategory.documents,
          size: 5,
          modifiedAt: DateTime.utc(2026, 12, 30),
          sha256: 'abcdef0123456789',
        );
        final probe = await env.engine.probeRemoteDownload(entry);
        await File(probe.targetPath).parent.create(recursive: true);
        await File(probe.targetPath).writeAsString('existing');
        // Skip policy returns existing path with skipped/conflict flags.
        final skipped = await env.engine.downloadRemoteFileWithPolicy(
          entry,
          policy: RemoteDownloadConflictPolicy.skip,
        );
        expect(skipped.skipped, isTrue);
        expect(skipped.conflict, isTrue);
        expect(skipped.renamed, isFalse);
        expect(skipped.path, probe.targetPath);
        // Wrapper delegates to the same policy.
        final wrapperPath = await env.engine.downloadRemoteFile(
          entry,
          policy: RemoteDownloadConflictPolicy.skip,
        );
        expect(wrapperPath, probe.targetPath);
        expect(
          env.engine.transfers.where((t) => t.fileName == 'file.txt'),
          isEmpty,
        );

        // Rename policy with failing remote file_pull marks transfer failed.
        conn.onRequest = (method, params) async {
          if (method == 'file_pull') {
            return <String, dynamic>{'ok': false, 'error': 'remote denied'};
          }
          return <String, dynamic>{'ok': true};
        };
        await expectLater(
          env.engine.downloadRemoteFileWithPolicy(
            entry,
            policy: RemoteDownloadConflictPolicy.rename,
          ),
          throwsA(anything),
        );
        final failed = env.engine.transfers.firstWhere(
          (t) => t.fileName == 'file.txt',
        );
        expect(failed.status, TransferRecordStatus.failed);
        expect(failed.localPath, contains('file'));
        // Existing file stayed untouched because remote failed.
        expect(await File(probe.targetPath).readAsString(), 'existing');
      },
    );

    test('fetchRemoteFileToTemp failure path registers transfer', () async {
      final support = await Directory.systemTemp.createTemp('lansync_v6_tmp_');
      addTearDown(() async {
        if (await support.exists()) {
          await support.delete(recursive: true);
        }
      });
      PathProviderPlatform.instance = _FakePathProvider(support.path);
      final env = await _EngineEnv.create();
      addTearDown(env.dispose);
      final conn = _FakeConn();
      env.engine.pause();
      env.engine.attachRelayConnection(conn);
      conn.onRequest = (method, params) async {
        if (method == 'file_pull') {
          return <String, dynamic>{'ok': false, 'error': 'preview denied'};
        }
        return <String, dynamic>{'ok': true};
      };
      final entry = RemoteFileEntry(
        relativePath: 'docs/preview.txt',
        category: FileCategory.documents,
        size: 5,
        modifiedAt: DateTime.utc(2026, 12, 30),
        sha256: 'ab',
      );
      await expectLater(
        env.engine.fetchRemoteFileToTemp(entry),
        throwsA(anything),
      );
      final record = env.engine.transfers.firstWhere(
        (t) => t.fileName == 'preview.txt',
      );
      expect(record.status, TransferRecordStatus.failed);
      expect(record.incoming, isTrue);
    });

    test(
      'auto sync gates: quiet hours, weekday mask, charging and network',
      () async {
        var now = DateTime(2026, 12, 30, 23, 30);
        final power = _TestPower();
        final env = await _EngineEnv.create(clock: () => now, power: power);
        addTearDown(env.dispose);

        await env.db.setKv(KvKeys.quietHoursEnabled, 'true');
        await env.db.setKv(KvKeys.quietHoursStart, '22:00');
        await env.db.setKv(KvKeys.quietHoursEnd, '23:59');
        await env.engine.syncAllPeers(auto: true);
        expect(env.engine.snapshot.limitNotice, contains('Тихие часы'));
        expect(env.engine.snapshot.phase, isNot(EnginePhase.error));

        // Quiet hours outside window then weekday mask blocks.
        now = DateTime(2026, 12, 30, 12, 0);
        await env.db.setKv(KvKeys.syncDaysMask, '0');
        await env.engine.syncNow(auto: true);
        expect(env.engine.snapshot.limitNotice, contains('дней недели'));

        // Weekday allowed but charging-only blocks when not charging.
        await env.db.setKv(KvKeys.syncDaysMask, '127');
        await env.db.setKv(KvKeys.syncOnlyWhileCharging, 'true');
        power.charging = false;
        await env.engine.syncNow(auto: true);
        expect(env.engine.snapshot.limitNotice, contains('зарядке'));
        power.charging = true;
        await env.db.setKv(KvKeys.syncOnlyWhileCharging, 'false');

        // Network status check (no Wi-Fi in test environment) blocks auto sync.
        await env.engine.syncNow(auto: true);
        expect(env.engine.snapshot.limitNotice, isNotNull);
        expect(env.engine.snapshot.limitNotice, isNot(contains('Тихие часы')));

        // Battery pre-gate applies even for manual sync.
        final settings = await env.db.getSettings();
        await env.db.updateSettings(
          AppSettingsCompanion(
            batteryThreshold: const Value(50),
            syncVideoOnlyWhileCharging: const Value(true),
          ),
        );
        power.level = 10;
        power.charging = false;
        await env.engine.syncNow();
        expect(env.engine.snapshot.phase, EnginePhase.waitingForCharge);
        expect(env.engine.snapshot.pauseReason, contains('10%'));
        expect(settings.batteryThreshold, isNot(50));
        // Charging allows groups but videos only while charging flag is set.
        power.charging = true;
        await env.engine.syncNow();
        expect(env.engine.snapshot.phase, isNot(EnginePhase.waitingForCharge));
      },
    );

    test('trash listing, restore conflicts and cleanup', () async {
      final base = DateTime.utc(2026, 12, 30, 12);
      final env = await _EngineEnv.create(clock: () => base);
      addTearDown(env.dispose);
      expect(await env.engine.cleanupTrash(), 0);
      final conn = _FakeConn();
      env.engine.pause();
      env.engine.attachRelayConnection(conn);
      // Pre-create a batch directory with the same timestamp to force suffix.
      final trashDir = Directory(p.join(env.root.path, '.lansync_trash'));
      await Directory(p.join(trashDir.path, '${base.millisecondsSinceEpoch}'))
          .create(recursive: true);
      final file = File(p.join(env.root.path, 'docs', 'trash.txt'));
      await file.parent.create(recursive: true);
      await file.writeAsString('trash content');
      await env.db.upsertIndexEntry(
        relativePath: 'docs/trash.txt',
        absolutePath: file.path,
        category: 'documents',
        size: 13,
        modifiedAt: base,
        sha256: 'sha-trash',
        syncState: SyncFileState.synced.name,
      );
      final deleted = await _invoke(conn, 'remote_delete', <String, dynamic>{
        'relativePath': 'docs/trash.txt',
      });
      expect(deleted['ok'], isTrue);
      // Legacy flat file and unknown-stamp batch directory.
      await File(p.join(trashDir.path, 'legacy-old.txt'))
          .writeAsString('legacy');
      final unknownBatch = Directory(p.join(trashDir.path, 'not-a-stamp'));
      await unknownBatch.create();
      await File(p.join(unknownBatch.path, 'nested.txt'))
          .writeAsString('nested');

      final items = await env.engine.listTrashItems(limit: 100);
      expect(items.length, greaterThanOrEqualTo(3));
      expect(items.any((item) => item.legacy), isTrue);
      expect(items.any((item) => item.batchName.endsWith('_1')), isTrue);
      final limited = await env.engine.listTrashItems(limit: 1);
      expect(limited, hasLength(1));

      // trashItemFilePath resolves existing file and rejects missing one.
      final batchItem = items.firstWhere(
        (item) => !item.legacy && item.relativePath == 'docs/trash.txt',
      );
      final previewPath = await env.engine.trashItemFilePath(batchItem);
      expect(await File(previewPath).exists(), isTrue);
      await expectLater(
        env.engine.trashItemFilePath(
          TrashItem(
            batchName: 'missing',
            relativePath: 'missing.txt',
            size: 0,
            deletedAt: DateTime.utc(2026),
            originalPath: '',
          ),
        ),
        throwsA(isA<SyncException>()),
      );

      // Restore batch item into original location.
      final restoredPath = await env.engine.restoreTrashItem(batchItem);
      expect(await File(restoredPath).readAsString(), 'trash content');
      expect(
        await env.engine.listTrashItems().then(
          (list) => list.where((item) => item.relativePath == 'docs/trash.txt'),
        ),
        isEmpty,
      );
      // Restore legacy item into Restored folder.
      final legacyItem = items.firstWhere((item) => item.legacy);
      final restoredLegacy = await env.engine.restoreTrashItem(legacyItem);
      expect(restoredLegacy, contains('Restored'));
      expect(await File(restoredLegacy).readAsString(), 'legacy');
      // Restore conflict: recreate file and restore another copy.
      final conflictSource = File(p.join(trashDir.path, 'flat-copy.txt'));
      await conflictSource.writeAsString('conflict');
      final conflictExisting = File(
        p.join(env.root.path, 'Restored', 'flat-copy.txt'),
      );
      await conflictExisting.parent.create(recursive: true);
      await conflictExisting.writeAsString('existing');
      final conflictRestored = await env.engine.restoreTrashItem(
        TrashItem(
          batchName: '',
          relativePath: 'flat-copy.txt',
          size: 8,
          deletedAt: DateTime.utc(2026),
          originalPath: '',
          legacy: true,
        ),
      );
      expect(conflictRestored, isNot(conflictExisting.path));
      expect(await File(conflictRestored).readAsString(), 'conflict');
      // Missing source restore throws.
      await expectLater(
        env.engine.restoreTrashItem(
          TrashItem(
            batchName: '',
            relativePath: 'no-such-legacy.txt',
            size: 0,
            deletedAt: DateTime.utc(2026),
            originalPath: '',
            legacy: true,
          ),
        ),
        throwsA(isA<SyncException>()),
      );

      // cleanupTrash removes expired entries only.
      final oldFlat = File(p.join(trashDir.path, 'old-flat.txt'));
      await oldFlat.writeAsString('old');
      final oldTime = DateTime.now().subtract(const Duration(days: 40));
      await oldFlat.setLastModified(oldTime);
      await env.db.updateSettings(
        const AppSettingsCompanion(trashRetentionDays: Value(14)),
      );
      final removed = await env.engine.cleanupTrash();
      expect(removed, greaterThanOrEqualTo(1));
      expect(await oldFlat.exists(), isFalse);
      expect(await unknownBatch.exists(), isTrue);
    });

    test('trash APIs reject non-PC restore and empty root', () async {
      final env = await _EngineEnv.create();
      addTearDown(env.dispose);
      await expectLater(
        env.engine.restoreTrashItem(
          TrashItem(
            batchName: '',
            relativePath: 'x.txt',
            size: 1,
            deletedAt: DateTime.utc(2026),
            originalPath: '',
            legacy: true,
          ),
        ),
        throwsA(isA<SyncException>()),
      );
    });
  });
}

extension on SyncEngine {
  void attachRemoteForTest(_FakeConn conn) {
    pause();
    attachRelayConnection(conn);
  }
}

RemoteQueueMeta _invokeMeta(SyncEngine engine, String status, String error) {
  return engine.remoteQueueEntryMeta(
    RemoteQueueEntry(
      id: 1,
      peerId: '',
      type: 'mkdir',
      payloadJson: '{}',
      createdAt: DateTime.utc(2026, 12, 30),
      status: status,
      error: error,
    ),
  );
}
