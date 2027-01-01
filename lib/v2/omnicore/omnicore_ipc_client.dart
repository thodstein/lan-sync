/// Dart IPC-клиент `OmniCoreHostService` (Contract Freeze v1.0).
///
/// Транспорт — named pipe `\\.\pipe\OmniCoreHost_v1`, кадры: 4-байтная
/// big-endian длина + UTF-8 JSON-RPC 2.0 (лимит 16 МиБ). Клиент:
///  - сопоставляет ответы по `id`, отклоняя чужие/дублирующие ответы;
///  - принимает server-push уведомления (`core.notify.broadcast`) в
///    [notifications];
///  - поддерживает таймауты запросов, heartbeat и переподключение;
///  - никогда не логирует содержимое запросов/ответов (секреты не утекают).
///
/// Транспорт абстрагирован ([OmniCoreIpcTransport]) — тесты используют
/// in-memory двойник, Windows-продакшн — [OmniCoreWindowsPipeTransport].
library;

import 'dart:async';
import 'dart:convert';

import 'package:omnicore_sdk/omnicore_sdk.dart';

/// Ошибка байтового транспорта named pipe.
class OmniCoreTransportException implements Exception {
  const OmniCoreTransportException(this.message);

  final String message;

  @override
  String toString() => 'OmniCoreTransportException: $message';
}

/// Соединение с хостом разорвано во время запроса.
class OmniCoreIpcDisconnected implements Exception {
  const OmniCoreIpcDisconnected([
    this.message = 'Соединение с OmniCore IPC разорвано',
  ]);

  final String message;

  @override
  String toString() => 'OmniCoreIpcDisconnected: $message';
}

/// Байтовый транспорт named pipe (продакшн — Windows FFI, тесты — in-memory).
abstract class OmniCoreIpcTransport {
  /// Устанавливает соединение; бросает ошибку при недоступности хоста.
  Future<void> connect();

  /// Отправляет один кадр целиком (с length-префиксом).
  Future<void> send(List<int> frame);

  /// Поток входящих байтов (может дробиться на произвольные куски).
  Stream<List<int>> get incoming;

  /// Закрывает соединение и освобождает ресурсы.
  Future<void> close();

  /// `true`, пока соединение установлено и не закрыто.
  bool get isConnected;
}

/// Фабрика транспорта: должна возвращать НОВЫЙ незакрытый транспорт
/// (используется при первом подключении и при переподключении).
typedef OmniCoreTransportFactory = OmniCoreIpcTransport Function();

/// Server-push уведомление хоста (JSON-RPC notification без `id`).
class OmniCoreNotification {
  const OmniCoreNotification({required this.method, required this.params});

  final String method;
  final Map<String, Object?> params;
}

/// JSON-RPC 2.0 клиент поверх [OmniCoreIpcTransport].
class OmniCoreIpcClient {
  OmniCoreIpcClient({
    required OmniCoreTransportFactory transportFactory,
    this.requestTimeout = const Duration(seconds: 5),
    this.connectTimeout = const Duration(seconds: 2),
    DateTime Function()? clock,
  }) : _transportFactory = transportFactory,
       _clock = clock ?? DateTime.now;

  final OmniCoreTransportFactory _transportFactory;
  final Duration requestTimeout;
  final Duration connectTimeout;
  final DateTime Function() _clock;
  final OmniCoreJsonRpcCodec _codec = const OmniCoreJsonRpcCodec();

  final Map<int, Completer<Map<String, Object?>>> _pending =
      <int, Completer<Map<String, Object?>>>{};
  final StreamController<OmniCoreNotification> _notifications =
      StreamController<OmniCoreNotification>.broadcast();

  OmniCoreIpcTransport? _transport;
  StreamSubscription<List<int>>? _incomingSub;
  OmniCoreFrameDecoder _decoder = OmniCoreFrameDecoder();
  int _nextId = 0;
  int _generation = 0;
  bool _closed = false;
  bool _connecting = false;

  /// Поток уведомлений хоста (`core.notify.broadcast` и др.).
  Stream<OmniCoreNotification> get notifications => _notifications.stream;

  /// Текущее время клиента (для тестов и таймстемпов).
  int get nowMs => _clock().millisecondsSinceEpoch;

  /// Подключён ли транспорт.
  bool get isConnected => !_closed && (_transport?.isConnected ?? false);

  /// Устанавливает соединение (идемпотентно).
  Future<void> connect() => _ensureConnected();

  Future<void> _ensureConnected() async {
    if (_closed) {
      throw StateError('OmniCoreIpcClient закрыт');
    }
    if (isConnected) {
      return;
    }
    if (_connecting) {
      // Параллельные вызовы ждут завершения текущего подключения.
      final deadline = DateTime.now().add(connectTimeout + requestTimeout);
      while (_connecting) {
        if (DateTime.now().isAfter(deadline)) {
          throw const OmniCoreTransportException(
            'Таймаут ожидания подключения OmniCore IPC',
          );
        }
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      if (isConnected) {
        return;
      }
    }
    _connecting = true;
    try {
      await _disposeTransport();
      final transport = _transportFactory();
      final generation = ++_generation;
      _decoder = OmniCoreFrameDecoder();
      try {
        await transport.connect().timeout(connectTimeout);
      } catch (error) {
        try {
          await transport.close();
        } catch (_) {
          // Закрытие после неудачного connect не должно маскировать ошибку.
        }
        rethrow;
      }
      if (_closed || generation != _generation) {
        await transport.close();
        throw const OmniCoreIpcDisconnected(
          'Клиент закрыт во время подключения',
        );
      }
      _transport = transport;
      _incomingSub = transport.incoming.listen(
        (chunk) => _onChunk(generation, chunk),
        onError: (Object error, StackTrace stack) {
          _handleDisconnect(generation, OmniCoreIpcDisconnected('$error'));
        },
        onDone: () =>
            _handleDisconnect(generation, const OmniCoreIpcDisconnected()),
        cancelOnError: false,
      );
    } finally {
      _connecting = false;
    }
  }

  /// Переподключается: закрывает текущий транспорт и открывает новый.
  Future<void> reconnect() async {
    if (_closed) {
      throw StateError('OmniCoreIpcClient закрыт');
    }
    _generation++;
    final transport = _transport;
    _transport = null;
    final sub = _incomingSub;
    _incomingSub = null;
    if (sub != null) {
      await sub.cancel();
    }
    if (transport != null) {
      try {
        await transport.close();
      } catch (_) {
        // Транспорт мог быть уже закрыт.
      }
    }
    await _ensureConnected();
  }

  void _onChunk(int generation, List<int> chunk) {
    if (generation != _generation || _closed) {
      return;
    }
    try {
      for (final message in _decoder.addChunk(chunk)) {
        _dispatch(generation, message);
      }
    } on OmniCoreProtocolException catch (error) {
      _handleDisconnect(generation, error);
    }
  }

  void _dispatch(int generation, Map<String, Object?> message) {
    if (generation != _generation) {
      return;
    }
    final rawId = message['id'];
    final hasMethod = message['method'] is String;
    if (rawId is int) {
      final completer = _pending.remove(rawId);
      if (completer == null) {
        // Ответ на неизвестный/повторный id не должен ломать соединение.
        return;
      }
      final error = message['error'];
      if (error != null) {
        final errorMap = error is Map
            ? Map<String, Object?>.from(error)
            : <String, Object?>{};
        final code = errorMap['code'];
        final text = errorMap['message'];
        completer.completeError(
          OmniCoreRpcException(
            code: code is int ? code : -32000,
            message: text is String ? text : '$error',
            data: errorMap['data'],
          ),
        );
        return;
      }
      final result = message['result'];
      if (result is Map) {
        completer.complete(Map<String, Object?>.from(result));
      } else if (result == null) {
        completer.complete(<String, Object?>{});
      } else {
        completer.complete(<String, Object?>{'value': result});
      }
      return;
    }
    if (hasMethod && !_notifications.isClosed) {
      final paramsRaw = message['params'];
      _notifications.add(
        OmniCoreNotification(
          method: message['method'] as String,
          params: paramsRaw is Map
              ? Map<String, Object?>.from(paramsRaw)
              : <String, Object?>{},
        ),
      );
    }
  }

  void _handleDisconnect(int generation, Object error) {
    if (generation != _generation) {
      return;
    }
    _generation++;
    final pending = _pending.values.toList();
    _pending.clear();
    for (final completer in pending) {
      if (!completer.isCompleted) {
        completer.completeError(error);
      }
    }
    final transport = _transport;
    _transport = null;
    final sub = _incomingSub;
    _incomingSub = null;
    if (sub != null) {
      unawaited(sub.cancel());
    }
    if (transport != null) {
      unawaited(transport.close().catchError((_) {}));
    }
  }

  Future<void> _disposeTransport() async {
    final transport = _transport;
    _transport = null;
    final sub = _incomingSub;
    _incomingSub = null;
    if (sub != null) {
      await sub.cancel();
    }
    if (transport != null) {
      try {
        await transport.close();
      } catch (_) {
        // Транспорт мог быть уже закрыт.
      }
    }
  }

  /// Выполняет JSON-RPC запрос и возвращает `result` (объект).
  ///
  /// Бросает [OmniCoreRpcException] (ошибка хоста), [OmniCoreIpcDisconnected]
  /// (обрыв), [TimeoutException] (таймаут запроса).
  Future<Map<String, Object?>> call(
    String method, [
    Map<String, Object?> params = const <String, Object?>{},
  ]) async {
    if (_closed) {
      throw StateError('OmniCoreIpcClient закрыт');
    }
    await _ensureConnected();
    final transport = _transport;
    if (transport == null) {
      throw const OmniCoreIpcDisconnected();
    }
    final id = ++_nextId;
    final completer = Completer<Map<String, Object?>>();
    _pending[id] = completer;
    final frame = _codec.encodeFrame(<String, Object?>{
      'jsonrpc': '2.0',
      'id': id,
      'method': method,
      'params': params,
    });
    try {
      await transport.send(frame);
    } catch (error) {
      _pending.remove(id);
      if (!completer.isCompleted) {
        completer.completeError(
          OmniCoreIpcDisconnected('Отправка $method не удалась: $error'),
        );
      }
      _handleDisconnect(_generation, OmniCoreIpcDisconnected('$error'));
    }
    try {
      return await completer.future.timeout(requestTimeout);
    } on TimeoutException {
      _pending.remove(id);
      rethrow;
    }
  }

  /// `core.heartbeat`.
  Future<OmniCoreHeartbeat> heartbeat() async {
    final result = await call(OmniCoreContractV1.methodHeartbeat);
    return OmniCoreHeartbeat.fromResult(result);
  }

  /// Закрывает клиент и транспорт; повторные вызовы безопасны.
  Future<void> close() async {
    if (_closed) {
      return;
    }
    _closed = true;
    _generation++;
    final pending = _pending.values.toList();
    _pending.clear();
    for (final completer in pending) {
      if (!completer.isCompleted) {
        completer.completeError(const OmniCoreIpcDisconnected('Клиент закрыт'));
      }
    }
    await _disposeTransport();
    await _notifications.close();
  }
}

/// In-memory транспорт для тестов: двунаправленная очередь байтов.
///
/// Позволяет эмулировать произвольное дробление кадров, обрыв и задержки.
class OmniCoreLoopbackTransport implements OmniCoreIpcTransport {
  OmniCoreLoopbackTransport();

  final StreamController<List<int>> _incoming =
      StreamController<List<int>>.broadcast();
  final List<List<int>> sentFrames = <List<int>>[];
  void Function(List<int> frame)? onSend;
  bool _connected = false;
  bool _closed = false;

  @override
  Future<void> connect() async {
    if (_closed) {
      throw const OmniCoreTransportException('Транспорт закрыт');
    }
    _connected = true;
  }

  @override
  Future<void> send(List<int> frame) async {
    if (!_connected || _closed) {
      throw const OmniCoreTransportException('Нет соединения');
    }
    final copy = List<int>.from(frame);
    sentFrames.add(copy);
    onSend?.call(copy);
  }

  @override
  Stream<List<int>> get incoming => _incoming.stream;

  @override
  bool get isConnected => _connected && !_closed;

  /// Доставляет байты «от хоста» в клиент.
  void inject(List<int> bytes) {
    if (!_incoming.isClosed) {
      _incoming.add(bytes);
    }
  }

  /// Имитирует обрыв соединения со стороны хоста.
  void dropConnection() {
    _connected = false;
    if (!_incoming.isClosed) {
      _incoming.addError(const OmniCoreTransportException('pipe closed'));
      _incoming.close();
    }
  }

  @override
  Future<void> close() async {
    _closed = true;
    _connected = false;
    if (!_incoming.isClosed) {
      await _incoming.close();
    }
  }
}

/// Открывает клиент с переданным транспортом и устанавливает соединение.
Future<OmniCoreIpcClient> openOmniCoreIpcClient({
  required OmniCoreTransportFactory transportFactory,
  Duration requestTimeout = const Duration(seconds: 5),
  Duration connectTimeout = const Duration(seconds: 2),
}) async {
  final client = OmniCoreIpcClient(
    transportFactory: transportFactory,
    requestTimeout: requestTimeout,
    connectTimeout: connectTimeout,
  );
  await client.connect();
  return client;
}

/// Хелпер для тестов: кодирует JSON в кадр.
List<int> encodeOmniCoreJsonFrame(Object? message) =>
    const OmniCoreJsonRpcCodec().encodeFrame(message);

/// Хелпер для тестов: декодирует один кадр из байтов (или null).
Map<String, Object?>? tryDecodeOmniCoreFrame(List<int> bytes) {
  try {
    final frames = OmniCoreFrameDecoder().addChunk(bytes);
    if (frames.isEmpty) {
      return null;
    }
    return frames.first;
  } on OmniCoreProtocolException {
    return null;
  } on FormatException {
    return null;
  }
}

/// Экспорт utf8 для тестов, ожидающих ручной разбор кадров.
String decodeOmniCoreFramePayload(List<int> frame) =>
    utf8.decode(frame.sublist(4));
