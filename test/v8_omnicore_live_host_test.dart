import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/v2/omnicore/ipc_hosts.dart';
import 'package:lan_sync/v2/omnicore/omnicore_ipc_client.dart';
import 'package:lan_sync/v2/omnicore/omnicore_windows_pipe.dart';
// ignore: depend_on_referenced_packages
import 'package:omnicore_sdk/omnicore_sdk.dart';

/// Локальная сборка `OmniCoreHostService` (если есть) — CI без неё тест
/// пропускается; Windows CI/локально с D:\OmniCore тест идёт по-настоящему.
String? _resolveHostExe() {
  final env = Platform.environment['OMNICORE_HOST_EXE'];
  if (env != null && env.isNotEmpty && File(env).existsSync()) {
    return env;
  }
  const defaultPath = r'D:\OmniCore\target\debug\omnicore_host_service.exe';
  if (File(defaultPath).existsSync()) {
    return defaultPath;
  }
  return null;
}

void main() {
  final hostExe = _resolveHostExe();

  test(
    'живой OmniCoreHostService: FFI named pipe — heartbeat, регистрация, VRAM, panic lock',
    () async {
      const prefix = r'\\.\pipe\OmniCoreLanSyncIt_';
      final pipeName = '$prefix$pid';
      final process = await Process.start(hostExe!, <String>[
        '--foreground',
        '--pipe-name',
        pipeName,
      ]);
      unawaitedDrain(process.stdout);
      unawaitedDrain(process.stderr);
      OmniCoreIpcClient? client;
      OmniCoreIpcCoreHost? core;
      OmniCoreIpcVramOrchestrator? vram;
      try {
        // Ждём поднятия named pipe (хост стартует и слушает несколько секунд).
        for (var attempt = 0; attempt < 50 && client == null; attempt++) {
          final candidate = OmniCoreIpcClient(
            transportFactory: windowsPipeTransportFactory(pipeName: pipeName),
            requestTimeout: const Duration(seconds: 3),
            connectTimeout: const Duration(seconds: 1),
          );
          try {
            await candidate.connect();
            final hb = await candidate.heartbeat();
            if (hb.isAlive) {
              client = candidate;
              break;
            }
          } catch (_) {
            // Хост ещё не поднялся — пробуем снова.
          }
          await candidate.close();
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        expect(client, isNotNull, reason: 'OmniCoreHostService не поднял pipe');

        final heartbeat = await client!.heartbeat();
        expect(heartbeat.isAlive, isTrue);
        expect(heartbeat.unlocked, isTrue);

        core = OmniCoreIpcCoreHost(
          client: client,
          manifest: ModuleManifest.lanSync(),
        );
        await core.register();
        expect(core.isRegistered, isTrue);

        final fingerprint = await core.cryptoKeyFingerprint(purpose: 'db');
        expect(fingerprint.moduleId, 'lansync');
        expect(fingerprint.keyFingerprint, hasLength(64));

        vram = OmniCoreIpcVramOrchestrator(client: client);
        final lease = await vram.requestLease(
          const VramRequest(
            moduleId: 'lansync',
            slot: AiSlotRequest.p2Background,
            requestedMb: 64,
            reason: 'lan_sync_it',
          ),
        );
        expect(lease.granted, isTrue);
        expect(lease.grantedMb, 64);
        expect(lease.leaseId, isNotEmpty);
        final available = await vram.availableMb();
        expect(available, greaterThan(0));
        await vram.releaseLease(lease.leaseId);

        final events = <HostEvent>[];
        final sub = core.events.listen(events.add);
        final receipt = await core.triggerPanicLock(reason: 'lan_sync_it');
        expect(receipt.masterDekCleared, isTrue);
        await Future<void>.delayed(const Duration(milliseconds: 400));
        expect(
          events.where((event) => event.type == 'panic_lock'),
          isNotEmpty,
          reason: 'broadcast PANIC_LOCK должен прийти по pipe',
        );
        final after = await client.heartbeat();
        expect(after.unlocked, isFalse);
        await sub.cancel();

        await core.unregister();
      } finally {
        await core?.dispose();
        await vram?.dispose();
        await client?.close();
        process.kill();
        await process.exitCode.timeout(
          const Duration(seconds: 3),
          onTimeout: () => -1,
        );
      }
    },
    skip: hostExe == null || !Platform.isWindows
        ? 'OmniCore host binary недоступен или не Windows'
        : false,
  );

  test(
    'резолвер против живого хоста: доступен vram, остальные хосты отсутствуют → Standalone',
    () async {
      const prefix = r'\\.\pipe\OmniCoreLanSyncResolve_';
      final pipeName = '$prefix$pid';
      final process = await Process.start(hostExe!, <String>[
        '--foreground',
        '--pipe-name',
        pipeName,
      ]);
      unawaitedDrain(process.stdout);
      unawaitedDrain(process.stderr);
      try {
        final resolver = OmniCoreModeResolver(
          transportFactory: windowsPipeTransportFactory(pipeName: pipeName),
          probeTimeout: const Duration(milliseconds: 500),
        );
        // Даём хосту время поднять pipe.
        OmniCoreAvailability? availability;
        for (var attempt = 0; attempt < 40; attempt++) {
          availability = (await resolver.probe()).availability;
          if (availability.reachable) {
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        expect(availability, isNotNull);
        expect(availability!.reachable, isTrue);
        expect(availability.resolvedMode, ModuleHostMode.standalone);
        expect(availability.hostSupport[OmniCoreHostNames.vram], isTrue);
        expect(availability.hostSupport[OmniCoreHostNames.core], isFalse);
        expect(availability.summary, contains('Standalone'));
      } finally {
        process.kill();
        await process.exitCode.timeout(
          const Duration(seconds: 3),
          onTimeout: () => -1,
        );
      }
    },
    skip: hostExe == null || !Platform.isWindows
        ? 'OmniCore host binary недоступен или не Windows'
        : false,
  );
}

void unawaitedDrain(Stream<List<int>> stream) {
  stream.listen((_) {});
}
