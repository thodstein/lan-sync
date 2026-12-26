import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/backup/backup_target.dart';
import 'package:lan_sync/core/backup/targets/backup_target_adapter.dart';
import 'package:lan_sync/core/backup/targets/s3_signer.dart';
import 'package:lan_sync/core/backup/targets/s3_target.dart';

const String _accessKey = 'AKIAIOSFODNN7EXAMPLE';
const String _secretKey = 'wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY';
const String _bucket = 'test-bucket';
const String _prefix = 'lan-sync/backups';
final DateTime _fixedNow = DateTime.utc(2026, 12, 26, 12, 0, 0);
final String _newName = 'lan-sync-backup-20261226-120000.lsyncbackup';

class _S3StoredObject {
  _S3StoredObject(this.bytes, this.modifiedAt);

  final List<int> bytes;
  final DateTime modifiedAt;
}

class _RecordedS3Request {
  _RecordedS3Request({
    required this.method,
    required this.path,
    required this.query,
    required this.headers,
    required this.bodyLength,
  });

  final String method;
  final String path;
  final Map<String, String> query;
  final Map<String, String> headers;
  final int bodyLength;
}

class _FakeS3Server {
  _FakeS3Server({this.pageSize = 2});

  final int pageSize;
  late HttpServer server;
  final Map<String, _S3StoredObject> objects = <String, _S3StoredObject>{};
  final List<_RecordedS3Request> requests = <_RecordedS3Request>[];

  int put503Remaining = 0;
  bool force403AccessDenied = false;
  bool force403SignatureMismatch = false;
  bool alwaysTruncatedSameToken = false;
  int signatureFailures = 0;
  Completer<void>? hangPut;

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

  void seed(String key, List<int> bytes, DateTime modifiedAt) {
    objects[key] = _S3StoredObject(bytes, modifiedAt.toUtc());
  }

  static DateTime? _parseAmzDate(String raw) {
    final match = RegExp(r'^(\d{4})(\d{2})(\d{2})T(\d{2})(\d{2})(\d{2})Z$')
        .firstMatch(raw);
    if (match == null) {
      return null;
    }
    return DateTime.utc(
      int.parse(match.group(1)!),
      int.parse(match.group(2)!),
      int.parse(match.group(3)!),
      int.parse(match.group(4)!),
      int.parse(match.group(5)!),
      int.parse(match.group(6)!),
    );
  }

  bool _verifySignature(
    HttpRequest request,
    List<String> pathSegments,
    List<int> body,
  ) {
    final auth = request.headers.value('authorization') ?? '';
    if (!auth.startsWith('AWS4-HMAC-SHA256 ')) {
      return false;
    }
    final amzDate = request.headers.value('x-amz-date') ?? '';
    final now = _parseAmzDate(amzDate);
    if (now == null) {
      return false;
    }
    final signedMatch = RegExp(r'SignedHeaders=([^,]+)').firstMatch(auth);
    if (signedMatch == null) {
      return false;
    }
    final signedNames = signedMatch.group(1)!.split(';');
    final extraHeaders = <String, String>{};
    for (final name in signedNames) {
      if (name == 'host' ||
          name == 'x-amz-date' ||
          name == 'x-amz-content-sha256' ||
          name == 'x-amz-security-token') {
        continue;
      }
      final value = request.headers.value(name);
      if (value != null) {
        extraHeaders[name] = value;
      }
    }
    final host = request.headers.value('host') ?? '127.0.0.1:${server.port}';
    final query = <String, String>{};
    request.uri.queryParameters.forEach((key, value) {
      query[key] = value;
    });
    final signer = S3Signer(region: 'us-east-1');
    final expected = signer.sign(
      method: request.method.toUpperCase(),
      host: host,
      canonicalUri: S3Signer.canonicalUriFromSegments(pathSegments),
      query: query,
      headers: extraHeaders,
      payload: body,
      credentials: const AwsCredentials(
        accessKeyId: _accessKey,
        secretAccessKey: _secretKey,
      ),
      nowUtc: now,
    );
    return expected.authorizationHeader == auth;
  }

  Future<void> _respond(
    HttpRequest request,
    int status, {
    String? xml,
    Map<String, String> headers = const <String, String>{},
    List<int>? bytes,
  }) async {
    request.response.statusCode = status;
    headers.forEach(request.response.headers.set);
    if (xml != null) {
      request.response.headers.set('Content-Type', 'application/xml');
      request.response.write(xml);
    }
    if (bytes != null) {
      request.response.contentLength = bytes.length;
      request.response.add(bytes);
    }
    await request.response.close();
  }

  String _errorXml(String code, String message) =>
      '<?xml version="1.0" encoding="UTF-8"?>'
      '<Error><Code>$code</Code><Message>$message</Message>'
      '<RequestId>req-1</RequestId></Error>';

  Future<void> _handle(HttpRequest request) async {
    try {
      final method = request.method.toUpperCase();
      final bodyBuilder = BytesBuilder(copy: false);
      await for (final chunk in request) {
        bodyBuilder.add(chunk);
      }
      final body = bodyBuilder.takeBytes();
      final segments = request.uri.pathSegments
          .where((segment) => segment.isNotEmpty)
          .toList();
      final path = '/${segments.join('/')}';
      final query = <String, String>{};
      request.uri.queryParameters.forEach((key, value) {
        query[key] = value;
      });
      final headerMap = <String, String>{};
      request.headers.forEach((name, values) {
        headerMap[name.toLowerCase()] = values.join(',');
      });
      requests.add(
        _RecordedS3Request(
          method: method,
          path: path,
          query: query,
          headers: headerMap,
          bodyLength: body.length,
        ),
      );

      final bucket = segments.isEmpty ? '' : segments.first;
      final key = segments.length > 1 ? segments.sublist(1).join('/') : '';

      if (!_verifySignature(request, segments, body)) {
        signatureFailures++;
        await _respond(
          request,
          403,
          xml: _errorXml(
            'SignatureDoesNotMatch',
            'The request signature we calculated does not match.',
          ),
        );
        return;
      }

      if (force403AccessDenied) {
        await _respond(
          request,
          403,
          xml: _errorXml('AccessDenied', 'Access Denied'),
        );
        return;
      }
      if (force403SignatureMismatch) {
        await _respond(
          request,
          403,
          xml: _errorXml(
            'SignatureDoesNotMatch',
            'The request signature we calculated does not match.',
          ),
        );
        return;
      }

      if (bucket != _bucket) {
        await _respond(
          request,
          404,
          xml: _errorXml('NoSuchBucket', 'The specified bucket does not exist'),
        );
        return;
      }

      if (method == 'GET' && key.isEmpty && query['list-type'] == '2') {
        final prefix = query['prefix'] ?? '';
        final keys =
            objects.keys.where((item) => item.startsWith(prefix)).toList()
              ..sort();
        final start = int.tryParse(query['continuation-token'] ?? '0') ?? 0;
        final end = (start + pageSize).clamp(0, keys.length);
        final pageKeys = start >= keys.length
            ? const <String>[]
            : keys.sublist(start, end);
        final truncated = alwaysTruncatedSameToken || end < keys.length;
        final token = alwaysTruncatedSameToken ? 'fixed-token' : '$end';
        final buffer = StringBuffer()
          ..write('<?xml version="1.0" encoding="UTF-8"?>')
          ..write(
            '<ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">',
          )
          ..write('<Name>$_bucket</Name>')
          ..write('<Prefix>${_xmlEscape(prefix)}</Prefix>')
          ..write('<KeyCount>${pageKeys.length}</KeyCount>')
          ..write('<IsTruncated>$truncated</IsTruncated>');
        if (truncated) {
          buffer.write('<NextContinuationToken>$token</NextContinuationToken>');
        }
        for (final item in pageKeys) {
          final object = objects[item]!;
          buffer.write(
            '<Contents><Key>${_xmlEscape(item)}</Key>'
            '<LastModified>${object.modifiedAt.toIso8601String()}</LastModified>'
            '<ETag>&quot;etag-${item.hashCode}&quot;</ETag>'
            '<Size>${object.bytes.length}</Size></Contents>',
          );
        }
        buffer.write('</ListBucketResult>');
        await _respond(request, 200, xml: buffer.toString());
        return;
      }

      if (key.isEmpty) {
        await _respond(
          request,
          404,
          xml: _errorXml('NoSuchBucket', 'The specified bucket does not exist'),
        );
        return;
      }

      switch (method) {
        case 'PUT':
          if (hangPut != null) {
            await hangPut!.future;
          }
          if (put503Remaining > 0) {
            put503Remaining--;
            await _respond(
              request,
              503,
              xml: _errorXml('SlowDown', 'Please reduce your request rate.'),
              headers: const <String, String>{'Retry-After': '1'},
            );
            return;
          }
          objects[key] = _S3StoredObject(List<int>.from(body), _fixedNow);
          await _respond(
            request,
            200,
            headers: <String, String>{'ETag': '"etag-put"'},
          );
          return;
        case 'GET':
          final object = objects[key];
          if (object == null) {
            await _respond(
              request,
              404,
              xml: _errorXml('NoSuchKey', 'The specified key does not exist.'),
            );
            return;
          }
          await _respond(request, 200, bytes: object.bytes);
          return;
        case 'DELETE':
          if (objects.remove(key) != null) {
            await _respond(request, 204);
          } else {
            await _respond(
              request,
              404,
              xml: _errorXml('NoSuchKey', 'The specified key does not exist.'),
            );
          }
          return;
        default:
          await _respond(request, 405);
          return;
      }
    } catch (_) {
      try {
        await request.response.close();
      } catch (_) {}
    }
  }

  String _xmlEscape(String value) => value
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;');
}

BackupTargetConfig _s3Config(
  String endpoint, {
  bool pathStyle = true,
  String remotePath = _prefix,
  bool allowInsecureHttp = true,
}) {
  return BackupTargetConfig(
    id: 'fedcba0987654321',
    kind: BackupTargetKind.s3,
    name: 'Test S3',
    endpoint: endpoint,
    remotePath: remotePath,
    region: 'us-east-1',
    bucket: _bucket,
    pathStyle: pathStyle,
    allowInsecureHttp: allowInsecureHttp,
  );
}

const BackupTargetSecrets _s3Secrets = BackupTargetSecrets(
  accessKeyId: _accessKey,
  secretAccessKey: _secretKey,
);

BackupTargetAdapterOptions _s3Options({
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
    clock: () => _fixedNow,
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

  group('S3Signer: официальные тестовые векторы AWS SigV4', () {
    const credentials = AwsCredentials(
      accessKeyId: _accessKey,
      secretAccessKey: _secretKey,
    );
    const signer = S3Signer(region: 'us-east-1');
    final now = DateTime.utc(2013, 5, 24);

    test('GET Object: canonical request, string to sign и Authorization', () {
      final result = signer.sign(
        method: 'GET',
        host: 'examplebucket.s3.amazonaws.com',
        canonicalUri: '/test.txt',
        headers: const <String, String>{'range': 'bytes=0-9'},
        credentials: credentials,
        nowUtc: now,
      );
      expect(
        result.canonicalRequest,
        'GET\n'
        '/test.txt\n'
        '\n'
        'host:examplebucket.s3.amazonaws.com\n'
        'range:bytes=0-9\n'
        'x-amz-content-sha256:e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855\n'
        'x-amz-date:20130524T000000Z\n'
        '\n'
        'host;range;x-amz-content-sha256;x-amz-date\n'
        'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
      );
      expect(
        result.stringToSign,
        'AWS4-HMAC-SHA256\n'
        '20130524T000000Z\n'
        '20130524/us-east-1/s3/aws4_request\n'
        '7344ae5b7ee6c3e7e6b0fe0640412a37625d1fbfff95c48bbb2dc43964946972',
      );
      expect(
        result.signature,
        'f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41',
      );
      expect(
        result.authorizationHeader,
        'AWS4-HMAC-SHA256 '
        'Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request,'
        'SignedHeaders=host;range;x-amz-content-sha256;x-amz-date,'
        'Signature=f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41',
      );
    });

    test('PUT Object: канонический запрос с payload hash', () {
      final result = signer.sign(
        method: 'PUT',
        host: 'examplebucket.s3.amazonaws.com',
        canonicalUri: '/test%24file.text',
        headers: const <String, String>{
          'date': 'Fri, 24 May 2013 00:00:00 GMT',
          'x-amz-storage-class': 'REDUCED_REDUNDANCY',
        },
        payload: utf8.encode('Welcome to Amazon S3.'),
        credentials: credentials,
        nowUtc: now,
      );
      expect(
        result.canonicalRequest,
        'PUT\n'
        '/test%24file.text\n'
        '\n'
        'date:Fri, 24 May 2013 00:00:00 GMT\n'
        'host:examplebucket.s3.amazonaws.com\n'
        'x-amz-content-sha256:44ce7dd67c959e0d3524ffac1771dfbba87d2b6b4b4e99e42034a8b803f8b072\n'
        'x-amz-date:20130524T000000Z\n'
        'x-amz-storage-class:REDUCED_REDUNDANCY\n'
        '\n'
        'date;host;x-amz-content-sha256;x-amz-date;x-amz-storage-class\n'
        '44ce7dd67c959e0d3524ffac1771dfbba87d2b6b4b4e99e42034a8b803f8b072',
      );
      expect(
        result.stringToSign,
        'AWS4-HMAC-SHA256\n'
        '20130524T000000Z\n'
        '20130524/us-east-1/s3/aws4_request\n'
        '9e0e90d9c76de8fa5b200d8c849cd5b8dc7a3be3951ddb7f6a76b4158342019d',
      );
      expect(
        result.authorizationHeader,
        'AWS4-HMAC-SHA256 '
        'Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request,'
        'SignedHeaders=date;host;x-amz-content-sha256;x-amz-date;x-amz-storage-class,'
        'Signature=98ad721746da40c64f1a55b78f14c238d841ea1380cd77a1b5971af0ece108bd',
      );
    });

    test('List Objects и Get Bucket Lifecycle: сигнатуры из документации', () {
      final list = signer.sign(
        method: 'GET',
        host: 'examplebucket.s3.amazonaws.com',
        canonicalUri: '/',
        query: const <String, String>{'max-keys': '2', 'prefix': 'J'},
        credentials: credentials,
        nowUtc: now,
      );
      expect(list.canonicalQueryString, 'max-keys=2&prefix=J');
      expect(
        list.stringToSign,
        'AWS4-HMAC-SHA256\n'
        '20130524T000000Z\n'
        '20130524/us-east-1/s3/aws4_request\n'
        'df57d21db20da04d7fa30298dd4488ba3a2b47ca3a489c74750e0f1e7df1b9b7',
      );
      expect(
        list.signature,
        '34b48302e7b5fa45bde8084f4b7868a86f0a534bc59db6670ed5711ef69dc6f7',
      );

      final lifecycle = signer.sign(
        method: 'GET',
        host: 'examplebucket.s3.amazonaws.com',
        canonicalUri: '/',
        query: const <String, String>{'lifecycle': ''},
        credentials: credentials,
        nowUtc: now,
      );
      expect(lifecycle.canonicalQueryString, 'lifecycle=');
      expect(
        lifecycle.signature,
        'fea454ca298b7da1c68078a5d1bdbfbbe0d65c699e0f91ac7a200a0136783543',
      );
    });
  });

  group('S3Signer: канонизация и вспомогательные функции', () {
    test('uriEncode кодирует по RFC3986 и не трогает unreserved', () {
      expect(S3Signer.uriEncode('AZaz09-_.~'), 'AZaz09-_.~');
      expect(S3Signer.uriEncode('a b/c'), 'a%20b%2Fc');
      expect(S3Signer.uriEncode('a/b', encodeSlash: false), 'a/b');
      expect(S3Signer.uriEncode('test\$file.text'), 'test%24file.text');
      expect(S3Signer.uriEncode('файл'), '%D1%84%D0%B0%D0%B9%D0%BB');
      expect(
        S3Signer.canonicalUriFromSegments(<String>['my folder', 'a+b', 'c']),
        '/my%20folder/a%2Bb/c',
      );
      expect(S3Signer.canonicalUriFromSegments(const <String>[]), '/');
    });

    test('canonical query сортирует и кодирует ключи и значения', () {
      expect(
        S3Signer.canonicalQueryString(const <String, String>{
          'prefix': 'lan sync/',
          'list-type': '2',
          'continuation-token': 'a+b',
        }),
        'continuation-token=a%2Bb&list-type=2&prefix=lan%20sync%2F',
      );
      expect(S3Signer.canonicalQueryString(const <String, String>{}), '');
    });

    test('session token включается в подписываемые заголовки', () {
      const signer = S3Signer(region: 'eu-central-1');
      final result = signer.sign(
        method: 'GET',
        host: 'bucket.s3.eu-central-1.amazonaws.com',
        canonicalUri: '/file.lsyncbackup',
        credentials: const AwsCredentials(
          accessKeyId: _accessKey,
          secretAccessKey: _secretKey,
          sessionToken: 'session-token-value',
        ),
        nowUtc: _fixedNow,
      );
      expect(
        result.signedHeaders,
        'host;x-amz-content-sha256;x-amz-date;x-amz-security-token',
      );
      expect(result.headers['x-amz-security-token'], 'session-token-value');
      expect(
        result.authorizationHeader,
        contains('20261226/eu-central-1/s3/aws4_request'),
      );
      expect(
        result.authorizationHeader,
        contains('Signature=${result.signature}'),
      );
      expect(
        S3Signer.sha256Hex(utf8.encode('abc')),
        crypto.sha256.convert(utf8.encode('abc')).toString(),
      );
    });
  });

  group('S3Target: построение URL', () {
    test('path-style и virtual-hosted для AWS endpoint', () {
      final base = BackupTargetConfig(
        id: '0123456789abcdef',
        kind: BackupTargetKind.s3,
        name: 'AWS',
        endpoint: 'https://s3.us-east-1.amazonaws.com',
        remotePath: _prefix,
        region: 'us-east-1',
        bucket: 'my-bucket',
        pathStyle: true,
      );
      final pathStyle = S3Target.buildRequestTarget(
        base,
        key: '$_prefix/$_newName',
        query: const <String, String>{'list-type': '2'},
      );
      expect(pathStyle.host, 's3.us-east-1.amazonaws.com');
      expect(pathStyle.canonicalUri, '/my-bucket/$_prefix/$_newName');
      expect(
        pathStyle.url,
        'https://s3.us-east-1.amazonaws.com/my-bucket/$_prefix/$_newName?list-type=2',
      );

      final virtualHosted = S3Target.buildRequestTarget(
        base.copyWith(pathStyle: false),
        key: '$_prefix/$_newName',
      );
      expect(virtualHosted.host, 'my-bucket.s3.us-east-1.amazonaws.com');
      expect(virtualHosted.canonicalUri, '/$_prefix/$_newName');
      expect(
        virtualHosted.url,
        'https://my-bucket.s3.us-east-1.amazonaws.com/$_prefix/$_newName',
      );
    });

    test('кастомный endpoint (MinIO) и специальные символы в ключе', () {
      final minio = BackupTargetConfig(
        id: '0123456789abcdef',
        kind: BackupTargetKind.s3,
        name: 'MinIO',
        endpoint: 'https://nas.local:9000/',
        remotePath: _prefix,
        region: 'us-east-1',
        bucket: 'backups',
        pathStyle: true,
      );
      final target = S3Target.buildRequestTarget(minio, key: 'a b/c+d.txt');
      expect(target.host, 'nas.local:9000');
      expect(target.canonicalUri, '/backups/a%20b/c%2Bd.txt');
      expect(target.url, 'https://nas.local:9000/backups/a%20b/c%2Bd.txt');

      final bucketOnly = S3Target.buildRequestTarget(
        minio,
        query: const <String, String>{'list-type': '2', 'max-keys': '1'},
      );
      expect(bucketOnly.canonicalUri, '/backups');
      expect(
        bucketOnly.url,
        'https://nas.local:9000/backups?list-type=2&max-keys=1',
      );
    });
  });

  group('S3Target: loopback fake S3', () {
    test('probe, upload, download, delete и проверка заголовков SigV4', () async {
      final server = _FakeS3Server();
      await server.start();
      final adapter = S3Target(
        config: _s3Config(server.baseUrl),
        secrets: _s3Secrets,
        options: _s3Options(),
      );
      try {
        final probe = await adapter.probe();
        expect(probe.ok, isTrue, reason: probe.message);
        expect(probe.message, contains('S3'));
        expect(server.signatureFailures, 0);
        final probeRequest = server.requests.first;
        expect(probeRequest.method, 'GET');
        expect(probeRequest.path, '/$_bucket');
        expect(probeRequest.query['list-type'], '2');
        expect(probeRequest.query['max-keys'], '1');
        final authHeader = probeRequest.headers['authorization'] ?? '';
        expect(
          authHeader,
          startsWith(
            'AWS4-HMAC-SHA256 Credential=$_accessKey/20261226/us-east-1/s3/aws4_request,'
            'SignedHeaders=host;x-amz-content-sha256;x-amz-date,Signature=',
          ),
        );
        expect(probeRequest.headers['x-amz-date'], '20261226T120000Z');
        expect(
          probeRequest.headers['x-amz-content-sha256'],
          S3Signer.emptyPayloadHash,
        );

        final bytes = Uint8List.fromList(utf8.encode('{"encrypted":true}'));
        final digest = crypto.sha256.convert(bytes).toString();
        final uploaded = await adapter.upload(fileName: _newName, bytes: bytes);
        expect(uploaded.name, _newName);
        expect(uploaded.size, bytes.length);
        expect(uploaded.etag, 'etag-put');
        final putRequest = server.requests.last;
        expect(putRequest.method, 'PUT');
        expect(putRequest.path, '/$_bucket/$_prefix/$_newName');
        expect(putRequest.headers['x-amz-content-sha256'], digest);
        expect(putRequest.headers['x-amz-meta-sha256'], digest);
        expect(putRequest.headers['content-type'], 'application/octet-stream');
        expect(putRequest.headers['x-amz-date'], '20261226T120000Z');
        expect(
          putRequest.headers['authorization'],
          contains('x-amz-meta-sha256'),
        );
        expect(server.objects['$_prefix/$_newName']?.bytes, bytes);

        final downloaded = await adapter.download(_newName);
        expect(downloaded, bytes);

        await adapter.delete(_newName);
        expect(server.objects.containsKey('$_prefix/$_newName'), isFalse);
        await adapter.delete(_newName); // 404 идемпотентно.
        await expectLater(
          adapter.download(_newName),
          throwsA(
            isA<BackupTargetException>().having(
              (error) => error.kind,
              'kind',
              BackupTargetErrorKind.notFound,
            ),
          ),
        );
        expect(server.signatureFailures, 0);
      } finally {
        await adapter.dispose();
        await server.close();
      }
    });

    test(
      'list пагинируется через NextContinuationToken и фильтрует чужие ключи',
      () async {
        final server = _FakeS3Server(pageSize: 2);
        await server.start();
        for (var i = 1; i <= 5; i++) {
          final name = 'lan-sync-backup-2026122$i-120000.lsyncbackup';
          server.seed('$_prefix/$name', <int>[
            i,
          ], DateTime.utc(2026, 12, 20 + i));
        }
        server.seed('$_prefix/foreign.txt', <int>[
          1,
        ], DateTime.utc(2026, 12, 25));
        server.seed(
          '$_prefix/nested/lan-sync-backup-20261225-120000.lsyncbackup',
          <int>[1],
          DateTime.utc(2026, 12, 25),
        );
        server.seed('other/lan-sync-backup-20261225-120000.lsyncbackup', <int>[
          1,
        ], DateTime.utc(2026, 12, 25));
        final adapter = S3Target(
          config: _s3Config(server.baseUrl),
          secrets: _s3Secrets,
          options: _s3Options(),
        );
        try {
          final files = await adapter.list();
          expect(files, hasLength(5));
          expect(files.every((file) => isBackupFileName(file.name)), isTrue);
          expect(files.map((file) => file.name).toSet(), <String>{
            for (var i = 1; i <= 5; i++)
              'lan-sync-backup-2026122$i-120000.lsyncbackup',
          });
          expect(
            files
                .firstWhere(
                  (file) =>
                      file.name ==
                      'lan-sync-backup-20261221-120000.lsyncbackup',
                )
                .modifiedAt,
            DateTime.utc(2026, 12, 21),
          );
          final listRequests = server.requests
              .where((request) => request.query['list-type'] == '2')
              .toList();
          expect(listRequests, hasLength(4));
          expect(listRequests[0].query['prefix'], '$_prefix/');
          expect(
            listRequests[0].query.containsKey('continuation-token'),
            isFalse,
          );
          expect(listRequests[1].query['continuation-token'], '2');
          expect(listRequests[2].query['continuation-token'], '4');
          expect(listRequests[3].query['continuation-token'], '6');
          expect(server.signatureFailures, 0);
        } finally {
          await adapter.dispose();
          await server.close();
        }
      },
    );

    test('защита от зацикливания пагинации', () async {
      final server = _FakeS3Server(pageSize: 1);
      await server.start();
      server.alwaysTruncatedSameToken = true;
      server.seed('$_prefix/$_newName', <int>[1], DateTime.utc(2026, 12, 26));
      final adapter = S3Target(
        config: _s3Config(server.baseUrl),
        secrets: _s3Secrets,
        options: _s3Options(),
      );
      try {
        await expectLater(
          adapter.list(),
          throwsA(
            isA<BackupTargetException>().having(
              (error) => error.kind,
              'kind',
              BackupTargetErrorKind.protocol,
            ),
          ),
        );
      } finally {
        await adapter.dispose();
        await server.close();
      }
    });

    test(
      '403 SignatureDoesNotMatch не ретраится и не раскрывает секрет',
      () async {
        final server = _FakeS3Server();
        await server.start();
        server.force403SignatureMismatch = true;
        final adapter = S3Target(
          config: _s3Config(server.baseUrl),
          secrets: _s3Secrets,
          options: _s3Options(maxAttempts: 3),
        );
        try {
          Object? caught;
          try {
            await adapter.upload(
              fileName: _newName,
              bytes: Uint8List.fromList(<int>[1]),
            );
          } catch (error) {
            caught = error;
          }
          expect(caught, isA<BackupTargetException>());
          final error = caught! as BackupTargetException;
          expect(error.kind, BackupTargetErrorKind.auth);
          expect(error.statusCode, 403);
          expect(error.message, contains('SignatureDoesNotMatch'));
          expect(error.message, isNot(contains(_secretKey)));
          expect(error.toString(), isNot(contains(_secretKey)));
          expect(
            server.requests.where((request) => request.method == 'PUT').length,
            1,
          );

          final probe = await adapter.probe();
          expect(probe.ok, isFalse);
          expect(probe.statusCode, 403);
          expect(probe.kind, BackupTargetErrorKind.auth);
        } finally {
          await adapter.dispose();
          await server.close();
        }
      },
    );

    test('503 SlowDown повторяется и затем загрузка succeeds', () async {
      final server = _FakeS3Server()..put503Remaining = 1;
      await server.start();
      final sleeps = <Duration>[];
      final adapter = S3Target(
        config: _s3Config(server.baseUrl),
        secrets: _s3Secrets,
        options: _s3Options(sleeps: sleeps, maxAttempts: 3),
      );
      try {
        final uploaded = await adapter.upload(
          fileName: _newName,
          bytes: Uint8List.fromList(<int>[7, 8, 9]),
        );
        expect(uploaded.name, _newName);
        expect(sleeps, <Duration>[const Duration(seconds: 1)]);
        expect(
          server.requests.where((request) => request.method == 'PUT').length,
          2,
        );
        expect(server.signatureFailures, 0);
      } finally {
        await adapter.dispose();
        await server.close();
      }
    });

    test('probe на 403 AccessDenied возвращает понятную ошибку', () async {
      final server = _FakeS3Server()..force403AccessDenied = true;
      await server.start();
      final adapter = S3Target(
        config: _s3Config(server.baseUrl),
        secrets: _s3Secrets,
        options: _s3Options(maxAttempts: 1),
      );
      try {
        final result = await adapter.probe();
        expect(result.ok, isFalse);
        expect(result.statusCode, 403);
        expect(result.message, contains('403'));
        expect(result.message, isNot(contains(_secretKey)));
      } finally {
        await adapter.dispose();
        await server.close();
      }
    });
  });
}
