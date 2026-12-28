import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/network/transport/peer_lookup.dart';
import 'package:lan_sync/network/transport/secure_connection.dart';
import 'package:lan_sync/network/transport/transport_client.dart';
import 'package:lan_sync/network/transport/transport_server.dart';
import 'package:lan_sync/sync/chat/group_key_service.dart';
import 'package:lan_sync/sync/chat/lan_chat_service.dart';

Future<int> _freePort() async {
  final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = socket.port;
  await socket.close();
  return port;
}

class _Device {
  _Device(this.db, this.crypto, this.identity, this.service);

  final AppDatabase db;
  final CryptoService crypto;
  final DeviceIdentity identity;
  final GroupKeyService service;
}

Future<_Device> _makeDevice({
  required String name,
  DateTime Function()? clock,
}) async {
  final db = AppDatabase(NativeDatabase.memory());
  final crypto = CryptoService(secretStore: InMemorySecretStore());
  final identity = await crypto.loadOrCreateIdentity();
  final service = GroupKeyService(
    db: db,
    crypto: crypto,
    clock: clock ?? () => DateTime.utc(2026, 12, 29, 10),
  );
  return _Device(db, crypto, identity, service);
}

Future<void> _pair(AppDatabase db, DeviceIdentity peer, String name) {
  return db.upsertPairedDevice(
    name: name,
    platform: 'windows',
    publicKey: peer.ed25519PublicKeyBase64,
    x25519PublicKey: peer.x25519PublicKeyBase64,
  );
}

Future<void> _pairAll(List<_Device> devices) async {
  for (final owner in devices) {
    for (final peer in devices) {
      if (identical(owner, peer)) {
        continue;
      }
      await _pair(owner.db, peer.identity, peer.identity.deviceId);
    }
  }
}

List<int> _flipBase64Byte(String raw) {
  final bytes = base64Decode(raw);
  bytes[0] = bytes[0] ^ 0xFF;
  return bytes;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('GroupKeyService: X25519 + HKDF + AES-GCM + Ed25519', () {
    late _Device a;
    late _Device b;
    late _Device c;

    setUp(() async {
      a = await _makeDevice(name: 'A');
      b = await _makeDevice(name: 'B');
      c = await _makeDevice(name: 'C');
      await _pairAll(<_Device>[a, b, c]);
    });

    tearDown(() async {
      await a.db.close();
      await b.db.close();
      await c.db.close();
    });

    test(
      'создание, разворачивание локального ключа и encrypt/decrypt',
      () async {
        final groupId = 'grp-1';
        final info = await a.service.ensureGroupKey(groupId, <String>[
          b.identity.deviceId,
          c.identity.deviceId,
        ]);
        expect(info.groupId, groupId);
        expect(info.epoch, 1);
        expect(info.keyId, startsWith('${a.identity.deviceId}:1:'));
        expect(info.createdAt, isNotNull);
        expect(info.envelopeMemberIds.toSet(), <String>{
          a.identity.deviceId,
          b.identity.deviceId,
          c.identity.deviceId,
        });
        expect(info.missingMemberIds, isEmpty);
        expect(info.isComplete, isTrue);

        // Повторный ensure возвращает ту же эпоху и не создаёт новую.
        final again = await a.service.ensureGroupKey(groupId, <String>[
          b.identity.deviceId,
          c.identity.deviceId,
        ]);
        expect(again.epoch, 1);
        expect(again.keyId, info.keyId);
        expect(await a.db.getChatGroupKeyEnvelopes(groupId), hasLength(3));

        final keyA = await a.service.unwrapLocalKey(groupId);
        expect(keyA, isNotNull);
        expect(keyA!.length, 32);
        final explicitA = await a.service.unwrapKeyFor(
          groupId,
          1,
          a.identity.deviceId,
        );
        expect(base64Encode(explicitA!), base64Encode(keyA));

        // Открытый ключ не хранится в БД: только конверты.
        final localRows = await a.db.getChatGroupKeyEnvelopes(groupId);
        for (final row in localRows) {
          expect(row.ciphertext, isNot(base64Encode(keyA)));
          expect(base64Decode(row.ciphertext).length, 48);
        }

        // До импорта конвертов у B ключа нет.
        expect(await b.service.unwrapLocalKey(groupId), isNull);
        expect(
          await b.service.unwrapKeyFor(groupId, 1, b.identity.deviceId),
          isNull,
        );

        final payload = await a.service.buildKeyEnvelopesForRpc(groupId);
        expect(payload['groupId'], groupId);
        expect(payload['epoch'], 1);
        expect(payload['keyId'], info.keyId);
        expect(payload['envelopes'], hasLength(3));
        // В RPC-пакете нет открытого ключа группы.
        final payloadText = jsonEncode(payload);
        expect(payloadText, isNot(contains(base64Encode(keyA))));

        final infoB = await b.service.handleIncomingGroupKeyEnvelope(payload);
        expect(infoB.epoch, 1);
        expect(infoB.envelopeMemberIds, contains(b.identity.deviceId));
        final keyB = await b.service.unwrapLocalKey(groupId);
        expect(base64Encode(keyB!), base64Encode(keyA));

        final infoC = await c.service.handleIncomingGroupKeyEnvelope(payload);
        expect(infoC.epoch, 1);
        final keyC = await c.service.unwrapLocalKey(groupId);
        expect(base64Encode(keyC!), base64Encode(keyA));

        // Шифрование/расшифровка между тремя устройствами.
        final content = await a.service.encryptTextForGroup(
          groupId,
          'Привет, группа!',
          messageId: 'msg-1',
        );
        expect(content.epoch, 1);
        expect(content.keyId, info.keyId);
        expect(content.ciphertext, isNot(contains('Привет')));
        expect(content.encode(), isNot(contains('Привет')));
        final decoded = GroupEncryptedContent.decode(content.encode());
        expect(decoded.epoch, content.epoch);
        expect(decoded.nonce, content.nonce);
        expect(decoded.ciphertext, content.ciphertext);

        expect(
          await a.service.decryptTextFromGroup(
            groupId,
            content,
            messageId: 'msg-1',
          ),
          'Привет, группа!',
        );
        expect(
          await b.service.decryptTextFromGroup(
            groupId,
            content,
            messageId: 'msg-1',
          ),
          'Привет, группа!',
        );
        expect(
          await c.service.decryptTextFromGroup(
            groupId,
            content,
            messageId: 'msg-1',
          ),
          'Привет, группа!',
        );

        // Неверный messageId/группа → ошибка AAD.
        await expectLater(
          b.service.decryptTextFromGroup(groupId, content, messageId: 'msg-2'),
          throwsA(isA<GroupKeyException>()),
        );
        await expectLater(
          b.service.decryptTextFromGroup('other', content, messageId: 'msg-1'),
          throwsA(isA<GroupKeyException>()),
        );

        // Подмена шифртекста/nonce/эпохи в контенте отклоняется.
        final tamperedCipher = GroupEncryptedContent(
          epoch: content.epoch,
          keyId: content.keyId,
          nonce: content.nonce,
          ciphertext: base64Encode(_flipBase64Byte(content.ciphertext)),
        );
        await expectLater(
          b.service.decryptTextFromGroup(
            groupId,
            tamperedCipher,
            messageId: 'msg-1',
          ),
          throwsA(isA<GroupKeyException>()),
        );
        final tamperedNonce = GroupEncryptedContent(
          epoch: content.epoch,
          keyId: content.keyId,
          nonce: base64Encode(_flipBase64Byte(content.nonce)),
          ciphertext: content.ciphertext,
        );
        await expectLater(
          b.service.decryptTextFromGroup(
            groupId,
            tamperedNonce,
            messageId: 'msg-1',
          ),
          throwsA(isA<GroupKeyException>()),
        );
        final tamperedEpoch = GroupEncryptedContent(
          epoch: content.epoch + 1,
          keyId: content.keyId,
          nonce: content.nonce,
          ciphertext: content.ciphertext,
        );
        await expectLater(
          b.service.decryptTextFromGroup(
            groupId,
            tamperedEpoch,
            messageId: 'msg-1',
          ),
          throwsA(isA<GroupKeyException>()),
        );
      },
    );

    test(
      'ротация, исключение участника и отсутствие ключа у исключённого',
      () async {
        final groupId = 'grp-rot';
        final initial = await a.service.ensureGroupKey(groupId, <String>[
          b.identity.deviceId,
          c.identity.deviceId,
        ]);
        expect(initial.epoch, 1);
        final key1A = await a.service.unwrapLocalKey(groupId);
        final payload1 = await a.service.buildKeyEnvelopesForRpc(groupId);
        await b.service.handleIncomingGroupKeyEnvelope(payload1);
        await c.service.handleIncomingGroupKeyEnvelope(payload1);
        final oldContent = await a.service.encryptTextForGroup(
          groupId,
          'эпоха 1',
          messageId: 'old-1',
        );

        // Исключаем C: новая эпоха 2 содержит конверты только для A и B,
        // старые конверты эпохи 1 остаются для истории.
        final rotated = await a.service.rotateGroupKey(groupId, <String>[
          b.identity.deviceId,
        ]);
        expect(rotated.epoch, 2);
        expect(rotated.envelopeMemberIds.toSet(), <String>{
          a.identity.deviceId,
          b.identity.deviceId,
        });
        expect(rotated.missingMemberIds, isEmpty);
        expect(rotated.envelopeMemberIds, isNot(contains(c.identity.deviceId)));
        final allRows = await a.db.getChatGroupKeyEnvelopes(groupId);
        expect(allRows.map((row) => row.epoch).toSet(), <int>{1, 2});
        expect(
          allRows
              .where((row) => row.epoch == 1)
              .map((row) => row.memberDeviceId),
          contains(c.identity.deviceId),
        );
        expect(
          allRows
              .where((row) => row.epoch == 2)
              .map((row) => row.memberDeviceId),
          isNot(contains(c.identity.deviceId)),
        );
        final key2A = await a.service.unwrapLocalKey(groupId);
        expect(base64Encode(key2A!), isNot(base64Encode(key1A!)));
        // Старая эпоха всё ещё разворачивается явно.
        final key1Again = await a.service.unwrapKeyFor(
          groupId,
          1,
          a.identity.deviceId,
        );
        expect(base64Encode(key1Again!), base64Encode(key1A));

        final payload2 = await a.service.buildKeyEnvelopesForRpc(groupId);
        expect(payload2['epoch'], 2);
        expect(payload2['envelopes'], hasLength(2));
        final infoB = await b.service.handleIncomingGroupKeyEnvelope(payload2);
        expect(infoB.epoch, 2);
        final key2B = await b.service.unwrapLocalKey(groupId);
        expect(base64Encode(key2B!), base64Encode(key2A));
        // B сохраняет доступ к истории эпохи 1.
        expect(
          base64Encode(
            (await b.service.unwrapKeyFor(groupId, 1, b.identity.deviceId))!,
          ),
          base64Encode(key1A),
        );
        expect(
          await b.service.decryptTextFromGroup(
            groupId,
            oldContent,
            messageId: 'old-1',
          ),
          'эпоха 1',
        );

        // C получает пакет эпохи 2 (там чужие конверты), но своего конверта
        // в новой эпохе нет — ключ не разворачивается и новые сообщения
        // недоступны.
        final infoC = await c.service.handleIncomingGroupKeyEnvelope(payload2);
        expect(infoC.epoch, 2);
        expect(infoC.envelopeMemberIds, isNot(contains(c.identity.deviceId)));
        expect(infoC.missingMemberIds, contains(c.identity.deviceId));
        expect(await c.service.unwrapLocalKey(groupId), isNull);
        expect(
          await c.service.unwrapKeyFor(groupId, 2, c.identity.deviceId),
          isNull,
        );

        final newContent = await a.service.encryptTextForGroup(
          groupId,
          'секрет эпохи 2',
          messageId: 'new-1',
        );
        expect(newContent.epoch, 2);
        expect(
          await b.service.decryptTextFromGroup(
            groupId,
            newContent,
            messageId: 'new-1',
          ),
          'секрет эпохи 2',
        );
        await expectLater(
          c.service.decryptTextFromGroup(
            groupId,
            newContent,
            messageId: 'new-1',
          ),
          throwsA(isA<GroupKeyException>()),
        );

        // addMember/removeMember/revokeMemberDevice ротируют эпоху.
        final added = await a.service.addMember(
          groupId,
          c.identity.deviceId,
          memberIds: <String>[b.identity.deviceId],
        );
        expect(added.epoch, 3);
        expect(added.envelopeMemberIds.toSet(), <String>{
          a.identity.deviceId,
          b.identity.deviceId,
          c.identity.deviceId,
        });
        final removed = await a.service.removeMember(
          groupId,
          c.identity.deviceId,
          memberIds: <String>[b.identity.deviceId, c.identity.deviceId],
        );
        expect(removed.epoch, 4);
        expect(removed.envelopeMemberIds.toSet(), <String>{
          a.identity.deviceId,
          b.identity.deviceId,
        });
        final revoked = await a.service.revokeMemberDevice(
          groupId,
          b.identity.deviceId,
          memberIds: <String>[b.identity.deviceId],
        );
        expect(revoked.epoch, 5);
        expect(revoked.envelopeMemberIds, <String>[a.identity.deviceId]);

        // История эпох доступна для UI/аудита (новые сверху).
        final epochs = await a.service.listGroupKeyEpochs(
          groupId,
          memberIds: <String>[a.identity.deviceId],
        );
        expect(epochs.map((e) => e.epoch).toList(), <int>[5, 4, 3, 2, 1]);
        expect(epochs.first.missingMemberIds, isEmpty);
      },
    );

    test(
      'отсутствие X25519-ключа участника даёт missingMemberIds без конверта',
      () async {
        final dDb = AppDatabase(NativeDatabase.memory());
        final dCrypto = CryptoService(secretStore: InMemorySecretStore());
        final dId = await dCrypto.loadOrCreateIdentity();
        try {
          // D сопряжён, но без X25519-ключа.
          await a.db.upsertPairedDevice(
            name: 'D',
            platform: 'android',
            publicKey: dId.ed25519PublicKeyBase64,
          );
          final info = await a.service.ensureGroupKey('grp-missing', <String>[
            b.identity.deviceId,
            dId.deviceId,
          ]);
          expect(info.epoch, 1);
          expect(info.missingMemberIds, <String>[dId.deviceId]);
          expect(info.isComplete, isFalse);
          expect(info.envelopeMemberIds.toSet(), <String>{
            a.identity.deviceId,
            b.identity.deviceId,
          });
          final rows = await a.db.getChatGroupKeyEnvelopes('grp-missing');
          expect(
            rows.map((row) => row.memberDeviceId),
            isNot(contains(dId.deviceId)),
          );

          final rotated = await a.service.rotateGroupKey(
            'grp-missing',
            <String>[b.identity.deviceId, dId.deviceId],
          );
          expect(rotated.epoch, 2);
          expect(rotated.missingMemberIds, <String>[dId.deviceId]);
          expect(
            rotated.missingMemberIds,
            isNot(contains(b.identity.deviceId)),
          );
        } finally {
          await dDb.close();
        }
      },
    );

    test(
      'подмена подписи, AAD, эпохи, keyId и сохранённого конверта отклоняется',
      () async {
        final groupId = 'grp-tamper';
        await a.service.ensureGroupKey(groupId, <String>[
          b.identity.deviceId,
          c.identity.deviceId,
        ]);
        final payload = await a.service.buildKeyEnvelopesForRpc(groupId);

        Map<String, dynamic> clonePayload() =>
            Map<String, dynamic>.from(jsonDecode(jsonEncode(payload)) as Map);

        // Подмена подписи.
        final badSig = clonePayload();
        final sigEnvelopes = List<Map<String, dynamic>>.from(
          (badSig['envelopes'] as List).map(
            (item) => Map<String, dynamic>.from(item as Map),
          ),
        );
        sigEnvelopes[0]['signature'] = base64Encode(
          _flipBase64Byte(sigEnvelopes[0]['signature'] as String),
        );
        badSig['envelopes'] = sigEnvelopes;
        await expectLater(
          c.service.handleIncomingGroupKeyEnvelope(badSig),
          throwsA(isA<GroupKeyException>()),
        );

        // Подмена шифртекста без новой подписи.
        final badCipher = clonePayload();
        final cipherEnvelopes = List<Map<String, dynamic>>.from(
          (badCipher['envelopes'] as List).map(
            (item) => Map<String, dynamic>.from(item as Map),
          ),
        );
        cipherEnvelopes[0]['ciphertext'] = base64Encode(
          _flipBase64Byte(cipherEnvelopes[0]['ciphertext'] as String),
        );
        badCipher['envelopes'] = cipherEnvelopes;
        await expectLater(
          c.service.handleIncomingGroupKeyEnvelope(badCipher),
          throwsA(isA<GroupKeyException>()),
        );

        // Подмена эпохи.
        final badEpoch = clonePayload();
        final epochEnvelopes = List<Map<String, dynamic>>.from(
          (badEpoch['envelopes'] as List).map(
            (item) => Map<String, dynamic>.from(item as Map),
          ),
        );
        epochEnvelopes[0]['epoch'] = 99;
        badEpoch['envelopes'] = epochEnvelopes;
        await expectLater(
          c.service.handleIncomingGroupKeyEnvelope(badEpoch),
          throwsA(isA<GroupKeyException>()),
        );

        // Неизвестный/подменённый keyId (создатель).
        final badKeyId = clonePayload();
        final keyIdEnvelopes = List<Map<String, dynamic>>.from(
          (badKeyId['envelopes'] as List).map(
            (item) => Map<String, dynamic>.from(item as Map),
          ),
        );
        keyIdEnvelopes[0]['keyId'] = '${a.identity.deviceId}:1:deadbeef';
        badKeyId['envelopes'] = keyIdEnvelopes;
        await expectLater(
          c.service.handleIncomingGroupKeyEnvelope(badKeyId),
          throwsA(isA<GroupKeyException>()),
        );

        // Подмена AAD (groupId в конверте) — подпись не сходится.
        final badGroup = clonePayload();
        final groupEnvelopes = List<Map<String, dynamic>>.from(
          (badGroup['envelopes'] as List).map(
            (item) => Map<String, dynamic>.from(item as Map),
          ),
        );
        groupEnvelopes[0]['groupId'] = 'other-group';
        badGroup['envelopes'] = groupEnvelopes;
        await expectLater(
          c.service.handleIncomingGroupKeyEnvelope(badGroup),
          throwsA(isA<GroupKeyException>()),
        );

        // Подмена сохранённого локального конверта в БД: unwrapLocalKey
        // обязан проверить подпись/AAD и бросить ошибку.
        await a.service.ensureGroupKey('grp-db-tamper', <String>[
          b.identity.deviceId,
        ]);
        final rows = await a.db.getChatGroupKeyEnvelopes('grp-db-tamper');
        final local = rows.firstWhere(
          (row) => row.memberDeviceId == a.identity.deviceId,
        );
        final flippedNonce = base64Encode(_flipBase64Byte(local.nonce));
        await a.db.upsertChatGroupKeyEnvelope(
          ChatGroupKeyEnvelopesCompanion.insert(
            groupId: local.groupId,
            epoch: local.epoch,
            keyId: local.keyId,
            memberDeviceId: local.memberDeviceId,
            x25519PublicKey: Value(local.x25519PublicKey),
            ephemeralPublicKey: Value(local.ephemeralPublicKey),
            nonce: Value(flippedNonce),
            ciphertext: local.ciphertext,
            signature: Value(local.signature),
            createdAt: local.createdAt,
          ),
        );
        await expectLater(
          a.service.unwrapLocalKey('grp-db-tamper'),
          throwsA(isA<GroupKeyException>()),
        );
      },
    );

    test(
      'конфликт конвертов и повреждённый формат контента отклоняются',
      () async {
        final groupId = 'grp-conflict';
        await a.service.ensureGroupKey(groupId, <String>[b.identity.deviceId]);
        final payload = await a.service.buildKeyEnvelopesForRpc(groupId);
        await c.service.handleIncomingGroupKeyEnvelope(payload);

        // Повторный идемпотентный импорт того же пакета разрешён.
        final repeat = await c.service.handleIncomingGroupKeyEnvelope(payload);
        expect(repeat.epoch, 1);

        // Тот же (groupId, epoch, memberDeviceId) с другим валидно подписанным
        // конвертом — конфликт.
        final envelopes = List<Map<String, dynamic>>.from(
          (payload['envelopes'] as List).map(
            (item) => Map<String, dynamic>.from(item as Map),
          ),
        );
        final target = envelopes.firstWhere(
          (item) => item['memberDeviceId'] == b.identity.deviceId,
        );
        final ephemeral = await a.crypto.generateEphemeralX25519();
        final ephemeralPub = await a.crypto.x25519PublicKeyOf(ephemeral);
        final recipientPub = base64Decode(target['x25519PublicKey'] as String);
        final nonce = a.crypto.randomBytes(12);
        final shared = await a.crypto.computeSharedSecret(
          localKeyPair: ephemeral,
          remotePublicKey: recipientPub,
        );
        // Используем сервис для получения обёртки нельзя (приватный метод),
        // поэтому меняем только nonce и подписываем валидной подписью A:
        // содержимое конверта станет другим при корректной подписи, но
        // расшифровать его как локальный C не требуется (member B).
        final mutated = Map<String, dynamic>.from(target);
        mutated['ephemeralPublicKey'] = base64Encode(ephemeralPub);
        mutated['nonce'] = base64Encode(nonce);
        // shared не используется: ciphertext останется старым, подпись
        // пересчитаем — проверка подписи пройдёт, а конфликт обнаружится.
        shared.fillRange(0, shared.length, 0);
        final canonical =
            '${mutated['groupId']}|${mutated['epoch']}|${mutated['keyId']}|'
            '${mutated['memberDeviceId']}|${mutated['ephemeralPublicKey']}|'
            '${mutated['nonce']}|${mutated['ciphertext']}';
        final sig = await a.crypto.sign(utf8.encode(canonical));
        mutated['signature'] = base64Encode(sig);
        final conflicting = <String, dynamic>{
          'groupId': groupId,
          'epoch': 1,
          'keyId': payload['keyId'],
          'envelopes': <Map<String, dynamic>>[
            ...envelopes.where(
              (item) => item['memberDeviceId'] != b.identity.deviceId,
            ),
            mutated,
          ],
        };
        await expectLater(
          c.service.handleIncomingGroupKeyEnvelope(conflicting),
          throwsA(isA<GroupKeyException>()),
        );

        // Повреждённый контент группы.
        expect(
          () => GroupEncryptedContent.decode('not-base64!!!'),
          throwsA(isA<GroupKeyException>()),
        );
        expect(
          () => GroupEncryptedContent.decode(
            base64Encode(utf8.encode(jsonEncode(<String, dynamic>{'v': 1}))),
          ),
          throwsA(isA<GroupKeyException>()),
        );
      },
    );
  });

  group(
    'GroupKeyService + LanChatService: шифрованные групповые сообщения',
    () {
      test(
        'sendEncryptedGroupMessage шифрует wire и расшифровывает при приёме',
        () async {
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
          LanChatService? chatA;
          LanChatService? chatB;
          try {
            await dbA.upsertPairedDevice(
              name: 'Phone',
              platform: 'android',
              publicKey: idB.ed25519PublicKeyBase64,
              x25519PublicKey: idB.x25519PublicKeyBase64,
              lastIp: '127.0.0.1',
              port: port,
            );
            await dbB.upsertPairedDevice(
              name: 'PC',
              platform: 'windows',
              publicKey: idA.ed25519PublicKeyBase64,
              x25519PublicKey: idA.x25519PublicKeyBase64,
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
            serverConn = await serverConnFuture.timeout(
              const Duration(seconds: 5),
            );

            chatA = LanChatService(db: dbA, localName: 'PC', crypto: cryptoA);
            chatB = LanChatService(
              db: dbB,
              localName: 'Phone',
              crypto: cryptoB,
            );
            chatA.setActiveConnection(clientConn);
            chatB.setActiveConnection(serverConn);
            Map<String, dynamic>? capturedWire;
            serverConn.registerMethodHandler('chat_push', (params) async {
              capturedWire = Map<String, dynamic>.from(params);
              final message = await chatB!.handleIncomingPush(
                serverConn!,
                params,
              );
              return <String, dynamic>{'ok': true, 'id': message.id};
            });

            final group = await chatA.createGroup(
              name: 'Секретная группа',
              memberIds: <String>[idB.deviceId],
              memberNames: <String, String>{idB.deviceId: 'Phone'},
            );
            final keyInfo = await chatA.ensureGroupKey(
              group.id,
              group.memberIds,
            );
            expect(keyInfo.epoch, 1);
            final payload = await chatA.buildKeyEnvelopesForRpc(group.id);
            final infoB = await chatB.handleIncomingGroupKeyEnvelope(
              serverConn,
              payload,
            );
            expect(infoB.epoch, 1);

            final sent = await chatA.sendEncryptedGroupMessage(
              'Секретный текст',
              groupId: group.id,
            );
            expect(sent.kind, 'group_encrypted');
            expect(sent.body, 'Секретный текст');
            expect(sent.status, 'sent');
            expect(capturedWire, isNotNull);
            expect(capturedWire!['kind'], 'group_encrypted');
            expect(capturedWire!['body'], isNot(contains('Секретный текст')));
            final wireContent = GroupEncryptedContent.decode(
              capturedWire!['body'] as String,
            );
            expect(wireContent.epoch, 1);

            final received = await dbB.getChatMessage(sent.id);
            expect(received, isNotNull);
            expect(received!.body, 'Секретный текст');
            expect(received.kind, 'group_encrypted');
            expect(received.groupId, group.id);
            expect((await dbB.getChatMessagesForGroup(group.id)), hasLength(1));

            // Подмена шифртекста на wire → приём отклоняется.
            final tampered = Map<String, dynamic>.from(capturedWire!);
            tampered['id'] = 'msg-tampered';
            final content = GroupEncryptedContent.decode(
              tampered['body'] as String,
            );
            final tamperedContent = GroupEncryptedContent(
              epoch: content.epoch,
              keyId: content.keyId,
              nonce: content.nonce,
              ciphertext: base64Encode(_flipBase64Byte(content.ciphertext)),
            );
            tampered['body'] = tamperedContent.encode();
            await expectLater(
              chatB.handleIncomingPush(serverConn, tampered),
              throwsA(isA<ChatException>()),
            );
          } finally {
            await chatA?.dispose();
            await chatB?.dispose();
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
        },
      );
    },
  );
}
