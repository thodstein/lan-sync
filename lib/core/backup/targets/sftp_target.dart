/// SFTP-адаптер внешней цели резервного копирования (SSH): обязательная
/// проверка отпечатка ключа сервера, пароль или приватный ключ, загрузка через
/// временный файл и rename, лимиты размера и маппинг ошибок без секретов.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:dartssh2/dartssh2.dart';

import '../backup_target.dart';
import 'backup_target_adapter.dart';

/// Вид ошибки SFTP-сессии до преобразования в [BackupTargetException].
enum SftpFailureKind {
  notFound,
  permissionDenied,
  auth,
  hostKeyMismatch,
  invalidKey,
  network,
  timeout,
  protocol,
  unsupported,
  server,
  conflict,
  unknown,
}

/// Внутренняя ошибка SFTP-сессии. Сообщения не содержат секретов.
class SftpFailure implements Exception {
  const SftpFailure(this.kind, this.message, {this.code});

  final SftpFailureKind kind;
  final String message;
  final int? code;

  @override
  String toString() => 'SftpFailure(${kind.name}): $message';
}

/// Параметры одного jump-сервера ProxyJump. Секреты не попадают в [toString].
class SftpJumpSettings {
  const SftpJumpSettings({
    required this.host,
    required this.port,
    required this.username,
    required this.authType,
    required this.password,
    required this.privateKey,
    required this.privateKeyPassphrase,
    required this.expectedHostKeyFingerprint,
  });

  final String host;
  final int port;
  final String username;
  final BackupTargetAuthType authType;
  final String? password;
  final String? privateKey;
  final String? privateKeyPassphrase;
  final String expectedHostKeyFingerprint;

  @override
  String toString() =>
      'SftpJumpSettings($username@$host:$port, auth: ${authType.name})';
}

/// Параметры подключения SFTP. Секреты не попадают в [toString].
class SftpConnectionSettings {
  const SftpConnectionSettings({
    required this.host,
    required this.port,
    required this.username,
    required this.authType,
    required this.password,
    required this.privateKey,
    required this.privateKeyPassphrase,
    required this.expectedHostKeyFingerprint,
    required this.connectTimeout,
    required this.operationTimeout,
    this.jumpHosts = const <SftpJumpSettings>[],
  });

  final String host;
  final int port;
  final String username;
  final BackupTargetAuthType authType;
  final String? password;
  final String? privateKey;
  final String? privateKeyPassphrase;
  final String expectedHostKeyFingerprint;
  final Duration connectTimeout;
  final Duration operationTimeout;

  /// Цепочка jump-серверов (от клиента к целевому SFTP-серверу).
  final List<SftpJumpSettings> jumpHosts;

  @override
  String toString() =>
      'SftpConnectionSettings($username@$host:$port, auth: ${authType.name}'
      '${jumpHosts.isEmpty ? '' : ', jumps: ${jumpHosts.length}'})';
}

/// Тип объекта в файловой системе SFTP.
enum SftpPathType { missing, directory, file, other }

/// Результат проверки пути на SFTP-сервере.
class SftpPathInfo {
  const SftpPathInfo(this.type);

  final SftpPathType type;

  bool get exists => type != SftpPathType.missing;
}

/// Запись каталога SFTP.
class SftpDirectoryEntry {
  const SftpDirectoryEntry({
    required this.name,
    required this.isDirectory,
    this.isSymbolicLink = false,
    this.size,
    this.modifiedAt,
  });

  final String name;
  final bool isDirectory;
  final bool isSymbolicLink;
  final int? size;
  final DateTime? modifiedAt;
}

/// Дескриптор потоковой записи файла в SFTP-сессии.
abstract class SftpWriteHandle {
  /// Дописывает фрагмент данных в текущую позицию файла.
  Future<void> write(List<int> bytes);

  /// Сбрасывает данные и закрывает файл.
  Future<void> close();

  /// Закрывает файл при ошибке/обрыве, не маскируя исходную ошибку.
  Future<void> abort();
}

/// Минимальная абстракция SFTP-сессии: позволяет тестировать адаптер без
/// реального SSH-сервера. Пути относительны домашней папке пользователя.
abstract class SftpSession {
  Future<void> connect();
  Future<SftpPathInfo> statPath(String path);
  Future<List<SftpDirectoryEntry>> listDirectory(String path);
  Future<void> ensureDirectory(String path);
  Future<void> uploadFile(String path, Uint8List bytes, {int offset = 0});
  Future<void> renameFile(String oldPath, String newPath);
  Future<Uint8List> downloadFile(String path, {required int maxBytes});
  Future<void> deleteFile(String path);
  Future<void> close();

  /// Размер существующего временного файла для докачки (null — файла нет).
  Future<int?> tempFileSize(String path);

  /// SHA-256 (hex) файла на сервере, прочитанного потоково.
  Future<String> sha256File(String path);
}

/// Контракт SFTP-сессии с потоковой записью и чтением файлов.
///
/// Реализуется [DartSshSftpSession] и потоковыми fake-сессиями. Сессии,
/// реализующие только [SftpSession], получают запасные реализации через
/// расширение [SftpSessionStreaming] поверх uploadFile/downloadFile.
abstract interface class SftpStreamingSession {
  /// Открывает потоковый дескриптор записи в [path] со смещения [offset].
  Future<SftpWriteHandle> openWriteHandle(String path, {int offset = 0});

  /// Потоково читает файл порциями с проверкой типа и лимита размера.
  Stream<List<int>> openReadStream(String path, {required int maxBytes});
}

/// Потоковые методы для любой [SftpSession] с запасными реализациями.
extension SftpSessionStreaming on SftpSession {
  /// Открывает потоковый дескриптор записи (для обычных сессий — через
  /// [SftpSession.uploadFile] порциями).
  Future<SftpWriteHandle> openWriteHandle(String path, {int offset = 0}) {
    final self = this;
    if (self is SftpStreamingSession) {
      return (self as SftpStreamingSession).openWriteHandle(
        path,
        offset: offset,
      );
    }
    if (offset < 0) {
      return Future<SftpWriteHandle>.error(
        const SftpFailure(
          SftpFailureKind.protocol,
          'Некорректное смещение докачки файла',
        ),
      );
    }
    return Future<SftpWriteHandle>.value(
      _FallbackSftpWriteHandle(self, path, offset),
    );
  }

  /// Потоково читает файл порциями (для обычных сессий — через
  /// [SftpSession.downloadFile]).
  Stream<List<int>> openReadStream(
    String path, {
    required int maxBytes,
  }) async* {
    final self = this;
    if (self is SftpStreamingSession) {
      yield* (self as SftpStreamingSession).openReadStream(
        path,
        maxBytes: maxBytes,
      );
      return;
    }
    final data = await self.downloadFile(path, maxBytes: maxBytes);
    for (var start = 0; start < data.length; start += _sftpStreamChunkSize) {
      final end = start + _sftpStreamChunkSize < data.length
          ? start + _sftpStreamChunkSize
          : data.length;
      yield Uint8List.sublistView(data, start, end);
    }
  }
}

const int _sftpStreamChunkSize = 256 * 1024;

/// Запасной дескриптор записи: использует [SftpSession.uploadFile] порциями.
class _FallbackSftpWriteHandle implements SftpWriteHandle {
  _FallbackSftpWriteHandle(this._session, this._path, this._offset);

  final SftpSession _session;
  final String _path;
  int _offset;
  bool _closed = false;
  bool _created = false;

  @override
  Future<void> write(List<int> bytes) async {
    if (_closed) {
      throw const SftpFailure(
        SftpFailureKind.protocol,
        'Попытка записи в уже закрытый файл SFTP',
      );
    }
    if (bytes.isEmpty) {
      if (!_created && _offset == 0) {
        await _session.uploadFile(_path, Uint8List(0), offset: 0);
        _created = true;
      }
      return;
    }
    final data = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    await _session.uploadFile(_path, data, offset: _offset);
    _offset += data.length;
    _created = true;
  }

  @override
  Future<void> close() async {
    _closed = true;
  }

  @override
  Future<void> abort() async {
    _closed = true;
  }
}

typedef SftpSessionFactory = SftpSession Function(
  SftpConnectionSettings settings,
);

bool _secureEquals(String a, String b) {
  if (a.length != b.length) {
    return false;
  }
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
  }
  return diff == 0;
}

/// Сверяет отпечаток ключа сервера из callback dartssh2 (UTF-8 `SHA256:...`)
/// с ожидаемым отпечатком из конфигурации цели.
bool matchesSftpHostKeyFingerprint(String expected, List<int> fingerprintUtf8) {
  final actual = normalizeBackupHostKeyFingerprint(
    utf8.decode(fingerprintUtf8, allowMalformed: true),
  );
  final target = normalizeBackupHostKeyFingerprint(expected);
  if (actual.length < 7 || target.length < 7) {
    return false;
  }
  return _secureEquals(actual, target);
}

/// Разбирает приватный ключ SSH (OpenSSH, PKCS#1 RSA, SEC1 EC). Парольная
/// фраза нужна только для зашифрованных ключей.
List<SSHIdentity> parseSftpPrivateKeyIdentities(
  String pemText,
  String? passphrase,
) {
  final pem = pemText.trim();
  if (pem.isEmpty) {
    throw const SftpFailure(
      SftpFailureKind.auth,
      'Не задан приватный ключ SSH',
    );
  }
  final phrase = passphrase == null || passphrase.isEmpty ? null : passphrase;
  List<SSHKeyPair> pairs;
  try {
    pairs = SSHKeyPair.fromPem(pem);
  } on SSHKeyDecryptError {
    if (phrase == null) {
      throw const SftpFailure(
        SftpFailureKind.auth,
        'Приватный ключ SSH зашифрован — укажите парольную фразу приватного ключа',
      );
    }
    try {
      pairs = SSHKeyPair.fromPem(pem, phrase);
    } on SSHKeyDecryptError {
      throw const SftpFailure(
        SftpFailureKind.auth,
        'Не удалось расшифровать приватный ключ SSH: проверьте парольную фразу',
      );
    } on SSHKeyDecodeError {
      throw const SftpFailure(
        SftpFailureKind.invalidKey,
        'Некорректный приватный ключ SSH (ожидается PEM в формате OpenSSH, PKCS#1 RSA или SEC1 EC)',
      );
    } on UnsupportedError {
      throw const SftpFailure(
        SftpFailureKind.invalidKey,
        'Неподдерживаемый тип приватного ключа SSH (используйте Ed25519 или RSA/ECDSA)',
      );
    }
  } on SSHKeyDecodeError {
    throw const SftpFailure(
      SftpFailureKind.invalidKey,
      'Некорректный приватный ключ SSH (ожидается PEM в формате OpenSSH, PKCS#1 RSA или SEC1 EC)',
    );
  } on UnsupportedError {
    throw const SftpFailure(
      SftpFailureKind.invalidKey,
      'Неподдерживаемый тип приватного ключа SSH (используйте Ed25519 или RSA/ECDSA)',
    );
  } on FormatException {
    throw const SftpFailure(
      SftpFailureKind.invalidKey,
      'Некорректный приватный ключ SSH (ожидается PEM в формате OpenSSH, PKCS#1 RSA или SEC1 EC)',
    );
  } on ArgumentError {
    throw const SftpFailure(
      SftpFailureKind.invalidKey,
      'Некорректный приватный ключ SSH (ожидается PEM в формате OpenSSH, PKCS#1 RSA или SEC1 EC)',
    );
  }
  if (pairs.isEmpty) {
    throw const SftpFailure(
      SftpFailureKind.invalidKey,
      'Не удалось прочитать приватный ключ SSH',
    );
  }
  return pairs;
}

const String _hostKeyMismatchMessage =
    'Отпечаток ключа SFTP-сервера не совпадает с указанным (SHA256:...) — '
    'подключение отклонено, возможна атака MITM';

/// Открытое SSH-соединение одного звена цепочки ProxyJump (инъекция в тестах).
abstract class SftpSshConnection {
  Future<void> authenticate(Duration timeout);
  Future<SftpClient> openSftp(Duration timeout);
  Future<SSHSocket> forwardLocal(String host, int port, Duration timeout);
  Future<void> close();
}

/// Открывает SSH-соединения для SFTP; [via] задаёт ProxyJump-туннель через
/// уже установленное соединение jump-сервера.
abstract class SftpSshDialer {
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
  });
}

class _DartSshConnection implements SftpSshConnection {
  _DartSshConnection(this._client);

  final SSHClient _client;

  @override
  Future<void> authenticate(Duration timeout) =>
      _client.authenticated.timeout(timeout);

  @override
  Future<SftpClient> openSftp(Duration timeout) =>
      _client.sftp().timeout(timeout);

  @override
  Future<SSHSocket> forwardLocal(
    String host,
    int port,
    Duration timeout,
  ) async {
    // SSHForwardChannel реализует SSHSocket — поверх него поднимаем
    // следующий SSHClient (вложенный ProxyJump-туннель).
    final channel = await _client.forwardLocal(host, port).timeout(timeout);
    return channel;
  }

  @override
  Future<void> close() async {
    try {
      await _client.close();
    } catch (_) {}
  }
}

class _DartSshDialer implements SftpSshDialer {
  const _DartSshDialer();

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
    final SSHSocket socket;
    if (via == null) {
      socket = await SSHSocket.connect(host, port, timeout: connectTimeout);
    } else if (via is _DartSshConnection) {
      socket = await via.forwardLocal(host, port, connectTimeout);
    } else {
      throw const SftpFailure(
        SftpFailureKind.network,
        'Неподдерживаемое ProxyJump-соединение',
      );
    }
    final client = SSHClient(
      socket,
      username: username,
      identities: identities,
      onPasswordRequest: password == null ? null : () => password,
      onVerifyHostKey: (type, fingerprint) {
        final matches = matchesSftpHostKeyFingerprint(
          expectedHostKeyFingerprint,
          fingerprint,
        );
        if (!matches) {
          onHostKeyMismatch();
        }
        return matches;
      },
      handshakeTimeout: connectTimeout,
      authTimeout: authTimeout,
      keepAliveInterval: const Duration(seconds: 30),
    );
    return _DartSshConnection(client);
  }
}

class _PreparedSshAuth {
  const _PreparedSshAuth({this.identities, this.password});

  final List<SSHIdentity>? identities;
  final String? password;
}

/// Реальная SFTP-сессия через dartssh2 (SSH + подсистема sftp), в том числе
/// через цепочку ProxyJump (`SSHClient.forwardLocal` → `SSHSocket` →
/// вложенный `SSHClient`). Отпечаток ключа проверяется на каждом прыжке.
class DartSshSftpSession implements SftpSession, SftpStreamingSession {
  DartSshSftpSession(this.settings, {SftpSshDialer? dialer})
    : _dialer = dialer ?? const _DartSshDialer();

  final SftpConnectionSettings settings;
  final SftpSshDialer _dialer;
  SftpClient? _sftp;
  List<SftpSshConnection> _connections = <SftpSshConnection>[];
  String? _hostKeyMismatchDetail;
  bool _closed = false;

  _PreparedSshAuth _prepareAuth({
    required String username,
    required BackupTargetAuthType authType,
    required String? password,
    required String? privateKey,
    required String? privateKeyPassphrase,
  }) {
    if (username.isEmpty) {
      throw const SftpFailure(SftpFailureKind.auth, 'Не задан логин SFTP');
    }
    if (authType == BackupTargetAuthType.privateKey) {
      return _PreparedSshAuth(
        identities: parseSftpPrivateKeyIdentities(
          privateKey ?? '',
          privateKeyPassphrase,
        ),
      );
    }
    if (authType != BackupTargetAuthType.basic) {
      throw const SftpFailure(
        SftpFailureKind.auth,
        'Для SFTP выберите авторизацию по паролю или приватному ключу',
      );
    }
    final value = password ?? '';
    if (value.trim().isEmpty) {
      throw const SftpFailure(SftpFailureKind.auth, 'Не задан пароль SSH');
    }
    return _PreparedSshAuth(password: value);
  }

  @override
  Future<void> connect() async {
    if (_closed) {
      throw const SftpFailure(
        SftpFailureKind.unknown,
        'SFTP-сессия уже закрыта',
      );
    }
    if (_sftp != null) {
      return;
    }
    final username = settings.username.trim();
    final targetAuth = _prepareAuth(
      username: username,
      authType: settings.authType,
      password: settings.password,
      privateKey: settings.privateKey,
      privateKeyPassphrase: settings.privateKeyPassphrase,
    );
    if (!isValidBackupHostKeyFingerprint(settings.expectedHostKeyFingerprint)) {
      throw const SftpFailure(
        SftpFailureKind.hostKeyMismatch,
        'Не задан корректный отпечаток ключа SFTP-сервера (SHA256:...)',
      );
    }

    final jumpAuths = <_PreparedSshAuth>[];
    for (var i = 0; i < settings.jumpHosts.length; i++) {
      final jump = settings.jumpHosts[i];
      final label = 'jump-сервера #${i + 1}';
      if (jump.username.trim().isEmpty) {
        throw SftpFailure(SftpFailureKind.auth, 'Не задан логин $label');
      }
      if (!isValidBackupHostKeyFingerprint(jump.expectedHostKeyFingerprint)) {
        throw SftpFailure(
          SftpFailureKind.hostKeyMismatch,
          'Не задан корректный отпечаток ключа $label (SHA256:...)',
        );
      }
      jumpAuths.add(
        _prepareAuth(
          username: jump.username.trim(),
          authType: jump.authType,
          password: jump.password,
          privateKey: jump.privateKey,
          privateKeyPassphrase: jump.privateKeyPassphrase,
        ),
      );
    }

    _hostKeyMismatchDetail = null;
    final connections = <SftpSshConnection>[];
    try {
      SftpSshConnection? previous;
      for (var i = 0; i < settings.jumpHosts.length; i++) {
        final jump = settings.jumpHosts[i];
        final auth = jumpAuths[i];
        final label = '${jump.host.trim()}:${jump.port}';
        final connection = await _dialer.connect(
          host: jump.host.trim(),
          port: jump.port,
          username: jump.username.trim(),
          identities: auth.identities,
          password: auth.password,
          expectedHostKeyFingerprint: normalizeBackupHostKeyFingerprint(
            jump.expectedHostKeyFingerprint,
          ),
          connectTimeout: settings.connectTimeout,
          authTimeout: settings.connectTimeout,
          onHostKeyMismatch: () {
            _hostKeyMismatchDetail ??=
                'Отпечаток ключа jump-сервера $label не совпадает с указанным '
                '(SHA256:...) — подключение отклонено, возможна атака MITM';
          },
          via: previous,
        );
        connections.add(connection);
        await connection.authenticate(settings.connectTimeout);
        previous = connection;
      }
      final targetConnection = await _dialer.connect(
        host: settings.host,
        port: settings.port,
        username: username,
        identities: targetAuth.identities,
        password: targetAuth.password,
        expectedHostKeyFingerprint: normalizeBackupHostKeyFingerprint(
          settings.expectedHostKeyFingerprint,
        ),
        connectTimeout: settings.connectTimeout,
        authTimeout: settings.connectTimeout,
        onHostKeyMismatch: () {
          _hostKeyMismatchDetail ??= _hostKeyMismatchMessage;
        },
        via: previous,
      );
      connections.add(targetConnection);
      await targetConnection.authenticate(settings.connectTimeout);
      final sftp = await targetConnection.openSftp(settings.operationTimeout);
      _connections = connections;
      _sftp = sftp;
    } catch (error) {
      await _cleanupConnections(connections);
      final mismatch = _hostKeyMismatchDetail;
      if (mismatch != null) {
        throw SftpFailure(SftpFailureKind.hostKeyMismatch, mismatch);
      }
      if (error is SftpFailure) {
        rethrow;
      }
      if (error is TimeoutException) {
        throw const SftpFailure(
          SftpFailureKind.timeout,
          'Превышено время ожидания подключения к SFTP-серверу',
        );
      }
      if (error is SocketException) {
        throw const SftpFailure(
          SftpFailureKind.network,
          'Не удалось подключиться к SFTP-серверу (сеть недоступна или сервер не отвечает)',
        );
      }
      if (error is SSHHostkeyError) {
        throw const SftpFailure(
          SftpFailureKind.hostKeyMismatch,
          _hostKeyMismatchMessage,
        );
      }
      if (error is SSHAuthAbortError) {
        final message = error.message.toLowerCase();
        if (message.contains('timed out')) {
          throw const SftpFailure(
            SftpFailureKind.timeout,
            'Превышено время ожидания аутентификации на SFTP-сервере',
          );
        }
        throw _authFailure(targetAuth.identities != null);
      }
      if (error is SSHAuthError) {
        throw _authFailure(targetAuth.identities != null);
      }
      if (error is SSHHandshakeError) {
        throw const SftpFailure(
          SftpFailureKind.network,
          'Не удалось установить SSH-соединение с SFTP-сервером',
        );
      }
      if (error is SSHError) {
        throw const SftpFailure(
          SftpFailureKind.network,
          'Соединение с SFTP-сервером прервано при подключении',
        );
      }
      throw const SftpFailure(
        SftpFailureKind.network,
        'Не удалось подключиться к SFTP-серверу',
      );
    }
  }

  SftpFailure _authFailure(bool byKey) => SftpFailure(
    SftpFailureKind.auth,
    byKey
        ? 'Не удалось авторизоваться на SFTP-сервере по ключу: проверьте логин, приватный ключ и права пользователя'
        : 'Не удалось авторизоваться на SFTP-сервере: проверьте логин и пароль SSH',
  );

  Future<void> _cleanupConnections(List<SftpSshConnection> connections) async {
    for (final connection in connections.reversed) {
      try {
        await connection.close();
      } catch (_) {}
    }
  }

  Future<void> _cleanup() async {
    final sftp = _sftp;
    _sftp = null;
    final connections = _connections;
    _connections = <SftpSshConnection>[];
    if (sftp != null) {
      try {
        await sftp.close();
      } catch (_) {}
    }
    await _cleanupConnections(connections);
  }

  Future<T> _run<T>(
    String action,
    Future<T> Function(SftpClient sftp) operation,
  ) async {
    final sftp = _sftp;
    if (sftp == null) {
      throw const SftpFailure(
        SftpFailureKind.network,
        'Соединение с SFTP-сервером не установлено',
      );
    }
    try {
      return await operation(sftp).timeout(settings.operationTimeout);
    } catch (error) {
      throw _mapError(error, action);
    }
  }

  SftpFailure _mapError(Object error, String action) {
    if (error is SftpFailure) {
      return error;
    }
    if (error is TimeoutException) {
      return SftpFailure(
        SftpFailureKind.timeout,
        'Превышено время ожидания ответа SFTP-сервера при операции «$action»',
      );
    }
    if (error is SftpStatusError) {
      return _mapStatusError(error, action);
    }
    if (error is SftpError) {
      return SftpFailure(
        SftpFailureKind.protocol,
        'Ошибка SFTP-протокола при операции «$action»',
      );
    }
    if (error is SocketException) {
      return const SftpFailure(
        SftpFailureKind.network,
        'Сеть недоступна при обращении к SFTP-серверу',
      );
    }
    if (error is SSHError) {
      return SftpFailure(
        SftpFailureKind.network,
        'Соединение с SFTP-сервером прервано при операции «$action»',
      );
    }
    return SftpFailure(
      SftpFailureKind.unknown,
      'Не удалось выполнить операцию SFTP «$action»',
    );
  }

  SftpFailure _mapStatusError(SftpStatusError error, String action) {
    final code = error.code;
    if (code == SftpStatusCode.noSuchFile) {
      return SftpFailure(
        SftpFailureKind.notFound,
        'Файл или папка не найдены на SFTP-сервере',
        code: code,
      );
    }
    if (code == SftpStatusCode.permissionDenied) {
      return SftpFailure(
        SftpFailureKind.permissionDenied,
        'Доступ запрещён на SFTP-сервере: проверьте права пользователя на папку резервных копий',
        code: code,
      );
    }
    if (code == SftpStatusCode.noConnection ||
        code == SftpStatusCode.connectionLost) {
      return SftpFailure(
        SftpFailureKind.network,
        'Соединение с SFTP-сервером потеряно',
        code: code,
      );
    }
    if (code == SftpStatusCode.opUnsupported) {
      return SftpFailure(
        SftpFailureKind.unsupported,
        'SFTP-сервер не поддерживает операцию «$action»',
        code: code,
      );
    }
    if (code == SftpStatusCode.badMessage) {
      return SftpFailure(
        SftpFailureKind.protocol,
        'Некорректный ответ SFTP-сервера при операции «$action»',
        code: code,
      );
    }
    if (code == SftpStatusCode.failure) {
      return SftpFailure(
        SftpFailureKind.server,
        'SFTP-сервер отклонил операцию «$action»',
        code: code,
      );
    }
    return SftpFailure(
      SftpFailureKind.server,
      'Ошибка SFTP-сервера при операции «$action» (код $code)',
      code: code,
    );
  }

  @override
  Future<SftpPathInfo> statPath(String path) async {
    if (path.isEmpty) {
      return const SftpPathInfo(SftpPathType.directory);
    }
    try {
      final attrs = await _run('проверка пути', (sftp) => sftp.stat(path));
      if (attrs.isDirectory) {
        return const SftpPathInfo(SftpPathType.directory);
      }
      if (attrs.isFile) {
        return const SftpPathInfo(SftpPathType.file);
      }
      return const SftpPathInfo(SftpPathType.other);
    } on SftpFailure catch (error) {
      if (error.kind == SftpFailureKind.notFound) {
        return const SftpPathInfo(SftpPathType.missing);
      }
      rethrow;
    }
  }

  @override
  Future<List<SftpDirectoryEntry>> listDirectory(String path) {
    final target = path.isEmpty ? '.' : path;
    return _run('получение списка файлов', (sftp) async {
      final names = await sftp.listdir(target);
      final result = <SftpDirectoryEntry>[];
      for (final entry in names) {
        final name = entry.filename;
        if (name.isEmpty ||
            name == '.' ||
            name == '..' ||
            name.contains('/') ||
            name.contains('\\') ||
            name.contains('\x00')) {
          continue;
        }
        final attr = entry.attr;
        final modifiedSeconds = attr.modifyTime;
        result.add(
          SftpDirectoryEntry(
            name: name,
            isDirectory: attr.isDirectory,
            isSymbolicLink: attr.isSymbolicLink,
            size: attr.size,
            modifiedAt: modifiedSeconds == null
                ? null
                : DateTime.fromMillisecondsSinceEpoch(
                    modifiedSeconds * 1000,
                    isUtc: true,
                  ),
          ),
        );
      }
      return result;
    });
  }

  @override
  Future<void> ensureDirectory(String path) {
    final segments = path
        .split('/')
        .map((segment) => segment.trim())
        .where((segment) => segment.isNotEmpty)
        .toList(growable: false);
    if (segments.isEmpty) {
      return Future<void>.value();
    }
    return _run('создание папки на сервере', (sftp) async {
      var current = '';
      for (final segment in segments) {
        current = current.isEmpty ? segment : '$current/$segment';
        try {
          final attrs = await sftp.stat(current);
          if (attrs.isDirectory) {
            continue;
          }
          throw SftpFailure(
            SftpFailureKind.conflict,
            'Путь «$current» на SFTP-сервере занят файлом, а не папкой',
          );
        } on SftpFailure {
          rethrow;
        } on SftpStatusError catch (error) {
          if (error.code != SftpStatusCode.noSuchFile) {
            rethrow;
          }
        }
        try {
          await sftp.mkdir(current);
        } on SftpStatusError catch (error) {
          // Некоторые SFTP-серверы возвращают generic failure для уже
          // существующей папки (например, при гонке или особых правах).
          if (error.code == SftpStatusCode.failure) {
            final attrs = await sftp.stat(current);
            if (attrs.isDirectory) {
              continue;
            }
            throw SftpFailure(
              SftpFailureKind.conflict,
              'Путь «$current» на SFTP-сервере занят файлом, а не папкой',
            );
          }
          rethrow;
        }
      }
    });
  }

  @override
  Future<void> uploadFile(String path, Uint8List bytes, {int offset = 0}) {
    return _run('загрузка резервной копии', (sftp) async {
      if (offset < 0) {
        throw const SftpFailure(
          SftpFailureKind.protocol,
          'Некорректное смещение докачки файла',
        );
      }
      final mode = offset == 0
          ? SftpFileOpenMode.write |
                SftpFileOpenMode.create |
                SftpFileOpenMode.truncate
          : SftpFileOpenMode.write;
      final file = await sftp.open(path, mode: mode);
      try {
        await file.writeBytes(bytes, offset: offset);
      } finally {
        try {
          await file.close();
        } catch (_) {}
      }
    });
  }

  @override
  Future<int?> tempFileSize(String path) async {
    try {
      final attrs = await _run(
        'проверка временного файла',
        (sftp) => sftp.stat(path, followLink: false),
      );
      if (attrs.isSymbolicLink) {
        throw const SftpFailure(
          SftpFailureKind.protocol,
          'Временный файл на SFTP-сервере является символической ссылкой',
        );
      }
      if (attrs.isDirectory) {
        throw const SftpFailure(
          SftpFailureKind.protocol,
          'Временный путь на SFTP-сервере занят папкой',
        );
      }
      return attrs.size;
    } on SftpFailure catch (error) {
      if (error.kind == SftpFailureKind.notFound) {
        return null;
      }
      rethrow;
    }
  }

  @override
  Future<String> sha256File(String path) {
    return _run('проверка контрольной суммы файла', (sftp) async {
      final attrs = await sftp.stat(path, followLink: false);
      if (attrs.isSymbolicLink || attrs.isDirectory) {
        throw const SftpFailure(
          SftpFailureKind.protocol,
          'Некорректный тип файла для проверки контрольной суммы',
        );
      }
      final file = await sftp.open(path, mode: SftpFileOpenMode.read);
      final digestSink = _DigestSink();
      final input = crypto.sha256.startChunkedConversion(digestSink);
      try {
        await for (final chunk in file.read()) {
          input.add(chunk);
        }
        input.close();
      } finally {
        try {
          await file.close();
        } catch (_) {}
      }
      final digest = digestSink.value;
      if (digest == null) {
        throw const SftpFailure(
          SftpFailureKind.protocol,
          'Не удалось вычислить SHA-256 файла на SFTP-сервере',
        );
      }
      return digest.toString();
    });
  }

  /// Открывает файл на запись через dartssh2 (create/truncate при offset 0,
  /// дописывание с позиции offset при докачке).
  @override
  Future<SftpWriteHandle> openWriteHandle(String path, {int offset = 0}) async {
    if (offset < 0) {
      throw const SftpFailure(
        SftpFailureKind.protocol,
        'Некорректное смещение докачки файла',
      );
    }
    return _run('открытие файла для потоковой загрузки', (sftp) async {
      final mode = offset == 0
          ? SftpFileOpenMode.write |
                SftpFileOpenMode.create |
                SftpFileOpenMode.truncate
          : SftpFileOpenMode.write;
      final file = await sftp.open(path, mode: mode);
      return _DartSshSftpWriteHandle(this, file, offset);
    });
  }

  /// Потоково читает файл через dartssh2 с запретом symlink/папок и лимитом
  /// размера по заявленному и фактическому количеству байт.
  @override
  Stream<List<int>> openReadStream(
    String path, {
    required int maxBytes,
  }) async* {
    final file = await _run('открытие файла для потокового скачивания', (
      sftp,
    ) async {
      final attrs = await sftp.stat(path, followLink: false);
      if (attrs.isSymbolicLink) {
        throw const SftpFailure(
          SftpFailureKind.protocol,
          'Символическая ссылка не может использоваться как резервная копия',
        );
      }
      if (attrs.isDirectory) {
        throw const SftpFailure(
          SftpFailureKind.protocol,
          'Указанный путь является папкой, а не файлом резервной копии',
        );
      }
      final reportedSize = attrs.size;
      if (reportedSize != null && reportedSize > maxBytes) {
        throw const SftpFailure(
          SftpFailureKind.protocol,
          'Файл резервной копии превышает допустимый размер при скачивании',
        );
      }
      return sftp.open(path, mode: SftpFileOpenMode.read);
    });
    var total = 0;
    try {
      await for (final chunk in file.read().timeout(
        settings.operationTimeout,
      )) {
        total += chunk.length;
        if (total > maxBytes) {
          throw const SftpFailure(
            SftpFailureKind.protocol,
            'Файл резервной копии превышает допустимый размер при скачивании',
          );
        }
        yield chunk;
      }
    } catch (error) {
      throw _mapError(error, 'потоковое скачивание резервной копии');
    } finally {
      try {
        await file.close();
      } catch (_) {}
    }
  }

  @override
  Future<void> renameFile(String oldPath, String newPath) {
    return _run(
      'переименование файла резервной копии',
      (sftp) => sftp.rename(oldPath, newPath),
    );
  }

  @override
  Future<Uint8List> downloadFile(String path, {required int maxBytes}) {
    return _run('скачивание резервной копии', (sftp) async {
      final attrs = await sftp.stat(path, followLink: false);
      if (attrs.isSymbolicLink) {
        throw const SftpFailure(
          SftpFailureKind.protocol,
          'Символическая ссылка не может использоваться как резервная копия',
        );
      }
      if (attrs.isDirectory) {
        throw const SftpFailure(
          SftpFailureKind.protocol,
          'Указанный путь является папкой, а не файлом резервной копии',
        );
      }
      final reportedSize = attrs.size;
      if (reportedSize != null && reportedSize > maxBytes) {
        throw const SftpFailure(
          SftpFailureKind.protocol,
          'Файл резервной копии превышает допустимый размер при скачивании',
        );
      }
      final file = await sftp.open(path, mode: SftpFileOpenMode.read);
      try {
        final builder = BytesBuilder(copy: false);
        await for (final chunk in file.read()) {
          if (builder.length + chunk.length > maxBytes) {
            throw const SftpFailure(
              SftpFailureKind.protocol,
              'Файл резервной копии превышает допустимый размер при скачивании',
            );
          }
          builder.add(chunk);
        }
        return builder.takeBytes();
      } finally {
        try {
          await file.close();
        } catch (_) {}
      }
    });
  }

  @override
  Future<void> deleteFile(String path) {
    return _run('удаление резервной копии', (sftp) => sftp.remove(path));
  }

  @override
  Future<void> close() async {
    _closed = true;
    await _cleanup();
  }
}

/// Потоковый дескриптор записи поверх открытого файла dartssh2.
class _DartSshSftpWriteHandle implements SftpWriteHandle {
  _DartSshSftpWriteHandle(this._session, this._file, this._offset);

  final DartSshSftpSession _session;
  final SftpFile _file;
  int _offset;
  bool _closed = false;

  @override
  Future<void> write(List<int> bytes) async {
    if (_closed) {
      throw const SftpFailure(
        SftpFailureKind.protocol,
        'Попытка записи в уже закрытый файл SFTP',
      );
    }
    if (bytes.isEmpty) {
      return;
    }
    final data = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    final offset = _offset;
    await _session._run('потоковая загрузка резервной копии', (_) async {
      await _file.writeBytes(data, offset: offset);
    });
    _offset += data.length;
  }

  @override
  Future<void> close() async {
    if (_closed) {
      return;
    }
    _closed = true;
    await _session._run('закрытие файла резервной копии', (_) => _file.close());
  }

  @override
  Future<void> abort() async {
    if (_closed) {
      return;
    }
    _closed = true;
    try {
      await _file.close();
    } catch (_) {}
  }
}

/// Адаптер внешней цели SFTP для сервиса резервного копирования 3-2-1.
class SftpTarget implements BackupTargetAdapter, StreamingBackupTargetAdapter {
  SftpTarget({
    required this.config,
    required this.secrets,
    BackupTargetAdapterOptions options = const BackupTargetAdapterOptions(),
    SftpSessionFactory? sessionFactory,
  }) : _options = options,
       _sessionFactory =
           sessionFactory ??
           options.sftpSessionFactory ??
           DartSshSftpSession.new {
    if (config.kind != BackupTargetKind.sftp) {
      throw const BackupTargetException(
        BackupTargetErrorKind.validation,
        message: 'Цель не является SFTP-хранилищем',
      );
    }
    final endpoint = Uri.tryParse(config.endpoint.trim());
    if (endpoint == null ||
        !endpoint.isAbsolute ||
        endpoint.scheme.toLowerCase() != 'sftp' ||
        endpoint.host.isEmpty) {
      throw const BackupTargetException(
        BackupTargetErrorKind.validation,
        message:
            'Некорректный адрес SFTP-сервера (ожидается sftp://host[:port])',
      );
    }
    final fingerprint = normalizeBackupHostKeyFingerprint(
      config.hostKeyFingerprint,
    );
    if (!isValidBackupHostKeyFingerprint(fingerprint)) {
      throw const BackupTargetException(
        BackupTargetErrorKind.validation,
        message: 'Не указан или некорректен отпечаток ключа SFTP-сервера (SHA256:...)',
      );
    }
    if (config.authType == BackupTargetAuthType.bearer) {
      throw const BackupTargetException(
        BackupTargetErrorKind.validation,
        message: 'Для SFTP выберите авторизацию по паролю или приватному ключу',
      );
    }
    final jumpHosts = normalizeSftpJumpHosts(config.jumpHosts);
    final jumpErrors = validateSftpJumpHosts(jumpHosts);
    if (jumpErrors.isNotEmpty) {
      throw BackupTargetException(
        BackupTargetErrorKind.validation,
        message: jumpErrors.first,
      );
    }
    final remoteDir = normalizeBackupRemotePath(config.remotePath);
    _remoteDir = remoteDir;
    final username = config.username.trim();
    final useKey = config.authType == BackupTargetAuthType.privateKey;
    final jumpSettings = <SftpJumpSettings>[];
    for (var i = 0; i < jumpHosts.length; i++) {
      final jump = jumpHosts[i];
      final jumpUseKey = jump.authType == BackupTargetAuthType.privateKey;
      jumpSettings.add(
        SftpJumpSettings(
          host: jump.host,
          port: jump.port,
          username: jump.username,
          authType: jump.authType,
          password: jumpUseKey ? null : secrets.valueOf(jump.passwordRefAt(i)),
          privateKey: jumpUseKey
              ? (secrets.valueOf(jump.privateKeyRefAt(i)) ?? '').trim()
              : null,
          privateKeyPassphrase: jumpUseKey
              ? secrets.valueOf(jump.passphraseRefAt(i))
              : null,
          expectedHostKeyFingerprint: normalizeBackupHostKeyFingerprint(
            jump.hostKeyFingerprint,
          ),
        ),
      );
    }
    _settings = SftpConnectionSettings(
      host: endpoint.host,
      port: endpoint.hasPort ? endpoint.port : 22,
      username: username,
      authType: config.authType,
      password: useKey ? null : secrets.password,
      privateKey: useKey ? (secrets.privateKey ?? '').trim() : null,
      privateKeyPassphrase: useKey ? secrets.privateKeyPassphrase : null,
      expectedHostKeyFingerprint: fingerprint,
      connectTimeout: options.requestTimeout,
      operationTimeout: options.responseTimeout,
      jumpHosts: jumpSettings,
    );
  }

  final BackupTargetConfig config;
  final BackupTargetSecrets secrets;
  final BackupTargetAdapterOptions _options;
  final SftpSessionFactory _sessionFactory;

  late final String _remoteDir;
  late final SftpConnectionSettings _settings;
  SftpSession? _session;

  String _join(String name) => _remoteDir.isEmpty ? name : '$_remoteDir/$name';

  bool _isRetryable(SftpFailureKind kind) =>
      kind == SftpFailureKind.network || kind == SftpFailureKind.timeout;

  Duration _retryDelay(int attempt) {
    final maxMillis = _options.maxRetryDelay.inMilliseconds;
    var millis = _options.baseRetryDelay.inMilliseconds;
    for (var i = 1; i < attempt && millis < maxMillis; i++) {
      millis *= 2;
    }
    if (millis > maxMillis) {
      millis = maxMillis;
    }
    return Duration(milliseconds: millis);
  }

  Future<SftpSession> _ensureConnected() async {
    final existing = _session;
    if (existing != null) {
      return existing;
    }
    final maxAttempts = _options.effectiveMaxAttempts.clamp(1, 5);
    SftpFailure? last;
    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      final session = _sessionFactory(_settings);
      try {
        await session.connect();
        _session = session;
        return session;
      } on SftpFailure catch (error) {
        last = error;
        try {
          await session.close();
        } catch (_) {}
        if (!_isRetryable(error.kind) || attempt >= maxAttempts) {
          break;
        }
      } catch (_) {
        last = const SftpFailure(
          SftpFailureKind.unknown,
          'Не удалось подключиться к SFTP-серверу',
        );
        try {
          await session.close();
        } catch (_) {}
        if (attempt >= maxAttempts) {
          break;
        }
      }
      await _options.wait(_retryDelay(attempt));
    }
    throw last ??
        const SftpFailure(
          SftpFailureKind.unknown,
          'Не удалось подключиться к SFTP-серверу',
        );
  }

  BackupTargetException _mapFailure(SftpFailure failure) {
    final kind = switch (failure.kind) {
      SftpFailureKind.notFound => BackupTargetErrorKind.notFound,
      SftpFailureKind.permissionDenied ||
      SftpFailureKind.auth ||
      SftpFailureKind.hostKeyMismatch => BackupTargetErrorKind.auth,
      SftpFailureKind.invalidKey => BackupTargetErrorKind.validation,
      SftpFailureKind.network => BackupTargetErrorKind.network,
      SftpFailureKind.timeout => BackupTargetErrorKind.timeout,
      SftpFailureKind.protocol ||
      SftpFailureKind.unsupported => BackupTargetErrorKind.protocol,
      SftpFailureKind.conflict => BackupTargetErrorKind.conflict,
      SftpFailureKind.server => BackupTargetErrorKind.server,
      SftpFailureKind.unknown => BackupTargetErrorKind.unknown,
    };
    final message = sanitizeBackupErrorText(
      redactBackupSecrets(failure.message, secrets.secretValues),
    );
    return BackupTargetException(
      kind,
      message: message,
      statusCode: failure.code,
    );
  }

  Future<T> _call<T>(Future<T> Function(SftpSession session) operation) async {
    try {
      final session = await _ensureConnected();
      return await operation(session);
    } on BackupTargetException {
      rethrow;
    } on SftpFailure catch (error) {
      throw _mapFailure(error);
    } catch (_) {
      throw const BackupTargetException(
        BackupTargetErrorKind.unknown,
        message: 'Не удалось выполнить операцию SFTP',
      );
    }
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
      final info = await _call((session) => session.statPath(_remoteDir));
      switch (info.type) {
        case SftpPathType.directory:
          return const BackupTargetProbeResult(
            ok: true,
            message: 'Подключение к SFTP установлено',
            folderExists: true,
          );
        case SftpPathType.missing:
          return const BackupTargetProbeResult(
            ok: true,
            message: 'SFTP-сервер доступен; папка для резервных копий будет создана при первой загрузке',
            folderExists: false,
          );
        case SftpPathType.file:
        case SftpPathType.other:
          return BackupTargetProbeResult(
            ok: false,
            message:
                'Путь «$_remoteDir» на SFTP-сервере занят файлом, а не папкой',
            kind: BackupTargetErrorKind.protocol,
          );
      }
    } on BackupTargetException catch (error) {
      return _probeFailure(error);
    }
  }

  @override
  Future<List<RemoteBackupFile>> list() async {
    List<SftpDirectoryEntry> entries;
    try {
      entries = await _call((session) => session.listDirectory(_remoteDir));
    } on BackupTargetException catch (error) {
      if (error.kind == BackupTargetErrorKind.notFound) {
        return const <RemoteBackupFile>[];
      }
      rethrow;
    }
    final files = <RemoteBackupFile>[];
    for (final entry in entries) {
      if (entry.isDirectory || entry.isSymbolicLink) {
        continue;
      }
      final name = entry.name;
      if (name.contains('/') ||
          name.contains('\\') ||
          !isBackupFileName(name)) {
        continue;
      }
      files.add(
        RemoteBackupFile(
          name: name,
          size: entry.size,
          modifiedAt: entry.modifiedAt,
        ),
      );
    }
    files.sort((a, b) => a.name.compareTo(b.name));
    return files;
  }

  @override
  Future<RemoteBackupFile> upload({
    required String fileName,
    required Uint8List bytes,
    String? contentType,
  }) async {
    validateRemoteBackupFileName(fileName);
    final finalPath = _join(fileName);
    // Стабильное имя временного файла позволяет докачать его после обрыва
    // сети; перед rename проверяется SHA-256 прочитанного с сервера файла.
    final tempPath = _join('.$fileName.part');
    final localSha256 = crypto.sha256.convert(bytes).toString();
    await _call((session) async {
      await session.ensureDirectory(_remoteDir);
      var offset = 0;
      try {
        final existingSize = await session.tempFileSize(tempPath);
        if (existingSize != null) {
          if (existingSize > 0 && existingSize <= bytes.length) {
            offset = existingSize;
          } else if (existingSize > bytes.length) {
            await session.deleteFile(tempPath);
          }
        }
        if (offset < bytes.length) {
          final remaining = offset == 0
              ? bytes
              : Uint8List.sublistView(bytes, offset);
          await session.uploadFile(tempPath, remaining, offset: offset);
        }
        final remoteSha256 = await session.sha256File(tempPath);
        if (remoteSha256.toLowerCase() != localSha256.toLowerCase()) {
          try {
            await session.deleteFile(tempPath);
          } catch (_) {}
          throw const BackupTargetException(
            BackupTargetErrorKind.protocol,
            message: 'Контрольная сумма загруженного файла на SFTP-сервере не совпадает',
          );
        }
        await session.renameFile(tempPath, finalPath);
      } catch (error) {
        // При сетевом обрыве/таймауте оставляем .part для докачки при
        // следующей попытке; при остальных ошибках удаляем временный файл.
        final retryable =
            error is SftpFailure &&
            (error.kind == SftpFailureKind.network ||
                error.kind == SftpFailureKind.timeout);
        if (!retryable) {
          try {
            await session.deleteFile(tempPath);
          } catch (_) {}
        }
        rethrow;
      }
    });
    return RemoteBackupFile(
      name: fileName,
      size: bytes.length,
      modifiedAt: _options.nowUtc(),
    );
  }

  @override
  Future<Uint8List> download(String fileName) async {
    validateRemoteBackupFileName(fileName);
    try {
      return await _call(
        (session) => session.downloadFile(
          _join(fileName),
          maxBytes: _options.maxDownloadBytes,
        ),
      );
    } on BackupTargetException catch (error) {
      if (error.kind == BackupTargetErrorKind.notFound) {
        throw BackupTargetException(
          BackupTargetErrorKind.notFound,
          statusCode: error.statusCode,
          message: 'Резервная копия $fileName не найдена на SFTP-сервере',
        );
      }
      rethrow;
    }
  }

  /// Потоковая загрузка на SFTP без полной буферизации: пишет в стабильный
  /// `.<имя>.part` порциями до 256 КиБ, докачивает с offset, потоково считает
  /// SHA-256 и сверяет с SHA-256 на сервере до rename.
  @override
  Future<RemoteBackupFile> uploadStream({
    required String fileName,
    required Stream<List<int>> bytes,
    required int length,
    String? contentType,
    void Function(int sent, int total)? onProgress,
  }) async {
    validateRemoteBackupFileName(fileName);
    if (length < 0) {
      throw const BackupTargetException(
        BackupTargetErrorKind.validation,
        message: 'Некорректный размер загружаемого файла',
      );
    }
    if (length > _options.maxUploadBytes) {
      throw const BackupTargetException(
        BackupTargetErrorKind.validation,
        message: 'Файл превышает допустимый размер при загрузке на SFTP',
      );
    }
    final finalPath = _join(fileName);
    // Стабильное имя временного файла позволяет докачать его после обрыва
    // сети; SHA-256 проверяется до rename.
    final tempPath = _join('.$fileName.part');
    await _call((session) async {
      await session.ensureDirectory(_remoteDir);
      var offset = 0;
      try {
        final existingSize = await session.tempFileSize(tempPath);
        if (existingSize != null) {
          if (existingSize > 0 && existingSize <= length) {
            offset = existingSize;
          } else if (existingSize > length) {
            await session.deleteFile(tempPath);
          }
        }
        final digestSink = _DigestSink();
        final digestInput = crypto.sha256.startChunkedConversion(digestSink);
        SftpWriteHandle? handle;
        var consumed = 0;
        var sent = offset;
        onProgress?.call(sent, length);
        try {
          await for (final rawChunk in bytes) {
            if (rawChunk.isEmpty) {
              continue;
            }
            if (consumed + rawChunk.length > length) {
              throw const BackupTargetException(
                BackupTargetErrorKind.protocol,
                message: 'Поток загрузки содержит больше байт, чем заявленный размер файла',
              );
            }
            digestInput.add(rawChunk);
            final chunkStart = consumed;
            consumed += rawChunk.length;
            final skip = offset > chunkStart ? offset - chunkStart : 0;
            if (skip >= rawChunk.length) {
              continue;
            }
            var pos = skip;
            while (pos < rawChunk.length) {
              final end = pos + _sftpStreamChunkSize < rawChunk.length
                  ? pos + _sftpStreamChunkSize
                  : rawChunk.length;
              final piece = rawChunk is Uint8List
                  ? Uint8List.sublistView(rawChunk, pos, end)
                  : Uint8List.fromList(rawChunk.sublist(pos, end));
              handle ??= await session.openWriteHandle(
                tempPath,
                offset: offset,
              );
              await handle.write(piece);
              sent += piece.length;
              onProgress?.call(sent, length);
              pos = end;
            }
          }
          digestInput.close();
          if (consumed != length) {
            throw const BackupTargetException(
              BackupTargetErrorKind.protocol,
              message:
                  'Поток загрузки завершился раньше заявленного размера файла',
            );
          }
          final activeHandle = handle;
          if (activeHandle != null) {
            handle = null;
            await activeHandle.close();
          } else if (length == 0) {
            // Пустой файл всё равно должен быть создан на сервере.
            final emptyHandle = await session.openWriteHandle(
              tempPath,
              offset: 0,
            );
            try {
              await emptyHandle.write(const <int>[]);
            } finally {
              await emptyHandle.close();
            }
          }
          final digest = digestSink.value;
          if (digest == null) {
            throw const BackupTargetException(
              BackupTargetErrorKind.protocol,
              message: 'Не удалось вычислить SHA-256 загружаемого файла',
            );
          }
          final remoteSha256 = await session.sha256File(tempPath);
          if (remoteSha256.toLowerCase() != digest.toString().toLowerCase()) {
            try {
              await session.deleteFile(tempPath);
            } catch (_) {}
            throw const BackupTargetException(
              BackupTargetErrorKind.protocol,
              message: 'Контрольная сумма загруженного файла на SFTP-сервере не совпадает',
            );
          }
          await session.renameFile(tempPath, finalPath);
        } catch (error) {
          final activeHandle = handle;
          handle = null;
          if (activeHandle != null) {
            try {
              await activeHandle.abort();
            } catch (_) {}
          }
          // При сетевом обрыве/таймауте оставляем .part для докачки при
          // следующей попытке; при остальных ошибках удаляем временный файл.
          final retryable =
              error is SftpFailure &&
              (error.kind == SftpFailureKind.network ||
                  error.kind == SftpFailureKind.timeout);
          if (!retryable) {
            try {
              await session.deleteFile(tempPath);
            } catch (_) {}
          }
          rethrow;
        }
      } catch (error) {
        rethrow;
      }
    });
    onProgress?.call(length, length);
    return RemoteBackupFile(
      name: fileName,
      size: length,
      modifiedAt: _options.nowUtc(),
    );
  }

  /// Потоковое скачивание на SFTP в локальный временный `.part` с лимитом
  /// `maxDownloadBytes` и атомарным переименованием после успеха.
  @override
  Future<void> downloadToFile(
    String fileName,
    String localPath, {
    void Function(int received, int total)? onProgress,
  }) async {
    validateRemoteBackupFileName(fileName);
    final finalFile = File(localPath);
    final tempFile = File('$localPath.part');
    final parent = finalFile.parent;
    if (!await parent.exists()) {
      await parent.create(recursive: true);
    }
    try {
      await _call((session) async {
        final remotePath = _join(fileName);
        final reported = await session.tempFileSize(remotePath);
        if (reported == null) {
          throw const SftpFailure(
            SftpFailureKind.notFound,
            'Файл или папка не найдены на SFTP-сервере',
          );
        }
        if (reported > _options.maxDownloadBytes) {
          throw const BackupTargetException(
            BackupTargetErrorKind.protocol,
            message: 'Файл резервной копии превышает допустимый размер при скачивании',
          );
        }
        RandomAccessFile? raf;
        var received = 0;
        try {
          await for (final chunk in session.openReadStream(
            remotePath,
            maxBytes: _options.maxDownloadBytes,
          )) {
            if (chunk.isEmpty) {
              continue;
            }
            if (received + chunk.length > _options.maxDownloadBytes) {
              throw const BackupTargetException(
                BackupTargetErrorKind.protocol,
                message: 'Файл резервной копии превышает допустимый размер при скачивании',
              );
            }
            raf ??= await tempFile.open(mode: FileMode.write);
            await raf.writeFrom(chunk);
            received += chunk.length;
            onProgress?.call(received, reported);
          }
          raf ??= await tempFile.open(mode: FileMode.write);
          await raf.flush();
          await raf.close();
          raf = null;
          if (await finalFile.exists()) {
            await finalFile.delete();
          }
          await tempFile.rename(finalFile.path);
          onProgress?.call(received, received);
        } catch (error) {
          final openFile = raf;
          raf = null;
          if (openFile != null) {
            try {
              await openFile.flush();
            } catch (_) {}
            try {
              await openFile.close();
            } catch (_) {}
          }
          final retryable =
              error is SftpFailure &&
              (error.kind == SftpFailureKind.network ||
                  error.kind == SftpFailureKind.timeout);
          if (!retryable) {
            try {
              if (await tempFile.exists()) {
                await tempFile.delete();
              }
            } catch (_) {}
          }
          rethrow;
        }
      });
    } on BackupTargetException catch (error) {
      if (error.kind == BackupTargetErrorKind.notFound) {
        throw BackupTargetException(
          BackupTargetErrorKind.notFound,
          statusCode: error.statusCode,
          message: 'Резервная копия $fileName не найдена на SFTP-сервере',
        );
      }
      rethrow;
    }
  }

  @override
  Future<void> delete(String fileName) async {
    validateRemoteBackupFileName(fileName);
    try {
      await _call((session) => session.deleteFile(_join(fileName)));
    } on BackupTargetException catch (error) {
      if (error.kind == BackupTargetErrorKind.notFound) {
        return;
      }
      rethrow;
    }
  }

  @override
  Future<void> dispose() async {
    final session = _session;
    _session = null;
    if (session != null) {
      try {
        await session.close();
      } catch (_) {}
    }
  }
}

final class _DigestSink implements Sink<crypto.Digest> {
  crypto.Digest? value;

  @override
  void add(crypto.Digest data) {
    value = data;
  }

  @override
  void close() {}
}
