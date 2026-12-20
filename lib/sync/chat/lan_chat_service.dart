/// LAN-чат между сопряжёнными устройствами по E2EE-каналу (история в Drift).
library;

import 'dart:async';
import 'dart:math';

import 'package:drift/drift.dart' show Value;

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

/// Отправка и приём текстовых сообщений между сопряжёнными устройствами.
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

  Future<SecureConnection> _requireConnection() async {
    final current = _activeConnection;
    if (current != null && !current.isClosed && current.isHandshakeComplete) {
      return current;
    }
    final provider = _connectionProvider;
    if (provider != null) {
      final fresh = await provider();
      _activeConnection = fresh;
      return fresh;
    }
    throw const ChatException(
      'Нет активного защищённого соединения. Выполните синхронизацию или подключитесь к сопряжённому устройству.',
    );
  }

  /// Отправляет текстовое сообщение партнёру и сохраняет его в истории.
  Future<ChatMessageRow> sendMessage(String text) async {
    final body = text.trim();
    if (body.isEmpty) {
      throw const ChatException('Введите текст сообщения');
    }
    final connection = await _requireConnection();
    final id = _newId();
    final now = _clock().toUtc();
    try {
      await connection.request(
        'chat_push',
        params: <String, dynamic>{
          'id': id,
          'senderName': _localName,
          'body': body,
          'sentAt': now.millisecondsSinceEpoch,
        },
        timeout: const Duration(seconds: 12),
      );
    } on RemoteCallException catch (error) {
      throw ChatException('Не удалось отправить сообщение: ${error.message}');
    }
    final message = ChatMessageRow(
      id: id,
      peerId: connection.remoteDeviceId ?? '',
      senderName: _localName,
      body: body,
      outgoing: true,
      sentAt: now,
    );
    await _db.upsertChatMessage(
      ChatMessagesCompanion.insert(
        id: message.id,
        peerId: Value(message.peerId),
        senderName: Value(message.senderName),
        body: message.body,
        outgoing: Value(message.outgoing),
        sentAt: message.sentAt,
      ),
    );
    if (!_eventsController.isClosed) {
      _eventsController.add(message);
    }
    await _log(
      fileName: connection.peer?.name ?? 'LAN-чат',
      direction: 'chat',
      message: 'Сообщение отправлено в LAN-чат (${body.length} симв.).',
    );
    return message;
  }

  /// Обрабатывает входящий `chat_push` от партнёра.
  Future<ChatMessageRow> handleIncomingPush(
    SecureConnection connection,
    Map<String, dynamic> params,
  ) async {
    final body = '${params['body'] ?? ''}'.trim();
    if (body.isEmpty) {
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
    final message = ChatMessageRow(
      id: id,
      peerId: connection.remoteDeviceId ?? '',
      senderName: senderName,
      body: body,
      outgoing: false,
      sentAt: sentAt,
    );
    await _db.upsertChatMessage(
      ChatMessagesCompanion.insert(
        id: message.id,
        peerId: Value(message.peerId),
        senderName: Value(message.senderName),
        body: message.body,
        outgoing: const Value(false),
        sentAt: message.sentAt,
      ),
    );
    if (!_eventsController.isClosed) {
      _eventsController.add(message);
    }
    await _log(
      fileName: senderName,
      direction: 'chat',
      message: 'Получено сообщение LAN-чата (${body.length} симв.).',
    );
    return message;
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
