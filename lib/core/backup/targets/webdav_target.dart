/// WebDAV-адаптер внешней цели резервного копирования: Basic/Bearer
/// авторизация, PROPFIND/MKCOL/PUT/GET/DELETE, ретраи и лимиты размера.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:xml/xml.dart';

import '../backup_target.dart';
import 'backup_target_adapter.dart';

class WebDavTarget implements BackupTargetAdapter {
  WebDavTarget({
    required this.config,
    required this.secrets,
    BackupTargetAdapterOptions options = const BackupTargetAdapterOptions(),
  }) : _options = options,
       _client = options.httpClient ?? http.Client(),
       _ownsClient = options.httpClient == null {
    if (config.kind != BackupTargetKind.webdav) {
      throw const BackupTargetException(
        BackupTargetErrorKind.validation,
        message: 'Цель не является WebDAV-хранилищем',
      );
    }
    final endpoint = Uri.tryParse(config.endpoint.trim());
    if (endpoint == null || endpoint.host.isEmpty) {
      throw const BackupTargetException(
        BackupTargetErrorKind.validation,
        message: 'Некорректный URL WebDAV-сервера',
      );
    }
    _endpoint = endpoint;
    _endpointSegments = _splitPath(endpoint.pathSegments);
    _remoteSegments = config.remotePath
        .split('/')
        .map((segment) => segment.trim())
        .where((segment) => segment.isNotEmpty)
        .toList(growable: false);
    _baseSegments = <String>[..._endpointSegments, ..._remoteSegments];
  }

  final BackupTargetConfig config;
  final BackupTargetSecrets secrets;
  final BackupTargetAdapterOptions _options;
  final http.Client _client;
  final bool _ownsClient;

  late final Uri _endpoint;
  late final List<String> _endpointSegments;
  late final List<String> _remoteSegments;
  late final List<String> _baseSegments;

  static const String _propfindBody =
      '<?xml version="1.0" encoding="utf-8"?>'
      '<d:propfind xmlns:d="DAV:"><d:prop>'
      '<d:displayname/><d:getlastmodified/><d:getcontentlength/>'
      '<d:resourcetype/><d:getetag/>'
      '</d:prop></d:propfind>';

  static List<String> _splitPath(Iterable<String> segments) => segments
      .map((segment) => segment.trim())
      .where((segment) => segment.isNotEmpty)
      .toList(growable: false);

  Uri _uriForSegments(
    List<String> segments, {
    List<String> extra = const <String>[],
    bool directory = false,
  }) {
    final all = <String>[...segments, ...extra];
    final String path;
    if (all.isEmpty) {
      path = '/';
    } else if (directory) {
      path = '/${all.join('/')}/';
    } else {
      path = '/${all.join('/')}';
    }
    return Uri(
      scheme: _endpoint.scheme,
      host: _endpoint.host,
      port: _endpoint.hasPort ? _endpoint.port : null,
      path: path,
    );
  }

  Uri _rootUri({bool directory = true}) =>
      _uriForSegments(_baseSegments, directory: directory);

  Uri _originUri() => Uri(
    scheme: _endpoint.scheme,
    host: _endpoint.host,
    port: _endpoint.hasPort ? _endpoint.port : null,
    path: '/',
  );

  Uri _fileUri(String fileName) =>
      _uriForSegments(_baseSegments, extra: <String>[fileName]);

  Map<String, String> _authHeaders([Map<String, String> extra = const {}]) {
    final headers = <String, String>{'Accept': '*/*', ...extra};
    if (config.authType == BackupTargetAuthType.bearer) {
      final token = secrets.token ?? '';
      if (token.isEmpty) {
        throw const BackupTargetException(
          BackupTargetErrorKind.auth,
          message: 'Не задан токен доступа WebDAV',
        );
      }
      headers['Authorization'] = 'Bearer $token';
    } else {
      final password = secrets.password ?? '';
      if (password.isEmpty) {
        throw const BackupTargetException(
          BackupTargetErrorKind.auth,
          message: 'Не задан пароль WebDAV',
        );
      }
      final encoded = base64Encode(utf8.encode('${config.username}:$password'));
      headers['Authorization'] = 'Basic $encoded';
    }
    return headers;
  }

  Future<http.StreamedResponse> _send(
    String method,
    Uri uri, {
    Map<String, String> headers = const <String, String>{},
    List<int>? body,
    String? contentType,
  }) {
    return sendBackupHttpRequest(
      client: _client,
      options: _options,
      buildRequest: () {
        final request = http.Request(method, uri);
        request.followRedirects = false;
        request.maxRedirects = 0;
        request.headers.addAll(_authHeaders(headers));
        if (contentType != null) {
          request.headers['Content-Type'] = contentType;
        }
        if (body != null) {
          request.bodyBytes = body;
        }
        return request;
      },
    );
  }

  BackupTargetException _httpError(int status, {required String action}) {
    if (status == 401) {
      return const BackupTargetException(
        BackupTargetErrorKind.auth,
        statusCode: 401,
        message: 'Ошибка авторизации WebDAV (401): проверьте логин и пароль или токен',
      );
    }
    if (status == 403) {
      return const BackupTargetException(
        BackupTargetErrorKind.auth,
        statusCode: 403,
        message:
            'Доступ запрещён (403): проверьте права на папку резервных копий',
      );
    }
    if (status == 404) {
      return const BackupTargetException(
        BackupTargetErrorKind.notFound,
        statusCode: 404,
        message: 'Ресурс на сервере WebDAV не найден (404)',
      );
    }
    if (status == 409) {
      return const BackupTargetException(
        BackupTargetErrorKind.conflict,
        statusCode: 409,
        message: 'Конфликт папок на сервере WebDAV (409): проверьте базовый путь и права',
      );
    }
    if (status == 408) {
      return const BackupTargetException(
        BackupTargetErrorKind.timeout,
        statusCode: 408,
        message: 'Сервер WebDAV не ответил вовремя (408)',
      );
    }
    if (status == 425 || status == 429) {
      return BackupTargetException(
        BackupTargetErrorKind.rateLimited,
        statusCode: status,
        message: 'Сервер WebDAV ограничил частоту запросов ($status)',
      );
    }
    if (status >= 300 && status < 400) {
      return BackupTargetException(
        BackupTargetErrorKind.protocol,
        statusCode: status,
        message:
            'Сервер WebDAV вернул перенаправление ($status); перенаправления отключены для защиты учётных данных',
      );
    }
    if (status >= 500) {
      return BackupTargetException(
        BackupTargetErrorKind.server,
        statusCode: status,
        message: 'Сервер WebDAV временно недоступен ($status)',
      );
    }
    return BackupTargetException(
      BackupTargetErrorKind.protocol,
      statusCode: status,
      message: 'Ошибка WebDAV при операции «$action» (код $status)',
    );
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
      final root = _rootUri();
      var response = await _send('OPTIONS', root);
      var status = response.statusCode;
      final davHeader = response.headers['dav'] ?? '';
      await discardBackupResponse(response, _options.responseTimeout);

      if (status == 405 || status == 501) {
        final fallback = await _probeWithPropfind(root);
        return fallback;
      }
      if (status == 404 && _baseSegments.isNotEmpty) {
        // Проверяем доступность сервера в корне: папку не создаём, но
        // сообщаем, что она появится при первой загрузке.
        final originResponse = await _send('OPTIONS', _originUri());
        final originStatus = originResponse.statusCode;
        await discardBackupResponse(originResponse, _options.responseTimeout);
        if (originStatus >= 200 && originStatus < 300) {
          return const BackupTargetProbeResult(
            ok: true,
            message: 'Сервер доступен; папка для резервных копий будет создана при первой загрузке',
            folderExists: false,
          );
        }
        if (originStatus == 405 || originStatus == 501) {
          final originPropfind = await _send(
            'PROPFIND',
            _originUri(),
            headers: const <String, String>{'Depth': '0'},
            body: utf8.encode(_propfindBody),
            contentType: 'application/xml; charset=utf-8',
          );
          final originPropStatus = originPropfind.statusCode;
          await discardBackupResponse(originPropfind, _options.responseTimeout);
          if (originPropStatus == 207 ||
              (originPropStatus >= 200 && originPropStatus < 300)) {
            return const BackupTargetProbeResult(
              ok: true,
              message: 'Сервер доступен; папка для резервных копий будет создана при первой загрузке',
              folderExists: false,
            );
          }
        }
        return _probeFailure(
          const BackupTargetException(
            BackupTargetErrorKind.notFound,
            statusCode: 404,
            message: 'Папка на сервере WebDAV не найдена (404)',
          ),
        );
      }
      if (status >= 200 && status < 300) {
        final davSupported =
            davHeader.isEmpty ||
            davHeader.contains('1') ||
            davHeader.contains('2');
        return BackupTargetProbeResult(
          ok: true,
          message: davSupported
              ? 'WebDAV-сервер доступен'
              : 'Сервер отвечает, но не подтверждает поддержку WebDAV (DAV: $davHeader)',
          statusCode: status,
          folderExists: true,
        );
      }
      return _probeFailure(_httpError(status, action: 'проверка подключения'));
    } on BackupTargetException catch (error) {
      return _probeFailure(error);
    }
  }

  Future<BackupTargetProbeResult> _probeWithPropfind(Uri root) async {
    try {
      final response = await _send(
        'PROPFIND',
        root,
        headers: const <String, String>{'Depth': '0'},
        body: utf8.encode(_propfindBody),
        contentType: 'application/xml; charset=utf-8',
      );
      final status = response.statusCode;
      final davHeader = response.headers['dav'] ?? '';
      await discardBackupResponse(response, _options.responseTimeout);
      if (status == 207 || (status >= 200 && status < 300)) {
        return BackupTargetProbeResult(
          ok: true,
          message: davHeader.isEmpty
              ? 'WebDAV-сервер доступен'
              : 'WebDAV-сервер доступен (DAV: $davHeader)',
          statusCode: status,
          folderExists: true,
        );
      }
      if (status == 404 && _baseSegments.isNotEmpty) {
        return const BackupTargetProbeResult(
          ok: true,
          message: 'Сервер доступен; папка для резервных копий будет создана при первой загрузке',
          folderExists: false,
        );
      }
      return _probeFailure(_httpError(status, action: 'проверка подключения'));
    } on BackupTargetException catch (error) {
      return _probeFailure(error);
    }
  }

  @override
  Future<List<RemoteBackupFile>> list() async {
    final response = await _send(
      'PROPFIND',
      _rootUri(),
      headers: const <String, String>{'Depth': '1'},
      body: utf8.encode(_propfindBody),
      contentType: 'application/xml; charset=utf-8',
    );
    final status = response.statusCode;
    if (status == 404) {
      await discardBackupResponse(response, _options.responseTimeout);
      return const <RemoteBackupFile>[];
    }
    if (status != 207 && !(status >= 200 && status < 300)) {
      await discardBackupResponse(response, _options.responseTimeout);
      throw _httpError(status, action: 'получение списка файлов');
    }
    final bytes = await readBackupResponseBytes(
      response,
      maxBytes: _options.maxResponseBytes,
      timeout: _options.responseTimeout,
      tooLargeMessage: 'Слишком большой ответ WebDAV (лимит 4 МиБ)',
    );
    return _parseList(bytes);
  }

  List<RemoteBackupFile> _parseList(Uint8List bytes) {
    XmlDocument document;
    try {
      document = XmlDocument.parse(utf8.decode(bytes));
    } catch (_) {
      throw const BackupTargetException(
        BackupTargetErrorKind.protocol,
        message: 'Некорректный XML-ответ WebDAV',
      );
    }
    final baseDir = _rootUri();
    final found = <String, RemoteBackupFile>{};
    for (final element in document.descendants.whereType<XmlElement>()) {
      if (element.name.local != 'response') {
        continue;
      }
      final href = _firstChildText(element, 'href')?.trim() ?? '';
      if (href.isEmpty) {
        continue;
      }
      XmlElement? prop;
      final propstats = _childElements(element, 'propstat');
      if (propstats.isEmpty) {
        prop = _firstChild(element, 'prop');
      } else {
        for (final propstat in propstats) {
          final statusText = _firstChildText(propstat, 'status') ?? '';
          if (RegExp(r'\s2\d\d\s').hasMatch(' $statusText ')) {
            prop = _firstChild(propstat, 'prop');
            if (prop != null) {
              break;
            }
          }
        }
      }
      if (prop == null) {
        continue;
      }
      final resourceType = _firstChild(prop, 'resourcetype');
      final isCollection =
          resourceType != null &&
          _childElements(resourceType, 'collection').isNotEmpty;
      if (isCollection) {
        continue;
      }
      Uri resolved;
      try {
        final parsedHref = Uri.parse(href.replaceAll(' ', '%20'));
        resolved = baseDir.resolveUri(parsedHref);
      } catch (_) {
        continue;
      }
      if (resolved.scheme != _endpoint.scheme ||
          resolved.host.toLowerCase() != _endpoint.host.toLowerCase() ||
          resolved.port != _endpoint.port) {
        continue;
      }
      final resolvedSegments = _splitPath(resolved.pathSegments);
      if (!_hasSegmentPrefix(resolvedSegments, _baseSegments)) {
        continue;
      }
      if (resolvedSegments.length != _baseSegments.length + 1) {
        continue;
      }
      final name = resolvedSegments.last;
      if (!isBackupFileName(name)) {
        continue;
      }
      final size = int.tryParse(
        (_firstChildText(prop, 'getcontentlength') ?? '').trim(),
      );
      final modifiedAt = parseBackupHttpDate(
        _firstChildText(prop, 'getlastmodified'),
      );
      var etag = (_firstChildText(prop, 'getetag') ?? '').trim();
      if (etag.length >= 2 && etag.startsWith('"') && etag.endsWith('"')) {
        etag = etag.substring(1, etag.length - 1);
      }
      found.putIfAbsent(
        name,
        () => RemoteBackupFile(
          name: name,
          size: size,
          modifiedAt: modifiedAt,
          etag: etag.isEmpty ? null : etag,
        ),
      );
    }
    final files = found.values.toList(growable: false)
      ..sort((a, b) => a.name.compareTo(b.name));
    return files;
  }

  @override
  Future<RemoteBackupFile> upload({
    required String fileName,
    required Uint8List bytes,
    String? contentType,
  }) async {
    validateRemoteBackupFileName(fileName);
    await _ensureFolders();
    final response = await _send(
      'PUT',
      _fileUri(fileName),
      headers: <String, String>{
        'Content-Type': contentType ?? 'application/octet-stream',
      },
      body: bytes,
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
    await discardBackupResponse(response, _options.responseTimeout);
    throw _httpError(status, action: 'загрузка резервной копии');
  }

  Future<void> _ensureFolders() async {
    for (var i = 1; i <= _remoteSegments.length; i++) {
      final segments = <String>[
        ..._endpointSegments,
        ..._remoteSegments.take(i),
      ];
      final response = await _send(
        'MKCOL',
        _uriForSegments(segments, directory: true),
      );
      final status = response.statusCode;
      await discardBackupResponse(response, _options.responseTimeout);
      if (status == 200 ||
          status == 201 ||
          status == 204 ||
          status == 405 ||
          status == 301) {
        continue;
      }
      throw _httpError(status, action: 'создание папки на сервере');
    }
  }

  @override
  Future<Uint8List> download(String fileName) async {
    validateRemoteBackupFileName(fileName);
    final response = await _send('GET', _fileUri(fileName));
    final status = response.statusCode;
    if (status == 404) {
      await discardBackupResponse(response, _options.responseTimeout);
      throw BackupTargetException(
        BackupTargetErrorKind.notFound,
        statusCode: 404,
        message: 'Резервная копия $fileName не найдена на сервере WebDAV',
      );
    }
    if (status != 200) {
      await discardBackupResponse(response, _options.responseTimeout);
      throw _httpError(status, action: 'скачивание резервной копии');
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
    final response = await _send('DELETE', _fileUri(fileName));
    final status = response.statusCode;
    await discardBackupResponse(response, _options.responseTimeout);
    if (status == 200 || status == 204 || status == 404) {
      return;
    }
    throw _httpError(status, action: 'удаление резервной копии');
  }

  @override
  Future<void> dispose() async {
    if (_ownsClient) {
      _client.close();
    }
  }
}

bool _hasSegmentPrefix(List<String> path, List<String> prefix) {
  if (path.length < prefix.length) {
    return false;
  }
  for (var i = 0; i < prefix.length; i++) {
    if (path[i] != prefix[i]) {
      return false;
    }
  }
  return true;
}

Iterable<XmlElement> _childElements(XmlElement element, String localName) =>
    element.children.whereType<XmlElement>().where(
      (child) => child.name.local == localName,
    );

XmlElement? _firstChild(XmlElement element, String localName) {
  for (final child in _childElements(element, localName)) {
    return child;
  }
  return null;
}

String? _firstChildText(XmlElement element, String localName) {
  final child = _firstChild(element, localName);
  if (child == null) {
    return null;
  }
  return child.innerText;
}
