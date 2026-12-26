/// LAN Clipboard: общий зашифрованный буфер обмена между ПК и Android (E2EE).
library;

import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart' as crypto_hash;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../core/crypto/crypto_service.dart';
import '../../core/database/app_database.dart';
import '../../core/models/enums.dart';
import '../../core/models/file_models.dart';
import '../../core/utils/clipboard_port.dart';
import '../../core/utils/path_sanitizer.dart';
import '../../network/transport/file_transfer.dart';
import '../../network/transport/secure_connection.dart';
import '../../network/transport/transfer_tuning.dart';

export '../../core/utils/clipboard_port.dart' show ClipboardException;

/// Отправка и приём скопированного текста, изображений и файлов по
/// зашифрованному соединению с автоочисткой локального буфера через
/// настраиваемый интервал.
class LanClipboardService {
  LanClipboardService({
    required AppDatabase db,
    ClipboardPort clipboard = const SystemClipboardPort(),
    RichClipboardPort? richPort,
    DateTime Function()? clock,
    Future<Directory> Function()? incomingDirProvider,
  }) : _db = db,
       _clipboard = clipboard,
       _richPort = _resolveRichPort(clipboard, richPort),
       _clock = clock ?? DateTime.now,
       _incomingDirProvider = incomingDirProvider {
    unawaited(cleanupClipboardTemp());
  }

  static RichClipboardPort? _resolveRichPort(
    ClipboardPort clipboard,
    RichClipboardPort? richPort,
  ) {
    if (richPort != null) {
      return richPort;
    }
    final candidate = clipboard;
    if (candidate is RichClipboardPort) {
      return candidate as RichClipboardPort;
    }
    return null;
  }

  final AppDatabase _db;
  final ClipboardPort _clipboard;
  final RichClipboardPort? _richPort;
  final DateTime Function() _clock;
  final Future<Directory> Function()? _incomingDirProvider;

  /// Rich-порт буфера обмена (изображения/файлы), если доступен.
  RichClipboardPort? get richPort => _richPort;

  final StreamController<ClipboardEvent> _eventsController =
      StreamController<ClipboardEvent>.broadcast();
  final List<ClipboardEvent> _history = <ClipboardEvent>[];
  final List<Timer> _richClearTimers = <Timer>[];
  final Map<String, List<String>> _fileBatches = <String, List<String>>{};
  final Map<String, int> _fileBatchBytes = <String, int>{};
  SecureConnection? _activeConnection;
  Timer? _localClearTimer;
  Timer? _autoSendTimer;
  String? _lastAutoSentText;
  String? _lastAutoSentRichKey;

  /// Поток событий LAN Clipboard (отправленные и полученные).
  Stream<ClipboardEvent> get events => _eventsController.stream;

  /// Срок хранения событий LAN Clipboard в памяти (новые первыми).
  static const Duration historyTtl = Duration(hours: 24);

  /// Лимиты rich-буфера обмена (изображения и файлы).
  static const int maxClipboardImageBytes = 16 * 1024 * 1024;
  static const int maxClipboardFiles = 20;
  static const int maxClipboardFileBytes = 100 * 1024 * 1024;
  static const int maxClipboardTotalBytes = 200 * 1024 * 1024;

  /// KV-ключи opt-in приёма/отправки изображений и файлов (локальные).
  static const String kvAutoReceiveFiles = 'clipboard_auto_receive_files';
  static const String kvAutoSendFiles = 'clipboard_auto_send_files';

  static const Map<String, String> _mimeByExtension = <String, String>{
    '.png': 'image/png',
    '.jpg': 'image/jpeg',
    '.jpeg': 'image/jpeg',
    '.gif': 'image/gif',
    '.webp': 'image/webp',
    '.bmp': 'image/bmp',
    '.heic': 'image/heic',
    '.heif': 'image/heif',
    '.txt': 'text/plain',
    '.md': 'text/markdown',
    '.json': 'application/json',
    '.pdf': 'application/pdf',
    '.zip': 'application/zip',
  };

  /// Определяет MIME-тип по расширению имени файла.
  static String mimeForClipboardFileName(
    String fileName, {
    String kind = 'file',
  }) {
    final lower = fileName.toLowerCase();
    for (final entry in _mimeByExtension.entries) {
      if (lower.endsWith(entry.key)) {
        return entry.value;
      }
    }
    return kind == 'image' ? 'image/*' : 'application/octet-stream';
  }

  /// Последние события (новые первыми), не старше [historyTtl].
  List<ClipboardEvent> get history {
    _pruneHistory();
    return List<ClipboardEvent>.unmodifiable(_history);
  }

  /// Очищает локальную историю событий LAN Clipboard.
  void clearHistory() {
    _history.clear();
    _fileBatches.clear();
    _fileBatchBytes.clear();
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

  /// Включён ли opt-in приём изображений и файлов в системный буфер (default
  /// false: без согласия файлы не попадают в буфер обмена).
  Future<bool> isAutoReceiveFilesEnabled() async =>
      (await _db.getKv(kvAutoReceiveFiles, defaultValue: 'false')) == 'true';

  Future<void> setAutoReceiveFilesEnabled(bool enabled) =>
      _db.setKv(kvAutoReceiveFiles, enabled ? 'true' : 'false');

  /// Включена ли opt-in автоотправка копируемых изображений и файлов.
  Future<bool> isAutoSendFilesEnabled() async =>
      (await _db.getKv(kvAutoSendFiles, defaultValue: 'false')) == 'true';

  Future<void> setAutoSendFilesEnabled(bool enabled) =>
      _db.setKv(kvAutoSendFiles, enabled ? 'true' : 'false');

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
  /// соединение активно, содержимое не секретное и не повторяет предыдущее.
  ///
  /// Текстовый канал и rich-канал (изображения/файлы) включаются отдельными
  /// opt-in переключателями; пауза действует на оба.
  Future<bool> tickAutoSend() async {
    try {
      final textEnabled = await isAutoSendEnabled();
      final filesEnabled = await isAutoSendFilesEnabled();
      if ((!textEnabled && !filesEnabled) ||
          await isAutoSendPaused() ||
          !hasConnection) {
        return false;
      }
      if (filesEnabled) {
        final snapshot = await _readRichSnapshotSafe();
        if (snapshot != null) {
          if (snapshot.kind == ClipboardPayloadKind.image) {
            final image = snapshot.image;
            if (image != null && image.path.trim().isNotEmpty) {
              String key;
              try {
                key = 'image:${await _sha256File(File(image.path))}';
              } catch (_) {
                key = 'image:${image.path}:${image.size ?? ''}';
              }
              if (key == _lastAutoSentRichKey) {
                return false;
              }
              await sendImage(image.path, mime: image.mime);
              _lastAutoSentRichKey = key;
              return true;
            }
          } else if (snapshot.kind == ClipboardPayloadKind.files) {
            final paths = snapshot.files
                .map((file) => file.path)
                .where((path) => path.trim().isNotEmpty)
                .toList(growable: false);
            if (paths.isNotEmpty) {
              // Имя+размер стабильны между копиями нативной буферной копии.
              final key =
                  'files:${snapshot.files.map((file) => '${file.name}:${file.size ?? ''}').join('|')}';
              if (key == _lastAutoSentRichKey) {
                return false;
              }
              await sendFiles(paths);
              _lastAutoSentRichKey = key;
              return true;
            }
          }
        }
      }
      if (!textEnabled) {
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

  Future<ClipboardSnapshot?> _readRichSnapshotSafe() async {
    final rich = _richPort;
    if (rich == null) {
      return null;
    }
    try {
      return await rich.readRich(limits: const ClipboardLimits());
    } catch (_) {
      return null;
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

  /// Читает локальный буфер обмена (текст).
  Future<String?> readLocalClipboard() => _clipboard.read();

  /// Читает rich-снимок локального буфера обмена (изображение/файлы/текст).
  Future<ClipboardSnapshot?> readRichClipboard() => _readRichSnapshotSafe();

  /// Читает текущее содержимое буфера обмена: сначала rich-снимок, затем
  /// текстовый fallback. Возвращает `null`, если буфер пуст.
  Future<ClipboardSnapshot?> readCurrentClipboard() async {
    final rich = await _readRichSnapshotSafe();
    if (rich != null && rich.kind != null) {
      return rich;
    }
    try {
      final text = await _clipboard.read();
      if (text != null && text.trim().isNotEmpty) {
        return ClipboardSnapshot(
          kind: ClipboardPayloadKind.text,
          text: text,
          availableKinds: const <ClipboardPayloadKind>{
            ClipboardPayloadKind.text,
          },
        );
      }
    } catch (_) {
      // Буфер может быть недоступен из фона.
    }
    return null;
  }

  /// Отправляет текущее содержимое буфера обмена на сопряжённое устройство
  /// (текст; для rich-содержимого используйте [sendCurrentClipboardRich]).
  Future<String> sendCurrentClipboard() async {
    final text = await _clipboard.read();
    if (text == null || text.trim().isEmpty) {
      throw const ClipboardException('Буфер обмена пуст');
    }
    await sendText(text);
    return text;
  }

  /// Отправляет текущее содержимое буфера обмена любого типа (текст,
  /// изображение или файлы).
  Future<ClipboardSnapshot?> sendCurrentClipboardRich() async {
    final snapshot = await readCurrentClipboard();
    if (snapshot == null || snapshot.kind == null) {
      throw const ClipboardException('Буфер обмена пуст');
    }
    await sendSnapshot(snapshot);
    return snapshot;
  }

  /// Отправляет снимок буфера обмена, определив тип по [snapshot.kind].
  Future<void> sendSnapshot(ClipboardSnapshot snapshot) async {
    switch (snapshot.kind) {
      case ClipboardPayloadKind.text:
        await sendText(snapshot.text ?? '');
      case ClipboardPayloadKind.image:
        final image = snapshot.image;
        if (image == null || image.path.trim().isEmpty) {
          throw const ClipboardException('В буфере обмена нет изображения');
        }
        await sendImage(image.path, mime: image.mime);
      case ClipboardPayloadKind.files:
        final paths = snapshot.files
            .map((file) => file.path)
            .where((path) => path.trim().isNotEmpty)
            .toList(growable: false);
        if (paths.isEmpty) {
          throw const ClipboardException('В буфере обмена нет файлов');
        }
        await sendFiles(paths);
      case null:
        throw const ClipboardException('Буфер обмена пуст');
    }
  }

  /// Помещает снимок в локальный системный буфер обмена.
  Future<void> pasteClipboardSnapshot(ClipboardSnapshot snapshot) async {
    switch (snapshot.kind) {
      case ClipboardPayloadKind.text:
        final text = snapshot.text ?? '';
        final rich = _richPort;
        if (rich != null) {
          await rich.writeText(text);
        } else {
          await _clipboard.write(text);
        }
      case ClipboardPayloadKind.image:
        final image = snapshot.image;
        final rich = _richPort;
        if (image == null || image.path.trim().isEmpty) {
          throw const ClipboardException('В буфере обмена нет изображения');
        }
        if (rich == null) {
          throw const ClipboardException(
            'Буфер обмена с файлами недоступен на этой платформе',
          );
        }
        await rich.writeImage(image.path, image.mime);
      case ClipboardPayloadKind.files:
        final paths = snapshot.files
            .map((file) => file.path)
            .where((path) => path.trim().isNotEmpty)
            .toList(growable: false);
        final rich = _richPort;
        if (paths.isEmpty) {
          throw const ClipboardException('В буфере обмена нет файлов');
        }
        if (rich == null) {
          throw const ClipboardException(
            'Буфер обмена с файлами недоступен на этой платформе',
          );
        }
        await rich.writeFiles(paths);
      case null:
        throw const ClipboardException('Буфер обмена пуст');
    }
  }

  /// Отправляет текст/ссылку по E2EE-каналу и планирует автоочистку буфера.
  Future<void> sendText(String text) async {
    if (text.trim().isEmpty) {
      throw const ClipboardException('Нет текста для отправки');
    }
    final connection = _requireConnection();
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

  SecureConnection _requireConnection() {
    final connection = _activeConnection;
    if (connection == null ||
        connection.isClosed ||
        !connection.isHandshakeComplete) {
      throw const ClipboardException(
        'Нет активного защищённого соединения. Выполните синхронизацию или подключитесь к сопряжённому устройству.',
      );
    }
    return connection;
  }

  /// Отправляет изображение из локального файла по E2EE-каналу.
  Future<void> sendImage(String path, {String? mime}) async {
    final trimmed = path.trim();
    if (trimmed.isEmpty) {
      throw const ClipboardException('Не выбрано изображение для отправки');
    }
    final file = File(trimmed);
    if (!await file.exists()) {
      throw const ClipboardException('Файл изображения не найден');
    }
    final size = await file.length();
    if (size <= 0) {
      throw const ClipboardException('Файл изображения пуст');
    }
    if (size > maxClipboardImageBytes) {
      throw const ClipboardException(
        'Изображение больше 16 МБ и не может быть отправлено',
      );
    }
    final fileName = PathSanitizer.sanitizeFileName(p.basename(trimmed));
    final resolvedMime = (mime != null && mime.trim().startsWith('image/'))
        ? mime.trim()
        : mimeForClipboardFileName(fileName, kind: 'image');
    if (resolvedMime == 'image/*') {
      throw const ClipboardException(
        'Поддерживаются изображения PNG, JPEG, GIF, WebP и BMP',
      );
    }
    final connection = _requireConnection();
    final seconds = await _autoClearSeconds();
    try {
      await _sendFilePayload(
        connection: connection,
        path: trimmed,
        kind: 'image',
        fileName: fileName,
        mime: resolvedMime,
        size: size,
      );
    } catch (_) {
      await _log(
        fileName: _logPreview(fileName),
        direction: 'clipboard',
        message: 'Ошибка отправки изображения через LAN Clipboard.',
        status: SyncLogStatus.error.name,
      );
      rethrow;
    }
    final event = ClipboardEvent(
      text: '',
      receivedAt: _clock().toUtc(),
      outgoing: true,
      senderName: 'Это устройство',
      autoClearedAfterSeconds: seconds,
      kind: ClipboardPayloadKind.image,
      imageName: fileName,
      size: size,
    );
    _record(event);
    await _log(
      fileName: _logPreview(fileName),
      direction: 'clipboard',
      message:
          'Изображение отправлено через LAN Clipboard; автоочистка буфера получателя через $seconds с.',
    );
  }

  /// Отправляет список файлов по E2EE-каналу (единым пакетом).
  Future<void> sendFiles(List<String> paths) async {
    final cleaned = paths
        .map((path) => path.trim())
        .where((path) => path.isNotEmpty)
        .toList(growable: false);
    if (cleaned.isEmpty) {
      throw const ClipboardException('Не выбраны файлы для отправки');
    }
    if (cleaned.length > maxClipboardFiles) {
      throw const ClipboardException(
        'Можно отправить не более $maxClipboardFiles файлов',
      );
    }
    final sizes = <int>[];
    final names = <String>[];
    var total = 0;
    for (final path in cleaned) {
      final file = File(path);
      if (!await file.exists()) {
        throw const ClipboardException('Один из выбранных файлов не найден');
      }
      final size = await file.length();
      final name = PathSanitizer.sanitizeFileName(p.basename(path));
      if (size > maxClipboardFileBytes) {
        throw ClipboardException(
          'Файл «$name» больше 100 МБ и не может быть отправлен',
        );
      }
      total += size;
      if (total > maxClipboardTotalBytes) {
        throw const ClipboardException('Суммарный размер файлов больше 200 МБ');
      }
      sizes.add(size);
      names.add(name);
    }
    final connection = _requireConnection();
    final seconds = await _autoClearSeconds();
    final batchId = cleaned.length > 1 ? _randomHex(8) : null;
    for (var index = 0; index < cleaned.length; index++) {
      final path = cleaned[index];
      final fileName = names[index];
      final size = sizes[index];
      final mime = mimeForClipboardFileName(fileName);
      try {
        await _sendFilePayload(
          connection: connection,
          path: path,
          kind: 'file',
          fileName: fileName,
          mime: mime,
          size: size,
          batchId: batchId,
          batchIndex: batchId == null ? null : index,
          batchTotal: batchId == null ? null : cleaned.length,
        );
      } catch (_) {
        await _log(
          fileName: _logPreview(fileName),
          direction: 'clipboard',
          message: 'Ошибка отправки файла через LAN Clipboard.',
          status: SyncLogStatus.error.name,
        );
        rethrow;
      }
    }
    final event = ClipboardEvent(
      text: '',
      receivedAt: _clock().toUtc(),
      outgoing: true,
      senderName: 'Это устройство',
      autoClearedAfterSeconds: seconds,
      kind: ClipboardPayloadKind.files,
      fileName: names.first,
      fileCount: names.length,
      size: total,
    );
    _record(event);
    await _log(
      fileName: _logPreview(names.first),
      direction: 'clipboard',
      message:
          'Файлы отправлены через LAN Clipboard (${names.length} шт.); автоочистка буфера получателя через $seconds с.',
    );
  }

  Future<void> _sendFilePayload({
    required SecureConnection connection,
    required String path,
    required String kind,
    required String fileName,
    required String mime,
    required int size,
    String? batchId,
    int? batchIndex,
    int? batchTotal,
  }) async {
    final file = File(path);
    final sha256 = await _sha256File(file);
    final transferId = _randomHex(16);
    final beginParams = <String, dynamic>{
      'transferId': transferId,
      'kind': kind,
      'fileName': fileName,
      'mime': mime,
      'size': size,
      'sha256': sha256,
    };
    if (batchId != null) {
      beginParams['batchId'] = batchId;
      beginParams['batchIndex'] = batchIndex ?? 0;
      beginParams['batchTotal'] = batchTotal ?? 1;
    }
    var began = false;
    var finished = false;
    try {
      final begin = await connection.request(
        'clipboard_file_begin',
        params: beginParams,
        timeout: const Duration(seconds: 20),
      );
      if (begin['ok'] != true) {
        throw ClipboardException(
          '${begin['error'] ?? 'Партнёр отклонил передачу файла'}',
        );
      }
      began = true;
      await FileTransferSender.sendFile(
        connection: connection,
        transferId: transferId,
        file: file,
        remoteRelativePath: fileName,
        category: FileCategory.custom,
        sha256: sha256,
        size: size,
        chunkSize: CryptoService.defaultChunkSize,
        compress: shouldCompressFile(fileName, true),
      );
      final finish = await connection.request(
        'clipboard_file_finish',
        params: <String, dynamic>{'transferId': transferId},
        timeout: const Duration(minutes: 2),
      );
      if (finish['ok'] != true) {
        throw ClipboardException(
          '${finish['error'] ?? 'Партнёр не подтвердил приём файла'}',
        );
      }
      finished = true;
    } on ClipboardException {
      await _abortClipboardTransfer(connection, transferId, began && !finished);
      rethrow;
    } catch (_) {
      await _abortClipboardTransfer(connection, transferId, began && !finished);
      throw const ClipboardException('Не удалось передать файл по E2EE-каналу');
    }
  }

  Future<void> _abortClipboardTransfer(
    SecureConnection connection,
    String transferId,
    bool shouldAbort,
  ) async {
    if (!shouldAbort || connection.isClosed) {
      return;
    }
    try {
      await connection.request(
        'clipboard_file_abort',
        params: <String, dynamic>{'transferId': transferId},
        timeout: const Duration(seconds: 5),
      );
    } catch (_) {
      // Соединение могло закрыться — отмена не критична.
    }
  }

  Future<String> _sha256File(File file) async {
    final digest = await crypto_hash.sha256.bind(file.openRead()).first;
    return digest.toString();
  }

  String _randomHex(int bytes) {
    final random = Random.secure();
    final buffer = StringBuffer();
    for (var i = 0; i < bytes; i++) {
      buffer.write(random.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }

  /// Обрабатывает входящий `clipboard_push` от партнёра.
  Future<void> handleIncomingPush(
    SecureConnection? connection,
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
    final senderName = connection?.peer?.name ?? 'Сопряжённое устройство';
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

  /// Обрабатывает входящий файл/изображение, принятый движком в temp.
  ///
  /// Без включённого `clipboard_auto_receive_files` файл удаляется, а приём
  /// отклоняется исключением [ClipboardException].
  Future<void> handleIncomingFile(
    SecureConnection? connection, {
    required String filePath,
    required String kind,
    required String fileName,
    String? mime,
    required int size,
    String? sha256,
    String? batchId,
    int? batchIndex,
    int? batchTotal,
  }) async {
    final senderName = connection?.peer?.name ?? 'Сопряжённое устройство';
    final rawName = fileName.trim();
    if (rawName.isEmpty ||
        rawName == '.' ||
        rawName == '..' ||
        rawName.contains('/') ||
        rawName.contains('\\') ||
        rawName.contains('\x00')) {
      await _deleteTempFile(filePath);
      throw const ClipboardException('Недопустимое имя файла');
    }
    final safeName = PathSanitizer.sanitizeFileName(rawName);
    if (safeName.isEmpty || safeName == '.' || safeName == '..') {
      await _deleteTempFile(filePath);
      throw const ClipboardException('Недопустимое имя файла');
    }
    final isImage = kind == 'image';
    if (kind != 'image' && kind != 'file') {
      await _deleteTempFile(filePath);
      throw const ClipboardException('Некорректный тип файла');
    }
    final file = File(filePath);
    if (!await file.exists()) {
      throw const ClipboardException('Принятый файл не найден');
    }
    final actualSize = await file.length();
    final maxBytes = isImage ? maxClipboardImageBytes : maxClipboardFileBytes;
    if (size > maxBytes || actualSize > maxBytes) {
      await _deleteTempFile(filePath);
      throw ClipboardException(
        isImage
            ? 'Изображение больше 16 МБ отклонено'
            : 'Файл больше 100 МБ отклонён',
      );
    }
    final batchKey = batchId?.trim() ?? '';
    if (!isImage && batchKey.isNotEmpty) {
      final batchBytes = (_fileBatchBytes[batchKey] ?? 0) + actualSize;
      if (batchBytes > maxClipboardTotalBytes) {
        _fileBatchBytes.remove(batchKey);
        _fileBatches.remove(batchKey);
        await _deleteTempFile(filePath);
        throw const ClipboardException('Суммарный размер файлов больше 200 МБ');
      }
    }
    final autoReceive = await isAutoReceiveFilesEnabled();
    if (!autoReceive) {
      await _deleteTempFile(filePath);
      await _log(
        fileName: _logPreview(safeName),
        direction: 'clipboard',
        message: 'Файл получен через LAN Clipboard, но приём файлов и изображений отключён в настройках; временный файл удалён.',
        status: SyncLogStatus.error.name,
      );
      throw const ClipboardException(
        'Приём файлов в буфер обмена отключён в настройках',
      );
    }
    final rich = _richPort;
    if (rich == null) {
      await _deleteTempFile(filePath);
      throw const ClipboardException(
        'Буфер обмена с файлами недоступен на этой платформе',
      );
    }
    final resolvedMime = isImage
        ? ((mime != null && mime.trim().startsWith('image/'))
              ? mime.trim()
              : mimeForClipboardFileName(safeName, kind: 'image'))
        : null;
    try {
      if (isImage) {
        await rich.writeImage(filePath, resolvedMime);
      } else {
        final paths = _resolveBatchPaths(
          filePath,
          batchId: batchId,
          batchIndex: batchIndex,
          batchTotal: batchTotal,
          batchSize: actualSize,
        );
        await rich.writeFiles(paths);
      }
    } catch (_) {
      if (batchKey.isNotEmpty) {
        _fileBatches.remove(batchKey);
        _fileBatchBytes.remove(batchKey);
      }
      await _deleteTempFile(filePath);
      await _log(
        fileName: _logPreview(safeName),
        direction: 'clipboard',
        message:
            'Не удалось поместить полученный файл в системный буфер обмена.',
        status: SyncLogStatus.error.name,
      );
      throw const ClipboardException(
        'Не удалось поместить файл в буфер обмена на этом устройстве',
      );
    }
    final seconds = await _autoClearSeconds();
    final ownedPaths = <String>{filePath};
    final ownedNames = <String>{p.basename(filePath)};
    try {
      final applied = await rich.readRich(limits: const ClipboardLimits());
      if (applied?.kind == ClipboardPayloadKind.image) {
        final copyPath = applied?.image?.path;
        if (copyPath != null && copyPath.isNotEmpty) {
          ownedPaths.add(copyPath);
          ownedNames.add(p.basename(copyPath));
        }
      } else if (applied?.kind == ClipboardPayloadKind.files) {
        for (final entry in applied!.files) {
          if (entry.path.isNotEmpty) {
            ownedPaths.add(entry.path);
            ownedNames.add(p.basename(entry.path));
          }
        }
      }
    } catch (_) {
      // Снимок может быть недоступен из фона; очистка проверит буфер позже.
    }
    final event = ClipboardEvent(
      text: '',
      receivedAt: _clock().toUtc(),
      outgoing: false,
      senderName: senderName,
      autoClearedAfterSeconds: seconds,
      kind: isImage ? ClipboardPayloadKind.image : ClipboardPayloadKind.files,
      imageName: isImage ? safeName : null,
      fileName: isImage ? null : safeName,
      fileCount: isImage ? 0 : 1,
      size: actualSize,
    );
    _record(event);
    _scheduleRichLocalClear(
      filePath,
      seconds,
      ownedPaths: ownedPaths,
      ownedNames: ownedNames,
      imageSize: isImage ? actualSize : null,
      imageMime: resolvedMime,
    );
    await _log(
      fileName: _logPreview(safeName),
      direction: 'clipboard',
      message: isImage
          ? 'Изображение получено через LAN Clipboard и помещено в буфер; автоочистка через $seconds с.'
          : 'Файл получен через LAN Clipboard и помещён в буфер; автоочистка через $seconds с.',
    );
  }

  List<String> _resolveBatchPaths(
    String filePath, {
    String? batchId,
    int? batchIndex,
    int? batchTotal,
    required int batchSize,
  }) {
    final key = batchId?.trim() ?? '';
    if (key.isEmpty) {
      return <String>[filePath];
    }
    if (_fileBatches.length >= 20 && !_fileBatches.containsKey(key)) {
      final oldest = _fileBatches.keys.first;
      _fileBatches.remove(oldest);
      _fileBatchBytes.remove(oldest);
    }
    final list = _fileBatches.putIfAbsent(key, () => <String>[]);
    if (!list.contains(filePath)) {
      list.add(filePath);
      _fileBatchBytes[key] = (_fileBatchBytes[key] ?? 0) + batchSize;
    }
    final total = batchTotal ?? 0;
    final index = batchIndex ?? 0;
    if (total > 0 && index + 1 >= total) {
      _fileBatches.remove(key);
      _fileBatchBytes.remove(key);
    }
    return List<String>.of(list);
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

  void _scheduleRichLocalClear(
    String filePath,
    int seconds, {
    Set<String> ownedPaths = const <String>{},
    Set<String> ownedNames = const <String>{},
    int? imageSize,
    String? imageMime,
  }) {
    late final Timer timer;
    timer = Timer(Duration(seconds: seconds), () async {
      _richClearTimers.remove(timer);
      try {
        final rich = _richPort;
        if (rich != null) {
          ClipboardSnapshot? snapshot;
          try {
            snapshot = await rich.readRich(limits: const ClipboardLimits());
          } catch (_) {
            snapshot = null;
          }
          var stillOurs = false;
          if (snapshot != null) {
            if (snapshot.kind == ClipboardPayloadKind.image) {
              final image = snapshot.image;
              if (image != null) {
                if (image.path == filePath ||
                    ownedPaths.contains(image.path) ||
                    ownedNames.contains(p.basename(image.path)) ||
                    (imageSize != null &&
                        image.size == imageSize &&
                        (imageMime == null ||
                            image.mime == null ||
                            image.mime == imageMime))) {
                  stillOurs = true;
                }
              }
            } else if (snapshot.kind == ClipboardPayloadKind.files) {
              stillOurs = snapshot.files.any((file) {
                return file.path == filePath ||
                    ownedPaths.contains(file.path) ||
                    ownedNames.contains(p.basename(file.path));
              });
            }
          }
          if (stillOurs) {
            try {
              await rich.clear();
            } catch (_) {
              // ОС может запретить доступ к буферу из фона.
            }
          }
        }
      } catch (_) {
        // Ошибки автоочистки не должны ломать сервис.
      } finally {
        await _deleteTempFile(filePath);
      }
    });
    _richClearTimers.add(timer);
  }

  Future<Directory> _incomingRoot() async {
    final provider = _incomingDirProvider;
    if (provider != null) {
      return provider();
    }
    try {
      final support = await getApplicationSupportDirectory();
      return Directory(p.join(support.path, 'clipboard_incoming'));
    } catch (_) {
      return Directory(
        p.join(Directory.systemTemp.path, 'lan_sync_clipboard_incoming'),
      );
    }
  }

  /// Удаляет временные файлы буфера обмена старше [maxAge].
  Future<void> cleanupClipboardTemp({
    Duration maxAge = const Duration(hours: 24),
  }) async {
    try {
      final root = await _incomingRoot();
      if (!await root.exists()) {
        return;
      }
      final cutoff = DateTime.now().subtract(maxAge);
      await for (final entity in root.list(
        recursive: true,
        followLinks: false,
      )) {
        try {
          final stat = await entity.stat();
          if (stat.modified.isBefore(cutoff)) {
            if (entity is Directory) {
              await entity.delete(recursive: true);
            } else {
              await entity.delete();
            }
          }
        } catch (_) {
          // Отдельные файлы могут быть заняты другим процессом.
        }
      }
    } catch (_) {
      // Очистка temp не критична для работы сервиса.
    }
  }

  Future<void> _deleteTempFile(String filePath) async {
    if (filePath.trim().isEmpty) {
      return;
    }
    try {
      final file = File(filePath);
      if (await file.exists()) {
        await file.delete();
      }
      final part = File('$filePath.part');
      if (await part.exists()) {
        await part.delete();
      }
      final normalized = filePath.replaceAll('\\', '/');
      if (normalized.contains('clipboard_incoming')) {
        final parent = Directory(p.dirname(filePath));
        if (await parent.exists()) {
          final empty = await parent.list(followLinks: false).isEmpty;
          if (empty) {
            await parent.delete();
          }
        }
      }
    } catch (_) {
      // Файл мог быть уже удалён.
    }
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
    String status = 'success',
  }) async {
    try {
      await _db.addLog(
        category: FileCategory.custom.name,
        fileName: fileName,
        direction: direction,
        status: status,
        message: message,
      );
    } catch (_) {
      // Журнал не должен ломать LAN Clipboard.
    }
  }

  /// Освобождает ресурсы и отменяет таймеры автоочистки.
  Future<void> dispose() async {
    _localClearTimer?.cancel();
    _localClearTimer = null;
    for (final timer in _richClearTimers) {
      timer.cancel();
    }
    _richClearTimers.clear();
    _fileBatches.clear();
    _fileBatchBytes.clear();
    stopAutoSendWatcher();
    await cleanupClipboardTemp();
    if (!_eventsController.isClosed) {
      await _eventsController.close();
    }
  }
}
