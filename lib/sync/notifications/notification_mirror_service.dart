/// Зеркалирование уведомлений Android на сопряжённый ПК (E2EE) и показ входящих
/// уведомлений в системном центре Windows/Android.
library;

import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/services.dart';

import '../../core/database/app_database.dart';
import '../../core/models/enums.dart';
import '../../core/utils/native_bridge.dart';
import '../../network/transport/secure_connection.dart';

/// Входящее уведомление, полученное от Android-службы NotificationListenerService.
class MirroredNotification {
  const MirroredNotification({
    required this.packageName,
    required this.appName,
    required this.title,
    required this.body,
    required this.postedAt,
  });

  final String packageName;
  final String appName;
  final String title;
  final String body;
  final DateTime postedAt;

  String get displayTitle {
    final app = appName.isNotEmpty ? appName : packageName;
    if (title.isEmpty) {
      return app;
    }
    return app.isEmpty ? title : '$app: $title';
  }
}

/// Сервис зеркалирования уведомлений:
///  * Android: слушает `EventChannel('lan_sync/notifications')` от
///    NotificationListenerService и отправляет события партнёру;
///  * все платформы: принимает `notification_push` и показывает системное
///    уведомление (Windows toast / Android NotificationManager).
class NotificationMirrorService {
  NotificationMirrorService({
    required AppDatabase db,
    DateTime Function()? clock,
  }) : _db = db,
       _clock = clock ?? DateTime.now;

  static const EventChannel _eventChannel = EventChannel(
    'lan_sync/notifications',
  );

  final AppDatabase _db;
  final DateTime Function() _clock;

  StreamSubscription<dynamic>? _subscription;
  SecureConnection? _activeConnection;
  Future<SecureConnection> Function()? _connectionProvider;
  bool _initialized = false;
  bool _disposed = false;
  final StreamController<MirroredNotification> _incomingController =
      StreamController<MirroredNotification>.broadcast();

  /// Поток входящих уведомлений (для UI/журнала).
  Stream<MirroredNotification> get incoming => _incomingController.stream;

  /// Задаёт активное соединение (вызывается движком синхронизации).
  void setActiveConnection(SecureConnection? connection) {
    _activeConnection = connection;
  }

  /// Задаёт поставщик соединения для фоновой отправки уведомлений.
  void attachConnectionProvider(Future<SecureConnection> Function() provider) {
    _connectionProvider = provider;
  }

  bool get isSupportedSource => NativeBridge.isAndroid;

  /// Включено ли зеркалирование исходящих уведомлений Android → ПК.
  Future<bool> isMirroringEnabled() async {
    final value = await _db.getKv(
      KvKeys.notificationMirroring,
      defaultValue: 'true',
    );
    return value != 'false';
  }

  /// Включает/выключает зеркалирование исходящих уведомлений.
  Future<void> setMirroringEnabled(bool enabled) async {
    await _db.setKv(KvKeys.notificationMirroring, enabled ? 'true' : 'false');
  }

  /// Зеркалировать только важные уведомления (высокий приоритет, звонки,
  /// сообщения, будильники, напоминания).
  Future<bool> isImportantOnlyEnabled() async =>
      (await _db.getKv(
        KvKeys.notificationImportantOnly,
        defaultValue: 'false',
      )) ==
      'true';

  /// Включает/выключает фильтр «только важные» и синхронизирует его с Android.
  Future<void> setImportantOnlyEnabled(bool enabled) async {
    await _db.setKv(
      KvKeys.notificationImportantOnly,
      enabled ? 'true' : 'false',
    );
    await NativeBridge.setNotificationImportantOnly(enabled);
  }

  /// Подписывается на события нативных уведомлений (только Android).
  Future<void> initialize() async {
    if (_initialized || !NativeBridge.isAndroid) {
      return;
    }
    _initialized = true;
    try {
      await NativeBridge.setNotificationImportantOnly(
        await isImportantOnlyEnabled(),
      );
      _subscription = _eventChannel.receiveBroadcastStream().listen(
        (event) {
          if (event is Map) {
            unawaited(_onNativeNotification(event));
          }
        },
        onError: (Object _) {
          // Служба слушателя уведомлений недоступна (нет разрешения).
        },
      );
    } catch (_) {
      _subscription = null;
    }
  }

  Future<void> _onNativeNotification(Map<dynamic, dynamic> raw) async {
    if (_disposed) {
      return;
    }
    if (!await isMirroringEnabled()) {
      return;
    }
    final packageName = '${raw['packageName'] ?? ''}';
    if (packageName == 'com.lansync.lan_sync') {
      return;
    }
    final title = '${raw['title'] ?? ''}'.trim();
    final body = '${raw['body'] ?? ''}'.trim();
    if (title.isEmpty && body.isEmpty) {
      return;
    }
    final appName = '${raw['appName'] ?? ''}'.trim();
    final ignored = await ignoredPatterns();
    if (ignored.any(
      (pattern) => _matchesIgnore(pattern, packageName, appName),
    )) {
      return;
    }
    final postedRaw = raw['postedAt'];
    final postedAt = postedRaw is num
        ? DateTime.fromMillisecondsSinceEpoch(postedRaw.toInt(), isUtc: true)
        : _clock().toUtc();
    final connection = _activeConnection;
    final valid =
        connection != null &&
        !connection.isClosed &&
        connection.isHandshakeComplete;
    final target = valid ? connection : await _tryProvider();
    if (target == null) {
      return;
    }
    final replyKey = '${raw['replyKey'] ?? raw['key'] ?? ''}'.trim();
    final canReply = raw['canReply'] == true && replyKey.isNotEmpty;
    try {
      await target.request(
        'notification_push',
        params: <String, dynamic>{
          'packageName': packageName,
          'appName': appName,
          'title': title,
          'body': body,
          'postedAt': postedAt.millisecondsSinceEpoch,
          if (canReply) 'canReply': true,
          if (canReply) 'replyKey': replyKey,
        },
        timeout: const Duration(seconds: 8),
      );
    } catch (_) {
      // Нет соединения или партнёр недоступен — уведомление просто не зеркалируется.
    }
  }

  /// Список шаблонов игнорирования (пакет или название приложения, через запятую).
  Future<List<String>> ignoredPatterns() async {
    final raw =
        await _db.getKv(KvKeys.notificationIgnores, defaultValue: '') ?? '';
    return raw
        .split(RegExp(r'[,\n;]'))
        .map((item) => item.trim().toLowerCase())
        .where((item) => item.isNotEmpty)
        .toList(growable: false);
  }

  /// Сохраняет список игнорируемых приложений.
  Future<void> setIgnoredPatterns(String raw) async {
    final normalized = raw
        .split(RegExp(r'[,\n;]'))
        .map((item) => item.trim())
        .where((item) => item.isNotEmpty)
        .join(', ');
    await _db.setKv(KvKeys.notificationIgnores, normalized);
  }

  bool _matchesIgnore(String pattern, String packageName, String appName) {
    final pkg = packageName.toLowerCase();
    final app = appName.toLowerCase();
    if (pattern.endsWith('*')) {
      final prefix = pattern.substring(0, pattern.length - 1);
      return pkg.startsWith(prefix) || app.startsWith(prefix);
    }
    return pkg == pattern ||
        app == pattern ||
        pkg.contains(pattern) ||
        app.contains(pattern);
  }

  Future<SecureConnection?> _tryProvider() async {
    final provider = _connectionProvider;
    if (provider == null) {
      return null;
    }
    try {
      return await provider();
    } catch (_) {
      return null;
    }
  }

  /// RPC-обработчик входящего `notification_push`: показывает системное уведомление.
  Future<void> handleIncomingPush(
    SecureConnection connection,
    Map<String, dynamic> params,
  ) async {
    final packageName = '${params['packageName'] ?? ''}'.trim();
    final appName = '${params['appName'] ?? ''}'.trim();
    final title = '${params['title'] ?? ''}'.trim();
    final body = '${params['body'] ?? ''}'.trim();
    if (title.isEmpty && body.isEmpty) {
      return;
    }
    final postedRaw = params['postedAt'];
    final postedAt = postedRaw is num
        ? DateTime.fromMillisecondsSinceEpoch(postedRaw.toInt(), isUtc: true)
        : _clock().toUtc();
    final notification = MirroredNotification(
      packageName: packageName,
      appName: appName,
      title: title,
      body: body,
      postedAt: postedAt,
    );
    if (!_incomingController.isClosed) {
      _incomingController.add(notification);
    }
    final sender = connection.peer?.name ?? 'Android';
    final replyKey = '${params['replyKey'] ?? ''}'.trim();
    final canReply = params['canReply'] == true && replyKey.isNotEmpty;
    try {
      await _db.upsertNotificationEntry(
        NotificationEntriesCompanion.insert(
          id: '${connection.remoteDeviceId ?? 'peer'}-${postedAt.millisecondsSinceEpoch}-${notification.displayTitle.hashCode}',
          deviceName: Value(sender),
          packageName: Value(packageName),
          appName: Value(appName),
          title: Value(title),
          body: Value(body),
          postedAt: postedAt,
          canReply: Value(canReply),
          replyKey: Value(canReply ? replyKey : ''),
        ),
      );
      await _db.pruneNotificationEntries(keep: 300);
    } catch (_) {
      // История уведомлений не критична.
    }
    await NativeBridge.showSystemNotification(
      title: notification.displayTitle,
      body: body.isEmpty ? 'Уведомление с устройства $sender' : body,
      id: 48800 + notification.displayTitle.hashCode.abs() % 1000,
    );
    try {
      await _db.addLog(
        category: FileCategory.custom.name,
        fileName: notification.displayTitle,
        direction: 'notification',
        status: SyncLogStatus.success.name,
        message:
            'Уведомление от ${appName.isNotEmpty ? appName : packageName}: '
            '${title.isEmpty ? 'без заголовка' : title} (устройство: $sender). '
            'Текст уведомления не сохраняется в журнале.',
      );
    } catch (_) {
      // Журнал не критичен.
    }
  }

  /// Отправляет ответ на зеркалированное уведомление (текст уходит на телефон,
  /// где NotificationListenerService применяет RemoteInput к оригинальному
  /// уведомлению приложения).
  Future<bool> replyToNotification(NotificationEntry entry, String text) async {
    final replyKey = entry.replyKey.trim();
    final body = text.trim();
    if (replyKey.isEmpty || body.isEmpty) {
      return false;
    }
    final current = _activeConnection;
    final target =
        (current != null && !current.isClosed && current.isHandshakeComplete)
        ? current
        : await _tryProvider();
    if (target == null) {
      return false;
    }
    try {
      final result = await target.request(
        'notification_reply',
        params: <String, dynamic>{'replyKey': replyKey, 'text': body},
        timeout: const Duration(seconds: 10),
      );
      return result['ok'] == true;
    } catch (_) {
      return false;
    }
  }

  /// Проверяет, выдан ли доступ к уведомлениям (Android).
  Future<bool> isListenerPermissionGranted() {
    return NativeBridge.isNotificationListenerEnabled();
  }

  /// Открывает системные настройки доступа к уведомлениям (Android).
  Future<void> openListenerSettings() {
    return NativeBridge.openNotificationListenerSettings();
  }

  /// Освобождает подписку.
  Future<void> dispose() async {
    _disposed = true;
    await _subscription?.cancel();
    _subscription = null;
    if (!_incomingController.isClosed) {
      await _incomingController.close();
    }
  }
}
