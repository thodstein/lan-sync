/// Нативный MTProto 2.0 транспорт Telegram-моста (канал к Rust/grammers).
///
/// Dart-слой не содержит секретов MTProto: сессия передаётся в нативный
/// адаптер через MethodChannel `lan_sync/telegram`, входящие обновления идут
/// из EventChannel `lan_sync/telegram/updates`. Пока нативный grammers-адаптер
/// не собран в конкретной сборке, методы честно возвращают
/// [TelegramTransportException] с кодом `mtproto_unavailable` (без имитации
/// сети и без отправки открытого текста).
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';

import 'telegram_bridge_service.dart';
import 'telegram_session_store.dart';

class NativeTelegramTransport implements TelegramTransport {
  NativeTelegramTransport({
    MethodChannel? channel,
    EventChannel? eventChannel,
    Stream<dynamic>? updateStream,
  }) : _channel = channel ?? const MethodChannel('lan_sync/telegram'),
       _eventChannel =
           eventChannel ?? const EventChannel('lan_sync/telegram/updates'),
       _updateStream = updateStream;

  static const String channelName = 'lan_sync/telegram';
  static const String updatesChannelName = 'lan_sync/telegram/updates';

  final MethodChannel _channel;
  final EventChannel _eventChannel;
  final Stream<dynamic>? _updateStream;

  final StreamController<TelegramIncomingUpdate> _updates =
      StreamController<TelegramIncomingUpdate>.broadcast();
  StreamSubscription<dynamic>? _updateSubscription;
  bool _connected = false;
  bool _disposed = false;

  @override
  bool get isConnected => _connected && !_disposed;

  @override
  Stream<TelegramIncomingUpdate> get updates => _updates.stream;

  Future<T> _invoke<T>(String method, [Map<String, dynamic>? arguments]) async {
    if (_disposed) {
      throw const TelegramTransportException('Транспорт остановлен');
    }
    try {
      return await _channel.invokeMethod<T>(method, arguments) as T;
    } on MissingPluginException {
      throw const TelegramTransportException(
        'MTProto-транспорт grammers не подключён в этой сборке',
      );
    } on PlatformException catch (error) {
      final waitSeconds = int.tryParse(error.message ?? '');
      if (error.code == 'FLOOD_WAIT' && waitSeconds != null) {
        throw TelegramFloodWaitException(Duration(seconds: waitSeconds));
      }
      throw TelegramTransportException(
        'Ошибка MTProto (${error.code}): ${error.message ?? method}',
        transient: error.code == 'NETWORK' || error.code == 'TIMEOUT',
      );
    }
  }

  Future<dynamic> _invokeRaw(
    String method, [
    Map<String, dynamic>? arguments,
  ]) async {
    if (_disposed) {
      throw const TelegramTransportException('Транспорт остановлен');
    }
    try {
      return await _channel.invokeMethod<dynamic>(method, arguments);
    } on MissingPluginException {
      throw const TelegramTransportException(
        'MTProto-транспорт grammers не подключён в этой сборке',
      );
    } on PlatformException catch (error) {
      final waitSeconds = int.tryParse(error.message ?? '');
      if (error.code == 'FLOOD_WAIT' && waitSeconds != null) {
        throw TelegramFloodWaitException(Duration(seconds: waitSeconds));
      }
      throw TelegramTransportException(
        'Ошибка MTProto (${error.code}): ${error.message ?? method}',
        transient: error.code == 'NETWORK' || error.code == 'TIMEOUT',
      );
    }
  }

  @override
  Future<void> connect(TelegramSessionData session) async {
    session.validate();
    await _invoke<void>('connect', <String, dynamic>{
      'authKeyBase64': session.authKeyBase64,
      'userId': session.userId,
      'dcId': session.dcId,
      'serverSaltBase64': session.serverSaltBase64,
      'isBot': session.isBot,
    });
    _connected = true;
    _ensureUpdateSubscription();
  }

  void _ensureUpdateSubscription() {
    if (_updateSubscription != null || _disposed) {
      return;
    }
    final stream = _updateStream ?? _eventChannel.receiveBroadcastStream();
    _updateSubscription = stream.listen(
      (event) {
        if (event is! Map) {
          return;
        }
        final map = Map<String, dynamic>.from(event);
        final rawBytes = map['bytes'];
        Uint8List bytes;
        if (rawBytes is Uint8List) {
          bytes = rawBytes;
        } else if (rawBytes is List) {
          bytes = Uint8List.fromList(rawBytes.cast<int>());
        } else if (rawBytes is String) {
          try {
            bytes = base64Decode(rawBytes);
          } catch (_) {
            return;
          }
        } else {
          return;
        }
        final messageId = (map['messageId'] as num?)?.toInt() ?? 0;
        if (messageId <= 0 || bytes.isEmpty) {
          return;
        }
        _updates.add(
          TelegramIncomingUpdate(
            messageId: messageId,
            topic: '${map['topic'] ?? ''}',
            bytes: bytes,
            timestampMs:
                (map['timestampMs'] as num?)?.toInt() ??
                DateTime.now().millisecondsSinceEpoch,
          ),
        );
      },
      onError: (_) {
        // Ошибки event-канала не роняют мост; статус обновится при
        // следующей операции/переподключении.
      },
    );
  }

  @override
  Future<void> disconnect() async {
    try {
      await _channel.invokeMethod<void>('disconnect');
    } on MissingPluginException {
      // Транспорт не установлен — соединения и не было.
    } on PlatformException {
      // Отключение должно быть идемпотентным.
    }
    _connected = false;
  }

  @override
  Future<void> ensureForumTopics(List<String> topics) => _invoke<void>(
    'ensureForumTopics',
    <String, dynamic>{'topics': List<String>.from(topics)},
  );

  @override
  Future<List<String>> listTopics() async {
    final raw = await _invokeRaw('listTopics');
    if (raw is! List) {
      return const <String>[];
    }
    return <String>[for (final item in raw) '$item'];
  }

  @override
  Future<void> joinTopic(String topic) =>
      _invoke<void>('joinTopic', <String, dynamic>{'topic': topic});

  TelegramTransportMessage _messageFromMap(Map<dynamic, dynamic> map) {
    return TelegramTransportMessage(
      messageId: (map['messageId'] as num?)?.toInt() ?? 0,
      topic: '${map['topic'] ?? ''}',
      timestampMs:
          (map['timestampMs'] as num?)?.toInt() ??
          DateTime.now().millisecondsSinceEpoch,
    );
  }

  @override
  Future<TelegramTransportMessage> sendMessage({
    required String topic,
    required String text,
    int? replyToMessageId,
  }) async {
    final raw = await _invokeRaw('sendMessage', <String, dynamic>{
      'topic': topic,
      'text': text,
      'replyToMessageId': ?replyToMessageId,
    });
    if (raw is! Map) {
      throw const TelegramTransportException('Некорректный ответ MTProto');
    }
    return _messageFromMap(raw);
  }

  @override
  Future<TelegramTransportMessage> editMessage({
    required String topic,
    required int messageId,
    required String text,
  }) async {
    final raw = await _invokeRaw('editMessage', <String, dynamic>{
      'topic': topic,
      'messageId': messageId,
      'text': text,
    });
    if (raw is! Map) {
      throw const TelegramTransportException('Некорректный ответ MTProto');
    }
    return _messageFromMap(raw);
  }

  @override
  Future<TelegramTransportMessage> uploadChunk({
    required String topic,
    required List<int> bytes,
    required int seq,
    String? assetId,
    int? chunkIndex,
    int? totalChunks,
  }) async {
    final raw = await _invokeRaw('uploadChunk', <String, dynamic>{
      'topic': topic,
      'bytesBase64': base64Encode(bytes),
      'seq': seq,
      'assetId': ?assetId,
      'chunkIndex': ?chunkIndex,
      'totalChunks': ?totalChunks,
    });
    if (raw is! Map) {
      throw const TelegramTransportException('Некорректный ответ MTProto');
    }
    return _messageFromMap(raw);
  }

  @override
  Future<Uint8List> downloadChunk({
    required String topic,
    required int messageId,
  }) async {
    final raw = await _invokeRaw('downloadChunk', <String, dynamic>{
      'topic': topic,
      'messageId': messageId,
    });
    return _decodeBytes(raw);
  }

  @override
  Future<Uint8List> downloadChunkByAsset({
    required String topic,
    required String assetId,
    required int chunkIndex,
  }) async {
    final raw = await _invokeRaw('downloadChunkByAsset', <String, dynamic>{
      'topic': topic,
      'assetId': assetId,
      'chunkIndex': chunkIndex,
    });
    return _decodeBytes(raw);
  }

  Uint8List _decodeBytes(dynamic raw) {
    if (raw is Uint8List) {
      return raw;
    }
    if (raw is List) {
      return Uint8List.fromList(raw.cast<int>());
    }
    if (raw is String && raw.isNotEmpty) {
      try {
        return Uint8List.fromList(base64Decode(raw));
      } catch (_) {
        // Ниже — единая ошибка протокола.
      }
    }
    throw const TelegramTransportException('Некорректные данные чанка');
  }

  @override
  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    await disconnect();
    await _updateSubscription?.cancel();
    _updateSubscription = null;
    await _updates.close();
  }
}
