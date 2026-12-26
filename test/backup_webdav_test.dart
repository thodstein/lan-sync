import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/backup/backup_target.dart';
import 'package:lan_sync/core/backup/targets/backup_target_adapter.dart';
import 'package:lan_sync/core/backup/targets/webdav_target.dart';

class _StoredFile {
  _StoredFile(this.bytes, this.modifiedAt);

  final List<int> bytes;
  final DateTime modifiedAt;
}

class _FakeWebDavServer {
  _FakeWebDavServer({this.bearerToken});

  final String username = 'alice';
  final String password = 's3cret-pass';
  final String? bearerToken;

  late HttpServer server;
  final Map<String, _StoredFile> files = <String, _StoredFile>{};
  final Set<String> dirs = <String>{'/'};
  final List<String> requests = <String>[];
  final List<String> authorizations = <String>[];
  final List<String> paths = <String>[];

  bool forbidAll = false;
  int put503Remaining = 0;
  int retryAfterSeconds = 0;
  bool redirectNextPut = false;
  String? redirectLocation;
  Completer<void>? hangPut;
  String listXmlOverride = '';

  String get baseUrl => 'http://127.0.0.1:${server.port}';

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) {
      unawaited(_handle(request));
    });
  }

  Future<void> close() async {
    await server.close(force: true);
  }

  static String pathOf(HttpRequest request) {
    final segments = request.uri.pathSegments
        .where((segment) => segment.isNotEmpty)
        .toList();
    return segments.isEmpty ? '/' : '/${segments.join('/')}';
  }

  void seedDir(String path) {
    final normalized = path.endsWith('/') && path.length > 1
        ? path.substring(0, path.length - 1)
        : path;
    dirs.add(normalized);
  }

  void seedFile(String path, List<int> bytes, DateTime modifiedAt) {
    files[path] = _StoredFile(bytes, modifiedAt.toUtc());
  }

  bool _authOk(HttpRequest request) {
    final header = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
    authorizations.add(header);
    if (forbidAll) {
      return false;
    }
    if (bearerToken != null) {
      return header == 'Bearer $bearerToken';
    }
    final expected =
        'Basic ${base64Encode(utf8.encode('$username:$password'))}';
    return header == expected;
  }

  Future<void> _handle(HttpRequest request) async {
    try {
      final method = request.method.toUpperCase();
      final path = pathOf(request);
      requests.add('$method $path');
      paths.add(path);
      final bodyBuilder = BytesBuilder(copy: false);
      await for (final chunk in request) {
        bodyBuilder.add(chunk);
      }
      final body = bodyBuilder.takeBytes();

      if (!_authOk(request)) {
        if (forbidAll) {
          request.response.statusCode = 403;
        } else {
          request.response.statusCode = 401;
          request.response.headers.set('WWW-Authenticate', 'Basic realm="dav"');
        }
        await request.response.close();
        return;
      }

      switch (method) {
        case 'OPTIONS':
          request.response.statusCode = 200;
          request.response.headers.set('DAV', '1, 2');
          request.response.headers.set(
            'Allow',
            'OPTIONS, PROPFIND, MKCOL, PUT, GET, DELETE',
          );
          await request.response.close();
          return;
        case 'PROPFIND':
          await _handlePropfind(request, path);
          return;
        case 'MKCOL':
          if (dirs.contains(path)) {
            request.response.statusCode = 405;
          } else {
            final parent = path.contains('/')
                ? path.substring(0, path.lastIndexOf('/'))
                : '';
            final normalizedParent = parent.isEmpty ? '/' : parent;
            if (!dirs.contains(normalizedParent)) {
              request.response.statusCode = 409;
            } else {
              dirs.add(path);
              request.response.statusCode = 201;
            }
          }
          await request.response.close();
          return;
        case 'PUT':
          await _handlePut(request, path, body);
          return;
        case 'GET':
          final stored = files[path];
          if (stored == null) {
            request.response.statusCode = 404;
          } else {
            request.response.statusCode = 200;
            request.response.headers.set(
              'Content-Type',
              'application/octet-stream',
            );
            request.response.contentLength = stored.bytes.length;
            request.response.add(stored.bytes);
          }
          await request.response.close();
          return;
        case 'DELETE':
          if (files.remove(path) != null) {
            request.response.statusCode = 204;
          } else {
            request.response.statusCode = 404;
          }
          await request.response.close();
          return;
        default:
          request.response.statusCode = 405;
          await request.response.close();
          return;
      }
    } catch (_) {
      // Клиент мог закрыть соединение (таймаут/отмена) — игнорируем.
      try {
        await request.response.close();
      } catch (_) {}
    }
  }

  Future<void> _handlePut(
    HttpRequest request,
    String path,
    Uint8List body,
  ) async {
    if (hangPut != null) {
      await hangPut!.future;
    }
    if (put503Remaining > 0) {
      put503Remaining--;
      request.response.statusCode = 503;
      if (retryAfterSeconds > 0) {
        request.response.headers.set('Retry-After', '$retryAfterSeconds');
      }
      await request.response.close();
      return;
    }
    if (redirectNextPut) {
      redirectNextPut = false;
      request.response.statusCode = 302;
      if (redirectLocation != null) {
        request.response.headers.set('Location', redirectLocation!);
      }
      await request.response.close();
      return;
    }
    final parent = path.contains('/')
        ? path.substring(0, path.lastIndexOf('/'))
        : '';
    final normalizedParent = parent.isEmpty ? '/' : parent;
    if (!dirs.contains(normalizedParent)) {
      request.response.statusCode = 409;
      await request.response.close();
      return;
    }
    files[path] = _StoredFile(
      List<int>.from(body),
      DateTime.utc(2026, 12, 26, 12, 0, 0),
    );
    request.response.statusCode = 201;
    request.response.headers.set('ETag', '"etag-upload"');
    await request.response.close();
  }

  String _xmlEscape(String value) => value
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;');

  String _responseXml({
    required String href,
    required bool collection,
    int? size,
    DateTime? modifiedAt,
    String? etag,
  }) {
    final props = StringBuffer();
    if (collection) {
      props.write('<resourcetype><collection/></resourcetype>');
    } else {
      props.write('<resourcetype/>');
      if (size != null) {
        props.write('<getcontentlength>$size</getcontentlength>');
      }
      if (modifiedAt != null) {
        props.write(
          '<getlastmodified>${HttpDate.format(modifiedAt.toUtc())}</getlastmodified>',
        );
      }
      if (etag != null) {
        props.write('<getetag>&quot;$etag&quot;</getetag>');
      }
    }
    return '<response><href>${_xmlEscape(href)}</href>'
        '<propstat><prop><displayname>${_xmlEscape(href)}</displayname>$props</prop>'
        '<status>HTTP/1.1 200 OK</status></propstat></response>';
  }

  Future<void> _handlePropfind(HttpRequest request, String path) async {
    if (listXmlOverride.isNotEmpty) {
      request.response.statusCode = 207;
      request.response.headers.set('Content-Type', 'application/xml');
      request.response.write(listXmlOverride);
      await request.response.close();
      return;
    }
    if (!dirs.contains(path)) {
      request.response.statusCode = 404;
      await request.response.close();
      return;
    }
    final depth = request.headers.value('depth') ?? '1';
    final buffer = StringBuffer()
      ..write('<?xml version="1.0" encoding="utf-8"?>')
      ..write('<multistatus xmlns="DAV:">');
    buffer.write(
      _responseXml(href: path == '/' ? '/' : '$path/', collection: true),
    );
    if (depth.trim() != '0') {
      for (final dir in dirs) {
        if (dir == path || dir == '/') {
          continue;
        }
        final parent = dir.substring(0, dir.lastIndexOf('/'));
        final normalizedParent = parent.isEmpty ? '/' : parent;
        if (normalizedParent == path || path == '/') {
          buffer.write(_responseXml(href: '$dir/', collection: true));
        }
      }
      final prefix = path == '/' ? '/' : '$path/';
      for (final entry in files.entries) {
        if (!entry.key.startsWith(prefix)) {
          continue;
        }
        final rest = entry.key.substring(prefix.length);
        if (rest.contains('/')) {
          continue;
        }
        buffer.write(
          _responseXml(
            href: entry.key,
            collection: false,
            size: entry.value.bytes.length,
            modifiedAt: entry.value.modifiedAt,
            etag: 'etag-${rest.hashCode}',
          ),
        );
      }
    }
    buffer.write('</multistatus>');
    request.response.statusCode = 207;
    request.response.headers.set(
      'Content-Type',
      'application/xml; charset=utf-8',
    );
    request.response.write(buffer.toString());
    await request.response.close();
  }
}

const String _validName = 'lan-sync-backup-20261226-120000.lsyncbackup';

BackupTargetConfig _config(
  String endpoint, {
  String remotePath = 'lan-sync/backups',
  BackupTargetAuthType authType = BackupTargetAuthType.basic,
  String username = 'alice',
  bool allowInsecureHttp = true,
}) {
  return BackupTargetConfig(
    id: '0123456789abcdef',
    kind: BackupTargetKind.webdav,
    name: 'Test WebDAV',
    endpoint: endpoint,
    remotePath: remotePath,
    username: username,
    authType: authType,
    allowInsecureHttp: allowInsecureHttp,
  );
}

BackupTargetAdapterOptions _options({
  List<Duration>? sleeps,
  int maxAttempts = 3,
  Duration requestTimeout = const Duration(seconds: 5),
  Duration responseTimeout = const Duration(seconds: 5),
}) {
  return BackupTargetAdapterOptions(
    requestTimeout: requestTimeout,
    responseTimeout: responseTimeout,
    maxAttempts: maxAttempts,
    baseRetryDelay: const Duration(milliseconds: 10),
    maxRetryDelay: const Duration(seconds: 30),
    sleep: (duration) async {
      sleeps?.add(duration);
    },
    clock: () => DateTime.utc(2026, 12, 26, 12, 0, 0),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides? previousOverrides;

  setUp(() {
    previousOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
  });

  tearDown(() {
    HttpOverrides.global = previousOverrides;
  });

  group('WebDavTarget: probe', () {
    test('OPTIONS 200 с DAV заголовком — подключение исправно', () async {
      final server = _FakeWebDavServer();
      await server.start();
      final target = WebDavTarget(
        config: _config('${server.baseUrl}/dav/', remotePath: ''),
        secrets: const BackupTargetSecrets(password: 's3cret-pass'),
        options: _options(),
      );
      try {
        final result = await target.probe();
        expect(result.ok, isTrue);
        expect(result.message, contains('WebDAV'));
        expect(result.statusCode, 200);
        expect(server.requests, contains('OPTIONS /dav'));
        // probe не создаёт папок.
        expect(
          server.requests.where((request) => request.startsWith('MKCOL')),
          isEmpty,
        );
      } finally {
        await target.dispose();
        await server.close();
      }
    });

    test('401 и 403 возвращают понятные ошибки без утечки пароля', () async {
      final server = _FakeWebDavServer();
      await server.start();
      final wrong = WebDavTarget(
        config: _config('${server.baseUrl}/dav/', remotePath: ''),
        secrets: const BackupTargetSecrets(password: 'wrong-secret-pass'),
        options: _options(),
      );
      final forbiddenTarget = WebDavTarget(
        config: _config('${server.baseUrl}/dav/', remotePath: ''),
        secrets: const BackupTargetSecrets(password: 's3cret-pass'),
        options: _options(),
      );
      try {
        final failed = await wrong.probe();
        expect(failed.ok, isFalse);
        expect(failed.statusCode, 401);
        expect(failed.kind, BackupTargetErrorKind.auth);
        expect(failed.message, contains('401'));
        expect(failed.message, isNot(contains('wrong-secret-pass')));
        expect(failed.toString(), isNot(contains('wrong-secret-pass')));

        server.forbidAll = true;
        final forbidden = await forbiddenTarget.probe();
        expect(forbidden.ok, isFalse);
        expect(forbidden.statusCode, 403);
        expect(forbidden.message, contains('403'));
        expect(forbidden.message, isNot(contains('s3cret-pass')));
      } finally {
        await wrong.dispose();
        await forbiddenTarget.dispose();
        await server.close();
      }
    });

    test('недоступный сервер возвращает ok=false с сетевой ошибкой', () async {
      final server = _FakeWebDavServer();
      await server.start();
      final endpoint = '${server.baseUrl}/dav/';
      await server.close();
      final sleeps = <Duration>[];
      final target = WebDavTarget(
        config: _config(endpoint, remotePath: ''),
        secrets: const BackupTargetSecrets(password: 's3cret-pass'),
        options: _options(sleeps: sleeps, maxAttempts: 2),
      );
      try {
        final result = await target.probe();
        expect(result.ok, isFalse);
        expect(result.kind, BackupTargetErrorKind.network);
        expect(result.message, contains('Не удалось подключиться'));
        expect(sleeps, hasLength(1));
      } finally {
        await target.dispose();
      }
    });

    test(
      'Bearer-авторизация отправляет токен и не светит его в ошибке',
      () async {
        final server = _FakeWebDavServer(bearerToken: 'dav-bearer-token-123');
        await server.start();
        final target = WebDavTarget(
          config: _config(
            '${server.baseUrl}/dav/',
            remotePath: '',
            authType: BackupTargetAuthType.bearer,
          ),
          secrets: const BackupTargetSecrets(token: 'dav-bearer-token-123'),
          options: _options(),
        );
        try {
          final result = await target.probe();
          expect(result.ok, isTrue);
          expect(
            server.authorizations,
            contains('Bearer dav-bearer-token-123'),
          );
        } finally {
          await target.dispose();
          await server.close();
        }
      },
    );
  });

  group('WebDavTarget: загрузка, список, удаление', () {
    test('upload создаёт папки, list видит только наши копии, download/delete работают', () async {
      final server = _FakeWebDavServer();
      await server.start();
      server.seedDir('/dav');
      server.seedFile(
        '/dav/lan-sync/backups/foreign.txt',
        utf8.encode('чужой файл'),
        DateTime.utc(2026, 12, 20),
      );
      server.seedFile('/dav/lan-sync/backups/nested/$_validName', <int>[
        1,
        2,
        3,
      ], DateTime.utc(2026, 12, 21));
      final config = _config('${server.baseUrl}/dav/');
      final adapter = WebDavTarget(
        config: config,
        secrets: const BackupTargetSecrets(password: 's3cret-pass'),
        options: _options(),
      );
      try {
        // Папка lan-sync/backups ещё не существует — MKCOL создаёт сегменты.
        final bytes = Uint8List.fromList(
          utf8.encode('{"format":"lsync-backup"}'),
        );
        final uploaded = await adapter.upload(
          fileName: _validName,
          bytes: bytes,
        );
        expect(uploaded.name, _validName);
        expect(uploaded.size, bytes.length);
        expect(uploaded.etag, 'etag-upload');
        expect(server.dirs, contains('/dav/lan-sync/backups'));
        expect(server.files['/dav/lan-sync/backups/$_validName']?.bytes, bytes);

        // Повторная загрузка в существующую папку: MKCOL 405 считается успехом.
        await adapter.upload(fileName: _validName, bytes: bytes);

        final olderName = 'lan-sync-backup-20261225-120000.lsyncbackup';
        server.seedFile('/dav/lan-sync/backups/$olderName', <int>[
          9,
          8,
          7,
        ], DateTime.utc(2026, 12, 25, 12));
        final listed = await adapter.list();
        expect(
          listed.map((file) => file.name).toList(),
          <String>[olderName, _validName]..sort(),
        );
        expect(listed.any((file) => file.name == 'foreign.txt'), isFalse);
        final ours = listed.firstWhere((file) => file.name == olderName);
        expect(ours.size, 3);
        expect(ours.modifiedAt, DateTime.utc(2026, 12, 25, 12));
        expect(ours.etag, isNotNull);

        final downloaded = await adapter.download(_validName);
        expect(downloaded, bytes);
        await adapter.delete(_validName);
        expect(
          server.files.containsKey('/dav/lan-sync/backups/$_validName'),
          isFalse,
        );
        // Повторное удаление (404) идемпотентно.
        await adapter.delete(_validName);
        await expectLater(
          adapter.download(_validName),
          throwsA(
            isA<BackupTargetException>().having(
              (error) => error.kind,
              'kind',
              BackupTargetErrorKind.notFound,
            ),
          ),
        );
      } finally {
        await adapter.dispose();
        await server.close();
      }
    });

    test('кодирование сегментов пути и отказ от недопустимых имён', () async {
      final server = _FakeWebDavServer();
      await server.start();
      server.seedDir('/dav');
      final adapter = WebDavTarget(
        config: _config(
          '${server.baseUrl}/dav/',
          remotePath: 'my backups/архив',
        ),
        secrets: const BackupTargetSecrets(password: 's3cret-pass'),
        options: _options(),
      );
      try {
        await adapter.upload(
          fileName: _validName,
          bytes: Uint8List.fromList(<int>[1]),
        );
        expect(server.dirs, contains('/dav/my backups/архив'));
        expect(server.paths, contains('/dav/my backups/архив'));
        expect(
          server.requests,
          contains('PUT /dav/my backups/архив/$_validName'),
        );

        await expectLater(
          adapter.upload(
            fileName: '../evil.lsyncbackup',
            bytes: Uint8List.fromList(<int>[1]),
          ),
          throwsA(isA<BackupTargetException>()),
        );
        await expectLater(
          adapter.download('foreign.txt'),
          throwsA(isA<BackupTargetException>()),
        );
        await expectLater(
          adapter.delete('foreign.txt'),
          throwsA(isA<BackupTargetException>()),
        );
        // Пути с ".." и абсолютные отклоняются нормализатором.
        expect(
          () => normalizeBackupRemotePath('../escape'),
          throwsA(isA<BackupTargetException>()),
        );
        expect(
          () => normalizeBackupRemotePath('/absolute'),
          throwsA(isA<BackupTargetException>()),
        );
        expect(normalizeBackupRemotePath(r'a\b/c'), 'a/b/c');
      } finally {
        await adapter.dispose();
        await server.close();
      }
    });

    test('XML WebDAV разбирается толерантно к префиксам namespace', () async {
      final server = _FakeWebDavServer();
      await server.start();
      server.seedDir('/dav');
      server.seedDir('/dav/files');
      server.listXmlOverride =
          '<?xml version="1.0"?>'
          '<D:multistatus xmlns:D="DAV:">'
          '<D:response><D:href>/dav/files/</D:href>'
          '<D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop>'
          '<D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>'
          '<D:response><D:href>${server.baseUrl}/dav/files/$_validName</D:href>'
          '<D:propstat><D:prop><D:resourcetype/>'
          '<D:getcontentlength>42</D:getcontentlength>'
          '<D:getlastmodified>Sat, 26 Dec 2026 12:00:00 GMT</D:getlastmodified>'
          '<D:getetag>"abc"</D:getetag></D:prop>'
          '<D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>'
          '<D:response><D:href>/dav/files/escape%2F..%2F$_validName</D:href>'
          '<D:propstat><D:prop><D:resourcetype/>'
          '<D:getcontentlength>1</D:getcontentlength></D:prop>'
          '<D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>'
          '</D:multistatus>';
      final adapter = WebDavTarget(
        config: _config('${server.baseUrl}/dav/', remotePath: 'files'),
        secrets: const BackupTargetSecrets(password: 's3cret-pass'),
        options: _options(),
      );
      try {
        final files = await adapter.list();
        expect(files, hasLength(1));
        expect(files.single.name, _validName);
        expect(files.single.size, 42);
        expect(files.single.modifiedAt, DateTime.utc(2026, 12, 26, 12));
        expect(files.single.etag, 'abc');
      } finally {
        await adapter.dispose();
        await server.close();
      }
    });
  });

  group('WebDavTarget: ретраи, редиректы, таймауты', () {
    test('503 повторяется с паузой и затем загрузка succeeds', () async {
      final server = _FakeWebDavServer()..put503Remaining = 1;
      await server.start();
      server.seedDir('/dav');
      final sleeps = <Duration>[];
      final adapter = WebDavTarget(
        config: _config('${server.baseUrl}/dav/', remotePath: 'backups'),
        secrets: const BackupTargetSecrets(password: 's3cret-pass'),
        options: _options(sleeps: sleeps, maxAttempts: 3),
      );
      try {
        final uploaded = await adapter.upload(
          fileName: _validName,
          bytes: Uint8List.fromList(<int>[1, 2, 3]),
        );
        expect(uploaded.name, _validName);
        expect(sleeps, hasLength(1));
        expect(sleeps.single, const Duration(milliseconds: 10));
        expect(
          server.requests.where((request) => request.startsWith('PUT')).length,
          2,
        );
      } finally {
        await adapter.dispose();
        await server.close();
      }
    });

    test('Retry-After учитывается с ограничением сверху', () async {
      final server = _FakeWebDavServer()
        ..put503Remaining = 1
        ..retryAfterSeconds = 3600;
      await server.start();
      server.seedDir('/dav');
      final sleeps = <Duration>[];
      final adapter = WebDavTarget(
        config: _config('${server.baseUrl}/dav/', remotePath: 'backups'),
        secrets: const BackupTargetSecrets(password: 's3cret-pass'),
        options: _options(sleeps: sleeps, maxAttempts: 2),
      );
      try {
        await adapter.upload(
          fileName: _validName,
          bytes: Uint8List.fromList(<int>[1]),
        );
        expect(sleeps, hasLength(1));
        expect(sleeps.single, const Duration(seconds: 30));
      } finally {
        await adapter.dispose();
        await server.close();
      }
    });

    test('401 не повторяется и не раскрывает секрет в тексте ошибки', () async {
      final server = _FakeWebDavServer();
      await server.start();
      server.seedDir('/dav');
      final adapter = WebDavTarget(
        config: _config('${server.baseUrl}/dav/', remotePath: 'backups'),
        secrets: const BackupTargetSecrets(password: 'wrong-super-secret'),
        options: _options(maxAttempts: 3),
      );
      try {
        Object? caught;
        try {
          await adapter.upload(
            fileName: _validName,
            bytes: Uint8List.fromList(<int>[1]),
          );
        } catch (error) {
          caught = error;
        }
        expect(caught, isA<BackupTargetException>());
        final error = caught! as BackupTargetException;
        expect(error.kind, BackupTargetErrorKind.auth);
        expect(error.statusCode, 401);
        expect(error.message, contains('401'));
        expect(error.toString(), isNot(contains('wrong-super-secret')));
        expect(
          server.requests.where((request) => request.startsWith('PUT')),
          isEmpty,
        );
        // MKCOL не ретраится при 401: запрос один.
        expect(
          server.requests
              .where((request) => request.startsWith('MKCOL'))
              .length,
          1,
        );
      } finally {
        await adapter.dispose();
        await server.close();
      }
    });

    test(
      '302 не выполняется: Authorization не уходит на чужой адрес',
      () async {
        final server = _FakeWebDavServer();
        await server.start();
        server.seedDir('/dav');
        final evilServer = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        final evilRequests = <String>[];
        evilServer.listen((request) async {
          evilRequests.add(request.uri.path);
          request.response.statusCode = 200;
          await request.response.close();
        });
        server
          ..redirectNextPut = true
          ..redirectLocation = 'http://127.0.0.1:${evilServer.port}/collect';
        final adapter = WebDavTarget(
          config: _config('${server.baseUrl}/dav/', remotePath: 'backups'),
          secrets: const BackupTargetSecrets(password: 's3cret-pass'),
          options: _options(),
        );
        try {
          await expectLater(
            adapter.upload(
              fileName: _validName,
              bytes: Uint8List.fromList(<int>[1]),
            ),
            throwsA(
              isA<BackupTargetException>().having(
                (error) => error.message,
                'message',
                contains('перенаправления отключены'),
              ),
            ),
          );
          expect(evilRequests, isEmpty);
          expect(
            server.requests
                .where((request) => request.startsWith('PUT'))
                .length,
            1,
          );
        } finally {
          await adapter.dispose();
          await server.close();
          await evilServer.close(force: true);
        }
      },
    );

    test('таймаут запроса возвращает BackupTargetException.timeout', () async {
      final server = _FakeWebDavServer();
      await server.start();
      server.seedDir('/dav');
      server.seedDir('/dav/backups');
      final hang = Completer<void>();
      server.hangPut = hang;
      final adapter = WebDavTarget(
        config: _config('${server.baseUrl}/dav/', remotePath: 'backups'),
        secrets: const BackupTargetSecrets(password: 's3cret-pass'),
        options: _options(
          maxAttempts: 1,
          requestTimeout: const Duration(milliseconds: 120),
          responseTimeout: const Duration(milliseconds: 120),
        ),
      );
      try {
        await expectLater(
          adapter.upload(
            fileName: _validName,
            bytes: Uint8List.fromList(<int>[1]),
          ),
          throwsA(
            isA<BackupTargetException>().having(
              (error) => error.kind,
              'kind',
              BackupTargetErrorKind.timeout,
            ),
          ),
        );
      } finally {
        hang.complete();
        await adapter.dispose();
        await server.close();
      }
    });
  });
}
