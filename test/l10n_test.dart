import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/l10n/l10n.dart';
import 'package:lan_sync/l10n/translations_de.dart';
import 'package:lan_sync/l10n/translations_en.dart';
import 'package:lan_sync/l10n/translations_es.dart';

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

    test('русский язык и неподдерживаемые коды возвращают исходник', () {
      for (final code in <String>['ru', 'system', 'fr', 'xx']) {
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

  group('Немецкий и испанский (v3.0)', () {
    final cyrillic = RegExp(r'[\u0400-\u04FF]');

    test('основные строки переводятся на de/es, остальное — на английский', () {
      expect(translateRu('Дашборд', languageCode: 'de'), 'Dashboard');
      expect(translateRu('Дашборд', languageCode: 'es'), 'Panel');
      expect(translateRu('Настройки', languageCode: 'de'), 'Einstellungen');
      expect(translateRu('Настройки', languageCode: 'es'), 'Ajustes');
      expect(translateRu('Отмена', languageCode: 'de'), 'Abbrechen');
      expect(translateRu('Отмена', languageCode: 'es'), 'Cancelar');
      // С v3.5.0 словари de/es заполнены до паритета с EN.
      expect(
        translateRu('Аудит безопасности', languageCode: 'de'),
        'Sicherheitsaudit',
      );
      expect(
        translateRu('Аудит безопасности', languageCode: 'es'),
        'Auditoría de seguridad',
      );
      // Неизвестная строка (которой нет даже в EN) падает в английский словарь.
      expect(
        translateRu('Совершенно новый текст 123', languageCode: 'de'),
        'Совершенно новый текст 123',
      );
      expect(translateRu('', languageCode: 'de'), '');
      expect(translateRu('Dashboard', languageCode: 'de'), 'Dashboard');
      // Динамические строки.
      expect(
        translateRu('Проверено: 2026-12-24', languageCode: 'de'),
        'Geprüft: 2026-12-24',
      );
      expect(
        translateRu('Проверено: 2026-12-24', languageCode: 'es'),
        'Comprobado: 2026-12-24',
      );
      // Неизвестная строка остаётся как есть.
      expect(
        translateRu('Совершенно новый текст 123', languageCode: 'de'),
        'Совершенно новый текст 123',
      );
    });

    test('словари de/es без кириллицы, пустых значений и дублей', () {
      for (final entry in <String, Map<String, String>>{
        'de': translationsRuToDe,
        'es': translationsRuToEs,
      }.entries) {
        final seen = <String>{};
        for (final pair in entry.value.entries) {
          expect(pair.key.trim(), isNotEmpty);
          expect(
            pair.value.trim(),
            isNotEmpty,
            reason: '${entry.key}: пустой перевод для "${pair.key}"',
          );
          expect(
            cyrillic.hasMatch(pair.value),
            isFalse,
            reason: '${entry.key}: кириллица в переводе "${pair.key}"',
          );
          expect(
            seen.add(pair.key),
            isTrue,
            reason: '${entry.key}: дубликат ключа "${pair.key}"',
          );
          expect(
            translateRu(pair.key, languageCode: entry.key),
            pair.value,
            reason: '${entry.key}: несовпадение перевода "${pair.key}"',
          );
        }
        expect(entry.value.length, greaterThanOrEqualTo(150));
      }
    });

    test('словари de/es имеют паритет с EN (exact и dynamic)', () {
      for (final key in translationsRuToEn.keys) {
        expect(
          translationsRuToDe.containsKey(key),
          isTrue,
          reason: 'de exact: нет ключа "$key"',
        );
        expect(
          translationsRuToEs.containsKey(key),
          isTrue,
          reason: 'es exact: нет ключа "$key"',
        );
      }
      for (final key in dynamicTranslationsRuToEn.keys) {
        expect(
          dynamicTranslationsRuToDe.containsKey(key),
          isTrue,
          reason: 'de dynamic: нет ключа "$key"',
        );
        expect(
          dynamicTranslationsRuToEs.containsKey(key),
          isTrue,
          reason: 'es dynamic: нет ключа "$key"',
        );
      }
    });

    test('динамические шаблоны de/es переводятся, а не падают в русский', () {
      expect(
        translateRu('Проверено: 2026-12-24', languageCode: 'de'),
        'Geprüft: 2026-12-24',
      );
      expect(
        translateRu('Проверено: 2026-12-24', languageCode: 'es'),
        'Comprobado: 2026-12-24',
      );
      expect(
        translateRu('Лимит скорости: 12.5 МБ/с', languageCode: 'de'),
        contains('12.5'),
      );
      expect(
        translateRu('Лимит скорости: 12.5 МБ/с', languageCode: 'es'),
        contains('12.5'),
      );
    });

    test('AppLanguage содержит de/es и подписи', () {
      expect(AppLanguage.values, containsAll(<String>['ru', 'en', 'de', 'es']));
      expect(AppLanguage.label(AppLanguage.german), 'Deutsch');
      expect(AppLanguage.label(AppLanguage.spanish), 'Español');
    });
  });

  group('Динамические шаблоны и плюрализация (v3.6)', () {
    final cyrillic = RegExp(r'[\u0400-\u04FF]');
    const templates = <String>[
      'Загружено: 5 из 10 · 3 загружено, 1 пропущено, 2 ошибок',
      'Приём: 4 · 3 из 10',
      'Отправка: 4 · 3 из 10',
      'Передача «file.bin» будет остановлена. Незавершённый файл можно будет докачать при следующем запуске.',
      'Встроенный веб-кабинет 2.0 (PWA) открывается в браузере любого устройства в локальной сети (или через VPN/проброс порта 8080/TCP): дерево папок, превью изображений и текста, drag&drop нескольких файлов с прогрессом, управление share-ссылками, вход по QR-коду и HTTPS (TLS). Доступ защищён случайным токеном и HttpOnly-cookie после QR-входа.',
      'Одноразовые коды (RFC 6238: HMAC-SHA1/SHA256/SHA512, 6 или 8 цифр, период 15/30/60 с) обновляются каждую секунду. Секреты шифруются мастер-ключом Vault, входят в .lsyncvault и синхронизируются между устройствами; QR-код можно показать в меню записи или отсканировать камерой при добавлении. Записи: 2.',
      'Повторная попытка доступна через 30 с.',
      '• Visa (user) — встречался 3 раз',
      '5 раз · 2 дн. · 3 мин 20 с',
      'Импортировано записей из 1Password: 2',
      'Импортировано записей из KeePass: 2',
      'Импортировано записей из 1Password (1PUX): 2',
      'Импортировано записей из KeePass (.kdbx): 2',
    ];

    test('все динамические шаблоны переводятся на en/de/es без кириллицы', () {
      for (final template in templates) {
        for (final language in const <String>['en', 'de', 'es']) {
          final translated = translateRu(template, languageCode: language);
          expect(
            cyrillic.hasMatch(translated),
            isFalse,
            reason: '$language: "$template" -> "$translated"',
          );
        }
      }
    });

    test('единицы, множественные формы и новые строки переведены', () {
      expect(
        translateRu(
          'Загружено: 5 из 10 · 3 загружено, 1 пропущено, 2 ошибок',
          languageCode: 'de',
        ),
        allOf(
          contains('5 von 10'),
          contains('hochgeladen'),
          contains('übersprungen'),
        ),
      );
      expect(
        translateRu(
          'Загружено: 5 из 10 · 3 загружено, 1 пропущено, 2 ошибок',
          languageCode: 'es',
        ),
        allOf(contains('5 de 10'), contains('subidos'), contains('omitidos')),
      );
      expect(
        translateRu(
          'Повторная попытка доступна через 30 с.',
          languageCode: 'de',
        ),
        contains('30 s.'),
      );
      expect(
        translateRu('• Visa (user) — встречался 3 раз', languageCode: 'de'),
        contains('3 Mal'),
      );
      expect(
        translateRu('• Visa (user) — встречался 3 раз', languageCode: 'es'),
        contains('3 veces'),
      );
      expect(
        translateRu('Пароль базы KeePass', languageCode: 'de'),
        'KeePass-Datenbankpasswort',
      );
      expect(
        translateRu('Пароль базы KeePass', languageCode: 'es'),
        'Contraseña de la base de datos KeePass',
      );
      expect(
        translateRu('Шаблоны заметок', languageCode: 'de'),
        'Notizvorlagen',
      );
      expect(
        translateRu('Cron: ночная синхронизация', languageCode: 'en'),
        'Cron: nightly sync',
      );
      expect(
        translateRu('Импорт 1Password .1pux', languageCode: 'es'),
        'Importar 1Password .1pux',
      );
      expect(
        translateRu('Импортировано записей из KeePass: 2', languageCode: 'de'),
        'KeePass-Einträge importiert: 2',
      );
      for (final language in const <String>['en', 'de', 'es']) {
        for (final title in const <String>[
          'Wi-Fi',
          'Банковская карта',
          'Документы',
          'Сервер',
          'Восстановление',
        ]) {
          final translated = translateRu(title, languageCode: language);
          if (cyrillic.hasMatch(title)) {
            expect(
              translated,
              isNot(title),
              reason: '$language: шаблон заметки "$title" не переведён',
            );
          }
          expect(
            cyrillic.hasMatch(translated),
            isFalse,
            reason: '$language: кириллица в переводе "$title"',
          );
        }
      }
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
