import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/search/global_search_service.dart';
import 'package:lan_sync/vault/passwords/password_vault_service.dart';

Future<void> _insertFile(
  AppDatabase db, {
  required String relativePath,
  String category = 'documents',
  int size = 10,
  required DateTime modifiedAt,
  String syncState = 'synced',
}) {
  return db.upsertIndexEntry(
    relativePath: relativePath,
    absolutePath: 'C:/sync/$relativePath',
    category: category,
    size: size,
    modifiedAt: modifiedAt,
    sha256: 'sha-$relativePath',
    syncState: syncState,
  );
}

Future<PasswordVaultService> _createVault(AppDatabase db) async {
  final store = InMemorySecretStore();
  final vault = PasswordVaultService(
    db: db,
    crypto: CryptoService(secretStore: store),
    secretStore: store,
  );
  await vault.createVault();
  return vault;
}

void main() {
  group('GlobalSearchService', () {
    test('пустой и пробельный запрос возвращает пустой результат', () async {
      final db = AppDatabase(NativeDatabase.memory());
      try {
        await _insertFile(
          db,
          relativePath: 'report.txt',
          modifiedAt: DateTime.utc(2026, 1, 1),
        );
        final service = GlobalSearchService(db: db);

        for (final query in <String>['', '   ', '\t\n  ']) {
          final results = await service.search(query);
          expect(results.isEmpty, isTrue, reason: 'query="$query"');
          expect(results.totalCount, 0);
          expect(results.files, isEmpty);
          expect(results.vaultEntries, isEmpty);
          expect(results.contacts, isEmpty);
          expect(results.messages, isEmpty);
          expect(results.logs, isEmpty);
        }
      } finally {
        await db.close();
      }
    });

    test(
      'файлы: ранжирование, категории, свежесть и исключение deleted/failed',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        try {
          await _insertFile(
            db,
            relativePath: 'report',
            size: 123,
            modifiedAt: DateTime.utc(2026, 1, 1),
          );
          await _insertFile(
            db,
            relativePath: 'report-final.pdf',
            modifiedAt: DateTime.utc(2026, 1, 5),
          );
          await _insertFile(
            db,
            relativePath: 'annual/report.pdf',
            category: 'reports',
            modifiedAt: DateTime.utc(2026, 1, 2),
          );
          await _insertFile(
            db,
            relativePath: 'other-report.txt',
            category: 'archive',
            modifiedAt: DateTime.utc(2026, 1, 6),
          );
          await _insertFile(
            db,
            relativePath: 'preport.txt',
            modifiedAt: DateTime.utc(2026, 1, 7),
          );
          await _insertFile(
            db,
            relativePath: 'report-deleted.txt',
            modifiedAt: DateTime.utc(2026, 1, 8),
            syncState: 'deleted',
          );
          await _insertFile(
            db,
            relativePath: 'report-failed.txt',
            modifiedAt: DateTime.utc(2026, 1, 8),
            syncState: 'failed',
          );

          final service = GlobalSearchService(db: db, perGroupLimit: 10);
          final results = await service.search('  REPORT ');

          expect(
            results.files.map((hit) => hit.relativePath).toList(),
            <String>[
              'report', // точное совпадение
              'report-final.pdf', // префикс имени (новее)
              'annual/report.pdf', // префикс категории «reports» (старше)
              'other-report.txt', // начало слова после дефиса
              'preport.txt', // подстрока
            ],
          );
          final exact = results.files.first;
          expect(exact.category, 'documents');
          expect(exact.sizeBytes, 123);
          expect(exact.modifiedAt, DateTime.utc(2026, 1, 1));
          expect(exact.absolutePath, 'C:/sync/report');
          expect(exact.fileName, 'report');
          expect(results.files[2].fileName, 'report.pdf');
          expect(results.totalCount, 5);

          // Лимит на группу.
          final limited = GlobalSearchService(db: db, perGroupLimit: 2);
          final limitedResults = await limited.search('report');
          expect(
            limitedResults.files.map((hit) => hit.relativePath).toList(),
            <String>['report', 'report-final.pdf'],
          );

          // Поиск по категории.
          final byCategory = await service.search('archive');
          expect(
            byCategory.files.map((hit) => hit.relativePath).toList(),
            <String>['other-report.txt'],
          );

          // Несколько слов: одно в пути, второе в категории.
          final spread = await service.search('report archive');
          expect(spread.files.map((hit) => hit.relativePath).toList(), <String>[
            'other-report.txt',
          ]);

          // Все слова обязательны.
          final missing = await service.search('report nonexistent');
          expect(missing.isEmpty, isTrue);
        } finally {
          await db.close();
        }
      },
    );

    test('Vault: поиск по метаданным без раскрытия и без пароля', () async {
      final db = AppDatabase(NativeDatabase.memory());
      PasswordVaultService? vault;
      try {
        vault = await _createVault(db);
        await db.upsertPasswordEntry(
          PasswordEntriesCompanion.insert(
            id: 'v1',
            title: const Value('GitHub'),
            username: const Value('alice@example.com'),
            url: const Value('https://github.com/alice'),
            encryptedPassword: const Value('SECRET_CIPHER_VALUE'),
            tags: const Value('work, dev'),
            category: const Value('work'),
            updatedAt: DateTime.utc(2026, 1, 10),
          ),
        );
        await db.upsertPasswordEntry(
          PasswordEntriesCompanion.insert(
            id: 'v2',
            title: const Value('GitHub Deleted'),
            username: const Value('deleted@example.com'),
            encryptedPassword: const Value('OTHER_SECRET'),
            updatedAt: DateTime.utc(2026, 1, 11),
            isDeleted: const Value(true),
          ),
        );

        final service = GlobalSearchService(db: db, vault: vault);

        final byTitle = await service.search('github');
        expect(byTitle.vaultEntries.length, 1);
        final hit = byTitle.vaultEntries.single;
        expect(hit.id, 'v1');
        expect(hit.title, 'GitHub');
        expect(hit.username, 'alice@example.com');
        expect(hit.url, 'https://github.com/alice');
        expect(hit.subtitle, contains('alice@example.com'));
        expect(hit.subtitle, contains('https://github.com/alice'));

        final byTag = await service.search('DEV');
        expect(byTag.vaultEntries.map((item) => item.id), <String>['v1']);

        final byCategory = await service.search('work');
        expect(byCategory.vaultEntries.map((item) => item.id), <String>['v1']);

        // Зашифрованный пароль не участвует в поиске.
        final bySecret = await service.search('SECRET_CIPHER_VALUE');
        expect(bySecret.isEmpty, isTrue);

        // Удалённая запись не возвращается.
        final deleted = await service.search('deleted@example.com');
        expect(deleted.isEmpty, isTrue);
      } finally {
        vault?.dispose();
        await db.close();
      }
    });

    test(
      'контакты: имя, телефон, email, компания, заметки и подзаголовок',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        try {
          await db.upsertContactRecord(
            ContactRecordsCompanion.insert(
              id: 'c1',
              displayName: const Value('Алиса Иванова'),
              phonesJson: const Value('["+7 900 111-22-33"]'),
              emailsJson: const Value('["alice@company.ru"]'),
              company: const Value('Acme Corp'),
              notes: const Value('Отвечает за серверы'),
              updatedAt: DateTime.utc(2026, 1, 5),
            ),
          );
          await db.upsertContactRecord(
            ContactRecordsCompanion.insert(
              id: 'c2',
              displayName: const Value('Алиса Удалённая'),
              updatedAt: DateTime.utc(2026, 1, 6),
              isDeleted: const Value(true),
            ),
          );

          final service = GlobalSearchService(db: db);

          final byName = await service.search('алиса');
          expect(byName.contacts.length, 1);
          expect(byName.contacts.single.id, 'c1');
          expect(byName.contacts.single.displayName, 'Алиса Иванова');
          expect(byName.contacts.single.subtitle, 'Acme Corp');

          final byPhone = await service.search('900 111');
          expect(byPhone.contacts.map((item) => item.id), <String>['c1']);

          final byEmail = await service.search('COMPANY.RU');
          expect(byEmail.contacts.map((item) => item.id), <String>['c1']);

          final byCompany = await service.search('acme');
          expect(byCompany.contacts.map((item) => item.id), <String>['c1']);

          final byNotes = await service.search('серверы');
          expect(byNotes.contacts.map((item) => item.id), <String>['c1']);

          // Многословный запрос по разным полям.
          final multi = await service.search('алиса серверы');
          expect(multi.contacts.map((item) => item.id), <String>['c1']);

          final deleted = await service.search('Удалённая');
          expect(deleted.isEmpty, isTrue);
        } finally {
          await db.close();
        }
      },
    );

    test(
      'контакты: подзаголовок берёт телефон/email при отсутствии компании',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        try {
          await db.upsertContactRecord(
            ContactRecordsCompanion.insert(
              id: 'c1',
              displayName: const Value('Боб'),
              phonesJson: const Value('["+7 900 000-00-00"]'),
              updatedAt: DateTime.utc(2026, 1, 5),
            ),
          );
          final service = GlobalSearchService(db: db);
          final results = await service.search('боб');
          expect(results.contacts.single.subtitle, '+7 900 000-00-00');
        } finally {
          await db.close();
        }
      },
    );

    test('сообщения: тело, вложение, отправитель, превью и свежесть', () async {
      final db = AppDatabase(NativeDatabase.memory());
      try {
        await db.upsertChatMessage(
          ChatMessagesCompanion.insert(
            id: 'm1',
            body: 'Отчёт по синхронизации готов',
            senderName: const Value('Bob'),
            outgoing: const Value(true),
            sentAt: DateTime.utc(2026, 1, 1),
          ),
        );
        await db.upsertChatMessage(
          ChatMessagesCompanion.insert(
            id: 'm2',
            body: '',
            senderName: const Value('Alice'),
            attachmentName: const Value('report.pdf'),
            sentAt: DateTime.utc(2026, 1, 2),
          ),
        );
        final longBody =
            'важное report ${'очень длинное сообщение о синхронизации ' * 12}';
        await db.upsertChatMessage(
          ChatMessagesCompanion.insert(
            id: 'm3',
            body: longBody,
            senderName: const Value('Bob'),
            sentAt: DateTime.utc(2026, 1, 3),
          ),
        );

        final service = GlobalSearchService(db: db);

        final byBody = await service.search('СИНХРОНИЗАЦИИ');
        expect(byBody.messages.map((item) => item.id), <String>['m3', 'm1']);
        final firstMessage = byBody.messages[1];
        expect(firstMessage.senderName, 'Bob');
        expect(firstMessage.outgoing, isTrue);
        expect(firstMessage.sentAt, DateTime.utc(2026, 1, 1));
        expect(firstMessage.preview, 'Отчёт по синхронизации готов');

        // Вложение находится, даже если тело пустое; превью — имя вложения.
        final byAttachment = await service.search('report.pdf');
        expect(byAttachment.messages.length, 1);
        expect(byAttachment.messages.single.id, 'm2');
        expect(byAttachment.messages.single.preview, 'report.pdf');
        expect(byAttachment.messages.single.outgoing, isFalse);

        // Поиск по отправителю.
        final bySender = await service.search('alice');
        expect(bySender.messages.map((item) => item.id), <String>['m2']);

        // Ранжирование: точное/префиксное вложение выше подстроки в теле,
        // при равном ранге — новее сверху, превью ограничено.
        final byReport = await service.search('report');
        expect(byReport.messages.map((item) => item.id), <String>['m2', 'm3']);
        final longPreview = byReport.messages[1].preview;
        expect(longPreview.length, lessThanOrEqualTo(122));
        expect(longPreview, contains('report'));
      } finally {
        await db.close();
      }
    });

    test('журнал: имя файла, сообщение, категория, статус и превью', () async {
      final db = AppDatabase(NativeDatabase.memory());
      try {
        await db.addLog(
          category: 'files',
          fileName: 'photo.jpg',
          direction: 'upload',
          status: 'success',
          message: 'Файл photo.jpg успешно отправлен на Phone',
          timestamp: DateTime.utc(2026, 1, 1),
        );
        await db.addLog(
          category: 'files',
          fileName: 'photo-old.jpg',
          direction: 'download',
          status: 'failed',
          message: 'Ошибка загрузки photo-old.jpg: таймаут',
          timestamp: DateTime.utc(2026, 1, 3),
        );
        await db.addLog(
          category: 'network',
          fileName: 'photo-very-long-name.jpg',
          direction: 'upload',
          status: 'success',
          message: 'photo ${'длинное описание операции ' * 15}',
          timestamp: DateTime.utc(2026, 1, 2),
        );

        final service = GlobalSearchService(db: db, perGroupLimit: 10);

        final byName = await service.search('photo');
        expect(byName.logs.length, 3);
        expect(byName.logs.first.id, isA<int>());
        // Точное совпадение fileName у photo.jpg выше префиксов/подстрок.
        final exact = byName.logs.firstWhere(
          (hit) => hit.fileName == 'photo.jpg',
        );
        expect(exact.status, 'success');
        expect(exact.preview, 'Файл photo.jpg успешно отправлен на Phone');
        expect(exact.timestamp, DateTime.utc(2026, 1, 1));

        final longHit = byName.logs.firstWhere(
          (hit) => hit.fileName == 'photo-very-long-name.jpg',
        );
        expect(longHit.preview.length, lessThanOrEqualTo(122));
        expect(longHit.preview, contains('photo'));

        // Поиск по сообщению.
        final byMessage = await service.search('таймаут');
        expect(byMessage.logs.length, 1);
        expect(byMessage.logs.single.status, 'failed');
        expect(byMessage.logs.single.fileName, 'photo-old.jpg');

        // Поиск по категории.
        final byCategory = await service.search('network');
        expect(byCategory.logs.length, 1);
        expect(byCategory.logs.single.fileName, 'photo-very-long-name.jpg');
      } finally {
        await db.close();
      }
    });

    test('устойчивость: без Vault и с неинициализированным Vault', () async {
      final db = AppDatabase(NativeDatabase.memory());
      PasswordVaultService? uninitializedVault;
      try {
        await db.upsertPasswordEntry(
          PasswordEntriesCompanion.insert(
            id: 'v1',
            title: const Value('GitHub'),
            username: const Value('alice@example.com'),
            encryptedPassword: const Value('SECRET'),
            updatedAt: DateTime.utc(2026, 1, 10),
          ),
        );
        await _insertFile(
          db,
          relativePath: 'docs/github-notes.txt',
          modifiedAt: DateTime.utc(2026, 1, 10),
        );

        // vault не передан: поиск не падает, группа Vault пустая, остальное работает.
        final withoutVault = GlobalSearchService(db: db);
        final results = await withoutVault.search('github');
        expect(results.vaultEntries, isEmpty);
        expect(results.files.length, 1);
        expect(results.totalCount, 1);

        // Vault есть, но не инициализирован (нет мастер-ключа).
        final store = InMemorySecretStore();
        uninitializedVault = PasswordVaultService(
          db: db,
          crypto: CryptoService(secretStore: store),
          secretStore: store,
        );
        final service = GlobalSearchService(db: db, vault: uninitializedVault);
        final withUninitialized = await service.search('github');
        expect(withUninitialized.vaultEntries, isEmpty);
        expect(withUninitialized.files.length, 1);
      } finally {
        uninitializedVault?.dispose();
        await db.close();
      }
    });

    test('устойчивость: недоступная БД не приводит к исключению', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final service = GlobalSearchService(db: db);
      await db.close();

      final results = await service.search('report');
      expect(results.isEmpty, isTrue);
      expect(results.totalCount, 0);
    });

    test('perGroupLimit == 0 отключает выдачу', () async {
      final db = AppDatabase(NativeDatabase.memory());
      try {
        await _insertFile(
          db,
          relativePath: 'report.txt',
          modifiedAt: DateTime.utc(2026, 1, 1),
        );
        final results = await GlobalSearchService(
          db: db,
          perGroupLimit: 0,
        ).search('report');
        expect(results.isEmpty, isTrue);
        expect(results.totalCount, 0);
      } finally {
        await db.close();
      }
    });

    test(
      'preview: сжатие пробелов, окно вокруг совпадения и лимит длины',
      () async {
        final long = 'начало ${'слово ' * 40}иголка ${'хвост ' * 40}';
        final preview = GlobalSearchService.buildPreview(long, 'иголка');
        expect(preview, contains('иголка'));
        expect(preview.length, lessThanOrEqualTo(122));
        expect(preview.contains('  '), isFalse);

        expect(
          GlobalSearchService.buildPreview('  короткий   текст  ', 'текст'),
          'короткий текст',
        );
        expect(GlobalSearchService.buildPreview('   ', 'x'), '');
      },
    );
  });
}
