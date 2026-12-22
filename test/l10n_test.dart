import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/l10n/l10n.dart';
import 'package:lan_sync/l10n/translations_en.dart';

void main() {
  group('translateRu: exact translations', () {
    test('переводит новые статические ключи интерфейса', () {
      expect(
        translateRu('Голосовое сообщение', languageCode: 'en'),
        'Voice message',
      );
      expect(
        translateRu('Удалённый проводник 2.0', languageCode: 'en'),
        'Remote file browser 2.0',
      );
      expect(
        translateRu('Аудит безопасности', languageCode: 'en'),
        'Security audit',
      );
      expect(translateRu('Готовые шаблоны', languageCode: 'en'), 'Templates');
      expect(translateRu('Запись Vault', languageCode: 'en'), 'Vault entry');
      expect(translateRu('Войти', languageCode: 'en'), 'Sign in');
      expect(
        translateRu('Войти по биометрии', languageCode: 'en'),
        'Sign in with biometrics',
      );
      expect(translateRu('Сохранить правило', languageCode: 'en'), 'Save rule');
      expect(
        translateRu(
          'Минимальный размер больше максимального',
          languageCode: 'en',
        ),
        'Minimum size is greater than maximum',
      );
      expect(translateRu('Защищено', languageCode: 'en'), 'Protected');
      expect(translateRu('Вы', languageCode: 'en'), 'You');
    });

    test('переводит существующие ключи и не меняет английские строки', () {
      expect(translateRu('Дашборд', languageCode: 'en'), 'Dashboard');
      expect(
        translateRu('TOTP-аутентификатор', languageCode: 'en'),
        'TOTP authenticator',
      );
      expect(translateRu('Dashboard', languageCode: 'en'), 'Dashboard');
      expect(translateRu('Sync now', languageCode: 'en'), 'Sync now');
      expect(translateRu('', languageCode: 'en'), '');
    });

    test('неизвестная строка возвращается как есть', () {
      expect(
        translateRu('Неизвестная строка', languageCode: 'en'),
        'Неизвестная строка',
      );
      expect(
        translateRu('Совершенно новый текст 123', languageCode: 'en'),
        'Совершенно новый текст 123',
      );
    });

    test('русский язык всегда возвращает исходник', () {
      for (final code in <String>['ru', 'system', 'de']) {
        expect(translateRu('Дашборд', languageCode: code), 'Дашборд');
        expect(
          translateRu('Голосовое сообщение', languageCode: code),
          'Голосовое сообщение',
        );
        expect(translateRu('Проверено: 5', languageCode: code), 'Проверено: 5');
        expect(translateRu('Unknown text', languageCode: code), 'Unknown text');
      }
    });
  });

  group('translateRu: dynamic replacements', () {
    test('переводит частые динамические шаблоны', () {
      expect(
        translateRu('Проверено: 2026-12-22', languageCode: 'en'),
        'Checked: 2026-12-22',
      );
      expect(
        translateRu('Что нового в v2.1.0:\nFixes', languageCode: 'en'),
        "What's new in v2.1.0:\nFixes",
      );
      expect(
        translateRu('Устройство: Pixel 8 (dev-1)', languageCode: 'en'),
        'Device: Pixel 8 (dev-1)',
      );
      expect(
        translateRu('Папка · файлов: 3 · 2026-12-22', languageCode: 'en'),
        'Folder · files: 3 · 2026-12-22',
      );
      expect(
        translateRu('Запись голосового сообщения… 0:12', languageCode: 'en'),
        'Recording voice message… 0:12',
      );
      expect(
        translateRu(
          'Не удалось сохранить контакт: timeout',
          languageCode: 'en',
        ),
        'Could not save contact: timeout',
      );
      expect(
        translateRu(
          'Запись «My bank» импортирована из кода шаринга.',
          languageCode: 'en',
        ),
        'Entry "My bank" imported from sharing code.',
      );
      expect(
        translateRu('Группа «Family» создана.', languageCode: 'en'),
        'Group "Family" created.',
      );
      expect(translateRu('Подсказка: abc', languageCode: 'en'), 'Hint: abc');
      expect(
        translateRu('Найдено устройств: 2.', languageCode: 'en'),
        'Devices found: 2.',
      );
      expect(
        translateRu('Сформирован: 2026-12-22', languageCode: 'en'),
        'Generated: 2026-12-22',
      );
    });

    test('переводит единицы измерения и длительность', () {
      expect(
        translateRu('Лимит скорости: 12.5 МБ/с', languageCode: 'en'),
        'Speed limit: 12.5 MB/s',
      );
      expect(
        translateRu('Скорость: 1.5 МБ/с', languageCode: 'en'),
        'Speed: 1.5 MB/s',
      );
      expect(translateRu('Объём: 512 КБ', languageCode: 'en'), 'Size: 512 KB');
      expect(
        translateRu('Порог диска: 4 ГБ', languageCode: 'en'),
        'Disk threshold: 4 GB',
      );
      expect(translateRu('Осталось: 3', languageCode: 'en'), 'Remaining: 3');
      expect(
        translateRu('Срок хранения версий: 30 дн.', languageCode: 'en'),
        'Version retention: 30 days',
      );
      expect(
        translateRu('Энтропия: 64 бит', languageCode: 'en'),
        'Entropy: 64 bits',
      );
      expect(
        translateRu('Действует ещё 120 с', languageCode: 'en'),
        'Valid for 120 s',
      );
      expect(translateRu('1 ч 5 мин', languageCode: 'en'), '1 h 5 min');
    });

    test('длинные шаблоны применяются раньше коротких подстрок', () {
      expect(
        translateRu(
          'Устройство «Pixel» будет удалено из списка сопряжённых. '
          'Повторное подключение потребует нового QR-сопряжения.',
          languageCode: 'en',
        ),
        'Device "Pixel" will be removed from paired devices. '
        'Reconnecting will require a new QR pairing.',
      );
      expect(
        translateRu(
          'Хранилище паролей создано (AES-256-GCM). Отпечаток ключа: abc',
          languageCode: 'en',
        ),
        'Password vault created (AES-256-GCM). Key fingerprint: abc',
      );
      expect(
        translateRu(
          'Откат к v2.0.0 готов: нажмите «Скачать», затем «Установить».',
          languageCode: 'en',
        ),
        'Rollback to v2.0.0 is ready: tap "Download", then "Install".',
      );
    });

    test('не портит уже английский текст и точные переводы', () {
      expect(translateRu('Voice message', languageCode: 'en'), 'Voice message');
      expect(
        translateRu('Голосовое сообщение', languageCode: 'en'),
        'Voice message',
      );
      expect(
        translateRu('Folder · files: 3', languageCode: 'en'),
        'Folder · files: 3',
      );
    });
  });

  group('dictionaries integrity', () {
    final cyrillic = RegExp(r'[\u0400-\u04FF]');

    test('нет пустых ключей и значений в точном словаре', () {
      for (final entry in translationsRuToEn.entries) {
        expect(entry.key.trim(), isNotEmpty);
        expect(
          entry.value.trim(),
          isNotEmpty,
          reason: 'пустой перевод для "${entry.key}"',
        );
        expect(
          cyrillic.hasMatch(entry.value),
          isFalse,
          reason: 'кириллица в переводе "${entry.key}"',
        );
      }
    });

    test('нет пустых ключей и значений в динамическом словаре', () {
      for (final entry in dynamicTranslationsRuToEn.entries) {
        expect(entry.key.trim(), isNotEmpty);
        expect(
          entry.value.trim(),
          isNotEmpty,
          reason: 'пустая замена для "${entry.key}"',
        );
        expect(
          cyrillic.hasMatch(entry.value),
          isFalse,
          reason: 'кириллица в замене "${entry.key}"',
        );
      }
    });

    test('каждый ключ точного словаря переводится в своё значение', () {
      for (final entry in translationsRuToEn.entries) {
        expect(
          translateRu(entry.key, languageCode: 'en'),
          entry.value,
          reason: 'несовпадение перевода для "${entry.key}"',
        );
      }
    });

    test('словарь содержит переводы основных экранов', () {
      final keys = translationsRuToEn.keys.toSet();
      for (final key in <String>[
        'Голосовое сообщение',
        'Удалённый проводник 2.0',
        'Аудит безопасности',
        'Готовые шаблоны',
        'Запись Vault',
        'Войти',
        'Сохранить правило',
        'Запись Vault',
        'Войти',
      ]) {
        expect(keys.contains(key), isTrue, reason: 'нет ключа "$key"');
      }
    });
  });
}
