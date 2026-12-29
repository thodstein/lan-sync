import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/sync/chat/video_call_service.dart';
import 'package:permission_handler/permission_handler.dart';

class _PermissionRecorder {
  _PermissionRecorder({required this.reader, this.requester});

  final Future<PermissionStatus> Function(Permission permission) reader;
  final Future<PermissionStatus> Function(Permission permission)? requester;
  final List<Permission> reads = <Permission>[];
  final List<Permission> requests = <Permission>[];

  DeviceCallPermissionGate gate() {
    return DeviceCallPermissionGate(
      statusReader: (permission) {
        reads.add(permission);
        return reader(permission);
      },
      permissionRequester: (permission) async {
        requests.add(permission);
        final handler = requester;
        if (handler != null) {
          return handler(permission);
        }
        return PermissionStatus.denied;
      },
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
  });

  group('DeviceCallPermissionGate: desktop', () {
    test(
      'Windows/desktop returns true without status reads/requests',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        final recorder = _PermissionRecorder(
          reader: (permission) async => PermissionStatus.denied,
          requester: (permission) async => PermissionStatus.denied,
        );
        final gate = recorder.gate();
        expect(
          await gate.hasPermissions(camera: true, microphone: true),
          isTrue,
        );
        final result = await gate.request(camera: true, microphone: true);
        expect(result.granted, isTrue);
        expect(result.permanentlyDenied, isFalse);
        expect(recorder.reads, isEmpty);
        expect(recorder.requests, isEmpty);
      },
    );
  });

  group('DeviceCallPermissionGate: mobile statuses', () {
    for (final platform in <TargetPlatform>[
      TargetPlatform.android,
      TargetPlatform.iOS,
    ]) {
      test(
        '${platform.name}: granted reads each permission once, no request',
        () async {
          debugDefaultTargetPlatformOverride = platform;
          final recorder = _PermissionRecorder(
            reader: (permission) async => PermissionStatus.granted,
            requester: (permission) async => PermissionStatus.denied,
          );
          final gate = recorder.gate();
          expect(
            await gate.hasPermissions(camera: true, microphone: true),
            isTrue,
          );
          expect(recorder.reads, <Permission>[
            Permission.camera,
            Permission.microphone,
          ]);
          expect(recorder.requests, isEmpty);

          recorder.reads.clear();
          final result = await gate.request(camera: true, microphone: true);
          expect(result.cameraGranted, isTrue);
          expect(result.microphoneGranted, isTrue);
          expect(result.permanentlyDenied, isFalse);
          expect(recorder.reads, <Permission>[
            Permission.camera,
            Permission.microphone,
          ]);
          expect(recorder.requests, isEmpty);
        },
      );

      test('${platform.name}: limited counts as granted', () async {
        debugDefaultTargetPlatformOverride = platform;
        final recorder = _PermissionRecorder(
          reader: (permission) async => PermissionStatus.limited,
          requester: (permission) async => PermissionStatus.denied,
        );
        final gate = recorder.gate();
        expect(
          await gate.hasPermissions(camera: true, microphone: true),
          isTrue,
        );
        expect(recorder.reads, hasLength(2));
        expect(recorder.requests, isEmpty);
        final result = await gate.request(camera: true, microphone: true);
        expect(result.granted, isTrue);
        expect(recorder.requests, isEmpty);
      });

      test(
        '${platform.name}: permanentlyDenied and restricted are denied',
        () async {
          debugDefaultTargetPlatformOverride = platform;
          for (final deniedStatus in <PermissionStatus>[
            PermissionStatus.permanentlyDenied,
            PermissionStatus.restricted,
          ]) {
            final recorder = _PermissionRecorder(
              reader: (permission) async => permission == Permission.camera
                  ? deniedStatus
                  : PermissionStatus.granted,
              requester: (permission) async => PermissionStatus.granted,
            );
            final gate = recorder.gate();
            expect(
              await gate.hasPermissions(camera: true, microphone: true),
              isFalse,
            );
            // hasPermissions только читает статус и не запрашивает разрешение.
            expect(recorder.reads, <Permission>[Permission.camera]);
            expect(recorder.requests, isEmpty);

            recorder.reads.clear();
            final result = await gate.request(camera: true, microphone: true);
            expect(result.cameraGranted, isFalse);
            expect(result.microphoneGranted, isTrue);
            expect(result.permanentlyDenied, isTrue);
            expect(recorder.requests, isEmpty);
          }
        },
      );

      test(
        '${platform.name}: denied triggers request, restricted mic flags permanent denial',
        () async {
          debugDefaultTargetPlatformOverride = platform;
          final recorder = _PermissionRecorder(
            reader: (permission) async => PermissionStatus.denied,
            requester: (permission) async => permission == Permission.camera
                ? PermissionStatus.granted
                : PermissionStatus.restricted,
          );
          final gate = recorder.gate();
          expect(
            await gate.hasPermissions(camera: true, microphone: true),
            isFalse,
          );
          expect(recorder.requests, isEmpty);
          expect(recorder.reads, <Permission>[Permission.camera]);

          recorder.reads.clear();
          final result = await gate.request(camera: true, microphone: true);
          expect(result.cameraGranted, isTrue);
          expect(result.microphoneGranted, isFalse);
          expect(result.permanentlyDenied, isTrue);
          expect(recorder.requests, <Permission>[
            Permission.camera,
            Permission.microphone,
          ]);
        },
      );

      test(
        '${platform.name}: exceptions map to false without request',
        () async {
          debugDefaultTargetPlatformOverride = platform;
          final recorder = _PermissionRecorder(
            reader: (permission) async {
              throw StateError('platform failure');
            },
            requester: (permission) async => PermissionStatus.granted,
          );
          final gate = recorder.gate();
          expect(
            await gate.hasPermissions(camera: true, microphone: true),
            isFalse,
          );
          expect(recorder.requests, isEmpty);
          expect(recorder.reads, <Permission>[Permission.camera]);

          recorder.reads.clear();
          final result = await gate.request(camera: true, microphone: true);
          expect(result.cameraGranted, isFalse);
          expect(result.microphoneGranted, isFalse);
          expect(result.granted, isFalse);
          expect(recorder.requests, isEmpty);
        },
      );

      test('${platform.name}: audio-only call reads only microphone', () async {
        debugDefaultTargetPlatformOverride = platform;
        final recorder = _PermissionRecorder(
          reader: (permission) async => PermissionStatus.granted,
          requester: (permission) async => PermissionStatus.granted,
        );
        final gate = recorder.gate();
        expect(
          await gate.hasPermissions(camera: false, microphone: true),
          isTrue,
        );
        expect(recorder.reads, <Permission>[Permission.microphone]);
        recorder.reads.clear();
        final result = await gate.request(camera: false, microphone: true);
        expect(result.granted, isTrue);
        expect(recorder.reads, <Permission>[Permission.microphone]);
        expect(recorder.requests, isEmpty);
      });
    }

    test('isMobileProvider overrides platform detection', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      final recorder = _PermissionRecorder(
        reader: (permission) async => PermissionStatus.denied,
        requester: (permission) async => PermissionStatus.granted,
      );
      final gate = DeviceCallPermissionGate(
        isMobileProvider: () => true,
        statusReader: (permission) {
          recorder.reads.add(permission);
          return recorder.reader(permission);
        },
        permissionRequester: (permission) {
          recorder.requests.add(permission);
          return recorder.requester!(permission);
        },
      );
      expect(
        await gate.hasPermissions(camera: true, microphone: false),
        isFalse,
      );
      expect(recorder.reads, <Permission>[Permission.camera]);
      expect(recorder.requests, isEmpty);
      final result = await gate.request(camera: true, microphone: false);
      expect(result.cameraGranted, isTrue);
      expect(recorder.requests, <Permission>[Permission.camera]);
    });

    test('openSettings uses injected opener and ignores errors', () async {
      var opened = 0;
      final gate = DeviceCallPermissionGate(
        settingsOpener: () async {
          opened++;
          throw StateError('no settings');
        },
      );
      await gate.openSettings();
      expect(opened, 1);
    });
  });
}
