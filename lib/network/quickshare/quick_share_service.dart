/// Быстрая отправка файлов и текста без сопряжения (LocalSend-style).
///
/// Приёмник открывает временную сессию «Открыт для приёма» на 5 минут:
/// поднимает локальный WebSocket-сервер, публикует mDNS-маячок
/// `_lansync-share._tcp` и показывает PIN/QR-код. Отправитель подключается,
/// подтверждает PIN и получает E2EE-канал: одноразовый ключ выводится из PIN
/// через PBKDF2-HMAC-SHA256 (≥ 100 000 итераций), кадры шифруются AES-256-GCM.
/// Ключи и PIN обнуляются/очищаются после закрытия сессии.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:bonsoir/bonsoir.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../core/utils/native_bridge.dart';
import '../../core/utils/path_sanitizer.dart';

/// Ошибка быстрой отправки/приёма.
class QuickShareException implements Exception {
  const QuickShareException(this.message);

  final String message;

  @override
  String toString() => 'QuickShareException: $message';
}

/// Открытая сессия приёма.
class QuickShareReceivingSession {
  const QuickShareReceivingSession({
    required this.sessionId,
    required this.pin,
    required this.port,
    required this.urls,
    required this.localUrl,
    required this.qrPayload,
    required this.expiresAt,
    required this.deviceName,
    required this.iterations,
    this.mdnsError,
  });

  final String sessionId;
  final String pin;
  final int port;

  /// LAN-URL вида `http://<ip>:<port>/` (может быть пустым без Wi-Fi).
  final List<String> urls;

  /// Локальный URL для проверки/тестов.
  final String localUrl;

  /// Ссылка `lansync-share://v1?...` для QR-кода (содержит PIN).
  final String qrPayload;
  final DateTime expiresAt;
  final String deviceName;
  final int iterations;
  final String? mdnsError;
}

/// Найденный по mDNS приёмник.
class QuickShareReceiver {
  const QuickShareReceiver({
    required this.sessionId,
    required this.name,
    required this.platform,
    required this.host,
    required this.port,
    this.version = '1',
  });

  final String sessionId;
  final String name;
  final String platform;
  final String host;
  final int port;
  final String version;
}

/// Цель отправки (хост/порт/сессия/PIN).
class QuickShareTarget {
  const QuickShareTarget({
    required this.host,
    required this.port,
    required this.sessionId,
    required this.pin,
  });

  final String host;
  final int port;
  final String sessionId;
  final String pin;
}

/// Прогресс отправки/приёма.
class QuickShareSendProgress {
  const QuickShareSendProgress({
    required this.name,
    required this.sentBytes,
    required this.totalBytes,
    required this.completedFiles,
    required this.totalFiles,
    this.direction = 'send',
    this.done = false,
  });

  final String name;
  final int sentBytes;
  final int totalBytes;
  final int completedFiles;
  final int totalFiles;
  final String direction;
  final bool done;

  double get fraction => totalBytes <= 0
      ? (done ? 1 : 0)
      : (sentBytes / totalBytes).clamp(0.0, 1.0).toDouble();
}

/// Результат отправки.
class QuickShareSendResult {
  const QuickShareSendResult({
    required this.sentFiles,
    required this.sentBytes,
    required this.sentText,
  });

  final List<String> sentFiles;
  final int sentBytes;
  final bool sentText;
}

/// Событие сервиса для UI.
class QuickShareEvent {
  const QuickShareEvent(this.type, [this.data = const <String, dynamic>{}]);

  /// `sessionOpened`, `fileReceived`, `textReceived`, `progress`,
  /// `sessionClosed`, `error`.
  final String type;
  final Map<String, dynamic> data;

  @override
  String toString() => 'QuickShareEvent($type, $data)';
}

/// Собирает digest из chunked-конверсии SHA-256.
class _DigestCollector implements Sink<crypto.Digest> {
  crypto.Digest? value;

  @override
  void add(crypto.Digest data) {
    value = data;
  }

  @override
  void close() {}
}

/// Сессия шифрования одного соединения (AES-256-GCM + AAD).
class _CipherSession {
  _CipherSession({required this.key, required this.aad});

  static final AesGcm _aes = AesGcm.with256bits();

  final Uint8List key;
  final List<int> aad;

  Future<Uint8List> encrypt(Uint8List plaintext) async {
    final nonce = _aes.newNonce();
    final box = await _aes.encrypt(
      plaintext,
      secretKey: SecretKey(key),
      nonce: nonce,
      aad: aad,
    );
    return Uint8List.fromList(box.concatenation());
  }

  Future<Uint8List> decrypt(List<int> data) async {
    if (data.length < 12 + 16) {
      throw const QuickShareException('Повреждённый зашифрованный кадр');
    }
    final box = SecretBox.fromConcatenation(
      data,
      nonceLength: 12,
      macLength: 16,
    );
    final clear = await _aes.decrypt(box, secretKey: SecretKey(key), aad: aad);
    return Uint8List.fromList(clear);
  }

  void wipe() {
    key.fillRange(0, key.length, 0);
  }
}

const int _quickShareMinIterations = 100000;
const int _quickShareMaxIterations = 2000000;
const int _quickShareMaxTextBytes = 100 * 1024;
const int _quickShareMaxFiles = 100;
const int _quickShareMaxFileBytes = 2 * 1024 * 1024 * 1024;
const int _quickShareMaxNameLength = 255;
const String _quickShareServiceType = '_lansync-share._tcp';

/// Создаёт QR-payload для приёма.
String buildQrPayload({
  required String host,
  required int port,
  required String sessionId,
  required String pin,
}) {
  return Uri(
    scheme: 'lansync-share',
    host: 'v1',
    queryParameters: <String, String>{
      'host': host,
      'port': '$port',
      'sid': sessionId,
      'pin': pin,
    },
  ).toString();
}

/// Разбирает QR-payload `lansync-share://v1?...`.
QuickShareTarget parseQrPayload(String raw) {
  try {
    final text = raw.trim();
    final uri = Uri.tryParse(text);
    if (uri == null ||
        uri.scheme != 'lansync-share' ||
        (uri.host != 'v1' && uri.path != 'v1')) {
      throw const QuickShareException('Некорректный QR-код или ссылка');
    }
    final q = uri.queryParameters;
    final host = (q['host'] ?? '').trim();
    final port = int.tryParse((q['port'] ?? '').trim());
    final sid = (q['sid'] ?? '').trim();
    final pin = (q['pin'] ?? '').trim();
    if (host.isEmpty ||
        InternetAddress.tryParse(host) == null ||
        port == null ||
        port <= 0 ||
        port > 65535 ||
        sid.isEmpty ||
        sid.length > 128 ||
        !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(sid) ||
        pin.isEmpty ||
        !RegExp(r'^\d{4,8}$').hasMatch(pin)) {
      throw const QuickShareException('В ссылке нет обязательных данных');
    }
    return QuickShareTarget(host: host, port: port, sessionId: sid, pin: pin);
  } on QuickShareException {
    rethrow;
  } catch (_) {
    // Любые ошибки декодирования query (битый percent-encoding и т.п.)
    // не должны выходить наружу как FormatException.
    throw const QuickShareException('Некорректный QR-код или ссылка');
  }
}

/// Разбирает поле «код или ссылка» из UI.
QuickShareTarget parseQuickShareTargetFromInput(String raw) {
  final text = raw.trim();
  if (text.isEmpty) {
    throw const QuickShareException('Вставьте код или ссылку из QR-кода');
  }
  if (text.startsWith('lansync-share://')) {
    return parseQrPayload(text);
  }
  throw const QuickShareException(
    'Ожидается ссылка вида lansync-share://v1?host=...&port=...&sid=...&pin=...',
  );
}

String _randomHex(Random random, int bytes) {
  final buffer = StringBuffer();
  for (var i = 0; i < bytes; i++) {
    buffer.write(random.nextInt(256).toRadixString(16).padLeft(2, '0'));
  }
  return buffer.toString();
}

bool _constantTimeEquals(List<int> a, List<int> b) {
  if (a.length != b.length) {
    return false;
  }
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}

String _authProofBase64(Uint8List key, String sid, String role, String nonce) {
  final mac = crypto.Hmac(crypto.sha256, key);
  final digest = mac.convert(
    utf8.encode('lansync-share-auth|$sid|$role|$nonce'),
  );
  return base64Encode(digest.bytes);
}

Future<Uint8List> _deriveKey(String pin, List<int> salt, int iterations) async {
  final pbkdf2 = Pbkdf2(
    macAlgorithm: Hmac.sha256(),
    iterations: iterations,
    bits: 256,
  );
  final key = await pbkdf2.deriveKey(
    secretKey: SecretKey(utf8.encode(pin.trim())),
    nonce: salt,
  );
  return Uint8List.fromList(await key.extractBytes());
}

Future<void> _sendPlain(WebSocket socket, Map<String, dynamic> message) async {
  socket.add(jsonEncode(message));
}

Future<void> _sendControl(
  WebSocket socket,
  _CipherSession cipher,
  Map<String, dynamic> message,
) async {
  final plain = <int>[1, ...utf8.encode(jsonEncode(message))];
  final encrypted = await cipher.encrypt(Uint8List.fromList(plain));
  socket.add(encrypted);
}

Future<void> _sendChunk(
  WebSocket socket,
  _CipherSession cipher,
  List<int> chunk,
) async {
  final plain = Uint8List(1 + chunk.length);
  plain[0] = 2;
  plain.setRange(1, plain.length, chunk);
  final encrypted = await cipher.encrypt(plain);
  socket.add(encrypted);
}

Map<String, dynamic> _decodeControl(Uint8List plain) {
  if (plain.isEmpty || plain[0] != 1) {
    throw const QuickShareException('Ожидался управляющий кадр');
  }
  final decoded = jsonDecode(utf8.decode(plain.sublist(1)));
  if (decoded is! Map) {
    throw const QuickShareException('Повреждённый управляющий кадр');
  }
  return Map<String, dynamic>.from(decoded);
}

/// Сервис быстрой отправки без сопряжения.
class QuickShareService {
  QuickShareService({
    String deviceName = 'LAN Sync',
    String platform = '',
    DateTime Function()? clock,
    Future<Directory> Function()? downloadsDirProvider,
    Duration authTimeout = const Duration(seconds: 10),
    Duration connectTimeout = const Duration(seconds: 10),
  }) : _deviceName = deviceName.trim().isEmpty ? 'LAN Sync' : deviceName.trim(),
       _platform = platform.trim(),
       _clock = clock ?? DateTime.now,
       _downloadsDirProvider = downloadsDirProvider,
       _authTimeout = authTimeout,
       _connectTimeout = connectTimeout;

  final String _deviceName;
  final String _platform;
  final DateTime Function() _clock;
  final Future<Directory> Function()? _downloadsDirProvider;
  final Duration _authTimeout;
  final Duration _connectTimeout;
  final Random _random = Random.secure();

  final StreamController<QuickShareEvent> _eventsController =
      StreamController<QuickShareEvent>.broadcast();
  final Set<WebSocket> _sockets = <WebSocket>{};
  final List<_CipherSession> _ciphers = <_CipherSession>[];
  final Map<String, List<DateTime>> _failedByIp = <String, List<DateTime>>{};
  final Set<String> _reservedFileNames = <String>{};

  HttpServer? _server;
  BonsoirBroadcast? _broadcast;
  BonsoirDiscovery? _discovery;
  Timer? _ttlTimer;
  QuickShareReceivingSession? _receiving;
  int _totalFailures = 0;
  bool _multicastHeld = false;
  bool _disposed = false;

  String get deviceName => _deviceName;
  String get platform => _platform;
  bool get isReceiving => _receiving != null;
  QuickShareReceivingSession? get receivingSession => _receiving;
  bool get isDisposed => _disposed;
  int get activeKeyCount => _ciphers.length;
  int get totalAuthFailures => _totalFailures;
  Stream<QuickShareEvent> get events => _eventsController.stream;

  void _emit(
    String type, [
    Map<String, dynamic> data = const <String, dynamic>{},
  ]) {
    if (!_eventsController.isClosed) {
      _eventsController.add(QuickShareEvent(type, data));
    }
  }

  Future<Directory> _defaultDownloadsDir() async {
    Directory? base;
    try {
      base = await getDownloadsDirectory();
    } catch (_) {
      base = null;
    }
    if (base == null) {
      try {
        base = await getApplicationDocumentsDirectory();
      } catch (_) {
        base = Directory.systemTemp;
      }
    }
    final dir = Directory(p.join(base.path, 'LAN Sync QuickShare'));
    await dir.create(recursive: true);
    return dir;
  }

  Future<List<String>> _localIpv4Addresses() async {
    final result = <String>[];
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final interface in interfaces) {
        for (final addr in interface.addresses) {
          final ip = addr.address;
          if (ip.isNotEmpty &&
              !ip.startsWith('169.254.') &&
              !result.contains(ip)) {
            result.add(ip);
          }
        }
      }
    } catch (_) {
      // Без списка интерфейсов остаётся localhost.
    }
    return result;
  }

  bool _isIpBlocked(String ip) {
    final now = _clock().toUtc();
    final attempts = _failedByIp[ip];
    if (attempts == null) {
      return false;
    }
    attempts.removeWhere(
      (at) => now.difference(at) > const Duration(seconds: 60),
    );
    if (attempts.isEmpty) {
      _failedByIp.remove(ip);
      return false;
    }
    return attempts.length >= 5;
  }

  void _recordAuthFailure(String ip) {
    final now = _clock().toUtc();
    _failedByIp.putIfAbsent(ip, () => <DateTime>[]).add(now);
    _totalFailures++;
  }

  // ---------------------------------------------------------------------------
  // Приём
  // ---------------------------------------------------------------------------

  /// Открывает приём на [ttl] (по умолчанию 5 минут).
  Future<QuickShareReceivingSession> openForReceiving({
    Duration ttl = const Duration(minutes: 5),
    bool enableMdns = true,
  }) async {
    if (_disposed) {
      throw const QuickShareException('Сервис уже остановлен');
    }
    if (_receiving != null) {
      throw const QuickShareException('Приём уже открыт');
    }
    if (ttl <= Duration.zero) {
      throw const QuickShareException('Некорректное время сессии');
    }
    final sid = _randomHex(_random, 16);
    final pinBuffer = StringBuffer();
    for (var i = 0; i < 6; i++) {
      pinBuffer.write(_random.nextInt(10));
    }
    final pin = pinBuffer.toString();
    final iterations = 120000;

    final server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
    server.listen((request) {
      unawaited(_handleHttpRequest(request));
    });

    final ips = await _localIpv4Addresses();
    final urls = <String>[for (final ip in ips) 'http://$ip:${server.port}/'];
    final advertisedHost = ips.isNotEmpty ? ips.first : '127.0.0.1';
    final localUrl = 'http://127.0.0.1:${server.port}/';
    final qrPayload = buildQrPayload(
      host: advertisedHost,
      port: server.port,
      sessionId: sid,
      pin: pin,
    );

    String? mdnsError;
    BonsoirBroadcast? broadcast;
    if (enableMdns) {
      try {
        final service = BonsoirService(
          name: 'LAN Sync Share ${sid.substring(0, 6)}',
          type: _quickShareServiceType,
          port: server.port,
          attributes: <String, String>{
            'id': sid,
            'sid': sid,
            'name': _deviceName,
            'platform': _platform,
            'port': '${server.port}',
            'version': '1',
          },
        );
        broadcast = BonsoirBroadcast(service: service);
        await broadcast.initialize();
        await broadcast.start();
        _broadcast = broadcast;
      } catch (error) {
        mdnsError = '$error';
        try {
          await broadcast?.stop();
        } catch (_) {}
      }
    }
    if (NativeBridge.isAndroid) {
      try {
        _multicastHeld = await NativeBridge.acquireMulticastLock();
      } catch (_) {
        _multicastHeld = false;
      }
    }

    final session = QuickShareReceivingSession(
      sessionId: sid,
      pin: pin,
      port: server.port,
      urls: List<String>.unmodifiable(urls),
      localUrl: localUrl,
      qrPayload: qrPayload,
      expiresAt: _clock().toUtc().add(ttl),
      deviceName: _deviceName,
      iterations: iterations,
      mdnsError: mdnsError,
    );
    _server = server;
    _receiving = session;
    _totalFailures = 0;
    _failedByIp.clear();
    _reservedFileNames.clear();
    _ttlTimer = Timer(ttl, () {
      unawaited(closeReceiving(reason: 'timeout'));
    });
    _emit('sessionOpened', <String, dynamic>{
      'sessionId': sid,
      'port': server.port,
      'expiresAt': session.expiresAt.millisecondsSinceEpoch,
    });
    return session;
  }

  /// Закрывает приём, обнуляет ключи и останавливает mDNS.
  Future<void> closeReceiving({String? reason}) async {
    _ttlTimer?.cancel();
    _ttlTimer = null;
    final hadSession = _receiving != null || _server != null;
    _receiving = null;
    final server = _server;
    _server = null;
    final sockets = _sockets.toList(growable: false);
    _sockets.clear();
    for (final socket in sockets) {
      try {
        await socket.close(1000, reason ?? 'closed');
      } catch (_) {}
    }
    if (server != null) {
      try {
        await server.close(force: true);
      } catch (_) {}
    }
    final broadcast = _broadcast;
    _broadcast = null;
    if (broadcast != null) {
      try {
        await broadcast.stop();
      } catch (_) {}
    }
    for (final cipher in _ciphers) {
      cipher.wipe();
    }
    _ciphers.clear();
    _failedByIp.clear();
    _reservedFileNames.clear();
    if (_multicastHeld) {
      _multicastHeld = false;
      try {
        await NativeBridge.releaseMulticastLock();
      } catch (_) {}
    }
    if (hadSession) {
      _emit('sessionClosed', <String, dynamic>{'reason': ?reason});
    }
  }

  Future<void> _handleHttpRequest(HttpRequest request) async {
    try {
      if (request.uri.path != '/ws' ||
          !WebSocketTransformer.isUpgradeRequest(request)) {
        request.response.statusCode = HttpStatus.notFound;
        request.response.headers.contentType = ContentType.text;
        request.response.write('LAN Sync QuickShare WebSocket endpoint');
        await request.response.close();
        return;
      }
      final socket = await WebSocketTransformer.upgrade(request);
      final remoteIp =
          request.connectionInfo?.remoteAddress.address ?? 'unknown';
      await _handleReceiverSocket(socket, remoteIp);
    } catch (_) {
      try {
        await request.response.close();
      } catch (_) {}
    }
  }

  Future<void> _handleReceiverSocket(WebSocket socket, String remoteIp) async {
    if (_receiving == null || _disposed) {
      try {
        await socket.close(1008, 'closed');
      } catch (_) {}
      return;
    }
    _sockets.add(socket);
    _CipherSession? cipher;
    try {
      if (_isIpBlocked(remoteIp)) {
        await _sendPlain(socket, <String, dynamic>{
          'type': 'auth_failed',
          'error': 'rate_limited',
        });
        await socket.close(4003, 'rate_limited');
        return;
      }
      final session = _receiving!;
      final nonce = _randomHex(_random, 16);
      final salt = List<int>.generate(16, (_) => _random.nextInt(256));
      await _sendPlain(socket, <String, dynamic>{
        'type': 'hello',
        'sid': session.sessionId,
        'salt': base64Encode(salt),
        'iterations': session.iterations,
        'nonce': nonce,
        'name': _deviceName,
        'platform': _platform,
        'version': '1',
      });
      final iterator = StreamIterator<dynamic>(socket);
      var authorized = false;
      final authState = _ReceiverState();
      try {
        if (!await iterator.moveNext().timeout(_authTimeout)) {
          return;
        }
        final rawFirst = iterator.current;
        if (rawFirst is! String) {
          await _sendPlain(socket, <String, dynamic>{
            'type': 'auth_failed',
            'error': 'bad_handshake',
          });
          _recordAuthFailure(remoteIp);
          return;
        }
        Map<String, dynamic> auth;
        try {
          final decoded = jsonDecode(rawFirst);
          if (decoded is! Map) {
            throw const FormatException();
          }
          auth = Map<String, dynamic>.from(decoded);
        } catch (_) {
          _recordAuthFailure(remoteIp);
          await _sendPlain(socket, <String, dynamic>{
            'type': 'auth_failed',
            'error': 'bad_json',
          });
          return;
        }
        if (auth['type'] != 'auth' ||
            '${auth['sid'] ?? ''}' != session.sessionId) {
          _recordAuthFailure(remoteIp);
          await _sendPlain(socket, <String, dynamic>{
            'type': 'auth_failed',
            'error': 'bad_session',
          });
          return;
        }
        final key = await _deriveKey(session.pin, salt, session.iterations);
        final expected = base64Decode(
          _authProofBase64(key, session.sessionId, 'client', nonce),
        );
        final rawProof = base64Decode('${auth['proof'] ?? ''}');
        if (!_constantTimeEquals(expected, rawProof)) {
          key.fillRange(0, key.length, 0);
          _recordAuthFailure(remoteIp);
          await _sendPlain(socket, <String, dynamic>{
            'type': 'auth_failed',
            'error': 'invalid_pin',
          });
          if (_totalFailures >= 10) {
            await socket.close(4003, 'too_many_failures');
            unawaited(closeReceiving(reason: 'too_many_failures'));
          }
          return;
        }
        _failedByIp.remove(remoteIp);
        cipher = _CipherSession(
          key: key,
          aad: utf8.encode('lansync-share|${session.sessionId}'),
        );
        _ciphers.add(cipher);
        authorized = true;
        final serverProof = _authProofBase64(
          key,
          session.sessionId,
          'server',
          nonce,
        );
        await _sendPlain(socket, <String, dynamic>{
          'type': 'auth_ok',
          'proof': serverProof,
        });

        while (await iterator.moveNext()) {
          final raw = iterator.current;
          if (raw is! List<int>) {
            throw const QuickShareException('Ожидался бинарный кадр');
          }
          final plain = await cipher.decrypt(raw);
          if (plain.isEmpty) {
            throw const QuickShareException('Пустой кадр');
          }
          if (plain[0] == 2) {
            await _handleIncomingChunk(
              socket,
              cipher,
              session,
              authState,
              Uint8List.sublistView(plain, 1),
            );
          } else if (plain[0] == 1) {
            final control = _decodeControl(plain);
            await _handleIncomingControl(
              socket,
              cipher,
              session,
              authState,
              control,
            );
          } else {
            throw const QuickShareException('Неизвестный тип кадра');
          }
        }
      } on QuickShareException catch (error) {
        _emit('error', <String, dynamic>{'message': error.message});
        try {
          if (authorized && cipher != null) {
            await _sendControl(socket, cipher, <String, dynamic>{
              'type': 'error',
              'message': error.message,
            });
          }
        } catch (_) {}
      } finally {
        await authState.cleanup();
        await iterator.cancel();
      }
    } catch (error) {
      if (error is! QuickShareException) {
        _emit('error', <String, dynamic>{'message': '$error'});
      }
    } finally {
      _sockets.remove(socket);
      if (cipher != null) {
        _ciphers.remove(cipher);
        cipher.wipe();
      }
      try {
        await socket.close();
      } catch (_) {}
    }
  }

  Future<void> _handleIncomingControl(
    WebSocket socket,
    _CipherSession cipher,
    QuickShareReceivingSession session,
    _ReceiverState state,
    Map<String, dynamic> control,
  ) async {
    final type = '${control['type'] ?? ''}';
    final id = control['id'];
    if (id is! num) {
      throw const QuickShareException('Нет идентификатора запроса');
    }
    final requestId = id.toInt();
    Future<void> ack([Map<String, dynamic> extra = const <String, dynamic>{}]) {
      return _sendControl(socket, cipher, <String, dynamic>{
        'type': 'ack',
        'id': requestId,
        'ok': true,
        ...extra,
      });
    }

    Future<Never> reject(String message) async {
      await _sendControl(socket, cipher, <String, dynamic>{
        'type': 'ack',
        'id': requestId,
        'ok': false,
        'error': message,
      });
      throw QuickShareException(message);
    }

    switch (type) {
      case 'offer':
        if (state.fileStarted) {
          await reject('Файл уже передаётся');
        }
        final rawItems = control['items'];
        final items = <_PlannedIncomingFile>[];
        if (rawItems is List) {
          if (rawItems.length > _quickShareMaxFiles) {
            throw const QuickShareException('Слишком много файлов');
          }
          for (final item in rawItems) {
            if (item is! Map) {
              throw const QuickShareException('Повреждённое описание файла');
            }
            final rawName = '${item['name'] ?? ''}';
            final safeName = PathSanitizer.sanitizeFileName(rawName);
            final rawSize = item['size'];
            final size = rawSize is num ? rawSize.toInt() : -1;
            if (size < 0 || size > _quickShareMaxFileBytes) {
              throw const QuickShareException('Недопустимый размер файла');
            }
            items.add(_PlannedIncomingFile(safeName, size));
          }
        }
        final text = '${control['text'] ?? ''}';
        if (utf8.encode(text).length > _quickShareMaxTextBytes) {
          throw const QuickShareException('Текст слишком длинный');
        }
        state.files = items;
        state.completedFiles = 0;
        state.nextFileIndex = 0;
        state.receivedText = text;
        await ack();
        if (text.isNotEmpty) {
          _emit('textReceived', <String, dynamic>{'text': text});
        }
        return;
      case 'file_begin':
        if (state.fileStarted) {
          await reject('Предыдущий файл не завершён');
        }
        final index = (control['index'] as num?)?.toInt() ?? -1;
        if (index != state.nextFileIndex || index >= state.files.length) {
          await reject('Неожиданный индекс файла');
        }
        final planned = state.files[index];
        final dir = await _resolveDownloadsDir();
        var name = planned.name;
        if (name.length > _quickShareMaxNameLength) {
          name = name.substring(0, _quickShareMaxNameLength);
        }
        name = _uniqueFileName(dir, name);
        final target = File(p.join(dir.path, name));
        final part = File('${target.path}.part');
        try {
          if (await part.exists()) {
            await part.delete();
          }
        } catch (_) {}
        final sink = part.openWrite();
        state.currentIndex = index;
        state.currentTarget = target;
        state.currentPart = part;
        state.currentSink = sink;
        state.currentHashInput = crypto.sha256.startChunkedConversion(
          state.hashCollector,
        );
        state.currentWritten = 0;
        state.currentExpectedSize = planned.size;
        state.currentName = name;
        state.currentSha256 = null;
        state.fileStarted = true;
        await ack();
        return;
      case 'file_end':
        if (!state.fileStarted) {
          await reject('Нет активного файла');
        }
        final index = (control['index'] as num?)?.toInt() ?? -1;
        if (index != state.currentIndex) {
          await reject('Неверный индекс файла');
        }
        final expectedSha = '${control['sha256'] ?? ''}'.trim().toLowerCase();
        if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(expectedSha)) {
          await state.abortCurrent();
          await reject('Некорректная контрольная сумма SHA-256');
        }
        final part = state.currentPart!;
        final target = state.currentTarget!;
        final sink = state.currentSink!;
        final hashInput = state.currentHashInput!;
        final written = state.currentWritten;
        final expectedSize = state.currentExpectedSize;
        final name = state.currentName!;
        try {
          await sink.flush();
          await sink.close();
        } catch (_) {
          await state.abortCurrent();
          await reject('Не удалось сохранить файл');
        }
        state.currentSink = null;
        try {
          hashInput.close();
        } catch (_) {}
        state.currentHashInput = null;
        final actualSha = state.hashCollector.value?.toString() ?? '';
        state.hashCollector.value = null;
        if (written != expectedSize) {
          await state.abortCurrent();
          await reject('Размер файла не совпадает');
        }
        if (actualSha != expectedSha) {
          await state.abortCurrent();
          await reject('Контрольная сумма SHA-256 не совпадает');
        }
        try {
          if (await target.exists()) {
            await target.delete();
          }
          await part.rename(target.path);
        } catch (_) {
          await state.abortCurrent();
          await reject('Не удалось переименовать файл');
        }
        state.currentPart = null;
        state.currentTarget = null;
        state.currentIndex = null;
        state.currentName = null;
        state.currentWritten = 0;
        state.currentExpectedSize = 0;
        state.currentExpectedSize = 0;
        state.fileStarted = false;
        state.completedFiles++;
        state.nextFileIndex++;
        state.reservedNames.add(name);
        _emit('fileReceived', <String, dynamic>{
          'name': name,
          'path': target.path,
          'size': written,
          'sha256': actualSha,
          'completedFiles': state.completedFiles,
          'totalFiles': state.files.length,
        });
        await ack(<String, dynamic>{'name': name});
        return;
      case 'done':
        if (state.fileStarted) {
          await reject('Файл ещё не завершён');
        }
        await ack();
        _emit('progress', <String, dynamic>{
          'done': true,
          'completedFiles': state.completedFiles,
          'totalFiles': state.files.length,
          'direction': 'receive',
        });
        return;
      default:
        throw QuickShareException('Неизвестный тип запроса: $type');
    }
  }

  Future<void> _handleIncomingChunk(
    WebSocket socket,
    _CipherSession cipher,
    QuickShareReceivingSession session,
    _ReceiverState state,
    Uint8List chunk,
  ) async {
    if (!state.fileStarted || state.currentSink == null) {
      throw const QuickShareException('Данные файла без начала передачи');
    }
    if (chunk.isEmpty) {
      return;
    }
    final nextWritten = state.currentWritten + chunk.length;
    if (nextWritten > state.currentExpectedSize) {
      await state.abortCurrent();
      throw const QuickShareException('Получено больше данных, чем ожидалось');
    }
    state.currentSink!.add(chunk);
    state.currentHashInput!.add(chunk);
    state.currentWritten = nextWritten;
    final total = state.files.fold<int>(0, (sum, item) => sum + item.size);
    var completedBytes = 0;
    for (var i = 0; i < state.completedFiles && i < state.files.length; i++) {
      completedBytes += state.files[i].size;
    }
    _emit('progress', <String, dynamic>{
      'name': state.currentName,
      'sentBytes': completedBytes + nextWritten,
      'totalBytes': total,
      'completedFiles': state.completedFiles,
      'totalFiles': state.files.length,
      'direction': 'receive',
      'done': false,
    });
  }

  Future<Directory> _resolveDownloadsDir() async {
    final provider = _downloadsDirProvider;
    final dir = provider != null
        ? await provider()
        : await _defaultDownloadsDir();
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  String _uniqueFileName(Directory dir, String desired) {
    final reserved = _reservedFileNames;
    var name = desired;
    String candidate(String base, int counter) {
      final dot = base.lastIndexOf('.');
      final stem = dot > 0 ? base.substring(0, dot) : base;
      final ext = dot > 0 ? base.substring(dot) : '';
      return '$stem ($counter)$ext';
    }

    var counter = 1;
    while (reserved.contains(name.toLowerCase()) ||
        File(p.join(dir.path, name)).existsSync()) {
      name = candidate(desired, counter);
      counter++;
      if (counter > 10000) {
        name = '${DateTime.now().microsecondsSinceEpoch}_$desired';
        break;
      }
    }
    reserved.add(name.toLowerCase());
    return name;
  }

  // ---------------------------------------------------------------------------
  // Отправка
  // ---------------------------------------------------------------------------

  /// Ищет открытые для приёма устройства в LAN через mDNS.
  Future<List<QuickShareReceiver>> discover({
    Duration timeout = const Duration(seconds: 4),
  }) async {
    if (_disposed) {
      return const <QuickShareReceiver>[];
    }
    final found = <String, QuickShareReceiver>{};
    BonsoirDiscovery? discovery;
    StreamSubscription<BonsoirDiscoveryEvent>? subscription;
    try {
      discovery = BonsoirDiscovery(type: _quickShareServiceType);
      await discovery.initialize();
      subscription = discovery.eventStream?.listen((event) {
        if (event is BonsoirDiscoveryServiceFoundEvent) {
          final resolver = discovery?.serviceResolver;
          if (resolver != null) {
            unawaited(event.service.resolve(resolver));
          }
          return;
        }
        if (event is BonsoirDiscoveryServiceResolvedEvent ||
            event is BonsoirDiscoveryServiceUpdatedEvent) {
          final service = event is BonsoirDiscoveryServiceResolvedEvent
              ? event.service
              : (event as BonsoirDiscoveryServiceUpdatedEvent).service;
          final attrs = <String, String>{};
          for (final entry in service.attributes.entries) {
            attrs[entry.key.toLowerCase()] = entry.value;
          }
          final sid = (attrs['sid'] ?? attrs['id'] ?? '').trim();
          final host = (service.hostAddress ?? '').trim();
          final port = int.tryParse(attrs['port'] ?? '') ?? service.port;
          if (sid.isEmpty || host.isEmpty || port <= 0 || port > 65535) {
            return;
          }
          if (attrs['name'] == _deviceName && attrs['platform'] == _platform) {
            // Не исключаем совпадение имён — только собственный sid неизвестен.
          }
          found[sid] = QuickShareReceiver(
            sessionId: sid,
            name: (attrs['name'] ?? service.name).trim(),
            platform: (attrs['platform'] ?? 'unknown').trim(),
            host: host,
            port: port,
            version: attrs['version'] ?? '1',
          );
        }
      });
      await discovery.start();
      await Future<void>.delayed(timeout);
    } catch (_) {
      // mDNS может быть недоступен — возвращаем то, что успели найти.
    } finally {
      try {
        await subscription?.cancel();
      } catch (_) {}
      try {
        await discovery?.stop();
      } catch (_) {}
      _discovery = null;
    }
    return found.values.toList(growable: false);
  }

  /// Отправляет файлы и/или текст на выбранную цель.
  Future<QuickShareSendResult> send({
    required QuickShareTarget target,
    List<String> filePaths = const <String>[],
    String text = '',
    String? senderName,
    String? senderPlatform,
    void Function(QuickShareSendProgress progress)? onProgress,
  }) async {
    if (_disposed) {
      throw const QuickShareException('Сервис уже остановлен');
    }
    final normalizedText = text;
    if (utf8.encode(normalizedText).length > _quickShareMaxTextBytes) {
      throw const QuickShareException('Текст слишком длинный');
    }
    if (filePaths.isEmpty && normalizedText.trim().isEmpty) {
      throw const QuickShareException('Нечего отправлять');
    }
    if (filePaths.length > _quickShareMaxFiles) {
      throw const QuickShareException('Слишком много файлов');
    }
    final files = <_OutgoingFile>[];
    for (final path in filePaths) {
      final file = File(path);
      if (!await file.exists()) {
        throw QuickShareException('Файл не найден: $path');
      }
      final size = await file.length();
      if (size > _quickShareMaxFileBytes) {
        throw const QuickShareException('Файл слишком большой');
      }
      final name = PathSanitizer.sanitizeFileName(p.basename(path));
      if (name.isEmpty) {
        throw const QuickShareException('Некорректное имя файла');
      }
      files.add(_OutgoingFile(file: file, name: name, size: size));
    }
    if (target.host.trim().isEmpty ||
        target.port <= 0 ||
        target.port > 65535 ||
        target.pin.trim().isEmpty) {
      throw const QuickShareException('Не указаны адрес или PIN');
    }

    WebSocket? socket;
    _CipherSession? cipher;
    Uint8List? keyBytes;
    try {
      final uri = Uri(
        scheme: 'ws',
        host: target.host,
        port: target.port,
        path: '/ws',
      );
      socket = await WebSocket.connect(uri.toString()).timeout(_connectTimeout);
      final iterator = StreamIterator<dynamic>(socket);
      try {
        if (!await iterator.moveNext().timeout(_authTimeout)) {
          throw const QuickShareException('Сервер закрыл соединение');
        }
        final rawHello = iterator.current;
        if (rawHello is! String) {
          throw const QuickShareException('Ожидалось приветствие сервера');
        }
        final helloDecoded = jsonDecode(rawHello);
        if (helloDecoded is! Map || helloDecoded['type'] != 'hello') {
          throw const QuickShareException('Некорректное приветствие сервера');
        }
        final hello = Map<String, dynamic>.from(helloDecoded);
        final sid = '${hello['sid'] ?? ''}'.trim();
        if (sid.isEmpty ||
            (target.sessionId.isNotEmpty && sid != target.sessionId)) {
          throw const QuickShareException('Сессия приёма не совпадает');
        }
        final saltRaw = base64Decode('${hello['salt'] ?? ''}');
        final iterations = (hello['iterations'] as num?)?.toInt() ?? 0;
        if (iterations < _quickShareMinIterations ||
            iterations > _quickShareMaxIterations) {
          throw const QuickShareException(
            'Недопустимые параметры шифрования сессии',
          );
        }
        final nonce = '${hello['nonce'] ?? ''}';
        keyBytes = await _deriveKey(target.pin, saltRaw, iterations);
        final proof = _authProofBase64(keyBytes, sid, 'client', nonce);
        await _sendPlain(socket, <String, dynamic>{
          'type': 'auth',
          'sid': sid,
          'name': senderName ?? _deviceName,
          'platform': senderPlatform ?? _platform,
          'proof': proof,
        });
        if (!await iterator.moveNext().timeout(_authTimeout)) {
          throw const QuickShareException('Сервер закрыл соединение');
        }
        final rawAuth = iterator.current;
        if (rawAuth is! String) {
          throw const QuickShareException('Некорректный ответ авторизации');
        }
        final authDecoded = jsonDecode(rawAuth);
        if (authDecoded is! Map) {
          throw const QuickShareException('Некорректный ответ авторизации');
        }
        final auth = Map<String, dynamic>.from(authDecoded);
        if (auth['type'] == 'auth_failed') {
          final reason = '${auth['error'] ?? ''}';
          if (reason == 'rate_limited') {
            throw const QuickShareException(
              'Слишком много неверных попыток. Повторите позже.',
            );
          }
          throw const QuickShareException('Неверный PIN или истёкшая сессия');
        }
        if (auth['type'] != 'auth_ok') {
          throw const QuickShareException('Не удалось подтвердить PIN');
        }
        final expectedServerProof = base64Decode(
          _authProofBase64(keyBytes, sid, 'server', nonce),
        );
        final actualServerProof = base64Decode('${auth['proof'] ?? ''}');
        if (!_constantTimeEquals(expectedServerProof, actualServerProof)) {
          throw const QuickShareException('Сервер не подтвердил подлинность');
        }
        cipher = _CipherSession(
          key: keyBytes,
          aad: utf8.encode('lansync-share|$sid'),
        );

        var nextId = 1;
        Future<void> expectAck(int id) async {
          while (true) {
            if (!await iterator.moveNext().timeout(_authTimeout)) {
              throw const QuickShareException('Соединение прервано');
            }
            final raw = iterator.current;
            if (raw is! List<int>) {
              throw const QuickShareException('Ожидался зашифрованный кадр');
            }
            final plain = await cipher!.decrypt(raw);
            final control = _decodeControl(plain);
            final type = '${control['type'] ?? ''}';
            if (type == 'error') {
              throw QuickShareException(
                '${control['message'] ?? 'Ошибка приёмника'}',
              );
            }
            if (type == 'ack' && (control['id'] as num?)?.toInt() == id) {
              if (control['ok'] == false) {
                throw QuickShareException(
                  '${control['error'] ?? 'Приёмник отклонил запрос'}',
                );
              }
              return;
            }
          }
        }

        final offerId = nextId++;
        await _sendControl(socket, cipher, <String, dynamic>{
          'type': 'offer',
          'id': offerId,
          'text': normalizedText,
          'items': <Map<String, dynamic>>[
            for (final file in files)
              <String, dynamic>{'name': file.name, 'size': file.size},
          ],
        });
        await expectAck(offerId);

        var totalSent = 0;
        for (var i = 0; i < files.length; i++) {
          final file = files[i];
          final beginId = nextId++;
          await _sendControl(socket, cipher, <String, dynamic>{
            'type': 'file_begin',
            'id': beginId,
            'index': i,
            'name': file.name,
            'size': file.size,
          });
          await expectAck(beginId);
          final collector = _DigestCollector();
          final hashInput = crypto.sha256.startChunkedConversion(collector);
          var sentInFile = 0;
          await for (final chunk in file.file.openRead()) {
            if (chunk.isEmpty) {
              continue;
            }
            hashInput.add(chunk);
            await _sendChunk(socket, cipher, chunk);
            sentInFile += chunk.length;
            totalSent += chunk.length;
            onProgress?.call(
              QuickShareSendProgress(
                name: file.name,
                sentBytes: sentInFile,
                totalBytes: file.size,
                completedFiles: i,
                totalFiles: files.length,
                direction: 'send',
                done: false,
              ),
            );
          }
          hashInput.close();
          final sha = collector.value?.toString() ?? '';
          final endId = nextId++;
          await _sendControl(socket, cipher, <String, dynamic>{
            'type': 'file_end',
            'id': endId,
            'index': i,
            'sha256': sha,
          });
          await expectAck(endId);
          onProgress?.call(
            QuickShareSendProgress(
              name: file.name,
              sentBytes: file.size,
              totalBytes: file.size,
              completedFiles: i + 1,
              totalFiles: files.length,
              direction: 'send',
              done: true,
            ),
          );
        }

        final doneId = nextId++;
        await _sendControl(socket, cipher, <String, dynamic>{
          'type': 'done',
          'id': doneId,
          'files': files.length,
          'textSent': normalizedText.isNotEmpty,
        });
        await expectAck(doneId);
        await iterator.cancel();
        return QuickShareSendResult(
          sentFiles: <String>[for (final file in files) file.name],
          sentBytes: totalSent,
          sentText: normalizedText.isNotEmpty,
        );
      } finally {
        await iterator.cancel().catchError((Object _) {});
      }
    } on QuickShareException {
      rethrow;
    } on TimeoutException {
      throw const QuickShareException('Не удалось подключиться к устройству');
    } catch (error) {
      throw QuickShareException('Ошибка отправки: $error');
    } finally {
      cipher?.wipe();
      if (keyBytes != null) {
        keyBytes.fillRange(0, keyBytes.length, 0);
      }
      try {
        await socket?.close();
      } catch (_) {}
    }
  }

  /// Освобождает все ресурсы (идемпотентно).
  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    await closeReceiving(reason: 'disposed');
    _disposed = true;
    try {
      await _discovery?.stop();
    } catch (_) {}
    _discovery = null;
    if (!_eventsController.isClosed) {
      await _eventsController.close();
    }
  }
}

class _PlannedIncomingFile {
  const _PlannedIncomingFile(this.name, this.size);

  final String name;
  final int size;
}

class _OutgoingFile {
  const _OutgoingFile({
    required this.file,
    required this.name,
    required this.size,
  });

  final File file;
  final String name;
  final int size;
}

class _ReceiverState {
  List<_PlannedIncomingFile> files = const <_PlannedIncomingFile>[];
  int completedFiles = 0;
  int nextFileIndex = 0;
  String receivedText = '';
  bool fileStarted = false;
  int? currentIndex;
  String? currentName;
  File? currentTarget;
  File? currentPart;
  IOSink? currentSink;
  ByteConversionSink? currentHashInput;
  final _DigestCollector hashCollector = _DigestCollector();
  int currentWritten = 0;
  int currentExpectedSize = 0;
  String? currentSha256;
  final Set<String> reservedNames = <String>{};

  Future<void> abortCurrent() async {
    final sink = currentSink;
    currentSink = null;
    if (sink != null) {
      try {
        await sink.flush();
      } catch (_) {}
      try {
        await sink.close();
      } catch (_) {}
    }
    final input = currentHashInput;
    currentHashInput = null;
    if (input != null) {
      try {
        input.close();
      } catch (_) {}
    }
    hashCollector.value = null;
    final part = currentPart;
    currentPart = null;
    currentTarget = null;
    currentIndex = null;
    currentName = null;
    currentWritten = 0;
    currentExpectedSize = 0;
    currentSha256 = null;
    fileStarted = false;
    if (part != null) {
      try {
        if (await part.exists()) {
          await part.delete();
        }
      } catch (_) {}
    }
  }

  Future<void> cleanup() => abortCurrent();
}
