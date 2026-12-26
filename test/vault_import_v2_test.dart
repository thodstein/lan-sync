import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/ui/l10n_ui.dart';
import 'package:lan_sync/ui/vault_ui/passwords_contacts_screen.dart';
import 'package:lan_sync/vault/passwords/password_vault_service.dart';
import 'package:lan_sync/vault/passwords/vault_external_import.dart';

import 'helpers/test_services.dart';

Uint8List _fixture(String name) =>
    File('test/fixtures/$name').readAsBytesSync();

String _hex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

Uint8List _sha256(List<int> data) =>
    Uint8List.fromList(crypto.sha256.convert(data).bytes);

List<int> _storedZip(Map<String, String> files) {
  final out = BytesBuilder();
  final central = BytesBuilder();
  for (final entry in files.entries) {
    final name = utf8.encode(entry.key);
    final data = utf8.encode(entry.value);
    final crc = _crc32(data);
    final localOffset = out.length;
    final local = ByteData(30);
    local.setUint32(0, 0x04034b50, Endian.little);
    local.setUint16(4, 20, Endian.little);
    local.setUint32(14, crc, Endian.little);
    local.setUint32(18, data.length, Endian.little);
    local.setUint32(22, data.length, Endian.little);
    local.setUint16(26, name.length, Endian.little);
    out
      ..add(local.buffer.asUint8List())
      ..add(name)
      ..add(data);
    final cd = ByteData(46);
    cd.setUint32(0, 0x02014b50, Endian.little);
    cd.setUint16(4, 20, Endian.little);
    cd.setUint16(6, 20, Endian.little);
    cd.setUint32(16, crc, Endian.little);
    cd.setUint32(20, data.length, Endian.little);
    cd.setUint32(24, data.length, Endian.little);
    cd.setUint16(28, name.length, Endian.little);
    cd.setUint32(42, localOffset, Endian.little);
    central
      ..add(cd.buffer.asUint8List())
      ..add(name);
  }
  final centralOffset = out.length;
  final centralSize = central.length;
  out.add(central.toBytes());
  final eocd = ByteData(22);
  eocd.setUint32(0, 0x06054b50, Endian.little);
  eocd.setUint16(8, files.length, Endian.little);
  eocd.setUint16(10, files.length, Endian.little);
  eocd.setUint32(12, centralSize, Endian.little);
  eocd.setUint32(16, centralOffset, Endian.little);
  out.add(eocd.buffer.asUint8List());
  return out.toBytes();
}

int _crc32(List<int> data) {
  var crc = 0xFFFFFFFF;
  for (final byte in data) {
    crc ^= byte;
    for (var i = 0; i < 8; i++) {
      crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB88320 : crc >> 1;
    }
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

Map<String, dynamic> _puxItem({
  required String title,
  String username = '',
  String password = '',
  String url = '',
  String notes = '',
}) {
  return <String, dynamic>{
    'title': title,
    'overview': <String, dynamic>{
      'title': title,
      'urls': <dynamic>[
        <String, dynamic>{'url': url, 'label': 'website'},
      ],
    },
    'details': <String, dynamic>{
      'login': <String, dynamic>{'username': username, 'password': password},
      'notesPlain': notes,
    },
  };
}

Uint8List _build1Pux(List<Map<String, dynamic>> items) {
  final json = jsonEncode(<String, dynamic>{
    'accounts': <dynamic>[
      <String, dynamic>{
        'vaults': <dynamic>[
          <String, dynamic>{
            'items': <dynamic>[
              for (final item in items) <String, dynamic>{'item': item},
            ],
          },
        ],
      },
    ],
  });
  return Uint8List.fromList(_storedZip(<String, String>{'export.data': json}));
}

String _v2Xml({
  required List<int> data,
  required List<int> hash,
  bool includeHash = true,
}) {
  final hexData = _hex(data).toUpperCase();
  final hashAttr = includeHash ? ' Hash="${_hex(hash).toUpperCase()}"' : '';
  return '<?xml version="1.0" encoding="utf-8"?>'
      '<KeyFile><Meta><Version>2.0</Version></Meta>'
      '<Key><Data$hashAttr>$hexData</Data></Key></KeyFile>';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('parseKdbxKeyfile: форматы KeePass', () {
    test('XML v1 (base64 32 байта) из фикстуры', () {
      final key = parseKdbxKeyfile(_fixture('sample_keyfile_v1.key'));
      expect(
        _hex(key),
        '2078c8f87c5ed177a1255b9d740e46dfc4910e3e11069598a6107388244c90fe',
      );
    });

    test('XML v2 (hex 32 байта + Hash) из фикстуры', () {
      final key = parseKdbxKeyfile(_fixture('sample_keyfile_v2.keyx'));
      expect(
        _hex(key),
        '1145c06e6b7526b8ec012b1176e7d9f0dfe01199fb2f0c765d241b4a7820245a',
      );
    });

    test('32 сырых байта используются как ключ', () {
      final key = parseKdbxKeyfile(_fixture('sample_keyfile_raw.key'));
      expect(
        _hex(key),
        'f9c5c105ad9647604e5d44f094cbc2254c8053539ea35c3ac5eb6f03db6b110e',
      );
      expect(key, hasLength(32));
    });

    test('64 hex-символа декодируются в 32 байта', () {
      final key = parseKdbxKeyfile(Uint8List.fromList(utf8.encode('ab' * 32)));
      expect(key, hasLength(32));
      expect(key.every((b) => b == 0xAB), isTrue);
    });

    test('произвольный файл хешируется SHA-256', () {
      final bytes = _fixture('sample_keyfile_hashed.txt');
      expect(bytes.length, isNot(anyOf(32, 64)));
      final key = parseKdbxKeyfile(bytes);
      expect(
        _hex(key),
        'd57db1004a549bce1e81f18e59a0a8182c15be78394c12adc69b2fe1dbf12784',
      );
      expect(key, _sha256(bytes));
      expect(
        parseKdbxKeyfile(Uint8List.fromList(utf8.encode('not a keyfile'))),
        _sha256(utf8.encode('not a keyfile')),
      );
    });

    test('XML v2: base64-совместимость и SHA-256 для данных не 32 байт', () {
      final key32 = List<int>.generate(32, (i) => i);
      final hash32 = _sha256(key32).sublist(0, 4);
      final xml32 = Uint8List.fromList(
        utf8.encode(
          '<?xml version="1.0" encoding="utf-8"?>'
          '<KeyFile><Meta><Version>2.0</Version></Meta><Key>'
          '<Data Hash="${_hex(hash32)}">${base64Encode(key32)}</Data>'
          '</Key></KeyFile>',
        ),
      );
      expect(parseKdbxKeyfile(xml32), key32);

      final data20 = List<int>.generate(20, (i) => i + 1);
      final hash20 = _sha256(data20).sublist(0, 4);
      final xml20 = Uint8List.fromList(
        utf8.encode(
          '<KeyFile><Meta><Version>2.0</Version></Meta><Key>'
          '<Data Hash="${_hex(hash20)}">${base64Encode(data20)}</Data>'
          '</Key></KeyFile>',
        ),
      );
      expect(parseKdbxKeyfile(xml20), _sha256(data20));

      // v2 без Hash (нестандартный, но безопасный: ключ проверит KDBX).
      final xmlNoHash = Uint8List.fromList(
        utf8.encode(
          '<KeyFile><Meta><Version>2.0</Version></Meta><Key>'
          '<Data>${_hex(key32)}</Data></Key></KeyFile>',
        ),
      );
      expect(parseKdbxKeyfile(xmlNoHash), key32);
    });

    test('XML v1: base64 не 32 байт хешируется SHA-256', () {
      final data = List<int>.generate(16, (i) => i);
      final xml = Uint8List.fromList(
        utf8.encode(
          '<KeyFile><Meta><Version>1.00</Version></Meta><Key>'
          '<Data>${base64Encode(data)}</Data></Key></KeyFile>',
        ),
      );
      expect(parseKdbxKeyfile(xml), _sha256(data));
    });

    test('XML не-KeyFile документ обрабатывается как произвольный файл', () {
      final xml = Uint8List.fromList(
        utf8.encode('<Other><Data>123</Data></Other>'),
      );
      expect(parseKdbxKeyfile(xml), _sha256(xml));
    });

    test('повреждённый keyfile и неподдерживаемая версия отклоняются', () {
      expect(
        () => parseKdbxKeyfile(Uint8List(0)),
        throwsA(
          isA<VaultImportException>().having(
            (e) => e.message,
            'message',
            contains('пуст'),
          ),
        ),
      );
      expect(
        () => parseKdbxKeyfile(Uint8List(maxKdbxKeyfileBytes + 1)),
        throwsA(
          isA<VaultImportException>().having(
            (e) => e.message,
            'message',
            contains('слишком большой'),
          ),
        ),
      );
      final validKey = List<int>.generate(32, (i) => i);
      final validHash = _sha256(validKey).sublist(0, 4);
      final badHash = Uint8List.fromList(
        utf8.encode(_v2Xml(data: validKey, hash: <int>[0, 0, 0, 0])),
      );
      expect(
        () => parseKdbxKeyfile(badHash),
        throwsA(
          isA<VaultImportException>().having(
            (e) => e.message,
            'message',
            contains('хеш'),
          ),
        ),
      );
      final validV2 = Uint8List.fromList(
        utf8.encode(_v2Xml(data: validKey, hash: validHash)),
      );
      expect(parseKdbxKeyfile(validV2), validKey);
      expect(
        () => parseKdbxKeyfile(
          Uint8List.fromList(
            utf8.encode(
              '<KeyFile><Meta><Version>3.0</Version></Meta>'
              '<Key><Data>AAAA</Data></Key></KeyFile>',
            ),
          ),
        ),
        throwsA(
          isA<VaultImportException>().having(
            (e) => e.message,
            'message',
            contains('версия'),
          ),
        ),
      );
      expect(
        () => parseKdbxKeyfile(
          Uint8List.fromList(
            utf8.encode(
              '<KeyFile><Meta><Version>1.00</Version></Meta>'
              '<Key><Data>@@@</Data></Key></KeyFile>',
            ),
          ),
        ),
        throwsA(isA<VaultImportException>()),
      );
      expect(
        () => parseKdbxKeyfile(
          Uint8List.fromList(utf8.encode('<KeyFile><Meta/></KeyFile>')),
        ),
        throwsA(isA<VaultImportException>()),
      );
      // 64 hex-символа, но не hex (например, буквы G) => хешируются.
      final notHex = Uint8List.fromList(utf8.encode('g' * 64));
      expect(parseKdbxKeyfile(notHex), _sha256(notHex));
    });
  });

  group('parseKdbx: keyfile + пароль', () {
    test('XML v1 keyfile + пароль (фикстура pykeepass)', () {
      final items = parseKdbx(
        _fixture('sample_kdbx4_keyfile.kdbx'),
        'TestMaster1!',
        keyfile: _fixture('sample_keyfile_v1.key'),
      );
      expect(items, hasLength(2));
      final github = items.firstWhere((item) => item.title == 'GitHub');
      expect(github.username, 'octocat');
      expect(github.password, 'SuperSecret123!');
      expect(github.url, 'https://github.com');
      expect(github.notes, 'Test note');
      final mail = items.firstWhere((item) => item.title == 'Mail');
      expect(mail.password, 'MailPass2!');
    });

    test('XML v2 keyfile + пароль (фикстура pykeepass)', () {
      final items = parseKdbx(
        _fixture('sample_kdbx4_keyfile_v2.kdbx'),
        'TestMaster1!',
        keyfile: _fixture('sample_keyfile_v2.keyx'),
      );
      expect(items, hasLength(2));
      expect(
        items.firstWhere((item) => item.title == 'GitHub').password,
        'SuperSecret123!',
      );
    });

    test('только keyfile (пустой пароль) с 32 сырыми байтами', () {
      final items = parseKdbx(
        _fixture('sample_kdbx4_keyfile_only.kdbx'),
        '',
        keyfile: _fixture('sample_keyfile_raw.key'),
      );
      expect(items, hasLength(2));
      expect(
        items.firstWhere((item) => item.title == 'GitHub').password,
        'SuperSecret123!',
      );
    });

    test('произвольный файл как keyfile (SHA-256)', () {
      final items = parseKdbx(
        _fixture('sample_kdbx4_keyfile_hashed.kdbx'),
        'TestMaster1!',
        keyfile: _fixture('sample_keyfile_hashed.txt'),
      );
      expect(items, hasLength(2));
    });

    test('неверный пароль, keyfile или их отсутствие отклоняются', () {
      final v1Db = _fixture('sample_kdbx4_keyfile.kdbx');
      final v1Key = _fixture('sample_keyfile_v1.key');
      expect(
        () => parseKdbx(v1Db, 'WrongPassword!', keyfile: v1Key),
        throwsA(
          isA<VaultImportException>().having(
            (e) => e.message,
            'message',
            contains('Неверный пароль'),
          ),
        ),
      );
      expect(
        () => parseKdbx(v1Db, 'TestMaster1!'),
        throwsA(isA<VaultImportException>()),
      );
      expect(
        () => parseKdbx(
          v1Db,
          'TestMaster1!',
          keyfile: _fixture('sample_keyfile_v2.keyx'),
        ),
        throwsA(isA<VaultImportException>()),
      );
      // Пароль-only база с лишним keyfile.
      expect(
        () => parseKdbx(
          _fixture('sample_kdbx4.kdbx'),
          'TestMaster1!',
          keyfile: v1Key,
        ),
        throwsA(isA<VaultImportException>()),
      );
      // Keyfile-only база: пустой пароль без keyfile и непустой пароль.
      expect(
        () => parseKdbx(_fixture('sample_kdbx4_keyfile_only.kdbx'), ''),
        throwsA(
          isA<VaultImportException>().having(
            (e) => e.message,
            'message',
            contains('keyfile'),
          ),
        ),
      );
      expect(
        () => parseKdbx(
          _fixture('sample_kdbx4_keyfile_only.kdbx'),
          'TestMaster1!',
          keyfile: _fixture('sample_keyfile_raw.key'),
        ),
        throwsA(isA<VaultImportException>()),
      );
      expect(
        () => parseKdbx(v1Db, '', keyfile: Uint8List(0)),
        throwsA(isA<VaultImportException>()),
      );
      expect(
        () => parseKdbx(
          v1Db,
          'TestMaster1!',
          keyfile: Uint8List(maxKdbxKeyfileBytes + 1),
        ),
        throwsA(isA<VaultImportException>()),
      );
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('KDBX 3.1 + XML v1 keyfile (фикстура собрана вручную)', () {
      final items = parseKdbx(
        _fixture('sample_kdbx3_keyfile.kdbx'),
        'TestMaster1!',
        keyfile: _fixture('sample_keyfile_v1.key'),
      );
      expect(items, hasLength(2));
      final github = items.firstWhere((item) => item.title == 'GitHub');
      expect(github.username, 'octocat');
      expect(github.password, 'SuperSecret123!');
      expect(github.url, 'https://github.com');
      expect(github.notes, 'Test note');
      final mail = items.firstWhere((item) => item.title == 'Mail');
      expect(mail.password, 'MailPass2!');
      expect(
        () => parseKdbx(
          _fixture('sample_kdbx3_keyfile.kdbx'),
          'TestMaster1!',
          keyfile: _fixture('sample_keyfile_v2.keyx'),
        ),
        throwsA(isA<VaultImportException>()),
      );
    });

    test('пароль-only база без keyfile по-прежнему расшифровывается', () {
      final items = parseKdbx(_fixture('sample_kdbx4.kdbx'), 'TestMaster1!');
      expect(items, hasLength(2));
      expect(
        items.firstWhere((item) => item.title == 'GitHub').password,
        'SuperSecret123!',
      );
    });
  });

  group('PasswordVaultService: предпросмотр и конфликтная политика', () {
    late AppDatabase db;
    late PasswordVaultService vault;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      final store = InMemorySecretStore();
      vault = PasswordVaultService(
        db: db,
        crypto: CryptoService(secretStore: store),
        secretStore: store,
        recoveryIterations: 1000,
      );
      await vault.createVault();
    });

    tearDown(() async {
      vault.dispose();
      await db.close();
    });

    test(
      '1PUX: preview -> import -> повторный preview и skipExisting',
      () async {
        final bytes = _fixture('sample_1pux.1pux');
        final initial = await vault.preview1Pux(bytes);
        expect(initial.total, 2);
        expect(initial.newCount, 2);
        expect(initial.duplicateCount, 0);
        expect(initial.hasDuplicates, isFalse);
        expect(initial.items, hasLength(2));
        final github = initial.items.firstWhere(
          (item) => item.title == 'GitHub',
        );
        expect(github.username, 'octocat');
        expect(github.url, 'https://github.com');
        expect(github.hasPassword, isTrue);
        expect(github.hasNotes, isTrue);
        expect(github.isDuplicate, isFalse);

        final first = await vault.import1PuxWithResult(bytes);
        expect(first.importedNew, 2);
        expect(first.replaced, 0);
        expect(first.skipped, 0);
        expect(first.applied, 2);
        expect(first.total, 2);

        final second = await vault.preview1Pux(bytes);
        expect(second.total, 2);
        expect(second.newCount, 0);
        expect(second.duplicateCount, 2);
        expect(second.hasDuplicates, isTrue);
        expect(second.items.every((item) => item.isDuplicate), isTrue);

        final skipped = await vault.import1PuxWithResult(
          bytes,
          policy: VaultImportConflictPolicy.skipExisting,
        );
        expect(skipped.importedNew, 0);
        expect(skipped.replaced, 0);
        expect(skipped.skipped, 2);
        expect(skipped.applied, 0);
        expect(await db.getPasswordEntries(), hasLength(2));

        final added = await vault.import1PuxWithResult(
          bytes,
          policy: VaultImportConflictPolicy.addAnyway,
        );
        expect(added.importedNew, 2);
        expect(added.replaced, 0);
        expect(added.skipped, 0);
        expect(await db.getPasswordEntries(), hasLength(4));
      },
    );

    test(
      '1PUX: replaceExisting заменяет поля, сохраняет id/метаданные и историю',
      () async {
        final bytes = _fixture('sample_1pux.1pux');
        await vault.import1Pux(bytes);
        var entries = await db.getPasswordEntries();
        expect(entries, hasLength(2));
        final github = entries.firstWhere((entry) => entry.title == 'GitHub');
        await vault.saveEntry(
          id: github.id,
          title: github.title,
          username: github.username,
          password: 'SuperSecret1!',
          url: github.url,
          notes: github.notes,
          category: 'Work',
          tags: 'dev, main',
          isFavorite: true,
        );
        final modified = _build1Pux(<Map<String, dynamic>>[
          _puxItem(
            title: '  github ',
            username: ' OctoCat ',
            password: 'NewSecret9!',
            url: ' HTTPS://GITHUB.COM ',
            notes: 'Updated note',
          ),
          _puxItem(
            title: 'NewService',
            username: 'new-user',
            password: 'NewPass1!',
            url: 'https://new.example',
            notes: 'Fresh notes',
          ),
        ]);
        final preview = await vault.preview1Pux(modified);
        expect(preview.total, 2);
        expect(preview.newCount, 1);
        expect(preview.duplicateCount, 1);
        expect(
          preview.items.firstWhere((item) => item.isDuplicate).title,
          'github',
        );

        final result = await vault.import1PuxWithResult(
          modified,
          policy: VaultImportConflictPolicy.replaceExisting,
        );
        expect(result.importedNew, 1);
        expect(result.replaced, 1);
        expect(result.skipped, 0);
        expect(result.applied, 2);

        entries = await db.getPasswordEntries();
        expect(entries, hasLength(3));
        final updated = entries.firstWhere((entry) => entry.id == github.id);
        expect(updated.title, 'github');
        expect(updated.username, 'OctoCat');
        expect(updated.url, 'HTTPS://GITHUB.COM');
        expect(updated.notes, 'Updated note');
        expect(updated.isFavorite, isTrue);
        expect(updated.category, 'Work');
        expect(updated.tags, 'dev, main');
        expect(await vault.revealPassword(github.id), 'NewSecret9!');
        expect(await vault.passwordHistoryCount(github.id), 1);
        final history = await vault.revealPasswordHistory(github.id);
        expect(history.single.password, 'SuperSecret1!');
        final newService = entries.firstWhere(
          (entry) => entry.title == 'NewService',
        );
        expect(await vault.revealPassword(newService.id), 'NewPass1!');
        expect(newService.notes, 'Fresh notes');
        final logs = await db.getLogs();
        expect(
          logs.any(
            (log) =>
                log.message.contains('1Password') &&
                log.message.contains('новых: 1') &&
                log.message.contains('заменено: 1') &&
                log.message.contains('пропущено: 0'),
          ),
          isTrue,
        );
      },
    );

    test(
      '1PUX: import1Pux возвращает число применённых и принимает policy',
      () async {
        final bytes = _fixture('sample_1pux.1pux');
        expect(await vault.import1Pux(bytes), 2);
        expect(await vault.import1Pux(bytes), 2);
        expect(await db.getPasswordEntries(), hasLength(4));
        expect(
          await vault.import1Pux(
            bytes,
            policy: VaultImportConflictPolicy.skipExisting,
          ),
          0,
        );
        expect(await db.getPasswordEntries(), hasLength(4));
      },
    );

    test(
      '1PUX: удалённые (tombstone) записи не считаются дубликатами',
      () async {
        final bytes = _fixture('sample_1pux.1pux');
        await vault.import1Pux(bytes);
        final github = (await db.getPasswordEntries()).firstWhere(
          (entry) => entry.title == 'GitHub',
        );
        await vault.deleteEntry(github.id);
        expect(await db.getPasswordEntries(), hasLength(1));

        final preview = await vault.preview1Pux(bytes);
        expect(preview.total, 2);
        expect(preview.newCount, 1);
        expect(preview.duplicateCount, 1);
        expect(
          preview.items
              .firstWhere((item) => item.title == 'GitHub')
              .isDuplicate,
          isFalse,
        );
        final result = await vault.import1PuxWithResult(
          bytes,
          policy: VaultImportConflictPolicy.skipExisting,
        );
        expect(result.importedNew, 1);
        expect(result.skipped, 1);
        expect(await db.getPasswordEntries(), hasLength(2));
        expect(await db.getPasswordEntries(includeDeleted: true), hasLength(3));
      },
    );

    test('KDBX keyfile: preview/import/skipExisting и ошибки ключей', () async {
      final dbBytes = _fixture('sample_kdbx4_keyfile.kdbx');
      final keyfile = _fixture('sample_keyfile_v1.key');
      final preview = await vault.previewKdbx(
        dbBytes,
        'TestMaster1!',
        keyfile: keyfile,
      );
      expect(preview.total, 2);
      expect(preview.newCount, 2);
      expect(preview.duplicateCount, 0);
      expect(preview.items.every((item) => item.hasPassword), isTrue);
      expect(preview.items.every((item) => item.hasNotes), isTrue);
      expect(preview.items.any((item) => item.title == 'GitHub'), isTrue);

      final result = await vault.importKdbxWithResult(
        dbBytes,
        'TestMaster1!',
        keyfile: keyfile,
      );
      expect(result.importedNew, 2);
      expect(result.replaced, 0);
      expect(result.skipped, 0);
      final github = (await db.getPasswordEntries()).firstWhere(
        (entry) => entry.title == 'GitHub',
      );
      expect(await vault.revealPassword(github.id), 'SuperSecret123!');

      final second = await vault.previewKdbx(
        dbBytes,
        'TestMaster1!',
        keyfile: keyfile,
      );
      expect(second.newCount, 0);
      expect(second.duplicateCount, 2);
      final skipped = await vault.importKdbxWithResult(
        dbBytes,
        'TestMaster1!',
        keyfile: keyfile,
        policy: VaultImportConflictPolicy.skipExisting,
      );
      expect(skipped.importedNew, 0);
      expect(skipped.replaced, 0);
      expect(skipped.skipped, 2);
      expect(await db.getPasswordEntries(), hasLength(2));

      await expectLater(
        vault.previewKdbx(
          dbBytes,
          'TestMaster1!',
          keyfile: _fixture('sample_keyfile_raw.key'),
        ),
        throwsA(
          isA<VaultException>().having(
            (e) => e.message,
            'message',
            contains('Неверный пароль'),
          ),
        ),
      );
      await expectLater(
        vault.previewKdbx(dbBytes, 'TestMaster1!'),
        throwsA(
          isA<VaultException>().having(
            (e) => e.message,
            'message',
            contains('Неверный пароль'),
          ),
        ),
      );
      await expectLater(
        vault.importKdbx(dbBytes, 'WrongPass', keyfile: keyfile),
        throwsA(
          isA<VaultException>().having(
            (e) => e.message,
            'message',
            contains('Неверный пароль'),
          ),
        ),
      );
      expect(await db.getPasswordEntries(), hasLength(2));
    }, timeout: const Timeout(Duration(minutes: 3)));

    test('KDBX keyfile-only: пустой пароль + 32 сырых байта', () async {
      final dbBytes = _fixture('sample_kdbx4_keyfile_only.kdbx');
      final raw = _fixture('sample_keyfile_raw.key');
      final preview = await vault.previewKdbx(dbBytes, '', keyfile: raw);
      expect(preview.newCount, 2);
      final result = await vault.importKdbxWithResult(
        dbBytes,
        '',
        keyfile: raw,
      );
      expect(result.importedNew, 2);
      final github = (await db.getPasswordEntries()).firstWhere(
        (entry) => entry.title == 'GitHub',
      );
      expect(await vault.revealPassword(github.id), 'SuperSecret123!');
      await expectLater(
        vault.importKdbx(dbBytes, ''),
        throwsA(
          isA<VaultException>().having(
            (e) => e.message,
            'message',
            contains('keyfile'),
          ),
        ),
      );
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('KDBX: XML v2 keyfile и произвольный файл-хеш', () async {
      final v2Count = await vault.importKdbx(
        _fixture('sample_kdbx4_keyfile_v2.kdbx'),
        'TestMaster1!',
        keyfile: _fixture('sample_keyfile_v2.keyx'),
      );
      expect(v2Count, 2);
      expect(await db.getPasswordEntries(), hasLength(2));

      final hashedDb = _fixture('sample_kdbx4_keyfile_hashed.kdbx');
      final hashedKey = _fixture('sample_keyfile_hashed.txt');
      final preview = await vault.previewKdbx(
        hashedDb,
        'TestMaster1!',
        keyfile: hashedKey,
      );
      expect(preview.duplicateCount, 2);
      expect(preview.newCount, 0);
      final skipped = await vault.importKdbxWithResult(
        hashedDb,
        'TestMaster1!',
        keyfile: hashedKey,
        policy: VaultImportConflictPolicy.skipExisting,
      );
      expect(skipped.skipped, 2);
      expect(await db.getPasswordEntries(), hasLength(2));
    }, timeout: const Timeout(Duration(minutes: 2)));

    test(
      'KDBX replaceExisting поверх 1PUX: id сохраняется, пароль заменяется',
      () async {
        await vault.import1Pux(_fixture('sample_1pux.1pux'));
        final before = await db.getPasswordEntries();
        final githubBefore = before.firstWhere(
          (entry) => entry.title == 'GitHub',
        );

        final dbBytes = _fixture('sample_kdbx4_keyfile.kdbx');
        final keyfile = _fixture('sample_keyfile_v1.key');
        final preview = await vault.previewKdbx(
          dbBytes,
          'TestMaster1!',
          keyfile: keyfile,
        );
        expect(preview.total, 2);
        expect(preview.duplicateCount, 1);
        expect(preview.newCount, 1);
        expect(
          preview.items
              .firstWhere((item) => item.title == 'GitHub')
              .isDuplicate,
          isTrue,
        );
        expect(
          preview.items.firstWhere((item) => item.title == 'Mail').isDuplicate,
          isFalse,
        );

        final result = await vault.importKdbxWithResult(
          dbBytes,
          'TestMaster1!',
          keyfile: keyfile,
          policy: VaultImportConflictPolicy.replaceExisting,
        );
        expect(result.importedNew, 1);
        expect(result.replaced, 1);
        expect(result.skipped, 0);

        final entries = await db.getPasswordEntries();
        expect(entries, hasLength(3));
        final updated = entries.firstWhere(
          (entry) => entry.id == githubBefore.id,
        );
        expect(await vault.revealPassword(updated.id), 'SuperSecret123!');
        expect(updated.notes, 'Test note');
        expect(await vault.passwordHistoryCount(updated.id), 1);
        expect(
          entries.any((entry) => entry.title == 'https://bank.example'),
          isTrue,
        );
        final mail = entries.firstWhere((entry) => entry.title == 'Mail');
        expect(await vault.revealPassword(mail.id), 'MailPass2!');
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );
  });

  group('VaultImportPreviewDialog: UI', () {
    testWidgets(
      'показывает превью без паролей и возвращает выбранную политику',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 2.625;
        addTearDown(tester.view.reset);
        final test = await createTestServices(
          tester,
          isAndroid: true,
          seedVault: false,
        );
        try {
          VaultImportConflictPolicy? chosen;
          const preview = VaultImportPreview(
            total: 3,
            newCount: 1,
            duplicateCount: 2,
            items: <VaultImportPreviewItem>[
              VaultImportPreviewItem(
                title: 'GitHub',
                username: 'octocat',
                url: 'https://github.com',
                hasPassword: true,
                hasNotes: true,
                isDuplicate: true,
              ),
              VaultImportPreviewItem(
                title: 'Mail',
                username: 'alice@example.com',
                url: 'https://mail.example',
                hasPassword: true,
                hasNotes: false,
                isDuplicate: true,
              ),
              VaultImportPreviewItem(
                title: 'NewService',
                username: 'new-user',
                url: 'https://new.example',
                hasPassword: true,
                hasNotes: false,
                isDuplicate: false,
              ),
            ],
          );
          await tester.pumpWidget(
            testApp(
              test,
              Scaffold(
                body: Builder(
                  builder: (context) => Center(
                    child: FilledButton(
                      onPressed: () async {
                        chosen = await showDialog<VaultImportConflictPolicy>(
                          context: context,
                          builder: (_) => const VaultImportPreviewDialog(
                            fileName: 'export.1pux',
                            preview: preview,
                          ),
                        );
                      },
                      child: const Text('open-preview'),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump(const Duration(milliseconds: 100));
          await tester.tap(find.text('open-preview'));
          await tester.pumpAndSettle();

          expect(find.text('Предпросмотр импорта'), findsOneWidget);
          expect(find.text('export.1pux'), findsOneWidget);
          expect(find.text('Всего'), findsOneWidget);
          expect(find.text('Новых'), findsOneWidget);
          expect(find.text('Дубликатов'), findsOneWidget);
          expect(find.text('3'), findsOneWidget);
          expect(find.text('GitHub'), findsOneWidget);
          expect(find.text('octocat · https://github.com'), findsOneWidget);
          expect(find.text('Дубликат'), findsNWidgets(2));
          expect(find.text('Новый'), findsOneWidget);
          expect(find.byTooltip('Есть пароль'), findsNWidgets(3));
          expect(find.byTooltip('Есть заметки'), findsOneWidget);
          expect(find.text('Пропустить дубликаты'), findsOneWidget);
          expect(find.text('Заменить существующие'), findsOneWidget);
          expect(find.text('Добавить всё равно'), findsOneWidget);
          expect(find.textContaining('SuperSecret'), findsNothing);
          expect(find.textContaining('BankPass'), findsNothing);
          expect(tester.takeException(), isNull);

          await tester.ensureVisible(find.text('Заменить существующие'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Заменить существующие'));
          await tester.pumpAndSettle();
          await tester.ensureVisible(find.text('Импортировать'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Импортировать'));
          await tester.pumpAndSettle();
          expect(chosen, VaultImportConflictPolicy.replaceExisting);
        } finally {
          await disposeTestServices(tester, test);
        }
      },
    );

    testWidgets(
      'при одних дубликатах skip блокирует импорт, addAnyway включает',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 2.625;
        addTearDown(tester.view.reset);
        final test = await createTestServices(
          tester,
          isAndroid: true,
          seedVault: false,
        );
        try {
          VaultImportConflictPolicy? chosen;
          const preview = VaultImportPreview(
            total: 2,
            newCount: 0,
            duplicateCount: 2,
            items: <VaultImportPreviewItem>[
              VaultImportPreviewItem(
                title: 'GitHub',
                username: 'octocat',
                url: 'https://github.com',
                hasPassword: true,
                hasNotes: true,
                isDuplicate: true,
              ),
              VaultImportPreviewItem(
                title: 'Mail',
                username: 'alice@example.com',
                url: 'https://mail.example',
                hasPassword: true,
                hasNotes: false,
                isDuplicate: true,
              ),
            ],
          );
          await tester.pumpWidget(
            testApp(
              test,
              Scaffold(
                body: Builder(
                  builder: (context) => Center(
                    child: FilledButton(
                      onPressed: () async {
                        chosen = await showDialog<VaultImportConflictPolicy>(
                          context: context,
                          builder: (_) => const VaultImportPreviewDialog(
                            fileName: 'export.kdbx',
                            preview: preview,
                          ),
                        );
                      },
                      child: const Text('open-preview'),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump(const Duration(milliseconds: 100));
          await tester.tap(find.text('open-preview'));
          await tester.pumpAndSettle();

          expect(
            find.text('Нет записей для применения с выбранной политикой.'),
            findsOneWidget,
          );
          FilledButton importButton() => tester.widget<FilledButton>(
            find
                .ancestor(
                  of: find.text('Импортировать'),
                  matching: find.byWidgetPredicate((w) => w is FilledButton),
                )
                .first,
          );
          expect(importButton().onPressed, isNull);

          await tester.ensureVisible(find.text('Добавить всё равно'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Добавить всё равно'));
          await tester.pumpAndSettle();
          expect(
            find.text('Нет записей для применения с выбранной политикой.'),
            findsNothing,
          );
          expect(importButton().onPressed, isNotNull);

          await tester.ensureVisible(find.text('Импортировать'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Импортировать'));
          await tester.pumpAndSettle();
          expect(chosen, VaultImportConflictPolicy.addAnyway);
        } finally {
          await disposeTestServices(tester, test);
        }
      },
    );
  });
}
