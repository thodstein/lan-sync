/// Встроенная диагностика сети LAN Sync.
library;

import 'dart:async';
import 'dart:io';

import '../../core/database/app_database.dart';
import '../../core/models/file_models.dart';
import '../../core/utils/native_bridge.dart';
import '../discovery/discovery_service.dart';
import '../transport/peer_lookup.dart';
import '../transport/protocol.dart';
import '../transport/transport_server.dart';

/// Единая проверка Wi-Fi, доверенной сети, MulticastLock, порта 48720 и подсказок.
class NetworkDiagnosticsService {
  NetworkDiagnosticsService({
    required AppDatabase db,
    required DiscoveryService discovery,
    required TransportServer server,
    this.port = LanSyncProtocol.port,
  }) : _db = db,
       _discovery = discovery,
       _server = server;

  final AppDatabase _db;
  final DiscoveryService _discovery;
  final TransportServer _server;
  final int port;

  /// Выполняет полный чек-лист диагностики.
  Future<NetworkDiagnosticReport> runDiagnostics() async {
    final items = <DiagnosticItem>[];
    final now = DateTime.now();

    // 1. Wi-Fi подключение.
    TrustedNetworkStatus networkStatus;
    try {
      networkStatus = await _discovery.getTrustedNetworkStatus();
    } catch (error) {
      networkStatus = TrustedNetworkStatus(
        wifiConnected: false,
        trustedOnlyMode: false,
        trusted: false,
        message: 'Не удалось получить состояние Wi-Fi: $error',
      );
    }
    final ssidText = (networkStatus.ssid == null || networkStatus.ssid!.isEmpty)
        ? 'не определён'
        : networkStatus.ssid!;
    items.add(
      DiagnosticItem(
        title: 'Wi-Fi подключение',
        level: networkStatus.wifiConnected
            ? DiagnosticLevel.ok
            : DiagnosticLevel.error,
        details: networkStatus.wifiConnected
            ? 'IP: ${networkStatus.ip ?? '—'} · SSID: $ssidText · BSSID: ${(networkStatus.bssid == null || networkStatus.bssid!.isEmpty) ? '—' : networkStatus.bssid}'
            : networkStatus.message,
        hint: networkStatus.wifiConnected ? null : 'Подключите ПК и смартфон к одной локальной сети Wi-Fi. Если SSID не определяется на Android — выдайте разрешение «Местоположение».',
      ),
    );

    // 2. Доверенная сеть.
    if (!networkStatus.wifiConnected) {
      items.add(
        const DiagnosticItem(
          title: 'Доверенная Wi-Fi сеть',
          level: DiagnosticLevel.warning,
          details: 'Сеть не определена — проверка доверенных сетей невозможна.',
          hint: 'После подключения к Wi-Fi добавьте сеть в список доверенных в разделе «Устройства и безопасность».',
        ),
      );
    } else if (networkStatus.trustedOnlyMode) {
      items.add(
        DiagnosticItem(
          title: 'Доверенная Wi-Fi сеть',
          level: networkStatus.trusted
              ? DiagnosticLevel.ok
              : DiagnosticLevel.error,
          details: networkStatus.message,
          hint: networkStatus.trusted
              ? null
              : 'Добавьте текущую сеть «$ssidText» в доверенные или отключите режим «Только доверенные сети».',
        ),
      );
    } else {
      items.add(
        DiagnosticItem(
          title: 'Доверенная Wi-Fi сеть',
          level: DiagnosticLevel.ok,
          details:
              '${networkStatus.message} Режим «Только доверенные сети» выключен.',
          hint: null,
        ),
      );
    }

    // 3. MulticastLock / mDNS.
    if (NativeBridge.isAndroid) {
      final held = await _discovery.refreshMulticastState();
      items.add(
        DiagnosticItem(
          title: 'MulticastLock (mDNS)',
          level: held ? DiagnosticLevel.ok : DiagnosticLevel.warning,
          details: held
              ? 'WifiManager.MulticastLock захвачен — mDNS-обнаружение активно.'
              : 'MulticastLock не захвачен. Обнаружение по mDNS может не работать.',
          hint: held ? null : 'Перезапустите приложение или нажмите «Синхронизировать сейчас». Если mDNS не работает даже с захваченным MulticastLock — роутер блокирует multicast (AP Isolation); используйте подключение по IP из списка сопряжённых устройств.',
        ),
      );
    } else if (NativeBridge.isWindows) {
      items.add(
        const DiagnosticItem(
          title: 'MulticastLock (mDNS)',
          level: DiagnosticLevel.ok,
          details: 'На Windows MulticastLock не требуется: mDNS работает через системный стек (UDP 5353).',
          hint: null,
        ),
      );
    } else {
      items.add(
        const DiagnosticItem(
          title: 'MulticastLock (mDNS)',
          level: DiagnosticLevel.warning,
          details: 'Платформа не определена как Android или Windows.',
          hint: 'LAN Sync поддерживает только Windows 10/11 и Android 10–15.',
        ),
      );
    }

    // 4. TCP-порт 48720.
    final serverRunning = _server.isRunning;
    final portReachable = await _probePort();
    if (portReachable) {
      items.add(
        DiagnosticItem(
          title: 'TCP-порт $port',
          level: DiagnosticLevel.ok,
          details: serverRunning
              ? 'Локальный сервер запущен и принимает подключения на порту $port.'
              : 'Порт $port свободен и может быть использован сервером.',
          hint: null,
        ),
      );
    } else {
      items.add(
        DiagnosticItem(
          title: 'TCP-порт $port',
          level: DiagnosticLevel.error,
          details: serverRunning
              ? 'Сервер запущен, но локальная проверка порта $port не прошла.'
              : 'Порт $port занят другой программой или недоступен.',
          hint: NativeBridge.isWindows
              ? 'Нажмите «Синхронизировать сейчас» для запуска сервера. Если телефон не подключается — запустите scripts\\setup_windows_firewall.ps1 от имени администратора: он открывает TCP $port и UDP 5353 только для профиля Private. Также разрешите LAN Sync в брандмауэре Windows.'
              : 'Убедитесь, что ПК доступен по сети и на нём запущен LAN Sync. Брандмауэр Windows должен разрешать входящие подключения TCP $port в частном профиле; некоторые роутеры блокируют трафик между клиентами (AP Isolation).',
        ),
      );
    }

    // 5. Сопряжённые устройства и fallback-адреса.
    List<String> peerNames = const <String>[];
    try {
      final peers = await listPairedPeers(_db);
      peerNames = peers.map((peer) => peer.name).toList(growable: false);
    } catch (_) {
      peerNames = const <String>[];
    }
    items.add(
      DiagnosticItem(
        title: 'Сопряжённые устройства',
        level: peerNames.isNotEmpty
            ? DiagnosticLevel.ok
            : DiagnosticLevel.warning,
        details: peerNames.isNotEmpty
            ? 'Сопряжено устройств: ${peerNames.length} (${peerNames.join(', ')}).'
            : 'Нет сопряжённых устройств.',
        hint: peerNames.isNotEmpty ? null : 'На ПК откройте «Устройства и безопасность» → «Сопряжение по QR», на телефоне отсканируйте QR-код или введите 6-значный код.',
      ),
    );

    final errorCount = items
        .where((item) => item.level == DiagnosticLevel.error)
        .length;
    final warningCount = items
        .where((item) => item.level == DiagnosticLevel.warning)
        .length;
    String summary;
    if (errorCount > 0) {
      summary =
          'Обнаружены ошибки ($errorCount) — синхронизация может не работать. Следуйте подсказкам ниже.';
    } else if (warningCount > 0) {
      summary =
          'Сеть работает, но есть предупреждения ($warningCount). Проверьте рекомендации.';
    } else {
      summary = 'Сеть готова к защищённой синхронизации.';
    }
    return NetworkDiagnosticReport(
      generatedAt: now,
      items: List<DiagnosticItem>.unmodifiable(items),
      summary: summary,
    );
  }

  Future<bool> _probePort() async {
    if (_server.isRunning) {
      try {
        final socket = await Socket.connect(
          InternetAddress.loopbackIPv4,
          port,
          timeout: const Duration(seconds: 2),
        );
        socket.destroy();
        return true;
      } catch (_) {
        return false;
      }
    }
    try {
      final probe = await ServerSocket.bind(InternetAddress.anyIPv4, port);
      await probe.close();
      return true;
    } catch (_) {
      return false;
    }
  }
}
