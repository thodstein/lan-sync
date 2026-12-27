import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/backup/backup_target.dart';
import 'package:lan_sync/core/backup/targets/backup_target_adapter.dart';
import 'package:lan_sync/core/backup/targets/sftp_target.dart';

const String _idA = 'aaaaaaaaaaaaaaaa';
const String _idB = 'bbbbbbbbbbbbbbbb';
const String _backupName = 'lan-sync-backup-20261227-090000.lsyncbackup';
// SHA-256 от пустой строки в base64 без паддинга (валидный формат OpenSSH).
const String _fingerprint =
    'SHA256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU';
const String _password = 'ssh-super-secret-pass';
const String _passphrase = 'key-super-secret-phrase';

String _pem({
  String? passphrase,
  int rounds = 4,
  String comment = 'lan-sync-test',
}) {
  final public = Uint8List.fromList(List<int>.generate(32, (i) => i + 1));
  final private = Uint8List.fromList(<int>[
    ...List<int>.generate(32, (i) => 200 - i),
    ...public,
  ]);
  final pair = OpenSSHEd25519KeyPair(public, private, comment);
  return passphrase == null
      ? pair.toPem()
      : pair.toPem(passphrase: passphrase, rounds: rounds);
}

class _FakeSftpServer {
  final Set<String> directories = <String>{''};
  final Map<String, Uint8List> files = <String, Uint8List>{};
  final Map<String, DateTime> modified = <String, DateTime>{};
  final Set<String> symlinks = <String>{};
  final List<String> operations = <String>[];
  final List<SftpFailure> connectFailures = <SftpFailure>[];
  int connectCalls = 0;
  int openSessions = 0;
  int closedSessions = 0;

  SftpFailure? statFailure;
  SftpFailure? listFailure;
  SftpFailure? uploadFailure;
  SftpFailure? renameFailure;
  SftpFailure? downloadFailure;
  SftpFailure? deleteFailure;
  bool failPartDelete = false;
  bool writePartialBeforeUploadFailure = false;
  int? partialUploadLength;
  String? sha256Override;
  int? lastMaxDownloadBytes;

  static String parentOf(String path) {
    final index = path.lastIndexOf('/');
    return index < 0 ? '' : path.substring(0, index);
  }

  static String baseName(String path) {
    final index = path.lastIndexOf('/');
    return index < 0 ? path : path.substring(index + 1);
  }

  void seedDir(String path) {
    var current = path;
    final pending = <String>[];
    while (current.isNotEmpty) {
      pending.add(current);
      current = parentOf(current);
    }
    directories.add('');
    directories.addAll(pending);
  }

  void seedFile(
    String path,
    List<int> data, {
    DateTime? modifiedAt,
    bool symlink = false,
  }) {
    final parent = parentOf(path);
    if (parent.isNotEmpty) {
      seedDir(parent);
    }
    if (symlink) {
      symlinks.add(path);
    } else {
      files[path] = Uint8List.fromList(data);
    }
    modified[path] = modifiedAt ?? DateTime.utc(2026, 12, 27, 9, 0);
  }

  void throwIfSet(SftpFailure? failure) {
    if (failure != null) {
      throw failure;
    }
  }
}

class _FakeSftpSession implements SftpSession {
  _FakeSftpSession(this.server, this.settings);

  final _FakeSftpServer server;
  final SftpConnectionSettings settings;
  bool connected = false;
  bool closed = false;

  @override
  Future<void> connect() async {
    server.connectCalls++;
    if (server.connectFailures.isNotEmpty) {
      throw server.connectFailures.removeAt(0);
    }
    if (settings.authType == BackupTargetAuthType.basic &&
        (settings.password ?? '').trim().isEmpty) {
      throw const SftpFailure(SftpFailureKind.auth, 'Не задан пароль SSH');
    }
    if (settings.authType == BackupTargetAuthType.privateKey &&
        (settings.privateKey ?? '').trim().isEmpty) {
      throw const SftpFailure(
        SftpFailureKind.auth,
        'Не задан приватный ключ SSH',
      );
    }
    connected = true;
    server.openSessions++;
    server.operations.add('connect');
  }

  @override
  Future<SftpPathInfo> statPath(String path) async {
    if (!connected) {
      throw const SftpFailure(
        SftpFailureKind.network,
        'Соединение с SFTP-сервером не установлено',
      );
    }
    server.throwIfSet(server.statFailure);
    server.operations.add('stat:$path');
    if (path.isEmpty || server.directories.contains(path)) {
      return const SftpPathInfo(SftpPathType.directory);
    }
    if (server.symlinks.contains(path)) {
      return const SftpPathInfo(SftpPathType.other);
    }
    if (server.files.containsKey(path)) {
      return const SftpPathInfo(SftpPathType.file);
    }
    return const SftpPathInfo(SftpPathType.missing);
  }

  @override
  Future<List<SftpDirectoryEntry>> listDirectory(String path) async {
    if (!connected) {
      throw const SftpFailure(
        SftpFailureKind.network,
        'Соединение с SFTP-сервером не установлено',
      );
    }
    server.throwIfSet(server.listFailure);
    server.operations.add('list:$path');
    if (!server.directories.contains(path)) {
      throw const SftpFailure(
        SftpFailureKind.notFound,
        'Файл или папка не найдены на SFTP-сервере',
      );
    }
    final result = <SftpDirectoryEntry>[];
    for (final dir in server.directories) {
      if (dir.isEmpty || dir == path) {
        continue;
      }
      if (_FakeSftpServer.parentOf(dir) == path) {
        result.add(
          SftpDirectoryEntry(
            name: _FakeSftpServer.baseName(dir),
            isDirectory: true,
          ),
        );
      }
    }
    for (final entry in server.files.entries) {
      if (_FakeSftpServer.parentOf(entry.key) != path) {
        continue;
      }
      result.add(
        SftpDirectoryEntry(
          name: _FakeSftpServer.baseName(entry.key),
          isDirectory: false,
          size: entry.value.length,
          modifiedAt: server.modified[entry.key],
        ),
      );
    }
    for (final link in server.symlinks) {
      if (_FakeSftpServer.parentOf(link) != path) {
        continue;
      }
      result.add(
        SftpDirectoryEntry(
          name: _FakeSftpServer.baseName(link),
          isDirectory: false,
          isSymbolicLink: true,
        ),
      );
    }
    return result;
  }

  @override
  Future<void> ensureDirectory(String path) async {
    if (!connected) {
      throw const SftpFailure(
        SftpFailureKind.network,
        'Соединение с SFTP-сервером не установлено',
      );
    }
    server.operations.add('ensure:$path');
    if (path.isEmpty) {
      return;
    }
    var current = '';
    for (final segment in path.split('/')) {
      if (segment.isEmpty) {
        continue;
      }
      current = current.isEmpty ? segment : '$current/$segment';
      if (server.directories.contains(current)) {
        continue;
      }
      if (server.files.containsKey(current) ||
          server.symlinks.contains(current)) {
        throw SftpFailure(
          SftpFailureKind.conflict,
          'Путь «$current» на SFTP-сервере занят файлом, а не папкой',
        );
      }
      if (!server.directories.contains(_FakeSftpServer.parentOf(current))) {
        throw const SftpFailure(
          SftpFailureKind.notFound,
          'Файл или папка не найдены на SFTP-сервере',
        );
      }
      server.directories.add(current);
    }
  }

  void _writeAt(String path, Uint8List bytes, int offset) {
    if (offset == 0) {
      server.files[path] = Uint8List.fromList(bytes);
      return;
    }
    final existing = server.files[path];
    if (existing == null || existing.length < offset) {
      throw const SftpFailure(
        SftpFailureKind.notFound,
        'Файл или папка не найдены на SFTP-сервере',
      );
    }
    final end = offset + bytes.length;
    final length = existing.length > end ? existing.length : end;
    final combined = Uint8List(length);
    combined.setRange(0, existing.length, existing);
    combined.setRange(offset, end, bytes);
    server.files[path] = combined;
  }

  @override
  Future<void> uploadFile(
    String path,
    Uint8List bytes, {
    int offset = 0,
  }) async {
    server.operations.add('upload:$path@$offset');
    if (!server.directories.contains(_FakeSftpServer.parentOf(path))) {
      throw const SftpFailure(
        SftpFailureKind.notFound,
        'Файл или папка не найдены на SFTP-сервере',
      );
    }
    if (server.uploadFailure != null) {
      if (server.writePartialBeforeUploadFailure) {
        final partial = server.partialUploadLength == null
            ? bytes
            : bytes.sublist(
                0,
                server.partialUploadLength! < bytes.length
                    ? server.partialUploadLength!
                    : bytes.length,
              );
        _writeAt(path, Uint8List.fromList(partial), offset);
      }
      throw server.uploadFailure!;
    }
    _writeAt(path, bytes, offset);
    server.modified[path] = DateTime.utc(2026, 12, 27, 9, 0);
  }

  @override
  Future<int?> tempFileSize(String path) async {
    if (server.symlinks.contains(path)) {
      throw const SftpFailure(
        SftpFailureKind.protocol,
        'Временный файл на SFTP-сервере является символической ссылкой',
      );
    }
    if (server.directories.contains(path)) {
      throw const SftpFailure(
        SftpFailureKind.protocol,
        'Временный путь на SFTP-сервере занят папкой',
      );
    }
    return server.files[path]?.length;
  }

  @override
  Future<String> sha256File(String path) async {
    final data = server.files[path];
    if (data == null) {
      throw const SftpFailure(
        SftpFailureKind.notFound,
        'Файл или папка не найдены на SFTP-сервере',
      );
    }
    final override = server.sha256Override;
    if (override != null) {
      return override;
    }
    return crypto.sha256.convert(data).toString();
  }

  @override
  Future<void> renameFile(String oldPath, String newPath) async {
    server.throwIfSet(server.renameFailure);
    server.operations.add('rename:$oldPath->$newPath');
    final data = server.files.remove(oldPath);
    if (data == null) {
      throw const SftpFailure(
        SftpFailureKind.notFound,
        'Файл или папка не найдены на SFTP-сервере',
      );
    }
    server.files[newPath] = data;
    server.modified[newPath] = DateTime.utc(2026, 12, 27, 9, 0);
  }

  @override
  Future<Uint8List> downloadFile(String path, {required int maxBytes}) async {
    server.lastMaxDownloadBytes = maxBytes;
    server.throwIfSet(server.downloadFailure);
    server.operations.add('download:$path');
    if (server.symlinks.contains(path)) {
      throw const SftpFailure(
        SftpFailureKind.protocol,
        'Символическая ссылка не может использоваться как резервная копия',
      );
    }
    final data = server.files[path];
    if (data == null) {
      throw const SftpFailure(
        SftpFailureKind.notFound,
        'Файл или папка не найдены на SFTP-сервере',
      );
    }
    if (data.length > maxBytes) {
      throw const SftpFailure(
        SftpFailureKind.protocol,
        'Файл резервной копии превышает допустимый размер при скачивании',
      );
    }
    return Uint8List.fromList(data);
  }

  @override
  Future<void> deleteFile(String path) async {
    if (server.failPartDelete && path.contains('.part')) {
      throw const SftpFailure(
        SftpFailureKind.permissionDenied,
        'Доступ запрещён на SFTP-сервере: проверьте права пользователя на папку резервных копий',
      );
    }
    server.throwIfSet(server.deleteFailure);
    server.operations.add('delete:$path');
    final removedFile = server.files.remove(path) != null;
    final removedLink = server.symlinks.remove(path);
    if (!removedFile && !removedLink) {
      throw const SftpFailure(
        SftpFailureKind.notFound,
        'Файл или папка не найдены на SFTP-сервере',
      );
    }
  }

  @override
  Future<void> close() async {
    if (closed) {
      return;
    }
    closed = true;
    if (connected) {
      connected = false;
      server.closedSessions++;
    }
  }
}

class _FakeSftpFactory {
  _FakeSftpFactory([_FakeSftpServer? server])
    : server = server ?? _FakeSftpServer();

  final _FakeSftpServer server;
  final List<SftpConnectionSettings> settings = <SftpConnectionSettings>[];
  final List<_FakeSftpSession> sessions = <_FakeSftpSession>[];

  SftpSession create(SftpConnectionSettings value) {
    settings.add(value);
    final session = _FakeSftpSession(server, value);
    sessions.add(session);
    return session;
  }
}

BackupTargetAdapterOptions _options(
  _FakeSftpFactory factory, {
  int maxAttempts = 3,
  int maxDownloadBytes = 512 * 1024 * 1024,
}) {
  return BackupTargetAdapterOptions(
    requestTimeout: const Duration(milliseconds: 300),
    responseTimeout: const Duration(milliseconds: 300),
    maxAttempts: maxAttempts,
    baseRetryDelay: Duration.zero,
    maxRetryDelay: Duration.zero,
    maxDownloadBytes: maxDownloadBytes,
    clock: () => DateTime.utc(2026, 12, 27, 9, 30),
    sleep: (_) async {},
    sftpSessionFactory: factory.create,
  );
}

BackupTargetConfig _sftpConfig(
  String id, {
  String name = 'Домашний SFTP',
  String endpoint = 'sftp://nas.example.com',
  String remotePath = 'backups',
  String username = 'alice',
  BackupTargetAuthType authType = BackupTargetAuthType.basic,
  String hostKeyFingerprint = _fingerprint,
  bool enabled = true,
}) {
  return BackupTargetConfig(
    id: id,
    kind: BackupTargetKind.sftp,
    name: name,
    enabled: enabled,
    endpoint: endpoint,
    remotePath: remotePath,
    username: username,
    authType: authType,
    hostKeyFingerprint: hostKeyFingerprint,
  );
}

BackupTargetSecrets _secretConfig({
  BackupTargetAuthType authType = BackupTargetAuthType.basic,
  String password = _password,
  String? privateKey,
  String? passphrase,
}) {
  return BackupTargetSecrets(
    password: authType == BackupTargetAuthType.privateKey ? null : password,
    privateKey: privateKey,
    privateKeyPassphrase: passphrase,
  );
}

SftpTarget _target(
  _FakeSftpFactory factory, {
  BackupTargetConfig? config,
  BackupTargetSecrets? secrets,
  int maxAttempts = 3,
  int maxDownloadBytes = 512 * 1024 * 1024,
}) {
  return SftpTarget(
    config: config ?? _sftpConfig(_idA),
    secrets: secrets ?? _secretConfig(),
    options: _options(
      factory,
      maxAttempts: maxAttempts,
      maxDownloadBytes: maxDownloadBytes,
    ),
  );
}

void main() {
  group('SFTP: модель, fingerprint и секреты', () {
    test('normalize/isValid отпечатка OpenSSH SHA256', () {
      expect(
        normalizeBackupHostKeyFingerprint('  $_fingerprint=  '),
        _fingerprint,
      );
      expect(
        normalizeBackupHostKeyFingerprint(
          'sha256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU=',
        ),
        _fingerprint,
      );
      expect(isValidBackupHostKeyFingerprint(_fingerprint), isTrue);
      expect(isValidBackupHostKeyFingerprint('$_fingerprint='), isTrue);
      expect(isValidBackupHostKeyFingerprint(''), isFalse);
      expect(isValidBackupHostKeyFingerprint('SHA256:short'), isFalse);
      // Base64 с ненулевыми padding-битами (последний символ V вместо U) — невалиден.
      expect(
        isValidBackupHostKeyFingerprint(
          'SHA256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFV',
        ),
        isFalse,
      );
      expect(
        isValidBackupHostKeyFingerprint(
          'SHA256:!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!',
        ),
        isFalse,
      );
      expect(isValidBackupHostKeyFingerprint('MD5:aa:bb'), isFalse);
    });

    test('конфигурация SFTP: JSON без секретов, required/allowed secrets', () {
      final config = _sftpConfig(
        _idA,
        authType: BackupTargetAuthType.privateKey,
      );
      final json = Map<String, dynamic>.from(config.toJson());
      expect(json['kind'], 'sftp');
      expect(json['hostKeyFingerprint'], _fingerprint);
      expect(json['authType'], 'privateKey');
      for (final forbidden in <String>[
        'password',
        'privateKey',
        'privateKeyPassphrase',
        'token',
      ]) {
        expect(json.containsKey(forbidden), isFalse, reason: forbidden);
      }
      final restored = BackupTargetConfig.fromJson(json);
      expect(restored.kind, BackupTargetKind.sftp);
      expect(restored.hostKeyFingerprint, _fingerprint);
      expect(restored.authType, BackupTargetAuthType.privateKey);
      expect(
        BackupTargetConfig.tryParse(<String, dynamic>{
          'id': _idB,
          'kind': 'sftp',
          'hostKeyFingerprint': _fingerprint,
        })?.kind,
        BackupTargetKind.sftp,
      );
      expect(
        BackupTargetConfig.requiredSecretFields(
          BackupTargetKind.sftp,
          BackupTargetAuthType.basic,
        ),
        <String>[BackupTargetSecretFields.password],
      );
      expect(
        BackupTargetConfig.requiredSecretFields(
          BackupTargetKind.sftp,
          BackupTargetAuthType.privateKey,
        ),
        <String>[BackupTargetSecretFields.privateKey],
      );
      expect(
        BackupTargetConfig.allowedSecretFields(
          BackupTargetKind.sftp,
          BackupTargetAuthType.privateKey,
        ),
        <String>[
          BackupTargetSecretFields.privateKey,
          BackupTargetSecretFields.privateKeyPassphrase,
        ],
      );
      expect(
        BackupTargetConfig.allowedSecretFields(
          BackupTargetKind.sftp,
          BackupTargetAuthType.basic,
        ),
        <String>[BackupTargetSecretFields.password],
      );
      final secrets = BackupTargetSecrets(
        privateKey: 'KEY',
        privateKeyPassphrase: _passphrase,
      );
      expect(secrets.isEmpty, isFalse);
      expect(secrets.valueOf(BackupTargetSecretFields.privateKey), 'KEY');
      expect(
        secrets.valueOf(BackupTargetSecretFields.privateKeyPassphrase),
        _passphrase,
      );
      expect(secrets.toSecretMap(), <String, String>{
        BackupTargetSecretFields.privateKey: 'KEY',
        BackupTargetSecretFields.privateKeyPassphrase: _passphrase,
      });
      expect(BackupTargetSecrets.empty.isEmpty, isTrue);
      expect(
        BackupTargetSecretFields.isRaw(BackupTargetSecretFields.password),
        isTrue,
      );
      expect(
        BackupTargetSecretFields.isRaw(
          BackupTargetSecretFields.privateKeyPassphrase,
        ),
        isTrue,
      );
      expect(
        BackupTargetSecretFields.isRaw(BackupTargetSecretFields.privateKey),
        isFalse,
      );
    });

    test(
      'валидация SFTP: endpoint, username, fingerprint, authType, remotePath',
      () {
        final valid = _sftpConfig(_idA);
        expect(
          validateBackupTargetConfig(normalizeBackupTargetConfig(valid)),
          isEmpty,
        );
        final validKey = _sftpConfig(
          _idA,
          authType: BackupTargetAuthType.privateKey,
        );
        expect(
          validateBackupTargetConfig(normalizeBackupTargetConfig(validKey)),
          isEmpty,
        );
        expect(
          validateBackupTargetConfig(
            _sftpConfig(_idA, endpoint: 'sftp://nas.example.com:2222/'),
          ),
          isEmpty,
        );

        expect(
          validateBackupTargetConfig(_sftpConfig(_idA, endpoint: '')),
          contains('Укажите адрес SFTP-сервера'),
        );
        expect(
          validateBackupTargetConfig(_sftpConfig(_idA, endpoint: 'sftp://')),
          isNotEmpty,
        );
        expect(
          validateBackupTargetConfig(
            _sftpConfig(_idA, endpoint: 'https://nas.example.com'),
          ).any((error) => error.contains('sftp://')),
          isTrue,
        );
        expect(
          validateBackupTargetConfig(
            _sftpConfig(_idA, endpoint: 'sftp://user:pass@nas.example.com'),
          ).any((error) => error.contains('логин или пароль')),
          isTrue,
        );
        expect(
          validateBackupTargetConfig(
            _sftpConfig(_idA, endpoint: 'sftp://nas.example.com/path'),
          ).any((error) => error.contains('без пути')),
          isTrue,
        );
        expect(
          validateBackupTargetConfig(
            _sftpConfig(_idA, endpoint: 'sftp://nas.example.com?x=1'),
          ),
          isNotEmpty,
        );
        expect(
          validateBackupTargetConfig(
            _sftpConfig(_idA, endpoint: 'sftp://nas.example.com#frag'),
          ),
          isNotEmpty,
        );
        expect(
          validateBackupTargetConfig(
            _sftpConfig(_idA, endpoint: 'sftp://nas.example.com:99999'),
          ),
          isNotEmpty,
        );
        expect(
          validateBackupTargetConfig(
            _sftpConfig(_idA, endpoint: 'sftp://bad host'),
          ),
          isNotEmpty,
        );
        expect(
          validateBackupTargetConfig(_sftpConfig(_idA, username: '')),
          contains('Укажите логин SFTP'),
        );
        expect(
          validateBackupTargetConfig(_sftpConfig(_idA, username: 'a b')),
          contains(
            'Логин SFTP не должен содержать пробелы и управляющие символы',
          ),
        );
        expect(
          validateBackupTargetConfig(_sftpConfig(_idA, hostKeyFingerprint: ''))
              .any(
                (error) =>
                    error.contains('Укажите отпечаток ключа SFTP-сервера'),
              ),
          isTrue,
        );
        expect(
          validateBackupTargetConfig(
            _sftpConfig(_idA, hostKeyFingerprint: 'SHA256:bad'),
          ).any((error) => error.contains('Некорректный отпечаток')),
          isTrue,
        );
        expect(
          validateBackupTargetConfig(
            _sftpConfig(_idA, authType: BackupTargetAuthType.bearer),
          ).any((error) => error.contains('по паролю или приватному ключу')),
          isTrue,
        );
        expect(
          validateBackupTargetConfig(
            _sftpConfig(_idA, remotePath: '../escape'),
          ),
          isNotEmpty,
        );
        final normalized = normalizeBackupTargetConfig(
          BackupTargetConfig(
            id: _idA,
            kind: BackupTargetKind.sftp,
            name: '  NAS  ',
            endpoint: '  sftp://nas.example.com  ',
            remotePath: ' backups//nightly ',
            username: ' alice ',
            authType: BackupTargetAuthType.privateKey,
            hostKeyFingerprint:
                '  sha256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU= ',
          ),
        );
        expect(normalized.name, 'NAS');
        expect(normalized.remotePath, 'backups/nightly');
        expect(normalized.username, 'alice');
        expect(normalized.hostKeyFingerprint, _fingerprint);
        final webdav = _sftpConfig(_idA, authType: BackupTargetAuthType.bearer)
            .copyWith(
              kind: BackupTargetKind.webdav,
              endpoint: 'https://nas.example.com/dav/',
            );
        expect(
          normalizeBackupTargetConfig(
            webdav.copyWith(hostKeyFingerprint: _fingerprint),
          ).hostKeyFingerprint,
          '',
        );
        expect(
          BackupTargetSecretFields.all,
          containsAll(<String>['privateKey', 'privateKeyPassphrase']),
        );
      },
    );
  });

  group('SFTP: криптографические хелперы', () {
    test('разбор приватного ключа OpenSSH (без пароля, с паролем, ошибки)', () {
      final plainPem = _pem();
      final plain = parseSftpPrivateKeyIdentities(plainPem, null);
      expect(plain, hasLength(1));
      expect(plain.single, isA<SSHIdentity>());
      final encryptedPem = _pem(passphrase: _passphrase, rounds: 4);
      expect(SSHKeyPair.isEncryptedPem(encryptedPem), isTrue);
      final encrypted = parseSftpPrivateKeyIdentities(
        encryptedPem,
        _passphrase,
      );
      expect(encrypted, hasLength(1));
      expect(
        () => parseSftpPrivateKeyIdentities(encryptedPem, null),
        throwsA(
          isA<SftpFailure>()
              .having((e) => e.kind, 'kind', SftpFailureKind.auth)
              .having((e) => e.message, 'message', contains('зашифрован')),
        ),
      );
      expect(
        () => parseSftpPrivateKeyIdentities(encryptedPem, 'wrong-pass'),
        throwsA(
          isA<SftpFailure>()
              .having((e) => e.kind, 'kind', SftpFailureKind.auth)
              .having((e) => e.message, 'message', contains('расшифровать')),
        ),
      );
      expect(
        () => parseSftpPrivateKeyIdentities(
          '-----BEGIN OPENSSH PRIVATE KEY-----\nnot-base64\n-----END OPENSSH PRIVATE KEY-----',
          null,
        ),
        throwsA(
          isA<SftpFailure>().having(
            (e) => e.kind,
            'kind',
            SftpFailureKind.invalidKey,
          ),
        ),
      );
      expect(
        () => parseSftpPrivateKeyIdentities('   ', null),
        throwsA(
          isA<SftpFailure>()
              .having((e) => e.kind, 'kind', SftpFailureKind.auth)
              .having((e) => e.message, 'message', contains('Не задан')),
        ),
      );
    });

    test('сверка отпечатка хоста из callback dartssh2', () {
      final utf8Fingerprint = utf8.encode(_fingerprint);
      expect(
        matchesSftpHostKeyFingerprint(_fingerprint, utf8Fingerprint),
        isTrue,
      );
      expect(
        matchesSftpHostKeyFingerprint(
          '$_fingerprint=',
          utf8.encode('sha256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU='),
        ),
        isTrue,
      );
      expect(
        matchesSftpHostKeyFingerprint(
          _fingerprint,
          utf8.encode('SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'),
        ),
        isFalse,
      );
      expect(matchesSftpHostKeyFingerprint(_fingerprint, <int>[]), isFalse);
      expect(matchesSftpHostKeyFingerprint('', utf8Fingerprint), isFalse);
    });

    test('DartSshSftpSession: быстрые ошибки конфигурации без сети', () async {
      Future<SftpFailure> capture(SftpConnectionSettings settings) async {
        final session = DartSshSftpSession(settings);
        try {
          await session.connect();
          fail('Ожидалась ошибка SftpFailure');
        } on SftpFailure catch (error) {
          await session.close();
          return error;
        }
      }

      SftpConnectionSettings settings({
        BackupTargetAuthType authType = BackupTargetAuthType.basic,
        String? password = _password,
        String? privateKey,
        String? passphrase,
        String fingerprint = _fingerprint,
      }) {
        return SftpConnectionSettings(
          host: '127.0.0.1',
          port: 1,
          username: 'alice',
          authType: authType,
          password: password,
          privateKey: privateKey,
          privateKeyPassphrase: passphrase,
          expectedHostKeyFingerprint: fingerprint,
          connectTimeout: const Duration(milliseconds: 50),
          operationTimeout: const Duration(milliseconds: 50),
        );
      }

      final noPassword = await capture(settings(password: '  '));
      expect(noPassword.kind, SftpFailureKind.auth);
      expect(noPassword.message, contains('Не задан пароль SSH'));

      final malformedKey = await capture(
        settings(
          authType: BackupTargetAuthType.privateKey,
          password: null,
          privateKey: 'not a pem',
        ),
      );
      expect(malformedKey.kind, SftpFailureKind.invalidKey);

      final badFingerprint = await capture(settings(fingerprint: 'bad'));
      expect(badFingerprint.kind, SftpFailureKind.hostKeyMismatch);

      final closed = DartSshSftpSession(settings());
      await closed.close();
      expect(
        () => closed.connect(),
        throwsA(
          isA<SftpFailure>()
              .having((e) => e.kind, 'kind', SftpFailureKind.unknown)
              .having((e) => e.message, 'message', contains('закрыта')),
        ),
      );
      final rendered = settings().toString();
      expect(rendered, isNot(contains(_password)));
      expect(rendered, contains('alice@127.0.0.1:1'));
    });
  });

  group('SftpTarget: подключение и probe', () {
    test(
      'конструктор проверяет тип, endpoint, fingerprint, authType и path',
      () {
        final factory = _FakeSftpFactory();
        expect(
          () => SftpTarget(
            config: _sftpConfig(_idA).copyWith(kind: BackupTargetKind.webdav),
            secrets: _secretConfig(),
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
        expect(
          () => SftpTarget(
            config: _sftpConfig(_idA, endpoint: 'https://nas.example.com'),
            secrets: _secretConfig(),
            options: _options(factory),
          ),
          throwsA(isA<BackupTargetException>()),
        );
        expect(
          () => SftpTarget(
            config: _sftpConfig(_idA, hostKeyFingerprint: 'bad'),
            secrets: _secretConfig(),
            options: _options(factory),
          ),
          throwsA(isA<BackupTargetException>()),
        );
        expect(
          () => SftpTarget(
            config: _sftpConfig(_idA, authType: BackupTargetAuthType.bearer),
            secrets: _secretConfig(),
            options: _options(factory),
          ),
          throwsA(isA<BackupTargetException>()),
        );
        expect(
          () => SftpTarget(
            config: _sftpConfig(_idA, remotePath: '../escape'),
            secrets: _secretConfig(),
            options: _options(factory),
          ),
          throwsA(isA<BackupTargetException>()),
        );
      },
    );

    test(
      'пробрасывает настройки подключения (пароль и ключ, порт, таймауты)',
      () async {
        final factory = _FakeSftpFactory();
        final passwordTarget = _target(
          factory,
          config: _sftpConfig(_idA, endpoint: 'sftp://nas.example.com:2222'),
        );
        await passwordTarget.probe();
        final settings = factory.settings.single;
        expect(settings.host, 'nas.example.com');
        expect(settings.port, 2222);
        expect(settings.username, 'alice');
        expect(settings.password, _password);
        expect(settings.privateKey, isNull);
        expect(settings.expectedHostKeyFingerprint, _fingerprint);
        expect(settings.connectTimeout, const Duration(milliseconds: 300));
        expect(settings.operationTimeout, const Duration(milliseconds: 300));
        expect(settings.toString(), isNot(contains(_password)));
        await passwordTarget.dispose();

        final keyFactory = _FakeSftpFactory();
        final pem = _pem(passphrase: _passphrase);
        final keyTarget = _target(
          keyFactory,
          config: _sftpConfig(_idB, authType: BackupTargetAuthType.privateKey),
          secrets: _secretConfig(
            authType: BackupTargetAuthType.privateKey,
            privateKey: '  $pem  ',
            passphrase: _passphrase,
          ),
        );
        await keyTarget.probe();
        final keySettings = keyFactory.settings.single;
        expect(keySettings.port, 22);
        expect(keySettings.password, isNull);
        expect(keySettings.privateKey, pem.trim());
        expect(keySettings.privateKeyPassphrase, _passphrase);
        expect(keySettings.toString(), isNot(contains(_passphrase)));
        expect(keySettings.toString(), isNot(contains(pem.trim())));
        await keyTarget.dispose();
      },
    );

    test('probe: папка есть, папки нет, путь занят файлом', () async {
      final factory = _FakeSftpFactory();
      final target = _target(factory);
      factory.server.seedDir('backups');
      var result = await target.probe();
      expect(result.ok, isTrue);
      expect(result.folderExists, isTrue);
      expect(result.message, 'Подключение к SFTP установлено');

      final emptyFactory = _FakeSftpFactory();
      final emptyTarget = _target(emptyFactory);
      result = await emptyTarget.probe();
      expect(result.ok, isTrue);
      expect(result.folderExists, isFalse);
      expect(result.message, contains('будет создана при первой загрузке'));

      final fileFactory = _FakeSftpFactory();
      fileFactory.server.seedFile('backups', <int>[1]);
      final fileTarget = _target(fileFactory);
      result = await fileTarget.probe();
      expect(result.ok, isFalse);
      expect(result.kind, BackupTargetErrorKind.protocol);
      expect(result.message, contains('занят файлом, а не папкой'));

      await target.dispose();
      await emptyTarget.dispose();
      await fileTarget.dispose();
      expect(factory.server.openSessions, factory.server.closedSessions);
    });

    test(
      'probe: несовпадение ключа, ошибка авторизации и сеть с ретраями',
      () async {
        final mismatchFactory = _FakeSftpFactory();
        mismatchFactory.server.connectFailures.add(
          const SftpFailure(
            SftpFailureKind.hostKeyMismatch,
            'Отпечаток ключа SFTP-сервера не совпадает с указанным (SHA256:...) — подключение отклонено, возможна атака MITM',
          ),
        );
        final mismatchTarget = _target(mismatchFactory, maxAttempts: 3);
        final mismatch = await mismatchTarget.probe();
        expect(mismatch.ok, isFalse);
        expect(mismatch.kind, BackupTargetErrorKind.auth);
        expect(mismatch.message, contains('не совпадает'));
        expect(mismatchFactory.server.connectCalls, 1);
        await mismatchTarget.dispose();

        final authFactory = _FakeSftpFactory();
        authFactory.server.connectFailures.add(
          const SftpFailure(
            SftpFailureKind.auth,
            'Не удалось авторизоваться на SFTP-сервере: проверьте логин и пароль SSH',
          ),
        );
        final authTarget = _target(authFactory, maxAttempts: 3);
        final auth = await authTarget.probe();
        expect(auth.ok, isFalse);
        expect(auth.kind, BackupTargetErrorKind.auth);
        expect(auth.message, contains('авторизоваться'));
        expect(authFactory.server.connectCalls, 1);
        await authTarget.dispose();

        final retryFactory = _FakeSftpFactory();
        retryFactory.server.seedDir('backups');
        retryFactory.server.connectFailures.addAll(<SftpFailure>[
          const SftpFailure(SftpFailureKind.timeout, 'Таймаут'),
          const SftpFailure(SftpFailureKind.network, 'Сеть недоступна'),
        ]);
        final retryTarget = _target(retryFactory, maxAttempts: 3);
        final retried = await retryTarget.probe();
        expect(retried.ok, isTrue);
        expect(retryFactory.server.connectCalls, 3);
        expect(retryFactory.sessions, hasLength(3));
        expect(retryFactory.sessions[0].closed, isTrue);
        expect(retryFactory.sessions[1].closed, isTrue);
        expect(retryFactory.sessions[2].closed, isFalse);
        await retryTarget.dispose();
        expect(retryFactory.sessions[2].closed, isTrue);

        final exhaustedFactory = _FakeSftpFactory();
        exhaustedFactory.server.connectFailures.addAll(<SftpFailure>[
          const SftpFailure(SftpFailureKind.network, 'Сеть недоступна'),
          const SftpFailure(SftpFailureKind.timeout, 'Таймаут'),
          const SftpFailure(SftpFailureKind.network, 'Сеть недоступна'),
        ]);
        final exhaustedTarget = _target(exhaustedFactory, maxAttempts: 3);
        final exhausted = await exhaustedTarget.probe();
        expect(exhausted.ok, isFalse);
        expect(
          exhausted.kind,
          anyOf(BackupTargetErrorKind.network, BackupTargetErrorKind.timeout),
        );
        expect(exhaustedFactory.server.connectCalls, 3);
        await exhaustedTarget.dispose();
      },
    );

    test(
      'сообщения об ошибках редактируются от пароля, ключа и парольной фразы',
      () async {
        final pem = _pem();
        final factory = _FakeSftpFactory();
        factory.server.connectFailures.add(
          SftpFailure(
            SftpFailureKind.auth,
            'Сбой: $pem / $_passphrase\u0000\nстрока',
          ),
        );
        final target = _target(
          factory,
          config: _sftpConfig(_idA, authType: BackupTargetAuthType.privateKey),
          secrets: _secretConfig(
            authType: BackupTargetAuthType.privateKey,
            privateKey: pem,
            passphrase: _passphrase,
          ),
          maxAttempts: 1,
        );
        final result = await target.probe();
        expect(result.ok, isFalse);
        expect(result.message, contains('***'));
        expect(result.message, contains('строка'));
        expect(result.message, isNot(contains(_passphrase)));
        expect(result.message, isNot(contains(pem.trim())));
        expect(result.message, isNot(contains('\u0000')));
        expect(result.message.length, lessThanOrEqualTo(220));
        await target.dispose();

        final basicFactory = _FakeSftpFactory();
        basicFactory.server.connectFailures.add(
          const SftpFailure(SftpFailureKind.auth, 'Сбой пароля: $_password'),
        );
        final basicTarget = _target(basicFactory, maxAttempts: 1);
        final basicResult = await basicTarget.probe();
        expect(basicResult.ok, isFalse);
        expect(basicResult.message, contains('***'));
        expect(basicResult.message, isNot(contains(_password)));
        await basicTarget.dispose();
      },
    );

    test('маппинг всех видов ошибок SFTP в BackupTargetException', () async {
      const expected = <SftpFailureKind, BackupTargetErrorKind>{
        SftpFailureKind.notFound: BackupTargetErrorKind.notFound,
        SftpFailureKind.permissionDenied: BackupTargetErrorKind.auth,
        SftpFailureKind.auth: BackupTargetErrorKind.auth,
        SftpFailureKind.hostKeyMismatch: BackupTargetErrorKind.auth,
        SftpFailureKind.invalidKey: BackupTargetErrorKind.validation,
        SftpFailureKind.network: BackupTargetErrorKind.network,
        SftpFailureKind.timeout: BackupTargetErrorKind.timeout,
        SftpFailureKind.protocol: BackupTargetErrorKind.protocol,
        SftpFailureKind.unsupported: BackupTargetErrorKind.protocol,
        SftpFailureKind.server: BackupTargetErrorKind.server,
        SftpFailureKind.conflict: BackupTargetErrorKind.conflict,
        SftpFailureKind.unknown: BackupTargetErrorKind.unknown,
      };
      for (final entry in expected.entries) {
        final factory = _FakeSftpFactory();
        final target = _target(factory, maxAttempts: 1);
        factory.server.statFailure = SftpFailure(
          entry.key,
          'Ошибка ${entry.key.name}',
          code: 7,
        );
        final result = await target.probe();
        expect(result.ok, isFalse, reason: entry.key.name);
        expect(result.kind, entry.value, reason: entry.key.name);
        expect(result.message, 'Ошибка ${entry.key.name}');
        expect(result.statusCode, 7);
        await target.dispose();
      }
    });
  });

  group('SftpTarget: list, upload, download, delete', () {
    test(
      'list: отсутствие папки даёт пустой список, фильтр только наших копий',
      () async {
        final emptyFactory = _FakeSftpFactory();
        final emptyTarget = _target(emptyFactory);
        expect(await emptyTarget.list(), isEmpty);
        await emptyTarget.dispose();

        final factory = _FakeSftpFactory();
        factory.server.seedFile('backups/$_backupName', <int>[
          1,
          2,
          3,
          4,
        ], modifiedAt: DateTime.utc(2026, 12, 27, 8, 30));
        factory.server.seedFile('backups/foreign.txt', <int>[1]);
        factory.server.seedFile('backups/notes.txt', <int>[1]);
        factory.server.seedFile('backups/.hidden.part', <int>[1]);
        factory.server.seedFile(
          'other/lan-sync-backup-20261226-100000.lsyncbackup',
          <int>[1],
        );
        factory.server.seedDir('backups/archive');
        factory.server.seedFile(
          'backups/lan-sync-backup-20261225-100000.lsyncbackup',
          <int>[9],
          symlink: true,
        );
        final first = 'lan-sync-backup-20261226-100000.lsyncbackup';
        factory.server.seedFile('backups/$first', <int>[
          5,
          6,
        ], modifiedAt: DateTime.utc(2026, 12, 26, 10));
        final target = _target(factory);
        final files = await target.list();
        expect(files.map((file) => file.name).toList(), <String>[
          first,
          _backupName,
        ]);
        expect(files.last.size, 4);
        expect(files.last.modifiedAt, DateTime.utc(2026, 12, 27, 8, 30));
        expect(files.last.modifiedAt!.isUtc, isTrue);
        await target.dispose();
        expect(factory.server.closedSessions, 1);
      },
    );

    test(
      'upload: создаёт папки, пишет временный файл и переименовывает',
      () async {
        final factory = _FakeSftpFactory();
        final target = _target(
          factory,
          config: _sftpConfig(_idA, remotePath: 'team/nightly/backups'),
        );
        final bytes = Uint8List.fromList(utf8.encode('{"encrypted":true}'));
        final uploaded = await target.upload(
          fileName: _backupName,
          bytes: bytes,
        );
        expect(uploaded.name, _backupName);
        expect(uploaded.size, bytes.length);
        expect(uploaded.modifiedAt, DateTime.utc(2026, 12, 27, 9, 30));
        expect(
          factory.server.directories,
          containsAll(<String>['team', 'team/nightly', 'team/nightly/backups']),
        );
        final finalPath = 'team/nightly/backups/$_backupName';
        expect(factory.server.files[finalPath], bytes);
        expect(
          factory.server.files.keys.where((key) => key.contains('.part')),
          isEmpty,
        );
        final operations = factory.server.operations;
        final uploadIndex = operations.indexWhere(
          (op) => op.startsWith('upload:') && op.contains('.part'),
        );
        final renameIndex = operations.indexWhere(
          (op) => op.startsWith('rename:') && op.endsWith(finalPath),
        );
        expect(uploadIndex, greaterThanOrEqualTo(0));
        expect(renameIndex, greaterThan(uploadIndex));
        await target.dispose();
      },
    );

    test('upload: ошибки загрузки/переименования удаляют временный файл', () async {
      final uploadFactory = _FakeSftpFactory();
      uploadFactory.server.seedDir('backups');
      uploadFactory.server.uploadFailure = const SftpFailure(
        SftpFailureKind.server,
        'SFTP-сервер отклонил операцию «загрузка резервной копии»',
      );
      final uploadTarget = _target(uploadFactory);
      await expectLater(
        uploadTarget.upload(
          fileName: _backupName,
          bytes: Uint8List.fromList(<int>[1]),
        ),
        throwsA(
          isA<BackupTargetException>().having(
            (e) => e.kind,
            'kind',
            BackupTargetErrorKind.server,
          ),
        ),
      );
      expect(uploadFactory.server.files, isEmpty);
      expect(
        uploadFactory.server.operations.any(
          (op) => op.startsWith('delete:') && op.contains('.part'),
        ),
        isTrue,
      );
      await uploadTarget.dispose();

      final renameFactory = _FakeSftpFactory();
      renameFactory.server.seedDir('backups');
      renameFactory.server.renameFailure = const SftpFailure(
        SftpFailureKind.server,
        'SFTP-сервер отклонил операцию «переименование файла резервной копии»',
      );
      final renameTarget = _target(renameFactory);
      await expectLater(
        renameTarget.upload(
          fileName: _backupName,
          bytes: Uint8List.fromList(<int>[1, 2]),
        ),
        throwsA(
          isA<BackupTargetException>().having(
            (e) => e.kind,
            'kind',
            BackupTargetErrorKind.server,
          ),
        ),
      );
      expect(
        renameFactory.server.files.keys.where((key) => key.contains('.part')),
        isEmpty,
      );
      await renameTarget.dispose();

      // Если не удалился и временный файл, исходная ошибка не теряется.
      final cleanupFactory = _FakeSftpFactory();
      cleanupFactory.server.seedDir('backups');
      cleanupFactory.server.uploadFailure = const SftpFailure(
        SftpFailureKind.server,
        'Ошибка загрузки',
      );
      cleanupFactory.server.writePartialBeforeUploadFailure = true;
      cleanupFactory.server.failPartDelete = true;
      final cleanupTarget = _target(cleanupFactory);
      await expectLater(
        cleanupTarget.upload(
          fileName: _backupName,
          bytes: Uint8List.fromList(<int>[1]),
        ),
        throwsA(
          isA<BackupTargetException>().having(
            (e) => e.message,
            'message',
            'Ошибка загрузки',
          ),
        ),
      );
      expect(
        cleanupFactory.server.files.keys.where((key) => key.contains('.part')),
        isNotEmpty,
      );
      await cleanupTarget.dispose();
    });

    test('upload: докачка .part с середины, перезапуск при лишних байтах и SHA-256 до rename', () async {
      final factory = _FakeSftpFactory();
      factory.server.seedDir('backups');
      final bytes = Uint8List.fromList(
        List<int>.generate(2000, (i) => (i * 7 + 3) % 251),
      );
      final tempPath = 'backups/.$_backupName.part';
      final target = _target(factory);

      factory.server.seedFile(tempPath, bytes.sublist(0, 777));
      await target.upload(fileName: _backupName, bytes: bytes);
      expect(factory.server.files['backups/$_backupName'], bytes);
      expect(factory.server.files.containsKey(tempPath), isFalse);
      expect(factory.server.operations, contains('upload:$tempPath@777'));
      expect(
        factory.server.operations.where((op) => op == 'upload:$tempPath@0'),
        isEmpty,
      );

      // Если временный файл длиннее исходного — он удаляется и пишется заново.
      await target.delete(_backupName);
      factory.server.seedFile(tempPath, List<int>.filled(bytes.length + 5, 9));
      await target.upload(fileName: _backupName, bytes: bytes);
      expect(factory.server.files['backups/$_backupName'], bytes);
      expect(factory.server.operations, contains('upload:$tempPath@0'));
      await target.dispose();
    });

    test('upload: сетевой обрыв сохраняет .part для докачки, несовпадение SHA-256 удаляет temp', () async {
      final factory = _FakeSftpFactory();
      factory.server.seedDir('backups');
      final bytes = Uint8List.fromList(
        List<int>.generate(3000, (i) => (i * 11) % 253),
      );
      final tempPath = 'backups/.$_backupName.part';
      factory.server.uploadFailure = const SftpFailure(
        SftpFailureKind.network,
        'Сеть недоступна',
      );
      factory.server.writePartialBeforeUploadFailure = true;
      factory.server.partialUploadLength = 1200;
      final first = _target(factory, maxAttempts: 1);
      await expectLater(
        first.upload(fileName: _backupName, bytes: bytes),
        throwsA(
          isA<BackupTargetException>().having(
            (e) => e.kind,
            'kind',
            BackupTargetErrorKind.network,
          ),
        ),
      );
      await first.dispose();
      expect(factory.server.files[tempPath], bytes.sublist(0, 1200));

      factory.server.uploadFailure = null;
      factory.server.writePartialBeforeUploadFailure = false;
      final second = _target(factory);
      await second.upload(fileName: _backupName, bytes: bytes);
      expect(factory.server.files['backups/$_backupName'], bytes);
      expect(factory.server.files.containsKey(tempPath), isFalse);
      expect(factory.server.operations, contains('upload:$tempPath@1200'));
      await second.dispose();

      // Подмена содержимого на сервере: SHA-256 не совпадает, temp удаляется.
      final badFactory = _FakeSftpFactory();
      badFactory.server.seedDir('backups');
      badFactory.server.sha256Override = '0' * 64;
      final badTarget = _target(badFactory);
      await expectLater(
        badTarget.upload(fileName: _backupName, bytes: bytes),
        throwsA(
          isA<BackupTargetException>()
              .having((e) => e.kind, 'kind', BackupTargetErrorKind.protocol)
              .having(
                (e) => e.message,
                'message',
                contains('Контрольная сумма'),
              ),
        ),
      );
      expect(
        badFactory.server.files.keys.where((key) => key.contains('.part')),
        isEmpty,
      );
      expect(
        badFactory.server.files.containsKey('backups/$_backupName'),
        isFalse,
      );
      await badTarget.dispose();
    });

    test(
      'upload: папка занята файлом, неверное имя, сбой ensureDirectory',
      () async {
        final factory = _FakeSftpFactory();
        factory.server.seedFile('backups', <int>[1]);
        final target = _target(factory);
        await expectLater(
          target.upload(
            fileName: _backupName,
            bytes: Uint8List.fromList(<int>[1]),
          ),
          throwsA(
            isA<BackupTargetException>()
                .having((e) => e.kind, 'kind', BackupTargetErrorKind.conflict)
                .having(
                  (e) => e.message,
                  'message',
                  contains('занят файлом, а не папкой'),
                ),
          ),
        );
        await expectLater(
          target.upload(
            fileName: 'evil.txt',
            bytes: Uint8List.fromList(<int>[1]),
          ),
          throwsA(
            isA<BackupTargetException>().having(
              (e) => e.kind,
              'kind',
              BackupTargetErrorKind.validation,
            ),
          ),
        );
        await target.dispose();
      },
    );

    test(
      'download/delete: лимит размера, notFound, symlink, идемпотентность',
      () async {
        final factory = _FakeSftpFactory();
        factory.server.seedFile('backups/$_backupName', <int>[1, 2, 3, 4]);
        factory.server.seedFile(
          'backups/lan-sync-backup-20261226-090000.lsyncbackup',
          <int>[1, 2, 3, 4, 5],
        );
        factory.server.seedFile(
          'backups/lan-sync-backup-20261225-090000.lsyncbackup',
          <int>[9],
          symlink: true,
        );
        final target = _target(factory, maxDownloadBytes: 4);
        final downloaded = await target.download(_backupName);
        expect(downloaded, <int>[1, 2, 3, 4]);
        expect(factory.server.lastMaxDownloadBytes, 4);

        await expectLater(
          target.download('lan-sync-backup-20261226-090000.lsyncbackup'),
          throwsA(
            isA<BackupTargetException>()
                .having((e) => e.kind, 'kind', BackupTargetErrorKind.protocol)
                .having((e) => e.message, 'message', contains('превышает')),
          ),
        );
        await expectLater(
          target.download('lan-sync-backup-20261225-090000.lsyncbackup'),
          throwsA(
            isA<BackupTargetException>()
                .having((e) => e.kind, 'kind', BackupTargetErrorKind.protocol)
                .having((e) => e.message, 'message', contains('Символическая')),
          ),
        );
        await expectLater(
          target.download('lan-sync-backup-20261224-090000.lsyncbackup'),
          throwsA(
            isA<BackupTargetException>()
                .having((e) => e.kind, 'kind', BackupTargetErrorKind.notFound)
                .having(
                  (e) => e.message,
                  'message',
                  'Резервная копия lan-sync-backup-20261224-090000.lsyncbackup не найдена на SFTP-сервере',
                ),
          ),
        );
        await expectLater(
          target.download('evil.txt'),
          throwsA(
            isA<BackupTargetException>().having(
              (e) => e.kind,
              'kind',
              BackupTargetErrorKind.validation,
            ),
          ),
        );

        // Удаление: notFound считается успехом (идемпотентность).
        await target.delete(_backupName);
        expect(
          factory.server.files.containsKey('backups/$_backupName'),
          isFalse,
        );
        await target.delete(_backupName);
        await expectLater(
          target.delete('evil.txt'),
          throwsA(isA<BackupTargetException>()),
        );
        factory.server.deleteFailure = const SftpFailure(
          SftpFailureKind.permissionDenied,
          'Доступ запрещён на SFTP-сервере: проверьте права пользователя на папку резервных копий',
        );
        await expectLater(
          target.delete('lan-sync-backup-20261226-090000.lsyncbackup'),
          throwsA(
            isA<BackupTargetException>().having(
              (e) => e.kind,
              'kind',
              BackupTargetErrorKind.auth,
            ),
          ),
        );
        await target.dispose();
        await target.dispose();
      },
    );

    test(
      'фабрика по умолчанию создаёт SftpTarget с переданными опциями',
      () async {
        final factory = _FakeSftpFactory();
        factory.server.seedDir('backups');
        final adapterFactory = DefaultBackupTargetAdapterFactory(
          options: _options(factory),
        );
        final adapter = adapterFactory.create(
          _sftpConfig(_idA),
          _secretConfig(),
        );
        expect(adapter, isA<SftpTarget>());
        final result = await adapter.probe();
        expect(result.ok, isTrue);
        await adapter.dispose();
        expect(factory.server.closedSessions, 1);
      },
    );
  });
}
