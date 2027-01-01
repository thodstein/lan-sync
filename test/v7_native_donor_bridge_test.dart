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
    final telemetry = bridge.telemetry();
    expect(telemetry, isNotNull);
    expect(telemetry!.memoryTotalBytes, greaterThan(0));
    expect(
      telemetry.memoryUsedBytes,
      lessThanOrEqualTo(telemetry.memoryTotalBytes),
    );
    expect(telemetry.memoryUsedPercent, inInclusiveRange(0, 100));
    expect(telemetry.processCount, greaterThan(0));
    // Запись/чтение буфера обмена может быть недоступна в headless-сессии CI;
    // проверяем, что API возвращает согласованный bool/строку без исключений.
    final written = bridge.writeClipboardText('lan-sync-native-donor-test');
    if (written) {
      expect(bridge.readClipboardText(), 'lan-sync-native-donor-test');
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
