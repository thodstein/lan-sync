import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/v2/agent/kill_switch.dart';
import 'package:lan_sync/v2/agent/voice_models.dart';
import 'package:lan_sync/v2/agent/voice_screen_agent.dart';
import 'package:lan_sync/v2/pro/pro_modules.dart';

AesGcmClipboardCipher _clipCipher([int seed = 1]) {
  return AesGcmClipboardCipher(List<int>.generate(32, (index) => seed + index));
}

class _FakeClipboardAdapter implements ContinuityClipboardAdapter {
  final StreamController<ClipboardChange> _controller =
      StreamController<ClipboardChange>.broadcast();
  String? text;
  Uint8List? image;
  bool listening = false;
  int startListeningCount = 0;
  int stopListeningCount = 0;
  int clearCalls = 0;
  int writeTextCalls = 0;
  int writeImageCalls = 0;

  @override
  String get platformName => 'fake-clipboard';

  @override
  Stream<ClipboardChange> get changes => _controller.stream;

  void emit(ClipboardChange change) {
    _controller.add(change);
  }

  @override
  Future<void> startListening() async {
    listening = true;
    startListeningCount++;
  }

  @override
  Future<void> stopListening() async {
    listening = false;
    stopListeningCount++;
  }

  @override
  Future<String?> readText() async => text;

  @override
  Future<Uint8List?> readImage() async => image;

  @override
  Future<void> writeText(String value) async {
    writeTextCalls++;
    text = value;
    image = null;
  }

  @override
  Future<void> writeImage(Uint8List bytes) async {
    writeImageCalls++;
    image = bytes;
    text = null;
  }

  @override
  Future<void> clear() async {
    clearCalls++;
    text = null;
    image = null;
  }

  Future<void> dispose() => _controller.close();
}

class _FakeClipboardTransport implements ClipboardTransport {
  final StreamController<ClipboardEnvelope> _controller =
      StreamController<ClipboardEnvelope>.broadcast();
  final List<ClipboardEnvelope> sent = <ClipboardEnvelope>[];

  @override
  Stream<ClipboardEnvelope> get incoming => _controller.stream;

  @override
  Future<void> send(ClipboardEnvelope envelope) async {
    sent.add(envelope);
  }

  void deliver(ClipboardEnvelope envelope) {
    _controller.add(envelope);
  }

  @override
  Future<void> dispose() async {
    if (!_controller.isClosed) {
      await _controller.close();
    }
  }
}

class _ClipNode {
  _ClipNode({
    required this.kv,
    required this.adapter,
    required this.transport,
    required this.history,
    required this.service,
  });

  final InMemoryProKvStore kv;
  final _FakeClipboardAdapter adapter;
  final _FakeClipboardTransport transport;
  final ClipboardHistoryStore history;
  final ContinuityClipboardService service;
}

_ClipNode _createClipNode({
  required String deviceId,
  required Set<String> authorized,
  required ClipboardCipher cipher,
  required DateTime Function() clock,
  ContinuityClipboardConfig config = const ContinuityClipboardConfig(
    sensitiveTtl: Duration(seconds: 30),
    maxTextChars: 10000,
    maxImageBytes: 1024 * 1024,
    maxEnvelopeCiphertextChars: 2 * 1024 * 1024,
  ),
  bool useSensitiveTimers = false,
}) {
  final kv = InMemoryProKvStore();
  final adapter = _FakeClipboardAdapter();
  final transport = _FakeClipboardTransport();
  final history = ClipboardHistoryStore(
    kvStore: kv,
    cipher: cipher,
    clock: clock,
  );
  final service = ContinuityClipboardService(
    senderDeviceId: deviceId,
    authorizedDeviceIds: authorized,
    cipher: cipher,
    transport: transport,
    clipboard: adapter,
    history: history,
    config: config,
    useSensitiveTimers: useSensitiveTimers,
    clock: clock,
  );
  return _ClipNode(
    kv: kv,
    adapter: adapter,
    transport: transport,
    history: history,
    service: service,
  );
}

ClipboardEnvelope _envelopeWith({
  required ClipboardEnvelope base,
  String? id,
  String? sender,
  int? seq,
  int? timestampMs,
  String? ciphertext,
}) {
  return ClipboardEnvelope(
    id: id ?? base.id,
    senderDeviceId: sender ?? base.senderDeviceId,
    seq: seq ?? base.seq,
    timestampMs: timestampMs ?? base.timestampMs,
    contentType: base.contentType,
    ciphertext: ciphertext ?? base.ciphertext,
  );
}

Future<ClipboardEnvelope> _encryptPayload({
  required ClipboardCipher cipher,
  required String id,
  required String sender,
  required int seq,
  required DateTime timestamp,
  required Map<String, dynamic> payload,
}) async {
  final ts = timestamp.toUtc().millisecondsSinceEpoch;
  final aad = '$id|$sender|$seq|$ts';
  final ciphertext = await cipher.encryptText(jsonEncode(payload), aad: aad);
  return ClipboardEnvelope(
    id: id,
    senderDeviceId: sender,
    seq: seq,
    timestampMs: ts,
    contentType: 'text',
    ciphertext: ciphertext,
  );
}

class _FakeRpaInput implements InputExecutor {
  final List<ScreenPoint> clicks = <ScreenPoint>[];
  final List<ScreenPoint> doubleClicks = <ScreenPoint>[];
  final List<ScreenPoint> moves = <ScreenPoint>[];
  final List<String> typedTexts = <String>[];
  final List<List<String>> hotkeys = <List<String>>[];
  final List<ScreenPoint> scrolls = <ScreenPoint>[];
  final List<String> focusedWindows = <String>[];
  int clickAttempts = 0;
  int failClicksRemaining = 0;
  int emergencyStopCount = 0;
  int disposeCount = 0;
  void Function()? onClick;

  @override
  Future<void> moveMouse(double x, double y) async {
    moves.add(ScreenPoint(x, y));
  }

  @override
  Future<void> click(
    double x,
    double y, {
    MouseButton button = MouseButton.left,
    int count = 1,
  }) async {
    clickAttempts++;
    if (failClicksRemaining > 0) {
      failClicksRemaining--;
      throw const InputExecutionException('Имитация сбоя ввода');
    }
    clicks.add(ScreenPoint(x, y));
    onClick?.call();
  }

  @override
  Future<void> doubleClick(double x, double y) async {
    doubleClicks.add(ScreenPoint(x, y));
  }

  @override
  Future<void> scroll(double dx, double dy) async {
    scrolls.add(ScreenPoint(dx, dy));
  }

  @override
  Future<void> typeText(String text) async {
    typedTexts.add(text);
  }

  @override
  Future<void> pressHotkey(List<String> keys) async {
    hotkeys.add(List<String>.of(keys));
  }

  @override
  Future<void> focusWindow(String titleOrProcess) async {
    focusedWindows.add(titleOrProcess);
  }

  @override
  Future<void> emergencyStop() async {
    emergencyStopCount++;
  }

  @override
  Future<void> dispose() async {
    disposeCount++;
  }
}

class _FakeRpaEventSource implements RpaEventSource {
  final StreamController<RpaRawEvent> _controller =
      StreamController<RpaRawEvent>.broadcast();
  int startCount = 0;
  int stopCount = 0;

  @override
  Stream<RpaRawEvent> get events => _controller.stream;

  void emit(RpaRawEvent event) {
    _controller.add(event);
  }

  @override
  Future<void> startRecording() async {
    startCount++;
  }

  @override
  Future<void> stopRecording() async {
    stopCount++;
  }

  Future<void> dispose() => _controller.close();
}

class _FakeRpaLookup implements RpaWindowLookup {
  RpaElementInfo? elementAtResult;
  RpaElementInfo? queryResult;
  int? succeedOnCall;
  int queryCalls = 0;
  final List<RpaElementQuery> queries = <RpaElementQuery>[];

  @override
  Future<RpaElementInfo?> elementAt(double x, double y) async {
    return elementAtResult;
  }

  @override
  Future<RpaElementInfo?> findByQuery(RpaElementQuery query) async {
    queryCalls++;
    queries.add(query);
    final succeed = succeedOnCall;
    if (succeed != null) {
      return queryCalls >= succeed ? queryResult : null;
    }
    return queryResult;
  }
}

void main() {
  group('Continuity Clipboard', () {
    test(
      'фильтр секретов: пароль, карта/Luhn, CVV, OTP, ключ, seed, токен',
      () {
        expect(
          SecretFilter.inspect('password: hunter2').kind,
          SensitiveKind.password,
        );
        expect(
          SecretFilter.inspect('пароль: qwerty123').kind,
          SensitiveKind.password,
        );
        expect(SecretFilter.isLuhnValid('4111111111111111'), isTrue);
        expect(SecretFilter.isLuhnValid('4111111111111112'), isFalse);
        expect(
          SecretFilter.inspect('карта 4111 1111 1111 1111').kind,
          SensitiveKind.bankCard,
        );
        expect(SecretFilter.inspect('4111 1111 1111 1112').sensitive, isFalse);
        expect(SecretFilter.inspect('CVV: 123').kind, SensitiveKind.cvv);
        expect(
          SecretFilter.inspect('Код подтверждения: 482913').kind,
          SensitiveKind.otpCode,
        );
        expect(SecretFilter.inspect('482913').kind, SensitiveKind.otpCode);
        expect(
          SecretFilter.inspect(
            '-----BEGIN PRIVATE KEY-----\nMIIE...\n-----END PRIVATE KEY-----',
          ).kind,
          SensitiveKind.privateKey,
        );
        expect(
          SecretFilter.inspect(
            'seed phrase: abandon ability able about above absent absorb '
            'abstract absurd abuse access accident',
          ).kind,
          SensitiveKind.seedPhrase,
        );
        expect(
          SecretFilter.inspect(
            'abandon ability able about above absent absorb abstract absurd '
            'abuse access accident',
          ).kind,
          SensitiveKind.seedPhrase,
        );
        expect(
          SecretFilter.inspect('sk-abcdefghijklmnopqrstuvwxyz123456').kind,
          SensitiveKind.token,
        );
        expect(
          SecretFilter.inspect('Bearer abcdefghijklmnopqrstuvwxyz123456').kind,
          SensitiveKind.token,
        );
        expect(
          SecretFilter.inspect('Привет! Встреча в 15:00 у офиса.').sensitive,
          isFalse,
        );

        expect(
          ClipboardClassifier.detectTextType('https://example.com/a'),
          ClipboardContentType.link,
        );
        expect(
          ClipboardClassifier.detectTextType('a\tb\n1\t2'),
          ClipboardContentType.table,
        );
        expect(
          ClipboardClassifier.detectTextType('| a | b |\n| 1 | 2 |'),
          ClipboardContentType.table,
        );
        expect(
          ClipboardClassifier.detectTextType('просто текст'),
          ClipboardContentType.text,
        );
        final image = ClipboardPayload.fromImage(
          Uint8List.fromList(<int>[1, 2, 3]),
          width: 10,
          height: 10,
        );
        expect(image.type, ClipboardContentType.image);
      },
    );

    test(
      'шифр AES-256-GCM: roundtrip и отказ при неверном ключе/AAD',
      () async {
        final cipher = _clipCipher();
        final encrypted = await cipher.encryptText('секрет', aad: 'aad-1');
        expect(encrypted, isNot(contains('секрет')));
        expect(await cipher.decryptText(encrypted, aad: 'aad-1'), 'секрет');
        await expectLater(
          cipher.decryptText(encrypted, aad: 'aad-2'),
          throwsA(isA<ClipboardCipherException>()),
        );
        final wrongKey = _clipCipher(99);
        await expectLater(
          wrongKey.decryptText(encrypted, aad: 'aad-1'),
          throwsA(isA<ClipboardCipherException>()),
        );
      },
    );

    test(
      'E2EE roundtrip текста/ссылки/таблицы/картинки, replay и подмена',
      () async {
        var now = DateTime.utc(2026, 1, 1, 12);
        final cipher = _clipCipher();
        final nodeA = _createClipNode(
          deviceId: 'pc',
          authorized: const <String>{'android'},
          cipher: cipher,
          clock: () => now,
        );
        final nodeB = _createClipNode(
          deviceId: 'android',
          authorized: const <String>{'pc'},
          cipher: cipher,
          clock: () => now,
        );
        addTearDown(nodeA.service.dispose);
        addTearDown(nodeB.service.dispose);
        addTearDown(nodeA.adapter.dispose);
        addTearDown(nodeB.adapter.dispose);

        final link = await nodeA.service.handleLocalCopy(
          const ClipboardChange(text: 'https://example.com/page'),
        );
        expect(link.ok, isTrue);
        expect(link.status, 'sent');
        expect(link.payload!.type, ClipboardContentType.link);
        expect(nodeA.transport.sent, hasLength(1));
        final envelope = nodeA.transport.sent.single;
        expect(envelope.ciphertext, isNot(contains('example.com')));
        expect(envelope.ciphertext, isNot(contains('https')));
        expect(
          (await nodeA.history.list()).single.preview,
          contains('example'),
        );

        final received = await nodeB.service.handleIncoming(envelope);
        expect(received.ok, isTrue);
        expect(received.status, 'received');
        expect(nodeB.adapter.text, 'https://example.com/page');
        expect(await nodeB.history.list(), hasLength(1));

        final replay = await nodeB.service.handleIncoming(envelope);
        expect(replay.status, 'rejected:replay');

        final tableCopy = await nodeA.service.handleLocalCopy(
          const ClipboardChange(text: 'a\tb\n1\t2'),
        );
        expect(tableCopy.payload!.type, ClipboardContentType.table);
        final tableEnvelope = nodeA.transport.sent.last;
        final tableReceived = await nodeB.service.handleIncoming(tableEnvelope);
        expect(tableReceived.status, 'received');
        expect(nodeB.adapter.text, 'a\tb\n1\t2');

        final imageBytes = Uint8List.fromList(<int>[9, 8, 7, 6]);
        final imageCopy = await nodeA.service.handleLocalCopy(
          ClipboardChange(imageBytes: imageBytes, width: 20, height: 10),
        );
        expect(imageCopy.payload!.type, ClipboardContentType.image);
        final imageEnvelope = nodeA.transport.sent.last;
        final imageReceived = await nodeB.service.handleIncoming(imageEnvelope);
        expect(imageReceived.status, 'received');
        expect(nodeB.adapter.image, imageBytes);
        expect(
          (await nodeB.history.list()).first.preview,
          contains('изображение'),
        );

        final duplicate = await nodeA.service.handleLocalCopy(
          ClipboardChange(imageBytes: imageBytes, width: 20, height: 10),
        );
        expect(duplicate.status, 'duplicate');

        final tampered = _envelopeWith(
          base: imageEnvelope,
          id: 'tampered-1',
          seq: 99,
        );
        final decryptFail = await nodeB.service.handleIncoming(tampered);
        expect(decryptFail.status, 'rejected:decrypt');

        final expired = _envelopeWith(
          base: imageEnvelope,
          id: 'expired-1',
          seq: 100,
          timestampMs: now
              .subtract(const Duration(minutes: 10))
              .millisecondsSinceEpoch,
        );
        expect(
          (await nodeB.service.handleIncoming(expired)).status,
          'rejected:expired',
        );

        final oldSeq = _envelopeWith(
          base: imageEnvelope,
          id: 'old-seq-1',
          seq: imageEnvelope.seq,
          ciphertext: 'AAAA',
        );
        expect(
          (await nodeB.service.handleIncoming(oldSeq)).status,
          'rejected:replay_seq',
        );

        final unauthorized = _envelopeWith(
          base: imageEnvelope,
          id: 'unauth-1',
          sender: 'unknown',
          seq: 101,
        );
        expect(
          (await nodeB.service.handleIncoming(unauthorized)).status,
          'rejected:unauthorized',
        );

        final sensitiveEnvelope = await _encryptPayload(
          cipher: cipher,
          id: 'sens-1',
          sender: 'pc',
          seq: 50,
          timestamp: now,
          payload: const <String, dynamic>{
            'type': 'text',
            'text': 'password: hunter2',
          },
        );
        expect(
          (await nodeB.service.handleIncoming(sensitiveEnvelope)).status,
          'rejected:sensitive',
        );
        expect(nodeB.adapter.image, imageBytes);
        expect(nodeB.adapter.text, isNull);
      },
    );

    test(
      'секрет не передаётся и затирается локально через 30 секунд',
      () async {
        var now = DateTime.utc(2026, 1, 1, 12);
        final cipher = _clipCipher();
        final node = _createClipNode(
          deviceId: 'pc',
          authorized: const <String>{'android'},
          cipher: cipher,
          clock: () => now,
        );
        addTearDown(node.service.dispose);
        addTearDown(node.adapter.dispose);

        node.adapter.text = 'password: hunter2';
        final blocked = await node.service.handleLocalCopy(
          ClipboardChange(text: node.adapter.text),
        );
        expect(blocked.ok, isTrue);
        expect(blocked.status, 'sensitive_blocked');
        expect(node.transport.sent, isEmpty);
        expect(await node.history.list(), isEmpty);
        expect(node.service.hasPendingSensitiveWipe, isTrue);
        expect(
          node.service.pendingSensitiveWipeDueAt,
          now.add(const Duration(seconds: 30)),
        );

        now = now.add(const Duration(seconds: 29));
        expect(await node.service.tick(), isFalse);
        expect(node.adapter.text, 'password: hunter2');
        expect(node.adapter.clearCalls, 0);

        now = now.add(const Duration(seconds: 2));
        expect(await node.service.tick(), isTrue);
        expect(node.adapter.text, isNull);
        expect(node.adapter.clearCalls, 1);
        expect(node.service.hasPendingSensitiveWipe, isFalse);

        node.adapter.text = 'пароль: qwerty';
        await node.service.handleLocalCopy(
          ClipboardChange(text: node.adapter.text),
        );
        node.adapter.text = 'безопасный новый текст';
        now = now.add(const Duration(seconds: 31));
        expect(await node.service.tick(), isFalse);
        expect(node.adapter.text, 'безопасный новый текст');
        expect(node.service.hasPendingSensitiveWipe, isFalse);

        final timerNode = _createClipNode(
          deviceId: 'pc',
          authorized: const <String>{'android'},
          cipher: cipher,
          clock: () => now,
          config: const ContinuityClipboardConfig(
            sensitiveTtl: Duration(milliseconds: 30),
          ),
          useSensitiveTimers: true,
        );
        addTearDown(timerNode.service.dispose);
        addTearDown(timerNode.adapter.dispose);
        timerNode.adapter.text = 'password: timer-secret';
        await timerNode.service.handleLocalCopy(
          ClipboardChange(text: timerNode.adapter.text),
        );
        now = now.add(const Duration(seconds: 1));
        await Future<void>.delayed(const Duration(milliseconds: 90));
        expect(timerNode.adapter.clearCalls, greaterThanOrEqualTo(1));
        expect(timerNode.adapter.text, isNull);
      },
    );

    test(
      'шифрованная история: лимит 200 (тест с 3), дедуп и без plaintext',
      () async {
        expect(ClipboardHistoryStore.defaultMaxEntries, 200);
        var now = DateTime.utc(2026, 1, 1, 12);
        final kv = InMemoryProKvStore();
        final cipher = _clipCipher();
        final history = ClipboardHistoryStore(
          kvStore: kv,
          cipher: cipher,
          maxEntries: 3,
          clock: () => now,
        );
        expect(await history.add(ClipboardPayload.fromText('one')), isTrue);
        now = now.add(const Duration(seconds: 1));
        expect(await history.add(ClipboardPayload.fromText('two')), isTrue);
        now = now.add(const Duration(seconds: 1));
        expect(await history.add(ClipboardPayload.fromText('three')), isTrue);
        expect(await history.add(ClipboardPayload.fromText('two')), isTrue);
        var entries = await history.list();
        expect(entries, hasLength(3));
        expect(entries.map((entry) => entry.preview).toList(), <String>[
          'two',
          'three',
          'one',
        ]);
        now = now.add(const Duration(seconds: 1));
        expect(await history.add(ClipboardPayload.fromText('four')), isTrue);
        entries = await history.list();
        expect(entries.map((entry) => entry.preview).toList(), <String>[
          'four',
          'two',
          'three',
        ]);
        expect(
          await history.add(ClipboardPayload.fromText('password: hunter2')),
          isFalse,
        );
        final raw = kv.values[ClipboardHistoryStore.kvKey]!;
        for (final plain in <String>['four', 'two', 'three', 'one']) {
          expect(raw, isNot(contains('"$plain"')));
        }
        expect(raw, isNot(contains('four')));
        await history.clear();
        expect(await history.list(), isEmpty);

        final broken = InMemoryProKvStore();
        final brokenHistory = ClipboardHistoryStore(
          kvStore: broken,
          cipher: cipher,
          clock: () => now,
        );
        await brokenHistory.add(ClipboardPayload.fromText('hello'));
        final original = broken.values[ClipboardHistoryStore.kvKey]!;
        final list = jsonDecode(original) as List<dynamic>;
        list[0] = 'AAAA${'${list[0]}'.substring(4)}';
        broken.values[ClipboardHistoryStore.kvKey] = jsonEncode(list);
        expect(await brokenHistory.list(), isEmpty);
      },
    );

    test('пауза, старт/стоп слушателя и общий Panic Lock', () async {
      var now = DateTime.utc(2026, 1, 1, 12);
      final cipher = _clipCipher();
      final node = _createClipNode(
        deviceId: 'pc',
        authorized: const <String>{'android'},
        cipher: cipher,
        clock: () => now,
      );
      addTearDown(node.service.dispose);
      addTearDown(node.adapter.dispose);

      await node.service.start();
      expect(node.service.isRunning, isTrue);
      expect(node.adapter.startListeningCount, 1);
      node.adapter.emit(const ClipboardChange(text: 'https://watcher.example'));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(node.transport.sent, hasLength(1));
      expect(await node.history.list(), hasLength(1));

      node.service.setPaused(true);
      expect(node.service.isPaused, isTrue);
      final paused = await node.service.handleLocalCopy(
        const ClipboardChange(text: 'пока не синхронизировать'),
      );
      expect(paused.status, 'paused');
      expect(node.transport.sent, hasLength(1));
      node.service.setPaused(false);

      final sent = await node.service.handleLocalCopy(
        const ClipboardChange(text: 'обычный текст'),
      );
      expect(sent.status, 'sent');
      expect(await node.history.list(), hasLength(2));
      expect(node.adapter.text, isNull);

      await node.service.panicLock();
      expect(node.service.isPanicLocked, isTrue);
      expect(await node.history.list(), isEmpty);
      expect(node.adapter.clearCalls, greaterThanOrEqualTo(1));
      expect(node.adapter.text, isNull);
      final blocked = await node.service.handleLocalCopy(
        const ClipboardChange(text: 'заблокировано'),
      );
      expect(blocked.status, 'panic_locked');
      expect(node.transport.sent, hasLength(2));
      await node.service.unlock();
      expect(node.service.isPanicLocked, isFalse);
      final resumed = await node.service.handleLocalCopy(
        const ClipboardChange(text: 'после разблокировки'),
      );
      expect(resumed.status, 'sent');
      await node.service.stop();
      expect(node.service.isRunning, isFalse);
      expect(node.adapter.stopListeningCount, 1);
    });
  });

  group('Visual RPA', () {
    test('запись rdev+UIA, сериализация JSON и валидация/версия', () async {
      final source = _FakeRpaEventSource();
      addTearDown(source.dispose);
      final lookup = _FakeRpaLookup()
        ..elementAtResult = const RpaElementInfo(
          automationId: 'btnSave',
          name: 'Сохранить',
          controlType: 'Button',
          bounds: ScreenRect(left: 100, top: 50, width: 80, height: 30),
          windowTitle: 'Редактор',
          processName: 'notepad.exe',
        );
      final fixed = DateTime.utc(2026, 2, 1, 12);
      final recorder = VisualRpaRecorder(
        source: source,
        lookup: lookup,
        clock: () => fixed,
      );
      await recorder.start();
      expect(recorder.isRecording, isTrue);
      source.emit(
        RpaRawEvent(
          type: 'click',
          timestamp: fixed,
          x: 140,
          y: 65,
          windowTitle: 'Редактор',
          processName: 'notepad.exe',
        ),
      );
      source.emit(
        RpaRawEvent(
          type: 'text',
          timestamp: fixed.add(const Duration(milliseconds: 300)),
          text: 'Привет, ',
          windowTitle: 'Редактор',
        ),
      );
      source.emit(
        RpaRawEvent(
          type: 'text',
          timestamp: fixed.add(const Duration(milliseconds: 500)),
          text: 'мир!',
          windowTitle: 'Редактор',
        ),
      );
      source.emit(
        RpaRawEvent(
          type: 'hotkey',
          timestamp: fixed.add(const Duration(milliseconds: 900)),
          keys: const <String>['Ctrl', 'S'],
        ),
      );
      source.emit(
        RpaRawEvent(
          type: 'scroll',
          timestamp: fixed.add(const Duration(milliseconds: 1100)),
          scrollDeltaY: -120,
        ),
      );
      source.emit(
        RpaRawEvent(
          type: 'wait',
          timestamp: fixed.add(const Duration(milliseconds: 1200)),
          waitMs: 1500,
        ),
      );
      source.emit(
        RpaRawEvent(
          type: 'focusWindow',
          timestamp: fixed.add(const Duration(milliseconds: 3000)),
          windowTitle: 'Калькулятор',
        ),
      );
      source.emit(
        RpaRawEvent(
          type: 'move',
          timestamp: fixed.add(const Duration(milliseconds: 3100)),
          x: 10,
          y: 10,
        ),
      );
      final scenario = await recorder.stop(name: 'Сохранить отчёт');
      expect(recorder.isRecording, isFalse);
      expect(scenario.schemaVersion, RpaScenarioCodec.currentVersion);
      expect(scenario.name, 'Сохранить отчёт');
      expect(scenario.createdAt, fixed);
      expect(scenario.steps.map((step) => step.type).toList(), <RpaStepType>[
        RpaStepType.click,
        RpaStepType.typeText,
        RpaStepType.pressHotkey,
        RpaStepType.scroll,
        RpaStepType.wait,
        RpaStepType.focusWindow,
      ]);
      final click = scenario.steps[0];
      expect(click.x, 140);
      expect(click.y, 65);
      expect(click.automationId, 'btnSave');
      expect(click.elementName, 'Сохранить');
      expect(click.controlType, 'Button');
      expect(click.windowTitle, 'Редактор');
      expect(click.processName, 'notepad.exe');
      final text = scenario.steps[1];
      expect(text.text, 'Привет, мир!');
      expect(text.delayMs, 300);
      expect(scenario.steps[2].keys, <String>['ctrl', 's']);
      expect(scenario.steps[2].delayMs, 400);
      expect(scenario.steps[3].scrollDeltaY, -120);
      expect(scenario.steps[4].delayMs, 1500);
      expect(scenario.steps[5].windowTitle, 'Калькулятор');

      final raw = RpaScenarioCodec.encode(scenario);
      final decoded = RpaScenarioCodec.decode(raw);
      expect(decoded.steps, hasLength(6));
      expect(decoded.steps[1].text, 'Привет, мир!');
      expect(RpaScenarioCodec.validate(decoded), isEmpty);

      final jsonMap = jsonDecode(raw) as Map<String, dynamic>;
      jsonMap['schemaVersion'] = 99;
      await expectLater(
        Future<void>.sync(() => RpaScenarioCodec.decode(jsonEncode(jsonMap))),
        throwsA(isA<RpaValidationException>()),
      );
      await expectLater(
        Future<void>.sync(
          () => RpaScenarioCodec.decode(
            jsonEncode(<String, dynamic>{
              'schemaVersion': 1,
              'id': 'bad',
              'name': 'bad',
              'createdAt': 1,
              'steps': <dynamic>[
                <String, dynamic>{'id': 's1', 'type': 'evil'},
              ],
            }),
          ),
        ),
        throwsA(isA<RpaValidationException>()),
      );
      await expectLater(
        Future<void>.sync(
          () => RpaScenarioCodec.encode(
            RpaScenario(
              id: 'empty',
              name: 'empty',
              createdAt: fixed,
              steps: const <RpaStep>[],
            ),
          ),
        ),
        throwsA(isA<RpaValidationException>()),
      );
      final invalidScenario = RpaScenario(
        id: 'invalid',
        name: 'invalid',
        createdAt: fixed,
        steps: const <RpaStep>[
          RpaStep(id: 'dup', type: RpaStepType.click, x: double.nan, y: 1),
          RpaStep(id: 'dup', type: RpaStepType.wait, delayMs: 100),
        ],
      );
      final errors = RpaScenarioCodec.validate(invalidScenario);
      expect(errors.any((error) => error.contains('координаты')), isTrue);
      expect(errors.any((error) => error.contains('id')), isTrue);
    });

    test('воспроизведение fake-executor: ~2 сек/шаг, 0 токенов LLM', () async {
      final input = _FakeRpaInput();
      final detector = KillSwitchDetector();
      addTearDown(detector.dispose);
      final lookup = _FakeRpaLookup()
        ..queryResult = const RpaElementInfo(
          automationId: 'btnOk',
          name: 'OK',
          controlType: 'Button',
          bounds: ScreenRect(left: 500, top: 400, width: 100, height: 50),
        );
      final slept = <Duration>[];
      var now = DateTime.utc(2026, 2, 1, 12);
      final service = VisualRpaService(
        input: input,
        lookup: lookup,
        killSwitch: detector,
        playbackConfig: const RpaPlaybackConfig(
          maxStepDuration: Duration(seconds: 2),
          pollInterval: Duration(milliseconds: 50),
          retryDelay: Duration(milliseconds: 10),
        ),
        sleeper: (duration) async {
          slept.add(duration);
          now = now.add(duration);
        },
        clock: () => now,
      );
      addTearDown(service.dispose);
      final scenario = RpaScenario(
        id: 'rpa-1',
        name: 'Демо',
        createdAt: now,
        steps: const <RpaStep>[
          RpaStep(
            id: 's1',
            type: RpaStepType.click,
            x: 10,
            y: 20,
            delayMs: 500,
          ),
          RpaStep(
            id: 's2',
            type: RpaStepType.typeText,
            text: 'Привет',
            delayMs: 300,
          ),
          RpaStep(id: 's3', type: RpaStepType.wait, delayMs: 2500),
          RpaStep(
            id: 's4',
            type: RpaStepType.click,
            x: 999,
            y: 999,
            automationId: 'btnOk',
            elementName: 'OK',
          ),
          RpaStep(
            id: 's5',
            type: RpaStepType.pressHotkey,
            keys: <String>['ctrl', 'c'],
            delayMs: 200,
          ),
          RpaStep(id: 's6', type: RpaStepType.scroll, scrollDeltaY: -120),
        ],
      );
      final result = await service.play(scenario);
      expect(result.success, isTrue);
      expect(result.stepsTotal, 6);
      expect(result.stepsExecuted, 6);
      expect(result.error, isNull);
      expect(result.llmTokensUsed, 0);
      expect(service.llmTokensUsed, 0);
      expect(result.averageStepMs, lessThanOrEqualTo(2000));
      expect(
        result.durationMs,
        slept.fold<int>(0, (sum, item) => sum + item.inMilliseconds),
      );
      expect(slept, <Duration>[
        const Duration(milliseconds: 500),
        const Duration(milliseconds: 300),
        const Duration(milliseconds: 2000),
        const Duration(milliseconds: 200),
      ]);
      expect(input.clicks, hasLength(2));
      expect(input.clicks[0].x, 10);
      expect(input.clicks[0].y, 20);
      expect(input.clicks[1].x, 550);
      expect(input.clicks[1].y, 425);
      expect(input.typedTexts, <String>['Привет']);
      expect(input.hotkeys.single, <String>['ctrl', 'c']);
      expect(input.scrolls.single.x, 0);
      expect(input.scrolls.single.y, -120);

      final raw = RpaScenarioCodec.encode(scenario);
      slept.clear();
      final fromJson = await service.playJson(raw, speedFactor: 2);
      expect(fromJson.success, isTrue);
      expect(slept, <Duration>[
        const Duration(milliseconds: 250),
        const Duration(milliseconds: 150),
        const Duration(milliseconds: 1000),
        const Duration(milliseconds: 100),
      ]);
      expect(fromJson.llmTokensUsed, 0);
      expect(service.status()['llmTokensUsed'], 0);
      expect(service.moduleId, ProModuleId.visualRpa);
    });

    test('ожидание элемента, таймаут и повтор действия', () async {
      final input = _FakeRpaInput();
      final detector = KillSwitchDetector();
      addTearDown(detector.dispose);
      final lookup = _FakeRpaLookup()
        ..queryResult = const RpaElementInfo(
          automationId: 'btnRetry',
          name: 'Повторить',
          controlType: 'Button',
          bounds: ScreenRect(left: 250, top: 150, width: 100, height: 100),
        )
        ..succeedOnCall = 3;
      final slept = <Duration>[];
      final service = VisualRpaService(
        input: input,
        lookup: lookup,
        killSwitch: detector,
        playbackConfig: const RpaPlaybackConfig(
          maxStepDuration: Duration(seconds: 2),
          pollInterval: Duration(milliseconds: 50),
          retryDelay: Duration(milliseconds: 10),
        ),
        sleeper: (duration) async {
          slept.add(duration);
        },
      );
      addTearDown(service.dispose);
      final now = DateTime.utc(2026, 2, 1, 12);
      final waitScenario = RpaScenario(
        id: 'wait-ok',
        name: 'Ожидание',
        createdAt: now,
        steps: const <RpaStep>[
          RpaStep(
            id: 'w1',
            type: RpaStepType.waitForElement,
            automationId: 'btnRetry',
            timeoutMs: 300,
            retries: 0,
          ),
        ],
      );
      final waitResult = await service.play(waitScenario);
      expect(waitResult.success, isTrue);
      expect(waitResult.stepsExecuted, 1);
      expect(lookup.queryCalls, 3);
      expect(lookup.queries.last.automationId, 'btnRetry');
      expect(slept, <Duration>[
        const Duration(milliseconds: 50),
        const Duration(milliseconds: 50),
      ]);

      final timeoutLookup = _FakeRpaLookup();
      final timeoutService = VisualRpaService(
        input: _FakeRpaInput(),
        lookup: timeoutLookup,
        killSwitch: detector,
        playbackConfig: const RpaPlaybackConfig(
          maxStepDuration: Duration(seconds: 2),
          pollInterval: Duration(milliseconds: 50),
          retryDelay: Duration(milliseconds: 10),
        ),
        sleeper: (duration) async {},
      );
      addTearDown(timeoutService.dispose);
      final timeoutScenario = RpaScenario(
        id: 'wait-fail',
        name: 'Тайм-аут',
        createdAt: now,
        steps: const <RpaStep>[
          RpaStep(
            id: 'w1',
            type: RpaStepType.waitForElement,
            elementName: 'Не появится',
            timeoutMs: 100,
            retries: 0,
          ),
        ],
      );
      final timeoutResult = await timeoutService.play(timeoutScenario);
      expect(timeoutResult.success, isFalse);
      expect(timeoutResult.failedStepId, 'w1');
      expect(timeoutResult.stepsExecuted, 0);
      expect(timeoutResult.error, contains('не появился'));
      expect(timeoutLookup.queryCalls, 2);

      input.failClicksRemaining = 1;
      final retryScenario = RpaScenario(
        id: 'retry',
        name: 'Повтор',
        createdAt: now,
        steps: const <RpaStep>[
          RpaStep(id: 'c1', type: RpaStepType.click, x: 5, y: 6, retries: 1),
        ],
      );
      final retryResult = await service.play(retryScenario);
      expect(retryResult.success, isTrue);
      expect(retryResult.stepsExecuted, 1);
      expect(input.clickAttempts, 2);
      expect(input.clicks.single.x, 5);
      expect(input.clicks.single.y, 6);
      expect(slept.last, const Duration(milliseconds: 10));
    });

    test('Kill-Switch и отмена прерывают воспроизведение', () async {
      final input = _FakeRpaInput();
      final detector = KillSwitchDetector();
      addTearDown(detector.dispose);
      var triggered = false;
      final service = VisualRpaService(
        input: input,
        killSwitch: detector,
        sleeper: (duration) async {
          if (!triggered) {
            triggered = true;
            detector.trigger(KillSwitchReason.manual, detail: 'стоп');
          }
        },
      );
      addTearDown(service.dispose);
      final now = DateTime.utc(2026, 2, 1, 12);
      final scenario = RpaScenario(
        id: 'kill',
        name: 'Отмена',
        createdAt: now,
        steps: const <RpaStep>[
          RpaStep(
            id: 's1',
            type: RpaStepType.click,
            x: 10,
            y: 10,
            delayMs: 100,
          ),
          RpaStep(id: 's2', type: RpaStepType.click, x: 20, y: 20),
          RpaStep(id: 's3', type: RpaStepType.click, x: 30, y: 30),
        ],
      );
      final result = await service.play(scenario);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(result.success, isFalse);
      expect(result.cancelled, isTrue);
      expect(result.killSwitchTriggered, isTrue);
      expect(result.stepsExecuted, 0);
      expect(input.clicks, isEmpty);
      expect(input.emergencyStopCount, greaterThanOrEqualTo(1));

      await service.panicLock();
      expect(service.isPanicLocked, isTrue);
      await expectLater(service.play(scenario), throwsA(isA<RpaException>()));
      await service.unlock();
      expect(service.isPanicLocked, isFalse);
    });

    test('запись и воспроизведение через сервис (кнопка + голос)', () async {
      final input = _FakeRpaInput();
      final detector = KillSwitchDetector();
      addTearDown(detector.dispose);
      final source = _FakeRpaEventSource();
      addTearDown(source.dispose);
      final lookup = _FakeRpaLookup()
        ..elementAtResult = const RpaElementInfo(
          automationId: 'btnRun',
          name: 'Запустить',
          controlType: 'Button',
          bounds: ScreenRect(left: 20, top: 30, width: 80, height: 30),
        )
        ..queryResult = const RpaElementInfo(
          automationId: 'btnRun',
          name: 'Запустить',
          controlType: 'Button',
          bounds: ScreenRect(left: 200, top: 100, width: 80, height: 30),
        );
      var now = DateTime.utc(2026, 2, 1, 12);
      final service = VisualRpaService(
        input: input,
        lookup: lookup,
        eventSource: source,
        killSwitch: detector,
        sleeper: (duration) async {
          now = now.add(duration);
        },
        clock: () => now,
      );
      addTearDown(service.dispose);
      await service.startRecording();
      expect(service.isRecording, isTrue);
      source.emit(
        RpaRawEvent(
          type: 'click',
          timestamp: now,
          x: 60,
          y: 45,
          windowTitle: 'Приложение',
          processName: 'app.exe',
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      final scenario = await service.stopRecording(name: 'Запуск');
      expect(scenario.steps, hasLength(1));
      expect(scenario.steps.single.automationId, 'btnRun');
      expect(service.lastRecordedScenario?.id, scenario.id);
      final playback = await service.play(scenario);
      expect(playback.success, isTrue);
      expect(input.clicks.single.x, 240);
      expect(input.clicks.single.y, 115);
    });
  });
}
