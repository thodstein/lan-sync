import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/models/enums.dart';
import 'package:lan_sync/network/web/web_access_service.dart';
import 'package:lan_sync/sync/scanner/file_scanner.dart';

class _Response {
  _Response(this.statusCode, this.headers, this.bytes);

  final int statusCode;
  final Map<String, String> headers;
  final List<int> bytes;

  String get text => utf8.decode(bytes, allowMalformed: true);

  String? header(String name) => headers[name.toLowerCase()];
}

class _TestServer {
  _TestServer({
    required this.web,
    required this.db,
    required this.scanner,
    required this.root,
    required this.tempDir,
    required this.token,
  });

  final WebAccessService web;
  final AppDatabase db;
  final FileScanner scanner;
  final Directory root;
  final Directory tempDir;
  final String token;

  int get port => web.boundPort;

  Future<_Response> request(
    String method,
    String path, {
    String? token,
    String? folder,
    String? name,
    Object? jsonBody,
    List<int>? bytes,
    String? cookie,
    bool followRedirects = true,
    bool https = false,
  }) async {
    var url = '/$path';
    final query = <String>[];
    if (token != null) {
      query.add('token=$token');
    }
    if (folder != null) {
      query.add('folder=${Uri.encodeQueryComponent(folder)}');
    }
    if (name != null) {
      query.add('name=${Uri.encodeQueryComponent(name)}');
    }
    if (query.isNotEmpty) {
      url = '$url?${query.join('&')}';
    }
    final client = HttpClient()
      ..badCertificateCallback = (cert, host, port) => https;
    try {
      final uri = Uri.parse(
        '${https ? 'https' : 'http'}://127.0.0.1:$port$url',
      );
      final req = await client.openUrl(method, uri);
      req.followRedirects = followRedirects;
      if (cookie != null) {
        req.headers.set(HttpHeaders.cookieHeader, cookie);
      }
      if (jsonBody != null) {
        req.headers.contentType = ContentType.json;
        final data = utf8.encode(jsonEncode(jsonBody));
        req.contentLength = data.length;
        req.add(data);
      } else if (bytes != null) {
        req.contentLength = bytes.length;
        req.add(bytes);
      }
      final resp = await req.close();
      final data = await resp.fold<List<int>>(
        <int>[],
        (acc, chunk) => acc..addAll(chunk),
      );
      final headers = <String, String>{};
      resp.headers.forEach((name, values) {
        headers[name.toLowerCase()] = values.join(', ');
      });
      return _Response(resp.statusCode, headers, data);
    } finally {
      client.close(force: true);
    }
  }
}

Future<_TestServer> _openServer({bool withShareLinks = true}) async {
  final tempDir = await Directory.systemTemp.createTemp('lansync_web240_');
  final root = Directory('${tempDir.path}/root');
  await root.create(recursive: true);
  final db = AppDatabase(NativeDatabase.memory());
  await db.setKv(KvKeys.rootFolderPath, root.path);
  final scanner = FileScanner(
    db: db,
    crypto: CryptoService(secretStore: InMemorySecretStore()),
  );
  final web = WebAccessService(
    db: db,
    scanner: scanner,
    localName: 'Test-PC',
    bindAddress: InternetAddress.loopbackIPv4,
    portOverride: 0,
    downloadsDirProvider: () async => Directory('${tempDir.path}/downloads'),
    shareLinks: withShareLinks ? ShareLinkService(db: db) : null,
  );
  final token = await web.setPersistentEnabled(true);
  return _TestServer(
    web: web,
    db: db,
    scanner: scanner,
    root: root,
    tempDir: tempDir,
    token: token,
  );
}

Future<void> _closeServer(_TestServer s) async {
  await s.web.dispose();
  await s.db.close();
  try {
    await s.tempDir.delete(recursive: true);
  } catch (_) {}
}

Future<FileIndexEntry> _addIndexedFile(
  _TestServer s, {
  required String relativePath,
  required List<int> bytes,
  required String category,
}) async {
  final file = File('${s.root.path}/${relativePath.replaceAll('/', '/')}');
  await file.parent.create(recursive: true);
  await file.writeAsBytes(bytes, flush: true);
  return s.db.upsertIndexEntry(
    relativePath: relativePath,
    absolutePath: file.path,
    category: category,
    size: bytes.length,
    modifiedAt: DateTime.utc(2026, 12, 24, 6),
    sha256: crypto.sha256.convert(bytes).toString(),
    syncState: SyncFileState.synced.name,
    lastSyncedAt: DateTime.utc(2026, 12, 24, 6),
    originalRelativePath: relativePath,
  );
}

List<Map<String, dynamic>> _flattenFolders(dynamic folders) {
  final result = <Map<String, dynamic>>[];
  void walk(dynamic list) {
    if (list is! List) {
      return;
    }
    for (final item in list) {
      if (item is Map) {
        final map = Map<String, dynamic>.from(item);
        result.add(map);
        walk(map['children']);
      }
    }
  }

  walk(folders);
  return result;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // TestWidgetsFlutterBinding подменяет HttpClient ответом 400; тесты
  // обращаются к реальному локальному HttpServer/HttpClient, поэтому
  // возвращаем стандартную реализацию на время набора.
  final previousHttpOverrides = HttpOverrides.current;
  HttpOverrides.global = null;
  tearDownAll(() {
    HttpOverrides.global = previousHttpOverrides;
  });

  group('Веб-кабинет 2.0 + PWA', () {
    test('PWA-ресурсы, security-заголовки и CSP', () async {
      final s = await _openServer();
      try {
        final manifest = await s.request('GET', 'manifest.webmanifest');
        expect(manifest.statusCode, 200);
        expect(
          manifest.header('content-type'),
          contains('application/manifest+json'),
        );
        final manifestJson = jsonDecode(manifest.text) as Map<String, dynamic>;
        expect(manifestJson['name'], 'LAN Sync');
        expect(manifestJson['display'], 'standalone');
        expect(manifestJson['icons'], isA<List<dynamic>>());

        final sw = await s.request('GET', 'sw.js');
        expect(sw.statusCode, 200);
        expect(sw.header('content-type'), contains('javascript'));
        expect(sw.text, contains('fetch'));

        final js = await s.request('GET', 'app.js');
        expect(js.statusCode, 200);
        expect(js.text, contains('serviceWorker'));
        final css = await s.request('GET', 'app.css');
        expect(css.statusCode, 200);
        expect(css.header('content-type'), contains('text/css'));
        final icon = await s.request('GET', 'icon.svg');
        expect(icon.statusCode, 200);
        expect(icon.header('content-type'), contains('image/svg+xml'));

        final home = await s.request('GET', '', token: s.token);
        expect(home.statusCode, 200);
        expect(home.header('x-content-type-options'), 'nosniff');
        expect(home.header('x-frame-options'), 'DENY');
        expect(home.header('referrer-policy'), 'no-referrer');
        expect(home.header('permissions-policy'), contains('camera=()'));
        final csp = home.header('content-security-policy') ?? '';
        expect(csp, contains("default-src 'self'"));
        expect(csp, contains("script-src 'self'"));
        expect(csp, isNot(contains('unsafe-inline')));
        expect(home.text, contains('/manifest.webmanifest'));
        expect(home.text, contains('/app.js'));
        expect(home.text, contains('/app.css'));

        final status = await s.request('GET', 'api/status', token: s.token);
        expect(status.statusCode, 200);
        expect(status.header('cache-control'), 'no-store');
        expect(status.header('x-frame-options'), 'DENY');

        final denied = await s.request('GET', 'api/status', token: 'wrong');
        expect(denied.statusCode, 403);
        expect(denied.header('x-content-type-options'), 'nosniff');
        // Запрос без токена к API запрещён.
        final anonymous = await s.request('GET', 'api/tree');
        expect(anonymous.statusCode, 403);
      } finally {
        await _closeServer(s);
      }
    });

    test('дерево папок, фильтрация, превью и загрузка с папкой', () async {
      final s = await _openServer();
      try {
        final imageBytes = <int>[0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4];
        final noteBytes = utf8.encode('Привет из веб-кабинета');
        final image = await _addIndexedFile(
          s,
          relativePath: 'photos/2026/12/a.jpg',
          bytes: imageBytes,
          category: FileCategory.photos.name,
        );
        final note = await _addIndexedFile(
          s,
          relativePath: 'documents/2026/12/note.txt',
          bytes: noteBytes,
          category: FileCategory.documents.name,
        );
        await _addIndexedFile(
          s,
          relativePath: 'documents/2026/12/data.bin',
          bytes: <int>[1, 2, 3],
          category: FileCategory.documents.name,
        );

        final tree = await s.request('GET', 'api/tree', token: s.token);
        expect(tree.statusCode, 200);
        final treeJson = jsonDecode(tree.text) as Map<String, dynamic>;
        final flat = _flattenFolders(treeJson['folders']);
        expect(
          flat.any(
            (f) => f['path'] == 'documents/2026/12' && f['fileCount'] == 2,
          ),
          isTrue,
        );
        expect(
          flat.any((f) => f['path'] == 'photos/2026/12' && f['fileCount'] == 1),
          isTrue,
        );

        final list = await s.request(
          'GET',
          'api/list',
          token: s.token,
          folder: 'documents',
        );
        final listJson = jsonDecode(list.text) as Map<String, dynamic>;
        final entries = (listJson['entries'] as List)
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList();
        expect(entries.length, 2);
        expect(
          entries.any(
            (e) => e['name'] == 'note.txt' && e['previewKind'] == 'text',
          ),
          isTrue,
        );
        expect(
          entries.any(
            (e) => e['name'] == 'data.bin' && e['previewKind'] == null,
          ),
          isTrue,
        );

        final evilFolder = await s.request(
          'GET',
          'api/list',
          token: s.token,
          folder: '../etc',
        );
        expect(evilFolder.statusCode, 400);

        final previewText = await s.request(
          'GET',
          'api/preview/${note.id}',
          token: s.token,
        );
        expect(previewText.statusCode, 200);
        expect(previewText.header('content-type'), startsWith('text/plain'));
        expect(previewText.text, 'Привет из веб-кабинета');

        final previewImage = await s.request(
          'GET',
          'api/preview/${image.id}',
          token: s.token,
        );
        expect(previewImage.statusCode, 200);
        expect(previewImage.header('content-type'), 'image/jpeg');
        expect(previewImage.bytes, imageBytes);

        final binEntry = entries.firstWhere((e) => e['name'] == 'data.bin');
        final previewBin = await s.request(
          'GET',
          'api/preview/${binEntry['id']}',
          token: s.token,
        );
        expect(previewBin.statusCode, 415);

        // Загрузка в выбранную папку + уникальное имя.
        final upload1 = await s.request(
          'POST',
          'api/upload',
          token: s.token,
          name: 'hello.txt',
          folder: 'documents/projects',
          bytes: utf8.encode('uploaded-1'),
        );
        expect(upload1.statusCode, 200);
        final up1 = jsonDecode(upload1.text) as Map<String, dynamic>;
        expect(up1['ok'], isTrue);
        expect(up1['path'], 'documents/projects/hello.txt');
        final saved = File('${s.root.path}/documents/projects/hello.txt');
        expect(await saved.exists(), isTrue);
        expect(await saved.readAsString(), 'uploaded-1');

        final upload2 = await s.request(
          'POST',
          'api/upload',
          token: s.token,
          name: 'hello.txt',
          folder: 'documents/projects',
          bytes: utf8.encode('uploaded-2'),
        );
        final up2 = jsonDecode(upload2.text) as Map<String, dynamic>;
        expect(up2['ok'], isTrue);
        expect(up2['path'], isNot('documents/projects/hello.txt'));
        expect('${up2['path']}', startsWith('documents/projects/'));

        // Path traversal в folder отклоняется.
        final evilUpload = await s.request(
          'POST',
          'api/upload',
          token: s.token,
          name: 'evil.txt',
          folder: '../escape',
          bytes: utf8.encode('x'),
        );
        expect(evilUpload.statusCode, 400);
        expect(
          await File('${s.root.parent.path}/escape/evil.txt').exists(),
          isFalse,
        );

        // Загрузка без folder сохраняет совместимость (documents/YYYY/MM).
        final legacy = await s.request(
          'POST',
          'api/upload',
          token: s.token,
          name: 'legacy.txt',
          bytes: utf8.encode('legacy'),
        );
        final legacyJson = jsonDecode(legacy.text) as Map<String, dynamic>;
        expect(legacyJson['ok'], isTrue);
        expect('${legacyJson['path']}', startsWith('documents/'));
        final indexed = await s.db.getAllIndexEntries();
        expect(
          indexed.any((e) => e.relativePath == 'documents/projects/hello.txt'),
          isTrue,
        );
      } finally {
        await _closeServer(s);
      }
    });

    test('управление share-ссылками через API', () async {
      final s = await _openServer();
      try {
        await _addIndexedFile(
          s,
          relativePath: 'documents/2026/12/report.txt',
          bytes: utf8.encode('report'),
          category: FileCategory.documents.name,
        );
        final created = await s.request(
          'POST',
          'api/share-links',
          token: s.token,
          jsonBody: <String, dynamic>{
            'relativePath': 'documents/2026/12/report.txt',
            'ttlMinutes': 60,
            'maxDownloads': 1,
          },
        );
        expect(created.statusCode, 200);
        final createdJson = jsonDecode(created.text) as Map<String, dynamic>;
        expect(createdJson['ok'], isTrue);
        expect('${createdJson['url']}', contains('/s/'));
        expect(createdJson['maxDownloads'], 1);

        final list = await s.request('GET', 'api/share-links', token: s.token);
        final listJson = jsonDecode(list.text) as Map<String, dynamic>;
        expect((listJson['links'] as List).length, 1);

        final badTtl = await s.request(
          'POST',
          'api/share-links',
          token: s.token,
          jsonBody: <String, dynamic>{
            'relativePath': 'documents/2026/12/report.txt',
            'ttlMinutes': 1,
          },
        );
        expect(badTtl.statusCode, 400);

        // Тело JSON больше лимита отклоняется без раздувания памяти.
        final oversized = await s.request(
          'POST',
          'api/share-links',
          token: s.token,
          jsonBody: <String, dynamic>{
            'relativePath': 'documents/2026/12/report.txt',
            'note': 'x' * (WebAccessService.maxJsonBodyBytes + 128),
          },
        );
        expect(oversized.statusCode, 400);
        final stillAlive = await s.request('GET', 'api/status', token: s.token);
        expect(stillAlive.statusCode, 200);

        final revokeAll = await s.request(
          'POST',
          'api/share-links/revoke-all',
          token: s.token,
        );
        expect(revokeAll.statusCode, 200);
        final after = await s.request('GET', 'api/share-links', token: s.token);
        expect(
          (jsonDecode(after.text) as Map<String, dynamic>)['links'],
          isEmpty,
        );
      } finally {
        await _closeServer(s);
      }
    });

    test(
      'QR-вход: одноразовая ссылка, HttpOnly-cookie, отзыв токеном',
      () async {
        final s = await _openServer();
        try {
          final login = await s.web.createQrLogin();
          expect(login.primaryUrl, contains('/qr/'));
          expect(login.primaryUrl, isNot(contains('?token=')));
          final qrPath = Uri.parse(login.primaryUrl).path;
          final qrToken = qrPath.substring('/qr/'.length);
          expect(qrToken, isNot(s.token));

          final first = await s.request(
            'GET',
            'qr/$qrToken',
            followRedirects: false,
          );
          expect(first.statusCode, anyOf(302, 303));
          expect(first.header('location'), '/');
          final cookie = first.header('set-cookie') ?? '';
          expect(cookie, contains('lansync_token=${s.token}'));
          expect(cookie.toLowerCase(), contains('httponly'));
          expect(cookie.toLowerCase(), contains('samesite=strict'));

          // Повторное использование QR-токена невозможно.
          final second = await s.request(
            'GET',
            'qr/$qrToken',
            followRedirects: false,
          );
          expect(second.statusCode, isNot(anyOf(302, 303)));

          // Cookie даёт доступ к веб-кабинету и API.
          final withCookie = await s.request(
            'GET',
            'api/status',
            cookie: 'lansync_token=${s.token}',
          );
          expect(withCookie.statusCode, 200);
          final homeCookie = await s.request(
            'GET',
            '',
            cookie: 'lansync_token=${s.token}',
          );
          expect(homeCookie.statusCode, 200);

          // Обновление токена инвалидирует старую cookie.
          await s.web.regenerateToken();
          final stale = await s.request(
            'GET',
            'api/status',
            cookie: 'lansync_token=${s.token}',
          );
          expect(stale.statusCode, 403);

          await expectLater(
            s.web.createQrLogin(ttl: const Duration(milliseconds: -1)),
            throwsA(isA<ArgumentError>()),
          );
        } finally {
          await _closeServer(s);
        }
      },
    );

    test('TLS: самоподписанный HTTPS, SAN и fallback', () async {
      final s = await _openServer();
      try {
        expect(await s.web.isTlsEnabled(), isFalse);
        expect(s.web.isTlsActive, isFalse);

        final enabled = await s.web.setTlsEnabled(true);
        expect(enabled, isTrue);
        expect(await s.web.isTlsEnabled(), isTrue);
        expect(s.web.isTlsActive, isTrue);
        expect(await s.web.isTlsEnabled(), isTrue);
        final urls = await s.web.baseUrls();
        expect(urls, isNotEmpty);
        expect(urls.every((u) => u.startsWith('https://')), isTrue);
        expect(await s.db.getKv(KvKeys.webTlsCertPem), isNotNull);
        expect(await s.db.getKv(KvKeys.webTlsKeyPem), isNotNull);

        final cert1 = await s.db.getKv(KvKeys.webTlsCertPem);
        final status = await s.request(
          'GET',
          'api/status',
          token: s.token,
          https: true,
        );
        expect(status.statusCode, 200);
        expect(status.header('strict-transport-security'), isNotNull);
        expect(status.header('x-content-type-options'), 'nosniff');

        // Повторное включение переиспользует сертификат (если SAN не изменились).
        await s.web.setTlsEnabled(false);
        expect(await s.web.isTlsEnabled(), isFalse);
        expect(s.web.isTlsActive, isFalse);
        final httpUrls = await s.web.baseUrls();
        expect(httpUrls.every((u) => u.startsWith('http://')), isTrue);
        final plain = await s.request('GET', 'api/status', token: s.token);
        expect(plain.statusCode, 200);

        final reEnabled = await s.web.setTlsEnabled(true);
        expect(reEnabled, isTrue);
        expect(await s.db.getKv(KvKeys.webTlsCertPem), cert1);
      } finally {
        await _closeServer(s);
      }
    });
  });
}
