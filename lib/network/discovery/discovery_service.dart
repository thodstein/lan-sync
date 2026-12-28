/// Обнаружение устройств в LAN: mDNS (_lansync._tcp), MulticastLock, доверенные Wi-Fi и fallback по IP.
library;

import 'dart:async';

import 'package:bonsoir/bonsoir.dart';
import 'package:network_info_plus/network_info_plus.dart';

import '../../core/crypto/crypto_service.dart';
import '../../core/database/app_database.dart';
import '../../core/models/file_models.dart';
import '../../core/utils/native_bridge.dart';
import '../transport/peer_lookup.dart';
import '../transport/protocol.dart';

/// Сервис публикации и обнаружения LAN Sync в локальной сети.
class DiscoveryService {
  DiscoveryService({
    required AppDatabase db,
    required CryptoService crypto,
    required String localName,
    required String localPlatform,
    this.port = LanSyncProtocol.port,
    this.serviceType = LanSyncProtocol.serviceType,
    NetworkInfo? networkInfo,
  }) : _db = db,
       _crypto = crypto,
       _localName = localName,
       _localPlatform = localPlatform,
       _networkInfo = networkInfo ?? NetworkInfo();

  final AppDatabase _db;
  final CryptoService _crypto;
  final String _localName;
  final String _localPlatform;
  final int port;
  final String serviceType;
  final NetworkInfo _networkInfo;

  final Map<String, DiscoveredPeer> _mdnsPeers = <String, DiscoveredPeer>{};
  final List<DiscoveredPeer> _manualPeers = <DiscoveredPeer>[];
  final StreamController<List<DiscoveredPeer>> _peersController =
      StreamController<List<DiscoveredPeer>>.broadcast();

  BonsoirBroadcast? _broadcast;
  BonsoirDiscovery? _discovery;
  StreamSubscription<BonsoirBroadcastEvent>? _broadcastSubscription;
  StreamSubscription<BonsoirDiscoveryEvent>? _discoverySubscription;

  String? _localDeviceId;
  bool _running = false;
  bool _discovering = false;
  bool _broadcasting = false;
  bool _multicastHeld = false;
  DateTime? _lastBroadcastEventAt;
  String? _lastError;

  /// Поток обновлений списка найденных и ручных точек подключения.
  Stream<List<DiscoveredPeer>> get peersStream => _peersController.stream;

  /// Найденные по mDNS устройства.
  List<DiscoveredPeer> get mdnsPeers =>
      List<DiscoveredPeer>.unmodifiable(_mdnsPeers.values);

  /// Все известные точки: mDNS + ручные.
  List<DiscoveredPeer> get peers => _combinedPeers();

  bool get isRunning => _running;
  bool get isDiscovering => _discovering;
  bool get isBroadcasting => _broadcasting;
  bool get isMulticastLockHeld => _multicastHeld;
  DateTime? get lastBroadcastEventAt => _lastBroadcastEventAt;
  String? get lastError => _lastError;

  List<DiscoveredPeer> _combinedPeers() {
    final result = <DiscoveredPeer>[..._mdnsPeers.values];
    for (final manual in _manualPeers) {
      final exists = result.any(
        (peer) => peer.ip == manual.ip && peer.port == manual.port,
      );
      if (!exists) {
        result.add(manual);
      }
    }
    return List<DiscoveredPeer>.unmodifiable(result);
  }

  void _emitPeers() {
    if (!_peersController.isClosed) {
      _peersController.add(_combinedPeers());
    }
  }

  // ---------------------------------------------------------------------------
  // Запуск / остановка
  // ---------------------------------------------------------------------------

  /// Запускает публикацию mDNS, поиск и захват MulticastLock (Android).
  Future<void> start() async {
    if (_running) {
      return;
    }
    _running = true;
    _lastError = null;
    final identity = await _crypto.loadOrCreateIdentity();
    _localDeviceId = identity.deviceId;
    await _acquireMulticastLock();
    await _startBroadcast();
    await _startDiscovery();
    _emitPeers();
  }

  /// Останавливает обнаружение, публикацию и освобождает MulticastLock.
  Future<void> stop() async {
    await _stopDiscovery();
    await _stopBroadcast();
    await _releaseMulticastLock();
    _running = false;
    _mdnsPeers.clear();
    _emitPeers();
  }

  Future<void> _acquireMulticastLock() async {
    if (!NativeBridge.isAndroid) {
      _multicastHeld = false;
      return;
    }
    _multicastHeld = await NativeBridge.acquireMulticastLock();
  }

  Future<void> _releaseMulticastLock() async {
    if (!NativeBridge.isAndroid) {
      _multicastHeld = false;
      return;
    }
    await NativeBridge.releaseMulticastLock();
    _multicastHeld = false;
  }

  /// Перечитывает фактическое состояние MulticastLock (для диагностики).
  Future<bool> refreshMulticastState() async {
    if (!NativeBridge.isAndroid) {
      _multicastHeld = false;
      return false;
    }
    _multicastHeld = await NativeBridge.isMulticastLockHeld();
    return _multicastHeld;
  }

  Future<void> _startBroadcast() async {
    if (_broadcasting) {
      return;
    }
    try {
      final identity = await _crypto.loadOrCreateIdentity();
      _localDeviceId = identity.deviceId;
      final service = BonsoirService(
        name: _localName,
        type: serviceType,
        port: port,
        attributes: <String, String>{
          'deviceId': identity.deviceId,
          'deviceName': _localName,
          'platform': _localPlatform,
          'port': '$port',
        },
      );
      final broadcast = BonsoirBroadcast(service: service);
      await broadcast.initialize();
      _broadcastSubscription?.cancel();
      _broadcastSubscription = broadcast.eventStream?.listen((event) {
        _lastBroadcastEventAt = DateTime.now();
        if (event is BonsoirBroadcastNameAlreadyExistsEvent) {
          _lastError = 'Имя сервиса mDNS уже занято в сети — попробуйте перезапустить обнаружение.';
        }
      });
      await broadcast.start();
      _broadcast = broadcast;
      _broadcasting = true;
    } catch (error) {
      _lastError = 'Не удалось опубликовать mDNS-сервис: $error';
      _broadcasting = false;
    }
  }

  Future<void> _stopBroadcast() async {
    final broadcast = _broadcast;
    _broadcast = null;
    try {
      await _broadcastSubscription?.cancel();
    } catch (_) {}
    _broadcastSubscription = null;
    if (broadcast != null) {
      try {
        await broadcast.stop();
      } catch (_) {}
    }
    _broadcasting = false;
  }

  Future<void> _startDiscovery() async {
    if (_discovering) {
      return;
    }
    try {
      final discovery = BonsoirDiscovery(type: serviceType);
      await discovery.initialize();
      _discoverySubscription?.cancel();
      _discoverySubscription = discovery.eventStream?.listen(
        _onDiscoveryEvent,
        onError: (Object error) {
          _lastError = 'Ошибка mDNS-поиска: $error';
        },
      );
      await discovery.start();
      _discovery = discovery;
      _discovering = true;
    } catch (error) {
      _lastError = 'Не удалось запустить mDNS-поиск: $error';
      _discovering = false;
    }
  }

  Future<void> _stopDiscovery() async {
    final discovery = _discovery;
    _discovery = null;
    try {
      await _discoverySubscription?.cancel();
    } catch (_) {}
    _discoverySubscription = null;
    if (discovery != null) {
      try {
        await discovery.stop();
      } catch (_) {}
    }
    _discovering = false;
  }

  // ---------------------------------------------------------------------------
  // Обработка событий mDNS
  // ---------------------------------------------------------------------------

  void _onDiscoveryEvent(BonsoirDiscoveryEvent event) {
    if (event is BonsoirDiscoveryServiceFoundEvent) {
      final resolver = _discovery?.serviceResolver;
      if (resolver != null) {
        unawaited(event.service.resolve(resolver));
      }
      return;
    }
    if (event is BonsoirDiscoveryServiceResolvedEvent) {
      unawaited(_handleResolvedService(event.service));
      return;
    }
    if (event is BonsoirDiscoveryServiceUpdatedEvent) {
      unawaited(_handleResolvedService(event.service));
      return;
    }
    if (event is BonsoirDiscoveryServiceLostEvent) {
      final attrs = event.service.attributes;
      final deviceId = _attr(attrs, 'deviceId');
      if (deviceId != null && _mdnsPeers.remove(deviceId) != null) {
        _emitPeers();
      }
    }
  }

  Future<void> _handleResolvedService(BonsoirService service) async {
    try {
      final attrs = service.attributes;
      final deviceId = _attr(attrs, 'deviceId');
      if (deviceId == null || deviceId.isEmpty) {
        return;
      }
      if (_localDeviceId != null && deviceId == _localDeviceId) {
        return;
      }
      final host = service.hostAddress;
      if (host == null || host.isEmpty) {
        return;
      }
      final parsedPort = int.tryParse(_attr(attrs, 'port') ?? '');
      final resolvedPort = (parsedPort != null && parsedPort > 0)
          ? parsedPort
          : service.port;
      if (resolvedPort <= 0) {
        return;
      }
      final name = _attr(attrs, 'deviceName') ?? service.name;
      final platform = _attr(attrs, 'platform') ?? 'unknown';
      var peer = DiscoveredPeer(
        deviceId: deviceId,
        name: name,
        platform: platform,
        ip: host,
        port: resolvedPort,
        fromMdns: true,
      );
      final paired = await listPairedPeers(_db);
      for (final candidate in paired) {
        if (candidate.deviceId == deviceId) {
          peer = peer.copyWith(paired: true, name: candidate.name);
          if (candidate.dbId != null) {
            await _db.updatePairedDeviceAddress(
              id: candidate.dbId!,
              ip: host,
              port: resolvedPort,
            );
          }
          break;
        }
      }
      _mdnsPeers[deviceId] = peer;
      _emitPeers();
    } catch (error) {
      _lastError = 'Ошибка обработки mDNS-сервиса: $error';
    }
  }

  String? _attr(Map<String, String> attributes, String key) {
    final lowerKey = key.toLowerCase();
    for (final entry in attributes.entries) {
      if (entry.key.toLowerCase() == lowerKey) {
        return entry.value;
      }
    }
    return null;
  }

  // ---------------------------------------------------------------------------
  // Поиск сопряжённых устройств и fallback по IP
  // ---------------------------------------------------------------------------

  /// Ждёт появления сопряжённых устройств в mDNS (до [timeout]) и возвращает
  /// список точек подключения: сначала mDNS, затем fallback по lastIp из БД.
  Future<List<DiscoveredPeer>> discoverPairedPeers({
    Duration timeout = const Duration(seconds: 5),
  }) async {
    if (!_running) {
      await start();
    } else if (!_discovering) {
      await _startDiscovery();
    }
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      final hasPaired = _mdnsPeers.values.any((peer) => peer.paired);
      if (hasPaired) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    return collectEndpoints();
  }

  /// Собирает точки подключения: mDNS + fallback по сохранённому lastIp.
  Future<List<DiscoveredPeer>> collectEndpoints() async {
    final result = <DiscoveredPeer>[..._mdnsPeers.values];
    final knownIds = result.map((peer) => peer.deviceId).toSet();
    final pairedPeers = await listPairedPeers(_db);
    for (final peer in pairedPeers) {
      if (knownIds.contains(peer.deviceId)) {
        continue;
      }
      if (peer.lastIp.isNotEmpty) {
        result.add(
          DiscoveredPeer(
            deviceId: peer.deviceId,
            name: peer.name,
            platform: peer.platform,
            ip: peer.lastIp,
            port: peer.port,
            paired: true,
            fromMdns: false,
          ),
        );
      }
    }
    // Сопряжённые устройства — в приоритете.
    result.sort((a, b) {
      if (a.paired == b.paired) {
        return 0;
      }
      return a.paired ? -1 : 1;
    });
    return List<DiscoveredPeer>.unmodifiable(result);
  }

  /// Ручное добавление точки подключения по IP и порту.
  DiscoveredPeer addManualEndpoint({
    required String ip,
    required int port,
    String? deviceId,
    String? name,
  }) {
    final trimmedIp = ip.trim();
    final peer = DiscoveredPeer(
      deviceId: deviceId ?? 'manual:$trimmedIp:$port',
      name: name ?? trimmedIp,
      platform: 'unknown',
      ip: trimmedIp,
      port: port,
      fromMdns: false,
    );
    _manualPeers.removeWhere(
      (existing) => existing.ip == peer.ip && existing.port == peer.port,
    );
    _manualPeers.add(peer);
    _emitPeers();
    return peer;
  }

  /// Удаляет ручную точку подключения.
  void removeManualEndpoint(String ip, int port) {
    _manualPeers.removeWhere(
      (existing) => existing.ip == ip.trim() && existing.port == port,
    );
    _emitPeers();
  }

  /// Запоминает адрес сопряжённого устройства в PairedDevices (fallback mDNS).
  Future<void> rememberPeerAddress({
    required String deviceId,
    required String ip,
    int? port,
  }) async {
    if (ip.isEmpty) {
      return;
    }
    final paired = await listPairedPeers(_db);
    for (final candidate in paired) {
      if (candidate.deviceId == deviceId && candidate.dbId != null) {
        await _db.updatePairedDeviceAddress(
          id: candidate.dbId!,
          ip: ip,
          port: port,
        );
        return;
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Доверенные Wi-Fi сети
  // ---------------------------------------------------------------------------

  /// Проверяет текущую Wi-Fi сеть по таблице TrustedNetworks.
  Future<TrustedNetworkStatus> getTrustedNetworkStatus() async {
    final trustedOnlyMode =
        (await _db.getKv(KvKeys.trustedOnlyMode, defaultValue: 'false')) ==
        'true';
    String? ssid;
    String? bssid;
    String? ip;
    try {
      ssid = _cleanSsid(await _networkInfo.getWifiName());
    } catch (_) {
      ssid = null;
    }
    try {
      bssid = _cleanBssid(await _networkInfo.getWifiBSSID());
    } catch (_) {
      bssid = null;
    }
    try {
      ip = await _networkInfo.getWifiIP();
    } catch (_) {
      ip = null;
    }
    final connected = ip != null && ip.isNotEmpty;
    var trusted = false;
    if (connected && ssid != null && ssid.isNotEmpty) {
      trusted = await _db.isTrustedNetwork(ssid: ssid, bssid: bssid ?? '');
    }
    String message;
    if (!connected) {
      message = 'Wi-Fi не подключён или не удалось определить IP-адрес сети.';
    } else if (!trustedOnlyMode) {
      message = trusted
          ? 'Сеть «$ssid» в списке доверенных. Режим доверенных сетей выключен.'
          : 'Режим доверенных сетей выключен — синхронизация разрешена в любой сети.';
    } else if (trusted) {
      message = 'Доверенная сеть «$ssid» — автосинхронизация разрешена.';
    } else {
      final shown = (ssid == null || ssid.isEmpty) ? 'без SSID' : '«$ssid»';
      message =
          'Текущая сеть $shown не в списке доверенных — автосинхронизация не запускается.';
    }
    return TrustedNetworkStatus(
      wifiConnected: connected,
      trustedOnlyMode: trustedOnlyMode,
      trusted: trusted,
      ssid: ssid,
      bssid: bssid,
      ip: ip,
      message: message,
    );
  }

  String? _cleanSsid(String? value) {
    if (value == null) {
      return null;
    }
    final cleaned = value.replaceAll('"', '').trim();
    return cleaned.isEmpty ? null : cleaned;
  }

  String? _cleanBssid(String? value) {
    if (value == null) {
      return null;
    }
    final cleaned = value.replaceAll('"', '').trim().toLowerCase();
    if (cleaned.isEmpty || cleaned == '02:00:00:00:00:00') {
      return '';
    }
    return cleaned;
  }

  /// Освобождает поток найденных устройств.
  Future<void> dispose() async {
    await stop();
    if (!_peersController.isClosed) {
      await _peersController.close();
    }
  }
}
