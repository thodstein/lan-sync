/// Веб-доступ LAN Sync (браузерный кабинет по сети/VPN) и гостевой приём файлов.
///
/// Встроенный HTTP-сервер (shelf) с токеном доступа:
///  * постоянный режим — список проиндексированных файлов, скачивание и
///    загрузка в корневую папку синхронизации;
///  * гостевой режим — временная сессия (по умолчанию 5 минут) с одноразовым
///    6-значным кодом для загрузки файлов с любого устройства в локальной сети.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart' as crypto;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf/shelf_io.dart' as shelf_io;

import '../../core/database/app_database.dart';
import '../../core/models/enums.dart';
import '../../core/utils/path_sanitizer.dart';
import '../../sync/scanner/file_scanner.dart';

class GuestSession {
  const GuestSession({
    required this.code,
    required this.expiresAt,
    required this.urls,
    required this.folderPath,
  });

  final String code;
  final DateTime expiresAt;
  final List<String> urls;
  final String folderPath;
}

class WebAccessService {
  WebAccessService({
    required AppDatabase db,
    required FileScanner scanner,
    required String localName,
    this.bindAddress,
    this.portOverride,
    Future<Directory> Function()? downloadsDirProvider,
    DateTime Function()? clock,
  }) : _db = db,
       _scanner = scanner,
       _localName = localName,
       _downloadsDirProvider = downloadsDirProvider,
       _clock = clock ?? DateTime.now;

  static const int defaultPort = 48730;
  static const int maxUploadBytes = 300 * 1024 * 1024;
  static const int maxFailedAttemptsPerWindow = 8;
  static const Duration failedAttemptsWindow = Duration(minutes: 1);

  final AppDatabase _db;
  final FileScanner _scanner;
  final String _localName;
  final InternetAddress? bindAddress;
  final int? portOverride;
  final Future<Directory> Function()? _downloadsDirProvider;
  final DateTime Function() _clock;

  final Random _random = Random.secure();
  final Map<String, List<DateTime>> _failedAttempts =
      <String, List<DateTime>>{};
  HttpServer? _server;
  String? _guestCode;
  DateTime? _guestExpiresAt;
  Directory? _guestDir;
  Timer? _guestTimer;

  bool get isRunning => _server != null;
  int get boundPort => _server?.port ?? portOverride ?? defaultPort;

  String _clientIp(shelf.Request request) {
    try {
      final info = request.context['shelf.io.connection_info'];
      if (info is HttpConnectionInfo) {
        return info.remoteAddress.address;
      }
    } catch (_) {}
    return 'unknown';
  }

  bool _isRateLimited(String ip) {
    final list = _failedAttempts[ip];
    if (list == null) {
      return false;
    }
    final now = _clock();
    list.removeWhere((time) => now.difference(time) > failedAttemptsWindow);
    if (list.isEmpty) {
      _failedAttempts.remove(ip);
      return false;
    }
    return list.length >= maxFailedAttemptsPerWindow;
  }

  void _recordFailure(String ip) {
    _failedAttempts.putIfAbsent(ip, () => <DateTime>[]).add(_clock());
    if (_failedAttempts.length > 512) {
      final now = _clock();
      _failedAttempts.removeWhere(
        (_, list) =>
            list.isEmpty || now.difference(list.last) > failedAttemptsWindow,
      );
    }
  }

  Future<Directory> _downloadsDir() async {
    final provider = _downloadsDirProvider;
    if (provider != null) {
      return provider();
    }
    try {
      final downloads = await getDownloadsDirectory();
      if (downloads != null) {
        return downloads;
      }
    } catch (_) {}
    return getApplicationDocumentsDirectory();
  }

  String _randomHex(int bytes) {
    final buffer = StringBuffer();
    for (var i = 0; i < bytes; i++) {
      buffer.write(_random.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }

  Future<String> _token({bool regenerate = false}) async {
    var token = await _db.getKv(KvKeys.webAccessToken);
    if (regenerate || token == null || token.trim().length < 16) {
      token = _randomHex(16);
      await _db.setKv(KvKeys.webAccessToken, token);
    }
    return token;
  }

  Future<int> _configuredPort() async {
    if (portOverride != null) {
      return portOverride!;
    }
    final raw = await _db.getKv(
      KvKeys.webAccessPort,
      defaultValue: '$defaultPort',
    );
    final parsed = int.tryParse(raw ?? '');
    return (parsed != null && parsed > 0 && parsed < 65536)
        ? parsed
        : defaultPort;
  }

  Future<bool> isPersistentEnabled() async =>
      (await _db.getKv(KvKeys.webAccessEnabled, defaultValue: 'false')) ==
      'true';

  /// Запускает постоянный веб-доступ (если включён в настройках).
  Future<void> initialize() async {
    if (await isPersistentEnabled()) {
      try {
        await startPersistent();
      } catch (_) {
        // Порт занят или сеть недоступна — пользователь увидит ошибку в UI.
      }
    }
  }

  Future<void> _ensureServer() async {
    if (_server != null) {
      return;
    }
    final address = bindAddress ?? InternetAddress.anyIPv4;
    final port = await _configuredPort();
    _server = await shelf_io.serve(_handleRequest, address, port);
  }

  Future<void> _stopServerIfIdle() async {
    if (_guestCode != null || await isPersistentEnabled()) {
      return;
    }
    await _server?.close(force: true);
    _server = null;
  }

  Future<List<String>> urlsForToken(String token, {bool guest = false}) async {
    final port = boundPort;
    final urls = <String>[];
    final query = guest ? '?token=$token&guest=1' : '?token=$token';
    if (bindAddress != null && bindAddress!.isLoopback) {
      return <String>['http://127.0.0.1:$port/$query'];
    }
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final interface in interfaces) {
        for (final address in interface.addresses) {
          if (!address.isLoopback) {
            urls.add('http://${address.address}:$port/$query');
          }
        }
      }
    } catch (_) {}
    if (urls.isEmpty) {
      urls.add('http://127.0.0.1:$port/$query');
    }
    return urls;
  }

  Future<String> startPersistent() async {
    final token = await _token();
    await _ensureServer();
    return token;
  }

  /// Включает/выключает постоянный веб-доступ; возвращает токен.
  Future<String> setPersistentEnabled(bool enabled) async {
    await _db.setKv(KvKeys.webAccessEnabled, enabled ? 'true' : 'false');
    if (enabled) {
      final token = await _token();
      await _ensureServer();
      return token;
    }
    await _stopServerIfIdle();
    return _token();
  }

  Future<String> regenerateToken() async {
    final token = await _token(regenerate: true);
    if (await isPersistentEnabled()) {
      await _ensureServer();
    }
    return token;
  }

  Future<String> persistentToken() => _token();

  Future<List<String>> persistentUrls() async {
    final token = await _token();
    return urlsForToken(token);
  }

  /// Запускает временную гостевую сессию приёма файлов.
  Future<GuestSession> startGuest({
    Duration ttl = const Duration(minutes: 5),
  }) async {
    await _ensureServer();
    _guestCode ??= (_random.nextInt(900000) + 100000).toString();
    final now = _clock();
    _guestExpiresAt = now.add(ttl);
    final downloads = await _downloadsDir();
    _guestDir = Directory(p.join(downloads.path, 'LAN Sync Guest'));
    await _guestDir!.create(recursive: true);
    _guestTimer?.cancel();
    _guestTimer = Timer(ttl, () {
      unawaited(stopGuest(removeCode: true));
    });
    final urls = await urlsForToken(_guestCode!, guest: true);
    return GuestSession(
      code: _guestCode!,
      expiresAt: _guestExpiresAt!,
      urls: urls,
      folderPath: _guestDir!.path,
    );
  }

  Future<void> stopGuest({bool removeCode = false}) async {
    _guestTimer?.cancel();
    _guestTimer = null;
    _guestExpiresAt = null;
    if (removeCode) {
      _guestCode = null;
    }
    await _stopServerIfIdle();
  }

  Future<List<String>> listGuestFiles() async {
    final dir = _guestDir;
    if (dir == null || !await dir.exists()) {
      return const <String>[];
    }
    final names = <String>[];
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is File) {
        names.add(p.basename(entity.path));
      }
    }
    names.sort();
    return names;
  }

  Future<bool> _isValidGuestToken(String token) async {
    if (_guestCode == null || _guestExpiresAt == null) {
      return false;
    }
    if (_clock().isAfter(_guestExpiresAt!)) {
      await stopGuest(removeCode: true);
      return false;
    }
    return token == _guestCode;
  }

  shelf.Response _jsonResponse(Map<String, dynamic> body, {int status = 200}) {
    return shelf.Response(
      status,
      body: jsonEncode(body),
      headers: <String, String>{
        'content-type': 'application/json; charset=utf-8',
      },
    );
  }

  Future<shelf.Response> _handleRequest(shelf.Request request) async {
    try {
      final clientIp = _clientIp(request);
      if (_isRateLimited(clientIp)) {
        return shelf.Response(
          429,
          body: jsonEncode(<String, dynamic>{
            'ok': false,
            'error': 'Слишком много неверных попыток доступа. Повторите позже.',
          }),
          headers: <String, String>{
            'content-type': 'application/json; charset=utf-8',
            'retry-after': '60',
          },
        );
      }
      final token = request.url.queryParameters['token'] ?? '';
      final persistent = await isPersistentEnabled();
      final validPersistent = persistent && token == await _token();
      final validGuest = await _isValidGuestToken(token);
      if (!validPersistent && !validGuest) {
        _recordFailure(clientIp);
        return shelf.Response.forbidden(
          'Неверный или истёкший токен доступа LAN Sync',
        );
      }
      _failedAttempts.remove(clientIp);
      final path = '/${request.url.path}';
      if (request.method == 'GET' && path == '/') {
        return shelf.Response.ok(
          validGuest && !validPersistent ? _guestHtml() : _webHtml(),
          headers: <String, String>{'content-type': 'text/html; charset=utf-8'},
        );
      }
      if (validGuest && !validPersistent) {
        return await _handleGuest(request, path, token);
      }
      return await _handlePersistent(request, path, token);
    } catch (error) {
      return _jsonResponse(<String, dynamic>{
        'ok': false,
        'error': '$error',
      }, status: 500);
    }
  }

  Future<shelf.Response> _handleGuest(
    shelf.Request request,
    String path,
    String token,
  ) async {
    if (request.method == 'GET' && path == '/api/guest/list') {
      return _jsonResponse(<String, dynamic>{
        'ok': true,
        'files': await listGuestFiles(),
      });
    }
    if (request.method == 'POST' && path == '/api/guest/upload') {
      final name = request.url.queryParameters['name'] ?? '';
      final dir =
          _guestDir ??
          Directory(p.join((await _downloadsDir()).path, 'LAN Sync Guest'));
      await dir.create(recursive: true);
      final safeName = _uniqueName(
        dir,
        PathSanitizer.sanitizeFileName(name.isEmpty ? 'file.bin' : name),
      );
      final file = File(p.join(dir.path, safeName));
      final written = await _writeStreamToFile(request, file, maxUploadBytes);
      if (written < 0) {
        return _jsonResponse(<String, dynamic>{
          'ok': false,
          'error': 'Файл слишком большой',
        }, status: 413);
      }
      await _log(
        'guest',
        safeName,
        'Файл принят в гостевом режиме: ${file.path}',
      );
      return _jsonResponse(<String, dynamic>{'ok': true, 'file': safeName});
    }
    return shelf.Response.notFound('Not found');
  }

  Future<shelf.Response> _handlePersistent(
    shelf.Request request,
    String path,
    String token,
  ) async {
    if (request.method == 'GET' && path == '/api/status') {
      return _jsonResponse(<String, dynamic>{
        'ok': true,
        'deviceName': _localName,
        'files': (await _db.getAllIndexEntries())
            .where((row) => row.syncState != SyncFileState.deleted.name)
            .length,
      });
    }
    if (request.method == 'GET' && path == '/api/list') {
      final rows = await _db.getAllIndexEntries();
      final entries = <Map<String, dynamic>>[];
      for (final row in rows) {
        if (row.syncState == SyncFileState.deleted.name || row.sha256.isEmpty) {
          continue;
        }
        entries.add(<String, dynamic>{
          'id': row.id,
          'path': row.relativePath,
          'name': PathSanitizer.fileNameOf(row.relativePath),
          'category': row.category,
          'size': row.size,
          'modifiedAt': row.modifiedAt.toUtc().millisecondsSinceEpoch,
        });
      }
      entries.sort(
        (a, b) => '${b['modifiedAt']}'.compareTo('${a['modifiedAt']}'),
      );
      return _jsonResponse(<String, dynamic>{'ok': true, 'entries': entries});
    }
    if (request.method == 'GET' && path.startsWith('/api/download/')) {
      final id = int.tryParse(path.substring('/api/download/'.length));
      if (id == null) {
        return shelf.Response.notFound('Not found');
      }
      final rows = await _db.getAllIndexEntries();
      FileIndexEntry? row;
      for (final candidate in rows) {
        if (candidate.id == id &&
            candidate.syncState != SyncFileState.deleted.name) {
          row = candidate;
          break;
        }
      }
      if (row == null) {
        return shelf.Response.notFound('File not found');
      }
      final file = File(row.absolutePath);
      if (!await file.exists()) {
        return shelf.Response.notFound('File not found on disk');
      }
      final name = PathSanitizer.fileNameOf(row.relativePath);
      return shelf.Response.ok(
        file.openRead(),
        headers: <String, String>{
          'content-type': 'application/octet-stream',
          'content-length': '${await file.length()}',
          'content-disposition':
              'attachment; filename="${Uri.encodeComponent(name)}"',
        },
      );
    }
    if (request.method == 'POST' && path == '/api/upload') {
      final name = request.url.queryParameters['name'] ?? '';
      if (name.trim().isEmpty) {
        return _jsonResponse(<String, dynamic>{
          'ok': false,
          'error': 'Не передано имя файла',
        }, status: 400);
      }
      final contentLength = request.contentLength;
      if (contentLength != null && contentLength > maxUploadBytes) {
        return _jsonResponse(<String, dynamic>{
          'ok': false,
          'error': 'Файл больше допустимого размера',
        }, status: 413);
      }
      final root = await _scanner.resolveRootFolderPath();
      if (root.trim().isEmpty) {
        return _jsonResponse(<String, dynamic>{
          'ok': false,
          'error': 'Корневая папка синхронизации не выбрана',
        }, status: 400);
      }
      final categoryRaw = request.url.queryParameters['category'] ?? '';
      final category = FileCategory.values.firstWhere(
        (candidate) =>
            candidate.isFileCategory && candidate.name == categoryRaw,
        orElse: () => FileCategory.documents,
      );
      final now = _clock();
      final safeName = PathSanitizer.sanitizeFileName(name);
      final month = now.month.toString().padLeft(2, '0');
      final relativeRaw = '${category.name}/${now.year}/$month/$safeName';
      final sanitized = PathSanitizer.sanitizeRelativePath(relativeRaw);
      var relative = sanitized.sanitizedPath;
      var absolute = PathSanitizer.joinAbsolute(
        root,
        PathSanitizer.splitRelativeSegments(relative),
      );
      if (await File(absolute).exists()) {
        final alt = PathSanitizer.sanitizeFileName(
          PathSanitizer.conflictFileName(safeName, 'Web', now),
        );
        relative = '${category.name}/${now.year}/$month/$alt';
        absolute = PathSanitizer.joinAbsolute(
          root,
          PathSanitizer.splitRelativeSegments(relative),
        );
      }
      final target = File(absolute);
      final written = await _writeStreamToFile(request, target, maxUploadBytes);
      if (written < 0) {
        return _jsonResponse(<String, dynamic>{
          'ok': false,
          'error': 'Файл больше допустимого размера',
        }, status: 413);
      }
      final digest = await crypto.sha256.bind(target.openRead()).first;
      final sha256 = digest.toString();
      await _db.upsertIndexEntry(
        relativePath: relative,
        absolutePath: absolute,
        category: category.name,
        size: written,
        modifiedAt: now.toUtc(),
        sha256: sha256,
        syncState: SyncFileState.synced.name,
        lastSyncedAt: now,
        originalRelativePath: relative,
      );
      await _log(
        category.name,
        safeName,
        'Файл загружен через веб-доступ: $relative',
      );
      return _jsonResponse(<String, dynamic>{'ok': true, 'path': relative});
    }
    return shelf.Response.notFound('Not found');
  }

  /// Потоково записывает тело запроса в файл (без буферизации 300 МБ в RAM).
  /// Возвращает количество записанных байт или -1, если превышен лимит.
  Future<int> _writeStreamToFile(
    shelf.Request request,
    File file,
    int maxBytes,
  ) async {
    final contentLength = request.contentLength;
    if (contentLength != null && contentLength > maxBytes) {
      return -1;
    }
    await file.parent.create(recursive: true);
    final sink = file.openWrite();
    var total = 0;
    try {
      await for (final chunk in request.read()) {
        total += chunk.length;
        if (total > maxBytes) {
          await sink.close();
          try {
            if (await file.exists()) {
              await file.delete();
            }
          } catch (_) {}
          return -1;
        }
        sink.add(chunk);
      }
      await sink.flush();
      await sink.close();
      return total;
    } catch (_) {
      try {
        await sink.close();
      } catch (_) {}
      try {
        if (await file.exists()) {
          await file.delete();
        }
      } catch (_) {}
      rethrow;
    }
  }

  String _uniqueName(Directory dir, String name) {
    var candidate = name;
    var counter = 1;
    while (File(p.join(dir.path, candidate)).existsSync()) {
      final dot = name.lastIndexOf('.');
      final stem = dot > 0 ? name.substring(0, dot) : name;
      final ext = dot > 0 ? name.substring(dot) : '';
      candidate = '${stem}_$counter$ext';
      counter++;
    }
    return candidate;
  }

  Future<void> _log(String category, String fileName, String message) async {
    try {
      await _db.addLog(
        category: category,
        fileName: fileName,
        direction: 'web',
        status: SyncLogStatus.success.name,
        message: message,
      );
    } catch (_) {}
  }

  String _webHtml() {
    return '''<!DOCTYPE html>
<html lang="ru"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>LAN Sync Web</title>
<style>body{font-family:system-ui,sans-serif;margin:0;background:#f4fbf8;color:#102a26}header{background:#00695c;color:#fff;padding:16px 20px}h1{margin:0;font-size:20px}main{max-width:900px;margin:20px auto;padding:0 14px}section{background:#fff;border-radius:14px;padding:16px;margin-bottom:14px;box-shadow:0 1px 6px #0001}button{background:#00695c;color:#fff;border:0;border-radius:8px;padding:10px 14px;cursor:pointer}input[type=file]{margin-right:10px}.file{display:flex;justify-content:space-between;align-items:center;padding:9px 0;border-bottom:1px solid #e3efeb;gap:10px}.file small{color:#567}.file a{color:#00695c;text-decoration:none;font-weight:600}</style></head>
<body><header><h1>LAN Sync — веб-доступ</h1></header><main>
<section><div id="status">Загрузка…</div><p><input type="file" id="file"><button onclick="upload()">Загрузить файл</button></p><small>Загрузка попадёт в корневую папку синхронизации и станет доступна сопряжённым устройствам.</small></section>
<section><h3>Файлы</h3><div id="files">Загрузка…</div></section></main>
<script>
const token=new URLSearchParams(location.search).get('token')||'';
async function load(){const [st,ls]=await Promise.all([fetch('/api/status?token='+token).then(r=>r.json()),fetch('/api/list?token='+token).then(r=>r.json())]);document.getElementById('status').textContent=st.deviceName+': файлов '+st.files;const box=document.getElementById('files');box.innerHTML='';for(const f of ls.entries){const d=document.createElement('div');d.className='file';d.innerHTML='<span><b>'+f.name+'</b><br><small>'+f.path+' · '+(f.size/1024).toFixed(1)+' КБ</small></span><a href="/api/download/'+f.id+'?token='+token+'">Скачать</a>';box.appendChild(d);}if(!ls.entries.length)box.textContent='Файлов пока нет';}
async function upload(){const f=document.getElementById('file').files[0];if(!f)return;const r=await fetch('/api/upload?token='+token+'&name='+encodeURIComponent(f.name),{method:'POST',body:f});const j=await r.json();alert(j.ok?'Загружено: '+j.path:'Ошибка: '+(j.error||r.status));load();}
load();
</script></body></html>''';
  }

  String _guestHtml() {
    return '''<!DOCTYPE html>
<html lang="ru"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>LAN Sync — отправить файл</title>
<style>body{font-family:system-ui,sans-serif;margin:0;background:#f4fbf8;color:#102a26}header{background:#00695c;color:#fff;padding:18px 20px}h1{margin:0;font-size:20px}main{max-width:640px;margin:24px auto;padding:0 14px}section{background:#fff;border-radius:14px;padding:18px;box-shadow:0 1px 6px #0001}button{background:#00695c;color:#fff;border:0;border-radius:8px;padding:11px 16px;cursor:pointer}input[type=file]{margin:10px 0}</style></head>
<body><header><h1>LAN Sync — отправить файл рядом</h1></header><main><section>
<p>Выберите файл и отправьте его на компьютер LAN Sync. Сессия временная и защищена кодом доступа.</p>
<input type="file" id="file"><br><button onclick="upload()">Отправить файл</button>
<p id="res"></p></section></main>
<script>
const token=new URLSearchParams(location.search).get('token')||'';
async function upload(){const f=document.getElementById('file').files[0];if(!f){document.getElementById('res').textContent='Выберите файл';return;}document.getElementById('res').textContent='Отправка…';const r=await fetch('/api/guest/upload?token='+token+'&name='+encodeURIComponent(f.name),{method:'POST',body:f});const j=await r.json();document.getElementById('res').textContent=j.ok?'Файл отправлен: '+j.file:'Ошибка: '+(j.error||r.status);}
</script></body></html>''';
  }

  Future<void> dispose() async {
    _guestTimer?.cancel();
    _guestTimer = null;
    await _server?.close(force: true);
    _server = null;
  }
}
