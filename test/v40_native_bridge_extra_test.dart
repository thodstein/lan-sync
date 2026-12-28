import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/utils/native_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(NativeBridge.channel, null);
    NativeBridge.resetLaunchActionsForTesting();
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

  test(
    'Windows: системные уведомления, сигнал «Найти устройство» и подпись',
    () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(NativeBridge.channel, (call) async => null);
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

      if (Platform.isWindows) {
        expect(okCustom, isTrue);
        expect(okEmpty, isTrue);
        expect(okDefault, isTrue);
        expect(ring, isTrue);
        expect(stopped, isTrue);
        expect(stoppedAgain, isTrue);

        final dir = await Directory.systemTemp.createTemp('lansync_sig_');
        try {
          final file = File('${dir.path}/unsigned.zip');
          await file.writeAsString('not signed');
          final state = await NativeBridge.checkWindowsSignature(file.path);
          expect(state, isNot(SignatureState.unavailable));
        } finally {
          await dir.delete(recursive: true);
        }
      } else {
        expect(okCustom, isFalse);
        expect(okEmpty, isFalse);
        expect(okDefault, isFalse);
        expect(await NativeBridge.stopRing(), isFalse);
      }
    },
  );
}
