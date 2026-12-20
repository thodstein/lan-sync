/// Поиск сопряжённых устройств для рукопожатия и синхронизации.
library;

import 'dart:convert';
import 'dart:typed_data';

import '../../core/crypto/crypto_service.dart';
import '../../core/database/app_database.dart';
import 'protocol.dart';

/// Преобразует запись PairedDevices в [PairedPeer] (deviceId выводится из Ed25519).
PairedPeer pairedPeerFromRow(PairedDevice row) {
  final publicKey = Uint8List.fromList(base64Decode(row.publicKey));
  return PairedPeer(
    deviceId: CryptoService.deviceIdFromPublicKey(publicKey),
    name: row.name,
    platform: row.platform,
    ed25519PublicKey: publicKey,
    dbId: row.id,
    lastIp: row.lastIp,
    port: row.port,
  );
}

/// Все сопряжённые устройства, известные локальной БД.
Future<List<PairedPeer>> listPairedPeers(AppDatabase db) async {
  final rows = await db.getPairedDevices();
  final result = <PairedPeer>[];
  for (final row in rows) {
    try {
      result.add(pairedPeerFromRow(row));
    } catch (_) {
      // Повреждённая запись ключа игнорируется и не участвует в рукопожатии.
    }
  }
  return result;
}

/// Ищет сопряжённое устройство по deviceId (хеш от публичного ключа Ed25519).
Future<PairedPeer?> lookupPairedPeer(AppDatabase db, String deviceId) async {
  final peers = await listPairedPeers(db);
  for (final peer in peers) {
    if (peer.deviceId == deviceId) {
      return peer;
    }
  }
  return null;
}
