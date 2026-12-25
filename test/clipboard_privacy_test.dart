import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/utils/clipboard_port.dart';
import 'package:lan_sync/network/transport/peer_lookup.dart';
import 'package:lan_sync/network/transport/secure_connection.dart';
import 'package:lan_sync/network/transport/transport_client.dart';
import 'package:lan_sync/network/transport/transport_server.dart';
import 'package:lan_sync/sync/clipboard/lan_clipboard_service.dart';

Future<int> _freePort() async {
  final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = socket.port;
  await socket.close();
  return port;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('LAN Clipboard: TTL истории, маскирование секретов и очистка', () async {
    final dbA = AppDatabase(NativeDatabase.memory());
    final dbB = AppDatabase(NativeDatabase.memory());
    final cryptoA = CryptoService(secretStore: InMemorySecretStore());
    final cryptoB = CryptoService(secretStore: InMemorySecretStore());
    final idA = await cryptoA.loadOrCreateIdentity();
    final idB = await cryptoB.loadOrCreateIdentity();
    final port = await _freePort();
    final server = TransportServer(
      crypto: cryptoB,
      localName: 'Phone',
      localPlatform: 'android',
      lookupPairedPeer: (deviceId) => lookupPairedPeer(dbB, deviceId),
      onPairChannel: (_) async {},
      port: port,
    );
    SecureConnection? clientConn;
    SecureConnection? serverConn;
    var now = DateTime.utc(2026, 12, 26, 10);
    final service = LanClipboardService(
      db: dbA,
      clipboard: InMemoryClipboardPort(),
      clock: () => now,
    );
    try {
      await dbA.upsertPairedDevice(
        name: 'Phone',
        platform: 'android',
        publicKey: idB.ed25519PublicKeyBase64,
        lastIp: '127.0.0.1',
        port: port,
      );
      await dbB.upsertPairedDevice(
        name: 'PC',
        platform: 'windows',
        publicKey: idA.ed25519PublicKeyBase64,
        lastIp: '127.0.0.1',
        port: port,
      );
      await server.start();
      final serverConnFuture = server.connections.first;
      final client = TransportClient(
        crypto: cryptoA,
        localName: 'PC',
        localPlatform: 'windows',
        lookupPairedPeer: (deviceId) => lookupPairedPeer(dbA, deviceId),
      );
      clientConn = await client.connect(
        host: '127.0.0.1',
        port: port,
        expectedDeviceId: idB.deviceId,
      );
      serverConn = await serverConnFuture.timeout(const Duration(seconds: 5));

      await service.handleIncomingPush(serverConn, <String, dynamic>{
        'text': 'password: VerySecret123',
        'autoClearSeconds': 3600,
      });
      expect(service.history, hasLength(1));
      expect(service.history.first.text, 'password: VerySecret123');
      final logs = await dbA.getLogs();
      expect(logs, hasLength(1));
      expect(logs.first.fileName, isNot(contains('VerySecret123')));
      expect(logs.first.message, isNot(contains('VerySecret123')));
      expect(logs.first.fileName, contains('скрыто'));

      now = now.add(const Duration(hours: 25));
      expect(service.history, isEmpty);

      await service.handleIncomingPush(serverConn, <String, dynamic>{
        'text': 'Обычный текст для истории',
        'autoClearSeconds': 0,
      });
      expect(service.history, hasLength(1));
      final ordinaryLogs = await dbA.getLogs();
      expect(
        ordinaryLogs.any((log) => log.fileName.contains('Обычный текст')),
        isTrue,
      );
      service.clearHistory();
      expect(service.history, isEmpty);
    } finally {
      await service.dispose();
      try {
        await clientConn?.close();
      } catch (_) {}
      try {
        await serverConn?.close();
      } catch (_) {}
      await server.dispose();
      await dbA.close();
      await dbB.close();
    }
  });
}
