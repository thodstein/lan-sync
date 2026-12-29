import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/utils/native_bridge.dart';

class _NoopProcess implements Process {
  bool killed = false;

  @override
  int get pid => 1;

  @override
  Future<int> get exitCode => Future<int>.value(0);

  @override
  IOSink get stdin => throw UnimplementedError();

  @override
  Stream<List<int>> get stdout => const Stream<List<int>>.empty();

  @override
  Stream<List<int>> get stderr => const Stream<List<int>>.empty();

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    killed = true;
    return true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(NativeBridge.channel, null);
    NativeBridge.resetLaunchActionsForTesting();
    NativeBridge.processRunner = const ProcessRunner();
    NativeBridge.debugIsWindowsOverride = null;
  });

  test('getFreeSpace: map num, int, пустой ответ, PlatformException', () async {
    var mode = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(NativeBridge.channel, (call) async {
          if (call.method != 'getFreeSpace') {
            return null;
          }
          switch (mode) {
            case 0:
              return <String, dynamic>{'freeBytes': 1572864.9};
            case 1:
              return 5242880;
            case 2:
              return <String, dynamic>{'other': 1};
            case 3:
              return 'bad';
            default:
              throw PlatformException(code: 'denied');
          }
        });

    expect(await NativeBridge.getFreeSpace(path: 'x'), 1572864);
    expect(await NativeBridge.getFreeSpaceMb(path: 'x'), 1);
    mode = 1;
    expect(await NativeBridge.getFreeSpace(path: 'x'), 5242880);
    expect(await NativeBridge.getFreeSpaceMb(path: 'x'), 5);
    mode = 2;
    expect(await NativeBridge.getFreeSpace(path: 'x'), isNull);
    expect(await NativeBridge.getFreeSpaceMb(path: 'x'), isNull);
    mode = 3;
    expect(await NativeBridge.getFreeSpace(), isNull);
    mode = 4;
    expect(await NativeBridge.getFreeSpace(), isNull);
    expect(await NativeBridge.getFreeSpaceMb(), isNull);

    // Без зарегистрированного MethodChannel — MissingPluginException.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(NativeBridge.channel, null);
    expect(await NativeBridge.getFreeSpace(), isNull);
    expect(await NativeBridge.getFreeSpaceMb(), isNull);
  });

  test(
    'PCM/динамик: PlatformException и MissingPluginException не бросают',
    () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(NativeBridge.channel, (call) async {
            throw PlatformException(code: 'audio', message: 'busy');
          });
      expect(await NativeBridge.pcmPlayStart(), isFalse);
      expect(await NativeBridge.pcmPlayChunk(Uint8List.fromList([1])), isFalse);
      expect(await NativeBridge.pcmPlayStop(), isFalse);
      expect(await NativeBridge.callSetSpeaker(true), isFalse);

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(NativeBridge.channel, null);
      expect(await NativeBridge.pcmPlayStart(), isFalse);
      expect(await NativeBridge.pcmPlayChunk(Uint8List.fromList([1])), isFalse);
      expect(await NativeBridge.pcmPlayStop(), isFalse);
      expect(await NativeBridge.callSetSpeaker(false), isFalse);
    },
  );

  test('Windows: системные уведомления, сигнал «Найти устройство» и подпись', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(NativeBridge.channel, (call) async => null);
    NativeBridge.debugIsWindowsOverride = true;
    NativeBridge.processRunner = ProcessRunner(
      run: (executable, arguments) async => ProcessResult(1, 0, 'valid', ''),
      start: (executable, arguments, {mode}) async => _NoopProcess(),
    );
    final okCustom = await NativeBridge.showSystemNotification(
      title: 'Заголовок & <тест>',
      body: 'Текст "в кавычках"',
      actions: const <NativeToastAction>[
        NativeToastAction(
          label: 'Открыть & <x>',
          arguments: 'lansync://open?a=1&b=2',
        ),
      ],
    );
    final okEmpty = await NativeBridge.showSystemNotification(
      title: 'T',
      body: 'B',
      actions: const <NativeToastAction>[],
    );
    final okDefault = await NativeBridge.showSystemNotification(
      title: 'T',
      body: 'B',
    );

    final ring = await NativeBridge.ringDevice(
      durationSeconds: 0,
      message: 'Найти & <устройство>',
    );
    final stopped = await NativeBridge.stopRing();
    final stoppedAgain = await NativeBridge.stopRing();

    expect(okCustom, isTrue);
    expect(okEmpty, isTrue);
    expect(okDefault, isTrue);
    expect(ring, isTrue);
    expect(stopped, isTrue);
    expect(stoppedAgain, isTrue);
    expect(
      await NativeBridge.checkWindowsSignature(r'C:\Temp\unsigned.zip'),
      SignatureState.valid,
    );

    // Вне Windows вызовы не запускают процессы и возвращают false/unavailable.
    NativeBridge.debugIsWindowsOverride = false;
    NativeBridge.processRunner = ProcessRunner(
      run: (executable, arguments) async {
        throw StateError('runner must not be called');
      },
      start: (executable, arguments, {mode}) async {
        throw StateError('runner must not be called');
      },
    );
    expect(
      await NativeBridge.showSystemNotification(title: 'T', body: 'B'),
      isFalse,
    );
    expect(await NativeBridge.ringDevice(), isFalse);
    expect(
      await NativeBridge.checkWindowsSignature(r'C:\Temp\a.exe'),
      SignatureState.unavailable,
    );
  });
}
