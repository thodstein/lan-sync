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
        for (final content in const <String>[
          'Сеть (SSID):\nПароль:\nТип шифрования: WPA2/WPA3\nГостевая сеть:',
          'Банк:\nНомер карты:\nСрок действия:\nCVV:\nPIN:\nТелефон банка:',
          'Паспорт:\nСНИЛС/ИНН:\nВодительское удостоверение:\nПолис:',
          'Хост:\nПорт:\nПользователь:\nКлюч/пароль:\nКоманда подключения:',
          'Устройство:\nДата покупки:\nГарантия до:\nСерийный номер:\nКонтакты сервиса:',
        ]) {
          final translated = translateRu(content, languageCode: language);
          expect(
            translated,
            isNot(content),
            reason: '$language: контент шаблона заметки не переведён',
          );
          expect(
            cyrillic.hasMatch(translated),
            isFalse,
            reason: '$language: кириллица в контенте шаблона заметки',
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

  group('Локализация v3.7: новые функции и сервисные сообщения', () {
    final cyrillic = RegExp(r'[\u0400-\u04FF]');

    test('переводит новые статические строки UI и сервисов', () {
      expect(
        translateRu('Закреплённые сообщения', languageCode: 'en'),
        'Pinned messages',
      );
      expect(
        translateRu('Файл keyfile пуст', languageCode: 'en'),
        'Keyfile is empty',
      );
      expect(
        translateRu('Цель включена', languageCode: 'de'),
        'Ziel aktiviert',
      );
      expect(
        translateRu('Домен webhook', languageCode: 'es'),
        'Dominio webhook',
      );
      expect(
        translateRu('Журнал доступа', languageCode: 'de'),
        'Zugriffsprotokoll',
      );
      expect(
        translateRu('Ссылка защищена паролем', languageCode: 'en'),
        'Link is password-protected',
      );
      expect(
        translateRu('Предпросмотр импорта', languageCode: 'en'),
        'Import preview',
      );
      expect(
        translateRu('Удалённый проводник 2.1', languageCode: 'en'),
        'Remote file browser 2.1',
      );
      expect(
        translateRu(
          'Слишком много неверных попыток доступа. Повторите позже.',
          languageCode: 'de',
        ),
        'Zu viele fehlgeschlagene Zugriffsversuche. Versuchen Sie es später erneut.',
      );
      expect(
        translateRu('Не удалось запустить веб-доступ: bad', languageCode: 'es'),
        'No se pudo iniciar el acceso web: bad',
      );
    });

    test('переводит новые динамические шаблоны с плейсхолдерами', () {
      const templates = <String>[
        'Показано 0 из 0',
        'Закреплённые сообщения: 0',
        'Ответ: 0',
        'Ошибка поиска: 0',
        'Последний доступ: 0',
        'Разблокировок: 0 · ошибок ввода: 0 · 0',
        'сессия 0 мин',
        'скачиваний: 0',
        'Причина: 0 · 0',
        'Импортировано passkeys: 0, пропущено: 0 из 0.',
        'Не удалось загрузить сообщения: 0',
        'Не удалось загрузить результаты поиска: 0',
        'Не удалось изменить закрепление сообщения: 0',
        'Не удалось обновить закрепление чата: 0',
        'Не удалось загрузить историю для экспорта: 0',
        'Зашифрованная переписка сохранена: 0',
        'Не удалось загрузить внешние хранилища: 0',
        'Не удалось проверить подключение: 0',
        'Очередь отправлена: успешно 0.',
        'Повтор отправки: успешно 0, с ошибками 0.',
        'Копий на сервере: 0',
        'В очереди: 0',
        'Последняя загрузка: 0',
        'Внешнее хранилище 0: 0',
        'Файлы на сервере: 0',
        'Резервная копия корректна: устройство 0, таблиц 0, строк 0, записей Vault 0.',
        ' Внешние хранилища: успешно 0, с ошибками 0.0',
        ' · последняя ошибка: 0',
        ' Первая ошибка: 0.',
        ' · Клиенты: 0',
        'Самовосстановление: исправлено 0, проблем 0.',
        'Не удалось выполнить сетевую диагностику: 0',
        'Записей: 0 · слабых: 0 · повторяющихся групп: 0.',
        'Канал обновлений: 0 · Проверено: 0.',
        'Некорректный ключ восстановления: 0',
        'Не удалось расшифровать пароль записи 0 (неверный мастер-ключ или повреждённые данные)',
        'Пароль должен содержать от 0 до 0 символов.',
        'Время сессии должно быть от 0 до 0 минут (0 — до конца действия ссылки).',
        'Достигнут лимит активных ссылок (0) — отзовите старые.',
        'HTTP-перенаправление запрещено (код 0)',
        'Сервер вернул ошибку HTTP 0',
        'Триггер: 0 · 0',
        'Правило «0» сработало',
        'Текущая сеть «0» не совпадает с маской «0».',
        'Создана резервная копия 3-2-1: копий 0, таблиц 0, размер 0 байт.',
        'Не удалось отправить резервную копию 0 во внешнее хранилище «0» (попытка 0 из 00): 0',
        'База восстановлена из внешней резервной копии 0: таблиц 0, строк 0',
        'Ошибка S3 при операции «0» (код 0)',
        'Сервер отвечает, но не подтверждает поддержку WebDAV (DAV: 0)',
        'WebDAV-сервер доступен (DAV: 0)',
        'Ожидает связи · попытка 0 · 0',
        'Ожидает связи · 0',
        'Файл «0» уже есть в папке загрузок. Выберите действие:',
        'Скачать (0)',
        'Выбрано: 0',
        'Выбрано файлов: 0',
      ];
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
      expect(
        translateRu('Показано 20 из 100', languageCode: 'en'),
        'Showing 20 of 100',
      );
      expect(
        translateRu(
          'Разблокировок: 1 · ошибок ввода: 2 · сессия 15 мин',
          languageCode: 'de',
        ),
        'Entsperrungen: 1 · Fehlversuche: 2 · Sitzung 15 Min.',
      );
    });

    test('переводит составные сообщения с реальными значениями', () {
      const samples = <String>[
        'Последний доступ: 2026-12-26 10:00 · IP 192.168.1.5',
        'Разблокировок: 1 · ошибок ввода: 0 · сессия до конца ссылки',
        'Причина: Revoked · 2026-12-26 10:00',
        'Ссылка создана · скачиваний: 5',
        'Импортировано passkeys: 3, пропущено: 1 из 4.',
        'Хранилище объединено с .lsyncvault: активных записей 5 (всего с tombstones: 6), TOTP-записей: 2.',
        'Хранилище восстановлено из .lsyncvault по Recovery Key (активных записей: 5, TOTP: 2, история: 3).',
        'Отправлено (файлов: 2, текст)',
        'Получено от устройства · 12:00 · автоочистка 30 с',
        'Фото-бэкап завершён: загружено 2, пропущено 1, ошибок 0',
        'Прогресс фото-бэкапа: 2 из 5, текущий файл IMG_001.jpg',
        'Последний фото-бэкап 2026-12-26 10:00: загружено 2, пропущено 1, ошибок 0, объём 1.5 МБ',
        'Цель «NAS» будет удалена вместе с сохранёнными секретами и очередью отправки. Локальные резервные копии останутся на месте.',
        'Резервная копия корректна: устройство Pixel, таблиц 5, строк 10, записей Vault 3.',
        'Текущие настройки, правила, контакты, чат и записи Vault будут заменены содержимым копии backup.lsyncbackup с внешнего хранилища «NAS». После восстановления перезапустите приложение.',
        'Триггер: Расписание · ежедневно',
        'Ожидает: любое входящее сообщение.',
        'Ожидает: входящее сообщение в группе от отправителя «Alice».',
        'Автосинхронизация отложена правилом «Night» (Тихая ночь без автосинхронизации)',
        'Правило «Night» сработало',
        'Не удалось отправить резервную копию a.lsyncbackup во внешнее хранилище «NAS» (попытка 2 из 3, автоматические повторы исчерпаны): bad',
        'База восстановлена из внешней резервной копии a.lsyncbackup: таблиц 5, строк 10',
        'Скачано: 3 · с новым именем: 1 · Пропущено: 1 · В очередь: 2 · Ошибок: 0',
        'Ожидает связи · попытка 2 · 2026-12-26 10:00',
        'Файл «a.txt» будет удалён на сопряжённом устройстве (на ПК — с перемещением в корзину версий).',
        'Папка «Docs» будет удалена на сопряжённом устройстве (файлов в индексе: 5). На ПК файлы перемещаются в корзину версий, на Android удаляются безвозвратно.',
        'Внешнее хранилище HomeNAS: Выключено',
        'Группа: Home · IP владельца: уточняется · Роль: клиент',
        'Самовосстановление из диагностики: проблем 2, исправлено 1. issue',
      ];
      for (final sample in samples) {
        for (final language in const <String>['en', 'de', 'es']) {
          final translated = translateRu(sample, languageCode: language);
          expect(
            cyrillic.hasMatch(translated),
            isFalse,
            reason: '$language: "$sample" -> "$translated"',
          );
        }
      }
      expect(
        translateRu(
          'Цель «NAS» будет удалена вместе с сохранёнными секретами и очередью отправки. Локальные резервные копии останутся на месте.',
          languageCode: 'en',
        ),
        'Target "NAS" will be deleted along with saved secrets and the upload queue. Local backups will stay in place.',
      );
      expect(
        translateRu('Триггер: Расписание · ежедневно', languageCode: 'en'),
        'Trigger: Schedule · daily',
      );
      expect(
        translateRu('Ожидает: любое входящее сообщение.', languageCode: 'en'),
        'Waiting for: any incoming message.',
      );
      expect(
        translateRu(
          'Скачано: 3 · с новым именем: 1 · Пропущено: 1 · В очередь: 2 · Ошибок: 0',
          languageCode: 'en',
        ),
        'Downloaded: 3 · with new name: 1 · Skipped: 1 · Queued: 2 · Errors: 0',
      );
    });

    test(
      'динамические словари de/es без кириллицы, пустых значений и дублей',
      () {
        for (final entry in <String, Map<String, String>>{
          'de': dynamicTranslationsRuToDe,
          'es': dynamicTranslationsRuToEs,
        }.entries) {
          final seen = <String>{};
          for (final pair in entry.value.entries) {
            expect(
              pair.value.trim(),
              isNotEmpty,
              reason: '${entry.key}: пустая замена для "${pair.key}"',
            );
            expect(
              cyrillic.hasMatch(pair.value),
              isFalse,
              reason: '${entry.key}: кириллица в замене "${pair.key}"',
            );
            expect(
              seen.add(pair.key),
              isTrue,
              reason: '${entry.key}: дубль динамического ключа "${pair.key}"',
            );
          }
        }
      },
    );
  });

  group('Локализация Clipboard 2.0', () {
    final cyrillic = RegExp(r'[\u0400-\u04FF]');

    test('переводит новые статические строки карточки, сервисов и нативных ошибок', () {
      expect(
        translateRu('LAN Clipboard — общий буфер обмена', languageCode: 'en'),
        'LAN Clipboard — shared clipboard',
      );
      expect(
        translateRu('LAN Clipboard — общий буфер обмена', languageCode: 'de'),
        'LAN Clipboard — gemeinsame Zwischenablage',
      );
      expect(
        translateRu('LAN Clipboard — общий буфер обмена', languageCode: 'es'),
        'LAN Clipboard — portapapeles compartido',
      );
      expect(
        translateRu('Отправка текста и ссылок', languageCode: 'en'),
        'Sending text and links',
      );
      expect(translateRu('Изображение', languageCode: 'en'), 'Image');
      expect(
        translateRu('Отправка изображений', languageCode: 'de'),
        'Bilder senden',
      );
      expect(translateRu('Убрать файл', languageCode: 'es'), 'Quitar archivo');
      expect(
        translateRu('Содержимое скрыто (похоже на секрет)', languageCode: 'de'),
        'Inhalt ausgeblendet (sieht wie ein Geheimnis aus)',
      );
      expect(
        translateRu('Изображение больше 16 МБ отклонено', languageCode: 'es'),
        'Imagen de más de 16 MB rechazada',
      );
      expect(
        translateRu('Буфер обмена недоступен', languageCode: 'en'),
        'Clipboard is unavailable',
      );
      expect(
        translateRu('Файл больше 100 МБ', languageCode: 'de'),
        'Datei ist größer als 100 MB',
      );
      expect(
        translateRu('Некорректный PNG-файл', languageCode: 'es'),
        'Archivo PNG no válido',
      );
      expect(
        translateRu(
          'Формат изображения не поддерживается на Windows (доступны BMP и PNG)',
          languageCode: 'en',
        ),
        'Image format is not supported on Windows (BMP and PNG are available)',
      );
      expect(
        translateRu('LAN Clipboard недоступен', languageCode: 'de'),
        'LAN Clipboard ist nicht verfügbar',
      );
      expect(
        translateRu(
          'Приём файлов в буфер обмена отключён в настройках',
          languageCode: 'es',
        ),
        'La recepción de archivos en el portapapeles está desactivada en los ajustes',
      );
    });

    test('переводит динамические шаблоны Clipboard 2.0 с числами и именами', () {
      const templates = <String>[
        'Быстрая отправка скопированного текста, изображений или файлов между ПК и смартфоном по зашифрованному E2EE-каналу. Автоочистка буфера — через 30 с.',
        'Opt-in: входящие изображения и файлы помещаются в системный буфер и очищаются через 30 с.',
        'Выбранное изображение: photo.png',
        'Не удалось выбрать изображение: boom',
        'Не удалось отправить изображение: boom',
        'Не удалось отправить файлы: boom',
        'Файлы отправлены по E2EE-каналу: 3.',
        'автоочистка 30 с',
        'Текст отправлен через LAN Clipboard; автоочистка буфера через 30 с.',
        'Изображение отправлено через LAN Clipboard; автоочистка буфера получателя через 30 с.',
        'Изображение получено через LAN Clipboard и помещено в буфер; автоочистка через 30 с.',
        'Файл получен через LAN Clipboard и помещён в буфер; автоочистка через 30 с.',
        'Текст получен через LAN Clipboard и помещён в буфер; автоочистка через 30 с.',
        'Файлы отправлены через LAN Clipboard (3 шт.); автоочистка буфера получателя через 30 с.',
        'Можно отправить не более 20 файлов',
        '5 файлов · report.bin',
        'Файл «report.bin» больше 100 МБ и не может быть отправлен',
        'Ошибка приёма файла LAN Clipboard от Pixel',
      ];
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
      expect(
        translateRu(
          'Быстрая отправка скопированного текста, изображений или файлов между ПК и смартфоном по зашифрованному E2EE-каналу. Автоочистка буфера — через 30 с.',
          languageCode: 'en',
        ),
        'Quickly send copied text, images or files between PC and phone over the encrypted E2EE channel. Clipboard auto-clear in 30 s.',
      );
      expect(
        translateRu(
          'Быстрая отправка скопированного текста, изображений или файлов между ПК и смартфоном по зашифрованному E2EE-каналу. Автоочистка буфера — через 30 с.',
          languageCode: 'de',
        ),
        allOf(contains('zwischen PC und Telefon'), contains('30 s.')),
      );
      expect(
        translateRu(
          'Быстрая отправка скопированного текста, изображений или файлов между ПК и смартфоном по зашифрованному E2EE-каналу. Автоочистка буфера — через 30 с.',
          languageCode: 'es',
        ),
        allOf(contains('entre la PC y el teléfono'), contains('30 s.')),
      );
      expect(
        translateRu(
          'Opt-in: входящие изображения и файлы помещаются в системный буфер и очищаются через 30 с.',
          languageCode: 'de',
        ),
        'Opt-in: Eingehende Bilder und Dateien werden in die Systemzwischenablage übernommen; automatische Löschung in 30 s.',
      );
      expect(
        translateRu('Выбранное изображение: photo.png', languageCode: 'en'),
        'Selected image: photo.png',
      );
      expect(
        translateRu('Можно отправить не более 20 файлов', languageCode: 'en'),
        'You can send at most 20 files',
      );
      expect(
        translateRu('Можно отправить не более 20 файлов', languageCode: 'de'),
        'Sie können höchstens 20 Dateien',
      );
      expect(
        translateRu('Можно отправить не более 20 файлов', languageCode: 'es'),
        'Puede enviar como máximo 20 archivos',
      );
      expect(
        translateRu(
          'Файл «report.bin» больше 100 МБ и не может быть отправлен',
          languageCode: 'en',
        ),
        'File "report.bin" is larger than 100 MB and cannot be sent',
      );
      expect(
        translateRu(
          'Файлы отправлены через LAN Clipboard (3 шт.); автоочистка буфера получателя через 30 с.',
          languageCode: 'en',
        ),
        'Files sent via LAN Clipboard (3 items); recipient clipboard auto-clear in 30 s.',
      );
      expect(
        translateRu(
          'Файлы отправлены через LAN Clipboard (3 шт.); автоочистка буфера получателя через 30 с.',
          languageCode: 'de',
        ),
        contains('3 Stück'),
      );
      expect(
        translateRu(
          'Файлы отправлены через LAN Clipboard (3 шт.); автоочистка буфера получателя через 30 с.',
          languageCode: 'es',
        ),
        contains('3 uds.'),
      );
      expect(
        translateRu('5 файлов · report.bin', languageCode: 'en'),
        '5 files · report.bin',
      );
      expect(
        translateRu('5 файлов · report.bin', languageCode: 'de'),
        '5 Dateien · report.bin',
      );
      expect(
        translateRu('5 файлов · report.bin', languageCode: 'es'),
        '5 archivos · report.bin',
      );
      expect(
        translateRu('автоочистка 30 с', languageCode: 'en'),
        'auto-clear 30 s',
      );
      expect(
        translateRu(
          'Текст отправлен через LAN Clipboard; автоочистка буфера через 30 с.',
          languageCode: 'en',
        ),
        'Text sent via LAN Clipboard; clipboard auto-clear in 30 s.',
      );
      expect(
        translateRu(
          'Ошибка приёма файла LAN Clipboard от Pixel',
          languageCode: 'en',
        ),
        'Failed to receive LAN Clipboard file from Pixel',
      );
      expect(
        translateRu('Не удалось выбрать изображение: boom', languageCode: 'es'),
        'No se pudo seleccionar la imagen: boom',
      );
    });

    test('новые ключи Clipboard 2.0 присутствуют во всех трёх словарях', () {
      const exactKeys = <String>[
        'LAN Clipboard — общий буфер обмена',
        'Отправка текста и ссылок',
        'Отправка изображений',
        'Отправка файлов',
        'Изображение',
        'Принимать изображения и файлы в буфер обмена',
        'Автоматически отправлять копируемые изображения и файлы',
        'Изображение не выбрано. Поддерживаются PNG, JPEG, GIF, WebP и BMP до 16 МБ.',
        'Выбрать изображение',
        'Отправить изображение',
        'Файлы не выбраны. Можно отправить до 20 файлов, каждый до 100 МБ (суммарно до 200 МБ).',
        'Убрать файл',
        'Очистить список',
        'История пуста. Отправленные и полученные элементы появятся здесь и хранятся 24 часа.',
        'Выберите изображение для отправки',
        'Изображение отправлено по E2EE-каналу.',
        'Opt-in: при активном E2EE-соединении скопированные изображения и файлы отправляются автоматически. На Android фоновая отправка работает только при активном приложении.',
        'Выключено: изображения и файлы не попадают в буфер обмена без вашего согласия.',
        'Выключено. Включите, чтобы копируемые изображения и файлы отправлялись на сопряжённое устройство.',
        'Временно не отправлять копируемый текст, изображения и файлы.',
        'Содержимое скрыто (похоже на секрет)',
        'Буфер обмена с файлами недоступен на этой платформе',
        'В буфере обмена нет изображения',
        'В буфере обмена нет файлов',
        'Нет текста для отправки',
        'Не выбрано изображение для отправки',
        'Файл изображения не найден',
        'Файл изображения пуст',
        'Изображение больше 16 МБ и не может быть отправлено',
        'Изображение больше 16 МБ отклонено',
        'Поддерживаются изображения PNG, JPEG, GIF, WebP и BMP',
        'Не выбраны файлы для отправки',
        'Один из выбранных файлов не найден',
        'Суммарный размер файлов больше 200 МБ',
        'Файл больше 100 МБ отклонён',
        'Недопустимое имя файла',
        'Некорректный тип файла',
        'Принятый файл не найден',
        'Приём файлов в буфер обмена отключён в настройках',
        'Не удалось передать файл по E2EE-каналу',
        'Не удалось поместить полученный файл в системный буфер обмена.',
        'Не удалось поместить файл в буфер обмена на этом устройстве',
        'Ошибка отправки изображения через LAN Clipboard.',
        'Ошибка отправки файла через LAN Clipboard.',
        'Текст получен через LAN Clipboard (авторежим выключен, буфер не изменён).',
        'Файл получен через LAN Clipboard, но приём файлов и изображений отключён в настройках; временный файл удалён.',
        'LAN Clipboard недоступен',
        'Некорректный идентификатор передачи',
        'Некорректный тип файла буфера обмена',
        'Некорректная контрольная сумма файла',
        'Некорректный размер файла',
        'Слишком много одновременных передач в буфер обмена',
        'Передача с таким идентификатором уже существует',
        'Некорректный идентификатор пакета файлов',
        'Некорректные параметры пакета файлов',
        'Не удалось начать приём файла в буфер обмена',
        'Передача файла не найдена',
        'Не удалось завершить приём файла в буфер обмена',
        'Не удалось принять файл в буфер обмена',
        'Передача отменена отправителем',
        'Буфер обмена недоступен',
        'Не переданы файлы',
        'Не передан путь к изображению',
        'Можно передать не более 20 файлов',
        'Можно передать от 1 до 20 файлов',
        'Файл не найден',
        'Файл больше 100 МБ',
        'Не удалось подготовить временный файл',
        'Не удалось подготовить временную папку',
        'Не удалось подготовить изображение',
        'Не удалось подготовить файлы',
        'Изображение больше 16 МБ',
        'Не удалось записать текст в буфер обмена',
        'Не удалось записать изображение в буфер обмена',
        'Не удалось записать файлы в буфер обмена',
        'Формат изображения не поддерживается на Windows (доступны BMP и PNG)',
        'Файл изображения не найден, пуст или больше 16 МБ',
        'Некорректный PNG-файл',
        'Некорректный BMP-файл',
      ];
      const dynamicKeys = <String>[
        'Быстрая отправка скопированного текста, изображений или файлов между ПК и смартфоном по зашифрованному E2EE-каналу. Автоочистка буфера — через ',
        'Opt-in: входящие изображения и файлы помещаются в системный буфер и очищаются через ',
        'Выбранное изображение: ',
        'Не удалось выбрать изображение: ',
        'Не удалось отправить изображение: ',
        'Не удалось отправить файлы: ',
        'Файлы отправлены по E2EE-каналу: ',
        'автоочистка ',
        'Текст отправлен через LAN Clipboard; автоочистка буфера через ',
        'Изображение отправлено через LAN Clipboard; автоочистка буфера получателя через ',
        'Изображение получено через LAN Clipboard и помещено в буфер; автоочистка через ',
        'Файл получен через LAN Clipboard и помещён в буфер; автоочистка через ',
        'Текст получен через LAN Clipboard и помещён в буфер; автоочистка через ',
        'Файлы отправлены через LAN Clipboard (',
        ' шт.); автоочистка буфера получателя через ',
        'Можно отправить не более ',
        ' файлов · ',
        '» больше 100 МБ и не может быть отправлен',
        'Ошибка приёма файла LAN Clipboard от ',
      ];
      for (final key in exactKeys) {
        expect(
          translationsRuToEn.containsKey(key),
          isTrue,
          reason: 'en exact: нет ключа "$key"',
        );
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
      for (final key in dynamicKeys) {
        expect(
          dynamicTranslationsRuToEn.containsKey(key),
          isTrue,
          reason: 'en dynamic: нет ключа "$key"',
        );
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
  });
}
