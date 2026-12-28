import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/models/contact_models.dart';
import 'package:lan_sync/l10n/l10n.dart';
import 'package:lan_sync/vault/passwords/totp.dart';
import 'package:lan_sync/core/models/enums.dart';
import 'package:lan_sync/core/utils/path_sanitizer.dart';
import 'package:lan_sync/sync/scanner/file_scanner.dart';
import 'package:lan_sync/vault/contacts/contacts_sync_service.dart';
import 'package:lan_sync/vault/passwords/password_generator.dart';
import 'package:lan_sync/vault/passwords/password_vault_service.dart';

void main() {
  group('PathSanitizer', () {
    test('заменяет запрещённые в Windows символы и чистит хвосты', () {
      final sanitized = PathSanitizer.sanitizeFileName(
        'a<b>c:d"e/f\\g|h?i*j.txt',
      );
      expect(sanitized, isNot(contains(RegExp(r'[<>:"/\\|?*]'))));
      expect(sanitized.endsWith('.txt'), isTrue);

      expect(PathSanitizer.sanitizeFileName('name. . .'), 'name');
      expect(PathSanitizer.sanitizeFileName('CON.txt'), '_CON.txt');
      expect(PathSanitizer.sanitizeFileName('   '), 'unnamed');
    });

    test('санитайзит относительный путь и удаляет ..', () {
      final result = PathSanitizer.sanitizeRelativePath('../foo/bar<1>.txt');
      expect(result.sanitizedPath, 'foo/bar_1_.txt');
      expect(result.changed, isTrue);
      expect(PathSanitizer.isSafeRelativePath('../secret'), isFalse);
      expect(PathSanitizer.isSafeRelativePath('/abs/path'), isFalse);
      expect(PathSanitizer.isSafeRelativePath('C:/Windows'), isFalse);
      expect(PathSanitizer.isSafeRelativePath('docs/report.pdf'), isTrue);
    });

    test('укорачивает длинный путь, сохраняя расширение и связь по хешу', () {
      final longName = '${'очень_длинное_имя_' * 20}.pdf';
      final original = 'documents/${'папка/' * 30}$longName';
      final result = PathSanitizer.sanitizeRelativePath(
        original,
        maxLength: 120,
      );
      expect(result.shortened, isTrue);
      expect(result.sanitizedPath.length, lessThanOrEqualTo(120));
      expect(result.sanitizedPath.endsWith('.pdf'), isTrue);
      expect(result.originalPath, original);
      expect(result.sanitizedPath, contains('_'));
    });

    test('формирует имя файла конфликта', () {
      final name = PathSanitizer.conflictFileName(
        'photo.jpg',
        'My Phone',
        DateTime(2026, 12, 21, 5, 7, 9),
      );
      expect(name, 'photo.conflict_My_Phone_20261221_050709.jpg');
    });
  });

  group('Категории и Ignore-список', () {
    test('разделяет фото, скриншоты, видео и документы', () {
      expect(
        CategoryClassifier.classify('DCIM/Camera/IMG_1.jpg'),
        FileCategory.photos,
      );
      expect(
        CategoryClassifier.classify('Pictures/Screenshots/Screenshot_1.png'),
        FileCategory.screenshots,
      );
      expect(
        CategoryClassifier.classify('DCIM/Screenshots/shot.png'),
        FileCategory.screenshots,
      );
      expect(
        CategoryClassifier.classify('DCIM/Camera/Screenshot_2026.png'),
        FileCategory.screenshots,
      );
      expect(
        CategoryClassifier.classify('Movies/clip.mp4'),
        FileCategory.videos,
      );
      expect(
        CategoryClassifier.classify('Download/report.pdf'),
        FileCategory.documents,
      );
      expect(
        CategoryClassifier.classify('Download/archive.bin'),
        FileCategory.custom,
      );
      // Раскладка ПК: первый сегмент — категория.
      expect(
        CategoryClassifier.classify('photos/2026/12/Screenshot_1.png'),
        FileCategory.photos,
      );
      expect(
        CategoryClassifier.classify('custom/2026/12/report.pdf'),
        FileCategory.custom,
      );
      expect(
        CategoryClassifier.classify(
          'anything.bin',
          override: FileCategory.videos,
        ),
        FileCategory.videos,
      );
    });

    test('IgnoreMatcher понимает *, ? и **/ и регистр', () {
      final matcher = IgnoreMatcher(<String>[
        '*.tmp',
        'Thumbs.db',
        '**/.thumbnails/**',
        '**/Android/data/**',
        '**/*.crdownload',
      ]);
      expect(matcher.isIgnored('DCIM/Camera/a.TMP'), isTrue);
      expect(matcher.isIgnored('Thumbs.db'), isTrue);
      expect(matcher.isIgnored('Pictures/.thumbnails/1.jpg'), isTrue);
      expect(matcher.isIgnored('Android/data/com.app/file.bin'), isTrue);
      expect(matcher.isIgnored('Download/file.crdownload'), isTrue);
      expect(matcher.isIgnored('DCIM/Camera/photo.jpg'), isFalse);
      expect(matcher.isIgnored('Documents/report.pdf'), isFalse);
    });
  });

  group('Контакты', () {
    test('vCard кодирует и декодирует контакт с экранированием', () {
      final record = ContactRecord(
        id: 'contact-1',
        displayName: 'Иван, Петров',
        firstName: 'Иван',
        lastName: 'Петров',
        phones: const <String>['+7 900 111-22-33'],
        emails: const <String>['ivan@example.com'],
        company: 'ООО "Ромашка"; отдел',
        notes: 'Заметка\nвторая строка, с запятой',
        updatedAt: DateTime.utc(2026, 12, 21, 5, 7, 9),
      );
      final encoded = VCardCodec.encode(record);
      expect(encoded, contains('BEGIN:VCARD'));
      expect(encoded, contains('END:VCARD'));
      final decoded = VCardCodec.decodeAll(encoded);
      expect(decoded, hasLength(1));
      final restored = decoded.first;
      expect(restored.id, record.id);
      expect(restored.displayName, record.displayName);
      expect(restored.phones, record.phones);
      expect(restored.emails, record.emails);
      expect(restored.company, record.company);
      expect(restored.notes, record.notes);
      expect(restored.updatedAt, record.updatedAt);
    });

    test('слияние без дубликатов по телефону детерминировано', () {
      final older = ContactRecord(
        id: 'a',
        displayName: 'Иван',
        phones: const <String>['+7 900 111-22-33'],
        updatedAt: DateTime.utc(2026, 12, 20),
      );
      final newer = ContactRecord(
        id: 'b',
        displayName: 'Иван Петров',
        phones: const <String>['8 (900) 111-22-33', '+7 900 555-66-77'],
        updatedAt: DateTime.utc(2026, 12, 21),
      );
      final mergedFirst = mergeContactRecords(
        <ContactRecord>[older],
        <ContactRecord>[newer],
      );
      final mergedSecond = mergeContactRecords(
        <ContactRecord>[newer],
        <ContactRecord>[older],
      );

      List<ContactRecord> active(List<ContactRecord> records) =>
          records.where((r) => !r.isDeleted).toList();
      List<ContactRecord> deleted(List<ContactRecord> records) =>
          records.where((r) => r.isDeleted).toList();

      expect(active(mergedFirst), hasLength(1));
      expect(active(mergedFirst).first.id, 'b');
      expect(active(mergedFirst).first.phones, contains('+7 900 555-66-77'));
      expect(active(mergedFirst).first.phones, contains('+7 900 111-22-33'));
      expect(deleted(mergedFirst), hasLength(1));
      expect(deleted(mergedFirst).first.id, 'a');
      // Независимость от порядка входных данных.
      expect(active(mergedSecond).first.id, active(mergedFirst).first.id);
      expect(deleted(mergedSecond).first.id, deleted(mergedFirst).first.id);
    });

    test('tombstone с более свежим updatedAt удаляет контакт', () {
      final activeRecord = ContactRecord(
        id: 'x',
        displayName: 'Пётр',
        phones: const <String>['+7 900 000-00-00'],
        updatedAt: DateTime.utc(2026, 12, 20),
      );
      final tombstone = activeRecord.copyWith(
        isDeleted: true,
        updatedAt: DateTime.utc(2026, 12, 21),
      );
      final merged = mergeContactRecords(
        <ContactRecord>[activeRecord],
        <ContactRecord>[tombstone],
      );
      expect(merged.where((r) => !r.isDeleted), isEmpty);
      expect(merged.where((r) => r.id == 'x').single.isDeleted, isTrue);
    });
  });

  group('Генератор паролей и оценка стойкости', () {
    test('гарантирует символ из каждого набора и исключает похожие', () {
      final generator = PasswordGenerator();
      const options = PasswordGeneratorOptions(
        length: 24,
        includeUppercase: true,
        includeLowercase: true,
        includeDigits: true,
        includeSymbols: true,
        excludeAmbiguous: true,
      );
      for (var i = 0; i < 20; i++) {
        final password = generator.generate(options);
        expect(password.length, 24);
        expect(RegExp(r'[a-z]').hasMatch(password), isTrue);
        expect(RegExp(r'[A-Z]').hasMatch(password), isTrue);
        expect(RegExp(r'[0-9]').hasMatch(password), isTrue);
        expect(RegExp(r'[^A-Za-z0-9]').hasMatch(password), isTrue);
        expect(RegExp(r'[il1Lo0O]').hasMatch(password), isFalse);
      }
      expect(PasswordGenerator.entropyBits(options), greaterThan(120));
    });

    test('оценивает стойкость и не оставляет пустой набор символов', () {
      final generator = PasswordGenerator();
      expect(evaluatePasswordStrength('').strength, PasswordStrength.veryWeak);
      expect(
        evaluatePasswordStrength('123456').strength,
        PasswordStrength.veryWeak,
      );
      final strong = generator.generate(const PasswordGeneratorOptions());
      expect(
        evaluatePasswordStrength(strong).strength,
        PasswordStrength.strong,
      );
      const onlyLower = PasswordGeneratorOptions(
        length: 16,
        includeUppercase: false,
        includeDigits: false,
        includeSymbols: false,
      );
      final fallbackTest = generator.generate(onlyLower);
      expect(fallbackTest.length, 16);
      expect(RegExp(r'^[a-z]+$').hasMatch(fallbackTest), isTrue);
    });
  });

  group('CSV паролей (Chrome/Edge)', () {
    test('разбирает кавычки, запятые и переводы строк', () {
      const csv =
          'name,url,username,password,note\r\n'
          'example.com,https://example.com,user,"p,a""ss","строка1\nстрока2"\r\n'
          'simple,https://simple.org,admin,secret,note\r\n';
      final rows = parseCsv(csv);
      expect(rows, hasLength(3));
      expect(rows[0], <String>['name', 'url', 'username', 'password', 'note']);
      expect(rows[1][0], 'example.com');
      expect(rows[1][3], 'p,a"ss');
      expect(rows[1][4], 'строка1\nстрока2');
      expect(rows[2][3], 'secret');

      final encoded = encodeCsv(rows);
      final reparsed = parseCsv(encoded);
      expect(reparsed, rows);
    });
  });

  group('TOTP (RFC 6238)', () {
    const rfcSecret = 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ';

    String codeAt(int seconds, {int digits = 8}) {
      return TotpGenerator.generateCode(
        rfcSecret,
        now: DateTime.fromMillisecondsSinceEpoch(seconds * 1000, isUtc: true),
        digits: digits,
      );
    }

    test('совпадает с контрольными векторами RFC 6238 (HMAC-SHA1)', () {
      expect(codeAt(59), '94287082');
      expect(codeAt(1111111109), '07081804');
      expect(codeAt(1111111111), '14050471');
      expect(codeAt(1234567890), '89005924');
      expect(codeAt(2000000000), '69279037');
      expect(codeAt(20000000000), '65353130');
      expect(codeAt(59, digits: 6), '287082');
    });

    test(
      'совпадает с контрольными векторами RFC 6238 (HMAC-SHA256/SHA512)',
      () {
        String asciiSecret(int length) {
          final base = '1234567890';
          final buffer = StringBuffer();
          while (buffer.length < length) {
            buffer.write(base);
          }
          return buffer.toString().substring(0, length);
        }

        final sha256Secret = TotpGenerator.encodeBase32(
          utf8.encode(asciiSecret(32)),
        );
        final sha512Secret = TotpGenerator.encodeBase32(
          utf8.encode(asciiSecret(64)),
        );
        expect(
          sha256Secret,
          'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZA',
        );
        expect(
          TotpGenerator.generateCode(
            sha256Secret,
            now: DateTime.fromMillisecondsSinceEpoch(59 * 1000, isUtc: true),
            algorithm: TotpAlgorithm.sha256,
            digits: 8,
          ),
          '46119246',
        );
        expect(
          TotpGenerator.generateCode(
            sha256Secret,
            now: DateTime.fromMillisecondsSinceEpoch(
              1111111109 * 1000,
              isUtc: true,
            ),
            algorithm: TotpAlgorithm.sha256,
            digits: 8,
          ),
          '68084774',
        );
        expect(
          TotpGenerator.generateCode(
            sha512Secret,
            now: DateTime.fromMillisecondsSinceEpoch(59 * 1000, isUtc: true),
            algorithm: TotpAlgorithm.sha512,
            digits: 8,
          ),
          '90693936',
        );
        expect(
          TotpGenerator.generateCode(
            sha512Secret,
            now: DateTime.fromMillisecondsSinceEpoch(
              1234567890 * 1000,
              isUtc: true,
            ),
            algorithm: TotpAlgorithm.sha512,
            digits: 8,
          ),
          '93441116',
        );
      },
    );

    test(
      'buildOtpAuthUri сохраняет алгоритм/цифры/период и парсится обратно',
      () {
        final uri = TotpGenerator.buildOtpAuthUri(
          issuer: 'GitHub',
          account: 'user@example.com',
          secret: 'jbsw y3dp ehpk3pxp',
          algorithm: TotpAlgorithm.sha256,
          digits: 8,
          period: 60,
        );
        expect(uri, startsWith('otpauth://totp/'));
        final parsed = TotpGenerator.parseOtpAuthUri(uri);
        expect(parsed.issuer, 'GitHub');
        expect(parsed.account, 'user@example.com');
        expect(parsed.secret, 'JBSWY3DPEHPK3PXP');
        expect(parsed.algorithm, TotpAlgorithm.sha256);
        expect(parsed.digits, 8);
        expect(parsed.period, 60);
      },
    );

    test('HIBP: разбор ответа range API и подсчёт суффикса', () {
      const response =
          '0018A45C4D1DEF81644B54AB7F969B88D65:1\r\n'
          '00D4F6E8FA9A21B1DD35A7C0CC5A6D8B7C5:0\r\n'
          'AABBCCDDEEFF00112233445566778899AABB:42\r\n';
      expect(
        hibpCountForSuffix('aabbccddeeff00112233445566778899aabb', response),
        42,
      );
      expect(
        hibpCountForSuffix('0018A45C4D1DEF81644B54AB7F969B88D65', response),
        1,
      );
      expect(
        hibpCountForSuffix('FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF', response),
        0,
      );
    });

    test('current возвращает код, остаток периода и прогресс', () {
      final current = TotpGenerator.current(
        rfcSecret,
        now: DateTime.fromMillisecondsSinceEpoch(59 * 1000, isUtc: true),
      );
      expect(current.code, '287082');
      expect(current.remainingSeconds, 1);
      expect(current.progress, closeTo(29 / 30, 1e-9));
      expect(TotpGenerator.formatCode(current.code), '287 082');
    });

    test('нормализация Base32 и декодирование', () {
      expect(
        TotpGenerator.normalizeBase32('jbsw y3dp-ehpk3pxp'),
        'JBSWY3DPEHPK3PXP',
      );
      expect(TotpGenerator.normalizeBase32('not base32 !!!'), 'NOTBASE32');
      expect(TotpGenerator.decodeBase32('JBSWY3DPEHPK3PXP'), hasLength(10));
      expect(
        () => TotpGenerator.normalizeBase32('!!! ??? ---'),
        throwsA(isA<TotpException>()),
      );
      expect(
        () => TotpGenerator.decodeBase32('A'),
        throwsA(isA<TotpException>()),
      );
    });

    test('разбирает ссылку otpauth://totp/...', () {
      final info = TotpGenerator.parseOtpAuthUri(
        'otpauth://totp/GitHub:user%40example.com?secret=JBSW%20Y3DP%20EHPK3PXP&issuer=GitHub',
      );
      expect(info.issuer, 'GitHub');
      expect(info.account, 'user@example.com');
      expect(info.secret, 'JBSWY3DPEHPK3PXP');
      expect(
        () => TotpGenerator.parseOtpAuthUri('https://example.com'),
        throwsA(isA<TotpException>()),
      );
      expect(
        () => TotpGenerator.parseOtpAuthUri(
          'otpauth://hotp/test?secret=JBSWY3DPEHPK3PXP',
        ),
        throwsA(isA<TotpException>()),
      );
    });
  });

  group('Расширенные поля контактов (vCard)', () {
    test('адрес, день рождения, сайт и группы сохраняются в vCard', () {
      final record = ContactRecord(
        id: 'contact-1',
        displayName: 'Иван Иванов',
        firstName: 'Иван',
        lastName: 'Иванов',
        phones: const <String>['+7 900 000-00-00'],
        emails: const <String>['ivan@example.com'],
        company: 'ACME',
        notes: 'Заметка',
        address: 'Москва, ул. Примерная, 1',
        birthday: '1990-05-15',
        website: 'https://example.com',
        groups: const <String>['Семья', 'Работа'],
        photoBase64: base64Encode(<int>[137, 80, 78, 71, 1, 2, 3]),
        updatedAt: DateTime.utc(2026, 12, 21),
      );
      final encoded = VCardCodec.encode(record);
      expect(encoded, contains('ADR;TYPE=HOME:'));
      expect(encoded, contains('BDAY:1990-05-15'));
      expect(encoded, contains('URL:https://example.com'));
      expect(encoded, contains('CATEGORIES:Семья,Работа'));
      expect(encoded, contains('PHOTO;ENCODING=b:'));
      final decoded = VCardCodec.decodeAll(encoded);
      expect(decoded, hasLength(1));
      final restored = decoded.single;
      expect(restored.address, 'Москва, ул. Примерная, 1');
      expect(restored.birthday, '1990-05-15');
      expect(restored.website, 'https://example.com');
      expect(restored.groups, <String>['Семья', 'Работа']);
      expect(
        restored.photoBase64,
        base64Encode(<int>[137, 80, 78, 71, 1, 2, 3]),
      );
    });
  });

  group('Фаззинг санитайзера и CSV', () {
    test('PathSanitizer выдерживает случайные строки и не пропускает ..', () {
      final random = Random(20261221);
      const alphabet = 'abcABC0123<>:"/\\|?*\x00../ конец_';
      for (var i = 0; i < 300; i++) {
        final length = random.nextInt(60);
        final input = String.fromCharCodes(
          List<int>.generate(
            length,
            (_) => alphabet.codeUnitAt(random.nextInt(alphabet.length)),
          ),
        );
        final fileName = PathSanitizer.sanitizeFileName(input);
        expect(fileName, isNot(contains(RegExp(r'[<>:"/\\|?*\x00-\x1F]'))));
        expect(fileName, isNotEmpty);
        final relative = PathSanitizer.sanitizeRelativePath(input);
        expect(
          PathSanitizer.splitRelativeSegments(relative.sanitizedPath)
              .any((segment) => segment == '..' || segment == '.'),
          isFalse,
        );
        expect(
          PathSanitizer.isSafeRelativePath(relative.sanitizedPath),
          isTrue,
        );
      }
    });

    test('CSV кодирование/декодирование устойчиво к случайным полям', () {
      final random = Random(42);
      const alphabet = 'ab,;"\n\r\t !@#';
      for (var i = 0; i < 100; i++) {
        final rows = List<List<String>>.generate(3, (_) {
          return List<String>.generate(5, (_) {
            final length = random.nextInt(20);
            return String.fromCharCodes(
              List<int>.generate(
                length,
                (_) => alphabet.codeUnitAt(random.nextInt(alphabet.length)),
              ),
            );
          });
        });
        final parsed = parseCsv(encodeCsv(rows));
        expect(parsed, rows);
      }
    });
  });

  group('Локализация RU/EN', () {
    test('переводит статические строки и сохраняет fallback', () {
      expect(translateRu('Дашборд', languageCode: 'en'), 'Dashboard');
      expect(
        translateRu('TOTP-аутентификатор', languageCode: 'en'),
        'TOTP authenticator',
      );
      expect(
        translateRu('Неизвестная строка', languageCode: 'en'),
        'Неизвестная строка',
      );
      expect(translateRu('Дашборд', languageCode: 'ru'), 'Дашборд');
      expect(AppLanguage.values, containsAll(<String>['system', 'ru', 'en']));
    });
  });
}
