/// Мост к нативным MethodChannel-методам (Android / Windows).
library;

import 'dart:convert';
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
    } catch (_) {
      // Например, ServicesBinding ещё не инициализирован в unit-тестах.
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

  /// Нативный выбор папки на Android (ACTION_OPEN_DOCUMENT_TREE) с возвратом
  /// реального пути файловой системы. `null` — пользователь отменил выбор.
  static Future<String?> pickDirectory() async {
    if (!isAndroid) {
      return null;
    }
    try {
      return await channel.invokeMethod<String>('pickDirectory');
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// Показывает системное уведомление: Android — NotificationManager,
  /// Windows — toast в центре уведомлений через PowerShell/WinRT.
  static Future<bool> showSystemNotification({
    required String title,
    required String body,
    int id = 48721,
  }) async {
    if (isAndroid) {
      try {
        final result = await channel.invokeMethod<bool>(
          'showNotification',
          <String, dynamic>{'title': title, 'body': body, 'id': id},
        );
        return result ?? false;
      } on MissingPluginException {
        return false;
      } on PlatformException {
        return false;
      }
    }
    if (isWindows) {
      try {
        final titleB64 = base64Encode(utf8.encode(title));
        final bodyB64 = base64Encode(utf8.encode(body));
        final script =
            r'''
$ErrorActionPreference = 'SilentlyContinue'
[Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
[Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null
$title = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('__TITLE__'))
$body = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('__BODY__'))
function Esc([string]$s) { return [System.Security.SecurityElement]::Escape($s) }
$xmlString = "<toast><visual><binding template='ToastGeneric'><text>" + (Esc $title) + "</text><text>" + (Esc $body) + "</text></binding></visual></toast>"
$xml = New-Object Windows.Data.Xml.Dom.XmlDocument
$xml.LoadXml($xmlString)
$toast = New-Object Windows.UI.Notifications.ToastNotification $xml
[Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier('LANSync.App').Show($toast)
'''
                .replaceAll('__TITLE__', titleB64)
                .replaceAll('__BODY__', bodyB64);
        final encoded = _encodePowerShellCommand(script);
        await Process.start('powershell.exe', <String>[
          '-NoProfile',
          '-NonInteractive',
          '-ExecutionPolicy',
          'Bypass',
          '-WindowStyle',
          'Hidden',
          '-EncodedCommand',
          encoded,
        ], mode: ProcessStartMode.detached);
        return true;
      } catch (_) {
        return false;
      }
    }
    return false;
  }

  /// Выдан ли доступ к прослушиванию уведомлений (Android).
  static Future<bool> isNotificationListenerEnabled() async {
    if (!isAndroid) {
      return false;
    }
    try {
      final result = await channel.invokeMethod<bool>(
        'isNotificationListenerEnabled',
      );
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Включает/выключает на Android фильтр «только важные уведомления».
  static Future<void> setNotificationImportantOnly(bool enabled) async {
    if (!isAndroid) {
      return;
    }
    try {
      await channel.invokeMethod<void>(
        'setNotificationImportantOnly',
        <String, dynamic>{'enabled': enabled},
      );
    } on MissingPluginException {
      // Канал недоступен в тестовой среде.
    } on PlatformException {
      // Игнорируем.
    }
  }

  /// Отправляет текстовый ответ на зеркалированное уведомление Android
  /// через RemoteInput исходного приложения.
  static Future<bool> replyToNotification({
    required String replyKey,
    required String text,
  }) async {
    if (!isAndroid) {
      return false;
    }
    try {
      final result = await channel.invokeMethod<bool>(
        'replyNotification',
        <String, dynamic>{'replyKey': replyKey, 'text': text},
      );
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Открывает системный экран «Доступ к уведомлениям» (Android).
  static Future<void> openNotificationListenerSettings() async {
    if (!isAndroid) {
      return;
    }
    try {
      await channel.invokeMethod<void>('openNotificationListenerSettings');
    } on MissingPluginException {
      // Канал недоступен в тестовой среде.
    } on PlatformException {
      // Настройки недоступны.
    }
  }

  /// Забирает отложенное действие запуска (например, плитка быстрых настроек
  /// `clipboard`); возвращает null, если запуск обычный.
  static Future<String?> consumeLaunchAction() async {
    if (!isAndroid) {
      return null;
    }
    try {
      final action = await channel.invokeMethod<String>('consumeLaunchAction');
      return action == null || action.isEmpty ? null : action;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// Включена ли служба автозаполнения LAN Sync (Android AutofillService).
  static Future<bool> isAutofillServiceEnabled() async {
    if (!isAndroid) {
      return false;
    }
    try {
      return await channel.invokeMethod<bool>('isAutofillServiceEnabled') ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Открывает системный экран выбора AutofillService (Android).
  static Future<void> openAutofillSettings() async {
    if (!isAndroid) {
      return;
    }
    try {
      await channel.invokeMethod<void>('openAutofillSettings');
    } on MissingPluginException {
      // Канал недоступен в тестовой среде.
    } on PlatformException {
      // Настройки недоступны.
    }
  }

  /// Передаёт расшифрованные записи в нативный AutofillService (только Android).
  static Future<bool> setAutofillEntries(
    List<Map<String, String>> entries,
  ) async {
    if (!isAndroid) {
      return false;
    }
    try {
      return await channel.invokeMethod<bool>(
            'setAutofillEntries',
            <String, dynamic>{'entries': entries},
          ) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Очищает кэш автозаполнения (при блокировке/выключении).
  static Future<void> clearAutofillEntries() async {
    if (!isAndroid) {
      return;
    }
    try {
      await channel.invokeMethod<void>('clearAutofillEntries');
    } on MissingPluginException {
      // Канал недоступен.
    } on PlatformException {
      // Игнорируем.
    }
  }

  /// Запускает громкий сигнал «Найти устройство»:
  ///  * Android — звонок будильника + вибрация через MethodChannel `ringDevice`;
  ///  * Windows — скрытый PowerShell-скрипт с периодическим beep и toast;
  ///  * другие платформы — `false` (сигнал не поддерживается).
  ///
  /// Не блокирует UI и никогда не бросает исключение.
  static Future<bool> ringDevice({
    int durationSeconds = 10,
    String? message,
  }) async {
    final seconds = durationSeconds < 1
        ? 1
        : (durationSeconds > 60 ? 60 : durationSeconds);
    if (isAndroid) {
      try {
        final result = await channel.invokeMethod<bool>(
          'ringDevice',
          <String, dynamic>{
            'durationSeconds': seconds,
            'message': message ?? '',
          },
        );
        return result ?? false;
      } on MissingPluginException {
        return false;
      } on PlatformException {
        return false;
      } catch (_) {
        return false;
      }
    }
    if (isWindows) {
      try {
        final iterations = seconds * 2;
        final messageB64 = base64Encode(utf8.encode(message ?? ''));
        final script =
            r'''
$ErrorActionPreference = 'SilentlyContinue'
$text = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('__MESSAGE__'))
if ($text) {
  try {
    [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
    [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null
    $xmlString = "<toast><visual><binding template='ToastGeneric'><text>LAN Sync</text><text>" + [System.Security.SecurityElement]::Escape($text) + "</text></binding></visual></toast>"
    $xml = New-Object Windows.Data.Xml.Dom.XmlDocument
    $xml.LoadXml($xmlString)
    $toast = New-Object Windows.UI.Notifications.ToastNotification $xml
    [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier('LANSync.App').Show($toast)
  } catch {}
}
for ($i = 0; $i -lt __ITERATIONS__; $i++) {
  [console]::beep(880, 250)
  Start-Sleep -Milliseconds 250
}
'''
                .replaceAll('__MESSAGE__', messageB64)
                .replaceAll('__ITERATIONS__', '$iterations');
        final encoded = _encodePowerShellCommand(script);
        await Process.start('powershell.exe', <String>[
          '-NoProfile',
          '-NonInteractive',
          '-ExecutionPolicy',
          'Bypass',
          '-WindowStyle',
          'Hidden',
          '-EncodedCommand',
          encoded,
        ], mode: ProcessStartMode.detached);
        return true;
      } catch (_) {
        return false;
      }
    }
    return false;
  }

  /// Останавливает локальный сигнал «Найти устройство».
  ///
  /// Android — через MethodChannel `stopRing`; Windows — звук ограничен
  /// длительностью сигнала и останавливается сам; другие платформы — `false`.
  static Future<bool> stopRing() async {
    if (isAndroid) {
      try {
        final result = await channel.invokeMethod<bool>('stopRing');
        return result ?? false;
      } on MissingPluginException {
        return false;
      } on PlatformException {
        return false;
      } catch (_) {
        return false;
      }
    }
    if (isWindows) {
      return true;
    }
    return false;
  }

  // ---------------------------------------------------------------------------
  // Голосовой звонок: PCM-плеер и маршрут звука (Android AudioTrack / Windows WinMM)
  // ---------------------------------------------------------------------------

  /// Запускает нативный потоковый PCM16-плеер (16 бит, моно/стерео).
  ///
  /// Android — AudioTrack, Windows — waveOut. На других платформах,
  /// при отсутствии плагина или ошибке платформы возвращает `false`.
  static Future<bool> pcmPlayStart({
    int sampleRate = 16000,
    int channels = 1,
  }) async {
    if (!isAndroid && !isWindows) {
      return false;
    }
    try {
      final result = await channel.invokeMethod<bool>(
        'pcmPlayStart',
        <String, dynamic>{'sampleRate': sampleRate, 'channels': channels},
      );
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    } catch (_) {
      return false;
    }
  }

  /// Ставит PCM16-чанк в очередь нативного плеера.
  static Future<bool> pcmPlayChunk(Uint8List bytes) async {
    if (bytes.isEmpty || (!isAndroid && !isWindows)) {
      return false;
    }
    try {
      final result = await channel.invokeMethod<bool>(
        'pcmPlayChunk',
        <String, dynamic>{'bytes': bytes},
      );
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    } catch (_) {
      return false;
    }
  }

  /// Останавливает нативный PCM-плеер и очищает очередь.
  static Future<bool> pcmPlayStop() async {
    if (!isAndroid && !isWindows) {
      return false;
    }
    try {
      final result = await channel.invokeMethod<bool>('pcmPlayStop');
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    } catch (_) {
      return false;
    }
  }

  /// Переключает громкую связь звонка (Android — AudioManager, Windows — no-op).
  static Future<bool> callSetSpeaker(bool enabled) async {
    if (!isAndroid && !isWindows) {
      return false;
    }
    try {
      final result = await channel.invokeMethod<bool>(
        'callSetSpeaker',
        <String, dynamic>{'enabled': enabled},
      );
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    } catch (_) {
      return false;
    }
  }

  static String _encodePowerShellCommand(String script) {
    final bytes = <int>[];
    for (final unit in script.codeUnits) {
      bytes.add(unit & 0xFF);
      bytes.add((unit >> 8) & 0xFF);
    }
    return base64Encode(bytes);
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
