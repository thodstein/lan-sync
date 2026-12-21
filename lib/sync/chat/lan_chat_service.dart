/// LAN-чат между сопряжёнными устройствами по E2EE-каналу: текст, вложения,
/// офлайн-очередь и статусы доставки (история в Drift).
library;

import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:drift/drift.dart' show Value;
import 'package:path/path.dart' as p;

import '../../core/database/app_database.dart';
import '../../core/models/enums.dart';
import '../../network/transport/protocol.dart';
import '../../network/transport/secure_connection.dart';

/// Ошибка LAN-чата.
class ChatException implements Exception {
  const ChatException(this.message);

  final String message;

  @override
  String toString() => 'ChatException: $message';
}

/// Загрузчик вложения чата на удалённое устройство (реализуется движком).
typedef ChatAttachmentUploader = Future<void> Function(
  SecureConnection connection,
  String messageId,
  String localPath,
);

/// Отправка и приём сообщений и вложений между сопряжёнными устройствами.
class LanChatService {
  LanChatService({
    required AppDatabase db,
    required String localName,
    DateTime Function()? clock,
  })  : _db = db,
        _localName = localName,
        _clock = clock ?? DateTime.now;

  final AppDatabase _db;
  final String _localName;
  final DateTime Function() _clock;
  final Random _random = Random.secure();

  final StreamController<ChatMessageRow> _eventsController =
      StreamController<ChatMessageRow>.broadcast();
  SecureConnection? _activeConnection;
  Future<SecureConnection> Function()? _connectionProvider;
  ChatAttachmentUploader? _attachmentUploader;
  bool _flushing = false;

  /// Поток новых сообщений (исходящих и входящих).
  Stream<ChatMessageRow> get events => _eventsController.stream;

  /// Задаёт активное соединение (вызывается движком синхронизации).
  void setActiveConnection(SecureConnection? connection) {
    _activeConnection = connection;
  }

  /// Задаёт поставщик соединения (ленивое подключение к сопряжённому устройству).
  void attachConnectionProvider(Future<SecureConnection> Function() provider) {
    _connectionProvider = provider;
  }

  /// Задаёт загрузчик вложений (push-протокол движка).
  void attachAttachmentUploader(ChatAttachmentUploader uploader) {
    _attachmentUploader = uploader;
  }

  bool get hasConnection {
    final connection = _activeConnection;
    return connection != null &&
        !connection.isClosed &&
        connection.isHandshakeComplete;
  }

  String _newId() {
    final timestamp = _clock().toUtc().microsecondsSinceEpoch.toRadixString(16);
    final salt = List<int>.generate(8, (_) => _random.nextInt(256))
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
    return 'msg-$timestamp-$salt';
  }

  Future<SecureConnection?> _connectionOrNull() async {
    final current = _activeConnection;
    if (current != null && !current.isClosed && current.isHandshakeComplete) {
      return current;
    }
    final provider = _connectionProvider;
    if (provider != null) {
      try {
        final fresh = await provider();
        _activeConnection = fresh;
        return fresh;
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  ChatMessageRow _buildMessage({
    required String id,
    required SecureConnection? connection,
    required String body,
    required DateTime sentAt,
    required String status,
    String attachmentName = '',
    String attachmentPath = '',
    int attachmentSize = 0,
  }) {
    return ChatMessageRow(
      id: id,
      peerId: connection?.remoteDeviceId ?? '',
      senderName: _localName,
      body: body,
      outgoing: true,
      status: status,
      attachmentName: attachmentName,
      attachmentPath: attachmentPath,
      attachmentSize: attachmentSize,
      sentAt: sentAt,
    );
  }

  ChatMessagesCompanion _toCompanion(ChatMessageRow message) {
    return ChatMessagesCompanion.insert(
      id: message.id,
      peerId: Value(message.peerId),
      senderName: Value(message.senderName),
      body: message.body,
      outgoing: Value(message.outgoing),
      status: Value(message.status),
      attachmentName: Value(message.attachmentName),
      attachmentPath: Value(message.attachmentPath),
      attachmentSize: Value(message.attachmentSize),
      sentAt: message.sentAt,
    );
  }

  Future<void> _persist(ChatMessageRow message) async {
    await _db.upsertChatMessage(_toCompanion(message));
  }

  void _emitMessage(ChatMessageRow message) {
    if (!_eventsController.isClosed) {
      _eventsController.add(message);
    }
  }

  Map<String, dynamic> _pushParams({
    required String id,
    required String body,
    required DateTime sentAt,
    String attachmentName = '',
    int attachmentSize = 0,
  }) {
    return <String, dynamic>{
      'id': id,
      'senderName': _localName,
      'body': body,
      'sentAt': sentAt.millisecondsSinceEpoch,
      if (attachmentName.isNotEmpty) 'attachmentName': attachmentName,
      if (attachmentSize > 0) 'attachmentSize': attachmentSize,
    };
  }

  /// Отправляет текстовое сообщение. Если соединения нет или отправка не
  /// удалась, сообщение сохраняется в очередь (`status == 'pending'`) и будет
  /// отправлено автоматически при следующем подключении к партнёру.
  Future<ChatMessageRow> sendMessage(String text) async {
    final body = text.trim();
    if (body.isEmpty) {
      throw const ChatException('Введите текст сообщения');
    }
    final id = _newId();
    final now = _clock().toUtc();
    final connection = await _connectionOrNull();
    if (connection != null) {
      try {
        await connection.request(
          'chat_push',
          params: _pushParams(id: id, body: body, sentAt: now),
          timeout: const Duration(seconds: 12),
        );
        final message = _buildMessage(
          id: id,
          connection: connection,
          body: body,
          sentAt: now,
          status: 'sent',
        );
        await _persist(message);
        _emitMessage(message);
        await _log(
          fileName: connection.peer?.name ?? 'LAN-чат',
          direction: 'chat',
          message: 'Сообщение отправлено в LAN-чат (${body.length} симв.).',
        );
        return message;
      } on RemoteCallException {
        // Партнёр не принял сообщение — отправим из очереди позже.
      } catch (_) {
        // Обрыв соединения — оставляем сообщение в очереди.
      }
    }
    final pending = _buildMessage(
      id: id,
      connection: connection,
      body: body,
      sentAt: now,
      status: 'pending',
    );
    await _persist(pending);
    _emitMessage(pending);
    await _log(
      fileName: connection?.peer?.name ?? 'LAN-чат',
      direction: 'chat',
      message: 'Сообщение добавлено в очередь отправки LAN-чата (${body.length} симв.).',
    );
    return pending;
  }

  /// Отправляет файл как вложение чата с необязательной подписью.
  Future<ChatMessageRow> sendAttachment(String localPath, {String caption = ''}) async {
    final file = File(localPath);
    if (!await file.exists()) {
      throw ChatException('Файл не найден: $localPath');
    }
    final size = await file.length();
    if (size > 200 * 1024 * 1024) {
      throw const ChatException('Вложение больше 200 МБ — используйте удалённый проводник');
    }
    final fileName = p.basename(localPath);
    final body = caption.trim();
    final id = _newId();
    final now = _clock().toUtc();
    final connection = await _connectionOrNull();
    if (connection == null) {
      final pending = _buildMessage(
        id: id,
        connection: null,
        body: body,
        sentAt: now,
        status: 'pending',
        attachmentName: fileName,
        attachmentPath: localPath,
        attachmentSize: size,
      );
      await _persist(pending);
      _emitMessage(pending);
      return pending;
    }
    var pushed = false;
    try {
      await connection.request(
        'chat_push',
        params: _pushParams(
          id: id,
          body: body,
          sentAt: now,
          attachmentName: fileName,
          attachmentSize: size,
        ),
        timeout: const Duration(seconds: 12),
      );
      pushed = true;
      final uploader = _attachmentUploader;
      if (uploader == null) {
        throw const ChatException('Отправка вложений недоступна');
      }
      await uploader(connection, id, localPath);
      final message = _buildMessage(
        id: id,
        connection: connection,
        body: body,
        sentAt: now,
        status: 'sent',
        attachmentName: fileName,
        attachmentPath: localPath,
        attachmentSize: size,
      );
      await _persist(message);
      _emitMessage(message);
      await _log(
        fileName: fileName,
        direction: 'chat',
        message: 'Вложение отправлено в LAN-чат ($size байт).',
      );
      return message;
    } catch (error) {
      // Если соединения уже нет — оставляем в очереди, иначе помечаем ошибкой.
      final status = pushed && connection.isClosed ? 'pending' : (pushed ? 'failed' : 'pending');
      final message = _buildMessage(
        id: id,
        connection: connection,
        body: body,
        sentAt: now,
        status: status,
        attachmentName: fileName,
        attachmentPath: localPath,
        attachmentSize: size,
      );
      await _persist(message);
      _emitMessage(message);
      await _log(
        fileName: fileName,
        direction: 'chat',
        message: status == 'pending'
            ? 'Вложение добавлено в очередь LAN-чата.'
            : 'Не удалось отправить вложение LAN-чата: $error',
      );
      return message;
    }
  }

  /// Пытается отправить все сообщения со статусом `pending` при появлении
  /// защищённого соединения.
  Future<void> flushPendingMessages() async {
    if (_flushing) {
      return;
    }
    final connection = await _connectionOrNull();
    if (connection == null) {
      return;
    }
    _flushing = true;
    try {
      final rows = await _db.getChatMessages();
      for (final message in rows) {
        if (!message.outgoing || message.status != 'pending') {
          continue;
        }
        if (connection.isClosed) {
          break;
        }
        if (message.attachmentName.isNotEmpty) {
          final localPath = message.attachmentPath;
          if (localPath.isEmpty || !await File(localPath).exists()) {
            await _db.setChatMessageStatus(message.id, 'failed');
            continue;
          }
          try {
            await connection.request(
              'chat_push',
              params: _pushParams(
                id: message.id,
                body: message.body,
                sentAt: message.sentAt,
                attachmentName: message.attachmentName,
                attachmentSize: message.attachmentSize,
              ),
              timeout: const Duration(seconds: 12),
            );
            final uploader = _attachmentUploader;
            if (uploader == null) {
              throw const ChatException('Отправка вложений недоступна');
            }
            await uploader(connection, message.id, localPath);
            await _db.setChatMessageStatus(message.id, 'sent');
            await _log(
              fileName: message.attachmentName,
              direction: 'chat',
              message: 'Вложение из очереди отправлено в LAN-чат.',
            );
          } catch (_) {
            await _db.setChatMessageStatus(message.id, 'failed');
          }
        } else {
          try {
            await connection.request(
              'chat_push',
              params: _pushParams(
                id: message.id,
                body: message.body,
                sentAt: message.sentAt,
              ),
              timeout: const Duration(seconds: 12),
            );
            await _db.setChatMessageStatus(message.id, 'sent');
            await _log(
              fileName: connection.peer?.name ?? 'LAN-чат',
              direction: 'chat',
              message: 'Сообщение из очереди отправлено в LAN-чат.',
            );
          } catch (_) {
            if (connection.isClosed) {
              break;
            }
            await _db.setChatMessageStatus(message.id, 'failed');
          }
        }
      }
    } finally {
      _flushing = false;
    }
  }

  /// Повторная отправка сообщения со статусом `pending`/`failed`.
  Future<void> retryMessage(String id) async {
    final existing = await _db.getChatMessage(id);
    if (existing == null || !existing.outgoing) {
      return;
    }
    await _db.setChatMessageStatus(id, 'pending');
    await flushPendingMessages();
  }

  /// Обрабатывает входящий `chat_push` от партнёра.
  Future<ChatMessageRow> handleIncomingPush(
    SecureConnection connection,
    Map<String, dynamic> params,
  ) async {
    final body = '${params['body'] ?? ''}'.trim();
    final attachmentName = '${params['attachmentName'] ?? ''}'.trim();
    final attachmentSize = (params['attachmentSize'] as num?)?.toInt() ?? 0;
    if (body.isEmpty && attachmentName.isEmpty) {
      throw const ChatException('Пустое сообщение LAN-чата');
    }
    final rawId = '${params['id'] ?? ''}'.trim();
    final id = rawId.isEmpty ? _newId() : rawId;
    final sender = '${params['senderName'] ?? ''}'.trim();
    final senderName = sender.isEmpty
        ? (connection.peer?.name ?? 'Сопряжённое устройство')
        : sender;
    final sentRaw = params['sentAt'];
    final sentAt = sentRaw is num
        ? DateTime.fromMillisecondsSinceEpoch(sentRaw.toInt(), isUtc: true)
        : _clock().toUtc();
    final existing = await _db.getChatMessage(id);
    final preservePath = existing != null &&
            existing.attachmentName == attachmentName &&
            existing.attachmentPath.isNotEmpty
        ? existing.attachmentPath
        : '';
    final message = ChatMessageRow(
      id: id,
      peerId: connection.remoteDeviceId ?? '',
      senderName: senderName,
      body: body,
      outgoing: false,
      status: 'sent',
      attachmentName: attachmentName,
      attachmentPath: preservePath,
      attachmentSize: attachmentSize,
      sentAt: sentAt,
    );
    await _db.upsertChatMessage(_toCompanion(message));
    _emitMessage(message);
    await _log(
      fileName: senderName,
      direction: 'chat',
      message: attachmentName.isEmpty
          ? 'Получено сообщение LAN-чата (${body.length} симв.).'
          : 'Получено вложение LAN-чата: $attachmentName ($attachmentSize байт).',
    );
    return message;
  }

  /// Сохраняет путь к принятому вложению чата (вызывается движком после push).
  Future<void> setAttachmentPath(String messageId, String path) async {
    await _db.setChatAttachmentPath(messageId, path);
    final updated = await _db.getChatMessage(messageId);
    if (updated != null) {
      _emitMessage(updated);
    }
  }

  /// Очищает историю переписки (всю или с конкретным устройством).
  Future<void> clearHistory({String? peerId}) => _db.clearChatMessages(peerId: peerId);

  Future<void> _log({
    required String fileName,
    required String direction,
    required String message,
  }) async {
    try {
      await _db.addLog(
        category: FileCategory.custom.name,
        fileName: fileName,
        direction: direction,
        status: SyncLogStatus.success.name,
        message: message,
      );
    } catch (_) {
      // Журнал не должен ломать LAN-чат.
    }
  }

  /// Освобождает поток событий.
  Future<void> dispose() async {
    if (!_eventsController.isClosed) {
      await _eventsController.close();
    }
  }
}
