/// Android foreground-служба видеозвонка (типы `camera|microphone`).
///
/// Канал `lan_sync/native` → `MainActivity.kt` →
/// `CallForegroundService.kt`. На не-Android платформах, при отсутствии
/// плагина или ошибке платформы методы возвращают безопасный результат с
/// причиной и никогда не бросают исключений.
library;

import 'package:flutter/services.dart';

import '../../core/utils/native_bridge.dart';

/// Результат запуска foreground-службы звонка.
class CallForegroundServiceStartResult {
  const CallForegroundServiceStartResult({
    required this.started,
    required this.running,
    required this.camera,
    required this.microphone,
    this.reason,
  });

  const CallForegroundServiceStartResult.failure(this.reason)
    : started = false,
      running = false,
      camera = false,
      microphone = false;

  /// Нативный вызов `startForegroundService` принят системой.
  final bool started;

  /// Служба считается запущенной (подтверждается `isRunning`).
  final bool running;

  /// Тип `camera` включён (разрешение CAMERA выдано и запрошен).
  final bool camera;

  /// Тип `microphone` включён (разрешение RECORD_AUDIO выдано и запрошен).
  final bool microphone;

  /// Код причины отказа/ошибки (`permission_denied`,
  /// `foreground_start_not_allowed`, `unsupported_platform`, ...).
  final String? reason;

  bool get ok => started && reason == null;

  factory CallForegroundServiceStartResult.fromMap(Map<String, dynamic> map) {
    final rawReason = map['reason'];
    return CallForegroundServiceStartResult(
      started: map['started'] == true,
      running: map['running'] == true,
      camera: map['camera'] == true,
      microphone: map['microphone'] == true,
      reason: rawReason is String && rawReason.isNotEmpty ? rawReason : null,
    );
  }
}

/// Dart-обёртка над нативной foreground-службой звонка Android.
class AndroidCallForegroundService {
  AndroidCallForegroundService({MethodChannel? channel, bool? androidOverride})
    : _channel = channel ?? NativeBridge.channel,
      _androidOverride = androidOverride;

  final MethodChannel _channel;
  final bool? _androidOverride;

  bool get _isAndroid => _androidOverride ?? NativeBridge.isAndroid;

  /// Запускает (или обновляет) foreground-службу звонка.
  ///
  /// [camera] и [microphone] задают требуемые типы; если хотя бы одно
  /// разрешение не выдано, соответствующий тип опускается. Если не выдан ни
  /// один — возвращается `permission_denied`.
  Future<CallForegroundServiceStartResult> start({
    String? title,
    String? body,
    bool camera = true,
    bool microphone = true,
  }) async {
    if (!_isAndroid) {
      return const CallForegroundServiceStartResult.failure(
        'unsupported_platform',
      );
    }
    if (!camera && !microphone) {
      return const CallForegroundServiceStartResult.failure(
        'invalid_arguments',
      );
    }
    try {
      final raw = await _channel.invokeMethod<dynamic>(
        'startCallForegroundService',
        <String, dynamic>{
          'title': title ?? '',
          'body': body ?? '',
          'camera': camera,
          'microphone': microphone,
        },
      );
      if (raw is Map) {
        return CallForegroundServiceStartResult.fromMap(
          Map<String, dynamic>.from(raw),
        );
      }
      return const CallForegroundServiceStartResult.failure('invalid_response');
    } on MissingPluginException {
      return const CallForegroundServiceStartResult.failure('missing_plugin');
    } on PlatformException catch (error) {
      return CallForegroundServiceStartResult.failure(
        'platform_error:${error.code}',
      );
    } catch (_) {
      return const CallForegroundServiceStartResult.failure('unavailable');
    }
  }

  /// Останавливает службу и убирает уведомление звонка.
  Future<bool> stop() async {
    if (!_isAndroid) {
      return false;
    }
    try {
      return await _channel.invokeMethod<bool>('stopCallForegroundService') ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    } catch (_) {
      return false;
    }
  }

  /// Запущена ли foreground-служба звонка в данный момент.
  Future<bool> isRunning() async {
    if (!_isAndroid) {
      return false;
    }
    try {
      return await _channel.invokeMethod<bool>(
            'isCallForegroundServiceRunning',
          ) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    } catch (_) {
      return false;
    }
  }
}
