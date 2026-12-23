import 'dart:async';
import 'dart:io';
import 'dart:math' show Random;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/models/enums.dart';
import 'package:lan_sync/core/models/file_models.dart';
import 'package:lan_sync/network/discovery/discovery_service.dart';
import 'package:lan_sync/network/transport/file_transfer.dart';
import 'package:lan_sync/network/transport/peer_lookup.dart';
import 'package:lan_sync/network/transport/protocol.dart';
import 'package:lan_sync/network/transport/secure_connection.dart';
import 'package:lan_sync/network/transport/transport_client.dart';
import 'package:lan_sync/network/transport/transport_server.dart';
import 'package:lan_sync/sync/engine/sync_engine.dart';
import 'package:lan_sync/sync/scanner/file_scanner.dart';
import 'package:path/path.dart' as p;

Future<int> _freePort() async {
  final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = socket.port;
  await socket.close();
  return port;
}

class _Loopback {
  _Loopback({
    required this.dbA,
    required this.dbB,
    required this.cryptoA,
    required this.cryptoB,
    required this.idA,
    required this.idB,
    required this.port,
    required this.server,
    required this.clientConn,
    required this.serverConn,
  });

  final AppDatabase dbA;
  final AppDatabase dbB;
  final CryptoService cryptoA;
  final CryptoService cryptoB;
  final DeviceIdentity idA;
  final DeviceIdentity idB;
  final int port;
  final TransportServer server;
  final SecureConnection clientConn;
  final SecureConnection serverConn;

  Future<void> close() async {
    try {
      await clientConn.close();
    } catch (_) {}
    try {
      await serverConn.close();
    } catch (_) {}
    await server.dispose();
    await dbA.close();
    await dbB.close();
  }
}

Future<_Loopback> _openLoopback() async {
  final dbA = AppDatabase(NativeDatabase.memory());
  final dbB = AppDatabase(NativeDatabase.memory());
  final cryptoA = CryptoService(secretStore: InMemorySecretStore());
  final cryptoB = CryptoService(secretStore: InMemorySecretStore());
  final idA = await cryptoA.loadOrCreateIdentity();
  final idB = await cryptoB.loadOrCreateIdentity();
  final port = await _freePort();
  final server = TransportServer(
    crypto: cryptoB,
    localName: 'Phone',
    localPlatform: 'android',
    lookupPairedPeer: (deviceId) => lookupPairedPeer(dbB, deviceId),
    onPairChannel: (_) async {},
    port: port,
  );
  try {
    await dbA.upsertPairedDevice(
      name: 'Phone',
      platform: 'android',
      publicKey: idB.ed25519PublicKeyBase64,
      lastIp: '127.0.0.1',
      port: port,
    );
    await dbB.upsertPairedDevice(
      name: 'PC',
      platform: 'windows',
      publicKey: idA.ed25519PublicKeyBase64,
      lastIp: '127.0.0.1',
      port: port,
    );
    await server.start();
    final serverConnFuture = server.connections.first;
    final client = TransportClient(
      crypto: cryptoA,
      localName: 'PC',
      localPlatform: 'windows',
      lookupPairedPeer: (deviceId) => lookupPairedPeer(dbA, deviceId),
    );
    final clientConn = await client.connect(
      host: '127.0.0.1',
      port: port,
      expectedDeviceId: idB.deviceId,
    );
    final serverConn = await serverConnFuture.timeout(
      const Duration(seconds: 5),
    );
    return _Loopback(
      dbA: dbA,
      dbB: dbB,
      cryptoA: cryptoA,
      cryptoB: cryptoB,
      idA: idA,
      idB: idB,
      port: port,
      server: server,
      clientConn: clientConn,
      serverConn: serverConn,
    );
  } catch (error) {
    await server.dispose();
    await dbA.close();
    await dbB.close();
    rethrow;
  }
}

TransferHistoryCompanion _historyEntry({
  required String id,
  required String status,
  required DateTime updatedAt,
  String peerId = 'peer-1',
  String peerName = 'Phone',
  String fileName = 'file.bin',
  String category = 'documents',
  int receivedBytes = 100,
  int totalBytes = 100,
  bool incoming = true,
  String? error,
  String sha256 = 'sha',
  String localPath = '/tmp/file.bin',
  String remoteRelativePath = '',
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
    startedAt: Value(updatedAt.subtract(const Duration(seconds: 5))),
    updatedAt: Value(updatedAt),
  );
}

Future<void> _waitUntil(
  Future<bool> Function() condition, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final stopwatch = Stopwatch()..start();
  while (!await condition()) {
    if (stopwatch.elapsed > timeout) {
      fail('Условие не выполнилось за $timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('БД: per-peer офлайн-очередь', () {
    test('get/clear/reset фильтруют по peerId', () async {
      final db = AppDatabase(NativeDatabase.memory());
      try {
        final a1 = await db.insertRemoteQueueEntry(
          peerId: 'peer-a',
          type: 'mkdir',
          payloadJson: '{"folder":"documents","name":"A1"}',
        );
        final a2 = await db.insertRemoteQueueEntry(
          peerId: 'peer-a',
          type: 'mkdir',
          payloadJson: '{"folder":"documents","name":"A2"}',
        );
        final b1 = await db.insertRemoteQueueEntry(
          peerId: 'peer-b',
          type: 'delete',
          payloadJson: '{"relativePath":"documents/b.txt"}',
        );
        await db.updateRemoteQueueEntry(a1, status: 'failed', error: 'x');
        await db.updateRemoteQueueEntry(b1, status: 'failed', error: 'y');

        expect((await db.getRemoteQueueEntries(peerId: 'peer-a')).length, 2);
        expect(
          (await db.getRemoteQueueEntries(peerId: 'peer-b')).single.id,
          b1,
        );
        expect(
          (await db.getRemoteQueueEntries(
            status: 'failed',
            peerId: 'peer-a',
          )).single.id,
          a1,
        );
        expect(
          (await db.getRemoteQueueEntries(
            status: 'pending',
            peerId: 'peer-a',
          )).single.id,
          a2,
        );
        expect((await db.getRemoteQueueEntries()).length, 3);
        expect((await db.getRemoteQueueEntries(status: 'failed')).length, 2);

        final resetA = await db.resetFailedRemoteQueueEntries(peerId: 'peer-a');
        expect(resetA, 1);
        var rows = await db.getRemoteQueueEntries();
        expect(rows.firstWhere((row) => row.id == a1).status, 'pending');
        expect(rows.firstWhere((row) => row.id == b1).status, 'failed');
        expect(
          (await db.getRemoteQueueEntries(status: 'failed')).single.id,
          b1,
        );

        // Сброс без фильтра сбрасывает оставшиеся failed у всех устройств.
        expect(await db.resetFailedRemoteQueueEntries(), 1);
        expect(await db.getRemoteQueueEntries(status: 'failed'), isEmpty);
        expect(await db.resetFailedRemoteQueueEntries(peerId: 'peer-a'), 0);

        await db.updateRemoteQueueEntry(a2, status: 'failed', error: 'e');
        await db.clearRemoteQueueEntries(peerId: 'peer-a');
        rows = await db.getRemoteQueueEntries();
        expect(rows.map((row) => row.id).toList(), <int>[b1]);
        expect(await db.getRemoteQueueEntries(peerId: 'peer-a'), isEmpty);

        await db.clearRemoteQueueEntries();
        expect(await db.getRemoteQueueEntries(), isEmpty);
      } finally {
        await db.close();
      }
    });
  });

  group('TransferRecord.remoteRelativePath и история', () {
    test('значение по умолчанию, copyWith и сохранение в БД', () async {
      final now = DateTime.utc(2026, 12, 23, 10);
      final base = TransferRecord(
        id: 'rec-1',
        peerName: 'Phone',
        fileName: 'doc.pdf',
        category: FileCategory.documents,
        receivedBytes: 10,
        totalBytes: 100,
        speedBytesPerSecond: 5,
        incoming: true,
        startedAt: now,
        updatedAt: now,
        status: TransferRecordStatus.failed,
      );
      expect(base.remoteRelativePath, isEmpty);

      final updated = base.copyWith(
        remoteRelativePath: 'documents/2026/doc.pdf',
        localPath: '/tmp/doc.pdf',
        peerId: 'peer-1',
        sha256: 'abc',
        updatedAt: now,
      );
      expect(updated.remoteRelativePath, 'documents/2026/doc.pdf');
      expect(updated.localPath, '/tmp/doc.pdf');
      expect(updated.peerId, 'peer-1');
      expect(updated.sha256, 'abc');
      // copyWith без remoteRelativePath сохраняет прежнее значение.
      expect(
        updated.copyWith(receivedBytes: 50).remoteRelativePath,
        'documents/2026/doc.pdf',
      );
      expect(base.remoteRelativePath, isEmpty);

      final db = AppDatabase(NativeDatabase.memory());
      try {
        await db.upsertTransferHistory(
          TransferHistoryCompanion.insert(
            id: 'rec-1',
            peerId: const Value('peer-1'),
            peerName: const Value('Phone'),
            fileName: const Value('doc.pdf'),
            category: const Value('documents'),
            incoming: const Value(true),
            status: const Value('failed'),
            sha256: const Value('abc'),
            localPath: const Value('/tmp/doc.pdf'),
            remoteRelativePath: const Value('documents/2026/doc.pdf'),
            startedAt: now,
            updatedAt: now,
          ),
        );
        // Старый формат без явной колонки получает пустое значение по умолчанию.
        await db.upsertTransferHistory(
          TransferHistoryCompanion.insert(
            id: 'rec-old',
            startedAt: now,
            updatedAt: now.add(const Duration(seconds: 1)),
          ),
        );
        final rows = await db.getTransferHistory();
        final saved = rows.firstWhere((row) => row.id == 'rec-1');
        expect(saved.remoteRelativePath, 'documents/2026/doc.pdf');
        expect(saved.localPath, '/tmp/doc.pdf');
        expect(saved.peerId, 'peer-1');
        expect(
          rows.firstWhere((row) => row.id == 'rec-old').remoteRelativePath,
          isEmpty,
        );
      } finally {
        await db.close();
      }
    });
  });

  group('SyncEngine: история, очередь и retryTransfer', () {
    test(
      'загрузка remoteRelativePath, false-кейсы retry и per-peer очередь',
      () async {
        final link = await _openLoopback();
        SyncEngine? engine;
        try {
          final base = DateTime.utc(2026, 12, 23, 9);
          await link.dbB.upsertTransferHistory(
            _historyEntry(
              id: 'done-1',
              status: 'completed',
              updatedAt: base,
              peerId: 'peer-1',
              fileName: 'done.pdf',
              localPath: '/tmp/done.pdf',
              remoteRelativePath: 'documents/done.pdf',
              sha256: 'sha-done',
            ),
          );
          await link.dbB.upsertTransferHistory(
            _historyEntry(
              id: 'active-2',
              status: 'active',
              updatedAt: base.add(const Duration(minutes: 2)),
              peerId: 'peer-2',
              fileName: 'active.jpg',
              localPath: '/tmp/active.jpg',
              remoteRelativePath: 'photos/active.jpg',
              sha256: 'sha-active',
              receivedBytes: 50,
              totalBytes: 200,
            ),
          );
          await link.dbB.upsertTransferHistory(
            _historyEntry(
              id: 'failed-empty-peer',
              status: 'failed',
              updatedAt: base.add(const Duration(minutes: 1)),
              peerId: '',
              fileName: 'failed.bin',
              error: 'сбой',
            ),
          );
          await link.dbB.upsertTransferHistory(
            _historyEntry(
              id: 'cancelled-empty-peer',
              status: 'cancelled',
              updatedAt: base.add(const Duration(minutes: 3)),
              peerId: '',
              fileName: 'cancelled.bin',
            ),
          );

          final scanner = FileScanner(
            db: link.dbB,
            crypto: link.cryptoB,
            isAndroidOverride: false,
            isWindowsOverride: true,
          );
          final discovery = DiscoveryService(
            db: link.dbB,
            crypto: link.cryptoB,
            localName: 'Phone',
            localPlatform: 'android',
            port: await _freePort(),
          );
          final clientB = TransportClient(
            crypto: link.cryptoB,
            localName: 'Phone',
            localPlatform: 'android',
            lookupPairedPeer: (deviceId) =>
                lookupPairedPeer(link.dbB, deviceId),
          );
          engine = SyncEngine(
            db: link.dbB,
            crypto: link.cryptoB,
            scanner: scanner,
            server: link.server,
            client: clientB,
            discovery: discovery,
            localName: 'Phone',
            localPlatform: 'android',
            localIsPcOverride: true,
          );
          await engine.initialize();

          final done = engine.transfers.firstWhere(
            (item) => item.id == 'done-1',
          );
          expect(done.remoteRelativePath, 'documents/done.pdf');
          final active = engine.transfers.firstWhere(
            (item) => item.id == 'active-2',
          );
          expect(active.status, TransferRecordStatus.failed);
          expect(active.remoteRelativePath, 'photos/active.jpg');

          // Прерванная active-запись пересохраняется в БД как failed с тем же
          // удалённым путём.
          await _waitUntil(() async {
            final rows = await link.dbB.getTransferHistory();
            return rows.any(
              (row) =>
                  row.id == 'active-2' &&
                  row.status == 'failed' &&
                  row.remoteRelativePath == 'photos/active.jpg',
            );
          });

          // Ложные кейсы повтора: нет записи, завершена, нет peerId/активного
          // статуса — точечная передача/сеть не запускаются.
          expect(await engine.retryTransfer('missing-id'), isFalse);
          expect(await engine.retryTransfer('done-1'), isFalse);
          expect(await engine.retryTransfer('failed-empty-peer'), isFalse);
          expect(await engine.retryTransfer('cancelled-empty-peer'), isFalse);
          await link.dbB.upsertTransferHistory(
            _historyEntry(
              id: 'db-active-row',
              status: 'active',
              updatedAt: base.add(const Duration(minutes: 4)),
              peerId: 'peer-3',
              remoteRelativePath: 'documents/active.pdf',
              sha256: 'sha-db-active',
            ),
          );
          expect(await engine.retryTransfer('db-active-row'), isFalse);

          // Per-peer очередь: счётчик, очистка и обработка только своего пира.
          final queueA = await engine.enqueueRemoteOperation(
            peerId: 'peer-a',
            type: 'mkdir',
            payload: <String, dynamic>{'folder': 'documents', 'name': 'A'},
          );
          final queueB = await engine.enqueueRemoteOperation(
            peerId: 'peer-b',
            type: 'mkdir',
            payload: <String, dynamic>{'folder': 'documents', 'name': 'B'},
          );
          expect(queueA, greaterThan(0));
          expect(queueB, greaterThan(0));
          expect(await engine.pendingRemoteQueueCount(), 2);
          expect(await engine.pendingRemoteQueueCount(peerId: 'peer-a'), 1);
          expect(await engine.pendingRemoteQueueCount(peerId: 'peer-b'), 1);
          expect(await engine.pendingRemoteQueueCount(peerId: 'peer-x'), 0);

          // Для peer-a нет pending-операций (обе ещё не выполнялись, но одна
          // удаляется ниже) — processRemoteQueue не трогает записи peer-b.
          await engine.clearRemoteQueue(peerId: 'peer-a');
          expect(await engine.pendingRemoteQueueCount(peerId: 'peer-a'), 0);
          expect(await engine.pendingRemoteQueueCount(peerId: 'peer-b'), 1);
          expect(await engine.pendingRemoteQueueCount(), 1);
          expect(await engine.processRemoteQueue(peerId: 'peer-a'), 0);
          expect(await engine.pendingRemoteQueueCount(peerId: 'peer-b'), 1);

          await engine.clearRemoteQueue();
          expect(await engine.pendingRemoteQueueCount(), 0);
        } finally {
          if (engine != null) {
            await engine.dispose();
          }
          await link.close();
        }
      },
    );
  });

  group('Backpressure паузы', () {
    Future<void> sendManualChunk(
      SecureConnection connection,
      String transferId,
      int index,
      int totalChunks,
      List<int> bytes,
      String sha,
      int totalSize,
      int offset,
    ) {
      return connection.sendChunkFrame(<String, dynamic>{
        'transferId': transferId,
        'index': index,
        'offset': offset,
        'length': bytes.length,
        'totalChunks': totalChunks,
        'sha256': sha,
        'totalSize': totalSize,
        'category': 'documents',
        'fileName': 'manual.bin',
      }, bytes);
    }

    test(
      'FileTransferReceiver: переполнение буфера паузы завершает приём ошибкой',
      () async {
        final originalLimit = FileTransferReceiver.maxPausedBufferBytes;
        final tempDir = await Directory.systemTemp.createTemp('lansync_bp_rx_');
        final link = await _openLoopback();
        try {
          FileTransferReceiver.maxPausedBufferBytes = 1024;
          const chunkSize = 64 * 1024;
          final random = Random(11);
          final payload = List<int>.generate(
            256 * 1024,
            (_) => random.nextInt(256),
          );
          final sha = link.cryptoB.sha256Bytes(payload);
          final totalChunks = (payload.length + chunkSize - 1) ~/ chunkSize;
          final firstChunkSent = Completer<void>();
          final senderFinished = Completer<void>();
          link.serverConn.registerMethodHandler('file_pull', (params) async {
            final transferId = '${params['transferId']}';
            try {
              for (var index = 0; index < totalChunks; index++) {
                final offset = index * chunkSize;
                final end = offset + chunkSize > payload.length
                    ? payload.length
                    : offset + chunkSize;
                final chunk = payload.sublist(offset, end);
                await sendManualChunk(
                  link.serverConn,
                  transferId,
                  index,
                  totalChunks,
                  chunk,
                  sha,
                  payload.length,
                  offset,
                );
                if (index == 0 && !firstChunkSent.isCompleted) {
                  firstChunkSent.complete();
                }
                // Задержка, чтобы тест успел поставить приём на паузу до
                // отправки следующего кадра (тогда буфер паузы переполнится).
                await Future<void>.delayed(const Duration(milliseconds: 30));
              }
              return <String, dynamic>{
                'ok': true,
                'sha256': sha,
                'size': payload.length,
                'totalChunks': totalChunks,
                'startOffset': 0,
              };
            } finally {
              if (!senderFinished.isCompleted) {
                senderFinished.complete();
              }
            }
          });

          final control = TransferControl(transferId: 'bp-rx');
          final target = p.join(tempDir.path, 'bp_rx.bin');
          Object? receiveError;
          final receiveFuture = FileTransferReceiver.receive(
            connection: link.clientConn,
            crypto: link.cryptoA,
            transferId: 'bp-rx',
            remoteRelativePath: 'documents/big.bin',
            category: FileCategory.documents,
            expectedSha256: sha,
            expectedSize: payload.length,
            targetAbsolutePath: target,
            chunkSize: chunkSize,
            allowDelta: false,
            compress: false,
            control: control,
          );
          final guarded = receiveFuture.then<void>(
            (_) {},
            onError: (Object error) {
              receiveError = error;
            },
          );
          await firstChunkSent.future.timeout(const Duration(seconds: 5));
          control.pause();
          await guarded.timeout(const Duration(seconds: 5));
          expect(receiveError, isA<FileTransferException>());
          expect(
            (receiveError! as FileTransferException).message,
            contains('Буфер паузы переполнен'),
          );
          expect(await File(target).exists(), isFalse);
          await senderFinished.future.timeout(
            const Duration(seconds: 5),
            onTimeout: () {},
          );
        } finally {
          FileTransferReceiver.maxPausedBufferBytes = originalLimit;
          await link.close();
          await tempDir.delete(recursive: true);
        }
      },
    );

    test(
      'FilePushReceiver: переполнение буфера паузы завершает приём ошибкой',
      () async {
        final originalLimit = FilePushReceiver.maxPauseBufferBytes;
        final tempDir = await Directory.systemTemp.createTemp(
          'lansync_bp_push_',
        );
        final link = await _openLoopback();
        try {
          FilePushReceiver.maxPauseBufferBytes = 1024;
          final payload = List<int>.generate(2048, (i) => i % 251);
          const sha = 'sha-bp-push';
          final target = p.join(tempDir.path, 'bp_push.bin');
          final control = TransferControl(transferId: 'bp-push');
          control.pause();
          Object? receiveError;
          final receiveFuture = FilePushReceiver.receive(
            connection: link.clientConn,
            crypto: link.cryptoA,
            transferId: 'bp-push',
            expectedSha256: sha,
            expectedSize: payload.length,
            targetAbsolutePath: target,
            control: control,
          );
          final guarded = receiveFuture.then<void>(
            (_) {},
            onError: (Object error) {
              receiveError = error;
            },
          );
          // Подписка создаётся синхронно; кадр приходит уже на паузе и
          // превышает лимит буфера паузы.
          await sendManualChunk(
            link.serverConn,
            'bp-push',
            0,
            1,
            payload,
            sha,
            payload.length,
            0,
          );
          await guarded.timeout(const Duration(seconds: 5));
          expect(receiveError, isA<FileTransferException>());
          expect(
            (receiveError! as FileTransferException).message,
            contains('Буфер паузы переполнен'),
          );
          expect(await File(target).exists(), isFalse);
          expect(await File('$target.part').exists(), isFalse);
        } finally {
          FilePushReceiver.maxPauseBufferBytes = originalLimit;
          await link.close();
          await tempDir.delete(recursive: true);
        }
      },
    );

    test(
      'FilePushReceiver: пауза и возобновление обрабатывают очередь',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'lansync_push_resume_',
        );
        final link = await _openLoopback();
        try {
          const chunkSize = 64 * 1024;
          final random = Random(33);
          final payload = List<int>.generate(
            chunkSize * 3,
            (_) => random.nextInt(256),
          );
          final sha = link.cryptoA.sha256Bytes(payload);
          final target = p.join(tempDir.path, 'resume_target.bin');
          final control = TransferControl(transferId: 'push-resume');
          var completed = false;
          Object? receiveError;
          final receiveFuture = FilePushReceiver.receive(
            connection: link.clientConn,
            crypto: link.cryptoA,
            transferId: 'push-resume',
            expectedSha256: sha,
            expectedSize: payload.length,
            targetAbsolutePath: target,
            control: control,
          );
          final guarded = receiveFuture.then<void>(
            (_) {
              completed = true;
            },
            onError: (Object error) {
              receiveError = error;
            },
          );

          await sendManualChunk(
            link.serverConn,
            'push-resume',
            0,
            3,
            payload.sublist(0, chunkSize),
            sha,
            payload.length,
            0,
          );
          await Future<void>.delayed(const Duration(milliseconds: 30));
          expect(completed, isFalse);

          control.pause();
          await sendManualChunk(
            link.serverConn,
            'push-resume',
            1,
            3,
            payload.sublist(chunkSize, chunkSize * 2),
            sha,
            payload.length,
            chunkSize,
          );
          await sendManualChunk(
            link.serverConn,
            'push-resume',
            2,
            3,
            payload.sublist(chunkSize * 2, chunkSize * 3),
            sha,
            payload.length,
            chunkSize * 2,
          );
          await Future<void>.delayed(const Duration(milliseconds: 120));
          expect(completed, isFalse);
          expect(receiveError, isNull);

          control.resume();
          await guarded.timeout(const Duration(seconds: 5));
          expect(receiveError, isNull);
          expect(completed, isTrue);
          expect(await File(target).readAsBytes(), equals(payload));
        } finally {
          await link.close();
          await tempDir.delete(recursive: true);
        }
      },
    );
  });
}
