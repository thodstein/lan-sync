import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/network/web/web_access_service.dart';
import 'package:lan_sync/sync/scanner/file_scanner.dart';
import 'package:path/path.dart' as p;

Future<FileIndexEntry> _addIndexedFile(
  AppDatabase db,
  Directory dir, {
  String relativePath = 'documents/2026/12/report.txt',
  String category = 'documents',
  String content = 'hello-share',
  String syncState = 'synced',
  bool createOnDisk = true,
}) async {
  final absolutePath = p.joinAll(<String>[
    dir.path,
    ...relativePath.split('/'),
  ]);
  if (createOnDisk) {
    final file = File(absolutePath);
    await file.parent.create(recursive: true);
    await file.writeAsString(content);
  }
  return db.upsertIndexEntry(
    relativePath: relativePath,
    absolutePath: absolutePath,
    category: category,
    size: utf8.encode(content).length,
    modifiedAt: DateTime.utc(2026, 12, 22, 12),
    sha256: 'sha-$relativePath',
    syncState: syncState,
  );
}

void main() {
  group('Безопасные ссылки для скачивания', () {
    test(
      'создание ссылки: поля, формат токена, персистентность и валидация',
      () async {
        final dir = await Directory.systemTemp.createTemp('lansync_share_');
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(() async {
          await db.close();
          if (await dir.exists()) {
            await dir.delete(recursive: true);
          }
        });
        var now = DateTime.utc(2026, 12, 22, 12);
        await _addIndexedFile(db, dir);
        final service = ShareLinkService(db: db, clock: () => now);
        final link = await service.create(
          relativePath: 'documents/2026/12/report.txt',
          ttl: const Duration(hours: 1),
          maxDownloads: 2,
        );

        expect(link.id, startsWith('link-'));
        expect(link.token, hasLength(ShareLinkService.tokenLength));
        expect(RegExp(r'^[0-9a-f]{32}$').hasMatch(link.token), isTrue);
        expect(ShareLinkService.isWellFormedToken(link.token), isTrue);
        expect(link.urlPath, '/s/${link.token}');
        expect(link.fileName, 'report.txt');
        expect(link.relativePath, 'documents/2026/12/report.txt');
        expect(link.category, 'documents');
        expect(link.sizeBytes, utf8.encode('hello-share').length);
        expect(link.createdAt, now);
        expect(link.expiresAt, now.add(const Duration(hours: 1)));
        expect(link.createdAt.isUtc, isTrue);
        expect(link.expiresAt.isUtc, isTrue);
        expect(link.maxDownloads, 2);
        expect(link.downloadCount, 0);
        expect(link.revoked, isFalse);
        expect(link.lastDownloadedAt, isNull);
        expect(link.isUnlimited, isFalse);
        expect(link.remainingDownloads, 2);
        expect(link.isActive(now), isTrue);
        expect(link.isExpired(now), isFalse);

        // Персистентность: новый экземпляр сервиса на той же БД видит ссылку.
        final second = ShareLinkService(db: db, clock: () => now);
        final listed = await second.list();
        expect(listed.map((item) => item.id), <String>[link.id]);
        final access = await second.authorize(link.token);
        expect(access.isOk, isTrue);
        expect(
          access.absolutePath,
          p.join(dir.path, 'documents', '2026', '12', 'report.txt'),
        );
        expect(access.fileName, 'report.txt');
        expect(access.sizeBytes, utf8.encode('hello-share').length);

        // Валидация параметров и отсутствия файла.
        await expectLater(
          service.create(relativePath: 'documents/2026/12/missing.txt'),
          throwsA(isA<ShareLinkException>()),
        );
        await expectLater(
          service.create(
            relativePath: 'documents/2026/12/report.txt',
            ttl: const Duration(seconds: 30),
          ),
          throwsA(isA<ShareLinkException>()),
        );
        await expectLater(
          service.create(
            relativePath: 'documents/2026/12/report.txt',
            ttl: const Duration(days: 31),
          ),
          throwsA(isA<ShareLinkException>()),
        );
        await expectLater(
          service.create(
            relativePath: 'documents/2026/12/report.txt',
            maxDownloads: ShareLinkService.maxDownloadsLimit + 1,
          ),
          throwsA(isA<ShareLinkException>()),
        );
        await expectLater(
          service.create(
            relativePath: 'documents/2026/12/report.txt',
            maxDownloads: -1,
          ),
          throwsA(isA<ShareLinkException>()),
        );

        await _addIndexedFile(
          db,
          dir,
          relativePath: 'documents/2026/12/deleted.txt',
          syncState: 'deleted',
        );
        await expectLater(
          service.create(relativePath: 'documents/2026/12/deleted.txt'),
          throwsA(isA<ShareLinkException>()),
        );
        await _addIndexedFile(
          db,
          dir,
          relativePath: 'documents/2026/12/failed.txt',
          syncState: 'failed',
        );
        await expectLater(
          service.create(relativePath: 'documents/2026/12/failed.txt'),
          throwsA(isA<ShareLinkException>()),
        );
        await _addIndexedFile(
          db,
          dir,
          relativePath: 'documents/2026/12/ghost.txt',
          createOnDisk: false,
        );
        await expectLater(
          service.create(relativePath: 'documents/2026/12/ghost.txt'),
          throwsA(isA<ShareLinkException>()),
        );

        // Битый JSON в KV не приводит к падению — список считается пустым.
        await db.setKv(KvKeys.shareLinks, '{broken json');
        expect(await service.list(includeInactive: true), isEmpty);
        final fresh = await service.create(
          relativePath: 'documents/2026/12/report.txt',
          category: 'documents',
          ttl: const Duration(minutes: 1),
          maxDownloads: 0,
        );
        expect(fresh.isUnlimited, isTrue);
        expect(fresh.remainingDownloads, isNull);
        expect(fresh.maxDownloads, 0);
        expect(await service.list(), hasLength(1));
      },
    );

    test('authorize: ok, notFound, expired, revoked, downloadLimitReached, fileMissing', () async {
      final dir = await Directory.systemTemp.createTemp('lansync_share_');
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(() async {
        await db.close();
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      });
      var now = DateTime.utc(2026, 12, 22, 12);
      final entry = await _addIndexedFile(db, dir);
      final service = ShareLinkService(db: db, clock: () => now);
      final link = await service.create(
        relativePath: entry.relativePath,
        category: entry.category,
        ttl: const Duration(minutes: 10),
      );

      expect(
        (await service.authorize(link.token)).status,
        ShareLinkAccessStatus.ok,
      );
      // notFound: пустой, некорректный, неизвестный и не нижний регистр.
      expect(
        (await service.authorize('')).status,
        ShareLinkAccessStatus.notFound,
      );
      expect(
        (await service.authorize('short')).status,
        ShareLinkAccessStatus.notFound,
      );
      expect(
        (await service.authorize('0' * 32)).status,
        ShareLinkAccessStatus.notFound,
      );
      expect(
        (await service.authorize(link.token.toUpperCase())).status,
        ShareLinkAccessStatus.notFound,
      );
      expect(
        ShareLinkService.isWellFormedToken(link.token.toUpperCase()),
        isFalse,
      );
      expect(ShareLinkService.isWellFormedToken('0' * 31), isFalse);

      // expired: сдвигаем подменяемые часы за срок действия.
      now = now.add(const Duration(minutes: 11));
      final expired = await service.authorize(link.token);
      expect(expired.status, ShareLinkAccessStatus.expired);
      expect(expired.isOk, isFalse);
      expect(link.isExpired(now), isTrue);
      expect(link.isActive(now), isFalse);

      // revoked.
      now = DateTime.utc(2026, 12, 22, 12);
      final revokedLink = await service.create(
        relativePath: entry.relativePath,
        category: entry.category,
        ttl: const Duration(hours: 1),
      );
      expect(await service.revoke(revokedLink.id), isTrue);
      expect(
        (await service.authorize(revokedLink.token)).status,
        ShareLinkAccessStatus.revoked,
      );
      expect(await service.revoke(revokedLink.id), isFalse);
      expect(await service.revoke('link-unknown'), isFalse);

      // downloadLimitReached.
      final limited = await service.create(
        relativePath: entry.relativePath,
        category: entry.category,
        ttl: const Duration(hours: 1),
        maxDownloads: 1,
      );
      expect(
        (await service.authorize(limited.token)).status,
        ShareLinkAccessStatus.ok,
      );
      expect(limited.remainingDownloads, 1);
      final recorded = await service.recordDownload(limited.id);
      expect(recorded, isNotNull);
      expect(recorded!.downloadCount, 1);
      expect(recorded.lastDownloadedAt, now.toUtc());
      expect(recorded.remainingDownloads, 0);
      expect(recorded.isActive(now), isFalse);
      expect(
        (await service.authorize(limited.token)).status,
        ShareLinkAccessStatus.downloadLimitReached,
      );
      expect(await service.recordDownload(limited.id), isNull);

      // Без ограничения (maxDownloads = 0).
      final unlimited = await service.create(
        relativePath: entry.relativePath,
        category: entry.category,
        ttl: const Duration(hours: 1),
      );
      expect(unlimited.isUnlimited, isTrue);
      final first = await service.recordDownload(unlimited.id);
      final second = await service.recordDownload(unlimited.id);
      expect(first!.downloadCount, 1);
      expect(second!.downloadCount, 2);
      expect(second.remainingDownloads, isNull);
      expect(
        (await service.authorize(unlimited.token)).status,
        ShareLinkAccessStatus.ok,
      );

      // fileMissing: удалили файл с диска, затем запись индекса.
      final missingFile = await service.create(
        relativePath: entry.relativePath,
        category: entry.category,
        ttl: const Duration(hours: 1),
      );
      final file = File(entry.absolutePath);
      await file.delete();
      expect(
        (await service.authorize(missingFile.token)).status,
        ShareLinkAccessStatus.fileMissing,
      );
      await file.writeAsString('hello-share');
      expect(
        (await service.authorize(missingFile.token)).status,
        ShareLinkAccessStatus.ok,
      );
      await db.deleteIndexEntry(entry.id);
      expect(
        (await service.authorize(missingFile.token)).status,
        ShareLinkAccessStatus.fileMissing,
      );
    });

    test('list, revokeAll и prune: фильтрация, сортировка и очистка', () async {
      final dir = await Directory.systemTemp.createTemp('lansync_share_');
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(() async {
        await db.close();
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      });
      var now = DateTime.utc(2026, 12, 22, 12);
      final entry = await _addIndexedFile(db, dir);
      final service = ShareLinkService(db: db, clock: () => now);
      Future<ShareLink> make({Duration ttl = const Duration(hours: 1)}) {
        return service.create(
          relativePath: entry.relativePath,
          category: entry.category,
          ttl: ttl,
          maxDownloads: 5,
        );
      }

      final a = await make();
      now = now.add(const Duration(minutes: 1));
      final b = await make();
      now = now.add(const Duration(minutes: 1));
      final c = await make();

      expect((await service.list()).map((link) => link.id).toList(), <String>[
        c.id,
        b.id,
        a.id,
      ]);
      expect(await service.list(includeInactive: true), hasLength(3));
      expect(await service.hasActiveLinks(), isTrue);

      expect(await service.revoke(b.id), isTrue);
      expect((await service.list()).map((link) => link.id).toList(), <String>[
        c.id,
        a.id,
      ]);
      expect(
        (await service.list(includeInactive: true))
            .map((link) => link.id)
            .toList(),
        <String>[c.id, a.id, b.id],
      );

      // revokeAll отзывает только активные ссылки.
      expect(await service.revokeAll(), 2);
      expect(await service.revokeAll(), 0);
      expect(await service.list(), isEmpty);
      expect(await service.hasActiveLinks(), isFalse);
      expect(await service.list(includeInactive: true), hasLength(3));

      // prune: в пределах grace истёкшие/отозванные ссылки остаются.
      now = DateTime.utc(2026, 12, 22, 12, 7);
      await service.prune();
      expect(await service.list(includeInactive: true), hasLength(3));
      // После expiresAt + grace < now все три удаляются (a, b, c истекли 13:0x).
      now = DateTime.utc(2026, 12, 23, 13, 3);
      await service.prune();
      expect(await service.list(includeInactive: true), isEmpty);

      // Пользовательский grace.
      final d = await make(ttl: const Duration(minutes: 10));
      expect(await service.revoke(d.id), isTrue);
      now = d.expiresAt.add(const Duration(hours: 1));
      await service.prune(grace: const Duration(hours: 1));
      expect(
        (await service.list(includeInactive: true)).map((link) => link.id),
        <String>[d.id],
      );
      now = now.add(const Duration(minutes: 1));
      await service.prune(grace: const Duration(hours: 1));
      expect(await service.list(includeInactive: true), isEmpty);
    });

    test('лимит активных ссылок — maxActiveLinks', () async {
      final dir = await Directory.systemTemp.createTemp('lansync_share_');
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(() async {
        await db.close();
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      });
      final now = DateTime.utc(2026, 12, 22, 12);
      final entry = await _addIndexedFile(db, dir);
      final service = ShareLinkService(db: db, clock: () => now);
      for (var i = 0; i < ShareLinkService.maxActiveLinks; i++) {
        await service.create(
          relativePath: entry.relativePath,
          category: entry.category,
          ttl: const Duration(hours: 1),
        );
      }
      await expectLater(
        service.create(
          relativePath: entry.relativePath,
          category: entry.category,
          ttl: const Duration(hours: 1),
        ),
        throwsA(isA<ShareLinkException>()),
      );
      final active = await service.list();
      expect(active, hasLength(ShareLinkService.maxActiveLinks));
      expect(await service.revoke(active.first.id), isTrue);
      final again = await service.create(
        relativePath: entry.relativePath,
        category: entry.category,
        ttl: const Duration(hours: 1),
      );
      expect(again.isActive(now), isTrue);
    });

    test('веб-доступ без сервиса ссылок: обратная совместимость API', () async {
      final dir = await Directory.systemTemp.createTemp('lansync_share_');
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(() async {
        await db.close();
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      });
      final scanner = FileScanner(
        db: db,
        crypto: CryptoService(secretStore: InMemorySecretStore()),
        isAndroidOverride: false,
        isWindowsOverride: true,
      );
      final web = WebAccessService(
        db: db,
        scanner: scanner,
        localName: 'Test-PC',
        bindAddress: InternetAddress.loopbackIPv4,
        portOverride: 0,
        downloadsDirProvider: () async => dir,
      );
      try {
        expect(await web.listShareLinks(), isEmpty);
        expect(await web.listShareLinks(includeInactive: true), isEmpty);
        await expectLater(
          web.createShareLink(relativePath: 'documents/2026/12/report.txt'),
          throwsStateError,
        );
        await web.revokeShareLink('link-unknown');
        await web.revokeAllShareLinks();
        expect(web.isRunning, isFalse);
      } finally {
        await web.dispose();
      }
    });

    test('loopback HTTP: /s/<token> без токена веб-доступа, лимит, HEAD, отзыв и 410/404', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'lansync_share_http_',
      );
      final db = AppDatabase(NativeDatabase.memory());
      final previousHttpOverrides = HttpOverrides.current;
      // В flutter_test по умолчанию HttpClient замокан (400) — разрешаем
      // реальные запросы к локальному loopback-серверу.
      HttpOverrides.global = null;
      WebAccessService? web;
      try {
        const content = 'secret-share-payload';
        final entry = await _addIndexedFile(db, tempDir, content: content);
        final shareService = ShareLinkService(db: db);
        final scanner = FileScanner(
          db: db,
          crypto: CryptoService(secretStore: InMemorySecretStore()),
          isAndroidOverride: false,
          isWindowsOverride: true,
        );
        web = WebAccessService(
          db: db,
          scanner: scanner,
          localName: 'Test-PC',
          bindAddress: InternetAddress.loopbackIPv4,
          portOverride: 0,
          downloadsDirProvider: () async => tempDir,
          shareLinks: shareService,
        );
        final service = web;
        final created = await service.createShareLink(
          relativePath: entry.relativePath,
          category: entry.category,
          ttl: const Duration(hours: 1),
          maxDownloads: 1,
        );
        expect(created.link.urlPath, '/s/${created.link.token}');
        expect(created.urls, hasLength(1));
        expect(created.urls.single, startsWith('http://127.0.0.1:'));
        expect(created.urls.single, contains('/s/'));
        expect(
          created.urls.single,
          'http://127.0.0.1:${service.boundPort}${created.link.urlPath}',
        );
        expect(await service.baseUrls(), <String>[
          'http://127.0.0.1:${service.boundPort}',
        ]);

        final activeViews = await service.listShareLinks();
        expect(activeViews, hasLength(1));
        expect(activeViews.single.urls, created.urls);

        final client = HttpClient();
        try {
          // GET без ?token= — 200 и содержимое файла.
          final firstReq = await client.getUrl(Uri.parse(created.urls.single));
          final firstResp = await firstReq.close();
          final firstBody = await firstResp.transform(utf8.decoder).join();
          expect(firstResp.statusCode, 200);
          expect(firstBody, content);
          expect(
            firstResp.headers.value('content-type'),
            'application/octet-stream',
          );
          expect(
            firstResp.headers.value('content-length'),
            '${utf8.encode(content).length}',
          );
          expect(
            firstResp.headers.value('content-disposition'),
            contains('attachment'),
          );
          expect(
            firstResp.headers.value('content-disposition'),
            contains('report.txt'),
          );
          expect(firstResp.headers.value('cache-control'), 'no-store');
          expect(firstResp.headers.value('x-content-type-options'), 'nosniff');
          expect(firstResp.headers.value('referrer-policy'), 'no-referrer');

          // Повторный GET — лимит 1 исчерпан → 410.
          final secondReq = await client.getUrl(Uri.parse(created.urls.single));
          final secondResp = await secondReq.close();
          final secondBody = await secondResp.transform(utf8.decoder).join();
          expect(secondResp.statusCode, 410);
          expect(secondBody, contains('Лимит скачиваний'));

          // Неизвестный и некорректный токен → 404.
          final unknownReq = await client.getUrl(
            Uri.parse('http://127.0.0.1:${service.boundPort}/s/${'0' * 32}'),
          );
          final unknownResp = await unknownReq.close();
          final unknownBody = await unknownResp.transform(utf8.decoder).join();
          expect(unknownResp.statusCode, 404);
          expect(
            unknownResp.headers.value('content-type'),
            contains('text/html'),
          );
          expect(unknownBody, contains('не найдена'));
          final malformedReq = await client.getUrl(
            Uri.parse('http://127.0.0.1:${service.boundPort}/s/not-a-token'),
          );
          final malformedResp = await malformedReq.close();
          await malformedResp.drain<void>();
          expect(malformedResp.statusCode, 404);

          // HEAD на валидную новую ссылку → 200 и пустое тело.
          final headCreated = await service.createShareLink(
            relativePath: entry.relativePath,
            category: entry.category,
            ttl: const Duration(hours: 1),
            maxDownloads: 1,
          );
          final headReq = await client.headUrl(
            Uri.parse(headCreated.urls.single),
          );
          final headResp = await headReq.close();
          final headBytes = await headResp.fold<List<int>>(
            <int>[],
            (acc, chunk) => acc..addAll(chunk),
          );
          expect(headResp.statusCode, 200);
          expect(headBytes, isEmpty);
          expect(
            headResp.headers.value('content-length'),
            '${utf8.encode(content).length}',
          );
          expect(
            headResp.headers.value('content-disposition'),
            contains('attachment'),
          );
          // HEAD не расходует лимит скачиваний: ссылка всё ещё действует,
          // а GET после него — расходует и повторно уже не отдаётся.
          expect(
            (await shareService.authorize(headCreated.link.token)).status,
            ShareLinkAccessStatus.ok,
          );
          final afterHead = await client.getUrl(
            Uri.parse(headCreated.urls.single),
          );
          final afterHeadResp = await afterHead.close();
          await afterHeadResp.drain<void>();
          expect(afterHeadResp.statusCode, 200);
          expect(
            (await shareService.authorize(headCreated.link.token)).status,
            ShareLinkAccessStatus.downloadLimitReached,
          );

          // Отзыв: пока есть другая активная ссылка, сервер продолжает работу.
          final keepCreated = await service.createShareLink(
            relativePath: entry.relativePath,
            category: entry.category,
            ttl: const Duration(hours: 1),
          );
          final revokeCreated = await service.createShareLink(
            relativePath: entry.relativePath,
            category: entry.category,
            ttl: const Duration(hours: 1),
          );
          expect(revokeCreated.urls, hasLength(1));
          await service.revokeShareLink(revokeCreated.link.id);
          expect(service.isRunning, isTrue);
          final revokedReq = await client.getUrl(
            Uri.parse(revokeCreated.urls.single),
          );
          final revokedResp = await revokedReq.close();
          final revokedBody = await revokedResp.transform(utf8.decoder).join();
          expect(revokedResp.statusCode, 410);
          expect(revokedBody, contains('отозвана'));

          // После 8+ неверных токенов — 429 HTML (общий rate-limit по IP).
          var lastStatus = 0;
          String? lastContentType;
          String lastBody = '';
          for (var i = 0; i < 12; i++) {
            final badReq = await client.getUrl(
              Uri.parse(
                'http://127.0.0.1:${service.boundPort}/s/'
                '${i.toRadixString(16).padLeft(32, 'f')}',
              ),
            );
            final badResp = await badReq.close();
            lastStatus = badResp.statusCode;
            lastContentType = badResp.headers.value('content-type');
            lastBody = await badResp.transform(utf8.decoder).join();
            if (lastStatus == 429) {
              break;
            }
          }
          expect(lastStatus, 429);
          expect(lastContentType, contains('text/html'));
          expect(lastBody, contains('Слишком много'));

          // keepCreated больше не нужен — revokeAll останавливает сервер.
          expect(keepCreated.link.isActive(DateTime.now().toUtc()), isTrue);
        } finally {
          client.close(force: true);
        }

        await service.revokeAllShareLinks();
        expect(service.isRunning, isFalse);
        expect(await service.listShareLinks(), isEmpty);
        final all = await service.listShareLinks(includeInactive: true);
        expect(all, isNotEmpty);
        expect(all.every((view) => view.urls.isEmpty), isTrue);
      } finally {
        await web?.dispose();
        HttpOverrides.global = previousHttpOverrides;
        await db.close();
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      }
    });
  });
}
