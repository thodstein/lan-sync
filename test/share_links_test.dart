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

enum _MissingField { value }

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

  group('Share Links 2.0: модель, пароль, журнал и причины', () {
    test('JSON обратно совместим, битые типы безопасны, copyWith сбрасывает nullable', () {
      final oldJson = <String, dynamic>{
        'id': 'link-old',
        'token': 'a' * 32,
        'relativePath': 'documents/2026/12/report.txt',
        'category': 'documents',
        'fileName': 'report.txt',
        'sizeBytes': 10,
        'createdAt': '2026-12-22T12:00:00.000Z',
        'expiresAt': '2026-12-23T12:00:00.000Z',
        'maxDownloads': 3,
        'downloadCount': 1,
        'revoked': false,
        'lastDownloadedAt': null,
      };
      final old = ShareLink.fromJson(oldJson);
      expect(old.id, 'link-old');
      expect(old.hasPassword, isFalse);
      expect(old.password, isNull);
      expect(old.passwordSetAt, isNull);
      expect(old.sessionTtlMinutes, ShareLinkService.defaultSessionTtlMinutes);
      expect(old.revokedAt, isNull);
      expect(old.revokedReason, isNull);
      expect(old.lastAccessAt, isNull);
      expect(old.lastAccessIp, isNull);
      expect(old.unlockCount, 0);
      expect(old.failedUnlockCount, 0);
      expect(old.accessLog, isEmpty);
      expect(old.isActive(DateTime.utc(2026, 12, 22, 13)), isTrue);

      final weird = ShareLink.fromJson(<String, dynamic>{
        ...oldJson,
        'sessionTtlMinutes': 'not-a-number',
        'revoked': 'yes',
        'downloadCount': 'oops',
        'unlockCount': -3,
        'failedUnlockCount': 'oops',
        'lastAccessIp': 42,
        'revokedReason': 'unknown',
        'revokedAt': 'not-a-date',
        'password': 'plain-string-not-record',
        'passwordSetAt': 77,
        'accessLog': <dynamic>[
          null,
          7,
          <String, dynamic>{'event': 'download'},
          <String, dynamic>{
            'at': '2026-12-22T12:05:00Z',
            'event': 'download',
            'ip': '10.0.0.1',
          },
          <String, dynamic>{'at': 'bad', 'event': 'denied'},
          <String, dynamic>{'at': '2026-12-22T12:06:00Z', 'event': ''},
          123,
          'string-entry',
        ],
      });
      // Невалидный непустой password — fail-closed: флаг passwordBroken,
      // hasPassword true, ссылка неактивна и не открывается без пароля.
      expect(weird.password, isNull);
      expect(weird.passwordBroken, isTrue);
      expect(weird.hasPassword, isTrue);
      expect(weird.isActive(DateTime.utc(2026, 12, 22, 13)), isFalse);
      expect(weird.passwordSetAt, isNull);
      expect(
        weird.sessionTtlMinutes,
        ShareLinkService.defaultSessionTtlMinutes,
      );
      expect(weird.revoked, isFalse);
      expect(weird.downloadCount, 0);
      expect(weird.unlockCount, 0);
      expect(weird.failedUnlockCount, 0);
      expect(weird.lastAccessIp, isNull);
      expect(weird.revokedReason, isNull);
      expect(weird.revokedAt, isNull);
      expect(weird.accessLog, hasLength(1));
      expect(weird.accessLog.single.event, 'download');
      expect(weird.accessLog.single.ip, '10.0.0.1');
      expect(weird.accessLog.single.at, DateTime.utc(2026, 12, 22, 12, 5));
      // Fail-closed сохраняется после сериализации/повторного чтения.
      final weirdRoundTrip = ShareLink.fromJson(weird.toJson());
      expect(weirdRoundTrip.passwordBroken, isTrue);
      expect(weirdRoundTrip.password, isNull);
      expect(weirdRoundTrip.hasPassword, isTrue);
      expect(weirdRoundTrip.isActive(DateTime.utc(2026, 12, 22, 13)), isFalse);

      // Другие варианты повреждённого password тоже fail-closed; отсутствие
      // поля или null — обычная ссылка без пароля.
      for (final brokenPassword in <Object?>[
        'plain-string-not-record',
        123,
        <String>['a'],
        <String, dynamic>{},
        <String, dynamic>{
          'algorithm': 'argon2id',
          'salt': '',
          'hash': 'aGFzaA==',
        },
        <String, dynamic>{
          'algorithm': '',
          'salt': 'c2FsdA==',
          'hash': 'aGFzaA==',
        },
        <String, dynamic>{
          'algorithm': 'argon2id',
          'salt': 'c2FsdA==',
          'hash': '',
        },
        <String, dynamic>{
          'algorithm': 'argon2id',
          'salt': 'c2FsdA==',
          'hash': 'aGFzaA==',
          'iterations': 'oops',
        },
        <String, dynamic>{
          'algorithm': 'argon2id',
          'salt': '!!!not-base64!!!',
          'hash': 'aGFzaA==',
        },
        <String, dynamic>{'algorithm': 'argon2id', 'salt': '', 'hash': ''},
      ]) {
        final broken = ShareLink.fromJson(<String, dynamic>{
          ...oldJson,
          'password': brokenPassword,
        });
        expect(broken.passwordBroken, isTrue, reason: '$brokenPassword');
        expect(broken.password, isNull, reason: '$brokenPassword');
        expect(broken.hasPassword, isTrue, reason: '$brokenPassword');
        expect(
          broken.isActive(DateTime.utc(2026, 12, 22, 13)),
          isFalse,
          reason: '$brokenPassword',
        );
      }
      for (final noPassword in <Object?>[null, _MissingField.value]) {
        final json = <String, dynamic>{...oldJson};
        if (noPassword is _MissingField) {
          json.remove('password');
        } else {
          json['password'] = null;
        }
        final plain = ShareLink.fromJson(json);
        expect(plain.passwordBroken, isFalse);
        expect(plain.password, isNull);
        expect(plain.hasPassword, isFalse);
        expect(plain.isActive(DateTime.utc(2026, 12, 22, 13)), isTrue);
      }
      expect(old.passwordBroken, isFalse);
      expect(old.hasPassword, isFalse);

      // Битые обязательные даты не приводят к исключению.
      final brokenDates = ShareLink.fromJson(<String, dynamic>{
        'id': 'link-broken',
        'token': 'b' * 32,
        'createdAt': 123,
        'expiresAt': 'bad-date',
        'relativePath': 'documents/x.txt',
        'category': 'documents',
        'fileName': 'x.txt',
        'sizeBytes': 'oops',
      });
      expect(brokenDates.token, 'b' * 32);
      expect(brokenDates.sizeBytes, 0);
      expect(brokenDates.expiresAt, brokenDates.createdAt);
      expect(brokenDates.isActive(DateTime.utc(2026, 1, 1)), isFalse);

      const record = PinHashRecord(
        algorithm: 'argon2id',
        saltBase64: 'c2FsdA==',
        hashBase64: 'aGFzaA==',
        iterations: 2,
        memoryKb: 19456,
        parallelism: 1,
        hashLength: 32,
      );
      final t0 = DateTime.utc(2026, 12, 22, 12);
      final base = ShareLink(
        id: 'link-base',
        token: 'c' * 32,
        relativePath: 'documents/a.txt',
        category: 'documents',
        fileName: 'a.txt',
        sizeBytes: 12,
        createdAt: t0,
        expiresAt: t0.add(const Duration(hours: 1)),
      );
      final filled = base.copyWith(
        downloadCount: 2,
        lastDownloadedAt: t0,
        password: record,
        passwordSetAt: t0,
        sessionTtlMinutes: 15,
        revokedAt: t0,
        revokedReason: ShareLinkRevokeReason.manual,
        lastAccessAt: t0,
        lastAccessIp: '10.0.0.5',
        unlockCount: 4,
        failedUnlockCount: 1,
        accessLog: <ShareLinkAccessLogEntry>[
          ShareLinkAccessLogEntry(at: t0, event: 'unlocked', ip: '10.0.0.5'),
        ],
      );
      expect(filled.hasPassword, isTrue);
      expect(filled.password!.saltBase64, 'c2FsdA==');
      expect(filled.passwordSetAt, t0);
      expect(filled.sessionTtlMinutes, 15);
      expect(filled.revokedAt, t0);
      expect(filled.revokedReason, ShareLinkRevokeReason.manual);
      expect(filled.lastAccessAt, t0);
      expect(filled.lastAccessIp, '10.0.0.5');
      expect(filled.lastDownloadedAt, t0);
      expect(filled.accessLog, hasLength(1));

      // copyWith без nullable-полей сохраняет их (sentinel).
      final preserved = filled.copyWith(downloadCount: 3);
      expect(preserved.password, record);
      expect(preserved.revokedReason, ShareLinkRevokeReason.manual);
      expect(preserved.lastAccessIp, '10.0.0.5');
      expect(preserved.lastDownloadedAt, t0);
      expect(preserved.accessLog, hasLength(1));

      // Явный null сбрасывает nullable-поля.
      final cleared = filled.copyWith(
        lastAccessAt: null,
        lastAccessIp: null,
        revokedReason: null,
        revokedAt: null,
        password: null,
        passwordSetAt: null,
        lastDownloadedAt: null,
      );
      expect(cleared.hasPassword, isFalse);
      expect(cleared.password, isNull);
      expect(cleared.passwordSetAt, isNull);
      expect(cleared.revokedReason, isNull);
      expect(cleared.revokedAt, isNull);
      expect(cleared.lastAccessAt, isNull);
      expect(cleared.lastAccessIp, isNull);
      expect(cleared.lastDownloadedAt, isNull);
      expect(cleared.downloadCount, 2);
      expect(cleared.sessionTtlMinutes, 15);
      expect(cleared.unlockCount, 4);

      // Журнал в JSON и обратно.
      final roundTrip = ShareLink.fromJson(filled.toJson());
      expect(roundTrip.password!.hashBase64, 'aGFzaA==');
      expect(roundTrip.passwordSetAt, t0);
      expect(roundTrip.sessionTtlMinutes, 15);
      expect(roundTrip.revokedReason, ShareLinkRevokeReason.manual);
      expect(roundTrip.revokedAt, t0);
      expect(roundTrip.lastAccessAt, t0);
      expect(roundTrip.lastAccessIp, '10.0.0.5');
      expect(roundTrip.unlockCount, 4);
      expect(roundTrip.failedUnlockCount, 1);
      expect(roundTrip.accessLog.single.event, 'unlocked');
    });

    test('пароль: валидация, уникальная соль, verifyPassword без мутации и без crypto', () async {
      final dir = await Directory.systemTemp.createTemp('lansync_share_v2_');
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(() async {
        await db.close();
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      });
      var now = DateTime.utc(2026, 12, 22, 12);
      final entry = await _addIndexedFile(db, dir);

      final noCrypto = ShareLinkService(db: db, clock: () => now);
      expect(noCrypto.supportsPasswords, isFalse);
      await expectLater(
        noCrypto.create(
          relativePath: entry.relativePath,
          category: entry.category,
          password: 'CorrectHorse9',
        ),
        throwsA(isA<ShareLinkException>()),
      );
      final plain = await noCrypto.create(
        relativePath: entry.relativePath,
        category: entry.category,
      );
      expect(plain.hasPassword, isFalse);
      expect(plain.password, isNull);

      final crypto = CryptoService(secretStore: InMemorySecretStore());
      final service = ShareLinkService(
        db: db,
        crypto: crypto,
        clock: () => now,
      );
      expect(service.supportsPasswords, isTrue);
      for (final bad in <String>['', '        ', 'short', 'x' * 129]) {
        await expectLater(
          service.create(
            relativePath: entry.relativePath,
            category: entry.category,
            password: bad,
          ),
          throwsA(isA<ShareLinkException>()),
          reason: 'пароль длиной ${bad.length} должен отклоняться',
        );
      }
      await expectLater(
        service.create(
          relativePath: entry.relativePath,
          category: entry.category,
          sessionTtlMinutes: -1,
        ),
        throwsA(isA<ShareLinkException>()),
      );
      await expectLater(
        service.create(
          relativePath: entry.relativePath,
          category: entry.category,
          sessionTtlMinutes: ShareLinkService.maxSessionTtlMinutes + 1,
        ),
        throwsA(isA<ShareLinkException>()),
      );

      final link = await service.create(
        relativePath: entry.relativePath,
        category: entry.category,
        password: 'CorrectHorse9',
        sessionTtlMinutes: 15,
      );
      expect(link.hasPassword, isTrue);
      expect(link.password, isNotNull);
      expect(link.password!.algorithm, 'argon2id');
      expect(link.password!.saltBase64, isNotEmpty);
      expect(link.password!.hashBase64, isNotEmpty);
      expect(link.passwordSetAt, now);
      expect(link.sessionTtlMinutes, 15);
      expect(link.unlockCount, 0);
      expect(link.failedUnlockCount, 0);

      final rawBefore = (await db.getKv(KvKeys.shareLinks))!;
      expect(rawBefore, isNot(contains('CorrectHorse9')));
      final decoded = jsonDecode(rawBefore) as List<dynamic>;
      final stored = decoded
          .map((item) => Map<String, dynamic>.from(item as Map))
          .firstWhere((item) => item['id'] == link.id);
      final storedPassword = stored['password'] as Map<String, dynamic>;
      expect(storedPassword['salt'], link.password!.saltBase64);
      expect(storedPassword['hash'], link.password!.hashBase64);
      expect(storedPassword['algorithm'], 'argon2id');

      expect(await service.verifyPassword(link.token, 'WrongPass1'), isFalse);
      expect(await service.verifyPassword(link.token, ''), isFalse);
      expect(await service.verifyPassword(link.token, 'short'), isFalse);
      expect(
        await service.verifyPassword(link.token.toUpperCase(), 'CorrectHorse9'),
        isFalse,
      );
      expect(await service.verifyPassword('0' * 32, 'CorrectHorse9'), isFalse);
      expect(await service.verifyPassword(link.token, 'CorrectHorse9'), isTrue);
      // verifyPassword не пишет в KV и не меняет счётчики.
      expect(await db.getKv(KvKeys.shareLinks), rawBefore);
      final afterVerify = (await service.list()).firstWhere(
        (item) => item.id == link.id,
      );
      expect(afterVerify.unlockCount, 0);
      expect(afterVerify.failedUnlockCount, 0);
      expect(afterVerify.accessLog, isEmpty);

      // Уникальная соль у ссылки с тем же паролем.
      final second = await service.create(
        relativePath: entry.relativePath,
        category: entry.category,
        password: 'CorrectHorse9',
      );
      expect(second.password!.saltBase64, isNot(link.password!.saltBase64));
      expect(second.password!.hashBase64, isNot(link.password!.hashBase64));

      // Сервис без crypto не проверяет пароль, но понятно сообщает об этом.
      final noCryptoVerify = ShareLinkService(db: db, clock: () => now);
      await expectLater(
        noCryptoVerify.verifyPassword(link.token, 'CorrectHorse9'),
        throwsA(isA<ShareLinkException>()),
      );
      // Ссылка без пароля — всегда false.
      expect(
        await service.verifyPassword(plain.token, 'CorrectHorse9'),
        isFalse,
      );

      // Неактивные ссылки: отозвана, истекла, исчерпан лимит.
      await service.revoke(second.id);
      expect(
        await service.verifyPassword(second.token, 'CorrectHorse9'),
        isFalse,
      );
      final expiring = await service.create(
        relativePath: entry.relativePath,
        category: entry.category,
        ttl: const Duration(minutes: 1),
        password: 'CorrectHorse9',
      );
      now = now.add(const Duration(minutes: 2));
      expect(
        await service.verifyPassword(expiring.token, 'CorrectHorse9'),
        isFalse,
      );
      now = DateTime.utc(2026, 12, 22, 12);
      final limited = await service.create(
        relativePath: entry.relativePath,
        category: entry.category,
        password: 'CorrectHorse9',
        maxDownloads: 1,
      );
      expect(
        await service.verifyPassword(limited.token, 'CorrectHorse9'),
        isTrue,
      );
      final downloaded = await service.recordDownload(limited.id);
      expect(downloaded!.revokedReason, ShareLinkRevokeReason.limit);
      expect(
        await service.verifyPassword(limited.token, 'CorrectHorse9'),
        isFalse,
      );

      // Персистентность: новый экземпляр сервиса видит пароль.
      final reopened = ShareLinkService(
        db: db,
        crypto: crypto,
        clock: () => now,
      );
      expect(
        await reopened.verifyPassword(link.token, 'CorrectHorse9'),
        isTrue,
      );
    });

    test(
      'recordUnlockAttempt/recordAccess/recordDownload, причины и prune',
      () async {
        final dir = await Directory.systemTemp.createTemp('lansync_share_v2_');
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
          ttl: const Duration(hours: 1),
        );

        for (var i = 0; i < 25; i++) {
          await service.recordUnlockAttempt(
            link.id,
            false,
            '10.0.0.${i + 1}',
            now.add(Duration(seconds: i + 1)),
          );
        }
        var stored = (await service.list(includeInactive: true))
            .firstWhere((item) => item.id == link.id);
        expect(stored.failedUnlockCount, 25);
        expect(stored.unlockCount, 0);
        expect(
          stored.accessLog,
          hasLength(ShareLinkService.maxAccessLogEntries),
        );
        expect(
          stored.accessLog.every((e) => e.event == ShareLinkAccessEvent.denied),
          isTrue,
        );
        expect(stored.accessLog.first.at, now.add(const Duration(seconds: 6)));
        expect(stored.accessLog.last.ip, '10.0.0.25');
        expect(stored.lastAccessAt, isNull);

        final successAt = now.add(const Duration(minutes: 1));
        final afterSuccess = await service.recordUnlockAttempt(
          link.id,
          true,
          '10.0.0.99',
          successAt,
        );
        expect(afterSuccess!.unlockCount, 1);
        expect(afterSuccess.failedUnlockCount, 0);
        expect(afterSuccess.lastAccessAt, successAt);
        expect(afterSuccess.lastAccessIp, '10.0.0.99');
        expect(
          afterSuccess.accessLog.last.event,
          ShareLinkAccessEvent.unlocked,
        );
        expect(
          afterSuccess.accessLog,
          hasLength(ShareLinkService.maxAccessLogEntries),
        );

        final lockedAt = now.add(const Duration(minutes: 2));
        final afterLockEvent = await service.recordAccess(
          link.id,
          ShareLinkAccessEvent.locked,
          ip: '10.0.0.50',
          at: lockedAt,
        );
        expect(
          afterLockEvent!.accessLog.last.event,
          ShareLinkAccessEvent.locked,
        );
        expect(afterLockEvent.accessLog.last.ip, '10.0.0.50');
        await expectLater(
          service.recordAccess(link.id, 'bogus'),
          throwsA(isA<ArgumentError>()),
        );

        // recordDownload: IP, lastAccess, лимит и причина limit.
        now = now.add(const Duration(minutes: 3));
        final limited = await service.create(
          relativePath: entry.relativePath,
          category: entry.category,
          ttl: const Duration(hours: 1),
          maxDownloads: 1,
        );
        final downloadAt = now;
        final downloaded = await service.recordDownload(
          limited.id,
          ip: '10.0.0.60',
        );
        expect(downloaded!.downloadCount, 1);
        expect(downloaded.lastDownloadedAt, downloadAt);
        expect(downloaded.lastAccessAt, downloadAt);
        expect(downloaded.lastAccessIp, '10.0.0.60');
        expect(downloaded.revoked, isFalse);
        expect(downloaded.revokedReason, ShareLinkRevokeReason.limit);
        expect(downloaded.revokedAt, downloadAt);
        expect(downloaded.isActive(downloadAt), isFalse);
        expect(downloaded.accessLog.last.event, ShareLinkAccessEvent.download);
        expect(downloaded.accessLog.last.ip, '10.0.0.60');
        expect(
          (await service.authorize(limited.token)).status,
          ShareLinkAccessStatus.downloadLimitReached,
        );
        expect(await service.recordDownload(limited.id), isNull);

        // revoke с причиной и журналом.
        final manual = await service.create(
          relativePath: entry.relativePath,
          category: entry.category,
          ttl: const Duration(hours: 1),
        );
        expect(
          await service.revoke(manual.id, reason: ShareLinkRevokeReason.locked),
          isTrue,
        );
        final revoked = (await service.list(includeInactive: true))
            .firstWhere((item) => item.id == manual.id);
        expect(revoked.revoked, isTrue);
        expect(revoked.revokedReason, ShareLinkRevokeReason.locked);
        expect(revoked.revokedAt, now);
        expect(revoked.accessLog.last.event, ShareLinkAccessEvent.revoked);
        expect(await service.revoke(manual.id), isFalse);
        await expectLater(
          service.revoke(manual.id, reason: 'weird'),
          throwsA(isA<ArgumentError>()),
        );

        final toRevokeAll = await service.create(
          relativePath: entry.relativePath,
          category: entry.category,
          ttl: const Duration(hours: 1),
        );
        final revokeAllCount = await service.revokeAll(
          reason: ShareLinkRevokeReason.replaced,
        );
        expect(revokeAllCount, greaterThanOrEqualTo(1));
        final replaced = (await service.list(includeInactive: true))
            .firstWhere((item) => item.id == toRevokeAll.id);
        expect(replaced.revokedReason, ShareLinkRevokeReason.replaced);
        expect(replaced.revokedAt, now);

        // Истечение: причина expired и prune не затрагивает активные.
        final short = await service.create(
          relativePath: entry.relativePath,
          category: entry.category,
          ttl: const Duration(minutes: 1),
        );
        final long = await service.create(
          relativePath: entry.relativePath,
          category: entry.category,
          ttl: const Duration(days: 30),
        );
        now = now.add(const Duration(minutes: 5));
        await service.prune(grace: const Duration(hours: 1));
        final afterPrune = await service.list(includeInactive: true);
        final shortKept = afterPrune.firstWhere((item) => item.id == short.id);
        expect(shortKept.revoked, isFalse);
        expect(shortKept.revokedReason, ShareLinkRevokeReason.expired);
        expect(shortKept.revokedAt, short.expiresAt);
        final longKept = afterPrune.firstWhere((item) => item.id == long.id);
        expect(longKept.revokedReason, isNull);
        expect(longKept.revokedAt, isNull);
        expect(longKept.isActive(now), isTrue);
        expect(
          (await service.authorize(long.token)).status,
          ShareLinkAccessStatus.ok,
        );
        expect(
          (await service.authorize(short.token)).status,
          ShareLinkAccessStatus.expired,
        );

        await service.prune(grace: const Duration(minutes: 1));
        final afterSecondPrune = await service.list(includeInactive: true);
        expect(afterSecondPrune.any((item) => item.id == short.id), isFalse);
        expect(afterSecondPrune.any((item) => item.id == long.id), isTrue);
        expect(longKept.isActive(now), isTrue);
      },
    );
  });
}
