/// Управление сопряжённым устройством (v2.2.0): публичный статус устройства
/// (заряд батареи, зарядка, свободное место, платформа, версия) и команда
/// «Найти устройство» (громкий сигнал/вибрация) по E2EE-каналу с защитой от
/// злоупотреблений (cooldown и ограничение длительности).
library;

import 'dart:async';

import '../../core/database/app_database.dart';
import '../../core/updates/update_service.dart';
import '../../core/utils/device_conditions.dart';
import '../../core/utils/native_bridge.dart';
import '../../network/transport/protocol.dart';
import '../../network/transport/secure_connection.dart';

/// Поставщик активного защищённого соединения.
typedef DeviceConnectionProvider = Future<SecureConnection> Function();

/// Поставщик соединения с конкретным сопряжённым устройством по его deviceId.
typedef DevicePeerConnectionProvider = Future<SecureConnection?> Function(
  String peerId,
);

const Object _unset = Object();

int? _parseInt(dynamic raw) {
  if (raw is int) {
    return raw;
  }
  if (raw is num) {
    return raw.toInt();
  }
  if (raw is String) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    return int.tryParse(trimmed) ?? double.tryParse(trimmed)?.toInt();
  }
  return null;
}

bool? _parseBool(dynamic raw) {
  if (raw is bool) {
    return raw;
  }
  if (raw is num) {
    if (raw == 1) {
      return true;
    }
    if (raw == 0) {
      return false;
    }
    return null;
  }
  if (raw is String) {
    final value = raw.trim().toLowerCase();
    if (value == 'true' || value == '1' || value == 'yes') {
      return true;
    }
    if (value == 'false' || value == '0' || value == 'no') {
      return false;
    }
  }
  return null;
}

String _parseString(dynamic raw) {
  if (raw == null) {
    return '';
  }
  if (raw is String) {
    return raw.trim();
  }
  return '$raw'.trim();
}

/// Публичный (не секретный) статус устройства для обмена по E2EE-каналу.
class DeviceStatus {
  const DeviceStatus({
    required this.deviceName,
    required this.platform,
    required this.appVersion,
    this.batteryLevel,
    this.isCharging,
    this.freeStorageBytes,
    this.totalStorageBytes,
    required this.timestamp,
  });

  final String deviceName;
  final String platform;
  final String appVersion;

  /// Уровень заряда 0..100; `null` — неизвестно (например, ПК без батареи).
  final int? batteryLevel;

  /// Идёт ли зарядка; `null` — неизвестно.
  final bool? isCharging;

  /// Свободное место на диске в байтах; `null` — неизвестно.
  final int? freeStorageBytes;

  /// Общий объём накопителя в байтах (опционально); `null` — неизвестно.
  final int? totalStorageBytes;

  /// Момент сбора статуса (UTC).
  final DateTime timestamp;

  bool get hasBattery => batteryLevel != null;

  DeviceStatus copyWith({
    String? deviceName,
    String? platform,
    String? appVersion,
    Object? batteryLevel = _unset,
    Object? isCharging = _unset,
    Object? freeStorageBytes = _unset,
    Object? totalStorageBytes = _unset,
    DateTime? timestamp,
  }) {
    return DeviceStatus(
      deviceName: deviceName ?? this.deviceName,
      platform: platform ?? this.platform,
      appVersion: appVersion ?? this.appVersion,
      batteryLevel: identical(batteryLevel, _unset)
          ? this.batteryLevel
          : batteryLevel as int?,
      isCharging: identical(isCharging, _unset)
          ? this.isCharging
          : isCharging as bool?,
      freeStorageBytes: identical(freeStorageBytes, _unset)
          ? this.freeStorageBytes
          : freeStorageBytes as int?,
      totalStorageBytes: identical(totalStorageBytes, _unset)
          ? this.totalStorageBytes
          : totalStorageBytes as int?,
      timestamp: timestamp ?? this.timestamp,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'deviceName': deviceName,
    'platform': platform,
    'appVersion': appVersion,
    'batteryLevel': batteryLevel,
    'isCharging': isCharging,
    'freeStorageBytes': freeStorageBytes,
    'totalStorageBytes': totalStorageBytes,
    'timestamp': timestamp.toUtc().millisecondsSinceEpoch,
  };

  /// Устойчиво разбирает ответ другой стороны (num/строки, отсутствующие поля).
  factory DeviceStatus.fromJson(Map<String, dynamic> json) {
    final rawBattery = _parseInt(json['batteryLevel']);
    final rawFree = _parseInt(json['freeStorageBytes']);
    final rawTotal = _parseInt(json['totalStorageBytes']);
    final rawTimestamp = json['timestamp'];
    DateTime timestamp;
    if (rawTimestamp is num) {
      timestamp = DateTime.fromMillisecondsSinceEpoch(
        rawTimestamp.toInt(),
        isUtc: true,
      );
    } else if (rawTimestamp is String) {
      final trimmed = rawTimestamp.trim();
      final parsedMs = int.tryParse(trimmed);
      if (parsedMs != null) {
        timestamp = DateTime.fromMillisecondsSinceEpoch(parsedMs, isUtc: true);
      } else {
        timestamp =
            DateTime.tryParse(trimmed)?.toUtc() ?? DateTime.now().toUtc();
      }
    } else {
      timestamp = DateTime.now().toUtc();
    }
    return DeviceStatus(
      deviceName: _parseString(json['deviceName']),
      platform: _parseString(json['platform']),
      appVersion: _parseString(json['appVersion']),
      batteryLevel: rawBattery?.clamp(0, 100).toInt(),
      isCharging: _parseBool(json['isCharging']),
      freeStorageBytes: rawFree == null || rawFree < 0 ? null : rawFree,
      totalStorageBytes: rawTotal == null || rawTotal < 0 ? null : rawTotal,
      timestamp: timestamp,
    );
  }
}

/// Результат удалённой команды управления устройством.
class DeviceControlResult {
  const DeviceControlResult({required this.ok, this.error, this.data});

  factory DeviceControlResult.fromJson(Map<String, dynamic> json) {
    final ok = _parseBool(json['ok']) ?? false;
    final rawError = json['error'];
    final trimmedError = rawError == null ? '' : '$rawError'.trim();
    return DeviceControlResult(
      ok: ok,
      error: trimmedError.isEmpty ? null : trimmedError,
      data: json,
    );
  }

  final bool ok;
  final String? error;
  final Map<String, dynamic>? data;
}

/// Сервис статуса и управления сопряжённым устройством.
///
/// RPC-методы (регистрируются движком синхронизации на каждом E2EE-соединении):
///  * `device_status` — возвращает [DeviceStatus.toJson] текущего устройства;
///  * `device_find` — запускает/останавливает локальный сигнал «Найти устройство».
class DeviceControlService {
  DeviceControlService({
    required AppDatabase db,
    required String deviceName,
    required String localPlatform,
    String? appVersion,
    String? localAppVersion,
    PowerInfoProvider? power,
    DiskSpaceService? diskSpace,
    DateTime Function()? clock,
    Future<bool> Function()? ringCallback,
    Future<bool> Function()? stopRingCallback,
  }) : db = db,
       _deviceName = deviceName,
       _localPlatform = localPlatform,
       _appVersion =
           _nonEmpty(appVersion) ??
           _nonEmpty(localAppVersion) ??
           AppVersion.version,
       _power = power ?? BatteryPowerInfoProvider(),
       _diskSpace = diskSpace ?? DiskSpaceService(),
       _clock = clock ?? DateTime.now,
       _ringCallback = ringCallback,
       _stopRingCallback = stopRingCallback;

  /// Длительность сигнала по умолчанию, сек.
  static const int ringDefaultSeconds = 10;

  /// Минимальная длительность сигнала, сек.
  static const int ringMinSeconds = 3;

  /// Максимальная длительность сигнала, сек.
  static const int ringMaxSeconds = 30;

  /// Минимальный интервал между сигналами одному и тому же устройству.
  static const Duration ringCooldown = Duration(seconds: 15);

  /// Время жизни последнего успешно полученного удалённого статуса.
  static const Duration statusCacheTtl = Duration(seconds: 20);

  /// Имя RPC-метода получения статуса устройства.
  static const String rpcStatus = 'device_status';

  /// Имя RPC-метода команды «Найти устройство».
  static const String rpcFind = 'device_find';

  static const Duration _requestTimeout = Duration(seconds: 8);

  /// Контейнер БД (резервируется для проверок владения/настроек).
  final AppDatabase db;

  final String _deviceName;
  final String _localPlatform;
  final String _appVersion;
  final PowerInfoProvider _power;
  final DiskSpaceService _diskSpace;
  final DateTime Function() _clock;
  final Future<bool> Function()? _ringCallback;
  final Future<bool> Function()? _stopRingCallback;

  SecureConnection? _activeConnection;
  Future<SecureConnection> Function()? _connectionProvider;
  DevicePeerConnectionProvider? _peerConnectionProvider;
  final Map<String, DateTime> _lastRingAt = <String, DateTime>{};
  DeviceStatus? _lastRemoteStatus;
  DateTime? _lastRemoteStatusAt;
  bool _disposed = false;

  static String? _nonEmpty(String? value) {
    if (value == null) {
      return null;
    }
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  /// Имя этого устройства (передаётся в уведомлении/сообщении о сигнале).
  String get deviceName => _deviceName;

  /// Платформа этого устройства (`android`, `windows`, ...).
  String get localPlatform => _localPlatform;

  /// Имя RPC-метода получения статуса устройства.
  String get statusRpcMethod => rpcStatus;

  /// Имя RPC-метода команды «Найти устройство».
  String get findRpcMethod => rpcFind;

  /// Есть ли готовое защищённое соединение для удалённых команд.
  bool get hasConnection => _isUsable(_activeConnection);

  /// Последний успешный удалённый статус, если он ещё не устарел.
  DeviceStatus? get cachedRemoteStatus {
    final status = _lastRemoteStatus;
    final at = _lastRemoteStatusAt;
    if (status == null || at == null) {
      return null;
    }
    if (_clock().toUtc().difference(at).abs() > statusCacheTtl) {
      return null;
    }
    return status;
  }

  bool _isUsable(SecureConnection? connection) =>
      connection != null &&
      !connection.isClosed &&
      connection.isHandshakeComplete;

  /// Задаёт активное соединение (вызывается движком синхронизации).
  void setActiveConnection(SecureConnection? connection) {
    _activeConnection = connection;
  }

  /// Задаёт поставщик соединения (ленивое подключение к сопряжённому устройству).
  void attachConnectionProvider(Future<SecureConnection> Function() provider) {
    _connectionProvider = provider;
  }

  /// Задаёт поставщик соединения с конкретным устройством по deviceId.
  void attachPeerConnectionProvider(DevicePeerConnectionProvider provider) {
    _peerConnectionProvider = provider;
  }

  /// Освобождает соединение, кэш и останавливает локальный сигнал.
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _connectionProvider = null;
    _peerConnectionProvider = null;
    _activeConnection = null;
    _lastRemoteStatus = null;
    _lastRemoteStatusAt = null;
    _lastRingAt.clear();
    final stop = _stopRingCallback;
    if (stop != null) {
      unawaited(_runStopCallback(stop));
    } else {
      unawaited(NativeBridge.stopRing());
    }
  }

  Future<void> _runStopCallback(Future<bool> Function() callback) async {
    try {
      await callback();
    } catch (_) {
      // Останавливаем сигнал без исключений.
    }
  }

  /// Собирает публичный статус этого устройства. Ошибки провайдеров батареи и
  /// диска не роняют метод — соответствующее поле становится `null`.
  Future<DeviceStatus> localStatus() async {
    int? batteryLevel;
    try {
      final raw = await _power.batteryLevel();
      batteryLevel = raw < 0 ? 0 : (raw > 100 ? 100 : raw);
    } catch (_) {
      batteryLevel = null;
    }
    bool? isCharging;
    try {
      isCharging = await _power.isCharging();
    } catch (_) {
      isCharging = null;
    }
    int? freeStorageBytes;
    try {
      final free = await _diskSpace.freeBytes();
      freeStorageBytes = free == null || free < 0 ? null : free;
    } catch (_) {
      freeStorageBytes = null;
    }
    return DeviceStatus(
      deviceName: _deviceName,
      platform: _localPlatform,
      appVersion: _appVersion,
      batteryLevel: batteryLevel,
      isCharging: isCharging,
      freeStorageBytes: freeStorageBytes,
      timestamp: _clock().toUtc(),
    );
  }

  /// Обработчик входящего RPC `device_status`: отдаёт только публичный статус.
  Future<Map<String, dynamic>> handleStatusRequest(
    Map<String, dynamic> params,
  ) async {
    final status = await localStatus();
    return status.toJson();
  }

  /// Обработчик входящего RPC `device_find`.
  ///
  /// Защита от злоупотреблений: проверка идентификации удалённой стороны и
  /// cooldown на сигнал (`'ring'`) для каждого устройства отдельно.
  Future<Map<String, dynamic>> handleFindRequest(
    SecureConnection connection,
    Map<String, dynamic> params,
  ) async {
    final rawAction = params['action'];
    final action = rawAction == null || '$rawAction'.trim().isEmpty
        ? 'ring'
        : '$rawAction'.trim().toLowerCase();
    if (action != 'ring' && action != 'stop') {
      return <String, dynamic>{'ok': false, 'error': 'Неизвестное действие'};
    }
    final remoteId = (connection.remoteDeviceId ?? '').trim();
    if (remoteId.isEmpty) {
      return <String, dynamic>{
        'ok': false,
        'error': 'Устройство не идентифицировано',
      };
    }
    if (action == 'stop') {
      try {
        await _invokeStopRing();
      } catch (_) {
        // Остановка сигнала всегда считается успешной для удалённой стороны.
      }
      return <String, dynamic>{'ok': true};
    }

    final durationSeconds = _clampDuration(params['durationSeconds']);
    final now = _clock().toUtc();
    final last = _lastRingAt[remoteId];
    if (last != null) {
      final elapsed = now.difference(last);
      if (elapsed < ringCooldown) {
        final remainingMs =
            ringCooldown.inMilliseconds - elapsed.inMilliseconds;
        var retryAfterSeconds = (remainingMs / 1000).ceil();
        if (retryAfterSeconds < 1) {
          retryAfterSeconds = 1;
        }
        if (retryAfterSeconds > ringCooldown.inSeconds) {
          retryAfterSeconds = ringCooldown.inSeconds;
        }
        return <String, dynamic>{
          'ok': false,
          'error': 'Слишком часто — повторите позже',
          'retryAfterSeconds': retryAfterSeconds,
        };
      }
    }

    // Резервируем слот до await, чтобы параллельные запросы не запустили
    // повторный сигнал в обход cooldown.
    _lastRingAt[remoteId] = now;
    var started = false;
    try {
      started = await _invokeRing(durationSeconds);
    } catch (_) {
      started = false;
    }
    if (!started) {
      if (last != null) {
        _lastRingAt[remoteId] = last;
      } else {
        _lastRingAt.remove(remoteId);
      }
      return <String, dynamic>{
        'ok': false,
        'error': 'Не удалось запустить сигнал на этом устройстве',
      };
    }
    return <String, dynamic>{
      'ok': true,
      'durationSeconds': durationSeconds,
      'startedAt': _clock().toUtc().millisecondsSinceEpoch,
    };
  }

  int _clampDuration(dynamic raw) {
    var value = ringDefaultSeconds;
    final parsed = _parseInt(raw);
    if (parsed != null) {
      value = parsed;
    }
    if (value < ringMinSeconds) {
      value = ringMinSeconds;
    }
    if (value > ringMaxSeconds) {
      value = ringMaxSeconds;
    }
    return value;
  }

  Future<bool> _invokeRing(int durationSeconds) async {
    final callback = _ringCallback;
    if (callback != null) {
      return await callback();
    }
    return NativeBridge.ringDevice(
      durationSeconds: durationSeconds,
      message: 'LAN Sync: $_deviceName ищет устройство',
    );
  }

  Future<bool> _invokeStopRing() async {
    final callback = _stopRingCallback;
    if (callback != null) {
      return await callback();
    }
    return NativeBridge.stopRing();
  }

  Future<SecureConnection?> _connectionFromProvider() async {
    final provider = _connectionProvider;
    if (provider == null) {
      return null;
    }
    try {
      final connection = await provider();
      if (!_isUsable(connection)) {
        return null;
      }
      _activeConnection = connection;
      return connection;
    } catch (_) {
      return null;
    }
  }

  Future<SecureConnection?> _connectionOrNull({String? peerId}) async {
    if (_disposed) {
      return null;
    }
    final target = (peerId ?? '').trim();
    if (target.isEmpty) {
      final active = _activeConnection;
      if (_isUsable(active)) {
        return active;
      }
      return _connectionFromProvider();
    }
    final active = _activeConnection;
    if (_isUsable(active) && active!.remoteDeviceId == target) {
      return active;
    }
    final peerProvider = _peerConnectionProvider;
    if (peerProvider != null) {
      try {
        final connection = await peerProvider(target);
        if (_isUsable(connection)) {
          _activeConnection = connection;
          return connection;
        }
      } catch (_) {
        // Нет соединения с указанным устройством.
      }
      return null;
    }
    final connection = await _connectionFromProvider();
    if (connection != null &&
        (connection.remoteDeviceId == null ||
            connection.remoteDeviceId == target)) {
      return connection;
    }
    return null;
  }

  /// Запрашивает статус удалённого устройства по E2EE-каналу.
  ///
  /// Возвращает `null`, если соединения нет, запрос не удался или ответ
  /// некорректен; никогда не бросает исключение.
  Future<DeviceStatus?> fetchRemoteStatus({
    Duration timeout = const Duration(seconds: 8),
    String? peerId,
  }) async {
    final connection = await _connectionOrNull(peerId: peerId);
    if (connection == null) {
      return null;
    }
    try {
      final response = await connection.request(
        rpcStatus,
        params: const <String, dynamic>{},
        timeout: timeout,
      );
      if (response.isEmpty) {
        return null;
      }
      final okRaw = response['ok'];
      if (okRaw == false || okRaw == 'false' || okRaw == 0 || okRaw == '0') {
        return null;
      }
      Map<String, dynamic> payload = response;
      final nestedStatus = response['status'];
      final nestedData = response['data'];
      if (nestedStatus is Map) {
        payload = Map<String, dynamic>.from(nestedStatus);
      } else if (nestedData is Map) {
        payload = Map<String, dynamic>.from(nestedData);
      }
      final status = DeviceStatus.fromJson(payload);
      if (status.deviceName.isEmpty &&
          status.platform.isEmpty &&
          status.appVersion.isEmpty &&
          status.batteryLevel == null &&
          status.isCharging == null &&
          status.freeStorageBytes == null &&
          status.totalStorageBytes == null) {
        return null;
      }
      _lastRemoteStatus = status;
      _lastRemoteStatusAt = _clock().toUtc();
      return status;
    } catch (_) {
      return null;
    }
  }

  /// Отправляет удалённому устройству команду «Найти устройство» (`stop: false`)
  /// или остановки сигнала (`stop: true`). Никогда не бросает исключение.
  Future<DeviceControlResult> ringRemote({
    String? peerId,
    int durationSeconds = ringDefaultSeconds,
    bool stop = false,
  }) async {
    final connection = await _connectionOrNull(peerId: peerId);
    if (connection == null) {
      return const DeviceControlResult(
        ok: false,
        error: 'Нет соединения с устройством',
      );
    }
    final clamped = _clampDuration(durationSeconds);
    try {
      final response = await connection.request(
        rpcFind,
        params: <String, dynamic>{
          'action': stop ? 'stop' : 'ring',
          'durationSeconds': clamped,
        },
        timeout: _requestTimeout,
      );
      final result = DeviceControlResult.fromJson(response);
      if (!result.ok) {
        return DeviceControlResult(
          ok: false,
          error: result.error ?? 'Устройство не ответило на запрос',
          data: response,
        );
      }
      return result;
    } on RemoteCallException catch (error) {
      return DeviceControlResult(ok: false, error: error.message);
    } on TimeoutException {
      return const DeviceControlResult(
        ok: false,
        error: 'Устройство не отвечает',
      );
    } catch (_) {
      return const DeviceControlResult(
        ok: false,
        error: 'Нет соединения с устройством',
      );
    }
  }
}
