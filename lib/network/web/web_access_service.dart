/// Веб-доступ LAN Sync (браузерный кабинет по сети/VPN) и гостевой приём файлов.
///
/// Встроенный HTTP/HTTPS-сервер (shelf) с токеном доступа:
///  * постоянный режим — веб-кабинет 2.0 (PWA, дерево папок, превью,
///    загрузка drag&drop, временные ссылки), cookie-вход по одноразовому QR;
///  * гостевой режим — временная сессия (по умолчанию 5 минут) с одноразовым
///    6-значным кодом для загрузки файлов с любого устройства в локальной сети;
///  * временные ссылки `/s/<token>` — одноразовое/ограниченное скачивание
///    файла из индекса без постоянного токена веб-доступа;
///  * HTTPS с самоподписанным сертификатом (EC P-256, SAN: localhost,
///    127.0.0.1, имя устройства и LAN IPv4).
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
import 'share_link_service.dart';
import 'web_cabinet_assets.dart';
import 'web_certificate.dart';

export 'share_link_service.dart';
export 'web_certificate.dart';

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

/// Созданная временная ссылка вместе с готовыми URL для скачивания.
class ShareLinkCreated {
  const ShareLinkCreated({required this.link, required this.urls});

  final ShareLink link;
  final List<String> urls;
}

/// Временная ссылка для отображения в UI (URL только для активных ссылок).
class ShareLinkView {
  const ShareLinkView({required this.link, required this.urls});

  final ShareLink link;
  final List<String> urls;
}

/// Одноразовая QR-ссылка для входа в веб-кабинет с телефона.
///
/// В URL нет постоянного токена: только короткоживущий одноразовый токен,
/// который обменивается на HttpOnly-cookie при открытии `/qr/<token>`.
class WebQrLogin {
  const WebQrLogin({
    required this.urls,
    required this.primaryUrl,
    required this.expiresAt,
  });

  final List<String> urls;
  final String primaryUrl;
  final DateTime expiresAt;
}

class WebAccessService {
  WebAccessService({
    required AppDatabase db,
    required FileScanner scanner,
    required String localName,
    this.bindAddress,
    int? portOverride,
    int? port,
    Future<Directory> Function()? downloadsDirProvider,
    DateTime Function()? clock,
    ShareLinkService? shareLinks,
  }) : _db = db,
       _scanner = scanner,
       _localName = localName,
       portOverride = portOverride ?? port,
       _downloadsDirProvider = downloadsDirProvider,
       _clock = clock ?? DateTime.now,
       _shareLinks = shareLinks;

  static const int defaultPort = 48730;
  static const int maxUploadBytes = 300 * 1024 * 1024;
  static const int maxFailedAttemptsPerWindow = 8;
  static const Duration failedAttemptsWindow = Duration(minutes: 1);
  static const int maxPreviewImageBytes = 20 * 1024 * 1024;
  static const int maxPreviewTextBytes = 200 * 1024;
  static const int maxQrTokens = 64;
  static const int maxJsonBodyBytes = 16 * 1024;

  static const Set<String> previewImageExtensions = <String>{
    '.jpg',
    '.jpeg',
    '.png',
    '.gif',
    '.webp',
    '.bmp',
  };

  static const Set<String> previewTextExtensions = <String>{
    '.txt',
    '.md',
    '.json',
    '.csv',
    '.log',
    '.xml',
    '.yaml',
    '.yml',
    '.ini',
    '.conf',
    '.dart',
  };

  final AppDatabase _db;
  final FileScanner _scanner;
  final String _localName;
  final InternetAddress? bindAddress;
  final int? portOverride;
  final Future<Directory> Function()? _downloadsDirProvider;
  final DateTime Function() _clock;
  ShareLinkService? _shareLinks;

  /// Подключает (или отключает) сервис временных ссылок.
  void setShareLinks(ShareLinkService? service) {
    _shareLinks = service;
  }

  final Random _random = Random.secure();
  final Map<String, List<DateTime>> _failedAttempts =
      <String, List<DateTime>>{};
  final Map<String, DateTime> _qrTokens = <String, DateTime>{};
  HttpServer? _server;
  String? _guestCode;
  DateTime? _guestExpiresAt;
  Directory? _guestDir;
  Timer? _guestTimer;
  bool _tlsActive = false;
  String? _lastTlsError;

  bool get isRunning => _server != null;
  int get boundPort => _server?.port ?? portOverride ?? defaultPort;

  /// Активен ли HTTPS на запущенном сервере.
  bool get isTlsActive => _tlsActive;

  /// Понятное описание последней ошибки TLS (без секретов/ключей).
  String? get lastTlsError => _lastTlsError;

  Future<bool> isTlsEnabled() async =>
      (await _db.getKv(KvKeys.webAccessTlsEnabled, defaultValue: 'false')) ==
      'true';

  bool get isPersistentEnabledCached => false;

  Future<bool> _useHttps() async {
    if (_server != null) {
      return _tlsActive;
    }
    return isTlsEnabled();
  }

  Future<List<String>> _lanAddresses() async {
    final addresses = <String>[];
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final interface in interfaces) {
        for (final address in interface.addresses) {
          if (!address.isLoopback) {
            addresses.add(address.address);
          }
        }
      }
    } catch (_) {}
    return addresses;
  }

  String _formatTlsError(Object error) {
    final text = error.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
    if (text.length <= 300) {
      return text;
    }
    return '${text.substring(0, 300)}…';
  }

  Future<WebCertificate> _ensureCertificate() async {
    final existingCert = await _db.getKv(KvKeys.webTlsCertPem);
    final existingKey = await _db.getKv(KvKeys.webTlsKeyPem);
    final addresses = await _lanAddresses();
    final cert = await WebCertificate.loadOrCreate(
      localName: _localName,
      lanAddresses: addresses,
      existingCertPem: existingCert,
      existingKeyPem: existingKey,
      clock: _clock,
    );
    if (cert.regenerated ||
        existingCert != cert.certPem ||
        existingKey != cert.keyPem) {
      await _db.setKv(KvKeys.webTlsCertPem, cert.certPem);
      await _db.setKv(KvKeys.webTlsKeyPem, cert.keyPem);
    }
    return cert;
  }

  /// Включает/выключает HTTPS (TLS) для веб-кабинета.
  ///
  /// При включении генерирует (или переиспользует) самоподписанный сертификат.
  /// Если сервер уже запущен — перезапускает его на том же порту. При ошибке
  /// запуска TLS флаг не сохраняется, возвращается `false`, сервер остаётся
  /// в рабочем HTTP-режиме (текст ошибки — в [lastTlsError]).
  Future<bool> setTlsEnabled(bool enabled) async {
    if (enabled) {
      try {
        await _ensureCertificate();
      } catch (error) {
        _lastTlsError = _formatTlsError(error);
        return false;
      }
      final server = _server;
      if (server != null) {
        final oldPort = server.port;
        await server.close(force: true);
        _server = null;
        try {
          await _startServer(tls: true, port: oldPort);
        } catch (error) {
          _lastTlsError = _formatTlsError(error);
          _tlsActive = false;
          try {
            await _startServer(tls: false, port: oldPort);
          } catch (fallbackError) {
            _lastTlsError =
                '${_lastTlsError ?? ''}; HTTP fallback: ${_formatTlsError(fallbackError)}';
          }
          return false;
        }
      }
      await _db.setKv(KvKeys.webAccessTlsEnabled, 'true');
      _lastTlsError = null;
      return true;
    }
    if (_server != null && _tlsActive) {
      final oldPort = _server!.port;
      await _server!.close(force: true);
      _server = null;
      try {
        await _startServer(tls: false, port: oldPort);
      } catch (error) {
        _lastTlsError = _formatTlsError(error);
        _tlsActive = false;
        try {
          await _startServer(tls: true, port: oldPort);
        } catch (_) {}
        return false;
      }
    }
    await _db.setKv(KvKeys.webAccessTlsEnabled, 'false');
    _tlsActive = false;
    _lastTlsError = null;
    return true;
  }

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
  ///
  /// При ошибке TLS сервер откатывается на HTTP; ошибка сохраняется в
  /// [lastTlsError] и пишется в журнал (без ключей/сертификата).
  Future<void> initialize() async {
    if (await isPersistentEnabled()) {
      try {
        await startPersistent();
      } catch (error) {
        _lastTlsError ??= _formatTlsError(error);
        await _log(
          'web',
          'WebAccess',
          'Не удалось запустить веб-доступ: ${_formatTlsError(error)}',
        );
      }
    }
  }

  Future<void> _startServer({required bool tls, int? port}) async {
    final bindPort = port ?? await _configuredPort();
    final address = bindAddress ?? InternetAddress.anyIPv4;
    SecurityContext? securityContext;
    if (tls) {
      final cert = await _ensureCertificate();
      securityContext = WebCertificate.createSecurityContext(
        cert.certPem,
        cert.keyPem,
      );
    }
    final server = await shelf_io.serve(
      _securedRequest,
      address,
      bindPort,
      securityContext: securityContext,
    );
    _server = server;
    _tlsActive = tls;
    if (tls) {
      _lastTlsError = null;
    }
  }

  Future<void> _ensureServer() async {
    if (_server != null) {
      return;
    }
    if (await isTlsEnabled()) {
      try {
        await _startServer(tls: true);
        return;
      } catch (error) {
        _lastTlsError = _formatTlsError(error);
        _tlsActive = false;
        await _log(
          'web',
          'TLS',
          'Не удалось запустить HTTPS-сервер, выполнен откат на HTTP: $_lastTlsError',
        );
      }
    }
    await _startServer(tls: false);
    _tlsActive = false;
  }

  Future<void> _stopServerIfIdle() async {
    if (_guestCode != null || await isPersistentEnabled()) {
      return;
    }
    if (await _shareLinks?.hasActiveLinks() ?? false) {
      return;
    }
    await _server?.close(force: true);
    _server = null;
    _tlsActive = false;
  }

  /// Базовые LAN-адреса сервера (`http://` или `https://`) без query-параметров.
  Future<List<String>> _lanBaseUrls() async {
    final port = boundPort;
    final scheme = await _useHttps() ? 'https' : 'http';
    final urls = <String>[];
    if (bindAddress != null && bindAddress!.isLoopback) {
      return <String>['$scheme://127.0.0.1:$port'];
    }
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final interface in interfaces) {
        for (final address in interface.addresses) {
          if (!address.isLoopback) {
            urls.add('$scheme://${address.address}:$port');
          }
        }
      }
    } catch (_) {}
    if (urls.isEmpty) {
      urls.add('$scheme://127.0.0.1:$port');
    }
    return urls;
  }

  /// Публичные базовые адреса веб-доступа для UI (например, временных ссылок).
  Future<List<String>> baseUrls() => _lanBaseUrls();

  Future<List<String>> urlsForToken(String token, {bool guest = false}) async {
    final query = guest ? '?token=$token&guest=1' : '?token=$token';
    final bases = await _lanBaseUrls();
    return bases.map((base) => '$base/$query').toList(growable: false);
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

  /// Создаёт одноразовую QR-ссылку для входа в веб-кабинет (TTL по умолчанию 2 минуты).
  Future<WebQrLogin> createQrLogin({
    Duration ttl = const Duration(minutes: 2),
  }) async {
    if (ttl <= Duration.zero) {
      throw ArgumentError.value(
        ttl,
        'ttl',
        'Срок действия должен быть больше нуля',
      );
    }
    if (!await isPersistentEnabled()) {
      throw StateError('Веб-доступ выключен');
    }
    await _ensureServer();
    final now = _clock();
    _qrTokens.removeWhere((_, expiresAt) => !expiresAt.isAfter(now));
    while (_qrTokens.length >= maxQrTokens) {
      String? oldestKey;
      DateTime? oldestExpiry;
      _qrTokens.forEach((key, expiry) {
        if (oldestExpiry == null || expiry.isBefore(oldestExpiry!)) {
          oldestExpiry = expiry;
          oldestKey = key;
        }
      });
      if (oldestKey == null) {
        break;
      }
      _qrTokens.remove(oldestKey);
    }
    final oneTimeToken = _randomHex(16);
    final expiresAt = now.add(ttl);
    _qrTokens[oneTimeToken] = expiresAt;
    final bases = await _lanBaseUrls();
    final urls = bases
        .map((base) => '$base/qr/$oneTimeToken')
        .toList(growable: false);
    return WebQrLogin(
      urls: urls,
      primaryUrl: urls.isEmpty ? '' : urls.first,
      expiresAt: expiresAt,
    );
  }

  /// Создаёт временную ссылку на файл и поднимает HTTP/HTTPS-сервер при необходимости.
  Future<ShareLinkCreated> createShareLink({
    required String relativePath,
    String category = '',
    Duration ttl = const Duration(hours: 24),
    int maxDownloads = 0,
  }) async {
    final service = _shareLinks;
    if (service == null) {
      throw StateError('Сервис временных ссылок не подключён');
    }
    final link = await service.create(
      relativePath: relativePath,
      category: category,
      ttl: ttl,
      maxDownloads: maxDownloads,
    );
    try {
      await _ensureServer();
    } catch (_) {
      // Сервер не поднялся — не оставляем висящую активную ссылку.
      await service.revoke(link.id);
      rethrow;
    }
    final bases = await _lanBaseUrls();
    final urls = bases
        .map((base) => '$base${link.urlPath}')
        .toList(growable: false);
    return ShareLinkCreated(link: link, urls: urls);
  }

  /// Список временных ссылок для UI; URL строятся только для активных.
  Future<List<ShareLinkView>> listShareLinks({
    bool includeInactive = false,
  }) async {
    final service = _shareLinks;
    if (service == null) {
      return const <ShareLinkView>[];
    }
    final links = await service.list(includeInactive: includeInactive);
    if (links.isEmpty) {
      return const <ShareLinkView>[];
    }
    final bases = await _lanBaseUrls();
    final now = _clock().toUtc();
    return links
        .map((link) {
          final urls = link.isActive(now)
              ? bases
                    .map((base) => '$base${link.urlPath}')
                    .toList(growable: false)
              : const <String>[];
          return ShareLinkView(link: link, urls: urls);
        })
        .toList(growable: false);
  }

  Future<void> revokeShareLink(String id) async {
    final service = _shareLinks;
    if (service == null) {
      return;
    }
    await service.revoke(id);
    await _stopServerIfIdle();
  }

  Future<void> revokeAllShareLinks() async {
    final service = _shareLinks;
    if (service == null) {
      return;
    }
    await service.revokeAll();
    await _stopServerIfIdle();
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
    return _constantTimeEquals(token, _guestCode!);
  }

  bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) {
      return false;
    }
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }

  String? _cookieValue(shelf.Request request, String name) {
    final header = request.headers['cookie'];
    if (header == null || header.isEmpty) {
      return null;
    }
    for (final part in header.split(';')) {
      final trimmed = part.trim();
      if (trimmed.isEmpty) {
        continue;
      }
      final separator = trimmed.indexOf('=');
      if (separator <= 0) {
        continue;
      }
      final key = trimmed.substring(0, separator).trim();
      if (key != name) {
        continue;
      }
      var value = trimmed.substring(separator + 1).trim();
      if (value.length >= 2 && value.startsWith('"') && value.endsWith('"')) {
        value = value.substring(1, value.length - 1);
      }
      return value;
    }
    return null;
  }

  Future<shelf.Response> _securedRequest(shelf.Request request) async {
    shelf.Response response;
    try {
      response = await _handleRequest(request);
    } catch (_) {
      response = _jsonResponse(<String, dynamic>{
        'ok': false,
        'error': 'Внутренняя ошибка сервера',
      }, status: 500);
    }
    final extraHeaders = <String, String>{
      'x-content-type-options': 'nosniff',
      'x-frame-options': 'DENY',
      'referrer-policy': 'no-referrer',
      'permissions-policy': 'camera=(), microphone=(), geolocation=()',
    };
    final contentType = (response.headers['content-type'] ?? '').toLowerCase();
    if (contentType.startsWith('text/html')) {
      extraHeaders['content-security-policy'] = webContentSecurityPolicy;
    }
    if (contentType.startsWith('application/json') &&
        !response.headers.containsKey('cache-control')) {
      extraHeaders['cache-control'] = 'no-store';
    }
    if (_tlsActive) {
      extraHeaders['strict-transport-security'] = 'max-age=31536000';
    }
    return response.change(headers: extraHeaders);
  }

  shelf.Response _jsonResponse(
    Map<String, dynamic> body, {
    int status = 200,
    Map<String, String> extraHeaders = const <String, String>{},
  }) {
    return shelf.Response(
      status,
      body: jsonEncode(body),
      headers: <String, String>{
        'content-type': 'application/json; charset=utf-8',
        'cache-control': 'no-store',
        ...extraHeaders,
      },
    );
  }

  shelf.Response _htmlResponse(
    int status,
    String title,
    String message, {
    Map<String, String> extraHeaders = const <String, String>{},
  }) {
    const escape = HtmlEscape();
    final safeTitle = escape.convert(title);
    final safeMessage = escape.convert(message);
    final body =
        '<!DOCTYPE html><html lang="ru"><head><meta charset="utf-8">'
        '<meta name="viewport" content="width=device-width,initial-scale=1">'
        '<meta name="theme-color" content="#00695c">'
        '<title>$safeTitle — LAN Sync</title>'
        '<link rel="manifest" href="/manifest.webmanifest">'
        '<link rel="icon" href="/icon.svg" type="image/svg+xml">'
        '<link rel="stylesheet" href="/app.css"></head>'
        '<body data-page="error"><main class="error-page">'
        '<div class="card error-card"><h1>$safeTitle</h1>'
        '<p>$safeMessage</p></div></main></body></html>';
    return shelf.Response(
      status,
      body: body,
      headers: <String, String>{
        'content-type': 'text/html; charset=utf-8',
        'cache-control': 'no-store',
        ...extraHeaders,
      },
    );
  }

  shelf.Response _webPageResponse() {
    return shelf.Response.ok(
      webCabinetHtml,
      headers: <String, String>{
        'content-type': 'text/html; charset=utf-8',
        'cache-control': 'no-store',
      },
    );
  }

  shelf.Response _guestPageResponse() {
    return shelf.Response.ok(
      webGuestHtml,
      headers: <String, String>{
        'content-type': 'text/html; charset=utf-8',
        'cache-control': 'no-store',
      },
    );
  }

  String _asciiFileName(String fileName) {
    final fallback = StringBuffer();
    for (final rune in fileName.runes) {
      if (rune >= 0x20 && rune <= 0x7e && rune != 0x22 && rune != 0x5c) {
        fallback.writeCharCode(rune);
      } else {
        fallback.write('_');
      }
    }
    final asciiName = fallback.toString().trim();
    return asciiName.isEmpty ? 'file' : asciiName;
  }

  String _attachmentHeader(String fileName) {
    final asciiName = _asciiFileName(fileName);
    final encoded = Uri.encodeComponent(fileName);
    return 'attachment; filename="$asciiName"; filename*=UTF-8\'\'$encoded';
  }

  String _inlineHeader(String fileName) {
    final asciiName = _asciiFileName(fileName);
    final encoded = Uri.encodeComponent(fileName);
    return 'inline; filename="$asciiName"; filename*=UTF-8\'\'$encoded';
  }

  shelf.Response? _handleStaticAsset(shelf.Request request, String path) {
    if (request.method != 'GET' && request.method != 'HEAD') {
      return null;
    }
    switch (path) {
      case '/manifest.webmanifest':
        return shelf.Response.ok(
          webManifestJson,
          headers: <String, String>{
            'content-type': 'application/manifest+json; charset=utf-8',
            'cache-control': 'no-cache',
          },
        );
      case '/icon.svg':
        return shelf.Response.ok(
          webIconSvg,
          headers: <String, String>{
            'content-type': 'image/svg+xml; charset=utf-8',
            'cache-control': 'public, max-age=3600',
          },
        );
      case '/sw.js':
        return shelf.Response.ok(
          webServiceWorkerJs,
          headers: <String, String>{
            'content-type': 'application/javascript; charset=utf-8',
            'cache-control': 'no-cache',
          },
        );
      case '/app.js':
        return shelf.Response.ok(
          webAppJs,
          headers: <String, String>{
            'content-type': 'application/javascript; charset=utf-8',
            'cache-control': 'no-cache',
          },
        );
      case '/app.css':
        return shelf.Response.ok(
          webAppCss,
          headers: <String, String>{
            'content-type': 'text/css; charset=utf-8',
            'cache-control': 'no-cache',
          },
        );
    }
    return null;
  }

  Future<shelf.Response> _handleShareLink(
    shelf.Request request,
    String path,
  ) async {
    final clientIp = _clientIp(request);
    if (_isRateLimited(clientIp)) {
      return _htmlResponse(
        429,
        'Слишком много попыток',
        'Слишком много неверных попыток доступа. Повторите позже.',
        extraHeaders: const <String, String>{'retry-after': '60'},
      );
    }
    final service = _shareLinks;
    if (service == null) {
      return _htmlResponse(
        404,
        'Ссылка не найдена',
        'Ссылка не найдена или уже удалена.',
      );
    }
    var token = path.substring(3);
    if (token.endsWith('/')) {
      token = token.substring(0, token.length - 1);
    }
    final access = await service.authorize(token);
    switch (access.status) {
      case ShareLinkAccessStatus.notFound:
        _recordFailure(clientIp);
        return _htmlResponse(
          404,
          'Ссылка не найдена',
          'Ссылка не найдена или больше не действует.',
        );
      case ShareLinkAccessStatus.expired:
        return _htmlResponse(
          410,
          'Ссылка истекла',
          'Срок действия этой ссылки истёк. Попросите владельца создать новую.',
        );
      case ShareLinkAccessStatus.revoked:
        return _htmlResponse(
          410,
          'Ссылка отозвана',
          'Эта ссылка была отозвана владельцем.',
        );
      case ShareLinkAccessStatus.downloadLimitReached:
        return _htmlResponse(
          410,
          'Лимит скачиваний исчерпан',
          'Лимит скачиваний по этой ссылке исчерпан.',
        );
      case ShareLinkAccessStatus.fileMissing:
        return _htmlResponse(404, 'Файл недоступен', 'Файл больше недоступен.');
      case ShareLinkAccessStatus.ok:
        break;
    }
    final link = access.link!;
    final isGet = request.method == 'GET';
    // HEAD не расходует лимит скачиваний: некоторые менеджеры загрузок
    // сначала запрашивают метаданные файла, а затем скачивают его.
    final updated = isGet ? await service.recordDownload(link.id) : link;
    if (updated == null) {
      // Ссылка успела исчерпать лимит или была отозвана между проверкой и
      // учётом скачивания.
      return _htmlResponse(
        410,
        'Лимит скачиваний исчерпан',
        'Ссылка больше не действует: лимит скачиваний исчерпан или ссылка отозвана.',
      );
    }
    final file = File(access.absolutePath);
    final name = access.fileName.isNotEmpty
        ? access.fileName
        : updated.fileName;
    final headers = <String, String>{
      'content-type': 'application/octet-stream',
      'content-length': '${access.sizeBytes}',
      'content-disposition': _attachmentHeader(name),
      'cache-control': 'no-store',
      'x-content-type-options': 'nosniff',
      'referrer-policy': 'no-referrer',
    };
    if (!isGet) {
      return shelf.Response(200, headers: headers);
    }
    await _log(
      'share',
      updated.fileName,
      'Файл скачан по временной ссылке: ${updated.fileName}',
    );
    return shelf.Response(200, body: file.openRead(), headers: headers);
  }

  Future<shelf.Response> _handleQrLogin(
    shelf.Request request,
    String path,
  ) async {
    final clientIp = _clientIp(request);
    if (_isRateLimited(clientIp)) {
      return _htmlResponse(
        429,
        'Слишком много попыток',
        'Слишком много неверных попыток доступа. Повторите позже.',
        extraHeaders: const <String, String>{'retry-after': '60'},
      );
    }
    var token = path.substring('/qr/'.length);
    if (token.endsWith('/')) {
      token = token.substring(0, token.length - 1);
    }
    final wellFormed = RegExp(r'^[0-9a-f]{32}$').hasMatch(token);
    final expiresAt = wellFormed ? _qrTokens[token] : null;
    if (expiresAt == null) {
      _recordFailure(clientIp);
      return _htmlResponse(
        403,
        'Ссылка для входа недействительна',
        'QR-код уже использован или недействителен. Откройте новый QR-код в LAN Sync.',
      );
    }
    final now = _clock();
    if (!expiresAt.isAfter(now)) {
      _qrTokens.remove(token);
      _recordFailure(clientIp);
      return _htmlResponse(
        410,
        'QR-код истёк',
        'Срок действия QR-кода истёк. Откройте новый QR-код в LAN Sync.',
      );
    }
    // Одноразовый: токен удаляется до любых дальнейших проверок.
    _qrTokens.remove(token);
    _qrTokens.removeWhere((_, expiry) => !expiry.isAfter(now));
    if (!await isPersistentEnabled()) {
      _recordFailure(clientIp);
      return _htmlResponse(
        403,
        'Веб-доступ выключен',
        'Постоянный веб-доступ LAN Sync сейчас выключен.',
      );
    }
    final persistentToken = await _token();
    _failedAttempts.remove(clientIp);
    final secure = await _useHttps();
    final cookie =
        'lansync_token=$persistentToken; Path=/; HttpOnly; SameSite=Strict'
        '${secure ? '; Secure' : ''}';
    return shelf.Response(
      303,
      body:
          '<!DOCTYPE html><html lang="ru"><head><meta charset="utf-8">'
          '<title>Вход в LAN Sync</title></head><body>'
          '<p><a href="/">Перейти в веб-кабинет LAN Sync</a></p>'
          '</body></html>',
      headers: <String, String>{
        'content-type': 'text/html; charset=utf-8',
        'location': '/',
        'set-cookie': cookie,
        'cache-control': 'no-store',
      },
    );
  }

  Future<shelf.Response> _handleRequest(shelf.Request request) async {
    try {
      final path = '/${request.url.path}';
      final staticResponse = _handleStaticAsset(request, path);
      if (staticResponse != null) {
        return staticResponse;
      }
      // Временные ссылки /s/<token> не требуют токена веб-доступа.
      if (path.startsWith('/s/') &&
          (request.method == 'GET' || request.method == 'HEAD')) {
        return await _handleShareLink(request, path);
      }
      // Одноразовый QR-вход: обменивает токен из QR на HttpOnly-cookie.
      if (path.startsWith('/qr/') && request.method == 'GET') {
        return await _handleQrLogin(request, path);
      }
      final clientIp = _clientIp(request);
      if (_isRateLimited(clientIp)) {
        return _jsonResponse(
          <String, dynamic>{
            'ok': false,
            'error': 'Слишком много неверных попыток доступа. Повторите позже.',
          },
          status: 429,
          extraHeaders: const <String, String>{'retry-after': '60'},
        );
      }
      final queryToken = request.url.queryParameters['token'] ?? '';
      final cookieToken = _cookieValue(request, 'lansync_token');
      final persistent = await isPersistentEnabled();
      final persistentToken = persistent ? await _token() : '';
      final validPersistent =
          persistent &&
          ((queryToken.isNotEmpty &&
                  _constantTimeEquals(queryToken, persistentToken)) ||
              (cookieToken != null &&
                  cookieToken.isNotEmpty &&
                  _constantTimeEquals(cookieToken, persistentToken)));
      final validGuest =
          queryToken.isNotEmpty && await _isValidGuestToken(queryToken);
      if (!validPersistent && !validGuest) {
        _recordFailure(clientIp);
        return shelf.Response.forbidden(
          'Неверный или истёкший токен доступа LAN Sync',
        );
      }
      _failedAttempts.remove(clientIp);
      final guestOnly = validGuest && !validPersistent;
      if (request.method == 'GET' && path == '/') {
        return guestOnly ? _guestPageResponse() : _webPageResponse();
      }
      if (guestOnly) {
        return await _handleGuest(request, path, queryToken);
      }
      return await _handlePersistent(
        request,
        path,
        queryToken.isNotEmpty ? queryToken : (cookieToken ?? ''),
      );
    } catch (_) {
      return _jsonResponse(<String, dynamic>{
        'ok': false,
        'error': 'Внутренняя ошибка сервера',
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

  String? _previewKindFor(String fileName) {
    final extension = p.extension(fileName).toLowerCase();
    if (previewImageExtensions.contains(extension)) {
      return 'image';
    }
    if (previewTextExtensions.contains(extension)) {
      return 'text';
    }
    return null;
  }

  String _imageContentType(String extension) {
    switch (extension) {
      case '.png':
        return 'image/png';
      case '.gif':
        return 'image/gif';
      case '.webp':
        return 'image/webp';
      case '.bmp':
        return 'image/bmp';
      case '.jpg':
      case '.jpeg':
      default:
        return 'image/jpeg';
    }
  }

  String _normalizeIndexPath(String path) {
    final buffer = <String>[];
    for (final segment in path.replaceAll('\\', '/').split('/')) {
      final trimmed = segment.trim();
      if (trimmed.isEmpty || trimmed == '.' || trimmed == '..') {
        continue;
      }
      buffer.add(trimmed);
    }
    return buffer.join('/');
  }

  /// Нормализует параметр folder; возвращает `null` для опасных путей.
  String? _normalizeFolderParam(String raw) {
    final replaced = raw.replaceAll('\\', '/').trim();
    if (replaced.isEmpty) {
      return '';
    }
    if (replaced.startsWith('/') ||
        RegExp(r'^[A-Za-z]:').hasMatch(replaced) ||
        replaced.contains('\x00')) {
      return null;
    }
    final segments = <String>[];
    for (final rawSegment in replaced.split('/')) {
      final segment = rawSegment.trim();
      if (segment.isEmpty || segment == '.') {
        continue;
      }
      if (segment == '..' || segment.contains(':') || segment.contains('\\')) {
        return null;
      }
      segments.add(segment);
    }
    return segments.join('/');
  }

  Map<String, dynamic> _listEntryMap(
    FileIndexEntry row,
    String normalizedPath,
  ) {
    final name = PathSanitizer.fileNameOf(normalizedPath);
    return <String, dynamic>{
      'id': row.id,
      'path': row.relativePath,
      'name': name,
      'category': row.category,
      'size': row.size,
      'modifiedAt': row.modifiedAt.toUtc().millisecondsSinceEpoch,
      'previewKind': _previewKindFor(name),
      'folder': PathSanitizer.directoryOf(normalizedPath),
    };
  }

  Future<List<Map<String, dynamic>>> _buildFolderTree(
    List<FileIndexEntry> rows,
  ) async {
    final roots = <String, _FolderNode>{};
    for (final row in rows) {
      if (row.syncState == SyncFileState.deleted.name || row.sha256.isEmpty) {
        continue;
      }
      final segments = _normalizeIndexPath(row.relativePath)
          .split('/')
          .where((segment) => segment.isNotEmpty)
          .toList();
      if (segments.length < 2) {
        continue;
      }
      final folderSegments = segments.sublist(0, segments.length - 1);
      final size = row.size > 0 ? row.size : 0;
      var current = roots;
      var prefix = '';
      for (final segment in folderSegments) {
        prefix = prefix.isEmpty ? segment : '$prefix/$segment';
        final node = current.putIfAbsent(
          segment,
          () => _FolderNode(name: segment, path: prefix),
        );
        node.fileCount += 1;
        node.totalSize += size;
        current = node.children;
      }
    }
    final sorted = roots.values.toList(growable: false)
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return sorted.map((node) => node.toJson()).toList(growable: false);
  }

  Future<bool> _isInsideConfiguredRoot(String absolutePath) async {
    final configuredRoot =
        (await _db.getKv(KvKeys.rootFolderPath))?.trim() ?? '';
    if (configuredRoot.isEmpty) {
      // Корень не настроен в KV (например, legacy-тесты) — доверяем индексу.
      return true;
    }
    try {
      final root = p.normalize(p.absolute(configuredRoot));
      final candidate = p.normalize(p.absolute(absolutePath));
      if (p.equals(root, candidate)) {
        return false;
      }
      return p.isWithin(root, candidate);
    } catch (_) {
      return false;
    }
  }

  bool _isInsideRoot(String root, String candidate) {
    try {
      final rootAbs = p.normalize(p.absolute(root));
      final candidateAbs = p.normalize(p.absolute(candidate));
      if (p.equals(rootAbs, candidateAbs)) {
        return false;
      }
      return p.isWithin(rootAbs, candidateAbs);
    } catch (_) {
      return false;
    }
  }

  FileCategory _parseUploadCategory(String raw) {
    return FileCategory.values.firstWhere(
      (candidate) => candidate.isFileCategory && candidate.name == raw,
      orElse: () => FileCategory.documents,
    );
  }

  Future<shelf.Response> _handlePreview(int id) async {
    final rows = await _db.getAllIndexEntries();
    FileIndexEntry? row;
    for (final candidate in rows) {
      if (candidate.id == id &&
          candidate.syncState != SyncFileState.deleted.name &&
          candidate.sha256.isNotEmpty) {
        row = candidate;
        break;
      }
    }
    if (row == null) {
      return _jsonResponse(<String, dynamic>{
        'ok': false,
        'error': 'Файл не найден',
      }, status: 404);
    }
    if (!await _isInsideConfiguredRoot(row.absolutePath)) {
      return _jsonResponse(<String, dynamic>{
        'ok': false,
        'error': 'Файл не найден',
      }, status: 404);
    }
    final file = File(row.absolutePath);
    if (!await file.exists()) {
      return _jsonResponse(<String, dynamic>{
        'ok': false,
        'error': 'Файл не найден',
      }, status: 404);
    }
    final name = PathSanitizer.fileNameOf(
      row.relativePath.replaceAll('\\', '/'),
    );
    final kind = _previewKindFor(name);
    if (kind == null) {
      return _jsonResponse(<String, dynamic>{
        'ok': false,
        'error': 'Превью для этого типа файла недоступно',
      }, status: 415);
    }
    final length = await file.length();
    if (kind == 'image') {
      if (length > maxPreviewImageBytes) {
        return _jsonResponse(<String, dynamic>{
          'ok': false,
          'error': 'Файл слишком большой для превью',
        }, status: 415);
      }
      final extension = p.extension(name).toLowerCase();
      return shelf.Response.ok(
        file.openRead(),
        headers: <String, String>{
          'content-type': _imageContentType(extension),
          'content-length': '$length',
          'content-disposition': _inlineHeader(name),
          'cache-control': 'private, max-age=60',
        },
      );
    }
    if (length > maxPreviewTextBytes) {
      return _jsonResponse(<String, dynamic>{
        'ok': false,
        'error': 'Файл слишком большой для превью',
      }, status: 415);
    }
    final bytes = await file.openRead().fold<List<int>>(
      <int>[],
      (acc, chunk) => acc..addAll(chunk),
    );
    final text = utf8.decode(bytes, allowMalformed: true);
    final encoded = utf8.encode(text);
    return shelf.Response.ok(
      encoded,
      headers: <String, String>{
        'content-type': 'text/plain; charset=utf-8',
        'content-length': '${encoded.length}',
        'content-disposition': _inlineHeader(name),
        'cache-control': 'private, max-age=60',
      },
    );
  }

  Map<String, dynamic> _shareLinkJson(ShareLinkView view) {
    final link = view.link;
    final urls = view.urls;
    final now = _clock().toUtc();
    return <String, dynamic>{
      'id': link.id,
      'url': urls.isEmpty ? null : urls.first,
      'urls': urls,
      'urlPath': link.urlPath,
      'path': link.relativePath,
      'relativePath': link.relativePath,
      'fileName': link.fileName,
      'category': link.category,
      'sizeBytes': link.sizeBytes,
      'createdAt': link.createdAt.toUtc().toIso8601String(),
      'expiresAt': link.expiresAt.toUtc().toIso8601String(),
      'maxDownloads': link.maxDownloads,
      'downloads': link.downloadCount,
      'downloadCount': link.downloadCount,
      'revoked': link.revoked,
      'active': link.isActive(now),
    };
  }

  Future<Map<String, dynamic>?> _readJsonObject(shelf.Request request) async {
    final raw = <int>[];
    var exceeded = false;
    try {
      // Читаем поток до конца (чтобы корректно закрыть HTTP-соединение), но
      // храним в памяти не более maxJsonBodyBytes; остаток отбрасываем.
      await for (final chunk in request.read()) {
        if (exceeded) {
          continue;
        }
        if (raw.length + chunk.length > maxJsonBodyBytes) {
          exceeded = true;
          raw.clear();
        } else {
          raw.addAll(chunk);
        }
      }
    } catch (_) {
      return null;
    }
    if (exceeded) {
      return null;
    }
    try {
      final decoded = jsonDecode(utf8.decode(raw));
      if (decoded is Map<String, dynamic>) {
        return decoded;
      }
      if (decoded is Map) {
        return Map<String, dynamic>.from(decoded);
      }
    } catch (_) {}
    return null;
  }

  Future<shelf.Response> _handleShareLinksApi(shelf.Request request) async {
    if (request.method == 'GET') {
      final views = await listShareLinks();
      return _jsonResponse(<String, dynamic>{
        'ok': true,
        'links': views.map(_shareLinkJson).toList(growable: false),
      });
    }
    if (request.method == 'POST') {
      final data = await _readJsonObject(request);
      if (data == null) {
        return _jsonResponse(<String, dynamic>{
          'ok': false,
          'error': 'Некорректный JSON-запрос',
        }, status: 400);
      }
      final relativePath = (data['relativePath'] as String? ?? '').trim();
      if (relativePath.isEmpty ||
          !PathSanitizer.isSafeRelativePath(relativePath)) {
        return _jsonResponse(<String, dynamic>{
          'ok': false,
          'error': 'Недопустимый путь файла',
        }, status: 400);
      }
      final category = (data['category'] as String? ?? '').trim();
      final ttlRaw = data['ttlMinutes'];
      final int? ttlMinutes;
      if (ttlRaw == null) {
        ttlMinutes = 60;
      } else if (ttlRaw is num && ttlRaw == ttlRaw.roundToDouble()) {
        ttlMinutes = ttlRaw.toInt();
      } else if (ttlRaw is String) {
        ttlMinutes = int.tryParse(ttlRaw.trim());
      } else {
        ttlMinutes = null;
      }
      if (ttlMinutes == null || ttlMinutes < 5 || ttlMinutes > 30 * 24 * 60) {
        return _jsonResponse(<String, dynamic>{
          'ok': false,
          'error': 'Срок действия ссылки должен быть от 5 минут до 30 дней',
        }, status: 400);
      }
      final maxRaw = data['maxDownloads'];
      final int? maxDownloads;
      if (maxRaw == null) {
        maxDownloads = 0;
      } else if (maxRaw is num && maxRaw == maxRaw.roundToDouble()) {
        maxDownloads = maxRaw.toInt();
      } else if (maxRaw is String) {
        maxDownloads = int.tryParse(maxRaw.trim());
      } else {
        maxDownloads = null;
      }
      if (maxDownloads == null ||
          maxDownloads < 0 ||
          maxDownloads > ShareLinkService.maxDownloadsLimit) {
        return _jsonResponse(<String, dynamic>{
          'ok': false,
          'error':
              'Лимит скачиваний должен быть от 0 до ${ShareLinkService.maxDownloadsLimit} (0 — без ограничения)',
        }, status: 400);
      }
      try {
        final created = await createShareLink(
          relativePath: relativePath,
          category: category,
          ttl: Duration(minutes: ttlMinutes),
          maxDownloads: maxDownloads,
        );
        final linkMap = _shareLinkJson(
          ShareLinkView(link: created.link, urls: created.urls),
        );
        return _jsonResponse(<String, dynamic>{
          'ok': true,
          'link': linkMap,
          ...linkMap,
        });
      } on ShareLinkException catch (error) {
        final notFound = error.message.toLowerCase().contains('не найден');
        return _jsonResponse(<String, dynamic>{
          'ok': false,
          'error': error.message,
        }, status: notFound ? 404 : 400);
      } on StateError catch (error) {
        return _jsonResponse(<String, dynamic>{
          'ok': false,
          'error': error.message,
        }, status: 503);
      }
    }
    return _jsonResponse(<String, dynamic>{
      'ok': false,
      'error': 'Метод не поддерживается',
    }, status: 405);
  }

  Future<shelf.Response> _handleRevokeShareLinkApi(String id) async {
    if (id.isEmpty) {
      return _jsonResponse(<String, dynamic>{
        'ok': false,
        'error': 'Не передана ссылка',
      }, status: 400);
    }
    final views = await listShareLinks(includeInactive: true);
    final exists = views.any((view) => view.link.id == id);
    if (!exists) {
      return _jsonResponse(<String, dynamic>{
        'ok': false,
        'error': 'Ссылка не найдена',
      }, status: 404);
    }
    await revokeShareLink(id);
    return _jsonResponse(<String, dynamic>{'ok': true, 'id': id});
  }

  Future<shelf.Response> _handleRevokeAllShareLinksApi() async {
    final before = await listShareLinks();
    await revokeAllShareLinks();
    return _jsonResponse(<String, dynamic>{
      'ok': true,
      'revoked': before.length,
    });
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
    if (request.method == 'GET' && path == '/api/tree') {
      final rows = await _db.getAllIndexEntries();
      return _jsonResponse(<String, dynamic>{
        'ok': true,
        'folders': await _buildFolderTree(rows),
      });
    }
    if (request.method == 'GET' && path == '/api/list') {
      final folderRaw = request.url.queryParameters['folder'];
      String? folderFilter;
      if (folderRaw != null) {
        folderFilter = _normalizeFolderParam(folderRaw);
        if (folderFilter == null) {
          return _jsonResponse(<String, dynamic>{
            'ok': false,
            'error': 'Недопустимый путь папки',
          }, status: 400);
        }
      }
      final rows = await _db.getAllIndexEntries();
      final entries = <Map<String, dynamic>>[];
      for (final row in rows) {
        if (row.syncState == SyncFileState.deleted.name || row.sha256.isEmpty) {
          continue;
        }
        final normalizedPath = row.relativePath.replaceAll('\\', '/');
        if (folderFilter != null && folderFilter.isNotEmpty) {
          if (!normalizedPath.startsWith('$folderFilter/')) {
            continue;
          }
        }
        entries.add(_listEntryMap(row, normalizedPath));
      }
      entries.sort(
        (a, b) => '${b['modifiedAt']}'.compareTo('${a['modifiedAt']}'),
      );
      return _jsonResponse(<String, dynamic>{'ok': true, 'entries': entries});
    }
    if (request.method == 'GET' && path.startsWith('/api/preview/')) {
      final id = int.tryParse(path.substring('/api/preview/'.length));
      if (id == null) {
        return _jsonResponse(<String, dynamic>{
          'ok': false,
          'error': 'Файл не найден',
        }, status: 404);
      }
      return _handlePreview(id);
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
      if (!await _isInsideConfiguredRoot(row.absolutePath)) {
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
          'cache-control': 'no-store',
        },
      );
    }
    if (path == '/api/share-links') {
      return _handleShareLinksApi(request);
    }
    if (request.method == 'POST' && path == '/api/share-links/revoke-all') {
      return _handleRevokeAllShareLinksApi();
    }
    if (request.method == 'DELETE' && path.startsWith('/api/share-links/')) {
      var id = path.substring('/api/share-links/'.length);
      if (id.endsWith('/')) {
        id = id.substring(0, id.length - 1);
      }
      return _handleRevokeShareLinkApi(Uri.decodeComponent(id));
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
      final folderRaw = request.url.queryParameters['folder'];
      String? folderNormalized;
      if (folderRaw != null) {
        folderNormalized = _normalizeFolderParam(folderRaw);
        if (folderNormalized == null) {
          return _jsonResponse(<String, dynamic>{
            'ok': false,
            'error': 'Недопустимый путь папки',
          }, status: 400);
        }
      }
      final categoryRaw = request.url.queryParameters['category'] ?? '';
      final category = _parseUploadCategory(categoryRaw);
      final now = _clock();
      final safeName = PathSanitizer.sanitizeFileName(name);
      String relative;
      String absolute;
      if (folderNormalized != null && folderNormalized.isNotEmpty) {
        final folderSegments = PathSanitizer.splitRelativeSegments(
          folderNormalized,
        ).map(PathSanitizer.sanitizeFileName).toList(growable: false);
        if (folderSegments.isEmpty) {
          return _jsonResponse(<String, dynamic>{
            'ok': false,
            'error': 'Недопустимый путь папки',
          }, status: 400);
        }
        final dirRelative = folderSegments.join('/');
        final dirAbsolute = PathSanitizer.joinAbsolute(root, folderSegments);
        if (p.isAbsolute(dirRelative) || !_isInsideRoot(root, dirAbsolute)) {
          return _jsonResponse(<String, dynamic>{
            'ok': false,
            'error': 'Недопустимый путь папки',
          }, status: 400);
        }
        final dir = Directory(dirAbsolute);
        await dir.create(recursive: true);
        final uniqueName = _uniqueName(dir, safeName);
        relative = '$dirRelative/$uniqueName';
        absolute = PathSanitizer.joinAbsolute(root, <String>[
          ...folderSegments,
          uniqueName,
        ]);
        if (p.isAbsolute(relative) || !_isInsideRoot(root, absolute)) {
          return _jsonResponse(<String, dynamic>{
            'ok': false,
            'error': 'Недопустимый путь папки',
          }, status: 400);
        }
      } else {
        final month = now.month.toString().padLeft(2, '0');
        final relativeRaw = '${category.name}/${now.year}/$month/$safeName';
        final sanitized = PathSanitizer.sanitizeRelativePath(relativeRaw);
        relative = sanitized.sanitizedPath;
        absolute = PathSanitizer.joinAbsolute(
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
        if (p.isAbsolute(relative) || !_isInsideRoot(root, absolute)) {
          return _jsonResponse(<String, dynamic>{
            'ok': false,
            'error': 'Недопустимый путь папки',
          }, status: 400);
        }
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
      return _jsonResponse(<String, dynamic>{
        'ok': true,
        'path': relative,
        'category': category.name,
        'size': written,
      });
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

  Future<void> dispose() async {
    _guestTimer?.cancel();
    _guestTimer = null;
    _qrTokens.clear();
    await _server?.close(force: true);
    _server = null;
    _tlsActive = false;
  }
}

class _FolderNode {
  _FolderNode({required this.name, required this.path});

  final String name;
  final String path;
  int fileCount = 0;
  int totalSize = 0;
  final Map<String, _FolderNode> children = <String, _FolderNode>{};

  Map<String, dynamic> toJson() {
    final sorted = children.values.toList(growable: false)
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return <String, dynamic>{
      'path': path,
      'name': name,
      'fileCount': fileCount,
      'totalSize': totalSize,
      'children': sorted.map((child) => child.toJson()).toList(growable: false),
    };
  }
}
