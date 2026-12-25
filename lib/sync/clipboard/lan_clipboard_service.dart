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
  }) : _db = db,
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
  Timer? _autoSendTimer;
  String? _lastAutoSentText;

  /// Поток событий LAN Clipboard (отправленные и полученные).
  Stream<ClipboardEvent> get events => _eventsController.stream;

  /// Срок хранения событий LAN Clipboard в памяти (новые первыми).
  static const Duration historyTtl = Duration(hours: 24);

  /// Последние события (новые первыми), не старше [historyTtl].
  List<ClipboardEvent> get history {
    _pruneHistory();
    return List<ClipboardEvent>.unmodifiable(_history);
  }

  /// Очищает локальную историю событий LAN Clipboard.
  void clearHistory() {
    _history.clear();
  }

  void _pruneHistory() {
    final now = _clock().toUtc();
    _history.removeWhere(
      (event) => now.difference(event.receivedAt) > historyTtl,
    );
  }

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
      (await _db.getKv(KvKeys.clipboardAutoReceive, defaultValue: 'true')) !=
      'false';

  /// Включает/выключает авторежим приёма.
  Future<void> setAutoReceiveEnabled(bool enabled) =>
      _db.setKv(KvKeys.clipboardAutoReceive, enabled ? 'true' : 'false');

  /// Включена ли opt-in автоотправка локального буфера при копировании.
  Future<bool> isAutoSendEnabled() async =>
      (await _db.getKv(KvKeys.clipboardAutoSend, defaultValue: 'false')) ==
      'true';

  Future<void> setAutoSendEnabled(bool enabled) =>
      _db.setKv(KvKeys.clipboardAutoSend, enabled ? 'true' : 'false');

  Future<bool> isAutoSendPaused() async =>
      (await _db.getKv(
        KvKeys.clipboardAutoSendPaused,
        defaultValue: 'false',
      )) ==
      'true';

  Future<void> setAutoSendPaused(bool paused) =>
      _db.setKv(KvKeys.clipboardAutoSendPaused, paused ? 'true' : 'false');

  /// Максимальная длина текста для автоотправки (защита от утечки больших
  /// документов и буферов).
  static const int autoSendMaxChars = 4000;

  /// Грубый фильтр секретных строк: пароли, токены, ключи, PIN и т.п. не
  /// отправляются автоматически (пользователь может отправить вручную).
  static bool isSensitiveAutoSendText(String text) {
    final lower = text.toLowerCase();
    return RegExp(
      '(password|passwd|\\u043f\\u0430\\u0440\\u043e\\u043b\\u044c|'
      '\\u043f\\u0430\\u0440\\u043e\\u043b\\u0438|passcode|token|'
      '\\u0442\\u043e\\u043a\\u0435\\u043d|secret|\\u0441\\u0435\\u043a\\u0440\\u0435\\u0442|'
      'api[_-]?key|private[ _-]?key|seed phrase|recovery key|'
      'pin\\s*[:=]|\\u043f\\u0438\\u043d\\s*[:=]|cvv|cvc|card number|'
      '\\u043d\\u043e\\u043c\\u0435\\u0440 \\u043a\\u0430\\u0440\\u0442\\u044b)',
      caseSensitive: false,
    ).hasMatch(lower);
  }

  /// Один шаг автоотправки: читает буфер и отправляет, если включено,
  /// соединение активно, текст не секретный и не повторяет предыдущий.
  Future<bool> tickAutoSend() async {
    try {
      if (!await isAutoSendEnabled() ||
          await isAutoSendPaused() ||
          !hasConnection) {
        return false;
      }
      final text = await _clipboard.read();
      if (text == null) {
        return false;
      }
      final trimmed = text.trim();
      if (trimmed.isEmpty ||
          trimmed.length > autoSendMaxChars ||
          isSensitiveAutoSendText(trimmed) ||
          text == _lastAutoSentText) {
        return false;
      }
      await sendText(text);
      _lastAutoSentText = text;
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Запускает периодический watcher автоотправки (вызывается из main).
  void startAutoSendWatcher({Duration interval = const Duration(seconds: 3)}) {
    _autoSendTimer?.cancel();
    _autoSendTimer = Timer.periodic(interval, (_) {
      unawaited(tickAutoSend());
    });
  }

  void stopAutoSendWatcher() {
    _autoSendTimer?.cancel();
    _autoSendTimer = null;
  }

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
    if (connection == null ||
        connection.isClosed ||
        !connection.isHandshakeComplete) {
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
      fileName: _logPreview(text),
      direction: 'clipboard',
      message:
          'Текст отправлен через LAN Clipboard; автоочистка буфера через $seconds с.',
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
      fileName: _logPreview(text),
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
    _pruneHistory();
    if (_history.length > 20) {
      _history.removeRange(20, _history.length);
    }
    if (!_eventsController.isClosed) {
      _eventsController.add(event);
    }
  }

  /// Превью для журнала: секретные строки маскируются, чтобы пароли/токены
  /// не оставались в истории синхронизации.
  String _logPreview(String text) {
    if (isSensitiveAutoSendText(text)) {
      return 'Содержимое скрыто (похоже на секрет)';
    }
    return _preview(text);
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
    stopAutoSendWatcher();
    if (!_eventsController.isClosed) {
      await _eventsController.close();
    }
  }
}
