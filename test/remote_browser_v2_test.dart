import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/models/enums.dart';
import 'package:lan_sync/core/models/file_models.dart';
import 'package:lan_sync/network/discovery/discovery_service.dart';
import 'package:lan_sync/network/transport/peer_lookup.dart';
import 'package:lan_sync/network/transport/transport_client.dart';
import 'package:lan_sync/network/transport/transport_server.dart';
import 'package:lan_sync/sync/scanner/file_scanner.dart';
import 'package:lan_sync/ui/dashboard/remote_browser_dialog.dart';
import 'package:lan_sync/ui/l10n_ui.dart';
import 'package:lan_sync/ui/providers.dart';
import 'package:lan_sync/ui/theme.dart';
import 'package:path/path.dart' as p;

import 'helpers/test_services.dart';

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

/// Loopback из двух полноценных SyncEngine: A — локальный ПК (клиент),
/// B — удалённое устройство (сервер с обработчиками remote_*).
class _RemoteHarness {
  _RemoteHarness({
    required this.dbA,
    required this.dbB,
    required this.cryptoA,
    required this.cryptoB,
    required this.idA,
    required this.idB,
    required this.port,
    required this.tempDir,
    required this.remoteRoot,
    required this.downloadsDir,
    required this.engineA,
    required this.engineB,
    required this.serverB,
    required this.dummyServerA,
    required this.clientB,
    required this.nowRef,
  });

  final AppDatabase dbA;
  final AppDatabase dbB;
  final CryptoService cryptoA;
  final CryptoService cryptoB;
  final DeviceIdentity idA;
  final DeviceIdentity idB;
  final int port;
  final Directory tempDir;
  final Directory remoteRoot;
  final Directory downloadsDir;
  final SyncEngine engineA;
  final SyncEngine engineB;
  final TransportServer serverB;
  final TransportServer dummyServerA;
  final TransportClient clientB;
  final DateTime Function() nowRef;

  Future<void> connect() async {
    await engineA.ensureConnection(peerId: idB.deviceId);
    await _waitUntil(() async => engineB.activeConnection != null);
  }

  Future<FileIndexEntry> addRemoteFile(
    String relativePath,
    String content, {
    FileCategory category = FileCategory.documents,
    DateTime? modifiedAt,
  }) async {
    final file = File(
      p.joinAll(<String>[remoteRoot.path, ...relativePath.split('/')]),
    );
    await file.parent.create(recursive: true);
    final bytes = utf8.encode(content);
    await file.writeAsBytes(bytes, flush: true);
    return dbB.upsertIndexEntry(
      relativePath: relativePath,
      absolutePath: file.path,
      category: category.name,
      size: bytes.length,
      modifiedAt: modifiedAt ?? DateTime.utc(2026, 12, 1, 12),
      sha256: cryptoB.sha256Bytes(bytes),
      syncState: SyncFileState.synced.name,
    );
  }

  Future<void> close() async {
    try {
      await engineA.dispose();
    } catch (_) {}
    try {
      await engineB.dispose();
    } catch (_) {}
    try {
      await serverB.dispose();
    } catch (_) {}
    try {
      await dummyServerA.dispose();
    } catch (_) {}
    try {
      await dbA.close();
    } catch (_) {}
    try {
      await dbB.close();
    } catch (_) {}
    try {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    } catch (_) {}
  }
}

Future<_RemoteHarness> _createHarness({
  DateTime Function()? clock,
  bool remoteQueueAuto = false,
  Future<Directory?> Function()? downloadsDirProvider,
}) async {
  final tempDir = await Directory.systemTemp.createTemp('lansync_remote_v2_');
  final remoteRoot = Directory(p.join(tempDir.path, 'remote_root'));
  await remoteRoot.create(recursive: true);
  final downloadsDir = Directory(p.join(tempDir.path, 'downloads'));
  await downloadsDir.create(recursive: true);
  final dbA = AppDatabase(NativeDatabase.memory());
  final dbB = AppDatabase(NativeDatabase.memory());
  final cryptoA = CryptoService(secretStore: InMemorySecretStore());
  final cryptoB = CryptoService(secretStore: InMemorySecretStore());
  final idA = await cryptoA.loadOrCreateIdentity();
  final idB = await cryptoB.loadOrCreateIdentity();
  final port = await _freePort();
  final now = clock ?? DateTime.now;
  await dbB.setKv(KvKeys.rootFolderPath, remoteRoot.path);
  await dbA.setKv(KvKeys.remoteQueueAuto, remoteQueueAuto ? 'true' : 'false');
  await dbB.setKv(KvKeys.remoteQueueAuto, 'false');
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
  final scannerA = FileScanner(
    db: dbA,
    crypto: cryptoA,
    isAndroidOverride: false,
    isWindowsOverride: true,
    documentsDirProvider: () async => tempDir,
  );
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
    clock: now,
  );
  final engineA = SyncEngine(
    db: dbA,
    crypto: cryptoA,
    scanner: scannerA,
    server: dummyServerA,
    client: clientA,
    discovery: discoveryA,
    localName: 'LocalPC',
    localPlatform: 'windows',
    localIsPcOverride: true,
    clock: now,
    downloadsDirProvider: downloadsDirProvider ?? () async => downloadsDir,
  );
  try {
    await engineB.initialize();
    await serverB.start();
    await engineA.initialize();
  } catch (error) {
    await engineA.dispose();
    await engineB.dispose();
    await serverB.dispose();
    await dummyServerA.dispose();
    await dbA.close();
    await dbB.close();
    await tempDir.delete(recursive: true);
    rethrow;
  }
  return _RemoteHarness(
    dbA: dbA,
    dbB: dbB,
    cryptoA: cryptoA,
    cryptoB: cryptoB,
    idA: idA,
    idB: idB,
    port: port,
    tempDir: tempDir,
    remoteRoot: remoteRoot,
    downloadsDir: downloadsDir,
    engineA: engineA,
    engineB: engineB,
    serverB: serverB,
    dummyServerA: dummyServerA,
    clientB: clientB,
    nowRef: now,
  );
}

List<String> _folderNames(Map<String, dynamic> response) {
  return (response['folders'] as List)
      .map((item) => '${(item as Map)['name']}')
      .toList(growable: false);
}

List<String> _entryNames(Map<String, dynamic> response) {
  return (response['entries'] as List)
      .map((item) => '${(item as Map)['relativePath']}')
      .toList(growable: false);
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Remote Browser 2.1: серверный список', () {
    test('пагинация, сортировка, поиск, категория и legacy-ответ', () async {
      final h = await _createHarness();
      try {
        await h.connect();
        await h.addRemoteFile(
          'alpha.txt',
          'a',
          modifiedAt: DateTime.utc(2026, 1, 1),
        );
        await h.addRemoteFile(
          'beta.bin',
          'b' * 30,
          modifiedAt: DateTime.utc(2026, 1, 3),
        );
        await h.addRemoteFile(
          'gamma.txt',
          'g' * 20,
          modifiedAt: DateTime.utc(2026, 1, 2),
        );
        await h.addRemoteFile(
          'docs/nested.txt',
          'n',
          modifiedAt: DateTime.utc(2026, 1, 4),
        );
        await h.addRemoteFile(
          'photos/pic.jpg',
          'img',
          category: FileCategory.photos,
          modifiedAt: DateTime.utc(2026, 1, 5),
        );
        final conn = h.engineA.activeConnection!;
        Future<Map<String, dynamic>> list(Map<String, dynamic> params) =>
            conn.request(
              'remote_list',
              params: <String, dynamic>{'folder': '', ...params},
            );

        final defaults = await list(const <String, dynamic>{});
        // Папки всегда идут перед файлами; modified DESC по умолчанию.
        expect(_folderNames(defaults), <String>['photos', 'docs']);
        expect(_entryNames(defaults), <String>[
          'beta.bin',
          'gamma.txt',
          'alpha.txt',
        ]);
        expect(defaults['folder'], '');
        expect(defaults['foldersTotal'], 2);
        expect(defaults['entriesTotal'], 3);
        expect(defaults['total'], 5);
        expect(defaults['hasMore'], isFalse);
        expect(defaults['nextCursor'], isNull);
        expect(defaults['limit'], 200);
        expect(defaults['sort'], 'modified');
        expect(defaults['order'], 'desc');

        // Комбинированная пагинация: папки + файлы.
        final page0 = await list(<String, dynamic>{'limit': 2, 'offset': 0});
        expect(_folderNames(page0), <String>['photos', 'docs']);
        expect(_entryNames(page0), isEmpty);
        expect(page0['hasMore'], isTrue);
        expect(page0['nextCursor'], 2);
        expect(page0['foldersTotal'], 2);
        expect(page0['entriesTotal'], 3);
        final page1 = await list(<String, dynamic>{'limit': 2, 'offset': 2});
        expect(_folderNames(page1), isEmpty);
        expect(_entryNames(page1), <String>['beta.bin', 'gamma.txt']);
        expect(page1['hasMore'], isTrue);
        expect(page1['nextCursor'], 4);
        final page2 = await list(<String, dynamic>{'limit': 2, 'offset': 4});
        expect(_entryNames(page2), <String>['alpha.txt']);
        expect(page2['hasMore'], isFalse);
        expect(page2['nextCursor'], isNull);
        final beyond = await list(<String, dynamic>{'limit': 2, 'offset': 99});
        expect((beyond['entries'] as List), isEmpty);
        expect((beyond['folders'] as List), isEmpty);
        expect(beyond['hasMore'], isFalse);
        expect(beyond['total'], 5);

        // Clamp лимита 1..200.
        final zeroLimit = await list(<String, dynamic>{'limit': 0});
        expect(zeroLimit['limit'], 1);
        expect(_folderNames(zeroLimit), <String>['photos']);
        final hugeLimit = await list(<String, dynamic>{'limit': 500});
        expect(hugeLimit['limit'], 200);

        // Сортировки name/size/modified + order asc/desc.
        final nameAsc = await list(<String, dynamic>{
          'sort': 'name',
          'order': 'asc',
        });
        expect(_folderNames(nameAsc), <String>['docs', 'photos']);
        expect(_entryNames(nameAsc), <String>[
          'alpha.txt',
          'beta.bin',
          'gamma.txt',
        ]);
        final nameDesc = await list(<String, dynamic>{
          'sort': 'name',
          'order': 'desc',
        });
        expect(_folderNames(nameDesc), <String>['photos', 'docs']);
        expect(_entryNames(nameDesc), <String>[
          'gamma.txt',
          'beta.bin',
          'alpha.txt',
        ]);
        final sizeAsc = await list(<String, dynamic>{
          'sort': 'size',
          'order': 'asc',
        });
        expect(_entryNames(sizeAsc), <String>[
          'alpha.txt',
          'gamma.txt',
          'beta.bin',
        ]);
        final sizeDesc = await list(<String, dynamic>{
          'sort': 'size',
          'order': 'desc',
        });
        expect(_entryNames(sizeDesc), <String>[
          'beta.bin',
          'gamma.txt',
          'alpha.txt',
        ]);
        final modifiedAsc = await list(<String, dynamic>{
          'sort': 'modified',
          'order': 'asc',
        });
        expect(_entryNames(modifiedAsc), <String>[
          'alpha.txt',
          'gamma.txt',
          'beta.bin',
        ]);

        // Поиск и категория.
        final search = await list(<String, dynamic>{'query': 'beta'});
        expect(_entryNames(search), <String>['beta.bin']);
        expect(_folderNames(search), isEmpty);
        expect(search['total'], 1);
        final category = await list(<String, dynamic>{'category': 'photos'});
        expect(_folderNames(category), <String>['photos']);
        expect(_entryNames(category), isEmpty);
        expect(category['total'], 1);
        final wrongCategory = await list(<String, dynamic>{
          'category': 'videos',
        });
        expect(_folderNames(wrongCategory), isEmpty);
        expect(_entryNames(wrongCategory), isEmpty);
        expect(wrongCategory['total'], 0);

        // Вложенная папка.
        final docs = await list(<String, dynamic>{'folder': 'docs'});
        expect(_entryNames(docs), <String>['docs/nested.txt']);

        // Path traversal в folder нормализуется и не выходит за корень.
        final traversal = await list(<String, dynamic>{'folder': '../..'});
        expect(traversal['folder'], '');
        expect(traversal['total'], 5);

        // Legacy-ответ без параметра folder.
        final legacy = await conn.request(
          'remote_list',
          params: <String, dynamic>{'query': ''},
        );
        expect(legacy.containsKey('folder'), isFalse);
        expect(legacy['total'], 5);
        expect((legacy['entries'] as List).length, 5);
        expect(
          (legacy['entries'] as List).first['relativePath'],
          'photos/pic.jpg',
        );

        // Клиентская обёртка browseRemoteDirectory.
        final wrapper = await h.engineA.browseRemoteDirectory(
          peerId: h.idB.deviceId,
          folder: '',
          sort: RemoteSortField.name,
          order: RemoteSortOrder.asc,
          offset: 0,
          limit: 2,
        );
        expect(wrapper.folders.map((f) => f.name).toList(), <String>[
          'docs',
          'photos',
        ]);
        expect(wrapper.entries, isEmpty);
        expect(wrapper.total, 5);
        expect(wrapper.foldersTotal, 2);
        expect(wrapper.entriesTotal, 3);
        expect(wrapper.hasMore, isTrue);
        expect(wrapper.nextCursor, 2);
        expect(wrapper.offset, 0);
        expect(wrapper.limit, 2);
        expect(wrapper.sort, RemoteSortField.name);
        expect(wrapper.order, RemoteSortOrder.asc);
      } finally {
        await h.close();
      }
    });
  });

  group('Remote Browser 2.1: пути, загрузка и папки', () {
    test(
      'загрузка в целевую папку, конфликт имён, правила и path traversal',
      () async {
        final h = await _createHarness();
        try {
          await h.connect();
          final source = File(p.join(h.tempDir.path, 'report.txt'));
          await source.writeAsString('v1', flush: true);
          final first = await h.engineA.uploadFileToRemote(
            localPath: source.path,
            peerId: h.idB.deviceId,
            category: FileCategory.documents,
            targetFolder: 'documents/2026',
          );
          expect(first, 'documents/2026/report.txt');
          final remoteFile = File(
            p.join(h.remoteRoot.path, 'documents', '2026', 'report.txt'),
          );
          expect(await remoteFile.exists(), isTrue);
          expect(await remoteFile.readAsString(), 'v1');
          final row = await h.dbB.findIndexEntry(
            'documents/2026/report.txt',
            FileCategory.documents.name,
          );
          expect(row, isNotNull);
          expect(p.equals(row!.absolutePath, remoteFile.path), isTrue);

          // Конфликт имён в целевой папке — уникальное имя конфликта.
          await source.writeAsString('v2-longer', flush: true);
          final second = await h.engineA.uploadFileToRemote(
            localPath: source.path,
            peerId: h.idB.deviceId,
            category: FileCategory.documents,
            targetFolder: 'documents/2026',
          );
          expect(second, isNot(first));
          expect(second, startsWith('documents/2026/'));
          expect(second, contains('.conflict_'));
          expect(await remoteFile.readAsString(), 'v1');
          final conflictFile = File(
            p.joinAll(<String>[h.remoteRoot.path, ...second.split('/')]),
          );
          expect(await conflictFile.readAsString(), 'v2-longer');
          expect(
            await h.dbB.findIndexEntry(second, FileCategory.documents.name),
            isNotNull,
          );

          // Явный пустой folder (корень категории) сохраняет прежнее поведение.
          final rootUpload = await h.engineA.uploadFileToRemote(
            localPath: source.path,
            peerId: h.idB.deviceId,
            category: FileCategory.documents,
            targetFolder: '',
          );
          expect(rootUpload, startsWith('documents/'));
          expect(
            await h.dbB.findIndexEntry(rootUpload, FileCategory.documents.name),
            isNotNull,
          );
          // Старый вызов без targetFolder тоже работает.
          final legacyUpload = await h.engineA.uploadFileToRemote(
            localPath: source.path,
            peerId: h.idB.deviceId,
            category: FileCategory.documents,
          );
          expect(legacyUpload, startsWith('documents/'));

          // Path traversal в targetFolder отклоняется клиентом и сервером.
          await expectLater(
            h.engineA.uploadFileToRemote(
              localPath: source.path,
              peerId: h.idB.deviceId,
              targetFolder: '../outside',
            ),
            throwsA(isA<SyncException>()),
          );
          await expectLater(
            h.engineA.uploadFileToRemote(
              localPath: source.path,
              peerId: h.idB.deviceId,
              targetFolder: 'C:/Windows',
            ),
            throwsA(isA<SyncException>()),
          );
          final conn = h.engineA.activeConnection!;
          final badBegin = await conn.request(
            'remote_upload_begin',
            params: <String, dynamic>{
              'transferId': 'bad-folder',
              'sha256': 'abc',
              'fileName': 'x.txt',
              'size': 1,
              'category': 'documents',
              'folder': '../outside',
            },
          );
          expect(badBegin['ok'], isFalse);
          expect(
            Directory(p.join(h.tempDir.path, 'outside')).existsSync(),
            isFalse,
          );

          // Правило направления блокирует приём категории.
          await h.dbB.setCategoryRule(
            FileCategory.documents,
            direction: SyncDirection.pcToPhone.name,
          );
          await expectLater(
            h.engineA.uploadFileToRemote(
              localPath: source.path,
              peerId: h.idB.deviceId,
              category: FileCategory.documents,
              targetFolder: 'documents',
            ),
            throwsA(isA<SyncException>()),
          );
          await h.dbB.setCategoryRule(
            FileCategory.documents,
            direction: SyncDirection.bidirectional.name,
          );

          // Лимит размера приёма.
          await h.dbB.setKv(KvKeys.maxReceiveFileSizeMb, '1');
          final oversize = await conn.request(
            'remote_upload_begin',
            params: <String, dynamic>{
              'transferId': 'too-big',
              'sha256': 'abc',
              'fileName': 'big.bin',
              'size': 2 * 1024 * 1024,
              'category': 'documents',
              'folder': 'documents',
            },
          );
          expect(oversize['ok'], isFalse);
          expect('${oversize['error']}'.contains('лимит'), isTrue);
          await h.dbB.setKv(KvKeys.maxReceiveFileSizeMb, '0');
        } finally {
          await h.close();
        }
      },
    );

    test('переименование и удаление папок: диск, индекс, отказ для непустой, traversal', () async {
      final h = await _createHarness();
      try {
        await h.connect();
        await h.addRemoteFile('documents/folder1/file1.txt', 'one');
        await h.addRemoteFile('documents/folder1/sub/file2.txt', 'two');
        final conn = h.engineA.activeConnection!;

        // mkdir: path traversal и абсолютный путь отклоняются.
        final badMkdir = await conn.request(
          'remote_mkdir',
          params: <String, dynamic>{'folder': '../outside', 'name': 'x'},
        );
        expect(badMkdir['ok'], isFalse);
        final absMkdir = await conn.request(
          'remote_mkdir',
          params: <String, dynamic>{'folder': 'C:\\Windows', 'name': 'x'},
        );
        expect(absMkdir['ok'], isFalse);
        final emptyMkdir = await conn.request(
          'remote_mkdir',
          params: <String, dynamic>{'folder': 'documents', 'name': 'Empty'},
        );
        expect(emptyMkdir['ok'], isTrue);
        expect(
          Directory(p.join(h.remoteRoot.path, 'documents', 'Empty'))
              .existsSync(),
          isTrue,
        );

        // rename/delete файла с traversal отклоняются.
        final badRename = await conn.request(
          'remote_rename',
          params: <String, dynamic>{
            'relativePath': '../secret.txt',
            'newName': 'x.txt',
          },
        );
        expect(badRename['ok'], isFalse);
        final badDelete = await conn.request(
          'remote_delete',
          params: <String, dynamic>{'relativePath': '../secret.txt'},
        );
        expect(badDelete['ok'], isFalse);

        // Переименование папки: диск + индекс.
        final renamed = await conn.request(
          'remote_rename',
          params: <String, dynamic>{
            'relativePath': 'documents/folder1',
            'newName': 'folder2',
            'kind': 'folder',
          },
        );
        expect(renamed['ok'], isTrue);
        expect(renamed['relativePath'], 'documents/folder2');
        expect(
          Directory(p.join(h.remoteRoot.path, 'documents', 'folder1'))
              .existsSync(),
          isFalse,
        );
        expect(
          File(p.join(h.remoteRoot.path, 'documents', 'folder2', 'file1.txt'))
              .existsSync(),
          isTrue,
        );
        expect(
          await h.dbB.findIndexEntry(
            'documents/folder1/file1.txt',
            FileCategory.documents.name,
          ),
          isNull,
        );
        expect(
          await h.dbB.findIndexEntry(
            'documents/folder2/file1.txt',
            FileCategory.documents.name,
          ),
          isNotNull,
        );
        expect(
          await h.dbB.findIndexEntry(
            'documents/folder2/sub/file2.txt',
            FileCategory.documents.name,
          ),
          isNotNull,
        );
        // Rename traversal отклоняется.
        final traversalRename = await conn.request(
          'remote_rename',
          params: <String, dynamic>{
            'relativePath': 'documents/folder2',
            'newName': '../escape',
            'kind': 'folder',
          },
        );
        expect(traversalRename['ok'], isFalse);

        // Дубликат имени папки запрещён.
        final dupMkdir = await conn.request(
          'remote_mkdir',
          params: <String, dynamic>{'folder': 'documents', 'name': 'folder3'},
        );
        expect(dupMkdir['ok'], isTrue);
        final dupRename = await conn.request(
          'remote_rename',
          params: <String, dynamic>{
            'relativePath': 'documents/folder2',
            'newName': 'folder3',
            'kind': 'folder',
          },
        );
        expect(dupRename['ok'], isFalse);

        // Непустая папка без recursive — отказ.
        final nonRecursive = await conn.request(
          'remote_delete',
          params: <String, dynamic>{
            'relativePath': 'documents/folder2',
            'kind': 'folder',
          },
        );
        expect(nonRecursive['ok'], isFalse);
        expect(nonRecursive['code'], 'folder_not_empty');
        expect(
          Directory(p.join(h.remoteRoot.path, 'documents', 'folder2'))
              .existsSync(),
          isTrue,
        );

        // Удаление пустой папки через клиентскую обёртку.
        await h.engineA.deleteRemoteFolder(
          path: 'documents/Empty',
          peerId: h.idB.deviceId,
        );
        expect(
          Directory(p.join(h.remoteRoot.path, 'documents', 'Empty'))
              .existsSync(),
          isFalse,
        );

        // Переименование папки через клиентскую обёртку.
        final newPath = await h.engineA.renameRemoteFolder(
          path: 'documents/folder3',
          newName: 'folder4',
          peerId: h.idB.deviceId,
        );
        expect(newPath, 'documents/folder4');
        expect(
          Directory(p.join(h.remoteRoot.path, 'documents', 'folder4'))
              .existsSync(),
          isTrue,
        );

        // Рекурсивное удаление на ПК: файлы в корзине, индекс помечен deleted.
        await h.engineA.deleteRemoteFolder(
          path: 'documents/folder2',
          recursive: true,
          peerId: h.idB.deviceId,
        );
        expect(
          Directory(p.join(h.remoteRoot.path, 'documents', 'folder2'))
              .existsSync(),
          isFalse,
        );
        final deletedRow1 = await h.dbB.findIndexEntry(
          'documents/folder2/file1.txt',
          FileCategory.documents.name,
        );
        expect(deletedRow1?.syncState, SyncFileState.deleted.name);
        final deletedRow2 = await h.dbB.findIndexEntry(
          'documents/folder2/sub/file2.txt',
          FileCategory.documents.name,
        );
        expect(deletedRow2?.syncState, SyncFileState.deleted.name);
        final trashDir = Directory(p.join(h.remoteRoot.path, '.lansync_trash'));
        expect(await trashDir.exists(), isTrue);
        final trashedFiles = await trashDir
            .list(recursive: true, followLinks: false)
            .where((entity) => entity is File)
            .toList();
        expect(trashedFiles.length, greaterThanOrEqualTo(2));

        // Физический неиндексированный файл в папке тоже делает её непустой.
        final physicalDir = Directory(
          p.join(h.remoteRoot.path, 'documents', 'folder4'),
        );
        await File(p.join(physicalDir.path, 'raw.bin')).writeAsString('raw');
        final physicalDelete = await conn.request(
          'remote_delete',
          params: <String, dynamic>{
            'relativePath': 'documents/folder4',
            'kind': 'folder',
          },
        );
        expect(physicalDelete['ok'], isFalse);
        final physicalRecursive = await conn.request(
          'remote_delete',
          params: <String, dynamic>{
            'relativePath': 'documents/folder4',
            'kind': 'folder',
            'recursive': true,
          },
        );
        expect(physicalRecursive['ok'], isTrue);
        expect(physicalDir.existsSync(), isFalse);
        final rawTrashed = await trashDir
            .list(recursive: true, followLinks: false)
            .where((entity) => entity is File)
            .where((entity) => p.basename(entity.path) == 'raw.bin')
            .toList();
        expect(rawTrashed, isNotEmpty);
      } finally {
        await h.close();
      }
    });
  });

  group('Remote Browser 2.1: конфликты скачивания', () {
    test('overwrite/rename/skip, probe, уникальные имена и сохранность файла при ошибке', () async {
      final h = await _createHarness();
      try {
        await h.connect();
        final row = await h.addRemoteFile(
          'documents/2026/report.txt',
          'REMOTE-DATA',
        );
        final entry = RemoteFileEntry(
          relativePath: 'documents/2026/report.txt',
          category: FileCategory.documents,
          size: row.size,
          modifiedAt: row.modifiedAt,
          sha256: row.sha256,
        );
        final probe0 = await h.engineA.probeRemoteDownload(
          entry,
          peerId: h.idB.deviceId,
        );
        expect(probe0.exists, isFalse);
        expect(
          probe0.targetPath,
          contains(p.join('LAN Sync Remote', 'RemotePC', 'documents')),
        );
        expect(probe0.conflictPath, probe0.targetPath);

        // Обычное скачивание (политика overwrite по умолчанию).
        final first = await h.engineA.downloadRemoteFile(
          entry,
          peerId: h.idB.deviceId,
        );
        expect(first, probe0.targetPath);
        expect(await File(first).readAsString(), 'REMOTE-DATA');

        await File(first).writeAsString('LOCAL-OLD', flush: true);
        final probe1 = await h.engineA.probeRemoteDownload(
          entry,
          peerId: h.idB.deviceId,
        );
        expect(probe1.exists, isTrue);
        expect(probe1.conflictPath, isNot(first));

        // skip — не скачиваем, старый файл цел.
        final skipped = await h.engineA.downloadRemoteFileWithPolicy(
          entry,
          peerId: h.idB.deviceId,
          policy: RemoteDownloadConflictPolicy.skip,
        );
        expect(skipped.skipped, isTrue);
        expect(skipped.conflict, isTrue);
        expect(skipped.path, first);
        expect(await File(first).readAsString(), 'LOCAL-OLD');

        // rename — новый уникальный файл, старый не тронут.
        final renamed = await h.engineA.downloadRemoteFileWithPolicy(
          entry,
          peerId: h.idB.deviceId,
          policy: RemoteDownloadConflictPolicy.rename,
        );
        expect(renamed.skipped, isFalse);
        expect(renamed.renamed, isTrue);
        expect(renamed.conflict, isTrue);
        expect(renamed.path, isNot(first));
        expect(p.basename(renamed.path), contains('.conflict_'));
        expect(await File(first).readAsString(), 'LOCAL-OLD');
        expect(await File(renamed.path).readAsString(), 'REMOTE-DATA');

        // Повторный rename при существующем конфликте — ещё одно имя.
        final renamed2 = await h.engineA.downloadRemoteFileWithPolicy(
          entry,
          peerId: h.idB.deviceId,
          policy: RemoteDownloadConflictPolicy.rename,
        );
        expect(renamed2.renamed, isTrue);
        expect(renamed2.path, isNot(renamed.path));
        expect(await File(renamed2.path).readAsString(), 'REMOTE-DATA');

        // overwrite — заменяет существующий файл (другой размер/содержимое).
        await File(first).writeAsString('SMALL', flush: true);
        final overwritten = await h.engineA.downloadRemoteFileWithPolicy(
          entry,
          peerId: h.idB.deviceId,
          policy: RemoteDownloadConflictPolicy.overwrite,
        );
        expect(overwritten.skipped, isFalse);
        expect(overwritten.renamed, isFalse);
        expect(overwritten.conflict, isTrue);
        expect(overwritten.path, first);
        expect(await File(first).readAsString(), 'REMOTE-DATA');

        // Ошибка скачивания не должна портить существующий локальный файл.
        await File(first).writeAsString('LOCAL-SAFE', flush: true);
        final badEntry = RemoteFileEntry(
          relativePath: entry.relativePath,
          category: entry.category,
          size: entry.size,
          modifiedAt: entry.modifiedAt,
          sha256: '0' * 64,
        );
        await expectLater(
          h.engineA.downloadRemoteFileWithPolicy(
            badEntry,
            peerId: h.idB.deviceId,
            policy: RemoteDownloadConflictPolicy.overwrite,
          ),
          throwsA(anything),
        );
        expect(await File(first).readAsString(), 'LOCAL-SAFE');
      } finally {
        await h.close();
      }
    });
  });

  group('Remote Browser 2.1: офлайн-очередь', () {
    test('offline остаётся pending, backoff/attempts, remoteQueueAuto=false и ручной запуск', () async {
      var now = DateTime.utc(2026, 12, 26, 12);
      final h = await _createHarness(clock: () => now, remoteQueueAuto: false);
      try {
        final id = await h.engineA.enqueueRemoteOperation(
          peerId: h.idB.deviceId,
          type: 'mkdir',
          payload: <String, dynamic>{
            'folder': 'documents',
            'name': 'OfflineFolder',
          },
        );
        expect(
          await h.engineA.pendingRemoteQueueCount(peerId: h.idB.deviceId),
          1,
        );

        // Без соединения операция остаётся pending (не failed).
        expect(await h.engineA.processRemoteQueue(peerId: h.idB.deviceId), 0);
        var rows = await h.dbA.getRemoteQueueEntries();
        expect(rows.single.id, id);
        expect(rows.single.status, 'pending');
        var meta = h.engineA.remoteQueueEntryMeta(rows.single);
        expect(meta.attempts, 1);
        expect(meta.lastError, contains('Нет соединения'));
        final firstNext = meta.nextAttemptAt!;
        expect(firstNext.isAfter(now), isTrue);

        // До nextAt без ignoreBackoff — пропуск, попытки не растут.
        expect(await h.engineA.processRemoteQueue(peerId: h.idB.deviceId), 0);
        rows = await h.dbA.getRemoteQueueEntries();
        expect(h.engineA.remoteQueueEntryMeta(rows.single).attempts, 1);

        // После nextAt — следующая попытка и экспоненциальный backoff.
        now = firstNext.add(const Duration(seconds: 1));
        expect(await h.engineA.processRemoteQueue(peerId: h.idB.deviceId), 0);
        rows = await h.dbA.getRemoteQueueEntries();
        meta = h.engineA.remoteQueueEntryMeta(rows.single);
        expect(meta.attempts, 2);
        expect(meta.nextAttemptAt!.isAfter(now), isTrue);

        // ignoreBackoff выполняет попытку немедленно.
        expect(
          await h.engineA.processRemoteQueue(
            peerId: h.idB.deviceId,
            ignoreBackoff: true,
          ),
          0,
        );
        rows = await h.dbA.getRemoteQueueEntries();
        expect(h.engineA.remoteQueueEntryMeta(rows.single).attempts, 3);

        // Появление соединения при remoteQueueAuto=false не запускает очередь.
        await h.connect();
        await Future<void>.delayed(const Duration(milliseconds: 200));
        rows = await h.dbA.getRemoteQueueEntries();
        expect(rows.single.status, 'pending');
        expect(
          Directory(p.join(h.remoteRoot.path, 'documents', 'OfflineFolder'))
              .existsSync(),
          isFalse,
        );

        // Ручной запуск из UI/кнопки выполняет операцию несмотря на backoff.
        expect(
          await h.engineA.processRemoteQueue(
            peerId: h.idB.deviceId,
            ignoreBackoff: true,
          ),
          1,
        );
        expect(await h.dbA.getRemoteQueueEntries(), isEmpty);
        expect(
          Directory(p.join(h.remoteRoot.path, 'documents', 'OfflineFolder'))
              .existsSync(),
          isTrue,
        );
      } finally {
        await h.close();
      }
    });

    test(
      'remoteQueueAuto=true автоматически выполняет очередь при подключении',
      () async {
        final h = await _createHarness(remoteQueueAuto: true);
        try {
          await h.engineA.enqueueRemoteOperation(
            peerId: h.idB.deviceId,
            type: 'mkdir',
            payload: <String, dynamic>{
              'folder': 'documents',
              'name': 'AutoFolder',
            },
          );
          await h.connect();
          await _waitUntil(() async {
            final exists = Directory(
              p.join(h.remoteRoot.path, 'documents', 'AutoFolder'),
            ).existsSync();
            return exists && (await h.dbA.getRemoteQueueEntries()).isEmpty;
          });
          expect(
            await h.engineA.pendingRemoteQueueCount(peerId: h.idB.deviceId),
            0,
          );
        } finally {
          await h.close();
        }
      },
    );

    test(
      'дедупликация, валидация type/peerId и лимит размера payload',
      () async {
        final h = await _createHarness();
        try {
          final payload = <String, dynamic>{
            'folder': 'documents',
            'name': 'Dup',
          };
          final id1 = await h.engineA.enqueueRemoteOperation(
            peerId: h.idB.deviceId,
            type: 'mkdir',
            payload: payload,
          );
          // Другой порядок ключей — та же операция.
          final id2 = await h.engineA.enqueueRemoteOperation(
            peerId: h.idB.deviceId,
            type: 'mkdir',
            payload: <String, dynamic>{'name': 'Dup', 'folder': 'documents'},
          );
          expect(id2, id1);
          expect((await h.dbA.getRemoteQueueEntries()).length, 1);

          final other = await h.engineA.enqueueRemoteOperation(
            peerId: h.idB.deviceId,
            type: 'mkdir',
            payload: <String, dynamic>{'folder': 'documents', 'name': 'Other'},
          );
          expect(other, isNot(id1));
          expect((await h.dbA.getRemoteQueueEntries()).length, 2);

          // Дедупликация с failed-записью переводит её обратно в pending.
          await h.dbA.updateRemoteQueueEntry(id1, status: 'failed', error: 'x');
          final id3 = await h.engineA.enqueueRemoteOperation(
            peerId: h.idB.deviceId,
            type: 'mkdir',
            payload: payload,
          );
          expect(id3, id1);
          final rows = await h.dbA.getRemoteQueueEntries();
          final resetRow = rows.firstWhere((row) => row.id == id1);
          expect(resetRow.status, 'pending');
          expect(resetRow.error, isEmpty);

          await expectLater(
            h.engineA.enqueueRemoteOperation(
              peerId: h.idB.deviceId,
              type: 'unknown',
              payload: const <String, dynamic>{},
            ),
            throwsArgumentError,
          );
          await expectLater(
            h.engineA.enqueueRemoteOperation(
              peerId: 'bad\npeer',
              type: 'mkdir',
              payload: const <String, dynamic>{'name': 'x'},
            ),
            throwsArgumentError,
          );
          await expectLater(
            h.engineA.enqueueRemoteOperation(
              peerId: 'p' * 201,
              type: 'mkdir',
              payload: const <String, dynamic>{'name': 'x'},
            ),
            throwsArgumentError,
          );
          await expectLater(
            h.engineA.enqueueRemoteOperation(
              peerId: h.idB.deviceId,
              type: 'mkdir',
              payload: <String, dynamic>{
                'folder': 'documents',
                'name': 'x' * 70000,
              },
            ),
            throwsArgumentError,
          );

          // Неизвестный тип, попавший в БД напрямую, помечается failed.
          final badId = await h.dbA.insertRemoteQueueEntry(
            peerId: h.idB.deviceId,
            type: 'bogus',
            payloadJson: '{}',
          );
          expect(
            await h.engineA.processRemoteQueue(
              peerId: h.idB.deviceId,
              ignoreBackoff: true,
            ),
            0,
          );
          final badRow = (await h.dbA.getRemoteQueueEntries()).firstWhere(
            (row) => row.id == badId,
          );
          expect(badRow.status, 'failed');
          expect(badRow.error, contains('Неизвестный тип'));
        } finally {
          await h.close();
        }
      },
    );

    test(
      'upload в папку с категорией и download с политикой конфликта из очереди',
      () async {
        final h = await _createHarness();
        try {
          await h.connect();
          final source = File(p.join(h.tempDir.path, 'queued.txt'));
          await source.writeAsString('queued-upload', flush: true);
          await h.engineA.enqueueRemoteOperation(
            peerId: h.idB.deviceId,
            type: 'upload',
            payload: <String, dynamic>{
              'localPath': source.path,
              'category': 'documents',
              'folder': 'documents/queued',
            },
          );
          expect(
            await h.engineA.processRemoteQueue(
              peerId: h.idB.deviceId,
              ignoreBackoff: true,
            ),
            1,
          );
          final uploaded = File(
            p.join(h.remoteRoot.path, 'documents', 'queued', 'queued.txt'),
          );
          expect(await uploaded.exists(), isTrue);
          expect(await uploaded.readAsString(), 'queued-upload');
          expect(
            await h.dbB.findIndexEntry(
              'documents/queued/queued.txt',
              FileCategory.documents.name,
            ),
            isNotNull,
          );
          expect(await h.dbA.getRemoteQueueEntries(), isEmpty);

          // Download из очереди с политикой rename при существующем файле.
          final row = await h.addRemoteFile(
            'documents/2026/queued-dl.txt',
            'REMOTE-QUEUED',
          );
          final entry = RemoteFileEntry(
            relativePath: 'documents/2026/queued-dl.txt',
            category: FileCategory.documents,
            size: row.size,
            modifiedAt: row.modifiedAt,
            sha256: row.sha256,
          );
          final probe = await h.engineA.probeRemoteDownload(
            entry,
            peerId: h.idB.deviceId,
          );
          final existing = File(probe.targetPath);
          await existing.parent.create(recursive: true);
          await existing.writeAsString('EXISTING', flush: true);
          await h.engineA.enqueueRemoteOperation(
            peerId: h.idB.deviceId,
            type: 'download',
            payload: <String, dynamic>{...entry.toJson(), 'policy': 'rename'},
          );
          expect(
            await h.engineA.processRemoteQueue(
              peerId: h.idB.deviceId,
              ignoreBackoff: true,
            ),
            1,
          );
          expect(await existing.readAsString(), 'EXISTING');
          final siblings = await existing.parent
              .list()
              .where((entity) => entity is File)
              .cast<File>()
              .toList();
          final conflict = siblings.firstWhere(
            (file) => p.basename(file.path).contains('.conflict_'),
          );
          expect(await conflict.readAsString(), 'REMOTE-QUEUED');

          // skip из очереди удаляет запись без изменения локального файла.
          await h.engineA.enqueueRemoteOperation(
            peerId: h.idB.deviceId,
            type: 'download',
            payload: <String, dynamic>{...entry.toJson(), 'policy': 'skip'},
          );
          expect(
            await h.engineA.processRemoteQueue(
              peerId: h.idB.deviceId,
              ignoreBackoff: true,
            ),
            1,
          );
          expect(await existing.readAsString(), 'EXISTING');
          expect(await h.dbA.getRemoteQueueEntries(), isEmpty);
        } finally {
          await h.close();
        }
      },
    );

    test(
      'постоянная ошибка помечает failed, retryRemoteQueueEntry повторяет',
      () async {
        final h = await _createHarness();
        try {
          await h.connect();
          final badPayloadId = await h.dbA.insertRemoteQueueEntry(
            peerId: h.idB.deviceId,
            type: 'download',
            payloadJson: 'not-json',
          );
          expect(
            await h.engineA.processRemoteQueue(
              peerId: h.idB.deviceId,
              ignoreBackoff: true,
            ),
            0,
          );
          var row = (await h.dbA.getRemoteQueueEntries()).firstWhere(
            (item) => item.id == badPayloadId,
          );
          expect(row.status, 'failed');
          expect(row.error, contains('Повреждённые'));

          final okId = await h.engineA.enqueueRemoteOperation(
            peerId: h.idB.deviceId,
            type: 'mkdir',
            payload: <String, dynamic>{
              'folder': 'documents',
              'name': 'RetryFolder',
            },
          );
          await h.dbA.updateRemoteQueueEntry(
            okId,
            status: 'failed',
            error: 'нет связи',
          );
          expect(await h.engineA.retryRemoteQueueEntry(okId), isTrue);
          expect(
            Directory(p.join(h.remoteRoot.path, 'documents', 'RetryFolder'))
                .existsSync(),
            isTrue,
          );
          expect(
            (await h.dbA.getRemoteQueueEntries()).any(
              (item) => item.id == okId,
            ),
            isFalse,
          );

          // Постоянная ошибка (локальный файл отсутствует) — failed.
          final missingId = await h.engineA.enqueueRemoteOperation(
            peerId: h.idB.deviceId,
            type: 'upload',
            payload: <String, dynamic>{
              'localPath': p.join(h.tempDir.path, 'missing.txt'),
              'category': 'documents',
            },
          );
          expect(
            await h.engineA.processRemoteQueue(
              peerId: h.idB.deviceId,
              ignoreBackoff: true,
            ),
            0,
          );
          row = (await h.dbA.getRemoteQueueEntries()).firstWhere(
            (item) => item.id == missingId,
          );
          expect(row.status, 'failed');
          expect(row.error, contains('Файл не найден'));

          expect(
            await h.engineA.processRemoteQueue(
              peerId: h.idB.deviceId,
              includeFailed: true,
            ),
            0,
          );
          row = (await h.dbA.getRemoteQueueEntries()).firstWhere(
            (item) => item.id == missingId,
          );
          expect(row.status, 'failed');
        } finally {
          await h.close();
        }
      },
    );
  });

  group('Remote Browser 2.1: UI', () {
    TestWidgetsFlutterBinding.ensureInitialized();

    testWidgets(
      'мультивыбор, конфликты скачивания (overwrite/rename+apply all/skip) и открытие папки',
      (tester) async {
        final test = await createTestServices(tester, isAndroid: true);
        try {
          final entries = <RemoteFileEntry>[
            _entry('documents/a.txt'),
            _entry('documents/b.txt'),
            _entry('documents/c.txt'),
          ];
          final fake = _FakeRemoteEngine(test.services);
          fake.browseHandler = (call) async =>
              _listing(entries, total: entries.length);
          fake.probeHandler = (entry) => RemoteDownloadProbe(
            targetPath: '/downloads/${entry.fileName}',
            conflictPath: '/downloads/conflict_${entry.fileName}',
            exists: entry.fileName != 'c.txt',
          );
          fake.downloadHandler = (entry, policy, onProgress) async {
            onProgress?.call(entry.size, entry.size, 100);
            final target = '/downloads/${entry.fileName}';
            if (policy == RemoteDownloadConflictPolicy.skip &&
                entry.fileName != 'c.txt') {
              return RemoteDownloadResult(
                path: target,
                requestedPath: target,
                skipped: true,
                conflict: true,
              );
            }
            if (policy == RemoteDownloadConflictPolicy.rename &&
                entry.fileName != 'c.txt') {
              return RemoteDownloadResult(
                path: '/downloads/conflict_${entry.fileName}',
                requestedPath: target,
                conflict: true,
                renamed: true,
              );
            }
            return RemoteDownloadResult(path: target, requestedPath: target);
          };
          final services = _servicesWithEngine(test.services, fake);
          final opened = <String>[];
          await _pumpDialog(
            tester,
            services,
            RemoteBrowserDialog(
              peerId: 'peer-1',
              peerName: 'RemotePC',
              openLocalPath: (path) async {
                opened.add(path);
                return true;
              },
            ),
          );
          expect(find.text('a.txt'), findsOneWidget);

          // «Выбрать все» → счётчик и кнопки, затем «Снять выбор».
          await tester.tap(find.byKey(const ValueKey('remote-select-all')));
          await tester.pump();
          expect(find.text('Выбрано: 3'), findsOneWidget);
          expect(find.text('Скачать (3)'), findsOneWidget);
          expect(find.text('Удалить (3)'), findsOneWidget);
          await tester.tap(
            find.byKey(const ValueKey('remote-clear-selection')),
          );
          await tester.pump();
          expect(find.text('Выбрать все'), findsOneWidget);

          // Одиночное скачивание конфликтующего файла → «Заменить».
          await tester.tap(
            find.byKey(const ValueKey('remote-download-documents/a.txt')),
          );
          await _flushUi(tester);
          expect(find.text('Файл уже существует'), findsOneWidget);
          expect(
            find.byKey(const ValueKey('remote-conflict-rename')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('remote-conflict-skip')),
            findsOneWidget,
          );
          await tester.tap(
            find.byKey(const ValueKey('remote-conflict-overwrite')),
          );
          await _flushUi(tester);
          expect(fake.downloadPolicies, <RemoteDownloadConflictPolicy>[
            RemoteDownloadConflictPolicy.overwrite,
          ]);
          expect(
            find.byKey(const ValueKey('remote-open-folder-documents/a.txt')),
            findsOneWidget,
          );

          // «Открыть папку» для скачанного файла.
          await tester.tap(
            find.byKey(const ValueKey('remote-open-folder-documents/a.txt')),
          );
          await _flushUi(tester);
          expect(opened, <String>['/downloads/a.txt']);

          // Пакетное скачивание: «Сохранить с новым именем» + «Применить ко всем».
          await tester.tap(find.byKey(const ValueKey('remote-select-all')));
          await tester.pump();
          await tester.tap(
            find.byKey(const ValueKey('remote-download-selected')),
          );
          await _flushUi(tester);
          expect(find.text('Файл уже существует'), findsOneWidget);
          await tester.tap(
            find.byKey(const ValueKey('remote-conflict-apply-all')),
          );
          await tester.pump();
          await tester.tap(
            find.byKey(const ValueKey('remote-conflict-rename')),
          );
          await _flushUi(tester);
          await _flushUi(tester);
          expect(find.text('Файл уже существует'), findsNothing);
          expect(fake.downloadPolicies, <RemoteDownloadConflictPolicy>[
            RemoteDownloadConflictPolicy.overwrite,
            RemoteDownloadConflictPolicy.rename,
            RemoteDownloadConflictPolicy.rename,
            RemoteDownloadConflictPolicy.rename,
          ]);

          // Пропустить (одиночный выбор a.txt).
          await tester.tap(
            find.byKey(const ValueKey('remote-select-documents/a.txt')),
          );
          await tester.pump();
          await tester.tap(
            find.byKey(const ValueKey('remote-download-selected')),
          );
          await _flushUi(tester);
          expect(find.text('Файл уже существует'), findsOneWidget);
          await tester.tap(find.byKey(const ValueKey('remote-conflict-skip')));
          await _flushUi(tester);
          expect(fake.downloadPolicies.last, RemoteDownloadConflictPolicy.skip);
          expect(find.textContaining('Скачивание пропущено'), findsOneWidget);
        } finally {
          await disposeTestServices(tester, test);
        }
      },
    );

    testWidgets(
      'сортировка, live-поиск с дебаунсом, гонка ответов и «Загрузить ещё»',
      (tester) async {
        final test = await createTestServices(tester, isAndroid: true);
        try {
          final page1 = <RemoteFileEntry>[
            _entry('documents/first.txt'),
            _entry('documents/second.txt'),
          ];
          final page2 = <RemoteFileEntry>[
            _entry('documents/third.txt'),
            _entry('documents/fourth.txt'),
          ];
          final searchEntry = _entry('documents/report.txt');
          final staleCompleter = Completer<RemoteListing>();
          var staleRequested = false;
          final fake = _FakeRemoteEngine(test.services);
          fake.browseHandler = (call) async {
            if (call.folder.isEmpty && call.query.isEmpty) {
              return RemoteListing(
                entries: const <RemoteFileEntry>[],
                folders: <RemoteFolderEntry>[
                  RemoteFolderEntry(
                    path: 'documents',
                    name: 'documents',
                    count: 4,
                    modifiedAt: DateTime.utc(2026, 12, 1),
                  ),
                ],
                total: 1,
                foldersTotal: 1,
                entriesTotal: 0,
              );
            }
            if (call.query == 'rep') {
              staleRequested = true;
              return staleCompleter.future;
            }
            if (call.query == 'report') {
              return _listing(<RemoteFileEntry>[searchEntry]);
            }
            if (call.offset == 2) {
              return RemoteListing(
                entries: page2,
                folders: const <RemoteFolderEntry>[],
                total: 4,
                foldersTotal: 0,
                entriesTotal: 4,
                offset: 2,
                limit: 200,
                hasMore: false,
              );
            }
            return RemoteListing(
              entries: page1,
              folders: const <RemoteFolderEntry>[],
              total: 4,
              foldersTotal: 0,
              entriesTotal: 4,
              offset: 0,
              limit: 200,
              hasMore: true,
              nextCursor: 2,
            );
          };
          final services = _servicesWithEngine(test.services, fake);
          await _pumpDialog(
            tester,
            services,
            const RemoteBrowserDialog(peerId: 'peer-1', peerName: 'RemotePC'),
          );
          await tester.tap(
            find.byKey(const ValueKey('remote-folder-documents')),
          );
          await _flushUi(tester);
          expect(find.text('first.txt'), findsOneWidget);
          expect(find.text('Показано 2 из 4'), findsOneWidget);

          // «Загрузить ещё» → вторая страница.
          await tester.tap(find.byKey(const ValueKey('remote-load-more')));
          await _flushUi(tester);
          expect(find.text('third.txt'), findsOneWidget);
          await tester.scrollUntilVisible(
            find.text('fourth.txt'),
            120,
            scrollable: find.byType(Scrollable).last,
          );
          await _flushUi(tester);
          expect(find.text('fourth.txt'), findsOneWidget);
          expect(find.text('Показано 4 из 4'), findsOneWidget);
          expect(fake.browseCalls.last.offset, 2);

          // Сортировка по имени и переключение порядка.
          await tester.tap(find.byKey(const ValueKey('remote-sort-field')));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 250));
          await tester.tap(find.text('По имени').last);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 250));
          await _flushUi(tester);
          expect(fake.browseCalls.last.sort, RemoteSortField.name);
          expect(fake.browseCalls.last.order, RemoteSortOrder.asc);
          await tester.tap(find.byKey(const ValueKey('remote-sort-order')));
          await _flushUi(tester);
          expect(fake.browseCalls.last.order, RemoteSortOrder.desc);

          // Live-поиск с дебаунсом 300 мс.
          final callsBeforeSearch = fake.browseCalls.length;
          await tester.enterText(
            find.byKey(const ValueKey('remote-search-field')),
            'rep',
          );
          await tester.pump(const Duration(milliseconds: 100));
          expect(fake.browseCalls.length, callsBeforeSearch);
          await tester.pump(const Duration(milliseconds: 260));
          await tester.pump();
          expect(fake.browseCalls.length, callsBeforeSearch + 1);
          expect(fake.browseCalls.last.query, 'rep');
          expect(staleRequested, isTrue);

          // Новый запрос отменяет устаревший ответ (generation token).
          await tester.enterText(
            find.byKey(const ValueKey('remote-search-field')),
            'report',
          );
          await tester.pump(const Duration(milliseconds: 320));
          await _flushUi(tester);
          expect(fake.browseCalls.last.query, 'report');
          expect(find.text('report.txt'), findsOneWidget);
          staleCompleter.complete(
            _listing(<RemoteFileEntry>[_entry('documents/stale.txt')]),
          );
          await _flushUi(tester);
          expect(find.text('stale.txt'), findsNothing);
          expect(find.text('report.txt'), findsOneWidget);
        } finally {
          await disposeTestServices(tester, test);
        }
      },
    );

    testWidgets('загрузка в папку, пакетное удаление, очередь и повтор', (
      tester,
    ) async {
      final test = await createTestServices(tester, isAndroid: true);
      try {
        final entries = <RemoteFileEntry>[
          _entry('documents/one.txt'),
          _entry('documents/two.txt'),
        ];
        final fake = _FakeRemoteEngine(test.services);
        fake.browseHandler = (call) async {
          if (call.folder.isEmpty) {
            return RemoteListing(
              entries: const <RemoteFileEntry>[],
              folders: <RemoteFolderEntry>[
                RemoteFolderEntry(
                  path: 'documents',
                  name: 'documents',
                  count: 2,
                  modifiedAt: DateTime.utc(2026, 12, 1),
                ),
              ],
              total: 1,
              foldersTotal: 1,
              entriesTotal: 0,
            );
          }
          return RemoteListing(
            entries: entries,
            folders: const <RemoteFolderEntry>[],
            total: entries.length,
            foldersTotal: 0,
            entriesTotal: entries.length,
          );
        };
        fake.queueAuto = false;
        final uploadPaths = <String>[
          p.join(test.tempDir.path, 'up1.txt'),
          p.join(test.tempDir.path, 'up2.txt'),
        ];
        for (final path in uploadPaths) {
          File(path).writeAsStringSync('data', flush: true);
        }
        fake.uploadHandler = (localPath, folder, category, onProgress) async {
          onProgress?.call(5, 10, 100);
          if (localPath.endsWith('up2.txt')) {
            throw const SyncException('Нет соединения');
          }
          return '${folder ?? ''}/${p.basename(localPath)}';
        };
        final services = _servicesWithEngine(test.services, fake);
        final failedId = (await tester.runAsync(() async {
          final id = await test.services.db.insertRemoteQueueEntry(
            peerId: 'peer-1',
            type: 'upload',
            payloadJson: jsonEncode(<String, dynamic>{
              'localPath': '/missing.txt',
              'category': 'documents',
              'folder': 'documents',
            }),
            createdAt: DateTime.utc(2026, 12, 26, 10),
          );
          await test.services.db.updateRemoteQueueEntry(
            id,
            status: 'failed',
            error: 'Нет связи',
          );
          return id;
        }))!;
        await _pumpDialog(
          tester,
          services,
          RemoteBrowserDialog(
            peerId: 'peer-1',
            peerName: 'RemotePC',
            pickFiles: () async => uploadPaths,
          ),
        );
        await tester.tap(find.byKey(const ValueKey('remote-folder-documents')));
        await _flushUi(tester);
        expect(find.text('one.txt'), findsOneWidget);

        // Загрузка в текущую папку: 2 файла, второй уходит в очередь.
        await tester.tap(find.byKey(const ValueKey('remote-upload-button')));
        await _flushUi(tester);
        await _flushUi(tester);
        expect(fake.uploadCalls.length, 2);
        expect(
          fake.uploadCalls.every((call) => call.targetFolder == 'documents'),
          isTrue,
        );
        final queueRows = await tester.runAsync(
          test.services.db.getRemoteQueueEntries,
        );
        expect(queueRows!.length, 2);
        final queuedUpload = queueRows.firstWhere(
          (row) => row.status == 'pending',
        );
        expect(queuedUpload.type, 'upload');
        final queuedPayload =
            jsonDecode(queuedUpload.payloadJson) as Map<String, dynamic>;
        expect(queuedPayload['folder'], 'documents');
        // Категория не выбрана в фильтре — при повторе движок определит её по
        // локальному файлу (documents для .txt).
        expect(queuedPayload['category'], '');

        // Пакетное удаление выбранных.
        await tester.tap(find.byKey(const ValueKey('remote-select-all')));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('remote-delete-selected')));
        await _flushUi(tester);
        expect(find.text('Удалить файлы на устройстве?'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('remote-delete-confirm')));
        await _flushUi(tester);
        expect(fake.deletedEntries.length, 2);

        // Диалог очереди: pending/failed, причина, статус автозапуска.
        await tester.tap(find.text('Очередь: 2'));
        await _flushUi(tester);
        expect(find.text('Офлайн-очередь · RemotePC'), findsOneWidget);
        expect(find.text('Автозапуск выключен.'), findsOneWidget);
        expect(find.text('Загрузка файла на устройство'), findsNWidgets(2));
        expect(find.textContaining('Нет связи'), findsWidgets);

        // «Повторить» для одной failed-записи.
        await tester.tap(find.byKey(ValueKey('remote-queue-retry-$failedId')));
        await _flushUi(tester);
        expect(fake.retriedQueueIds, <int>[failedId]);
        expect(find.text('Операция выполнена'), findsOneWidget);
        expect(find.text('Загрузка файла на устройство'), findsOneWidget);

        // «Выполнить сейчас» для оставшейся записи.
        fake.processQueueResult = 1;
        await tester.tap(
          find.byKey(const ValueKey('remote-queue-process-all')),
        );
        await _flushUi(tester);
        expect(find.text('Очередь пуста'), findsOneWidget);
        expect(fake.processQueueResult, 1);
        expect(
          await tester.runAsync(
            () => test.services.db.getRemoteQueueEntries(peerId: 'peer-1'),
          ),
          isEmpty,
        );
        await tester.tapAt(const Offset(4, 4));
        await _flushUi(tester);

        // «В очередь» для выбранных файлов: download с политикой rename.
        await tester.tap(find.byKey(const ValueKey('remote-select-all')));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('remote-queue-selected')));
        await _flushUi(tester);
        final queuedDownloads = await tester.runAsync(
          () => test.services.db.getRemoteQueueEntries(peerId: 'peer-1'),
        );
        expect(queuedDownloads!.length, 2);
        expect(queuedDownloads.every((row) => row.type == 'download'), isTrue);
        expect(
          queuedDownloads.every(
            (row) =>
                (jsonDecode(row.payloadJson)
                    as Map<String, dynamic>)['policy'] ==
                'rename',
          ),
          isTrue,
        );
        expect(find.textContaining('В очередь добавлено'), findsOneWidget);
      } finally {
        await disposeTestServices(tester, test);
      }
    });

    testWidgets('узкий экран 320dp без overflow, отмена активного скачивания', (
      tester,
    ) async {
      final test = await createTestServices(tester, isAndroid: true);
      try {
        final longEntry = _entry(
          'documents/very_long_file_name_for_narrow_screen_check.txt',
          size: 1024 * 1024,
        );
        final fake = _FakeRemoteEngine(test.services);
        fake.browseHandler = (call) async => RemoteListing(
          entries: <RemoteFileEntry>[longEntry, _entry('documents/two.txt')],
          folders: <RemoteFolderEntry>[
            RemoteFolderEntry(
              path: 'documents/sub',
              name: 'sub',
              count: 1,
              modifiedAt: DateTime.utc(2026, 12, 1),
            ),
          ],
          total: 3,
          foldersTotal: 1,
          entriesTotal: 2,
          offset: 0,
          limit: 200,
          hasMore: true,
          nextCursor: 3,
        );
        final downloadStarted = Completer<void>();
        final downloadGate = Completer<RemoteDownloadResult>();
        final fakeCancel = Completer<void>();
        fake.probeHandler = (entry) => RemoteDownloadProbe(
          targetPath: '/downloads/${entry.fileName}',
          conflictPath: '/downloads/conflict_${entry.fileName}',
          exists: false,
        );
        fake.downloadHandler = (entry, policy, onProgress) async {
          if (!downloadStarted.isCompleted) {
            downloadStarted.complete();
          }
          unawaited(
            fakeCancel.future.then((_) {
              if (!downloadGate.isCompleted) {
                downloadGate.completeError(
                  const SyncException('Отменено пользователем'),
                );
              }
            }),
          );
          return downloadGate.future;
        };
        fake.activeCancel = () {
          if (!fakeCancel.isCompleted) {
            fakeCancel.complete();
          }
        };
        final services = _servicesWithEngine(test.services, fake);
        await _pumpDialog(
          tester,
          services,
          const RemoteBrowserDialog(peerId: 'peer-1', peerName: 'RemotePC'),
          width: 320,
          height: 640,
        );
        expect(tester.takeException(), isNull);
        await tester.tap(find.byKey(const ValueKey('remote-select-all')));
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.byKey(const ValueKey('remote-load-more')), findsOneWidget);

        // Очередь на узком экране.
        await tester.tap(find.textContaining('Очередь:'));
        await _flushUi(tester);
        expect(tester.takeException(), isNull);
        await tester.tapAt(const Offset(4, 4));
        await _flushUi(tester);

        // Скачивание и отмена активной операции.
        const downloadKey = ValueKey(
          'remote-download-documents/very_long_file_name_for_narrow_screen_check.txt',
        );
        await _flushUi(tester);
        if (find.byKey(downloadKey).evaluate().isEmpty) {
          await tester.dragUntilVisible(
            find.byKey(downloadKey),
            find.byType(ListView).first,
            const Offset(0, -120),
          );
          await tester.pump(const Duration(milliseconds: 100));
        }
        await tester.tap(find.byKey(downloadKey));
        await tester.pump();
        await tester.pump();
        await tester.runAsync(
          () => downloadStarted.future.timeout(const Duration(seconds: 3)),
        );
        await tester.pump(const Duration(milliseconds: 20));
        expect(
          find.byKey(const ValueKey('remote-cancel-operation')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const ValueKey('remote-cancel-operation')));
        await _flushUi(tester);
        expect(fake.cancelCalls, isNotEmpty);
        expect(find.text('Скачивание отменено'), findsOneWidget);
        expect(
          await tester.runAsync(test.services.db.getRemoteQueueEntries),
          isEmpty,
        );
        expect(tester.takeException(), isNull);
      } finally {
        await disposeTestServices(tester, test);
      }
    });
  });
}

// ---------------------------------------------------------------------------
// Fake remote engine и вспомогательные функции widget-тестов
// ---------------------------------------------------------------------------

RemoteFileEntry _entry(
  String relativePath, {
  FileCategory category = FileCategory.documents,
  int size = 10,
  String? sha256,
}) {
  return RemoteFileEntry(
    relativePath: relativePath,
    category: category,
    size: size,
    modifiedAt: DateTime.utc(2026, 12, 1),
    sha256: sha256 ?? 'sha-$relativePath',
  );
}

RemoteListing _listing(
  List<RemoteFileEntry> entries, {
  List<RemoteFolderEntry> folders = const <RemoteFolderEntry>[],
  int? total,
  bool hasMore = false,
  int? nextCursor,
}) {
  return RemoteListing(
    entries: entries,
    folders: folders,
    total: total ?? entries.length + folders.length,
    foldersTotal: folders.length,
    entriesTotal: entries.length,
    offset: 0,
    limit: 200,
    hasMore: hasMore,
    nextCursor: nextCursor,
  );
}

class _BrowseCall {
  const _BrowseCall({
    required this.folder,
    required this.query,
    required this.category,
    required this.sort,
    required this.order,
    required this.offset,
    required this.limit,
  });

  final String folder;
  final String query;
  final String? category;
  final RemoteSortField sort;
  final RemoteSortOrder order;
  final int offset;
  final int limit;
}

class _UploadCall {
  const _UploadCall({
    required this.localPath,
    required this.targetFolder,
    required this.category,
  });

  final String localPath;
  final String? targetFolder;
  final FileCategory? category;
}

class _FakeRemoteEngine extends SyncEngine {
  _FakeRemoteEngine(AppServices services)
    : testDb = services.db,
      super(
        db: services.db,
        crypto: services.crypto,
        scanner: services.scanner,
        server: services.server,
        client: services.client,
        discovery: services.discovery,
        localName: services.deviceName,
        localPlatform: services.isAndroid ? 'android' : 'windows',
      );

  final AppDatabase testDb;
  final List<_BrowseCall> browseCalls = <_BrowseCall>[];
  final List<RemoteDownloadConflictPolicy> downloadPolicies =
      <RemoteDownloadConflictPolicy>[];
  final List<_UploadCall> uploadCalls = <_UploadCall>[];
  final List<RemoteFileEntry> deletedEntries = <RemoteFileEntry>[];
  final List<String> deletedFolders = <String>[];
  final List<int> retriedQueueIds = <int>[];
  final List<String> cancelCalls = <String>[];

  Future<RemoteListing> Function(_BrowseCall call)? browseHandler;
  RemoteDownloadProbe Function(RemoteFileEntry entry)? probeHandler;
  Future<RemoteDownloadResult> Function(
    RemoteFileEntry entry,
    RemoteDownloadConflictPolicy policy,
    void Function(int received, int total, double speed)? onProgress,
  )?
  downloadHandler;
  Future<String> Function(
    String localPath,
    String? targetFolder,
    FileCategory? category,
    void Function(int sent, int total, double speed)? onProgress,
  )?
  uploadHandler;
  bool queueAuto = true;
  int processQueueResult = 0;
  int processQueueCalls = 0;
  bool retryQueueResult = true;
  void Function()? activeCancel;

  @override
  Future<RemoteListing> browseRemoteDirectory({
    String? peerId,
    String folder = '',
    String query = '',
    String? category,
    RemoteSortField? sort,
    RemoteSortOrder? order,
    int offset = 0,
    int limit = 200,
  }) async {
    final call = _BrowseCall(
      folder: folder,
      query: query,
      category: category,
      sort: sort ?? RemoteSortField.modified,
      order: order ?? RemoteSortOrder.desc,
      offset: offset,
      limit: limit,
    );
    browseCalls.add(call);
    final handler = browseHandler;
    if (handler == null) {
      return _listing(const <RemoteFileEntry>[]);
    }
    return handler(call);
  }

  @override
  Future<RemoteDownloadProbe> probeRemoteDownload(
    RemoteFileEntry entry, {
    String? peerId,
  }) async {
    final handler = probeHandler;
    if (handler != null) {
      return handler(entry);
    }
    return RemoteDownloadProbe(
      targetPath: '/downloads/${entry.fileName}',
      conflictPath: '/downloads/conflict_${entry.fileName}',
      exists: false,
    );
  }

  @override
  Future<RemoteDownloadResult> downloadRemoteFileWithPolicy(
    RemoteFileEntry entry, {
    String? peerId,
    void Function(int receivedBytes, int totalBytes, double speed)? onProgress,
    RemoteDownloadConflictPolicy policy =
        RemoteDownloadConflictPolicy.overwrite,
  }) async {
    downloadPolicies.add(policy);
    final handler = downloadHandler;
    if (handler != null) {
      return handler(entry, policy, onProgress);
    }
    final path = '/downloads/${entry.fileName}';
    onProgress?.call(entry.size, entry.size, 100);
    return RemoteDownloadResult(path: path, requestedPath: path);
  }

  @override
  Future<String> uploadFileToRemote({
    required String localPath,
    String? peerId,
    FileCategory? category,
    String? targetFolder,
    void Function(int sentBytes, int totalBytes, double speed)? onProgress,
  }) async {
    uploadCalls.add(
      _UploadCall(
        localPath: localPath,
        targetFolder: targetFolder,
        category: category,
      ),
    );
    final handler = uploadHandler;
    if (handler != null) {
      return handler(localPath, targetFolder, category, onProgress);
    }
    onProgress?.call(10, 10, 100);
    final prefix = targetFolder == null || targetFolder.isEmpty
        ? 'documents'
        : targetFolder;
    return '$prefix/${p.basename(localPath)}';
  }

  @override
  Future<String> createRemoteFolder({
    required String parentFolder,
    required String name,
    String? peerId,
  }) async {
    return parentFolder.isEmpty ? name : '$parentFolder/$name';
  }

  @override
  Future<String> renameRemoteEntry({
    required RemoteFileEntry entry,
    required String newName,
    String? peerId,
  }) async {
    final dir = p.posix.dirname(entry.relativePath);
    return dir == '.' ? newName : '$dir/$newName';
  }

  @override
  Future<void> deleteRemoteEntry(
    RemoteFileEntry entry, {
    String? peerId,
  }) async {
    deletedEntries.add(entry);
  }

  @override
  Future<String> renameRemoteFolder({
    required String path,
    required String newName,
    String? peerId,
  }) async {
    final dir = p.posix.dirname(path);
    return dir == '.' ? newName : '$dir/$newName';
  }

  @override
  Future<void> deleteRemoteFolder({
    required String path,
    bool recursive = false,
    String? peerId,
  }) async {
    deletedFolders.add(path);
  }

  @override
  Future<bool> isRemoteQueueAutoEnabled() async => queueAuto;

  @override
  Future<int> processRemoteQueue({
    String? peerId,
    bool includeFailed = false,
    bool ignoreBackoff = false,
  }) async {
    processQueueCalls++;
    final filterPeer = (peerId ?? '').trim();
    final rows = await testDb.getRemoteQueueEntries();
    for (final row in rows) {
      if (filterPeer.isNotEmpty && row.peerId != filterPeer) {
        continue;
      }
      if (row.status != 'pending' && row.status != 'failed') {
        continue;
      }
      await testDb.deleteRemoteQueueEntry(row.id);
    }
    return processQueueResult;
  }

  @override
  Future<bool> retryRemoteQueueEntry(int id, {bool runNow = true}) async {
    retriedQueueIds.add(id);
    if (retryQueueResult) {
      await testDb.deleteRemoteQueueEntry(id);
    }
    return retryQueueResult;
  }

  @override
  Future<void> clearRemoteQueue({String? peerId}) async {
    final filterPeer = (peerId ?? '').trim();
    final rows = await testDb.getRemoteQueueEntries();
    for (final row in rows) {
      if (filterPeer.isNotEmpty && row.peerId != filterPeer) {
        continue;
      }
      await testDb.deleteRemoteQueueEntry(row.id);
    }
  }

  @override
  Future<bool> cancelActiveRemoteTransfer({
    String? remoteRelativePath,
    String? localPath,
  }) async {
    cancelCalls.add('${remoteRelativePath ?? ''}|${localPath ?? ''}');
    activeCancel?.call();
    return true;
  }
}

AppServices _servicesWithEngine(AppServices base, SyncEngine engine) {
  return AppServices(
    db: base.db,
    crypto: base.crypto,
    secretStore: base.secretStore,
    discovery: base.discovery,
    pairing: base.pairing,
    server: base.server,
    client: base.client,
    scanner: base.scanner,
    engine: engine,
    auth: base.auth,
    vault: base.vault,
    contacts: base.contacts,
    clipboard: base.clipboard,
    chat: base.chat,
    notificationMirror: base.notificationMirror,
    wifiDirect: base.wifiDirect,
    cleaner: base.cleaner,
    duplicateFinder: base.duplicateFinder,
    diagnostics: base.diagnostics,
    healthCheck: base.healthCheck,
    update: base.update,
    shareListener: base.shareListener,
    backgroundService: base.backgroundService,
    trayService: base.trayService,
    autoSync: base.autoSync,
    webAccess: base.webAccess,
    deviceControl: base.deviceControl,
    rules: base.rules,
    ruleAutomation: base.ruleAutomation,
    photoBackup: base.photoBackup,
    quickShare: base.quickShare,
    voiceCall: base.voiceCall,
    relay: base.relay,
    vaultBridge: base.vaultBridge,
    securityAudit: base.securityAudit,
    backup: base.backup,
    backupScheduler: base.backupScheduler,
    selfHealing: base.selfHealing,
    crashReporting: base.crashReporting,
    dbEncryption: base.dbEncryption,
    deviceName: base.deviceName,
    deviceId: base.deviceId,
    isAndroid: base.isAndroid,
    isWindows: base.isWindows,
    onShutdown: base.onShutdown,
  );
}

Future<void> _flushUi(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 20));
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 40)),
  );
  await tester.pump(const Duration(milliseconds: 250));
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 20)),
  );
  await tester.pump(const Duration(milliseconds: 50));
}

Future<void> _pumpDialog(
  WidgetTester tester,
  AppServices services,
  Widget dialog, {
  double width = 411,
  double height = 915,
}) async {
  tester.view.physicalSize = Size(width * 2.625, height * 2.625);
  tester.view.devicePixelRatio = 2.625;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [appServicesProvider.overrideWithValue(services)],
      child: MaterialApp(
        locale: const Locale('ru'),
        supportedLocales: const <Locale>[
          Locale('ru'),
          Locale('en'),
          Locale('de'),
          Locale('es'),
        ],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        theme: buildLanSyncTheme(Brightness.light),
        home: Scaffold(body: dialog),
      ),
    ),
  );
  await _flushUi(tester);
}
