/// Абстракции контроля ресурсов: батарея и свободное место на диске.
library;

import 'package:battery_plus/battery_plus.dart';

import 'native_bridge.dart';

/// Источник данных о заряде и статусе питания.
abstract class PowerInfoProvider {
  Future<int> batteryLevel();
  Future<bool> isCharging();
}

/// Реализация через battery_plus (Android / Windows).
class BatteryPowerInfoProvider implements PowerInfoProvider {
  BatteryPowerInfoProvider({Battery? battery})
    : _battery = battery ?? Battery();

  final Battery _battery;

  @override
  Future<int> batteryLevel() async {
    try {
      return await _battery.batteryLevel;
    } catch (_) {
      // На ПК без батареи или в тестовой среде считаем, что заряд достаточен.
      return 100;
    }
  }

  @override
  Future<bool> isCharging() async {
    try {
      final state = await _battery.batteryState;
      return state == BatteryState.charging ||
          state == BatteryState.full ||
          state == BatteryState.connectedNotCharging;
    } catch (_) {
      return true;
    }
  }
}

/// Провайдер свободного места на диске (байты). `null` — неизвестно.
typedef FreeSpaceProvider = Future<int?> Function({String? path});

/// Сервис проверки свободного места через нативный MethodChannel (StatFs / WinAPI).
class DiskSpaceService {
  DiskSpaceService({FreeSpaceProvider? freeSpaceProvider})
    : _provider = freeSpaceProvider ?? _nativeFreeSpace;

  final FreeSpaceProvider _provider;

  static Future<int?> _nativeFreeSpace({String? path}) =>
      NativeBridge.getFreeSpace(path: path);

  Future<int?> freeBytes({String? path}) => _provider(path: path);

  Future<int?> freeMegabytes({String? path}) async {
    final bytes = await freeBytes(path: path);
    return bytes == null ? null : bytes ~/ (1024 * 1024);
  }
}
