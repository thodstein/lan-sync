/// Шифрованные групповые ключи LAN-чата (Chat 3.0).
///
/// Для каждой эпохи группового чата генерируется случайный 32-байтовый ключ
/// AES-256-GCM. Ключ оборачивается отдельно для каждого участника:
/// эфемерная пара X25519 + статический публичный ключ X25519 участника,
/// HKDF-SHA256 (salt = nonce, info = `lansync-group-key-v1:<groupId>:<epoch>`)
/// и AES-256-GCM с AAD `<groupId>|<epoch>|<memberDeviceId>`.
/// Конверт подписан Ed25519 ключом создателя; открытый групповой ключ в БД
/// не хранится — только конверты в [ChatGroupKeyEnvelopes].
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:drift/drift.dart' show Value;

import '../../core/crypto/crypto_service.dart';
import '../../core/database/app_database.dart';

/// Ошибка сервиса групповых ключей.
class GroupKeyException implements Exception {
  const GroupKeyException(this.message);

  final String message;

  @override
  String toString() => 'GroupKeyException: $message';
}

/// Состояние ключей группы: текущая эпоха, участники с конвертами и
/// участники, для которых не удалось найти публичный ключ X25519.
class GroupKeyInfo {
  const GroupKeyInfo({
    required this.groupId,
    required this.epoch,
    required this.keyId,
    required this.createdAt,
    required this.envelopeMemberIds,
    required this.missingMemberIds,
  });

  final String groupId;
  final int epoch;
  final String keyId;
  final DateTime? createdAt;

  /// Устройства, для которых в этой эпохе есть конверт ключа.
  final List<String> envelopeMemberIds;

  /// Устройства из состава группы, для которых конверт не создан
  /// (нет X25519-ключа в PairedDevices или устройство отозвано).
  final List<String> missingMemberIds;

  bool get isComplete => missingMemberIds.isEmpty;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'groupId': groupId,
    'epoch': epoch,
    'keyId': keyId,
    'createdAtMs': createdAt?.toUtc().millisecondsSinceEpoch,
    'envelopeMemberIds': envelopeMemberIds,
    'missingMemberIds': missingMemberIds,
  };
}

/// Зашифрованное групповое сообщение (AES-256-GCM под ключом эпохи).
///
/// AAD: `<groupId>|<epoch>|<messageId>`. Поле `ciphertext` содержит
/// base64(`ciphertext || mac`), `nonce` — base64(12 байт).
class GroupEncryptedContent {
  const GroupEncryptedContent({
    required this.epoch,
    required this.keyId,
    required this.nonce,
    required this.ciphertext,
  });

  static const int formatVersion = 1;
  static const int maxCiphertextBytes = 8 * 1024 * 1024;

  final int epoch;
  final String keyId;
  final String nonce;
  final String ciphertext;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'v': formatVersion,
    'epoch': epoch,
    'keyId': keyId,
    'nonce': nonce,
    'ciphertext': ciphertext,
  };

  /// Компактное представление для тела сообщения/RPC (base64 от JSON).
  String encode() => base64Encode(utf8.encode(jsonEncode(toJson())));

  static GroupEncryptedContent decode(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty || trimmed.length > maxCiphertextBytes * 2) {
      throw const GroupKeyException(
        'Некорректный зашифрованный контент группы',
      );
    }
    try {
      final decoded = jsonDecode(utf8.decode(base64Decode(trimmed)));
      if (decoded is! Map) {
        throw const FormatException('not a map');
      }
      return GroupEncryptedContent.fromJson(Map<String, dynamic>.from(decoded));
    } on GroupKeyException {
      rethrow;
    } catch (_) {
      throw const GroupKeyException(
        'Некорректный зашифрованный контент группы',
      );
    }
  }

  factory GroupEncryptedContent.fromJson(Map<String, dynamic> json) {
    final version = json['v'];
    if (version != null && version != formatVersion) {
      throw const GroupKeyException('Неподдерживаемая версия контента группы');
    }
    final epochRaw = json['epoch'];
    final epoch = epochRaw is num ? epochRaw.toInt() : -1;
    if (epoch <= 0) {
      throw const GroupKeyException('Некорректная эпоха ключа группы');
    }
    final keyId = '${json['keyId'] ?? ''}'.trim();
    final nonce = '${json['nonce'] ?? ''}'.trim();
    final ciphertext = '${json['ciphertext'] ?? ''}'.trim();
    if (keyId.length > 256 ||
        nonce.isEmpty ||
        nonce.length > 64 ||
        ciphertext.isEmpty ||
        ciphertext.length > maxCiphertextBytes * 2) {
      throw const GroupKeyException(
        'Некорректный зашифрованный контент группы',
      );
    }
    try {
      final nonceBytes = base64Decode(nonce);
      final cipherBytes = base64Decode(ciphertext);
      if (nonceBytes.length != 12 || cipherBytes.length < 16) {
        throw const GroupKeyException(
          'Некорректный зашифрованный контент группы',
        );
      }
    } on GroupKeyException {
      rethrow;
    } catch (_) {
      throw const GroupKeyException(
        'Некорректный зашифрованный контент группы',
      );
    }
    return GroupEncryptedContent(
      epoch: epoch,
      keyId: keyId,
      nonce: nonce,
      ciphertext: ciphertext,
    );
  }
}

/// Сервис управления шифрованными групповыми ключами.
class GroupKeyService {
  GroupKeyService({
    required AppDatabase db,
    required CryptoService crypto,
    DateTime Function()? clock,
  }) : _db = db,
       _crypto = crypto,
       _clock = clock ?? DateTime.now;

  /// Префикс info для HKDF при оборачивании ключа.
  static const String hkdfInfoPrefix = 'lansync-group-key-v1';

  /// Максимальное число конвертов в одном RPC-пакете.
  static const int maxEnvelopesPerPayload = 256;

  /// Максимальное число конвертов в одном RPC-пакете (алиас).
  static const int maxEnvelopeCount = maxEnvelopesPerPayload;

  static final RegExp _keyPartPattern = RegExp(r'^[A-Za-z0-9_.:-]+$');

  final AppDatabase _db;
  final CryptoService _crypto;
  final DateTime Function() _clock;
  DeviceIdentity? _cachedIdentity;

  Future<DeviceIdentity> _identity() async {
    final cached = _cachedIdentity;
    if (cached != null) {
      return cached;
    }
    final loaded = await _crypto.identity;
    _cachedIdentity = loaded;
    return loaded;
  }

  String _normalizeGroupId(String groupId) {
    final value = groupId.trim();
    if (value.isEmpty || value.length > 256) {
      throw const GroupKeyException('Некорректный идентификатор группы');
    }
    return value;
  }

  List<String> _uniqueMembers(Iterable<String> memberIds) {
    final result = <String>[];
    for (final raw in memberIds) {
      final id = raw.trim();
      if (id.isNotEmpty && id.length <= 256 && !result.contains(id)) {
        result.add(id);
      }
    }
    return result;
  }

  String _canonicalEnvelopePayload({
    required String groupId,
    required int epoch,
    required String keyId,
    required String memberDeviceId,
    required String ephemeralPublicKey,
    required String nonce,
    required String ciphertext,
  }) {
    return '$groupId|$epoch|$keyId|$memberDeviceId|'
        '$ephemeralPublicKey|$nonce|$ciphertext';
  }

  String _wrapAad(String groupId, int epoch, String memberDeviceId) =>
      '$groupId|$epoch|$memberDeviceId';

  String _messageAad(String groupId, int epoch, String messageId) =>
      '$groupId|$epoch|$messageId';

  String _creatorFromKeyId(String keyId) {
    final index = keyId.indexOf(':');
    if (index <= 0) {
      return '';
    }
    return keyId.substring(0, index).trim();
  }

  String _keyIdFor(DeviceIdentity identity, int epoch) {
    return '${identity.deviceId}:$epoch:${_crypto.randomHex(6)}';
  }

  Future<Uint8List?> _pairedDeviceIdBytes(PairedDevice device) async {
    final publicKey = device.publicKey.trim();
    if (publicKey.isEmpty) {
      return null;
    }
    try {
      final bytes = base64Decode(publicKey);
      if (bytes.length != 32) {
        return null;
      }
      return Uint8List.fromList(bytes);
    } catch (_) {
      return null;
    }
  }

  Future<String> _pairedDeviceId(PairedDevice device) async {
    final bytes = await _pairedDeviceIdBytes(device);
    if (bytes == null) {
      return device.keyId.trim();
    }
    return CryptoService.deviceIdFromPublicKey(bytes);
  }

  Future<PairedDevice?> _findPairedDevice(String deviceId) async {
    final rows = await _db.getPairedDevices();
    for (final row in rows) {
      final id = await _pairedDeviceId(row);
      if (id == deviceId) {
        return row;
      }
    }
    return null;
  }

  Future<Uint8List?> _recipientX25519({
    required String memberDeviceId,
    required DeviceIdentity identity,
  }) async {
    if (memberDeviceId == identity.deviceId) {
      return Uint8List.fromList(identity.x25519PublicKey);
    }
    final device = await _findPairedDevice(memberDeviceId);
    if (device == null || device.revokedAt != null) {
      return null;
    }
    final raw = device.x25519PublicKey.trim();
    if (raw.isEmpty) {
      return null;
    }
    try {
      final bytes = base64Decode(raw);
      if (bytes.length != 32) {
        return null;
      }
      return Uint8List.fromList(bytes);
    } catch (_) {
      return null;
    }
  }

  Future<Uint8List> _signerPublicKey(
    String keyId,
    DeviceIdentity identity,
  ) async {
    final creator = _creatorFromKeyId(keyId);
    if (creator.isEmpty) {
      throw const GroupKeyException('Некорректный идентификатор ключа группы');
    }
    if (creator == identity.deviceId) {
      return Uint8List.fromList(identity.ed25519PublicKey);
    }
    final device = await _findPairedDevice(creator);
    if (device == null) {
      throw const GroupKeyException(
        'Не найден ключ подписи создателя ключа группы',
      );
    }
    final bytes = await _pairedDeviceIdBytes(device);
    if (bytes == null) {
      throw const GroupKeyException(
        'Не найден ключ подписи создателя ключа группы',
      );
    }
    return bytes;
  }

  Future<Uint8List> _deriveWrappingKey({
    required Uint8List sharedSecret,
    required List<int> nonce,
    required String groupId,
    required int epoch,
  }) async {
    final hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
    final derived = await hkdf.deriveKey(
      secretKey: SecretKey(sharedSecret),
      nonce: nonce,
      info: utf8.encode('$hkdfInfoPrefix:$groupId:$epoch'),
    );
    return Uint8List.fromList(derived.bytes);
  }

  Future<List<ChatGroupKeyEnvelopeRow>> _createEpoch({
    required String groupId,
    required int epoch,
    required Iterable<String> memberIds,
  }) async {
    final identity = await _identity();
    final members = _uniqueMembers(<String>[...memberIds, identity.deviceId]);
    if (members.isEmpty) {
      throw const GroupKeyException('Нет участников для ключа группы');
    }
    final groupKey = _crypto.randomBytes(32);
    final keyId = _keyIdFor(identity, epoch);
    final now = _clock().toUtc();
    final rows = <ChatGroupKeyEnvelopeRow>[];
    try {
      for (final memberId in members) {
        final recipient = await _recipientX25519(
          memberDeviceId: memberId,
          identity: identity,
        );
        if (recipient == null) {
          continue;
        }
        SimpleKeyPair? ephemeralPair;
        Uint8List? shared;
        Uint8List? wrappingKey;
        try {
          ephemeralPair = await _crypto.generateEphemeralX25519();
          final ephemeralPublic = await _crypto.x25519PublicKeyOf(
            ephemeralPair,
          );
          final nonce = _crypto.randomBytes(12);
          shared = await _crypto.computeSharedSecret(
            localKeyPair: ephemeralPair,
            remotePublicKey: recipient,
          );
          wrappingKey = await _deriveWrappingKey(
            sharedSecret: shared,
            nonce: nonce,
            groupId: groupId,
            epoch: epoch,
          );
          final encrypted = await _crypto.encryptBytes(
            groupKey,
            wrappingKey,
            nonce: nonce,
            aad: utf8.encode(_wrapAad(groupId, epoch, memberId)),
          );
          // encryptBytes возвращает nonce (12) || ciphertext || mac (16).
          final ciphertext = encrypted.sublist(12);
          final ephemeralPublicKeyB64 = base64Encode(ephemeralPublic);
          final nonceB64 = base64Encode(nonce);
          final ciphertextB64 = base64Encode(ciphertext);
          final payload = _canonicalEnvelopePayload(
            groupId: groupId,
            epoch: epoch,
            keyId: keyId,
            memberDeviceId: memberId,
            ephemeralPublicKey: ephemeralPublicKeyB64,
            nonce: nonceB64,
            ciphertext: ciphertextB64,
          );
          final signature = await _crypto.sign(utf8.encode(payload));
          rows.add(
            ChatGroupKeyEnvelopeRow(
              groupId: groupId,
              epoch: epoch,
              keyId: keyId,
              memberDeviceId: memberId,
              x25519PublicKey: base64Encode(recipient),
              ephemeralPublicKey: ephemeralPublicKeyB64,
              nonce: nonceB64,
              ciphertext: ciphertextB64,
              signature: base64Encode(signature),
              createdAt: now,
            ),
          );
        } catch (_) {
          // Некорректный/непригодный ключ участника — пропускаем его,
          // статус missingMemberIds вернётся вызывающему.
        } finally {
          if (wrappingKey != null) {
            wrappingKey.fillRange(0, wrappingKey.length, 0);
          }
          if (shared != null) {
            shared.fillRange(0, shared.length, 0);
          }
          ephemeralPair = null;
        }
      }
      if (rows.isEmpty) {
        throw const GroupKeyException('Не удалось создать ключ группы');
      }
      for (final row in rows) {
        await _db.upsertChatGroupKeyEnvelope(
          ChatGroupKeyEnvelopesCompanion.insert(
            groupId: row.groupId,
            epoch: row.epoch,
            keyId: row.keyId,
            memberDeviceId: row.memberDeviceId,
            x25519PublicKey: Value(row.x25519PublicKey),
            ephemeralPublicKey: Value(row.ephemeralPublicKey),
            nonce: Value(row.nonce),
            ciphertext: row.ciphertext,
            signature: Value(row.signature),
            createdAt: row.createdAt,
          ),
        );
      }
      return rows;
    } finally {
      groupKey.fillRange(0, groupKey.length, 0);
    }
  }

  Future<GroupKeyInfo> _infoForEpoch({
    required String groupId,
    required int epoch,
    required List<ChatGroupKeyEnvelopeRow> allRows,
    required Iterable<String> expectedMemberIds,
    required bool computeMissing,
  }) async {
    final identity = await _identity();
    final epochRows = allRows
        .where((row) => row.epoch == epoch)
        .toList(growable: false);
    final present = <String>[];
    for (final row in epochRows) {
      if (!present.contains(row.memberDeviceId)) {
        present.add(row.memberDeviceId);
      }
    }
    final missing = <String>[];
    if (computeMissing) {
      final expected = _uniqueMembers(<String>[
        ...expectedMemberIds,
        identity.deviceId,
      ]);
      for (final id in expected) {
        if (!present.contains(id)) {
          missing.add(id);
        }
      }
    }
    final createdAt = epochRows.isEmpty ? null : epochRows.first.createdAt;
    return GroupKeyInfo(
      groupId: groupId,
      epoch: epoch,
      keyId: epochRows.isEmpty ? '' : epochRows.first.keyId,
      createdAt: createdAt?.toUtc(),
      envelopeMemberIds: List<String>.unmodifiable(present),
      missingMemberIds: List<String>.unmodifiable(missing),
    );
  }

  /// Создаёт ключ эпохи 1, если у группы ещё нет конвертов; иначе возвращает
  /// информацию о последней существующей эпохе (с недостающими участниками).
  Future<GroupKeyInfo> ensureGroupKey(
    String groupId,
    Iterable<String> memberIds,
  ) async {
    final group = _normalizeGroupId(groupId);
    final members = _uniqueMembers(memberIds);
    final rows = await _db.getChatGroupKeyEnvelopes(group);
    if (rows.isNotEmpty) {
      final latest = rows
          .map((row) => row.epoch)
          .reduce((a, b) => a > b ? a : b);
      return _infoForEpoch(
        groupId: group,
        epoch: latest,
        allRows: rows,
        expectedMemberIds: members,
        computeMissing: true,
      );
    }
    await _createEpoch(groupId: group, epoch: 1, memberIds: members);
    final created = await _db.getChatGroupKeyEnvelopes(group, epoch: 1);
    return _infoForEpoch(
      groupId: group,
      epoch: 1,
      allRows: created,
      expectedMemberIds: members,
      computeMissing: true,
    );
  }

  /// Создаёт новую эпоху ключа (следующий номер) для переданного состава.
  /// Старые конверты остаются в БД для расшифровки истории.
  Future<GroupKeyInfo> rotateGroupKey(
    String groupId,
    Iterable<String> memberIds,
  ) async {
    final group = _normalizeGroupId(groupId);
    final members = _uniqueMembers(memberIds);
    final epoch = await _db.nextChatGroupKeyEpoch(group);
    await _createEpoch(groupId: group, epoch: epoch, memberIds: members);
    final rows = await _db.getChatGroupKeyEnvelopes(group, epoch: epoch);
    return _infoForEpoch(
      groupId: group,
      epoch: epoch,
      allRows: rows,
      expectedMemberIds: members,
      computeMissing: true,
    );
  }

  /// Добавляет участника и ротирует ключ (новая эпоха для нового состава).
  Future<GroupKeyInfo> addMember(
    String groupId,
    String memberDeviceId, {
    required Iterable<String> memberIds,
  }) async {
    final member = memberDeviceId.trim();
    if (member.isEmpty) {
      throw const GroupKeyException('Некорректный идентификатор участника');
    }
    return rotateGroupKey(groupId, <String>[...memberIds, member]);
  }

  /// Исключает участника и ротирует ключ: его ключ не оборачивается в новую
  /// эпоху, старые конверты остаются для истории.
  Future<GroupKeyInfo> removeMember(
    String groupId,
    String memberDeviceId, {
    required Iterable<String> memberIds,
  }) async {
    final member = memberDeviceId.trim();
    final remaining = _uniqueMembers(memberIds)
        .where((id) => id != member)
        .toList(growable: false);
    return rotateGroupKey(groupId, remaining);
  }

  /// Отзывает устройство из группы: ротирует ключ без его конверта.
  Future<GroupKeyInfo> revokeMemberDevice(
    String groupId,
    String memberDeviceId, {
    required Iterable<String> memberIds,
  }) {
    return removeMember(groupId, memberDeviceId, memberIds: memberIds);
  }

  /// Есть ли у группы сохранённые конверты ключей.
  Future<bool> hasGroupKeys(String groupId) async {
    final group = groupId.trim();
    if (group.isEmpty) {
      return false;
    }
    return (await _db.getChatGroupKeyEnvelopes(group)).isNotEmpty;
  }

  /// Удаляет все конверты группы (при выходе/удалении группы).
  Future<void> clearGroupKeys(String groupId) async {
    final group = groupId.trim();
    if (group.isEmpty) {
      return;
    }
    await _db.deleteChatGroupKeyEnvelopes(group);
  }

  /// Расшифровывает и проверяет один конверт с помощью приватного X25519
  /// локального устройства. Бросает [GroupKeyException] при подмене подписи,
  /// AAD, nonce, эпохи или адресата.
  Future<Uint8List> _unwrapEnvelope(
    ChatGroupKeyEnvelopeRow row,
    DeviceIdentity identity,
  ) async {
    await _verifyEnvelope(row, identity);
    if (row.memberDeviceId != identity.deviceId) {
      throw const GroupKeyException(
        'Конверт ключа адресован другому устройству',
      );
    }
    final expectedPublic = base64Encode(identity.x25519PublicKey);
    if (row.x25519PublicKey.trim() != expectedPublic) {
      throw const GroupKeyException(
        'Публичный ключ конверта не совпадает с ключом устройства',
      );
    }
    final ephemeralPublic = _decodeB64(row.ephemeralPublicKey, 32);
    final nonce = _decodeB64(row.nonce, 12);
    final ciphertext = _decodeB64(row.ciphertext, null);
    if (ciphertext.length < 16 || ciphertext.length > 4096) {
      throw const GroupKeyException('Повреждён конверт ключа группы');
    }
    Uint8List? shared;
    Uint8List? wrappingKey;
    try {
      shared = await _crypto.computeSharedSecret(
        localKeyPair: identity.x25519KeyPair,
        remotePublicKey: ephemeralPublic,
      );
      wrappingKey = await _deriveWrappingKey(
        sharedSecret: shared,
        nonce: nonce,
        groupId: row.groupId,
        epoch: row.epoch,
      );
      final combined = Uint8List(nonce.length + ciphertext.length)
        ..setRange(0, nonce.length, nonce)
        ..setRange(nonce.length, nonce.length + ciphertext.length, ciphertext);
      final key = await _crypto.decryptBytes(
        combined,
        wrappingKey,
        aad: utf8.encode(_wrapAad(row.groupId, row.epoch, row.memberDeviceId)),
      );
      if (key.length != 32) {
        throw const GroupKeyException('Некорректная длина ключа группы');
      }
      return Uint8List.fromList(key);
    } on GroupKeyException {
      rethrow;
    } catch (_) {
      throw const GroupKeyException(
        'Не удалось развернуть ключ группы (повреждён конверт или AAD)',
      );
    } finally {
      if (wrappingKey != null) {
        wrappingKey.fillRange(0, wrappingKey.length, 0);
      }
      if (shared != null) {
        shared.fillRange(0, shared.length, 0);
      }
    }
  }

  Future<void> _verifyEnvelope(
    ChatGroupKeyEnvelopeRow row,
    DeviceIdentity identity,
  ) async {
    if (row.groupId.trim().isEmpty ||
        row.groupId.length > 256 ||
        row.epoch <= 0 ||
        row.keyId.trim().isEmpty ||
        row.keyId.length > 256 ||
        row.memberDeviceId.trim().isEmpty ||
        row.memberDeviceId.length > 256 ||
        !_keyPartPattern.hasMatch(row.keyId)) {
      throw const GroupKeyException('Повреждён конверт ключа группы');
    }
    _decodeB64(row.x25519PublicKey, 32);
    _decodeB64(row.ephemeralPublicKey, 32);
    _decodeB64(row.nonce, 12);
    final ciphertext = _decodeB64(row.ciphertext, null);
    if (ciphertext.length < 16 || ciphertext.length > 4096) {
      throw const GroupKeyException('Повреждён конверт ключа группы');
    }
    final signature = _decodeB64(row.signature, 64);
    final signerKey = await _signerPublicKey(row.keyId, identity);
    final payload = utf8.encode(
      _canonicalEnvelopePayload(
        groupId: row.groupId,
        epoch: row.epoch,
        keyId: row.keyId,
        memberDeviceId: row.memberDeviceId,
        ephemeralPublicKey: row.ephemeralPublicKey,
        nonce: row.nonce,
        ciphertext: row.ciphertext,
      ),
    );
    final valid = await _crypto.verifySignature(
      message: payload,
      signature: signature,
      publicKey: signerKey,
    );
    if (!valid) {
      throw const GroupKeyException('Неверная подпись конверта ключа группы');
    }
  }

  Uint8List _decodeB64(String raw, int? expectedLength) {
    final value = raw.trim();
    if (value.isEmpty) {
      throw const GroupKeyException('Повреждён конверт ключа группы');
    }
    try {
      final bytes = base64Decode(value);
      if (expectedLength != null && bytes.length != expectedLength) {
        throw const GroupKeyException('Повреждён конверт ключа группы');
      }
      return Uint8List.fromList(bytes);
    } on GroupKeyException {
      rethrow;
    } catch (_) {
      throw const GroupKeyException('Повреждён конверт ключа группы');
    }
  }

  /// Разворачивает локальный ключ последней эпохи группы. Если конверта для
  /// локального устройства в последней эпохе нет (например, устройство
  /// исключено) — возвращает `null`. При подмене конверта бросает
  /// [GroupKeyException].
  Future<Uint8List?> unwrapLocalKey(String groupId) async {
    final group = _normalizeGroupId(groupId);
    final identity = await _identity();
    final rows = await _db.getChatGroupKeyEnvelopes(group);
    if (rows.isEmpty) {
      return null;
    }
    final latest = rows.map((row) => row.epoch).reduce((a, b) => a > b ? a : b);
    ChatGroupKeyEnvelopeRow? localRow;
    for (final row in rows) {
      if (row.epoch == latest && row.memberDeviceId == identity.deviceId) {
        localRow = row;
        break;
      }
    }
    if (localRow == null) {
      return null;
    }
    return _unwrapEnvelope(localRow, identity);
  }

  /// Разворачивает ключ конкретной эпохи для локального устройства
  /// ([memberDeviceId] должен совпадать с deviceId этого устройства). Для
  /// чужого устройства без приватного ключа возвращает `null`.
  Future<Uint8List?> unwrapKeyFor(
    String groupId,
    int epoch,
    String memberDeviceId,
  ) async {
    final group = _normalizeGroupId(groupId);
    if (epoch <= 0) {
      throw const GroupKeyException('Некорректная эпоха ключа группы');
    }
    final identity = await _identity();
    if (memberDeviceId.trim() != identity.deviceId) {
      return null;
    }
    final rows = await _db.getChatGroupKeyEnvelopes(group, epoch: epoch);
    for (final row in rows) {
      if (row.memberDeviceId == identity.deviceId) {
        return _unwrapEnvelope(row, identity);
      }
    }
    return null;
  }

  Future<ChatGroupKeyEnvelopeRow?> _localEnvelopeForEpoch(
    String groupId,
    int epoch,
    DeviceIdentity identity,
  ) async {
    final rows = await _db.getChatGroupKeyEnvelopes(groupId, epoch: epoch);
    for (final row in rows) {
      if (row.memberDeviceId == identity.deviceId) {
        return row;
      }
    }
    return null;
  }

  /// Шифрует байты групповым ключом ([epoch] — конкретная эпоха; по
  /// умолчанию последняя). AAD: `<groupId>|<epoch>|<messageId>`.
  Future<GroupEncryptedContent> encryptForGroup(
    String groupId,
    List<int> plaintext, {
    required String messageId,
  }) {
    return encryptForGroupEpoch(groupId, plaintext, messageId: messageId);
  }

  /// Шифрует байты групповым ключом указанной эпохи (или последней).
  Future<GroupEncryptedContent> encryptForGroupEpoch(
    String groupId,
    List<int> plaintext, {
    required String messageId,
    int? epoch,
  }) async {
    final group = _normalizeGroupId(groupId);
    final msg = messageId.trim();
    if (msg.isEmpty || msg.length > 512) {
      throw const GroupKeyException('Некорректный идентификатор сообщения');
    }
    final identity = await _identity();
    final rows = await _db.getChatGroupKeyEnvelopes(group);
    if (rows.isEmpty) {
      throw const GroupKeyException('Ключ группы не создан');
    }
    final selectedEpoch =
        epoch ?? rows.map((row) => row.epoch).reduce((a, b) => a > b ? a : b);
    if (selectedEpoch <= 0) {
      throw const GroupKeyException('Некорректная эпоха ключа группы');
    }
    ChatGroupKeyEnvelopeRow? localRow;
    for (final row in rows) {
      if (row.epoch == selectedEpoch &&
          row.memberDeviceId == identity.deviceId) {
        localRow = row;
        break;
      }
    }
    if (localRow == null) {
      throw const GroupKeyException(
        'Нет ключа группы для локального устройства',
      );
    }
    final key = await _unwrapEnvelope(localRow, identity);
    try {
      final encrypted = await _crypto.encryptBytes(
        plaintext,
        key,
        aad: utf8.encode(_messageAad(group, selectedEpoch, msg)),
      );
      if (encrypted.length < 12 + 16) {
        throw const GroupKeyException(
          'Не удалось зашифровать сообщение группы',
        );
      }
      final nonce = encrypted.sublist(0, 12);
      final ciphertext = encrypted.sublist(12);
      return GroupEncryptedContent(
        epoch: selectedEpoch,
        keyId: localRow.keyId,
        nonce: base64Encode(nonce),
        ciphertext: base64Encode(ciphertext),
      );
    } finally {
      key.fillRange(0, key.length, 0);
    }
  }

  /// Шифрует текст групповым ключом.
  Future<GroupEncryptedContent> encryptTextForGroup(
    String groupId,
    String text, {
    required String messageId,
    int? epoch,
  }) {
    return encryptForGroupEpoch(
      groupId,
      utf8.encode(text),
      messageId: messageId,
      epoch: epoch,
    );
  }

  /// Расшифровывает контент группы. AAD проверяется по [groupId], эпохе из
  /// контента и [messageId]; подмена любого параметра приводит к ошибке.
  Future<Uint8List> decryptFromGroup(
    String groupId,
    GroupEncryptedContent content, {
    required String messageId,
  }) async {
    final group = _normalizeGroupId(groupId);
    final msg = messageId.trim();
    if (msg.isEmpty || msg.length > 512) {
      throw const GroupKeyException('Некорректный идентификатор сообщения');
    }
    if (content.epoch <= 0) {
      throw const GroupKeyException('Некорректная эпоха ключа группы');
    }
    final identity = await _identity();
    final localRow = await _localEnvelopeForEpoch(
      group,
      content.epoch,
      identity,
    );
    if (localRow == null) {
      throw const GroupKeyException(
        'Нет ключа группы для этой эпохи у локального устройства',
      );
    }
    final key = await _unwrapEnvelope(localRow, identity);
    try {
      final nonce = _decodeB64(content.nonce, 12);
      final ciphertext = _decodeB64(content.ciphertext, null);
      if (ciphertext.length < 16) {
        throw const GroupKeyException('Повреждён контент группы');
      }
      final combined = Uint8List(nonce.length + ciphertext.length)
        ..setRange(0, nonce.length, nonce)
        ..setRange(nonce.length, nonce.length + ciphertext.length, ciphertext);
      try {
        final clear = await _crypto.decryptBytes(
          combined,
          key,
          aad: utf8.encode(_messageAad(group, content.epoch, msg)),
        );
        return Uint8List.fromList(clear);
      } catch (_) {
        throw const GroupKeyException(
          'Не удалось расшифровать сообщение группы (AAD или ключ)',
        );
      }
    } on GroupKeyException {
      rethrow;
    } finally {
      key.fillRange(0, key.length, 0);
    }
  }

  /// Расшифровывает текстовое сообщение группы.
  Future<String> decryptTextFromGroup(
    String groupId,
    GroupEncryptedContent content, {
    required String messageId,
  }) async {
    final bytes = await decryptFromGroup(
      groupId,
      content,
      messageId: messageId,
    );
    try {
      return utf8.decode(bytes);
    } catch (_) {
      throw const GroupKeyException('Некорректный UTF-8 в сообщении группы');
    }
  }

  Map<String, dynamic> _envelopeToJson(ChatGroupKeyEnvelopeRow row) {
    return <String, dynamic>{
      'groupId': row.groupId,
      'epoch': row.epoch,
      'keyId': row.keyId,
      'memberDeviceId': row.memberDeviceId,
      'x25519PublicKey': row.x25519PublicKey,
      'ephemeralPublicKey': row.ephemeralPublicKey,
      'nonce': row.nonce,
      'ciphertext': row.ciphertext,
      'signature': row.signature,
      'createdAtMs': row.createdAt.toUtc().millisecondsSinceEpoch,
    };
  }

  /// Экспортирует конверты группы в JSON-совместимые карты (без открытого
  /// группового ключа). [epoch] — конкретная эпоха, иначе все эпохи.
  Future<List<Map<String, dynamic>>> exportKeyEnvelopes(
    String groupId, {
    int? epoch,
  }) async {
    final group = _normalizeGroupId(groupId);
    final rows = await _db.getChatGroupKeyEnvelopes(group, epoch: epoch);
    return rows.map(_envelopeToJson).toList(growable: false);
  }

  /// Собирает RPC-пакет с конвертами последней (или указанной) эпохи.
  Future<Map<String, dynamic>> buildKeyEnvelopesForRpc(
    String groupId, {
    int? epoch,
  }) async {
    final group = _normalizeGroupId(groupId);
    final allRows = await _db.getChatGroupKeyEnvelopes(group);
    if (allRows.isEmpty) {
      return <String, dynamic>{
        'groupId': group,
        'epoch': 0,
        'keyId': '',
        'envelopes': const <Map<String, dynamic>>[],
      };
    }
    final targetEpoch =
        epoch ??
        allRows.map((row) => row.epoch).reduce((a, b) => a > b ? a : b);
    final rows = allRows
        .where((row) => row.epoch == targetEpoch)
        .toList(growable: false);
    return <String, dynamic>{
      'groupId': group,
      'epoch': targetEpoch,
      'keyId': rows.isEmpty ? '' : rows.first.keyId,
      'envelopes': rows.map(_envelopeToJson).toList(growable: false),
    };
  }

  ChatGroupKeyEnvelopeRow _parseEnvelopeMap(
    Map<String, dynamic> map, {
    required String fallbackGroupId,
  }) {
    final groupId = '${map['groupId'] ?? fallbackGroupId}'.trim();
    final epochRaw = map['epoch'];
    final epoch = epochRaw is num
        ? epochRaw.toInt()
        : int.tryParse('${epochRaw ?? ''}') ?? -1;
    final createdAtRaw = map['createdAtMs'];
    final createdAt = createdAtRaw is num && createdAtRaw.toInt() >= 0
        ? DateTime.fromMillisecondsSinceEpoch(createdAtRaw.toInt(), isUtc: true)
        : (createdAtRaw is String
              ? DateTime.tryParse(createdAtRaw)?.toUtc()
              : null);
    stringField(String key, {int maxLength = 256}) {
      final value = '${map[key] ?? ''}'.trim();
      if (value.length > maxLength) {
        throw const GroupKeyException('Повреждён конверт ключа группы');
      }
      return value;
    }

    final keyId = stringField('keyId');
    final memberDeviceId = stringField('memberDeviceId');
    final ciphertext = stringField('ciphertext', maxLength: 8192);
    final row = ChatGroupKeyEnvelopeRow(
      groupId: groupId,
      epoch: epoch,
      keyId: keyId,
      memberDeviceId: memberDeviceId,
      x25519PublicKey: stringField('x25519PublicKey', maxLength: 256),
      ephemeralPublicKey: stringField('ephemeralPublicKey', maxLength: 256),
      nonce: stringField('nonce', maxLength: 256),
      ciphertext: ciphertext,
      signature: stringField('signature', maxLength: 512),
      createdAt:
          createdAt ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
    );
    if (row.groupId.length > 256 ||
        row.groupId.isEmpty ||
        row.epoch <= 0 ||
        row.keyId.isEmpty ||
        row.memberDeviceId.isEmpty ||
        row.ciphertext.isEmpty ||
        row.createdAt.millisecondsSinceEpoch == 0) {
      throw const GroupKeyException('Повреждён конверт ключа группы');
    }
    return row;
  }

  /// Импортирует/применяет входящий пакет конвертов ключа группы.
  ///
  /// Принимает как пакет [buildKeyEnvelopesForRpc] (`envelopes`), так и один
  /// конверт. Проверяет подписи Ed25519, формат полей, AAD/расшифровку
  /// локального конверта и конфликты с уже сохранёнными конвертами; при
  /// ошибке ничего не записывает.
  Future<GroupKeyInfo> handleIncomingGroupKeyEnvelope(
    Map<String, dynamic> payload, {
    String? expectedGroupId,
  }) async {
    final payloadGroup = '${payload['groupId'] ?? expectedGroupId ?? ''}'
        .trim();
    if (payloadGroup.isEmpty || payloadGroup.length > 256) {
      throw const GroupKeyException('Некорректный пакет ключей группы');
    }
    if (expectedGroupId != null &&
        expectedGroupId.trim().isNotEmpty &&
        expectedGroupId.trim() != payloadGroup) {
      throw const GroupKeyException('Группа ключей не совпадает с ожидаемой');
    }
    final rawEnvelopes = payload['envelopes'];
    final maps = <Map<String, dynamic>>[];
    if (rawEnvelopes is List) {
      if (rawEnvelopes.length > maxEnvelopesPerPayload) {
        throw const GroupKeyException('Слишком много конвертов ключей группы');
      }
      for (final item in rawEnvelopes) {
        if (item is! Map) {
          throw const GroupKeyException('Повреждён конверт ключа группы');
        }
        maps.add(Map<String, dynamic>.from(item));
      }
    } else if (payload['memberDeviceId'] != null) {
      maps.add(Map<String, dynamic>.from(payload));
    }
    if (maps.isEmpty) {
      throw const GroupKeyException('Пустой пакет ключей группы');
    }
    final identity = await _identity();
    final parsed = <ChatGroupKeyEnvelopeRow>[];
    for (final map in maps) {
      final row = _parseEnvelopeMap(map, fallbackGroupId: payloadGroup);
      if (row.groupId != payloadGroup) {
        throw const GroupKeyException(
          'Конверт ключа относится к другой группе',
        );
      }
      await _verifyEnvelope(row, identity);
      if (row.memberDeviceId == identity.deviceId) {
        final key = await _unwrapEnvelope(row, identity);
        key.fillRange(0, key.length, 0);
      }
      parsed.add(row);
    }
    final existingRows = await _db.getChatGroupKeyEnvelopes(payloadGroup);
    final existingByKey = <String, ChatGroupKeyEnvelopeRow>{};
    for (final row in existingRows) {
      existingByKey['${row.epoch}|${row.memberDeviceId}'] = row;
    }
    final toInsert = <ChatGroupKeyEnvelopeRow>[];
    final seen = <String>{};
    for (final row in parsed) {
      final key = '${row.epoch}|${row.memberDeviceId}';
      if (!seen.add(key)) {
        throw const GroupKeyException('Дубликат конверта ключа группы');
      }
      final existing = existingByKey[key];
      if (existing != null) {
        if (existing.keyId != row.keyId ||
            existing.ciphertext != row.ciphertext ||
            existing.signature != row.signature ||
            existing.x25519PublicKey != row.x25519PublicKey ||
            existing.ephemeralPublicKey != row.ephemeralPublicKey ||
            existing.nonce != row.nonce) {
          throw const GroupKeyException('Конфликт конвертов ключа группы');
        }
        continue;
      }
      toInsert.add(row);
    }
    for (final row in toInsert) {
      await _db.upsertChatGroupKeyEnvelope(
        ChatGroupKeyEnvelopesCompanion.insert(
          groupId: row.groupId,
          epoch: row.epoch,
          keyId: row.keyId,
          memberDeviceId: row.memberDeviceId,
          x25519PublicKey: Value(row.x25519PublicKey),
          ephemeralPublicKey: Value(row.ephemeralPublicKey),
          nonce: Value(row.nonce),
          ciphertext: row.ciphertext,
          signature: Value(row.signature),
          createdAt: row.createdAt,
        ),
      );
    }
    final allRows = await _db.getChatGroupKeyEnvelopes(payloadGroup);
    final latestEpoch = allRows
        .map((row) => row.epoch)
        .reduce((a, b) => a > b ? a : b);
    final expected = <String>[
      for (final row in allRows)
        if (row.epoch == latestEpoch) row.memberDeviceId,
      identity.deviceId,
    ];
    return _infoForEpoch(
      groupId: payloadGroup,
      epoch: latestEpoch,
      allRows: allRows,
      expectedMemberIds: expected,
      computeMissing: true,
    );
  }

  /// Список эпох группы (новые сверху) для UI/аудита.
  Future<List<GroupKeyInfo>> listGroupKeyEpochs(
    String groupId, {
    Iterable<String> memberIds = const <String>[],
  }) async {
    final group = _normalizeGroupId(groupId);
    final rows = await _db.getChatGroupKeyEnvelopes(group);
    if (rows.isEmpty) {
      return const <GroupKeyInfo>[];
    }
    final epochs = rows.map((row) => row.epoch).toSet().toList()
      ..sort((a, b) => b.compareTo(a));
    final latest = epochs.first;
    final result = <GroupKeyInfo>[];
    for (final epoch in epochs) {
      result.add(
        await _infoForEpoch(
          groupId: group,
          epoch: epoch,
          allRows: rows,
          expectedMemberIds: memberIds,
          computeMissing: epoch == latest,
        ),
      );
    }
    return result;
  }

  /// Информация о последней эпохе группы (или `null`, если ключей нет).
  Future<GroupKeyInfo?> latestGroupKeyInfo(
    String groupId, {
    Iterable<String> memberIds = const <String>[],
  }) async {
    final list = await listGroupKeyEpochs(groupId, memberIds: memberIds);
    return list.isEmpty ? null : list.first;
  }
}
