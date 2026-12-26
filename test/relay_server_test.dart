import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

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

Future<void> _waitFor(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 4),
  String? reason,
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition() && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  expect(
    condition(),
    isTrue,
    reason: reason ?? 'условие не выполнено за $timeout',
  );
}

Future<void> _closeQuietly(WebSocket? socket) async {
  if (socket == null) {
    return;
  }
  try {
    await socket.close().timeout(const Duration(seconds: 1));
  } catch (_) {}
}

int? _wsErrorStatus(Object error) {
  if (error is WebSocketException) {
    return error.httpStatusCode;
  }
  return null;
}

/// Отправляет сырой HTTP-запрос и возвращает код ответа и текст заголовков.
Future<({int status, String headers})> _rawHttp(
  int port,
  String rawRequest,
) async {
  final socket = await Socket.connect('127.0.0.1', port);
  try {
    socket.add(latin1.encode(rawRequest));
    await socket.flush();
    final chunks = <int>[];
    final done = Completer<void>();
    late final StreamSubscription<Uint8List> sub;
    sub = socket.listen(
      (chunk) {
        chunks.addAll(chunk);
        final text = latin1.decode(chunks, allowInvalid: true);
        if (text.contains('\r\n\r\n') && !done.isCompleted) {
          done.complete();
        }
      },
      onError: (_) {
        if (!done.isCompleted) {
          done.complete();
        }
      },
      onDone: () {
        if (!done.isCompleted) {
          done.complete();
        }
      },
    );
    await done.future.timeout(const Duration(seconds: 4));
    await sub.cancel();
    final text = latin1.decode(chunks, allowInvalid: true);
    final idx = text.indexOf('\r\n\r\n');
    final headers = idx >= 0 ? text.substring(0, idx) : text;
    final firstLine = headers.split('\r\n').first;
    final parts = firstLine.split(' ');
    final status = parts.length >= 2 ? int.tryParse(parts[1]) ?? 0 : 0;
    return (status: status, headers: headers);
  } finally {
    socket.destroy();
  }
}

String _rawUpgradeRequest(
  String query, {
  Map<String, String> headers = const <String, String>{},
}) {
  final buffer = StringBuffer()
    ..write('GET /ws?$query HTTP/1.1\r\n')
    ..write('Host: 127.0.0.1\r\n')
    ..write('Upgrade: websocket\r\n')
    ..write('Connection: Upgrade\r\n')
    ..write('Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n')
    ..write('Sec-WebSocket-Version: 13\r\n');
  headers.forEach((name, value) {
    buffer.write('$name: $value\r\n');
  });
  buffer.write('\r\n');
  return buffer.toString();
}

class _RawFrame {
  _RawFrame(this.fin, this.opcode, this.payload);

  final bool fin;
  final int opcode;
  final Uint8List payload;
}

class _CloseInfo {
  _CloseInfo(this.code, this.reason);

  final int? code;
  final String? reason;
}

_CloseInfo _parseClosePayload(List<int> payload) {
  if (payload.isEmpty) {
    return _CloseInfo(null, null);
  }
  final code = (payload[0] << 8) | payload[1];
  final reason = payload.length > 2 ? utf8.decode(payload.sublist(2)) : '';
  return _CloseInfo(code, reason);
}

class _RawWsClient {
  _RawWsClient._(
    this._socket,
    this._iterator,
    this.responseHeaders,
    this._pending,
  );

  final Socket _socket;
  final StreamIterator<Uint8List> _iterator;
  final String responseHeaders;
  Uint8List _pending;

  static Future<_RawWsClient> connect(
    int port,
    String query, {
    Map<String, String> headers = const <String, String>{},
  }) async {
    final socket = await Socket.connect('127.0.0.1', port);
    final iterator = StreamIterator<Uint8List>(socket);
    final request = _rawUpgradeRequest(query, headers: headers);
    socket.add(latin1.encode(request));
    await socket.flush();
    final buffer = <int>[];
    while (true) {
      if (!await iterator.moveNext().timeout(const Duration(seconds: 4))) {
        await iterator.cancel();
        socket.destroy();
        throw StateError('Соединение закрыто до получения 101');
      }
      buffer.addAll(iterator.current);
      var headerEnd = -1;
      for (var i = 0; i + 3 < buffer.length; i++) {
        if (buffer[i] == 13 &&
            buffer[i + 1] == 10 &&
            buffer[i + 2] == 13 &&
            buffer[i + 3] == 10) {
          headerEnd = i;
          break;
        }
      }
      if (headerEnd < 0) {
        continue;
      }
      final headerText = latin1.decode(buffer.sublist(0, headerEnd));
      final statusLine = headerText.split('\r\n').first;
      final status = int.parse(statusLine.split(' ')[1]);
      if (status != 101) {
        await iterator.cancel();
        socket.destroy();
        throw StateError('Ожидался 101, получен $status: $headerText');
      }
      final leftover = Uint8List.fromList(buffer.sublist(headerEnd + 4));
      return _RawWsClient._(socket, iterator, headerText, leftover);
    }
  }

  Future<Uint8List> _readExact(int count) async {
    final builder = BytesBuilder(copy: false);
    var remaining = count;
    if (_pending.isNotEmpty) {
      final take = _pending.length < remaining ? _pending.length : remaining;
      builder.add(_pending.sublist(0, take));
      _pending = _pending.sublist(take);
      remaining -= take;
    }
    while (remaining > 0) {
      if (!await _iterator.moveNext()) {
        throw StateError('Сокет закрыт до чтения $count байт');
      }
      final chunk = _iterator.current;
      if (chunk.length <= remaining) {
        builder.add(chunk);
        remaining -= chunk.length;
      } else {
        builder.add(chunk.sublist(0, remaining));
        _pending = chunk.sublist(remaining);
        remaining = 0;
      }
    }
    return builder.takeBytes();
  }

  Future<_RawFrame> readFrame({Duration timeout = const Duration(seconds: 4)}) {
    return _readFrameInner().timeout(timeout);
  }

  Future<_RawFrame> _readFrameInner() async {
    final header = await _readExact(2);
    final b0 = header[0];
    final b1 = header[1];
    final fin = (b0 & 0x80) != 0;
    final opcode = b0 & 0x0F;
    final masked = (b1 & 0x80) != 0;
    var length = b1 & 0x7F;
    if (length == 126) {
      final ext = await _readExact(2);
      length = (ext[0] << 8) | ext[1];
    } else if (length == 127) {
      final ext = await _readExact(8);
      var value = 0;
      for (final byte in ext) {
        value = (value << 8) | byte;
      }
      length = value;
    }
    var mask = const <int>[];
    if (masked) {
      mask = await _readExact(4);
    }
    final payload = await _readExact(length);
    if (masked) {
      for (var i = 0; i < payload.length; i++) {
        payload[i] ^= mask[i & 3];
      }
    }
    return _RawFrame(fin, opcode, payload);
  }

  Future<_RawFrame> readUntilOpcode(int opcode) async {
    while (true) {
      final frame = await readFrame();
      if (frame.opcode == opcode) {
        return frame;
      }
    }
  }

  Future<_CloseInfo> readClose() async {
    final frame = await readUntilOpcode(0x8);
    return _parseClosePayload(frame.payload);
  }

  void sendRaw(List<int> bytes) {
    _socket.add(bytes);
  }

  void sendFrame(
    int opcode,
    List<int> payload, {
    bool fin = true,
    bool masked = true,
  }) {
    final builder = BytesBuilder(copy: false);
    builder.addByte((fin ? 0x80 : 0x00) | (opcode & 0x0F));
    final length = payload.length;
    if (length < 126) {
      builder.addByte((masked ? 0x80 : 0x00) | length);
    } else if (length <= 0xFFFF) {
      builder.addByte((masked ? 0x80 : 0x00) | 126);
      builder.addByte((length >> 8) & 0xFF);
      builder.addByte(length & 0xFF);
    } else {
      builder.addByte((masked ? 0x80 : 0x00) | 127);
      for (var i = 7; i >= 0; i--) {
        builder.addByte((length >> (8 * i)) & 0xFF);
      }
    }
    if (masked) {
      const mask = <int>[0x12, 0x34, 0x56, 0x78];
      builder.add(mask);
      final maskedPayload = Uint8List(length);
      for (var i = 0; i < length; i++) {
        maskedPayload[i] = payload[i] ^ mask[i & 3];
      }
      builder.add(maskedPayload);
    } else {
      builder.add(payload);
    }
    _socket.add(builder.takeBytes());
  }

  void sendText(String text, {bool fin = true}) =>
      sendFrame(0x1, utf8.encode(text), fin: fin);

  void sendBinary(List<int> payload, {bool fin = true}) =>
      sendFrame(0x2, payload, fin: fin);

  void sendPing([List<int> payload = const <int>[]]) => sendFrame(0x9, payload);

  void sendPong([List<int> payload = const <int>[]]) => sendFrame(0xA, payload);

  void sendClose({int? code = 1000, String? reason = ''}) {
    final payload = <int>[];
    if (code != null) {
      payload
        ..add((code >> 8) & 0xFF)
        ..add(code & 0xFF);
      if (reason != null && reason.isNotEmpty) {
        payload.addAll(utf8.encode(reason));
      }
    }
    sendFrame(0x8, payload);
  }

  Future<void> close() async {
    try {
      await _iterator.cancel();
    } catch (_) {}
    try {
      _socket.destroy();
    } catch (_) {}
  }
}

Future<({_RawWsClient a, _RawWsClient b})> _connectRawPair(
  int port,
  String self,
  String peer,
) async {
  final a = await _RawWsClient.connect(port, 'self=$self&peer=$peer');
  final b = await _RawWsClient.connect(port, 'self=$peer&peer=$self');
  return (a: a, b: b);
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

  group('RelayConfig', () {
    test('дефолты, env, CLI-приоритет и --help', () {
      final defaults = parseRelayConfig();
      expect(defaults.hasError, isFalse);
      expect(defaults.showHelp, isFalse);
      final base = defaults.config!;
      expect(base.host, '0.0.0.0');
      expect(base.port, 8787);
      expect(base.maxFrameBytes, 16 * 1024 * 1024);
      expect(base.maxRooms, 4096);
      expect(base.maxEndpointIdLength, 128);
      expect(base.roomIdleTtl, RelayConfig.defaultRoomIdleTtl);
      expect(base.sweepInterval, RelayConfig.defaultSweepInterval);
      expect(base.maxConnectionsPerIp, RelayConfig.defaultMaxConnectionsPerIp);
      expect(base.maxRoomsPerIp, RelayConfig.defaultMaxRoomsPerIp);
      expect(base.maxConnectionsTotal, RelayConfig.defaultMaxConnectionsTotal);
      expect(base.maxBufferedBytes, RelayConfig.defaultMaxBufferedBytes);
      expect(base.maxBufferedBytes, 4 * 1024 * 1024);
      expect(base.shutdownGracePeriod, RelayConfig.defaultShutdownGracePeriod);
      expect(base.trustProxyHeaders, isFalse);
      expect(base.pingInterval, RelayConfig.defaultPingInterval);
      expect(base.partialFrameTimeout, const Duration(seconds: 30));

      final fromEnv = parseRelayConfig(
        environment: const <String, String>{
          'RELAY_HOST': '127.0.0.1',
          'RELAY_PORT': '9000',
          'RELAY_MAX_ROOMS': '17',
          'RELAY_MAX_FRAME_BYTES': '1024',
          'RELAY_MAX_ENDPOINT_ID_LENGTH': '32',
          'RELAY_ROOM_IDLE_TTL': '45s',
          'RELAY_SWEEP_INTERVAL': '250ms',
          'RELAY_MAX_CONNECTIONS_PER_IP': '5',
          'RELAY_MAX_ROOMS_PER_IP': '3',
          'RELAY_MAX_CONNECTIONS_TOTAL': '50',
          'RELAY_MAX_BUFFERED_BYTES': '4096',
          'RELAY_SHUTDOWN_GRACE_PERIOD': '7s',
          'RELAY_TRUST_PROXY_HEADERS': 'true',
          'RELAY_PING_INTERVAL': '0',
          'RELAY_PARTIAL_FRAME_TIMEOUT': '12s',
        },
      );
      expect(fromEnv.hasError, isFalse, reason: fromEnv.error);
      final env = fromEnv.config!;
      expect(env.host, '127.0.0.1');
      expect(env.port, 9000);
      expect(env.maxRooms, 17);
      expect(env.maxFrameBytes, 1024);
      expect(env.maxEndpointIdLength, 32);
      expect(env.roomIdleTtl, const Duration(seconds: 45));
      expect(env.sweepInterval, const Duration(milliseconds: 250));
      expect(env.maxConnectionsPerIp, 5);
      expect(env.maxRoomsPerIp, 3);
      expect(env.maxConnectionsTotal, 50);
      expect(env.maxBufferedBytes, 4096);
      expect(env.shutdownGracePeriod, const Duration(seconds: 7));
      expect(env.trustProxyHeaders, isTrue);
      expect(env.pingInterval, Duration.zero);
      expect(env.partialFrameTimeout, const Duration(seconds: 12));

      final cli = parseRelayConfig(
        environment: const <String, String>{
          'RELAY_HOST': '127.0.0.1',
          'RELAY_PORT': '9000',
          'RELAY_MAX_ROOMS': '17',
          'RELAY_TRUST_PROXY_HEADERS': 'true',
        },
        args: const <String>[
          '--host',
          '0.0.0.0',
          '--port=8788',
          '--max-rooms',
          '25',
          '--max-frame-bytes=2048',
          '--max-endpoint-id-length',
          '64',
          '--room-idle-ttl',
          '10s',
          '--sweep-interval=2s',
          '--max-per-ip',
          '6',
          '--max-rooms-per-ip=7',
          '--max-connections-total',
          '70',
          '--max-buffered-bytes',
          '8192',
          '--shutdown-grace',
          '3s',
          '--ping-interval=15s',
          '--partial-frame-timeout=7s',
          '--trust-proxy-headers=false',
        ],
      );
      expect(cli.hasError, isFalse, reason: cli.error);
      final overridden = cli.config!;
      expect(overridden.host, '0.0.0.0');
      expect(overridden.port, 8788);
      expect(overridden.maxRooms, 25);
      expect(overridden.maxFrameBytes, 2048);
      expect(overridden.maxEndpointIdLength, 64);
      expect(overridden.roomIdleTtl, const Duration(seconds: 10));
      expect(overridden.sweepInterval, const Duration(seconds: 2));
      expect(overridden.maxConnectionsPerIp, 6);
      expect(overridden.maxRoomsPerIp, 7);
      expect(overridden.maxConnectionsTotal, 70);
      expect(overridden.maxBufferedBytes, 8192);
      expect(overridden.shutdownGracePeriod, const Duration(seconds: 3));
      expect(overridden.pingInterval, const Duration(seconds: 15));
      expect(overridden.partialFrameTimeout, const Duration(seconds: 7));
      expect(overridden.trustProxyHeaders, isFalse);

      final alias = parseRelayConfig(
        args: const <String>['--max-connections-per-ip', '9'],
      );
      expect(alias.hasError, isFalse, reason: alias.error);
      expect(alias.config!.maxConnectionsPerIp, 9);

      final server = RelayServer.fromConfig(
        overridden,
        clock: () => DateTime.utc(2026),
      );
      expect(server.host, overridden.host);
      expect(server.port, overridden.port);
      expect(server.maxRooms, overridden.maxRooms);
      expect(server.maxFrameBytes, overridden.maxFrameBytes);
      expect(server.maxEndpointIdLength, overridden.maxEndpointIdLength);
      expect(server.roomIdleTtl, overridden.roomIdleTtl);
      expect(server.sweepInterval, overridden.sweepInterval);
      expect(server.maxConnectionsPerIp, overridden.maxConnectionsPerIp);
      expect(server.maxRoomsPerIp, overridden.maxRoomsPerIp);
      expect(server.maxConnectionsTotal, overridden.maxConnectionsTotal);
      expect(server.maxBufferedBytes, overridden.maxBufferedBytes);
      expect(server.shutdownGracePeriod, overridden.shutdownGracePeriod);
      expect(server.trustProxyHeaders, overridden.trustProxyHeaders);
      expect(server.pingInterval, overridden.pingInterval);
      expect(server.partialFrameTimeout, overridden.partialFrameTimeout);

      final help = parseRelayConfig(args: const <String>['--help']);
      expect(help.showHelp, isTrue);
      expect(help.hasError, isFalse);
      expect(help.config, isNull);
    });

    test('ошибки env и CLI возвращают error', () {
      final invalidCases = <RelayConfigResult>[
        parseRelayConfig(
          environment: const <String, String>{'RELAY_PORT': 'abc'},
        ),
        parseRelayConfig(
          environment: const <String, String>{'RELAY_PORT': '70000'},
        ),
        parseRelayConfig(
          environment: const <String, String>{'RELAY_HOST': '   '},
        ),
        parseRelayConfig(
          environment: const <String, String>{'RELAY_MAX_ROOMS': '0'},
        ),
        parseRelayConfig(
          environment: const <String, String>{'RELAY_MAX_FRAME_BYTES': '-1'},
        ),
        parseRelayConfig(
          environment: const <String, String>{
            'RELAY_MAX_ENDPOINT_ID_LENGTH': 'x',
          },
        ),
        parseRelayConfig(
          environment: const <String, String>{'RELAY_ROOM_IDLE_TTL': '5x'},
        ),
        parseRelayConfig(
          environment: const <String, String>{'RELAY_ROOM_IDLE_TTL': '0s'},
        ),
        parseRelayConfig(
          environment: const <String, String>{'RELAY_SWEEP_INTERVAL': '0'},
        ),
        parseRelayConfig(
          environment: const <String, String>{
            'RELAY_MAX_CONNECTIONS_PER_IP': '0',
          },
        ),
        parseRelayConfig(
          environment: const <String, String>{'RELAY_MAX_ROOMS_PER_IP': '0'},
        ),
        parseRelayConfig(
          environment: const <String, String>{
            'RELAY_MAX_CONNECTIONS_TOTAL': '0',
          },
        ),
        parseRelayConfig(
          environment: const <String, String>{'RELAY_MAX_BUFFERED_BYTES': '0'},
        ),
        parseRelayConfig(
          environment: const <String, String>{
            'RELAY_SHUTDOWN_GRACE_PERIOD': 'nope',
          },
        ),
        parseRelayConfig(
          environment: const <String, String>{
            'RELAY_TRUST_PROXY_HEADERS': 'maybe',
          },
        ),
        parseRelayConfig(args: const <String>['--unknown']),
        parseRelayConfig(args: const <String>['--port']),
        parseRelayConfig(args: const <String>['--port', 'abc']),
        parseRelayConfig(args: const <String>['--port', '70000']),
        parseRelayConfig(args: const <String>['--max-rooms', '0']),
        parseRelayConfig(args: const <String>['--room-idle-ttl', 'soon']),
        parseRelayConfig(args: const <String>['--partial-frame-timeout', '0s']),
        parseRelayConfig(
          args: const <String>[
            '--partial-frame-timeout',
            '999999999999999999999999999999999999h',
          ],
        ),
        parseRelayConfig(
          environment: const <String, String>{
            'RELAY_ROOM_IDLE_TTL': '999999999999999999999999999999999999s',
          },
        ),
        parseRelayConfig(
          environment: const <String, String>{
            'RELAY_ROOM_IDLE_TTL': 'Infinity',
          },
        ),
        parseRelayConfig(
          environment: const <String, String>{'RELAY_ROOM_IDLE_TTL': '-5s'},
        ),
        parseRelayConfig(
          environment: const <String, String>{'RELAY_ROOM_IDLE_TTL': '8761h'},
        ),
        parseRelayConfig(
          environment: const <String, String>{'RELAY_SWEEP_INTERVAL': '1e999s'},
        ),
        parseRelayConfig(
          environment: const <String, String>{
            'RELAY_MAX_FRAME_BYTES': '99999999999999999999999999',
          },
        ),
        parseRelayConfig(
          environment: const <String, String>{
            'RELAY_MAX_FRAME_BYTES': '${RelayConfig.maxAllowedFrameBytes + 1}',
          },
        ),
        parseRelayConfig(
          environment: const <String, String>{
            'RELAY_MAX_BUFFERED_BYTES':
                '${RelayConfig.maxAllowedBufferedBytes + 1}',
          },
        ),
        parseRelayConfig(
          environment: const <String, String>{
            'RELAY_PARTIAL_FRAME_TIMEOUT': '0.0001ms',
          },
        ),
        parseRelayConfig(args: const <String>['positional']),
      ];
      for (final result in invalidCases) {
        expect(
          result.hasError,
          isTrue,
          reason: 'ожидалась ошибка конфигурации',
        );
        expect(result.error, isNotNull);
        expect(result.config, isNull);
      }

      final maxDuration = parseRelayConfig(
        environment: const <String, String>{'RELAY_ROOM_IDLE_TTL': '8760h'},
      );
      expect(maxDuration.hasError, isFalse, reason: maxDuration.error);
      expect(maxDuration.config!.roomIdleTtl, const Duration(days: 365));

      final fractional = parseRelayConfig(
        args: const <String>['--ping-interval', '0.5s'],
      );
      expect(fractional.hasError, isFalse, reason: fractional.error);
      expect(
        fractional.config!.pingInterval,
        const Duration(milliseconds: 500),
      );

      // Валидация конструктора работает и без assert (AOT-сборка).
      expect(
        () => RelayServer(maxFrameBytes: 0),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => RelayServer(
          maxBufferedBytes: RelayConfig.maxAllowedBufferedBytes + 1,
        ),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => RelayServer(roomIdleTtl: const Duration(days: 366)),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => RelayServer(partialFrameTimeout: Duration.zero),
        throwsA(isA<ArgumentError>()),
      );
    });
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
      await _waitFor(
        () => relay.activeRoomCount == 1 && relay.activeConnections == 1,
        reason: 'ожидающий сокет должен быть учтён',
      );
      expect(relay.activeRoomCount, 1);
      expect(relay.activeConnections, 1);
      await waiting.close(1000, 'bye');
      await _waitFor(
        () => relay.activeRoomCount == 0 && relay.activeConnections == 0,
        reason: 'комната и соединение должны освободиться',
      );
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
      first.listen((_) {});
      await _waitFor(() => relay.activeRoomCount == 1);
      Object? error;
      try {
        final rejected = await WebSocket.connect(
          'ws://127.0.0.1:$port/ws?self=c&peer=d',
        );
        sockets.add(rejected);
      } catch (e) {
        error = e;
      }
      expect(_wsErrorStatus(error!), HttpStatus.serviceUnavailable);
      final health = jsonDecode(
        (await _httpGet(port, '/health')).body,
      ) as Map<String, dynamic>;
      expect(health['maxRooms'], 1);
      final metrics = await _httpGet(port, '/metrics');
      expect(
        metrics.body,
        contains('lansync_relay_rejected_total{reason="too_many_rooms"} 1'),
      );
    } finally {
      for (final socket in sockets) {
        await _closeQuietly(socket);
      }
      await relay.stop();
    }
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

  test('relay: /health и /metrics содержат поля Relay 2.0', () async {
    final relay = RelayServer(host: '127.0.0.1', port: 0);
    await relay.start();
    final port = relay.boundPort;
    try {
      final ready = await _httpGet(port, '/readyz');
      expect(ready.status, HttpStatus.ok);
      expect(jsonDecode(ready.body), <String, dynamic>{'status': 'ready'});
      expect(ready.headers.value(HttpHeaders.cacheControlHeader), 'no-store');

      final health = jsonDecode(
        (await _httpGet(port, '/health')).body,
      ) as Map<String, dynamic>;
      expect(health['status'], 'ok');
      expect(health['ready'], isTrue);
      expect(health['draining'], isFalse);
      expect(health['activeSockets'], 0);
      expect(health['maxFrameBytes'], 16 * 1024 * 1024);
      expect(health['maxRooms'], 4096);
      expect(health['maxEndpointIdLength'], 128);
      expect(health['maxConnectionsPerIp'], 64);
      expect(health['maxRoomsPerIp'], 64);
      expect(health['maxConnectionsTotal'], 10000);
      expect(health['maxBufferedBytes'], 4 * 1024 * 1024);
      expect(health['roomIdleTtlSeconds'], 300);
      expect(health['sweepIntervalSeconds'], 30);
      expect(health['shutdownGraceSeconds'], 5);
      expect(health['partialFrameTimeoutMs'], 30000);
      expect(health['frameTimeoutsTotal'], 0);
      expect(health['reservedConnections'], 0);
      expect(health['trustProxyHeaders'], isFalse);

      final metrics = await _httpGet(port, '/metrics');
      expect(metrics.status, HttpStatus.ok);
      expect(metrics.body, contains('lansync_relay_ready 1'));
      expect(metrics.body, contains('lansync_relay_draining 0'));
      expect(metrics.body, contains('lansync_relay_active_sockets 0'));
      expect(metrics.body, contains('lansync_relay_rooms_expired_total 0'));
      expect(
        metrics.body,
        contains('lansync_relay_backpressure_closed_total 0'),
      );
      expect(metrics.body, contains('lansync_relay_frame_timeouts_total 0'));
    } finally {
      await relay.stop();
    }
  });

  test(
    'relay: sweepIdleRooms по fake clock закрывает только ожидающие',
    () async {
      var now = DateTime.utc(2026, 1, 1, 12);
      final relay = RelayServer(
        host: '127.0.0.1',
        port: 0,
        roomIdleTtl: const Duration(seconds: 30),
        sweepInterval: const Duration(hours: 1),
        clock: () => now,
      );
      await relay.start();
      final port = relay.boundPort;
      final sockets = <WebSocket>[];
      _RawWsClient? rawWaiting;
      try {
        final pa = await WebSocket.connect(
          'ws://127.0.0.1:$port/ws?self=pa&peer=pb',
        );
        final pb = await WebSocket.connect(
          'ws://127.0.0.1:$port/ws?self=pb&peer=pa',
        );
        sockets.addAll(<WebSocket>[pa, pb]);
        final pMessages = <Object?>[];
        pa.listen((_) {});
        pb.listen(pMessages.add);

        final waiting = await _RawWsClient.connect(
          port,
          'self=solo&peer=missing',
        );
        rawWaiting = waiting;

        await _waitFor(
          () => relay.activeRoomCount == 1 && relay.activeConnections == 3,
          reason: 'ожидающая комната и активная пара должны быть активны',
        );

        now = now.add(const Duration(seconds: 20));
        expect(relay.sweepIdleRooms(), 0);
        expect(relay.activeRoomCount, 1);

        // Активность ожидающего сокета (data + control ping) продлевает TTL;
        // pong служит детерминированным подтверждением обработки кадров.
        waiting.sendText('keepalive');
        waiting.sendPing(const <int>[1, 2, 3]);
        final pong = await waiting.readUntilOpcode(0xA);
        expect(pong.payload, equals(const <int>[1, 2, 3]));
        now = now.add(
          const Duration(seconds: 20),
        ); // 40s от создания, 20s от активности
        expect(relay.sweepIdleRooms(), 0);
        expect(relay.activeRoomCount, 1);

        // Явный now перекрывает clock: 51s от последней активности.
        final expired = relay.sweepIdleRooms(
          now.add(const Duration(seconds: 31)),
        );
        expect(expired, 1);
        final closeInfo = await waiting.readClose().timeout(
          const Duration(seconds: 4),
        );
        expect(closeInfo.code, 4001);
        expect(closeInfo.reason, 'idle timeout');
        await _waitFor(
          () => relay.activeRoomCount == 0,
          reason: 'комната должна освободиться после idle close',
        );
        expect(relay.activeRoomCount, 0);
        expect(relay.roomsExpiredTotal, 1);

        await _waitFor(
          () => relay.activeConnections == 2 && relay.activePairs == 1,
          reason: 'активная пара не должна закрываться по idle TTL',
        );
        expect(relay.activeConnections, 2);
        expect(relay.activePairs, 1);

        pa.add('still-alive');
        await _waitFor(
          () => pMessages.isNotEmpty,
          reason: 'пара жива после sweep',
        );
        expect(pMessages.first, 'still-alive');

        final metrics = await _httpGet(port, '/metrics');
        expect(metrics.body, contains('lansync_relay_rooms_expired_total 1'));

        await pa.close(1000, 'done');
        await pb.close(1000, 'done');
        await _waitFor(
          () => relay.activePairs == 0 && relay.activeConnections == 0,
          reason: 'пара должна закрыться',
        );
      } finally {
        await rawWaiting?.close();
        for (final socket in sockets) {
          await _closeQuietly(socket);
        }
        await relay.stop();
      }
    },
  );

  test('relay: лимит соединений per-IP (429) и освобождение слота', () async {
    final relay = RelayServer(
      host: '127.0.0.1',
      port: 0,
      maxConnectionsPerIp: 2,
      maxRoomsPerIp: 5,
    );
    await relay.start();
    final port = relay.boundPort;
    final sockets = <WebSocket>[];
    try {
      final s1 = await WebSocket.connect(
        'ws://127.0.0.1:$port/ws?self=a1&peer=b1',
      );
      final s2 = await WebSocket.connect(
        'ws://127.0.0.1:$port/ws?self=a2&peer=b2',
      );
      s1.listen((_) {});
      s2.listen((_) {});
      sockets.addAll(<WebSocket>[s1, s2]);
      await _waitFor(() => relay.activeConnections == 2);

      Object? error;
      try {
        final s3 = await WebSocket.connect(
          'ws://127.0.0.1:$port/ws?self=a3&peer=b3',
        );
        sockets.add(s3);
      } catch (e) {
        error = e;
      }
      expect(_wsErrorStatus(error!), HttpStatus.tooManyRequests);
      var metrics = await _httpGet(port, '/metrics');
      expect(
        metrics.body,
        contains(
          'lansync_relay_rejected_total{reason="ip_connection_limit"} 1',
        ),
      );

      await s1.close(1000, 'done');
      await _waitFor(() => relay.activeConnections == 1);
      final s4 = await WebSocket.connect(
        'ws://127.0.0.1:$port/ws?self=a4&peer=b4',
      );
      s4.listen((_) {});
      sockets.add(s4);
      await _waitFor(() => relay.activeConnections == 2);
      metrics = await _httpGet(port, '/metrics');
      expect(metrics.body, contains('lansync_relay_active_connections 2'));
    } finally {
      for (final socket in sockets) {
        await _closeQuietly(socket);
      }
      await _waitFor(() => relay.activeConnections == 0);
      await relay.stop();
    }
  });

  test('relay: лимит комнат per-IP (429) и освобождение слота', () async {
    final relay = RelayServer(
      host: '127.0.0.1',
      port: 0,
      maxRoomsPerIp: 1,
      maxConnectionsPerIp: 5,
    );
    await relay.start();
    final port = relay.boundPort;
    final sockets = <WebSocket>[];
    try {
      final s1 = await WebSocket.connect(
        'ws://127.0.0.1:$port/ws?self=a1&peer=b1',
      );
      s1.listen((_) {});
      sockets.add(s1);
      await _waitFor(() => relay.activeRoomCount == 1);

      Object? error;
      try {
        final s2 = await WebSocket.connect(
          'ws://127.0.0.1:$port/ws?self=a2&peer=b2',
        );
        sockets.add(s2);
      } catch (e) {
        error = e;
      }
      expect(_wsErrorStatus(error!), HttpStatus.tooManyRequests);
      final metrics = await _httpGet(port, '/metrics');
      expect(
        metrics.body,
        contains('lansync_relay_rejected_total{reason="ip_room_limit"} 1'),
      );

      await s1.close(1000, 'done');
      await _waitFor(() => relay.activeRoomCount == 0);
      final s3 = await WebSocket.connect(
        'ws://127.0.0.1:$port/ws?self=a3&peer=b3',
      );
      s3.listen((_) {});
      sockets.add(s3);
      await _waitFor(() => relay.activeRoomCount == 1);
    } finally {
      for (final socket in sockets) {
        await _closeQuietly(socket);
      }
      await _waitFor(() => relay.activeConnections == 0);
      await relay.stop();
    }
  });

  test('relay: общий лимит соединений (503) и trustProxyHeaders', () async {
    final relay = RelayServer(
      host: '127.0.0.1',
      port: 0,
      maxConnectionsTotal: 2,
      maxConnectionsPerIp: 5,
      trustProxyHeaders: true,
    );
    await relay.start();
    final port = relay.boundPort;
    final sockets = <WebSocket>[];
    try {
      final s1 = await WebSocket.connect(
        'ws://127.0.0.1:$port/ws?self=a1&peer=b1',
        headers: <String, dynamic>{'X-Forwarded-For': '10.0.0.1'},
      );
      final s2 = await WebSocket.connect(
        'ws://127.0.0.1:$port/ws?self=a2&peer=b2',
        headers: <String, dynamic>{'X-Forwarded-For': '10.0.0.2'},
      );
      s1.listen((_) {});
      s2.listen((_) {});
      sockets.addAll(<WebSocket>[s1, s2]);
      await _waitFor(() => relay.activeConnections == 2);

      Object? error;
      try {
        final s3 = await WebSocket.connect(
          'ws://127.0.0.1:$port/ws?self=a3&peer=b3',
          headers: <String, dynamic>{'X-Forwarded-For': '10.0.0.3'},
        );
        sockets.add(s3);
      } catch (e) {
        error = e;
      }
      expect(_wsErrorStatus(error!), HttpStatus.serviceUnavailable);
      final metrics = await _httpGet(port, '/metrics');
      expect(
        metrics.body,
        contains(
          'lansync_relay_rejected_total{reason="too_many_connections"} 1',
        ),
      );

      await s1.close(1000, 'done');
      await _waitFor(() => relay.activeConnections == 1);
      final s4 = await WebSocket.connect(
        'ws://127.0.0.1:$port/ws?self=a4&peer=b4',
        headers: <String, dynamic>{'X-Forwarded-For': '10.0.0.3'},
      );
      s4.listen((_) {});
      sockets.add(s4);
      await _waitFor(() => relay.activeConnections == 2);
    } finally {
      for (final socket in sockets) {
        await _closeQuietly(socket);
      }
      await _waitFor(() => relay.activeConnections == 0);
      await relay.stop();
    }
  });

  test('relay: trustProxyHeaders=false игнорирует X-Forwarded-For', () async {
    final relay = RelayServer(
      host: '127.0.0.1',
      port: 0,
      maxConnectionsPerIp: 1,
    );
    await relay.start();
    final port = relay.boundPort;
    final sockets = <WebSocket>[];
    try {
      final s1 = await WebSocket.connect(
        'ws://127.0.0.1:$port/ws?self=a1&peer=b1',
        headers: <String, dynamic>{'X-Forwarded-For': '10.0.0.1'},
      );
      s1.listen((_) {});
      sockets.add(s1);
      await _waitFor(() => relay.activeConnections == 1);
      Object? error;
      try {
        final s2 = await WebSocket.connect(
          'ws://127.0.0.1:$port/ws?self=a2&peer=b2',
          headers: <String, dynamic>{'X-Forwarded-For': '10.0.0.2'},
        );
        sockets.add(s2);
      } catch (e) {
        error = e;
      }
      expect(_wsErrorStatus(error!), HttpStatus.tooManyRequests);
      await s1.close(1000, 'done');
      await _waitFor(() => relay.activeConnections == 0);
    } finally {
      for (final socket in sockets) {
        await _closeQuietly(socket);
      }
      await relay.stop();
    }
  });

  test('relay: /readyz и beginShutdown (draining, 1001, счётчики 0, идемпотентность)', () async {
    final relay = RelayServer(
      host: '127.0.0.1',
      port: 0,
      shutdownGracePeriod: const Duration(seconds: 2),
    );
    await relay.start();
    final port = relay.boundPort;
    WebSocket? stuck;
    StreamSubscription<dynamic>? stuckSub;
    final sockets = <WebSocket>[];
    try {
      final ready = await _httpGet(port, '/readyz');
      expect(ready.status, HttpStatus.ok);
      expect(jsonDecode(ready.body), <String, dynamic>{'status': 'ready'});

      // Приостановленный клиент удерживает соединение, делая окно draining
      // детерминированным для проверки /readyz и /ws.
      final stuckSocket = await WebSocket.connect(
        'ws://127.0.0.1:$port/ws?self=stuck&peer=other',
      );
      stuck = stuckSocket;
      final sub = stuckSocket.listen((_) {});
      sub.pause();
      stuckSub = sub;

      final waiting = await WebSocket.connect(
        'ws://127.0.0.1:$port/ws?self=waiting&peer=peer',
      );
      final a = await WebSocket.connect(
        'ws://127.0.0.1:$port/ws?self=pa&peer=pb',
      );
      final b = await WebSocket.connect(
        'ws://127.0.0.1:$port/ws?self=pb&peer=pa',
      );
      sockets.addAll(<WebSocket>[waiting, a, b]);
      int? waitingCode;
      int? aCode;
      int? bCode;
      final waitingDone = Completer<void>();
      final aDone = Completer<void>();
      final bDone = Completer<void>();
      waiting.listen(
        (_) {},
        onDone: () {
          waitingCode = waiting.closeCode;
          if (!waitingDone.isCompleted) {
            waitingDone.complete();
          }
        },
      );
      a.listen(
        (_) {},
        onDone: () {
          aCode = a.closeCode;
          if (!aDone.isCompleted) {
            aDone.complete();
          }
        },
      );
      b.listen(
        (_) {},
        onDone: () {
          bCode = b.closeCode;
          if (!bDone.isCompleted) {
            bDone.complete();
          }
        },
      );
      await _waitFor(
        () =>
            relay.activeRoomCount == 2 &&
            relay.activePairs == 1 &&
            relay.activeConnections == 4,
        reason: 'подготовка состояния перед shutdown',
      );

      final shutdown1 = relay.beginShutdown(grace: const Duration(seconds: 2));
      final shutdown2 = relay.beginShutdown();
      expect(identical(shutdown1, shutdown2), isTrue);

      final ready1 = await _httpGet(port, '/readyz');
      expect(ready1.status, HttpStatus.serviceUnavailable);
      expect(
        (jsonDecode(ready1.body) as Map<String, dynamic>)['status'],
        'draining',
      );
      final ready2 = await _httpGet(port, '/readyz');
      expect(ready2.status, HttpStatus.serviceUnavailable);

      final health = jsonDecode(
        (await _httpGet(port, '/health')).body,
      ) as Map<String, dynamic>;
      expect(health['ready'], isFalse);
      expect(health['draining'], isTrue);
      expect(health['status'], 'draining');

      final wsHttp = await _httpGet(port, '/ws?self=x&peer=y');
      expect(wsHttp.status, HttpStatus.serviceUnavailable);
      Object? wsError;
      try {
        final extra = await WebSocket.connect(
          'ws://127.0.0.1:$port/ws?self=x&peer=y',
        );
        sockets.add(extra);
      } catch (e) {
        wsError = e;
      }
      expect(_wsErrorStatus(wsError!), HttpStatus.serviceUnavailable);

      final metrics = await _httpGet(port, '/metrics');
      expect(metrics.body, contains('lansync_relay_ready 0'));
      expect(metrics.body, contains('lansync_relay_draining 1'));
      expect(
        metrics.body,
        contains('lansync_relay_rejected_total{reason="draining"} 2'),
      );

      await Future.wait(<Future<void>>[
        waitingDone.future,
        aDone.future,
        bDone.future,
      ]).timeout(const Duration(seconds: 4));
      expect(waitingCode, 1001);
      expect(aCode, 1001);
      expect(bCode, 1001);

      await shutdown1.timeout(const Duration(seconds: 5));
      await shutdown2.timeout(const Duration(seconds: 1));
      await relay.beginShutdown().timeout(const Duration(seconds: 1));
      expect(relay.activeConnections, 0);
      expect(relay.activeSockets, 0);
      expect(relay.activePairs, 0);
      expect(relay.activeRoomCount, 0);
      expect(relay.ready, isFalse);
      expect(relay.draining, isFalse);
      final stoppedHealth = relay.healthSnapshot;
      expect(stoppedHealth['status'], 'not_ready');
      expect(stoppedHealth['ready'], isFalse);
      expect(stoppedHealth['draining'], isFalse);
    } finally {
      stuckSub?.resume();
      await stuckSub?.cancel();
      for (final socket in sockets) {
        await _closeQuietly(socket);
      }
      await _closeQuietly(stuck);
      await relay.stop();
    }
  });

  test('relay: регрессия activePairs при 3 парах и закрытии одной', () async {
    final relay = RelayServer(host: '127.0.0.1', port: 0);
    await relay.start();
    final port = relay.boundPort;
    final sockets = <WebSocket>[];
    try {
      for (var i = 0; i < 3; i++) {
        final a = await WebSocket.connect(
          'ws://127.0.0.1:$port/ws?self=a$i&peer=b$i',
        );
        final b = await WebSocket.connect(
          'ws://127.0.0.1:$port/ws?self=b$i&peer=a$i',
        );
        a.listen((_) {});
        b.listen((_) {});
        sockets.addAll(<WebSocket>[a, b]);
      }
      await _waitFor(
        () => relay.activePairs == 3 && relay.activeConnections == 6,
        reason: 'должно быть 3 пары и 6 соединений',
      );
      expect(relay.activePairs, 3);

      // Закрываем одну пару: вторая сторона закрывается сервером, счётчик
      // activePairs должен уменьшиться ровно на 1 (без двойного декремента).
      await sockets[0].close(1000, 'done');
      await _waitFor(
        () => relay.activePairs == 2 && relay.activeConnections == 4,
        reason: 'после закрытия одной пары должно остаться 2 пары',
      );
      await Future<void>.delayed(Duration.zero);
      expect(relay.activePairs, 2);
      expect(relay.activeConnections, 4);
      final health = jsonDecode(
        (await _httpGet(port, '/health')).body,
      ) as Map<String, dynamic>;
      expect(health['activePairs'], 2);
      expect(health['activeConnections'], 4);

      for (final socket in sockets) {
        await _closeQuietly(socket);
      }
      await _waitFor(
        () => relay.activePairs == 0 && relay.activeConnections == 0,
        reason: 'все пары должны закрыться',
      );
    } finally {
      for (final socket in sockets) {
        await _closeQuietly(socket);
      }
      await relay.stop();
    }
  });

  test(
    'relay: кадр ожидающего сокета > maxFrameBytes закрывается 1009',
    () async {
      final relay = RelayServer(host: '127.0.0.1', port: 0, maxFrameBytes: 16);
      await relay.start();
      final port = relay.boundPort;
      final sockets = <WebSocket>[];
      try {
        final waiting = await WebSocket.connect(
          'ws://127.0.0.1:$port/ws?self=waiter&peer=absent',
        );
        sockets.add(waiting);
        int? code;
        final done = Completer<void>();
        waiting.listen(
          (_) {},
          onDone: () {
            code = waiting.closeCode;
            if (!done.isCompleted) {
              done.complete();
            }
          },
        );
        await _waitFor(() => relay.activeRoomCount == 1);
        waiting.add(List<int>.filled(64, 7));
        await done.future.timeout(const Duration(seconds: 4));
        expect(code, 1009);
        await _waitFor(
          () => relay.activeRoomCount == 0 && relay.activeConnections == 0,
        );
        final metrics = await _httpGet(port, '/metrics');
        expect(
          metrics.body,
          contains('lansync_relay_rejected_total{reason="frame_too_large"} 1'),
        );
      } finally {
        for (final socket in sockets) {
          await _closeQuietly(socket);
        }
        await relay.stop();
      }
    },
  );

  test('relay: backpressure закрывает медленного потребителя и пару', () async {
    final relay = RelayServer(
      host: '127.0.0.1',
      port: 0,
      maxBufferedBytes: 128 * 1024,
    );
    await relay.start();
    final port = relay.boundPort;
    final sockets = <WebSocket>[];
    StreamSubscription<dynamic>? slowSub;
    try {
      final fast = await WebSocket.connect(
        'ws://127.0.0.1:$port/ws?self=fast&peer=slow',
      );
      final slow = await WebSocket.connect(
        'ws://127.0.0.1:$port/ws?self=slow&peer=fast',
      );
      sockets.addAll(<WebSocket>[fast, slow]);
      int? fastCode;
      final fastDone = Completer<void>();
      fast.listen(
        (_) {},
        onDone: () {
          fastCode = fast.closeCode;
          if (!fastDone.isCompleted) {
            fastDone.complete();
          }
        },
      );
      final slowDone = Completer<void>();
      final sub = slow.listen(
        (_) {},
        onDone: () {
          if (!slowDone.isCompleted) {
            slowDone.complete();
          }
        },
      );
      sub.pause();
      slowSub = sub;
      await _waitFor(
        () => relay.activePairs == 1 && relay.activeConnections == 2,
      );

      // Тест зависит от размера TCP-буферов ОС (loopback): шлём пачками,
      // пока сервер не зафиксирует переполнение очереди медленного пира.
      final frame = List<int>.filled(64 * 1024, 9);
      for (
        var i = 0;
        i < 512 && relay.backpressureClosedTotal == 0 && !fastDone.isCompleted;
        i++
      ) {
        try {
          fast.add(frame);
        } catch (_) {
          break;
        }
        if (i % 8 == 7) {
          await Future<void>.delayed(Duration.zero);
        }
      }

      await fastDone.future.timeout(const Duration(seconds: 15));
      expect(fastCode, 1013);
      await _waitFor(
        () => relay.activePairs == 0 && relay.activeConnections == 0,
        timeout: const Duration(seconds: 6),
        reason: 'счётчики пары должны освободиться после backpressure',
      );
      expect(relay.backpressureClosedTotal, 1);

      final metrics = await _httpGet(port, '/metrics');
      expect(
        metrics.body,
        contains('lansync_relay_backpressure_closed_total 1'),
      );
      expect(
        metrics.body,
        contains('lansync_relay_rejected_total{reason="slow_consumer"} 1'),
      );

      // Медленный клиент тоже закрыт: после возобновления подписки onDone
      // должен сработать без зависания.
      sub.resume();
      await slowDone.future.timeout(const Duration(seconds: 4));
    } finally {
      slowSub?.resume();
      await slowSub?.cancel();
      for (final socket in sockets) {
        await _closeQuietly(socket);
      }
      await relay.stop();
    }
  });

  test(
    'relay: большой допустимый кадр (>65535 байт) пересылается целиком',
    () async {
      final relay = RelayServer(host: '127.0.0.1', port: 0);
      await relay.start();
      final port = relay.boundPort;
      final sockets = <WebSocket>[];
      try {
        final a = await WebSocket.connect(
          'ws://127.0.0.1:$port/ws?self=big-a&peer=big-b',
        );
        final b = await WebSocket.connect(
          'ws://127.0.0.1:$port/ws?self=big-b&peer=big-a',
        );
        sockets.addAll(<WebSocket>[a, b]);
        final aMessages = <Object?>[];
        final bMessages = <Object?>[];
        final aSub = a.listen(aMessages.add);
        final bSub = b.listen(bMessages.add);
        await _waitFor(() => relay.activePairs == 1);

        final binary = List<int>.generate(300 * 1024, (i) => i & 0xFF);
        final text = 'x' * 70000;
        a.add(binary);
        b.add(text);
        await _waitFor(
          () => bMessages.isNotEmpty && aMessages.isNotEmpty,
          timeout: const Duration(seconds: 6),
        );
        expect(bMessages.first, isA<List<int>>());
        expect(bMessages.first, equals(binary));
        expect(aMessages.first, equals(text));
        expect(relay.framesForwarded, 2);
        expect(relay.bytesForwarded, binary.length + text.length);

        await aSub.cancel();
        await bSub.cancel();
      } finally {
        for (final socket in sockets) {
          await _closeQuietly(socket);
        }
        await relay.stop();
      }
    },
  );

  test(
    'relay: регрессия — огромная длина continuation закрывает 1009 без падения',
    () async {
      final relay = RelayServer(
        host: '127.0.0.1',
        port: 0,
        maxFrameBytes: 64,
        pingInterval: Duration.zero,
      );
      await relay.start();
      final port = relay.boundPort;
      final clients = <_RawWsClient>[];
      try {
        // 0x7fffffffffffffff: base + length переполнил бы signed int64.
        final c1 = await _RawWsClient.connect(port, 'self=ov1&peer=t1');
        clients.add(c1);
        c1.sendFrame(0x1, utf8.encode('a'), fin: false);
        c1.sendRaw(const <int>[
          0x80, 0xFF, // FIN + continuation, masked 64-bit length
          0x7F, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
          0x00, 0x00, 0x00, 0x00, // mask key
        ]);
        var info = await c1.readClose();
        expect(info.code, 1009);
        expect(info.reason, 'frame too large');

        // Старший бит 64-битной длины установлен.
        final c2 = await _RawWsClient.connect(port, 'self=ov2&peer=t2');
        clients.add(c2);
        c2.sendFrame(0x1, utf8.encode('a'), fin: false);
        c2.sendRaw(const <int>[
          0x80,
          0xFF,
          0x80,
          0x00,
          0x00,
          0x00,
          0x00,
          0x00,
          0x00,
          0x00,
          0x00,
          0x00,
          0x00,
          0x00,
        ]);
        info = await c2.readClose();
        expect(info.code, 1009);
        expect(info.reason, 'frame too large');

        // base=1, payloadLength=64: 1+64 > 64 без переполнения.
        final c3 = await _RawWsClient.connect(port, 'self=ov3&peer=t3');
        clients.add(c3);
        c3.sendFrame(0x1, utf8.encode('a'), fin: false);
        c3.sendRaw(const <int>[
          0x80,
          0xFF,
          0x00,
          0x00,
          0x00,
          0x00,
          0x00,
          0x00,
          0x00,
          0x40,
          0x00,
          0x00,
          0x00,
          0x00,
        ]);
        info = await c3.readClose();
        expect(info.code, 1009);

        for (final client in clients) {
          await client.close();
        }
        await _waitFor(
          () => relay.activeConnections == 0 && relay.activeRoomCount == 0,
        );
        final health = jsonDecode(
          (await _httpGet(port, '/health')).body,
        ) as Map<String, dynamic>;
        expect(health['status'], 'ok');
        final metrics = await _httpGet(port, '/metrics');
        expect(
          metrics.body,
          contains('lansync_relay_rejected_total{reason="frame_too_large"} 3'),
        );
      } finally {
        for (final client in clients) {
          await client.close();
        }
        await relay.stop();
      }
    },
  );

  test(
    'relay: регрессия — невалидный UTF-8 в query (%FF) → 400 invalid_peer',
    () async {
      final relay = RelayServer(
        host: '127.0.0.1',
        port: 0,
        pingInterval: Duration.zero,
      );
      await relay.start();
      final port = relay.boundPort;
      try {
        final raw = await _rawHttp(
          port,
          'GET /ws?self=%FF&peer=b HTTP/1.1\r\n'
          'Host: 127.0.0.1\r\n'
          'Connection: close\r\n\r\n',
        );
        expect(raw.status, HttpStatus.badRequest);

        Object? error;
        try {
          await WebSocket.connect('ws://127.0.0.1:$port/ws?self=%FF&peer=b');
        } catch (e) {
          error = e;
        }
        expect(_wsErrorStatus(error!), HttpStatus.badRequest);

        final metrics = await _httpGet(port, '/metrics');
        expect(
          metrics.body,
          contains('lansync_relay_rejected_total{reason="invalid_peer"} 2'),
        );
        final health = await _httpGet(port, '/health');
        expect(health.status, HttpStatus.ok);
        expect(jsonDecode(health.body)['status'], 'ok');
      } finally {
        await relay.stop();
      }
    },
  );

  test('relay: регрессия — дублирующиеся/пустые upgrade-заголовки → 400, 101 без Content-Length', () async {
    final relay = RelayServer(
      host: '127.0.0.1',
      port: 0,
      pingInterval: Duration.zero,
    );
    await relay.start();
    final port = relay.boundPort;
    _RawWsClient? validClient;
    try {
      Future<void> expect400(String request) async {
        final response = await _rawHttp(port, request);
        expect(response.status, HttpStatus.badRequest, reason: request);
      }

      await expect400(
        _rawUpgradeRequest(
          'self=a&peer=b',
          headers: const <String, String>{
            'Sec-WebSocket-Key': 'dGhlIHNhbXBsZSBub25jZQ==',
          },
        ),
      );
      await expect400(
        _rawUpgradeRequest(
          'self=a&peer=b',
          headers: const <String, String>{'Connection': 'Upgrade'},
        ),
      );
      await expect400(
        _rawUpgradeRequest(
          'self=a&peer=b',
          headers: const <String, String>{'Upgrade': 'websocket'},
        ),
      );
      await expect400(
        _rawUpgradeRequest(
          'self=a&peer=b',
          headers: const <String, String>{'Sec-WebSocket-Version': '13'},
        ),
      );
      await expect400(
        'GET /ws?self=a&peer=b HTTP/1.1\r\n'
        'Host: 127.0.0.1\r\n'
        'Upgrade: websocket\r\n'
        'Connection: Upgrade\r\n'
        'Sec-WebSocket-Key: \r\n'
        'Sec-WebSocket-Version: 13\r\n\r\n',
      );
      await expect400(
        _rawUpgradeRequest(
          'self=a&peer=b',
          headers: const <String, String>{
            'Sec-WebSocket-Key': 'not-base64-key',
          },
        ),
      );

      final metrics = await _httpGet(port, '/metrics');
      expect(
        metrics.body,
        contains('lansync_relay_rejected_total{reason="upgrade_failed"} 6'),
      );

      final valid = await _RawWsClient.connect(port, 'self=a&peer=b');
      validClient = valid;
      expect(valid.responseHeaders, contains('101 Switching Protocols'));
      final lowerHeaders = valid.responseHeaders.toLowerCase();
      expect(lowerHeaders, isNot(contains('content-length')));
      expect(lowerHeaders, isNot(contains('transfer-encoding')));
      expect(lowerHeaders, contains('sec-websocket-accept'));

      final health = await _httpGet(port, '/health');
      expect(health.status, HttpStatus.ok);
    } finally {
      await validClient?.close();
      await relay.stop();
    }
  });

  test(
    'relay: замена ожидающего устройства закрывает старое кодом 4000 replaced',
    () async {
      final relay = RelayServer(
        host: '127.0.0.1',
        port: 0,
        pingInterval: Duration.zero,
      );
      await relay.start();
      final port = relay.boundPort;
      final sockets = <WebSocket>[];
      try {
        final first = await WebSocket.connect(
          'ws://127.0.0.1:$port/ws?self=replace-a&peer=replace-b',
        );
        final firstDone = Completer<void>();
        int? firstCode;
        String? firstReason;
        first.listen(
          (_) {},
          onDone: () {
            firstCode = first.closeCode;
            firstReason = first.closeReason;
            if (!firstDone.isCompleted) {
              firstDone.complete();
            }
          },
          onError: (Object _) {
            firstCode = first.closeCode;
            firstReason = first.closeReason;
            if (!firstDone.isCompleted) {
              firstDone.complete();
            }
          },
        );
        await _waitFor(() => relay.activeRoomCount == 1);

        final second = await WebSocket.connect(
          'ws://127.0.0.1:$port/ws?self=replace-a&peer=replace-b',
        );
        sockets.add(second);
        second.listen((_) {});
        await firstDone.future.timeout(const Duration(seconds: 4));
        expect(firstCode, 4000);
        expect(firstReason, 'replaced');
        await _waitFor(
          () => relay.activeRoomCount == 1 && relay.activeConnections == 1,
          reason: 'должно остаться только новое ожидающее соединение',
        );
        final health = jsonDecode(
          (await _httpGet(port, '/health')).body,
        ) as Map<String, dynamic>;
        expect(health['rooms'], 1);
        expect(health['waitingEndpoints'], 1);
        expect(health['activeConnections'], 1);

        await _closeQuietly(second);
        await _waitFor(
          () => relay.activeRoomCount == 0 && relay.activeConnections == 0,
        );
      } finally {
        for (final socket in sockets) {
          await _closeQuietly(socket);
        }
        await relay.stop();
      }
    },
  );

  test('relay: логи не содержат device ID и roomKey', () async {
    final logs = <String>[];
    final relay = RelayServer(
      host: '127.0.0.1',
      port: 0,
      onLog: logs.add,
      pingInterval: Duration.zero,
    );
    await relay.start();
    final port = relay.boundPort;
    final sockets = <WebSocket>[];
    try {
      final a = await WebSocket.connect(
        'ws://127.0.0.1:$port/ws?self=alpha-secret-device&peer=beta-secret-device',
      );
      final b = await WebSocket.connect(
        'ws://127.0.0.1:$port/ws?self=beta-secret-device&peer=alpha-secret-device',
      );
      sockets.addAll(<WebSocket>[a, b]);
      a.listen((_) {});
      b.listen((_) {});
      await _waitFor(() => relay.activePairs == 1);
      await _closeQuietly(a);
      await _closeQuietly(b);
      await _waitFor(
        () => relay.activePairs == 0 && relay.activeConnections == 0,
      );
      expect(logs, isNotEmpty);
      for (final line in logs) {
        expect(line, isNot(contains('alpha-secret-device')));
        expect(line, isNot(contains('beta-secret-device')));
        expect(line, isNot(contains('|')));
      }
    } finally {
      for (final socket in sockets) {
        await _closeQuietly(socket);
      }
      await relay.stop();
    }
  });

  test(
    'relay: fragmentation + interleaved ping/pong и длины кадров 126/127',
    () async {
      final relay = RelayServer(
        host: '127.0.0.1',
        port: 0,
        maxFrameBytes: 256 * 1024,
        pingInterval: Duration.zero,
      );
      await relay.start();
      final port = relay.boundPort;
      final clients = <_RawWsClient>[];
      try {
        final pair = await _connectRawPair(port, 'frag-a', 'frag-b');
        clients.addAll(<_RawWsClient>[pair.a, pair.b]);
        await _waitFor(() => relay.activePairs == 1);

        pair.a.sendFrame(0x1, utf8.encode('Hel'), fin: false);
        pair.a.sendPing(const <int>[1, 2, 3]);
        pair.a.sendFrame(0x0, utf8.encode('lo '), fin: false);
        pair.a.sendFrame(0x0, utf8.encode('world'), fin: true);

        final pong = await pair.a.readUntilOpcode(0xA);
        expect(pong.fin, isTrue);
        expect(pong.payload, equals(const <int>[1, 2, 3]));
        final textFrame = await pair.b.readUntilOpcode(0x1);
        expect(textFrame.fin, isTrue);
        expect(utf8.decode(textFrame.payload), 'Hello world');

        final payload126 = List<int>.generate(126, (i) => i & 0xFF);
        final payload127 = List<int>.generate(70000, (i) => i & 0xFF);
        pair.a.sendBinary(payload126);
        pair.a.sendBinary(payload127);
        final f126 = await pair.b.readUntilOpcode(0x2);
        expect(f126.payload, equals(payload126));
        final f127 = await pair.b.readUntilOpcode(0x2);
        expect(f127.payload, equals(payload127));
        expect(relay.framesForwarded, 3);
        expect(relay.bytesForwarded, 11 + 126 + 70000);
      } finally {
        for (final client in clients) {
          await client.close();
        }
        await relay.stop();
      }
    },
  );

  test(
    'relay: границы maxFrameBytes — ровно max проходит, max+1 → 1009',
    () async {
      final relay = RelayServer(
        host: '127.0.0.1',
        port: 0,
        maxFrameBytes: 64,
        pingInterval: Duration.zero,
      );
      await relay.start();
      final port = relay.boundPort;
      final clients = <_RawWsClient>[];
      try {
        final exact = List<int>.generate(64, (i) => i & 0xFF);
        var pair = await _connectRawPair(port, 'edge-a', 'edge-b');
        clients.addAll(<_RawWsClient>[pair.a, pair.b]);
        await _waitFor(() => relay.activePairs == 1);

        pair.a.sendBinary(exact);
        final single = await pair.b.readUntilOpcode(0x2);
        expect(single.payload, equals(exact));

        pair.a.sendFrame(0x2, exact.sublist(0, 32), fin: false);
        pair.a.sendFrame(0x0, exact.sublist(32), fin: true);
        final fragmented = await pair.b.readUntilOpcode(0x2);
        expect(fragmented.payload, equals(exact));
        expect(relay.framesForwarded, 2);
        expect(relay.bytesForwarded, 128);

        await pair.a.close();
        await pair.b.close();
        await _waitFor(
          () => relay.activePairs == 0 && relay.activeConnections == 0,
        );

        pair = await _connectRawPair(port, 'edge-c', 'edge-d');
        clients.addAll(<_RawWsClient>[pair.a, pair.b]);
        await _waitFor(() => relay.activePairs == 1);
        pair.a.sendBinary(List<int>.filled(65, 7));
        var closeA = await pair.a.readClose();
        var closeB = await pair.b.readClose();
        expect(closeA.code, 1009);
        expect(closeB.code, 1009);
        await pair.a.close();
        await pair.b.close();
        await _waitFor(
          () => relay.activePairs == 0 && relay.activeConnections == 0,
        );

        pair = await _connectRawPair(port, 'edge-e', 'edge-f');
        clients.addAll(<_RawWsClient>[pair.a, pair.b]);
        await _waitFor(() => relay.activePairs == 1);
        pair.a.sendFrame(0x2, exact.sublist(0, 32), fin: false);
        pair.a.sendFrame(0x0, List<int>.filled(33, 8), fin: true);
        closeA = await pair.a.readClose();
        closeB = await pair.b.readClose();
        expect(closeA.code, 1009);
        expect(closeB.code, 1009);
        await _waitFor(
          () => relay.activePairs == 0 && relay.activeConnections == 0,
        );
        final metrics = await _httpGet(port, '/metrics');
        expect(
          metrics.body,
          contains('lansync_relay_rejected_total{reason="frame_too_large"} 2'),
        );
      } finally {
        for (final client in clients) {
          await client.close();
        }
        await relay.stop();
      }
    },
  );

  test('relay: протокольные ошибки — unmasked, invalid UTF-8, control len 126/127, close-handshake', () async {
    final relay = RelayServer(
      host: '127.0.0.1',
      port: 0,
      pingInterval: Duration.zero,
    );
    await relay.start();
    final port = relay.boundPort;
    final clients = <_RawWsClient>[];
    var counter = 0;
    try {
      Future<_CloseInfo> expectClose(
        void Function(_RawWsClient client) send, {
        int? code,
        String? reason,
      }) async {
        final client = await _RawWsClient.connect(
          port,
          'self=bad${counter++}&peer=target',
        );
        clients.add(client);
        send(client);
        final info = await client.readClose();
        if (code != null) {
          expect(info.code, code);
        }
        if (reason != null) {
          expect(info.reason, reason);
        }
        await client.close();
        await _waitFor(
          () => relay.activeConnections == 0 && relay.activeRoomCount == 0,
        );
        return info;
      }

      await expectClose(
        (c) => c.sendFrame(0x1, utf8.encode('hi'), masked: false),
        code: 1002,
        reason: 'client frame must be masked',
      );
      await expectClose(
        (c) => c.sendFrame(0x1, const <int>[0xC3, 0x28]),
        code: 1007,
        reason: 'invalid utf8',
      );
      await expectClose(
        (c) => c.sendRaw(const <int>[
          0x89,
          0x80 | 126,
          0x00,
          0x00,
          0x12,
          0x34,
          0x56,
          0x78,
        ]),
        code: 1002,
        reason: 'invalid control frame',
      );
      await expectClose(
        (c) => c.sendRaw(const <int>[
          0x89,
          0x80 | 127,
          0x00,
          0x00,
          0x00,
          0x00,
          0x00,
          0x00,
          0x00,
          0x00,
          0x12,
          0x34,
          0x56,
          0x78,
        ]),
        code: 1002,
        reason: 'invalid control frame',
      );

      // Корректный close-handshake: сервер эхом возвращает код и reason.
      await expectClose(
        (c) => c.sendClose(code: 1000, reason: 'bye'),
        code: 1000,
        reason: 'bye',
      );
      // Пустой close-кадр эхом возвращается пустым.
      final empty = await expectClose((c) => c.sendFrame(0x8, const <int>[]));
      expect(empty.code, isNull);
      expect(empty.reason, isNull);
      // Коды 3000..4999 допустимы на проводе.
      await expectClose(
        (c) => c.sendClose(code: 4000, reason: 'app'),
        code: 4000,
        reason: 'app',
      );
      // Недопустимые close-коды → 1002.
      for (final badCode in const <int>[
        999,
        1004,
        1005,
        1006,
        1015,
        2999,
        5000,
      ]) {
        await expectClose(
          (c) => c.sendClose(code: badCode),
          code: 1002,
          reason: 'invalid close code',
        );
      }
      // Длина close payload 1 → 1002.
      await expectClose(
        (c) => c.sendFrame(0x8, const <int>[0x03]),
        code: 1002,
        reason: 'invalid close frame',
      );
      // Невалидный UTF-8 в reason close-кадра → 1007.
      await expectClose(
        (c) => c.sendFrame(0x8, const <int>[0x03, 0xE8, 0xFF, 0xFE]),
        code: 1007,
        reason: 'invalid utf8',
      );
    } finally {
      for (final client in clients) {
        await client.close();
      }
      await relay.stop();
    }
  });

  test('encodeRelayClosePayload обрезает reason по границе UTF-8', () {
    final short = encodeRelayClosePayload(1000, 'ok');
    expect(short.sublist(0, 2), equals(const <int>[0x03, 0xE8]));
    expect(utf8.decode(short.sublist(2)), 'ok');

    final r1 = '${'a' * 121}😀';
    final p1 = encodeRelayClosePayload(1000, r1);
    expect(p1.length, 2 + 121);
    expect(utf8.decode(p1.sublist(2)), 'a' * 121);

    final r2 = '${'a' * 120}😀';
    final p2 = encodeRelayClosePayload(1000, r2);
    expect(p2.length, 2 + 120);
    expect(utf8.decode(p2.sublist(2)), 'a' * 120);

    final r3 = '${'a' * 122}é';
    final p3 = encodeRelayClosePayload(1000, r3);
    expect(p3.length, 2 + 122);
    expect(utf8.decode(p3.sublist(2)), 'a' * 122);

    final exact = 'a' * 123;
    final p4 = encodeRelayClosePayload(1000, exact);
    expect(p4.length, 2 + 123);
    expect(utf8.decode(p4.sublist(2)), exact);
  });

  test('relay: ping timeout закрывает соединение кодом 1001', () async {
    final relay = RelayServer(
      host: '127.0.0.1',
      port: 0,
      pingInterval: const Duration(milliseconds: 100),
    );
    await relay.start();
    final port = relay.boundPort;
    _RawWsClient? client;
    try {
      client = await _RawWsClient.connect(port, 'self=ping-a&peer=ping-b');
      var sawPing = false;
      _CloseInfo? closeInfo;
      while (true) {
        final frame = await client.readFrame(
          timeout: const Duration(seconds: 4),
        );
        if (frame.opcode == 0x9) {
          sawPing = true;
          continue;
        }
        if (frame.opcode == 0x8) {
          closeInfo = _parseClosePayload(frame.payload);
          break;
        }
      }
      expect(sawPing, isTrue);
      expect(closeInfo.code, 1001);
      expect(closeInfo.reason, 'ping timeout');
      await client.close();
      await _waitFor(
        () => relay.activeRoomCount == 0 && relay.activeConnections == 0,
      );
    } finally {
      await client?.close();
      await relay.stop();
    }
  });

  test('relay: partial frame timeout закрывает waiting и paired, учитывается в метриках', () async {
    final relay = RelayServer(
      host: '127.0.0.1',
      port: 0,
      maxFrameBytes: 1024,
      partialFrameTimeout: const Duration(milliseconds: 150),
      pingInterval: Duration.zero,
    );
    await relay.start();
    final port = relay.boundPort;
    final clients = <_RawWsClient>[];
    try {
      final waiting = await _RawWsClient.connect(
        port,
        'self=partial-w&peer=missing',
      );
      clients.add(waiting);
      await _waitFor(() => relay.activeRoomCount == 1);
      waiting.sendRaw(const <int>[
        0x81,
        0x80 | 100,
        0x12,
        0x34,
        0x56,
        0x78,
        0x00,
      ]);
      final waitingClose = await waiting.readClose();
      expect(waitingClose.code, 1008);
      expect(waitingClose.reason, 'frame timeout');
      await waiting.close();
      await _waitFor(
        () => relay.activeRoomCount == 0 && relay.activeConnections == 0,
      );
      expect(relay.frameTimeoutsTotal, 1);
      var metrics = await _httpGet(port, '/metrics');
      expect(metrics.body, contains('lansync_relay_frame_timeouts_total 1'));
      expect(
        metrics.body,
        contains('lansync_relay_rejected_total{reason="frame_timeout"} 1'),
      );

      final pair = await _connectRawPair(port, 'partial-a', 'partial-b');
      clients.addAll(<_RawWsClient>[pair.a, pair.b]);
      await _waitFor(() => relay.activePairs == 1);
      pair.a.sendRaw(const <int>[
        0x81,
        0x80 | 100,
        0x12,
        0x34,
        0x56,
        0x78,
        0x00,
      ]);
      final closeA = await pair.a.readClose();
      final closeB = await pair.b.readClose();
      expect(closeA.code, 1008);
      expect(closeA.reason, 'frame timeout');
      expect(closeB.code, 1008);
      expect(closeB.reason, 'frame timeout');
      await pair.a.close();
      await pair.b.close();
      await _waitFor(
        () => relay.activePairs == 0 && relay.activeConnections == 0,
      );
      expect(relay.frameTimeoutsTotal, 2);
      metrics = await _httpGet(port, '/metrics');
      expect(metrics.body, contains('lansync_relay_frame_timeouts_total 2'));
      final health = jsonDecode(
        (await _httpGet(port, '/health')).body,
      ) as Map<String, dynamic>;
      expect(health['frameTimeoutsTotal'], 2);
    } finally {
      for (final client in clients) {
        await client.close();
      }
      await relay.stop();
    }
  });

  test('relay: trustProxyHeaders валидирует X-Forwarded-For и не доверяет мусору', () async {
    final relay = RelayServer(
      host: '127.0.0.1',
      port: 0,
      trustProxyHeaders: true,
      maxConnectionsPerIp: 1,
      maxRoomsPerIp: 16,
    );
    await relay.start();
    final port = relay.boundPort;
    final sockets = <WebSocket>[];
    try {
      final s1 = await WebSocket.connect(
        'ws://127.0.0.1:$port/ws?self=x1&peer=y1',
        headers: const <String, dynamic>{
          'X-Forwarded-For': '203.0.113.9, 10.0.0.1',
        },
      );
      sockets.add(s1);
      s1.listen((_) {});
      await _waitFor(() => relay.activeConnections == 1);

      Object? error;
      try {
        final dup = await WebSocket.connect(
          'ws://127.0.0.1:$port/ws?self=x2&peer=y2',
          headers: const <String, dynamic>{
            'X-Forwarded-For': '203.0.113.9, 10.0.0.2',
          },
        );
        sockets.add(dup);
      } catch (e) {
        error = e;
      }
      expect(_wsErrorStatus(error!), HttpStatus.tooManyRequests);

      final s2 = await WebSocket.connect(
        'ws://127.0.0.1:$port/ws?self=x3&peer=y3',
        headers: const <String, dynamic>{'X-Forwarded-For': '203.0.113.10'},
      );
      sockets.add(s2);
      s2.listen((_) {});
      await _waitFor(() => relay.activeConnections == 2);

      await s1.close(1000, 'done');
      await _waitFor(() => relay.activeConnections == 1);

      // Некорректный XFF игнорируется — используется реальный peer (127.0.0.1).
      final s3 = await WebSocket.connect(
        'ws://127.0.0.1:$port/ws?self=x4&peer=y4',
        headers: const <String, dynamic>{'X-Forwarded-For': 'not-an-ip'},
      );
      sockets.add(s3);
      s3.listen((_) {});
      await _waitFor(() => relay.activeConnections == 2);

      error = null;
      try {
        final dup = await WebSocket.connect(
          'ws://127.0.0.1:$port/ws?self=x5&peer=y5',
          headers: const <String, dynamic>{'X-Forwarded-For': 'also bad'},
        );
        sockets.add(dup);
      } catch (e) {
        error = e;
      }
      expect(_wsErrorStatus(error!), HttpStatus.tooManyRequests);

      final metrics = await _httpGet(port, '/metrics');
      expect(
        metrics.body,
        contains(
          'lansync_relay_rejected_total{reason="ip_connection_limit"} 2',
        ),
      );
    } finally {
      for (final socket in sockets) {
        await _closeQuietly(socket);
      }
      await relay.stop();
    }
  });

  test(
    'relay: конкурентные upgrade не превышают maxRooms и maxRoomsPerIp',
    () async {
      Future<List<Object>> race(
        RelayServer relay,
        int port,
        String prefix,
      ) async {
        final results = <Object>[];
        await Future.wait(
          List<Future<void>>.generate(8, (i) async {
            try {
              final socket = await WebSocket.connect(
                'ws://127.0.0.1:$port/ws?self=$prefix-a$i&peer=$prefix-b$i',
              ).timeout(const Duration(seconds: 5));
              socket.listen((_) {});
              results.add(socket);
            } catch (error) {
              results.add(error);
            }
          }),
        );
        return results;
      }

      final relay1 = RelayServer(
        host: '127.0.0.1',
        port: 0,
        maxRooms: 1,
        maxRoomsPerIp: 16,
        maxConnectionsPerIp: 16,
        maxConnectionsTotal: 32,
        pingInterval: Duration.zero,
      );
      await relay1.start();
      final port1 = relay1.boundPort;
      final opened1 = <WebSocket>[];
      try {
        final results = await race(relay1, port1, 'rooms');
        opened1.addAll(results.whereType<WebSocket>());
        final errors = results.whereType<WebSocketException>().toList();
        expect(opened1, hasLength(1));
        expect(errors, hasLength(7));
        expect(
          errors.every(
            (e) => e.httpStatusCode == HttpStatus.serviceUnavailable,
          ),
          isTrue,
        );
        expect(relay1.activeRoomCount, 1);
        final metrics = await _httpGet(port1, '/metrics');
        expect(
          metrics.body,
          contains('lansync_relay_rejected_total{reason="too_many_rooms"} 7'),
        );
      } finally {
        for (final socket in opened1) {
          await _closeQuietly(socket);
        }
        await relay1.stop();
      }

      final relay2 = RelayServer(
        host: '127.0.0.1',
        port: 0,
        maxRooms: 16,
        maxRoomsPerIp: 1,
        maxConnectionsPerIp: 16,
        maxConnectionsTotal: 32,
        pingInterval: Duration.zero,
      );
      await relay2.start();
      final port2 = relay2.boundPort;
      final opened2 = <WebSocket>[];
      try {
        final results = await race(relay2, port2, 'roomsip');
        opened2.addAll(results.whereType<WebSocket>());
        final errors = results.whereType<WebSocketException>().toList();
        expect(opened2, hasLength(1));
        expect(errors, hasLength(7));
        expect(
          errors.every((e) => e.httpStatusCode == HttpStatus.tooManyRequests),
          isTrue,
        );
        expect(relay2.activeRoomCount, 1);
        final metrics = await _httpGet(port2, '/metrics');
        expect(
          metrics.body,
          contains('lansync_relay_rejected_total{reason="ip_room_limit"} 7'),
        );
      } finally {
        for (final socket in opened2) {
          await _closeQuietly(socket);
        }
        await relay2.stop();
      }
    },
  );

  test('relay: stop() во время in-flight upgrade не уводит счётчики в минус; restart', () async {
    final relay = RelayServer(
      host: '127.0.0.1',
      port: 0,
      shutdownGracePeriod: const Duration(milliseconds: 100),
      pingInterval: Duration.zero,
    );
    await relay.start();
    final port = relay.boundPort;
    final attempts = <Future<void>>[];
    final rawSockets = <Socket>[];
    try {
      for (var i = 0; i < 8; i++) {
        final raw = await Socket.connect('127.0.0.1', port);
        raw.add(latin1.encode(_rawUpgradeRequest('self=raw-a$i&peer=raw-b$i')));
        rawSockets.add(raw);
      }
      for (var i = 0; i < 30; i++) {
        attempts.add(() async {
          try {
            final ws = await WebSocket.connect(
              'ws://127.0.0.1:$port/ws?self=race-a$i&peer=race-b$i',
            ).timeout(const Duration(seconds: 4));
            ws.listen((_) {}, onError: (_) {});
            await ws.close().timeout(const Duration(seconds: 1));
          } catch (_) {}
        }());
      }
      final stopping = relay.stop();
      await Future.wait(attempts).timeout(const Duration(seconds: 8));
      await stopping.timeout(const Duration(seconds: 8));
      expect(relay.reservedConnections, 0);
      expect(relay.reservedRooms, 0);
      expect(relay.activeConnections, 0);
      expect(relay.activeSockets, 0);
      expect(relay.ready, isFalse);
      expect(relay.draining, isFalse);
      final snapshot = relay.healthSnapshot;
      expect(snapshot['status'], 'not_ready');
      expect(snapshot['ready'], isFalse);
      expect(snapshot['draining'], isFalse);
      expect(snapshot['reservedConnections'], 0);
    } finally {
      for (final raw in rawSockets) {
        raw.destroy();
      }
      if (relay.ready || relay.draining) {
        await relay.stop();
      }
    }

    // Рестарт на том же экземпляре сервера.
    await relay.start();
    final port2 = relay.boundPort;
    try {
      final ready = await _httpGet(port2, '/readyz');
      expect(ready.status, HttpStatus.ok);
      expect(
        jsonDecode(ready.body),
        equals(<String, dynamic>{'status': 'ready'}),
      );
      final health = jsonDecode(
        (await _httpGet(port2, '/health')).body,
      ) as Map<String, dynamic>;
      expect(health['status'], 'ok');
      expect(health['ready'], isTrue);
      expect(health['draining'], isFalse);
    } finally {
      await relay.stop();
    }
    expect(relay.ready, isFalse);
    expect(relay.draining, isFalse);
    expect(relay.healthSnapshot['status'], 'not_ready');
  });

  test('relay: несколько sweepIdleRooms, активность control-кадра и точные счётчики', () async {
    var now = DateTime.utc(2026, 1, 1, 12);
    final relay = RelayServer(
      host: '127.0.0.1',
      port: 0,
      roomIdleTtl: const Duration(seconds: 30),
      sweepInterval: const Duration(hours: 1),
      clock: () => now,
      pingInterval: Duration.zero,
    );
    await relay.start();
    final port = relay.boundPort;
    final clients = <_RawWsClient>[];
    try {
      for (var i = 0; i < 3; i++) {
        final client = await _RawWsClient.connect(port, 'self=s$i&peer=m$i');
        clients.add(client);
      }
      await _waitFor(
        () =>
            relay.activeRoomCount == 3 &&
            relay.activeConnections == 3 &&
            relay.waitingEndpointCount == 3,
      );
      var health = jsonDecode(
        (await _httpGet(port, '/health')).body,
      ) as Map<String, dynamic>;
      expect(health['rooms'], 3);
      expect(health['waitingEndpoints'], 3);
      expect(health['activeConnections'], 3);
      expect(health['activePairs'], 0);

      now = now.add(const Duration(seconds: 20));
      expect(relay.sweepIdleRooms(), 0);

      // Второе соединение проявляет активность ping/pong.
      clients[1].sendPing(const <int>[7]);
      final pong = await clients[1].readUntilOpcode(0xA);
      expect(pong.payload, equals(const <int>[7]));

      now = now.add(const Duration(seconds: 20));
      expect(relay.sweepIdleRooms(), 2);
      await clients[0].readClose().timeout(const Duration(seconds: 4));
      await clients[2].readClose().timeout(const Duration(seconds: 4));
      await clients[0].close();
      await clients[2].close();
      // Обновляем ожидания: комнаты 0 и 2 закрыты, 1 жива.
      await _waitFor(
        () => relay.activeRoomCount == 1 && relay.activeConnections == 1,
      );
      expect(relay.roomsExpiredTotal, 2);
      health = jsonDecode(
        (await _httpGet(port, '/health')).body,
      ) as Map<String, dynamic>;
      expect(health['rooms'], 1);
      expect(health['waitingEndpoints'], 1);
      expect(health['activeConnections'], 1);
      expect(health['roomsExpiredTotal'], 2);
      var metrics = await _httpGet(port, '/metrics');
      expect(metrics.body, contains('lansync_relay_rooms_expired_total 2'));

      final more = relay.sweepIdleRooms(now.add(const Duration(seconds: 31)));
      expect(more, 1);
      final close2 = await clients[1].readClose().timeout(
        const Duration(seconds: 4),
      );
      expect(close2.code, 4001);
      expect(close2.reason, 'idle timeout');
      await _waitFor(
        () => relay.activeRoomCount == 0 && relay.activeConnections == 0,
      );
      expect(relay.roomsExpiredTotal, 3);
      metrics = await _httpGet(port, '/metrics');
      expect(metrics.body, contains('lansync_relay_rooms_expired_total 3'));
      expect(metrics.body, contains('lansync_relay_rooms 0'));
      expect(metrics.body, contains('lansync_relay_waiting_endpoints 0'));
      expect(metrics.body, contains('lansync_relay_active_connections 0'));
    } finally {
      for (final client in clients) {
        await client.close();
      }
      await relay.stop();
    }
  });
}
