/// Локальный HTTP-мост Vault для автозаполнения в браузере (Chrome/Edge/Firefox).
///
/// Слушает только 127.0.0.1:48731 и требует случайный токен из настроек
/// (страница настроек Vault показывает готовый токен). Расширение
/// `browser_extension/` обращается к мосту и подставляет логин/пароль в формы.
/// Пароли отдаются только по токену и только для записей, подходящих по домену.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf/shelf_io.dart' as shelf_io;

import '../core/database/app_database.dart';
import 'passwords/password_vault_service.dart';

class VaultBridgeService {
  VaultBridgeService({
    required AppDatabase db,
    required PasswordVaultService vault,
    this.bindAddress,
    this.portOverride,
  }) : _db = db,
       _vault = vault;

  static const int defaultPort = 48731;

  final AppDatabase _db;
  final PasswordVaultService _vault;
  final InternetAddress? bindAddress;
  final int? portOverride;
  final Random _random = Random.secure();

  HttpServer? _server;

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

  static const List<String> _allowedOriginPrefixes = <String>[
    'chrome-extension://',
    'moz-extension://',
    'safari-web-extension://',
  ];

  Map<String, String> _corsHeadersFor(shelf.Request request) {
    final origin = (request.headers['origin'] ?? '').trim();
    if (origin.isEmpty) {
      return const <String, String>{};
    }
    final allowed = _allowedOriginPrefixes.any(origin.startsWith);
    if (!allowed) {
      return const <String, String>{};
    }
    return <String, String>{
      'access-control-allow-origin': origin,
      'access-control-allow-methods': 'GET, OPTIONS',
      'access-control-allow-headers': 'content-type',
      'vary': 'Origin',
    };
  }

  bool _isForbiddenOrigin(shelf.Request request) {
    final origin = (request.headers['origin'] ?? '').trim();
    if (origin.isEmpty) {
      return false;
    }
    return !_allowedOriginPrefixes.any(origin.startsWith);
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
        'cache-control': 'no-store',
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

  bool _hostMatchesDomain(String host, String domain) {
    if (domain.isEmpty || host.isEmpty) {
      return false;
    }
    return host == domain ||
        host.endsWith('.$domain') ||
        domain.endsWith('.$host');
  }

  String _hostOf(String url) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) {
      return '';
    }
    final candidate = trimmed.contains('://') ? trimmed : 'https://$trimmed';
    try {
      return Uri.parse(candidate).host.toLowerCase();
    } catch (_) {
      return trimmed.toLowerCase();
    }
  }

  Future<shelf.Response> _handleRequest(shelf.Request request) async {
    final cors = _corsHeadersFor(request);
    try {
      if (_isForbiddenOrigin(request)) {
        // Запросы со сторонних сайтов к локальному мосту отклоняем: читать
        // ответ может только расширение браузера (chrome-extension:// и т.п.).
        return _json(<String, dynamic>{
          'ok': false,
          'error': 'Origin не разрешён',
        }, status: 403);
      }
      if (request.method == 'OPTIONS') {
        return shelf.Response.ok('', headers: cors);
      }
      final tokenParam = request.url.queryParameters['token'] ?? '';
      final expected = await token();
      if (!_constantTimeEquals(tokenParam, expected)) {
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
          'version': 1,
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
        final domain = (request.url.queryParameters['domain'] ?? '')
            .trim()
            .toLowerCase();
        final query = (request.url.queryParameters['q'] ?? '').trim();
        final entries = await _vault.searchEntries(query: query);
        final matched = <Map<String, dynamic>>[];
        for (final entry in entries) {
          final host = _hostOf(entry.url);
          if (domain.isNotEmpty) {
            if (host.isEmpty) {
              continue;
            }
            if (!_hostMatchesDomain(host, domain)) {
              continue;
            }
          }
          matched.add(<String, dynamic>{
            'id': entry.id,
            'title': entry.title,
            'username': entry.username,
            'url': entry.url,
            'host': host,
          });
          if (matched.length >= 50) {
            break;
          }
        }
        return _json(<String, dynamic>{
          'ok': true,
          'entries': matched,
        }, cors: cors);
      }
      if (request.method == 'GET' && path == '/api/password') {
        final id = (request.url.queryParameters['id'] ?? '').trim();
        final domain = (request.url.queryParameters['domain'] ?? '')
            .trim()
            .toLowerCase();
        if (id.isEmpty) {
          return _json(
            <String, dynamic>{'ok': false, 'error': 'Не указан id записи'},
            status: 400,
            cors: cors,
          );
        }
        if (domain.isEmpty) {
          return _json(
            <String, dynamic>{'ok': false, 'error': 'Не указан домен страницы'},
            status: 400,
            cors: cors,
          );
        }
        final entries = await _vault.searchEntries();
        final entry = entries
            .where((candidate) => candidate.id == id)
            .firstOrNull;
        if (entry == null) {
          return _json(
            <String, dynamic>{'ok': false, 'error': 'Запись не найдена'},
            status: 404,
            cors: cors,
          );
        }
        // Пароль отдаётся только если запись относится к домену страницы,
        // запросившей автозаполнение.
        if (!_hostMatchesDomain(_hostOf(entry.url), domain)) {
          return _json(
            <String, dynamic>{
              'ok': false,
              'error': 'Запись не относится к домену страницы',
            },
            status: 403,
            cors: cors,
          );
        }
        final password = await _vault.revealPassword(id);
        return _json(<String, dynamic>{
          'ok': true,
          'id': entry.id,
          'title': entry.title,
          'username': entry.username,
          'password': password,
        }, cors: cors);
      }
      return _json(
        <String, dynamic>{'ok': false, 'error': 'Не найдено'},
        status: 404,
        cors: cors,
      );
    } catch (error) {
      return _json(
        <String, dynamic>{'ok': false, 'error': '$error'},
        status: 500,
        cors: cors,
      );
    }
  }
}
