import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/vault/passwords/password_vault_service.dart';
import 'package:lan_sync/vault/passwords/vault_external_import.dart';

Uint8List _fixture(String name) =>
    File('test/fixtures/$name').readAsBytesSync();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('1Password .1pux', () {
    test('parse1Pux читает overview/details, TOTP и пропускает заметки', () {
      final items = parse1Pux(_fixture('sample_1pux.1pux'));
      expect(items, hasLength(2));
      final github = items.first;
      expect(github.title, 'GitHub');
      expect(github.username, 'octocat');
      expect(github.password, 'SuperSecret1!');
      expect(github.url, 'https://github.com');
      expect(github.notes, contains('Main account'));
      expect(github.notes, contains('otpauth://totp/GitHub'));
      final bank = items.last;
      expect(bank.title, 'https://bank.example');
      expect(bank.username, 'alice');
      expect(bank.password, 'BankPass2!');
      expect(bank.url, 'https://bank.example');
    });

    test('поддерживает плоскую структуру полей fields/urls', () {
      final zip = _zipWithExportData(
        jsonEncode(<String, dynamic>{
          'accounts': <dynamic>[
            <String, dynamic>{
              'vaults': <dynamic>[
                <String, dynamic>{
                  'items': <dynamic>[
                    <String, dynamic>{
                      'item': <String, dynamic>{
                        'title': 'Legacy',
                        'notesPlain': 'old note',
                        'fields': <dynamic>[
                          <String, dynamic>{
                            'id': 'username',
                            'value': 'legacy-user',
                          },
                          <String, dynamic>{
                            'id': 'password',
                            'value': 'LegacyPass!',
                          },
                          <String, dynamic>{
                            'id': 'totp',
                            'value':
                                'otpauth://totp/Legacy?secret=JBSWY3DPEHPK3PXP',
                          },
                        ],
                        'urls': <dynamic>[
                          <String, dynamic>{'url': 'https://legacy.example'},
                        ],
                      },
                    },
                  ],
                },
              ],
            },
          ],
        }),
      );
      final items = parse1Pux(Uint8List.fromList(zip));
      expect(items, hasLength(1));
      expect(items.single.title, 'Legacy');
      expect(items.single.username, 'legacy-user');
      expect(items.single.password, 'LegacyPass!');
      expect(items.single.url, 'https://legacy.example');
      expect(items.single.notes, contains('otpauth://totp/Legacy'));
    });

    test('ошибки: не ZIP, отсутствует export.data, некорректный JSON', () {
      expect(
        () => parse1Pux(Uint8List.fromList(<int>[1, 2, 3, 4])),
        throwsA(isA<VaultImportException>()),
      );
      expect(
        () => parse1Pux(Uint8List.fromList(_zipWithText('other.txt', 'hello'))),
        throwsA(isA<VaultImportException>()),
      );
      expect(
        () => parse1Pux(Uint8List.fromList(_zipWithExportData('{not json'))),
        throwsA(isA<VaultImportException>()),
      );
    });

    test(
      'parse1Pux ограничивает размер архива и распакованного export.data',
      () {
        final bytes = _fixture('sample_1pux.1pux');
        expect(
          () => parse1Pux(bytes, maxBytes: 64),
          throwsA(isA<VaultImportException>()),
        );
        expect(
          () => parse1Pux(bytes, maxBytes: bytes.length),
          throwsA(isA<VaultImportException>()),
        );
        expect(
          () => parse1Pux(bytes, maxBytes: 0),
          throwsA(isA<VaultImportException>()),
        );
      },
    );

    test('parse1Pux ограничивает распакованный deflate export.data (zip-bomb)', () {
      final bombJson =
          '{"accounts":[{"vaults":[{"items":[]}]}],"pad":"${'A' * (2 * 1024 * 1024)}"}';
      final bombArchive = Archive()
        ..addFile(ArchiveFile.string('export.data', bombJson));
      final bombZip = ZipEncoder().encode(bombArchive);
      expect(bombZip.length, lessThan(bombJson.length ~/ 4));
      expect(
        () => parse1Pux(Uint8List.fromList(bombZip), maxBytes: 4096),
        throwsA(
          isA<VaultImportException>().having(
            (error) => error.message,
            'message',
            contains('слишком большой'),
          ),
        ),
      );

      final validArchive = Archive()
        ..addFile(ArchiveFile.string('export.data', '{"accounts":[]}'));
      final validZip = ZipEncoder().encode(validArchive);
      expect(parse1Pux(Uint8List.fromList(validZip)), isEmpty);
    });
  });

  group('KeePass .kdbx', () {
    test('parseKdbx расшифровывает KDBX4 (Argon2d + AES + gzip)', () {
      final items = parseKdbx(_fixture('sample_kdbx4.kdbx'), 'TestMaster1!');
      expect(items, hasLength(2));
      final github = items.firstWhere((item) => item.title == 'GitHub');
      expect(github.username, 'octocat');
      expect(github.password, 'SuperSecret123!');
      expect(github.url, 'https://github.com');
      expect(github.notes, 'Test note');
      final mail = items.firstWhere((item) => item.title == 'Mail');
      expect(mail.username, 'alice@example.com');
      expect(mail.password, 'MailPass2!');
      expect(mail.url, 'https://mail.example');
      expect(mail.notes, 'Second note');
    });

    test('неверный пароль и повреждённый файл отклоняются', () {
      expect(
        () => parseKdbx(_fixture('sample_kdbx4.kdbx'), 'WrongPassword!'),
        throwsA(
          isA<VaultImportException>().having(
            (e) => e.message,
            'message',
            contains('Неверный пароль'),
          ),
        ),
      );
      final corrupted = Uint8List.fromList(_fixture('sample_kdbx4.kdbx'));
      corrupted[corrupted.length - 10] ^= 0xFF;
      expect(
        () => parseKdbx(corrupted, 'TestMaster1!'),
        throwsA(isA<VaultImportException>()),
      );
      final notKdbx = Uint8List.fromList(utf8.encode('plain text'));
      expect(
        () => parseKdbx(notKdbx, 'TestMaster1!'),
        throwsA(isA<VaultImportException>()),
      );
      expect(
        () => parseKdbx(_fixture('sample_kdbx4.kdbx'), ''),
        throwsA(isA<VaultImportException>()),
      );
    });
  });

  group('PasswordVaultService: импорт .1pux/.kdbx', () {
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

    test('импорт .1pux шифрует пароли и пишет журнал', () async {
      final count = await vault.import1Pux(_fixture('sample_1pux.1pux'));
      expect(count, 2);
      final entries = await db.getPasswordEntries();
      expect(entries, hasLength(2));
      final github = entries.firstWhere((e) => e.title == 'GitHub');
      expect(github.encryptedPassword, isNot(contains('SuperSecret1!')));
      expect(await vault.revealPassword(github.id), 'SuperSecret1!');
      expect(github.notes, contains('otpauth://totp/GitHub'));
      final logs = await db.getLogs();
      expect(logs.any((log) => log.message.contains('1Password')), isTrue);
    });

    test('импорт .kdbx и отклонение неверного пароля', () async {
      expect(
        () => vault.importKdbx(_fixture('sample_kdbx4.kdbx'), 'bad-pass'),
        throwsA(isA<VaultException>()),
      );
      expect(await db.getPasswordEntries(), isEmpty);
      final count = await vault.importKdbx(
        _fixture('sample_kdbx4.kdbx'),
        'TestMaster1!',
      );
      expect(count, 2);
      final entries = await db.getPasswordEntries();
      final github = entries.firstWhere((e) => e.title == 'GitHub');
      expect(await vault.revealPassword(github.id), 'SuperSecret123!');
      final logs = await db.getLogs();
      expect(logs.any((log) => log.message.contains('KeePass')), isTrue);
    });
  });
}

List<int> _zipWithText(String name, String text) {
  // Минимальный ZIP (stored) без внешних зависимостей: достаточно для
  // проверки ошибок парсера (валидный архив без export.data).
  return <int>[] + _storedZip(<String, String>{name: text});
}

List<int> _zipWithExportData(String data) =>
    _storedZip(<String, String>{'export.data': data});

List<int> _storedZip(Map<String, String> files) {
  // Используем archive через тестовый сервис? Проще сформировать ZIP через
  // archive-пакет, уже подключённый как прямая зависимость.
  return _buildZip(files);
}

List<int> _buildZip(Map<String, String> files) {
  // Локальная реализация ZIP-stored, чтобы не зависеть от деталей API.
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
    local.setUint16(6, 0, Endian.little);
    local.setUint16(8, 0, Endian.little);
    local.setUint16(10, 0, Endian.little);
    local.setUint16(12, 0, Endian.little);
    local.setUint32(14, crc, Endian.little);
    local.setUint32(18, data.length, Endian.little);
    local.setUint32(22, data.length, Endian.little);
    local.setUint16(26, name.length, Endian.little);
    local.setUint16(28, 0, Endian.little);
    out
      ..add(local.buffer.asUint8List())
      ..add(name)
      ..add(data);
    final cd = ByteData(46);
    cd.setUint32(0, 0x02014b50, Endian.little);
    cd.setUint16(4, 20, Endian.little);
    cd.setUint16(6, 20, Endian.little);
    cd.setUint16(8, 0, Endian.little);
    cd.setUint16(10, 0, Endian.little);
    cd.setUint16(12, 0, Endian.little);
    cd.setUint16(14, 0, Endian.little);
    cd.setUint32(16, crc, Endian.little);
    cd.setUint32(20, data.length, Endian.little);
    cd.setUint32(24, data.length, Endian.little);
    cd.setUint16(28, name.length, Endian.little);
    cd.setUint16(30, 0, Endian.little);
    cd.setUint16(32, 0, Endian.little);
    cd.setUint16(34, 0, Endian.little);
    cd.setUint16(36, 0, Endian.little);
    cd.setUint32(38, 0, Endian.little);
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
  eocd.setUint16(4, 0, Endian.little);
  eocd.setUint16(6, 0, Endian.little);
  eocd.setUint16(8, files.length, Endian.little);
  eocd.setUint16(10, files.length, Endian.little);
  eocd.setUint32(12, centralSize, Endian.little);
  eocd.setUint32(16, centralOffset, Endian.little);
  eocd.setUint16(20, 0, Endian.little);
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
