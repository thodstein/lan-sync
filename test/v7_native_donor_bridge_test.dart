import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/v2/native/native_donor_bridge.dart';

void main() {
  test('NativeDonorBridge: отсутствие библиотеки → null, без падения', () {
    expect(
      NativeDonorBridge.tryOpen(
        searchPaths: <String>['definitely-missing-lansync-native'],
      ),
      isNull,
    );
  });

  test('NativeDonorBridge: реальный Rust cdylib (arboard/sysinfo/notify/self_replace)', () {
    final bridge = NativeDonorBridge.tryOpen();
    if (bridge == null) {
      // На платформе без собранной библиотеки мост корректно деградирует;
      // в CI Windows библиотека собирается перед тестами.
      expect(Platform.isAndroid, isTrue);
      return;
    }
    expect(bridge.version, startsWith('lansync-native/'));
    // Тяжёлые пробы (sysinfo-телеметрия: опрос всех дисков/процессов, и
    // arboard: OpenClipboard) в заблокированной/headless-сессии Windows могут
    // блокироваться (например, на съёмном/зашифрованном томе). CI проверяет их
    // полностью; локальный прогон может выставить
    // LAN_SYNC_SKIP_NATIVE_FFI_PROBES=1 (проверка загрузки DLL и версии остаётся).
    if (Platform.environment['LAN_SYNC_SKIP_NATIVE_FFI_PROBES'] == '1') {
      return;
    }
    final telemetry = bridge.telemetry();
    expect(telemetry, isNotNull);
    expect(telemetry!.memoryTotalBytes, greaterThan(0));
    expect(
      telemetry.memoryUsedBytes,
      lessThanOrEqualTo(telemetry.memoryTotalBytes),
    );
    expect(telemetry.memoryUsedPercent, inInclusiveRange(0, 100));
    expect(telemetry.processCount, greaterThan(0));
    final written = bridge.writeClipboardText('lan-sync-native-donor-test');
    if (written) {
      expect(bridge.readClipboardText(), 'lan-sync-native-donor-test');
    }
  });

  test('defaultSearchPaths: пути десктопа и jniLibs-имя Android', () {
    final paths = NativeDonorBridge.defaultSearchPaths();
    expect(paths, isNotEmpty);
    if (Platform.isAndroid) {
      expect(paths, contains('liblansync_native.so'));
    } else if (Platform.isWindows) {
      expect(paths.first, endsWith('lansync_native.dll'));
    } else {
      expect(paths.first, endsWith('liblansync_native.so'));
    }
  });

  test('NativeTelemetry сериализация/десериализация', () {
    const telemetry = NativeTelemetry(
      cpuUsagePercent: 12.5,
      memoryTotalBytes: 1024,
      memoryUsedBytes: 512,
      memoryUsedPercent: 50,
      diskFreeBytes: 100,
      diskTotalBytes: 200,
      diskFreePercent: 50,
      processCount: 7,
    );
    final restored = NativeTelemetry.fromJson(telemetry.toJson());
    expect(restored.cpuUsagePercent, 12.5);
    expect(restored.memoryTotalBytes, 1024);
    expect(restored.processCount, 7);
  });
}
