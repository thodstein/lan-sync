import 'dart:async';
import 'dart:io';
import 'dart:math' show Random;

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart' hide EnginePhase;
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

/// Компактный loopback из двух SecureConnection для транспортных тестов.
class _OpenLink {
  _OpenLink({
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

Future<_OpenLink> _openLoopback() async {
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
    return _OpenLink(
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

typedef _PeerConnectionSetup = void Function(SecureConnection connection);

/// Стенд «ПК-движок подключается к телефону-серверу» с управляемыми
/// обработчиками на стороне телефона и переподключением при повторном syncNow.
class _ResilienceEnv {
  _ResilienceEnv._({
    required this.tempDir,
    required this.rootPc,
    required this.dbPc,
    required this.dbPhone,
    required this.cryptoPc,
    required this.cryptoPhone,
    required this.idPc,
    required this.idPhone,
    required this.portPhone,
    required this.phoneServer,
    required this.pcServer,
    required this.engine,
    required this.peerConnections,
  });

  final Directory tempDir;
  final Directory rootPc;
  final AppDatabase dbPc;
  final AppDatabase dbPhone;
  final CryptoService cryptoPc;
  final CryptoService cryptoPhone;
  final DeviceIdentity idPc;
  final DeviceIdentity idPhone;
  final int portPhone;
  final TransportServer phoneServer;
  final TransportServer pcServer;
  final SyncEngine engine;
  final List<SecureConnection> peerConnections;
  StreamSubscription<SecureConnection>? _peerSubscription;
  _PeerConnectionSetup? _peerSetup;

  set peerSetup(_PeerConnectionSetup? setup) {
    _peerSetup = setup;
  }

  static Future<_ResilienceEnv> create({
    DateTime Function()? clock,
    Duration transferIdleTimeout = const Duration(minutes: 5),
    Duration transferWatchdogInterval = const Duration(seconds: 15),
    Duration syncCycleIdleTimeout = const Duration(minutes: 15),
  }) async {
    final tempDir = await Directory.systemTemp.createTemp(
      'lansync_resilience_',
    );
    final rootPc = Directory(p.join(tempDir.path, 'root_pc'));
    await rootPc.create(recursive: true);
    final dbPc = AppDatabase(NativeDatabase.memory());
    final dbPhone = AppDatabase(NativeDatabase.memory());
    final cryptoPc = CryptoService(secretStore: InMemorySecretStore());
    final cryptoPhone = CryptoService(secretStore: InMemorySecretStore());
    final idPc = await cryptoPc.loadOrCreateIdentity();
    final idPhone = await cryptoPhone.loadOrCreateIdentity();
    await dbPc.setKv(KvKeys.rootFolderPath, rootPc.path);
    for (final category in FileCategory.values) {
      await dbPc.setCategoryRule(
        category,
        enabled: category == FileCategory.documents,
        direction: SyncDirection.bidirectional.name,
      );
    }
    final portPhone = await _freePort();
    final portPc = await _freePort();
    final phoneServer = TransportServer(
      crypto: cryptoPhone,
      localName: 'Phone',
      localPlatform: 'android',
      lookupPairedPeer: (deviceId) => lookupPairedPeer(dbPhone, deviceId),
      onPairChannel: (_) async {},
      port: portPhone,
    );
    final pcServer = TransportServer(
      crypto: cryptoPc,
      localName: 'PC',
      localPlatform: 'windows',
      lookupPairedPeer: (deviceId) => lookupPairedPeer(dbPc, deviceId),
      onPairChannel: (_) async {},
      port: portPc,
    );
    try {
      await dbPc.upsertPairedDevice(
        name: 'Phone',
        platform: 'android',
        publicKey: idPhone.ed25519PublicKeyBase64,
        lastIp: '127.0.0.1',
        port: portPhone,
      );
      await dbPhone.upsertPairedDevice(
        name: 'PC',
        platform: 'windows',
        publicKey: idPc.ed25519PublicKeyBase64,
        lastIp: '127.0.0.1',
        port: portPc,
      );
      await phoneServer.start();
      final scanner = FileScanner(
        db: dbPc,
        crypto: cryptoPc,
        isAndroidOverride: false,
        isWindowsOverride: true,
      );
      final discovery = DiscoveryService(
        db: dbPc,
        crypto: cryptoPc,
        localName: 'PC',
        localPlatform: 'windows',
        port: portPc,
      );
      final client = TransportClient(
        crypto: cryptoPc,
        localName: 'PC',
        localPlatform: 'windows',
        lookupPairedPeer: (deviceId) => lookupPairedPeer(dbPc, deviceId),
      );
      final engine = SyncEngine(
        db: dbPc,
        crypto: cryptoPc,
        scanner: scanner,
        server: pcServer,
        client: client,
        discovery: discovery,
        localName: 'PC',
        localPlatform: 'windows',
        localIsPcOverride: true,
        clock: clock,
        transferIdleTimeout: transferIdleTimeout,
        transferWatchdogInterval: transferWatchdogInterval,
        syncCycleIdleTimeout: syncCycleIdleTimeout,
      );
      final peerConnections = <SecureConnection>[];
      final env = _ResilienceEnv._(
        tempDir: tempDir,
        rootPc: rootPc,
        dbPc: dbPc,
        dbPhone: dbPhone,
        cryptoPc: cryptoPc,
        cryptoPhone: cryptoPhone,
        idPc: idPc,
        idPhone: idPhone,
        portPhone: portPhone,
        phoneServer: phoneServer,
        pcServer: pcServer,
        engine: engine,
        peerConnections: peerConnections,
      );
      env._peerSubscription = phoneServer.connections.listen((connection) {
        peerConnections.add(connection);
        env._peerSetup?.call(connection);
      });
      await engine.initialize();
      return env;
    } catch (error) {
      await phoneServer.dispose();
      await pcServer.dispose();
      await dbPc.close();
      await dbPhone.close();
      try {
        await tempDir.delete(recursive: true);
      } catch (_) {}
      rethrow;
    }
  }

  Future<void> dispose() async {
    try {
      await _peerSubscription?.cancel();
    } catch (_) {}
    _peerSubscription = null;
    try {
      await engine.dispose();
    } catch (_) {}
    for (final connection in peerConnections) {
      if (!connection.isClosed) {
        try {
          await connection.close();
        } catch (_) {}
      }
    }
    await phoneServer.dispose();
    await pcServer.dispose();
    await dbPc.close();
    await dbPhone.close();
    try {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    } catch (_) {}
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('TransferControl: причина отмены и тайм-аут', () {
    test('обычная отмена сохраняет сообщение «отменена»', () async {
      final control = TransferControl(transferId: 't-cancel');
      control.pause();
      final waiting = control.waitIfPaused();
      control.cancel();
      await expectLater(waiting, throwsA(isA<FileTransferException>()));
      expect(control.isCancelled, isTrue);
      expect(control.isTimedOut, isFalse);
      expect(control.cancelReason, isNull);
      expect(control.cancellationMessage, contains('отменена'));
    });

    test('cancel с reason/timedOut отдаёт причину таймаута', () async {
      final control = TransferControl(transferId: 't-timeout');
      control.pause();
      Object? error;
      final waiting = control.waitIfPaused().then<void>(
        (_) {},
        onError: (Object e) {
          error = e;
        },
      );
      control.cancel(
        reason: 'Таймаут передачи: нет прогресса 30 с',
        timedOut: true,
      );
      await waiting.timeout(const Duration(seconds: 2));
      expect(control.isCancelled, isTrue);
      expect(control.isTimedOut, isTrue);
      expect(control.isPaused, isFalse);
      expect(control.cancelReason, contains('Таймаут передачи'));
      expect(error, isA<FileTransferException>());
      expect(
        (error! as FileTransferException).message,
        contains('Таймаут передачи'),
      );
    });
  });

  group('FileTransferReceiver: idle-timeout и ошибки чанков', () {
    test('молчащий отправитель: таймаут, .part сохранён для докачки', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'lansync_res_idle_',
      );
      final link = await _openLoopback();
      try {
        final target = p.join(tempDir.path, 'idle_target.bin');
        link.serverConn.registerMethodHandler('file_pull', (params) async {
          await link.serverConn.done;
          return <String, dynamic>{'ok': false, 'error': 'Соединение закрыто'};
        });
        Object? error;
        final stopwatch = Stopwatch()..start();
        try {
          await FileTransferReceiver.receive(
            connection: link.clientConn,
            crypto: link.cryptoA,
            transferId: 'idle-rx',
            remoteRelativePath: 'documents/big.bin',
            category: FileCategory.documents,
            expectedSha256: 'a' * 64,
            expectedSize: 4096,
            targetAbsolutePath: target,
            allowDelta: false,
            idleTimeout: const Duration(milliseconds: 150),
          );
        } catch (e) {
          error = e;
        }
        expect(error, isA<FileTransferException>());
        expect(
          (error! as FileTransferException).message,
          contains('Таймаут приёма файла: нет данных'),
        );
        expect(stopwatch.elapsed, lessThan(const Duration(seconds: 3)));
        expect(await File(target).exists(), isFalse);
        expect(await File('$target.part').exists(), isTrue);
      } finally {
        await link.close();
        await tempDir.delete(recursive: true);
      }
    });

    test(
      'медленный, но активный отправитель не рвётся по idle-таймауту',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'lansync_res_slow_',
        );
        final link = await _openLoopback();
        try {
          const chunkSize = 16 * 1024;
          final random = Random(7);
          final payload = List<int>.generate(
            chunkSize * 5,
            (_) => random.nextInt(256),
          );
          final sha = link.cryptoB.sha256Bytes(payload);
          final totalChunks = (payload.length + chunkSize - 1) ~/ chunkSize;
          link.serverConn.registerMethodHandler('file_pull', (params) async {
            final transferId = '${params['transferId']}';
            for (var index = 0; index < totalChunks; index++) {
              final offset = index * chunkSize;
              final end = offset + chunkSize > payload.length
                  ? payload.length
                  : offset + chunkSize;
              final bytes = payload.sublist(offset, end);
              await link.serverConn.sendChunkFrame(<String, dynamic>{
                'transferId': transferId,
                'index': index,
                'offset': offset,
                'length': bytes.length,
                'totalChunks': totalChunks,
                'sha256': sha,
                'totalSize': payload.length,
                'category': 'documents',
                'fileName': 'slow.bin',
              }, bytes);
              await Future<void>.delayed(const Duration(milliseconds: 70));
            }
            return <String, dynamic>{
              'ok': true,
              'sha256': sha,
              'size': payload.length,
              'totalChunks': totalChunks,
              'startOffset': 0,
            };
          });
          final target = p.join(tempDir.path, 'slow_target.bin');
          final received = await FileTransferReceiver.receive(
            connection: link.clientConn,
            crypto: link.cryptoA,
            transferId: 'slow-rx',
            remoteRelativePath: 'documents/slow.bin',
            category: FileCategory.documents,
            expectedSha256: sha,
            expectedSize: payload.length,
            targetAbsolutePath: target,
            chunkSize: chunkSize,
            allowDelta: false,
            compress: false,
            idleTimeout: const Duration(milliseconds: 300),
          );
          expect(received.size, payload.length);
          expect(await File(received.path).readAsBytes(), equals(payload));
          expect(await File('$target.part').exists(), isFalse);
        } finally {
          await link.close();
          await tempDir.delete(recursive: true);
        }
      },
    );

    test(
      'пауза не считается idle-таймаутом, после resume приём завершается',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'lansync_res_pause_',
        );
        final link = await _openLoopback();
        try {
          const chunkSize = 8 * 1024;
          final payload = List<int>.generate(chunkSize * 2, (i) => i % 251);
          final sha = link.cryptoB.sha256Bytes(payload);
          final firstSent = Completer<void>();
          final sendRest = Completer<void>();
          link.serverConn.registerMethodHandler('file_pull', (params) async {
            final transferId = '${params['transferId']}';
            final first = payload.sublist(0, chunkSize);
            await link.serverConn.sendChunkFrame(<String, dynamic>{
              'transferId': transferId,
              'index': 0,
              'offset': 0,
              'length': first.length,
              'totalChunks': 2,
              'sha256': sha,
              'totalSize': payload.length,
              'category': 'documents',
              'fileName': 'pause.bin',
            }, first);
            if (!firstSent.isCompleted) {
              firstSent.complete();
            }
            await sendRest.future;
            final second = payload.sublist(chunkSize);
            await link.serverConn.sendChunkFrame(<String, dynamic>{
              'transferId': transferId,
              'index': 1,
              'offset': chunkSize,
              'length': second.length,
              'totalChunks': 2,
              'sha256': sha,
              'totalSize': payload.length,
              'category': 'documents',
              'fileName': 'pause.bin',
            }, second);
            return <String, dynamic>{
              'ok': true,
              'sha256': sha,
              'size': payload.length,
              'totalChunks': 2,
              'startOffset': 0,
            };
          });
          final control = TransferControl(transferId: 'pause-rx');
          final target = p.join(tempDir.path, 'pause_target.bin');
          var completed = false;
          Object? error;
          final receiverFuture = FileTransferReceiver.receive(
            connection: link.clientConn,
            crypto: link.cryptoA,
            transferId: 'pause-rx',
            remoteRelativePath: 'documents/pause.bin',
            category: FileCategory.documents,
            expectedSha256: sha,
            expectedSize: payload.length,
            targetAbsolutePath: target,
            chunkSize: chunkSize,
            allowDelta: false,
            compress: false,
            idleTimeout: const Duration(milliseconds: 300),
            control: control,
          );
          final guarded = receiverFuture.then<void>(
            (_) {
              completed = true;
            },
            onError: (Object e) {
              error = e;
            },
          );
          await firstSent.future.timeout(const Duration(seconds: 3));
          await Future<void>.delayed(const Duration(milliseconds: 80));
          control.pause();
          await Future<void>.delayed(const Duration(milliseconds: 600));
          expect(error, isNull);
          expect(completed, isFalse);
          sendRest.complete();
          await Future<void>.delayed(const Duration(milliseconds: 120));
          expect(error, isNull);
          expect(completed, isFalse);
          control.resume();
          await guarded.timeout(const Duration(seconds: 5));
          expect(error, isNull);
          expect(completed, isTrue);
          expect(await File(target).readAsBytes(), equals(payload));
        } finally {
          await link.close();
          await tempDir.delete(recursive: true);
        }
      },
    );

    test(
      'ошибочный чанк (смещение) завершает приём promptly без запроса-ответа',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'lansync_res_chunk_err_',
        );
        final link = await _openLoopback();
        try {
          final bytes = List<int>.generate(1024, (i) => i % 256);
          const sha = 'chunk-error-sha';
          link.serverConn.registerMethodHandler('file_pull', (params) async {
            await link.serverConn.sendChunkFrame(<String, dynamic>{
              'transferId': '${params['transferId']}',
              'index': 0,
              'offset': 128,
              'length': bytes.length,
              'totalChunks': 1,
              'sha256': sha,
              'totalSize': bytes.length,
              'category': 'documents',
              'fileName': 'bad.bin',
            }, bytes);
            await link.serverConn.done;
            return <String, dynamic>{'ok': false, 'error': 'closed'};
          });
          final target = p.join(tempDir.path, 'bad_target.bin');
          Object? error;
          final stopwatch = Stopwatch()..start();
          try {
            await FileTransferReceiver.receive(
              connection: link.clientConn,
              crypto: link.cryptoA,
              transferId: 'chunk-error-rx',
              remoteRelativePath: 'documents/bad.bin',
              category: FileCategory.documents,
              expectedSha256: sha,
              expectedSize: bytes.length,
              targetAbsolutePath: target,
              allowDelta: false,
              compress: false,
              idleTimeout: const Duration(seconds: 5),
            );
          } catch (e) {
            error = e;
          }
          expect(error, isA<FileTransferException>());
          expect(
            (error! as FileTransferException).message,
            contains('Неожиданное смещение чанка'),
          );
          expect(stopwatch.elapsed, lessThan(const Duration(seconds: 2)));
          expect(await File(target).exists(), isFalse);
          expect(await File('$target.part').exists(), isTrue);
        } finally {
          await link.close();
          await tempDir.delete(recursive: true);
        }
      },
    );
  });

  group('SecureConnection: backpressure исходящего буфера', () {
    Future<void> sendChunk(
      SecureConnection connection,
      String transferId,
      TransferControl? control,
    ) async {
      await connection.sendChunkFrame(
        <String, dynamic>{
          'transferId': transferId,
          'index': 0,
          'offset': 0,
          'length': 16,
          'totalChunks': 1,
          'sha256': 'bp-sha',
          'totalSize': 16,
          'category': 'documents',
          'fileName': 'bp.bin',
        },
        List<int>.generate(16, (i) => i),
        control: control,
      );
    }

    test(
      'ждёт снижения bufferedAmount, отменяется и падает по таймауту',
      () async {
        final link = await _openLoopback();
        try {
          link.clientConn.maxBufferedBytes = 1024;
          link.clientConn.backpressurePollInterval = const Duration(
            milliseconds: 10,
          );
          link.clientConn.backpressureTimeout = const Duration(
            milliseconds: 120,
          );
          var buffered = 4096;
          link.clientConn.bufferedAmountProvider = () => buffered;

          // 1) Таймаут ожидания слива буфера.
          Object? timeoutError;
          try {
            await sendChunk(link.clientConn, 'bp-timeout', null);
          } catch (e) {
            timeoutError = e;
          }
          expect(timeoutError, isA<FileTransferException>());
          expect(
            (timeoutError! as FileTransferException).message,
            contains('Таймаут отправки'),
          );

          // 2) Отмена передачи прерывает ожидание.
          link.clientConn.backpressureTimeout = const Duration(seconds: 5);
          final control = TransferControl(transferId: 'bp-cancel');
          Object? cancelError;
          var cancelSent = false;
          final cancelFuture = sendChunk(link.clientConn, 'bp-cancel', control)
              .then<void>(
                (_) {
                  cancelSent = true;
                },
                onError: (Object e) {
                  cancelError = e;
                },
              );
          await Future<void>.delayed(const Duration(milliseconds: 40));
          expect(cancelSent, isFalse);
          expect(cancelError, isNull);
          control.cancel(reason: 'Отмена теста backpressure');
          await cancelFuture.timeout(const Duration(seconds: 2));
          expect(cancelError, isA<FileTransferException>());
          expect(
            (cancelError! as FileTransferException).message,
            contains('Отмена теста backpressure'),
          );

          // 3) Буфер освободился — кадр уходит.
          buffered = 0;
          await sendChunk(
            link.clientConn,
            'bp-ok',
            TransferControl(transferId: 'bp-ok'),
          ).timeout(const Duration(seconds: 2));

          // 4) Закрытие соединения во время ожидания будит отправителя.
          buffered = 4096;
          final closingControl = TransferControl(transferId: 'bp-closed');
          Object? closedError;
          final closedFuture =
              sendChunk(
                link.clientConn,
                'bp-closed',
                closingControl,
              ).then<void>(
                (_) {},
                onError: (Object e) {
                  closedError = e;
                },
              );
          await Future<void>.delayed(const Duration(milliseconds: 40));
          await link.clientConn.close();
          await closedFuture.timeout(const Duration(seconds: 2));
          expect(closedError, isA<LanHandshakeException>());
        } finally {
          await link.close();
        }
      },
    );
  });

  group('SyncEngine: устойчивость цикла', () {
    test('пауза + cancelCurrentSync завершает цикл без resume, повторный syncNow работает', () async {
      final env = await _ResilienceEnv.create(
        transferWatchdogInterval: const Duration(hours: 1),
      );
      try {
        final manifestRequested = Completer<void>();
        var offerFile = true;
        env.peerSetup = (connection) {
          connection.registerMethodHandler('manifest_request', (params) async {
            if (!manifestRequested.isCompleted) {
              manifestRequested.complete();
            }
            final entries = <Map<String, dynamic>>[];
            if (offerFile) {
              env.engine.pause();
              entries.add(
                ManifestEntry(
                  relativePath: 'documents/paused.bin',
                  category: FileCategory.documents,
                  size: 64,
                  modifiedAt: DateTime.utc(2026, 12, 20),
                  sha256: 'b' * 64,
                ).toJson(),
              );
            }
            return <String, dynamic>{
              'deviceId': env.idPhone.deviceId,
              'deviceName': 'Phone',
              'devicePlatform': 'android',
              'entries': entries,
              'generatedAt': 0,
            };
          });
          connection.registerMethodHandler('file_pull', (params) async {
            return <String, dynamic>{
              'ok': false,
              'error': 'Не ожидалось в тесте паузы',
            };
          });
        };

        final syncFuture = env.engine.syncNow(
          manualHost: '127.0.0.1',
          manualPort: env.portPhone,
        );
        await manifestRequested.future.timeout(const Duration(seconds: 3));
        await _waitUntil(
          () async => env.engine.snapshot.phase == EnginePhase.syncing,
        );
        await Future<void>.delayed(const Duration(milliseconds: 120));
        expect(env.engine.isPaused, isTrue);
        expect(env.engine.isSyncing, isTrue);

        await env.engine.cancelCurrentSync();
        await syncFuture.timeout(const Duration(seconds: 5));
        expect(env.engine.snapshot.phase, EnginePhase.idle);
        expect(env.engine.isSyncing, isFalse);
        expect(env.engine.snapshot.paused, isTrue);
        expect(env.engine.snapshot.pauseReason, contains('отменена'));

        env.engine.resume();
        offerFile = false;
        await env.engine
            .syncNow(manualHost: '127.0.0.1', manualPort: env.portPhone)
            .timeout(const Duration(seconds: 5));
        expect(env.engine.snapshot.phase, EnginePhase.idle);
        expect(env.engine.snapshot.lastError, isNull);
        expect(env.engine.isSyncing, isFalse);
      } finally {
        await env.dispose();
      }
    });

    test(
      'dispose во время паузы завершает активный цикл и не оставляет worker',
      () async {
        final env = await _ResilienceEnv.create(
          transferWatchdogInterval: const Duration(hours: 1),
        );
        try {
          final manifestRequested = Completer<void>();
          env.peerSetup = (connection) {
            connection.registerMethodHandler('manifest_request', (
              params,
            ) async {
              if (!manifestRequested.isCompleted) {
                manifestRequested.complete();
              }
              env.engine.pause();
              return <String, dynamic>{
                'deviceId': env.idPhone.deviceId,
                'deviceName': 'Phone',
                'devicePlatform': 'android',
                'entries': <Map<String, dynamic>>[
                  ManifestEntry(
                    relativePath: 'documents/disposed.bin',
                    category: FileCategory.documents,
                    size: 32,
                    modifiedAt: DateTime.utc(2026, 12, 20),
                    sha256: 'd' * 64,
                  ).toJson(),
                ],
                'generatedAt': 0,
              };
            });
          };
          final syncFuture = env.engine.syncNow(
            manualHost: '127.0.0.1',
            manualPort: env.portPhone,
          );
          await manifestRequested.future.timeout(const Duration(seconds: 3));
          await _waitUntil(
            () async => env.engine.snapshot.phase == EnginePhase.syncing,
          );
          await Future<void>.delayed(const Duration(milliseconds: 100));
          expect(env.engine.isSyncing, isTrue);
          await env.engine.dispose().timeout(const Duration(seconds: 6));
          await syncFuture.timeout(const Duration(seconds: 5));
          expect(env.engine.isSyncing, isFalse);
        } finally {
          await env.dispose();
        }
      },
    );

    test(
      'watchdog передачи: зависший file_pull -> failed, лог, повторный syncNow',
      () async {
        var now = DateTime.utc(2026, 12, 26, 10);
        final env = await _ResilienceEnv.create(
          clock: () => now,
          transferIdleTimeout: const Duration(seconds: 30),
          transferWatchdogInterval: const Duration(hours: 1),
          syncCycleIdleTimeout: const Duration(hours: 1),
        );
        try {
          final filePullRequested = Completer<void>();
          var offerFile = true;
          env.peerSetup = (connection) {
            connection.registerMethodHandler('manifest_request', (
              params,
            ) async {
              return <String, dynamic>{
                'deviceId': env.idPhone.deviceId,
                'deviceName': 'Phone',
                'devicePlatform': 'android',
                'entries': <Map<String, dynamic>>[
                  if (offerFile)
                    ManifestEntry(
                      relativePath: 'documents/watchdog.bin',
                      category: FileCategory.documents,
                      size: 1024,
                      modifiedAt: DateTime.utc(2026, 12, 20),
                      sha256: 'c' * 64,
                    ).toJson(),
                ],
                'generatedAt': 0,
              };
            });
            connection.registerMethodHandler('file_pull', (params) async {
              if (!filePullRequested.isCompleted) {
                filePullRequested.complete();
              }
              await connection.done;
              return <String, dynamic>{
                'ok': false,
                'error': 'Соединение закрыто',
              };
            });
          };

          final syncFuture = env.engine.syncNow(
            manualHost: '127.0.0.1',
            manualPort: env.portPhone,
          );
          await filePullRequested.future.timeout(const Duration(seconds: 3));
          await _waitUntil(
            () async => env.engine.transfers.any(
              (item) =>
                  item.status == TransferRecordStatus.active &&
                  item.fileName == 'watchdog.bin',
            ),
          );
          final watchId = env.engine.transfers
              .firstWhere((item) => item.fileName == 'watchdog.bin')
              .id;
          expect(env.engine.snapshot.phase, EnginePhase.syncing);

          now = now.add(const Duration(seconds: 31));
          final tripped = await env.engine.runWatchdogCheck().timeout(
            const Duration(seconds: 2),
          );
          expect(tripped, isTrue);
          await syncFuture.timeout(const Duration(seconds: 5));

          expect(env.engine.isSyncing, isFalse);
          expect(env.engine.snapshot.phase, EnginePhase.error);
          expect(
            env.engine.snapshot.lastError,
            contains('Таймаут передачи: нет прогресса'),
          );
          expect(env.engine.snapshot.stalled, isTrue);
          expect(env.engine.snapshot.stallReason, contains('Таймаут передачи'));
          final failed = env.engine.transfers.firstWhere(
            (item) => item.id == watchId,
          );
          expect(failed.status, TransferRecordStatus.failed);
          expect(failed.error, contains('Таймаут передачи: нет прогресса'));

          final logs = await env.dbPc.getLogs(limit: 50);
          expect(
            logs.any(
              (entry) =>
                  entry.status == SyncLogStatus.error.name &&
                  entry.message.contains('Таймаут передачи: нет прогресса'),
            ),
            isTrue,
          );
          await _waitUntil(() async {
            final rows = await env.dbPc.getTransferHistory(limit: 50);
            return rows.any(
              (row) =>
                  row.id == watchId &&
                  row.status == 'failed' &&
                  (row.error ?? '').contains('Таймаут передачи'),
            );
          });

          offerFile = false;
          await env.engine
              .syncNow(manualHost: '127.0.0.1', manualPort: env.portPhone)
              .timeout(const Duration(seconds: 5));
          expect(env.engine.isSyncing, isFalse);
          expect(env.engine.snapshot.phase, EnginePhase.idle);
          expect(env.engine.snapshot.lastError, isNull);
          expect(env.engine.snapshot.stalled, isFalse);
          expect(env.engine.snapshot.stallReason, isNull);
        } finally {
          await env.dispose();
        }
      },
    );

    test('watchdog цикла: зависший manifest_request -> error, сброс _activeSync, повторный syncNow', () async {
      var now = DateTime.utc(2026, 12, 26, 11);
      final env = await _ResilienceEnv.create(
        clock: () => now,
        transferIdleTimeout: const Duration(hours: 1),
        transferWatchdogInterval: const Duration(hours: 1),
        syncCycleIdleTimeout: const Duration(seconds: 30),
      );
      try {
        final manifestArrived = Completer<void>();
        var hang = true;
        env.peerSetup = (connection) {
          connection.registerMethodHandler('manifest_request', (params) async {
            if (!manifestArrived.isCompleted) {
              manifestArrived.complete();
            }
            if (hang) {
              await connection.done;
              return <String, dynamic>{
                'ok': false,
                'error': 'Соединение закрыто',
              };
            }
            return <String, dynamic>{
              'deviceId': env.idPhone.deviceId,
              'deviceName': 'Phone',
              'devicePlatform': 'android',
              'entries': <Map<String, dynamic>>[],
              'generatedAt': 0,
            };
          });
        };

        final syncFuture = env.engine.syncNow(
          manualHost: '127.0.0.1',
          manualPort: env.portPhone,
        );
        await manifestArrived.future.timeout(const Duration(seconds: 3));
        now = now.add(const Duration(seconds: 31));
        final tripped = await env.engine.runWatchdogCheck().timeout(
          const Duration(seconds: 2),
        );
        expect(tripped, isTrue);
        await syncFuture.timeout(const Duration(seconds: 5));

        expect(env.engine.isSyncing, isFalse);
        expect(env.engine.snapshot.phase, EnginePhase.error);
        expect(
          env.engine.snapshot.lastError,
          contains('Таймаут синхронизации: нет прогресса'),
        );
        expect(env.engine.snapshot.stalled, isTrue);
        expect(
          env.engine.snapshot.stallReason,
          contains('Таймаут синхронизации'),
        );
        expect(env.engine.activeConnection, isNull);
        final logs = await env.dbPc.getLogs(limit: 50);
        expect(
          logs.any(
            (entry) =>
                entry.status == SyncLogStatus.error.name &&
                entry.message.contains('Таймаут синхронизации: нет прогресса'),
          ),
          isTrue,
        );

        hang = false;
        await env.engine
            .syncNow(manualHost: '127.0.0.1', manualPort: env.portPhone)
            .timeout(const Duration(seconds: 5));
        expect(env.engine.isSyncing, isFalse);
        expect(env.engine.snapshot.phase, EnginePhase.idle);
        expect(env.engine.snapshot.lastError, isNull);
      } finally {
        await env.dispose();
      }
    });

    test('_handleFilePull: отмена приёмника останавливает sender, соединение остаётся рабочим', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'lansync_res_pull_',
      );
      final link = await _openLoopback();
      SyncEngine? engine;
      try {
        final root = Directory(p.join(tempDir.path, 'root'));
        await root.create(recursive: true);
        await link.dbB.setKv(KvKeys.rootFolderPath, root.path);
        final file = File(p.join(root.path, 'documents', 'pull.bin'));
        await file.parent.create(recursive: true);
        final bytes = List<int>.generate(32 * 1024, (i) => i % 251);
        await file.writeAsBytes(bytes);
        final sha = link.cryptoB.sha256Bytes(bytes);
        await link.dbB.upsertIndexEntry(
          relativePath: 'documents/pull.bin',
          absolutePath: file.path,
          category: FileCategory.documents.name,
          size: bytes.length,
          modifiedAt: DateTime.utc(2026, 12, 22),
          sha256: sha,
          syncState: SyncFileState.synced.name,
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
          transferWatchdogInterval: const Duration(hours: 1),
        );
        await engine.initialize();

        // Заставляем sender ждать слива буфера, чтобы отмена приёмника
        // гарантированно пришла до завершения отправки.
        link.serverConn.maxBufferedBytes = 1024;
        link.serverConn.backpressurePollInterval = const Duration(
          milliseconds: 10,
        );
        link.serverConn.backpressureTimeout = const Duration(seconds: 10);
        final senderWaiting = Completer<void>();
        link.serverConn.bufferedAmountProvider = () {
          if (!senderWaiting.isCompleted) {
            senderWaiting.complete();
          }
          return 4096;
        };

        final control = TransferControl(transferId: 'pull-cancel');
        final firstTarget = p.join(tempDir.path, 'first.bin');
        Object? firstError;
        final firstReceive =
            FileTransferReceiver.receive(
              connection: link.clientConn,
              crypto: link.cryptoA,
              transferId: 'pull-cancel',
              remoteRelativePath: 'documents/pull.bin',
              category: FileCategory.documents,
              expectedSha256: sha,
              expectedSize: bytes.length,
              targetAbsolutePath: firstTarget,
              allowDelta: false,
              compress: false,
              idleTimeout: const Duration(seconds: 30),
              control: control,
            ).then<void>(
              (_) {},
              onError: (Object e) {
                firstError = e;
              },
            );
        await senderWaiting.future.timeout(const Duration(seconds: 3));
        await Future<void>.delayed(const Duration(milliseconds: 20));
        control.cancel();
        await firstReceive.timeout(const Duration(seconds: 5));
        expect(firstError, isA<FileTransferException>());
        expect(
          (firstError! as FileTransferException).message,
          contains('отменена'),
        );

        await _waitUntil(() async {
          final logs = await link.dbB.getLogs(limit: 50);
          return logs.any(
            (entry) =>
                entry.message.contains('Ошибка отдачи файла:') &&
                entry.message.contains('отмен'),
          );
        }, timeout: const Duration(seconds: 5));

        // Соединение не сломано: следующий pull проходит успешно.
        link.serverConn.maxBufferedBytes = 0;
        link.serverConn.bufferedAmountProvider = null;
        final secondTarget = p.join(tempDir.path, 'second.bin');
        final second = await FileTransferReceiver.receive(
          connection: link.clientConn,
          crypto: link.cryptoA,
          transferId: 'pull-ok',
          remoteRelativePath: 'documents/pull.bin',
          category: FileCategory.documents,
          expectedSha256: sha,
          expectedSize: bytes.length,
          targetAbsolutePath: secondTarget,
          allowDelta: false,
          compress: false,
          idleTimeout: const Duration(seconds: 5),
        ).timeout(const Duration(seconds: 5));
        expect(second.size, bytes.length);
        expect(await File(second.path).readAsBytes(), equals(bytes));
      } finally {
        await engine?.dispose();
        await link.close();
        await tempDir.delete(recursive: true);
      }
    });
  });

  group('SyncEngineSnapshot: новые поля', () {
    test('copyWith, равенство и значения по умолчанию', () {
      const base = SyncEngineSnapshot();
      expect(base.lastProgressAt, isNull);
      expect(base.stalled, isFalse);
      expect(base.stallReason, isNull);
      final now = DateTime.utc(2026, 12, 26, 12);
      final updated = base.copyWith(
        lastProgressAt: now,
        stalled: true,
        stallReason: 'Таймаут передачи: нет прогресса',
      );
      expect(updated.lastProgressAt, now);
      expect(updated.stalled, isTrue);
      expect(updated.stallReason, contains('Таймаут'));
      expect(updated == updated.copyWith(), isTrue);
      expect(updated == base, isFalse);
      expect(base == const SyncEngineSnapshot(), isTrue);
      final cleared = updated.copyWith(stalled: false, stallReason: null);
      expect(cleared.stalled, isFalse);
      expect(cleared.stallReason, isNull);
      expect(cleared.lastProgressAt, now);
    });
  });
}
