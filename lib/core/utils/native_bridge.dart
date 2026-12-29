/// Мост к нативным MethodChannel-методам (Android / Windows).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Результат проверки подписи обновления (APK / Authenticode Windows).
enum SignatureState { valid, invalid, notSigned, unavailable }

/// Запуск процесса с ожиданием результата (инъекция в тестах).
typedef ProcessRunCallback = Future<ProcessResult> Function(
  String executable,
  List<String> arguments,
);

/// Запуск процесса без ожидания результата (инъекция в тестах).
typedef ProcessStartCallback = Future<Process> Function(
  String executable,
  List<String> arguments, {
  ProcessStartMode? mode,
});

Future<ProcessResult> _defaultProcessRun(
  String executable,
  List<String> arguments,
) => Process.run(executable, arguments);

Future<Process> _defaultProcessStart(
  String executable,
  List<String> arguments, {
  ProcessStartMode? mode,
}) =>
    Process.start(executable, arguments, mode: mode ?? ProcessStartMode.normal);

/// Абстракция запуска системных процессов (PowerShell на Windows) для
/// [NativeBridge]; в тестах подменяется без реального запуска процессов.
class ProcessRunner {
  const ProcessRunner({
    this.run = _defaultProcessRun,
    this.start = _defaultProcessStart,
  });

  final ProcessRunCallback run;
  final ProcessStartCallback start;
}

/// Действие (кнопка) в системном уведомлении Windows.
class NativeToastAction {
  const NativeToastAction({required this.label, required this.arguments});

  /// Надпись на кнопке.
  final String label;

  /// Аргументы действия: ссылка `lansync://...`.
  final String arguments;
}

/// Обёртка над MethodChannel "lan_sync/native".
///
/// Android: MainActivity.kt (MulticastLock, FLAG_SECURE, StatFs).
/// Windows: windows/runner/flutter_window.cpp (свободное место на диске).
class NativeBridge {
  NativeBridge._();

  static const MethodChannel channel = MethodChannel('lan_sync/native');

  /// Запуск процессов PowerShell/команд; по умолчанию — [Process.run]/
  /// [Process.start]. Тесты подменяют раннер и восстанавливают в tearDown.
  static ProcessRunner processRunner = const ProcessRunner();

  /// Переопределение платформы Windows для тестов Windows-веток на любой ОС.
  @visibleForTesting
  static bool? debugIsWindowsOverride;

  static bool get isAndroid => !kIsWeb && Platform.isAndroid;
  static bool get isWindows =>
      debugIsWindowsOverride ?? (!kIsWeb && Platform.isWindows);

  /// Отложенное действие запуска (Windows-ссылка lansync:// при старте или
  /// событие, пришедшее до готовности UI).
  static String? _pendingLaunchAction;

  /// Процесс PowerShell, воспроизводящий сигнал «Найти устройство» в Windows.
  static Process? _windowsRingProcess;

  static final StreamController<String> _launchActionController =
      StreamController<String>.broadcast();

  /// Поток внешних действий (второй экземпляр Windows, pending-очередь).
  static Stream<String> get launchActions => _launchActionController.stream;

  /// Запоминает действие запуска до первого вызова [consumeLaunchAction].
  static void setInitialLaunchAction(String? action) {
    final trimmed = action?.trim() ?? '';
    if (trimmed.isNotEmpty) {
      _pendingLaunchAction = trimmed;
    }
  }

  /// Доставляет действие в UI; если UI ещё не подписан — откладывает его.
  static void pushLaunchAction(String action) {
    final trimmed = action.trim();
    if (trimmed.isEmpty) {
      return;
    }
    if (_launchActionController.hasListener) {
      _launchActionController.add(trimmed);
    } else {
      _pendingLaunchAction ??= trimmed;
    }
  }

  /// Совместимость со старыми вызовами: алиас [pushLaunchAction].
  static void enqueueLaunchAction(String action) => pushLaunchAction(action);

  /// Сбрасывает отложенное действие (для тестов).
  @visibleForTesting
  static void resetLaunchActionsForTesting() {
    _pendingLaunchAction = null;
  }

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

  /// Тип активной сети Android (online/wifi/cellular/vpn/metered) без
  /// геолокации и чтения SSID. `null` вне Android/в тестовой среде.
  static Future<Map<String, dynamic>?> getNetworkTransport() async {
    if (!isAndroid) {
      return null;
    }
    try {
      final result = await channel.invokeMethod<dynamic>('getNetworkTransport');
      if (result is Map) {
        return Map<String, dynamic>.from(result);
      }
      return null;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    } catch (_) {
      return null;
    }
  }

  /// Диагностика фоновых ограничений Android (OEM, экономия заряда,
  /// игнорирование оптимизации батареи, ограничение фоновой активности).
  /// Возвращает `null` вне Android/в тестовой среде без MethodChannel.
  static Future<Map<String, dynamic>?> getBackgroundRestrictions() async {
    if (!isAndroid) {
      return null;
    }
    try {
      final result = await channel.invokeMethod<dynamic>(
        'getBackgroundRestrictions',
      );
      if (result is Map) {
        return Map<String, dynamic>.from(result);
      }
      return null;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    } catch (_) {
      return null;
    }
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
    List<NativeToastAction>? actions,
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
        final effectiveActions =
            actions ??
            const <NativeToastAction>[
              NativeToastAction(label: 'Открыть', arguments: 'lansync://open'),
            ];
        final actionsXml = effectiveActions.isEmpty
            ? ''
            : '<actions>${effectiveActions.map((action) => '<action content="${_xmlEscape(action.label)}" activationType="protocol" arguments="${_xmlEscape(action.arguments)}"/>').join()}</actions>';
        final actionsB64 = base64Encode(utf8.encode(actionsXml));
        final script =
            r'''
$ErrorActionPreference = 'SilentlyContinue'
[Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
[Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null
$title = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('__TITLE__'))
$body = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('__BODY__'))
$actions = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('__ACTIONS__'))
function Esc([string]$s) { return [System.Security.SecurityElement]::Escape($s) }
$xmlString = "<toast activationType='protocol' launch='lansync://open'><visual><binding template='ToastGeneric'><text>" + (Esc $title) + "</text><text>" + (Esc $body) + "</text></binding></visual>" + $actions + "</toast>"
$xml = New-Object Windows.Data.Xml.Dom.XmlDocument
$xml.LoadXml($xmlString)
$toast = New-Object Windows.UI.Notifications.ToastNotification $xml
[Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier('LANSync.App').Show($toast)
'''
                .replaceAll('__TITLE__', titleB64)
                .replaceAll('__BODY__', bodyB64)
                .replaceAll('__ACTIONS__', actionsB64);
        final encoded = _encodePowerShellCommand(script);
        await processRunner.start('powershell.exe', <String>[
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

  /// Отменяет ранее показанное системное уведомление Android по [id].
  static Future<bool> cancelSystemNotification({int id = 48721}) async {
    if (!isAndroid) {
      return false;
    }
    try {
      final result = await channel.invokeMethod<bool>(
        'cancelNotification',
        <String, dynamic>{'id': id},
      );
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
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
  /// `clipboard` или ссылка `lansync://...`); возвращает null, если запуск
  /// обычный.
  static Future<String?> consumeLaunchAction() async {
    final pending = _pendingLaunchAction;
    if (pending != null && pending.isNotEmpty) {
      _pendingLaunchAction = null;
      return pending;
    }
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
        final process = await processRunner.start('powershell.exe', <String>[
          '-NoProfile',
          '-NonInteractive',
          '-ExecutionPolicy',
          'Bypass',
          '-WindowStyle',
          'Hidden',
          '-EncodedCommand',
          encoded,
        ], mode: ProcessStartMode.detached);
        _windowsRingProcess?.kill();
        _windowsRingProcess = process;
        return true;
      } catch (_) {
        return false;
      }
    }
    return false;
  }

  /// Останавливает локальный сигнал «Найти устройство».
  ///
  /// Android — через MethodChannel `stopRing`; Windows — завершение
  /// PowerShell-процесса сигнала; другие платформы — `false`.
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
      final process = _windowsRingProcess;
      _windowsRingProcess = null;
      if (process == null) {
        return true;
      }
      try {
        process.kill();
        return true;
      } catch (_) {
        return false;
      }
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

  static String _xmlEscape(String value) {
    return value
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&apos;');
  }

  /// Проверяет подпись APK тем же сертификатом, что и текущее приложение
  /// (Android, `MainActivity.verifyApkSignature`).
  static Future<bool> verifyApkSignature(String path) async {
    if (!isAndroid) {
      return false;
    }
    try {
      final result = await channel.invokeMethod<bool>(
        'verifyApkSignature',
        <String, dynamic>{'path': path},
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

  /// Проверяет Authenticode-подпись файла Windows (EXE/MSIX/ZIP).
  ///
  /// ZIP-архивы обновлений обычно не подписаны — для них возвращается
  /// [SignatureState.notSigned]; проверка выполняется для PE-файлов.
  static Future<SignatureState> checkWindowsSignature(
    String path, {
    Duration timeout = const Duration(seconds: 20),
  }) async {
    if (!isWindows) {
      return SignatureState.unavailable;
    }
    try {
      final pathB64 = base64Encode(utf8.encode(path));
      final script =
          r'''
$ErrorActionPreference = 'Stop'
$p = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('__PATH__'))
$sig = Get-AuthenticodeSignature -LiteralPath $p
if ($null -eq $sig) { Write-Output 'unavailable'; exit 0 }
switch ($sig.Status.ToString()) {
  'Valid' { Write-Output 'valid' }
  'NotSigned' { Write-Output 'not_signed' }
  default { Write-Output ('invalid:' + $sig.Status.ToString()) }
}
'''
              .replaceAll('__PATH__', pathB64);
      final encoded = _encodePowerShellCommand(script);
      final result = await processRunner
          .run('powershell.exe', <String>[
            '-NoProfile',
            '-NonInteractive',
            '-ExecutionPolicy',
            'Bypass',
            '-WindowStyle',
            'Hidden',
            '-EncodedCommand',
            encoded,
          ])
          .timeout(timeout);
      final output = '${result.stdout}'.trim();
      if (output == 'valid') {
        return SignatureState.valid;
      }
      if (output == 'not_signed') {
        return SignatureState.notSigned;
      }
      if (output.startsWith('invalid')) {
        return SignatureState.invalid;
      }
      return SignatureState.unavailable;
    } catch (_) {
      return SignatureState.unavailable;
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
