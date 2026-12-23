/// Фоновая служба Android (flutter_foreground_task, dataSync) и приём Share Intent.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';

import '../../core/models/file_models.dart';

/// Точка входа фонового изолята flutter_foreground_task (top-level функция).
@pragma('vm:entry-point')
void lanSyncForegroundTaskCallback() {
  FlutterForegroundTask.setTaskHandler(LanSyncTaskHandler());
}

/// Обработчик фоновой задачи: раз в минуту посылает main-изоляту тик для автосинхронизации.
class LanSyncTaskHandler extends TaskHandler {
  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {
    FlutterForegroundTask.sendDataToMain(<String, dynamic>{
      'event': 'started',
      'timestamp': timestamp.millisecondsSinceEpoch,
      'starter': starter.name,
    });
  }

  @override
  void onRepeatEvent(DateTime timestamp) {
    FlutterForegroundTask.sendDataToMain(<String, dynamic>{
      'event': 'tick',
      'timestamp': timestamp.millisecondsSinceEpoch,
    });
  }

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {
    FlutterForegroundTask.sendDataToMain(<String, dynamic>{
      'event': 'destroyed',
      'timestamp': timestamp.millisecondsSinceEpoch,
      'timeout': isTimeout,
    });
  }

  @override
  void onReceiveData(Object data) {
    FlutterForegroundTask.sendDataToMain(<String, dynamic>{
      'event': 'data',
      'payload': '$data',
    });
  }

  @override
  void onNotificationButtonPressed(String id) {
    final action = switch (id) {
      'sync' => 'sync',
      'chat' => 'chat',
      'photo' => 'photo_backup',
      _ => id,
    };
    FlutterForegroundTask.sendDataToMain(<String, dynamic>{
      'event': 'action',
      'action': action,
    });
  }
}

/// Управление постоянным уведомлением и фоновой службой dataSync на Android.
class AndroidBackgroundService {
  AndroidBackgroundService({this.onWakeTick, this.onTimeout, this.onAction});

  /// Колбэк при тике фоновой задачи (вызывается в main-изоляте).
  final void Function()? onWakeTick;

  /// Колбэк при остановке службы системой по лимиту Android 15 (6 ч/24 ч).
  final void Function()? onTimeout;

  /// Колбэк при нажатии кнопки в постоянном уведомлении (sync/chat/photo).
  final void Function(String action)? onAction;

  static const String channelId = 'lan_sync_sync_service';
  static const int serviceId = 48720;

  static const List<NotificationButton> _notificationButtons =
      <NotificationButton>[
        NotificationButton(id: 'sync', text: 'Синхронизировать'),
        NotificationButton(id: 'chat', text: 'Чат'),
        NotificationButton(id: 'photo', text: 'Фото'),
      ];

  bool _initialized = false;
  bool _running = false;

  bool get isSupported => !kIsWeb && Platform.isAndroid;
  bool get isRunning => _running;

  /// Инициализирует flutter_foreground_task и канал связи с main-изолятом.
  Future<void> initialize() async {
    if (!isSupported || _initialized) {
      return;
    }
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: channelId,
        channelName: 'LAN Sync — синхронизация',
        channelDescription:
            'Постоянное уведомление фоновой синхронизации LAN Sync (dataSync).',
        channelImportance: NotificationChannelImportance.LOW,
        priority: NotificationPriority.LOW,
        onlyAlertOnce: true,
        visibility: NotificationVisibility.VISIBILITY_PUBLIC,
      ),
      iosNotificationOptions: const IOSNotificationOptions(
        showNotification: false,
      ),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.repeat(60000),
        // Android 15 (API 35) запрещает BOOT_COMPLETED-приёмникам запускать
        // dataSync-службу; служба стартует при открытии приложения, а на Android 15
        // плагин сам обрабатывает onTimeout (лимит 6 ч/24 ч) и останавливается.
        autoRunOnBoot: false,
        autoRunOnMyPackageReplaced: false,
        allowWakeLock: true,
        allowWifiLock: true,
      ),
    );
    FlutterForegroundTask.initCommunicationPort();
    FlutterForegroundTask.addTaskDataCallback(_onTaskData);
    _initialized = true;
  }

  void _onTaskData(Object data) {
    if (data is Map) {
      final event = data['event'];
      if (event == 'tick' || event == 'started') {
        onWakeTick?.call();
      } else if (event == 'destroyed' && data['timeout'] == true) {
        _running = false;
        onTimeout?.call();
      } else if (event == 'action') {
        final action = '${data['action'] ?? ''}'.trim();
        if (action.isNotEmpty) {
          onAction?.call(action);
        }
      }
    }
  }

  /// Запускает foreground-службу с типом dataSync (Android 14+).
  Future<bool> start() async {
    if (!isSupported) {
      return false;
    }
    if (!_initialized) {
      await initialize();
    }
    try {
      if (await FlutterForegroundTask.isRunningService) {
        _running = true;
        return true;
      }
      final result = await FlutterForegroundTask.startService(
        serviceId: serviceId,
        serviceTypes: const <ForegroundServiceTypes>[
          ForegroundServiceTypes.dataSync,
        ],
        notificationTitle: 'LAN Sync активен',
        notificationText: 'Ожидание доверенной Wi-Fi сети и сопряжённого ПК…',
        notificationButtons: _notificationButtons,
        callback: lanSyncForegroundTaskCallback,
      );
      _running = result is ServiceRequestSuccess;
      return _running;
    } catch (_) {
      _running = false;
      return false;
    }
  }

  /// Обновляет текст постоянного уведомления.
  Future<void> updateNotification({
    required String title,
    required String text,
  }) async {
    if (!isSupported || !_initialized) {
      return;
    }
    try {
      if (await FlutterForegroundTask.isRunningService) {
        await FlutterForegroundTask.updateService(
          notificationTitle: title,
          notificationText: text,
          notificationButtons: _notificationButtons,
        );
      }
    } catch (_) {
      // Обновление уведомления не критично.
    }
  }

  /// Останавливает foreground-службу.
  Future<void> stop() async {
    if (!isSupported) {
      return;
    }
    try {
      if (await FlutterForegroundTask.isRunningService) {
        await FlutterForegroundTask.stopService();
      }
    } catch (_) {
      // Служба уже остановлена.
    }
    _running = false;
  }

  // ---------------------------------------------------------------------------
  // Мастер разрешений Android
  // ---------------------------------------------------------------------------

  static const Map<String, Permission> _wizardPermissions =
      <String, Permission>{
        'Уведомления': Permission.notification,
        'Местоположение (SSID Wi-Fi / Wi-Fi Direct)': Permission.location,
        'Устройства рядом (Wi-Fi Direct)': Permission.nearbyWifiDevices,
        'Контакты': Permission.contacts,
        'Камера (QR-сканирование)': Permission.camera,
        'Фото (READ_MEDIA_IMAGES)': Permission.photos,
        'Видео (READ_MEDIA_VIDEO)': Permission.videos,
        'Все файлы (MANAGE_EXTERNAL_STORAGE)': Permission.manageExternalStorage,
        'Игнорирование оптимизации батареи':
            Permission.ignoreBatteryOptimizations,
      };

  /// Текущие статусы разрешений для чек-листа мастера.
  Future<Map<String, bool>> checkEssentialPermissions() async {
    final result = <String, bool>{};
    if (!isSupported) {
      return result;
    }
    for (final entry in _wizardPermissions.entries) {
      try {
        final status = await entry.value.status;
        result[entry.key] = status.isGranted || status.isLimited;
      } catch (_) {
        result[entry.key] = false;
      }
    }
    return result;
  }

  /// Последовательно запрашивает все системные разрешения (кроме уведомлений — при необходимости).
  Future<Map<String, bool>> requestEssentialPermissions() async {
    final result = <String, bool>{};
    if (!isSupported) {
      return result;
    }
    for (final entry in _wizardPermissions.entries) {
      try {
        var status = await entry.value.status;
        if (!(status.isGranted || status.isLimited)) {
          status = await entry.value.request();
        }
        result[entry.key] = status.isGranted || status.isLimited;
      } catch (_) {
        result[entry.key] = false;
      }
    }
    return result;
  }

  /// Открывает системные настройки приложения (если разрешение отклонено навсегда).
  Future<void> openAppSettingsPage() async {
    try {
      await openAppSettings();
    } catch (_) {
      // Настройки недоступны в тестовой среде.
    }
  }
}

/// Слушатель Share Intent (receive_sharing_intent): мгновенная отправка файлов и текста.
class ShareIntentListener {
  ShareIntentListener({required this.onPayloads});

  final Future<void> Function(List<SharedPayload> payloads) onPayloads;

  StreamSubscription<List<SharedMediaFile>>? _subscription;
  bool _started = false;

  bool get isSupported => !kIsWeb && Platform.isAndroid;

  /// Подписывается на начальный и последующие Share Intent.
  Future<void> start() async {
    if (!isSupported || _started) {
      return;
    }
    _started = true;
    try {
      final initial = await ReceiveSharingIntent.instance.getInitialMedia();
      if (initial.isNotEmpty) {
        await _dispatch(initial);
        try {
          await ReceiveSharingIntent.instance.reset();
        } catch (_) {}
      }
    } catch (_) {
      // Приложение запущено не через «Поделиться».
    }
    try {
      _subscription = ReceiveSharingIntent.instance.getMediaStream().listen(
        (files) {
          if (files.isNotEmpty) {
            unawaited(_dispatch(files));
          }
        },
        onError: (Object _) {
          // Ошибки канала Share Intent не должны завершать приложение.
        },
      );
    } catch (_) {
      // Плагин недоступен (например, в тестовой среде).
    }
  }

  Future<void> _dispatch(List<SharedMediaFile> files) async {
    final payloads = <SharedPayload>[];
    for (final file in files) {
      switch (file.type) {
        case SharedMediaType.text:
          payloads.add(
            SharedPayload(
              kind: SharedPayloadKind.text,
              value: file.path,
              mimeType: file.mimeType,
            ),
          );
        case SharedMediaType.url:
          payloads.add(
            SharedPayload(
              kind: SharedPayloadKind.url,
              value: file.path,
              mimeType: file.mimeType,
            ),
          );
        case SharedMediaType.image:
          payloads.add(
            SharedPayload(
              kind: SharedPayloadKind.image,
              value: file.path,
              mimeType: file.mimeType,
            ),
          );
        case SharedMediaType.video:
          payloads.add(
            SharedPayload(
              kind: SharedPayloadKind.video,
              value: file.path,
              mimeType: file.mimeType,
            ),
          );
        case SharedMediaType.file:
          payloads.add(
            SharedPayload(
              kind: SharedPayloadKind.file,
              value: file.path,
              mimeType: file.mimeType,
            ),
          );
      }
    }
    if (payloads.isNotEmpty) {
      await onPayloads(payloads);
    }
  }

  Future<void> dispose() async {
    await _subscription?.cancel();
    _subscription = null;
    _started = false;
  }
}
