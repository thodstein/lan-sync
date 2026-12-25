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
