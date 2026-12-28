import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:drift/drift.dart' show Value, Variable;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/backup/backup_service.dart';
import 'package:lan_sync/core/backup/backup_target.dart';
import 'package:lan_sync/core/backup/incremental_backup_service.dart';
import 'package:lan_sync/core/backup/targets/backup_target_adapter.dart';
import 'package:lan_sync/core/backup/targets/sftp_target.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/network/relay/cloud_mode_service.dart';
import 'package:lan_sync/network/relay/relay_tunnel_service.dart';
import 'package:lan_sync/sync/device/device_registry_service.dart';
import 'package:lan_sync/sync/device/transfer_router_service.dart';
import 'package:path/path.dart' as p;

// -----------------------------------------------------------------------------
// SFTP: fake-сессии (обычная и потоковая)
// -----------------------------------------------------------------------------

const String _sftpFingerprint =
    'SHA256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU';
const String _sftpPassword = 'ssh-super-secret-pass';

class _LegacySftpServer {
  final Set<String> directories = <String>{''};
  final Map<String, Uint8List> files = <String, Uint8List>{};
  final Map<String, DateTime> modified = <String, DateTime>{};
  final Set<String> symlinks = <String>{};
  final List<String> operations = <String>[];
  final List<Object> connectErrors = <Object>[];
  int connectCalls = 0;
  int openSessions = 0;
  int closedSessions = 0;
  SftpFailure? statFailure;
  SftpFailure? uploadFailure;
  SftpFailure? renameFailure;
  SftpFailure? deleteFailure;
  String? sha256Override;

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
    modified[path] = modifiedAt ?? DateTime.utc(2026, 12, 29, 12);
  }
}

class _LegacySftpSession implements SftpSession {
  _LegacySftpSession(this.server, this.settings);

  final _LegacySftpServer server;
  final SftpConnectionSettings settings;
  bool connected = false;
  bool closed = false;

  @override
  Future<void> connect() async {
    server.connectCalls++;
    if (server.connectErrors.isNotEmpty) {
      throw server.connectErrors.removeAt(0);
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

  T _requireConnected<T>(T Function() action) {
    if (!connected) {
      throw const SftpFailure(
        SftpFailureKind.network,
        'Соединение с SFTP-сервером не установлено',
      );
    }
    return action();
  }

  @override
  Future<SftpPathInfo> statPath(String path) async {
    return _requireConnected(() {
      final failure = server.statFailure;
      if (failure != null) {
        throw failure;
      }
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
    });
  }

  @override
  Future<List<SftpDirectoryEntry>> listDirectory(String path) async {
    return _requireConnected(() {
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
        if (_LegacySftpServer.parentOf(dir) == path) {
          result.add(
            SftpDirectoryEntry(
              name: _LegacySftpServer.baseName(dir),
              isDirectory: true,
            ),
          );
        }
      }
      for (final entry in server.files.entries) {
        if (_LegacySftpServer.parentOf(entry.key) != path) {
          continue;
        }
        result.add(
          SftpDirectoryEntry(
            name: _LegacySftpServer.baseName(entry.key),
            isDirectory: false,
            size: entry.value.length,
            modifiedAt: server.modified[entry.key],
          ),
        );
      }
      return result;
    });
  }

  @override
  Future<void> ensureDirectory(String path) async {
    _requireConnected(() {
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
        server.directories.add(current);
      }
    });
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
    _requireConnected(() {
      server.operations.add('upload:$path@$offset');
      final failure = server.uploadFailure;
      if (failure != null) {
        throw failure;
      }
      if (!server.directories.contains(_LegacySftpServer.parentOf(path))) {
        throw const SftpFailure(
          SftpFailureKind.notFound,
          'Файл или папка не найдены на SFTP-сервере',
        );
      }
      _writeAt(path, bytes, offset);
    });
  }

  @override
  Future<int?> tempFileSize(String path) async {
    return _requireConnected(() {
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
    });
  }

  @override
  Future<String> sha256File(String path) async {
    return _requireConnected(() {
      final data = server.files[path];
      if (data == null) {
        throw const SftpFailure(
          SftpFailureKind.notFound,
          'Файл или папка не найдены на SFTP-сервере',
        );
      }
      return server.sha256Override ?? crypto.sha256.convert(data).toString();
    });
  }

  @override
  Future<void> renameFile(String oldPath, String newPath) async {
    _requireConnected(() {
      final failure = server.renameFailure;
      if (failure != null) {
        throw failure;
      }
      server.operations.add('rename:$oldPath->$newPath');
      final data = server.files.remove(oldPath);
      if (data == null) {
        throw const SftpFailure(
          SftpFailureKind.notFound,
          'Файл или папка не найдены на SFTP-сервере',
        );
      }
      server.files[newPath] = data;
    });
  }

  @override
  Future<Uint8List> downloadFile(String path, {required int maxBytes}) async {
    return _requireConnected(() {
      server.operations.add('download:$path');
      if (server.symlinks.contains(path)) {
        throw const SftpFailure(
          SftpFailureKind.protocol,
          'Символическая ссылка не может использоваться как резервная копия',
        );
      }
      if (server.directories.contains(path)) {
        throw const SftpFailure(
          SftpFailureKind.protocol,
          'Указанный путь является папкой, а не файлом резервной копии',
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
    });
  }

  @override
  Future<void> deleteFile(String path) async {
    _requireConnected(() {
      final failure = server.deleteFailure;
      if (failure != null) {
        throw failure;
      }
      server.operations.add('delete:$path');
      final removedFile = server.files.remove(path) != null;
      final removedLink = server.symlinks.remove(path);
      if (!removedFile && !removedLink) {
        throw const SftpFailure(
          SftpFailureKind.notFound,
          'Файл или папка не найдены на SFTP-сервере',
        );
      }
    });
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

class _LegacySftpFactory {
  _LegacySftpFactory([_LegacySftpServer? server])
    : server = server ?? _LegacySftpServer();

  final _LegacySftpServer server;
  final List<_LegacySftpSession> sessions = <_LegacySftpSession>[];

  SftpSession create(SftpConnectionSettings settings) {
    final session = _LegacySftpSession(server, settings);
    sessions.add(session);
    return session;
  }
}

class _StreamSftpServer {
  final Set<String> directories = <String>{'', 'backups'};
  final Set<String> symlinks = <String>{};
  final Map<String, Uint8List> files = <String, Uint8List>{};
  final List<String> operations = <String>[];
  final List<({String path, int offset})> openedWrites =
      <({String path, int offset})>[];
  final List<int> writeChunks = <int>[];
  int maxWriteChunk = 0;
  SftpFailure? writeFailure;
  int? failWriteAfterBytes;
  SftpFailure? readFailure;
  int? failReadAfterBytes;
  String? sha256Override;
  int? reportedSizeOverride;
  SftpFailure? renameFailure;

  static String parentOf(String path) {
    final index = path.lastIndexOf('/');
    return index < 0 ? '' : path.substring(0, index);
  }

  void seedFile(String path, List<int> data) {
    final parent = parentOf(path);
    if (parent.isNotEmpty) {
      directories.add('');
      directories.add(parent);
    }
    files[path] = Uint8List.fromList(data);
  }

  void appendAt(String path, Uint8List data, int offset) {
    final existing = files[path] ?? Uint8List(0);
    final end = offset + data.length;
    if (end <= existing.length) {
      existing.setRange(offset, end, data);
    } else {
      final combined = Uint8List(end);
      combined.setRange(0, existing.length, existing);
      combined.setRange(offset, end, data);
      files[path] = combined;
    }
    if (data.length > maxWriteChunk) {
      maxWriteChunk = data.length;
    }
    writeChunks.add(data.length);
  }
}

class _StreamSftpHandle implements SftpWriteHandle {
  _StreamSftpHandle(this._server, this._path, this._position);

  final _StreamSftpServer _server;
  final String _path;
  int _position;
  int _writtenInHandle = 0;
  bool _closed = false;

  @override
  Future<void> write(List<int> bytes) async {
    if (_closed) {
      throw const SftpFailure(
        SftpFailureKind.protocol,
        'Попытка записи в уже закрытый файл SFTP',
      );
    }
    final data = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    if (data.isEmpty) {
      return;
    }
    final failure = _server.writeFailure;
    if (failure != null) {
      final limit = _server.failWriteAfterBytes;
      if (limit != null) {
        final allowed = limit - _writtenInHandle;
        if (allowed <= 0) {
          throw failure;
        }
        if (data.length > allowed) {
          final prefix = Uint8List.sublistView(data, 0, allowed);
          _server.appendAt(_path, prefix, _position);
          _position += prefix.length;
          _writtenInHandle += prefix.length;
          throw failure;
        }
      }
    }
    _server.appendAt(_path, data, _position);
    _position += data.length;
    _writtenInHandle += data.length;
  }

  @override
  Future<void> close() async {
    if (_closed) {
      return;
    }
    _closed = true;
    _server.operations.add('close-write:$_path');
  }

  @override
  Future<void> abort() async {
    if (_closed) {
      return;
    }
    _closed = true;
    _server.operations.add('abort-write:$_path');
  }
}

class _StreamSftpSession implements SftpSession, SftpStreamingSession {
  _StreamSftpSession(this.server, this.settings);

  final _StreamSftpServer server;
  final SftpConnectionSettings settings;
  bool connected = false;
  bool closed = false;

  @override
  Future<void> connect() async {
    connected = true;
    server.operations.add('connect');
  }

  @override
  Future<SftpPathInfo> statPath(String path) async {
    server.operations.add('stat:$path');
    if (path.isEmpty || server.directories.contains(path)) {
      return const SftpPathInfo(SftpPathType.directory);
    }
    if (server.files.containsKey(path)) {
      return const SftpPathInfo(SftpPathType.file);
    }
    return const SftpPathInfo(SftpPathType.missing);
  }

  @override
  Future<List<SftpDirectoryEntry>> listDirectory(String path) async {
    return const <SftpDirectoryEntry>[];
  }

  @override
  Future<void> ensureDirectory(String path) async {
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
      if (server.files.containsKey(current)) {
        throw SftpFailure(
          SftpFailureKind.conflict,
          'Путь «$current» на SFTP-сервере занят файлом, а не папкой',
        );
      }
      server.directories.add(current);
    }
  }

  @override
  Future<void> uploadFile(
    String path,
    Uint8List bytes, {
    int offset = 0,
  }) async {
    server.operations.add('upload:$path@$offset');
    if (offset == 0) {
      server.files[path] = Uint8List.fromList(bytes);
    } else {
      server.appendAt(path, bytes, offset);
    }
  }

  @override
  Future<SftpWriteHandle> openWriteHandle(String path, {int offset = 0}) async {
    if (offset < 0) {
      throw const SftpFailure(
        SftpFailureKind.protocol,
        'Некорректное смещение докачки файла',
      );
    }
    server.openedWrites.add((path: path, offset: offset));
    server.operations.add('open-write:$path@$offset');
    if (!server.directories.contains(_StreamSftpServer.parentOf(path))) {
      throw const SftpFailure(
        SftpFailureKind.notFound,
        'Файл или папка не найдены на SFTP-сервере',
      );
    }
    if (offset == 0) {
      server.files[path] = Uint8List(0);
    } else {
      final existing = server.files[path];
      if (existing == null || existing.length < offset) {
        throw const SftpFailure(
          SftpFailureKind.notFound,
          'Файл или папка не найдены на SFTP-сервере',
        );
      }
    }
    return _StreamSftpHandle(server, path, offset);
  }

  @override
  Future<void> renameFile(String oldPath, String newPath) async {
    server.operations.add('rename:$oldPath->$newPath');
    final failure = server.renameFailure;
    if (failure != null) {
      throw failure;
    }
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
  Stream<List<int>> openReadStream(
    String path, {
    required int maxBytes,
  }) async* {
    server.operations.add('open-read:$path');
    if (server.symlinks.contains(path)) {
      throw const SftpFailure(
        SftpFailureKind.protocol,
        'Символическая ссылка не может использоваться как резервная копия',
      );
    }
    if (server.directories.contains(path)) {
      throw const SftpFailure(
        SftpFailureKind.protocol,
        'Указанный путь является папкой, а не файлом резервной копии',
      );
    }
    final data = server.files[path];
    if (data == null) {
      throw const SftpFailure(
        SftpFailureKind.notFound,
        'Файл или папка не найдены на SFTP-сервере',
      );
    }
    final reported = server.reportedSizeOverride ?? data.length;
    if (reported > maxBytes) {
      throw const SftpFailure(
        SftpFailureKind.protocol,
        'Файл резервной копии превышает допустимый размер при скачивании',
      );
    }
    const chunkSize = 256 * 1024;
    var sent = 0;
    for (var start = 0; start < data.length; start += chunkSize) {
      final end = start + chunkSize < data.length
          ? start + chunkSize
          : data.length;
      final failure = server.readFailure;
      if (failure != null) {
        final limit = server.failReadAfterBytes;
        if (limit != null) {
          if (sent >= limit) {
            throw failure;
          }
          if (end > limit) {
            final allowed = limit - sent;
            if (allowed > 0) {
              yield Uint8List.sublistView(data, start, start + allowed);
              sent += allowed;
            }
            throw failure;
          }
        }
      }
      final chunk = Uint8List.sublistView(data, start, end);
      sent += chunk.length;
      yield chunk;
    }
  }

  @override
  Future<int?> tempFileSize(String path) async {
    server.operations.add('temp-size:$path');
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
    final data = server.files[path];
    if (data == null) {
      return null;
    }
    return server.reportedSizeOverride ?? data.length;
  }

  @override
  Future<String> sha256File(String path) async {
    server.operations.add('sha256:$path');
    final data = server.files[path];
    if (data == null) {
      throw const SftpFailure(
        SftpFailureKind.notFound,
        'Файл или папка не найдены на SFTP-сервере',
      );
    }
    return server.sha256Override ?? crypto.sha256.convert(data).toString();
  }

  @override
  Future<void> deleteFile(String path) async {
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
    closed = true;
    if (connected) {
      connected = false;
      server.operations.add('close');
    }
  }
}

class _StreamSftpFactory {
  _StreamSftpFactory([_StreamSftpServer? server])
    : server = server ?? _StreamSftpServer();

  final _StreamSftpServer server;
  final List<_StreamSftpSession> sessions = <_StreamSftpSession>[];

  SftpSession create(SftpConnectionSettings settings) {
    final session = _StreamSftpSession(server, settings);
    sessions.add(session);
    return session;
  }
}

class _GenericFailSession implements SftpSession {
  int closeCalls = 0;

  Future<T> _unsupported<T>() =>
      Future<T>.error(UnsupportedError('not implemented in fake'));

  @override
  Future<void> connect() async {
    throw StateError('unexpected connect error');
  }

  @override
  Future<void> close() async {
    closeCalls++;
    throw StateError('close failed');
  }

  @override
  Future<SftpPathInfo> statPath(String path) => _unsupported();

  @override
  Future<List<SftpDirectoryEntry>> listDirectory(String path) => _unsupported();

  @override
  Future<void> ensureDirectory(String path) => _unsupported();

  @override
  Future<void> uploadFile(String path, Uint8List bytes, {int offset = 0}) =>
      _unsupported();

  @override
  Future<void> renameFile(String oldPath, String newPath) => _unsupported();

  @override
  Future<Uint8List> downloadFile(String path, {required int maxBytes}) =>
      _unsupported();

  @override
  Future<void> deleteFile(String path) => _unsupported();

  @override
  Future<int?> tempFileSize(String path) => _unsupported();

  @override
  Future<String> sha256File(String path) => _unsupported();
}

BackupTargetConfig _sftpConfig({
  String endpoint = 'sftp://nas.example.com',
  String remotePath = 'backups',
  String username = 'alice',
  BackupTargetAuthType authType = BackupTargetAuthType.basic,
  String hostKeyFingerprint = _sftpFingerprint,
}) {
  return BackupTargetConfig(
    id: 'aaaaaaaaaaaaaaaa',
    kind: BackupTargetKind.sftp,
    name: 'NAS',
    endpoint: endpoint,
    remotePath: remotePath,
    username: username,
    authType: authType,
    hostKeyFingerprint: hostKeyFingerprint,
  );
}

BackupTargetSecrets _sftpSecrets({
  BackupTargetAuthType authType = BackupTargetAuthType.basic,
  String password = _sftpPassword,
  String? privateKey,
  String? passphrase,
}) {
  return BackupTargetSecrets(
    password: authType == BackupTargetAuthType.privateKey ? null : password,
    privateKey: privateKey,
    privateKeyPassphrase: passphrase,
  );
}

BackupTargetAdapterOptions _sftpOptions(
  SftpSessionFactory factory, {
  int maxAttempts = 1,
  int maxDownloadBytes = 512 * 1024 * 1024,
  int maxUploadBytes = 512 * 1024 * 1024,
  Duration baseRetryDelay = Duration.zero,
  Duration maxRetryDelay = Duration.zero,
  List<Duration>? sleeps,
}) {
  return BackupTargetAdapterOptions(
    requestTimeout: const Duration(milliseconds: 300),
    responseTimeout: const Duration(milliseconds: 300),
    maxAttempts: maxAttempts,
    baseRetryDelay: baseRetryDelay,
    maxRetryDelay: maxRetryDelay,
    maxDownloadBytes: maxDownloadBytes,
    maxUploadBytes: maxUploadBytes,
    clock: () => DateTime.utc(2026, 12, 29, 12, 30),
    sleep: (duration) async {
      sleeps?.add(duration);
    },
    sftpSessionFactory: factory,
  );
}

SftpTarget _sftpTarget(
  SftpSessionFactory factory, {
  BackupTargetConfig? config,
  BackupTargetSecrets? secrets,
  int maxAttempts = 1,
  int maxDownloadBytes = 512 * 1024 * 1024,
  int maxUploadBytes = 512 * 1024 * 1024,
  Duration baseRetryDelay = Duration.zero,
  Duration maxRetryDelay = Duration.zero,
  List<Duration>? sleeps,
}) {
  return SftpTarget(
    config: config ?? _sftpConfig(),
    secrets: secrets ?? _sftpSecrets(),
    options: _sftpOptions(
      factory,
      maxAttempts: maxAttempts,
      maxDownloadBytes: maxDownloadBytes,
      maxUploadBytes: maxUploadBytes,
      baseRetryDelay: baseRetryDelay,
      maxRetryDelay: maxRetryDelay,
      sleeps: sleeps,
    ),
  );
}

SftpConnectionSettings _dartSshSettings({
  String host = '127.0.0.1',
  required int port,
  Duration timeout = const Duration(milliseconds: 300),
  String? password = _sftpPassword,
  BackupTargetAuthType authType = BackupTargetAuthType.basic,
  String? privateKey,
  String? passphrase,
  String fingerprint = _sftpFingerprint,
}) {
  return SftpConnectionSettings(
    host: host,
    port: port,
    username: 'alice',
    authType: authType,
    password: password,
    privateKey: privateKey,
    privateKeyPassphrase: passphrase,
    expectedHostKeyFingerprint: fingerprint,
    connectTimeout: timeout,
    operationTimeout: timeout,
  );
}

Uint8List _patternBytes(int length, [int seed = 7]) {
  final data = Uint8List(length);
  for (var i = 0; i < length; i++) {
    data[i] = (i * 13 + seed) & 0xFF;
  }
  return data;
}

// -----------------------------------------------------------------------------
// Инкрементальные бэкапы: helper-стенд и tamper-хелперы
// -----------------------------------------------------------------------------

const String _chainPass = 'cov-chain-pass-123';
const String _chainDevice = 'Cov PC';
const String _chainVersion = '3.10.0';

class _ChainClock {
  DateTime now = DateTime.utc(2026, 12, 29, 10, 0, 0);

  DateTime call() => now;

  void advance([Duration duration = const Duration(seconds: 1)]) {
    now = now.add(duration);
  }
}

class _ChainHarness {
  _ChainHarness._({
    required this.tempDir,
    required this.primaryDir,
    required this.db,
    required this.secretStore,
    required this.crypto,
    required this.clock,
    required this.backup,
    required this.incremental,
  });

  final Directory tempDir;
  final Directory primaryDir;
  final AppDatabase db;
  final InMemorySecretStore secretStore;
  final CryptoService crypto;
  final _ChainClock clock;
  final BackupService backup;
  final IncrementalBackupService incremental;
  bool _disposed = false;

  static Future<_ChainHarness> create({
    int maxFileBytes = IncrementalBackupService.defaultMaxFileBytes,
    Map<String, String>? secretValues,
  }) async {
    final tempDir = await Directory.systemTemp.createTemp('lansync_cov_chain_');
    final primaryDir = Directory(p.join(tempDir.path, 'backups'));
    await primaryDir.create(recursive: true);
    final db = AppDatabase(NativeDatabase.memory());
    final secretStore = InMemorySecretStore(secretValues);
    final crypto = CryptoService(secretStore: secretStore);
    final clock = _ChainClock();
    final backup = BackupService(
      db: db,
      crypto: crypto,
      deviceName: _chainDevice,
      appVersion: _chainVersion,
      secretStore: secretStore,
      primaryDirProvider: () async => primaryDir,
      clock: clock.call,
    );
    final incremental = IncrementalBackupService(
      db: db,
      crypto: crypto,
      backupService: backup,
      deviceName: _chainDevice,
      appVersion: _chainVersion,
      secretStore: secretStore,
      clock: clock.call,
      maxFileBytes: maxFileBytes,
    );
    return _ChainHarness._(
      tempDir: tempDir,
      primaryDir: primaryDir,
      db: db,
      secretStore: secretStore,
      crypto: crypto,
      clock: clock,
      backup: backup,
      incremental: incremental,
    );
  }

  File get manifestFile =>
      File(p.join(primaryDir.path, IncrementalBackupService.manifestFileName));

  IncrementalBackupService createService({
    int maxFileBytes = IncrementalBackupService.defaultMaxFileBytes,
    int keyWrapIterations = IncrementalBackupService.defaultKeyWrapIterations,
  }) {
    return IncrementalBackupService(
      db: db,
      crypto: crypto,
      backupService: backup,
      deviceName: _chainDevice,
      appVersion: _chainVersion,
      secretStore: secretStore,
      clock: clock.call,
      maxFileBytes: maxFileBytes,
      keyWrapIterations: keyWrapIterations,
    );
  }

  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    await db.close();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  }
}

Future<void> _chainDeleteKv(AppDatabase db, String key) async {
  await db.customStatement(
    'DELETE FROM key_value_store WHERE key = ?',
    <Object?>[key],
  );
}

Future<void> _chainInsertRule(AppDatabase db, int id, String category) async {
  await db.customStatement(
    'INSERT OR REPLACE INTO sync_rules '
    '(id, category, source_path, target_subpath, direction, enabled, '
    'sync_deletions) VALUES (?, ?, ?, ?, ?, ?, ?)',
    <Object?>[id, category, '/src/$id', '', 'bidirectional', 1, 0],
  );
}

Future<void> _chainDeleteRule(AppDatabase db, int id) async {
  await db.customStatement('DELETE FROM sync_rules WHERE id = ?', <Object?>[
    id,
  ]);
}

Future<void> _chainSeedInitial(AppDatabase db) async {
  await db.updateSettings(
    const AppSettingsCompanion(batteryThreshold: Value(11)),
  );
  await db.setKv('k1', 'v1');
  await db.setKv('k2', 'v2');
  await _chainInsertRule(db, 101, 'test-docs');
}

Future<void> _chainApplyFirstChange(AppDatabase db) async {
  await db.setKv('k1', 'v1b');
  await _chainDeleteKv(db, 'k2');
  await db.setKv('k3', 'v3');
  await db.updateSettings(
    const AppSettingsCompanion(batteryThreshold: Value(33)),
  );
  await _chainDeleteRule(db, 101);
  await _chainInsertRule(db, 102, 'test-photos');
}

Future<void> _chainApplySecondChange(AppDatabase db) async {
  await db.setKv('k1', 'v1c');
  await _chainDeleteKv(db, 'k3');
  await db.updateSettings(
    const AppSettingsCompanion(batteryThreshold: Value(44)),
  );
  await _chainDeleteRule(db, 102);
  await _chainInsertRule(db, 103, 'test-music');
}

Future<List<BackupChainPoint>> _chainBuildThree(_ChainHarness h) async {
  await _chainSeedInitial(h.db);
  final p1 = await h.incremental.createIncrementalBackup(
    passphrase: _chainPass,
  );
  h.clock.advance();
  await _chainApplyFirstChange(h.db);
  final p2 = await h.incremental.createIncrementalBackup(
    passphrase: _chainPass,
  );
  h.clock.advance();
  await _chainApplySecondChange(h.db);
  final p3 = await h.incremental.createIncrementalBackup(
    passphrase: _chainPass,
  );
  return <BackupChainPoint>[p1, p2, p3];
}

Future<Map<String, dynamic>> _chainReadManifest(_ChainHarness h) async {
  final raw = await h.manifestFile.readAsString();
  return Map<String, dynamic>.from(jsonDecode(raw) as Map);
}

Map<String, dynamic> _chainPointJson(
  Map<String, dynamic> manifest,
  String pointId,
) {
  final points = manifest['points'] as List<dynamic>;
  for (final raw in points) {
    final point = raw as Map<String, dynamic>;
    if (point['id'] == pointId) {
      return point;
    }
  }
  throw StateError('point $pointId not found in manifest');
}

Future<void> _chainEditManifest(
  _ChainHarness h,
  void Function(Map<String, dynamic> manifest) edit,
) async {
  final manifest = await _chainReadManifest(h);
  edit(manifest);
  await h.manifestFile.writeAsString(jsonEncode(manifest));
}

final Map<String, Uint8List> _chainKeyCache = <String, Uint8List>{};

Future<Uint8List> _chainUnwrapKey(
  _ChainHarness h,
  String passphrase,
  Map<String, dynamic> manifest,
  int epoch,
) async {
  final chainId = manifest['chainId'] as String;
  final cacheKey = '$chainId|$epoch|$passphrase';
  final cached = _chainKeyCache[cacheKey];
  if (cached != null) {
    return cached;
  }
  final wraps = manifest['keyWraps'] as List<dynamic>;
  for (final raw in wraps.reversed) {
    final wrap = Map<String, dynamic>.from(raw as Map);
    if ((wrap['epoch'] as num?)?.toInt() != epoch) {
      continue;
    }
    try {
      final salt = base64Decode(wrap['salt'] as String);
      final wrapped = base64Decode(wrap['wrapped'] as String);
      final iterations = (wrap['iterations'] as num).toInt();
      final kek = await h.crypto.derivePasswordKey(
        passphrase,
        salt,
        iterations: iterations,
      );
      final clear = await h.crypto.decryptBytes(
        wrapped,
        kek,
        aad: utf8.encode('lansync-backup-chain-key-v1|$chainId|$epoch'),
      );
      if (clear.length == 32) {
        final key = Uint8List.fromList(clear);
        _chainKeyCache[cacheKey] = key;
        return key;
      }
    } catch (_) {
      // пробуем следующую обёртку
    }
  }
  throw StateError('failed to unwrap chain key');
}

String _chainPointAad(
  Map<String, dynamic> manifest,
  Map<String, dynamic> point,
) {
  return 'lansync-backup-chain-v1|${manifest['chainId']}|${point['id']}|'
      '${point['kind']}|${point['sequence']}|${point['keyEpoch']}';
}

Future<Map<String, dynamic>> _chainDecryptPayload(
  _ChainHarness h,
  Map<String, dynamic> manifest,
  Map<String, dynamic> point,
  Map<String, dynamic> envelope,
  Uint8List key,
) async {
  final cipher = base64Decode(envelope['data'] as String);
  final clear = await h.crypto.decryptBytes(
    cipher,
    key,
    aad: utf8.encode(_chainPointAad(manifest, point)),
  );
  return Map<String, dynamic>.from(
    jsonDecode(utf8.decode(gzip.decode(clear))) as Map,
  );
}

Future<Map<String, dynamic>> _chainReadPayload(
  _ChainHarness h,
  String passphrase,
  String pointId,
) async {
  final manifest = await _chainReadManifest(h);
  final point = _chainPointJson(manifest, pointId);
  final key = await _chainUnwrapKey(
    h,
    passphrase,
    manifest,
    (point['keyEpoch'] as num).toInt(),
  );
  final file = File(p.join(h.primaryDir.path, point['fileName'] as String));
  final envelope = Map<String, dynamic>.from(
    jsonDecode(await file.readAsString()) as Map,
  );
  return _chainDecryptPayload(h, manifest, point, envelope, key);
}

Future<void> _chainRewritePoint(
  _ChainHarness h, {
  required String pointId,
  required String passphrase,
  void Function(Map<String, dynamic> payload)? mutatePayload,
  List<int>? directPlaintext,
  Uint8List? cipherOverride,
  void Function(Map<String, dynamic> envelope)? mutateEnvelope,
  void Function(Map<String, dynamic> point)? mutatePoint,
  bool syncCountsFromPayload = false,
}) async {
  final manifest = await _chainReadManifest(h);
  final point = _chainPointJson(manifest, pointId);
  final file = File(p.join(h.primaryDir.path, point['fileName'] as String));
  final envelope = Map<String, dynamic>.from(
    jsonDecode(await file.readAsString()) as Map,
  );
  Uint8List? key;
  Future<Uint8List> ensureKey() async {
    key ??= await _chainUnwrapKey(
      h,
      passphrase,
      manifest,
      (point['keyEpoch'] as num).toInt(),
    );
    return key!;
  }

  if (mutatePayload != null) {
    final activeKey = await ensureKey();
    final payload = await _chainDecryptPayload(
      h,
      manifest,
      point,
      envelope,
      activeKey,
    );
    mutatePayload(payload);
    final compressed = gzip.encode(utf8.encode(jsonEncode(payload)));
    final cipher = await h.crypto.encryptBytes(
      compressed,
      activeKey,
      aad: utf8.encode(_chainPointAad(manifest, point)),
    );
    envelope['data'] = base64Encode(cipher);
    envelope['sha256'] = crypto.sha256.convert(cipher).toString();
    if (syncCountsFromPayload && payload['counts'] is Map) {
      final counts = payload['counts'] as Map;
      envelope['counts'] = counts;
      point['counts'] = counts;
    }
  } else if (directPlaintext != null) {
    final activeKey = await ensureKey();
    final cipher = await h.crypto.encryptBytes(
      directPlaintext,
      activeKey,
      aad: utf8.encode(_chainPointAad(manifest, point)),
    );
    envelope['data'] = base64Encode(cipher);
    envelope['sha256'] = crypto.sha256.convert(cipher).toString();
  } else if (cipherOverride != null) {
    envelope['data'] = base64Encode(cipherOverride);
  }
  mutateEnvelope?.call(envelope);
  mutatePoint?.call(point);

  final bytes = Uint8List.fromList(utf8.encode(jsonEncode(envelope)));
  await file.writeAsBytes(bytes, flush: true);
  point['sizeBytes'] = bytes.length;
  point['fileSha256'] = crypto.sha256.convert(bytes).toString();
  final data = envelope['data'];
  if (data is String) {
    try {
      final decoded = base64Decode(data);
      point['cipherSha256'] = crypto.sha256.convert(decoded).toString();
    } catch (_) {
      // При некорректном base64 оставляем прежний cipherSha256.
    }
  }
  await h.manifestFile.writeAsString(jsonEncode(manifest));
}

Map<String, dynamic> _deepJsonCopy(Map<String, dynamic> source) =>
    Map<String, dynamic>.from(jsonDecode(jsonEncode(source)) as Map);

// -----------------------------------------------------------------------------
// TransferRouterService: helper-стенд
// -----------------------------------------------------------------------------

class _RouterClock {
  DateTime now = DateTime.utc(2026, 12, 29, 12);
  final List<Duration> sleeps = <Duration>[];

  Future<void> sleep(Duration duration) async {
    sleeps.add(duration);
    now = now.add(duration);
  }
}

class _RouterPeer {
  const _RouterPeer(this.deviceId, this.identity);

  final String deviceId;
  final DeviceIdentity identity;
}

class _FailingRegistry extends DeviceRegistryService {
  _FailingRegistry({required super.db, super.clock, required this.failPeerId});

  final String failPeerId;

  @override
  Future<NetworkPolicy> resolveRecipientPolicy(
    String peerId, {
    NetworkPolicy? override,
  }) async {
    if (peerId == failPeerId) {
      throw StateError('registry failure');
    }
    return super.resolveRecipientPolicy(peerId, override: override);
  }
}

class _RouterHarness {
  _RouterHarness._(
    this.db,
    this.registry,
    this.clock,
    this.lanCalls,
    this.cloudCalls,
  );

  final AppDatabase db;
  final DeviceRegistryService registry;
  final _RouterClock clock;
  final List<({String peerId, RoutedTransferPayload payload})> lanCalls;
  final List<({String peerId, RoutedTransferPayload payload})> cloudCalls;
  late TransferRouterService router;

  TransferNetworkInfo network = const TransferNetworkInfo(
    TransferNetworkType.wifi,
  );
  bool mobileConsent = true;
  bool roamingAllowed = true;
  bool killSwitchActive = false;
  final Set<String> lanAvailable = <String>{};
  final Set<String> cloudConnected = <String>{};
  final Set<String> cloudConnectible = <String>{};
  final Map<String, TransferSendCallback> lanHandlers =
      <String, TransferSendCallback>{};
  final Map<String, TransferSendCallback> cloudHandlers =
      <String, TransferSendCallback>{};
  final List<TransferRouterService> _routers = <TransferRouterService>[];

  static Future<_RouterHarness> create({
    int maxQueuedJobs = 200,
    int defaultMaxAttempts = 3,
  }) async {
    final db = AppDatabase(NativeDatabase.memory());
    final clock = _RouterClock();
    final registry = DeviceRegistryService(db: db, clock: () => clock.now);
    final lanCalls = <({String peerId, RoutedTransferPayload payload})>[];
    final cloudCalls = <({String peerId, RoutedTransferPayload payload})>[];
    final harness = _RouterHarness._(db, registry, clock, lanCalls, cloudCalls);
    harness.router = harness.createRouter(
      maxQueuedJobs: maxQueuedJobs,
      defaultMaxAttempts: defaultMaxAttempts,
    );
    return harness;
  }

  TransferRouterService createRouter({
    int maxQueuedJobs = 200,
    int defaultMaxAttempts = 3,
    bool withConsentProviders = true,
    DeviceRegistryService? registryOverride,
    Future<void> Function(Duration)? sleepOverride,
    DateTime Function()? clockOverride,
  }) {
    final router = TransferRouterService(
      db: db,
      registry: registryOverride ?? registry,
      sendViaLan: _sendLan,
      sendViaCloud: _sendCloud,
      isLanAvailable: (peerId) async => lanAvailable.contains(peerId),
      isCloudConnected: (peerId) async => cloudConnected.contains(peerId),
      ensureCloudConnection: (peerId) async =>
          cloudConnectible.contains(peerId),
      currentNetworkInfo: () async => network,
      mobileDataConsentProvider: withConsentProviders
          ? () async => mobileConsent
          : null,
      roamingAllowedProvider: withConsentProviders
          ? () async => roamingAllowed
          : null,
      killSwitchActiveProvider: withConsentProviders
          ? () async => killSwitchActive
          : null,
      clock: clockOverride ?? () => clock.now,
      sleep: sleepOverride ?? clock.sleep,
      maxQueuedJobs: maxQueuedJobs,
      defaultMaxAttempts: defaultMaxAttempts,
      retryBackoff: const Duration(milliseconds: 10),
    );
    _routers.add(router);
    return router;
  }

  Future<_RouterPeer> addPeer(
    String name, {
    NetworkPolicy policy = NetworkPolicy.auto,
  }) async {
    final crypto = CryptoService(secretStore: InMemorySecretStore());
    final identity = await crypto.loadOrCreateIdentity();
    final entry = await registry.upsertDevice(
      name: name,
      platform: 'android',
      publicKey: identity.ed25519PublicKeyBase64,
      x25519PublicKey: identity.x25519PublicKeyBase64,
    );
    if (policy != NetworkPolicy.auto) {
      await registry.setNetworkPolicy(entry!.deviceId, policy);
    }
    return _RouterPeer(entry!.deviceId, identity);
  }

  Future<TransferSendResult> _defaultSend(
    String peerId,
    RoutedTransferPayload payload,
    TransferProgressCallback onProgress,
  ) async {
    final total = payload.declaredSizeBytes ?? 100;
    await onProgress(TransferProgress(bytesSent: total, totalBytes: total));
    return TransferSendResult(bytesSent: total, totalBytes: total);
  }

  Future<TransferSendResult> _sendLan(
    String peerId,
    RoutedTransferPayload payload,
    TransferProgressCallback onProgress,
  ) {
    lanCalls.add((peerId: peerId, payload: payload));
    final handler = lanHandlers[peerId];
    return (handler ?? _defaultSend)(peerId, payload, onProgress);
  }

  Future<TransferSendResult> _sendCloud(
    String peerId,
    RoutedTransferPayload payload,
    TransferProgressCallback onProgress,
  ) {
    cloudCalls.add((peerId: peerId, payload: payload));
    final handler = cloudHandlers[peerId];
    return (handler ?? _defaultSend)(peerId, payload, onProgress);
  }

  Future<void> dispose() async {
    for (final router in _routers) {
      await router.dispose();
    }
    await registry.dispose();
    await db.close();
  }
}

Future<void> _waitFor(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
  String? reason,
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition() && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(condition(), isTrue, reason: reason ?? 'условие не выполнено');
}

// -----------------------------------------------------------------------------
// CloudModeService: helper-стенд
// -----------------------------------------------------------------------------

class _CloudClock {
  DateTime now = DateTime.utc(2026, 12, 29, 10);
}

class _FakeCloudTunnel implements CloudTunnel {
  bool running = false;
  String url = '';
  bool failStart = false;
  bool failStatusStream = false;
  int startCalls = 0;
  int stopCalls = 0;
  int keepAliveCalls = 0;
  int refreshCalls = 0;
  final List<String> disconnectedPeers = <String>[];
  final List<String> connectedPeerIds = <String>[];
  final StreamController<RelayTunnelStatus> _controller =
      StreamController<RelayTunnelStatus>.broadcast();

  @override
  RelayTokenProvider? tokenProvider;

  @override
  RelayPeerFilter? allowedPeerFilter;

  @override
  RelayTrafficCallback? onTraffic;

  @override
  bool get isRunning => running;

  @override
  RelayTunnelStatus get status => RelayTunnelStatus(
    running: running,
    url: url,
    activePeers: connectedPeerIds.length,
    connectedPeerIds: List<String>.unmodifiable(connectedPeerIds),
  );

  @override
  Stream<RelayTunnelStatus> get statusStream {
    if (failStatusStream) {
      throw StateError('status stream unavailable');
    }
    return _controller.stream;
  }

  void emit() {
    if (!_controller.isClosed) {
      _controller.add(status);
    }
  }

  void setConnected(List<String> peers) {
    connectedPeerIds
      ..clear()
      ..addAll(peers);
  }

  @override
  Future<void> start(String value) async {
    startCalls++;
    if (failStart) {
      throw StateError('relay недоступен');
    }
    url = value;
    running = true;
    emit();
  }

  @override
  Future<void> stop() async {
    stopCalls++;
    running = false;
    connectedPeerIds.clear();
    emit();
  }

  @override
  Future<void> keepAlive() async {
    keepAliveCalls++;
    emit();
  }

  @override
  Future<void> refreshNow() async {
    refreshCalls++;
  }

  @override
  Future<void> disconnectPeer(String peerId) async {
    disconnectedPeers.add(peerId);
    connectedPeerIds.remove(peerId);
    emit();
  }

  Future<void> dispose() async {
    await _controller.close();
  }
}

class _CloudPeer {
  const _CloudPeer(this.deviceId, this.identity);

  final String deviceId;
  final DeviceIdentity identity;
}

class _CloudHarness {
  _CloudHarness._({
    required this.db,
    required this.crypto,
    required this.identity,
    required this.registry,
    required this.tunnel,
    required this.service,
    required this.clock,
    required this.network,
    required this.power,
    required this.lanAvailable,
  });

  final AppDatabase db;
  final CryptoService crypto;
  final DeviceIdentity identity;
  final DeviceRegistryService registry;
  final _FakeCloudTunnel tunnel;
  final CloudModeService service;
  final _CloudClock clock;
  CloudNetworkType network;
  CloudPowerInfo power;
  bool lanAvailable;

  static Future<_CloudHarness> create({
    CloudNetworkType network = CloudNetworkType.wifi,
    CloudPowerInfo power = const CloudPowerInfo(
      isCharging: true,
      batteryLevel: 100,
    ),
    bool lanAvailable = false,
    String? relayUrlOverride = 'wss://relay.example.com/ws',
    bool provideNetworkInfo = true,
    bool providePowerInfo = true,
    bool provideLanProvider = true,
    bool useLocalDeviceId = true,
    Duration monitorInterval = Duration.zero,
    int maxReceipts = 500,
    bool keepCloudWhenLanAvailable = false,
  }) async {
    final clock = _CloudClock();
    final db = AppDatabase(NativeDatabase.memory());
    final crypto = CryptoService(secretStore: InMemorySecretStore());
    final identity = await crypto.loadOrCreateIdentity();
    final registry = DeviceRegistryService(db: db, clock: () => clock.now);
    final tunnel = _FakeCloudTunnel();
    final service = CloudModeService(
      db: db,
      crypto: crypto,
      tunnel: tunnel,
      registry: registry,
      localDeviceId: useLocalDeviceId ? identity.deviceId : null,
      relayUrlOverride: relayUrlOverride,
      networkInfoProvider: provideNetworkInfo
          ? () async => CloudNetworkInfo(network)
          : null,
      powerInfoProvider: providePowerInfo ? () async => power : null,
      lanAvailableProvider: provideLanProvider
          ? () async => lanAvailable
          : null,
      onKillSwitch: () async {},
      monitorInterval: monitorInterval,
      maxReceipts: maxReceipts,
      keepCloudWhenLanAvailable: keepCloudWhenLanAvailable,
      clock: () => clock.now,
    );
    return _CloudHarness._(
      db: db,
      crypto: crypto,
      identity: identity,
      registry: registry,
      tunnel: tunnel,
      service: service,
      clock: clock,
      network: network,
      power: power,
      lanAvailable: lanAvailable,
    );
  }

  Future<_CloudPeer> addPeer(String name) async {
    final peerCrypto = CryptoService(secretStore: InMemorySecretStore());
    final peerIdentity = await peerCrypto.loadOrCreateIdentity();
    final entry = await registry.upsertDevice(
      name: name,
      platform: 'android',
      publicKey: peerIdentity.ed25519PublicKeyBase64,
      x25519PublicKey: peerIdentity.x25519PublicKeyBase64,
    );
    return _CloudPeer(entry!.deviceId, peerIdentity);
  }

  Future<void> dispose() async {
    await service.dispose();
    await tunnel.dispose();
    await registry.dispose();
    await db.close();
  }
}

Future<void> _waitUntilCondition(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 10),
  String? reason,
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition() && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  expect(condition(), isTrue, reason: reason ?? 'условие не выполнено');
}

// -----------------------------------------------------------------------------
// Тесты
// -----------------------------------------------------------------------------

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SFTP: дополнительные ветки (fallback, retry, DartSSH)', () {
    test('модель: toString, exists, неподдерживаемый PEM', () {
      expect(
        const SftpFailure(SftpFailureKind.auth, 'x').toString(),
        'SftpFailure(auth): x',
      );
      expect(const SftpPathInfo(SftpPathType.missing).exists, isFalse);
      expect(const SftpPathInfo(SftpPathType.directory).exists, isTrue);
      expect(const SftpPathInfo(SftpPathType.file).exists, isTrue);
      expect(const SftpPathInfo(SftpPathType.other).exists, isTrue);
      expect(
        () => parseSftpPrivateKeyIdentities(
          '-----BEGIN DSA PRIVATE KEY-----\nAAAA\n'
          '-----END DSA PRIVATE KEY-----',
          null,
        ),
        throwsA(
          isA<SftpFailure>()
              .having((e) => e.kind, 'kind', SftpFailureKind.invalidKey)
              .having((e) => e.message, 'message', contains('тип')),
        ),
      );
    });

    test('extension fallback: openWriteHandle/openReadStream поверх uploadFile/downloadFile', () async {
      final server = _LegacySftpServer();
      server.seedDir('backups');
      final payload = _patternBytes(300 * 1024, 11);
      server.seedFile('backups/data.bin', payload);
      final factory = _LegacySftpFactory(server);
      final settings = _dartSshSettings(port: 22);
      final session = factory.create(settings);
      await session.connect();

      final chunks = await session
          .openReadStream('backups/data.bin', maxBytes: 1024 * 1024)
          .toList();
      expect(chunks, hasLength(2));
      expect(chunks[0].length, 256 * 1024);
      expect(chunks[1].length, payload.length - 256 * 1024);
      final joined = <int>[];
      for (final chunk in chunks) {
        joined.addAll(chunk);
      }
      expect(joined, payload);

      final handle = await session.openWriteHandle('backups/manual.bin');
      await handle.write(List<int>.generate(16, (i) => i));
      await handle.write(Uint8List.fromList(<int>[200, 201]));
      await handle.write(const <int>[]);
      await handle.close();
      await handle.close();
      expect(server.files['backups/manual.bin'], hasLength(18));
      await expectLater(
        handle.write(const <int>[1]),
        throwsA(
          isA<SftpFailure>().having(
            (e) => e.kind,
            'kind',
            SftpFailureKind.protocol,
          ),
        ),
      );

      final empty = await session.openWriteHandle('backups/empty.bin');
      await empty.write(const <int>[]);
      await empty.close();
      expect(server.files['backups/empty.bin'], isEmpty);

      final aborted = await session.openWriteHandle('backups/aborted.bin');
      await aborted.abort();
      await expectLater(
        session.openWriteHandle('backups/bad.bin', offset: -1),
        throwsA(
          isA<SftpFailure>().having(
            (e) => e.kind,
            'kind',
            SftpFailureKind.protocol,
          ),
        ),
      );
      await session.close();

      // SftpTarget.uploadStream через не-потоковую сессию использует
      // _FallbackSftpWriteHandle, включая пустой файл.
      final targetServer = _LegacySftpServer();
      targetServer.seedDir('backups');
      final target = _sftpTarget(_LegacySftpFactory(targetServer).create);
      final uploaded = await target.uploadStream(
        fileName: 'lan-sync-backup-20261229-120000.lsyncbackup',
        bytes: Stream<List<int>>.fromIterable(<List<int>>[
          Uint8List.fromList(<int>[1, 2, 3]),
          Uint8List.fromList(<int>[4, 5]),
        ]),
        length: 5,
      );
      expect(uploaded.size, 5);
      expect(
        targetServer
            .files['backups/lan-sync-backup-20261229-120000.lsyncbackup'],
        <int>[1, 2, 3, 4, 5],
      );
      final emptyUpload = await target.uploadStream(
        fileName: 'lan-sync-backup-20261229-120001.lsyncbackup',
        bytes: const Stream<List<int>>.empty(),
        length: 0,
      );
      expect(emptyUpload.size, 0);
      expect(
        targetServer
            .files['backups/lan-sync-backup-20261229-120001.lsyncbackup'],
        isEmpty,
      );
      await target.dispose();
    });

    test(
      'probe: путь-симлинк (other), ретраи с нарастающей задержкой',
      () async {
        final otherServer = _LegacySftpServer();
        otherServer.symlinks.add('backups');
        final otherTarget = _sftpTarget(_LegacySftpFactory(otherServer).create);
        final otherResult = await otherTarget.probe();
        expect(otherResult.ok, isFalse);
        expect(otherResult.kind, BackupTargetErrorKind.protocol);
        expect(otherResult.message, contains('занят файлом'));
        await otherTarget.dispose();

        final retryServer = _LegacySftpServer();
        retryServer.seedDir('backups');
        retryServer.connectErrors.addAll(<Object>[
          const SftpFailure(SftpFailureKind.network, 'сеть'),
          const SftpFailure(SftpFailureKind.timeout, 'таймаут'),
        ]);
        final sleeps = <Duration>[];
        final retryFactory = _LegacySftpFactory(retryServer);
        final retryTarget = _sftpTarget(
          retryFactory.create,
          maxAttempts: 3,
          baseRetryDelay: const Duration(milliseconds: 5),
          maxRetryDelay: const Duration(milliseconds: 20),
          sleeps: sleeps,
        );
        final result = await retryTarget.probe();
        expect(result.ok, isTrue);
        expect(retryServer.connectCalls, 3);
        expect(sleeps, const <Duration>[
          Duration(milliseconds: 5),
          Duration(milliseconds: 10),
        ]);
        expect(retryFactory.sessions[0].closed, isTrue);
        expect(retryFactory.sessions[1].closed, isTrue);
        await retryTarget.dispose();
      },
    );

    test(
      'не-SftpFailure ошибка подключения заворачивается в unknown',
      () async {
        final session = _GenericFailSession();
        final target = _sftpTarget((_) => session, maxAttempts: 1);
        final result = await target.probe();
        expect(result.ok, isFalse);
        expect(result.kind, BackupTargetErrorKind.unknown);
        expect(result.message, contains('Не удалось подключиться'));
        expect(session.closeCalls, greaterThanOrEqualTo(1));
        await target.dispose();
      },
    );

    test('потоковые edge-ветки uploadStream/downloadToFile', () async {
      const initialName = 'lan-sync-backup-20261229-120010.lsyncbackup';
      const listName = 'lan-sync-backup-20261229-120011.lsyncbackup';
      final server = _StreamSftpServer();
      server.seedFile('backups/.$initialName.part', List<int>.filled(200, 1));
      final target = _sftpTarget(_StreamSftpFactory(server).create);

      final small = _patternBytes(100, 3);
      await target.uploadStream(
        fileName: initialName,
        bytes: Stream<List<int>>.fromIterable(<List<int>>[small]),
        length: small.length,
      );
      expect(server.files['backups/$initialName'], small);
      expect(
        server.operations.any(
          (op) => op == 'delete:backups/.$initialName.part',
        ),
        isTrue,
      );
      expect(server.openedWrites.last.offset, 0);

      // Chunk не Uint8List и больше 256 КиБ — ветка Uint8List.fromList(subList).
      final plainChunk = List<int>.generate(300 * 1024, (i) => (i * 7) & 0xFF);
      final expected = Uint8List.fromList(plainChunk);
      await target.uploadStream(
        fileName: listName,
        bytes: Stream<List<int>>.fromIterable(<List<int>>[plainChunk]),
        length: plainChunk.length,
      );
      expect(server.files['backups/$listName'], expected);
      expect(server.maxWriteChunk, lessThanOrEqualTo(256 * 1024));

      // Таймаут записи сохраняет .part для докачки.
      const timeoutName = 'lan-sync-backup-20261229-120012.lsyncbackup';
      server.writeFailure = const SftpFailure(
        SftpFailureKind.timeout,
        'Таймаут записи',
      );
      server.failWriteAfterBytes = 100;
      await expectLater(
        target.uploadStream(
          fileName: timeoutName,
          bytes: Stream<List<int>>.fromIterable(<List<int>>[
            _patternBytes(1000, 5),
          ]),
          length: 1000,
        ),
        throwsA(
          isA<BackupTargetException>().having(
            (e) => e.kind,
            'kind',
            BackupTargetErrorKind.timeout,
          ),
        ),
      );
      server.writeFailure = null;
      server.failWriteAfterBytes = null;
      expect(server.files['backups/.$timeoutName.part'], hasLength(100));

      final tempDir = await Directory.systemTemp.createTemp(
        'lansync_cov_sftp_',
      );
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      // Вложенная несуществующая локальная папка создаётся автоматически.
      const nestedName = 'lan-sync-backup-20261229-120013.lsyncbackup';
      final nestedBytes = _patternBytes(500, 9);
      server.seedFile('backups/$nestedName', nestedBytes);
      final nestedPath = p.join(tempDir.path, 'a', 'b', 'nested.bin');
      final progress = <int>[];
      await target.downloadToFile(
        nestedName,
        nestedPath,
        onProgress: (received, total) => progress.add(received),
      );
      expect(await File(nestedPath).readAsBytes(), nestedBytes);
      expect(progress.last, nestedBytes.length);

      // Пустой файл: raf создаётся после пустого потока.
      const emptyName = 'lan-sync-backup-20261229-120014.lsyncbackup';
      server.seedFile('backups/$emptyName', const <int>[]);
      final emptyPath = p.join(tempDir.path, 'empty.bin');
      await target.downloadToFile(emptyName, emptyPath);
      expect(await File(emptyPath).exists(), isTrue);
      expect(await File(emptyPath).length(), 0);

      // Перезапись существующего финального файла.
      const overwriteName = 'lan-sync-backup-20261229-120015.lsyncbackup';
      final overwriteBytes = _patternBytes(64, 4);
      server.seedFile('backups/$overwriteName', overwriteBytes);
      final overwritePath = p.join(tempDir.path, 'overwrite.bin');
      await File(overwritePath).writeAsBytes(<int>[9, 9, 9]);
      await target.downloadToFile(overwriteName, overwritePath);
      expect(await File(overwritePath).readAsBytes(), overwriteBytes);

      // Таймаут чтения оставляет локальный .part.
      const timeoutReadName = 'lan-sync-backup-20261229-120016.lsyncbackup';
      server.seedFile('backups/$timeoutReadName', _patternBytes(512 * 1024));
      server.readFailure = const SftpFailure(
        SftpFailureKind.timeout,
        'Таймаут чтения',
      );
      server.failReadAfterBytes = 256 * 1024;
      final timeoutPath = p.join(tempDir.path, 'timeout.bin');
      await expectLater(
        target.downloadToFile(timeoutReadName, timeoutPath),
        throwsA(
          isA<BackupTargetException>().having(
            (e) => e.kind,
            'kind',
            BackupTargetErrorKind.timeout,
          ),
        ),
      );
      expect(await File(timeoutPath).exists(), isFalse);
      expect(await File('$timeoutPath.part').length(), 256 * 1024);

      // Не-сетевая ошибка чтения удаляет локальный .part.
      const protoReadName = 'lan-sync-backup-20261229-120017.lsyncbackup';
      server.seedFile('backups/$protoReadName', _patternBytes(1000));
      server.readFailure = const SftpFailure(
        SftpFailureKind.protocol,
        'Протокол',
      );
      server.failReadAfterBytes = 100;
      final protoPath = p.join(tempDir.path, 'proto.bin');
      await expectLater(
        target.downloadToFile(protoReadName, protoPath),
        throwsA(
          isA<BackupTargetException>().having(
            (e) => e.kind,
            'kind',
            BackupTargetErrorKind.protocol,
          ),
        ),
      );
      expect(await File(protoPath).exists(), isFalse);
      expect(await File('$protoPath.part').exists(), isFalse);

      await target.dispose();
    });

    test(
      'DartSshSftpSession: методы без соединения и сетевые ошибки',
      () async {
        final unconnected = DartSshSftpSession(_dartSshSettings(port: 22));
        final emptyStat = await unconnected.statPath('');
        expect(emptyStat.type, SftpPathType.directory);
        await expectLater(
          unconnected.statPath('dir'),
          throwsA(isA<SftpFailure>()),
        );
        await expectLater(
          unconnected.listDirectory(''),
          throwsA(isA<SftpFailure>()),
        );
        await unconnected.ensureDirectory('');
        await expectLater(
          unconnected.ensureDirectory('a/b'),
          throwsA(isA<SftpFailure>()),
        );
        await expectLater(
          unconnected.uploadFile('x', Uint8List(0)),
          throwsA(isA<SftpFailure>()),
        );
        await expectLater(
          unconnected.tempFileSize('x'),
          throwsA(isA<SftpFailure>()),
        );
        await expectLater(
          unconnected.sha256File('x'),
          throwsA(isA<SftpFailure>()),
        );
        await expectLater(
          unconnected.openWriteHandle('x', offset: -1),
          throwsA(
            isA<SftpFailure>().having(
              (e) => e.kind,
              'kind',
              SftpFailureKind.protocol,
            ),
          ),
        );
        await expectLater(
          unconnected.openWriteHandle('x'),
          throwsA(isA<SftpFailure>()),
        );
        await expectLater(
          unconnected.openReadStream('x', maxBytes: 10).toList(),
          throwsA(isA<SftpFailure>()),
        );
        await expectLater(
          unconnected.renameFile('a', 'b'),
          throwsA(isA<SftpFailure>()),
        );
        await expectLater(
          unconnected.downloadFile('x', maxBytes: 10),
          throwsA(isA<SftpFailure>()),
        );
        await expectLater(
          unconnected.deleteFile('x'),
          throwsA(isA<SftpFailure>()),
        );
        await unconnected.close();
        await expectLater(
          unconnected.connect(),
          throwsA(
            isA<SftpFailure>().having(
              (e) => e.kind,
              'kind',
              SftpFailureKind.unknown,
            ),
          ),
        );

        // Отказ TCP-соединения (закрытый локальный порт).
        final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        final closedPort = probe.port;
        await probe.close();
        final refused = DartSshSftpSession(_dartSshSettings(port: closedPort));
        await expectLater(
          refused.connect(),
          throwsA(
            isA<SftpFailure>().having(
              (e) => e.kind,
              'kind',
              SftpFailureKind.network,
            ),
          ),
        );
        await refused.close();

        // Сервер принимает соединение и молчит -> ошибка SSH-рукопожатия.
        final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        final accepted = <Socket>[];
        final sub = server.listen((socket) {
          accepted.add(socket);
          socket.listen((_) {}, onError: (_) {});
        });
        final stalled = DartSshSftpSession(
          _dartSshSettings(
            port: server.port,
            timeout: const Duration(milliseconds: 120),
          ),
        );
        // Внутренний таймаут рукопожатия и внешний timeout равны по времени,
        // поэтому допустимы оба исхода: timeout или ошибка SSH-рукопожатия.
        await expectLater(
          stalled.connect(),
          throwsA(
            isA<SftpFailure>()
                .having(
                  (e) => e.kind,
                  'kind',
                  anyOf(SftpFailureKind.timeout, SftpFailureKind.network),
                )
                .having(
                  (e) => e.message,
                  'message',
                  anyOf(contains('ожидания'), contains('SSH-соединение')),
                ),
          ),
        );
        await stalled.close();
        for (final socket in accepted) {
          socket.destroy();
        }
        await sub.cancel();
        await server.close();

        // Сервер сразу присылает мусор вместо SSH-баннера.
        final badServer = await ServerSocket.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        final badSockets = <Socket>[];
        final badSub = badServer.listen((socket) async {
          badSockets.add(socket);
          socket.listen((_) {}, onError: (_) {});
          try {
            socket.write('NOT-SSH\r\n');
            await socket.flush();
            await socket.close();
          } catch (_) {}
        });
        final garbage = DartSshSftpSession(
          _dartSshSettings(
            port: badServer.port,
            timeout: const Duration(milliseconds: 500),
          ),
        );
        await expectLater(
          garbage.connect(),
          throwsA(
            isA<SftpFailure>().having((e) => e.message, 'message', isNotEmpty),
          ),
        );
        await garbage.close();
        for (final socket in badSockets) {
          socket.destroy();
        }
        await badSub.cancel();
        await badServer.close();
      },
    );
  });

  group('IncrementalBackupService: непокрытые ветки', () {
    test('конструктор валидирует maxFileBytes и keyWrapIterations', () async {
      final h = await _ChainHarness.create();
      addTearDown(h.dispose);
      expect(
        () => h.createService(maxFileBytes: 0),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => h.createService(keyWrapIterations: 99999),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => h.createService(keyWrapIterations: 1000001),
        throwsA(isA<ArgumentError>()),
      );
    });

    test(
      'vault-секреты, blob-строка, сохранение device-KV при restore',
      () async {
        final h = await _ChainHarness.create(
          secretValues: <String, String>{
            'vault.master.key.v1': 'vault-master-secret-value',
          },
        );
        addTearDown(h.dispose);
        await _chainSeedInitial(h.db);
        final blob = Uint8List.fromList(<int>[1, 2, 3, 255]);
        await h.db.customStatement(
          'INSERT OR REPLACE INTO "key_value_store" ("key", "value") '
          'VALUES (?, ?)',
          <Object?>['blob_key', blob],
        );
        final p1 = await h.incremental.createIncrementalBackup(
          passphrase: _chainPass,
        );
        final report = await h.incremental.verifyChain(passphrase: _chainPass);
        expect(report.valid, isTrue);
        expect(report.points, 1);

        await h.db.setKv(backupTargetsKvKey, 'preserved-targets');
        await h.db.setKv('k1', 'changed');
        final restored = await h.incremental.restorePoint(
          pointId: p1.id,
          passphrase: _chainPass,
        );
        expect(restored.dryRun, isFalse);
        expect(await h.db.getKv('k1'), 'v1');
        expect(await h.db.getKv(backupTargetsKvKey), 'preserved-targets');
        expect(
          await h.secretStore.read('vault.master.key.v1'),
          'vault-master-secret-value',
        );
        final blobRows = await h.db
            .customSelect(
              'SELECT value FROM key_value_store WHERE key = ?',
              variables: <Variable<Object>>[Variable<String>('blob_key')],
            )
            .get();
        expect(blobRows, hasLength(1));
        expect(blobRows.single.data['value'], isA<Uint8List>());
        expect((blobRows.single.data['value'] as Uint8List).toList(), <int>[
          1,
          2,
          3,
          255,
        ]);
      },
    );

    test('сбой сохранения манифеста удаляет точку и .part', () async {
      final h = await _ChainHarness.create();
      addTearDown(h.dispose);
      await _chainSeedInitial(h.db);
      // Каталог с именем манифеста: atomic rename файла завершится ошибкой.
      await Directory(h.manifestFile.path).create();
      await expectLater(
        h.incremental.createIncrementalBackup(passphrase: _chainPass),
        throwsA(
          isA<BackupException>().having(
            (e) => e.message,
            'message',
            contains('сохранить манифест'),
          ),
        ),
      );
      final leftovers = await h.primaryDir
          .list()
          .where((entity) => entity.path.contains('lan-sync-chain-'))
          .toList();
      expect(leftovers, isEmpty);
      expect(await File('${h.manifestFile.path}.part').exists(), isFalse);
    });

    test('повреждённый манифест, неверный формат и числовое поле', () async {
      final h = await _ChainHarness.create();
      addTearDown(h.dispose);
      await _chainSeedInitial(h.db);
      await h.incremental.createIncrementalBackup(passphrase: _chainPass);
      final original = await h.manifestFile.readAsString();

      await h.manifestFile.writeAsString('{not-json');
      final badJson = await h.incremental.verifyChain(passphrase: _chainPass);
      expect(badJson.valid, isFalse);
      expect(badJson.error, contains('повреждён'));
      await expectLater(
        h.incremental.restorePoint(pointId: 'x', passphrase: _chainPass),
        throwsA(isA<BackupException>()),
      );
      await expectLater(
        h.incremental.listPoints(),
        throwsA(isA<BackupException>()),
      );

      await h.manifestFile.writeAsString(
        jsonEncode(<String, dynamic>{'format': 'other', 'version': 1}),
      );
      final badFormat = await h.incremental.verifyChain(passphrase: _chainPass);
      expect(badFormat.valid, isFalse);
      expect(badFormat.error, contains('неверный формат'));

      final manifest = Map<String, dynamic>.from(jsonDecode(original) as Map);
      manifest['currentKeyEpoch'] = 'not-a-number';
      await h.manifestFile.writeAsString(jsonEncode(manifest));
      final badNumber = await h.incremental.verifyChain(passphrase: _chainPass);
      expect(badNumber.valid, isFalse);
      expect(badNumber.error, contains('числовое поле'));
    });

    test('лимит размера файла точки при verify и restore', () async {
      final h = await _ChainHarness.create();
      addTearDown(h.dispose);
      await _chainSeedInitial(h.db);
      final p1 = await h.incremental.createIncrementalBackup(
        passphrase: _chainPass,
      );
      final limited = h.createService(maxFileBytes: 1);
      final report = await limited.verifyChain(passphrase: _chainPass);
      expect(report.valid, isFalse);
      expect(report.brokenPointId, p1.id);
      expect(report.error, contains('превышает допустимый размер'));
      await expectLater(
        limited.restorePoint(pointId: p1.id, passphrase: _chainPass),
        throwsA(
          isA<BackupException>().having(
            (e) => e.message,
            'message',
            contains('превышает допустимый размер'),
          ),
        ),
      );
    });

    test('манифест: цикл, пропавший родитель, инкремент без полного и нарушенная связь', () async {
      final h = await _ChainHarness.create();
      addTearDown(h.dispose);
      final points = await _chainBuildThree(h);
      final p1 = points[0];
      final p2 = points[1];
      final p3 = points[2];
      final originalManifest = await h.manifestFile.readAsString();
      final p3File = File(p3.filePath);
      final originalP3 = await p3File.readAsBytes();

      Future<void> restoreAll() async {
        await h.manifestFile.writeAsString(originalManifest);
        await p3File.writeAsBytes(originalP3, flush: true);
      }

      // Цикл в цепочке.
      await _chainEditManifest(h, (manifest) {
        _chainPointJson(manifest, p2.id)['parentId'] = p2.id;
      });
      await expectLater(
        h.incremental.restorePoint(pointId: p2.id, passphrase: _chainPass),
        throwsA(
          isA<BackupException>().having(
            (e) => e.message,
            'message',
            contains('Цикл'),
          ),
        ),
      );
      await restoreAll();

      // Пропавший родитель: restore и prune.
      await _chainEditManifest(h, (manifest) {
        _chainPointJson(manifest, p2.id)['parentId'] = 'deadbeefdeadbeef';
      });
      await expectLater(
        h.incremental.restorePoint(pointId: p2.id, passphrase: _chainPass),
        throwsA(
          isA<BackupException>().having(
            (e) => e.message,
            'message',
            contains('не найдена родительская'),
          ),
        ),
      );
      await expectLater(
        h.incremental.pruneChain(keep: 1),
        throwsA(
          isA<BackupException>().having(
            (e) => e.message,
            'message',
            contains('не найден родитель'),
          ),
        ),
      );
      await restoreAll();

      // Инкремент без полного предка в манифесте.
      await _chainEditManifest(h, (manifest) {
        (manifest['points'] as List<dynamic>).removeWhere(
          (raw) => (raw as Map)['id'] == p1.id,
        );
      });
      final noFull = await h.incremental.verifyChain(passphrase: _chainPass);
      expect(noFull.valid, isFalse);
      expect(noFull.brokenPointId, p2.id);
      expect(noFull.error, contains('не имеет полного предка'));
      await restoreAll();

      // Нарушенная связь: p3 указывает на p1, минуя p2.
      await _chainRewritePoint(
        h,
        pointId: p3.id,
        passphrase: _chainPass,
        mutateEnvelope: (envelope) => envelope['parentId'] = p1.id,
        mutatePoint: (point) => point['parentId'] = p1.id,
      );
      final brokenLink = await h.incremental.verifyChain(
        passphrase: _chainPass,
      );
      expect(brokenLink.valid, isFalse);
      expect(brokenLink.brokenPointId, p3.id);
      expect(brokenLink.error, contains('Нарушена связь'));
      await restoreAll();
    });

    test(
      'ротация ключа с той же новой фразой переиспользует обёртку',
      () async {
        final h = await _ChainHarness.create();
        addTearDown(h.dispose);
        await _chainSeedInitial(h.db);
        await h.incremental.createIncrementalBackup(passphrase: _chainPass);
        final rotation = await h.incremental.rotateChainKey(
          passphrase: _chainPass,
          newPassphrase: _chainPass,
        );
        expect(rotation.previousEpoch, 1);
        expect(rotation.newEpoch, 2);
        expect(rotation.passphraseChanged, isFalse);
        final manifest = await _chainReadManifest(h);
        final wraps = manifest['keyWraps'] as List<dynamic>;
        expect(wraps, hasLength(2));
        final report = await h.incremental.verifyChain(passphrase: _chainPass);
        expect(report.valid, isTrue);
      },
    );

    test('tamper payload: валидация полного снимка и инкремента', () async {
      final h = await _ChainHarness.create();
      addTearDown(h.dispose);
      await _chainSeedInitial(h.db);
      final p1 = await h.incremental.createIncrementalBackup(
        passphrase: _chainPass,
      );
      h.clock.advance();
      await _chainApplyFirstChange(h.db);
      final p2 = await h.incremental.createIncrementalBackup(
        passphrase: _chainPass,
      );
      final manifestRaw = await h.manifestFile.readAsString();
      final p1File = File(p1.filePath);
      final p2File = File(p2.filePath);
      final p1Original = await p1File.readAsBytes();
      final p2Original = await p2File.readAsBytes();
      final baseP1 = await _chainReadPayload(h, _chainPass, p1.id);
      final baseP2 = await _chainReadPayload(h, _chainPass, p2.id);

      Future<void> reset() async {
        await h.manifestFile.writeAsString(manifestRaw);
        await p1File.writeAsBytes(p1Original, flush: true);
        await p2File.writeAsBytes(p2Original, flush: true);
      }

      Future<void> mutateP1(
        void Function(Map<String, dynamic> payload) mutate, {
        bool syncCounts = false,
      }) async {
        await reset();
        await _chainRewritePoint(
          h,
          pointId: p1.id,
          passphrase: _chainPass,
          mutatePayload: (payload) {
            payload
              ..clear()
              ..addAll(_deepJsonCopy(baseP1));
            mutate(payload);
          },
          syncCountsFromPayload: syncCounts,
        );
      }

      Future<void> mutateP2(
        void Function(Map<String, dynamic> payload) mutate, {
        bool syncCounts = false,
      }) async {
        await reset();
        await _chainRewritePoint(
          h,
          pointId: p2.id,
          passphrase: _chainPass,
          mutatePayload: (payload) {
            payload
              ..clear()
              ..addAll(_deepJsonCopy(baseP2));
            mutate(payload);
          },
          syncCountsFromPayload: syncCounts,
        );
      }

      Future<BackupChainVerifyReport> verify() =>
          h.incremental.verifyChain(passphrase: _chainPass);

      // full: неверный формат, таблицы не Map, битые строки, дубль PK, ключи.
      await mutateP1((payload) => payload['format'] = 'bad');
      expect((await verify()).error, contains('неверный формат'));

      await mutateP1((payload) => payload['tables'] = 'bad');
      expect((await verify()).error, contains('отсутствуют таблицы'));

      await mutateP1((payload) {
        (payload['tables'] as Map)['key_value_store'] = 'bad';
      });
      expect((await verify()).error, contains('Повреждены данные таблицы'));

      await mutateP1((payload) {
        (payload['tables'] as Map)['key_value_store'] = <dynamic>['bad'];
      });
      expect((await verify()).error, contains('Повреждены данные таблицы'));

      await mutateP1((payload) {
        (payload['tables'] as Map)['key_value_store'] = <dynamic>[
          <String, dynamic>{'key': 'dup', 'value': 'a'},
          <String, dynamic>{'key': 'dup', 'value': 'b'},
        ];
      });
      expect((await verify()).error, contains('Дублирующийся первичный ключ'));

      await mutateP1((payload) {
        payload['primaryKeys'] = <String, dynamic>{
          'key_value_store': <dynamic>[''],
        };
      });
      expect((await verify()).error, contains('Повреждены первичные ключи'));

      // Без primaryKeys используется fallback по PRAGMA table_info.
      await mutateP1((payload) => payload['primaryKeys'] = null);
      final fallbackReport = await verify();
      expect(fallbackReport.valid, isTrue);
      expect(fallbackReport.points, 2);

      // Битый __bytes__ ломает restore (декодирование строк).
      await mutateP1((payload) {
        final rows = (payload['tables'] as Map)['key_value_store'] as List;
        for (final raw in rows) {
          final row = raw as Map<String, dynamic>;
          if (row['key'] == 'k1') {
            row['value'] = <String, dynamic>{'__bytes__': '!!!not-base64'};
          }
        }
      });
      await expectLater(
        h.incremental.restorePoint(pointId: p1.id, passphrase: _chainPass),
        throwsA(
          isA<BackupException>().having(
            (e) => e.message,
            'message',
            contains('Повреждённые данные в таблице'),
          ),
        ),
      );

      // Несовпадение payload chainId.
      await mutateP1((payload) => payload['chainId'] = 'deadbeefdeadbeef');
      expect((await verify()).error, contains('не соответствует метаданным'));

      // Счётчики payload: отсутствуют, не совпадают, неверный тип (generic).
      await mutateP1((payload) => payload.remove('counts'));
      expect((await verify()).error, contains('отсутствуют счётчики строк'));

      await mutateP1((payload) {
        final counts = Map<String, dynamic>.from(payload['counts'] as Map);
        counts['app_settings'] = (counts['app_settings'] as num).toInt() + 1;
        payload['counts'] = counts;
      });
      expect((await verify()).error, contains('не совпадают'));

      await mutateP1((payload) {
        payload['counts'] = <String, dynamic>{'app_settings': 'oops'};
      });
      final genericReport = await verify();
      expect(genericReport.valid, isFalse);
      expect(genericReport.brokenPointId, p1.id);
      expect(genericReport.points, 0);
      expect(genericReport.error, contains('Повреждена точка'));
      expect(genericReport.pointIds, isEmpty);

      // incremental: формат, delta, таблица, PK, deletes, upserts.
      await mutateP2((payload) => payload['format'] = 'bad');
      expect((await verify()).error, contains('неверный формат'));

      await mutateP2((payload) => payload['delta'] = 'bad');
      expect((await verify()).error, contains('отсутствуют изменения'));

      await mutateP2((payload) {
        payload['delta'] = <String, dynamic>{'nope': <String, dynamic>{}};
      });
      expect((await verify()).error, contains('неизвестную таблицу'));

      await mutateP2((payload) {
        payload['delta'] = <String, dynamic>{'key_value_store': 'bad'};
      });
      expect((await verify()).error, contains('Повреждены изменения таблицы'));

      await mutateP2((payload) {
        final delta = Map<String, dynamic>.from(payload['delta'] as Map);
        payload['delta'] = <String, dynamic>{
          'key_value_store': delta['key_value_store'],
        };
        payload['primaryKeys'] = <String, dynamic>{
          'key_value_store': <dynamic>[''],
        };
      });
      expect((await verify()).error, contains('Повреждены первичные ключи'));

      await mutateP2((payload) {
        payload['delta'] = <String, dynamic>{
          'key_value_store': <String, dynamic>{'deletes': 'bad'},
        };
      });
      expect((await verify()).error, contains('Повреждены удаления'));

      await mutateP2((payload) {
        payload['delta'] = <String, dynamic>{
          'key_value_store': <String, dynamic>{
            'deletes': <dynamic>['bad'],
          },
        };
      });
      expect((await verify()).error, contains('Повреждены удаления'));

      await mutateP2((payload) {
        payload['delta'] = <String, dynamic>{
          'key_value_store': <String, dynamic>{'upserts': 'bad'},
        };
      });
      expect((await verify()).error, contains('Повреждены изменения таблицы'));

      await mutateP2((payload) {
        payload['delta'] = <String, dynamic>{
          'key_value_store': <String, dynamic>{
            'upserts': <dynamic>['bad'],
          },
        };
      });
      expect((await verify()).error, contains('Повреждены изменения таблицы'));

      // Валидный инкремент с пустым PK: ключ строки — весь canonical JSON,
      // включая список (ветки _rowKey/_canonicalize).
      final p1Counts = Map<String, int>.from(p1.counts);
      final craftedCounts = Map<String, int>.from(p1Counts)
        ..['key_value_store'] = (p1Counts['key_value_store'] ?? 0) + 1;
      await mutateP2((payload) {
        payload['primaryKeys'] = <String, dynamic>{
          'key_value_store': <dynamic>[],
        };
        payload['delta'] = <String, dynamic>{
          'key_value_store': <String, dynamic>{
            'upserts': <dynamic>[
              <String, dynamic>{
                'key': 'crafted_key',
                'value': 'v',
                'tags': <dynamic>['a', 'b'],
              },
            ],
            'deletes': <dynamic>[],
          },
        };
        payload['counts'] = craftedCounts;
      }, syncCounts: true);
      final craftedReport = await verify();
      expect(craftedReport.valid, isTrue);
      expect(craftedReport.points, 2);

      // Валидный инкремент с tombstone и пустым PK (ветка _rowKeyFromTombstone).
      await mutateP2((payload) {
        payload['primaryKeys'] = <String, dynamic>{
          'key_value_store': <dynamic>[],
        };
        payload['delta'] = <String, dynamic>{
          'key_value_store': <String, dynamic>{
            'upserts': <dynamic>[],
            'deletes': <dynamic>[
              <String, dynamic>{'key': 'missing_key', 'value': 'x'},
            ],
          },
        };
        payload['counts'] = p1Counts;
      }, syncCounts: true);
      final tombstoneReport = await verify();
      expect(tombstoneReport.valid, isTrue);
      expect(tombstoneReport.points, 2);
      await reset();
    });

    test('tamper конверта: метаданные, размер, шифрование и gzip', () async {
      final h = await _ChainHarness.create();
      addTearDown(h.dispose);
      await _chainSeedInitial(h.db);
      final p1 = await h.incremental.createIncrementalBackup(
        passphrase: _chainPass,
      );
      final manifestRaw = await h.manifestFile.readAsString();
      final pointFile = File(p1.filePath);
      final pointOriginal = await pointFile.readAsBytes();

      Future<void> reset() async {
        await h.manifestFile.writeAsString(manifestRaw);
        await pointFile.writeAsBytes(pointOriginal, flush: true);
      }

      Future<BackupChainVerifyReport> verify() =>
          h.incremental.verifyChain(passphrase: _chainPass);

      // Размер файла не совпадает с манифестом.
      await _chainEditManifest(h, (manifest) {
        final point = _chainPointJson(manifest, p1.id);
        point['sizeBytes'] = (point['sizeBytes'] as num).toInt() + 1;
      });
      expect((await verify()).error, contains('Размер файла точки'));

      // Файл не JSON, но совпадает по размеру и SHA-256.
      await reset();
      final notJson = Uint8List.fromList(utf8.encode('not-a-json'));
      await pointFile.writeAsBytes(notJson, flush: true);
      await _chainEditManifest(h, (manifest) {
        final point = _chainPointJson(manifest, p1.id);
        point['sizeBytes'] = notJson.length;
        point['fileSha256'] = crypto.sha256.convert(notJson).toString();
      });
      expect(
        (await verify()).error,
        contains('повреждён или имеет неверный формат'),
      );

      // Метаданные конверта не соответствуют манифесту.
      await reset();
      await _chainRewritePoint(
        h,
        pointId: p1.id,
        passphrase: _chainPass,
        mutateEnvelope: (envelope) => envelope['deviceName'] = 'Other',
      );
      expect((await verify()).error, contains('Метаданные конверта'));

      // Счётчики конверта не соответствуют манифесту.
      await reset();
      await _chainRewritePoint(
        h,
        pointId: p1.id,
        passphrase: _chainPass,
        mutateEnvelope: (envelope) {
          final counts = Map<String, dynamic>.from(envelope['counts'] as Map);
          counts['key_value_store'] = (counts['key_value_store'] as num) + 1;
          envelope['counts'] = counts;
        },
      );
      expect((await verify()).error, contains('Счётчики конверта'));

      // Нет данных шифрования.
      await reset();
      await _chainRewritePoint(
        h,
        pointId: p1.id,
        passphrase: _chainPass,
        mutateEnvelope: (envelope) => envelope['data'] = '',
      );
      expect((await verify()).error, contains('отсутствуют данные шифрования'));

      // Некорректный base64.
      await reset();
      await _chainRewritePoint(
        h,
        pointId: p1.id,
        passphrase: _chainPass,
        mutateEnvelope: (envelope) => envelope['data'] = '!!!not-base64',
      );
      expect((await verify()).error, contains('повреждён'));

      // Cipher SHA не совпадает с фактическим.
      await reset();
      final otherCipher = Uint8List.fromList(List<int>.filled(40, 7));
      await _chainRewritePoint(
        h,
        pointId: p1.id,
        passphrase: _chainPass,
        cipherOverride: otherCipher,
      );
      expect((await verify()).error, contains('Контрольная сумма конверта'));

      // SHA совпадает, но AES-GCM не расшифровывается.
      await reset();
      final randomCipher = Uint8List.fromList(
        List<int>.generate(40, (i) => (i * 31 + 17) & 0xFF),
      );
      final randomSha = crypto.sha256.convert(randomCipher).toString();
      await _chainRewritePoint(
        h,
        pointId: p1.id,
        passphrase: _chainPass,
        cipherOverride: randomCipher,
        mutateEnvelope: (envelope) => envelope['sha256'] = randomSha,
      );
      expect((await verify()).error, contains('Не удалось расшифровать'));

      // Расшифровка успешна, но gzip-JSON повреждён.
      await reset();
      await _chainRewritePoint(
        h,
        pointId: p1.id,
        passphrase: _chainPass,
        directPlaintext: utf8.encode('definitely-not-gzip-json'),
      );
      expect((await verify()).error, contains('Повреждённые данные точки'));
      await reset();
    });
  });

  group('TransferRouterService: дополнительные ветки', () {
    test(
      'модель: геттеры, JSON, sanitize, progress, copyWith, receipt.toJson',
      () {
        const offlineInfo = TransferNetworkInfo(TransferNetworkType.offline);
        const wifiInfo = TransferNetworkInfo(TransferNetworkType.wifi);
        const mobileInfo = TransferNetworkInfo(TransferNetworkType.mobile);
        const roamingInfo = TransferNetworkInfo(TransferNetworkType.roaming);
        expect(offlineInfo.isOnline, isFalse);
        expect(wifiInfo.isOnline, isTrue);
        expect(roamingInfo.isRoaming, isTrue);
        expect(mobileInfo.isMobileLike, isTrue);
        expect(roamingInfo.isMobileLike, isTrue);
        expect(wifiInfo.isWifi, isTrue);

        const stringSize = RoutedTransferPayload(
          type: TransferPayloadType.files,
          data: <String, dynamic>{'sizeBytes': ' 2048 ', 'size': 'bad'},
        );
        expect(stringSize.declaredSizeBytes, 2048);
        expect(
          const RoutedTransferPayload(
            type: TransferPayloadType.files,
            data: <String, dynamic>{'size': 'bad'},
          ).declaredSizeBytes,
          isNull,
        );
        expect(
          const RoutedTransferPayload(
            type: TransferPayloadType.files,
            data: <String, dynamic>{'size': -1},
          ).declaredSizeBytes,
          isNull,
        );

        final plain = const RoutedTransferPayload(
          type: TransferPayloadType.text,
          data: <String, dynamic>{
            'text': 'hello',
            'list': <dynamic>[1, 2],
          },
        ).toJson();
        expect(plain['type'], 'text');
        expect((plain['data'] as Map)['text'], 'hello');

        final sanitized = const RoutedTransferPayload(
          type: TransferPayloadType.chat,
          data: <String, dynamic>{
            'password': 'p@ss',
            'nested': <String, dynamic>{
              'token': 'tok',
              'items': <dynamic>[
                <String, dynamic>{'secret': 's', 'safe': 1},
              ],
            },
          },
        ).toJson(redactSecrets: true);
        final data = sanitized['data'] as Map<String, dynamic>;
        expect(data['password'], '[скрыто]');
        final nested = data['nested'] as Map<String, dynamic>;
        expect(nested['token'], '[скрыто]');
        final items = nested['items'] as List<dynamic>;
        expect((items.first as Map<String, dynamic>)['secret'], '[скрыто]');
        expect((items.first as Map<String, dynamic>)['safe'], 1);

        expect(
          RoutedTransferPayload.fromJson(<String, dynamic>{'type': 'unknown'}),
          isNull,
        );
        final noData = RoutedTransferPayload.fromJson(<String, dynamic>{
          'type': 'text',
          'data': 'bad',
        });
        expect(noData!.type, TransferPayloadType.text);
        expect(noData.data, isEmpty);
        final restored = RoutedTransferPayload.fromJson(<String, dynamic>{
          'type': 'link',
          'data': <String, dynamic>{'url': 'https://example.com'},
        });
        expect(restored!.type, TransferPayloadType.link);

        expect(const TransferProgress(bytesSent: 0, totalBytes: 0).fraction, 0);
        expect(
          const TransferProgress(bytesSent: 5, totalBytes: 10).fraction,
          0.5,
        );
        expect(
          const TransferProgress(bytesSent: 20, totalBytes: 10).fraction,
          1.0,
        );

        const offlineDecision = RouteDecision(
          route: TransferRoute.offline,
          reason: 'offline',
          preference: NetworkPreference.auto,
        );
        expect(offlineDecision.isDeliverable, isFalse);
        final copied = offlineDecision.copyWith(
          route: TransferRoute.cloud,
          reason: 'cloud',
          preference: NetworkPreference.cloudOnly,
          networkType: TransferNetworkType.wifi,
          retryable: false,
        );
        expect(copied.route, TransferRoute.cloud);
        expect(copied.isDeliverable, isTrue);
        expect(copied.reason, 'cloud');
        expect(copied.preference, NetworkPreference.cloudOnly);
        expect(copied.networkType, TransferNetworkType.wifi);
        expect(copied.retryable, isFalse);

        final created = DateTime.utc(2026, 12, 29, 12);
        final job = RoutedTransferJob(
          id: 'job-1',
          requestId: 'req-1',
          peerId: 'peer-1',
          payload: const RoutedTransferPayload(type: TransferPayloadType.text),
          preferenceOverride: null,
          preference: NetworkPreference.auto,
          speedLimitBytesPerSecond: 0,
          maxAttempts: 3,
          status: TransferJobStatus.queued,
          route: TransferRoute.offline,
          progress: 0,
          bytesSent: 0,
          totalBytes: 0,
          attempts: 0,
          createdAt: created,
          updatedAt: created,
        );
        final updated = job.copyWith(
          status: TransferJobStatus.completed,
          route: TransferRoute.lan,
          decision: copied,
          progress: 1,
          bytesSent: 10,
          totalBytes: 10,
          attempts: 1,
          error: null,
          updatedAt: created.add(const Duration(seconds: 5)),
          startedAt: created,
          completedAt: created.add(const Duration(seconds: 5)),
        );
        expect(updated.updatedAt, created.add(const Duration(seconds: 5)));
        expect(updated.isTerminal, isTrue);
        final keepUpdated = job.copyWith(status: TransferJobStatus.running);
        expect(keepUpdated.updatedAt, job.updatedAt);

        final receipt = RoutedTransferReceipt(
          jobId: 'job-1',
          requestId: 'req-1',
          peerId: 'peer-1',
          payloadType: TransferPayloadType.text,
          route: TransferRoute.lan,
          reason: 'LAN',
          preference: NetworkPreference.auto,
          status: TransferJobStatus.completed,
          bytesSent: 10,
          totalBytes: 10,
          attempts: 1,
          error: null,
          createdAt: created,
          startedAt: created,
          completedAt: created.add(const Duration(seconds: 1)),
          speedLimitBytesPerSecond: 1000,
        );
        final json = receipt.toJson();
        expect(json['jobId'], 'job-1');
        expect(json['payloadType'], 'text');
        expect(json['route'], 'lan');
        expect(json['status'], 'completed');
        expect(json['createdAt'], created.toIso8601String());
        expect(json['startedAt'], created.toIso8601String());
        expect(json['completedAt'], isNotNull);
        expect(json['speedLimitBytesPerSecond'], 1000);

        expect(
          const TransferRouterException('boom').toString(),
          'TransferRouterException: boom',
        );
        final report = RoutedTransferReport(
          requestId: 'req-1',
          receipts: <RoutedTransferReceipt>[receipt],
        );
        expect(report.completedCount, 1);
        expect(report.allCompleted, isTrue);
        expect(
          const RoutedTransferReport(
            requestId: 'r',
            receipts: <RoutedTransferReceipt>[],
          ).allCompleted,
          isFalse,
        );
      },
    );

    test('очередь из KV: legacy List, битые записи, receiptFor, jobUpdates, пауза offline', () async {
      final h = await _RouterHarness.create();
      try {
        await h.db.setKv(
          KvKeys.transferRouterQueue,
          jsonEncode(<dynamic>[
            <String, dynamic>{
              'id': 'job-a',
              'requestId': 'req-a',
              'peerId': 'peer-a',
              'payload': <String, dynamic>{
                'type': 'text',
                'data': <String, dynamic>{'text': 'hi'},
              },
              'preferenceOverride': 'wifiOnly',
              'speedLimitBytesPerSecond': 1234,
              'maxAttempts': 5,
              'status': 'paused',
              'reason': 'custom reason',
              'createdAt': '2026-12-01T10:00:00.000Z',
              'totalBytes': 99,
            },
            <String, dynamic>{
              'id': 'job-b',
              'requestId': '',
              'peerId': 'peer-b',
              'payload': <String, dynamic>{
                'type': 'clipboard',
                'data': <String, dynamic>{'text': 'x'},
              },
              'preferenceOverride': 'nope',
              'maxAttempts': 0,
              'status': 'queued',
              'createdAt': 12345,
            },
            'not-a-map',
            <String, dynamic>{
              'id': 'job-c',
              'payload': <String, dynamic>{'type': 'text'},
            },
            <String, dynamic>{
              'id': 'job-d',
              'peerId': 'peer-d',
              'payload': <String, dynamic>{'type': 'unknown'},
            },
          ]),
        );
        final router = h.createRouter();
        final updates = <RoutedTransferJob>[];
        final sub = router.jobUpdates.listen(updates.add);
        await router.initialize();
        expect(router.jobs, hasLength(2));
        expect(router.offlineQueueLength, 2);
        final a = router.jobById('job-a')!;
        expect(a.preferenceOverride, NetworkPreference.wifiOnly);
        expect(a.preference, NetworkPreference.wifiOnly);
        expect(a.speedLimitBytesPerSecond, 1234);
        expect(a.maxAttempts, 5);
        expect(a.status, TransferJobStatus.paused);
        expect(a.decision!.reason, 'custom reason');
        expect(a.createdAt, DateTime.utc(2026, 12, 1, 10));
        final b = router.jobById('job-b')!;
        expect(b.requestId, 'job-b');
        expect(b.preferenceOverride, isNull);
        expect(b.preference, NetworkPreference.auto);
        expect(b.maxAttempts, 1);
        expect(b.totalBytes, 0);
        expect(b.createdAt, h.clock.now.toUtc());

        final receipt = router.receiptFor('job-a')!;
        expect(receipt.jobId, 'job-a');
        expect(receipt.route, TransferRoute.offline);
        expect(receipt.status, TransferJobStatus.paused);
        expect(receipt.reason, 'custom reason');
        expect(receipt.speedLimitBytesPerSecond, 1234);
        expect(router.receiptFor('missing'), isNull);
        expect(router.logs, isEmpty);

        await router.pauseJob('job-b');
        await _waitFor(() => updates.isNotEmpty);
        expect(router.jobById('job-b')!.status, TransferJobStatus.paused);
        expect(router.jobUpdates, isA<Stream<RoutedTransferJob>>());
        expect(() => router.logs.add('x'), throwsUnsupportedError);
        await router.resumeJob('job-b');
        expect(router.jobById('job-b')!.status, TransferJobStatus.queued);
        expect(router.logs, isNotEmpty);
        await sub.cancel();
      } finally {
        await h.dispose();
      }
    });

    test('провайдеры согласия из KV, unknown/cloudOnly/wifiOnly/mobileAllowed и overrides', () async {
      final h = await _RouterHarness.create();
      try {
        await h.db.setKv(KvKeys.cloudMobileDataAllowed, 'true');
        await h.db.setKv(KvKeys.cloudRoamingAllowed, 'true');
        await h.db.setKv(KvKeys.cloudKillSwitch, 'false');
        final kvRouter = h.createRouter(withConsentProviders: false);
        final peer = await h.addPeer('kv-peer');
        h.cloudConnectible.add(peer.deviceId);
        h.network = const TransferNetworkInfo(TransferNetworkType.mobile);
        var report = await kvRouter.send(
          RoutedTransferRequest(
            recipients: <String>[peer.deviceId],
            payload: const RoutedTransferPayload(
              type: TransferPayloadType.text,
              data: <String, dynamic>{'size': 1},
            ),
            maxAttempts: 1,
          ),
        );
        expect(report.receipts.single.route, TransferRoute.cloud);
        expect(report.receipts.single.status, TransferJobStatus.completed);

        await h.db.setKv(KvKeys.cloudMobileDataAllowed, 'false');
        report = await kvRouter.send(
          RoutedTransferRequest(
            recipients: <String>[peer.deviceId],
            payload: const RoutedTransferPayload(
              type: TransferPayloadType.text,
              data: <String, dynamic>{'size': 1},
            ),
            maxAttempts: 1,
          ),
        );
        expect(report.receipts.single.status, TransferJobStatus.queued);
        expect(report.receipts.single.reason, contains('Мобильные данные'));
        await kvRouter.cancelJob(report.receipts.single.jobId);

        h.network = const TransferNetworkInfo(TransferNetworkType.roaming);
        await h.db.setKv(KvKeys.cloudMobileDataAllowed, 'true');
        await h.db.setKv(KvKeys.cloudRoamingAllowed, 'true');
        report = await kvRouter.send(
          RoutedTransferRequest(
            recipients: <String>[peer.deviceId],
            payload: const RoutedTransferPayload(
              type: TransferPayloadType.text,
              data: <String, dynamic>{'size': 1},
            ),
            maxAttempts: 1,
          ),
        );
        expect(report.receipts.single.route, TransferRoute.cloud);
        expect(report.receipts.single.status, TransferJobStatus.completed);

        await h.db.setKv(KvKeys.cloudRoamingAllowed, 'false');
        report = await kvRouter.send(
          RoutedTransferRequest(
            recipients: <String>[peer.deviceId],
            payload: const RoutedTransferPayload(
              type: TransferPayloadType.text,
              data: <String, dynamic>{'size': 1},
            ),
            maxAttempts: 1,
          ),
        );
        expect(report.receipts.single.status, TransferJobStatus.queued);
        expect(report.receipts.single.reason, contains('Роуминг'));
        await kvRouter.cancelJob(report.receipts.single.jobId);

        await h.db.setKv(KvKeys.cloudKillSwitch, 'true');
        h.network = const TransferNetworkInfo(TransferNetworkType.wifi);
        report = await kvRouter.send(
          RoutedTransferRequest(
            recipients: <String>[peer.deviceId],
            payload: const RoutedTransferPayload(
              type: TransferPayloadType.text,
              data: <String, dynamic>{'size': 1},
            ),
            maxAttempts: 1,
          ),
        );
        expect(report.receipts.single.status, TransferJobStatus.failed);
        expect(report.receipts.single.reason, contains('Kill switch'));

        // unknown сеть требует согласия на мобильные данные.
        final unknownPeer = await h.addPeer('unknown-peer');
        h.cloudConnectible.add(unknownPeer.deviceId);
        h.network = const TransferNetworkInfo(TransferNetworkType.unknown);
        h.mobileConsent = false;
        report = await h.router.send(
          RoutedTransferRequest(
            recipients: <String>[unknownPeer.deviceId],
            payload: const RoutedTransferPayload(
              type: TransferPayloadType.text,
              data: <String, dynamic>{'size': 1},
            ),
            maxAttempts: 1,
          ),
        );
        expect(report.receipts.single.status, TransferJobStatus.queued);
        expect(report.receipts.single.reason, contains('Сеть не определена'));
        h.mobileConsent = true;
        final unknownRetry = await h.router.retryQueued();
        expect(
          unknownRetry.receipts
              .firstWhere((r) => r.peerId == unknownPeer.deviceId)
              .route,
          TransferRoute.cloud,
        );

        // cloudOnly без облака -> offline-очередь.
        final cloudOnlyPeer = await h.addPeer(
          'cloud-only-fail',
          policy: NetworkPolicy.cloudOnly,
        );
        h.network = const TransferNetworkInfo(TransferNetworkType.wifi);
        report = await h.router.send(
          RoutedTransferRequest(
            recipients: <String>[cloudOnlyPeer.deviceId],
            payload: const RoutedTransferPayload(
              type: TransferPayloadType.text,
              data: <String, dynamic>{'size': 1},
            ),
            maxAttempts: 1,
          ),
        );
        expect(report.receipts.single.route, TransferRoute.offline);
        expect(report.receipts.single.status, TransferJobStatus.queued);
        expect(report.receipts.single.reason, contains('облако недоступно'));
        await h.router.cancelJob(report.receipts.single.jobId);

        // wifiOnly offline и wifi+LAN.
        final wifiPeer = await h.addPeer(
          'wifi-policy',
          policy: NetworkPolicy.wifiOnly,
        );
        h.network = const TransferNetworkInfo(TransferNetworkType.offline);
        report = await h.router.send(
          RoutedTransferRequest(
            recipients: <String>[wifiPeer.deviceId],
            payload: const RoutedTransferPayload(
              type: TransferPayloadType.text,
              data: <String, dynamic>{'size': 1},
            ),
            maxAttempts: 1,
          ),
        );
        expect(report.receipts.single.status, TransferJobStatus.queued);
        expect(report.receipts.single.reason, contains('Сеть недоступна'));
        await h.router.cancelJob(report.receipts.single.jobId);

        h.network = const TransferNetworkInfo(TransferNetworkType.wifi);
        h.lanAvailable.add(wifiPeer.deviceId);
        report = await h.router.send(
          RoutedTransferRequest(
            recipients: <String>[wifiPeer.deviceId],
            payload: const RoutedTransferPayload(
              type: TransferPayloadType.text,
              data: <String, dynamic>{'size': 1},
            ),
            maxAttempts: 1,
          ),
        );
        expect(report.receipts.single.route, TransferRoute.lan);
        expect(report.receipts.single.reason, contains('Wi-Fi и LAN'));

        // mobileAllowed + LAN.
        final mobilePeer = await h.addPeer(
          'mobile-policy',
          policy: NetworkPolicy.mobileAllowed,
        );
        h.lanAvailable.add(mobilePeer.deviceId);
        report = await h.router.send(
          RoutedTransferRequest(
            recipients: <String>[mobilePeer.deviceId],
            payload: const RoutedTransferPayload(
              type: TransferPayloadType.text,
              data: <String, dynamic>{'size': 1},
            ),
            maxAttempts: 1,
          ),
        );
        expect(report.receipts.single.route, TransferRoute.lan);
        expect(report.receipts.single.reason, contains('mobileAllowed'));

        // Override wifiOnly/mobileAllowed покрывает _policyFromPreference.
        h.cloudConnectible.add(wifiPeer.deviceId);
        for (final pref in <NetworkPreference>[
          NetworkPreference.wifiOnly,
          NetworkPreference.mobileAllowed,
        ]) {
          report = await h.router.send(
            RoutedTransferRequest(
              recipients: <String>[wifiPeer.deviceId],
              payload: const RoutedTransferPayload(
                type: TransferPayloadType.text,
                data: <String, dynamic>{'size': 1},
              ),
              networkPreference: pref,
              maxAttempts: 1,
            ),
          );
          expect(
            report.receipts.single.status,
            isNot(TransferJobStatus.failed),
          );
        }

        // Пустой список получателей и лимиты скорости.
        await expectLater(
          h.router.send(
            const RoutedTransferRequest(
              recipients: <String>['  '],
              payload: RoutedTransferPayload(type: TransferPayloadType.text),
              maxAttempts: 1,
            ),
          ),
          throwsA(isA<TransferRouterException>()),
        );
        h.router.setPeerSpeedLimit('', 100);
        h.router.setPeerSpeedLimit(peer.deviceId, 1000);
        expect(h.router.peerSpeedLimit(peer.deviceId), 1000);
        h.router.setPeerSpeedLimit(peer.deviceId, 0);
        expect(h.router.peerSpeedLimit(peer.deviceId), 0);
        h.router.setPeerSpeedLimit(peer.deviceId, -5);
        expect(h.router.peerSpeedLimit(peer.deviceId), 0);
      } finally {
        await h.dispose();
      }
    });

    test('отзыв, ошибка реестра, ретраи с backoff, TransferRouterException и отмена во сне', () async {
      final h = await _RouterHarness.create();
      try {
        final revoked = await h.addPeer('revoked');
        await h.registry.revokeDevice(revoked.deviceId);
        var report = await h.router.send(
          RoutedTransferRequest(
            recipients: <String>[revoked.deviceId],
            payload: const RoutedTransferPayload(
              type: TransferPayloadType.text,
              data: <String, dynamic>{'size': 1},
            ),
            maxAttempts: 1,
          ),
        );
        expect(report.receipts.single.status, TransferJobStatus.failed);
        expect(report.receipts.single.reason, 'Устройство отозвано');
        expect(report.receipts.single.error, contains('отозвано'));

        final failingPeer = await h.addPeer('failing-registry');
        final failingRegistry = _FailingRegistry(
          db: h.db,
          clock: () => h.clock.now,
          failPeerId: failingPeer.deviceId,
        );
        final failingRouter = h.createRouter(registryOverride: failingRegistry);
        report = await failingRouter.send(
          RoutedTransferRequest(
            recipients: <String>[failingPeer.deviceId],
            payload: const RoutedTransferPayload(
              type: TransferPayloadType.text,
              data: <String, dynamic>{'size': 1},
            ),
            networkPreference: NetworkPreference.lanOnly,
            maxAttempts: 1,
          ),
        );
        expect(report.receipts.single.status, TransferJobStatus.failed);
        expect(report.receipts.single.reason, 'Ошибка реестра устройств');
        expect(
          report.receipts.single.error,
          contains('Ошибка реестра устройств:'),
        );

        // Два падения затем успех: backoff и журнал повторов.
        final retryPeer = await h.addPeer('retry-peer');
        h.lanAvailable.add(retryPeer.deviceId);
        var attempts = 0;
        h.lanHandlers[retryPeer
            .deviceId] = (peerId, payload, onProgress) async {
          attempts++;
          if (attempts < 3) {
            throw StateError('сбой #$attempts');
          }
          await onProgress(const TransferProgress(bytesSent: 5, totalBytes: 5));
          return const TransferSendResult(bytesSent: 5, totalBytes: 5);
        };
        report = await h.router.send(
          RoutedTransferRequest(
            recipients: <String>[retryPeer.deviceId],
            payload: const RoutedTransferPayload(
              type: TransferPayloadType.text,
              data: <String, dynamic>{'size': 5},
            ),
            maxAttempts: 3,
          ),
        );
        expect(attempts, 3);
        expect(report.receipts.single.status, TransferJobStatus.completed);
        expect(
          h.clock.sleeps.where((d) => d == const Duration(milliseconds: 10)),
          hasLength(1),
        );
        expect(
          h.clock.sleeps.where((d) => d == const Duration(milliseconds: 20)),
          hasLength(1),
        );
        expect(h.router.logs.join('\n'), contains('повтор 1/3'));
        expect(h.router.logs.join('\n'), contains('повтор 2/3'));

        // TransferRouterException: сообщение без префикса.
        h.lanHandlers[retryPeer.deviceId] = (_, _, _) async {
          throw const TransferRouterException('явный сбой');
        };
        report = await h.router.send(
          RoutedTransferRequest(
            recipients: <String>[retryPeer.deviceId],
            payload: const RoutedTransferPayload(
              type: TransferPayloadType.text,
              data: <String, dynamic>{'size': 1},
            ),
            maxAttempts: 1,
          ),
        );
        expect(report.receipts.single.status, TransferJobStatus.failed);
        expect(report.receipts.single.error, 'явный сбой');

        // Отмена задания во время паузы retryBackoff.
        late TransferRouterService cancelRouter;
        String? jobToCancel;
        h.lanHandlers[retryPeer.deviceId] = (_, _, _) async {
          jobToCancel = cancelRouter.jobs.last.id;
          throw StateError('падение для отмены');
        };
        cancelRouter = h.createRouter(
          sleepOverride: (duration) async {
            h.clock.sleeps.add(duration);
            h.clock.now = h.clock.now.add(duration);
            final id = jobToCancel;
            if (id != null) {
              jobToCancel = null;
              await cancelRouter.cancelJob(id);
            }
          },
        );
        report = await cancelRouter.send(
          RoutedTransferRequest(
            recipients: <String>[retryPeer.deviceId],
            payload: const RoutedTransferPayload(
              type: TransferPayloadType.text,
              data: <String, dynamic>{'size': 1},
            ),
            maxAttempts: 3,
          ),
        );
        expect(report.receipts.single.status, TransferJobStatus.cancelled);
      } finally {
        await h.dispose();
      }
    });

    test('пауза, retryJob для running/paused/completed, отмена с gate, offline retry', () async {
      final h = await _RouterHarness.create();
      try {
        final peer = await h.addPeer('pause-peer');
        h.lanAvailable.add(peer.deviceId);
        final started = Completer<void>();
        final release = Completer<void>();
        var calls = 0;
        h.lanHandlers[peer.deviceId] = (peerId, payload, onProgress) async {
          calls++;
          if (!started.isCompleted) {
            started.complete();
          }
          await release.future;
          await onProgress(
            const TransferProgress(bytesSent: 100, totalBytes: 100),
          );
          return const TransferSendResult(bytesSent: 100, totalBytes: 100);
        };
        final sendFuture = h.router.send(
          RoutedTransferRequest(
            recipients: <String>[peer.deviceId],
            payload: const RoutedTransferPayload(
              type: TransferPayloadType.text,
              data: <String, dynamic>{'size': 100},
            ),
            maxAttempts: 1,
          ),
        );
        await started.future.timeout(const Duration(seconds: 3));
        final jobId = h.router.jobs.last.id;
        final runningReceipt = await h.router.retryJob(jobId);
        expect(runningReceipt!.status, TransferJobStatus.running);
        expect(calls, 1);

        await h.router.pauseJob(jobId);
        expect(h.router.jobById(jobId)!.status, TransferJobStatus.paused);
        final pausedRetry = await h.router.retryJob(jobId);
        expect(pausedRetry!.status, TransferJobStatus.running);
        release.complete();
        final report = await sendFuture.timeout(const Duration(seconds: 3));
        expect(report.receipts.single.status, TransferJobStatus.completed);
        expect(report.receipts.single.bytesSent, 100);
        final completedRetry = await h.router.retryJob(jobId);
        expect(completedRetry!.status, TransferJobStatus.completed);
        expect(calls, 1);
        expect(await h.router.retryJob('missing-job'), isNull);

        // Пауза + отмена running-задания: gate завершается, onProgress бросает
        // _JobCancelled после отмены.
        final cancelStarted = Completer<void>();
        final cancelRelease = Completer<void>();
        h.lanHandlers[peer.deviceId] = (peerId, payload, onProgress) async {
          if (!cancelStarted.isCompleted) {
            cancelStarted.complete();
          }
          await cancelRelease.future;
          await onProgress(
            const TransferProgress(bytesSent: 50, totalBytes: 100),
          );
          return const TransferSendResult(bytesSent: 100, totalBytes: 100);
        };
        final cancelSend = h.router.send(
          RoutedTransferRequest(
            recipients: <String>[peer.deviceId],
            payload: const RoutedTransferPayload(
              type: TransferPayloadType.text,
              data: <String, dynamic>{'size': 100},
            ),
            maxAttempts: 1,
          ),
        );
        await cancelStarted.future.timeout(const Duration(seconds: 3));
        final cancelId = h.router.jobs.last.id;
        await h.router.pauseJob(cancelId);
        await h.router.cancelJob(cancelId);
        expect(h.router.jobById(cancelId)!.status, TransferJobStatus.cancelled);
        cancelRelease.complete();
        final cancelled = await cancelSend.timeout(const Duration(seconds: 3));
        expect(cancelled.receipts.single.status, TransferJobStatus.cancelled);
        await Future<void>.delayed(const Duration(milliseconds: 30));

        // Пауза offline-задания и retryJob возвращает его в очередь.
        h.lanAvailable.remove(peer.deviceId);
        h.network = const TransferNetworkInfo(TransferNetworkType.offline);
        final offlineReport = await h.router.send(
          RoutedTransferRequest(
            recipients: <String>[peer.deviceId],
            payload: const RoutedTransferPayload(
              type: TransferPayloadType.text,
              data: <String, dynamic>{'size': 10},
            ),
            maxAttempts: 1,
          ),
        );
        final offlineId = offlineReport.receipts.single.jobId;
        expect(offlineReport.receipts.single.status, TransferJobStatus.queued);
        await h.router.pauseJob(offlineId);
        expect(h.router.jobById(offlineId)!.status, TransferJobStatus.paused);
        final offlineRetry = await h.router.retryJob(offlineId);
        expect(offlineRetry!.status, isNot(TransferJobStatus.failed));
      } finally {
        await h.dispose();
      }
    });

    test('fallback байтов/total и token bucket без сдвига часов', () async {
      final h = await _RouterHarness.create();
      try {
        final peer = await h.addPeer('fallback-peer');
        h.lanAvailable.add(peer.deviceId);

        // progress 10/100, результат пустой -> 10/100.
        h.lanHandlers[peer.deviceId] = (_, _, onProgress) async {
          await onProgress(
            const TransferProgress(bytesSent: 10, totalBytes: 100),
          );
          return const TransferSendResult();
        };
        var report = await h.router.send(
          RoutedTransferRequest(
            recipients: <String>[peer.deviceId],
            payload: const RoutedTransferPayload(
              type: TransferPayloadType.text,
              data: <String, dynamic>{'size': 100},
            ),
            maxAttempts: 1,
          ),
        );
        expect(report.receipts.single.bytesSent, 10);
        expect(report.receipts.single.totalBytes, 100);

        // Нет progress, result.totalBytes = 7 -> bytesSent 7.
        h.lanHandlers[peer.deviceId] = (_, _, _) async =>
            const TransferSendResult(bytesSent: 0, totalBytes: 7);
        report = await h.router.send(
          RoutedTransferRequest(
            recipients: <String>[peer.deviceId],
            payload: const RoutedTransferPayload(
              type: TransferPayloadType.text,
            ),
            maxAttempts: 1,
          ),
        );
        expect(report.receipts.single.bytesSent, 7);
        expect(report.receipts.single.totalBytes, 7);

        // Всё нулевое -> берётся totalBytes задания.
        h.lanHandlers[peer.deviceId] = (_, _, _) async =>
            const TransferSendResult();
        report = await h.router.send(
          RoutedTransferRequest(
            recipients: <String>[peer.deviceId],
            payload: const RoutedTransferPayload(
              type: TransferPayloadType.text,
              data: <String, dynamic>{'size': 50},
            ),
            maxAttempts: 1,
          ),
        );
        expect(report.receipts.single.bytesSent, 50);
        expect(report.receipts.single.totalBytes, 50);

        // progress с totalBytes: 0 — total/fraction берутся из задания (0).
        h.lanHandlers[peer.deviceId] = (_, _, onProgress) async {
          await onProgress(const TransferProgress(bytesSent: 5, totalBytes: 0));
          return const TransferSendResult(bytesSent: 5, totalBytes: 0);
        };
        report = await h.router.send(
          RoutedTransferRequest(
            recipients: <String>[peer.deviceId],
            payload: const RoutedTransferPayload(
              type: TransferPayloadType.text,
            ),
            maxAttempts: 1,
          ),
        );
        expect(report.receipts.single.bytesSent, 5);

        // Token bucket: sleep не сдвигает часы -> fallback-ветка line 500,
        // затем часы «прыгают» вперёд, чтобы не зависнуть.
        final bucketPeer = await h.addPeer('bucket-peer');
        h.lanAvailable.add(bucketPeer.deviceId);
        var slept = false;
        var clockJumped = false;
        final customClock = () {
          if (!slept) {
            return h.clock.now;
          }
          if (!clockJumped) {
            clockJumped = true;
            return h.clock.now;
          }
          return h.clock.now.add(const Duration(seconds: 10));
        };
        late TransferRouterService bucketRouter;
        bucketRouter = h.createRouter(
          clockOverride: customClock,
          sleepOverride: (duration) async {
            slept = true;
            h.clock.sleeps.add(duration);
          },
        );
        h.lanHandlers[bucketPeer.deviceId] = (_, _, onProgress) async {
          await onProgress(
            const TransferProgress(bytesSent: 2000, totalBytes: 2000),
          );
          return const TransferSendResult(bytesSent: 2000, totalBytes: 2000);
        };
        report = await bucketRouter.send(
          RoutedTransferRequest(
            recipients: <String>[bucketPeer.deviceId],
            payload: const RoutedTransferPayload(
              type: TransferPayloadType.files,
              data: <String, dynamic>{'size': 2000},
            ),
            speedLimitByPeer: <String, int>{bucketPeer.deviceId: 1000},
            maxAttempts: 1,
          ),
        );
        expect(report.receipts.single.status, TransferJobStatus.completed);
        expect(slept, isTrue);
      } finally {
        await h.dispose();
      }
    });

    test('логи ограничены 200 записями; конструктор без sleep', () async {
      final h = await _RouterHarness.create(maxQueuedJobs: 1000);
      try {
        final peer = await h.addPeer('logs-peer');
        h.network = const TransferNetworkInfo(TransferNetworkType.offline);
        final request = RoutedTransferRequest(
          recipients: <String>[peer.deviceId],
          payload: const RoutedTransferPayload(
            type: TransferPayloadType.text,
            data: <String, dynamic>{'size': 1},
          ),
          maxAttempts: 1,
        );
        for (var i = 0; i < 205; i++) {
          await h.router.send(request);
        }
        expect(h.router.logs, hasLength(200));

        // Конструктор без sleep/clock использует значения по умолчанию.
        final defaultRouter = TransferRouterService(
          db: h.db,
          registry: h.registry,
          sendViaLan: (_, _, _) async => const TransferSendResult(),
          sendViaCloud: (_, _, _) async => const TransferSendResult(),
          isLanAvailable: (_) async => false,
          isCloudConnected: (_) async => false,
          ensureCloudConnection: (_) async => false,
          currentNetworkInfo: () async =>
              const TransferNetworkInfo(TransferNetworkType.wifi),
        );
        await defaultRouter.dispose();
      } finally {
        await h.dispose();
      }
    });
  });

  group('CloudModeService: дополнительные ветки', () {
    test('модель: конструкторы сети, power-saving, usage/receipt/status', () {
      expect(const CloudNetworkInfo.mobile().type, CloudNetworkType.mobile);
      expect(const CloudNetworkInfo.roaming().type, CloudNetworkType.roaming);
      expect(const CloudNetworkInfo.offline().type, CloudNetworkType.offline);
      expect(const CloudNetworkInfo.unknown().type, CloudNetworkType.unknown);
      expect(const CloudNetworkInfo.wifi().isWifi, isTrue);
      expect(const CloudNetworkInfo.offline().isOnline, isFalse);
      expect(const CloudNetworkInfo.roaming().isRoaming, isTrue);
      expect(const CloudNetworkInfo.mobile().isMobileLike, isTrue);
      expect(const CloudNetworkInfo.roaming().isMobileLike, isTrue);

      expect(
        const CloudPowerInfo(
          isCharging: true,
          powerSaveMode: true,
        ).isPowerSaving,
        isTrue,
      );
      expect(
        const CloudPowerInfo(isCharging: false, batteryLevel: 20).isPowerSaving,
        isTrue,
      );
      expect(
        const CloudPowerInfo(isCharging: false, batteryLevel: 21).isPowerSaving,
        isFalse,
      );
      expect(
        const CloudPowerInfo(isCharging: true, batteryLevel: 5).isPowerSaving,
        isFalse,
      );
      expect(
        const CloudPowerInfo(
          isCharging: false,
          batteryLevel: null,
        ).isPowerSaving,
        isFalse,
      );

      expect(CloudUsage.fromJson('bad'), isNull);
      expect(CloudUsage.fromJson(<String, dynamic>{'period': '  '}), isNull);
      final usage = CloudUsage.fromJson(<String, dynamic>{
        'period': ' 2026-12 ',
        'bytes': -10,
        'updatedAt': 123456,
      })!;
      expect(usage.period, '2026-12');
      expect(usage.bytes, 0);
      expect(
        usage.updatedAt,
        DateTime.fromMillisecondsSinceEpoch(123456, isUtc: true),
      );
      final usageNoDate = CloudUsage.fromJson(<String, dynamic>{
        'period': '2026-12',
        'bytes': 42,
      })!;
      expect(usageNoDate.bytes, 42);
      expect(
        usageNoDate.updatedAt,
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      );
      expect(usage.toJson()['period'], '2026-12');

      expect(CloudReceipt.fromJson('bad'), isNull);
      expect(CloudReceipt.fromJson(<String, dynamic>{'id': ''}), isNull);
      expect(
        CloudReceipt.fromJson(<String, dynamic>{'id': 'r1', 'period': ''}),
        isNull,
      );
      expect(
        CloudReceipt.fromJson(<String, dynamic>{
          'id': 'r1',
          'period': '2026-12',
        }),
        isNull,
      );
      final receipt = CloudReceipt.fromJson(<String, dynamic>{
        'id': ' r1 ',
        'at': 1000,
        'peerId': ' peer ',
        'bytes': -3,
        'route': '',
        'period': '2026-12',
      })!;
      expect(receipt.id, 'r1');
      expect(receipt.peerId, 'peer');
      expect(receipt.bytes, 0);
      expect(receipt.route, 'cloud');
      expect(receipt.period, '2026-12');
      expect(
        receipt.at,
        DateTime.fromMillisecondsSinceEpoch(1000, isUtc: true),
      );
      final receipt2 = CloudReceipt.fromJson(<String, dynamic>{
        'id': 'r2',
        'at': 2000,
        'bytes': 5,
        'route': 'lan',
        'period': '2026-12',
      })!;
      expect(receipt2.route, 'lan');
      expect(receipt2.peerId, '');
      expect(receipt.toJson()['id'], 'r1');

      const settings = CloudModeSettings(
        enabled: true,
        consentAccepted: true,
        mobileDataAllowed: true,
        roamingAllowed: false,
        wifiOnly: false,
        monthlyLimitMb: 1,
        killSwitch: false,
      );
      final status = CloudModeStatus(
        enabled: true,
        state: CloudModeState.active,
        settings: settings,
        usageBytes: 512 * 1024,
        usagePeriod: '2026-12',
        activeRoute: CloudRoute.cloud,
        tunnelRunning: true,
        connectedPeerIds: const <String>{'p1', 'p2'},
        pausedForPowerSave: false,
        networkType: CloudNetworkType.wifi,
        reason: 'ok',
      );
      expect(status.usageMb, 0);
      expect(status.remainingBytes, 512 * 1024);
      expect(status.needsConsent, isFalse);
      expect(status.isActive, isTrue);
      expect(status.toString(), contains('reason: ok'));
      final over = CloudModeStatus(
        enabled: true,
        state: CloudModeState.limitReached,
        settings: settings,
        usageBytes: 2 * 1024 * 1024,
        usagePeriod: '2026-12',
        activeRoute: CloudRoute.none,
        tunnelRunning: false,
        connectedPeerIds: const <String>{},
        pausedForPowerSave: false,
        networkType: CloudNetworkType.wifi,
      );
      expect(over.remainingBytes, 0);
      expect(over.needsConsent, isFalse);
      expect(over.toString(), isNot(contains('reason:')));
      const unlimited = CloudModeSettings(
        enabled: false,
        consentAccepted: false,
        mobileDataAllowed: false,
        roamingAllowed: false,
        wifiOnly: false,
        monthlyLimitMb: 0,
        killSwitch: false,
      );
      final unlimitedStatus = CloudModeStatus(
        enabled: false,
        state: CloudModeState.needsConsent,
        settings: unlimited,
        usageBytes: 0,
        usagePeriod: '2026-12',
        activeRoute: CloudRoute.none,
        tunnelRunning: false,
        connectedPeerIds: const <String>{},
        pausedForPowerSave: false,
        networkType: CloudNetworkType.unknown,
      );
      expect(unlimitedStatus.remainingBytes, isNull);
      expect(unlimitedStatus.needsConsent, isTrue);
    });

    test(
      'дефолтные провайдеры сети/питания, relay URL из KV и localDeviceId',
      () async {
        final h = await _CloudHarness.create(
          provideNetworkInfo: false,
          providePowerInfo: false,
          provideLanProvider: false,
          relayUrlOverride: null,
          useLocalDeviceId: false,
        );
        try {
          await h.db.setKv(KvKeys.relayUrl, 'wss://relay-kv.example.com/ws');
          await h.service.acceptConsent();
          final status = await h.service.enable();
          expect(status.state, CloudModeState.active);
          expect(h.tunnel.url, 'wss://relay-kv.example.com/ws');
          expect(status.networkType, CloudNetworkType.unknown);
          final peer = await h.addPeer('default-peer');
          final token = await h.tunnel.tokenProvider!.call(peer.deviceId);
          expect(token, isNotNull);
          expect(token, isNotEmpty);
        } finally {
          await h.dispose();
        }
      },
    );

    test('сохранённые usage, lastError и квитанции (map/list/битые)', () async {
      final h = await _CloudHarness.create(maxReceipts: 2);
      final hList = await _CloudHarness.create(maxReceipts: 5);
      final hBadShape = await _CloudHarness.create();
      final hCorrupt = await _CloudHarness.create();
      try {
        await h.db.setKv(KvKeys.cloudLastError, 'сохранённая ошибка');
        await h.db.setKv(
          KvKeys.cloudUsage,
          jsonEncode(<String, dynamic>{
            'period': '2026-12',
            'bytes': 1500000,
            'updatedAt': 123,
          }),
        );
        Map<String, dynamic> rawReceipt(String id) => <String, dynamic>{
          'id': id,
          'at': 1000,
          'peerId': 'peer-$id',
          'bytes': 10,
          'route': 'cloud',
          'period': '2026-12',
        };
        await h.db.setKv(
          KvKeys.cloudReceipts,
          jsonEncode(<String, dynamic>{
            'version': 1,
            'receipts': <dynamic>[
              rawReceipt('r1'),
              'bad',
              rawReceipt('r2'),
              rawReceipt('r3'),
            ],
          }),
        );
        final usage = await h.service.loadUsage();
        expect(usage.bytes, 1500000);
        expect(usage.period, '2026-12');
        final status = await h.service.refreshNow();
        expect(status.state, CloudModeState.disabled);
        expect(status.lastError, 'сохранённая ошибка');
        final receipts = await h.service.loadReceipts();
        expect(receipts.map((r) => r.id), <String>['r2', 'r3']);

        await hList.db.setKv(
          KvKeys.cloudReceipts,
          jsonEncode(<dynamic>[rawReceipt('l1'), rawReceipt('l2')]),
        );
        final listReceipts = await hList.service.loadReceipts();
        expect(listReceipts.map((r) => r.id), <String>['l1', 'l2']);

        await hBadShape.db.setKv(
          KvKeys.cloudReceipts,
          jsonEncode(<String, dynamic>{'receipts': 'bad'}),
        );
        expect(await hBadShape.service.loadReceipts(), isEmpty);

        await hCorrupt.db.setKv(KvKeys.cloudReceipts, 'not-json');
        expect(await hCorrupt.service.loadReceipts(), isEmpty);
      } finally {
        await h.dispose();
        await hList.dispose();
        await hBadShape.dispose();
        await hCorrupt.dispose();
      }
    });

    test(
      'reconcile: kill switch, disabled с туннелем, согласие, лимит, toggle',
      () async {
        final h = await _CloudHarness.create();
        try {
          await h.db.setKv(KvKeys.cloudEnabled, 'true');
          final needsConsent = await h.service.refreshNow();
          expect(needsConsent.state, CloudModeState.needsConsent);
          expect(h.tunnel.isRunning, isFalse);

          final consented = await h.service.acceptConsent();
          expect(consented.state, CloudModeState.active);
          expect(h.tunnel.isRunning, isTrue);

          await h.db.setKv(KvKeys.cloudKillSwitch, 'true');
          final killed = await h.service.refreshNow();
          expect(killed.state, CloudModeState.killSwitch);
          expect(killed.lastError, contains('Kill switch'));
          expect(h.tunnel.isRunning, isFalse);

          await h.service.resetKillSwitch();
          await h.service.enable();
          expect(h.tunnel.isRunning, isTrue);
          await h.db.setKv(KvKeys.cloudEnabled, 'false');
          final disabled = await h.service.refreshNow();
          expect(disabled.state, CloudModeState.disabled);
          expect(h.tunnel.isRunning, isFalse);

          await h.service.setMonthlyLimitMb(1);
          final active = await h.service.enable();
          expect(active.state, CloudModeState.active);
          await h.service.recordTraffic(
            peerId: 'limit-peer',
            bytes: 1024 * 1024,
          );
          final limit = await h.service.refreshNow();
          expect(limit.state, CloudModeState.limitReached);
          expect(limit.reason, contains('лимит'));

          await h.service.setMonthlyLimitMb(0);
          final toggledOff = await h.service.toggle();
          expect(toggledOff.state, CloudModeState.disabled);
          final toggledOn = await h.service.toggle();
          expect(toggledOn.state, CloudModeState.active);
          final handled = await h.service.handleNetworkChange();
          expect(handled.state, CloudModeState.active);
        } finally {
          await h.dispose();
        }
      },
    );

    test('reconcile: пустой/некорректный relay URL и смена URL', () async {
      final empty = await _CloudHarness.create(relayUrlOverride: '');
      final invalid = await _CloudHarness.create(
        relayUrlOverride: 'http://relay.example.com/ws',
      );
      final dynamicUrl = await _CloudHarness.create(relayUrlOverride: null);
      try {
        await empty.service.acceptConsent();
        final emptyStatus = await empty.service.enable();
        expect(emptyStatus.state, CloudModeState.error);
        expect(emptyStatus.reason, contains('Не задан URL relay'));

        await invalid.service.acceptConsent();
        final invalidStatus = await invalid.service.enable();
        expect(invalidStatus.state, CloudModeState.error);
        expect(invalidStatus.reason, contains('Некорректный URL relay'));

        await dynamicUrl.db.setKv(
          KvKeys.relayUrl,
          'wss://relay-one.example.com/ws',
        );
        await dynamicUrl.service.acceptConsent();
        final first = await dynamicUrl.service.enable();
        expect(first.state, CloudModeState.active);
        expect(dynamicUrl.tunnel.url, 'wss://relay-one.example.com/ws');
        await dynamicUrl.db.setKv(
          KvKeys.relayUrl,
          'wss://relay-two.example.com/ws',
        );
        final second = await dynamicUrl.service.refreshNow();
        expect(second.state, CloudModeState.active);
        expect(dynamicUrl.tunnel.url, 'wss://relay-two.example.com/ws');
        expect(dynamicUrl.tunnel.stopCalls, 1);
        expect(dynamicUrl.tunnel.startCalls, 2);
      } finally {
        await empty.dispose();
        await invalid.dispose();
        await dynamicUrl.dispose();
      }
    });

    test('таймер мониторинга, события туннеля, registry и flushTraffic по таймеру', () async {
      final timerHarness = await _CloudHarness.create(
        monitorInterval: const Duration(milliseconds: 25),
      );
      try {
        await timerHarness.service.acceptConsent();
        await timerHarness.service.enable();
        await _waitUntilCondition(
          () => timerHarness.tunnel.keepAliveCalls > 0,
          timeout: const Duration(seconds: 3),
        );
        await timerHarness.service.refreshNow();
      } finally {
        await timerHarness.dispose();
      }

      final h = await _CloudHarness.create();
      try {
        final peerA = await h.addPeer('A');
        await h.service.acceptConsent();
        await h.service.enable();
        expect(h.service.status.state, CloudModeState.active);
        final beforeConnected = h.service.status.lastConnectedAt;

        // Событие статуса туннеля: connectedPeerIds непуст и running изменился.
        h.clock.now = h.clock.now.add(const Duration(minutes: 1));
        h.tunnel.setConnected(<String>[peerA.deviceId]);
        h.tunnel.running = false;
        h.tunnel.emit();
        await _waitUntilCondition(
          () => h.service.status.tunnelRunning == false,
        );
        expect(h.service.status.lastConnectedAt, isNot(beforeConnected));
        h.tunnel.running = true;
        h.tunnel.emit();
        await _waitUntilCondition(() => h.service.status.tunnelRunning == true);

        // Трафик туннеля сбрасывается по таймеру 300 мс.
        h.tunnel.onTraffic!.call(peerA.deviceId, 777);
        await _waitUntilCondition(
          () => h.service.cachedUsage.bytes >= 777,
          timeout: const Duration(seconds: 3),
        );
        expect(h.service.cachedReceipts.any((r) => r.bytes == 777), isTrue);

        // Отзыв: disconnectPeer + presence-событие revoked (строка 590).
        final peerB = await h.addPeer('B');
        await h.registry.revokeDevice(peerB.deviceId);
        await _waitUntilCondition(
          () => h.tunnel.disconnectedPeers.contains(peerB.deviceId),
        );
        await h.registry.updatePresence(
          peerB.deviceId,
          DeviceRoute.lan,
          online: true,
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(h.tunnel.allowedPeerFilter!(peerB.deviceId), isFalse);

        // Добавление нового устройства -> added-событие и refreshNow туннеля.
        final refreshBefore = h.tunnel.refreshCalls;
        final peerC = await h.addPeer('C');
        await _waitUntilCondition(
          () => h.tunnel.refreshCalls > refreshBefore,
          timeout: const Duration(seconds: 3),
        );
        expect(peerC.deviceId, isNotEmpty);
      } finally {
        await h.dispose();
      }
    });

    test(
      'журнал ограничен 200, maxReceipts и запись трафика в другом месяце',
      () async {
        final h = await _CloudHarness.create(
          monitorInterval: Duration.zero,
          maxReceipts: 2,
        );
        try {
          for (var i = 0; i < 205; i++) {
            await h.service.setMobileDataAllowed(i.isEven);
          }
          expect(h.service.connectionLog, hasLength(200));
          expect(h.service.connectionLog.last, contains('мобильные данные'));

          await h.service.acceptConsent();
          await h.service.enable();
          await h.service.recordTraffic(peerId: 'p1', bytes: 10);
          await h.service.recordTraffic(peerId: 'p2', bytes: 20);
          final third = await h.service.recordTraffic(peerId: 'p3', bytes: 30);
          expect(third.usageBytes, 60);
          expect(h.service.cachedReceipts, hasLength(2));
          expect(h.service.cachedReceipts.map((r) => r.peerId), <String>[
            'p2',
            'p3',
          ]);
          final otherMonth = await h.service.recordTraffic(
            peerId: 'p4',
            bytes: 5,
            at: DateTime.utc(2027, 1, 10),
          );
          expect(otherMonth.usageBytes, 65);
          expect(otherMonth.usagePeriod, '2026-12');
          expect(h.service.cachedReceipts.last.peerId, 'p4');
          await h.service.recordTraffic(peerId: 'zero', bytes: 0);
          expect(h.service.cachedUsage.bytes, 65);
        } finally {
          await h.dispose();
        }
      },
    );

    test('ошибка внутри _serialize пробрасывается вызывающему', () async {
      final h = await _CloudHarness.create();
      try {
        h.tunnel.failStatusStream = true;
        await expectLater(h.service.acceptConsent(), throwsA(anything));
      } finally {
        h.tunnel.failStatusStream = false;
        await h.service.dispose();
        await h.tunnel.dispose();
        await h.registry.dispose();
        await h.db.close();
      }
    });
  });
}
