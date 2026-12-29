/// Динамическая launcher-иконка Android (activity-alias).
///
/// ВАЖНО: нативная реализация использует
/// `PackageManager.setComponentEnabledSetting` с флагом `DONT_KILL_APP`
/// (собственный процесс не убивается). Однако переключение enabled-состояния
/// алиаса может заставить лаунчер/прошивку перерисовать иконку с задержкой
/// или перезапустить лаунчер; на некоторых OEM-прошивках иконка может
/// временно исчезнуть с рабочего стола. Вызывайте смену стиля осознанно
/// (например, из настроек приложения) и сохраняйте выбор только после
/// успешного ответа [AndroidLauncherIcon.setStyle].
library;

import 'package:flutter/services.dart';

import '../../core/utils/native_bridge.dart';

/// Доступные стили launcher-иконки (совпадают с activity-alias в манифесте).
enum LauncherIconStyle {
  classic('classic'),
  teal('teal'),
  dark('dark');

  const LauncherIconStyle(this.wireName);

  /// Имя стиля в MethodChannel и белом списке Native.
  final String wireName;

  static LauncherIconStyle? fromWire(String? value) {
    for (final style in LauncherIconStyle.values) {
      if (style.wireName == value) {
        return style;
      }
    }
    return null;
  }
}

/// Результат получения/смены стиля иконки.
class LauncherIconResult {
  const LauncherIconResult({
    required this.style,
    required this.supported,
    this.error,
  });

  /// Фактический стиль (для ошибок — запрошенный/известный по умолчанию).
  final LauncherIconStyle style;

  /// Нативная операция выполнена успешно.
  final bool supported;

  /// Код ошибки: `unsupported_platform`, `unsupported`, `missing_plugin`,
  /// `platform_error:<CODE>`, `invalid_response`, `unavailable`.
  final String? error;

  bool get ok => supported && error == null;
}

/// Dart-обёртка над `LauncherIconManager.kt` (канал `lan_sync/native`).
class AndroidLauncherIcon {
  AndroidLauncherIcon({MethodChannel? channel, bool? androidOverride})
    : _channel = channel ?? NativeBridge.channel,
      _androidOverride = androidOverride;

  final MethodChannel _channel;
  final bool? _androidOverride;

  bool get _isAndroid => _androidOverride ?? NativeBridge.isAndroid;

  /// Возвращает фактически активный стиль иконки.
  Future<LauncherIconResult> getStyle() async {
    if (!_isAndroid) {
      return const LauncherIconResult(
        style: LauncherIconStyle.classic,
        supported: false,
        error: 'unsupported_platform',
      );
    }
    try {
      final raw = await _channel.invokeMethod<dynamic>('getLauncherIconStyle');
      final style = raw is String ? LauncherIconStyle.fromWire(raw) : null;
      if (style == null) {
        return const LauncherIconResult(
          style: LauncherIconStyle.classic,
          supported: false,
          error: 'invalid_response',
        );
      }
      return LauncherIconResult(style: style, supported: true);
    } on MissingPluginException {
      return const LauncherIconResult(
        style: LauncherIconStyle.classic,
        supported: false,
        error: 'missing_plugin',
      );
    } on PlatformException catch (error) {
      return LauncherIconResult(
        style: LauncherIconStyle.classic,
        supported: false,
        error: error.code == 'UNSUPPORTED'
            ? 'unsupported'
            : 'platform_error:${error.code}',
      );
    } catch (_) {
      return const LauncherIconResult(
        style: LauncherIconStyle.classic,
        supported: false,
        error: 'unavailable',
      );
    }
  }

  /// Переключает launcher-иконку на [style] (белый список проверяется и в
  /// Dart, и в Native). Возвращает фактический стиль после переключения.
  ///
  /// См. предупреждение о возможном перезапуске/обновлении лаунчера в
  /// документации библиотеки.
  Future<LauncherIconResult> setStyle(LauncherIconStyle style) async {
    if (!_isAndroid) {
      return LauncherIconResult(
        style: style,
        supported: false,
        error: 'unsupported_platform',
      );
    }
    try {
      final raw = await _channel.invokeMethod<dynamic>(
        'setLauncherIconStyle',
        <String, dynamic>{'style': style.wireName},
      );
      final actual = raw is String ? LauncherIconStyle.fromWire(raw) : null;
      if (actual == null) {
        return LauncherIconResult(
          style: style,
          supported: false,
          error: 'invalid_response',
        );
      }
      return LauncherIconResult(style: actual, supported: true);
    } on MissingPluginException {
      return LauncherIconResult(
        style: style,
        supported: false,
        error: 'missing_plugin',
      );
    } on PlatformException catch (error) {
      return LauncherIconResult(
        style: style,
        supported: false,
        error: error.code == 'UNSUPPORTED'
            ? 'unsupported'
            : 'platform_error:${error.code}',
      );
    } catch (_) {
      return LauncherIconResult(
        style: style,
        supported: false,
        error: 'unavailable',
      );
    }
  }
}
