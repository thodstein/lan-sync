import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/network/pairing/pairing_service.dart';
import 'package:lan_sync/network/transport/peer_lookup.dart';
import 'package:lan_sync/network/transport/transport_server.dart';

Future<int> _freePort() async {
  final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = socket.port;
  await socket.close();
  return port;
}

class _PairingHarness {
  _PairingHarness({
    required this.dbPc,
    required this.dbPhone,
    required this.pc,
    required this.phone,
    required this.server,
    required this.port,
  });

  final AppDatabase dbPc;
  final AppDatabase dbPhone;
  final PairingService pc;
  final PairingService phone;
  final TransportServer server;
  final int port;

  Future<void> dispose() async {
    await server.dispose();
    await dbPc.close();
    await dbPhone.close();
  }
}

Future<_PairingHarness> _openHarness() async {
  final dbPc = AppDatabase(NativeDatabase.memory());
  final dbPhone = AppDatabase(NativeDatabase.memory());
  final cryptoPc = CryptoService(secretStore: InMemorySecretStore());
  final cryptoPhone = CryptoService(secretStore: InMemorySecretStore());
  await cryptoPc.loadOrCreateIdentity();
  await cryptoPhone.loadOrCreateIdentity();
  final port = await _freePort();
  final pc = PairingService(
    db: dbPc,
    crypto: cryptoPc,
    localName: 'PC',
    localPlatform: 'windows',
    port: port,
    localIpResolver: () async => '127.0.0.1',
  );
  final phone = PairingService(
    db: dbPhone,
    crypto: cryptoPhone,
    localName: 'Phone',
    localPlatform: 'android',
    port: port,
  );
  final server = TransportServer(
    crypto: cryptoPc,
    localName: 'PC',
    localPlatform: 'windows',
    lookupPairedPeer: (deviceId) => lookupPairedPeer(dbPc, deviceId),
    onPairChannel: pc.handlePairChannel,
    port: port,
  );
  await server.start();
  return _PairingHarness(
    dbPc: dbPc,
    dbPhone: dbPhone,
    pc: pc,
    phone: phone,
    server: server,
    port: port,
  );
}

void main() {
  group('Сопряжение Windows↔Android после QR (v3.4)', () {
    test(
      'QR: пара сохраняется на обеих сторонах и pair_ok доставляется',
      () async {
        final h = await _openHarness();
        try {
          final offer = await h.pc.createOffer();
          expect(offer.ip, '127.0.0.1');
          expect(offer.code, matches(RegExp(r'^\d{6}$')));
          final result = await h.phone.pairWithQr(offer.qrData);
          expect(result.name, 'PC');
          expect(result.platform, 'windows');
          expect(result.ip, '127.0.0.1');
          expect(result.port, h.port);

          final pcDevices = await h.dbPc.getPairedDevices();
          final phoneDevices = await h.dbPhone.getPairedDevices();
          expect(pcDevices, hasLength(1));
          expect(phoneDevices, hasLength(1));
          expect(pcDevices.single.name, 'Phone');
          expect(pcDevices.single.platform, 'android');
          expect(phoneDevices.single.name, 'PC');
          expect(phoneDevices.single.platform, 'windows');
          expect(phoneDevices.single.lastIp, '127.0.0.1');
          expect(phoneDevices.single.port, h.port);
        } finally {
          await h.dispose();
        }
      },
    );

    test('pair_ok стабильно доставляется при повторных сопряжениях', () async {
      final h = await _openHarness();
      try {
        for (var i = 0; i < 6; i++) {
          final offer = await h.pc.createOffer();
          final result = await h.phone.pairWithQr(offer.qrData);
          expect(result.name, 'PC', reason: 'итерация $i');
        }
        // Повторное сопряжение не создаёт дубликатов в PairedDevices.
        expect(await h.dbPc.getPairedDevices(), hasLength(1));
        expect(await h.dbPhone.getPairedDevices(), hasLength(1));
      } finally {
        await h.dispose();
      }
    });

    test('сопряжение по 6-значному коду и обновление записи', () async {
      final h = await _openHarness();
      try {
        final offer = await h.pc.createOffer(fixedCode: '123456');
        final result = await h.phone.pairWithCode(
          host: '127.0.0.1',
          port: h.port,
          code: '123456',
        );
        expect(result.name, 'PC');
        expect(result.deviceId, offer.deviceId);
        expect(await h.dbPc.getPairedDevices(), hasLength(1));
        expect(await h.dbPhone.getPairedDevices(), hasLength(1));
      } finally {
        await h.dispose();
      }
    });

    test('неверный код отклоняется и не сохраняет устройство', () async {
      final h = await _openHarness();
      try {
        await h.pc.createOffer(fixedCode: '123456');
        await expectLater(
          h.phone.pairWithCode(host: '127.0.0.1', port: h.port, code: '654321'),
          throwsA(isA<PairingException>()),
        );
        expect(await h.dbPc.getPairedDevices(), isEmpty);
        expect(await h.dbPhone.getPairedDevices(), isEmpty);
      } finally {
        await h.dispose();
      }
    });

    test('просроченный QR отклоняется до подключения', () async {
      final h = await _openHarness();
      try {
        final offer = await h.pc.createOffer();
        final payload = offer.toQrPayload()
          ..['expiresAt'] = DateTime.now()
              .toUtc()
              .subtract(const Duration(seconds: 5))
              .millisecondsSinceEpoch;
        await expectLater(
          h.phone.pairWithQr(
            '{"v":1,"type":"lansync-pair",'
            '"token":"${payload['token']}",'
            '"code":"${payload['code']}",'
            '"ip":"127.0.0.1",'
            '"port":${payload['port']},'
            '"deviceId":"${payload['deviceId']}",'
            '"name":"PC",'
            '"platform":"windows",'
            '"publicKey":"${payload['publicKey']}",'
            '"x25519PublicKey":"${payload['x25519PublicKey']}",'
            '"expiresAt":${payload['expiresAt']}}',
          ),
          throwsA(
            isA<PairingException>().having(
              (error) => error.message,
              'message',
              contains('истёк'),
            ),
          ),
        );
        expect(await h.dbPhone.getPairedDevices(), isEmpty);
      } finally {
        await h.dispose();
      }
    });
  });
}
