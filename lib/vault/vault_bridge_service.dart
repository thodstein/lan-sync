/// Локальный HTTP-мост Vault для автозаполнения в браузере (Chrome/Edge/Firefox).
///
/// Слушает только 127.0.0.1:48731 и требует случайный токен из настроек.
/// Расширение `browser_extension/` обращается к мосту для заполнения логинов,
/// TOTP-кодов, карт, адресов и WebAuthn-assertion существующих passkeys.
/// Пароли, TOTP-секреты и приватные ключи passkeys никогда не возвращаются в
/// списках; доступ к секретам привязан к домену страницы (origin binding).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf/shelf_io.dart' as shelf_io;

import '../core/database/app_database.dart';
import 'passwords/password_vault_service.dart';
import 'passwords/totp.dart';

class VaultBridgeService {
  VaultBridgeService({
    required AppDatabase db,
    required PasswordVaultService vault,
    this.bindAddress,
    this.portOverride,
    DateTime Function()? clock,
    this.maxRequestsPerMinute = 240,
    this.maxFailedAuthPerMinute = 10,
    this.maxQueryLength = 2048,
    this.maxBodyBytes = 64 * 1024,
  }) : _db = db,
       _vault = vault,
       _clock = clock ?? DateTime.now;

  static const int defaultPort = 48731;
  static const int apiVersion = 2;

  final AppDatabase _db;
  final PasswordVaultService _vault;
  final InternetAddress? bindAddress;
  final int? portOverride;
  final DateTime Function() _clock;
  final int maxRequestsPerMinute;
  final int maxFailedAuthPerMinute;
  final int maxQueryLength;
  final int maxBodyBytes;
  final Random _random = Random.secure();

  HttpServer? _server;

  final Map<String, _RateWindow> _requestWindows = <String, _RateWindow>{};
  final Map<String, _RateWindow> _failedAuthWindows = <String, _RateWindow>{};

  bool get isRunning => _server != null;
  int get boundPort => _server?.port ?? portOverride ?? defaultPort;

  String _randomHex(int bytes) {
    final buffer = StringBuffer();
    for (var i = 0; i < bytes; i++) {
      buffer.write(_random.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }

  Future<String> token({bool regenerate = false}) async {
    var value = await _db.getKv(KvKeys.vaultBridgeToken);
    if (regenerate || value == null || value.trim().length < 16) {
      value = _randomHex(16);
      await _db.setKv(KvKeys.vaultBridgeToken, value);
    }
    return value;
  }

  Future<bool> isEnabled() async =>
      (await _db.getKv(KvKeys.vaultBridgeEnabled, defaultValue: 'false')) ==
      'true';

  Future<void> initialize() async {
    if (await isEnabled()) {
      try {
        await _ensureServer();
      } catch (_) {
        // Порт занят — пользователь увидит статус в настройках Vault.
      }
    }
  }

  Future<void> _ensureServer() async {
    if (_server != null) {
      return;
    }
    final address = bindAddress ?? InternetAddress.loopbackIPv4;
    final port = portOverride ?? defaultPort;
    _server = await shelf_io.serve(_handleRequest, address, port);
  }

  Future<String> setEnabled(bool enabled) async {
    await _db.setKv(KvKeys.vaultBridgeEnabled, enabled ? 'true' : 'false');
    final tokenValue = await token();
    if (enabled) {
      await _ensureServer();
    } else {
      await _server?.close(force: true);
      _server = null;
    }
    return tokenValue;
  }

  Future<String> regenerateToken() async {
    final value = await token(regenerate: true);
    if (await isEnabled()) {
      await _ensureServer();
    }
    return value;
  }

  String get bridgeUrl => 'http://127.0.0.1:$boundPort';

  Future<void> dispose() async {
    await _server?.close(force: true);
    _server = null;
  }

  static const List<String> _allowedOriginSchemes = <String>[
    'chrome-extension',
    'moz-extension',
    'safari-web-extension',
  ];

  bool _isAllowedExtensionOrigin(String origin) {
    final trimmed = origin.trim();
    if (trimmed.isEmpty) {
      return false;
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.host.isEmpty) {
      return false;
    }
    if (!_allowedOriginSchemes.contains(uri.scheme)) {
      return false;
    }
    if (uri.path.isNotEmpty && uri.path != '/') {
      return false;
    }
    if (uri.hasQuery ||
        uri.hasFragment ||
        uri.userInfo.isNotEmpty ||
        uri.hasPort) {
      return false;
    }
    return true;
  }

  Map<String, String> _corsHeadersFor(shelf.Request request) {
    final origin = (request.headers['origin'] ?? '').trim();
    if (origin.isEmpty) {
      return const <String, String>{};
    }
    if (!_isAllowedExtensionOrigin(origin)) {
      return const <String, String>{};
    }
    return <String, String>{
      'access-control-allow-origin': origin,
      'access-control-allow-methods': 'GET, POST, OPTIONS',
      'access-control-allow-headers': 'content-type, x-vault-token',
      'vary': 'Origin',
    };
  }

  bool _isForbiddenOrigin(shelf.Request request) {
    final origin = (request.headers['origin'] ?? '').trim();
    if (origin.isEmpty) {
      return false;
    }
    return !_isAllowedExtensionOrigin(origin);
  }

  Map<String, String> _securityHeaders() {
    return const <String, String>{
      'cache-control': 'no-store',
      'pragma': 'no-cache',
      'x-content-type-options': 'nosniff',
      'referrer-policy': 'no-referrer',
      'x-frame-options': 'DENY',
      'content-security-policy': "default-src 'none'; frame-ancestors 'none'",
    };
  }

  shelf.Response _json(
    Map<String, dynamic> body, {
    int status = 200,
    Map<String, String> cors = const <String, String>{},
  }) {
    return shelf.Response(
      status,
      body: jsonEncode(body),
      headers: <String, String>{
        'content-type': 'application/json; charset=utf-8',
        ..._securityHeaders(),
        ...cors,
      },
    );
  }

  /// Сравнение токена за постоянное время (без раннего выхода по длине).
  bool _constantTimeEquals(String a, String b) {
    final left = utf8.encode(a);
    final right = utf8.encode(b);
    var diff = left.length ^ right.length;
    final length = left.length > right.length ? left.length : right.length;
    for (var i = 0; i < length; i++) {
      final x = i < left.length ? left[i] : 0;
      final y = i < right.length ? right[i] : 0;
      diff |= x ^ y;
    }
    return diff == 0;
  }

  String _clientKey(shelf.Request request) {
    try {
      final info =
          request.context['shelf.io.connection_info'] as HttpConnectionInfo?;
      final address = info?.remoteAddress.address;
      if (address != null && address.isNotEmpty) {
        return address;
      }
    } catch (_) {
      // Контекст соединения недоступен в тестовом транспорте.
    }
    return 'local';
  }

  bool _consumeWindow(Map<String, _RateWindow> map, String key, int limit) {
    final nowMs = _clock().millisecondsSinceEpoch;
    final existing = map[key];
    if (existing == null || nowMs - existing.windowStartMs >= 60000) {
      map[key] = _RateWindow(count: 1, windowStartMs: nowMs);
      return limit >= 1;
    }
    if (existing.count >= limit) {
      return false;
    }
    existing.count++;
    return true;
  }

  bool _isAuthBlocked(String key) {
    final existing = _failedAuthWindows[key];
    if (existing == null) {
      return false;
    }
    final nowMs = _clock().millisecondsSinceEpoch;
    if (nowMs - existing.windowStartMs >= 60000) {
      _failedAuthWindows.remove(key);
      return false;
    }
    return existing.count >= maxFailedAuthPerMinute;
  }

  void _recordAuthFailure(String key) {
    _consumeWindow(_failedAuthWindows, key, maxFailedAuthPerMinute);
  }

  static String? _normalizeDomain(String raw) {
    var value = raw.trim().toLowerCase();
    if (value.isEmpty || value.length > 253) {
      return null;
    }
    if (value.endsWith('.')) {
      value = value.substring(0, value.length - 1);
    }
    if (value.isEmpty || value.length > 253) {
      return null;
    }
    if (value.contains('://') ||
        value.contains('/') ||
        value.contains('\\') ||
        value.contains('@') ||
        value.contains(':') ||
        value.contains('?') ||
        value.contains('#') ||
        value.contains('%') ||
        value.contains(' ')) {
      return null;
    }
    if (!RegExp(r'^[a-z0-9.-]+$').hasMatch(value)) {
      return null;
    }
    if (value.contains('..') ||
        value.startsWith('.') ||
        value.startsWith('-')) {
      return null;
    }
    final labels = value.split('.');
    if (labels.length > 127) {
      return null;
    }
    for (final label in labels) {
      if (label.isEmpty || label.length > 63) {
        return null;
      }
      if (label.startsWith('-') || label.endsWith('-')) {
        return null;
      }
    }
    return value;
  }

  static bool _isValidRpId(String rpId) {
    final normalized = _normalizeDomain(rpId);
    if (normalized == null) {
      return false;
    }
    return normalized == 'localhost' || normalized.contains('.');
  }

  static bool _hostMatchesDomain(String host, String domain) {
    if (host.isEmpty || domain.isEmpty) {
      return false;
    }
    if (host == domain) {
      return true;
    }
    return host.endsWith('.$domain') || domain.endsWith('.$host');
  }

  static bool _rpIdMatchesDomain(String rpId, String domain) {
    if (rpId.isEmpty || domain.isEmpty) {
      return false;
    }
    return rpId == domain || domain.endsWith('.$rpId');
  }

  static String _hostOf(String url) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) {
      return '';
    }
    final candidate = trimmed.contains('://') ? trimmed : 'https://$trimmed';
    Uri uri;
    try {
      uri = Uri.parse(candidate);
    } catch (_) {
      return '';
    }
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') {
      return '';
    }
    if (uri.userInfo.isNotEmpty) {
      return '';
    }
    return _normalizeDomain(uri.host) ?? '';
  }

  Future<shelf.Response> _handleRequest(shelf.Request request) async {
    final cors = _corsHeadersFor(request);
    final clientKey = _clientKey(request);
    try {
      if (_isForbiddenOrigin(request)) {
        // Запросы со сторонних сайтов к локальному мосту отклоняем: читать
        // ответ может только расширение браузера (chrome-extension:// и т.п.).
        return _json(
          <String, dynamic>{'ok': false, 'error': 'Origin не разрешён'},
          status: 403,
          cors: cors,
        );
      }
      if (request.method == 'OPTIONS') {
        return shelf.Response.ok(
          '',
          headers: <String, String>{..._securityHeaders(), ...cors},
        );
      }
      if (!_consumeWindow(_requestWindows, clientKey, maxRequestsPerMinute)) {
        return _json(
          <String, dynamic>{'ok': false, 'error': 'Слишком много запросов'},
          status: 429,
          cors: cors,
        );
      }
      if (request.requestedUri.toString().length > maxQueryLength) {
        return _json(
          <String, dynamic>{'ok': false, 'error': 'Слишком длинный запрос'},
          status: 414,
          cors: cors,
        );
      }
      if (_isAuthBlocked(clientKey)) {
        return _json(
          <String, dynamic>{
            'ok': false,
            'error': 'Слишком много неверных попыток токена',
          },
          status: 429,
          cors: cors,
        );
      }
      final tokenParam =
          (request.headers['x-vault-token'] ??
                  request.url.queryParameters['token'] ??
                  '')
              .trim();
      final expected = await token();
      if (!_constantTimeEquals(tokenParam, expected)) {
        _recordAuthFailure(clientKey);
        return _json(
          <String, dynamic>{'ok': false, 'error': 'Неверный токен моста Vault'},
          status: 403,
          cors: cors,
        );
      }
      final path = '/${request.url.path}';
      if (request.method == 'GET' && path == '/api/ping') {
        return _json(<String, dynamic>{
          'ok': true,
          'initialized': await _vault.isInitialized(),
          'service': 'lan-sync-vault-bridge',
          'version': apiVersion,
          'apiVersion': apiVersion,
          'capabilities': const <String, bool>{
            'login': true,
            'totp': true,
            'card': true,
            'address': true,
            'passkey': true,
            'notes': true,
          },
        }, cors: cors);
      }
      if (!await _vault.isInitialized()) {
        return _json(
          <String, dynamic>{'ok': false, 'error': 'Хранилище Vault не создано'},
          status: 409,
          cors: cors,
        );
      }
      if (request.method == 'GET' && path == '/api/entries') {
        return await _handleEntries(request, cors);
      }
      if (request.method == 'GET' && path == '/api/password') {
        return await _handlePassword(request, cors);
      }
      if (request.method == 'GET' && path == '/api/totp') {
        return await _handleTotp(request, cors);
      }
      if (request.method == 'GET' && path == '/api/card') {
        return await _handleCard(request, cors);
      }
      if (request.method == 'GET' && path == '/api/address') {
        return await _handleAddress(request, cors);
      }
      if (request.method == 'GET' && path == '/api/passkeys') {
        return await _handlePasskeys(request, cors);
      }
      if (request.method == 'POST' && path == '/api/passkey/assertion') {
        return await _handlePasskeyAssertion(request, cors);
      }
      return _json(
        <String, dynamic>{'ok': false, 'error': 'Не найдено'},
        status: 404,
        cors: cors,
      );
    } on _BridgeHttpException catch (error) {
      return _json(
        <String, dynamic>{'ok': false, 'error': error.message},
        status: error.status,
        cors: cors,
      );
    } on VaultException {
      return _json(
        <String, dynamic>{'ok': false, 'error': 'Ошибка хранилища Vault'},
        status: 500,
        cors: cors,
      );
    } catch (_) {
      return _json(
        <String, dynamic>{
          'ok': false,
          'error': 'Внутренняя ошибка моста Vault',
        },
        status: 500,
        cors: cors,
      );
    }
  }

  // ---------------------------------------------------------------------------
  // Обработчики API v2
  // ---------------------------------------------------------------------------

  Future<shelf.Response> _handleEntries(
    shelf.Request request,
    Map<String, String> cors,
  ) async {
    final rawDomain = (request.url.queryParameters['domain'] ?? '').trim();
    String? domain;
    if (rawDomain.isNotEmpty) {
      domain = _normalizeDomain(rawDomain);
      if (domain == null) {
        throw const _BridgeHttpException(400, 'Недопустимый домен');
      }
    }
    final query = (request.url.queryParameters['q'] ?? '').trim();
    if (query.length > 200) {
      throw const _BridgeHttpException(400, 'Слишком длинный поисковый запрос');
    }
    final lowerQuery = query.toLowerCase();
    final records = await _collectRecords();
    final matched = <Map<String, dynamic>>[];
    for (final record in records) {
      if (record.kind == _VaultKind.login) {
        // Список логинов без домена не раскрываем.
        if (domain == null) {
          continue;
        }
        if (record.host.isEmpty || !_hostMatchesDomain(record.host, domain)) {
          continue;
        }
      } else if (record.kind == _VaultKind.passkey) {
        if (domain == null) {
          continue;
        }
        if (!_isValidRpId(record.host) ||
            !_rpIdMatchesDomain(record.host, domain)) {
          continue;
        }
      }
      if (lowerQuery.isNotEmpty &&
          !record.searchText.toLowerCase().contains(lowerQuery)) {
        continue;
      }
      matched.add(record.toSafeJson());
      if (matched.length >= 50) {
        break;
      }
    }
    return _json(<String, dynamic>{'ok': true, 'entries': matched}, cors: cors);
  }

  Future<shelf.Response> _handlePassword(
    shelf.Request request,
    Map<String, String> cors,
  ) async {
    final id = (request.url.queryParameters['id'] ?? '').trim();
    final rawDomain = (request.url.queryParameters['domain'] ?? '').trim();
    if (id.isEmpty || id.length > 200) {
      throw const _BridgeHttpException(400, 'Не указан id записи');
    }
    if (rawDomain.isEmpty) {
      throw const _BridgeHttpException(400, 'Не указан домен страницы');
    }
    final domain = _normalizeDomain(rawDomain);
    if (domain == null) {
      throw const _BridgeHttpException(400, 'Недопустимый домен страницы');
    }
    final records = await _collectRecords();
    _VaultRecord? record;
    for (final candidate in records) {
      if (candidate.id == id) {
        record = candidate;
        break;
      }
    }
    if (record == null) {
      throw const _BridgeHttpException(404, 'Запись не найдена');
    }
    if (record.kind != _VaultKind.login) {
      throw const _BridgeHttpException(
        403,
        'Пароль доступен только для записей входа',
      );
    }
    final host = record.host;
    if (host.isEmpty || !_hostMatchesDomain(host, domain)) {
      throw const _BridgeHttpException(
        403,
        'Запись не относится к домену страницы',
      );
    }
    final entry = record.passwordEntry;
    if (entry == null) {
      throw const _BridgeHttpException(404, 'Запись не найдена');
    }
    final password = await _vault.revealPassword(entry.id);
    return _json(<String, dynamic>{
      'ok': true,
      'id': entry.id,
      'title': entry.title,
      'username': entry.username,
      'password': password,
    }, cors: cors);
  }

  Future<shelf.Response> _handleTotp(
    shelf.Request request,
    Map<String, String> cors,
  ) async {
    final id = (request.url.queryParameters['id'] ?? '').trim();
    final rawDomain = (request.url.queryParameters['domain'] ?? '').trim();
    if (id.isEmpty || id.length > 200) {
      throw const _BridgeHttpException(400, 'Не указан id записи');
    }
    if (rawDomain.isEmpty) {
      throw const _BridgeHttpException(400, 'Не указан домен страницы');
    }
    final domain = _normalizeDomain(rawDomain);
    if (domain == null) {
      throw const _BridgeHttpException(400, 'Недопустимый домен страницы');
    }
    final records = await _collectRecords();
    _VaultRecord? record;
    for (final candidate in records) {
      if (candidate.id == id) {
        record = candidate;
        break;
      }
    }
    TotpItem? totp;
    String? responseId = id;
    if (record != null) {
      if (record.kind != _VaultKind.login) {
        throw const _BridgeHttpException(
          403,
          'TOTP доступен только для записей входа',
        );
      }
      if (record.host.isEmpty || !_hostMatchesDomain(record.host, domain)) {
        throw const _BridgeHttpException(
          403,
          'Запись не относится к домену страницы',
        );
      }
      totp = record.totp;
      if (totp == null) {
        throw const _BridgeHttpException(404, 'TOTP для записи не найден');
      }
    } else {
      // Поддержка прямого id TOTP-записи с привязкой к домену по issuer.
      final totpItems = await _listTotpItemsSafe();
      for (final item in totpItems) {
        if (item.id == id) {
          totp = item;
          break;
        }
      }
      if (totp == null) {
        throw const _BridgeHttpException(404, 'Запись не найдена');
      }
      final issuer = _normalizeAutofillToken(totp.issuer);
      final title = _normalizeAutofillToken(totp.title);
      final matches =
          (issuer.isNotEmpty && _autofillLabelMatchesHost(issuer, domain)) ||
          (title.isNotEmpty && _autofillLabelMatchesHost(title, domain));
      if (!matches) {
        throw const _BridgeHttpException(
          403,
          'TOTP-запись не относится к домену страницы',
        );
      }
      responseId = totp.id;
    }
    final TotpCode current;
    try {
      current = TotpGenerator.current(
        totp.secret,
        now: _clock(),
        algorithm: totp.algorithm,
        digits: totp.digits,
        period: totp.period,
      );
    } on TotpException {
      throw const _BridgeHttpException(500, 'Не удалось сформировать TOTP-код');
    }
    return _json(<String, dynamic>{
      'ok': true,
      'id': responseId,
      'code': current.code,
      'remainingSeconds': current.remainingSeconds,
      'period': current.period,
    }, cors: cors);
  }

  Future<shelf.Response> _handleCard(
    shelf.Request request,
    Map<String, String> cors,
  ) async {
    final id = (request.url.queryParameters['id'] ?? '').trim();
    final rawDomain = (request.url.queryParameters['domain'] ?? '').trim();
    if (id.isEmpty || id.length > 200) {
      throw const _BridgeHttpException(400, 'Не указан id записи');
    }
    if (rawDomain.isEmpty) {
      throw const _BridgeHttpException(400, 'Не указан домен страницы');
    }
    final domain = _normalizeDomain(rawDomain);
    if (domain == null) {
      throw const _BridgeHttpException(400, 'Недопустимый домен страницы');
    }
    final revealCvvRaw = (request.url.queryParameters['revealCvv'] ?? '')
        .trim()
        .toLowerCase();
    final revealCvv = revealCvvRaw == '1' || revealCvvRaw == 'true';
    final records = await _collectRecords();
    _VaultRecord? record;
    for (final candidate in records) {
      if (candidate.id == id) {
        record = candidate;
        break;
      }
    }
    if (record == null) {
      throw const _BridgeHttpException(404, 'Запись не найдена');
    }
    if (record.kind != _VaultKind.card) {
      throw const _BridgeHttpException(403, 'Запись не является картой');
    }
    if (record.host.isNotEmpty && !_hostMatchesDomain(record.host, domain)) {
      throw const _BridgeHttpException(
        403,
        'Запись не относится к домену страницы',
      );
    }
    final card = record.cardFields;
    final number = card['number'] ?? '';
    if (number.isEmpty) {
      throw const _BridgeHttpException(404, 'Данные карты не заполнены');
    }
    final response = <String, dynamic>{
      'ok': true,
      'id': record.id,
      'title': record.title,
      'number': number,
      'expiry': card['expiry'] ?? '',
      'holder': card['holder'] ?? '',
      'bank': card['bank'] ?? '',
      'phone': card['phone'] ?? '',
      'hasCvv': (card['cvv'] ?? '').isNotEmpty,
    };
    if (revealCvv && (card['cvv'] ?? '').isNotEmpty) {
      // CVV отдаётся только по явному запросу revealCvv=1 и не автозаполняется
      // расширением по умолчанию.
      response['cvv'] = card['cvv'];
    }
    return _json(response, cors: cors);
  }

  Future<shelf.Response> _handleAddress(
    shelf.Request request,
    Map<String, String> cors,
  ) async {
    final id = (request.url.queryParameters['id'] ?? '').trim();
    final rawDomain = (request.url.queryParameters['domain'] ?? '').trim();
    if (id.isEmpty || id.length > 200) {
      throw const _BridgeHttpException(400, 'Не указан id записи');
    }
    if (rawDomain.isEmpty) {
      throw const _BridgeHttpException(400, 'Не указан домен страницы');
    }
    final domain = _normalizeDomain(rawDomain);
    if (domain == null) {
      throw const _BridgeHttpException(400, 'Недопустимый домен страницы');
    }
    final records = await _collectRecords();
    _VaultRecord? record;
    for (final candidate in records) {
      if (candidate.id == id) {
        record = candidate;
        break;
      }
    }
    if (record == null) {
      throw const _BridgeHttpException(404, 'Запись не найдена');
    }
    if (record.kind != _VaultKind.address) {
      throw const _BridgeHttpException(403, 'Запись не является адресом');
    }
    if (record.host.isNotEmpty && !_hostMatchesDomain(record.host, domain)) {
      throw const _BridgeHttpException(
        403,
        'Запись не относится к домену страницы',
      );
    }
    final address = record.addressFields;
    return _json(<String, dynamic>{
      'ok': true,
      'id': record.id,
      'title': record.title,
      'fullName': address['fullName'] ?? '',
      'address': address['address'] ?? '',
      'city': address['city'] ?? '',
      'region': address['region'] ?? '',
      'postalCode': address['postalCode'] ?? '',
      'country': address['country'] ?? '',
      'phone': address['phone'] ?? '',
      'email': address['email'] ?? '',
      'company': address['company'] ?? '',
    }, cors: cors);
  }

  Future<shelf.Response> _handlePasskeys(
    shelf.Request request,
    Map<String, String> cors,
  ) async {
    final rawRpId = (request.url.queryParameters['rpId'] ?? '').trim();
    final rawDomain = (request.url.queryParameters['domain'] ?? '').trim();
    if (rawRpId.isEmpty || rawDomain.isEmpty) {
      throw const _BridgeHttpException(400, 'Не указаны rpId и домен');
    }
    if (!_isValidRpId(rawRpId)) {
      throw const _BridgeHttpException(400, 'Недопустимый rpId');
    }
    final rpId = _normalizeDomain(rawRpId)!;
    final domain = _normalizeDomain(rawDomain);
    if (domain == null) {
      throw const _BridgeHttpException(400, 'Недопустимый домен страницы');
    }
    if (!_rpIdMatchesDomain(rpId, domain)) {
      throw const _BridgeHttpException(
        403,
        'rpId не соответствует домену страницы',
      );
    }
    final passkeys = await _vault.listPasskeys();
    final matched = <Map<String, dynamic>>[];
    for (final entry in passkeys) {
      if (entry.isDeleted) {
        continue;
      }
      final normalizedRp = _normalizeDomain(entry.rpId) ?? '';
      if (normalizedRp != rpId) {
        continue;
      }
      matched.add(<String, dynamic>{
        'id': entry.id,
        'credentialId': entry.credentialId,
        'rpId': normalizedRp,
        'rpName': entry.rpName,
        'username': entry.username,
        'userId': entry.userId,
        'publicKey': entry.publicKey,
        'algorithm': entry.algorithm,
        'signCount': entry.signCount,
        'createdAt': entry.createdAt.toUtc().toIso8601String(),
        'updatedAt': entry.updatedAt.toUtc().toIso8601String(),
      });
    }
    return _json(<String, dynamic>{
      'ok': true,
      'rpId': rpId,
      'passkeys': matched,
    }, cors: cors);
  }

  Future<shelf.Response> _handlePasskeyAssertion(
    shelf.Request request,
    Map<String, String> cors,
  ) async {
    final bodyText = await _readBodyLimited(request);
    Map<String, dynamic> body;
    try {
      final decoded = jsonDecode(bodyText);
      if (decoded is! Map) {
        throw const FormatException('not a map');
      }
      body = Map<String, dynamic>.from(decoded);
    } catch (_) {
      throw const _BridgeHttpException(400, 'Некорректный JSON-запрос');
    }
    String readString(String key, {int maxLength = 1024}) {
      final raw = body[key];
      if (raw is! String) {
        return '';
      }
      final trimmed = raw.trim();
      return trimmed.length > maxLength ? '' : trimmed;
    }

    final id = readString('id', maxLength: 200);
    final credentialId = readString('credentialId', maxLength: 512);
    final rawRpId = readString('rpId', maxLength: 255);
    final rawDomain = readString('domain', maxLength: 255);
    final challengeRaw = readString('challenge', maxLength: 512);
    final originRaw = readString('origin', maxLength: 512);
    final clientDataRaw = readString('clientDataJSON', maxLength: 16384);
    if (id.isEmpty && credentialId.isEmpty) {
      throw const _BridgeHttpException(400, 'Не указан passkey');
    }
    if (rawRpId.isEmpty || rawDomain.isEmpty) {
      throw const _BridgeHttpException(400, 'Не указаны rpId и домен');
    }
    if (!_isValidRpId(rawRpId)) {
      throw const _BridgeHttpException(400, 'Недопустимый rpId');
    }
    final rpId = _normalizeDomain(rawRpId)!;
    final domain = _normalizeDomain(rawDomain);
    if (domain == null) {
      throw const _BridgeHttpException(400, 'Недопустимый домен страницы');
    }
    if (!_rpIdMatchesDomain(rpId, domain)) {
      throw const _BridgeHttpException(
        403,
        'rpId не соответствует домену страницы',
      );
    }
    if (challengeRaw.isEmpty) {
      throw const _BridgeHttpException(400, 'Не указан challenge');
    }
    final challengeBytes = _decodeBase64Url(challengeRaw);
    if (challengeBytes.length < 16 || challengeBytes.length > 1024) {
      throw const _BridgeHttpException(
        400,
        'Challenge должен быть не короче 16 байт',
      );
    }
    String origin;
    if (originRaw.isEmpty) {
      origin = 'https://$domain';
    } else {
      final originUri = Uri.tryParse(originRaw);
      if (originUri == null ||
          !(originUri.scheme == 'https' || originUri.scheme == 'http') ||
          originUri.userInfo.isNotEmpty ||
          originUri.host.isEmpty ||
          originUri.hasQuery ||
          originUri.hasFragment ||
          (originUri.path.isNotEmpty && originUri.path != '/')) {
        throw const _BridgeHttpException(400, 'Недопустимый origin');
      }
      final originHost = _normalizeDomain(originUri.host);
      if (originHost == null || originHost != domain) {
        throw const _BridgeHttpException(
          403,
          'Origin не соответствует домену страницы',
        );
      }
      origin = originRaw;
    }
    final passkeys = await _vault.listPasskeys();
    PasskeyEntry? passkey;
    for (final candidate in passkeys) {
      if (candidate.isDeleted) {
        continue;
      }
      if (id.isNotEmpty && candidate.id == id) {
        if (credentialId.isNotEmpty && candidate.credentialId != credentialId) {
          continue;
        }
        passkey = candidate;
        break;
      }
      if (id.isEmpty && candidate.credentialId == credentialId) {
        passkey = candidate;
        break;
      }
    }
    if (passkey == null) {
      throw const _BridgeHttpException(404, 'Passkey не найден');
    }
    final passkeyRpId = _normalizeDomain(passkey.rpId) ?? '';
    if (passkeyRpId != rpId) {
      throw const _BridgeHttpException(
        403,
        'Passkey не относится к указанному rpId',
      );
    }

    Uint8List clientDataBytes;
    if (clientDataRaw.isNotEmpty) {
      final decoded = _decodeClientDataJson(clientDataRaw);
      final parsed = _validateClientData(
        decoded,
        challengeBytes: challengeBytes,
        origin: origin,
      );
      if (!parsed) {
        throw const _BridgeHttpException(
          400,
          'clientDataJSON не соответствует запросу',
        );
      }
      clientDataBytes = decoded;
    } else {
      final map = <String, dynamic>{
        'type': 'webauthn.get',
        'challenge': _b64UrlNoPad(challengeBytes),
        'origin': origin,
        'crossOrigin': false,
      };
      clientDataBytes = Uint8List.fromList(utf8.encode(jsonEncode(map)));
    }

    final rpIdHash = Uint8List.fromList(
      crypto.sha256.convert(utf8.encode(rpId)).bytes,
    );
    final newSignCount = (passkey.signCount + 1) & 0xFFFFFFFF;
    final authenticatorData = Uint8List(37);
    authenticatorData.setRange(0, 32, rpIdHash);
    // Флаги: UP (0x01) | UV (0x04).
    authenticatorData[32] = 0x05;
    authenticatorData[33] = (newSignCount >> 24) & 0xFF;
    authenticatorData[34] = (newSignCount >> 16) & 0xFF;
    authenticatorData[35] = (newSignCount >> 8) & 0xFF;
    authenticatorData[36] = newSignCount & 0xFF;
    final clientDataHash = Uint8List.fromList(
      crypto.sha256.convert(clientDataBytes).bytes,
    );
    final signInput = Uint8List.fromList(<int>[
      ...authenticatorData,
      ...clientDataHash,
    ]);
    final rawSignatureB64 = await _vault.signPasskeyChallenge(
      passkey.id,
      signInput,
    );
    final rawSignature = _decodeBase64Url(rawSignatureB64);
    if (rawSignature.length != 64) {
      throw const _BridgeHttpException(500, 'Некорректная подпись passkey');
    }
    final derSignature = _derEncodeEcdsa(rawSignature);
    final updated = await _db.getPasskeyEntry(passkey.id);
    return _json(<String, dynamic>{
      'ok': true,
      'id': passkey.id,
      'credentialId': passkey.credentialId,
      'rpId': rpId,
      'authenticatorData': _b64UrlNoPad(authenticatorData),
      'clientDataJSON': _b64UrlNoPad(clientDataBytes),
      'signature': _b64UrlNoPad(derSignature),
      'signCount': updated?.signCount ?? passkey.signCount + 1,
      'algorithm': 'ES256',
    }, cors: cors);
  }

  Future<String> _readBodyLimited(shelf.Request request) async {
    // Заведомо гигантские тела отклоняем сразу, остальные дочитываем с
    // ограничением буфера, чтобы корректно вернуть 413 без обрыва соединения.
    final declared = int.tryParse(request.headers['content-length'] ?? '');
    if (declared != null && declared > maxBodyBytes + 1024 * 1024) {
      throw const _BridgeHttpException(413, 'Слишком большой запрос');
    }
    final builder = BytesBuilder(copy: false);
    var total = 0;
    var tooBig = false;
    await for (final chunk in request.read()) {
      total += chunk.length;
      if (total > maxBodyBytes) {
        tooBig = true;
        continue;
      }
      builder.add(chunk);
    }
    if (tooBig) {
      throw const _BridgeHttpException(413, 'Слишком большой запрос');
    }
    try {
      return utf8.decode(builder.takeBytes());
    } catch (_) {
      throw const _BridgeHttpException(400, 'Некорректная кодировка запроса');
    }
  }

  // ---------------------------------------------------------------------------
  // Сбор и разбор записей Vault
  // ---------------------------------------------------------------------------

  Future<List<_VaultRecord>> _collectRecords() async {
    final entries = await _vault.searchEntries();
    final totpItems = await _listTotpItemsSafe();
    final passkeys = await _listPasskeysSafe();
    final notes = await _listNotesSafe();
    final records = <_VaultRecord>[];
    for (final entry in entries) {
      final rawFields = _parseStructuredFields(entry.notes);
      final card = _canonicalCard(rawFields);
      final address = _canonicalAddress(rawFields);
      final kind = _classifyEntry(entry, card, address);
      final host = _hostOf(entry.url);
      final totp = kind == _VaultKind.login
          ? _matchTotpForLogin(entry, totpItems)
          : null;
      final hasPasskey =
          kind == _VaultKind.login &&
          host.isNotEmpty &&
          passkeys.any(
            (passkey) =>
                !passkey.isDeleted && _passkeyMatchesHost(passkey.rpId, host),
          );
      records.add(
        _VaultRecord(
          id: entry.id,
          kind: kind,
          title: entry.title,
          username: entry.username,
          url: entry.url,
          host: host,
          category: entry.category,
          searchText: <String>[
            entry.title,
            entry.username,
            entry.url,
            entry.category,
            entry.tags,
            entry.notes,
          ].where((value) => value.trim().isNotEmpty).join('\n'),
          passwordEntry: entry,
          totp: totp,
          hasPasskey: hasPasskey,
          cardFields: card,
          addressFields: address,
        ),
      );
    }
    for (final note in notes) {
      String content;
      try {
        content = await _vault.revealNoteContent(note.id);
      } catch (_) {
        continue;
      }
      final rawFields = _parseStructuredFields(content);
      final card = _canonicalCard(rawFields);
      final address = _canonicalAddress(rawFields);
      final kind = _classifyNote(note.title, card, address);
      records.add(
        _VaultRecord(
          id: note.id,
          kind: kind,
          title: note.title,
          username: '',
          url: '',
          host: '',
          category: 'notes',
          searchText: <String>[
            note.title,
            content,
          ].where((value) => value.trim().isNotEmpty).join('\n'),
          cardFields: card,
          addressFields: address,
        ),
      );
    }
    for (final passkey in passkeys) {
      if (passkey.isDeleted) {
        continue;
      }
      final rpId = _normalizeDomain(passkey.rpId) ?? '';
      if (rpId.isEmpty) {
        continue;
      }
      records.add(
        _VaultRecord(
          id: passkey.id,
          kind: _VaultKind.passkey,
          title: passkey.rpName.trim().isEmpty ? rpId : passkey.rpName.trim(),
          username: passkey.username,
          url: 'https://$rpId',
          host: rpId,
          category: 'passkeys',
          searchText: <String>[
            passkey.rpName,
            rpId,
            passkey.username,
            passkey.userId,
          ].where((value) => value.trim().isNotEmpty).join('\n'),
          passkey: passkey,
          hasPasskey: true,
        ),
      );
    }
    return records;
  }

  Future<List<TotpItem>> _listTotpItemsSafe() async {
    try {
      return await _vault.listTotpItems();
    } catch (_) {
      return const <TotpItem>[];
    }
  }

  Future<List<PasskeyEntry>> _listPasskeysSafe() async {
    try {
      return await _vault.listPasskeys();
    } catch (_) {
      return const <PasskeyEntry>[];
    }
  }

  Future<List<VaultNote>> _listNotesSafe() async {
    try {
      return await _vault.listNotes();
    } catch (_) {
      return const <VaultNote>[];
    }
  }

  static bool _passkeyMatchesHost(String rpId, String host) {
    final normalizedRp = _normalizeDomain(rpId) ?? '';
    if (normalizedRp.isEmpty || host.isEmpty) {
      return false;
    }
    return _hostMatchesDomain(host, normalizedRp);
  }

  static _VaultKind _classifyEntry(
    PasswordEntry entry,
    Map<String, String> card,
    Map<String, String> address,
  ) {
    final meta = '${entry.category} ${entry.tags} ${entry.title}'.toLowerCase();
    if ((card['number'] ?? '').isNotEmpty &&
        ((card['expiry'] ?? '').isNotEmpty ||
            (card['holder'] ?? '').isNotEmpty ||
            (card['cvv'] ?? '').isNotEmpty ||
            (card['bank'] ?? '').isNotEmpty ||
            meta.contains('карт') ||
            meta.contains('card'))) {
      return _VaultKind.card;
    }
    if (meta.contains('bank') &&
        (card['number'] ?? '').isNotEmpty &&
        (card['expiry'] ?? '').isNotEmpty) {
      return _VaultKind.card;
    }
    if ((card['number'] ?? '').isNotEmpty &&
        ((card['expiry'] ?? '').isNotEmpty || card.containsKey('cvv'))) {
      return _VaultKind.card;
    }
    if (meta.contains('карт') ||
        meta.contains('card') ||
        entry.category.toLowerCase() == 'card') {
      return _VaultKind.card;
    }
    if (((address['address'] ?? '').isNotEmpty ||
            (address['fullName'] ?? '').isNotEmpty ||
            (address['postalCode'] ?? '').isNotEmpty) &&
        !meta.contains('login') &&
        !meta.contains('url') &&
        !meta.contains('сайт')) {
      return _VaultKind.address;
    }
    if (meta.contains('адрес') || meta.contains('address')) {
      return _VaultKind.address;
    }
    if (entry.category.toLowerCase() == 'note' ||
        entry.category.toLowerCase() == 'заметка') {
      return _VaultKind.note;
    }
    return _VaultKind.login;
  }

  static _VaultKind _classifyNote(
    String title,
    Map<String, String> card,
    Map<String, String> address,
  ) {
    final meta = title.toLowerCase();
    if ((card['number'] ?? '').isNotEmpty ||
        meta.contains('банковская карта') ||
        meta.contains('карта') ||
        meta.contains('card')) {
      return _VaultKind.card;
    }
    if ((address['address'] ?? '').isNotEmpty ||
        (address['fullName'] ?? '').isNotEmpty ||
        (address['postalCode'] ?? '').isNotEmpty ||
        meta.contains('адрес') ||
        meta.contains('address')) {
      return _VaultKind.address;
    }
    return _VaultKind.note;
  }

  static String _normalizeFieldKey(String key) {
    return key
        .trim()
        .toLowerCase()
        .replaceAll('ё', 'е')
        .replaceAll(RegExp(r'[\s_\-]+'), ' ');
  }

  static Map<String, String> _parseStructuredFields(String text) {
    final result = <String, String>{};
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      return result;
    }
    if (trimmed.startsWith('{')) {
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is Map) {
          void addMap(Map<dynamic, dynamic> map) {
            for (final item in map.entries) {
              final key = _normalizeFieldKey('${item.key}');
              if (key.isEmpty) {
                continue;
              }
              final value = item.value;
              if (value is Map) {
                addMap(value);
              } else if (value is List) {
                final joined = value
                    .where((element) => element != null)
                    .map((element) => '$element'.trim())
                    .where((element) => element.isNotEmpty)
                    .join(', ');
                if (joined.isNotEmpty && !result.containsKey(key)) {
                  result[key] = joined;
                }
              } else if (value != null) {
                final textValue = '$value'.trim();
                if (textValue.isNotEmpty && !result.containsKey(key)) {
                  result[key] = textValue;
                }
              }
            }
          }

          addMap(decoded);
          if (result.isNotEmpty) {
            return result;
          }
        }
      } catch (_) {
        // Не JSON — разберём как строки «Ключ: значение».
      }
    }
    for (final line in text.split(RegExp(r'\r?\n'))) {
      final trimmedLine = line.trim();
      if (trimmedLine.isEmpty) {
        continue;
      }
      var separator = trimmedLine.indexOf(':');
      if (separator <= 0) {
        separator = trimmedLine.indexOf('=');
      }
      if (separator <= 0) {
        separator = trimmedLine.indexOf('\t');
      }
      if (separator <= 0) {
        continue;
      }
      final key = _normalizeFieldKey(trimmedLine.substring(0, separator));
      final value = trimmedLine.substring(separator + 1).trim();
      if (key.isEmpty || value.isEmpty || result.containsKey(key)) {
        continue;
      }
      result[key] = value;
    }
    return result;
  }

  static String? _fieldValue(Map<String, String> fields, List<String> aliases) {
    for (final alias in aliases) {
      final key = _normalizeFieldKey(alias);
      final value = fields[key];
      if (value != null && value.trim().isNotEmpty) {
        return value.trim();
      }
    }
    return null;
  }

  static Map<String, String> _canonicalCard(Map<String, String> fields) {
    if (fields.isEmpty) {
      return const <String, String>{};
    }
    final result = <String, String>{};
    void put(String name, List<String> aliases) {
      final value = _fieldValue(fields, aliases);
      if (value != null) {
        result[name] = value;
      }
    }

    put('number', const <String>[
      'номер карты',
      'card number',
      'cardnumber',
      'card no',
      'number',
      'номер',
    ]);
    put('expiry', const <String>[
      'срок действия',
      'срок',
      'expiry',
      'expiration',
      'exp',
      'exp date',
      'expiry date',
      'действует до',
    ]);
    put('holder', const <String>[
      'владелец',
      'держатель',
      'card holder',
      'cardholder',
      'holder',
      'имя на карте',
    ]);
    put('cvv', const <String>[
      'cvv',
      'cvc',
      'cvv2',
      'cvc2',
      'код безопасности',
    ]);
    put('bank', const <String>['банк', 'bank', 'эмитент', 'issuer']);
    put('phone', const <String>[
      'телефон банка',
      'телефон',
      'phone',
      'support phone',
    ]);
    put('pin', const <String>['pin', 'пин', 'пин-код']);
    return result;
  }

  static Map<String, String> _canonicalAddress(Map<String, String> fields) {
    if (fields.isEmpty) {
      return const <String, String>{};
    }
    final result = <String, String>{};
    void put(String name, List<String> aliases) {
      final value = _fieldValue(fields, aliases);
      if (value != null) {
        result[name] = value;
      }
    }

    put('fullName', const <String>[
      'фио',
      'имя',
      'получатель',
      'full name',
      'fullname',
      'name',
      'recipient',
    ]);
    put('address', const <String>[
      'адрес',
      'address',
      'улица',
      'street',
      'адрес доставки',
      'address line 1',
      'address1',
    ]);
    put('city', const <String>['город', 'city', 'населенный пункт']);
    put('region', const <String>['регион', 'область', 'region', 'state']);
    put('postalCode', const <String>[
      'индекс',
      'почтовый индекс',
      'postal code',
      'postalcode',
      'postcode',
      'zip',
      'zip code',
      'zipcode',
    ]);
    put('country', const <String>['страна', 'country']);
    put('phone', const <String>[
      'телефон',
      'phone',
      'tel',
      'mobile',
      'мобильный',
    ]);
    put('email', const <String>[
      'email',
      'e-mail',
      'emailaddress',
      'email address',
      'почта',
      'электронная почта',
    ]);
    put('company', const <String>['компания', 'организация', 'company']);
    return result;
  }

  static String _maskDigitsLast4(String value) {
    final digits = value.replaceAll(RegExp(r'\D'), '');
    if (digits.length >= 4) {
      return '•••• •••• •••• ${digits.substring(digits.length - 4)}';
    }
    if (digits.isEmpty) {
      return '••••';
    }
    return '•••• ${'•' * digits.length}';
  }

  static String _maskText(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      return '';
    }
    if (trimmed.length <= 2) {
      return '•••';
    }
    if (trimmed.length <= 5) {
      return '${trimmed.substring(0, 1)}•••';
    }
    return '${trimmed.substring(0, 2)}•••${trimmed.substring(trimmed.length - 1)}';
  }

  static String _maskEmail(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      return '';
    }
    final at = trimmed.indexOf('@');
    if (at <= 0 || at == trimmed.length - 1) {
      return _maskText(trimmed);
    }
    final local = trimmed.substring(0, at);
    final domain = trimmed.substring(at + 1);
    final visible = local.isEmpty ? '' : local.substring(0, 1);
    return '$visible•••@$domain';
  }

  static String _maskPhone(String value) {
    final digits = value.replaceAll(RegExp(r'\D'), '');
    if (digits.isEmpty) {
      return '';
    }
    if (digits.length <= 4) {
      return '•••${digits.substring(digits.length > 2 ? digits.length - 2 : 0)}';
    }
    return '•••${digits.substring(digits.length - 4)}';
  }

  // ---------------------------------------------------------------------------
  // TOTP-сопоставление (аналогично PasswordVaultService)
  // ---------------------------------------------------------------------------

  static String _normalizeAutofillToken(String value) =>
      value.toLowerCase().replaceAll(RegExp(r'\s+'), '').trim();

  static String _autofillHostFromUrl(String url) {
    final host = _hostOf(url);
    if (host.startsWith('www.')) {
      return host.substring(4);
    }
    return host;
  }

  static String _autofillAccountLocal(String account) {
    final normalized = _normalizeAutofillToken(account);
    final at = normalized.indexOf('@');
    return at > 0 ? normalized.substring(0, at) : normalized;
  }

  static bool _autofillLabelMatchesHost(String label, String host) {
    if (label.isEmpty || host.isEmpty) {
      return false;
    }
    var normalizedLabel = label;
    if (normalizedLabel.startsWith('www.')) {
      normalizedLabel = normalizedLabel.substring(4);
    }
    if (normalizedLabel.isEmpty) {
      return false;
    }
    if (normalizedLabel == host) {
      return true;
    }
    if (normalizedLabel.contains('.')) {
      return host.endsWith('.$normalizedLabel') ||
          normalizedLabel.endsWith('.$host');
    }
    return host.split('.').contains(normalizedLabel);
  }

  static TotpItem? _matchTotpForLogin(
    PasswordEntry entry,
    List<TotpItem> totpItems,
  ) {
    if (totpItems.isEmpty) {
      return null;
    }
    final entryTitle = _normalizeAutofillToken(entry.title);
    final entryHost = _autofillHostFromUrl(entry.url);
    final entryUsername = _normalizeAutofillToken(entry.username);
    final entryAccountLocal = _autofillAccountLocal(entry.username);
    TotpItem? best;
    var bestRank = 99;
    for (final item in totpItems) {
      final issuer = _normalizeAutofillToken(item.issuer);
      final title = _normalizeAutofillToken(item.title);
      final labels = <String>{
        if (issuer.isNotEmpty) issuer,
        if (title.isNotEmpty) title,
      };
      final account = _normalizeAutofillToken(item.account);
      final accountLocal = _autofillAccountLocal(item.account);
      final labelMatchesTitle = labels.any(
        (label) => entryTitle.isNotEmpty && label == entryTitle,
      );
      final labelEqualsHost = labels.any(
        (label) => entryHost.isNotEmpty && label == entryHost,
      );
      final labelMatchesHost = labels.any(
        (label) => _autofillLabelMatchesHost(label, entryHost),
      );
      final accountMatchesUsername =
          entryUsername.isNotEmpty &&
          (account == entryUsername ||
              accountLocal == entryAccountLocal ||
              accountLocal == entryUsername ||
              account == entryAccountLocal);
      final accountMatchesTitle =
          entryTitle.isNotEmpty &&
          (account == entryTitle || accountLocal == entryTitle);
      int? rank;
      if (labelMatchesTitle) {
        rank = 0;
      } else if (labelEqualsHost) {
        rank = 1;
      } else if (accountMatchesUsername && labelMatchesHost) {
        rank = 2;
      } else if (accountMatchesTitle && labelMatchesHost) {
        rank = 3;
      }
      if (rank != null && rank < bestRank) {
        best = item;
        bestRank = rank;
      }
    }
    return best;
  }

  // ---------------------------------------------------------------------------
  // WebAuthn-помощники
  // ---------------------------------------------------------------------------

  static Uint8List _decodeBase64Url(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty || trimmed.length > 4096) {
      throw const _BridgeHttpException(400, 'Некорректные base64url-данные');
    }
    try {
      final normalized = base64Url.normalize(trimmed);
      return Uint8List.fromList(base64Url.decode(normalized));
    } catch (_) {
      throw const _BridgeHttpException(400, 'Некорректные base64url-данные');
    }
  }

  static String _b64UrlNoPad(List<int> bytes) =>
      base64UrlEncode(bytes).replaceAll('=', '');

  static Uint8List _decodeClientDataJson(String raw) {
    final trimmed = raw.trim();
    if (trimmed.startsWith('{')) {
      return Uint8List.fromList(utf8.encode(trimmed));
    }
    return _decodeBase64Url(trimmed);
  }

  static bool _validateClientData(
    Uint8List bytes, {
    required Uint8List challengeBytes,
    required String origin,
  }) {
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map) {
        return false;
      }
      final map = Map<String, dynamic>.from(decoded);
      if (map['type'] != 'webauthn.get') {
        return false;
      }
      final challenge = map['challenge'];
      if (challenge is! String) {
        return false;
      }
      final candidateChallenge = _decodeBase64Url(challenge);
      if (!_bytesEqual(candidateChallenge, challengeBytes)) {
        return false;
      }
      if (map['origin'] != origin) {
        return false;
      }
      if (map['crossOrigin'] == true) {
        return false;
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  static bool _bytesEqual(List<int> a, List<int> b) {
    if (a.length != b.length) {
      return false;
    }
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }

  static Uint8List _derEncodeEcdsa(Uint8List raw64) {
    List<int> encodeInteger(Uint8List bytes) {
      var start = 0;
      while (start < bytes.length - 1 && bytes[start] == 0) {
        start++;
      }
      List<int> value = bytes.sublist(start);
      if (value.isNotEmpty && (value[0] & 0x80) != 0) {
        value = <int>[0, ...value];
      }
      return <int>[0x02, value.length, ...value];
    }

    final r = encodeInteger(Uint8List.sublistView(raw64, 0, 32));
    final s = encodeInteger(Uint8List.sublistView(raw64, 32, 64));
    final body = <int>[...r, ...s];
    return Uint8List.fromList(<int>[0x30, body.length, ...body]);
  }
}

class _BridgeHttpException implements Exception {
  const _BridgeHttpException(this.status, this.message);

  final int status;
  final String message;
}

class _RateWindow {
  _RateWindow({required this.count, required this.windowStartMs});

  int count;
  final int windowStartMs;
}

enum _VaultKind { login, card, address, note, passkey }

class _VaultRecord {
  _VaultRecord({
    required this.id,
    required this.kind,
    required this.title,
    required this.username,
    required this.url,
    required this.host,
    required this.category,
    required this.searchText,
    this.passwordEntry,
    this.passkey,
    this.totp,
    this.hasPasskey = false,
    this.cardFields = const <String, String>{},
    this.addressFields = const <String, String>{},
  });

  final String id;
  final _VaultKind kind;
  final String title;
  final String username;
  final String url;
  final String host;
  final String category;
  final String searchText;
  final PasswordEntry? passwordEntry;
  final PasskeyEntry? passkey;
  final TotpItem? totp;
  final bool hasPasskey;
  final Map<String, String> cardFields;
  final Map<String, String> addressFields;

  Map<String, dynamic> toSafeJson() {
    final data = <String, dynamic>{
      'id': id,
      'title': title,
      'username': username,
      // URL с userinfo или без валидного host не раскрываем.
      'url': host.isEmpty ? '' : url,
      'host': host,
      'category': category,
      'kind': kind.name,
      'hasTotp': totp != null,
      'hasPasskey': hasPasskey || kind == _VaultKind.passkey,
    };
    if (kind == _VaultKind.card) {
      final card = cardFields;
      data['card'] = <String, dynamic>{
        'maskedNumber': VaultBridgeService._maskDigitsLast4(
          card['number'] ?? '',
        ),
        'maskedExpiry': (card['expiry'] ?? '').isEmpty ? '' : '••/••',
        'maskedHolder': VaultBridgeService._maskText(card['holder'] ?? ''),
        'bank': card['bank'] ?? '',
        'hasCvv': (card['cvv'] ?? '').isNotEmpty,
      };
    }
    if (kind == _VaultKind.address) {
      final address = addressFields;
      data['address'] = <String, dynamic>{
        'maskedName': VaultBridgeService._maskText(address['fullName'] ?? ''),
        'maskedPhone': VaultBridgeService._maskPhone(address['phone'] ?? ''),
        'maskedEmail': VaultBridgeService._maskEmail(address['email'] ?? ''),
        'maskedAddress': VaultBridgeService._maskText(address['address'] ?? ''),
        'maskedCity': VaultBridgeService._maskText(address['city'] ?? ''),
        'maskedPostalCode': VaultBridgeService._maskText(
          address['postalCode'] ?? '',
        ),
      };
    }
    if (kind == _VaultKind.passkey && passkey != null) {
      data['passkey'] = <String, dynamic>{
        'credentialId': passkey!.credentialId,
        'rpId': host,
        'rpName': passkey!.rpName,
        'algorithm': passkey!.algorithm,
        'signCount': passkey!.signCount,
      };
    }
    return data;
  }
}
