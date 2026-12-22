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
    startedAt: Value(updatedAt.subtract(const Duration(seconds: 5))),
    updatedAt: Value(updatedAt),
  );
}

Future<void> _waitUntil(
  Future<bool> Function() condition, {
  Duration timeout = const Duration(seconds: 3),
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

  group('TransferControl', () {
    test(
      'pause блокирует waitIfPaused до resume, resume без паузы безопасен',
      () async {
        final control = TransferControl(transferId: 't1');
        control.resume();
        expect(control.isPaused, isFalse);
        expect(control.isCancelled, isFalse);
        control.pause();
        expect(control.isPaused, isTrue);
        var completed = false;
        final waiting = control.waitIfPaused().then((_) {
          completed = true;
        });
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(completed, isFalse);
        control.resume();
        await waiting.timeout(const Duration(seconds: 2));
        expect(completed, isTrue);
        expect(control.isPaused, isFalse);
      },
    );

    test('cancel во время паузы завершает waitIfPaused ошибкой', () async {
      final control = TransferControl(transferId: 't2');
      control.pause();
      Object? waitError;
      final waiting = control.waitIfPaused().then<void>(
        (_) {},
        onError: (Object error) {
          waitError = error;
        },
      );
      control.cancel();
      await waiting.timeout(const Duration(seconds: 2));
      expect(control.isCancelled, isTrue);
      expect(control.isPaused, isFalse);
      expect(waitError, isA<FileTransferException>());
      expect(
        (waitError! as FileTransferException).message,
        contains('отменена'),
      );
      expect(
        () => control.throwIfCancelled(),
        throwsA(isA<FileTransferException>()),
      );
      await expectLater(
        control.waitIfPaused(),
        throwsA(isA<FileTransferException>()),
      );
    });
  });

  group('TransferRecord', () {
    test('новые поля и copyWith', () {
      final now = DateTime.utc(2026, 12, 22, 10);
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
        status: TransferRecordStatus.active,
      );
      expect(base.paused, isFalse);
      expect(base.localPath, isEmpty);
      expect(base.peerId, isEmpty);
      expect(base.sha256, isEmpty);
      final updated = base.copyWith(
        paused: true,
        localPath: '/tmp/doc.pdf',
        peerId: 'peer-9',
        sha256: 'abc123',
        updatedAt: now,
      );
      expect(updated.paused, isTrue);
      expect(updated.localPath, '/tmp/doc.pdf');
      expect(updated.peerId, 'peer-9');
      expect(updated.sha256, 'abc123');
      expect(updated.error, isNull);
    });
  });

  group('История передач (БД)', () {
    test('upsert, сортировка, limit и prune', () async {
      final db = AppDatabase(NativeDatabase.memory());
      try {
        final base = DateTime.utc(2026, 12, 22, 10);
        await db.upsertTransferHistory(
          _historyEntry(id: 'a', status: 'completed', updatedAt: base),
        );
        await db.upsertTransferHistory(
          _historyEntry(
            id: 'b',
            status: 'failed',
            updatedAt: base.add(const Duration(seconds: 10)),
            error: 'сбой',
          ),
        );
        await db.upsertTransferHistory(
          _historyEntry(
            id: 'c',
            status: 'cancelled',
            updatedAt: base.add(const Duration(seconds: 20)),
          ),
        );
        final all = await db.getTransferHistory();
        expect(all.map((row) => row.id).toList(), <String>['c', 'b', 'a']);
        expect(all[1].error, 'сбой');
        final limited = await db.getTransferHistory(limit: 2);
        expect(limited.map((row) => row.id).toList(), <String>['c', 'b']);

        await db.pruneTransferHistory(keep: 2);
        final afterPrune = await db.getTransferHistory();
        expect(afterPrune.map((row) => row.id).toList(), <String>['c', 'b']);
        await db.pruneTransferHistory(keep: 5);
        expect((await db.getTransferHistory()).length, 2);
        await db.pruneTransferHistory(keep: 0);
        expect(await db.getTransferHistory(), isEmpty);
      } finally {
        await db.close();
      }
    });

    test('clearFinishedTransferHistory и clearTransferHistory', () async {
      final db = AppDatabase(NativeDatabase.memory());
      try {
        final base = DateTime.utc(2026, 12, 22, 11);
        final statuses = <String>['active', 'completed', 'failed', 'cancelled'];
        for (var i = 0; i < statuses.length; i++) {
          await db.upsertTransferHistory(
            _historyEntry(
              id: 'row-$i',
              status: statuses[i],
              updatedAt: base.add(Duration(seconds: i)),
            ),
          );
        }
        final removed = await db.clearFinishedTransferHistory();
        expect(removed, 3);
        final remaining = await db.getTransferHistory();
        expect(remaining.length, 1);
        expect(remaining.single.id, 'row-0');
        expect(remaining.single.status, 'active');

        await db.clearTransferHistory();
        expect(await db.getTransferHistory(), isEmpty);
      } finally {
        await db.close();
      }
    });

    test('renamePairedDevice и setPairedDeviceLastSync', () async {
      final db = AppDatabase(NativeDatabase.memory());
      try {
        final device = await db.upsertPairedDevice(
          name: 'Старое имя',
          platform: 'android',
          publicKey: 'public-key-1',
        );
        expect(device.lastSyncAt, isNull);
        await db.renamePairedDevice(device.id, '  Новое имя  ');
        var rows = await db.getPairedDevices();
        expect(rows.single.name, 'Новое имя');
        await db.renamePairedDevice(device.id, '   ');
        rows = await db.getPairedDevices();
        expect(rows.single.name, 'Новое имя');

        final syncAt = DateTime.utc(2026, 12, 22, 12, 30, 15);
        await db.setPairedDeviceLastSync(device.id, syncAt);
        rows = await db.getPairedDevices();
        expect(rows.single.lastSyncAt?.toUtc(), syncAt);
      } finally {
        await db.close();
      }
    });
  });

  group('Транспорт: pause/cancel', () {
    test(
      'FileTransferSender/Receiver: пауза до старта и во время передачи',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('lansync_pause_');
        final link = await _openLoopback();
        try {
          const chunkSize = 64 * 1024;
          final random = Random(42);
          final payload = List<int>.generate(
            900 * 1024,
            (_) => random.nextInt(256),
          );
          final sourceFile = File(p.join(tempDir.path, 'source.bin'));
          await sourceFile.writeAsBytes(payload);
          final sha = await link.cryptoB.sha256File(sourceFile.path);
          TransferControl? control;
          var pauseOnce = false;
          var allowPause = false;
          link.serverConn.registerMethodHandler('file_pull', (params) async {
            return FileTransferSender.sendFile(
              connection: link.serverConn,
              transferId: '${params['transferId']}',
              file: sourceFile,
              remoteRelativePath: '${params['relativePath']}',
              category: fileCategoryFromWire('${params['category']}'),
              sha256: sha,
              size: payload.length,
              startOffset: (params['offset'] as num?)?.toInt() ?? 0,
              chunkSize: chunkSize,
              compress: params['compress'] != false,
              control: control,
              onProgress: (sentBytes, totalBytes, chunkIndex) {
                if (allowPause &&
                    !pauseOnce &&
                    control != null &&
                    sentBytes > 0) {
                  pauseOnce = true;
                  control.pause();
                }
              },
            );
          });

          // 1) Пауза до начала передачи: запрос не должен стартовать до resume.
          final preControl = TransferControl(transferId: 'pause-before');
          preControl.pause();
          control = preControl;
          var preFinished = false;
          final preTarget = p.join(tempDir.path, 'target-before.bin');
          final preFuture =
              FileTransferReceiver.receive(
                connection: link.clientConn,
                crypto: link.cryptoA,
                transferId: 'pause-before',
                remoteRelativePath: 'documents/source.bin',
                category: FileCategory.documents,
                expectedSha256: sha,
                expectedSize: payload.length,
                targetAbsolutePath: preTarget,
                chunkSize: chunkSize,
                allowDelta: false,
                control: preControl,
              ).whenComplete(() {
                preFinished = true;
              });
          await Future<void>.delayed(const Duration(milliseconds: 60));
          expect(preFinished, isFalse);
          preControl.resume();
          final preResult = await preFuture.timeout(
            const Duration(seconds: 10),
          );
          expect(await File(preResult.path).readAsBytes(), equals(payload));

          // 2) Пауза во время передачи по прогрессу отправителя.
          final duringControl = TransferControl(transferId: 'pause-during');
          control = duringControl;
          allowPause = true;
          pauseOnce = false;
          var duringFinished = false;
          final duringTarget = p.join(tempDir.path, 'target-during.bin');
          final duringFuture =
              FileTransferReceiver.receive(
                connection: link.clientConn,
                crypto: link.cryptoA,
                transferId: 'pause-during',
                remoteRelativePath: 'documents/source.bin',
                category: FileCategory.documents,
                expectedSha256: sha,
                expectedSize: payload.length,
                targetAbsolutePath: duringTarget,
                chunkSize: chunkSize,
                allowDelta: false,
                control: duringControl,
              ).whenComplete(() {
                duringFinished = true;
              });
          await _waitUntil(() async => pauseOnce);
          expect(duringControl.isPaused, isTrue);
          await Future<void>.delayed(const Duration(milliseconds: 120));
          expect(duringFinished, isFalse);
          duringControl.resume();
          final duringResult = await duringFuture.timeout(
            const Duration(seconds: 10),
          );
          expect(await File(duringResult.path).readAsBytes(), equals(payload));
        } finally {
          await link.close();
          await tempDir.delete(recursive: true);
        }
      },
    );

    test(
      'FileTransferSender/Receiver: отмена завершает обе стороны ошибкой',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'lansync_cancel_',
        );
        final link = await _openLoopback();
        try {
          const chunkSize = 64 * 1024;
          final random = Random(77);
          final payload = List<int>.generate(
            900 * 1024,
            (_) => random.nextInt(256),
          );
          final sourceFile = File(p.join(tempDir.path, 'source.bin'));
          await sourceFile.writeAsBytes(payload);
          final sha = await link.cryptoB.sha256File(sourceFile.path);
          final control = TransferControl(transferId: 'cancel-mid');
          Object? senderError;
          link.serverConn.registerMethodHandler('file_pull', (params) async {
            try {
              return await FileTransferSender.sendFile(
                connection: link.serverConn,
                transferId: '${params['transferId']}',
                file: sourceFile,
                remoteRelativePath: '${params['relativePath']}',
                category: fileCategoryFromWire('${params['category']}'),
                sha256: sha,
                size: payload.length,
                startOffset: (params['offset'] as num?)?.toInt() ?? 0,
                chunkSize: chunkSize,
                compress: params['compress'] != false,
                control: control,
                onProgress: (sentBytes, totalBytes, chunkIndex) {
                  if (!control.isCancelled && sentBytes > 0) {
                    control.cancel();
                  }
                },
              );
            } catch (error) {
              senderError = error;
              rethrow;
            }
          });

          final target = p.join(tempDir.path, 'target-cancel.bin');
          Object? receiverError;
          try {
            await FileTransferReceiver.receive(
              connection: link.clientConn,
              crypto: link.cryptoA,
              transferId: 'cancel-mid',
              remoteRelativePath: 'documents/source.bin',
              category: FileCategory.documents,
              expectedSha256: sha,
              expectedSize: payload.length,
              targetAbsolutePath: target,
              chunkSize: chunkSize,
              allowDelta: false,
              control: control,
            );
          } catch (error) {
            receiverError = error;
          }
          expect(control.isCancelled, isTrue);
          expect(receiverError, isA<FileTransferException>());
          expect(
            (receiverError! as FileTransferException).message,
            contains('отменена'),
          );
          await _waitUntil(() async => senderError != null);
          expect(senderError, isA<FileTransferException>());
          expect(
            (senderError! as FileTransferException).message,
            contains('отменена'),
          );
          expect(await File(target).exists(), isFalse);
          // Незавершённый .part остаётся для докачки.
          expect(await File('$target.part').exists(), isTrue);
        } finally {
          await link.close();
          await tempDir.delete(recursive: true);
        }
      },
    );

    test('FilePushReceiver: пауза и отмена по TransferControl', () async {
      final tempDir = await Directory.systemTemp.createTemp('lansync_push_');
      final link = await _openLoopback();
      try {
        const chunkSize = 64 * 1024;
        final random = Random(99);
        final payload = List<int>.generate(
          500 * 1024,
          (_) => random.nextInt(256),
        );
        final sourceFile = File(p.join(tempDir.path, 'push.bin'));
        await sourceFile.writeAsBytes(payload);
        final sha = await link.cryptoB.sha256File(sourceFile.path);

        // Отмена во время push-приёма.
        final control = TransferControl(transferId: 'push-cancel');
        final target = p.join(tempDir.path, 'pushed.bin');
        final receiverFuture = FilePushReceiver.receive(
          connection: link.clientConn,
          crypto: link.cryptoA,
          transferId: 'push-cancel',
          expectedSha256: sha,
          expectedSize: payload.length,
          targetAbsolutePath: target,
          control: control,
        );
        Object? receiverError;
        final guarded = receiverFuture.then<void>(
          (_) {},
          onError: (Object error) {
            receiverError = error;
          },
        );
        Object? senderError;
        try {
          await FileTransferSender.sendFile(
            connection: link.serverConn,
            transferId: 'push-cancel',
            file: sourceFile,
            remoteRelativePath: 'pushed.bin',
            category: FileCategory.documents,
            sha256: sha,
            size: payload.length,
            chunkSize: chunkSize,
            control: control,
            onProgress: (sentBytes, totalBytes, chunkIndex) {
              if (!control.isCancelled && sentBytes > 0) {
                control.cancel();
              }
            },
          );
        } catch (error) {
          senderError = error;
        }
        await guarded.timeout(const Duration(seconds: 5));
        expect(senderError, isA<FileTransferException>());
        expect(receiverError, isA<FileTransferException>());
        expect(
          (receiverError! as FileTransferException).message,
          contains('отменена'),
        );
        expect(await File(target).exists(), isFalse);
      } finally {
        await link.close();
        await tempDir.delete(recursive: true);
      }
    });
  });

  group('SyncEngine: история и управление передачами', () {
    test('initialize загружает историю, active становится failed', () async {
      final link = await _openLoopback();
      SyncEngine? engine;
      try {
        final base = DateTime.utc(2026, 12, 22, 9);
        await link.dbB.upsertTransferHistory(
          _historyEntry(
            id: 'done-1',
            status: 'completed',
            updatedAt: base,
            peerId: 'peer-1',
            fileName: 'done.bin',
            localPath: '/tmp/done.bin',
            sha256: 'sha-done',
          ),
        );
        await link.dbB.upsertTransferHistory(
          _historyEntry(
            id: 'active-2',
            status: 'active',
            updatedAt: base.add(const Duration(minutes: 2)),
            peerId: 'peer-2',
            fileName: 'active.bin',
            localPath: '/tmp/active.bin',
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
          lookupPairedPeer: (deviceId) => lookupPairedPeer(link.dbB, deviceId),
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

        final transfers = engine.transfers;
        expect(transfers.length, 3);
        // Новые первыми: active-2 (2 мин), failed-empty-peer (1 мин), done-1.
        expect(transfers.map((item) => item.id).toList(), <String>[
          'active-2',
          'failed-empty-peer',
          'done-1',
        ]);
        final interrupted = transfers.first;
        expect(interrupted.status, TransferRecordStatus.failed);
        expect(interrupted.error, contains('перезапуском приложения'));
        expect(interrupted.peerId, 'peer-2');
        expect(interrupted.localPath, '/tmp/active.bin');
        expect(interrupted.sha256, 'sha-active');
        expect(interrupted.receivedBytes, 50);
        expect(interrupted.totalBytes, 200);
        expect(interrupted.paused, isFalse);
        expect(transfers[2].status, TransferRecordStatus.completed);
        expect(transfers[2].error, isNull);

        // Прерванная запись сохраняется в БД как failed.
        await _waitUntil(() async {
          final rows = await link.dbB.getTransferHistory();
          return rows.any(
            (row) => row.id == 'active-2' && row.status == 'failed',
          );
        });

        // Заведомо ложные кейсы retryTransfer.
        expect(await engine.retryTransfer('missing-id'), isFalse);
        expect(await engine.retryTransfer('done-1'), isFalse);
        expect(await engine.retryTransfer('failed-empty-peer'), isFalse);

        // Пауза/возобновление/отмена без активного control возвращают false.
        expect(await engine.pauseTransfer('done-1'), isFalse);
        expect(await engine.resumeTransfer('done-1'), isFalse);
        expect(await engine.cancelTransfer('done-1'), isFalse);

        final removed = await engine.clearFinishedTransfers();
        expect(removed, 3);
        expect(engine.transfers, isEmpty);
        expect(await link.dbB.getTransferHistory(), isEmpty);

        // clearTransferHistory очищает и БД, и список.
        await link.dbB.upsertTransferHistory(
          _historyEntry(
            id: 'row-x',
            status: 'completed',
            updatedAt: base.add(const Duration(minutes: 5)),
          ),
        );
        await engine.clearTransferHistory();
        expect(engine.transfers, isEmpty);
        expect(await link.dbB.getTransferHistory(), isEmpty);
      } finally {
        if (engine != null) {
          await engine.dispose();
        }
        await link.close();
      }
    });
  });
}
