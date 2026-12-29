/// Объединяющий фасад платформенных мостов LAN Sync v2.0:
/// Android FGS звонка, динамическая launcher-иконка, OEM-фон и энергоуправление
/// Windows.
///
/// Все компоненты работают через существующий MethodChannel
/// `lan_sync/native` (`NativeBridge.channel`) и безопасно деградируют на
/// неподдерживаемых платформах.
library;

import 'package:flutter/services.dart';

import 'android_call_foreground_service.dart';
import 'android_launcher_icon.dart';
import 'oem_background_service.dart';
import 'windows_power_bridge.dart';

/// Фасад нативных платформенных сервисов v2.0.
class PlatformV2Bridge {
  PlatformV2Bridge({
    MethodChannel? channel,
    bool? androidOverride,
    bool? windowsOverride,
    OemBrandProvider? brandProvider,
  }) : callForegroundService = AndroidCallForegroundService(
         channel: channel,
         androidOverride: androidOverride,
       ),
       launcherIcon = AndroidLauncherIcon(
         channel: channel,
         androidOverride: androidOverride,
       ),
       oemBackground = OemBackgroundService(
         channel: channel,
         androidOverride: androidOverride,
         brandProvider: brandProvider,
       ),
       windowsPower = WindowsPowerBridge(
         channel: channel,
         windowsOverride: windowsOverride,
       );

  final AndroidCallForegroundService callForegroundService;
  final AndroidLauncherIcon launcherIcon;
  final OemBackgroundService oemBackground;
  final WindowsPowerBridge windowsPower;

  static PlatformV2Bridge? _instance;

  /// Общий экземпляр для приложения.
  static PlatformV2Bridge get shared => _instance ??= PlatformV2Bridge();

  /// Сбрасывает общий экземпляр (для тестов).
  static void resetSharedForTesting() {
    _instance = null;
  }
}
