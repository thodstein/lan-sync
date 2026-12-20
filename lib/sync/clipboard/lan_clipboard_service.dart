/// LAN Clipboard: общий зашифрованный буфер обмена между ПК и Android (E2EE).
library;

import 'dart:async';

import '../../core/database/app_database.dart';
import '../../core/models/enums.dart';
import '../../core/models/file_models.dart';
import '../../core/utils/clipboard_port.dart';
import '../../network/transport/secure_connection.dart';

/// Ошибка LAN Clipboard.
class ClipboardException implements Exception {
  const ClipboardException(this.message);

  final String message;

  @override
  String toString() => 'ClipboardException: $message';
}

/// Отправка и приём скопированного текста/ссылок по зашифрованному соединению
/// с автоочисткой локального буфера через настраиваемый интервал.
class LanClipboardService {
  LanClipboardService({
    required AppDatabase db,
    ClipboardPort clipboard = const SystemClipboardPort(),
    DateTime Function()? clock,
  })  : _db = db,
        _clipboard = clipboard,
        _clock = clock ?? DateTime.now;

  final AppDatabase _db;
  final ClipboardPort _clipboard;
  final DateTime Function() _clock;

  final StreamController<ClipboardEvent> _eventsController =
      StreamController<ClipboardEvent>.broadcast();
  final List<ClipboardEvent> _history = <ClipboardEvent>[];
  SecureConnection? _activeConnection;
  Timer? _localClearTimer;

  /// Поток событий LAN Clipboard (отправленные и полученные).
  Stream<ClipboardEvent> get events => _eventsController.stream;

  /// Последние события (новые первыми).
  List<ClipboardEvent> get history => List<ClipboardEvent>.unmodifiable(_history);

  bool get hasConnection {
    final connection = _activeConnection;
    return connection != null &&
        !connection.isClosed &&
        connection.isHandshakeComplete;
  }

  /// Задаёт активное соединение (вызывается движком синхронизации).
  void setActiveConnection(SecureConnection? connection) {
    _activeConnection = connection;
  }

  Future<int> _autoClearSeconds() async {
    try {
      final settings = await _db.getSettings();
      final value = settings.clipboardAutoClearSeconds;
      return value <= 0 ? 30 : value;
    } catch (_) {
      return 30;
    }
  }

  /// Включён ли авторежим (полученный текст сразу кладётся в буфер обмена).
  Future<bool> isAutoReceiveEnabled() async =>
      (await _db.getKv(KvKeys.clipboardAutoReceive, defaultValue: 'true')) != 'false';

  /// Включает/выключает авторежим приёма.
  Future<void> setAutoReceiveEnabled(bool enabled) =>
      _db.setKv(KvKeys.clipboardAutoReceive, enabled ? 'true' : 'false');

  /// Читает локальный буфер обмена.
  Future<String?> readLocalClipboard() => _clipboard.read();

  /// Отправляет текущее содержимое буфера обмена на сопряжённое устройство.
  Future<String> sendCurrentClipboard() async {
    final text = await _clipboard.read();
    if (text == null || text.trim().isEmpty) {
      throw const ClipboardException('Буфер обмена пуст');
    }
    await sendText(text);
    return text;
  }

  /// Отправляет текст/ссылку по E2EE-каналу и планирует автоочистку буфера.
  Future<void> sendText(String text) async {
    if (text.trim().isEmpty) {
      throw const ClipboardException('Нет текста для отправки');
    }
    final connection = _activeConnection;
    if (connection == null || connection.isClosed || !connection.isHandshakeComplete) {
      throw const ClipboardException(
        'Нет активного защищённого соединения. Выполните синхронизацию или подключитесь к сопряжённому устройству.',
      );
    }
    final seconds = await _autoClearSeconds();
    await connection.request(
      'clipboard_push',
      params: <String, dynamic>{
        'text': text,
        'autoClearSeconds': seconds,
        'sentAt': _clock().toUtc().millisecondsSinceEpoch,
      },
      timeout: const Duration(seconds: 10),
    );
    final event = ClipboardEvent(
      text: text,
      receivedAt: _clock().toUtc(),
      outgoing: true,
      senderName: 'Это устройство',
      autoClearedAfterSeconds: seconds,
    );
    _record(event);
    _scheduleLocalClear(text, seconds);
    await _log(
      fileName: _preview(text),
      direction: 'clipboard',
      message: 'Текст отправлен через LAN Clipboard; автоочистка буфера через $seconds с.',
    );
  }

  /// Обрабатывает входящий `clipboard_push` от партнёра.
  Future<void> handleIncomingPush(
    SecureConnection connection,
    Map<String, dynamic> params,
  ) async {
    final text = params['text'];
    if (text is! String || text.isEmpty) {
      return;
    }
    final requestedSeconds = (params['autoClearSeconds'] as num?)?.toInt();
    final seconds = (requestedSeconds != null && requestedSeconds > 0)
        ? requestedSeconds
        : await _autoClearSeconds();
    final autoReceive = await isAutoReceiveEnabled();
    if (autoReceive) {
      await _clipboard.write(text);
      _scheduleLocalClear(text, seconds);
    }
    final senderName = connection.peer?.name ?? 'Сопряжённое устройство';
    final event = ClipboardEvent(
      text: text,
      receivedAt: _clock().toUtc(),
      outgoing: false,
      senderName: senderName,
      autoClearedAfterSeconds: seconds,
    );
    _record(event);
    await _log(
      fileName: _preview(text),
      direction: 'clipboard',
      message: autoReceive
          ? 'Текст получен через LAN Clipboard и помещён в буфер; автоочистка через $seconds с.'
          : 'Текст получен через LAN Clipboard (авторежим выключен, буфер не изменён).',
    );
  }

  void _scheduleLocalClear(String value, int seconds) {
    _localClearTimer?.cancel();
    _localClearTimer = Timer(Duration(seconds: seconds), () async {
      try {
        final current = await _clipboard.read();
        if (current == value) {
          await _clipboard.write('');
        }
      } catch (_) {
        // ОС может запретить доступ к буферу из фона — попытка очистки выполнена.
      }
    });
  }

  void _record(ClipboardEvent event) {
    _history.insert(0, event);
    if (_history.length > 20) {
      _history.removeRange(20, _history.length);
    }
    if (!_eventsController.isClosed) {
      _eventsController.add(event);
    }
  }

  String _preview(String text) {
    final singleLine = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (singleLine.length <= 40) {
      return singleLine;
    }
    return '${singleLine.substring(0, 40)}…';
  }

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
      // Журнал не должен ломать LAN Clipboard.
    }
  }

  /// Освобождает ресурсы и отменяет таймер автоочистки.
  Future<void> dispose() async {
    _localClearTimer?.cancel();
    _localClearTimer = null;
    if (!_eventsController.isClosed) {
      await _eventsController.close();
    }
  }
}
