import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/models/enums.dart';
import 'package:lan_sync/network/web/share_link_service.dart';
import 'package:lan_sync/network/web/web_access_service.dart';
import 'package:lan_sync/ui/dashboard/share_links_dialog.dart';
import 'package:lan_sync/ui/l10n_ui.dart';
import 'package:path/path.dart' as p;
import 'package:qr_flutter/qr_flutter.dart';

import 'helpers/test_services.dart';

Future<FileIndexEntry> _addIndexedFile(
  TestServices test,
  String relativePath, {
  String content = 'ui-secret-payload',
}) async {
  final file = File(
    p.joinAll(<String>[test.tempDir.path, ...relativePath.split('/')]),
  );
  await file.parent.create(recursive: true);
  await file.writeAsString(content, flush: true);
  return test.services.db.upsertIndexEntry(
    relativePath: relativePath,
    absolutePath: file.path,
    category: FileCategory.documents.name,
    size: utf8.encode(content).length,
    modifiedAt: DateTime.utc(2026, 12, 26, 12),
    sha256: 'sha-$relativePath',
    syncState: SyncFileState.synced.name,
  );
}

Future<void> _pumpNarrow(
  WidgetTester tester,
  TestServices test,
  Widget child,
) async {
  tester.view.physicalSize = const Size(320 * 2.625, 640 * 2.625);
  tester.view.devicePixelRatio = 2.625;
  await tester.pumpWidget(
    testApp(test, Scaffold(body: SafeArea(child: child))),
  );
  await tester.pump(const Duration(milliseconds: 350));
  await tester.pump(const Duration(milliseconds: 350));
  expect(tester.takeException(), isNull);
}

Future<void> _pumpUntil(
  WidgetTester tester,
  Finder finder, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump(const Duration(milliseconds: 50));
    if (finder.evaluate().isNotEmpty) {
      return;
    }
  }
  expect(finder, findsWidgets);
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  testWidgets(
    'ShareLinksDialog 2.0: создание с паролем, валидация и результат на узком экране',
    (tester) async {
      addTearDown(tester.view.reset);
      final test = await createTestServices(tester, isAndroid: true);
      try {
        await tester.runAsync(() async {
          await _addIndexedFile(
            test,
            'documents/2026/12/secret.txt',
            content: 'narrow-secret',
          );
          test.services.webAccess.setShareLinks(
            ShareLinkService(
              db: test.services.db,
              crypto: test.services.crypto,
            ),
          );
        });
        await _pumpNarrow(tester, test, const ShareLinksDialog());
        expect(find.textContaining('Нет активных'), findsOneWidget);

        await tester.tap(find.text('Создать ссылку'));
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pump(const Duration(milliseconds: 250));
        expect(tester.takeException(), isNull);
        expect(find.text('Новая ссылка на файл'), findsOneWidget);
        await _pumpUntil(tester, find.text('secret.txt'));

        await tester.tap(find.text('secret.txt'));
        await tester.pump(const Duration(milliseconds: 150));
        expect(find.textContaining('Выбран файл:'), findsOneWidget);

        final passwordSwitch = find.byKey(
          const Key('share_link_password_switch'),
        );
        await tester.ensureVisible(passwordSwitch);
        await tester.tap(passwordSwitch);
        await tester.pump(const Duration(milliseconds: 200));
        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const Key('share_link_password_field')),
          findsOneWidget,
        );
        expect(find.text('Защитить паролем'), findsOneWidget);
        expect(
          find.byKey(const Key('share_link_plain_http_warning_create')),
          findsOneWidget,
        );
        expect(
          find.textContaining('без HTTPS в локальной сети'),
          findsOneWidget,
        );

        final passwordField = find.byKey(
          const Key('share_link_password_field'),
        );
        await tester.ensureVisible(passwordField);
        await tester.enterText(passwordField, 'short');
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(find.text('Создать'));
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.textContaining('Пароль должен содержать'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.ensureVisible(passwordField);
        await tester.enterText(passwordField, 'CorrectHorse9');
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(find.text('Создать'));
        await _pumpUntil(tester, find.text('Ссылка создана'));
        await tester.pump(const Duration(milliseconds: 350));
        expect(tester.takeException(), isNull);
        expect(find.text('Ссылка защищена паролем'), findsOneWidget);
        expect(find.textContaining('не содержится в QR-коде'), findsOneWidget);
        expect(
          find.byKey(const Key('share_link_plain_http_warning_result')),
          findsOneWidget,
        );
        expect(
          find.textContaining('без HTTPS в локальной сети'),
          findsOneWidget,
        );
        expect(find.text('CorrectHorse9'), findsNothing);

        await tester.tap(find.text('Готово'));
        await tester.pump(const Duration(milliseconds: 300));
        await _pumpUntil(tester, find.text('secret.txt'));
        expect(tester.takeException(), isNull);
        expect(find.text('Пароль'), findsOneWidget);
        expect(find.text('QR-код'), findsOneWidget);
        expect(find.text('Журнал'), findsOneWidget);

        final stored = await tester.runAsync(
          () => test.services.webAccess.listShareLinks(),
        );
        expect(stored, hasLength(1));
        expect(stored!.single.link.hasPassword, isTrue);
      } finally {
        await tester.runAsync(() async {
          await test.services.webAccess.dispose();
        });
        await disposeTestServices(tester, test);
      }
    },
  );

  testWidgets(
    'ShareLinksDialog 2.0: карточка с паролем, QR, журнал и неактивные на узком экране',
    (tester) async {
      addTearDown(tester.view.reset);
      final test = await createTestServices(tester, isAndroid: true);
      try {
        late ShareLink activeLink;
        await tester.runAsync(() async {
          final clock = DateTime.now().toUtc();
          final service = ShareLinkService(
            db: test.services.db,
            crypto: test.services.crypto,
            clock: () => clock,
          );
          test.services.webAccess.setShareLinks(service);
          final activeEntry = await _addIndexedFile(
            test,
            'documents/2026/12/photo.jpg',
            content: 'photo-bytes',
          );
          final expiredEntry = await _addIndexedFile(
            test,
            'documents/2026/12/old.jpg',
            content: 'old-bytes',
          );
          final revokedEntry = await _addIndexedFile(
            test,
            'documents/2026/12/revoked.jpg',
            content: 'revoked-bytes',
          );
          activeLink = await service.create(
            relativePath: activeEntry.relativePath,
            category: activeEntry.category,
            ttl: const Duration(hours: 2),
            maxDownloads: 5,
            password: 'UiPass1234',
            sessionTtlMinutes: 15,
          );
          await service.recordUnlockAttempt(
            activeLink.id,
            true,
            '192.168.1.20',
            clock,
          );
          for (var i = 0; i < 10; i++) {
            await service.recordUnlockAttempt(
              activeLink.id,
              false,
              '192.168.1.20',
              clock.add(Duration(seconds: i + 1)),
            );
          }
          await service.recordAccess(
            activeLink.id,
            ShareLinkAccessEvent.locked,
            ip: '192.168.1.20',
            at: clock.add(const Duration(seconds: 20)),
          );
          final longAgo = clock.subtract(const Duration(hours: 2));
          final expiredService = ShareLinkService(
            db: test.services.db,
            crypto: test.services.crypto,
            clock: () => longAgo,
          );
          await expiredService.create(
            relativePath: expiredEntry.relativePath,
            category: expiredEntry.category,
            ttl: const Duration(minutes: 1),
          );
          final revoked = await service.create(
            relativePath: revokedEntry.relativePath,
            category: revokedEntry.category,
            ttl: const Duration(hours: 2),
          );
          await service.revoke(revoked.id);
          await test.services.webAccess.startPersistent();
        });

        await _pumpNarrow(tester, test, const ShareLinksDialog());
        await _pumpUntil(tester, find.text('photo.jpg'));
        expect(find.text('photo.jpg'), findsOneWidget);
        expect(find.text('old.jpg'), findsNothing);
        expect(find.text('revoked.jpg'), findsNothing);
        expect(find.textContaining('Разблокировок: 1'), findsOneWidget);
        expect(find.textContaining('ошибок ввода: 10'), findsOneWidget);
        expect(find.textContaining('сессия 15 мин'), findsOneWidget);
        expect(find.textContaining('Последний доступ:'), findsOneWidget);
        expect(find.textContaining('Временная блокировка'), findsWidgets);
        expect(find.textContaining('192.168.1.20'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.ensureVisible(find.text('QR-код'));
        await tester.pump(const Duration(milliseconds: 150));
        await tester.tap(find.text('QR-код'));
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.takeException(), isNull);
        expect(find.text('QR-код ссылки'), findsOneWidget);
        expect(find.byType(QrImageView), findsOneWidget);
        expect(
          find.byWidgetPredicate(
            (widget) =>
                widget is SelectableText &&
                (widget.data ?? '').contains('/s/${activeLink.token}'),
          ),
          findsOneWidget,
        );
        expect(find.textContaining('в QR-коде его нет'), findsOneWidget);
        expect(find.text('UiPass1234'), findsNothing);
        await tester.tap(find.text('Закрыть').last);
        await tester.pump(const Duration(milliseconds: 250));

        await tester.ensureVisible(find.text('Журнал'));
        await tester.pump(const Duration(milliseconds: 150));
        await tester.tap(find.text('Журнал'));
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.takeException(), isNull);
        expect(find.text('Журнал доступа'), findsOneWidget);
        expect(find.text('Блокировка'), findsOneWidget);
        expect(find.textContaining('Неверный пароль'), findsWidgets);
        await tester.tap(find.text('Закрыть').last);
        await tester.pump(const Duration(milliseconds: 250));

        final includeInactive = find.byKey(
          const Key('share_links_include_inactive'),
        );
        await tester.tap(includeInactive);
        await tester.pump(const Duration(milliseconds: 300));
        for (var i = 0; i < 4; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 80)),
          );
          await tester.pump(const Duration(milliseconds: 150));
        }
        expect(tester.takeException(), isNull);
        final cardScrollable = find.descendant(
          of: find.byType(ShareLinksDialog),
          matching: find.byType(Scrollable),
        );
        for (final name in <String>['revoked.jpg', 'old.jpg']) {
          if (find.text(name).evaluate().isEmpty) {
            await tester.scrollUntilVisible(
              find.text(name),
              180,
              scrollable: cardScrollable.first,
              maxScrolls: 80,
            );
            await tester.pump(const Duration(milliseconds: 200));
          }
          expect(find.text(name), findsOneWidget);
          expect(
            find.textContaining(
              name == 'revoked.jpg' ? 'Отозвана' : 'Срок действия истёк',
            ),
            findsWidgets,
          );
        }
        expect(tester.takeException(), isNull);
      } finally {
        await tester.runAsync(() async {
          await test.services.webAccess.dispose();
        });
        await disposeTestServices(tester, test);
      }
    },
  );
}
