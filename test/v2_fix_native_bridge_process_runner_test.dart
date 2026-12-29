import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/utils/native_bridge.dart';

String _decodeEncodedCommand(List<String> args) {
  final index = args.indexOf('-EncodedCommand');
  expect(index, isNot(-1));
  expect(index + 1, lessThan(args.length));
  final bytes = base64Decode(args[index + 1]);
  final codeUnits = <int>[];
  for (var i = 0; i + 1 < bytes.length; i += 2) {
    codeUnits.add(bytes[i] | (bytes[i + 1] << 8));
  }
  return String.fromCharCodes(codeUnits);
}

class _FakeProcess implements Process {
  bool killed = false;
  final Completer<int> _exit = Completer<int>();

  @override
  int get pid => 4242;

  @override
  Future<int> get exitCode => _exit.future;

  @override
  IOSink get stdin => throw UnimplementedError();

  @override
  Stream<List<int>> get stdout => throw UnimplementedError();

  @override
  Stream<List<int>> get stderr => throw UnimplementedError();

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    killed = true;
    if (!_exit.isCompleted) {
      _exit.complete(-1);
    }
    return true;
  }
}

class _RunnerLog {
  final List<({String executable, List<String> args})> runCalls = [];
  final List<({String executable, List<String> args, ProcessStartMode? mode})>
  startCalls = [];
  final List<_FakeProcess> startedProcesses = [];
  Future<ProcessResult> Function(String executable, List<String> args)? onRun;

  ProcessRunner build() {
    return ProcessRunner(
      run: (executable, args) {
        runCalls.add((executable: executable, args: List<String>.from(args)));
        final handler = onRun;
        if (handler != null) {
          return handler(executable, args);
        }
        return Future<ProcessResult>.value(ProcessResult(1, 1, 'valid', ''));
      },
      start: (executable, args, {mode}) async {
        startCalls.add((
          executable: executable,
          args: List<String>.from(args),
          mode: mode,
        ));
        final process = _FakeProcess();
        startedProcesses.add(process);
        return process;
      },
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    NativeBridge.processRunner = const ProcessRunner();
    NativeBridge.debugIsWindowsOverride = null;
  });

  test(
    'checkWindowsSignature passes PowerShell -EncodedCommand and parses states',
    () async {
      NativeBridge.debugIsWindowsOverride = true;
      final log = _RunnerLog();
      NativeBridge.processRunner = log.build();
      final outputs = <String>[
        'valid',
        'not_signed',
        'invalid:HashMismatch',
        'weird',
      ];
      final expected = <SignatureState>[
        SignatureState.valid,
        SignatureState.notSigned,
        SignatureState.invalid,
        SignatureState.unavailable,
      ];
      final path = r'C:\Temp\lan sync & test.exe';
      for (var i = 0; i < outputs.length; i++) {
        final output = outputs[i];
        log.onRun = (executable, args) async => ProcessResult(1, i, output, '');
        final state = await NativeBridge.checkWindowsSignature(path);
        expect(state, expected[i], reason: output);
      }
      expect(log.runCalls, hasLength(outputs.length));
      final call = log.runCalls.first;
      expect(call.executable, 'powershell.exe');
      expect(
        call.args,
        containsAllInOrder(<String>[
          '-NoProfile',
          '-NonInteractive',
          '-ExecutionPolicy',
          'Bypass',
          '-WindowStyle',
          'Hidden',
          '-EncodedCommand',
        ]),
      );
      final script = _decodeEncodedCommand(call.args);
      final pathB64 = base64Encode(utf8.encode(path));
      expect(script, contains('Get-AuthenticodeSignature'));
      expect(script, contains(pathB64));
      expect(log.startCalls, isEmpty);
    },
  );

  test(
    'checkWindowsSignature timeout and exception return unavailable',
    () async {
      NativeBridge.debugIsWindowsOverride = true;
      final log = _RunnerLog();
      NativeBridge.processRunner = log.build();
      log.onRun = (executable, args) => Completer<ProcessResult>().future;
      final stopwatch = Stopwatch()..start();
      final timedOut = await NativeBridge.checkWindowsSignature(
        r'C:\Temp\slow.exe',
        timeout: const Duration(milliseconds: 40),
      );
      stopwatch.stop();
      expect(timedOut, SignatureState.unavailable);
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 2)));

      log.onRun = (executable, args) async => throw StateError('spawn failed');
      final failed = await NativeBridge.checkWindowsSignature(
        r'C:\Temp\err.exe',
      );
      expect(failed, SignatureState.unavailable);
      expect(log.runCalls, hasLength(2));
    },
  );

  test('non-Windows path does not invoke process runner', () async {
    NativeBridge.debugIsWindowsOverride = false;
    final log = _RunnerLog();
    NativeBridge.processRunner = log.build();
    expect(
      await NativeBridge.checkWindowsSignature(r'C:\Temp\a.exe'),
      SignatureState.unavailable,
    );
    expect(
      await NativeBridge.showSystemNotification(title: 'T', body: 'B'),
      isFalse,
    );
    expect(await NativeBridge.ringDevice(), isFalse);
    expect(log.runCalls, isEmpty);
    expect(log.startCalls, isEmpty);
  });

  test(
    'notification and ring on Windows use injected start with EncodedCommand',
    () async {
      NativeBridge.debugIsWindowsOverride = true;
      final log = _RunnerLog();
      NativeBridge.processRunner = log.build();

      final shown = await NativeBridge.showSystemNotification(
        title: 'Заголовок & <x>',
        body: 'Текст',
        actions: const <NativeToastAction>[
          NativeToastAction(label: 'Открыть', arguments: 'lansync://open'),
        ],
      );
      expect(shown, isTrue);
      expect(log.startCalls, hasLength(1));
      final toastCall = log.startCalls.single;
      expect(toastCall.executable, 'powershell.exe');
      expect(toastCall.mode, ProcessStartMode.detached);
      final toastScript = _decodeEncodedCommand(toastCall.args);
      expect(toastScript, contains('ToastNotificationManager'));
      expect(
        toastScript,
        contains(base64Encode(utf8.encode('Заголовок & <x>'))),
      );

      final ring = await NativeBridge.ringDevice(
        durationSeconds: 2,
        message: 'Найти устройство',
      );
      expect(ring, isTrue);
      expect(log.startCalls, hasLength(2));
      final ringCall = log.startCalls.last;
      expect(ringCall.executable, 'powershell.exe');
      expect(ringCall.mode, ProcessStartMode.detached);
      final ringScript = _decodeEncodedCommand(ringCall.args);
      expect(ringScript, contains('[console]::beep'));
      expect(ringScript, contains(r'$i -lt 4'));
      expect(
        ringScript,
        contains(base64Encode(utf8.encode('Найти устройство'))),
      );
      expect(log.startedProcesses, hasLength(2));

      expect(await NativeBridge.stopRing(), isTrue);
      expect(log.startedProcesses.last.killed, isTrue);
      expect(await NativeBridge.stopRing(), isTrue);
      expect(log.runCalls, isEmpty);
    },
  );
}
