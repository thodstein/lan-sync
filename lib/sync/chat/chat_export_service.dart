/// Шифрованный экспорт переписки LAN-чата в конверт `.lsyncchat`.
///
/// Формат конверта (JSON):
/// ```json
/// {
///   "format": "lsync-chat-export",
///   "version": 1,
///   "exportedAt": "<ISO-8601 UTC>",
///   "compression": "gzip" | "none",
///   "kdf": {
///     "algorithm": "PBKDF2-HMAC-SHA256",
///     "iterations": 100000,
///     "salt": "<base64>"
///   },
///   "cipher": {
///     "algorithm": "AES-256-GCM",
///     "nonce": "<base64 12 байт>",
///     "mac": "<base64 16 байт>",
///     "ciphertext": "<base64>"
///   },
///   "aad": "lansync-chat-export-v1"
/// }
/// ```
///
/// Внутри шифрованного конверта — JSON (по умолчанию gzip) с полями `title`,
/// `groupId`, `peerId`, `exportedAt` и `messages`. Локальные пути вложений
/// (`attachmentPath`) в экспорт не попадают. Парольная фраза не сохраняется и
/// не логируется; ключ обнуляется после использования.
library;

import 'dart:convert';
import 'dart:io' show gzip;
import 'dart:typed_data';

import '../../core/crypto/crypto_service.dart';
import '../../core/database/app_database.dart';

/// Ошибка шифрованного экспорта/импорта переписки.
class ChatExportException implements Exception {
  const ChatExportException(this.message);

  final String message;

  @override
  String toString() => 'ChatExportException: $message';
}

/// Сообщение в шифрованном экспорте переписки (без локальных путей).
class ChatExportMessage {
  const ChatExportMessage({
    required this.id,
    required this.kind,
    required this.senderName,
    required this.outgoing,
    required this.body,
    required this.status,
    required this.sentAtMs,
    required this.editedAtMs,
    required this.replyToId,
    required this.replyPreview,
    required this.reaction,
    required this.attachmentName,
    required this.attachmentSize,
    required this.voiceDurationMs,
    this.threadRootId = '',
    this.deletedAtMs,
    this.deletedBy = '',
    this.waveform = const <double>[],
    this.mediaMime = '',
  });

  static const String deletedBodyPlaceholder = 'Сообщение удалено';

  final String id;
  final String kind;
  final String senderName;
  final bool outgoing;
  final String body;
  final String status;
  final int sentAtMs;
  final int? editedAtMs;
  final String replyToId;
  final String replyPreview;
  final String reaction;
  final String attachmentName;
  final int attachmentSize;
  final int voiceDurationMs;
  final String threadRootId;
  final int? deletedAtMs;
  final String deletedBy;
  final List<double> waveform;
  final String mediaMime;

  bool get isDeleted => deletedAtMs != null;

  factory ChatExportMessage.fromRow(ChatMessageRow row) {
    final waveform = <double>[];
    final rawWaveform = row.waveformJson.trim();
    if (rawWaveform.isNotEmpty && rawWaveform != '[]') {
      try {
        final decoded = jsonDecode(rawWaveform);
        if (decoded is List) {
          for (final item in decoded.take(256)) {
            if (item is num && item.isFinite) {
              waveform.add(item.toDouble().clamp(0.0, 1.0).toDouble());
            }
          }
        }
      } catch (_) {
        // Повреждённая волна не должна ломать экспорт.
      }
    }
    final deleted = row.deletedAt != null;
    return ChatExportMessage(
      id: row.id,
      kind: row.kind,
      senderName: row.senderName,
      outgoing: row.outgoing,
      body: deleted ? deletedBodyPlaceholder : row.body,
      status: row.status,
      sentAtMs: row.sentAt.toUtc().millisecondsSinceEpoch,
      editedAtMs: row.editedAt?.toUtc().millisecondsSinceEpoch,
      replyToId: row.replyToId,
      replyPreview: row.replyPreview,
      reaction: row.reaction,
      attachmentName: row.attachmentName,
      attachmentSize: row.attachmentSize,
      voiceDurationMs: row.voiceDurationMs,
      threadRootId: row.threadRootId,
      deletedAtMs: row.deletedAt?.toUtc().millisecondsSinceEpoch,
      deletedBy: row.deletedBy,
      waveform: List<double>.unmodifiable(waveform),
      mediaMime: row.mediaMime,
    );
  }

  /// Сериализация в JSON. Намеренно не включает `attachmentPath` и любые
  /// другие локальные пути/метаданные устройства.
  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'kind': kind,
    'senderName': senderName,
    'outgoing': outgoing,
    'body': body,
    'status': status,
    'sentAtMs': sentAtMs,
    'editedAtMs': editedAtMs,
    'replyToId': replyToId,
    'replyPreview': replyPreview,
    'reaction': reaction,
    'attachmentName': attachmentName,
    'attachmentSize': attachmentSize,
    'voiceDurationMs': voiceDurationMs,
    if (threadRootId.isNotEmpty) 'threadRootId': threadRootId,
    if (deletedAtMs != null) 'deletedAtMs': deletedAtMs,
    if (deletedBy.isNotEmpty) 'deletedBy': deletedBy,
    if (waveform.isNotEmpty) 'waveform': waveform,
    if (mediaMime.isNotEmpty) 'mediaMime': mediaMime,
  };
}

/// Расшифрованное содержимое экспорта переписки.
class ChatExportDocument {
  const ChatExportDocument({
    required this.exportedAt,
    required this.title,
    required this.groupId,
    required this.peerId,
    required this.messages,
  });

  final DateTime exportedAt;
  final String title;
  final String groupId;
  final String? peerId;
  final List<ChatExportMessage> messages;
}

/// Сервис шифрованного экспорта переписки LAN-чата.
///
/// PBKDF2-HMAC-SHA256 (≥ 100 000 итераций, по умолчанию 100 000) + AES-256-GCM
/// с AAD `lansync-chat-export-v1`. При расшифровке допустимы 100 000…1 000 000
/// итераций (защита от слишком дешёвого перебора и DoS).
class ChatExportService {
  ChatExportService({required CryptoService crypto, DateTime Function()? clock})
    : _crypto = crypto,
      _clock = clock ?? DateTime.now;

  static const String format = 'lsync-chat-export';
  static const int formatVersion = 1;
  static const String aadText = 'lansync-chat-export-v1';
  static const String kdfAlgorithm = 'PBKDF2-HMAC-SHA256';
  static const String cipherAlgorithm = 'AES-256-GCM';
  static const int defaultIterations = 100000;
  static const int minIterations = 100000;
  static const int maxIterations = 1000000;
  static const int minPassphraseLength = 8;
  static const int maxPassphraseLength = 1024;
  static const int maxMessages = 100000;
  static const int maxEnvelopeChars = 128 * 1024 * 1024;
  static const int maxDecryptedBytes = 128 * 1024 * 1024;
  static const int maxFieldLength = 4096;
  static const int maxBodyLength = 1024 * 1024;
  static const int maxTitleLength = 1024;
  static const int maxAttachmentNameLength = 1024;
  static const int maxBase64FieldChars = 96 * 1024 * 1024;
  static const int _nonceLength = 12;
  static const int _macLength = 16;
  static const String defaultTitle = 'LAN Sync — LAN-чат';

  final CryptoService _crypto;
  final DateTime Function() _clock;

  /// Шифрует переписку в JSON-конверт `.lsyncchat`.
  ///
  /// [messages] могут быть в любом порядке; экспортируются все переданные
  /// сообщения без ограничения в 300 записей. Парольная фраза обрезается по
  /// краям и должна быть не короче 8 символов.
  Future<String> encryptChatExport({
    required List<ChatMessageRow> messages,
    required String passphrase,
    String title = defaultTitle,
    String groupId = '',
    String? peerId,
    DateTime? exportedAt,
    bool compress = true,
    int iterations = defaultIterations,
  }) async {
    final phrase = passphrase.trim();
    _validatePassphrase(phrase);
    if (iterations < minIterations || iterations > maxIterations) {
      throw const ChatExportException('Недопустимое число итераций PBKDF2');
    }
    if (messages.length > maxMessages) {
      throw const ChatExportException('Слишком много сообщений для экспорта');
    }
    final exported = (exportedAt ?? _clock()).toUtc();
    final normalizedTitle = title.trim();
    final payload = <String, dynamic>{
      'format': format,
      'version': formatVersion,
      'exportedAt': exported.toIso8601String(),
      'title': normalizedTitle.isEmpty ? defaultTitle : normalizedTitle,
      'groupId': groupId.trim(),
      if (peerId != null && peerId.trim().isNotEmpty) 'peerId': peerId.trim(),
      'messages': <Map<String, dynamic>>[
        for (final message in messages)
          ChatExportMessage.fromRow(message).toJson(),
      ],
    };
    final raw = utf8.encode(jsonEncode(payload));
    final data = compress ? gzip.encode(raw) : Uint8List.fromList(raw);
    final salt = _crypto.randomBytes(16);
    final key = await _crypto.derivePassphraseKey(
      phrase,
      salt: salt,
      iterations: iterations,
    );
    try {
      final encrypted = await _crypto.encryptBytes(
        data,
        key,
        aad: utf8.encode(aadText),
      );
      if (encrypted.length < _nonceLength + _macLength + 1) {
        throw const ChatExportException('Не удалось зашифровать переписку');
      }
      final nonce = encrypted.sublist(0, _nonceLength);
      final ciphertext = encrypted.sublist(
        _nonceLength,
        encrypted.length - _macLength,
      );
      final mac = encrypted.sublist(encrypted.length - _macLength);
      return jsonEncode(<String, dynamic>{
        'format': format,
        'version': formatVersion,
        'exportedAt': exported.toIso8601String(),
        'compression': compress ? 'gzip' : 'none',
        'kdf': <String, dynamic>{
          'algorithm': kdfAlgorithm,
          'iterations': iterations,
          'salt': base64Encode(salt),
        },
        'cipher': <String, dynamic>{
          'algorithm': cipherAlgorithm,
          'nonce': base64Encode(nonce),
          'mac': base64Encode(mac),
          'ciphertext': base64Encode(ciphertext),
        },
        'aad': aadText,
      });
    } finally {
      key.fillRange(0, key.length, 0);
    }
  }

  /// Расшифровывает и строго валидирует конверт `.lsyncchat`.
  ///
  /// Бросает [ChatExportException] при неверной фразе, повреждённых полях,
  /// подмене AAD/nonce/mac/ciphertext или недопустимых параметрах KDF.
  Future<ChatExportDocument> decryptChatExport(
    String content, {
    required String passphrase,
  }) async {
    final phrase = passphrase.trim();
    _validatePassphrase(phrase);
    final rawContent = content.trim();
    if (rawContent.isEmpty) {
      throw const ChatExportException('Пустой файл экспорта переписки');
    }
    if (rawContent.length > maxEnvelopeChars) {
      throw const ChatExportException(
        'Файл экспорта переписки слишком большой',
      );
    }
    Map<String, dynamic> envelope;
    try {
      final decoded = jsonDecode(rawContent);
      if (decoded is! Map) {
        throw const FormatException('not a map');
      }
      envelope = Map<String, dynamic>.from(decoded);
    } catch (_) {
      throw const ChatExportException('Повреждённый формат экспорта переписки');
    }
    if (envelope['format'] != format) {
      throw const ChatExportException('Это не экспорт переписки LAN Sync');
    }
    final version = envelope['version'];
    if (version is! int || version != formatVersion) {
      throw const ChatExportException(
        'Неподдерживаемая версия экспорта переписки',
      );
    }
    if (envelope['aad'] != aadText) {
      throw const ChatExportException('Повреждённый экспорт переписки');
    }
    final compressionRaw = envelope['compression'];
    final String compression;
    if (compressionRaw == null) {
      compression = 'none';
    } else if (compressionRaw == 'gzip' || compressionRaw == 'none') {
      compression = compressionRaw as String;
    } else {
      throw const ChatExportException('Повреждённый экспорт переписки');
    }
    final exportedAt = _parseExportedAt(envelope['exportedAt']);
    final kdfRaw = envelope['kdf'];
    final cipherRaw = envelope['cipher'];
    if (kdfRaw is! Map || cipherRaw is! Map) {
      throw const ChatExportException('Повреждённый экспорт переписки');
    }
    final kdf = Map<String, dynamic>.from(kdfRaw);
    final cipher = Map<String, dynamic>.from(cipherRaw);
    if (kdf['algorithm'] != kdfAlgorithm ||
        cipher['algorithm'] != cipherAlgorithm) {
      throw const ChatExportException(
        'Неподдерживаемые параметры шифрования экспорта переписки',
      );
    }
    final iterationsRaw = kdf['iterations'];
    final int? iterations = iterationsRaw is int
        ? iterationsRaw
        : (iterationsRaw is num &&
                  iterationsRaw == iterationsRaw.roundToDouble()
              ? iterationsRaw.toInt()
              : null);
    if (iterations == null ||
        iterations < minIterations ||
        iterations > maxIterations) {
      throw const ChatExportException(
        'Недопустимое число итераций PBKDF2 в экспорте переписки',
      );
    }
    final salt = _decodeBase64Field(kdf['salt'], 'salt');
    final nonce = _decodeBase64Field(cipher['nonce'], 'nonce');
    final mac = _decodeBase64Field(cipher['mac'], 'mac');
    final ciphertext = _decodeBase64Field(cipher['ciphertext'], 'ciphertext');
    if (salt.length < 8 || salt.length > 64) {
      throw const ChatExportException('Повреждённый экспорт переписки');
    }
    if (nonce.length != _nonceLength ||
        mac.length != _macLength ||
        ciphertext.isEmpty) {
      throw const ChatExportException('Повреждённый экспорт переписки');
    }
    final key = await _crypto.derivePassphraseKey(
      phrase,
      salt: salt,
      iterations: iterations,
    );
    List<int> clearBytes;
    try {
      final combined = <int>[...nonce, ...ciphertext, ...mac];
      clearBytes = await _crypto.decryptBytes(
        combined,
        key,
        aad: utf8.encode(aadText),
      );
    } catch (_) {
      throw const ChatExportException(
        'Неверная парольная фраза или повреждённый файл экспорта переписки',
      );
    } finally {
      key.fillRange(0, key.length, 0);
    }
    Object? decodedPlain;
    try {
      final bytes = compression == 'gzip'
          ? gzip.decode(clearBytes)
          : Uint8List.fromList(clearBytes);
      if (bytes.length > maxDecryptedBytes) {
        throw const ChatExportException(
          'Слишком большой объём данных в экспорте переписки',
        );
      }
      decodedPlain = jsonDecode(utf8.decode(bytes));
    } on ChatExportException {
      rethrow;
    } catch (_) {
      throw const ChatExportException('Повреждённый экспорт переписки');
    }
    if (decodedPlain is! Map) {
      throw const ChatExportException('Повреждённый экспорт переписки');
    }
    final plain = Map<String, dynamic>.from(decodedPlain);
    final titleRaw = plain['title'];
    if (titleRaw is! String || titleRaw.length > maxTitleLength) {
      throw const ChatExportException('Повреждённый экспорт переписки');
    }
    final groupIdRaw = plain['groupId'];
    if (groupIdRaw is! String || groupIdRaw.length > 512) {
      throw const ChatExportException('Повреждённый экспорт переписки');
    }
    String? peerId;
    final peerIdRaw = plain['peerId'];
    if (peerIdRaw != null) {
      if (peerIdRaw is! String || peerIdRaw.length > 512) {
        throw const ChatExportException('Повреждённый экспорт переписки');
      }
      if (peerIdRaw.trim().isNotEmpty) {
        peerId = peerIdRaw.trim();
      }
    }
    final messagesRaw = plain['messages'];
    if (messagesRaw is! List) {
      throw const ChatExportException('Повреждённый экспорт переписки');
    }
    if (messagesRaw.length > maxMessages) {
      throw const ChatExportException('Слишком много сообщений в экспорте');
    }
    final messages = <ChatExportMessage>[];
    for (final item in messagesRaw) {
      messages.add(_parseMessage(item));
    }
    return ChatExportDocument(
      exportedAt: exportedAt,
      title: titleRaw.trim(),
      groupId: groupIdRaw.trim(),
      peerId: peerId,
      messages: List<ChatExportMessage>.unmodifiable(messages),
    );
  }

  void _validatePassphrase(String phrase) {
    if (phrase.length < minPassphraseLength) {
      throw const ChatExportException(
        'Парольная фраза должна быть не короче 8 символов',
      );
    }
    if (phrase.length > maxPassphraseLength) {
      throw const ChatExportException('Слишком длинная парольная фраза');
    }
  }

  DateTime _parseExportedAt(Object? raw) {
    if (raw is String && raw.trim().isNotEmpty) {
      final parsed = DateTime.tryParse(raw.trim());
      if (parsed != null) {
        return parsed.toUtc();
      }
    }
    throw const ChatExportException('Повреждённый экспорт переписки');
  }

  List<int> _decodeBase64Field(Object? raw, String label) {
    if (raw is! String || raw.isEmpty) {
      throw ChatExportException(
        'Повреждённый экспорт переписки: отсутствует поле $label',
      );
    }
    if (raw.length > maxBase64FieldChars) {
      throw ChatExportException(
        'Повреждённый экспорт переписки: слишком большое поле $label',
      );
    }
    try {
      return base64Decode(raw);
    } catch (_) {
      throw ChatExportException(
        'Повреждённый экспорт переписки: некорректное поле $label',
      );
    }
  }

  ChatExportMessage _parseMessage(Object? raw) {
    if (raw is! Map) {
      throw const ChatExportException('Повреждённый экспорт переписки');
    }
    final map = Map<String, dynamic>.from(raw);
    // Локальные пути не должны попадать в экспорт и не принимаются обратно.
    if (map.containsKey('attachmentPath') ||
        map.containsKey('attachment_path')) {
      throw const ChatExportException(
        'Экспорт переписки содержит недопустимое поле пути вложения',
      );
    }
    String readString(
      String key, {
      bool allowEmpty = true,
      int maxLength = maxFieldLength,
    }) {
      final value = map[key];
      if (value is! String || (!allowEmpty && value.isEmpty)) {
        throw const ChatExportException('Повреждённый экспорт переписки');
      }
      if (value.length > maxLength) {
        throw const ChatExportException('Повреждённый экспорт переписки');
      }
      return value;
    }

    int readInt(String key, {int min = 0, int? max}) {
      final value = map[key];
      if (value is! int || value < min) {
        throw const ChatExportException('Повреждённый экспорт переписки');
      }
      if (max != null && value > max) {
        throw const ChatExportException('Повреждённый экспорт переписки');
      }
      return value;
    }

    final id = readString('id', allowEmpty: false, maxLength: 512);
    final kind = readString('kind', allowEmpty: false, maxLength: 64);
    final senderName = readString('senderName', maxLength: 512);
    final outgoing = map['outgoing'];
    if (outgoing is! bool) {
      throw const ChatExportException('Повреждённый экспорт переписки');
    }
    final body = readString('body', maxLength: maxBodyLength);
    final status = readString('status', maxLength: 64);
    final sentAtMs = readInt('sentAtMs', min: 0);
    final editedRaw = map['editedAtMs'];
    int? editedAtMs;
    if (editedRaw != null) {
      if (editedRaw is! int || editedRaw < 0) {
        throw const ChatExportException('Повреждённый экспорт переписки');
      }
      editedAtMs = editedRaw;
    }
    final replyToId = readString('replyToId', maxLength: 512);
    final replyPreview = readString(
      'replyPreview',
      maxLength: maxAttachmentNameLength,
    );
    final reaction = readString('reaction', maxLength: 512);
    final attachmentName = readString(
      'attachmentName',
      maxLength: maxAttachmentNameLength,
    );
    final attachmentSize = readInt('attachmentSize', min: 0);
    final voiceDurationMs = readInt('voiceDurationMs', min: 0);
    String readOptionalString(String key, {int maxLength = maxFieldLength}) {
      final value = map[key];
      if (value == null) {
        return '';
      }
      if (value is! String || value.length > maxLength) {
        throw const ChatExportException('Повреждённый экспорт переписки');
      }
      return value;
    }

    final threadRootId = readOptionalString('threadRootId', maxLength: 512);
    final deletedAtRaw = map['deletedAtMs'];
    int? deletedAtMs;
    if (deletedAtRaw != null) {
      if (deletedAtRaw is! int || deletedAtRaw < 0) {
        throw const ChatExportException('Повреждённый экспорт переписки');
      }
      deletedAtMs = deletedAtRaw;
    }
    final deletedBy = readOptionalString('deletedBy', maxLength: 512);
    final mediaMime = readOptionalString('mediaMime', maxLength: 128);
    final waveform = <double>[];
    final waveformRaw = map['waveform'];
    if (waveformRaw != null) {
      if (waveformRaw is! List || waveformRaw.length > 256) {
        throw const ChatExportException('Повреждённый экспорт переписки');
      }
      for (final item in waveformRaw) {
        if (item is! num) {
          throw const ChatExportException('Повреждённый экспорт переписки');
        }
        final value = item.toDouble();
        if (!value.isFinite || value < 0 || value > 1) {
          throw const ChatExportException('Повреждённый экспорт переписки');
        }
        waveform.add(value);
      }
    }
    return ChatExportMessage(
      id: id,
      kind: kind,
      senderName: senderName,
      outgoing: outgoing,
      body: body,
      status: status,
      sentAtMs: sentAtMs,
      editedAtMs: editedAtMs,
      replyToId: replyToId,
      replyPreview: replyPreview,
      reaction: reaction,
      attachmentName: attachmentName,
      attachmentSize: attachmentSize,
      voiceDurationMs: voiceDurationMs,
      threadRootId: threadRootId,
      deletedAtMs: deletedAtMs,
      deletedBy: deletedBy,
      waveform: List<double>.unmodifiable(waveform),
      mediaMime: mediaMime,
    );
  }
}
