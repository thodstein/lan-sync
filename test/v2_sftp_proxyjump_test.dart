import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:dartssh2/dartssh2.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/backup/backup_service.dart';
import 'package:lan_sync/core/backup/backup_target.dart';
import 'package:lan_sync/core/backup/backup_target_service.dart';
import 'package:lan_sync/core/backup/targets/backup_target_adapter.dart';
import 'package:lan_sync/core/backup/targets/sftp_target.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';

const String _id = 'a1b2c3d4e5f60718';
const String _fingerprint =
    'SHA256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU';
const String _wrongFingerprint =
    'SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';
const String _backupName = 'lan-sync-backup-20261230-090000.lsyncbackup';

SftpJumpHost _jump(
  String host, {
  int port = 22,
  String username = 'bastion',
  BackupTargetAuthType authType = BackupTargetAuthType.basic,
  String fingerprint = _fingerprint,
  String passwordRef = '',
  String privateKeyRef = '',
  String passphraseRef = '',
}) {
  return SftpJumpHost(
    host: host,
    port: port,
    username: username,
    authType: authType,
    hostKeyFingerprint: fingerprint,
    passwordSecretRef: passwordRef,
    privateKeySecretRef: privateKeyRef,
    passphraseSecretRef: passphraseRef,
  );
}

BackupTargetConfig _config({
  List<SftpJumpHost> jumps = const <SftpJumpHost>[],
}) {
  return BackupTargetConfig(
    id: _id,
    kind: BackupTargetKind.sftp,
    name: 'NAS via bastion',
    endpoint: 'sftp://nas.internal:2222',
    remotePath: 'backups',
    username: 'alice',
    authType: BackupTargetAuthType.basic,
    hostKeyFingerprint: _fingerprint,
    jumpHosts: jumps,
  );
}

class _FakeConnection implements SftpSshConnection {
  _FakeConnection({required this.host, required this.port, required this.via});

  final String host;
  final int port;
  final SftpSshConnection? via;
  bool authenticated = false;
  bool closed = false;

  @override
  Future<void> authenticate(Duration timeout) async {
    authenticated = true;
  }

  @override
  Future<SftpClient> openSftp(Duration timeout) async {
    throw const SftpFailure(SftpFailureKind.protocol, 'fake-open-sftp-reached');
  }

  @override
  Future<SSHSocket> forwardLocal(
    String host,
    int port,
    Duration timeout,
  ) async {
    throw UnimplementedError();
  }

  @override
  Future<void> close() async {
    closed = true;
  }
}

class _FakeDialer implements SftpSshDialer {
  final Map<String, String> actualFingerprints = <String, String>{};
  final List<
    ({
      String host,
      int port,
      String username,
      String fingerprint,
      SftpSshConnection? via,
    })
  >
  calls =
      <
        ({
          String host,
          int port,
          String username,
          String fingerprint,
          SftpSshConnection? via,
        })
      >[];
  final List<_FakeConnection> connections = <_FakeConnection>[];

  @override
  Future<SftpSshConnection> connect({
    required String host,
    required int port,
    required String username,
    required List<SSHIdentity>? identities,
    required String? password,
    required String expectedHostKeyFingerprint,
    required Duration connectTimeout,
    required Duration authTimeout,
    required void Function() onHostKeyMismatch,
    SftpSshConnection? via,
  }) async {
    calls.add((
      host: host,
      port: port,
      username: username,
      fingerprint: expectedHostKeyFingerprint,
      via: via,
    ));
    final actual = actualFingerprints['$host:$port'];
    if (actual != null &&
        !matchesSftpHostKeyFingerprint(
          expectedHostKeyFingerprint,
          utf8.encode(actual),
        )) {
      onHostKeyMismatch();
      throw StateError('host key mismatch');
    }
    final connection = _FakeConnection(host: host, port: port, via: via);
    connections.add(connection);
    return connection;
  }
}

class _FakeSessionServer {
  final Map<String, Uint8List> files = <String, Uint8List>{};
  final Set<String> dirs = <String>{''};
}

class _FakeSession implements SftpSession {
  _FakeSession(this.server, this.settings);

  final _FakeSessionServer server;
  final SftpConnectionSettings settings;
  SftpFailure? connectError;
  bool closed = false;

  String _parent(String path) {
    final index = path.lastIndexOf('/');
    return index < 0 ? '' : path.substring(0, index);
  }

  String _base(String path) {
    final index = path.lastIndexOf('/');
    return index < 0 ? path : path.substring(index + 1);
  }

  @override
  Future<void> connect() async {
    final error = connectError;
    if (error != null) {
      throw error;
    }
  }

  @override
  Future<SftpPathInfo> statPath(String path) async {
    if (path.isEmpty || server.dirs.contains(path)) {
      return const SftpPathInfo(SftpPathType.directory);
    }
    if (server.files.containsKey(path)) {
      return const SftpPathInfo(SftpPathType.file);
    }
    return const SftpPathInfo(SftpPathType.missing);
  }

  @override
  Future<List<SftpDirectoryEntry>> listDirectory(String path) async {
    return <SftpDirectoryEntry>[
      for (final entry in server.files.entries)
        if (_parent(entry.key) == path)
          SftpDirectoryEntry(
            name: _base(entry.key),
            isDirectory: false,
            size: entry.value.length,
          ),
    ];
  }

  @override
  Future<void> ensureDirectory(String path) async {
    var current = '';
    for (final segment in path.split('/')) {
      if (segment.isEmpty) {
        continue;
      }
      current = current.isEmpty ? segment : '$current/$segment';
      server.dirs.add(current);
    }
  }

  @override
  Future<void> uploadFile(
    String path,
    Uint8List bytes, {
    int offset = 0,
  }) async {
    final existing = server.files[path] ?? Uint8List(0);
    final length = offset + bytes.length > existing.length
        ? offset + bytes.length
        : existing.length;
    final combined = Uint8List(length);
    combined.setRange(0, existing.length, existing);
    combined.setRange(offset, offset + bytes.length, bytes);
    server.files[path] = combined;
  }

  @override
  Future<void> renameFile(String oldPath, String newPath) async {
    final data = server.files.remove(oldPath);
    if (data == null) {
      throw const SftpFailure(
        SftpFailureKind.notFound,
        'Файл или папка не найдены на SFTP-сервере',
      );
    }
    server.files[newPath] = data;
  }

  @override
  Future<Uint8List> downloadFile(String path, {required int maxBytes}) async {
    final data = server.files[path];
    if (data == null) {
      throw const SftpFailure(
        SftpFailureKind.notFound,
        'Файл или папка не найдены на SFTP-сервере',
      );
    }
    return Uint8List.fromList(data);
  }

  @override
  Future<void> deleteFile(String path) async {
    server.files.remove(path);
  }

  @override
  Future<void> close() async {
    closed = true;
  }

  @override
  Future<int?> tempFileSize(String path) async => server.files[path]?.length;

  @override
  Future<String> sha256File(String path) async {
    final data = server.files[path];
    if (data == null) {
      throw const SftpFailure(
        SftpFailureKind.notFound,
        'Файл или папка не найдены на SFTP-сервере',
      );
    }
    return crypto.sha256.convert(data).toString();
  }
}

class _FakeSessionFactory {
  _FakeSessionFactory({this.connectError});

  final SftpFailure? connectError;
  final _FakeSessionServer server = _FakeSessionServer();
  final List<SftpConnectionSettings> captured = <SftpConnectionSettings>[];
  final List<_FakeSession> sessions = <_FakeSession>[];

  SftpSession create(SftpConnectionSettings settings) {
    captured.add(settings);
    final session = _FakeSession(server, settings)..connectError = connectError;
    sessions.add(session);
    return session;
  }
}

BackupTargetAdapterOptions _options(_FakeSessionFactory factory) {
  return BackupTargetAdapterOptions(
    requestTimeout: const Duration(milliseconds: 100),
    responseTimeout: const Duration(milliseconds: 100),
    maxAttempts: 1,
    baseRetryDelay: Duration.zero,
    maxRetryDelay: Duration.zero,
    sleep: (_) async {},
    sftpSessionFactory: factory.create,
  );
}

void main() {
  group('SFTP ProxyJump: конфигурация и секреты', () {
    test('сериализация jumpHosts без секретов и обратная совместимость', () {
      final config = _config(
        jumps: <SftpJumpHost>[
          _jump(
            'bastion.example.com',
            port: 2201,
            username: 'jumpuser',
            passwordRef: 'jump0Password',
          ),
          _jump(
            'internal-bastion.lan',
            username: 'keyuser',
            authType: BackupTargetAuthType.privateKey,
          ),
        ],
      );
      final json = Map<String, dynamic>.from(config.toJson());
      final encoded = jsonEncode(json);
      expect(encoded, isNot(contains('secret-password')));
      expect(encoded, isNot(contains('PRIVATE KEY')));
      final jumps = json['jumpHosts'] as List<dynamic>;
      expect(jumps, hasLength(2));
      final first = Map<String, dynamic>.from(jumps[0] as Map);
      expect(first['host'], 'bastion.example.com');
      expect(first['port'], 2201);
      expect(first['username'], 'jumpuser');
      expect(first['hostKeyFingerprint'], _fingerprint);
      expect(first['passwordSecretRef'], 'jump0Password');
      expect(first.containsKey('password'), isFalse);
      expect(first.containsKey('privateKey'), isFalse);
      final second = Map<String, dynamic>.from(jumps[1] as Map);
      expect(second['authType'], 'privateKey');
      expect(second['hostKeyFingerprint'], _fingerprint);
      expect(second.containsKey('password'), isFalse);

      final restored = BackupTargetConfig.fromJson(json);
      expect(restored.jumpHosts, hasLength(2));
      expect(restored.jumpHosts[0].host, 'bastion.example.com');
      expect(restored.jumpHosts[0].port, 2201);
      expect(restored.jumpHosts[1].authType, BackupTargetAuthType.privateKey);

      // Старый конфиг без jump-хостов парсится и сериализуется как раньше.
      final legacyJson = Map<String, dynamic>.from(
        config.copyWith(jumpHosts: const <SftpJumpHost>[]).toJson(),
      );
      expect(legacyJson.containsKey('jumpHosts'), isFalse);
      final legacy = BackupTargetConfig.fromJson(legacyJson);
      expect(legacy.jumpHosts, isEmpty);
      expect(legacy.hasJumpHosts, isFalse);
      expect(validateBackupTargetConfig(legacy), isEmpty);

      // Толерантный разбор одиночных legacy-полей jumpHost*.
      final single = BackupTargetConfig.fromJson(<String, dynamic>{
        ...legacyJson,
        'jumpHost': 'bastion.local',
        'jumpPort': 2222,
        'jumpUsername': 'jump',
        'jumpAuthType': 'basic',
        'jumpHostKeyFingerprint': _fingerprint,
      });
      expect(single.jumpHosts, hasLength(1));
      expect(single.jumpHostName, 'bastion.local');
      expect(single.jumpPort, 2222);
    });

    test('валидация jump-хостов: fingerprint, host, port, auth, ссылки', () {
      final valid = normalizeBackupTargetConfig(
        _config(
          jumps: <SftpJumpHost>[
            _jump(
              ' bastion.example.com ',
              fingerprint:
                  '  sha256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU= ',
            ),
          ],
        ),
      );
      expect(validateBackupTargetConfig(valid), isEmpty);
      expect(valid.jumpHosts.single.host, 'bastion.example.com');
      expect(valid.jumpHosts.single.hostKeyFingerprint, _fingerprint);
      expect(valid.jumpHosts.single.passwordSecretRef, 'jump0Password');
      expect(valid.requiredSecrets, contains('jump0Password'));
      expect(valid.allowedSecrets, containsAll(<String>['jump0Password']));

      List<String> errors(BackupTargetConfig config) =>
          validateBackupTargetConfig(normalizeBackupTargetConfig(config));

      expect(
        errors(_config(jumps: <SftpJumpHost>[_jump('')]))
            .any((e) => e.contains('Укажите адрес jump-сервера #1')),
        isTrue,
      );
      expect(
        errors(_config(jumps: <SftpJumpHost>[_jump('https://bastion')]))
            .any((e) => e.contains('Некорректный адрес jump-сервера #1')),
        isTrue,
      );
      expect(
        errors(_config(jumps: <SftpJumpHost>[_jump('bastion', port: 0)]))
            .any((e) => e.contains('Некорректный порт jump-сервера #1')),
        isTrue,
      );
      expect(
        errors(_config(jumps: <SftpJumpHost>[_jump('bastion', username: '')]))
            .any((e) => e.contains('Укажите логин jump-сервера #1')),
        isTrue,
      );
      expect(
        errors(
          _config(jumps: <SftpJumpHost>[_jump('bastion', fingerprint: '')]),
        ).any((e) => e.contains('Укажите отпечаток ключа jump-сервера #1')),
        isTrue,
      );
      expect(
        errors(
          _config(
            jumps: <SftpJumpHost>[_jump('bastion', fingerprint: 'SHA256:bad')],
          ),
        ).any(
          (e) => e.contains('Некорректный отпечаток ключа jump-сервера #1'),
        ),
        isTrue,
      );
      expect(
        errors(
          _config(
            jumps: <SftpJumpHost>[
              _jump('bastion', authType: BackupTargetAuthType.bearer),
            ],
          ),
        ).any((e) => e.contains('выберите авторизацию по паролю')),
        isTrue,
      );
      expect(
        errors(
          _config(
            jumps: <SftpJumpHost>[
              _jump('a', passwordRef: 'dup'),
              _jump('b', passwordRef: 'dup'),
            ],
          ),
        ).any((e) => e.contains('не должны повторяться')),
        isTrue,
      );
      expect(
        errors(
          _config(jumps: <SftpJumpHost>[_jump('a', passwordRef: 'password')]),
        ).any((e) => e.contains('не должны повторяться')),
        isTrue,
      );
      expect(
        errors(
          _config(
            jumps: <SftpJumpHost>[
              for (var i = 0; i < maxSftpJumpHosts + 1; i++) _jump('jump$i'),
            ],
          ),
        ).any((e) => e.contains('Слишком много jump-серверов')),
        isTrue,
      );

      final secrets = BackupTargetSecrets(
        password: 'target-secret',
        jumpSecrets: const <String, String>{
          'jump0Password': 'jump-secret-pass',
          'jump1PrivateKey': 'PRIVATE KEY',
        },
      );
      expect(secrets.valueOf('jump0Password'), 'jump-secret-pass');
      expect(secrets.secretValues, contains('jump-secret-pass'));
      expect(secrets.toSecretMap()['jump1PrivateKey'], 'PRIVATE KEY');
      expect(BackupTargetSecrets.empty.jumpSecrets, isEmpty);
      expect(BackupTargetSecretFields.isRaw('jump0Password'), isTrue);
      expect(BackupTargetSecretFields.isRaw('jump0Passphrase'), isTrue);
      expect(BackupTargetSecretFields.isRaw('jump0PrivateKey'), isFalse);
      expect(
        BackupTargetConfig.secretFieldLabel('jump0Password'),
        contains('jump-сервера'),
      );
    });
  });

  group('DartSshSftpSession: цепочка ProxyJump', () {
    SftpConnectionSettings settings({
      List<SftpJumpSettings> jumps = const <SftpJumpSettings>[],
      String host = 'nas.internal',
      String fingerprint = _fingerprint,
    }) {
      return SftpConnectionSettings(
        host: host,
        port: 2222,
        username: 'alice',
        authType: BackupTargetAuthType.basic,
        password: 'target-password',
        privateKey: null,
        privateKeyPassphrase: null,
        expectedHostKeyFingerprint: fingerprint,
        connectTimeout: const Duration(milliseconds: 200),
        operationTimeout: const Duration(milliseconds: 200),
        jumpHosts: jumps,
      );
    }

    SftpJumpSettings jumpSettings(
      String host, {
      int port = 22,
      String username = 'jumper',
      BackupTargetAuthType authType = BackupTargetAuthType.basic,
      String? password = 'jump-password',
      String? privateKey,
      String? passphrase,
      String fingerprint = _fingerprint,
    }) {
      return SftpJumpSettings(
        host: host,
        port: port,
        username: username,
        authType: authType,
        password: password,
        privateKey: privateKey,
        privateKeyPassphrase: passphrase,
        expectedHostKeyFingerprint: fingerprint,
      );
    }

    test('цепочка из двух jump-хостов: порядок, via и очистка', () async {
      final dialer = _FakeDialer();
      final session = DartSshSftpSession(
        settings(
          jumps: <SftpJumpSettings>[
            jumpSettings('bastion1', port: 2201),
            jumpSettings('bastion2', port: 2202, username: 'jumper2'),
          ],
        ),
        dialer: dialer,
      );
      await expectLater(
        session.connect(),
        throwsA(
          isA<SftpFailure>()
              .having((e) => e.kind, 'kind', SftpFailureKind.protocol)
              .having((e) => e.message, 'message', 'fake-open-sftp-reached'),
        ),
      );
      expect(dialer.calls.map((c) => '${c.host}:${c.port}').toList(), <String>[
        'bastion1:2201',
        'bastion2:2202',
        'nas.internal:2222',
      ]);
      expect(dialer.calls[0].via, isNull);
      expect(dialer.calls[1].via, same(dialer.connections[0]));
      expect(dialer.calls[2].via, same(dialer.connections[1]));
      expect(dialer.calls[0].username, 'jumper');
      expect(dialer.calls[1].username, 'jumper2');
      expect(dialer.calls[2].username, 'alice');
      expect(dialer.calls[0].fingerprint, _fingerprint);
      expect(dialer.calls[2].fingerprint, _fingerprint);
      expect(dialer.connections.every((c) => c.authenticated), isTrue);
      expect(dialer.connections.every((c) => c.closed), isTrue);
      await session.close();
    });

    test('host key mismatch на jump-сервере отклоняется', () async {
      final dialer = _FakeDialer();
      dialer.actualFingerprints['bastion1:2201'] = _wrongFingerprint;
      final session = DartSshSftpSession(
        settings(
          jumps: <SftpJumpSettings>[jumpSettings('bastion1', port: 2201)],
        ),
        dialer: dialer,
      );
      await expectLater(
        session.connect(),
        throwsA(
          isA<SftpFailure>()
              .having((e) => e.kind, 'kind', SftpFailureKind.hostKeyMismatch)
              .having(
                (e) => e.message,
                'message',
                contains('jump-сервера bastion1:2201'),
              )
              .having((e) => e.message, 'message', contains('MITM')),
        ),
      );
      expect(dialer.calls, hasLength(1));
      expect(dialer.connections, isEmpty);
      await session.close();
    });

    test(
      'host key mismatch на целевом сервере отклоняется после jump',
      () async {
        final dialer = _FakeDialer();
        dialer.actualFingerprints['nas.internal:2222'] = _wrongFingerprint;
        final session = DartSshSftpSession(
          settings(
            jumps: <SftpJumpSettings>[jumpSettings('bastion1', port: 2201)],
          ),
          dialer: dialer,
        );
        await expectLater(
          session.connect(),
          throwsA(
            isA<SftpFailure>()
                .having((e) => e.kind, 'kind', SftpFailureKind.hostKeyMismatch)
                .having(
                  (e) => e.message,
                  'message',
                  contains('SFTP-сервера не совпадает'),
                ),
          ),
        );
        expect(dialer.calls, hasLength(2));
        expect(dialer.connections, hasLength(1));
        expect(dialer.connections.single.closed, isTrue);
        await session.close();
      },
    );

    test('без jump-хостов используется прямое подключение', () async {
      final dialer = _FakeDialer();
      final session = DartSshSftpSession(settings(), dialer: dialer);
      await expectLater(session.connect(), throwsA(isA<SftpFailure>()));
      expect(dialer.calls, hasLength(1));
      expect(dialer.calls.single.host, 'nas.internal');
      expect(dialer.calls.single.via, isNull);
      expect(dialer.connections.single.closed, isTrue);
      await session.close();
    });
  });

  group('SftpTarget: upload/download через ProxyJump', () {
    test('настройки jump-хостов и секреты передаются в сессию', () async {
      final factory = _FakeSessionFactory();
      final config = _config(
        jumps: <SftpJumpHost>[
          _jump('bastion1', port: 2201, username: 'j1'),
          _jump(
            'bastion2',
            port: 2202,
            username: 'j2',
            authType: BackupTargetAuthType.privateKey,
          ),
        ],
      );
      final secrets = const BackupTargetSecrets(
        password: 'target-pass',
        jumpSecrets: <String, String>{
          'jump0Password': 'jump1-pass',
          'jump1PrivateKey': '  KEY-PEM  ',
          'jump1Passphrase': 'key-pass',
        },
      );
      final target = SftpTarget(
        config: config,
        secrets: secrets,
        options: _options(factory),
      );
      final bytes = Uint8List.fromList(List<int>.generate(128, (i) => i));
      final uploaded = await target.upload(fileName: _backupName, bytes: bytes);
      expect(uploaded.name, _backupName);
      final downloaded = await target.download(_backupName);
      expect(downloaded, bytes);
      expect(factory.captured, hasLength(1));
      final settings = factory.captured.single;
      expect(settings.host, 'nas.internal');
      expect(settings.port, 2222);
      expect(settings.password, 'target-pass');
      expect(settings.jumpHosts, hasLength(2));
      expect(settings.jumpHosts[0].host, 'bastion1');
      expect(settings.jumpHosts[0].port, 2201);
      expect(settings.jumpHosts[0].password, 'jump1-pass');
      expect(settings.jumpHosts[0].expectedHostKeyFingerprint, _fingerprint);
      expect(settings.jumpHosts[1].host, 'bastion2');
      expect(settings.jumpHosts[1].authType, BackupTargetAuthType.privateKey);
      expect(settings.jumpHosts[1].privateKey, 'KEY-PEM');
      expect(settings.jumpHosts[1].privateKeyPassphrase, 'key-pass');
      expect(settings.toString(), isNot(contains('jump1-pass')));
      expect(settings.toString(), isNot(contains('target-pass')));
      expect(settings.toString(), isNot(contains('KEY-PEM')));
      expect(settings.toString(), contains('jumps: 2'));
      await target.dispose();
      expect(factory.sessions.single.closed, isTrue);
    });

    test('старый конфиг без jump-хостов работает как раньше', () async {
      final factory = _FakeSessionFactory();
      final target = SftpTarget(
        config: _config(),
        secrets: const BackupTargetSecrets(password: 'target-pass'),
        options: _options(factory),
      );
      final bytes = Uint8List.fromList(<int>[1, 2, 3, 4, 5]);
      await target.upload(fileName: _backupName, bytes: bytes);
      expect(await target.download(_backupName), bytes);
      final settings = factory.captured.single;
      expect(settings.jumpHosts, isEmpty);
      expect(settings.host, 'nas.internal');
      await target.dispose();
    });

    test('невалидный jump-конфиг отклоняется конструктором SftpTarget', () {
      final factory = _FakeSessionFactory();
      expect(
        () => SftpTarget(
          config: _config(
            jumps: <SftpJumpHost>[_jump('bastion', fingerprint: '')],
          ),
          secrets: BackupTargetSecrets.empty,
          options: _options(factory),
        ),
        throwsA(
          isA<BackupTargetException>().having(
            (e) => e.kind,
            'kind',
            BackupTargetErrorKind.validation,
          ),
        ),
      );
    });

    test(
      'BackupTargetService хранит секреты jump-хостов только в SecretStore',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'lansync_proxyjump_',
        );
        final db = AppDatabase(NativeDatabase.memory());
        final secretStore = InMemorySecretStore();
        final crypto = CryptoService(secretStore: secretStore);
        final backup = BackupService(
          db: db,
          crypto: crypto,
          deviceName: 'Test-PC',
          secretStore: secretStore,
          primaryDirProvider: () async => tempDir,
        );
        final factory = _FakeSessionFactory();
        final service = BackupTargetService(
          db: db,
          secretStore: secretStore,
          backup: backup,
          adapterFactory: DefaultBackupTargetAdapterFactory(
            options: _options(factory),
          ),
        );
        try {
          final config = _config(
            jumps: <SftpJumpHost>[_jump('bastion1', username: 'jumper')],
          );
          await service.saveTarget(
            config,
            secrets: const <String, String?>{
              BackupTargetSecretFields.password: 'target-secret',
              'jump0Password': 'jump-secret-pass',
            },
          );
          final stored = await service.loadTargets();
          expect(stored, hasLength(1));
          expect(stored.single.jumpHosts.single.host, 'bastion1');
          final kv = await db.getKv(backupTargetsKvKey);
          expect(kv, isNot(contains('jump-secret-pass')));
          expect(kv, isNot(contains('target-secret')));
          expect(
            secretStore.snapshot[backupTargetSecretStoreKey(
              _id,
              'jump0Password',
            )],
            'jump-secret-pass',
          );
          expect(await service.hasRequiredSecrets(stored.single), isTrue);

          final probe = await service.testTarget(stored.single);
          expect(probe.ok, isTrue, reason: probe.message);
          final settings = factory.captured.single;
          expect(settings.password, 'target-secret');
          expect(settings.jumpHosts.single.password, 'jump-secret-pass');
          expect(settings.jumpHosts.single.username, 'jumper');
        } finally {
          await service.dispose();
          await db.close();
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        }
      },
    );

    test('секреты jump-хостов вырезаются из сообщений об ошибках', () async {
      final factory = _FakeSessionFactory(
        connectError: const SftpFailure(
          SftpFailureKind.auth,
          'auth failed for jump1-pass secret',
        ),
      );
      final target = SftpTarget(
        config: _config(jumps: <SftpJumpHost>[_jump('bastion1')]),
        secrets: const BackupTargetSecrets(
          password: 'target-pass',
          jumpSecrets: <String, String>{'jump0Password': 'jump1-pass'},
        ),
        options: _options(factory),
      );
      final result = await target.probe();
      expect(result.ok, isFalse);
      expect(result.kind, BackupTargetErrorKind.auth);
      expect(result.message, isNot(contains('jump1-pass')));
      expect(result.message, contains('***'));
      await target.dispose();
    });
  });
}
