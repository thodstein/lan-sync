import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/l10n/translations_de.dart';
import 'package:lan_sync/l10n/translations_en.dart';
import 'package:lan_sync/l10n/translations_es.dart';
import 'package:lan_sync/ui/providers.dart';
import 'package:lan_sync/ui/settings/settings_search_dialog.dart';

void main() {
  group('Настройки v3.1: единый каталог и переход к разделам', () {
    test('каталог содержит уникальные разделы и переведён на en/de/es', () {
      final sections = settingsDirectoryItems
          .map((item) => item.section)
          .toList(growable: false);
      expect(sections.toSet().length, sections.length);
      expect(
        sections,
        containsAll(<String>[
          'appearance',
          'pairing',
          'trustedNetworks',
          'securityLock',
          'recoveryKey',
          'notifications',
          'conflict',
          'quietHours',
          'automation',
          'diagnostics',
          'webAccess',
          'relay',
          'reliability',
          'settingsBackup',
          'updates',
        ]),
      );
      for (final item in settingsDirectoryItems) {
        expect(item.title.trim(), isNotEmpty);
        expect(item.subtitle.trim(), isNotEmpty);
        expect(item.keywords.trim(), isNotEmpty);
        expect(
          translationsRuToEn.containsKey(item.title),
          isTrue,
          reason: 'нет EN-перевода заголовка: ${item.title}',
        );
        expect(
          translationsRuToEn.containsKey(item.subtitle),
          isTrue,
          reason: 'нет EN-перевода описания: ${item.subtitle}',
        );
        expect(
          translationsRuToDe.containsKey(item.title),
          isTrue,
          reason: 'нет DE-перевода заголовка: ${item.title}',
        );
        expect(
          translationsRuToDe.containsKey(item.subtitle),
          isTrue,
          reason: 'нет DE-перевода описания: ${item.subtitle}',
        );
        expect(
          translationsRuToEs.containsKey(item.title),
          isTrue,
          reason: 'нет ES-перевода заголовка: ${item.title}',
        );
        expect(
          translationsRuToEs.containsKey(item.subtitle),
          isTrue,
          reason: 'нет ES-перевода описания: ${item.subtitle}',
        );
      }
    });

    test('поиск по ключевым словам находит нужные настройки', () {
      Iterable<String> find(String query) {
        final tokens = query
            .toLowerCase()
            .split(RegExp(r'\s+'))
            .where((token) => token.isNotEmpty)
            .toList(growable: false);
        return settingsDirectoryItems
            .where((item) {
              final haystack = '${item.title} ${item.subtitle} ${item.keywords}'
                  .toLowerCase();
              return tokens.every(haystack.contains);
            })
            .map((item) => item.section);
      }

      expect(find('tls'), contains('webAccess'));
      expect(find('https pwa'), contains('webAccess'));
      expect(find('pin биометрия'), contains('securityLock'));
      expect(find('backup 3-2-1'), contains('reliability'));
      expect(find('cron скрипты'), contains('automation'));
      expect(find('recovery key'), contains('recoveryKey'));
      expect(find('nosuchsetting xyz'), isEmpty);
    });

    test('SettingsFocusNotifier выдаёт новый токен и очищается', () {
      final container = ProviderContainer.test();
      expect(container.read(settingsFocusProvider), isNull);
      final notifier = container.read(settingsFocusProvider.notifier);
      notifier.focus('pairing');
      final first = container.read(settingsFocusProvider);
      expect(first?.section, 'pairing');
      notifier.focus('pairing');
      final second = container.read(settingsFocusProvider);
      expect(second?.section, 'pairing');
      expect(second!.token, greaterThan(first!.token));
      // Пустой идентификатор игнорируется.
      notifier.focus('   ');
      expect(container.read(settingsFocusProvider)?.token, second.token);
      notifier.clear();
      expect(container.read(settingsFocusProvider), isNull);
    });
  });
}
