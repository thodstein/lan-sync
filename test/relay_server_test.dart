import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../tool/relay_server.dart';

Future<({int status, String body, HttpHeaders headers})> _httpGet(
  int port,
  String path,
) async {
  final client = HttpClient();
  try {
    final request = await client.getUrl(
      Uri.parse('http://127.0.0.1:$port$path'),
    );
    final response = await request.close();
    final body = await response.transform(utf8.decoder).join();
    return (status: response.statusCode, body: body, headers: response.headers);
  } finally {
    client.close(force: true);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  HttpOverrides? previousOverrides;

  setUp(() {
    previousOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
  });

  tearDown(() {
    HttpOverrides.global = previousOverrides;
  });

  test(
    'relay: health/metrics, валидация, pairing и пересылка кадров',
    () async {
      final relay = RelayServer(host: '127.0.0.1', port: 0);
      await relay.start();
      final port = relay.boundPort;
      final sockets = <WebSocket>[];
      try {
        final healthResponse = await _httpGet(port, '/health');
        expect(healthResponse.status, HttpStatus.ok);
        expect(
          healthResponse.headers.value(HttpHeaders.cacheControlHeader),
          'no-store',
        );
        final health = jsonDecode(healthResponse.body) as Map<String, dynamic>;
        expect(health['status'], 'ok');
        expect(health['rooms'], 0);
        expect(health['activeConnections'], 0);
        expect(health['maxFrameBytes'], 16 * 1024 * 1024);

        expect((await _httpGet(port, '/unknown')).status, 404);
        expect((await _httpGet(port, '/ws?self=a&peer=a')).status, 400);
        expect((await _httpGet(port, '/ws?self=a&peer=')).status, 400);
        expect((await _httpGet(port, '/ws?self=a!&peer=b')).status, 400);
        expect((await _httpGet(port, '/ws?self=a&peer=b')).status, 400);
        await expectLater(
          WebSocket.connect('ws://127.0.0.1:$port/ws?self=a!&peer=b'),
          throwsA(isA<WebSocketException>()),
        );

        final a = await WebSocket.connect(
          'ws://127.0.0.1:$port/ws?self=dev-a&peer=dev-b',
        );
        sockets.add(a);
        var aClosed = false;
        unawaited(a.done.whenComplete(() => aClosed = true));
        final waiting = jsonDecode(
          (await _httpGet(port, '/health')).body,
        ) as Map<String, dynamic>;
        expect(waiting['rooms'], 1);
        expect(waiting['waitingEndpoints'], 1);
        expect(waiting['activeConnections'], 1);

        final b = await WebSocket.connect(
          'ws://127.0.0.1:$port/ws?self=dev-b&peer=dev-a',
        );
        sockets.add(b);
        final bMessages = <Object?>[];
        final aMessages = <Object?>[];
        final bSub = b.listen(bMessages.add);
        final aSub = a.listen(aMessages.add);

        final paired = jsonDecode(
          (await _httpGet(port, '/health')).body,
        ) as Map<String, dynamic>;
        expect(paired['rooms'], 0);
        expect(paired['activePairs'], 1);
        expect(paired['activeConnections'], 2);

        final binaryFrame = utf8.encode('frame-1');
        a.add(binaryFrame);
        b.add('frame-2');
        final deadline = DateTime.now().add(const Duration(seconds: 4));
        while ((bMessages.isEmpty || aMessages.isEmpty) &&
            DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        expect(bMessages, hasLength(1));
        expect(bMessages.first, binaryFrame);
        expect(aMessages, hasLength(1));
        expect(aMessages.first, 'frame-2');
        expect(relay.framesForwarded, 2);
        expect(relay.bytesForwarded, binaryFrame.length + 'frame-2'.length);

        final metrics = await _httpGet(port, '/metrics');
        expect(metrics.status, HttpStatus.ok);
        expect(
          metrics.body,
          contains('lansync_relay_frames_forwarded_total 2'),
        );
        expect(metrics.body, contains('lansync_relay_active_pairs 1'));
        expect(
          metrics.body,
          contains('lansync_relay_rejected_total{reason="invalid_id"} 1'),
        );
        expect(metrics.body, contains('lansync_relay_uptime_seconds'));

        await aSub.cancel();
        await bSub.cancel();
        await a.close(1000, 'done');
        await b.close(1000, 'done');
        final closeDeadline = DateTime.now().add(const Duration(seconds: 4));
        while ((!aClosed || relay.activePairs != 0) &&
            DateTime.now().isBefore(closeDeadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        expect(aClosed, isTrue);
        expect(relay.activePairs, 0);
        final after = jsonDecode(
          (await _httpGet(port, '/health')).body,
        ) as Map<String, dynamic>;
        expect(after['rooms'], 0);
        expect(after['activeConnections'], 0);
      } finally {
        for (final socket in sockets) {
          try {
            await socket.close();
          } catch (_) {}
        }
        await relay.stop();
      }
    },
  );

  test('relay: обрыв ожидающего сокета очищает комнату и соединения', () async {
    final relay = RelayServer(host: '127.0.0.1', port: 0);
    await relay.start();
    final port = relay.boundPort;
    try {
      final waiting = await WebSocket.connect(
        'ws://127.0.0.1:$port/ws?self=solo&peer=missing',
      );
      waiting.listen((_) {});
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(relay.activeRoomCount, 1);
      expect(relay.activeConnections, 1);
      await waiting.close(1000, 'bye');
      final deadline = DateTime.now().add(const Duration(seconds: 4));
      while ((relay.activeRoomCount > 0 || relay.activeConnections > 0) &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(relay.activeRoomCount, 0);
      expect(relay.activeConnections, 0);
      final health = jsonDecode(
        (await _httpGet(port, '/health')).body,
      ) as Map<String, dynamic>;
      expect(health['rooms'], 0);
      expect(health['activeConnections'], 0);
    } finally {
      await relay.stop();
    }
  });

  test('relay: лимит комнат maxRooms возвращает 503 и rejected', () async {
    final relay = RelayServer(host: '127.0.0.1', port: 0, maxRooms: 1);
    await relay.start();
    final port = relay.boundPort;
    final sockets = <WebSocket>[];
    try {
      final first = await WebSocket.connect(
        'ws://127.0.0.1:$port/ws?self=a&peer=b',
      );
      sockets.add(first);
      final rejected = await WebSocket.connect(
        'ws://127.0.0.1:$port/ws?self=c&peer=d',
      );
      sockets.add(rejected);
    } on WebSocketException {
      // Ожидаемо: сервер отвечает HTTP 503 до апгрейда.
    } finally {
      for (final socket in sockets) {
        try {
          await socket.close();
        } catch (_) {}
      }
    }
    final health = jsonDecode(
      (await _httpGet(port, '/health')).body,
    ) as Map<String, dynamic>;
    expect(health['maxRooms'], 1);
    final metrics = await _httpGet(port, '/metrics');
    expect(
      metrics.body,
      contains('lansync_relay_rejected_total{reason="too_many_rooms"} 1'),
    );
    await relay.stop();
  });

  test('relay: нагрузочный сценарий 12 пар × 4 кадра и метрики', () async {
    final relay = RelayServer(host: '127.0.0.1', port: 0);
    await relay.start();
    final port = relay.boundPort;
    const pairs = 12;
    const framesPerPair = 4;
    final sockets = <WebSocket>[];
    try {
      final received = List<int>.filled(pairs, 0);
      final receivedBytes = List<int>.filled(pairs, 0);
      final waiters = <Completer<void>>[];
      Future<void> runPair(int index) async {
        final a = await WebSocket.connect(
          'ws://127.0.0.1:$port/ws?self=a$index&peer=b$index',
        );
        final b = await WebSocket.connect(
          'ws://127.0.0.1:$port/ws?self=b$index&peer=a$index',
        );
        sockets.addAll(<WebSocket>[a, b]);
        final done = Completer<void>();
        waiters.add(done);
        final bClosed = Completer<void>();
        final expected = framesPerPair * 16;
        final aSub = a.listen((_) {});
        final bSub = b.listen(
          (message) {
            received[index]++;
            if (message is List<int>) {
              receivedBytes[index] += message.length;
            } else if (message is String) {
              receivedBytes[index] += utf8.encode(message).length;
            }
            if (received[index] >= framesPerPair) {
              if (!done.isCompleted) {
                done.complete();
              }
            }
          },
          onDone: () {
            if (!bClosed.isCompleted) {
              bClosed.complete();
            }
          },
        );
        for (var i = 0; i < framesPerPair; i++) {
          final frame = List<int>.filled(16, (index + i) & 0xFF);
          a.add(frame);
        }
        await done.future.timeout(const Duration(seconds: 8));
        await a.close(1000, 'done');
        await bClosed.future.timeout(const Duration(seconds: 4));
        await b.close(1000, 'done');
        await aSub.cancel();
        await bSub.cancel();
        expect(received[index], framesPerPair);
        expect(receivedBytes[index], expected);
      }

      await Future.wait(<Future<void>>[
        for (var i = 0; i < pairs; i++) runPair(i),
      ]);
      final deadline = DateTime.now().add(const Duration(seconds: 6));
      while ((relay.activePairs > 0 || relay.activeConnections > 0) &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(relay.activePairs, 0);
      expect(relay.activeConnections, 0);
      expect(relay.framesForwarded, pairs * framesPerPair);
      expect(relay.bytesForwarded, pairs * framesPerPair * 16);
      final metrics = await _httpGet(port, '/metrics');
      expect(
        metrics.body,
        contains(
          'lansync_relay_frames_forwarded_total ${pairs * framesPerPair}',
        ),
      );
      expect(
        metrics.body,
        contains('lansync_relay_connections_total ${pairs * 2}'),
      );
    } finally {
      for (final socket in sockets) {
        try {
          await socket.close();
        } catch (_) {}
      }
      await relay.stop();
    }
  });

  test(
    'relay: слишком большой кадр закрывает пару и учитывается в rejected',
    () async {
      final relay = RelayServer(
        host: '127.0.0.1',
        port: 0,
        maxFrameBytes: 16,
        maxEndpointIdLength: 8,
      );
      await relay.start();
      final port = relay.boundPort;
      final sockets = <WebSocket>[];
      try {
        final tooLongId = await _httpGet(port, '/ws?self=${'a' * 9}&peer=b');
        expect(tooLongId.status, 400);

        final a = await WebSocket.connect(
          'ws://127.0.0.1:$port/ws?self=a&peer=b',
        );
        sockets.add(a);
        final aDone = Completer<int?>();
        a.listen((_) {}, onDone: () => aDone.complete(a.closeCode));
        final b = await WebSocket.connect(
          'ws://127.0.0.1:$port/ws?self=b&peer=a',
        );
        sockets.add(b);
        final bReceived = <Object?>[];
        b.listen(bReceived.add);
        a.add(List<int>.filled(64, 7));
        final code = await aDone.future.timeout(const Duration(seconds: 4));
        expect(code, 1009);
        expect(bReceived, isEmpty);
        final metrics = await _httpGet(port, '/metrics');
        expect(
          metrics.body,
          contains('lansync_relay_rejected_total{reason="frame_too_large"} 1'),
        );
      } finally {
        for (final socket in sockets) {
          try {
            await socket.close();
          } catch (_) {}
        }
        await relay.stop();
      }
    },
  );
}
