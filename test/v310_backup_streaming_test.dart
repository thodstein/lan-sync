import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/backup/backup_target.dart';
import 'package:lan_sync/core/backup/targets/backup_target_adapter.dart';
import 'package:lan_sync/core/backup/targets/sftp_target.dart';

const String _fingerprint =
    'SHA256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU';
const String _backupName = 'lan-sync-backup-20261229-100000.lsyncbackup';

Uint8List _patternChunk(int offset, int length) {
  final chunk = Uint8List(length);
  for (var i = 0; i < length; i++) {
    chunk[i] = ((offset + i) * 13 + 5) & 0xFF;
  }
  return chunk;
}

Uint8List _patternBytes(int length) {
  final data = Uint8List(length);
  for (var i = 0; i < length; i++) {
    data[i] = (i * 13 + 5) & 0xFF;
  }
  return data;
}

Stream<List<int>> _patternStream(
  int length, {
  int chunkSize = 1024 * 1024,
}) async* {
  var offset = 0;
  while (offset < length) {
    final remaining = length - offset;
    final size = remaining < chunkSize ? remaining : chunkSize;
    yield _patternChunk(offset, size);
    offset += size;
  }
}

final class _DigestValueSink implements Sink<crypto.Digest> {
  crypto.Digest? value;

  @override
  void add(crypto.Digest data) {
    value = data;
  }

  @override
  void close() {}
}

Future<String> _patternSha256(int length) async {
  final output = _DigestValueSink();
  final input = crypto.sha256.startChunkedConversion(output);
  var offset = 0;
  while (offset < length) {
    final remaining = length - offset;
    final size = remaining < 1024 * 1024 ? remaining : 1024 * 1024;
    input.add(_patternChunk(offset, size));
    offset += size;
  }
  input.close();
  return output.value.toString();
}

class _StreamServer {
  final Set<String> directories = <String>{''};
  final Map<String, Uint8List> files = <String, Uint8List>{};
  final Set<String> symlinks = <String>{};
  final List<String> operations = <String>[];
  final List<({String path, int offset})> openedWrites =
      <({String path, int offset})>[];
  final List<int> writeChunks = <int>[];
  int connectCalls = 0;
  int maxWriteChunk = 0;
  int maxReadChunk = 0;
  int openReadCalls = 0;
  int totalWrittenBytes = 0;
  int totalReadBytes = 0;

  SftpFailure? writeFailure;
  int? failWriteAfterBytes;
  int? failReadAfterBytes;
  SftpFailure? readFailure;
  SftpFailure? renameFailure;
  String? sha256Override;
  int? reportedSizeOverride;

  static String parentOf(String path) {
    final index = path.lastIndexOf('/');
    return index < 0 ? '' : path.substring(0, index);
  }

  static String baseName(String path) {
    final index = path.lastIndexOf('/');
    return index < 0 ? path : path.substring(index + 1);
  }

  void seedDir(String path) {
    final pending = <String>[];
    var current = path;
    while (current.isNotEmpty) {
      pending.add(current);
      current = parentOf(current);
    }
    directories.add('');
    directories.addAll(pending);
  }

  void seedFile(String path, List<int> data, {bool symlink = false}) {
    final parent = parentOf(path);
    if (parent.isNotEmpty) {
      seedDir(parent);
    }
    if (symlink) {
      symlinks.add(path);
    } else {
      files[path] = Uint8List.fromList(data);
    }
  }

  void _appendAt(String path, Uint8List data, int offset) {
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
    totalWrittenBytes += data.length;
  }
}

class _StreamWriteHandle implements SftpWriteHandle {
  _StreamWriteHandle(this._server, this._path, this._position);

  final _StreamServer _server;
  final String _path;
  int _position;
  int _writtenInHandle = 0;
  bool _closed = false;

  @override
  Future<void> write(List<int> bytes) async {
    if (_closed) {
      throw const SftpFailure(
        SftpFailureKind.protocol,
        'Попытка записи в закрытый файл',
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
          _server._appendAt(_path, prefix, _position);
          _position += prefix.length;
          _writtenInHandle += prefix.length;
          throw failure;
        }
      }
    }
    _server._appendAt(_path, data, _position);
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

class _StreamSession implements SftpSession, SftpStreamingSession {
  _StreamSession(this.server, this.settings);

  final _StreamServer server;
  final SftpConnectionSettings settings;
  bool connected = false;
  bool closed = false;

  @override
  Future<void> connect() async {
    server.connectCalls++;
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
    if (server.symlinks.contains(path)) {
      return const SftpPathInfo(SftpPathType.other);
    }
    return const SftpPathInfo(SftpPathType.missing);
  }

  @override
  Future<List<SftpDirectoryEntry>> listDirectory(String path) async {
    server.operations.add('list:$path');
    if (!server.directories.contains(path)) {
      throw const SftpFailure(
        SftpFailureKind.notFound,
        'Файл или папка не найдены на SFTP-сервере',
      );
    }
    final result = <SftpDirectoryEntry>[];
    for (final dir in server.directories) {
      if (dir.isNotEmpty &&
          dir != path &&
          _StreamServer.parentOf(dir) == path) {
        result.add(
          SftpDirectoryEntry(
            name: _StreamServer.baseName(dir),
            isDirectory: true,
          ),
        );
      }
    }
    for (final entry in server.files.entries) {
      if (_StreamServer.parentOf(entry.key) == path) {
        result.add(
          SftpDirectoryEntry(
            name: _StreamServer.baseName(entry.key),
            isDirectory: false,
            size: entry.value.length,
          ),
        );
      }
    }
    return result;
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
      if (server.files.containsKey(current) ||
          server.symlinks.contains(current)) {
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
      server._appendAt(path, bytes, offset);
    }
    if (bytes.length > server.maxWriteChunk) {
      server.maxWriteChunk = bytes.length;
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
    if (!server.directories.contains(_StreamServer.parentOf(path))) {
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
    return _StreamWriteHandle(server, path, offset);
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
  }

  @override
  Stream<List<int>> openReadStream(
    String path, {
    required int maxBytes,
  }) async* {
    server.openReadCalls++;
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
      final end = math.min(start + chunkSize, data.length);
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
              final partial = Uint8List.sublistView(
                data,
                start,
                start + allowed,
              );
              if (partial.length > server.maxReadChunk) {
                server.maxReadChunk = partial.length;
              }
              server.totalReadBytes += partial.length;
              yield partial;
            }
            throw failure;
          }
        }
      }
      final chunk = Uint8List.sublistView(data, start, end);
      if (chunk.length > server.maxReadChunk) {
        server.maxReadChunk = chunk.length;
      }
      server.totalReadBytes += chunk.length;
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
    final override = server.sha256Override;
    if (override != null) {
      return override;
    }
    return crypto.sha256.convert(data).toString();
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
    if (closed) {
      return;
    }
    closed = true;
    connected = false;
    server.operations.add('close');
  }
}

class _StreamFactory {
  _StreamFactory([_StreamServer? server]) : server = server ?? _StreamServer();

  final _StreamServer server;
  final List<_StreamSession> sessions = <_StreamSession>[];

  SftpSession create(SftpConnectionSettings settings) {
    final session = _StreamSession(server, settings);
    sessions.add(session);
    return session;
  }
}

BackupTargetConfig _sftpConfig() => const BackupTargetConfig(
  id: 'aaaaaaaaaaaaaaaa',
  kind: BackupTargetKind.sftp,
  name: 'NAS',
  endpoint: 'sftp://nas.example.com',
  remotePath: 'backups',
  username: 'alice',
  authType: BackupTargetAuthType.basic,
  hostKeyFingerprint: _fingerprint,
);

BackupTargetAdapterOptions _options(
  _StreamFactory factory, {
  int maxAttempts = 1,
  int maxDownloadBytes = 512 * 1024 * 1024,
  int maxUploadBytes = 512 * 1024 * 1024,
}) {
  return BackupTargetAdapterOptions(
    requestTimeout: const Duration(milliseconds: 300),
    responseTimeout: const Duration(milliseconds: 300),
    maxAttempts: maxAttempts,
    baseRetryDelay: Duration.zero,
    maxRetryDelay: Duration.zero,
    maxDownloadBytes: maxDownloadBytes,
    maxUploadBytes: maxUploadBytes,
    clock: () => DateTime.utc(2026, 12, 29, 10),
    sleep: (_) async {},
    sftpSessionFactory: factory.create,
  );
}

SftpTarget _target(
  _StreamFactory factory, {
  int maxAttempts = 1,
  int maxDownloadBytes = 512 * 1024 * 1024,
  int maxUploadBytes = 512 * 1024 * 1024,
}) {
  return SftpTarget(
    config: _sftpConfig(),
    secrets: const BackupTargetSecrets(password: 'ssh-secret-pass'),
    options: _options(
      factory,
      maxAttempts: maxAttempts,
      maxDownloadBytes: maxDownloadBytes,
      maxUploadBytes: maxUploadBytes,
    ),
  );
}

class _MemoryAdapter implements BackupTargetAdapter {
  Uint8List uploaded = Uint8List(0);
  int uploadCalls = 0;
  int downloadCalls = 0;
  String? lastContentType;

  @override
  Future<BackupTargetProbeResult> probe() async =>
      const BackupTargetProbeResult(ok: true, message: 'ok');

  @override
  Future<List<RemoteBackupFile>> list() async => const <RemoteBackupFile>[];

  @override
  Future<RemoteBackupFile> upload({
    required String fileName,
    required Uint8List bytes,
    String? contentType,
  }) async {
    uploadCalls++;
    lastContentType = contentType;
    uploaded = Uint8List.fromList(bytes);
    return RemoteBackupFile(
      name: fileName,
      size: bytes.length,
      modifiedAt: DateTime.utc(2026, 12, 29),
    );
  }

  @override
  Future<Uint8List> download(String fileName) async {
    downloadCalls++;
    return Uint8List.fromList(uploaded);
  }

  @override
  Future<void> delete(String fileName) async {}

  @override
  Future<void> dispose() async {}
}

void main() {
  group('SFTP потоковая загрузка', () {
    test(
      '8 МиБ потоково: буфер ограничен, SHA-256 до rename, прогресс',
      () async {
        const length = 8 * 1024 * 1024;
        final factory = _StreamFactory();
        final target = _target(factory);
        final expectedSha = await _patternSha256(length);
        final progress = <({int sent, int total})>[];

        final result = await target.uploadStream(
          fileName: _backupName,
          bytes: _patternStream(length),
          length: length,
          contentType: 'application/octet-stream',
          onProgress: (sent, total) => progress.add((sent: sent, total: total)),
        );

        expect(result.name, _backupName);
        expect(result.size, length);
        expect(result.modifiedAt, DateTime.utc(2026, 12, 29, 10));

        final server = factory.server;
        final finalData = server.files['backups/$_backupName'];
        expect(finalData, isNotNull);
        expect(finalData!.length, length);
        expect(crypto.sha256.convert(finalData).toString(), expectedSha);
        expect(
          server.files.keys.where((key) => key.contains('.part')),
          isEmpty,
        );
        // Буфер записи ограничен 256 КиБ, а не размером файла.
        expect(server.maxWriteChunk, lessThanOrEqualTo(256 * 1024));
        expect(server.writeChunks.length, greaterThanOrEqualTo(32));
        expect(server.openedWrites, hasLength(1));
        expect(server.openedWrites.single.offset, 0);
        expect(server.openedWrites.single.path, 'backups/.$_backupName.part');

        final openIndex = server.operations.indexOf(
          'open-write:backups/.$_backupName.part@0',
        );
        final shaIndex = server.operations.indexWhere(
          (op) => op.startsWith('sha256:') && op.contains('.part'),
        );
        final renameIndex = server.operations.indexOf(
          'rename:backups/.$_backupName.part->backups/$_backupName',
        );
        expect(openIndex, greaterThanOrEqualTo(0));
        expect(shaIndex, greaterThan(openIndex));
        expect(renameIndex, greaterThan(shaIndex));

        expect(progress, isNotEmpty);
        expect(progress.last.sent, length);
        expect(progress.last.total, length);
        expect(
          progress.any((entry) => entry.sent > 0 && entry.sent < length),
          isTrue,
        );
        var previous = 0;
        for (final entry in progress) {
          expect(entry.total, length);
          expect(entry.sent, greaterThanOrEqualTo(previous));
          expect(entry.sent - previous, lessThanOrEqualTo(256 * 1024));
          previous = entry.sent;
        }
        await target.dispose();
      },
    );

    test(
      'обрыв сети сохраняет .part, повторная загрузка докачивает с offset',
      () async {
        const length = 8 * 1024 * 1024;
        const failAfter = 3 * 1024 * 1024;
        final factory = _StreamFactory();
        final server = factory.server;
        server.writeFailure = const SftpFailure(
          SftpFailureKind.network,
          'Сеть недоступна',
        );
        server.failWriteAfterBytes = failAfter;
        final expectedSha = await _patternSha256(length);
        final first = _target(factory);

        await expectLater(
          first.uploadStream(
            fileName: _backupName,
            bytes: _patternStream(length),
            length: length,
          ),
          throwsA(
            isA<BackupTargetException>().having(
              (error) => error.kind,
              'kind',
              BackupTargetErrorKind.network,
            ),
          ),
        );
        await first.dispose();

        final tempPath = 'backups/.$_backupName.part';
        expect(server.files[tempPath], isNotNull);
        expect(server.files[tempPath]!.length, failAfter);
        expect(server.files.containsKey('backups/$_backupName'), isFalse);
        expect(server.openedWrites.first.offset, 0);

        server.writeFailure = null;
        server.failWriteAfterBytes = null;
        final progress = <({int sent, int total})>[];
        final second = _target(factory);
        final result = await second.uploadStream(
          fileName: _backupName,
          bytes: _patternStream(length),
          length: length,
          onProgress: (sent, total) => progress.add((sent: sent, total: total)),
        );
        await second.dispose();

        expect(result.size, length);
        expect(server.openedWrites, hasLength(2));
        expect(server.openedWrites.last.offset, failAfter);
        expect(server.operations, contains('open-write:$tempPath@$failAfter'));
        expect(
          server.operations.where((op) => op == 'open-write:$tempPath@0'),
          hasLength(1),
        );
        final finalData = server.files['backups/$_backupName'];
        expect(finalData, isNotNull);
        expect(finalData!.length, length);
        expect(crypto.sha256.convert(finalData).toString(), expectedSha);
        expect(server.files.containsKey(tempPath), isFalse);
        expect(progress.first.sent, failAfter);
        expect(progress.last.sent, length);
      },
    );

    test(
      'несовпадение SHA-256: temp удаляется, rename не вызывается',
      () async {
        const length = 1024 * 1024;
        final factory = _StreamFactory();
        final server = factory.server;
        server.sha256Override = '0' * 64;
        final target = _target(factory);

        await expectLater(
          target.uploadStream(
            fileName: _backupName,
            bytes: _patternStream(length),
            length: length,
          ),
          throwsA(
            isA<BackupTargetException>()
                .having(
                  (error) => error.kind,
                  'kind',
                  BackupTargetErrorKind.protocol,
                )
                .having(
                  (error) => error.message,
                  'message',
                  contains('Контрольная сумма'),
                ),
          ),
        );
        await target.dispose();

        final tempPath = 'backups/.$_backupName.part';
        expect(server.files.containsKey(tempPath), isFalse);
        expect(server.files.containsKey('backups/$_backupName'), isFalse);
        expect(
          server.operations.any((op) => op.startsWith('rename:')),
          isFalse,
        );
        expect(server.operations, contains('delete:$tempPath'));
      },
    );

    test('пустой файл и проверка заявленной длины потока', () async {
      final factory = _StreamFactory();
      final target = _target(factory);

      final empty = await target.uploadStream(
        fileName: _backupName,
        bytes: const Stream<List<int>>.empty(),
        length: 0,
      );
      expect(empty.size, 0);
      expect(factory.server.files['backups/$_backupName'], isEmpty);

      await expectLater(
        target.uploadStream(
          fileName: 'lan-sync-backup-20261229-100001.lsyncbackup',
          bytes: _patternStream(100),
          length: 200,
        ),
        throwsA(
          isA<BackupTargetException>().having(
            (error) => error.kind,
            'kind',
            BackupTargetErrorKind.protocol,
          ),
        ),
      );
      expect(
        factory.server.files.containsKey(
          'backups/lan-sync-backup-20261229-100001.lsyncbackup',
        ),
        isFalse,
      );
      await target.dispose();
    });
  });

  group('SFTP потоковое скачивание', () {
    test('8 МиБ в локальный файл потоково, без .part, с прогрессом', () async {
      const length = 8 * 1024 * 1024;
      final tempDir = await Directory.systemTemp.createTemp(
        'lansync_sftp_download_',
      );
      addTearDown(() => tempDir.delete(recursive: true));
      final data = _patternBytes(length);
      final factory = _StreamFactory();
      factory.server.seedFile('backups/$_backupName', data);
      final target = _target(factory);
      final localPath = '${tempDir.path}/downloaded.lsyncbackup';
      final progress = <({int received, int total})>[];

      await target.downloadToFile(
        _backupName,
        localPath,
        onProgress: (received, total) =>
            progress.add((received: received, total: total)),
      );
      await target.dispose();

      final file = File(localPath);
      expect(await file.exists(), isTrue);
      expect(await file.length(), length);
      expect(
        crypto.sha256.convert(await file.readAsBytes()).toString(),
        crypto.sha256.convert(data).toString(),
      );
      expect(await File('$localPath.part').exists(), isFalse);
      expect(factory.server.maxReadChunk, lessThanOrEqualTo(256 * 1024));
      expect(progress, isNotEmpty);
      expect(progress.last.received, length);
      expect(progress.last.total, length);
      expect(
        progress.any((entry) => entry.received > 0 && entry.received < length),
        isTrue,
      );
      expect(factory.server.openReadCalls, 1);
    });

    test('лимит размера по заявленному и фактическому размеру', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'lansync_sftp_limit_',
      );
      addTearDown(() => tempDir.delete(recursive: true));

      final reportedFactory = _StreamFactory();
      reportedFactory.server.seedFile(
        'backups/$_backupName',
        List<int>.filled(100, 1),
      );
      final reportedTarget = _target(reportedFactory, maxDownloadBytes: 50);
      final reportedPath = '${tempDir.path}/reported.lsyncbackup';
      await expectLater(
        reportedTarget.downloadToFile(_backupName, reportedPath),
        throwsA(
          isA<BackupTargetException>()
              .having(
                (error) => error.kind,
                'kind',
                BackupTargetErrorKind.protocol,
              )
              .having(
                (error) => error.message,
                'message',
                contains('превышает допустимый размер'),
              ),
        ),
      );
      expect(await File(reportedPath).exists(), isFalse);
      expect(await File('$reportedPath.part').exists(), isFalse);
      expect(reportedFactory.server.openReadCalls, 0);
      await reportedTarget.dispose();

      final actualFactory = _StreamFactory();
      actualFactory.server.seedFile(
        'backups/$_backupName',
        List<int>.filled(1000, 2),
      );
      actualFactory.server.reportedSizeOverride = 100;
      final actualTarget = _target(actualFactory, maxDownloadBytes: 200);
      final actualPath = '${tempDir.path}/actual.lsyncbackup';
      await expectLater(
        actualTarget.downloadToFile(_backupName, actualPath),
        throwsA(
          isA<BackupTargetException>()
              .having(
                (error) => error.kind,
                'kind',
                BackupTargetErrorKind.protocol,
              )
              .having(
                (error) => error.message,
                'message',
                contains('превышает допустимый размер'),
              ),
        ),
      );
      expect(await File(actualPath).exists(), isFalse);
      expect(await File('$actualPath.part').exists(), isFalse);
      await actualTarget.dispose();
    });

    test('запрет symlink и папки, ошибка notFound', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'lansync_sftp_reject_',
      );
      addTearDown(() => tempDir.delete(recursive: true));
      final factory = _StreamFactory();
      factory.server.seedFile('backups/$_backupName', const <int>[
        1,
      ], symlink: true);
      final target = _target(factory);
      final symlinkPath = '${tempDir.path}/symlink.lsyncbackup';
      await expectLater(
        target.downloadToFile(_backupName, symlinkPath),
        throwsA(
          isA<BackupTargetException>().having(
            (error) => error.kind,
            'kind',
            BackupTargetErrorKind.protocol,
          ),
        ),
      );
      expect(await File(symlinkPath).exists(), isFalse);

      const dirName = 'lan-sync-backup-20261229-100002.lsyncbackup';
      factory.server.seedDir('backups/$dirName');
      final dirPath = '${tempDir.path}/dir.lsyncbackup';
      await expectLater(
        target.downloadToFile(dirName, dirPath),
        throwsA(
          isA<BackupTargetException>().having(
            (error) => error.kind,
            'kind',
            BackupTargetErrorKind.protocol,
          ),
        ),
      );
      expect(await File(dirPath).exists(), isFalse);

      final missingPath = '${tempDir.path}/missing.lsyncbackup';
      await expectLater(
        target.downloadToFile(
          'lan-sync-backup-20261229-100003.lsyncbackup',
          missingPath,
        ),
        throwsA(
          isA<BackupTargetException>()
              .having(
                (error) => error.kind,
                'kind',
                BackupTargetErrorKind.notFound,
              )
              .having(
                (error) => error.message,
                'message',
                contains('не найдена'),
              ),
        ),
      );
      expect(await File(missingPath).exists(), isFalse);
      await target.dispose();
    });

    test(
      'обрыв сети сохраняет локальный .part и не оставляет финальный файл',
      () async {
        const length = 2 * 1024 * 1024;
        const failAfter = 1024 * 1024;
        final tempDir = await Directory.systemTemp.createTemp(
          'lansync_sftp_break_',
        );
        addTearDown(() => tempDir.delete(recursive: true));
        final factory = _StreamFactory();
        factory.server.seedFile('backups/$_backupName', _patternBytes(length));
        factory.server.readFailure = const SftpFailure(
          SftpFailureKind.network,
          'Сеть недоступна',
        );
        factory.server.failReadAfterBytes = failAfter;
        final target = _target(factory);
        final localPath = '${tempDir.path}/broken.lsyncbackup';

        await expectLater(
          target.downloadToFile(_backupName, localPath),
          throwsA(
            isA<BackupTargetException>().having(
              (error) => error.kind,
              'kind',
              BackupTargetErrorKind.network,
            ),
          ),
        );
        await target.dispose();

        expect(await File(localPath).exists(), isFalse);
        final part = File('$localPath.part');
        expect(await part.exists(), isTrue);
        expect(await part.length(), failAfter);
      },
    );
  });

  test(
    'вызов через базовый BackupTargetAdapter делегирует потоковому SFTP',
    () async {
      final factory = _StreamFactory();
      final BackupTargetAdapter adapter = _target(factory);
      const length = 512 * 1024;
      final result = await adapter.uploadStream(
        fileName: _backupName,
        bytes: _patternStream(length, chunkSize: 128 * 1024),
        length: length,
      );
      expect(result.size, length);
      expect(factory.server.openedWrites, hasLength(1));
      expect(factory.server.files['backups/$_backupName']?.length, length);
      expect(
        factory.server.operations.any((op) => op.startsWith('upload:')),
        isFalse,
      );
      await adapter.dispose();
    },
  );

  test(
    'адаптеры по умолчанию: uploadStream/downloadToFile через upload/download',
    () async {
      final adapter = _MemoryAdapter();
      final tempDir = await Directory.systemTemp.createTemp('lansync_adapter_');
      addTearDown(() => tempDir.delete(recursive: true));
      const length = 300 * 1024;
      final progress = <({int sent, int total})>[];
      await adapter.uploadStream(
        fileName: _backupName,
        bytes: _patternStream(length, chunkSize: 64 * 1024),
        length: length,
        contentType: 'application/json',
        onProgress: (sent, total) => progress.add((sent: sent, total: total)),
      );
      expect(adapter.uploadCalls, 1);
      expect(adapter.lastContentType, 'application/json');
      expect(adapter.uploaded.length, length);
      expect(
        crypto.sha256.convert(adapter.uploaded).toString(),
        await _patternSha256(length),
      );
      expect(progress.last.sent, length);
      expect(progress.last.total, length);

      final localPath = '${tempDir.path}/fallback.bin';
      final downloadProgress = <({int received, int total})>[];
      await adapter.downloadToFile(
        _backupName,
        localPath,
        onProgress: (received, total) =>
            downloadProgress.add((received: received, total: total)),
      );
      expect(adapter.downloadCalls, 1);
      expect(await File(localPath).length(), length);
      expect(downloadProgress.last.received, length);
      expect(downloadProgress.last.total, length);

      await expectLater(
        adapter.uploadStream(
          fileName: _backupName,
          bytes: _patternStream(10, chunkSize: 10),
          length: 20,
        ),
        throwsA(isA<BackupTargetException>()),
      );
    },
  );
}
