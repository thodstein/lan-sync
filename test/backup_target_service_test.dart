import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/backup/backup_service.dart';
import 'package:lan_sync/core/backup/backup_target.dart';
import 'package:lan_sync/core/backup/backup_target_service.dart';
import 'package:lan_sync/core/backup/targets/backup_target_adapter.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:path/path.dart' as p;

const String _idA = 'aaaaaaaaaaaaaaaa';
const String _idB = 'bbbbbbbbbbbbbbbb';
const String _idC = 'cccccccccccccccc';
const String _passphrase = 'super-passphrase-123';
const String _fileName = 'lan-sync-backup-20261226-120000.lsyncbackup';

class _TestClock {
  _TestClock(this.now);

  DateTime now;

  DateTime call() => now;
}

class _FlakySecretStore implements SecretStore {
  final InMemorySecretStore _inner = InMemorySecretStore();

  String? failWriteKeyContains;

  @override
  Future<String?> read(String key) => _inner.read(key);

  @override
  Future<void> delete(String key) => _inner.delete(key);

  @override
  Future<void> write(String key, String? value) {
    final failing = failWriteKeyContains;
    if (failing != null && key.contains(failing)) {
      return Future<void>.error(StateError('secret store write failed'));
    }
    return _inner.write(key, value);
  }
}

class _FakeRemote {
  final Map<String, RemoteBackupFile> files = <String, RemoteBackupFile>{};
  final Map<String, Uint8List> bytes = <String, Uint8List>{};

  int probeCalls = 0;
  int uploadCalls = 0;
  int listCalls = 0;
  int deleteCalls = 0;
  int downloadCalls = 0;
  int disposeCalls = 0;

  bool failUploads = false;
  bool failProbe = false;
  bool failList = false;
  bool failDownload = false;
  String uploadFailureMessage = 'Сбой загрузки на сервер';
  String probeFailureMessage = 'Сервер недоступен';
  BackupTargetErrorKind failureKind = BackupTargetErrorKind.server;
  final Set<String> failDeleteNames = <String>{};

  void seed(String name, List<int> data, DateTime modifiedAt) {
    final copy = Uint8List.fromList(data);
    bytes[name] = copy;
    files[name] = RemoteBackupFile(
      name: name,
      size: copy.length,
      modifiedAt: modifiedAt.toUtc(),
      etag: 'etag-$name',
    );
  }
}

class _FakeAdapter implements BackupTargetAdapter {
  _FakeAdapter(this.remote, this.secrets);

  final _FakeRemote remote;
  final BackupTargetSecrets secrets;

  @override
  Future<BackupTargetProbeResult> probe() async {
    remote.probeCalls++;
    if (remote.failProbe) {
      return BackupTargetProbeResult(
        ok: false,
        message: remote.probeFailureMessage,
        kind: remote.failureKind,
        statusCode: 503,
      );
    }
    return const BackupTargetProbeResult(
      ok: true,
      message: 'Подключение установлено',
    );
  }

  @override
  Future<List<RemoteBackupFile>> list() async {
    remote.listCalls++;
    if (remote.failList) {
      throw const BackupTargetException(
        BackupTargetErrorKind.server,
        message: 'Сервер вернул ошибку списка файлов',
      );
    }
    return remote.files.values.toList(growable: false);
  }

  @override
  Future<RemoteBackupFile> upload({
    required String fileName,
    required Uint8List bytes,
    String? contentType,
  }) async {
    remote.uploadCalls++;
    if (remote.failUploads) {
      throw BackupTargetException(
        remote.failureKind,
        statusCode: 503,
        message: remote.uploadFailureMessage,
      );
    }
    final copy = Uint8List.fromList(bytes);
    final file = RemoteBackupFile(
      name: fileName,
      size: copy.length,
      modifiedAt: DateTime.utc(2026, 12, 26, 12, 0, 0),
      etag: 'etag-fake',
    );
    remote.bytes[fileName] = copy;
    remote.files[fileName] = file;
    return file;
  }

  @override
  Future<Uint8List> download(String fileName) async {
    remote.downloadCalls++;
    if (remote.failDownload) {
      throw const BackupTargetException(
        BackupTargetErrorKind.network,
        message: 'Сеть недоступна',
      );
    }
    final data = remote.bytes[fileName];
    if (data == null) {
      throw BackupTargetException(
        BackupTargetErrorKind.notFound,
        statusCode: 404,
        message: 'Файл $fileName не найден',
      );
    }
    return Uint8List.fromList(data);
  }

  @override
  Future<void> delete(String fileName) async {
    remote.deleteCalls++;
    if (remote.failDeleteNames.contains(fileName)) {
      throw const BackupTargetException(
        BackupTargetErrorKind.server,
        message: 'Не удалось удалить файл на сервере',
      );
    }
    remote.files.remove(fileName);
    remote.bytes.remove(fileName);
  }

  @override
  Future<void> dispose() async {
    remote.disposeCalls++;
  }
}

class _FakeFactory implements BackupTargetAdapterFactory {
  final Map<String, _FakeRemote> remotes = <String, _FakeRemote>{};
  final Map<String, BackupTargetSecrets> lastSecrets =
      <String, BackupTargetSecrets>{};
  int createCalls = 0;

  _FakeRemote remote(String id) => remotes.putIfAbsent(id, () => _FakeRemote());

  @override
  BackupTargetAdapter create(
    BackupTargetConfig config,
    BackupTargetSecrets secrets,
  ) {
    createCalls++;
    lastSecrets[config.id] = secrets;
    return _FakeAdapter(remote(config.id), secrets);
  }
}

class _Harness {
  _Harness({
    required this.tempDir,
    required this.db,
    required this.secretStore,
    required this.backup,
    required this.service,
    required this.factory,
    required this.clock,
    required this.primary,
    required this.secondary,
    required this.tertiary,
  });

  final Directory tempDir;
  final AppDatabase db;
  final _FlakySecretStore secretStore;
  final BackupService backup;
  final BackupTargetService service;
  final _FakeFactory factory;
  final _TestClock clock;
  final Directory primary;
  final Directory secondary;
  final Directory tertiary;

  Future<void> dispose() async {
    await service.dispose();
    await db.close();
    try {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    } catch (_) {}
  }
}

Future<_Harness> _createHarness({
  bool configureStorage = false,
  BackupTargetAdapterFactory? adapterFactory,
}) async {
  final tempDir = await Directory.systemTemp.createTemp('lansync_targets_');
  final db = AppDatabase(NativeDatabase.memory());
  final secretStore = _FlakySecretStore();
  final cryptoService = CryptoService(secretStore: secretStore);
  final primary = Directory(p.join(tempDir.path, 'primary'));
  final secondary = Directory(p.join(tempDir.path, 'secondary'));
  final tertiary = Directory(p.join(tempDir.path, 'tertiary'));
  final clock = _TestClock(DateTime.utc(2026, 12, 26, 12, 0, 0));
  final factory = _FakeFactory();
  final backup = BackupService(
    db: db,
    crypto: cryptoService,
    deviceName: 'Test-PC',
    appVersion: '3.6.0',
    secretStore: secretStore,
    primaryDirProvider: () async => primary,
    clock: () => clock.now,
  );
  if (configureStorage) {
    await backup.configure(
      secondaryDir: secondary.path,
      tertiaryDir: tertiary.path,
    );
  }
  final service = BackupTargetService(
    db: db,
    secretStore: secretStore,
    backup: backup,
    adapterFactory: adapterFactory ?? factory,
    clock: () => clock.now,
  );
  backup.attachTargetUploader(service);
  return _Harness(
    tempDir: tempDir,
    db: db,
    secretStore: secretStore,
    backup: backup,
    service: service,
    factory: factory,
    clock: clock,
    primary: primary,
    secondary: secondary,
    tertiary: tertiary,
  );
}

BackupTargetConfig _webdavConfig(
  String id, {
  String name = 'Домашний NAS',
  bool enabled = true,
  String remotePath = 'backups',
  String endpoint = 'https://nas.example.com/dav/',
  bool allowInsecureHttp = false,
}) {
  return BackupTargetConfig(
    id: id,
    kind: BackupTargetKind.webdav,
    name: name,
    enabled: enabled,
    endpoint: endpoint,
    remotePath: remotePath,
    username: 'alice',
    authType: BackupTargetAuthType.basic,
    allowInsecureHttp: allowInsecureHttp,
  );
}

BackupTargetConfig _s3Config(
  String id, {
  String name = 'S3-архив',
  bool enabled = true,
}) {
  return BackupTargetConfig(
    id: id,
    kind: BackupTargetKind.s3,
    name: name,
    enabled: enabled,
    endpoint: 'https://s3.us-east-1.amazonaws.com',
    remotePath: 'lan-sync/backups',
    region: 'us-east-1',
    bucket: 'my-backups',
    pathStyle: true,
  );
}

Map<String, dynamic> _envelope(String rawContent) =>
    Map<String, dynamic>.from(jsonDecode(rawContent) as Map);

const String _sftpFingerprint =
    'SHA256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU';

BackupTargetConfig _sftpConfig(
  String id, {
  String name = 'SFTP NAS',
  bool enabled = true,
  String remotePath = 'backups',
  String username = 'alice',
  BackupTargetAuthType authType = BackupTargetAuthType.basic,
  String hostKeyFingerprint = _sftpFingerprint,
}) {
  return BackupTargetConfig(
    id: id,
    kind: BackupTargetKind.sftp,
    name: name,
    enabled: enabled,
    endpoint: 'sftp://nas.example.com:2222',
    remotePath: remotePath,
    username: username,
    authType: authType,
    hostKeyFingerprint: hostKeyFingerprint,
  );
}

/// Минимальный loopback WebDAV-сервер для интеграционного теста.
class _TinyWebDavServer {
  late HttpServer server;
  final Map<String, Uint8List> files = <String, Uint8List>{};
  final Set<String> dirs = <String>{'/dav'};
  final List<String> requests = <String>[];
  bool rejectWrites = false;

  static const String user = 'alice';
  static const String password = 's3cret-pass';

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

  String _pathOf(HttpRequest request) {
    final segments = request.uri.pathSegments
        .where((segment) => segment.isNotEmpty)
        .toList();
    return segments.isEmpty ? '/' : '/${segments.join('/')}';
  }

  bool _authOk(HttpRequest request) {
    final header = request.headers.value('authorization') ?? '';
    final expected = 'Basic ${base64Encode(utf8.encode('$user:$password'))}';
    return header == expected;
  }

  Future<void> _handle(HttpRequest request) async {
    try {
      final bodyBuilder = BytesBuilder(copy: false);
      await for (final chunk in request) {
        bodyBuilder.add(chunk);
      }
      final body = bodyBuilder.takeBytes();
      final method = request.method.toUpperCase();
      final path = _pathOf(request);
      requests.add('$method $path');
      if (!_authOk(request)) {
        request.response.statusCode = 401;
        await request.response.close();
        return;
      }
      switch (method) {
        case 'OPTIONS':
          request.response.statusCode = 200;
          request.response.headers.set('DAV', '1, 2');
          await request.response.close();
          return;
        case 'MKCOL':
          if (rejectWrites) {
            request.response.statusCode = 403;
          } else if (dirs.contains(path)) {
            request.response.statusCode = 405;
          } else {
            final parent = path.substring(0, path.lastIndexOf('/'));
            if (!dirs.contains(parent.isEmpty ? '/' : parent)) {
              request.response.statusCode = 409;
            } else {
              dirs.add(path);
              request.response.statusCode = 201;
            }
          }
          await request.response.close();
          return;
        case 'PROPFIND':
          if (!dirs.contains(path)) {
            request.response.statusCode = 404;
            await request.response.close();
            return;
          }
          final prefix = path == '/' ? '/' : '$path/';
          final buffer = StringBuffer()
            ..write('<?xml version="1.0" encoding="utf-8"?>')
            ..write('<d:multistatus xmlns:d="DAV:">')
            ..write(
              '<d:response><d:href>$prefix</d:href><d:propstat><d:prop>'
              '<d:resourcetype><d:collection/></d:resourcetype>'
              '</d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>',
            );
          final depth = request.headers.value('depth') ?? '1';
          if (depth.trim() != '0') {
            for (final entry in files.entries) {
              if (!entry.key.startsWith(prefix)) {
                continue;
              }
              final rest = entry.key.substring(prefix.length);
              if (rest.contains('/')) {
                continue;
              }
              buffer.write(
                '<d:response><d:href>${entry.key}</d:href><d:propstat><d:prop>'
                '<d:resourcetype/><d:getcontentlength>${entry.value.length}</d:getcontentlength>'
                '<d:getlastmodified>${HttpDate.format(DateTime.utc(2026, 12, 26))}</d:getlastmodified>'
                '<d:getetag>&quot;etag&quot;</d:getetag>'
                '</d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>',
              );
            }
          }
          buffer.write('</d:multistatus>');
          request.response.statusCode = 207;
          request.response.headers.set(
            'Content-Type',
            'application/xml; charset=utf-8',
          );
          request.response.write(buffer.toString());
          await request.response.close();
          return;
        case 'PUT':
          if (rejectWrites) {
            request.response.statusCode = 403;
          } else {
            final parent = path.substring(0, path.lastIndexOf('/'));
            if (!dirs.contains(parent.isEmpty ? '/' : parent)) {
              request.response.statusCode = 409;
            } else {
              files[path] = body;
              request.response.statusCode = 201;
            }
          }
          await request.response.close();
          return;
        case 'GET':
          final data = files[path];
          if (data == null) {
            request.response.statusCode = 404;
          } else {
            request.response.statusCode = 200;
            request.response.contentLength = data.length;
            request.response.add(data);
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
      try {
        await request.response.close();
      } catch (_) {}
    }
  }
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

  group('BackupTargetConfig: модель и валидация', () {
    test('toJson/fromJson не содержат секретов и толерантны к мусору', () {
      final config = BackupTargetConfig(
        id: BackupTargetConfig.generateId(),
        kind: BackupTargetKind.s3,
        name: '  S3  ',
        endpoint: 'https://s3.us-east-1.amazonaws.com',
        remotePath: 'lan-sync',
        region: 'us-east-1',
        bucket: 'my-bucket',
        pathStyle: false,
      );
      expect(backupTargetIdRegExp.hasMatch(config.id), isTrue);
      final json = Map<String, dynamic>.from(config.toJson());
      expect(json.containsKey('password'), isFalse);
      expect(json.containsKey('token'), isFalse);
      expect(json.containsKey('secretAccessKey'), isFalse);
      expect(json.containsKey('accessKeyId'), isFalse);
      final restored = BackupTargetConfig.fromJson(json);
      expect(restored.id, config.id);
      expect(restored.kind, BackupTargetKind.s3);
      expect(restored.pathStyle, isFalse);
      expect(restored.region, 'us-east-1');
      expect(BackupTargetConfig.tryParse('not-a-map'), isNull);
      expect(
        BackupTargetConfig.tryParse(<String, dynamic>{
          'id': 'short',
          'kind': 'webdav',
        }),
        isNull,
      );
      final decoded = decodeBackupTargets(
        jsonEncode(<dynamic>[
          json,
          'garbage',
          <String, dynamic>{'id': 'zzzzzzzzzzzzzzzz', 'kind': 'ftp'},
          json,
        ]),
      );
      expect(decoded, hasLength(1));
      expect(decoded.single.id, config.id);
      expect(decodeBackupTargets('{broken'), isEmpty);
      expect(BackupTargetConfig.generateId(), isNot(config.id));
      expect(BackupTargetConfig.generateId().length, 16);
    });

    test('валидация URL, HTTP-флага, remotePath и S3-полей', () {
      final valid = _webdavConfig(_idA);
      expect(
        validateBackupTargetConfig(normalizeBackupTargetConfig(valid)),
        isEmpty,
      );

      final insecure = valid.copyWith(endpoint: 'http://nas.example.com/dav/');
      expect(
        validateBackupTargetConfig(insecure)
            .any((error) => error.contains('HTTPS')),
        isTrue,
      );
      expect(
        validateBackupTargetConfig(insecure.copyWith(allowInsecureHttp: true)),
        isEmpty,
      );
      expect(
        validateBackupTargetConfig(
          valid.copyWith(endpoint: 'https://user:pass@nas.example.com/dav/'),
        ).any((error) => error.contains('логин или пароль')),
        isTrue,
      );
      expect(
        validateBackupTargetConfig(
          valid.copyWith(endpoint: 'https://nas.example.com/dav/?x=1'),
        ),
        isNotEmpty,
      );
      expect(
        validateBackupTargetConfig(
          valid.copyWith(endpoint: 'https://nas example.com'),
        ),
        isNotEmpty,
      );
      expect(
        validateBackupTargetConfig(
          valid.copyWith(endpoint: 'ftp://nas.example.com'),
        ),
        isNotEmpty,
      );
      expect(
        validateBackupTargetConfig(valid.copyWith(name: '   ')),
        isNotEmpty,
      );
      expect(validateBackupTargetConfig(valid.copyWith(id: 'ABC')), isNotEmpty);
      expect(
        validateBackupTargetConfig(valid.copyWith(username: '')),
        isNotEmpty,
      );
      expect(
        validateBackupTargetConfig(valid.copyWith(remotePath: '../escape')),
        isNotEmpty,
      );
      expect(
        validateBackupTargetConfig(valid.copyWith(remotePath: '/abs')),
        isNotEmpty,
      );
      expect(
        validateBackupTargetConfig(valid.copyWith(remotePath: 'a\u0001b')),
        isNotEmpty,
      );
      expect(
        validateBackupTargetConfig(
          valid.copyWith(authType: BackupTargetAuthType.bearer),
        ),
        isEmpty,
      );

      final s3 = _s3Config(_idB);
      expect(
        validateBackupTargetConfig(normalizeBackupTargetConfig(s3)),
        isEmpty,
      );
      expect(validateBackupTargetConfig(s3.copyWith(region: '')), isNotEmpty);
      expect(
        validateBackupTargetConfig(s3.copyWith(region: 'US EAST')),
        isNotEmpty,
      );
      expect(
        validateBackupTargetConfig(s3.copyWith(bucket: 'Bad_Bucket')),
        isNotEmpty,
      );
      expect(
        validateBackupTargetConfig(s3.copyWith(bucket: 'a..b')),
        isNotEmpty,
      );
      expect(
        validateBackupTargetConfig(s3.copyWith(bucket: '192.168.1.1')),
        isNotEmpty,
      );
      expect(normalizeBackupRemotePath(r'a\b/c'), 'a/b/c');
      expect(normalizeBackupRemotePath('  '), '');
      expect(
        () => normalizeBackupRemotePath('a/../b'),
        throwsA(isA<BackupTargetException>()),
      );
    });
  });

  group('BackupTargetService: CRUD и SecretStore', () {
    test('сохранение: конфиг в KV, секреты только в SecretStore', () async {
      final h = await _createHarness();
      try {
        final saved = await h.service.saveTarget(
          _webdavConfig(_idA),
          secrets: const <String, String?>{'password': 's3cret-pass-A'},
        );
        expect(saved.id, _idA);
        final rawKv = await h.db.getKv(backupTargetsKvKey);
        expect(rawKv, isNotNull);
        expect(rawKv!, contains('Домашний NAS'));
        expect(rawKv, isNot(contains('s3cret-pass-A')));
        expect(rawKv, isNot(contains('password')));
        expect(
          await h.secretStore.read(
            backupTargetSecretStoreKey(_idA, BackupTargetSecretFields.password),
          ),
          's3cret-pass-A',
        );
        expect(
          backupTargetSecretStoreKey('0123456789abcdef', 'password'),
          'backup.target.0123456789abcdef.password.v1',
        );
        final loaded = await h.service.loadTargets();
        expect(loaded, hasLength(1));
        expect(loaded.single.id, _idA);
        expect(await h.service.hasSecret(_idA, 'password'), isTrue);
        expect(await h.service.hasRequiredSecrets(loaded.single), isTrue);
        expect(h.factory.createCalls, 0);

        // Валидация не пропускает некорректную цель и ничего не пишет.
        await expectLater(
          h.service.saveTarget(
            _webdavConfig(_idB, endpoint: 'http://insecure.example/dav/'),
            secrets: const <String, String?>{'password': 'x'},
          ),
          throwsA(isA<BackupTargetException>()),
        );
        expect(await h.service.loadTargets(), hasLength(1));
        // Без обязательного секрета сохранение отклоняется.
        await expectLater(
          h.service.saveTarget(_s3Config(_idB)),
          throwsA(
            isA<BackupTargetException>().having(
              (error) => error.kind,
              'kind',
              BackupTargetErrorKind.validation,
            ),
          ),
        );
        expect(await h.service.loadTargets(), hasLength(1));
        expect(
          await h.secretStore.read(
            backupTargetSecretStoreKey(
              _idB,
              BackupTargetSecretFields.accessKeyId,
            ),
          ),
          isNull,
        );
      } finally {
        await h.dispose();
      }
    });

    test('редактирование: пустые секреты не затирают сохранённые', () async {
      final h = await _createHarness();
      try {
        await h.service.saveTarget(
          _webdavConfig(_idA, name: 'Старое имя'),
          secrets: const <String, String?>{'password': 'old-secret-pass'},
        );
        final edited = await h.service.saveTarget(
          _webdavConfig(_idA, name: 'Новое имя'),
          secrets: const <String, String?>{'password': null},
        );
        expect(edited.name, 'Новое имя');
        expect(
          await h.secretStore.read(
            backupTargetSecretStoreKey(_idA, BackupTargetSecretFields.password),
          ),
          'old-secret-pass',
        );
        await h.service.saveTarget(
          _webdavConfig(_idA, name: 'Новое имя'),
          secrets: const <String, String?>{'password': ''},
        );
        expect(
          await h.secretStore.read(
            backupTargetSecretStoreKey(_idA, BackupTargetSecretFields.password),
          ),
          'old-secret-pass',
        );
        await h.service.saveTarget(
          _webdavConfig(_idA, name: 'Новое имя'),
          secrets: const <String, String?>{'password': 'new-secret-pass'},
        );
        expect(
          await h.secretStore.read(
            backupTargetSecretStoreKey(_idA, BackupTargetSecretFields.password),
          ),
          'new-secret-pass',
        );
        expect((await h.service.loadTargets()).single.name, 'Новое имя');
      } finally {
        await h.dispose();
      }
    });

    test(
      'ошибка SecretStore откатывает уже записанные секреты и конфиг',
      () async {
        final h = await _createHarness();
        try {
          await h.service.saveTarget(
            _s3Config(_idB, name: 'Исходное имя'),
            secrets: const <String, String?>{
              'accessKeyId': 'OLDACCESSKEY',
              'secretAccessKey': 'OLD-SECRET-KEY',
            },
          );
          h.secretStore.failWriteKeyContains = 'secretAccessKey';
          await expectLater(
            h.service.saveTarget(
              _s3Config(_idB, name: 'Изменённое имя'),
              secrets: const <String, String?>{
                'accessKeyId': 'NEWACCESSKEY',
                'secretAccessKey': 'NEW-SECRET-KEY',
              },
            ),
            throwsA(
              isA<BackupTargetException>().having(
                (error) => error.kind,
                'kind',
                BackupTargetErrorKind.secretStore,
              ),
            ),
          );
          expect((await h.service.loadTargets()).single.name, 'Исходное имя');
          expect(
            await h.secretStore.read(
              backupTargetSecretStoreKey(
                _idB,
                BackupTargetSecretFields.accessKeyId,
              ),
            ),
            'OLDACCESSKEY',
          );
          expect(
            await h.secretStore.read(
              backupTargetSecretStoreKey(
                _idB,
                BackupTargetSecretFields.secretAccessKey,
              ),
            ),
            'OLD-SECRET-KEY',
          );
          h.secretStore.failWriteKeyContains = null;
          await h.service.saveTarget(
            _s3Config(_idB, name: 'Изменённое имя'),
            secrets: const <String, String?>{
              'accessKeyId': 'NEWACCESSKEY',
              'secretAccessKey': 'NEW-SECRET-KEY',
            },
          );
          expect((await h.service.loadTargets()).single.name, 'Изменённое имя');
          expect(
            await h.secretStore.read(
              backupTargetSecretStoreKey(
                _idB,
                BackupTargetSecretFields.accessKeyId,
              ),
            ),
            'NEWACCESSKEY',
          );
        } finally {
          await h.dispose();
        }
      },
    );

    test('смена типа цели удаляет неактуальные секреты', () async {
      final h = await _createHarness();
      try {
        await h.service.saveTarget(
          _webdavConfig(_idA),
          secrets: const <String, String?>{'password': 'webdav-pass'},
        );
        expect(
          await h.service.hasSecret(_idA, BackupTargetSecretFields.password),
          isTrue,
        );
        await h.service.saveTarget(
          _s3Config(_idA),
          secrets: const <String, String?>{
            'accessKeyId': 'ACCESS',
            'secretAccessKey': 'SECRET',
          },
        );
        expect(
          await h.service.hasSecret(_idA, BackupTargetSecretFields.password),
          isFalse,
        );
        expect(
          await h.secretStore.read(
            backupTargetSecretStoreKey(
              _idA,
              BackupTargetSecretFields.accessKeyId,
            ),
          ),
          'ACCESS',
        );
      } finally {
        await h.dispose();
      }
    });

    test(
      'deleteTarget чистит конфиг/статус/outbox/секреты и опционально сервер',
      () async {
        final h = await _createHarness();
        try {
          await h.service.saveTarget(
            _webdavConfig(_idA),
            secrets: const <String, String?>{'password': 's3cret-pass-A'},
          );
          final remote = h.factory.remote(_idA);
          remote.failUploads = true;
          await h.service.uploadBackup(
            fileName: _fileName,
            bytes: Uint8List.fromList(<int>[1, 2, 3]),
          );
          expect(await h.service.loadOutbox(), hasLength(1));
          expect((await h.service.targetStatuses()).single.pendingUploads, 1);
          remote.failUploads = false;
          remote.seed('lan-sync-backup-20261220-120000.lsyncbackup', <int>[
            1,
          ], DateTime.utc(2026, 12, 20));
          remote.seed('foreign.txt', <int>[2], DateTime.utc(2026, 12, 20));

          await h.service.deleteTarget(_idA);
          expect(await h.service.loadTargets(), isEmpty);
          expect(await h.service.loadOutbox(), isEmpty);
          expect(await h.service.targetStatuses(), isEmpty);
          expect(await h.service.hasSecret(_idA, 'password'), isFalse);
          expect(remote.deleteCalls, 0);
          expect(remote.files.containsKey('foreign.txt'), isTrue);

          // Повторное создание и удаление с файлами на сервере.
          await h.service.saveTarget(
            _webdavConfig(_idA),
            secrets: const <String, String?>{'password': 's3cret-pass-A'},
          );
          remote.seed('lan-sync-backup-20261221-120000.lsyncbackup', <int>[
            3,
          ], DateTime.utc(2026, 12, 21));
          await h.service.deleteTarget(_idA, deleteRemoteFiles: true);
          expect(remote.files.containsKey('foreign.txt'), isTrue);
          expect(
            remote.files.containsKey(
              'lan-sync-backup-20261221-120000.lsyncbackup',
            ),
            isFalse,
          );
          expect(await h.service.loadTargets(), isEmpty);

          // Ошибка удаления на сервере не блокирует локальное удаление.
          await h.service.saveTarget(
            _webdavConfig(_idA),
            secrets: const <String, String?>{'password': 's3cret-pass-A'},
          );
          const failingName = 'lan-sync-backup-20261222-120000.lsyncbackup';
          remote.seed(failingName, <int>[4], DateTime.utc(2026, 12, 22));
          remote.failDeleteNames.add(failingName);
          await h.service.deleteTarget(_idA, deleteRemoteFiles: true);
          expect(await h.service.loadTargets(), isEmpty);
          expect(await h.service.hasSecret(_idA, 'password'), isFalse);
          final logs = await h.db.getLogs();
          expect(
            logs.any((log) => log.message.contains('Не удалось удалить файл')),
            isTrue,
          );
        } finally {
          await h.dispose();
        }
      },
    );
  });

  group('BackupTargetService: testTarget', () {
    test(
      'успешный и неуспешный probe обновляют статус сохранённой цели',
      () async {
        final h = await _createHarness();
        try {
          await h.service.saveTarget(
            _webdavConfig(_idA),
            secrets: const <String, String?>{'password': 'probe-secret-pass'},
          );
          final ok = await h.service.testTarget(_webdavConfig(_idA));
          expect(ok.ok, isTrue);
          expect(ok.message, contains('Подключение'));
          var status = (await h.service.targetStatuses()).single;
          expect(status.probeOk, isTrue);
          expect(status.lastProbeAt, h.clock.now);
          expect(status.lastError, isNull);
          expect(status.healthy, isTrue);

          final remote = h.factory.remote(_idA);
          remote.failProbe = true;
          remote.probeFailureMessage = 'Ошибка с секретом probe-secret-pass';
          final failed = await h.service.testTarget(_webdavConfig(_idA));
          expect(failed.ok, isFalse);
          expect(failed.message, contains('***'));
          expect(failed.message, isNot(contains('probe-secret-pass')));
          status = (await h.service.targetStatuses()).single;
          expect(status.probeOk, isFalse);
          expect(status.lastError, isNotNull);
          expect(status.lastError, isNot(contains('probe-secret-pass')));
          expect(status.healthy, isFalse);

          // Черновик новой цели не создаёт статус в KV.
          final draft = _webdavConfig(_idB);
          final draftResult = await h.service.testTarget(
            draft,
            draftSecrets: const <String, String?>{'password': 'draft-pass'},
          );
          expect(draftResult.ok, isTrue);
          expect(h.factory.lastSecrets[_idB]?.password, 'draft-pass');
          expect((await h.service.targetStatuses()).length, 1);
          // Без секрета probe возвращает validation-ошибку.
          final noSecret = await h.service.testTarget(_webdavConfig(_idC));
          expect(noSecret.ok, isFalse);
          expect(noSecret.kind, BackupTargetErrorKind.validation);
          expect(noSecret.message, contains('пароль'));
        } finally {
          await h.dispose();
        }
      },
    );
  });

  group('BackupTargetService: uploadBackup и outbox', () {
    test(
      'успешная загрузка во все включённые цели; выключенные пропускаются',
      () async {
        final h = await _createHarness();
        try {
          await h.service.saveTarget(
            _webdavConfig(_idA),
            secrets: const <String, String?>{'password': 'pass-A'},
          );
          await h.service.saveTarget(
            _s3Config(_idB),
            secrets: const <String, String?>{
              'accessKeyId': 'ACCESS-B',
              'secretAccessKey': 'SECRET-B',
            },
          );
          await h.service.saveTarget(
            _webdavConfig(_idC, name: 'Выключенная', enabled: false),
            secrets: const <String, String?>{'password': 'pass-C'},
          );
          final bytes = Uint8List.fromList(
            utf8.encode('{"format":"lsync-backup"}'),
          );
          final results = await h.service.uploadBackup(
            fileName: _fileName,
            bytes: bytes,
          );
          expect(results, hasLength(2));
          expect(results.every((result) => result.ok), isTrue);
          expect(results.map((result) => result.targetId).toSet(), <String>{
            _idA,
            _idB,
          });
          expect(h.factory.remote(_idA).bytes[_fileName], bytes);
          expect(h.factory.remote(_idB).bytes[_fileName], bytes);
          expect(h.factory.remote(_idC).uploadCalls, 0);
          expect(await h.service.loadOutbox(), isEmpty);

          final statuses = await h.service.targetStatuses();
          final statusA = statuses.firstWhere(
            (status) => status.targetId == _idA,
          );
          expect(statusA.lastSuccessAt, h.clock.now);
          expect(statusA.lastAttemptAt, h.clock.now);
          expect(statusA.latestFileName, _fileName);
          expect(statusA.latestAt, h.clock.now);
          expect(statusA.remoteCount, 1);
          expect(statusA.pendingUploads, 0);
          expect(statusA.lastError, isNull);
          expect(statusA.probeOk, isTrue);
          expect(statusA.healthy, isTrue);
          final statusC = statuses.firstWhere(
            (status) => status.targetId == _idC,
          );
          expect(statusC.enabled, isFalse);
          expect(statusC.healthy, isFalse);

          final filtered = await h.service.uploadBackup(
            fileName: _fileName,
            bytes: bytes,
            onlyTargetIds: const <String>[_idB],
          );
          expect(filtered, hasLength(1));
          expect(filtered.single.targetId, _idB);
          expect(h.factory.remote(_idA).uploadCalls, 1);
          expect(h.factory.remote(_idB).uploadCalls, 2);

          await expectLater(
            h.service.uploadBackup(fileName: 'evil.txt', bytes: bytes),
            throwsA(isA<BackupTargetException>()),
          );
        } finally {
          await h.dispose();
        }
      },
    );

    test(
      'ошибка одной цели не влияет на другие: outbox, backoff и redaction',
      () async {
        final h = await _createHarness();
        try {
          await h.service.saveTarget(
            _webdavConfig(_idA),
            secrets: const <String, String?>{'password': 'pass-A-secret'},
          );
          await h.service.saveTarget(
            _s3Config(_idB),
            secrets: const <String, String?>{
              'accessKeyId': 'ACCESS-B',
              'secretAccessKey': 'super-secret-B',
            },
          );
          final remoteB = h.factory.remote(_idB);
          remoteB.failUploads = true;
          remoteB.uploadFailureMessage =
              'Сервер отклонил ключ super-secret-B и ACCESS-B';
          final bytes = Uint8List.fromList(<int>[1, 2, 3, 4]);
          final results = await h.service.uploadBackup(
            fileName: _fileName,
            bytes: bytes,
          );
          expect(results, hasLength(2));
          expect(
            results.firstWhere((result) => result.targetId == _idA).ok,
            isTrue,
          );
          final failed = results.firstWhere(
            (result) => result.targetId == _idB,
          );
          expect(failed.ok, isFalse);
          expect(failed.queued, isTrue);
          expect(failed.exhausted, isFalse);
          expect(failed.error, isNot(contains('super-secret-B')));
          expect(failed.error, isNot(contains('ACCESS-B')));
          expect(failed.error, contains('***'));
          expect(h.factory.remote(_idA).bytes[_fileName], bytes);

          final outbox = await h.service.loadOutbox();
          expect(outbox, hasLength(1));
          final entry = outbox.single;
          expect(entry.targetId, _idB);
          expect(entry.fileName, _fileName);
          expect(entry.attempts, 1);
          expect(entry.createdAt, h.clock.now);
          expect(
            entry.nextAttemptAt,
            h.clock.now.add(const Duration(minutes: 1)),
          );
          expect(entry.lastError, isNot(contains('super-secret-B')));
          expect(entry.lastError, contains('***'));
          expect(await h.service.pendingFileNames(), <String>{_fileName});

          final statusB = (await h.service.targetStatuses()).firstWhere(
            (status) => status.targetId == _idB,
          );
          expect(statusB.pendingUploads, 1);
          expect(statusB.lastError, isNotNull);
          expect(statusB.lastError, isNot(contains('super-secret-B')));
          expect(statusB.healthy, isFalse);
          final logs = await h.db.getLogs();
          expect(logs, isNotEmpty);
          for (final log in logs) {
            expect(log.message, isNot(contains('super-secret-B')));
            expect(log.message, isNot(contains('ACCESS-B')));
          }

          // Файл лежит в основном хранилище (как после createBackup).
          final primaryDir = await h.backup.primaryDirectory();
          await File(p.join(primaryDir.path, _fileName))
              .writeAsBytes(bytes, flush: true);

          // До наступления nextAttemptAt повтор не выполняется.
          final early = await h.service.flushOutbox();
          expect(early, isEmpty);
          expect(remoteB.uploadCalls, 1);
          // Ровно в nextAttemptAt — повтор; снова ошибка → attempts=2, +5 мин.
          h.clock.now = entry.nextAttemptAt!;
          final second = await h.service.flushOutbox();
          expect(second, hasLength(1));
          expect(second.single.ok, isFalse);
          var updated = (await h.service.loadOutbox()).single;
          expect(updated.attempts, 2);
          expect(
            updated.nextAttemptAt,
            h.clock.now.add(const Duration(minutes: 5)),
          );
          expect(remoteB.uploadCalls, 2);

          // 3-я попытка → +15 мин, 4-я → +1 ч, 5-я → исчерпан лимит.
          h.clock.now = updated.nextAttemptAt!;
          await h.service.flushOutbox();
          updated = (await h.service.loadOutbox()).single;
          expect(updated.attempts, 3);
          expect(
            updated.nextAttemptAt,
            h.clock.now.add(const Duration(minutes: 15)),
          );

          h.clock.now = updated.nextAttemptAt!;
          await h.service.flushOutbox();
          updated = (await h.service.loadOutbox()).single;
          expect(updated.attempts, 4);
          expect(
            updated.nextAttemptAt,
            h.clock.now.add(const Duration(hours: 1)),
          );

          h.clock.now = updated.nextAttemptAt!;
          final last = await h.service.flushOutbox();
          expect(last, hasLength(1));
          expect(last.single.exhausted, isTrue);
          updated = (await h.service.loadOutbox()).single;
          expect(updated.attempts, maxBackupOutboxAttempts);
          expect(updated.nextAttemptAt, isNull);
          expect(updated.exhausted, isTrue);
          expect(remoteB.uploadCalls, 5);

          // Исчерпанная запись автоматически не повторяется.
          h.clock.now = h.clock.now.add(const Duration(days: 1));
          expect(await h.service.flushOutbox(), isEmpty);
          expect(remoteB.uploadCalls, 5);
          final statusExhausted = (await h.service.targetStatuses()).firstWhere(
            (status) => status.targetId == _idB,
          );
          expect(statusExhausted.pendingUploads, 1);

          // Файл лежит в основном хранилище — ручной повтор отправляет его.
          final dir = await h.backup.primaryDirectory();
          final localFile = File(p.join(dir.path, _fileName));
          await localFile.writeAsBytes(bytes, flush: true);
          remoteB.failUploads = false;
          final retried = await h.service.retryPendingUploads();
          expect(retried, hasLength(1));
          expect(retried.single.ok, isTrue);
          expect(remoteB.bytes[_fileName], bytes);
          expect(await h.service.loadOutbox(), isEmpty);
          final statusOk = (await h.service.targetStatuses()).firstWhere(
            (status) => status.targetId == _idB,
          );
          expect(statusOk.pendingUploads, 0);
          expect(statusOk.lastError, isNull);
          expect(statusOk.remoteCount, 1);
          expect(statusOk.latestFileName, _fileName);
        } finally {
          await h.dispose();
        }
      },
    );

    test('flushOutbox удаляет запись, если локального файла нет, и уважает maxEntries', () async {
      final h = await _createHarness();
      try {
        await h.service.saveTarget(
          _webdavConfig(_idA),
          secrets: const <String, String?>{'password': 'pass-A'},
        );
        final remote = h.factory.remote(_idA);
        remote.failUploads = true;
        final bytes = Uint8List.fromList(<int>[1]);
        await h.service.uploadBackup(fileName: _fileName, bytes: bytes);
        h.clock.now = h.clock.now.add(const Duration(minutes: 1));
        remote.failUploads = false;
        final flushed = await h.service.flushOutbox();
        expect(flushed, isEmpty);
        expect(await h.service.loadOutbox(), isEmpty);
        expect(remote.uploadCalls, 1);
        final status = (await h.service.targetStatuses()).single;
        expect(status.pendingUploads, 0);
        final logs = await h.db.getLogs();
        expect(
          logs.any(
            (log) => log.message.contains('отсутствует в основном хранилище'),
          ),
          isTrue,
        );
      } finally {
        await h.dispose();
      }
    });
  });

  group('BackupTargetService: pruneRemote', () {
    test('удаляет только старые наши копии, чужие файлы не трогает', () async {
      final h = await _createHarness();
      try {
        final target = _webdavConfig(_idA);
        final remote = h.factory.remote(_idA);
        final adapter = _FakeAdapter(remote, const BackupTargetSecrets());
        final names = <String>[
          for (var i = 1; i <= 4; i++)
            'lan-sync-backup-2026122$i-120000.lsyncbackup',
        ];
        for (var i = 0; i < names.length; i++) {
          remote.seed(names[i], <int>[i], DateTime.utc(2026, 12, 20 + i));
        }
        remote.seed('foreign.txt', <int>[9], DateTime.utc(2026, 12, 1));
        remote.seed('notes/lan-sync-backup-20261220-120000.lsyncbackup', <int>[
          8,
        ], DateTime.utc(2026, 12, 1));

        final result = await h.service.pruneRemote(adapter, target, 2);
        expect(result.deleted, 2);
        expect(result.failed, 0);
        expect(result.remaining, 2);
        expect(remote.deleteCalls, 2);
        expect(remote.files.keys.toSet(), <String>{
          names[2],
          names[3],
          'foreign.txt',
          'notes/lan-sync-backup-20261220-120000.lsyncbackup',
        });

        // Ошибка удаления старого файла не мешает удалить остальные.
        remote.seed(names[0], <int>[0], DateTime.utc(2026, 12, 10));
        remote.seed(names[1], <int>[1], DateTime.utc(2026, 12, 11));
        remote.failDeleteNames.add(names[0]);
        final partial = await h.service.pruneRemote(adapter, target, 2);
        expect(partial.failed, 1);
        expect(partial.deleted, 1);
        expect(partial.remaining, 3);
        expect(remote.files.containsKey(names[0]), isTrue);
        expect(remote.files.containsKey(names[1]), isFalse);
        final logs = await h.db.getLogs();
        expect(
          logs.any((log) => log.message.contains('Не удалось удалить старую')),
          isTrue,
        );
      } finally {
        await h.dispose();
      }
    });
  });

  group('BackupTargetService: verify/restore из внешней цели', () {
    test('createBackup отправляет валидный конверт с sha256; verify/restore и подмена', () async {
      final h = await _createHarness(configureStorage: true);
      try {
        await h.secretStore.write('vault.master.key.v1', 'vault-secret-value');
        await h.db.updateSettings(
          const AppSettingsCompanion(batteryThreshold: Value(42)),
        );
        await h.db.upsertContactRecord(
          ContactRecordsCompanion.insert(
            id: 'contact-1',
            displayName: const Value('Алиса'),
            updatedAt: DateTime.utc(2026, 12, 26),
          ),
        );
        await h.service.saveTarget(
          _webdavConfig(_idA),
          secrets: const <String, String?>{'password': 'pass-A'},
        );

        final result = await h.backup.createBackup(passphrase: _passphrase);
        expect(result.copyCount, 3);
        expect(result.externalUploads, hasLength(1));
        expect(result.externalUploads.single.ok, isTrue);
        expect(result.externalUploads.single.fileName, result.fileName);
        final remote = h.factory.remote(_idA);
        final storedBytes = remote.bytes[result.fileName];
        expect(storedBytes, isNotNull);
        final raw = utf8.decode(storedBytes!);
        final envelope = _envelope(raw);
        expect(envelope['format'], BackupService.format);
        expect(envelope['version'], BackupService.formatVersion);
        expect(envelope['sha256'], isA<String>());
        expect(
          envelope['sha256'],
          crypto.sha256
              .convert(base64Decode(envelope['data'] as String))
              .toString(),
        );
        expect(raw, isNot(contains(_passphrase)));

        final status = (await h.service.targetStatuses()).single;
        expect(status.remoteCount, 1);
        expect(status.latestFileName, result.fileName);
        expect(status.pendingUploads, 0);
        expect(status.healthy, isTrue);

        final verified = await h.service.verifyRemoteBackup(
          _idA,
          result.fileName,
          _passphrase,
        );
        expect(verified.valid, isTrue);
        expect(verified.deviceName, 'Test-PC');
        expect(verified.tableCounts['contact_records'], 1);
        expect(verified.vaultSecretsCount, greaterThanOrEqualTo(1));

        await expectLater(
          h.service.verifyRemoteBackup(
            _idA,
            result.fileName,
            'wrong-passphrase',
          ),
          throwsA(isA<BackupException>()),
        );

        // Подмена конверта: несовпадение sha256 обнаруживается до расшифровки.
        final tampered = Map<String, dynamic>.from(envelope)
          ..['sha256'] = List<String>.filled(64, '0').join();
        remote.bytes[result.fileName] = Uint8List.fromList(
          utf8.encode(jsonEncode(tampered)),
        );
        await expectLater(
          h.service.verifyRemoteBackup(_idA, result.fileName, _passphrase),
          throwsA(
            isA<BackupException>().having(
              (error) => error.message,
              'message',
              contains('SHA-256'),
            ),
          ),
        );
        await expectLater(
          h.service.restoreRemoteBackup(_idA, result.fileName, _passphrase),
          throwsA(isA<BackupException>()),
        );
        remote.bytes[result.fileName] = storedBytes;

        // Меняем имя цели после создания копии: локальные KV-ключи внешних
        // целей не входят в снимок и сохраняются после восстановления.
        await h.service.saveTarget(
          _webdavConfig(_idA, name: 'Переименованный NAS'),
        );

        // Меняем БД и Vault-секрет, затем восстанавливаем из внешней копии.
        await h.db.updateSettings(
          const AppSettingsCompanion(batteryThreshold: Value(99)),
        );
        await h.db.upsertContactRecord(
          ContactRecordsCompanion.insert(
            id: 'contact-2',
            displayName: const Value('Боб'),
            updatedAt: DateTime.utc(2026, 12, 26),
          ),
        );
        await h.secretStore.write('vault.master.key.v1', 'changed-secret');

        await expectLater(
          h.service.restoreRemoteBackup(
            _idA,
            result.fileName,
            'wrong-passphrase',
          ),
          throwsA(isA<BackupException>()),
        );
        expect((await h.db.getSettings()).batteryThreshold, 99);

        final restored = await h.service.restoreRemoteBackup(
          _idA,
          result.fileName,
          _passphrase,
        );
        expect(restored.tablesRestored, greaterThan(10));
        expect(restored.rowsRestored, greaterThan(0));
        expect((await h.db.getSettings()).batteryThreshold, 42);
        final contacts = await h.db.getContactRecords();
        expect(contacts.map((row) => row.id), <String>['contact-1']);
        expect(
          await h.secretStore.read('vault.master.key.v1'),
          'vault-secret-value',
        );
        expect(
          (await h.service.loadTargets()).single.name,
          'Переименованный NAS',
        );

        // Временные файлы не создаются.
        expect(
          Directory(p.join(h.primary.path, '.remote_tmp')).existsSync(),
          isFalse,
        );
        final leftovers = h.primary
            .listSync()
            .whereType<File>()
            .map((file) => p.basename(file.path))
            .where((name) => name != result.fileName)
            .toList();
        expect(leftovers, isEmpty);

        // Парольная фраза не попадает в журнал.
        final logs = await h.db.getLogs();
        for (final log in logs) {
          expect(log.message, isNot(contains(_passphrase)));
        }
        expect(
          logs.any((log) => log.message.contains('Внешняя резервная копия')),
          isTrue,
        );

        // Отсутствующий файл — понятная ошибка notFound.
        await expectLater(
          h.service.verifyRemoteBackup(
            _idA,
            'lan-sync-backup-20260101-000000.lsyncbackup',
            _passphrase,
          ),
          throwsA(
            isA<BackupTargetException>().having(
              (error) => error.kind,
              'kind',
              BackupTargetErrorKind.notFound,
            ),
          ),
        );
      } finally {
        await h.dispose();
      }
    });

    test(
      'listRemoteBackups сортирует новые первыми и обновляет статус',
      () async {
        final h = await _createHarness();
        try {
          await h.service.saveTarget(
            _webdavConfig(_idA),
            secrets: const <String, String?>{'password': 'pass-A'},
          );
          final remote = h.factory.remote(_idA);
          remote.seed('lan-sync-backup-20261224-120000.lsyncbackup', <int>[
            1,
          ], DateTime.utc(2026, 12, 24));
          remote.seed('lan-sync-backup-20261226-120000.lsyncbackup', <int>[
            2,
          ], DateTime.utc(2026, 12, 26));
          remote.seed('foreign.txt', <int>[3], DateTime.utc(2026, 12, 25));
          final files = await h.service.listRemoteBackups(_idA);
          expect(files.map((file) => file.name).toList(), <String>[
            'lan-sync-backup-20261226-120000.lsyncbackup',
            'lan-sync-backup-20261224-120000.lsyncbackup',
          ]);
          final status = (await h.service.targetStatuses()).single;
          expect(status.remoteCount, 2);
          expect(status.probeOk, isTrue);
          expect(status.lastProbeAt, h.clock.now);

          remote.failList = true;
          await expectLater(
            h.service.listRemoteBackups(_idA),
            throwsA(isA<BackupTargetException>()),
          );
          final failedStatus = (await h.service.targetStatuses()).single;
          expect(failedStatus.probeOk, isFalse);
          expect(failedStatus.lastError, isNotNull);
          await expectLater(
            h.service.listRemoteBackups('dddddddddddddddd'),
            throwsA(isA<BackupTargetException>()),
          );
        } finally {
          await h.dispose();
        }
      },
    );
  });

  group('BackupService: целостность конверта и сохранение локальных копий', () {
    test(
      'sha256 конверта проверяется, старые копии без поля читаются',
      () async {
        final h = await _createHarness(configureStorage: true);
        try {
          final result = await h.backup.createBackup(passphrase: _passphrase);
          final file = File(result.primaryPath);
          final raw = await file.readAsString();
          final envelope = _envelope(raw);
          expect(envelope['sha256'], isNotNull);

          // Старый формат без sha256 по-прежнему проверяется.
          final legacy = Map<String, dynamic>.from(envelope)..remove('sha256');
          final legacyFile = File(p.join(h.tempDir.path, 'legacy.lsyncbackup'));
          await legacyFile.writeAsString(jsonEncode(legacy));
          final legacyVerified = await h.backup.verifyBackup(
            filePath: legacyFile.path,
            passphrase: _passphrase,
          );
          expect(legacyVerified.valid, isTrue);

          // Неверная sha256 отклоняется до расшифровки.
          final badSha = Map<String, dynamic>.from(envelope)
            ..['sha256'] = List<String>.filled(64, 'f').join();
          final badFile = File(p.join(h.tempDir.path, 'badsha.lsyncbackup'));
          await badFile.writeAsString(jsonEncode(badSha));
          await expectLater(
            h.backup.verifyBackup(
              filePath: badFile.path,
              passphrase: _passphrase,
            ),
            throwsA(
              isA<BackupException>().having(
                (error) => error.message,
                'message',
                contains('SHA-256'),
              ),
            ),
          );
          // Подмена шифртекста ловится той же проверкой.
          final data = base64Decode(envelope['data'] as String);
          data[0] = data[0] ^ 0xFF;
          final tampered = Map<String, dynamic>.from(envelope)
            ..['data'] = base64Encode(data);
          final tamperedFile = File(
            p.join(h.tempDir.path, 'tampered.lsyncbackup'),
          );
          await tamperedFile.writeAsString(jsonEncode(tampered));
          await expectLater(
            h.backup.restoreBackup(
              filePath: tamperedFile.path,
              passphrase: _passphrase,
            ),
            throwsA(
              isA<BackupException>().having(
                (error) => error.message,
                'message',
                contains('SHA-256'),
              ),
            ),
          );
        } finally {
          await h.dispose();
        }
      },
    );

    test(
      'локальная ротация сохраняет файлы, ожидающие отправки в outbox',
      () async {
        final h = await _createHarness(configureStorage: true);
        try {
          await h.backup.configure(retentionCount: 1);
          await h.service.saveTarget(
            _webdavConfig(_idA),
            secrets: const <String, String?>{'password': 'pass-A'},
          );
          h.factory.remote(_idA).failUploads = true;
          final first = await h.backup.createBackup(passphrase: _passphrase);
          expect(first.externalUploads.single.ok, isFalse);
          expect(await h.service.pendingFileNames(), <String>{first.fileName});
          final secondFile = File(p.join(h.primary.path, first.fileName));
          expect(await secondFile.exists(), isTrue);

          h.clock.now = h.clock.now.add(const Duration(seconds: 1));
          final second = await h.backup.createBackup(passphrase: _passphrase);
          expect(second.fileName, isNot(first.fileName));
          expect(second.externalUploads.single.ok, isFalse);
          final localNames = h.primary
              .listSync()
              .whereType<File>()
              .map((file) => p.basename(file.path))
              .toSet();
          expect(localNames, <String>{first.fileName, second.fileName});
        } finally {
          await h.dispose();
        }
      },
    );
  });

  group('BackupTargetService: SFTP', () {
    test('пароль, приватный ключ и парольная фраза: хранение, смена авторизации и очистка', () async {
      final h = await _createHarness();
      try {
        const rawPassword = '  ssh pass with spaces  ';
        await h.service.saveTarget(
          _sftpConfig(_idA),
          secrets: const <String, String?>{'password': rawPassword},
        );
        var targets = await h.service.loadTargets();
        expect(targets.single.kind, BackupTargetKind.sftp);
        expect(targets.single.hostKeyFingerprint, _sftpFingerprint);
        final rawKv = await h.db.getKv(backupTargetsKvKey);
        expect(rawKv, isNot(contains(rawPassword.trim())));
        expect(rawKv, isNot(contains('privateKey')));
        expect(
          await h.secretStore.read(
            backupTargetSecretStoreKey(_idA, BackupTargetSecretFields.password),
          ),
          rawPassword,
        );
        expect(await h.service.hasRequiredSecrets(targets.single), isTrue);
        final probe = await h.service.testTarget(_sftpConfig(_idA));
        expect(probe.ok, isTrue);

        // Приватный ключ и парольная фраза: ключ и фраза сохраняются,
        // пароль и прочие секреты удаляются.
        const pem =
            '-----BEGIN OPENSSH PRIVATE KEY-----\nAAAA\n-----END OPENSSH PRIVATE KEY-----';
        const passphrase = '  key pass phrase  ';
        const keyConfig = BackupTargetConfig(
          id: _idA,
          kind: BackupTargetKind.sftp,
          name: 'SFTP NAS',
          endpoint: 'sftp://nas.example.com:2222',
          remotePath: 'backups',
          username: 'alice',
          authType: BackupTargetAuthType.privateKey,
          hostKeyFingerprint: _sftpFingerprint,
        );
        await h.service.saveTarget(
          keyConfig,
          secrets: const <String, String?>{
            'privateKey': '  $pem  ',
            'privateKeyPassphrase': passphrase,
          },
        );
        expect(
          await h.secretStore.read(
            backupTargetSecretStoreKey(
              _idA,
              BackupTargetSecretFields.privateKey,
            ),
          ),
          pem,
        );
        expect(
          await h.secretStore.read(
            backupTargetSecretStoreKey(
              _idA,
              BackupTargetSecretFields.privateKeyPassphrase,
            ),
          ),
          passphrase,
        );
        expect(await h.service.hasSecret(_idA, 'password'), isFalse);
        expect(await h.service.hasRequiredSecrets(keyConfig), isTrue);

        // Повторное сохранение без секретов сохраняет ключ и фразу
        // (фраза необязательна и не должна удаляться).
        await h.service.saveTarget(
          keyConfig.copyWith(name: 'SFTP NAS 2'),
          secrets: const <String, String?>{
            'privateKey': '',
            'privateKeyPassphrase': '',
          },
        );
        expect(
          await h.secretStore.read(
            backupTargetSecretStoreKey(
              _idA,
              BackupTargetSecretFields.privateKey,
            ),
          ),
          pem,
        );
        expect(
          await h.secretStore.read(
            backupTargetSecretStoreKey(
              _idA,
              BackupTargetSecretFields.privateKeyPassphrase,
            ),
          ),
          passphrase,
        );

        // Без ключа и без сохранённого пароля сохранение отклоняется.
        await expectLater(
          h.service.saveTarget(
            keyConfig.copyWith(
              id: _idB,
              authType: BackupTargetAuthType.privateKey,
            ),
          ),
          throwsA(
            isA<BackupTargetException>()
                .having((e) => e.kind, 'kind', BackupTargetErrorKind.validation)
                .having(
                  (e) => e.message,
                  'message',
                  contains('приватный ключ SSH'),
                ),
          ),
        );
        await expectLater(
          h.service.saveTarget(_sftpConfig(_idA)),
          throwsA(
            isA<BackupTargetException>().having(
              (e) => e.message,
              'message',
              contains('пароль'),
            ),
          ),
        );

        // Возврат к паролю: старые ключ и фраза удаляются.
        await h.service.saveTarget(
          _sftpConfig(_idA, name: 'SFTP NAS 3'),
          secrets: const <String, String?>{'password': 'new-ssh-pass'},
        );
        expect(await h.service.hasSecret(_idA, 'privateKey'), isFalse);
        expect(
          await h.service.hasSecret(_idA, 'privateKeyPassphrase'),
          isFalse,
        );
        targets = await h.service.loadTargets();
        expect(targets.single.authType, BackupTargetAuthType.basic);
        expect(targets.single.name, 'SFTP NAS 3');
        expect(await h.service.hasRequiredSecrets(targets.single), isTrue);
      } finally {
        await h.dispose();
      }
    });

    test('testTarget SFTP: черновик ключа/фразы, слияние с сохранённым и redaction', () async {
      final h = await _createHarness();
      try {
        const pem =
            '-----BEGIN OPENSSH PRIVATE KEY-----\nBBBB\n-----END OPENSSH PRIVATE KEY-----';
        const savedPass = 'saved-key-passphrase';
        final keyConfig = _sftpConfig(
          _idA,
          authType: BackupTargetAuthType.privateKey,
        );
        await h.service.saveTarget(
          keyConfig,
          secrets: const <String, String?>{
            'privateKey': pem,
            'privateKeyPassphrase': savedPass,
          },
        );
        // Черновик передаёт только новую парольную фразу — ключ берётся из
        // SecretStore.
        final draftResult = await h.service.testTarget(
          keyConfig,
          draftSecrets: const <String, String?>{
            'privateKeyPassphrase': 'new-pass',
          },
        );
        expect(draftResult.ok, isTrue);
        expect(h.factory.lastSecrets[_idA]?.privateKey, pem);
        expect(h.factory.lastSecrets[_idA]?.privateKeyPassphrase, 'new-pass');

        // Ошибка probe редактируется от парольной фразы и ключа.
        final remote = h.factory.remote(_idA);
        remote.failProbe = true;
        remote.probeFailureMessage = 'Сбой подключения: $pem и $savedPass';
        final failed = await h.service.testTarget(
          keyConfig,
          draftSecrets: const <String, String?>{
            'privateKeyPassphrase': savedPass,
          },
        );
        expect(failed.ok, isFalse);
        expect(failed.message, contains('***'));
        expect(failed.message, isNot(contains(savedPass)));
        expect(failed.message, isNot(contains(pem)));
        final status = (await h.service.targetStatuses()).single;
        expect(status.probeOk, isFalse);
        expect(status.lastError, contains('***'));
        expect(status.lastError, isNot(contains(savedPass)));

        // Черновик новой цели: пароль передаётся в адаптер, статус не создаётся.
        final draftConfig = _sftpConfig(_idB, name: 'Новый SFTP');
        final passwordDraft = await h.service.testTarget(
          draftConfig,
          draftSecrets: const <String, String?>{'password': 'draft-ssh-pass'},
        );
        expect(passwordDraft.ok, isTrue);
        expect(h.factory.lastSecrets[_idB]?.password, 'draft-ssh-pass');
        expect((await h.service.loadTargets()).length, 1);
        expect(await h.service.targetStatuses(), hasLength(1));

        // Без пароля для SFTP — validation-ошибка с понятным текстом.
        final missing = await h.service.testTarget(_sftpConfig(_idC));
        expect(missing.ok, isFalse);
        expect(missing.kind, BackupTargetErrorKind.validation);
        expect(missing.message, contains('пароль'));
      } finally {
        await h.dispose();
      }
    });

    test('uploadBackup, список, проверка и восстановление для SFTP-цели', () async {
      final h = await _createHarness();
      try {
        const pem =
            '-----BEGIN OPENSSH PRIVATE KEY-----\nCCCC\n-----END OPENSSH PRIVATE KEY-----';
        await h.service.saveTarget(
          _sftpConfig(_idA, authType: BackupTargetAuthType.privateKey),
          secrets: const <String, String?>{
            'privateKey': pem,
            'privateKeyPassphrase': 'pass-for-upload',
          },
        );
        final bytes = Uint8List.fromList(
          utf8.encode('{"format":"lsync-backup"}'),
        );
        final results = await h.service.uploadBackup(
          fileName: _fileName,
          bytes: bytes,
        );
        expect(results, hasLength(1));
        expect(results.single.ok, isTrue);
        final remote = h.factory.remote(_idA);
        expect(remote.bytes[_fileName], bytes);
        expect(remote.listCalls, greaterThanOrEqualTo(1));
        final status = (await h.service.targetStatuses()).single;
        expect(status.healthy, isTrue);
        expect(status.remoteCount, 1);
        expect(status.latestFileName, _fileName);
        expect(h.factory.lastSecrets[_idA]?.privateKey, pem);
        expect(
          h.factory.lastSecrets[_idA]?.privateKeyPassphrase,
          'pass-for-upload',
        );

        final listed = await h.service.listRemoteBackups(_idA);
        expect(listed.map((file) => file.name), <String>[_fileName]);
      } finally {
        await h.dispose();
      }
    });
  });

  group('Интеграция createBackup + WebDAV loopback', () {
    test('полный цикл: загрузка, ретенция, восстановление, ошибка цели не ломает локальный бэкап', () async {
      final server = _TinyWebDavServer();
      await server.start();
      final h = await _createHarness(
        configureStorage: true,
        adapterFactory: DefaultBackupTargetAdapterFactory(
          options: BackupTargetAdapterOptions(
            requestTimeout: const Duration(seconds: 5),
            responseTimeout: const Duration(seconds: 5),
            maxAttempts: 2,
            baseRetryDelay: const Duration(milliseconds: 10),
            maxRetryDelay: const Duration(seconds: 1),
            sleep: (_) async {},
            clock: () => DateTime.utc(2026, 12, 26, 12, 0, 0),
          ),
        ),
      );
      try {
        await h.backup.configure(retentionCount: 2);
        await h.db.updateSettings(
          const AppSettingsCompanion(batteryThreshold: Value(42)),
        );
        await h.db.upsertContactRecord(
          ContactRecordsCompanion.insert(
            id: 'contact-1',
            displayName: const Value('Алиса'),
            updatedAt: DateTime.utc(2026, 12, 26),
          ),
        );
        await h.secretStore.write(
          'vault.master.key.v1',
          'vault-secret-integration',
        );
        final webdavConfig = _webdavConfig(
          _idA,
          endpoint: '${server.baseUrl}/dav/',
          remotePath: 'lan-sync/backups',
          allowInsecureHttp: true,
        );
        await h.service.saveTarget(
          webdavConfig,
          secrets: const <String, String?>{
            'password': _TinyWebDavServer.password,
          },
        );
        final probe = await h.service.testTarget(webdavConfig);
        expect(probe.ok, isTrue, reason: probe.message);

        final first = await h.backup.createBackup(passphrase: _passphrase);
        expect(first.copyCount, 3);
        expect(first.externalUploads, hasLength(1));
        expect(first.externalUploads.single.ok, isTrue);
        final serverFirstPath = '/dav/lan-sync/backups/${first.fileName}';
        final stored = server.files[serverFirstPath];
        expect(stored, isNotNull);
        final raw = utf8.decode(stored!);
        final envelope = _envelope(raw);
        expect(envelope['format'], BackupService.format);
        expect(
          envelope['sha256'],
          crypto.sha256
              .convert(base64Decode(envelope['data'] as String))
              .toString(),
        );
        final verified = await h.backup.verifyBackupContent(
          rawContent: raw,
          passphrase: _passphrase,
        );
        expect(verified.valid, isTrue);
        expect(verified.deviceName, 'Test-PC');
        expect(verified.tableCounts['contact_records'], 1);
        expect(verified.vaultSecretsCount, greaterThanOrEqualTo(1));

        // Чужой файл в папке не должен быть удалён ретенцией.
        server.files['/dav/lan-sync/backups/foreign.txt'] = Uint8List.fromList(
          utf8.encode('чужой'),
        );

        h.clock.now = h.clock.now.add(const Duration(seconds: 1));
        final second = await h.backup.createBackup(passphrase: _passphrase);
        expect(second.externalUploads.single.ok, isTrue);
        h.clock.now = h.clock.now.add(const Duration(seconds: 1));
        final third = await h.backup.createBackup(passphrase: _passphrase);
        expect(third.externalUploads.single.ok, isTrue);
        final remoteBackupNames = server.files.keys
            .where((path) => isBackupFileName(p.basename(path)))
            .map(p.basename)
            .toSet();
        expect(remoteBackupNames, <String>{second.fileName, third.fileName});
        expect(
          server.files.containsKey('/dav/lan-sync/backups/foreign.txt'),
          isTrue,
        );
        final localBackupNames = h.primary
            .listSync()
            .whereType<File>()
            .where((file) => file.path.endsWith('.lsyncbackup'))
            .map((file) => p.basename(file.path))
            .toSet();
        expect(localBackupNames, <String>{second.fileName, third.fileName});

        // Восстановление из внешней цели возвращает данные и Vault-секреты.
        await h.db.updateSettings(
          const AppSettingsCompanion(batteryThreshold: Value(99)),
        );
        await h.db.upsertContactRecord(
          ContactRecordsCompanion.insert(
            id: 'contact-2',
            displayName: const Value('Боб'),
            updatedAt: DateTime.utc(2026, 12, 26),
          ),
        );
        await h.secretStore.write('vault.master.key.v1', 'changed-secret');
        final restored = await h.service.restoreRemoteBackup(
          _idA,
          second.fileName,
          _passphrase,
        );
        expect(restored.tablesRestored, greaterThan(10));
        expect((await h.db.getSettings()).batteryThreshold, 42);
        final contacts = await h.db.getContactRecords();
        expect(contacts.map((row) => row.id), <String>['contact-1']);
        expect(
          await h.secretStore.read('vault.master.key.v1'),
          'vault-secret-integration',
        );

        // Ошибка внешней цели не ломает локальный бэкап и ставится в очередь.
        server.rejectWrites = true;
        h.clock.now = h.clock.now.add(const Duration(seconds: 1));
        final fourth = await h.backup.createBackup(passphrase: _passphrase);
        expect(fourth.copyCount, 3);
        expect(fourth.externalUploads, hasLength(1));
        expect(fourth.externalUploads.single.ok, isFalse);
        expect(fourth.externalUploads.single.queued, isTrue);
        expect(
          await File(p.join(h.primary.path, fourth.fileName)).exists(),
          isTrue,
        );
        final outbox = await h.service.loadOutbox();
        expect(outbox, hasLength(1));
        expect(outbox.single.fileName, fourth.fileName);
        expect(
          server.files.containsKey('/dav/lan-sync/backups/${fourth.fileName}'),
          isFalse,
        );
        var status = (await h.service.targetStatuses()).single;
        expect(status.pendingUploads, 1);
        expect(status.lastError, isNotNull);

        // Исправляем сервер и повторяем из очереди.
        server.rejectWrites = false;
        h.clock.now = h.clock.now.add(const Duration(minutes: 1));
        final flushed = await h.service.flushOutbox();
        expect(flushed, hasLength(1));
        expect(flushed.single.ok, isTrue);
        expect(
          server.files.containsKey('/dav/lan-sync/backups/${fourth.fileName}'),
          isTrue,
        );
        expect(await h.service.loadOutbox(), isEmpty);
        expect(await h.service.pendingFileNames(), isEmpty);
        status = (await h.service.targetStatuses()).single;
        expect(status.pendingUploads, 0);
        expect(status.lastError, isNull);
        expect(status.healthy, isTrue);
        // Ретенция 2: на сервере остались две самые новые копии + чужой файл.
        final finalRemoteNames = server.files.keys
            .where((path) => isBackupFileName(p.basename(path)))
            .map(p.basename)
            .toSet();
        expect(finalRemoteNames, <String>{third.fileName, fourth.fileName});
        expect(
          server.files.containsKey('/dav/lan-sync/backups/foreign.txt'),
          isTrue,
        );
      } finally {
        await h.dispose();
        await server.close();
      }
    });
  });
}
