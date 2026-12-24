import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/network/quickshare/quick_share_service.dart';

class _EventSink {
  _EventSink(QuickShareService service) {
    _sub = service.events.listen((event) {
      events.add(event);
      if (event.type == 'fileReceived') {
        files.add(Map<String, dynamic>.from(event.data));
      }
      if (event.type == 'textReceived') {
        texts.add('${event.data['text'] ?? ''}');
      }
    });
  }

  late final StreamSubscription<QuickShareEvent> _sub;
  final List<QuickShareEvent> events = <QuickShareEvent>[];
  final List<Map<String, dynamic>> files = <Map<String, dynamic>>[];
  final List<String> texts = <String>[];

  Future<void> dispose() => _sub.cancel();
}

Future<void> _waitFor(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final watch = Stopwatch()..start();
  while (!condition()) {
    if (watch.elapsed > timeout) {
      fail('Условие не выполнилось за $timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Quick Share: QR и параметры', () {
    test('buildQrPayload/parseQrPayload roundtrip и ошибки', () {
      final payload = buildQrPayload(
        host: '192.168.1.42',
        port: 48740,
        sessionId: 'abc123',
        pin: '012345',
      );
      expect(payload, startsWith('lansync-share://v1?'));
      final parsed = parseQrPayload(payload);
      expect(parsed.host, '192.168.1.42');
      expect(parsed.port, 48740);
      expect(parsed.sessionId, 'abc123');
      expect(parsed.pin, '012345');

      expect(
        () => parseQuickShareTargetFromInput('не ссылка'),
        throwsA(isA<QuickShareException>()),
      );
      expect(
        () => parseQrPayload('https://example.com/x'),
        throwsA(isA<QuickShareException>()),
      );
      expect(
        () => parseQrPayload(
          'lansync-share://v1?host=1.2.3.4&port=99999&sid=x&pin=123456',
        ),
        throwsA(isA<QuickShareException>()),
      );
      expect(
        () => parseQrPayload(
          'lansync-share://v1?host=1.2.3.4&port=5000&sid=x&pin=abc',
        ),
        throwsA(isA<QuickShareException>()),
      );
    });
  });

  group('Quick Share: приём и отправка через loopback', () {
    late Directory tempDir;
    late Directory downloadsDir;
    late QuickShareService receiver;
    late QuickShareService sender;
    late _EventSink events;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('lansync_qs_');
      downloadsDir = Directory('${tempDir.path}/downloads');
      await downloadsDir.create(recursive: true);
      receiver = QuickShareService(
        deviceName: 'Test-PC',
        platform: 'windows',
        downloadsDirProvider: () async => downloadsDir,
      );
      sender = QuickShareService(deviceName: 'Test-Phone', platform: 'android');
      events = _EventSink(receiver);
    });

    tearDown(() async {
      await events.dispose();
      await receiver.dispose();
      await sender.dispose();
      try {
        await tempDir.delete(recursive: true);
      } catch (_) {}
    });

    test('сессия приёма генерирует PIN/QR и закрывается по таймауту', () async {
      final session = await receiver.openForReceiving(
        ttl: const Duration(milliseconds: 250),
        enableMdns: false,
      );
      expect(session.pin, matches(RegExp(r'^\d{6}$')));
      expect(session.sessionId, hasLength(32));
      expect(session.port, greaterThan(0));
      expect(session.localUrl, contains('127.0.0.1'));
      expect(session.iterations, greaterThanOrEqualTo(100000));
      expect(session.qrPayload, contains(session.pin));
      expect(receiver.isReceiving, isTrue);
      final target = parseQrPayload(session.qrPayload);
      expect(target.sessionId, session.sessionId);

      await _waitFor(
        () =>
            !receiver.isReceiving &&
            events.events.any(
              (e) => e.type == 'sessionClosed' && e.data['reason'] == 'timeout',
            ),
        timeout: const Duration(seconds: 3),
      );
      expect(receiver.receivingSession, isNull);
      expect(receiver.activeKeyCount, 0);
      expect(
        events.events.any(
          (e) => e.type == 'sessionClosed' && e.data['reason'] == 'timeout',
        ),
        isTrue,
      );
    });

    test('отправка текста доставляется приёмнику', () async {
      final session = await receiver.openForReceiving(enableMdns: false);
      final result = await sender.send(
        target: QuickShareTarget(
          host: '127.0.0.1',
          port: session.port,
          sessionId: session.sessionId,
          pin: session.pin,
        ),
        text: 'Привет, LAN Sync!',
      );
      expect(result.sentText, isTrue);
      expect(result.sentFiles, isEmpty);
      await _waitFor(() => events.texts.isNotEmpty);
      expect(events.texts.single, 'Привет, LAN Sync!');
      await receiver.closeReceiving();
      expect(receiver.activeKeyCount, 0);
    });

    test(
      'отправка файлов: содержимое, прогресс, уникальные имена и SHA',
      () async {
        final small = File('${tempDir.path}/photo.jpg');
        await small.writeAsBytes(List<int>.generate(1024, (i) => i % 251));
        final large = File('${tempDir.path}/clip.bin');
        await large.writeAsBytes(
          List<int>.generate(200 * 1024, (i) => (i * 31) % 256),
        );
        // Занятое имя: приёмник должен выбрать уникальное.
        await File('${downloadsDir.path}/photo.jpg').writeAsString('old');
        final spaced = File('${tempDir.path}/ spaced name.txt');
        await spaced.writeAsString('hello quick share');

        final session = await receiver.openForReceiving(enableMdns: false);
        final progress = <QuickShareSendProgress>[];
        final result = await sender.send(
          target: QuickShareTarget(
            host: '127.0.0.1',
            port: session.port,
            sessionId: session.sessionId,
            pin: session.pin,
          ),
          filePaths: <String>[small.path, large.path, spaced.path],
          text: 'caption',
          onProgress: progress.add,
        );
        expect(result.sentFiles, hasLength(3));
        expect(result.sentText, isTrue);
        expect(progress, isNotEmpty);
        expect(progress.any((p) => p.sentBytes > 0), isTrue);
        expect(progress.last.done, isTrue);
        await _waitFor(() => events.files.length == 3);

        final names = events.files.map((f) => '${f['name']}').toList();
        expect(names, contains('photo (1).jpg'));
        expect(names, contains('clip.bin'));
        expect(names, contains('spaced name.txt'));
        final savedPhoto = File('${downloadsDir.path}/photo (1).jpg');
        expect(await savedPhoto.readAsBytes(), await small.readAsBytes());
        final savedClip = File('${downloadsDir.path}/clip.bin');
        final clipBytes = await savedClip.readAsBytes();
        expect(clipBytes.length, 200 * 1024);
        expect(clipBytes[127], (127 * 31) % 256);
        expect(
          await File('${downloadsDir.path}/spaced name.txt').readAsString(),
          'hello quick share',
        );
        // .part файлы не должны оставаться.
        final leftovers = downloadsDir
            .listSync()
            .whereType<File>()
            .where((f) => f.path.endsWith('.part'))
            .toList();
        expect(leftovers, isEmpty);
        await receiver.closeReceiving();
      },
    );

    test(
      'неверный PIN отклоняется, после серии ошибок включается rate-limit',
      () async {
        final session = await receiver.openForReceiving(enableMdns: false);
        final badTarget = QuickShareTarget(
          host: '127.0.0.1',
          port: session.port,
          sessionId: session.sessionId,
          pin: '000000',
        );
        // Если сгенерированный PIN случайно 000000 — заменим на заведомо иной.
        final wrongPin = session.pin == '000000' ? '111111' : '000000';
        final wrongTarget = QuickShareTarget(
          host: '127.0.0.1',
          port: session.port,
          sessionId: session.sessionId,
          pin: wrongPin,
        );
        for (var i = 0; i < 5; i++) {
          await expectLater(
            sender.send(target: wrongTarget, text: 'x'),
            throwsA(isA<QuickShareException>()),
          );
        }
        expect(receiver.totalAuthFailures, 5);
        // После 5 ошибок с IP авторизация блокируется даже с верным PIN.
        await expectLater(
          sender.send(target: badTarget.copyWithPin(session.pin), text: 'x'),
          throwsA(isA<QuickShareException>()),
        );
        expect(events.texts, isEmpty);
      },
    );

    test(
      'пустой запрос/несуществующий файл/недоступный сервер отклоняются',
      () async {
        await expectLater(
          sender.send(
            target: const QuickShareTarget(
              host: '127.0.0.1',
              port: 1,
              sessionId: 'x',
              pin: '123456',
            ),
          ),
          throwsA(isA<QuickShareException>()),
        );
        await expectLater(
          sender.send(
            target: const QuickShareTarget(
              host: '127.0.0.1',
              port: 1,
              sessionId: 'x',
              pin: '123456',
            ),
            filePaths: <String>['${tempDir.path}/missing.bin'],
          ),
          throwsA(isA<QuickShareException>()),
        );
        final session = await receiver.openForReceiving(enableMdns: false);
        await expectLater(
          sender.send(
            target: QuickShareTarget(
              host: '127.0.0.1',
              port: session.port,
              sessionId: session.sessionId,
              pin: session.pin,
            ),
            text: '   ',
          ),
          throwsA(isA<QuickShareException>()),
        );
      },
    );

    test('подменённый SHA-256 отклоняется, .part удаляется', () async {
      final session = await receiver.openForReceiving(enableMdns: false);
      final socket = await WebSocket.connect(
        'ws://127.0.0.1:${session.port}/ws',
      );
      final iterator = StreamIterator<dynamic>(socket);
      expect(await iterator.moveNext(), isTrue);
      final hello = jsonDecode('${iterator.current}') as Map<String, dynamic>;
      final sid = '${hello['sid']}';
      final salt = base64Decode('${hello['salt']}');
      final iterations = (hello['iterations'] as num).toInt();
      final nonce = '${hello['nonce']}';
      final pbkdf2 = Pbkdf2(
        macAlgorithm: Hmac.sha256(),
        iterations: iterations,
        bits: 256,
      );
      final key = await pbkdf2.deriveKey(
        secretKey: SecretKey(utf8.encode(session.pin)),
        nonce: salt,
      );
      final keyBytes = await key.extractBytes();
      final proof = base64Encode(
        crypto.Hmac(
          crypto.sha256,
          keyBytes,
        ).convert(utf8.encode('lansync-share-auth|$sid|client|$nonce')).bytes,
      );
      socket.add(
        jsonEncode(<String, dynamic>{
          'type': 'auth',
          'sid': sid,
          'name': 'Raw',
          'platform': 'test',
          'proof': proof,
        }),
      );
      expect(await iterator.moveNext(), isTrue);
      final authOk = jsonDecode('${iterator.current}') as Map<String, dynamic>;
      expect(authOk['type'], 'auth_ok');

      final aes = AesGcm.with256bits();
      final aad = utf8.encode('lansync-share|$sid');
      Future<void> sendControl(Map<String, dynamic> map) async {
        final plain = Uint8List.fromList(<int>[
          1,
          ...utf8.encode(jsonEncode(map)),
        ]);
        final box = await aes.encrypt(
          plain,
          secretKey: SecretKey(keyBytes),
          nonce: aes.newNonce(),
          aad: aad,
        );
        socket.add(box.concatenation());
      }

      Future<void> sendChunk(List<int> data) async {
        final plain = Uint8List(1 + data.length)
          ..[0] = 2
          ..setRange(1, 1 + data.length, data);
        final box = await aes.encrypt(
          plain,
          secretKey: SecretKey(keyBytes),
          nonce: aes.newNonce(),
          aad: aad,
        );
        socket.add(box.concatenation());
      }

      await sendControl(<String, dynamic>{
        'type': 'offer',
        'id': 1,
        'text': '',
        'items': <Map<String, dynamic>>[
          <String, dynamic>{'name': 'bad.bin', 'size': 4},
        ],
      });
      expect(await iterator.moveNext(), isTrue);
      await sendControl(<String, dynamic>{
        'type': 'file_begin',
        'id': 2,
        'index': 0,
        'name': 'bad.bin',
        'size': 4,
      });
      expect(await iterator.moveNext(), isTrue);
      await sendChunk(<int>[1, 2, 3, 4]);
      await sendControl(<String, dynamic>{
        'type': 'file_end',
        'id': 3,
        'index': 0,
        'sha256': '0'.padRight(64, '0'),
      });
      expect(await iterator.moveNext(), isTrue);
      final raw = iterator.current as List<int>;
      final box = SecretBox.fromConcatenation(
        raw,
        nonceLength: 12,
        macLength: 16,
      );
      final clear = await aes.decrypt(
        box,
        secretKey: SecretKey(keyBytes),
        aad: aad,
      );
      final response =
          jsonDecode(utf8.decode(clear.sublist(1))) as Map<String, dynamic>;
      expect(response['type'], 'ack');
      expect(response['ok'], isFalse);
      expect(events.files.where((f) => f['name'] == 'bad.bin'), isEmpty);
      final leftovers = downloadsDir
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.part'))
          .toList();
      expect(leftovers, isEmpty);
      await iterator.cancel();
      await socket.close();
    });

    test('dispose идемпотентен, после закрытия приём недоступен', () async {
      final session = await receiver.openForReceiving(enableMdns: false);
      await receiver.closeReceiving();
      await receiver.closeReceiving();
      expect(receiver.isReceiving, isFalse);
      await expectLater(
        sender.send(
          target: QuickShareTarget(
            host: '127.0.0.1',
            port: session.port,
            sessionId: session.sessionId,
            pin: session.pin,
          ),
          text: 'after close',
        ),
        throwsA(isA<QuickShareException>()),
      );
      await receiver.dispose();
      await receiver.dispose();
      expect(receiver.isDisposed, isTrue);
      await expectLater(
        receiver.openForReceiving(enableMdns: false),
        throwsA(isA<QuickShareException>()),
      );
      await expectLater(
        sender.send(
          target: const QuickShareTarget(
            host: '127.0.0.1',
            port: 1,
            sessionId: 'x',
            pin: '123456',
          ),
          text: 'x',
        ),
        throwsA(isA<QuickShareException>()),
      );
    });
  });
}

extension on QuickShareTarget {
  QuickShareTarget copyWithPin(String pin) =>
      QuickShareTarget(host: host, port: port, sessionId: sessionId, pin: pin);
}
