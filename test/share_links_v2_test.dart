import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/models/enums.dart';
import 'package:lan_sync/network/web/web_access_service.dart';
import 'package:lan_sync/sync/scanner/file_scanner.dart';
import 'package:path/path.dart' as p;

class _Response {
  _Response(this.statusCode, this.headers, this.bytes);

  final int statusCode;
  final Map<String, String> headers;
  final List<int> bytes;

  String get text => utf8.decode(bytes, allowMalformed: true);

  String? header(String name) => headers[name.toLowerCase()];
}

class _ClockBox {
  _ClockBox(this.now);

  DateTime now;
}

class _Harness {
  _Harness._({
    required this.tempDir,
    required this.root,
    required this.db,
    required this.crypto,
    required this.scanner,
    required this.share,
    required this.web,
    required this.clock,
    required this.token,
  });

  final Directory tempDir;
  final Directory root;
  final AppDatabase db;
  final CryptoService crypto;
  final FileScanner scanner;
  final ShareLinkService share;
  final WebAccessService web;
  final _ClockBox clock;
  final String? token;

  int get port => web.boundPort;

  void advance(Duration duration) {
    clock.now = clock.now.add(duration);
  }

  Future<_Response> request(
    String method,
    String path, {
    String? token,
    String? cookie,
    Map<String, String>? headers,
    List<int>? body,
    String? contentType,
    bool https = false,
    bool followRedirects = true,
  }) async {
    var uri = Uri.parse('${https ? 'https' : 'http'}://127.0.0.1:$port/$path');
    if (token != null) {
      uri = uri.replace(
        queryParameters: <String, String>{
          ...uri.queryParameters,
          'token': token,
        },
      );
    }
    final client = HttpClient()
      ..badCertificateCallback = (cert, host, port) => https;
    try {
      final request = await client.openUrl(method, uri);
      request.followRedirects = followRedirects;
      if (cookie != null) {
        request.headers.set(HttpHeaders.cookieHeader, cookie);
      }
      headers?.forEach((name, value) {
        request.headers.set(name, value);
      });
      if (body != null) {
        if (contentType != null) {
          request.headers.set(HttpHeaders.contentTypeHeader, contentType);
        }
        request.contentLength = body.length;
        request.add(body);
      }
      final response = await request.close();
      final data = await response.fold<List<int>>(
        <int>[],
        (acc, chunk) => acc..addAll(chunk),
      );
      final responseHeaders = <String, String>{};
      response.headers.forEach((name, values) {
        responseHeaders[name.toLowerCase()] = values.join(', ');
      });
      return _Response(response.statusCode, responseHeaders, data);
    } finally {
      client.close(force: true);
    }
  }

  Future<_Response> postForm(
    String token, {
    required List<int> body,
    String? cookie,
    bool https = false,
    bool followRedirects = false,
  }) {
    return request(
      'POST',
      's/$token/unlock',
      cookie: cookie,
      headers: const <String, String>{
        HttpHeaders.contentTypeHeader: 'application/x-www-form-urlencoded',
      },
      body: body,
      https: https,
      followRedirects: followRedirects,
    );
  }

  Future<void> close() async {
    await web.dispose();
    await db.close();
    try {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    } catch (_) {}
  }
}

Future<_Harness> _createHarness({
  bool withRoot = true,
  bool persistent = true,
  bool withCrypto = true,
  bool startServer = true,
  bool tls = false,
}) async {
  final tempDir = await Directory.systemTemp.createTemp('lansync_share_v2_');
  final root = Directory(p.join(tempDir.path, 'root'));
  await root.create(recursive: true);
  final db = AppDatabase(NativeDatabase.memory());
  if (withRoot) {
    await db.setKv(KvKeys.rootFolderPath, root.path);
  }
  final crypto = CryptoService(secretStore: InMemorySecretStore());
  final scanner = FileScanner(db: db, crypto: crypto);
  final clock = _ClockBox(DateTime.utc(2026, 12, 26, 12));
  final share = ShareLinkService(
    db: db,
    crypto: withCrypto ? crypto : null,
    clock: () => clock.now,
  );
  final web = WebAccessService(
    db: db,
    scanner: scanner,
    localName: 'Test-PC',
    bindAddress: InternetAddress.loopbackIPv4,
    portOverride: 0,
    downloadsDirProvider: () async => Directory(p.join(tempDir.path, 'dl')),
    shareLinks: share,
    clock: () => clock.now,
  );
  String? token;
  try {
    if (tls) {
      final enabled = await web.setTlsEnabled(true);
      expect(enabled, isTrue);
    }
    if (persistent) {
      token = await web.setPersistentEnabled(true);
    } else if (startServer) {
      await web.startPersistent();
    }
  } catch (error) {
    await web.dispose();
    await db.close();
    try {
      await tempDir.delete(recursive: true);
    } catch (_) {}
    rethrow;
  }
  return _Harness._(
    tempDir: tempDir,
    root: root,
    db: db,
    crypto: crypto,
    scanner: scanner,
    share: share,
    web: web,
    clock: clock,
    token: token,
  );
}

Future<FileIndexEntry> _addFile(
  _Harness h, {
  String relativePath = 'documents/2026/12/report.txt',
  String category = 'documents',
  List<int>? bytes,
  String? absolutePath,
}) async {
  final data = bytes ?? utf8.encode('secret-share-payload');
  final filePath =
      absolutePath ??
      p.joinAll(<String>[h.root.path, ...relativePath.split('/')]);
  final file = File(filePath);
  await file.parent.create(recursive: true);
  await file.writeAsBytes(data, flush: true);
  return h.db.upsertIndexEntry(
    relativePath: relativePath,
    absolutePath: file.path,
    category: category,
    size: data.length,
    modifiedAt: DateTime.utc(2026, 12, 26, 12),
    sha256: 'sha-$relativePath',
    syncState: SyncFileState.synced.name,
  );
}

List<int> _formBody({String? password, String? nonce}) {
  final params = <String, String>{};
  if (password != null) {
    params['password'] = password;
  }
  if (nonce != null) {
    params['nonce'] = nonce;
  }
  return utf8.encode(Uri(queryParameters: params).query);
}

String? _extractNonce(String html) {
  final match = RegExp(r'name="nonce"\s+value="([^"]+)"').firstMatch(html);
  return match?.group(1);
}

String _extractCookiePair(String setCookie, String name) {
  final match = RegExp('$name=([^;]+)').firstMatch(setCookie);
  expect(match, isNotNull, reason: 'В Set-Cookie нет $name: $setCookie');
  return '$name=${match!.group(1)}';
}

Future<String> _freshNonce(_Harness h, String token) async {
  final page = await h.request('GET', 's/$token');
  expect(page.statusCode, 200, reason: 'unlock page for $token');
  final nonce = _extractNonce(page.text);
  expect(nonce, isNotNull, reason: 'nonce in unlock page for $token');
  return nonce!;
}

Future<Map<String, dynamic>> _json(_Response response) async {
  return jsonDecode(response.text) as Map<String, dynamic>;
}

void _collectKeys(dynamic value, Set<String> keys) {
  if (value is Map) {
    for (final entry in value.entries) {
      final key = '${entry.key}';
      keys.add(key);
      _collectKeys(entry.value, keys);
    }
  } else if (value is List) {
    for (final item in value) {
      _collectKeys(item, keys);
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final previousHttpOverrides = HttpOverrides.current;
  HttpOverrides.global = null;
  tearDownAll(() {
    HttpOverrides.global = previousHttpOverrides;
  });

  group('Share Links 2.0 HTTP: пароль, сессии и cookie', () {
    test('страница разблокировки, HEAD без утечек, nonce, 401/403, cookie и сессия', () async {
      final h = await _createHarness();
      try {
        const password = 'CorrectHorse9';
        const content = 'secret-share-payload';
        final entry = await _addFile(h, bytes: utf8.encode(content));
        final created = await h.web.createShareLink(
          relativePath: entry.relativePath,
          category: entry.category,
          ttl: const Duration(hours: 1),
          password: password,
          sessionTtlMinutes: 5,
        );
        final link = created.link;
        final path = 's/${link.token}';

        // GET без сессии — HTML-страница разблокировки без метаданных файла.
        final page = await h.request('GET', path);
        expect(page.statusCode, 200);
        expect(page.header('content-type'), contains('text/html'));
        expect(page.header('content-disposition'), isNull);
        expect(page.header('cache-control'), 'no-store');
        expect(page.header('x-content-type-options'), 'nosniff');
        expect(
          page.header('content-security-policy'),
          contains("default-src 'self'"),
        );
        expect(
          page.header('content-security-policy'),
          isNot(contains('unsafe-inline')),
        );
        expect(page.text, contains('type="password"'));
        expect(page.text, contains('autocomplete="current-password"'));
        expect(page.text, contains('name="nonce"'));
        expect(page.text, contains('action="/s/${link.token}/unlock"'));
        expect(page.text, isNot(contains('<script')));
        expect(page.text, isNot(contains('style=')));
        expect(page.text, isNot(contains('<style')));
        expect(page.text, isNot(contains(entry.relativePath)));
        expect(page.text, isNot(contains('report.txt')));
        expect(page.text, isNot(contains(content)));
        expect(page.text, isNot(contains(password)));
        final nonce = _extractNonce(page.text);
        expect(nonce, isNotNull);
        expect(nonce, hasLength(32));

        // HEAD без сессии не раскрывает имя/размер файла и пуст.
        final head = await h.request('HEAD', path);
        expect(head.statusCode, 200);
        expect(head.bytes, isEmpty);
        expect(head.header('content-type'), contains('text/html'));
        expect(head.header('content-disposition'), isNull);
        expect(
          head.header('content-length'),
          isNot('${utf8.encode(content).length}'),
        );
        expect(head.text, isNot(contains('report.txt')));

        // Cookie кабинета lansync_token не открывает /s/.
        final cabinetCookie = await h.request(
          'GET',
          path,
          cookie: 'lansync_token=${h.token}',
        );
        expect(cabinetCookie.statusCode, 200);
        expect(cabinetCookie.header('content-type'), contains('text/html'));
        expect(cabinetCookie.text, contains('Ссылка защищена паролем'));
        expect(cabinetCookie.text, isNot(contains(content)));

        // Неверный/отсутствующий nonce отклоняется до проверки пароля.
        final badNonce = await h.postForm(
          link.token,
          body: _formBody(password: password, nonce: '0' * 32),
        );
        expect(badNonce.statusCode, 403);
        expect(badNonce.header('content-type'), contains('text/html'));
        expect(badNonce.text, contains('Форма устарела'));
        final missingNonce = await h.postForm(
          link.token,
          body: _formBody(password: password),
        );
        expect(missingNonce.statusCode, 403);
        final afterBadNonce = (await h.share.list()).firstWhere(
          (item) => item.id == link.id,
        );
        expect(afterBadNonce.failedUnlockCount, 0);
        expect(afterBadNonce.unlockCount, 0);

        // Неверный пароль → 401 HTML с формой и общим сообщением.
        final wrong1 = await h.postForm(
          link.token,
          body: _formBody(password: 'WrongPass1', nonce: nonce),
        );
        expect(wrong1.statusCode, 401);
        expect(wrong1.header('content-type'), contains('text/html'));
        expect(wrong1.text, contains('Неверный пароль'));
        expect(wrong1.text, contains('type="password"'));
        expect(wrong1.text, isNot(contains('report.txt')));
        expect(wrong1.text, isNot(contains(content)));
        final nonce2 = _extractNonce(wrong1.text);
        expect(nonce2, isNotNull);
        expect(nonce2, isNot(nonce));
        final wrong2 = await h.postForm(
          link.token,
          body: _formBody(password: 'WrongPass2', nonce: nonce2),
        );
        expect(wrong2.statusCode, 401);
        final afterWrong = (await h.share.list()).firstWhere(
          (item) => item.id == link.id,
        );
        expect(afterWrong.failedUnlockCount, 2);
        expect(afterWrong.unlockCount, 0);
        expect(afterWrong.accessLog.map((e) => e.event).toList(), <String>[
          ShareLinkAccessEvent.denied,
          ShareLinkAccessEvent.denied,
        ]);
        expect(afterWrong.accessLog.last.ip, '127.0.0.1');

        // Верный пароль → 303, серверная сессия и cookie.
        final nonce3 = _extractNonce(wrong2.text)!;
        final unlocked = await h.postForm(
          link.token,
          body: _formBody(password: password, nonce: nonce3),
        );
        expect(unlocked.statusCode, 303);
        expect(unlocked.header('location'), '/s/${link.token}');
        final setCookie = unlocked.header('set-cookie') ?? '';
        expect(setCookie, contains('lansync_share='));
        expect(setCookie, contains('Path=/s/${link.token}'));
        expect(setCookie, contains('HttpOnly'));
        expect(setCookie, contains('SameSite=Strict'));
        expect(setCookie, contains('Max-Age=300'));
        expect(setCookie, isNot(contains('Secure')));
        expect(setCookie, isNot(contains('lansync_token')));
        final sessionCookie = _extractCookiePair(setCookie, 'lansync_share');
        final secret = sessionCookie.substring('lansync_share='.length);
        expect(secret, isNot(password));
        expect(secret, isNot(h.token));
        expect(secret, hasLength(64));

        final afterUnlock = (await h.share.list()).firstWhere(
          (item) => item.id == link.id,
        );
        expect(afterUnlock.unlockCount, 1);
        expect(afterUnlock.failedUnlockCount, 0);
        expect(afterUnlock.lastAccessAt, h.clock.now);
        expect(afterUnlock.lastAccessIp, '127.0.0.1');
        expect(afterUnlock.accessLog.last.event, ShareLinkAccessEvent.unlocked);

        // В KV и логах нет открытого пароля и секрета cookie.
        final rawKv = (await h.db.getKv(KvKeys.shareLinks)) ?? '';
        expect(rawKv, isNot(contains(password)));
        expect(rawKv, isNot(contains(content)));
        expect(rawKv, isNot(contains(secret)));
        final logs = await h.db.getLogs();
        final logText = logs
            .map((log) => '${log.fileName} ${log.message}')
            .join('\n');
        expect(logText, isNot(contains(password)));
        expect(logText, isNot(contains(secret)));

        // HEAD с сессией: метаданные без тела и без списания лимита.
        final headWithSession = await h.request(
          'HEAD',
          path,
          cookie: sessionCookie,
        );
        expect(headWithSession.statusCode, 200);
        expect(headWithSession.bytes, isEmpty);
        expect(
          headWithSession.header('content-length'),
          '${utf8.encode(content).length}',
        );
        expect(
          headWithSession.header('content-disposition'),
          contains('attachment'),
        );
        expect(headWithSession.header('accept-ranges'), 'bytes');
        var current = (await h.share.list()).firstWhere(
          (item) => item.id == link.id,
        );
        expect(current.downloadCount, 0);

        // GET с валидной сессией отдаёт файл.
        final download = await h.request('GET', path, cookie: sessionCookie);
        expect(download.statusCode, 200);
        expect(download.text, content);
        expect(download.header('content-type'), 'application/octet-stream');
        expect(download.header('accept-ranges'), 'bytes');
        expect(download.header('cache-control'), 'no-store');
        expect(download.header('content-disposition'), contains('attachment'));
        current = (await h.share.list()).firstWhere(
          (item) => item.id == link.id,
        );
        expect(current.downloadCount, 1);

        // Чужая/поддельная cookie не открывает файл.
        final secondCreated = await h.web.createShareLink(
          relativePath: entry.relativePath,
          category: entry.category,
          ttl: const Duration(hours: 1),
          password: 'SecondPass9',
          sessionTtlMinutes: 5,
        );
        final page2 = await h.request('GET', 's/${secondCreated.link.token}');
        final nonceSecond = _extractNonce(page2.text)!;
        final unlocked2 = await h.postForm(
          secondCreated.link.token,
          body: _formBody(password: 'SecondPass9', nonce: nonceSecond),
        );
        expect(unlocked2.statusCode, 303);
        final cookie2 = _extractCookiePair(
          unlocked2.header('set-cookie') ?? '',
          'lansync_share',
        );
        final foreign = await h.request('GET', path, cookie: cookie2);
        expect(foreign.statusCode, 200);
        expect(foreign.header('content-type'), contains('text/html'));
        expect(foreign.text, isNot(contains(content)));
        final flippedLast = secret.endsWith('0') ? '1' : '0';
        final tampered = await h.request(
          'GET',
          path,
          cookie: 'lansync_share=${secret.substring(0, 63)}$flippedLast',
        );
        expect(tampered.statusCode, 200);
        expect(tampered.header('content-type'), contains('text/html'));
        final wrongName = await h.request(
          'GET',
          path,
          cookie: 'lansync_token=${h.token}',
        );
        expect(wrongName.header('content-type'), contains('text/html'));

        // Истечение сессии (5 минут) → снова страница разблокировки.
        h.advance(const Duration(minutes: 5, seconds: 1));
        final expiredSession = await h.request(
          'GET',
          path,
          cookie: sessionCookie,
        );
        expect(expiredSession.statusCode, 200);
        expect(expiredSession.header('content-type'), contains('text/html'));
        expect(expiredSession.text, isNot(contains(content)));

        // Сессия 0 минут = до конца ссылки.
        final longSession = await h.web.createShareLink(
          relativePath: entry.relativePath,
          category: entry.category,
          ttl: const Duration(minutes: 30),
          password: password,
          sessionTtlMinutes: 0,
        );
        final longPage = await h.request('GET', 's/${longSession.link.token}');
        final longNonce = _extractNonce(longPage.text)!;
        final longUnlocked = await h.postForm(
          longSession.link.token,
          body: _formBody(password: password, nonce: longNonce),
        );
        expect(longUnlocked.statusCode, 303);
        expect(longUnlocked.header('set-cookie'), contains('Max-Age=1800'));

        // Отзыв: 410, cookie больше не работает.
        await h.web.revokeShareLink(link.id);
        final revoked = await h.request('GET', path, cookie: sessionCookie);
        expect(revoked.statusCode, 410);
        expect(revoked.text, contains('отозвана'));
      } finally {
        await h.close();
      }
    });

    test('rate-limit per-(link, IP): 5/мин, блокировка 10 ошибок, другие ссылки и QR', () async {
      final h = await _createHarness();
      try {
        final entry = await _addFile(h);
        final linkA = await h.web.createShareLink(
          relativePath: entry.relativePath,
          category: entry.category,
          ttl: const Duration(hours: 1),
          password: 'PassLinkA1',
        );
        final linkB = await h.web.createShareLink(
          relativePath: entry.relativePath,
          category: entry.category,
          ttl: const Duration(hours: 1),
          password: 'PassLinkB2',
        );
        final linkC = await h.web.createShareLink(
          relativePath: entry.relativePath,
          category: entry.category,
          ttl: const Duration(hours: 1),
          password: 'PassLinkC3',
        );

        for (var i = 0; i < 5; i++) {
          final wrongNonce = await _freshNonce(h, linkA.link.token);
          final wrong = await h.postForm(
            linkA.link.token,
            body: _formBody(password: 'WrongPass1', nonce: wrongNonce),
          );
          expect(wrong.statusCode, 401);
        }
        var storedA = (await h.share.list(includeInactive: true))
            .firstWhere((item) => item.id == linkA.link.id);
        expect(storedA.failedUnlockCount, 5);
        // 6-я попытка в ту же минуту — 429 по окну 5/мин, без verify.
        final limitedWindow = await h.postForm(
          linkA.link.token,
          body: _formBody(
            password: 'WrongPass1',
            nonce: await _freshNonce(h, linkA.link.token),
          ),
        );
        expect(limitedWindow.statusCode, 429);
        final retryWindow = int.parse(
          limitedWindow.header('retry-after') ?? '0',
        );
        expect(retryWindow, inInclusiveRange(1, 60));
        expect(limitedWindow.text, contains('Слишком много'));
        storedA = (await h.share.list(includeInactive: true))
            .firstWhere((item) => item.id == linkA.link.id);
        expect(storedA.failedUnlockCount, 5);

        // Следующая минута: ещё 5 ошибок → 10 подряд → временная блокировка.
        h.advance(const Duration(seconds: 61));
        for (var i = 0; i < 5; i++) {
          final wrongNonce = await _freshNonce(h, linkA.link.token);
          final wrong = await h.postForm(
            linkA.link.token,
            body: _formBody(password: 'WrongPass1', nonce: wrongNonce),
          );
          expect(wrong.statusCode, 401);
        }
        storedA = (await h.share.list(includeInactive: true))
            .firstWhere((item) => item.id == linkA.link.id);
        expect(storedA.failedUnlockCount, 10);
        expect(storedA.accessLog.last.event, ShareLinkAccessEvent.locked);
        expect(storedA.accessLog.last.ip, '127.0.0.1');
        expect(storedA.revoked, isFalse);
        expect(storedA.isActive(h.clock.now), isTrue);

        // Даже верный пароль во время блокировки → 429, счётчик не растёт.
        final lockedAttempt = await h.postForm(
          linkA.link.token,
          body: _formBody(
            password: 'PassLinkA1',
            nonce: await _freshNonce(h, linkA.link.token),
          ),
        );
        expect(lockedAttempt.statusCode, 429);
        expect(
          int.parse(lockedAttempt.header('retry-after') ?? '0'),
          inInclusiveRange(290, 300),
        );
        storedA = (await h.share.list(includeInactive: true))
            .firstWhere((item) => item.id == linkA.link.id);
        expect(storedA.failedUnlockCount, 10);
        expect(storedA.unlockCount, 0);

        // API кабинета показывает locked=true по текущему времени.
        final apiBefore = await h.request(
          'GET',
          'api/share-links',
          token: h.token,
        );
        expect(apiBefore.statusCode, 200);
        final apiLinksBefore =
            (await _json(apiBefore))['links'] as List<dynamic>;
        final apiA = apiLinksBefore
            .map((item) => Map<String, dynamic>.from(item as Map))
            .firstWhere((item) => item['id'] == linkA.link.id);
        expect(apiA['locked'], isTrue);
        expect(apiA['failedUnlockCount'], 10);
        expect(apiA['hasPassword'], isTrue);

        // Другая ссылка не заблокирована и открывается.
        final nonceB = await _freshNonce(h, linkB.link.token);
        final unlockedB = await h.postForm(
          linkB.link.token,
          body: _formBody(password: 'PassLinkB2', nonce: nonceB),
        );
        expect(unlockedB.statusCode, 303);
        expect(unlockedB.header('location'), '/s/${linkB.link.token}');
        final storedB = (await h.share.list(includeInactive: true))
            .firstWhere((item) => item.id == linkB.link.id);
        expect(storedB.unlockCount, 1);
        expect(storedB.failedUnlockCount, 0);
        // Блокировка A сохраняется после успеха на B.
        final stillLocked = await h.postForm(
          linkA.link.token,
          body: _formBody(
            password: 'PassLinkA1',
            nonce: await _freshNonce(h, linkA.link.token),
          ),
        );
        expect(stillLocked.statusCode, 429);

        // Третья ссылка тоже не блокируется (нормальная ошибка → 401).
        final nonceC = await _freshNonce(h, linkC.link.token);
        final wrongC = await h.postForm(
          linkC.link.token,
          body: _formBody(password: 'WrongPassC', nonce: nonceC),
        );
        expect(wrongC.statusCode, 401);
        final storedC = (await h.share.list(includeInactive: true))
            .firstWhere((item) => item.id == linkC.link.id);
        expect(storedC.failedUnlockCount, 1);

        // QR-вход продолжает работать, пока ссылка A заблокирована.
        final qr = await h.web.createQrLogin();
        final qrPath = Uri.parse(qr.primaryUrl).path;
        expect(qrPath, startsWith('/qr/'));
        final qrResponse = await h.request(
          'GET',
          qrPath.substring(1),
          followRedirects: false,
        );
        expect(qrResponse.statusCode, 303);
        expect(qrResponse.header('set-cookie'), contains('lansync_token='));

        // Через 5 минут блокировка снимается, успех сбрасывает счётчики.
        h.advance(const Duration(minutes: 5, seconds: 1));
        final freshNonceA = await _freshNonce(h, linkA.link.token);
        final unlockedA = await h.postForm(
          linkA.link.token,
          body: _formBody(password: 'PassLinkA1', nonce: freshNonceA),
        );
        expect(unlockedA.statusCode, 303);
        storedA = (await h.share.list(includeInactive: true))
            .firstWhere((item) => item.id == linkA.link.id);
        expect(storedA.unlockCount, 1);
        expect(storedA.failedUnlockCount, 0);
        expect(storedA.accessLog.last.event, ShareLinkAccessEvent.unlocked);
        final apiAfter = await h.request(
          'GET',
          'api/share-links',
          token: h.token,
        );
        final apiLinksAfter = (await _json(apiAfter))['links'] as List<dynamic>;
        final apiAAfter = apiLinksAfter
            .map((item) => Map<String, dynamic>.from(item as Map))
            .firstWhere((item) => item['id'] == linkA.link.id);
        expect(apiAAfter['locked'], isFalse);
      } finally {
        await h.close();
      }
    });

    test(
      'глобальный лимит 8 неверных попыток в минуту и сброс по времени',
      () async {
        final h = await _createHarness();
        try {
          final entry = await _addFile(h);
          final linkD = await h.web.createShareLink(
            relativePath: entry.relativePath,
            category: entry.category,
            ttl: const Duration(hours: 1),
            password: 'PassLinkD4',
          );
          final linkE = await h.web.createShareLink(
            relativePath: entry.relativePath,
            category: entry.category,
            ttl: const Duration(hours: 1),
            password: 'PassLinkE5',
          );
          for (var i = 0; i < 4; i++) {
            expect(
              (await h.postForm(
                linkD.link.token,
                body: _formBody(
                  password: 'WrongPassD',
                  nonce: await _freshNonce(h, linkD.link.token),
                ),
              )).statusCode,
              401,
            );
          }
          for (var i = 0; i < 4; i++) {
            expect(
              (await h.postForm(
                linkE.link.token,
                body: _formBody(
                  password: 'WrongPassE',
                  nonce: await _freshNonce(h, linkE.link.token),
                ),
              )).statusCode,
              401,
            );
          }
          // 8 ошибок за минуту → глобальный 429 даже для верного пароля.
          final globalLimited = await h.postForm(
            linkE.link.token,
            body: _formBody(password: 'PassLinkE5', nonce: '0' * 32),
          );
          expect(globalLimited.statusCode, 429);
          expect(globalLimited.header('retry-after'), '60');
          final storedE = (await h.share.list(includeInactive: true))
              .firstWhere((item) => item.id == linkE.link.id);
          expect(storedE.failedUnlockCount, 4);
          expect(storedE.unlockCount, 0);
          h.advance(const Duration(seconds: 61));
          final afterWindow = await h.postForm(
            linkE.link.token,
            body: _formBody(
              password: 'PassLinkE5',
              nonce: await _freshNonce(h, linkE.link.token),
            ),
          );
          expect(afterWindow.statusCode, 303);
        } finally {
          await h.close();
        }
      },
    );

    test(
      'nonce одноразовый при ошибке/несовпадении и лимит nonce per-link',
      () async {
        final h = await _createHarness();
        try {
          final entry = await _addFile(h);
          final linkA = await h.web.createShareLink(
            relativePath: entry.relativePath,
            category: entry.category,
            ttl: const Duration(hours: 1),
            password: 'NoncePassA1',
          );
          final linkB = await h.web.createShareLink(
            relativePath: entry.relativePath,
            category: entry.category,
            ttl: const Duration(hours: 1),
            password: 'NoncePassB2',
          );

          // Неверный пароль расходует nonce: повтор того же nonce → 403.
          final nonceA1 = await _freshNonce(h, linkA.link.token);
          final wrong = await h.postForm(
            linkA.link.token,
            body: _formBody(password: 'WrongPassA', nonce: nonceA1),
          );
          expect(wrong.statusCode, 401);
          final replayAfterWrong = await h.postForm(
            linkA.link.token,
            body: _formBody(password: 'NoncePassA1', nonce: nonceA1),
          );
          expect(replayAfterWrong.statusCode, 403);
          expect(replayAfterWrong.text, contains('Форма устарела'));
          var storedA = (await h.share.list(includeInactive: true))
              .firstWhere((item) => item.id == linkA.link.id);
          expect(storedA.failedUnlockCount, 1);
          expect(storedA.unlockCount, 0);

          // nonce A, использованный с токеном чужой ссылки (несовпадение),
          // тоже удаляется и не работает повторно на своей ссылке.
          final nonceA2 = await _freshNonce(h, linkA.link.token);
          final mismatch = await h.postForm(
            linkB.link.token,
            body: _formBody(password: 'NoncePassB2', nonce: nonceA2),
          );
          expect(mismatch.statusCode, 403);
          final replayAfterMismatch = await h.postForm(
            linkA.link.token,
            body: _formBody(password: 'NoncePassA1', nonce: nonceA2),
          );
          expect(replayAfterMismatch.statusCode, 403);

          // Выдача множества nonce для A вытесняет только старые nonce A и
          // не затрагивает nonce другой ссылки B.
          final nonceB = await _freshNonce(h, linkB.link.token);
          final firstOfMany = await _freshNonce(h, linkA.link.token);
          for (
            var i = 0;
            i < WebAccessService.maxUnlockNoncesPerLink + 2;
            i++
          ) {
            await _freshNonce(h, linkA.link.token);
          }
          final evictedA = await h.postForm(
            linkA.link.token,
            body: _formBody(password: 'NoncePassA1', nonce: firstOfMany),
          );
          expect(evictedA.statusCode, 403);
          final unlockedB = await h.postForm(
            linkB.link.token,
            body: _formBody(password: 'NoncePassB2', nonce: nonceB),
          );
          expect(unlockedB.statusCode, 303);
          final freshA = await _freshNonce(h, linkA.link.token);
          final unlockedA = await h.postForm(
            linkA.link.token,
            body: _formBody(password: 'NoncePassA1', nonce: freshA),
          );
          expect(unlockedA.statusCode, 303);
          storedA = (await h.share.list(includeInactive: true))
              .firstWhere((item) => item.id == linkA.link.id);
          expect(storedA.unlockCount, 1);
        } finally {
          await h.close();
        }
      },
    );

    test(
      'успешная разблокировка сбрасывает общий IP-лимит неверных попыток',
      () async {
        final h = await _createHarness();
        try {
          final entry = await _addFile(h);
          final linkA = await h.web.createShareLink(
            relativePath: entry.relativePath,
            category: entry.category,
            ttl: const Duration(hours: 1),
            password: 'ResetPassA1',
          );
          final linkB = await h.web.createShareLink(
            relativePath: entry.relativePath,
            category: entry.category,
            ttl: const Duration(hours: 1),
            password: 'ResetPassB2',
          );
          final linkC = await h.web.createShareLink(
            relativePath: entry.relativePath,
            category: entry.category,
            ttl: const Duration(hours: 1),
            password: 'ResetPassC3',
          );
          for (var i = 0; i < 4; i++) {
            final nonce = await _freshNonce(h, linkA.link.token);
            final wrong = await h.postForm(
              linkA.link.token,
              body: _formBody(password: 'WrongPassA', nonce: nonce),
            );
            expect(wrong.statusCode, 401);
          }
          // Успех на другой ссылке сбрасывает глобальный счётчик IP (как QR).
          final nonceB = await _freshNonce(h, linkB.link.token);
          final unlockedB = await h.postForm(
            linkB.link.token,
            body: _formBody(password: 'ResetPassB2', nonce: nonceB),
          );
          expect(unlockedB.statusCode, 303);
          // 5 новых ошибок на C должны быть 401, а не 429 (иначе старые 4+4
          // уже превысили бы глобальный порог 8).
          for (var i = 0; i < 5; i++) {
            final nonce = await _freshNonce(h, linkC.link.token);
            final wrong = await h.postForm(
              linkC.link.token,
              body: _formBody(password: 'WrongPassC', nonce: nonce),
            );
            expect(wrong.statusCode, 401, reason: 'attempt ${i + 1}');
          }
          final storedC = (await h.share.list(includeInactive: true))
              .firstWhere((item) => item.id == linkC.link.id);
          expect(storedC.failedUnlockCount, 5);
        } finally {
          await h.close();
        }
      },
    );
  });

  group('Share Links 2.0 HTTP: Range, лимит, корень, отзыв и истечение', () {
    test('Range 206/416, HEAD, учёт лимита и продолжение диапазона', () async {
      final h = await _createHarness(persistent: false);
      try {
        const content = '0123456789abcdefghijklmnopqrstuvwxyz';
        final contentBytes = utf8.encode(content);
        expect(contentBytes.length, 36);
        final entry = await _addFile(h, bytes: contentBytes);
        final created = await h.web.createShareLink(
          relativePath: entry.relativePath,
          category: entry.category,
          ttl: const Duration(hours: 1),
        );
        final path = 's/${created.link.token}';

        final head = await h.request('HEAD', path);
        expect(head.statusCode, 200);
        expect(head.bytes, isEmpty);
        expect(head.header('accept-ranges'), 'bytes');
        expect(head.header('content-length'), '36');
        expect(head.header('content-disposition'), contains('attachment'));
        var stored = (await h.share.list()).firstWhere(
          (item) => item.id == created.link.id,
        );
        expect(stored.downloadCount, 0);

        final first = await h.request(
          'GET',
          path,
          headers: const <String, String>{'range': 'bytes=0-9'},
        );
        expect(first.statusCode, 206);
        expect(first.text, '0123456789');
        expect(first.header('content-range'), 'bytes 0-9/36');
        expect(first.header('content-length'), '10');
        expect(first.header('accept-ranges'), 'bytes');
        stored = (await h.share.list()).firstWhere(
          (item) => item.id == created.link.id,
        );
        expect(stored.downloadCount, 1);
        expect(stored.lastAccessIp, '127.0.0.1');

        final second = await h.request(
          'GET',
          path,
          headers: const <String, String>{'range': 'bytes=10-19'},
        );
        expect(second.statusCode, 206);
        expect(second.text, 'abcdefghij');
        expect(second.header('content-range'), 'bytes 10-19/36');
        expect(second.header('content-length'), '10');
        stored = (await h.share.list()).firstWhere(
          (item) => item.id == created.link.id,
        );
        expect(stored.downloadCount, 1);

        final suffix = await h.request(
          'GET',
          path,
          headers: const <String, String>{'range': 'bytes=-5'},
        );
        expect(suffix.statusCode, 206);
        expect(suffix.text, 'vwxyz');
        expect(suffix.header('content-range'), 'bytes 31-35/36');
        expect(suffix.header('content-length'), '5');
        stored = (await h.share.list()).firstWhere(
          (item) => item.id == created.link.id,
        );
        expect(stored.downloadCount, 1);

        final clampEnd = await h.request(
          'GET',
          path,
          headers: const <String, String>{'range': 'bytes=30-100'},
        );
        expect(clampEnd.statusCode, 206);
        expect(clampEnd.text, 'uvwxyz');
        expect(clampEnd.header('content-range'), 'bytes 30-35/36');
        stored = (await h.share.list()).firstWhere(
          (item) => item.id == created.link.id,
        );
        expect(stored.downloadCount, 1);

        for (final badRange in const <String>[
          'bytes=36-40',
          'bytes=10-5',
          'bytes=0-1,3-4',
          'items=0-1',
          'bytes=abc',
          'bytes=-0',
        ]) {
          final invalid = await h.request(
            'GET',
            path,
            headers: <String, String>{'range': badRange},
          );
          expect(invalid.statusCode, 416, reason: badRange);
          expect(invalid.header('content-range'), 'bytes */36');
          expect(invalid.header('accept-ranges'), 'bytes');
        }
        stored = (await h.share.list()).firstWhere(
          (item) => item.id == created.link.id,
        );
        expect(stored.downloadCount, 1);

        final full = await h.request('GET', path);
        expect(full.statusCode, 200);
        expect(full.text, content);
        stored = (await h.share.list()).firstWhere(
          (item) => item.id == created.link.id,
        );
        expect(stored.downloadCount, 2);
        final headWithRange = await h.request(
          'HEAD',
          path,
          headers: const <String, String>{'range': 'bytes=0-1'},
        );
        expect(headWithRange.statusCode, 206);
        expect(headWithRange.bytes, isEmpty);
        expect(headWithRange.header('content-range'), 'bytes 0-1/36');
        expect(headWithRange.header('content-length'), '2');
        expect(headWithRange.header('accept-ranges'), 'bytes');
        stored = (await h.share.list()).firstWhere(
          (item) => item.id == created.link.id,
        );
        expect(stored.downloadCount, 2);
        final headBadRange = await h.request(
          'HEAD',
          path,
          headers: const <String, String>{'range': 'bytes=99-100'},
        );
        expect(headBadRange.statusCode, 416);
        expect(headBadRange.header('content-range'), 'bytes */36');
        expect(headBadRange.bytes, isEmpty);

        // Лимит 1: первый Range с start=0 тратит скачивание, продолжение
        // диапазона с тем же IP не тратит, полный GET → 410.
        final limited = await h.web.createShareLink(
          relativePath: entry.relativePath,
          category: entry.category,
          ttl: const Duration(hours: 1),
          maxDownloads: 1,
        );
        final limitedPath = 's/${limited.link.token}';
        final limitedHead = await h.request('HEAD', limitedPath);
        expect(limitedHead.statusCode, 200);
        var limitedStored = (await h.share.list()).firstWhere(
          (item) => item.id == limited.link.id,
        );
        expect(limitedStored.downloadCount, 0);
        final chunk1 = await h.request(
          'GET',
          limitedPath,
          headers: const <String, String>{'range': 'bytes=0-9'},
        );
        expect(chunk1.statusCode, 206);
        expect(chunk1.text, '0123456789');
        limitedStored = (await h.share.list(includeInactive: true))
            .firstWhere((item) => item.id == limited.link.id);
        expect(limitedStored.downloadCount, 1);
        expect(limitedStored.revoked, isFalse);
        expect(limitedStored.revokedReason, ShareLinkRevokeReason.limit);
        expect(limitedStored.revokedAt, h.clock.now);
        expect(limitedStored.isActive(h.clock.now), isFalse);
        final chunk2 = await h.request(
          'GET',
          limitedPath,
          headers: const <String, String>{'range': 'bytes=10-19'},
        );
        expect(chunk2.statusCode, 206);
        expect(chunk2.text, 'abcdefghij');
        limitedStored = (await h.share.list(includeInactive: true))
            .firstWhere((item) => item.id == limited.link.id);
        expect(limitedStored.downloadCount, 1);
        final exhausted = await h.request('GET', limitedPath);
        expect(exhausted.statusCode, 410);
        expect(exhausted.text, contains('Лимит скачиваний'));
        // После 410 продолжение сброшено.
        final afterExhausted = await h.request(
          'GET',
          limitedPath,
          headers: const <String, String>{'range': 'bytes=20-29'},
        );
        expect(afterExhausted.statusCode, 410);

        // Продолжение диапазона живёт ограниченное время (10 минут).
        final limited2 = await h.web.createShareLink(
          relativePath: entry.relativePath,
          category: entry.category,
          ttl: const Duration(hours: 1),
          maxDownloads: 1,
        );
        final limited2Path = 's/${limited2.link.token}';
        final chunk21 = await h.request(
          'GET',
          limited2Path,
          headers: const <String, String>{'range': 'bytes=0-4'},
        );
        expect(chunk21.statusCode, 206);
        expect(chunk21.text, '01234');
        h.advance(const Duration(minutes: 10, seconds: 1));
        final chunk22 = await h.request(
          'GET',
          limited2Path,
          headers: const <String, String>{'range': 'bytes=5-9'},
        );
        expect(chunk22.statusCode, 410);

        // Защищённая паролем ссылка: Range после разблокировки.
        final protected = await h.web.createShareLink(
          relativePath: entry.relativePath,
          category: entry.category,
          ttl: const Duration(hours: 1),
          password: 'RangePass1',
          sessionTtlMinutes: 10,
        );
        final protectedPath = 's/${protected.link.token}';
        final protectedPage = await h.request('GET', protectedPath);
        expect(protectedPage.statusCode, 200);
        expect(protectedPage.text, contains('Ссылка защищена паролем'));
        final protectedNonce = _extractNonce(protectedPage.text)!;
        final protectedUnlock = await h.postForm(
          protected.link.token,
          body: _formBody(password: 'RangePass1', nonce: protectedNonce),
        );
        expect(protectedUnlock.statusCode, 303);
        final protectedCookie = _extractCookiePair(
          protectedUnlock.header('set-cookie') ?? '',
          'lansync_share',
        );
        final protectedRange = await h.request(
          'GET',
          protectedPath,
          cookie: protectedCookie,
          headers: const <String, String>{'range': 'bytes=0-4'},
        );
        expect(protectedRange.statusCode, 206);
        expect(protectedRange.text, '01234');
        final protectedHead = await h.request(
          'HEAD',
          protectedPath,
          cookie: protectedCookie,
        );
        expect(protectedHead.statusCode, 200);
        expect(protectedHead.header('content-length'), '36');

        // Отзыв инвалидирует сессию.
        await h.web.revokeShareLink(protected.link.id);
        final afterRevoke = await h.request(
          'GET',
          protectedPath,
          cookie: protectedCookie,
        );
        expect(afterRevoke.statusCode, 410);
        expect(afterRevoke.text, contains('отозвана'));

        // Истечение: 410 и причина expired в модели.
        final expiring = await h.share.create(
          relativePath: entry.relativePath,
          category: entry.category,
          ttl: const Duration(minutes: 1),
        );
        h.advance(const Duration(minutes: 1, seconds: 1));
        final expiredResp = await h.request('GET', 's/${expiring.token}');
        expect(expiredResp.statusCode, 410);
        expect(expiredResp.text, contains('истекла'));
        final expiredStored = (await h.share.list(includeInactive: true))
            .firstWhere((item) => item.id == expiring.id);
        expect(expiredStored.revoked, isFalse);
        expect(expiredStored.revokedReason, ShareLinkRevokeReason.expired);
        expect(expiredStored.revokedAt, expiring.expiresAt);
      } finally {
        await h.close();
      }
    });

    test('Range-обход закрыт: start>0 и суффикс списывают лимит, continuation только у первого GET', () async {
      final h = await _createHarness(persistent: false);
      try {
        const content = '0123456789abcdefghijklmnopqrstuvwxyz';
        final contentBytes = utf8.encode(content);
        final entry = await _addFile(h, bytes: contentBytes);

        // 1) maxDownloads:1, Range bytes=1- без продолжения списывает
        // лимит и отдаёт range; повтор уже 410 (не бесплатный контент).
        final skipStart = await h.web.createShareLink(
          relativePath: entry.relativePath,
          category: entry.category,
          ttl: const Duration(hours: 1),
          maxDownloads: 1,
        );
        final skipPath = 's/${skipStart.link.token}';
        final firstSkip = await h.request(
          'GET',
          skipPath,
          headers: const <String, String>{'range': 'bytes=1-'},
        );
        expect(firstSkip.statusCode, 206);
        expect(firstSkip.text, content.substring(1));
        expect(firstSkip.header('content-range'), 'bytes 1-35/36');
        var stored = (await h.share.list(includeInactive: true))
            .firstWhere((item) => item.id == skipStart.link.id);
        expect(stored.downloadCount, 1);
        expect(stored.revokedReason, ShareLinkRevokeReason.limit);
        final secondSkip = await h.request(
          'GET',
          skipPath,
          headers: const <String, String>{'range': 'bytes=1-'},
        );
        expect(secondSkip.statusCode, 410);
        expect(secondSkip.text, contains('Лимит скачиваний'));
        expect(secondSkip.text, isNot(contains(content)));
        expect((await h.request('GET', skipPath)).statusCode, 410);

        // 2) Суффиксный bytes=-N на новой ссылке тоже списывает лимит.
        final suffixLink = await h.web.createShareLink(
          relativePath: entry.relativePath,
          category: entry.category,
          ttl: const Duration(hours: 1),
          maxDownloads: 1,
        );
        final suffixPath = 's/${suffixLink.link.token}';
        final suffix = await h.request(
          'GET',
          suffixPath,
          headers: const <String, String>{'range': 'bytes=-5'},
        );
        expect(suffix.statusCode, 206);
        expect(suffix.text, 'vwxyz');
        stored = (await h.share.list(includeInactive: true))
            .firstWhere((item) => item.id == suffixLink.link.id);
        expect(stored.downloadCount, 1);
        final suffixAgain = await h.request(
          'GET',
          suffixPath,
          headers: const <String, String>{'range': 'bytes=-5'},
        );
        expect(suffixAgain.statusCode, 410);
        expect(suffixAgain.text, isNot(contains('vwxyz')));

        // 3) bytes=0-0 списывает 1; bytes=1- разрешён как continuation
        // того же скачивания; полный GET при исчерпанном лимите — 410 и
        // сбрасывает continuation.
        final contLink = await h.web.createShareLink(
          relativePath: entry.relativePath,
          category: entry.category,
          ttl: const Duration(hours: 1),
          maxDownloads: 1,
        );
        final contPath = 's/${contLink.link.token}';
        final zero = await h.request(
          'GET',
          contPath,
          headers: const <String, String>{'range': 'bytes=0-0'},
        );
        expect(zero.statusCode, 206);
        expect(zero.text, '0');
        stored = (await h.share.list(includeInactive: true))
            .firstWhere((item) => item.id == contLink.link.id);
        expect(stored.downloadCount, 1);
        final rest = await h.request(
          'GET',
          contPath,
          headers: const <String, String>{'range': 'bytes=1-'},
        );
        expect(rest.statusCode, 206);
        expect(rest.text, content.substring(1));
        stored = (await h.share.list(includeInactive: true))
            .firstWhere((item) => item.id == contLink.link.id);
        expect(stored.downloadCount, 1);
        final exhausted = await h.request('GET', contPath);
        expect(exhausted.statusCode, 410);
        expect(exhausted.text, contains('Лимит скачиваний'));
        final afterExhausted = await h.request(
          'GET',
          contPath,
          headers: const <String, String>{'range': 'bytes=1-'},
        );
        expect(afterExhausted.statusCode, 410);
      } finally {
        await h.close();
      }
    });

    test(
      'Range переполнение: огромный суффикс и end клампятся без 416',
      () async {
        final h = await _createHarness(persistent: false);
        try {
          const content = '0123456789abcdefghijklmnopqrstuvwxyz';
          final contentBytes = utf8.encode(content);
          final entry = await _addFile(h, bytes: contentBytes);
          final created = await h.web.createShareLink(
            relativePath: entry.relativePath,
            category: entry.category,
            ttl: const Duration(hours: 1),
          );
          final path = 's/${created.link.token}';

          final hugeSuffix = await h.request(
            'GET',
            path,
            headers: const <String, String>{
              'range': 'bytes=-999999999999999999999999',
            },
          );
          expect(hugeSuffix.statusCode, 206);
          expect(hugeSuffix.text, content);
          expect(hugeSuffix.header('content-range'), 'bytes 0-35/36');
          expect(hugeSuffix.header('content-length'), '36');
          var stored = (await h.share.list()).firstWhere(
            (item) => item.id == created.link.id,
          );
          expect(stored.downloadCount, 1);

          final hugeEnd = await h.request(
            'GET',
            path,
            headers: const <String, String>{
              'range': 'bytes=0-999999999999999999999999',
            },
          );
          expect(hugeEnd.statusCode, 206);
          expect(hugeEnd.text, content);
          expect(hugeEnd.header('content-range'), 'bytes 0-35/36');
          expect(hugeEnd.header('content-length'), '36');
          stored = (await h.share.list()).firstWhere(
            (item) => item.id == created.link.id,
          );
          expect(stored.downloadCount, 2);

          final hugeStart = await h.request(
            'GET',
            path,
            headers: const <String, String>{
              'range': 'bytes=999999999999999999999999-',
            },
          );
          expect(hugeStart.statusCode, 416);
          expect(hugeStart.header('content-range'), 'bytes */36');
          for (final badRange in const <String>[
            'bytes=abc',
            'bytes=10-5',
            'bytes=0-1,3-4',
          ]) {
            final invalid = await h.request(
              'GET',
              path,
              headers: <String, String>{'range': badRange},
            );
            expect(invalid.statusCode, 416, reason: badRange);
          }
          stored = (await h.share.list()).firstWhere(
            (item) => item.id == created.link.id,
          );
          expect(stored.downloadCount, 2);
        } finally {
          await h.close();
        }
      },
    );

    test('парольная ссылка: continuation привязан к сессии, лимит не уничтожает сессию', () async {
      final h = await _createHarness();
      try {
        const content = '0123456789abcdefghijklmnopqrstuvwxyz';
        const password = 'RangePass1';
        final entry = await _addFile(h, bytes: utf8.encode(content));
        final created = await h.web.createShareLink(
          relativePath: entry.relativePath,
          category: entry.category,
          ttl: const Duration(hours: 1),
          maxDownloads: 1,
          password: password,
          sessionTtlMinutes: 10,
        );
        final link = created.link;
        final path = 's/${link.token}';
        final page = await h.request('GET', path);
        expect(page.statusCode, 200);
        final nonce = _extractNonce(page.text)!;
        final unlocked = await h.postForm(
          link.token,
          body: _formBody(password: password, nonce: nonce),
        );
        expect(unlocked.statusCode, 303);
        final cookie = _extractCookiePair(
          unlocked.header('set-cookie') ?? '',
          'lansync_share',
        );

        // Range 0-9 с валидной сессией: списывает 1, лимит исчерпан,
        // continuation создан и привязан к сессии.
        final first = await h.request(
          'GET',
          path,
          cookie: cookie,
          headers: const <String, String>{'range': 'bytes=0-9'},
        );
        expect(first.statusCode, 206);
        expect(first.text, '0123456789');
        var stored = (await h.share.list(includeInactive: true))
            .firstWhere((item) => item.id == link.id);
        expect(stored.downloadCount, 1);
        expect(stored.revokedReason, ShareLinkRevokeReason.limit);

        // Range 10- без cookie → страница разблокировки, не 206 и без контента.
        final noCookie = await h.request(
          'GET',
          path,
          headers: const <String, String>{'range': 'bytes=10-19'},
        );
        expect(noCookie.statusCode, isNot(206));
        expect(noCookie.statusCode, 200);
        expect(noCookie.header('content-type'), contains('text/html'));
        expect(noCookie.text, contains('Ссылка защищена паролем'));
        expect(noCookie.text, isNot(contains('abcdefghij')));
        final badCookie = await h.request(
          'GET',
          path,
          cookie: 'lansync_share=${'0' * 64}',
          headers: const <String, String>{'range': 'bytes=10-19'},
        );
        expect(badCookie.statusCode, 200);
        expect(badCookie.header('content-type'), contains('text/html'));
        expect(badCookie.text, isNot(contains('abcdefghij')));

        // С валидной cookie → 206 continuation, лимит не растёт.
        final withCookie = await h.request(
          'GET',
          path,
          cookie: cookie,
          headers: const <String, String>{'range': 'bytes=10-19'},
        );
        expect(withCookie.statusCode, 206);
        expect(withCookie.text, 'abcdefghij');
        stored = (await h.share.list(includeInactive: true))
            .firstWhere((item) => item.id == link.id);
        expect(stored.downloadCount, 1);

        // Сессия жива после лимита: полный GET с cookie получает 410
        // «Лимит скачиваний», а не форму разблокировки.
        final full = await h.request('GET', path, cookie: cookie);
        expect(full.statusCode, 410);
        expect(full.text, contains('Лимит скачиваний'));
        expect(full.text, isNot(contains('Ссылка защищена паролем')));

        // После отзыва ссылки сессия и continuation очищаются → 410.
        await h.web.revokeShareLink(link.id);
        final afterRevoke = await h.request(
          'GET',
          path,
          cookie: cookie,
          headers: const <String, String>{'range': 'bytes=10-19'},
        );
        expect(afterRevoke.statusCode, 410);
        expect(afterRevoke.text, contains('отозвана'));

        // Истечение TTL сессии: continuation привязан к сессии и больше
        // не работает → форма разблокировки вместо 206.
        final sessionExp = await h.web.createShareLink(
          relativePath: entry.relativePath,
          category: entry.category,
          ttl: const Duration(hours: 1),
          maxDownloads: 1,
          password: password,
          sessionTtlMinutes: 5,
        );
        final expPath = 's/${sessionExp.link.token}';
        final expPage = await h.request('GET', expPath);
        final expNonce = _extractNonce(expPage.text)!;
        final expUnlock = await h.postForm(
          sessionExp.link.token,
          body: _formBody(password: password, nonce: expNonce),
        );
        expect(expUnlock.statusCode, 303);
        final expCookie = _extractCookiePair(
          expUnlock.header('set-cookie') ?? '',
          'lansync_share',
        );
        final expFirst = await h.request(
          'GET',
          expPath,
          cookie: expCookie,
          headers: const <String, String>{'range': 'bytes=0-9'},
        );
        expect(expFirst.statusCode, 206);
        h.advance(const Duration(minutes: 5, seconds: 1));
        final expAfter = await h.request(
          'GET',
          expPath,
          cookie: expCookie,
          headers: const <String, String>{'range': 'bytes=10-19'},
        );
        expect(expAfter.statusCode, isNot(206));
        expect(expAfter.statusCode, 200);
        expect(expAfter.header('content-type'), contains('text/html'));
        expect(expAfter.text, contains('Ссылка защищена паролем'));
        expect(expAfter.text, isNot(contains('abcdefghij')));

        // Истечение самой ссылки → 410 даже с cookie.
        final linkExp = await h.web.createShareLink(
          relativePath: entry.relativePath,
          category: entry.category,
          ttl: const Duration(minutes: 1),
          maxDownloads: 1,
          password: password,
          sessionTtlMinutes: 10,
        );
        final linkExpPath = 's/${linkExp.link.token}';
        final linkExpPage = await h.request('GET', linkExpPath);
        final linkExpNonce = _extractNonce(linkExpPage.text)!;
        final linkExpUnlock = await h.postForm(
          linkExp.link.token,
          body: _formBody(password: password, nonce: linkExpNonce),
        );
        expect(linkExpUnlock.statusCode, 303);
        final linkExpCookie = _extractCookiePair(
          linkExpUnlock.header('set-cookie') ?? '',
          'lansync_share',
        );
        final linkExpFirst = await h.request(
          'GET',
          linkExpPath,
          cookie: linkExpCookie,
          headers: const <String, String>{'range': 'bytes=0-9'},
        );
        expect(linkExpFirst.statusCode, 206);
        h.advance(const Duration(minutes: 1, seconds: 1));
        final linkExpAfter = await h.request(
          'GET',
          linkExpPath,
          cookie: linkExpCookie,
          headers: const <String, String>{'range': 'bytes=10-19'},
        );
        expect(linkExpAfter.statusCode, 410);
        expect(linkExpAfter.text, contains('истекла'));
      } finally {
        await h.close();
      }
    });

    test(
      'файл вне настроенного корня не отдаётся по временной ссылке',
      () async {
        final h = await _createHarness(persistent: false, withRoot: true);
        try {
          final outside = await _addFile(
            h,
            relativePath: 'documents/outside.txt',
            bytes: utf8.encode('outside-secret'),
            absolutePath: p.join(h.tempDir.path, 'outside.txt'),
          );
          final link = await h.share.create(
            relativePath: outside.relativePath,
            category: outside.category,
            ttl: const Duration(hours: 1),
          );
          final response = await h.request('GET', 's/${link.token}');
          expect(response.statusCode, 404);
          expect(response.header('content-type'), contains('text/html'));
          expect(response.text, contains('Файл недоступен'));
          expect(response.text, isNot(contains('outside-secret')));
        } finally {
          await h.close();
        }
      },
    );
  });

  group('Share Links 2.0 API кабинета и ассеты', () {
    test('POST/GET share-links: password, sessionTtlMinutes, безопасные поля и журнал', () async {
      final h = await _createHarness();
      try {
        final entry = await _addFile(h);
        final home = await h.request('GET', '', token: h.token);
        expect(home.statusCode, 200);
        expect(home.text, contains('id="share-password"'));
        expect(home.text, contains('type="password"'));
        expect(home.text, contains('autocomplete="new-password"'));
        expect(home.text, contains('id="share-session-ttl"'));
        expect(home.text, contains('id="share-include-inactive"'));
        expect(home.text, contains('field-hint'));
        expect(RegExp(r'<script(?![^>]*\bsrc=)').hasMatch(home.text), isFalse);
        expect(RegExp(r'<style\b').hasMatch(home.text), isFalse);
        expect(home.text, isNot(contains('style=')));
        final js = await h.request('GET', 'app.js');
        expect(js.statusCode, 200);
        expect(js.text, contains('hasPassword'));
        expect(js.text, contains('passwordProtected'));
        expect(js.text, contains('accessLog'));
        expect(js.text, contains('formatRevokeReason'));
        expect(js.text, contains('share-session-ttl'));
        final css = await h.request('GET', 'app.css');
        expect(css.statusCode, 200);
        expect(css.text, contains('.unlock-page'));
        expect(css.text, contains('.badge-lock'));
        expect(css.text, contains('.field-hint'));

        final created = await h.request(
          'POST',
          'api/share-links',
          token: h.token,
          headers: const <String, String>{
            HttpHeaders.contentTypeHeader: 'application/json',
          },
          body: utf8.encode(
            jsonEncode(<String, dynamic>{
              'relativePath': entry.relativePath,
              'category': entry.category,
              'ttlMinutes': 60,
              'maxDownloads': 2,
              'password': 'ApiPass123',
              'sessionTtlMinutes': 10,
            }),
          ),
        );
        expect(created.statusCode, 200);
        final createdJson = await _json(created);
        expect(createdJson['ok'], isTrue);
        expect(createdJson['hasPassword'], isTrue);
        expect(createdJson['passwordProtected'], isTrue);
        expect(createdJson['sessionTtlMinutes'], 10);
        expect(createdJson['locked'], isFalse);
        expect(createdJson['unlockCount'], 0);
        expect(createdJson['failedUnlockCount'], 0);
        expect(createdJson['accessLog'], isEmpty);
        expect(createdJson.containsKey('lastDownloadedAt'), isTrue);
        expect(createdJson.containsKey('lastAccessAt'), isTrue);
        expect(createdJson.containsKey('lastAccessIp'), isTrue);
        expect(createdJson.containsKey('revokedAt'), isTrue);
        expect(createdJson.containsKey('revokedReason'), isTrue);
        expect(createdJson['lastAccessAt'], isNull);
        expect(createdJson['lastAccessIp'], isNull);
        expect(createdJson['revokedReason'], isNull);
        final createdKeys = <String>{};
        _collectKeys(createdJson, createdKeys);
        for (final forbidden in const <String>[
          'password',
          'hash',
          'salt',
          'saltBase64',
          'hashBase64',
        ]) {
          expect(createdKeys.contains(forbidden), isFalse, reason: forbidden);
        }
        final storedList = await h.share.list();
        final stored = storedList.firstWhere(
          (item) => item.id == createdJson['id'],
        );
        expect(stored.hasPassword, isTrue);
        expect(stored.password, isNotNull);
        final salt = stored.password!.saltBase64;
        final hash = stored.password!.hashBase64;
        expect(created.text, isNot(contains('ApiPass123')));
        expect(created.text, isNot(contains(salt)));
        expect(created.text, isNot(contains(hash)));
        final rawKv = (await h.db.getKv(KvKeys.shareLinks)) ?? '';
        expect(rawKv, isNot(contains('ApiPass123')));
        expect(rawKv, contains(salt));
        expect(rawKv, contains(hash));

        final listed = await h.request(
          'GET',
          'api/share-links',
          token: h.token,
        );
        expect(listed.statusCode, 200);
        final listedJson = await _json(listed);
        final listedLinks = listedJson['links'] as List<dynamic>;
        expect(listedLinks, hasLength(1));
        final listedLink = Map<String, dynamic>.from(listedLinks.single as Map);
        expect(listedLink['hasPassword'], isTrue);
        expect(listedLink['passwordProtected'], isTrue);
        expect(listedLink['lastDownloadedAt'], isNull);
        expect(listedLink['accessLog'], isEmpty);
        expect('${listedLink['url']}', contains('/s/'));
        expect(listed.text, isNot(contains('ApiPass123')));
        expect(listed.text, isNot(contains(salt)));
        expect(listed.text, isNot(contains(hash)));

        Future<_Response> postApi(Map<String, dynamic> payload) {
          return h.request(
            'POST',
            'api/share-links',
            token: h.token,
            headers: const <String, String>{
              HttpHeaders.contentTypeHeader: 'application/json',
            },
            body: utf8.encode(jsonEncode(payload)),
          );
        }

        final basePayload = <String, dynamic>{
          'relativePath': entry.relativePath,
          'category': entry.category,
          'ttlMinutes': 60,
        };
        // Пустая строка пароля = без пароля.
        final noPassword = await postApi(<String, dynamic>{
          ...basePayload,
          'password': '',
          'sessionTtlMinutes': 15,
        });
        expect(noPassword.statusCode, 200);
        final noPasswordJson = await _json(noPassword);
        expect(noPasswordJson['hasPassword'], isFalse);
        expect(noPasswordJson['passwordProtected'], isFalse);
        expect(noPasswordJson['sessionTtlMinutes'], 15);
        // Слишком короткий/пробельный/длинный/нестроковый пароль → 400.
        for (final badPassword in <Object>[
          'short',
          '        ',
          'x' * 129,
          123,
          <String>['a'],
        ]) {
          final response = await postApi(<String, dynamic>{
            ...basePayload,
            'password': badPassword,
          });
          expect(response.statusCode, 400, reason: 'password=$badPassword');
          expect(response.text, contains('Пароль'));
        }
        // Неверное время сессии → 400; 0 допустим.
        for (final badTtl in <Object>[-1, 43201, 'abc', 1.5]) {
          final response = await postApi(<String, dynamic>{
            ...basePayload,
            'sessionTtlMinutes': badTtl,
          });
          expect(response.statusCode, 400, reason: 'ttl=$badTtl');
        }
        final zeroTtl = await postApi(<String, dynamic>{
          ...basePayload,
          'password': 'ApiPass456',
          'sessionTtlMinutes': 0,
        });
        expect(zeroTtl.statusCode, 200);
        final zeroTtlJson = await _json(zeroTtl);
        expect(zeroTtlJson['sessionTtlMinutes'], 0);
        expect(zeroTtlJson['hasPassword'], isTrue);

        // Разблокировка и скачивание обновляют журнал и поля API.
        final createdUrl = '${createdJson['url']}';
        final token = Uri.parse(createdUrl).pathSegments.last;
        final page = await h.request('GET', 's/$token');
        final nonce = _extractNonce(page.text)!;
        final unlocked = await h.postForm(
          token,
          body: _formBody(password: 'ApiPass123', nonce: nonce),
        );
        expect(unlocked.statusCode, 303);
        final cookie = _extractCookiePair(
          unlocked.header('set-cookie') ?? '',
          'lansync_share',
        );
        final download = await h.request('GET', 's/$token', cookie: cookie);
        expect(download.statusCode, 200);

        final afterAccess = await h.request(
          'GET',
          'api/share-links',
          token: h.token,
        );
        final afterLinks = (await _json(afterAccess))['links'] as List<dynamic>;
        final accessLink = afterLinks
            .map((item) => Map<String, dynamic>.from(item as Map))
            .firstWhere((item) => item['id'] == createdJson['id']);
        expect(accessLink['unlockCount'], 1);
        expect(accessLink['failedUnlockCount'], 0);
        expect(accessLink['lastAccessAt'], isNotNull);
        expect(accessLink['lastAccessIp'], '127.0.0.1');
        expect(accessLink['lastDownloadedAt'], isNotNull);
        final log = accessLink['accessLog'] as List<dynamic>;
        expect(log.map((item) => (item as Map)['event']).toList(), <String>[
          ShareLinkAccessEvent.unlocked,
          ShareLinkAccessEvent.download,
        ]);
        expect((log.last as Map)['ip'], '127.0.0.1');
        expect(afterAccess.text, isNot(contains('ApiPass123')));
        expect(afterAccess.text, isNot(contains(salt)));
        expect(afterAccess.text, isNot(contains(hash)));
        expect(afterAccess.text, isNot(contains(cookie.split('=').last)));

        // Отзыв через API: скрыт из активных, виден с includeInactive.
        final revokedResponse = await h.request(
          'DELETE',
          'api/share-links/${createdJson['id']}',
          token: h.token,
        );
        expect(revokedResponse.statusCode, 200);
        final activeList = await h.request(
          'GET',
          'api/share-links',
          token: h.token,
        );
        final activeLinks = (await _json(activeList))['links'] as List<dynamic>;
        expect(
          activeLinks.any((item) => (item as Map)['id'] == createdJson['id']),
          isFalse,
        );
        final inactiveList = await h.request(
          'GET',
          'api/share-links?includeInactive=1',
          token: h.token,
        );
        expect(inactiveList.statusCode, 200);
        final inactiveLinks =
            (await _json(inactiveList))['links'] as List<dynamic>;
        final revokedLink = inactiveLinks
            .map((item) => Map<String, dynamic>.from(item as Map))
            .firstWhere((item) => item['id'] == createdJson['id']);
        expect(revokedLink['revoked'], isTrue);
        expect(revokedLink['active'], isFalse);
        expect(revokedLink['revokedReason'], ShareLinkRevokeReason.manual);
        expect(revokedLink['revokedAt'], isNotNull);
        expect(revokedLink['url'], isNull);
        expect((revokedLink['urls'] as List<dynamic>), isEmpty);
        final revokedPage = await h.request('GET', 's/$token', cookie: cookie);
        expect(revokedPage.statusCode, 410);
      } finally {
        await h.close();
      }
    });
  });

  group('Share Links 2.0: типы API, fail-closed пароль и Content-Disposition', () {
    test('POST /api/share-links валидирует типы и экстремальные числа, DELETE % → 400', () async {
      final h = await _createHarness();
      try {
        final entry = await _addFile(h);
        Future<_Response> postBody(List<int> body) {
          return h.request(
            'POST',
            'api/share-links',
            token: h.token,
            headers: const <String, String>{
              HttpHeaders.contentTypeHeader: 'application/json',
            },
            body: body,
          );
        }

        Future<_Response> postJson(Map<String, dynamic> payload) {
          return postBody(utf8.encode(jsonEncode(payload)));
        }

        final base = <String, dynamic>{
          'relativePath': entry.relativePath,
          'category': entry.category,
          'ttlMinutes': 60,
        };
        for (final payload in <Map<String, dynamic>>[
          <String, dynamic>{...base, 'relativePath': 123},
          <String, dynamic>{...base, 'relativePath': []},
          <String, dynamic>{...base, 'relativePath': null},
          <String, dynamic>{...base, 'category': []},
          <String, dynamic>{...base, 'category': 42},
          <String, dynamic>{...base, 'ttlMinutes': 'x'},
          <String, dynamic>{...base, 'ttlMinutes': true},
          <String, dynamic>{...base, 'ttlMinutes': []},
          <String, dynamic>{...base, 'ttlMinutes': 1.5},
          <String, dynamic>{...base, 'ttlMinutes': '999999999999999999999999'},
          <String, dynamic>{...base, 'maxDownloads': <String, dynamic>{}},
          <String, dynamic>{...base, 'maxDownloads': 'x'},
          <String, dynamic>{...base, 'maxDownloads': []},
          <String, dynamic>{...base, 'maxDownloads': -1},
          <String, dynamic>{
            ...base,
            'maxDownloads': '999999999999999999999999',
          },
          <String, dynamic>{...base, 'password': 123},
          <String, dynamic>{...base, 'password': []},
          <String, dynamic>{...base, 'sessionTtlMinutes': []},
          <String, dynamic>{
            ...base,
            'sessionTtlMinutes': '999999999999999999999999',
          },
        ]) {
          final response = await postJson(payload);
          expect(response.statusCode, 400, reason: '$payload');
          final json = await _json(response);
          expect(json['ok'], isFalse, reason: '$payload');
        }

        final pathJson = jsonEncode(entry.relativePath);
        final categoryJson = jsonEncode(entry.category);
        final rawPrefix = '"relativePath":$pathJson,"category":$categoryJson';
        for (final raw in <String>[
          '{$rawPrefix,"ttlMinutes":1e999}',
          '{$rawPrefix,"ttlMinutes":-1e999}',
          '{$rawPrefix,"ttlMinutes":99999999999999999999999999999999999999}',
          '{$rawPrefix,"maxDownloads":1e999}',
          '{$rawPrefix,"maxDownloads":99999999999999999999999999999999999999}',
          '{$rawPrefix,"sessionTtlMinutes":1e999}',
          '{$rawPrefix,"sessionTtlMinutes":-1e999}',
        ]) {
          final response = await postBody(utf8.encode(raw));
          expect(response.statusCode, 400, reason: raw);
          final json = await _json(response);
          expect(json['ok'], isFalse, reason: raw);
        }

        // Некорректный percent-encoding в DELETE → 400, а не 500.
        final badDelete = await h.request(
          'DELETE',
          'api/share-links/%',
          token: h.token,
        );
        expect(badDelete.statusCode, 400);
        final badDeleteJson = await _json(badDelete);
        expect(badDeleteJson['ok'], isFalse);
        final unknownDelete = await h.request(
          'DELETE',
          'api/share-links/link-0000000000000000',
          token: h.token,
        );
        expect(unknownDelete.statusCode, 404);
      } finally {
        await h.close();
      }
    });

    test(
      'повреждённый password в JSON: fail-closed, invalidPassword и 410',
      () async {
        final h = await _createHarness(persistent: false);
        try {
          final entry = await _addFile(h);
          final created = await h.web.createShareLink(
            relativePath: entry.relativePath,
            category: entry.category,
            ttl: const Duration(hours: 1),
          );
          final token = created.link.token;
          final raw = await h.db.getKv(KvKeys.shareLinks);
          expect(raw, isNotNull);
          final decoded = (jsonDecode(raw!) as List<dynamic>)
              .map((item) => Map<String, dynamic>.from(item as Map))
              .toList();
          final target = decoded.firstWhere(
            (item) => item['id'] == created.link.id,
          );
          target['password'] = 'not-a-valid-record';

          await h.db.setKv(KvKeys.shareLinks, jsonEncode(decoded));
          final access = await h.share.authorize(token);
          expect(access.status, ShareLinkAccessStatus.invalidPassword);
          expect(access.isOk, isFalse);
          expect(await h.share.list(), isEmpty);
          final inactive = await h.share.list(includeInactive: true);
          final broken = inactive.firstWhere(
            (item) => item.id == created.link.id,
          );
          expect(broken.passwordBroken, isTrue);
          expect(broken.password, isNull);
          expect(broken.hasPassword, isTrue);
          expect(broken.isActive(h.clock.now), isFalse);

          final response = await h.request('GET', 's/$token');
          expect(response.statusCode, 410);
          expect(response.header('content-type'), contains('text/html'));
          expect(response.text, contains('заблокирована'));
          expect(response.text, isNot(contains('secret-share-payload')));
          final head = await h.request('HEAD', 's/$token');
          expect(head.statusCode, 410);

          // После prune ссылка не становится доступной без пароля.
          await h.share.prune(grace: Duration.zero);
          final afterPrune = await h.share.authorize(token);
          expect(afterPrune.status, ShareLinkAccessStatus.invalidPassword);
          final persistedRaw = (await h.db.getKv(KvKeys.shareLinks)) ?? '';
          final persisted = (jsonDecode(persistedRaw) as List<dynamic>)
              .map((item) => Map<String, dynamic>.from(item as Map))
              .firstWhere((item) => item['id'] == created.link.id);
          final roundTrip = ShareLink.fromJson(persisted);
          expect(roundTrip.passwordBroken, isTrue);
          expect(roundTrip.hasPassword, isTrue);
          expect(
            roundTrip.isActive(h.clock.now.add(const Duration(minutes: 1))),
            isFalse,
          );
        } finally {
          await h.close();
        }
      },
    );

    test('Content-Disposition: кавычки, CRLF и Unicode → безопасный ASCII и filename*', () async {
      final h = await _createHarness(persistent: false);
      try {
        const forgedName = 'evil"name\r\nX-Injected: 1-отчёт.txt';
        final safeFile = File(p.join(h.root.path, 'safe-payload.txt'));
        await safeFile.parent.create(recursive: true);
        final data = utf8.encode('header-payload');
        await safeFile.writeAsBytes(data, flush: true);
        final entry = await h.db.upsertIndexEntry(
          relativePath: 'documents/2026/12/$forgedName',
          absolutePath: safeFile.path,
          category: 'documents',
          size: data.length,
          modifiedAt: DateTime.utc(2026, 12, 26, 12),
          sha256: 'sha-forged-name',
          syncState: SyncFileState.synced.name,
        );
        final created = await h.share.create(
          relativePath: entry.relativePath,
          category: entry.category,
          ttl: const Duration(hours: 1),
        );
        final response = await h.request('GET', 's/${created.token}');
        expect(response.statusCode, 200);
        expect(response.text, 'header-payload');
        final disposition = response.header('content-disposition');
        expect(disposition, isNotNull);
        expect(disposition, startsWith('attachment; '));
        expect(disposition, isNot(contains('\r')));
        expect(disposition, isNot(contains('\n')));
        expect(disposition, contains('filename*=UTF-8\'\''));
        final asciiMatch = RegExp(r'filename="([^"]*)"')
            .firstMatch(disposition!);
        expect(asciiMatch, isNotNull);
        final asciiName = asciiMatch!.group(1)!;
        expect(asciiName, isNot(contains('"')));
        expect(asciiName, isNot(contains('\r')));
        expect(asciiName, isNot(contains('\n')));
        expect(asciiName, contains('evil_name__X-Injected: 1-'));
        expect(asciiName, endsWith('.txt'));
        final encoded = Uri.encodeComponent(forgedName);
        expect(disposition, contains(encoded));
        expect(disposition, contains('%D0%BE%D1%82'));
        expect(disposition, isNot(contains('X-Injected: 1\r')));
      } finally {
        await h.close();
      }
    });
  });

  group('Share Links 2.0: initialize, dispose и TLS cookie', () {
    test('initialize поднимает сервер при активных ссылках, revokeAll останавливает', () async {
      final tempDir = await Directory.systemTemp.createTemp('lansync_init_');
      final db = AppDatabase(NativeDatabase.memory());
      final crypto = CryptoService(secretStore: InMemorySecretStore());
      final scanner = FileScanner(db: db, crypto: crypto);
      WebAccessService? web;
      try {
        final file = File(p.join(tempDir.path, 'init.txt'));
        await file.writeAsString('init-payload');
        final entry = await db.upsertIndexEntry(
          relativePath: 'documents/2026/12/init.txt',
          absolutePath: file.path,
          category: FileCategory.documents.name,
          size: 12,
          modifiedAt: DateTime.utc(2026, 12, 26, 12),
          sha256: 'sha-init',
          syncState: SyncFileState.synced.name,
        );
        final now = DateTime.utc(2026, 12, 26, 12);
        final share = ShareLinkService(
          db: db,
          crypto: crypto,
          clock: () => now,
        );
        web = WebAccessService(
          db: db,
          scanner: scanner,
          localName: 'Test-PC',
          bindAddress: InternetAddress.loopbackIPv4,
          portOverride: 0,
          downloadsDirProvider: () async =>
              Directory(p.join(tempDir.path, 'dl')),
          shareLinks: share,
          clock: () => now,
        );
        await web.initialize();
        expect(web.isRunning, isFalse);

        final link = await share.create(
          relativePath: entry.relativePath,
          category: entry.category,
          ttl: const Duration(hours: 1),
        );
        await web.initialize();
        expect(web.isRunning, isTrue);
        final client = HttpClient();
        try {
          final request = await client.getUrl(
            Uri.parse('http://127.0.0.1:${web.boundPort}/s/${link.token}'),
          );
          final response = await request.close();
          final body = await response.transform(utf8.decoder).join();
          expect(response.statusCode, 200);
          expect(body, 'init-payload');
        } finally {
          client.close(force: true);
        }

        await web.revokeAllShareLinks();
        expect(web.isRunning, isFalse);
        await web.initialize();
        expect(web.isRunning, isFalse);
      } finally {
        await web?.dispose();
        await db.close();
        try {
          await tempDir.delete(recursive: true);
        } catch (_) {}
      }
    });

    test('pruneShareLinks: истечение ссылки очищает runtime и останавливает сервер', () async {
      final h = await _createHarness(persistent: false, startServer: false);
      try {
        final entry = await _addFile(h);
        final created = await h.share.create(
          relativePath: entry.relativePath,
          category: entry.category,
          ttl: const Duration(minutes: 1),
          password: 'PrunePass1',
          maxDownloads: 1,
        );
        expect(h.web.isRunning, isFalse);
        await h.web.initialize();
        expect(h.web.isRunning, isTrue);

        final path = 's/${created.token}';
        final page = await h.request('GET', path);
        expect(page.statusCode, 200);
        final nonce = _extractNonce(page.text)!;
        final unlocked = await h.postForm(
          created.token,
          body: _formBody(password: 'PrunePass1', nonce: nonce),
        );
        expect(unlocked.statusCode, 303);
        final cookie = _extractCookiePair(
          unlocked.header('set-cookie') ?? '',
          'lansync_share',
        );
        final first = await h.request(
          'GET',
          path,
          cookie: cookie,
          headers: const <String, String>{'range': 'bytes=0-9'},
        );
        expect(first.statusCode, 206);
        expect(h.web.isRunning, isTrue);

        // Ссылка истекла: prune очищает runtime (сессию и continuation) и
        // останавливает сервер, т.к. постоянный веб-доступ выключен.
        h.clock.now = h.clock.now.add(const Duration(minutes: 1, seconds: 1));
        await h.web.pruneShareLinks();
        expect(h.web.isRunning, isFalse);
        final stored = (await h.share.list(includeInactive: true))
            .firstWhere((item) => item.id == created.id);
        expect(stored.revokedReason, ShareLinkRevokeReason.expired);
        await h.web.initialize();
        expect(h.web.isRunning, isFalse);

        // Отозванная ссылка (отзыв в обход web.revokeShareLink) тоже
        // инвалидируется prune, после чего сервер останавливается.
        final second = await h.share.create(
          relativePath: entry.relativePath,
          category: entry.category,
          ttl: const Duration(hours: 1),
          password: 'PrunePass2',
        );
        await h.web.initialize();
        expect(h.web.isRunning, isTrue);
        final path2 = 's/${second.token}';
        final page2 = await h.request('GET', path2);
        final nonce2 = _extractNonce(page2.text)!;
        final unlocked2 = await h.postForm(
          second.token,
          body: _formBody(password: 'PrunePass2', nonce: nonce2),
        );
        expect(unlocked2.statusCode, 303);
        final cookie2 = _extractCookiePair(
          unlocked2.header('set-cookie') ?? '',
          'lansync_share',
        );
        final download2 = await h.request('GET', path2, cookie: cookie2);
        expect(download2.statusCode, 200);
        expect(await h.share.revoke(second.id), isTrue);
        expect(h.web.isRunning, isTrue);
        await h.web.pruneShareLinks();
        expect(h.web.isRunning, isFalse);
        await h.web.pruneShareLinks();
        expect(h.web.isRunning, isFalse);
      } finally {
        await h.close();
      }
    });

    test('dispose очищает серверные сессии, revokeAll — все сессии', () async {
      final h = await _createHarness(startServer: true);
      try {
        final entry = await _addFile(h);
        final created = await h.web.createShareLink(
          relativePath: entry.relativePath,
          category: entry.category,
          ttl: const Duration(hours: 1),
          password: 'DisposePass1',
        );
        final path = 's/${created.link.token}';
        final page = await h.request('GET', path);
        final nonce = _extractNonce(page.text)!;
        final unlocked = await h.postForm(
          created.link.token,
          body: _formBody(password: 'DisposePass1', nonce: nonce),
        );
        expect(unlocked.statusCode, 303);
        final cookie = _extractCookiePair(
          unlocked.header('set-cookie') ?? '',
          'lansync_share',
        );
        final before = await h.request('GET', path, cookie: cookie);
        expect(before.statusCode, 200);
        expect(before.header('content-type'), 'application/octet-stream');

        await h.web.dispose();
        await h.web.startPersistent();
        final afterDispose = await h.request('GET', path, cookie: cookie);
        expect(afterDispose.statusCode, 200);
        expect(afterDispose.header('content-type'), contains('text/html'));
        expect(afterDispose.text, contains('Ссылка защищена паролем'));

        // Новая сессия + revokeAll инвалидирует cookie.
        final page2 = await h.request('GET', path);
        final nonce2 = _extractNonce(page2.text)!;
        final unlocked2 = await h.postForm(
          created.link.token,
          body: _formBody(password: 'DisposePass1', nonce: nonce2),
        );
        final cookie2 = _extractCookiePair(
          unlocked2.header('set-cookie') ?? '',
          'lansync_share',
        );
        final works = await h.request('GET', path, cookie: cookie2);
        expect(works.statusCode, 200);
        await h.web.revokeAllShareLinks();
        final revoked = await h.request('GET', path, cookie: cookie2);
        expect(revoked.statusCode, 410);
        expect(revoked.text, contains('отозвана'));
        expect(h.web.isRunning, isTrue);
        await h.web.setPersistentEnabled(false);
        expect(h.web.isRunning, isFalse);
      } finally {
        await h.close();
      }
    });

    test('TLS: cookie сессии ссылки получает атрибут Secure', () async {
      final h = await _createHarness(
        persistent: false,
        startServer: false,
        tls: true,
      );
      try {
        final entry = await _addFile(h);
        final created = await h.web.createShareLink(
          relativePath: entry.relativePath,
          category: entry.category,
          ttl: const Duration(hours: 1),
          password: 'TlsPass123',
        );
        expect(h.web.isTlsActive, isTrue);
        final path = 's/${created.link.token}';
        final page = await h.request('GET', path, https: true);
        expect(page.statusCode, 200);
        final nonce = _extractNonce(page.text)!;
        final unlocked = await h.postForm(
          created.link.token,
          body: _formBody(password: 'TlsPass123', nonce: nonce),
          https: true,
        );
        expect(unlocked.statusCode, 303);
        final setCookie = unlocked.header('set-cookie') ?? '';
        expect(setCookie, contains('HttpOnly'));
        expect(setCookie, contains('SameSite=Strict'));
        expect(setCookie, contains('Secure'));
        expect(setCookie, contains('Path=/s/${created.link.token}'));
        final cookie = _extractCookiePair(setCookie, 'lansync_share');
        final download = await h.request(
          'GET',
          path,
          cookie: cookie,
          https: true,
        );
        expect(download.statusCode, 200);
        expect(download.text, 'secret-share-payload');
      } finally {
        await h.close();
      }
    });
  });
}
