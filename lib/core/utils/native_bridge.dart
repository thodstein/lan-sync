/// Мост к нативным MethodChannel-методам (Android / Windows).
library;

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Обёртка над MethodChannel "lan_sync/native".
///
/// Android: MainActivity.kt (MulticastLock, FLAG_SECURE, StatFs).
/// Windows: windows/runner/flutter_window.cpp (свободное место на диске).
class NativeBridge {
  NativeBridge._();

  static const MethodChannel channel = MethodChannel('lan_sync/native');

  static bool get isAndroid => !kIsWeb && Platform.isAndroid;
  static bool get isWindows => !kIsWeb && Platform.isWindows;

  /// Захватывает WifiManager.MulticastLock (только Android).
  static Future<bool> acquireMulticastLock() async {
    if (!isAndroid) {
      return false;
    }
    try {
      final result = await channel.invokeMethod<bool>('acquireMulticastLock');
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Освобождает WifiManager.MulticastLock (только Android).
  static Future<bool> releaseMulticastLock() async {
    if (!isAndroid) {
      return false;
    }
    try {
      final result = await channel.invokeMethod<bool>('releaseMulticastLock');
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Проверяет, удерживается ли MulticastLock (только Android).
  static Future<bool> isMulticastLockHeld() async {
    if (!isAndroid) {
      return false;
    }
    try {
      final result = await channel.invokeMethod<bool>('isMulticastLockHeld');
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Включает/выключает FLAG_SECURE (защита от скриншотов, Android).
  static Future<bool> setSecureFlag(bool enabled) async {
    if (!isAndroid) {
      return false;
    }
    try {
      final result = await channel.invokeMethod<bool>(
        'setSecureFlag',
        <String, dynamic>{'enabled': enabled},
      );
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Свободное место на диске в байтах для указанного пути.
  ///
  /// Возвращает `null`, если нативный канал недоступен (например, в тестах).
  static Future<int?> getFreeSpace({String? path}) async {
    try {
      final result = await channel.invokeMethod<dynamic>(
        'getFreeSpace',
        <String, dynamic>{'path': path},
      );
      if (result is Map) {
        final raw = result['freeBytes'];
        if (raw is int) {
          return raw;
        }
        if (raw is num) {
          return raw.toInt();
        }
      }
      if (result is int) {
        return result;
      }
      return null;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// Свободное место на диске в мегабайтах.
  static Future<int?> getFreeSpaceMb({String? path}) async {
    final bytes = await getFreeSpace(path: path);
    if (bytes == null) {
      return null;
    }
    return bytes ~/ (1024 * 1024);
  }

  /// Запускает системный установщик APK на Android (обновление поверх старой версии).
  ///
  /// Возвращает статус: `started`, `permission_required`, `unsupported` или `error: …`.
  static Future<String> installApk(String path) async {
    if (!isAndroid) {
      return 'unsupported';
    }
    try {
      final result = await channel.invokeMapMethod<String, dynamic>(
        'installApk',
        <String, dynamic>{'path': path},
      );
      return '${result?['status'] ?? 'unknown'}';
    } on MissingPluginException {
      return 'unsupported';
    } on PlatformException catch (error) {
      return 'error: ${error.message ?? error.code}';
    } catch (error) {
      return 'error: $error';
    }
  }
}
