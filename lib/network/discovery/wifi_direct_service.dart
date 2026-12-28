/// Wi-Fi Direct (P2P) на Android без роутера: поиск, подключение и состояние группы.
library;

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Найденное устройство Wi-Fi Direct.
class WifiDirectPeer {
  const WifiDirectPeer({
    required this.name,
    required this.address,
    required this.status,
  });

  final String name;
  final String address;
  final int status;

  String get statusLabel {
    switch (status) {
      case 0:
        return 'Доступно';
      case 1:
        return 'Приглашено';
      case 2:
        return 'Подключается';
      case 3:
        return 'Подключено';
      case 4:
        return 'Занято';
      default:
        return 'Недоступно';
    }
  }
}

/// Состояние P2P-группы Wi-Fi Direct.
class WifiDirectConnection {
  const WifiDirectConnection({
    this.connected = false,
    this.isGroupOwner = false,
    this.groupOwnerAddress,
    this.networkName,
    this.clients = const <String>[],
  });

  final bool connected;
  final bool isGroupOwner;
  final String? groupOwnerAddress;
  final String? networkName;
  final List<String> clients;
}

/// Ошибка Wi-Fi Direct.
class WifiDirectException implements Exception {
  const WifiDirectException(this.message);

  final String message;

  @override
  String toString() => 'WifiDirectException: $message';
}

/// Обёртка над нативным WifiP2pManager (Android). На других платформах
/// возвращает `isSupported == false`.
class WifiDirectService {
  WifiDirectService();

  static const MethodChannel _channel = MethodChannel('lan_sync/wifi_direct');

  bool get isSupported => !kIsWeb && Platform.isAndroid;

  Future<bool> requestPermissions() async {
    if (!isSupported) {
      return false;
    }
    try {
      return await _channel.invokeMethod<bool>('requestPermissions') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<List<WifiDirectPeer>> discover({int timeoutSeconds = 8}) async {
    if (!isSupported) {
      return const <WifiDirectPeer>[];
    }
    try {
      final raw = await _channel.invokeMethod<List<dynamic>>(
        'discover',
        <String, dynamic>{'timeoutSeconds': timeoutSeconds},
      );
      return _parsePeers(raw);
    } on MissingPluginException {
      throw const WifiDirectException(
        'Wi-Fi Direct недоступен на этом устройстве',
      );
    } on PlatformException catch (error) {
      throw WifiDirectException(
        error.message ??
            'Не удалось запустить поиск Wi-Fi Direct (${error.code})',
      );
    }
  }

  Future<List<WifiDirectPeer>> peers() async {
    if (!isSupported) {
      return const <WifiDirectPeer>[];
    }
    try {
      final raw = await _channel.invokeMethod<List<dynamic>>('requestPeers');
      return _parsePeers(raw);
    } on MissingPluginException {
      return const <WifiDirectPeer>[];
    } on PlatformException catch (error) {
      throw WifiDirectException(
        error.message ?? 'Не удалось получить список устройств Wi-Fi Direct',
      );
    }
  }

  Future<void> connect(String address) async {
    if (!isSupported) {
      return;
    }
    try {
      await _channel.invokeMethod<bool>('connect', <String, dynamic>{
        'address': address,
      });
    } on MissingPluginException {
      throw const WifiDirectException('Wi-Fi Direct недоступен');
    } on PlatformException catch (error) {
      throw WifiDirectException(
        error.message ?? 'Не удалось подключиться к устройству (${error.code})',
      );
    }
  }

  Future<void> disconnect() async {
    if (!isSupported) {
      return;
    }
    try {
      await _channel.invokeMethod<bool>('disconnect');
    } on MissingPluginException {
      // Недоступно.
    } on PlatformException catch (error) {
      throw WifiDirectException(
        error.message ?? 'Не удалось разорвать P2P-соединение',
      );
    }
  }

  Future<WifiDirectConnection> connectionInfo() async {
    if (!isSupported) {
      return const WifiDirectConnection();
    }
    try {
      final raw = await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'connectionInfo',
      );
      if (raw == null) {
        return const WifiDirectConnection();
      }
      final clientsRaw = raw['clients'];
      final clients = <String>[];
      if (clientsRaw is List) {
        for (final item in clientsRaw) {
          clients.add('$item');
        }
      }
      final address = '${raw['groupOwnerAddress'] ?? ''}'.trim();
      return WifiDirectConnection(
        connected: raw['connected'] == true,
        isGroupOwner: raw['isGroupOwner'] == true,
        groupOwnerAddress: address.isEmpty ? null : address,
        networkName: '${raw['networkName'] ?? ''}'.trim().isEmpty
            ? null
            : '${raw['networkName']}'.trim(),
        clients: List<String>.unmodifiable(clients),
      );
    } on MissingPluginException {
      return const WifiDirectConnection();
    } on PlatformException {
      return const WifiDirectConnection();
    }
  }

  List<WifiDirectPeer> _parsePeers(List<dynamic>? raw) {
    final result = <WifiDirectPeer>[];
    if (raw == null) {
      return result;
    }
    for (final item in raw) {
      if (item is Map) {
        final name = '${item['name'] ?? ''}'.trim();
        final address = '${item['address'] ?? ''}'.trim();
        if (address.isEmpty) {
          continue;
        }
        result.add(
          WifiDirectPeer(
            name: name.isEmpty ? address : name,
            address: address,
            status: (item['status'] as num?)?.toInt() ?? 3,
          ),
        );
      }
    }
    return result;
  }
}
