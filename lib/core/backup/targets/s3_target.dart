/// S3-совместимый адаптер внешней цели резервного копирования: SigV4,
/// ListObjectsV2 с пагинацией, PUT/GET/DELETE объекта, path-style и
/// virtual-hosted адресация, ретраи и лимиты размера.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:xml/xml.dart';

import '../backup_target.dart';
import 'backup_target_adapter.dart';
import 's3_signer.dart';

/// Разобранные параметры HTTP-запроса к S3 (host, канонический путь, URL).
class S3RequestTarget {
  const S3RequestTarget({
    required this.host,
    required this.canonicalUri,
    required this.url,
    required this.bucket,
    required this.key,
  });

  final String host;
  final String canonicalUri;
  final String url;
  final String bucket;
  final String key;
}

class S3Target implements BackupTargetAdapter {
  S3Target({
    required this.config,
    required this.secrets,
    BackupTargetAdapterOptions options = const BackupTargetAdapterOptions(),
  }) : _options = options,
       _client = options.httpClient ?? http.Client(),
       _ownsClient = options.httpClient == null {
    if (config.kind != BackupTargetKind.s3) {
      throw const BackupTargetException(
        BackupTargetErrorKind.validation,
        message: 'Цель не является S3-хранилищем',
      );
    }
    final endpoint = Uri.tryParse(config.endpoint.trim());
    if (endpoint == null || endpoint.host.isEmpty) {
      throw const BackupTargetException(
        BackupTargetErrorKind.validation,
        message: 'Некорректный endpoint S3-хранилища',
      );
    }
    _prefixSegments = config.remotePath
        .split('/')
        .map((segment) => segment.trim())
        .where((segment) => segment.isNotEmpty)
        .toList(growable: false);
    _credentials = AwsCredentials(
      accessKeyId: secrets.accessKeyId?.trim() ?? '',
      secretAccessKey: secrets.secretAccessKey?.trim() ?? '',
      sessionToken: secrets.sessionToken?.trim(),
    );
    if (_credentials.accessKeyId.isEmpty ||
        _credentials.secretAccessKey.isEmpty) {
      throw const BackupTargetException(
        BackupTargetErrorKind.validation,
        message: 'Не заданы Access Key ID и Secret Access Key для S3',
      );
    }
  }

  final BackupTargetConfig config;
  final BackupTargetSecrets secrets;
  final BackupTargetAdapterOptions _options;
  final http.Client _client;
  final bool _ownsClient;

  late final List<String> _prefixSegments;
  late final AwsCredentials _credentials;

  static const int maxListPages = 25;

  String get _listPrefix =>
      _prefixSegments.isEmpty ? '' : '${_prefixSegments.join('/')}/';

  String _objectKey(String fileName) =>
      <String>[..._prefixSegments, fileName].join('/');

  /// Строит URL/канонический URI объекта или bucket с учётом pathStyle.
  static S3RequestTarget buildRequestTarget(
    BackupTargetConfig config, {
    String key = '',
    Map<String, String> query = const <String, String>{},
  }) {
    final endpoint = Uri.parse(config.endpoint.trim());
    final scheme = endpoint.scheme.toLowerCase();
    final baseSegments = endpoint.pathSegments
        .map((segment) => segment.trim())
        .where((segment) => segment.isNotEmpty)
        .toList(growable: false);
    final keySegments = key
        .split('/')
        .where((segment) => segment.isNotEmpty)
        .toList(growable: false);
    final bucket = config.bucket.trim();
    final explicitPort = endpoint.hasPort ? endpoint.port : null;
    final isDefaultPort =
        explicitPort == null ||
        (scheme == 'http' && explicitPort == 80) ||
        (scheme == 'https' && explicitPort == 443);
    final portSuffix = isDefaultPort ? '' : ':$explicitPort';

    final String hostOnly;
    final List<String> pathSegments;
    if (config.pathStyle) {
      hostOnly = endpoint.host;
      pathSegments = <String>[...baseSegments, bucket, ...keySegments];
    } else {
      final lowerHost = endpoint.host.toLowerCase();
      final bucketLower = bucket.toLowerCase();
      hostOnly = lowerHost.startsWith('$bucketLower.')
          ? endpoint.host
          : '$bucket.${endpoint.host}';
      pathSegments = <String>[...baseSegments, ...keySegments];
    }
    final canonicalUri = S3Signer.canonicalUriFromSegments(pathSegments);
    final canonicalQuery = S3Signer.canonicalQueryString(query);
    final host = '$hostOnly$portSuffix';
    final url =
        '$scheme://$host$canonicalUri'
        '${canonicalQuery.isEmpty ? '' : '?$canonicalQuery'}';
    return S3RequestTarget(
      host: host,
      canonicalUri: canonicalUri,
      url: url,
      bucket: bucket,
      key: key,
    );
  }

  Future<http.StreamedResponse> _sendSigned({
    required String method,
    required String key,
    Map<String, String> query = const <String, String>{},
    List<int> payload = const <int>[],
    Map<String, String> extraHeaders = const <String, String>{},
    int? maxAttemptsOverride,
  }) {
    return sendBackupHttpRequest(
      client: _client,
      options: _options,
      maxAttemptsOverride: maxAttemptsOverride,
      buildRequest: () {
        final target = buildRequestTarget(config, key: key, query: query);
        final signer = S3Signer(region: config.region.trim().toLowerCase());
        final signing = signer.sign(
          method: method,
          host: target.host,
          canonicalUri: target.canonicalUri,
          query: query,
          headers: extraHeaders,
          payload: payload,
          credentials: _credentials,
          nowUtc: _options.nowUtc(),
        );
        final request = http.Request(method, Uri.parse(target.url));
        request.followRedirects = false;
        request.maxRedirects = 0;
        signing.headers.forEach((name, value) {
          if (name == 'host') {
            return;
          }
          request.headers[name] = value;
        });
        request.headers['authorization'] = signing.authorizationHeader;
        if (payload.isNotEmpty) {
          request.bodyBytes = payload;
        }
        return request;
      },
    );
  }

  String _redact(String text) => redactBackupSecrets(text, <String?>[
    _credentials.accessKeyId,
    _credentials.secretAccessKey,
    _credentials.sessionToken,
  ]);

  BackupTargetException _s3Error(
    int status,
    Uint8List body, {
    required String action,
    bool isDownload = false,
  }) {
    var code = '';
    var serverMessage = '';
    if (body.isNotEmpty) {
      try {
        final document = XmlDocument.parse(
          utf8.decode(body, allowMalformed: true),
        );
        code = _findText(document, 'Code')?.trim() ?? '';
        serverMessage = _findText(document, 'Message')?.trim() ?? '';
      } catch (_) {
        // Тело ошибки может быть не XML (HTML прокси и т.п.) — не показываем.
      }
    }
    code = sanitizeBackupErrorText(_redact(code), maxLength: 80);
    serverMessage = sanitizeBackupErrorText(
      _redact(serverMessage),
      maxLength: 140,
    );

    BackupTargetErrorKind kind;
    String base;
    const authCodes = <String>{
      'SignatureDoesNotMatch',
      'InvalidAccessKeyId',
      'AccessDenied',
      'InvalidToken',
      'ExpiredToken',
      'TokenRefreshRequired',
      'AuthorizationHeaderMalformed',
      'AuthorizationQueryParametersError',
    };
    final lowerCode = code.toLowerCase();
    if (code == 'NoSuchBucket' || code == 'NoSuchKey' || code == 'NotFound') {
      kind = BackupTargetErrorKind.notFound;
      if (code == 'NoSuchBucket') {
        base = 'Bucket S3 не найден (404): проверьте имя bucket и регион';
      } else if (isDownload || code == 'NoSuchKey') {
        base = 'Резервная копия не найдена в S3-хранилище (404)';
      } else {
        base = 'Объект S3 не найден (404)';
      }
    } else if (status == 401 || status == 403 || authCodes.contains(code)) {
      kind = BackupTargetErrorKind.auth;
      if (code == 'SignatureDoesNotMatch') {
        base = 'Ошибка подписи запроса S3 (SignatureDoesNotMatch): проверьте Access Key ID, Secret Access Key и регион';
      } else if (code == 'InvalidAccessKeyId') {
        base = 'Неверный Access Key ID S3: проверьте ключи доступа';
      } else if (status == 403) {
        base = 'Доступ запрещён к S3-хранилищу (403): проверьте права ключей и bucket';
      } else if (status == 401) {
        base = 'Ошибка авторизации S3 (401): проверьте Access Key ID и Secret Access Key';
      } else {
        base = 'Ошибка авторизации S3: проверьте ключи доступа и права';
      }
    } else if (status == 404) {
      kind = BackupTargetErrorKind.notFound;
      base = isDownload
          ? 'Резервная копия не найдена в S3-хранилище (404)'
          : 'Объект S3 не найден (404)';
    } else if (status == 409) {
      kind = BackupTargetErrorKind.conflict;
      base = 'Конфликт в S3-хранилище (409)';
    } else if (status == 408) {
      kind = BackupTargetErrorKind.timeout;
      base = 'S3-хранилище не ответило вовремя (408)';
    } else if (status == 429 ||
        lowerCode == 'slowdown' ||
        lowerCode == 'throttling' ||
        lowerCode == 'requestlimitexceeded') {
      kind = BackupTargetErrorKind.rateLimited;
      base = status == 503
          ? 'S3-хранилище временно недоступно (503)'
          : 'S3-хранилище ограничило частоту запросов';
    } else if (status >= 500) {
      kind = BackupTargetErrorKind.server;
      base = 'S3-хранилище временно недоступно ($status)';
    } else if (status >= 300 && status < 400) {
      kind = BackupTargetErrorKind.protocol;
      base =
          'S3-хранилище вернуло перенаправление ($status); перенаправления отключены для защиты учётных данных';
    } else {
      kind = BackupTargetErrorKind.protocol;
      base = 'Ошибка S3 при операции «$action» (код $status)';
    }

    final buffer = StringBuffer(base);
    if (code.isNotEmpty && !base.contains(code)) {
      buffer.write(' ($code)');
    }
    if (serverMessage.isNotEmpty) {
      buffer.write(': $serverMessage');
    }
    final message = sanitizeBackupErrorText(buffer.toString());
    return BackupTargetException(kind, statusCode: status, message: message);
  }

  BackupTargetProbeResult _probeFailure(BackupTargetException error) {
    return BackupTargetProbeResult(
      ok: false,
      message: error.message,
      statusCode: error.statusCode,
      kind: error.kind,
    );
  }

  @override
  Future<BackupTargetProbeResult> probe() async {
    try {
      final response = await _sendSigned(
        method: 'GET',
        key: '',
        query: const <String, String>{'list-type': '2', 'max-keys': '1'},
      );
      final status = response.statusCode;
      if (status == 200) {
        final bytes = await readBackupResponseBytes(
          response,
          maxBytes: _options.maxResponseBytes,
          timeout: _options.responseTimeout,
          tooLargeMessage: 'Слишком большой ответ S3 (лимит 4 МиБ)',
        );
        try {
          final document = XmlDocument.parse(utf8.decode(bytes));
          final root = document.rootElement.name.local;
          if (root != 'ListBucketResult') {
            throw const BackupTargetException(
              BackupTargetErrorKind.protocol,
              message: 'Сервер вернул неожиданный XML-ответ S3',
            );
          }
        } on BackupTargetException {
          rethrow;
        } catch (_) {
          throw const BackupTargetException(
            BackupTargetErrorKind.protocol,
            message: 'Некорректный XML-ответ S3',
          );
        }
        return const BackupTargetProbeResult(
          ok: true,
          message: 'S3-хранилище доступно',
          statusCode: 200,
        );
      }
      final body = await readBackupErrorSnippet(
        response,
        timeout: _options.responseTimeout,
      );
      throw _s3Error(status, body, action: 'проверка подключения');
    } on BackupTargetException catch (error) {
      return _probeFailure(error);
    }
  }

  @override
  Future<List<RemoteBackupFile>> list() async {
    final found = <String, RemoteBackupFile>{};
    final seenTokens = <String>{};
    String? continuationToken;
    for (var page = 0; page < maxListPages; page++) {
      final query = <String, String>{
        'list-type': '2',
        if (_listPrefix.isNotEmpty) 'prefix': _listPrefix,
      };
      final token = continuationToken;
      if (token != null) {
        query['continuation-token'] = token;
      }
      final response = await _sendSigned(method: 'GET', key: '', query: query);
      final status = response.statusCode;
      if (status != 200) {
        final body = await readBackupErrorSnippet(
          response,
          timeout: _options.responseTimeout,
        );
        throw _s3Error(status, body, action: 'получение списка файлов');
      }
      final bytes = await readBackupResponseBytes(
        response,
        maxBytes: _options.maxResponseBytes,
        timeout: _options.responseTimeout,
        tooLargeMessage: 'Слишком большой ответ S3 (лимит 4 МиБ)',
      );
      final parsed = _parseListPage(bytes);
      for (final file in parsed.files) {
        found.putIfAbsent(file.name, () => file);
      }
      if (!parsed.isTruncated) {
        final files = found.values.toList(growable: false)
          ..sort((a, b) => a.name.compareTo(b.name));
        return files;
      }
      final next = parsed.nextContinuationToken;
      if (next == null || next.isEmpty || !seenTokens.add(next)) {
        throw const BackupTargetException(
          BackupTargetErrorKind.protocol,
          message: 'Некорректная пагинация S3: отсутствует или повторяется continuation-token',
        );
      }
      continuationToken = next;
    }
    throw const BackupTargetException(
      BackupTargetErrorKind.protocol,
      message: 'Слишком много страниц при получении списка файлов S3',
    );
  }

  _S3ListPage _parseListPage(Uint8List bytes) {
    XmlDocument document;
    try {
      document = XmlDocument.parse(utf8.decode(bytes));
    } catch (_) {
      throw const BackupTargetException(
        BackupTargetErrorKind.protocol,
        message: 'Некорректный XML-ответ S3',
      );
    }
    final files = <RemoteBackupFile>[];
    var isTruncated = false;
    String? nextToken;
    for (final element in document.descendants.whereType<XmlElement>()) {
      final local = element.name.local;
      if (local == 'Contents') {
        final key = _firstChildText(element, 'Key')?.trim() ?? '';
        if (!_matchesPrefix(key)) {
          continue;
        }
        final name = key.substring(_listPrefix.length);
        final size = int.tryParse(
          (_firstChildText(element, 'Size') ?? '').trim(),
        );
        final lastModifiedRaw =
            _firstChildText(element, 'LastModified')?.trim() ?? '';
        final modifiedAt = lastModifiedRaw.isEmpty
            ? null
            : DateTime.tryParse(lastModifiedRaw)?.toUtc();
        var etag = (_firstChildText(element, 'ETag') ?? '').trim();
        if (etag.length >= 2 && etag.startsWith('"') && etag.endsWith('"')) {
          etag = etag.substring(1, etag.length - 1);
        }
        files.add(
          RemoteBackupFile(
            name: name,
            size: size,
            modifiedAt: modifiedAt,
            etag: etag.isEmpty ? null : etag,
          ),
        );
      } else if (local == 'IsTruncated') {
        isTruncated = element.innerText.trim().toLowerCase() == 'true';
      } else if (local == 'NextContinuationToken') {
        final token = element.innerText.trim();
        if (token.isNotEmpty) {
          nextToken = token;
        }
      }
    }
    return _S3ListPage(
      files: files,
      isTruncated: isTruncated,
      nextContinuationToken: nextToken,
    );
  }

  bool _matchesPrefix(String key) {
    final prefix = _listPrefix;
    if (!key.startsWith(prefix)) {
      return false;
    }
    final rest = key.substring(prefix.length);
    if (rest.isEmpty || rest.contains('/')) {
      return false;
    }
    return isBackupFileName(rest);
  }

  @override
  Future<RemoteBackupFile> upload({
    required String fileName,
    required Uint8List bytes,
    String? contentType,
  }) async {
    validateRemoteBackupFileName(fileName);
    final key = _objectKey(fileName);
    final digest = S3Signer.sha256Hex(bytes);
    final response = await _sendSigned(
      method: 'PUT',
      key: key,
      payload: bytes,
      extraHeaders: <String, String>{
        'content-type': contentType ?? 'application/octet-stream',
        'x-amz-meta-sha256': digest,
      },
    );
    final status = response.statusCode;
    if (status == 200 || status == 201 || status == 204) {
      var etag = (response.headers['etag'] ?? '').trim();
      if (etag.length >= 2 && etag.startsWith('"') && etag.endsWith('"')) {
        etag = etag.substring(1, etag.length - 1);
      }
      await discardBackupResponse(response, _options.responseTimeout);
      return RemoteBackupFile(
        name: fileName,
        size: bytes.length,
        etag: etag.isEmpty ? null : etag,
        modifiedAt: _options.nowUtc(),
      );
    }
    final body = await readBackupErrorSnippet(
      response,
      timeout: _options.responseTimeout,
    );
    throw _s3Error(status, body, action: 'загрузка резервной копии');
  }

  @override
  Future<Uint8List> download(String fileName) async {
    validateRemoteBackupFileName(fileName);
    final response = await _sendSigned(
      method: 'GET',
      key: _objectKey(fileName),
    );
    final status = response.statusCode;
    if (status != 200) {
      final body = await readBackupErrorSnippet(
        response,
        timeout: _options.responseTimeout,
      );
      throw _s3Error(
        status,
        body,
        action: 'скачивание резервной копии',
        isDownload: true,
      );
    }
    return readBackupResponseBytes(
      response,
      maxBytes: _options.maxDownloadBytes,
      timeout: _options.responseTimeout,
      tooLargeMessage:
          'Файл резервной копии превышает допустимый размер при скачивании',
    );
  }

  @override
  Future<void> delete(String fileName) async {
    validateRemoteBackupFileName(fileName);
    final response = await _sendSigned(
      method: 'DELETE',
      key: _objectKey(fileName),
    );
    final status = response.statusCode;
    if (status == 200 || status == 204 || status == 404) {
      await discardBackupResponse(response, _options.responseTimeout);
      return;
    }
    final body = await readBackupErrorSnippet(
      response,
      timeout: _options.responseTimeout,
    );
    throw _s3Error(status, body, action: 'удаление резервной копии');
  }

  @override
  Future<void> dispose() async {
    if (_ownsClient) {
      _client.close();
    }
  }
}

class _S3ListPage {
  const _S3ListPage({
    required this.files,
    required this.isTruncated,
    required this.nextContinuationToken,
  });

  final List<RemoteBackupFile> files;
  final bool isTruncated;
  final String? nextContinuationToken;
}

Iterable<XmlElement> _childElements(XmlElement element, String localName) =>
    element.children.whereType<XmlElement>().where(
      (child) => child.name.local == localName,
    );

String? _firstChildText(XmlElement element, String localName) {
  for (final child in _childElements(element, localName)) {
    return child.innerText;
  }
  return null;
}

String? _findText(XmlDocument document, String localName) {
  for (final element in document.descendants.whereType<XmlElement>()) {
    if (element.name.local == localName) {
      return element.innerText;
    }
  }
  return null;
}
