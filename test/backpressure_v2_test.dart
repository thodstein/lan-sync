import 'dart:io';
import 'dart:math' show Random;

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/models/enums.dart';
import 'package:lan_sync/network/transport/file_transfer.dart';
import 'package:lan_sync/network/transport/protocol.dart';
import 'package:lan_sync/network/transport/secure_connection.dart';
import 'package:lan_sync/network/transport/transport_client.dart';
import 'package:lan_sync/network/transport/transport_server.dart';
import 'package:path/path.dart' as p;

Future<void> _waitUntil(
  Future<bool> Function() condition, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final watch = Stopwatch()..start();
  while (!await condition()) {
    if (watch.elapsed > timeout) {
      fail('Условие не выполнено за $timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

class _FlowLink {
  _FlowLink({
    required this.server,
    required this.clientConn,
    required this.serverConn,
    required this.cryptoA,
    required this.close,
  });

  final TransportServer server;
  final SecureConnection clientConn;
  final SecureConnection serverConn;
  final CryptoService cryptoA;
  final Future<void> Function() close;
}

Future<_FlowLink> _openLink({
  bool serverFlowControl = true,
  bool clientFlowControl = true,
}) async {
  final cryptoA = CryptoService(secretStore: InMemorySecretStore());
  final cryptoB = CryptoService(secretStore: InMemorySecretStore());
  final idA = await cryptoA.loadOrCreateIdentity();
  final idB = await cryptoB.loadOrCreateIdentity();
  final server = TransportServer(
    crypto: cryptoB,
    localName: 'Phone',
    localPlatform: 'android',
    lookupPairedPeer: (deviceId) async {
      if (deviceId != idA.deviceId) {
        return null;
      }
      return PairedPeer(
        deviceId: idA.deviceId,
        name: 'PC',
        platform: 'windows',
        ed25519PublicKey: idA.ed25519PublicKey,
      );
    },
    onPairChannel: (_) async {},
    port: 0,
    flowControlEnabled: serverFlowControl,
  );
  await server.start();
  final port = server.boundPort;
  final client = TransportClient(
    crypto: cryptoA,
    localName: 'PC',
    localPlatform: 'windows',
    lookupPairedPeer: (deviceId) async {
      if (deviceId != idB.deviceId) {
        return null;
      }
      return PairedPeer(
        deviceId: idB.deviceId,
        name: 'Phone',
        platform: 'android',
        ed25519PublicKey: idB.ed25519PublicKey,
      );
    },
    flowControlEnabled: clientFlowControl,
  );
  final serverConnFuture = server.connections.first;
  final clientConn = await client.connect(
    host: '127.0.0.1',
    port: port,
    expectedDeviceId: idB.deviceId,
  );
  final serverConn = await serverConnFuture.timeout(const Duration(seconds: 5));
  return _FlowLink(
    server: server,
    clientConn: clientConn,
    serverConn: serverConn,
    cryptoA: cryptoA,
    close: () async {
      try {
        await clientConn.close();
      } catch (_) {}
      try {
        await serverConn.close();
      } catch (_) {}
      await server.dispose();
    },
  );
}

Map<String, dynamic> _chunkHeader(
  String transferId,
  int index,
  int offset,
  int length,
) {
  return <String, dynamic>{
    'transferId': transferId,
    'index': index,
    'offset': offset,
    'length': length,
    'totalChunks': 1,
    'sha256': '0' * 64,
    'totalSize': length,
    'category': 'documents',
    'fileName': 'flow.bin',
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('flow v2 согласуется в handshake и рекламирует capability', () async {
    final link = await _openLink();
    try {
      expect(link.clientConn.flowControlNegotiated, isTrue);
      expect(link.serverConn.flowControlNegotiated, isTrue);
      expect(
        link.clientConn.maxInFlightChunkBytes,
        SecureConnection.defaultMaxInFlightChunkBytes,
      );
      final metrics = link.clientConn.flowControlMetrics;
      expect(metrics['negotiated'], isTrue);
      expect(metrics['maxInFlightBytes'], 16 * 1024 * 1024);
      expect(metrics['inFlightBytes'], 0);
      expect(metrics['paused'], 0);
      expect(metrics['resumed'], 0);
    } finally {
      await link.close();
    }
  });

  test(
    'отправка ждёт ack-окно, подтверждение возобновляет и обновляет метрики',
    () async {
      final link = await _openLink();
      try {
        link.clientConn.maxInFlightChunkBytes = 1024;
        final received = <ChunkFrame>[];
        final sub = link.serverConn.incomingChunks.listen(received.add);
        final first = List<int>.filled(800, 1);
        final second = List<int>.filled(800, 2);
        await link.clientConn.sendChunkFrame(
          _chunkHeader('t', 0, 0, first.length),
          first,
        );
        expect(link.clientConn.inFlightChunkBytes, 800);
        expect(link.clientConn.sentChunkBytes, 800);
        expect(link.clientConn.flowControlPausedTotal, 0);

        var secondDone = false;
        final secondFuture = link.clientConn
            .sendChunkFrame(_chunkHeader('t', 1, 800, second.length), second)
            .then((_) => secondDone = true);
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(secondDone, isFalse);
        expect(link.clientConn.flowControlPausedTotal, 1);
        expect(link.clientConn.inFlightChunkBytes, 800);
        await _waitUntil(() async => received.length == 1);

        await link.serverConn.acknowledgeChunkFrame(received.first.data.length);
        await secondFuture.timeout(const Duration(seconds: 3));
        expect(secondDone, isTrue);
        expect(link.clientConn.flowControlPausedTotal, 1);
        expect(link.clientConn.flowControlResumedTotal, 1);
        expect(link.clientConn.sentChunkBytes, 1600);
        expect(link.clientConn.acknowledgedChunkBytes, 800);
        expect(link.clientConn.inFlightChunkBytes, 800);
        expect(link.serverConn.receivedChunkBytes, 800);
        await _waitUntil(() async => received.length == 2);

        await link.serverConn.acknowledgeChunkFrame(received.last.data.length);
        await _waitUntil(() async => link.clientConn.inFlightChunkBytes == 0);
        expect(link.clientConn.acknowledgedChunkBytes, 1600);
        expect(link.serverConn.receivedChunkBytes, 1600);
        await sub.cancel();
      } finally {
        await link.close();
      }
    },
  );

  test(
    'старый пир без flow-capability работает без ожидания подтверждений',
    () async {
      final link = await _openLink(serverFlowControl: false);
      try {
        expect(link.clientConn.flowControlNegotiated, isFalse);
        expect(link.serverConn.flowControlNegotiated, isFalse);
        link.clientConn.maxInFlightChunkBytes = 512;
        final payload = List<int>.filled(800, 7);
        for (var i = 0; i < 4; i++) {
          await link.clientConn
              .sendChunkFrame(
                _chunkHeader('legacy', i, i * payload.length, payload.length),
                payload,
              )
              .timeout(const Duration(seconds: 3));
        }
        expect(link.clientConn.flowControlPausedTotal, 0);
        expect(link.clientConn.inFlightChunkBytes, 0);
      } finally {
        await link.close();
      }
    },
  );

  test(
    'таймаут окна подтверждений и отмена ожидания завершают отправку ошибкой',
    () async {
      final link = await _openLink();
      try {
        link.clientConn.maxInFlightChunkBytes = 1000;
        link.clientConn.backpressureTimeout = const Duration(milliseconds: 120);
        final payload = List<int>.filled(800, 3);
        await link.clientConn.sendChunkFrame(
          _chunkHeader('timeout', 0, 0, payload.length),
          payload,
        );
        await expectLater(
          link.clientConn.sendChunkFrame(
            _chunkHeader('timeout', 1, 800, payload.length),
            payload,
          ),
          throwsA(
            isA<FileTransferException>().having(
              (e) => e.message,
              'message',
              contains('окно подтверждений'),
            ),
          ),
        );
        expect(link.clientConn.flowControlPausedTotal, 1);

        final control = TransferControl(transferId: 'cancel');
        final cancelFuture = link.clientConn.sendChunkFrame(
          _chunkHeader('cancel', 2, 1600, payload.length),
          payload,
          control: control,
        );
        await Future<void>.delayed(const Duration(milliseconds: 60));
        control.cancel(reason: 'отмена во время окна');
        await expectLater(
          cancelFuture,
          throwsA(
            isA<FileTransferException>().having(
              (e) => e.message,
              'message',
              contains('отмена во время окна'),
            ),
          ),
        );
        expect(link.clientConn.flowControlPausedTotal, 2);
        expect(link.clientConn.flowControlResumedTotal, 2);
      } finally {
        await link.close();
      }
    },
  );

  test(
    'FileTransferSender/Receiver: медленный приём и пауза ограничены окном',
    () async {
      final tempDir = await Directory.systemTemp.createTemp('lansync_flow_');
      final link = await _openLink();
      try {
        link.serverConn.maxInFlightChunkBytes = 16 * 1024;
        final random = Random(42);
        const chunkSize = 4 * 1024;
        final payload = List<int>.generate(
          chunkSize * 12,
          (_) => random.nextInt(256),
        );
        final sha = link.cryptoA.sha256Bytes(payload);
        final source = File(p.join(tempDir.path, 'source.bin'));
        await source.writeAsBytes(payload, flush: true);
        link.serverConn.registerMethodHandler('file_pull', (params) async {
          return FileTransferSender.sendFile(
            connection: link.serverConn,
            transferId: '${params['transferId']}',
            file: source,
            remoteRelativePath: 'documents/flow.bin',
            category: FileCategory.documents,
            sha256: sha,
            size: payload.length,
            chunkSize: chunkSize,
            compress: false,
          );
        });
        final control = TransferControl(transferId: 'flow-rx');
        var pausedOnce = false;
        final target = p.join(tempDir.path, 'target.bin');
        final pauseSub = link.clientConn.incomingChunks.listen((frame) {
          if (!pausedOnce && frame.transferId == 'flow-rx') {
            pausedOnce = true;
            control.pause();
            Future<void>.delayed(const Duration(milliseconds: 300), () {
              control.resume();
            });
          }
        });
        final receiverFuture = FileTransferReceiver.receive(
          connection: link.clientConn,
          crypto: link.cryptoA,
          transferId: 'flow-rx',
          remoteRelativePath: 'documents/flow.bin',
          category: FileCategory.documents,
          expectedSha256: sha,
          expectedSize: payload.length,
          targetAbsolutePath: target,
          chunkSize: chunkSize,
          allowDelta: false,
          compress: false,
          idleTimeout: const Duration(seconds: 5),
          control: control,
        );
        await Future<void>.delayed(const Duration(milliseconds: 150));
        expect(link.serverConn.flowControlPausedTotal, greaterThan(0));
        expect(
          link.serverConn.inFlightChunkBytes,
          lessThanOrEqualTo(link.serverConn.maxInFlightChunkBytes + chunkSize),
        );
        final received = await receiverFuture.timeout(
          const Duration(seconds: 10),
        );
        await pauseSub.cancel();
        expect(received.size, payload.length);
        expect(await File(received.path).readAsBytes(), equals(payload));
        await _waitUntil(() async => link.serverConn.inFlightChunkBytes == 0);
        expect(link.serverConn.flowControlPausedTotal, greaterThan(0));
        expect(link.serverConn.flowControlResumedTotal, greaterThan(0));
        expect(
          link.serverConn.sentChunkBytes,
          link.serverConn.acknowledgedChunkBytes,
        );
        expect(
          link.clientConn.receivedChunkBytes,
          link.serverConn.sentChunkBytes,
        );
        expect(link.serverConn.flowControlResumedTotal, greaterThan(0));
        expect(
          link.serverConn.sentChunkBytes,
          link.serverConn.acknowledgedChunkBytes,
        );
        expect(
          link.clientConn.receivedChunkBytes,
          link.serverConn.sentChunkBytes,
        );
      } finally {
        await link.close();
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      }
    },
  );
}
