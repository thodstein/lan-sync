import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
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

Future<File> _writeFile(Directory dir, String name, List<int> bytes) async {
  final file = File(p.join(dir.path, name));
  await file.writeAsBytes(bytes, flush: true);
  return file;
}

Future<File> _sparseFile(Directory dir, String name, int length) async {
  final file = File(p.join(dir.path, name));
  final raf = await file.open(mode: FileMode.write);
  try {
    await raf.truncate(length);
  } finally {
    await raf.close();
  }
  return file;
}

Future<void> _cleanupReceivedPaths(Iterable<String> paths) async {
  for (final path in paths) {
    try {
      final file = File(path);
      if (await file.exists()) {
        await file.delete();
      }
      final part = File('$path.part');
      if (await part.exists()) {
        await part.delete();
      }
      final parent = Directory(p.dirname(path));
      if (await parent.exists() &&
          await parent.list(followLinks: false).isEmpty) {
        await parent.delete();
      }
    } catch (_) {}
  }
}

class _ClipboardHarness {
  _ClipboardHarness._({
    required this.dbA,
    required this.dbB,
    required this.serverB,
    required this.engineB,
    required this.serviceA,
    required this.serviceB,
    required this.portA,
    required this.portB,
    required this.clientConn,
    required this.serverConn,
    required this.tempDir,
  });

  final AppDatabase dbA;
  final AppDatabase dbB;
  final TransportServer serverB;
  final SyncEngine engineB;
  final LanClipboardService serviceA;
  final LanClipboardService serviceB;
  final InMemoryClipboardPort portA;
  final InMemoryClipboardPort portB;
  final SecureConnection clientConn;
  final SecureConnection serverConn;
  final Directory tempDir;

  static Future<_ClipboardHarness> create({DateTime Function()? clock}) async {
    final tempDir = await Directory.systemTemp.createTemp(
      'lansync_clipboard_rich_',
    );
    final dbA = AppDatabase(NativeDatabase.memory());
    final dbB = AppDatabase(NativeDatabase.memory());
    final cryptoA = CryptoService(secretStore: InMemorySecretStore());
    final cryptoB = CryptoService(secretStore: InMemorySecretStore());
    final idA = await cryptoA.loadOrCreateIdentity();
    final idB = await cryptoB.loadOrCreateIdentity();
    final port = await _freePort();
    await dbA.upsertPairedDevice(
      name: 'Phone',
      platform: 'android',
      publicKey: idB.ed25519PublicKeyBase64,
      lastIp: '127.0.0.1',
      port: port,
    );
    await dbB.upsertPairedDevice(
      name: 'PC',
      platform: 'windows',
      publicKey: idA.ed25519PublicKeyBase64,
      lastIp: '127.0.0.1',
      port: port,
    );
    final serverB = TransportServer(
      crypto: cryptoB,
      localName: 'Phone',
      localPlatform: 'android',
      lookupPairedPeer: (deviceId) => lookupPairedPeer(dbB, deviceId),
      onPairChannel: (_) async {},
      port: port,
    );
    final clientB = TransportClient(
      crypto: cryptoB,
      localName: 'Phone',
      localPlatform: 'android',
      lookupPairedPeer: (deviceId) => lookupPairedPeer(dbB, deviceId),
    );
    final scannerB = FileScanner(
      db: dbB,
      crypto: cryptoB,
      isAndroidOverride: true,
      isWindowsOverride: false,
      documentsDirProvider: () async => tempDir,
      externalStorageDirProvider: () async => tempDir,
    );
    final discoveryB = DiscoveryService(
      db: dbB,
      crypto: cryptoB,
      localName: 'Phone',
      localPlatform: 'android',
      port: port,
    );
    final engineB = SyncEngine(
      db: dbB,
      crypto: cryptoB,
      scanner: scannerB,
      server: serverB,
      client: clientB,
      discovery: discoveryB,
      localName: 'Phone',
      localPlatform: 'android',
      localIsPcOverride: false,
    );
    final portA = InMemoryClipboardPort();
    final portB = InMemoryClipboardPort();
    final serviceA = LanClipboardService(
      db: dbA,
      clipboard: portA,
      clock: clock,
    );
    final serviceB = LanClipboardService(
      db: dbB,
      clipboard: portB,
      clock: clock,
    );
    engineB.attachServices(clipboardService: serviceB);
    await serverB.start();
    await engineB.initialize();
    final serverConnFuture = serverB.connections.first;
    final clientA = TransportClient(
      crypto: cryptoA,
      localName: 'PC',
      localPlatform: 'windows',
      lookupPairedPeer: (deviceId) => lookupPairedPeer(dbA, deviceId),
    );
    final clientConn = await clientA.connect(
      host: '127.0.0.1',
      port: port,
      expectedDeviceId: idB.deviceId,
    );
    final serverConn = await serverConnFuture.timeout(
      const Duration(seconds: 5),
    );
    serviceA.setActiveConnection(clientConn);
    return _ClipboardHarness._(
      dbA: dbA,
      dbB: dbB,
      serverB: serverB,
      engineB: engineB,
      serviceA: serviceA,
      serviceB: serviceB,
      portA: portA,
      portB: portB,
      clientConn: clientConn,
      serverConn: serverConn,
      tempDir: tempDir,
    );
  }

  Future<void> dispose() async {
    try {
      await serviceA.dispose();
    } catch (_) {}
    try {
      await serviceB.dispose();
    } catch (_) {}
    try {
      await engineB.dispose();
    } catch (_) {}
    try {
      await serverB.dispose();
    } catch (_) {}
    try {
      await clientConn.close();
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ClipboardPort 2.0', () {
    test('InMemoryClipboardPort: текст, изображение, файлы и clear', () async {
      final dir = await Directory.systemTemp.createTemp('lansync_port_test_');
      try {
        final image = await _writeFile(dir, 'pic.png', <int>[1, 2, 3, 4]);
        final file = await _writeFile(dir, 'doc.txt', utf8.encode('hello'));
        final port = InMemoryClipboardPort();
        expect(await port.readRich(), isNull);
        expect(await port.read(), isNull);

        await port.write('plain text');
        expect(await port.read(), 'plain text');
        final textSnapshot = await port.readRich();
        expect(textSnapshot?.kind, ClipboardPayloadKind.text);
        expect(textSnapshot?.text, 'plain text');

        await port.writeImage(image.path, 'image/png');
        expect(await port.read(), isNull);
        final imageSnapshot = await port.readRich();
        expect(imageSnapshot?.kind, ClipboardPayloadKind.image);
        expect(imageSnapshot?.image?.path, image.path);
        expect(imageSnapshot?.image?.mime, 'image/png');
        expect(imageSnapshot?.image?.size, 4);
        expect(imageSnapshot?.availableKinds, {ClipboardPayloadKind.image});

        await port.writeFiles([file.path, image.path]);
        final filesSnapshot = await port.readRich();
        expect(filesSnapshot?.kind, ClipboardPayloadKind.files);
        expect(filesSnapshot?.files.map((entry) => entry.name).toList(), [
          'doc.txt',
          'pic.png',
        ]);
        expect(filesSnapshot?.files.first.size, 5);

        await port.clear();
        expect(await port.readRich(), isNull);
        expect(await port.read(), isNull);
      } finally {
        await dir.delete(recursive: true);
      }
    });

    test(
      'SystemClipboardPort: без нативного канала текст работает, rich — нет',
      () async {
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        String? clipboardText;
        messenger.setMockMethodCallHandler(SystemChannels.platform, (
          call,
        ) async {
          if (call.method == 'Clipboard.setData') {
            clipboardText =
                (call.arguments as Map<Object?, Object?>)['text'] as String?;
            return null;
          }
          if (call.method == 'Clipboard.getData') {
            return clipboardText == null
                ? null
                : <String, dynamic>{'text': clipboardText};
          }
          return null;
        });
        addTearDown(
          () =>
              messenger.setMockMethodCallHandler(SystemChannels.platform, null),
        );
        const port = SystemClipboardPort();
        await port.write('hello');
        expect(await port.read(), 'hello');
        await port.writeText('rich text');
        expect(await port.read(), 'rich text');
        expect(await port.readRich(), isNull);
        await expectLater(
          port.writeImage('x.png', 'image/png'),
          throwsA(isA<ClipboardException>()),
        );
        await expectLater(
          port.writeFiles(['x.txt']),
          throwsA(isA<ClipboardException>()),
        );
        await port.clear();
        expect(clipboardText, '');
      },
    );

    test('SystemClipboardPort: чтение rich-снимка через канал', () async {
      const channel = MethodChannel('lan_sync/clipboard');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method == 'readClipboard') {
          return <String, dynamic>{
            'kind': 'image',
            'image': <String, dynamic>{
              'path': '/tmp/clip.png',
              'mime': 'image/png',
              'size': 123,
              'width': 10,
              'height': 20,
            },
          };
        }
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      const port = SystemClipboardPort();
      final snapshot = await port.readRich();
      expect(snapshot?.kind, ClipboardPayloadKind.image);
      expect(snapshot?.image?.path, '/tmp/clip.png');
      expect(snapshot?.image?.mime, 'image/png');
      expect(snapshot?.image?.size, 123);
      expect(snapshot?.image?.width, 10);
      expect(snapshot?.image?.height, 20);

      await port.writeImage('/tmp/clip.png', 'image/png');
      await port.writeFiles(['/tmp/a.txt']);
      await port.clear();
      expect(
        calls,
        containsAll(<String>[
          'readClipboard',
          'writeClipboardImage',
          'writeClipboardFiles',
          'clearClipboard',
        ]),
      );
    });

    test(
      'readCurrentClipboard/pasteClipboardSnapshot/sendSnapshot без соединения',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        final port = InMemoryClipboardPort();
        final service = LanClipboardService(db: db, clipboard: port);
        final dir = await Directory.systemTemp.createTemp('lansync_clip_snap_');
        try {
          expect(await service.readCurrentClipboard(), isNull);
          final file = await _writeFile(dir, 'a.txt', utf8.encode('abc'));
          final filesSnapshot = ClipboardSnapshot(
            kind: ClipboardPayloadKind.files,
            files: <ClipboardFilePayload>[
              ClipboardFilePayload(path: file.path, name: 'a.txt', size: 3),
            ],
          );
          await service.pasteClipboardSnapshot(filesSnapshot);
          final readFiles = await service.readCurrentClipboard();
          expect(readFiles?.kind, ClipboardPayloadKind.files);
          expect(readFiles?.files.single.name, 'a.txt');

          await service.pasteClipboardSnapshot(
            const ClipboardSnapshot(
              kind: ClipboardPayloadKind.text,
              text: 'Простой текст',
            ),
          );
          expect(
            (await service.readCurrentClipboard())?.kind,
            ClipboardPayloadKind.text,
          );
          await expectLater(
            service.sendSnapshot(filesSnapshot),
            throwsA(isA<ClipboardException>()),
          );

          await service.pasteClipboardSnapshot(
            ClipboardSnapshot(
              kind: ClipboardPayloadKind.image,
              image: ClipboardImagePayload(path: file.path, mime: 'image/png'),
            ),
          );
          expect(
            (await service.readCurrentClipboard())?.kind,
            ClipboardPayloadKind.image,
          );
        } finally {
          await service.dispose();
          await db.close();
          await dir.delete(recursive: true);
        }
      },
    );

    test('ClipboardEvent: расширенные поля kind/size/fileCount', () {
      final event = ClipboardEvent(
        text: '',
        receivedAt: DateTime.utc(2026),
        outgoing: false,
        autoClearedAfterSeconds: 30,
        kind: ClipboardPayloadKind.files,
        fileName: 'a.txt',
        fileCount: 2,
        size: 100,
      );
      expect(event.kind, ClipboardPayloadKind.files);
      expect(event.fileName, 'a.txt');
      expect(event.fileCount, 2);
      expect(event.size, 100);
      expect(event.isUrl, isFalse);
    });
  });

  group('LAN Clipboard 2.0: E2EE loopback', () {
    test(
      'sendImage: приём, SHA/размер, история, логи без путей и TTL-очистка',
      () async {
        final harness = await _ClipboardHarness.create();
        final cleanupPaths = <String>[];
        try {
          await harness.serviceB.setAutoReceiveFilesEnabled(true);
          await harness.dbB.updateSettings(
            const AppSettingsCompanion(clipboardAutoClearSeconds: Value(2)),
          );
          final image = await _writeFile(harness.tempDir, 'photo.png', <int>[
            0x89,
            0x50,
            0x4E,
            0x47,
            1,
            2,
            3,
            4,
          ]);
          await harness.serviceA.sendImage(image.path);

          final snapshot = await harness.portB.readRich();
          expect(snapshot?.kind, ClipboardPayloadKind.image);
          final receivedPath = snapshot!.image!.path;
          cleanupPaths.add(receivedPath);
          expect(await File(receivedPath).readAsBytes(), <int>[
            0x89,
            0x50,
            0x4E,
            0x47,
            1,
            2,
            3,
            4,
          ]);
          expect(snapshot.image!.mime, 'image/png');
          expect(snapshot.image!.size, 8);

          expect(harness.serviceB.history, hasLength(1));
          final incoming = harness.serviceB.history.first;
          expect(incoming.kind, ClipboardPayloadKind.image);
          expect(incoming.imageName, 'photo.png');
          expect(incoming.size, 8);
          expect(incoming.outgoing, isFalse);
          expect(incoming.text, isEmpty);

          expect(harness.serviceA.history, hasLength(1));
          final outgoing = harness.serviceA.history.first;
          expect(outgoing.kind, ClipboardPayloadKind.image);
          expect(outgoing.outgoing, isTrue);
          expect(outgoing.imageName, 'photo.png');

          final logsB = await harness.dbB.getLogs();
          expect(
            logsB.any((log) => log.message.contains('Изображение получено')),
            isTrue,
          );
          expect(
            logsB.every(
              (log) =>
                  !log.message.contains(harness.tempDir.path) &&
                  !log.message.contains('clipboard_incoming') &&
                  !log.fileName.contains(harness.tempDir.path),
            ),
            isTrue,
          );

          // TTL 2 с: буфер очищается, временный файл удаляется.
          await Future<void>.delayed(const Duration(seconds: 3));
          expect(await harness.portB.readRich(), isNull);
          expect(await File(receivedPath).exists(), isFalse);
        } finally {
          await _cleanupReceivedPaths(cleanupPaths);
          await harness.dispose();
        }
      },
    );

    test(
      'sendImage: отклонение без opt-in, временные файлы не остаются',
      () async {
        final harness = await _ClipboardHarness.create();
        try {
          final image = await _writeFile(harness.tempDir, 'secret.png', <int>[
            1,
            2,
            3,
          ]);
          await expectLater(
            harness.serviceA.sendImage(image.path),
            throwsA(
              isA<ClipboardException>().having(
                (error) => error.message,
                'message',
                contains('отключён'),
              ),
            ),
          );
          expect(await harness.portB.readRich(), isNull);
          expect(harness.serviceB.history, isEmpty);
          final root = Directory(
            p.join(Directory.systemTemp.path, 'lan_sync_clipboard_incoming'),
          );
          if (await root.exists()) {
            final leftovers = await root
                .list(recursive: true, followLinks: false)
                .where(
                  (entity) =>
                      entity is File && p.basename(entity.path) == 'secret.png',
                )
                .toList();
            expect(leftovers, isEmpty);
          }
        } finally {
          await harness.dispose();
        }
      },
    );

    test(
      'handleIncomingFile: без согласия файл удаляется, событие не пишется',
      () async {
        final harness = await _ClipboardHarness.create();
        try {
          final temp = await _writeFile(harness.tempDir, 'incoming.bin', <int>[
            9,
            8,
            7,
          ]);
          await expectLater(
            harness.serviceB.handleIncomingFile(
              null,
              filePath: temp.path,
              kind: 'file',
              fileName: 'incoming.bin',
              mime: 'application/octet-stream',
              size: 3,
            ),
            throwsA(isA<ClipboardException>()),
          );
          expect(await temp.exists(), isFalse);
          expect(await harness.portB.readRich(), isNull);
          expect(harness.serviceB.history, isEmpty);
          final logs = await harness.dbB.getLogs();
          expect(logs.any((log) => log.message.contains('отключён')), isTrue);
        } finally {
          await harness.dispose();
        }
      },
    );

    test(
      'sendFiles: пакет файлов приходит целиком и попадает в буфер',
      () async {
        final harness = await _ClipboardHarness.create();
        final cleanupPaths = <String>[];
        try {
          await harness.serviceB.setAutoReceiveFilesEnabled(true);
          final first = await _writeFile(
            harness.tempDir,
            'a.txt',
            utf8.encode('alpha'),
          );
          final second = await _writeFile(harness.tempDir, 'b.bin', <int>[
            0,
            1,
            2,
            3,
            4,
          ]);
          await harness.serviceA.sendFiles([first.path, second.path]);

          final snapshot = await harness.portB.readRich();
          expect(snapshot?.kind, ClipboardPayloadKind.files);
          expect(snapshot!.files.map((file) => file.name).toList(), [
            'a.txt',
            'b.bin',
          ]);
          cleanupPaths.addAll(snapshot.files.map((file) => file.path));
          expect(await File(snapshot.files[0].path).readAsString(), 'alpha');
          expect(await File(snapshot.files[1].path).readAsBytes(), <int>[
            0,
            1,
            2,
            3,
            4,
          ]);

          expect(harness.serviceA.history, hasLength(1));
          expect(
            harness.serviceA.history.first.kind,
            ClipboardPayloadKind.files,
          );
          expect(harness.serviceA.history.first.fileCount, 2);
          expect(harness.serviceA.history.first.size, 10);
          expect(harness.serviceB.history, hasLength(2));
          expect(
            harness.serviceB.history.every(
              (event) => event.kind == ClipboardPayloadKind.files,
            ),
            isTrue,
          );
          final logs = await harness.dbB.getLogs();
          expect(
            logs.where((log) => log.message.contains('Файл получен')),
            isNotEmpty,
          );
          expect(
            logs.every(
              (log) =>
                  !log.message.contains(harness.tempDir.path) &&
                  !log.message.contains('clipboard_incoming'),
            ),
            isTrue,
          );
        } finally {
          await _cleanupReceivedPaths(cleanupPaths);
          await harness.dispose();
        }
      },
    );

    test('лимиты отправки: изображение, количество, размер и сумма', () async {
      final harness = await _ClipboardHarness.create();
      try {
        // Файлы-заглушки создаются через truncate; удаляем их сразу после
        // проверки, чтобы тест не занимал сотни мегабайт на диске.
        final bigImage = await _sparseFile(
          harness.tempDir,
          'big.png',
          LanClipboardService.maxClipboardImageBytes + 1,
        );
        await expectLater(
          harness.serviceA.sendImage(bigImage.path),
          throwsA(
            isA<ClipboardException>().having(
              (error) => error.message,
              'message',
              contains('16 МБ'),
            ),
          ),
        );
        await bigImage.delete();

        final many = <String>[];
        for (var i = 0; i < LanClipboardService.maxClipboardFiles + 1; i++) {
          final file = await _writeFile(harness.tempDir, 'f$i.txt', <int>[i]);
          many.add(file.path);
        }
        await expectLater(
          harness.serviceA.sendFiles(many),
          throwsA(
            isA<ClipboardException>().having(
              (error) => error.message,
              'message',
              contains('20'),
            ),
          ),
        );

        final huge = await _sparseFile(
          harness.tempDir,
          'huge.bin',
          LanClipboardService.maxClipboardFileBytes + 1,
        );
        await expectLater(
          harness.serviceA.sendFiles([huge.path]),
          throwsA(
            isA<ClipboardException>().having(
              (error) => error.message,
              'message',
              contains('100 МБ'),
            ),
          ),
        );
        await huge.delete();

        // Суммарный лимит проверяется до отправки; достаточно одного файла
        // 70 МБ, переданного в списке трижды.
        final chunk = await _sparseFile(
          harness.tempDir,
          'c1.bin',
          70 * 1024 * 1024,
        );
        await expectLater(
          harness.serviceA.sendFiles([chunk.path, chunk.path, chunk.path]),
          throwsA(
            isA<ClipboardException>().having(
              (error) => error.message,
              'message',
              contains('200 МБ'),
            ),
          ),
        );
        await chunk.delete();
      } finally {
        await harness.dispose();
      }
    });

    test('RPC clipboard_file_begin: валидация id/имени/размера/SHA и path traversal', () async {
      final harness = await _ClipboardHarness.create();
      try {
        final sha = 'a' * 64;
        Future<Map<String, dynamic>> begin(Map<String, dynamic> params) =>
            harness.clientConn.request('clipboard_file_begin', params: params);

        // opt-in приёма файлов выключен по умолчанию.
        var response = await begin(<String, dynamic>{
          'transferId': 'transfer1',
          'kind': 'file',
          'fileName': 'ok.txt',
          'mime': 'text/plain',
          'size': 1,
          'sha256': sha,
        });
        expect(response['ok'], isFalse);
        expect('${response['error']}', contains('отключён'));

        await harness.serviceB.setAutoReceiveFilesEnabled(true);

        for (final badName in <String>[
          '../evil.txt',
          '..\\evil.txt',
          'sub/dir.txt',
          '..',
        ]) {
          response = await begin(<String, dynamic>{
            'transferId': 'transfer2',
            'kind': 'file',
            'fileName': badName,
            'mime': 'text/plain',
            'size': 1,
            'sha256': sha,
          });
          expect(response['ok'], isFalse, reason: badName);
          expect('${response['error']}', contains('имя'));
        }

        response = await begin(<String, dynamic>{
          'transferId': '../bad',
          'kind': 'file',
          'fileName': 'ok.txt',
          'mime': 'text/plain',
          'size': 1,
          'sha256': sha,
        });
        expect(response['ok'], isFalse);
        expect('${response['error']}', contains('идентификатор'));

        response = await begin(<String, dynamic>{
          'transferId': 'transfer3',
          'kind': 'file',
          'fileName': 'ok.txt',
          'mime': 'text/plain',
          'size': 1,
          'sha256': 'short',
        });
        expect(response['ok'], isFalse);
        expect('${response['error']}', contains('контрольная'));

        response = await begin(<String, dynamic>{
          'transferId': 'transfer4',
          'kind': 'image',
          'fileName': 'big.png',
          'mime': 'image/png',
          'size': LanClipboardService.maxClipboardImageBytes + 1,
          'sha256': sha,
        });
        expect(response['ok'], isFalse);
        expect('${response['error']}', contains('16 МБ'));

        response = await begin(<String, dynamic>{
          'transferId': 'transfer5',
          'kind': 'video',
          'fileName': 'ok.txt',
          'mime': 'text/plain',
          'size': 1,
          'sha256': sha,
        });
        expect(response['ok'], isFalse);

        response = await harness.clientConn.request(
          'clipboard_file_finish',
          params: <String, dynamic>{'transferId': 'missing'},
        );
        expect(response['ok'], isFalse);
      } finally {
        await harness.dispose();
      }
    });

    test(
      'handleIncomingFile: path traversal, лимит и TTL истории/удаление temp',
      () async {
        final harness = await _ClipboardHarness.create(clock: () => _now);
        try {
          await harness.serviceB.setAutoReceiveFilesEnabled(true);
          final temp = await _writeFile(harness.tempDir, 'payload.bin', <int>[
            1,
            2,
            3,
          ]);
          await expectLater(
            harness.serviceB.handleIncomingFile(
              null,
              filePath: temp.path,
              kind: 'file',
              fileName: '../evil.bin',
              size: 3,
            ),
            throwsA(isA<ClipboardException>()),
          );
          expect(await temp.exists(), isFalse);

          final okFile = await _writeFile(harness.tempDir, 'ok.bin', <int>[
            4,
            5,
            6,
          ]);
          await harness.serviceB.handleIncomingFile(
            null,
            filePath: okFile.path,
            kind: 'file',
            fileName: 'ok.bin',
            size: 3,
            mime: 'application/octet-stream',
          );
          expect(harness.serviceB.history, hasLength(1));
          expect(
            harness.serviceB.history.first.kind,
            ClipboardPayloadKind.files,
          );
          final snapshot = await harness.portB.readRich();
          expect(snapshot?.kind, ClipboardPayloadKind.files);
          _now = _now.add(const Duration(hours: 25));
          expect(harness.serviceB.history, isEmpty);
        } finally {
          _now = DateTime.utc(2026, 12, 26, 10);
          await harness.dispose();
        }
      },
    );

    test(
      'tickAutoSend: rich opt-in, защита от повторов и фильтр секретов',
      () async {
        final harness = await _ClipboardHarness.create();
        final cleanupPaths = <String>[];
        try {
          await harness.serviceB.setAutoReceiveFilesEnabled(true);
          final image = await _writeFile(harness.tempDir, 'auto.png', <int>[
            0x89,
            0x50,
            0x4E,
            0x47,
            9,
            9,
          ]);
          await harness.serviceA.setAutoSendEnabled(true);
          await harness.portA.writeImage(image.path, 'image/png');
          // Rich-автоотправка выключена по умолчанию.
          expect(await harness.serviceA.tickAutoSend(), isFalse);
          expect(harness.serviceB.history, isEmpty);

          await harness.serviceA.setAutoSendFilesEnabled(true);
          expect(await harness.serviceA.tickAutoSend(), isTrue);
          final snapshot = await harness.portB.readRich();
          expect(snapshot?.kind, ClipboardPayloadKind.image);
          final receivedPath = snapshot!.image!.path;
          cleanupPaths.add(receivedPath);
          expect(await File(receivedPath).readAsBytes(), <int>[
            0x89,
            0x50,
            0x4E,
            0x47,
            9,
            9,
          ]);

          // Тот же буфер повторно не отправляется.
          expect(await harness.serviceA.tickAutoSend(), isFalse);

          // Текстовый фильтр секретов сохранён.
          await harness.portA.write('password: VerySecret123');
          expect(await harness.serviceA.tickAutoSend(), isFalse);
          await harness.portA.write('Обычный текст для автоотправки');
          expect(await harness.serviceA.tickAutoSend(), isTrue);
          await Future<void>.delayed(const Duration(milliseconds: 150));
          expect(
            harness.serviceB.history.any(
              (event) =>
                  event.kind == ClipboardPayloadKind.text &&
                  event.text.contains('Обычный текст'),
            ),
            isTrue,
          );
          final logs = await harness.dbB.getLogs();
          expect(
            logs.every((log) => !log.message.contains('VerySecret123')),
            isTrue,
          );
        } finally {
          await _cleanupReceivedPaths(cleanupPaths);
          await harness.dispose();
        }
      },
    );

    test('dispose: отменяет таймеры автоочистки и watcher', () async {
      final harness = await _ClipboardHarness.create();
      final cleanupPaths = <String>[];
      try {
        await harness.serviceB.setAutoReceiveFilesEnabled(true);
        await harness.dbB.updateSettings(
          const AppSettingsCompanion(clipboardAutoClearSeconds: Value(1)),
        );
        final temp = await _writeFile(harness.tempDir, 'd.png', <int>[1, 2, 3]);
        await harness.serviceB.handleIncomingFile(
          null,
          filePath: temp.path,
          kind: 'image',
          fileName: 'd.png',
          mime: 'image/png',
          size: 3,
        );
        final receivedPath = (await harness.portB.readRich())!.image!.path;
        cleanupPaths.add(receivedPath);
        harness.serviceB.startAutoSendWatcher(
          interval: const Duration(milliseconds: 50),
        );
        await harness.serviceB.dispose();
        await Future<void>.delayed(const Duration(milliseconds: 1300));
        // Таймер очистки отменён: буфер и файл остались до истечения TTL
        // (dispose не удаляет файлы, которые ещё может использовать буфер).
        expect(await harness.portB.readRich(), isNotNull);
        expect(await File(receivedPath).exists(), isTrue);
      } finally {
        await _cleanupReceivedPaths(cleanupPaths);
        await harness.dispose();
      }
    });

    test(
      'текстовая регрессия: clipboard_push и sendText по loopback',
      () async {
        final harness = await _ClipboardHarness.create();
        try {
          await harness.serviceA.sendText('Текстовый буфер v2');
          expect(harness.serviceA.history.first.text, 'Текстовый буфер v2');
          expect(harness.serviceB.history, hasLength(1));
          expect(harness.serviceB.history.first.text, 'Текстовый буфер v2');
          expect(await harness.portB.read(), 'Текстовый буфер v2');
        } finally {
          await harness.dispose();
        }
      },
    );
  });
}

DateTime _now = DateTime.utc(2026, 12, 26, 10);
