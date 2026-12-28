import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/models/enums.dart';
import 'package:lan_sync/core/models/file_models.dart';
import 'package:lan_sync/core/utils/clipboard_port.dart';
import 'package:lan_sync/network/discovery/discovery_service.dart';
import 'package:lan_sync/network/transport/peer_lookup.dart';
import 'package:lan_sync/network/transport/secure_connection.dart';
import 'package:lan_sync/network/transport/transport_client.dart';
import 'package:lan_sync/network/transport/transport_server.dart';
import 'package:lan_sync/sync/clipboard/lan_clipboard_service.dart';
import 'package:lan_sync/sync/engine/sync_engine.dart';
import 'package:lan_sync/sync/scanner/file_scanner.dart';
import 'package:path/path.dart' as p;

Future<int> _freePort() async {
  final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = socket.port;
  await socket.close();
  return port;
}

Future<void> _waitUntil(
  Future<bool> Function() condition, {
  Duration timeout = const Duration(seconds: 6),
}) async {
  final stopwatch = Stopwatch()..start();
  while (!await condition()) {
    if (stopwatch.elapsed > timeout) {
      fail('Условие не выполнилось за $timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

class _Harness {
  _Harness({
    required this.dbA,
    required this.dbB,
    required this.cryptoA,
    required this.cryptoB,
    required this.idB,
    required this.tempDir,
    required this.remoteRoot,
    required this.engineA,
    required this.engineB,
    required this.serverB,
    required this.dummyServerA,
    required this.clipboardB,
  });

  final AppDatabase dbA;
  final AppDatabase dbB;
  final CryptoService cryptoA;
  final CryptoService cryptoB;
  final DeviceIdentity idB;
  final Directory tempDir;
  final Directory remoteRoot;
  final SyncEngine engineA;
  final SyncEngine engineB;
  final TransportServer serverB;
  final TransportServer dummyServerA;
  final LanClipboardService clipboardB;

  SecureConnection get conn => engineA.activeConnection!;

  Future<void> addRemoteFile(String relativePath, String content) async {
    final file = File(
      p.joinAll(<String>[remoteRoot.path, ...relativePath.split('/')]),
    );
    await file.parent.create(recursive: true);
    final bytes = utf8.encode(content);
    await file.writeAsBytes(bytes, flush: true);
    await dbB.upsertIndexEntry(
      relativePath: relativePath,
      absolutePath: file.path,
      category: FileCategory.documents.name,
      size: bytes.length,
      modifiedAt: DateTime.utc(2026, 12, 1, 12),
      sha256: cryptoB.sha256Bytes(bytes),
      syncState: SyncFileState.synced.name,
    );
  }

  Future<void> close() async {
    for (final action in <Future<void> Function()>[
      engineA.dispose,
      engineB.dispose,
      serverB.dispose,
      dummyServerA.dispose,
      dbA.close,
      dbB.close,
    ]) {
      try {
        await action();
      } catch (_) {}
    }
    try {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    } catch (_) {}
  }
}

Future<_Harness> _createHarness() async {
  final tempDir = await Directory.systemTemp.createTemp('lansync_cov_rpc_');
  final remoteRoot = Directory(p.join(tempDir.path, 'remote_root'));
  await remoteRoot.create(recursive: true);
  final dbA = AppDatabase(NativeDatabase.memory());
  final dbB = AppDatabase(NativeDatabase.memory());
  final cryptoA = CryptoService(secretStore: InMemorySecretStore());
  final cryptoB = CryptoService(secretStore: InMemorySecretStore());
  final idA = await cryptoA.loadOrCreateIdentity();
  final idB = await cryptoB.loadOrCreateIdentity();
  final port = await _freePort();
  await dbB.setKv(KvKeys.rootFolderPath, remoteRoot.path);
  await dbB.setKv(KvKeys.clipboardAutoReceiveFiles, 'true');
  await dbA.upsertPairedDevice(
    name: 'RemotePC',
    platform: 'windows',
    publicKey: idB.ed25519PublicKeyBase64,
    lastIp: '127.0.0.1',
    port: port,
  );
  await dbB.upsertPairedDevice(
    name: 'LocalPC',
    platform: 'windows',
    publicKey: idA.ed25519PublicKeyBase64,
    lastIp: '127.0.0.1',
    port: port,
  );
  for (final category in FileCategory.values.where((c) => c.isFileCategory)) {
    await dbA.setCategoryRule(
      category,
      enabled: true,
      direction: SyncDirection.bidirectional.name,
    );
    await dbB.setCategoryRule(
      category,
      enabled: true,
      direction: SyncDirection.bidirectional.name,
    );
  }
  final scannerB = FileScanner(
    db: dbB,
    crypto: cryptoB,
    isAndroidOverride: false,
    isWindowsOverride: true,
    documentsDirProvider: () async => tempDir,
  );
  final discoveryA = DiscoveryService(
    db: dbA,
    crypto: cryptoA,
    localName: 'LocalPC',
    localPlatform: 'windows',
    port: await _freePort(),
  );
  final discoveryB = DiscoveryService(
    db: dbB,
    crypto: cryptoB,
    localName: 'RemotePC',
    localPlatform: 'windows',
    port: port,
  );
  final serverB = TransportServer(
    crypto: cryptoB,
    localName: 'RemotePC',
    localPlatform: 'windows',
    lookupPairedPeer: (deviceId) => lookupPairedPeer(dbB, deviceId),
    onPairChannel: (_) async {},
    port: port,
  );
  final dummyServerA = TransportServer(
    crypto: cryptoA,
    localName: 'LocalPC',
    localPlatform: 'windows',
    lookupPairedPeer: (deviceId) => lookupPairedPeer(dbA, deviceId),
    onPairChannel: (_) async {},
    port: await _freePort(),
  );
  final clientA = TransportClient(
    crypto: cryptoA,
    localName: 'LocalPC',
    localPlatform: 'windows',
    lookupPairedPeer: (deviceId) => lookupPairedPeer(dbA, deviceId),
  );
  final clientB = TransportClient(
    crypto: cryptoB,
    localName: 'RemotePC',
    localPlatform: 'windows',
    lookupPairedPeer: (deviceId) => lookupPairedPeer(dbB, deviceId),
  );
  final engineB = SyncEngine(
    db: dbB,
    crypto: cryptoB,
    scanner: scannerB,
    server: serverB,
    client: clientB,
    discovery: discoveryB,
    localName: 'RemotePC',
    localPlatform: 'windows',
    localIsPcOverride: true,
    clock: () => DateTime.utc(2026, 12, 29, 12),
  );
  final engineA = SyncEngine(
    db: dbA,
    crypto: cryptoA,
    scanner: FileScanner(
      db: dbA,
      crypto: cryptoA,
      isAndroidOverride: false,
      isWindowsOverride: true,
      documentsDirProvider: () async => tempDir,
    ),
    server: dummyServerA,
    client: clientA,
    discovery: discoveryA,
    localName: 'LocalPC',
    localPlatform: 'windows',
    localIsPcOverride: true,
    clock: () => DateTime.utc(2026, 12, 29, 12),
  );
  final clipboardB = LanClipboardService(
    db: dbB,
    clipboard: InMemoryClipboardPort(),
  );
  engineB.attachServices(clipboardService: clipboardB);
  final harness = _Harness(
    dbA: dbA,
    dbB: dbB,
    cryptoA: cryptoA,
    cryptoB: cryptoB,
    idB: idB,
    tempDir: tempDir,
    remoteRoot: remoteRoot,
    engineA: engineA,
    engineB: engineB,
    serverB: serverB,
    dummyServerA: dummyServerA,
    clipboardB: clipboardB,
  );
  await engineB.initialize();
  await serverB.start();
  await engineA.initialize();
  await engineA.ensureConnection(peerId: idB.deviceId);
  await _waitUntil(() async => engineB.activeConnection != null);
  return harness;
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  TestWidgetsFlutterBinding.ensureInitialized();

  test('RPC приёма: валидация upload/chat/clipboard и aborts', () async {
    final h = await _createHarness();
    try {
      final conn = h.conn;
      Future<Map<String, dynamic>> request(
        String method,
        Map<String, dynamic> params,
      ) async {
        return conn.request(method, params: params);
      }

      // remote_upload_begin: параметры, категория, папка, имя.
      var res = await request('remote_upload_begin', const {});
      expect(res['ok'], isFalse);
      expect(res['error'], 'Некорректные параметры загрузки');
      final validUpload = <String, dynamic>{
        'transferId': 'up-1',
        'sha256': 'a' * 64,
        'fileName': 'photo.jpg',
        'size': 10,
        'category': 'photos',
      };
      res = await request('remote_upload_begin', {
        ...validUpload,
        'category': 'passwords',
      });
      expect(res['ok'], isFalse);
      expect(res['error'], 'Недопустимая категория файла');
      res = await request('remote_upload_begin', {
        ...validUpload,
        'folder': '../evil',
      });
      expect(res['ok'], isFalse);
      expect(res['error'], 'Недопустимый путь целевой папки');
      res = await request('remote_upload_begin', {
        ...validUpload,
        'fileName': '..',
      });
      expect(res['ok'], isFalse);
      expect(res['error'], 'Недопустимое имя файла');

      // Категория отключена правилом.
      await h.dbB.setCategoryRule(FileCategory.photos, enabled: false);
      res = await request('remote_upload_begin', validUpload);
      expect(res['ok'], isFalse);
      expect('${res['error']}', contains('запрещён правилами'));
      await h.dbB.setCategoryRule(FileCategory.photos, enabled: true);

      // Лимит размера приёма.
      await h.dbB.setKv(KvKeys.maxReceiveFileSizeMb, '1');
      res = await request('remote_upload_begin', {
        ...validUpload,
        'size': 2 * 1024 * 1024,
      });
      expect(res['ok'], isFalse);
      expect('${res['error']}', contains('превышает лимит'));
      await h.dbB.setKv(KvKeys.maxReceiveFileSizeMb, '0');

      // Защищённая служебная папка.
      res = await request('remote_upload_begin', {
        ...validUpload,
        'folder': '.lansync_trash',
      });
      expect(res['ok'], isFalse);
      expect(res['error'], 'Недопустимый путь целевой папки');

      // Валидное начало + abort + finish для несуществующей загрузки.
      res = await request('remote_upload_begin', validUpload);
      expect(res['ok'], isTrue);
      res = await request('remote_upload_abort', {'transferId': 'up-1'});
      expect(res['ok'], isTrue);
      res = await request('remote_upload_finish', {'transferId': 'up-1'});
      expect(res['ok'], isFalse);
      expect(res['error'], 'Загрузка не найдена');

      // chat_attachment_begin/finish/abort.
      res = await request('chat_attachment_begin', const {});
      expect(res['ok'], isFalse);
      expect(res['error'], 'Некорректные параметры вложения');
      final validChat = <String, dynamic>{
        'transferId': 'chat-1',
        'messageId': 'msg-1',
        'fileName': 'a.bin',
        'sha256': 'b' * 64,
        'size': 0,
      };
      res = await request('chat_attachment_begin', {
        ...validChat,
        'size': 201 * 1024 * 1024,
      });
      expect(res['ok'], isFalse);
      expect(res['error'], 'Вложение больше 200 МБ отклонено');
      res = await request('chat_attachment_begin', validChat);
      expect(res['ok'], isTrue);
      res = await request('chat_attachment_abort', {'transferId': 'chat-1'});
      expect(res['ok'], isTrue);
      res = await request('chat_attachment_finish', {'transferId': 'chat-1'});
      expect(res['ok'], isFalse);
      expect(res['error'], 'Вложение не найдено');

      // clipboard_file_begin: все ветки валидации.
      final validClip = <String, dynamic>{
        'transferId': 'clip_1',
        'kind': 'image',
        'fileName': 'pic.png',
        'mime': '',
        'sha256': 'c' * 64,
        'size': 0,
      };
      res = await request('clipboard_file_begin', {
        ...validClip,
        'transferId': 'bad id!',
      });
      expect(res['error'], 'Некорректный идентификатор передачи');
      res = await request('clipboard_file_begin', {
        ...validClip,
        'kind': 'video',
      });
      expect(res['error'], 'Некорректный тип файла буфера обмена');
      for (final badName in <String>['', '.', '..', 'a/b', 'a\\b']) {
        res = await request('clipboard_file_begin', {
          ...validClip,
          'fileName': badName,
        });
        expect(res['error'], 'Недопустимое имя файла', reason: badName);
      }
      res = await request('clipboard_file_begin', {
        ...validClip,
        'sha256': 'xyz',
      });
      expect(res['error'], 'Некорректная контрольная сумма файла');
      res = await request('clipboard_file_begin', {...validClip, 'size': -1});
      expect(res['error'], 'Некорректный размер файла');
      res = await request('clipboard_file_begin', {
        ...validClip,
        'size': 17 * 1024 * 1024,
      });
      expect(res['error'], 'Изображение больше 16 МБ отклонено');
      res = await request('clipboard_file_begin', {
        ...validClip,
        'kind': 'file',
        'fileName': 'doc.pdf',
        'size': 101 * 1024 * 1024,
      });
      expect(res['error'], 'Файл больше 100 МБ отклонён');

      // Автоприём отключён.
      await h.clipboardB.setAutoReceiveFilesEnabled(false);
      res = await request('clipboard_file_begin', validClip);
      expect(res['error'], 'Приём файлов в буфер обмена отключён в настройках');
      await h.clipboardB.setAutoReceiveFilesEnabled(true);

      // Имя после санитизации (точки/пробелы) и параметры пакета.
      res = await request('clipboard_file_begin', {
        ...validClip,
        'fileName': ' . ',
      });
      expect(res['error'], 'Недопустимое имя файла');
      res = await request('clipboard_file_begin', {
        ...validClip,
        'batchId': 'bad batch!',
      });
      expect(res['error'], 'Некорректный идентификатор пакета файлов');
      res = await request('clipboard_file_begin', {
        ...validClip,
        'batchId': 'batch_1',
        'batchIndex': 2,
        'batchTotal': 2,
      });
      expect(res['error'], 'Некорректные параметры пакета файлов');

      res = await request('clipboard_file_begin', validClip);
      expect(res['ok'], isTrue);
      res = await request('clipboard_file_begin', validClip);
      expect(res['error'], 'Передача с таким идентификатором уже существует');
      res = await request('clipboard_file_abort', {'transferId': 'clip_1'});
      expect(res['ok'], isTrue);
      res = await request('clipboard_file_finish', {'transferId': 'clip_1'});
      expect(res['ok'], isFalse);
      expect(res['error'], 'Передача файла не найдена');
      res = await request('clipboard_file_abort', {'transferId': 'missing'});
      expect(res['ok'], isTrue);

      // Ветки RPC без подключённых сервисов на принимающей стороне.
      res = await request('file_pull_cancel', {'transferId': 'gone'});
      expect(res['cancelled'], isFalse);
      res = await request('vault_snapshot', const {});
      expect(res['initialized'], isFalse);
      res = await request('vault_apply', const {});
      expect(res['applied'], isFalse);
      res = await request('contacts_snapshot', const {});
      expect(res['records'], isEmpty);
      res = await request('contacts_apply', const {});
      expect(res['applied'], isFalse);
      res = await request('clipboard_push', const {});
      expect(res['ok'], isTrue);
      res = await request('chat_push', const {});
      expect(res['ok'], isFalse);
      for (final method in <String>[
        'chat_delete',
        'chat_read',
        'chat_react',
        'chat_presence',
        'chat_edit',
        'chat_typing',
        'chat_group_update',
        'chat_group_leave',
      ]) {
        res = await request(method, const {'peerId': 'p', 'messageId': 'm'});
        expect(res['ok'], isTrue, reason: method);
      }
      res = await request('chat_history_request', const {
        'peerId': 'p',
        'messageId': 'm',
      });
      expect(res['entries'], isEmpty);
      res = await request('chat_group_key_envelope', const {});
      expect(res['ok'], isFalse);
      for (final method in <String>[
        'chat_call_invite',
        'chat_call_accept',
        'chat_call_reject',
        'chat_call_end',
      ]) {
        res = await request(method, const {'callId': 'c1'});
        expect(res['ok'], isFalse, reason: method);
        expect(res['error'], 'unavailable', reason: method);
      }
      res = await request('device_status', const {});
      expect(res['ok'], isFalse);
      res = await request('device_find', const {});
      expect(res['ok'], isFalse);
      res = await request('notification_push', const {});
      expect(res['ok'], isTrue);
      res = await request('notification_reply', const {});
      expect(res['ok'], isFalse);
      expect(res['error'], 'Пустой ответ');
      res = await request('notification_reply', const {
        'replyKey': 'k',
        'text': 't',
      });
      expect(res['ok'], isFalse);
    } finally {
      await h.close();
    }
  });

  test('удалённые операции и офлайн-очередь с активным соединением', () async {
    final h = await _createHarness();
    try {
      // Ошибки удалённых операций пробрасываются как SyncException.
      await expectLater(
        h.engineA.createRemoteFolder(parentFolder: '', name: '..'),
        throwsA(isA<SyncException>()),
      );
      final missingEntry = RemoteFileEntry(
        relativePath: 'missing.txt',
        category: FileCategory.documents,
        size: 1,
        modifiedAt: DateTime.utc(2026),
        sha256: 'x',
      );
      await expectLater(
        h.engineA.renameRemoteEntry(entry: missingEntry, newName: 'new.txt'),
        throwsA(isA<SyncException>()),
      );
      await expectLater(
        h.engineA.renameRemoteFolder(path: 'no-such-folder', newName: 'x'),
        throwsA(isA<SyncException>()),
      );
      await expectLater(
        h.engineA.deleteRemoteEntry(missingEntry),
        throwsA(isA<SyncException>()),
      );
      await expectLater(
        h.engineA.deleteRemoteFolder(path: 'no-such-folder'),
        throwsA(isA<SyncException>()),
      );

      // mkdir: валидация пройдена, успешное выполнение удаляет строку очереди.
      final mkdirId = await h.engineA.enqueueRemoteOperation(
        type: 'mkdir',
        payload: const <String, dynamic>{'folder': '', 'name': 'qdir'},
      );
      expect(await h.engineA.processRemoteQueue(ignoreBackoff: true), 1);
      expect(
        (await h.dbA.getRemoteQueueEntries()).any((row) => row.id == mkdirId),
        isFalse,
      );
      expect(Directory(p.join(h.remoteRoot.path, 'qdir')).existsSync(), isTrue);

      // rename_folder и delete_folder.
      await h.engineA.enqueueRemoteOperation(
        type: 'rename_folder',
        payload: const <String, dynamic>{
          'relativePath': 'qdir',
          'newName': 'qdir2',
        },
      );
      expect(await h.engineA.processRemoteQueue(ignoreBackoff: true), 1);
      expect(
        Directory(p.join(h.remoteRoot.path, 'qdir2')).existsSync(),
        isTrue,
      );
      await h.engineA.enqueueRemoteOperation(
        type: 'delete_folder',
        payload: const <String, dynamic>{
          'relativePath': 'qdir2',
          'recursive': true,
        },
      );
      expect(await h.engineA.processRemoteQueue(ignoreBackoff: true), 1);
      expect(
        Directory(p.join(h.remoteRoot.path, 'qdir2')).existsSync(),
        isFalse,
      );

      // Листинг: сортировка по имени (asc по умолчанию), клампы и пропуск
      // повреждённых записей индекса.
      await h.dbB.upsertIndexEntry(
        relativePath: 'bad-empty-sha.txt',
        absolutePath: p.join(h.remoteRoot.path, 'bad-empty-sha.txt'),
        category: FileCategory.documents.name,
        size: 1,
        modifiedAt: DateTime.utc(2026),
        sha256: '',
        syncState: SyncFileState.synced.name,
      );
      final byName = await h.engineA.browseRemoteDirectory(
        sort: RemoteSortField.name,
        offset: -5,
        limit: 999,
        folder: r'\docs',
      );
      expect(byName.order, RemoteSortOrder.asc);
      expect(byName.offset, 0);
      expect(byName.limit, 200);
      expect(
        byName.entries.any((e) => e.relativePath == 'bad-empty-sha.txt'),
        isFalse,
      );

      // rename/delete файла.
      await h.addRemoteFile('qfile.txt', 'hello');
      final flat = await h.engineA.browseRemoteFiles(query: 'qfile');
      expect(flat.any((e) => e.relativePath == 'qfile.txt'), isTrue);
      await h.engineA.enqueueRemoteOperation(
        type: 'rename',
        payload: <String, dynamic>{
          'relativePath': 'qfile.txt',
          'category': 'documents',
          'size': 5,
          'modifiedAt': DateTime.utc(2026).millisecondsSinceEpoch,
          'sha256': h.cryptoB.sha256Bytes(utf8.encode('hello')),
          'newName': 'qfile2.txt',
        },
      );
      expect(await h.engineA.processRemoteQueue(ignoreBackoff: true), 1);
      expect(
        File(p.join(h.remoteRoot.path, 'qfile2.txt')).existsSync(),
        isTrue,
      );
      await h.engineA.enqueueRemoteOperation(
        type: 'delete',
        payload: <String, dynamic>{
          'relativePath': 'qfile2.txt',
          'category': 'documents',
          'size': 5,
          'modifiedAt': DateTime.utc(2026).millisecondsSinceEpoch,
          'sha256': h.cryptoB.sha256Bytes(utf8.encode('hello')),
        },
      );
      expect(await h.engineA.processRemoteQueue(ignoreBackoff: true), 1);
      expect(
        File(p.join(h.remoteRoot.path, 'qfile2.txt')).existsSync(),
        isFalse,
      );

      // upload несуществующего локального файла — постоянная ошибка (failed).
      final uploadId = await h.engineA.enqueueRemoteOperation(
        type: 'upload',
        payload: <String, dynamic>{
          'localPath': p.join(h.remoteRoot.path, 'nope.txt'),
          'folder': 'docs',
        },
      );
      expect(await h.engineA.processRemoteQueue(ignoreBackoff: true), 0);
      final failed = (await h.dbA.getRemoteQueueEntries()).firstWhere(
        (row) => row.id == uploadId,
      );
      expect(failed.status, 'failed');
      expect(failed.error, contains('Файл не найден'));

      // upload в защищённую/недопустимую папку отклоняется на RPC.
      final blocked = await h.conn.request(
        'remote_mkdir',
        params: const <String, dynamic>{'folder': '', 'name': '..'},
      );
      expect(blocked['ok'], isFalse);
    } finally {
      await h.close();
    }
  });
}
