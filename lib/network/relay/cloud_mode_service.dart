/// Облачный режим LAN Sync «в одно нажатие».
///
/// Управляет тумблером «Облако»: явное согласие на мобильные данные,
/// kill switch, месячный лимит трафика и квитанции, выбор сети (Wi-Fi /
/// мобильная / роуминг / офлайн), пауза при экономии заряда, авто-подключение
/// сопряжённых устройств через [CloudTunnel] (обычно [RelayTunnelService]) с
/// короткоживущими токенами [CloudAccessToken] и исключением отозванных пиров,
/// переключение LAN↔облако, keepalive и переподключение с backoff.
library;

import 'dart:async';
import 'dart:convert';

import 'package:network_info_plus/network_info_plus.dart' as nip;

import '../../core/crypto/crypto_service.dart';
import '../../core/database/app_database.dart';
import '../../core/utils/device_conditions.dart' as conditions;
import '../../sync/device/device_registry_service.dart';
import 'cloud_access_token.dart';
import 'relay_tunnel_service.dart';

/// Тип сети для политики облачного режима.
enum CloudNetworkType { wifi, mobile, roaming, offline, unknown }

/// Информация о текущей сети.
class CloudNetworkInfo {
  const CloudNetworkInfo(this.type);

  const CloudNetworkInfo.wifi() : type = CloudNetworkType.wifi;
  const CloudNetworkInfo.mobile() : type = CloudNetworkType.mobile;
  const CloudNetworkInfo.roaming() : type = CloudNetworkType.roaming;
  const CloudNetworkInfo.offline() : type = CloudNetworkType.offline;
  const CloudNetworkInfo.unknown() : type = CloudNetworkType.unknown;

  final CloudNetworkType type;

  bool get isOnline => type != CloudNetworkType.offline;
  bool get isWifi => type == CloudNetworkType.wifi;
  bool get isRoaming => type == CloudNetworkType.roaming;
  bool get isMobileLike =>
      type == CloudNetworkType.mobile || type == CloudNetworkType.roaming;
}

/// Провайдер текущей сети (инъектируется в тестах).
typedef CloudNetworkInfoProvider = Future<CloudNetworkInfo> Function();

/// Информация о питании/заряде для паузы фоновых передач.
class CloudPowerInfo {
  const CloudPowerInfo({
    required this.isCharging,
    this.batteryLevel,
    this.powerSaveMode = false,
  });

  final bool isCharging;
  final int? batteryLevel;
  final bool powerSaveMode;

  /// Экономия заряда: явный режим энергосбережения или разряженный телефон
  /// без зарядки.
  bool get isPowerSaving =>
      powerSaveMode || (!isCharging && (batteryLevel ?? 100) <= 20);
}

/// Провайдер питания (инъектируется в тестах).
typedef CloudPowerInfoProvider = Future<CloudPowerInfo> Function();

/// Состояние облачного режима.
enum CloudModeState {
  disabled,
  needsConsent,
  killSwitch,
  blocked,
  limitReached,
  paused,
  active,
  error,
}

/// Активный маршрут: LAN предпочтительнее облака.
enum CloudRoute { none, lan, cloud }

/// Настройки облачного режима из KV.
class CloudModeSettings {
  const CloudModeSettings({
    required this.enabled,
    required this.consentAccepted,
    required this.mobileDataAllowed,
    required this.roamingAllowed,
    required this.wifiOnly,
    required this.monthlyLimitMb,
    required this.killSwitch,
  });

  final bool enabled;
  final bool consentAccepted;
  final bool mobileDataAllowed;
  final bool roamingAllowed;
  final bool wifiOnly;
  final int monthlyLimitMb;
  final bool killSwitch;

  CloudModeSettings copyWith({
    bool? enabled,
    bool? consentAccepted,
    bool? mobileDataAllowed,
    bool? roamingAllowed,
    bool? wifiOnly,
    int? monthlyLimitMb,
    bool? killSwitch,
  }) {
    return CloudModeSettings(
      enabled: enabled ?? this.enabled,
      consentAccepted: consentAccepted ?? this.consentAccepted,
      mobileDataAllowed: mobileDataAllowed ?? this.mobileDataAllowed,
      roamingAllowed: roamingAllowed ?? this.roamingAllowed,
      wifiOnly: wifiOnly ?? this.wifiOnly,
      monthlyLimitMb: monthlyLimitMb ?? this.monthlyLimitMb,
      killSwitch: killSwitch ?? this.killSwitch,
    );
  }
}

/// Учёт трафика за месяц.
class CloudUsage {
  const CloudUsage({
    required this.period,
    required this.bytes,
    required this.updatedAt,
  });

  final String period;
  final int bytes;
  final DateTime updatedAt;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'period': period,
    'bytes': bytes,
    'updatedAt': updatedAt.toUtc().millisecondsSinceEpoch,
  };

  static CloudUsage? fromJson(dynamic raw) {
    if (raw is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(raw);
    final period = '${map['period'] ?? ''}'.trim();
    final bytes = (map['bytes'] as num?)?.toInt() ?? 0;
    final updatedMs = (map['updatedAt'] as num?)?.toInt();
    if (period.isEmpty) {
      return null;
    }
    return CloudUsage(
      period: period,
      bytes: bytes < 0 ? 0 : bytes,
      updatedAt: updatedMs == null
          ? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true)
          : DateTime.fromMillisecondsSinceEpoch(updatedMs, isUtc: true),
    );
  }
}

/// Квитанция об израсходованном трафике.
class CloudReceipt {
  const CloudReceipt({
    required this.id,
    required this.at,
    required this.peerId,
    required this.bytes,
    required this.route,
    required this.period,
  });

  final String id;
  final DateTime at;
  final String peerId;
  final int bytes;
  final String route;
  final String period;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'at': at.toUtc().millisecondsSinceEpoch,
    'peerId': peerId,
    'bytes': bytes,
    'route': route,
    'period': period,
  };

  static CloudReceipt? fromJson(dynamic raw) {
    if (raw is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(raw);
    final id = '${map['id'] ?? ''}'.trim();
    final atMs = (map['at'] as num?)?.toInt();
    final peerId = '${map['peerId'] ?? ''}'.trim();
    final bytes = (map['bytes'] as num?)?.toInt() ?? 0;
    final route = '${map['route'] ?? 'cloud'}'.trim();
    final period = '${map['period'] ?? ''}'.trim();
    if (id.isEmpty || atMs == null || period.isEmpty) {
      return null;
    }
    return CloudReceipt(
      id: id,
      at: DateTime.fromMillisecondsSinceEpoch(atMs, isUtc: true),
      peerId: peerId,
      bytes: bytes < 0 ? 0 : bytes,
      route: route.isEmpty ? 'cloud' : route,
      period: period,
    );
  }
}

/// Снимок состояния облачного режима для UI/диагностики.
class CloudModeStatus {
  const CloudModeStatus({
    required this.enabled,
    required this.state,
    required this.settings,
    required this.usageBytes,
    required this.usagePeriod,
    required this.activeRoute,
    required this.tunnelRunning,
    required this.connectedPeerIds,
    required this.pausedForPowerSave,
    required this.networkType,
    this.reason,
    this.lastError,
    this.lastConnectedAt,
  });

  final bool enabled;
  final CloudModeState state;
  final CloudModeSettings settings;
  final int usageBytes;
  final String usagePeriod;
  final CloudRoute activeRoute;
  final bool tunnelRunning;
  final Set<String> connectedPeerIds;
  final bool pausedForPowerSave;
  final CloudNetworkType networkType;
  final String? reason;
  final String? lastError;
  final DateTime? lastConnectedAt;

  int get monthlyLimitMb => settings.monthlyLimitMb;
  int get usageMb => usageBytes ~/ (1024 * 1024);
  int? get remainingBytes {
    final limit = settings.monthlyLimitMb;
    if (limit <= 0) {
      return null;
    }
    final limitBytes = limit * 1024 * 1024;
    final left = limitBytes - usageBytes;
    return left < 0 ? 0 : left;
  }

  bool get needsConsent => state == CloudModeState.needsConsent;
  bool get isActive => state == CloudModeState.active;

  @override
  String toString() =>
      'CloudModeStatus(state: ${state.name}, enabled: $enabled, '
      'route: ${activeRoute.name}, tunnel: $tunnelRunning, '
      'peers: ${connectedPeerIds.length}, usage: $usageBytes'
      '${reason != null ? ', reason: $reason' : ''})';
}

/// Сервис облачного режима (одно нажатие, согласие, лимиты, LAN↔cloud).
class CloudModeService {
  CloudModeService({
    required AppDatabase db,
    required CryptoService crypto,
    required CloudTunnel tunnel,
    DeviceRegistryService? registry,
    String? localDeviceId,
    String? relayUrlOverride,
    CloudNetworkInfoProvider? networkInfoProvider,
    CloudPowerInfoProvider? powerInfoProvider,
    Future<bool> Function()? lanAvailableProvider,
    Future<void> Function()? onKillSwitch,
    this.tokenTtl = CloudAccessToken.defaultTtl,
    this.monitorInterval = const Duration(seconds: 30),
    this.maxReceipts = 500,
    this.lowBatteryThreshold = 20,
    this.keepCloudWhenLanAvailable = false,
    DateTime Function()? clock,
    this.onLog,
  }) : _db = db,
       _crypto = crypto,
       _tunnel = tunnel,
       _registry = registry ?? DeviceRegistryService(db: db, clock: clock),
       _ownsRegistry = registry == null,
       _localDeviceIdOverride = localDeviceId,
       _relayUrlOverride = relayUrlOverride,
       _networkInfoProvider = networkInfoProvider,
       _powerInfoProvider = powerInfoProvider,
       _lanAvailableProvider = lanAvailableProvider,
       _onKillSwitch = onKillSwitch,
       _clock = clock ?? DateTime.now;

  final AppDatabase _db;
  final CryptoService _crypto;
  final CloudTunnel _tunnel;
  final DeviceRegistryService _registry;
  final bool _ownsRegistry;
  final String? _localDeviceIdOverride;
  final String? _relayUrlOverride;
  final CloudNetworkInfoProvider? _networkInfoProvider;
  final CloudPowerInfoProvider? _powerInfoProvider;
  final Future<bool> Function()? _lanAvailableProvider;
  final Future<void> Function()? _onKillSwitch;
  final DateTime Function() _clock;

  /// Время жизни выдаваемых облачных токенов.
  final Duration tokenTtl;

  /// Интервал фонового keepalive/переоценки; Duration.zero отключает таймер.
  final Duration monitorInterval;

  /// Максимум хранимых квитанций.
  final int maxReceipts;

  /// Порог низкого заряда для паузы фоновых передач.
  final int lowBatteryThreshold;

  /// Оставлять облачный туннель при возврате LAN (по умолчанию переключаем
  /// на LAN для экономии мобильного трафика).
  final bool keepCloudWhenLanAvailable;

  /// Обезличенный журнал подключений (без токенов и ключей).
  final void Function(String message)? onLog;

  final StreamController<CloudModeStatus> _statusController =
      StreamController<CloudModeStatus>.broadcast();
  final List<String> _connectionLog = <String>[];
  final Set<String> _revokedIds = <String>{};
  final Map<String, int> _pendingTraffic = <String, int>{};

  CloudModeSettings _settings = const CloudModeSettings(
    enabled: false,
    consentAccepted: false,
    mobileDataAllowed: false,
    roamingAllowed: false,
    wifiOnly: false,
    monthlyLimitMb: 0,
    killSwitch: false,
  );
  CloudUsage _usage = CloudUsage(
    period: '',
    bytes: 0,
    updatedAt: DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
  );
  List<CloudReceipt> _receipts = <CloudReceipt>[];
  CloudModeState _state = CloudModeState.disabled;
  String? _reason;
  String? _lastError;
  CloudRoute _activeRoute = CloudRoute.none;
  bool _tunnelRunning = false;
  bool _tunnelStartedByUs = false;
  bool _pausedForPowerSave = false;
  CloudNetworkType _networkType = CloudNetworkType.unknown;
  DateTime? _lastConnectedAt;
  String? _localDeviceIdCache;
  Timer? _monitorTimer;
  Timer? _trafficFlushTimer;
  StreamSubscription<DeviceRegistryEvent>? _registrySub;
  StreamSubscription<RelayTunnelStatus>? _tunnelSub;
  Future<void> _opTail = Future<void>.value();
  bool _loaded = false;
  bool _disposed = false;
  int _receiptCounter = 0;

  late CloudModeStatus _status = CloudModeStatus(
    enabled: false,
    state: CloudModeState.disabled,
    settings: _settings,
    usageBytes: 0,
    usagePeriod: _currentPeriod(),
    activeRoute: CloudRoute.none,
    tunnelRunning: false,
    connectedPeerIds: const <String>{},
    pausedForPowerSave: false,
    networkType: _networkType,
  );

  /// Поток изменений состояния.
  Stream<CloudModeStatus> get statusStream => _statusController.stream;

  /// Последний снимок состояния.
  CloudModeStatus get status => _status;

  /// Журнал подключений без секретов (последние 200 записей).
  List<String> get connectionLog => List<String>.unmodifiable(_connectionLog);

  /// Сохранённые квитанции трафика.
  List<CloudReceipt> get cachedReceipts =>
      List<CloudReceipt>.unmodifiable(_receipts);

  /// Текущий учёт трафика.
  CloudUsage get cachedUsage => _usage;

  void _log(String message) {
    final entry = '${_clock().toUtc().toIso8601String()} $message';
    _connectionLog.add(entry);
    if (_connectionLog.length > 200) {
      _connectionLog.removeAt(0);
    }
    try {
      onLog?.call(entry);
    } catch (_) {
      // Журналирование не должно ломать облачный режим.
    }
  }

  Future<T> _serialize<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _opTail = _opTail.then((_) async {
      try {
        completer.complete(await action());
      } catch (error, stackTrace) {
        if (!completer.isCompleted) {
          completer.completeError(error, stackTrace);
        }
      }
    });
    return completer.future;
  }

  String _currentPeriod([DateTime? at]) {
    final now = (at ?? _clock()).toUtc();
    final year = now.year.toString().padLeft(4, '0');
    final month = now.month.toString().padLeft(2, '0');
    return '$year-$month';
  }

  Future<bool> _readBool(String key, {bool defaultValue = false}) async {
    try {
      final raw = await _db.getKv(key);
      if (raw == null) {
        return defaultValue;
      }
      final value = raw.trim().toLowerCase();
      return value == 'true' || value == '1' || value == 'yes';
    } catch (_) {
      return defaultValue;
    }
  }

  Future<int> _readInt(String key, {int defaultValue = 0}) async {
    try {
      final raw = await _db.getKv(key);
      if (raw == null) {
        return defaultValue;
      }
      final parsed = int.tryParse(raw.trim());
      if (parsed == null) {
        return defaultValue;
      }
      return parsed < 0 ? 0 : parsed;
    } catch (_) {
      return defaultValue;
    }
  }

  Future<String> _readString(String key) async {
    try {
      return (await _db.getKv(key))?.trim() ?? '';
    } catch (_) {
      return '';
    }
  }

  Future<void> _writeBool(String key, bool value) =>
      _db.setKv(key, value ? 'true' : 'false');

  Future<CloudModeSettings> _readSettings() async {
    return CloudModeSettings(
      enabled: await _readBool(KvKeys.cloudEnabled),
      consentAccepted: await _readBool(KvKeys.cloudConsentAccepted),
      mobileDataAllowed: await _readBool(KvKeys.cloudMobileDataAllowed),
      roamingAllowed: await _readBool(KvKeys.cloudRoamingAllowed),
      wifiOnly: await _readBool(KvKeys.cloudWifiOnly),
      monthlyLimitMb: await _readInt(KvKeys.cloudMonthlyLimitMb),
      killSwitch: await _readBool(KvKeys.cloudKillSwitch),
    );
  }

  Future<CloudNetworkInfo> _readNetwork() async {
    final provider = _networkInfoProvider;
    try {
      if (provider != null) {
        return await provider();
      }
      return await _defaultNetworkInfo();
    } catch (_) {
      return const CloudNetworkInfo.unknown();
    }
  }

  Future<CloudNetworkInfo> _defaultNetworkInfo() async {
    try {
      final ip = await nip.NetworkInfo().getWifiIP();
      if (ip != null && ip.isNotEmpty && ip != '0.0.0.0') {
        return const CloudNetworkInfo.wifi();
      }
    } catch (_) {
      // Плагин может быть недоступен (desktop/тесты) — сеть неизвестна.
    }
    return const CloudNetworkInfo.unknown();
  }

  Future<CloudPowerInfo> _readPower() async {
    final provider = _powerInfoProvider;
    try {
      if (provider != null) {
        final info = await provider();
        return CloudPowerInfo(
          isCharging: info.isCharging,
          batteryLevel: info.batteryLevel,
          powerSaveMode: info.powerSaveMode,
        );
      }
      final battery = conditions.BatteryPowerInfoProvider();
      final level = await battery.batteryLevel();
      final charging = await battery.isCharging();
      return CloudPowerInfo(isCharging: charging, batteryLevel: level);
    } catch (_) {
      return const CloudPowerInfo(isCharging: true, batteryLevel: 100);
    }
  }

  bool _isPowerSaving(CloudPowerInfo power) {
    if (power.powerSaveMode) {
      return true;
    }
    return !power.isCharging &&
        (power.batteryLevel ?? 100) <= lowBatteryThreshold;
  }

  Future<bool> _readLanAvailable() async {
    final provider = _lanAvailableProvider;
    if (provider == null) {
      return false;
    }
    try {
      return await provider();
    } catch (_) {
      return false;
    }
  }

  Future<String> _relayUrl() async {
    final override = _relayUrlOverride;
    if (override != null) {
      return override.trim();
    }
    return _readString(KvKeys.relayUrl);
  }

  Future<String> _localDeviceId() async {
    final cached = _localDeviceIdCache;
    if (cached != null) {
      return cached;
    }
    final override = _localDeviceIdOverride;
    final id = override != null && override.trim().isNotEmpty
        ? override.trim()
        : (await _crypto.loadOrCreateIdentity()).deviceId;
    _localDeviceIdCache = id;
    return id;
  }

  Future<void> _ensureLoaded() async {
    if (_loaded) {
      return;
    }
    _loaded = true;
    _attachTunnel();
    await _loadRevokedIds();
    _registrySub = _registry.events.listen((event) {
      final entry = event.entry;
      if (event.type == DeviceRegistryEventType.revoked) {
        _revokedIds.add(event.deviceId);
        unawaited(_onPeerRevoked(event.deviceId));
      } else if (entry != null) {
        if (entry.revoked) {
          _revokedIds.add(event.deviceId);
        } else {
          _revokedIds.remove(event.deviceId);
          if (event.type == DeviceRegistryEventType.restored ||
              event.type == DeviceRegistryEventType.added) {
            unawaited(_onPeerRestored(event.deviceId));
          }
        }
      }
    });
    _settings = await _readSettings();
    _networkType = (await _readNetwork()).type;
    await _loadUsage();
    await _loadReceipts();
    final lastConnected = await _readString(KvKeys.cloudLastConnectedAt);
    final ms = int.tryParse(lastConnected);
    if (ms != null && ms > 0) {
      _lastConnectedAt = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
    }
    final lastError = await _readString(KvKeys.cloudLastError);
    if (lastError.isNotEmpty) {
      _lastError = lastError;
    }
    _tunnelRunning = _tunnel.isRunning;
  }

  void _attachTunnel() {
    _tunnel.tokenProvider = (peerId) async {
      final id = await _localDeviceId();
      final token = await CloudAccessToken.issue(
        crypto: _crypto,
        selfDeviceId: id,
        peerDeviceId: peerId,
        ttl: tokenTtl,
        clock: _clock,
      );
      return token.token;
    };
    _tunnel.allowedPeerFilter = (peerId) => !_revokedIds.contains(peerId);
    _tunnel.onTraffic = (peerId, bytes) {
      if (bytes <= 0 || _disposed) {
        return;
      }
      _pendingTraffic[peerId] = (_pendingTraffic[peerId] ?? 0) + bytes;
      _trafficFlushTimer ??= Timer(const Duration(milliseconds: 300), () {
        _trafficFlushTimer = null;
        unawaited(flushTraffic().then((_) {}, onError: (_) {}));
      });
    };
    _tunnelSub = _tunnel.statusStream.listen((_) {
      unawaited(_onTunnelStatusChanged());
    });
  }

  Future<void> _loadRevokedIds() async {
    try {
      final devices = await _registry.listDevices(includeRevoked: true);
      _revokedIds
        ..clear()
        ..addAll(
          devices
              .where((device) => device.revoked)
              .map((device) => device.deviceId),
        );
    } catch (_) {
      // При ошибке БД список отзыва остаётся прежним.
    }
  }

  Future<void> _loadUsage() async {
    final period = _currentPeriod();
    CloudUsage? parsed;
    try {
      final raw = await _db.getKv(KvKeys.cloudUsage);
      if (raw != null && raw.trim().isNotEmpty) {
        parsed = CloudUsage.fromJson(jsonDecode(raw));
      }
    } catch (_) {
      parsed = null;
    }
    if (parsed == null || parsed.period != period) {
      _usage = CloudUsage(
        period: period,
        bytes: 0,
        updatedAt: _clock().toUtc(),
      );
    } else {
      _usage = parsed;
    }
  }

  Future<void> _ensureUsagePeriod() async {
    final period = _currentPeriod();
    if (_usage.period != period) {
      _usage = CloudUsage(
        period: period,
        bytes: 0,
        updatedAt: _clock().toUtc(),
      );
      try {
        await _db.setKv(KvKeys.cloudUsage, jsonEncode(_usage.toJson()));
      } catch (_) {
        // Ошибка записи не должна ломать учёт в памяти.
      }
    }
  }

  Future<void> _loadReceipts() async {
    try {
      final raw = await _db.getKv(KvKeys.cloudReceipts);
      if (raw == null || raw.trim().isEmpty) {
        _receipts = <CloudReceipt>[];
        return;
      }
      final decoded = jsonDecode(raw);
      final list = decoded is Map ? decoded['receipts'] : decoded;
      if (list is! List) {
        _receipts = <CloudReceipt>[];
        return;
      }
      final result = <CloudReceipt>[];
      for (final item in list) {
        final receipt = CloudReceipt.fromJson(item);
        if (receipt != null) {
          result.add(receipt);
        }
      }
      if (result.length > maxReceipts) {
        result.removeRange(0, result.length - maxReceipts);
      }
      _receipts = result;
    } catch (_) {
      _receipts = <CloudReceipt>[];
    }
  }

  Future<void> _saveUsageAndReceipts() async {
    try {
      await _db.setKv(KvKeys.cloudUsage, jsonEncode(_usage.toJson()));
      await _db.setKv(
        KvKeys.cloudReceipts,
        jsonEncode(<String, dynamic>{
          'version': 1,
          'receipts': _receipts.map((r) => r.toJson()).toList(),
        }),
      );
    } catch (_) {
      // Ошибка сохранения телеметрии не должна ронять передачу.
    }
  }

  Future<void> _setLastError(String? error) async {
    final normalized = error?.trim();
    final value = normalized == null || normalized.isEmpty ? null : normalized;
    if (_lastError == value) {
      return;
    }
    _lastError = value;
    try {
      if (value == null) {
        await _db.removeKv(KvKeys.cloudLastError);
      } else {
        await _db.setKv(KvKeys.cloudLastError, value);
      }
    } catch (_) {
      // Некритично.
    }
  }

  Future<void> _setLastConnectedAt(DateTime at) async {
    final utc = at.toUtc();
    _lastConnectedAt = utc;
    try {
      await _db.setKv(
        KvKeys.cloudLastConnectedAt,
        utc.millisecondsSinceEpoch.toString(),
      );
    } catch (_) {
      // Некритично.
    }
  }

  Set<String> _connectedPeers() {
    final peers = _tunnel.status.connectedPeerIds
        .where((peerId) => !_revokedIds.contains(peerId))
        .toSet();
    return peers;
  }

  Future<void> _publish({
    required CloudModeState state,
    String? reason,
    bool? tunnelRunning,
    CloudRoute? activeRoute,
    bool? pausedForPowerSave,
  }) async {
    _state = state;
    _reason = reason;
    if (tunnelRunning != null) {
      _tunnelRunning = tunnelRunning;
    }
    if (activeRoute != null) {
      _activeRoute = activeRoute;
    }
    if (pausedForPowerSave != null) {
      _pausedForPowerSave = pausedForPowerSave;
    }
    if (_disposed) {
      return;
    }
    final connected =
        state == CloudModeState.active && _activeRoute == CloudRoute.cloud
        ? _connectedPeers()
        : const <String>{};
    _status = CloudModeStatus(
      enabled: _settings.enabled,
      state: _state,
      settings: _settings,
      usageBytes: _usage.bytes,
      usagePeriod: _usage.period,
      activeRoute: _activeRoute,
      tunnelRunning: _tunnelRunning,
      connectedPeerIds: connected,
      pausedForPowerSave: _pausedForPowerSave,
      networkType: _networkType,
      reason: _reason,
      lastError: _lastError,
      lastConnectedAt: _lastConnectedAt,
    );
    if (!_statusController.isClosed) {
      _statusController.add(_status);
    }
  }

  void _ensureMonitorTimer() {
    if (_disposed || monitorInterval <= Duration.zero) {
      return;
    }
    if (_monitorTimer != null) {
      return;
    }
    _monitorTimer = Timer.periodic(monitorInterval, (_) {
      unawaited(keepAlive().then((_) {}, onError: (_) {}));
    });
  }

  void _cancelMonitorTimer() {
    _monitorTimer?.cancel();
    _monitorTimer = null;
  }

  Future<void> _stopTunnel(String reason) async {
    _cancelMonitorTimer();
    if (_tunnel.isRunning) {
      try {
        await _tunnel.stop();
      } catch (_) {
        // Ошибка остановки не должна блокировать смену состояния.
      }
    }
    _tunnelRunning = false;
    _tunnelStartedByUs = false;
    _log('облако: туннель остановлен ($reason)');
  }

  Future<CloudModeStatus> _reconcile() async {
    _settings = await _readSettings();
    _networkType = (await _readNetwork()).type;
    await _ensureUsagePeriod();
    final networkInfo = CloudNetworkInfo(_networkType);
    final power = await _readPower();
    final lanAvailable = await _readLanAvailable();
    final powerSaving = _isPowerSaving(power);

    if (_settings.killSwitch) {
      await _stopTunnel('kill switch');
      await _setLastError('Kill switch активен — требуется явный сброс');
      await _publish(
        state: CloudModeState.killSwitch,
        reason: 'Kill switch активен — требуется явный сброс',
        tunnelRunning: false,
        activeRoute: CloudRoute.none,
        pausedForPowerSave: false,
      );
      return _status;
    }
    if (!_settings.enabled) {
      if (_tunnelStartedByUs) {
        await _stopTunnel('облако выключено');
      }
      await _publish(
        state: CloudModeState.disabled,
        reason: null,
        tunnelRunning: _tunnel.isRunning,
        activeRoute: CloudRoute.none,
        pausedForPowerSave: false,
      );
      return _status;
    }
    if (!_settings.consentAccepted) {
      await _stopTunnel('нет согласия');
      await _publish(
        state: CloudModeState.needsConsent,
        reason: 'Требуется явное согласие на облако и мобильные данные',
        tunnelRunning: false,
        activeRoute: CloudRoute.none,
        pausedForPowerSave: false,
      );
      return _status;
    }
    final limitMb = _settings.monthlyLimitMb;
    if (limitMb > 0 && _usage.bytes >= limitMb * 1024 * 1024) {
      await _stopTunnel('месячный лимит трафика');
      const message = 'Достигнут месячный лимит трафика облака';
      await _setLastError(message);
      await _publish(
        state: CloudModeState.limitReached,
        reason: message,
        tunnelRunning: false,
        activeRoute: CloudRoute.none,
        pausedForPowerSave: false,
      );
      return _status;
    }
    // LAN предпочтительнее облака: при наличии LAN не тратим мобильный трафик.
    if (lanAvailable && !powerSaving) {
      if (_tunnelStartedByUs && !keepCloudWhenLanAvailable) {
        await _stopTunnel('возврат в LAN');
      }
      await _setLastError(null);
      await _publish(
        state: CloudModeState.active,
        reason: 'LAN доступен — выбран локальный маршрут',
        tunnelRunning: _tunnel.isRunning,
        activeRoute: CloudRoute.lan,
        pausedForPowerSave: false,
      );
      _ensureMonitorTimer();
      return _status;
    }
    if (powerSaving) {
      await _stopTunnel('экономия заряда');
      await _publish(
        state: CloudModeState.paused,
        reason: 'Экономия заряда: фоновые передачи приостановлены',
        tunnelRunning: false,
        activeRoute: CloudRoute.none,
        pausedForPowerSave: true,
      );
      _ensureMonitorTimer();
      return _status;
    }
    if (!networkInfo.isOnline) {
      await _stopTunnel('нет сети');
      await _publish(
        state: CloudModeState.blocked,
        reason: 'Нет сети — ожидание подключения',
        tunnelRunning: false,
        activeRoute: CloudRoute.none,
        pausedForPowerSave: false,
      );
      _ensureMonitorTimer();
      return _status;
    }
    if (_settings.wifiOnly && !networkInfo.isWifi) {
      await _stopTunnel('wifiOnly');
      await _publish(
        state: CloudModeState.blocked,
        reason: 'Политика wifiOnly: ожидание Wi-Fi',
        tunnelRunning: false,
        activeRoute: CloudRoute.none,
        pausedForPowerSave: false,
      );
      _ensureMonitorTimer();
      return _status;
    }
    if (networkInfo.isRoaming && !_settings.roamingAllowed) {
      await _stopTunnel('роуминг запрещён');
      await _publish(
        state: CloudModeState.blocked,
        reason: 'Роуминг запрещён настройкой',
        tunnelRunning: false,
        activeRoute: CloudRoute.none,
        pausedForPowerSave: false,
      );
      _ensureMonitorTimer();
      return _status;
    }
    if (networkInfo.isMobileLike && !_settings.mobileDataAllowed) {
      await _stopTunnel('мобильные данные запрещены');
      await _publish(
        state: CloudModeState.blocked,
        reason: 'Мобильные данные не разрешены согласием',
        tunnelRunning: false,
        activeRoute: CloudRoute.none,
        pausedForPowerSave: false,
      );
      _ensureMonitorTimer();
      return _status;
    }
    final url = await _relayUrl();
    if (url.isEmpty) {
      await _stopTunnel('не задан relay URL');
      const message = 'Не задан URL relay для облачного режима';
      await _setLastError(message);
      await _publish(
        state: CloudModeState.error,
        reason: message,
        tunnelRunning: false,
        activeRoute: CloudRoute.none,
        pausedForPowerSave: false,
      );
      _ensureMonitorTimer();
      return _status;
    }
    final parsed = Uri.tryParse(url);
    if (parsed == null ||
        !(parsed.scheme == 'ws' || parsed.scheme == 'wss') ||
        parsed.host.isEmpty) {
      await _stopTunnel('некорректный relay URL');
      const message = 'Некорректный URL relay для облачного режима';
      await _setLastError(message);
      await _publish(
        state: CloudModeState.error,
        reason: message,
        tunnelRunning: false,
        activeRoute: CloudRoute.none,
        pausedForPowerSave: false,
      );
      return _status;
    }
    var started = _tunnel.isRunning && _tunnel.status.url == url;
    final wasCloudActive =
        _state == CloudModeState.active && _activeRoute == CloudRoute.cloud;
    if (!started) {
      if (_tunnel.isRunning) {
        await _stopTunnel('смена relay URL');
      }
      try {
        _log('облако: запуск туннеля (${_safeRelayLabel(url)})');
        await _tunnel.start(url);
        started = _tunnel.isRunning;
        if (started) {
          _tunnelStartedByUs = true;
          _tunnelRunning = true;
        }
      } catch (error) {
        started = false;
        _tunnelRunning = false;
        await _setLastError('Не удалось запустить облачный туннель: $error');
      }
    }
    if (!started) {
      final message = _lastError ?? 'Облачный туннель не запущен';
      await _publish(
        state: CloudModeState.error,
        reason: message,
        tunnelRunning: false,
        activeRoute: CloudRoute.none,
        pausedForPowerSave: false,
      );
      _ensureMonitorTimer();
      return _status;
    }
    await _setLastError(null);
    if (!wasCloudActive || _lastConnectedAt == null) {
      await _setLastConnectedAt(_clock());
    }
    await _publish(
      state: CloudModeState.active,
      reason: 'Облако активно: авто-подключение сопряжённых устройств',
      tunnelRunning: true,
      activeRoute: CloudRoute.cloud,
      pausedForPowerSave: false,
    );
    _ensureMonitorTimer();
    return _status;
  }

  String _safeRelayLabel(String url) {
    try {
      final uri = Uri.parse(url);
      final port = uri.hasPort ? ':${uri.port}' : '';
      return '${uri.scheme}://${uri.host}$port${uri.path}';
    } catch (_) {
      return 'relay';
    }
  }

  Future<void> _onPeerRevoked(String peerId) async {
    _log('облако: устройство отозвано — отключение туннеля');
    try {
      await _tunnel.disconnectPeer(peerId);
    } catch (_) {
      // Туннель мог отсутствовать.
    }
    if (_status.activeRoute == CloudRoute.cloud &&
        _state == CloudModeState.active) {
      await _publish(
        state: _state,
        reason: _reason,
        tunnelRunning: _tunnelRunning,
        activeRoute: _activeRoute,
        pausedForPowerSave: _pausedForPowerSave,
      );
    }
  }

  Future<void> _onPeerRestored(String peerId) async {
    if (_state != CloudModeState.active ||
        _activeRoute != CloudRoute.cloud ||
        !_settings.enabled ||
        !_settings.consentAccepted) {
      return;
    }
    _log('облако: устройство восстановлено — обновление туннелей');
    try {
      await _tunnel.refreshNow();
    } catch (_) {
      // Следующий keepalive повторит попытку.
    }
  }

  Future<void> _onTunnelStatusChanged() async {
    if (_disposed) {
      return;
    }
    final tunnelStatus = _tunnel.status;
    final wasRunning = _tunnelRunning;
    _tunnelRunning = tunnelStatus.running;
    if (_state == CloudModeState.active && _activeRoute == CloudRoute.cloud) {
      if (tunnelStatus.connectedPeerIds.isNotEmpty &&
          wasRunning != tunnelStatus.running) {
        await _setLastConnectedAt(_clock());
      }
      await _publish(
        state: _state,
        reason: _reason,
        tunnelRunning: tunnelStatus.running,
        activeRoute: _activeRoute,
        pausedForPowerSave: _pausedForPowerSave,
      );
    }
  }

  /// Инициализация: загружает настройки/учёт и применяет сохранённое
  /// состояние облачного режима.
  Future<CloudModeStatus> initialize() {
    return _serialize(() async {
      await _ensureLoaded();
      return _reconcile();
    });
  }

  /// Загружает настройки из KV.
  Future<CloudModeSettings> loadSettings() async {
    _settings = await _readSettings();
    return _settings;
  }

  /// Загружает текущий учёт трафика (с учётом смены месяца).
  Future<CloudUsage> loadUsage() async {
    await _ensureLoaded();
    await _ensureUsagePeriod();
    return _usage;
  }

  /// Загружает квитанции трафика.
  Future<List<CloudReceipt>> loadReceipts() async {
    await _ensureLoaded();
    return List<CloudReceipt>.unmodifiable(_receipts);
  }

  /// Одно нажатие «Облако»: включает режим или возвращает `needsConsent`.
  ///
  /// Без принятого согласия мобильный трафик и relay не запускаются.
  Future<CloudModeStatus> enable() {
    return _serialize(() async {
      await _ensureLoaded();
      _settings = await _readSettings();
      if (_settings.killSwitch) {
        await _publish(
          state: CloudModeState.killSwitch,
          reason: 'Kill switch активен — требуется явный сброс',
          tunnelRunning: false,
          activeRoute: CloudRoute.none,
          pausedForPowerSave: false,
        );
        _log('облако: включение запрещено kill switch');
        return _status;
      }
      if (!_settings.consentAccepted) {
        await _writeBool(KvKeys.cloudEnabled, false);
        _settings = _settings.copyWith(enabled: false);
        await _publish(
          state: CloudModeState.needsConsent,
          reason: 'Требуется явное согласие на облако и мобильные данные',
          tunnelRunning: _tunnel.isRunning,
          activeRoute: CloudRoute.none,
          pausedForPowerSave: false,
        );
        _log('облако: требуется явное согласие');
        return _status;
      }
      await _writeBool(KvKeys.cloudEnabled, true);
      _settings = _settings.copyWith(enabled: true);
      _log('облако: включено пользователем');
      return _reconcile();
    });
  }

  /// Переключает облако: включено → выключить, выключено → включить.
  Future<CloudModeStatus> toggle() async {
    final enabled = await _readBool(KvKeys.cloudEnabled);
    return enabled ? disable() : enable();
  }

  /// Выключает облачный режим и останавливает туннель.
  Future<CloudModeStatus> disable() {
    return _serialize(() async {
      await _ensureLoaded();
      await _writeBool(KvKeys.cloudEnabled, false);
      _settings = (await _readSettings()).copyWith(enabled: false);
      await _stopTunnel('выключено пользователем');
      await _publish(
        state: CloudModeState.disabled,
        reason: null,
        tunnelRunning: false,
        activeRoute: CloudRoute.none,
        pausedForPowerSave: false,
      );
      _log('облако: выключено пользователем');
      return _status;
    });
  }

  /// Принимает явное согласие (по умолчанию разрешает мобильные данные, но
  /// не роуминг). Не запускает туннель до вызова [enable].
  Future<CloudModeStatus> acceptConsent({
    bool allowMobileData = true,
    bool allowRoaming = false,
  }) {
    return _serialize(() async {
      await _ensureLoaded();
      await _writeBool(KvKeys.cloudConsentAccepted, true);
      await _writeBool(KvKeys.cloudMobileDataAllowed, allowMobileData);
      await _writeBool(KvKeys.cloudRoamingAllowed, allowRoaming);
      _settings = (await _readSettings()).copyWith(
        consentAccepted: true,
        mobileDataAllowed: allowMobileData,
        roamingAllowed: allowRoaming,
      );
      if (_settings.enabled) {
        _log('облако: согласие принято');
        return _reconcile();
      }
      await _publish(
        state: CloudModeState.disabled,
        reason: null,
        tunnelRunning: _tunnel.isRunning,
        activeRoute: _activeRoute,
        pausedForPowerSave: _pausedForPowerSave,
      );
      _log('облако: согласие принято');
      return _status;
    });
  }

  Future<CloudModeStatus> setMobileDataAllowed(bool allowed) {
    return _serialize(() async {
      await _ensureLoaded();
      await _writeBool(KvKeys.cloudMobileDataAllowed, allowed);
      _log('облако: мобильные данные ${allowed ? 'разрешены' : 'запрещены'}');
      return _reconcileIfEnabled();
    });
  }

  Future<CloudModeStatus> setRoamingAllowed(bool allowed) {
    return _serialize(() async {
      await _ensureLoaded();
      await _writeBool(KvKeys.cloudRoamingAllowed, allowed);
      _log('облако: роуминг ${allowed ? 'разрешён' : 'запрещён'}');
      return _reconcileIfEnabled();
    });
  }

  Future<CloudModeStatus> setWifiOnly(bool wifiOnly) {
    return _serialize(() async {
      await _ensureLoaded();
      await _writeBool(KvKeys.cloudWifiOnly, wifiOnly);
      _log('облако: режим wifiOnly ${wifiOnly ? 'включён' : 'выключен'}');
      return _reconcileIfEnabled();
    });
  }

  Future<CloudModeStatus> setMonthlyLimitMb(int megabytes) {
    return _serialize(() async {
      await _ensureLoaded();
      final value = megabytes < 0 ? 0 : megabytes;
      await _db.setKv(KvKeys.cloudMonthlyLimitMb, value.toString());
      _log('облако: месячный лимит ${value == 0 ? 'без лимита' : '$value МБ'}');
      return _reconcileIfEnabled();
    });
  }

  Future<CloudModeStatus> _reconcileIfEnabled() async {
    _settings = await _readSettings();
    if (!_settings.enabled && !_settings.killSwitch) {
      await _publish(
        state: _settings.killSwitch
            ? CloudModeState.killSwitch
            : CloudModeState.disabled,
        reason: _settings.killSwitch
            ? 'Kill switch активен — требуется явный сброс'
            : null,
        tunnelRunning: _tunnel.isRunning,
        activeRoute: _activeRoute,
        pausedForPowerSave: _pausedForPowerSave,
      );
      return _status;
    }
    return _reconcile();
  }

  /// Мгновенно включает kill switch: останавливает туннель и запрещает
  /// облачные/мобильные передачи до явного [resetKillSwitch].
  Future<CloudModeStatus> activateKillSwitch() {
    return _serialize(() async {
      await _ensureLoaded();
      await _writeBool(KvKeys.cloudKillSwitch, true);
      await _writeBool(KvKeys.cloudEnabled, false);
      _settings = (await _readSettings()).copyWith(
        killSwitch: true,
        enabled: false,
      );
      await _stopTunnel('kill switch');
      final callback = _onKillSwitch;
      if (callback != null) {
        try {
          await callback();
        } catch (_) {
          // Колбэк остановки передач не должен мешать kill switch.
        }
      }
      await _setLastError('Kill switch активен — требуется явный сброс');
      await _publish(
        state: CloudModeState.killSwitch,
        reason: 'Kill switch активен — требуется явный сброс',
        tunnelRunning: false,
        activeRoute: CloudRoute.none,
        pausedForPowerSave: false,
      );
      _log('облако: kill switch активирован');
      return _status;
    });
  }

  /// Явный сброс kill switch (облако остаётся выключенным до нового enable).
  Future<CloudModeStatus> resetKillSwitch() {
    return _serialize(() async {
      await _ensureLoaded();
      await _writeBool(KvKeys.cloudKillSwitch, false);
      _settings = (await _readSettings()).copyWith(killSwitch: false);
      await _setLastError(null);
      await _publish(
        state: CloudModeState.disabled,
        reason: null,
        tunnelRunning: _tunnel.isRunning,
        activeRoute: CloudRoute.none,
        pausedForPowerSave: false,
      );
      _log('облако: kill switch сброшен');
      return _status;
    });
  }

  /// Переоценка сети/питания/лимитов и переключение LAN↔облако.
  Future<CloudModeStatus> refreshNow() {
    return _serialize(() async {
      await _ensureLoaded();
      return _reconcile();
    });
  }

  /// То же, что [refreshNow] (для обработчика смены сети).
  Future<CloudModeStatus> handleNetworkChange() => refreshNow();

  /// Keepalive: обновляет туннели, отправляет ping и переподключается при
  /// обрыве/смене сети.
  Future<CloudModeStatus> keepAlive() {
    return _serialize(() async {
      await _ensureLoaded();
      _settings = await _readSettings();
      if (_settings.enabled &&
          _settings.consentAccepted &&
          !_settings.killSwitch) {
        try {
          await _tunnel.keepAlive();
        } catch (_) {
          // Переподключение выполнит _reconcile ниже.
        }
      }
      return _reconcile();
    });
  }

  /// Сбрасывает накопленный туннельный трафик в учёт и квитанции.
  Future<CloudModeStatus> flushTraffic() {
    return _serialize(() async {
      await _ensureLoaded();
      final pending = Map<String, int>.from(_pendingTraffic);
      _pendingTraffic.clear();
      for (final entry in pending.entries) {
        await _recordTrafficInternal(
          peerId: entry.key,
          bytes: entry.value,
          route: 'cloud',
          at: _clock(),
        );
      }
      return _status;
    });
  }

  /// Учитывает трафик (bytes) для peerId и маршрута; создаёт квитанцию.
  ///
  /// Для маршрута `cloud` байты входят в месячный лимит; при превышении
  /// лимита туннель немедленно останавливается.
  Future<CloudModeStatus> recordTraffic({
    required String peerId,
    required int bytes,
    String route = 'cloud',
    DateTime? at,
  }) {
    return _serialize(() async {
      await _ensureLoaded();
      await _recordTrafficInternal(
        peerId: peerId,
        bytes: bytes,
        route: route,
        at: at ?? _clock(),
      );
      return _status;
    });
  }

  Future<void> _recordTrafficInternal({
    required String peerId,
    required int bytes,
    required String route,
    required DateTime at,
  }) async {
    if (bytes <= 0) {
      return;
    }
    _settings = await _readSettings();
    if (_settings.killSwitch) {
      return;
    }
    await _ensureUsagePeriod();
    final period = _currentPeriod(at);
    if (period != _usage.period) {
      await _ensureUsagePeriod();
    }
    final timestamp = at.toUtc();
    final normalizedRoute = route.trim().isEmpty ? 'cloud' : route.trim();
    final receipt = CloudReceipt(
      id: 'r-${timestamp.microsecondsSinceEpoch}-${_receiptCounter++}',
      at: timestamp,
      peerId: peerId.trim(),
      bytes: bytes,
      route: normalizedRoute,
      period: _usage.period,
    );
    _receipts.add(receipt);
    if (_receipts.length > maxReceipts) {
      _receipts.removeRange(0, _receipts.length - maxReceipts);
    }
    if (normalizedRoute == 'cloud') {
      _usage = CloudUsage(
        period: _usage.period,
        bytes: _usage.bytes + bytes,
        updatedAt: timestamp,
      );
    }
    await _saveUsageAndReceipts();
    final limitMb = _settings.monthlyLimitMb;
    if (normalizedRoute == 'cloud' &&
        limitMb > 0 &&
        _usage.bytes >= limitMb * 1024 * 1024) {
      await _stopTunnel('месячный лимит трафика');
      const message = 'Достигнут месячный лимит трафика облака';
      await _setLastError(message);
      await _publish(
        state: CloudModeState.limitReached,
        reason: message,
        tunnelRunning: false,
        activeRoute: CloudRoute.none,
        pausedForPowerSave: false,
      );
      _log('облако: лимит трафика исчерпан');
      return;
    }
    if (_state == CloudModeState.active) {
      await _publish(
        state: _state,
        reason: _reason,
        tunnelRunning: _tunnelRunning,
        activeRoute: _activeRoute,
        pausedForPowerSave: _pausedForPowerSave,
      );
    }
  }

  /// Освобождает таймеры и подписки; туннель останавливается, если его
  /// запустил облачный режим.
  Future<void> dispose() async {
    _disposed = true;
    _cancelMonitorTimer();
    _trafficFlushTimer?.cancel();
    _trafficFlushTimer = null;
    await _registrySub?.cancel();
    _registrySub = null;
    await _tunnelSub?.cancel();
    _tunnelSub = null;
    if (_tunnelStartedByUs) {
      try {
        await _tunnel.stop();
      } catch (_) {}
      _tunnelStartedByUs = false;
    }
    if (_ownsRegistry) {
      await _registry.dispose();
    }
    if (!_statusController.isClosed) {
      await _statusController.close();
    }
  }
}
