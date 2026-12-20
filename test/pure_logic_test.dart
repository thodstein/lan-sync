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
      final sanitized = PathSanitizer.sanitizeFileName('a<b>c:d"e/f\\g|h?i*j.txt');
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
      final result = PathSanitizer.sanitizeRelativePath(original, maxLength: 120);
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
      expect(CategoryClassifier.classify('DCIM/Camera/IMG_1.jpg'), FileCategory.photos);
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
      expect(CategoryClassifier.classify('Movies/clip.mp4'), FileCategory.videos);
      expect(CategoryClassifier.classify('Download/report.pdf'), FileCategory.documents);
      expect(CategoryClassifier.classify('Download/archive.bin'), FileCategory.custom);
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
        CategoryClassifier.classify('anything.bin', override: FileCategory.videos),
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
      final mergedFirst = mergeContactRecords(<ContactRecord>[older], <ContactRecord>[newer]);
      final mergedSecond = mergeContactRecords(<ContactRecord>[newer], <ContactRecord>[older]);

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
      final merged = mergeContactRecords(<ContactRecord>[activeRecord], <ContactRecord>[tombstone]);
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
      expect(evaluatePasswordStrength('123456').strength, PasswordStrength.veryWeak);
      final strong = generator.generate(const PasswordGeneratorOptions());
      expect(evaluatePasswordStrength(strong).strength, PasswordStrength.strong);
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
      const csv = 'name,url,username,password,note\r\n'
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
      expect(TotpGenerator.normalizeBase32('jbsw y3dp-ehpk3pxp'), 'JBSWY3DPEHPK3PXP');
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
        () => TotpGenerator.parseOtpAuthUri('otpauth://hotp/test?secret=JBSWY3DPEHPK3PXP'),
        throwsA(isA<TotpException>()),
      );
    });
  });

  group('Локализация RU/EN', () {
    test('переводит статические строки и сохраняет fallback', () {
      expect(translateRu('Дашборд', languageCode: 'en'), 'Dashboard');
      expect(translateRu('TOTP-аутентификатор', languageCode: 'en'), 'TOTP authenticator');
      expect(translateRu('Неизвестная строка', languageCode: 'en'), 'Неизвестная строка');
      expect(translateRu('Дашборд', languageCode: 'ru'), 'Дашборд');
      expect(AppLanguage.values, containsAll(<String>['system', 'ru', 'en']));
    });
  });
}
