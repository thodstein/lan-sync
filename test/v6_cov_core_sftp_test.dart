import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/backup/backup_target.dart';
import 'package:lan_sync/core/backup/targets/sftp_target.dart';

const String _fingerprint =
    'SHA256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU';

String _pem({String? passphrase, int rounds = 4}) {
  final public = Uint8List.fromList(List<int>.generate(32, (i) => i + 1));
  final private = Uint8List.fromList(<int>[
    ...List<int>.generate(32, (i) => 200 - i),
    ...public,
  ]);
  final pair = OpenSSHEd25519KeyPair(public, private, 'test');
  return passphrase == null
      ? pair.toPem()
      : pair.toPem(passphrase: passphrase, rounds: rounds);
}

SftpConnectionSettings _settings({
  BackupTargetAuthType authType = BackupTargetAuthType.basic,
  String? password = 'secret',
  String? privateKey,
  String? passphrase,
  String fingerprint = _fingerprint,
  String username = 'user',
  List<SftpJumpSettings> jumpHosts = const <SftpJumpSettings>[],
}) {
  return SftpConnectionSettings(
    host: 'sftp.example.test',
    port: 2222,
    username: username,
    authType: authType,
    password: password,
    privateKey: privateKey,
    privateKeyPassphrase: passphrase,
    expectedHostKeyFingerprint: fingerprint,
    connectTimeout: const Duration(seconds: 1),
    operationTimeout: const Duration(seconds: 1),
    jumpHosts: jumpHosts,
  );
}

class _FakeConnection implements SftpSshConnection {
  _FakeConnection({this.authError, this.openSftpError});

  final Object? authError;
  final Object? openSftpError;
  int authenticateCalls = 0;
  int openSftpCalls = 0;
  int closeCalls = 0;

  @override
  Future<void> authenticate(Duration timeout) async {
    authenticateCalls++;
    if (authError != null) {
      throw authError!;
    }
  }

  @override
  Future<SftpClient> openSftp(Duration timeout) async {
    openSftpCalls++;
    if (openSftpError != null) {
      throw openSftpError!;
    }
    throw StateError('openSftp success is not supported in fake');
  }

  @override
  Future<SSHSocket> forwardLocal(
    String host,
    int port,
    Duration timeout,
  ) async {
    throw StateError('forwardLocal not supported');
  }

  @override
  Future<void> close() async {
    closeCalls++;
  }
}

class _FakeDialer implements SftpSshDialer {
  _FakeDialer(this.handler);

  final Future<SftpSshConnection> Function(
    String host,
    int port,
    String username,
    List<SSHIdentity>? identities,
    String? password,
    String expectedHostKeyFingerprint,
    void Function() onHostKeyMismatch,
    SftpSshConnection? via,
  )
  handler;

  int connectCalls = 0;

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
  }) {
    connectCalls++;
    return handler(
      host,
      port,
      username,
      identities,
      password,
      expectedHostKeyFingerprint,
      onHostKeyMismatch,
      via,
    );
  }
}

SftpFailure _failureOf(Object error) {
  expect(error, isA<SftpFailure>());
  return error as SftpFailure;
}

void main() {
  group('Sftp connection settings and key parsing', () {
    test('toString and failure formatting never expose secrets', () {
      final jump = const SftpJumpSettings(
        host: 'jump.test',
        port: 22,
        username: 'jumpuser',
        authType: BackupTargetAuthType.privateKey,
        password: 'top-secret-password',
        privateKey: 'PRIVATE-KEY',
        privateKeyPassphrase: 'passphrase',
        expectedHostKeyFingerprint: _fingerprint,
      );
      expect(jump.toString(), contains('jumpuser@jump.test:22'));
      expect(jump.toString(), isNot(contains('secret')));
      expect(jump.toString(), isNot(contains('passphrase')));
      final settings = _settings(
        authType: BackupTargetAuthType.basic,
        jumpHosts: <SftpJumpSettings>[jump],
      );
      expect(settings.toString(), contains('jumps: 1'));
      expect(settings.toString(), isNot(contains('secret')));
      const plain = SftpConnectionSettings(
        host: 'h',
        port: 22,
        username: 'u',
        authType: BackupTargetAuthType.basic,
        password: 'p',
        privateKey: null,
        privateKeyPassphrase: null,
        expectedHostKeyFingerprint: _fingerprint,
        connectTimeout: Duration(seconds: 1),
        operationTimeout: Duration(seconds: 1),
      );
      expect(plain.toString(), contains('u@h:22'));
      expect(plain.toString(), isNot(contains('jumps')));
      expect(
        const SftpFailure(SftpFailureKind.auth, 'denied').toString(),
        contains('SftpFailure(auth): denied'),
      );
      expect(const SftpPathInfo(SftpPathType.missing).exists, isFalse);
      expect(const SftpPathInfo(SftpPathType.file).exists, isTrue);
    });

    test('parseSftpPrivateKeyIdentities encrypted and invalid inputs', () {
      final pem = _pem();
      expect(parseSftpPrivateKeyIdentities(pem, null), hasLength(1));
      expect(
        () => parseSftpPrivateKeyIdentities('   ', null),
        throwsA(predicate<SftpFailure>((f) => f.kind == SftpFailureKind.auth)),
      );
      final encrypted = _pem(passphrase: 'correct horse', rounds: 4);
      expect(
        () => parseSftpPrivateKeyIdentities(encrypted, null),
        throwsA(
          predicate<SftpFailure>(
            (f) =>
                f.kind == SftpFailureKind.auth &&
                f.message.contains('парольную фразу'),
          ),
        ),
      );
      expect(
        () => parseSftpPrivateKeyIdentities(encrypted, 'wrong phrase'),
        throwsA(
          predicate<SftpFailure>(
            (f) =>
                f.kind == SftpFailureKind.auth &&
                f.message.contains('расшифровать'),
          ),
        ),
      );
      expect(
        parseSftpPrivateKeyIdentities(encrypted, 'correct horse'),
        hasLength(1),
      );
      expect(
        () => parseSftpPrivateKeyIdentities('not a pem', null),
        throwsA(
          predicate<SftpFailure>((f) => f.kind == SftpFailureKind.invalidKey),
        ),
      );
      expect(matchesSftpHostKeyFingerprint('', <int>[1, 2]), isFalse);
      expect(
        matchesSftpHostKeyFingerprint(_fingerprint, _fingerprint.codeUnits),
        isTrue,
      );
    });
  });

  group('DartSshSftpSession connect error mapping', () {
    Future<SftpFailure> connectFailure({
      required _FakeDialer dialer,
      SftpConnectionSettings? settings,
    }) async {
      final session = DartSshSftpSession(
        settings ?? _settings(),
        dialer: dialer,
      );
      try {
        await session.connect();
        fail('connect should fail');
      } catch (error) {
        return _failureOf(error);
      }
    }

    test('auth configuration errors before dialing', () async {
      var dialCalls = 0;
      final dialer = _FakeDialer((a, b, c, d, e, f, g, h) async {
        dialCalls++;
        return _FakeConnection();
      });
      final none = await connectFailure(
        dialer: dialer,
        settings: _settings(authType: BackupTargetAuthType.bearer),
      );
      expect(none.kind, SftpFailureKind.auth);
      expect(none.message, contains('авторизацию'));
      final noUser = await connectFailure(
        dialer: dialer,
        settings: _settings(username: '  '),
      );
      expect(noUser.kind, SftpFailureKind.auth);
      final noPass = await connectFailure(
        dialer: dialer,
        settings: _settings(password: '   '),
      );
      expect(noPass.kind, SftpFailureKind.auth);
      final badFp = await connectFailure(
        dialer: dialer,
        settings: _settings(fingerprint: 'bad'),
      );
      expect(badFp.kind, SftpFailureKind.hostKeyMismatch);
      final badKey = await connectFailure(
        dialer: dialer,
        settings: _settings(
          authType: BackupTargetAuthType.privateKey,
          privateKey: 'bad key',
        ),
      );
      expect(badKey.kind, SftpFailureKind.invalidKey);
      // Jump host validation errors.
      final badJumpUser = await connectFailure(
        dialer: dialer,
        settings: _settings(
          jumpHosts: const <SftpJumpSettings>[
            SftpJumpSettings(
              host: 'jump',
              port: 22,
              username: '',
              authType: BackupTargetAuthType.basic,
              password: 'p',
              privateKey: null,
              privateKeyPassphrase: null,
              expectedHostKeyFingerprint: _fingerprint,
            ),
          ],
        ),
      );
      expect(badJumpUser.kind, SftpFailureKind.auth);
      expect(badJumpUser.message, contains('jump-сервера #1'));
      final badJumpFp = await connectFailure(
        dialer: dialer,
        settings: _settings(
          jumpHosts: const <SftpJumpSettings>[
            SftpJumpSettings(
              host: 'jump',
              port: 22,
              username: 'u',
              authType: BackupTargetAuthType.basic,
              password: 'p',
              privateKey: null,
              privateKeyPassphrase: null,
              expectedHostKeyFingerprint: 'bad',
            ),
          ],
        ),
      );
      expect(badJumpFp.kind, SftpFailureKind.hostKeyMismatch);
      expect(badJumpFp.message, contains('jump-сервера #1'));
      expect(dialCalls, 0);
    });

    test('maps network, timeout, hostkey, auth and generic errors', () async {
      final timeout = await connectFailure(
        dialer: _FakeDialer((a, b, c, d, e, f, g, h) async {
          return _FakeConnection(authError: TimeoutException('slow'));
        }),
      );
      expect(timeout.kind, SftpFailureKind.timeout);

      final socket = await connectFailure(
        dialer: _FakeDialer((a, b, c, d, e, f, g, h) async {
          return _FakeConnection(
            authError: const SocketException('network down'),
          );
        }),
      );
      expect(socket.kind, SftpFailureKind.network);

      final hostKey = await connectFailure(
        dialer: _FakeDialer((a, b, c, d, e, f, g, h) async {
          return _FakeConnection(authError: SSHHostkeyError('mismatch'));
        }),
      );
      expect(hostKey.kind, SftpFailureKind.hostKeyMismatch);

      final authTimeout = await connectFailure(
        dialer: _FakeDialer((a, b, c, d, e, f, g, h) async {
          return _FakeConnection(
            authError: SSHAuthAbortError('authentication timed out'),
          );
        }),
      );
      expect(authTimeout.kind, SftpFailureKind.timeout);
      expect(authTimeout.message, contains('аутентификации'));

      final authAbort = await connectFailure(
        dialer: _FakeDialer((a, b, c, d, e, f, g, h) async {
          return _FakeConnection(authError: SSHAuthAbortError('denied'));
        }),
      );
      expect(authAbort.kind, SftpFailureKind.auth);
      expect(authAbort.message, contains('логин и пароль'));

      final authFail = await connectFailure(
        dialer: _FakeDialer((a, b, c, d, e, f, g, h) async {
          return _FakeConnection(authError: SSHAuthFailError('bad password'));
        }),
      );
      expect(authFail.kind, SftpFailureKind.auth);

      final byKey = await connectFailure(
        dialer: _FakeDialer((a, b, c, d, e, f, g, h) async {
          expect(d, isNotNull);
          expect(d, hasLength(1));
          return _FakeConnection(authError: SSHAuthFailError('bad key'));
        }),
        settings: _settings(
          authType: BackupTargetAuthType.privateKey,
          password: null,
          privateKey: _pem(),
        ),
      );
      expect(byKey.kind, SftpFailureKind.auth);
      expect(byKey.message, contains('по ключу'));

      final handshake = await connectFailure(
        dialer: _FakeDialer((a, b, c, d, e, f, g, h) async {
          return _FakeConnection(
            authError: SSHHandshakeError('handshake failed'),
          );
        }),
      );
      expect(handshake.kind, SftpFailureKind.network);
      expect(handshake.message, contains('SSH-соединение'));

      final genericSsh = await connectFailure(
        dialer: _FakeDialer((a, b, c, d, e, f, g, h) async {
          return _FakeConnection(authError: SSHPacketError('broken'));
        }),
      );
      expect(genericSsh.kind, SftpFailureKind.network);
      expect(genericSsh.message, contains('прервано'));

      final generic = await connectFailure(
        dialer: _FakeDialer((a, b, c, d, e, f, g, h) async {
          return _FakeConnection(authError: StateError('unknown'));
        }),
      );
      expect(generic.kind, SftpFailureKind.network);
      expect(generic.message, contains('Не удалось подключиться'));

      final sftpFailure = await connectFailure(
        dialer: _FakeDialer((a, b, c, d, e, f, g, h) async {
          return _FakeConnection(
            authError: const SftpFailure(
              SftpFailureKind.protocol,
              'custom failure',
            ),
          );
        }),
      );
      expect(sftpFailure.kind, SftpFailureKind.protocol);
      expect(sftpFailure.message, 'custom failure');
    });

    test(
      'host key mismatch callback wins; failed connections are cleaned up',
      () async {
        late _FakeConnection created;
        final mismatch = await connectFailure(
          dialer: _FakeDialer((a, b, c, d, e, f, g, h) async {
            created = _FakeConnection(authError: StateError('rejected'));
            g();
            return created;
          }),
        );
        expect(mismatch.kind, SftpFailureKind.hostKeyMismatch);
        expect(mismatch.message, contains('MITM'));
        expect(created.closeCalls, 1);

        // Jump server connects, target auth fails -> both connections closed.
        final connections = <_FakeConnection>[];
        final dialer = _FakeDialer((a, b, c, d, e, f, g, h) async {
          if (connections.isEmpty) {
            final jump = _FakeConnection();
            connections.add(jump);
            return jump;
          }
          final target = _FakeConnection(
            authError: SSHAuthFailError('no access'),
          );
          connections.add(target);
          expect(h, isNotNull);
          return target;
        });
        final failure = await connectFailure(
          dialer: dialer,
          settings: _settings(
            jumpHosts: const <SftpJumpSettings>[
              SftpJumpSettings(
                host: 'jump',
                port: 22,
                username: 'jumpuser',
                authType: BackupTargetAuthType.basic,
                password: 'secret',
                privateKey: null,
                privateKeyPassphrase: null,
                expectedHostKeyFingerprint: _fingerprint,
              ),
            ],
          ),
        );
        expect(failure.kind, SftpFailureKind.auth);
        expect(connections, hasLength(2));
        expect(connections.every((c) => c.closeCalls == 1), isTrue);
        expect(dialer.connectCalls, 2);

        // Jump host mismatch callback has its own message.
        final jumpMismatch = await connectFailure(
          dialer: _FakeDialer((a, b, c, d, e, f, g, h) async {
            g();
            throw StateError('jump rejected');
          }),
          settings: _settings(
            jumpHosts: const <SftpJumpSettings>[
              SftpJumpSettings(
                host: 'jump',
                port: 22,
                username: 'jumpuser',
                authType: BackupTargetAuthType.basic,
                password: 'secret',
                privateKey: null,
                privateKeyPassphrase: null,
                expectedHostKeyFingerprint: _fingerprint,
              ),
            ],
          ),
        );
        expect(jumpMismatch.kind, SftpFailureKind.hostKeyMismatch);
        expect(jumpMismatch.message, contains('jump-сервера'));
      },
    );

    test('openSftp failure and closed session are mapped', () async {
      final opened = await connectFailure(
        dialer: _FakeDialer((a, b, c, d, e, f, g, h) async {
          return _FakeConnection(
            openSftpError: SSHHandshakeError('sftp unavailable'),
          );
        }),
      );
      expect(opened.kind, SftpFailureKind.network);

      final session = DartSshSftpSession(
        _settings(),
        dialer: _FakeDialer((a, b, c, d, e, f, g, h) async {
          return _FakeConnection();
        }),
      );
      await session.close();
      await expectLater(
        session.connect(),
        throwsA(
          predicate<SftpFailure>(
            (f) =>
                f.kind == SftpFailureKind.unknown &&
                f.message.contains('закрыта'),
          ),
        ),
      );
      await expectLater(
        session.statPath('file.txt'),
        throwsA(
          predicate<SftpFailure>((f) => f.kind == SftpFailureKind.network),
        ),
      );
      await expectLater(
        session.deleteFile('file.txt'),
        throwsA(isA<SftpFailure>()),
      );
      expect(await session.statPath(''), isA<SftpPathInfo>());
      await session.close();
    });
  });
}
