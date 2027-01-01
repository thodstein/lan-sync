/// Диагностика подключения к `OmniCoreHostService` (Contract Freeze v1.0).
///
/// Запуск (Windows, хост должен быть запущен, например
/// `omnicore_host_service --foreground`):
///
/// ```powershell
/// dart run tool/omnicore_probe.dart [\\\\.\\pipe\\OmniCoreHost_v1]
/// ```
///
/// Проверяет FFI-транспорт named pipe, `core.heartbeat`, `core.vram.status`
/// и печатает итог; код возврата 1 — хост недоступен/ошибка протокола.
library;

import 'dart:io';

// ignore: depend_on_referenced_packages
import 'package:omnicore_sdk/omnicore_sdk.dart';
import 'package:lan_sync/v2/omnicore/omnicore_ipc_client.dart';
import 'package:lan_sync/v2/omnicore/omnicore_windows_pipe.dart';

Future<void> main(List<String> args) async {
  final pipeName = args.isNotEmpty ? args.first : OmniCoreContractV1.pipeName;
  final client = OmniCoreIpcClient(
    transportFactory: windowsPipeTransportFactory(pipeName: pipeName),
    requestTimeout: const Duration(seconds: 3),
    connectTimeout: const Duration(seconds: 2),
  );
  try {
    await client.connect();
    final heartbeat = await client.heartbeat();
    stdout.writeln(
      'heartbeat: status=${heartbeat.status} unlocked=${heartbeat.unlocked} '
      'timestampMs=${heartbeat.timestampMs}',
    );
    final statusResult = await client.call(OmniCoreContractV1.methodVramStatus);
    final rawStatus = statusResult['status'];
    if (rawStatus is Map) {
      final status = OmniCoreVramStatus.fromJson(
        Map<String, Object?>.from(rawStatus),
      );
      stdout.writeln(
        'vram: available=${status.availableMb}MB allocated=${status.allocatedMb}MB '
        'limit=${status.workingLimitMb}MB reservedDwm=${status.reservedDwmMb}MB',
      );
    }
    stdout.writeln('OMNICORE_PROBE_OK');
  } catch (error) {
    stderr.writeln('OMNICORE_PROBE_ERROR: $error');
    exitCode = 1;
  } finally {
    await client.close();
  }
}
