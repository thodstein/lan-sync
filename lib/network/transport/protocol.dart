/// Протокол защищённого транспорта LAN Sync.
library;

import 'dart:convert';
import 'dart:typed_data';

/// Константы и кодеки кадров протокола.
class LanSyncProtocol {
  LanSyncProtocol._();

  static const int port = 48720;
  static const String serviceType = '_lansync._tcp';
  static const String serviceInstanceName = 'LAN Sync';
  static const String wsPath = 'ws';
  static const String pairPath = 'pair';
  static const int version = 1;

  /// Тип кадра с управляющим JSON.
  static const int frameJson = 0x00;

  /// Тип кадра с зашифрованным чанком файла.
  static const int frameChunk = 0x01;

  static const int lengthPrefixBytes = 4;

  static const Duration handshakeTimeout = Duration(seconds: 12);
  static const Duration pairingOfferTtl = Duration(minutes: 2);
  static const Duration defaultRequestTimeout = Duration(seconds: 30);

  static const String helloTag = 'LAN_SYNC_HELLO_V1';
  static const String ackTag = 'LAN_SYNC_ACK_V1';
  static const String sessionInfoPrefix = 'lansync-session-v1';
  static const String pairRequestTag = 'LAN_SYNC_PAIR_REQ_V1';
  static const String pairResponseTag = 'LAN_SYNC_PAIR_RESP_V1';
  static const String pairConfirmTag = 'LAN_SYNC_PAIR_CONFIRM_V1';
  static const String pairQrType = 'lansync-pair';

  /// Версия возможности управления потоком чанков (ack-окно).
  ///
  /// Передаётся в hello/hello_ack как необязательное поле `flow`; старые пиры
  /// его игнорируют, а новый пир при его отсутствии работает в legacy-режиме.
  static const int flowControlVersion = 1;

  static Uint8List encodeJsonFrame(Map<String, dynamic> json) {
    final payload = utf8.encode(jsonEncode(json));
    final result = Uint8List(1 + payload.length);
    result[0] = frameJson;
    result.setRange(1, result.length, payload);
    return result;
  }

  static Map<String, dynamic>? decodeJsonFrame(List<int> plaintext) {
    if (plaintext.length < 2 || plaintext[0] != frameJson) {
      return null;
    }
    try {
      final decoded = jsonDecode(utf8.decode(plaintext.sublist(1)));
      if (decoded is Map) {
        return Map<String, dynamic>.from(decoded);
      }
    } catch (_) {
      // Битый UTF-8/JSON от пира не должен приводить к исключению.
    }
    return null;
  }

  /// Кадр чанка: [0x01][4 байта длины заголовка][JSON-заголовок][данные].
  static Uint8List encodeChunkFrame(
    Map<String, dynamic> header,
    List<int> data,
  ) {
    final headerBytes = utf8.encode(jsonEncode(header));
    final result = Uint8List(
      1 + lengthPrefixBytes + headerBytes.length + data.length,
    );
    result[0] = frameChunk;
    final view = ByteData.sublistView(result);
    view.setUint32(1, headerBytes.length, Endian.big);
    result.setRange(
      1 + lengthPrefixBytes,
      1 + lengthPrefixBytes + headerBytes.length,
      headerBytes,
    );
    result.setRange(
      1 + lengthPrefixBytes + headerBytes.length,
      result.length,
      data,
    );
    return result;
  }

  static ChunkFrame? decodeChunkFrame(List<int> plaintext) {
    if (plaintext.length < 1 + lengthPrefixBytes ||
        plaintext[0] != frameChunk) {
      return null;
    }
    // Zero-copy разбор: не копируем весь буфер кадра и полезную нагрузку —
    // используем представления (views) поверх исходного массива.
    final bytes = plaintext is Uint8List
        ? plaintext
        : Uint8List.fromList(plaintext);
    final view = ByteData.sublistView(bytes);
    final headerLength = view.getUint32(1, Endian.big);
    final headerStart = 1 + lengthPrefixBytes;
    final dataStart = headerStart + headerLength;
    if (dataStart > bytes.length) {
      return null;
    }
    dynamic headerJson;
    try {
      headerJson = jsonDecode(
        utf8.decode(Uint8List.sublistView(bytes, headerStart, dataStart)),
      );
    } catch (_) {
      // Битый заголовок кадра (UTF-8/JSON) — кадр отбрасывается.
      return null;
    }
    if (headerJson is! Map) {
      return null;
    }
    final data = Uint8List.sublistView(bytes, dataStart);
    return ChunkFrame(
      header: Map<String, dynamic>.from(headerJson),
      data: data,
    );
  }

  static List<int> helloSignBytes({
    required String deviceId,
    required String ephPubBase64,
    required String idX25519PubBase64,
    required String nonceBase64,
  }) {
    return utf8.encode(
      '$helloTag|$deviceId|$ephPubBase64|$idX25519PubBase64|$nonceBase64',
    );
  }

  static List<int> ackSignBytes({
    required String clientNonceBase64,
    required String deviceId,
    required String ephPubBase64,
    required String idX25519PubBase64,
    required String nonceBase64,
  }) {
    return utf8.encode(
      '$ackTag|$clientNonceBase64|$deviceId|$ephPubBase64|$idX25519PubBase64|$nonceBase64',
    );
  }

  static List<int> sessionSalt(List<int> clientNonce, List<int> serverNonce) {
    return <int>[...clientNonce, ...serverNonce];
  }

  static List<int> sessionInfo({
    required String clientDeviceId,
    required String serverDeviceId,
  }) {
    return utf8.encode('$sessionInfoPrefix|$clientDeviceId|$serverDeviceId');
  }

  static List<int> pairRequestSignBytes({
    required String tokenOrCode,
    required String deviceId,
    required String name,
    required String platform,
    required String ed25519PublicKeyBase64,
    required String x25519PublicKeyBase64,
    required String nonceBase64,
  }) {
    return utf8.encode(
      '$pairRequestTag|$tokenOrCode|$deviceId|$name|$platform|$ed25519PublicKeyBase64|$x25519PublicKeyBase64|$nonceBase64',
    );
  }

  static List<int> pairResponseSignBytes({
    required String clientNonceBase64,
    required String token,
    required String deviceId,
    required String name,
    required String platform,
    required String ed25519PublicKeyBase64,
    required String x25519PublicKeyBase64,
    required String serverNonceBase64,
  }) {
    return utf8.encode(
      '$pairResponseTag|$clientNonceBase64|$token|$deviceId|$name|$platform|$ed25519PublicKeyBase64|$x25519PublicKeyBase64|$serverNonceBase64',
    );
  }

  static List<int> pairConfirmSignBytes({
    required String serverNonceBase64,
    required String clientDeviceId,
    required String token,
  }) {
    return utf8.encode(
      '$pairConfirmTag|$serverNonceBase64|$clientDeviceId|$token',
    );
  }
}

/// Расшифрованный чанк файла, полученный по защищённому соединению.
class ChunkFrame {
  const ChunkFrame({required this.header, required this.data});

  final Map<String, dynamic> header;
  final Uint8List data;

  String get transferId => '${header['transferId'] ?? ''}';
  int get index => (header['index'] as num?)?.toInt() ?? 0;
  int get offset => (header['offset'] as num?)?.toInt() ?? 0;
  int get totalChunks => (header['totalChunks'] as num?)?.toInt() ?? 0;
  String get sha256 => '${header['sha256'] ?? ''}';
}

/// Информация о сопряжённом устройстве для рукопожатия.
class PairedPeer {
  const PairedPeer({
    required this.deviceId,
    required this.name,
    required this.platform,
    required this.ed25519PublicKey,
    this.dbId,
    this.lastIp = '',
    this.port = LanSyncProtocol.port,
  });

  final String deviceId;
  final String name;
  final String platform;
  final List<int> ed25519PublicKey;
  final int? dbId;
  final String lastIp;
  final int port;
}

/// Параметры RPC-запроса.
class RemoteCallException implements Exception {
  const RemoteCallException(this.message, {this.code});

  final String message;
  final String? code;

  @override
  String toString() => 'RemoteCallException($message)';
}

/// Ошибка рукопожатия или протокола.
class LanHandshakeException implements Exception {
  const LanHandshakeException(this.message);

  final String message;

  @override
  String toString() => 'LanHandshakeException($message)';
}

/// Ошибка передачи файла.
class FileTransferException implements Exception {
  const FileTransferException(this.message);

  final String message;

  @override
  String toString() => 'FileTransferException($message)';
}
