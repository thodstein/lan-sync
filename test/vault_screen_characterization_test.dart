import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/l10n/l10n.dart';
import 'package:lan_sync/ui/l10n_ui.dart';
import 'package:lan_sync/ui/vault_ui/passwords_contacts_screen.dart';

/// Characterization-тесты экрана «Пароли и контакты».
///
/// Фиксируют публичный API и переводы статических строк до механического
/// разбиения `passwords_contacts_screen.dart` на part-файлы. Тесты не поднимают
/// `AppServices`, базу данных и платформенные каналы.
const Map<String, String> _screenStrings = <String, String>{
  'Пароли (Vault)': 'Passwords (Vault)',
  'Заметки': 'Notes',
  'TOTP-аутентификатор': 'TOTP authenticator',
  'Контакты': 'Contacts',
  'Добавить пароль': 'Add password',
  'Проверить утечки': 'Check breaches',
  'Добавить TOTP': 'Add TOTP',
  'Импорт из ссылки otpauth://': 'Import from otpauth:// link',
  'Сканировать QR': 'Scan QR',
  'Сканировать QR-код TOTP': 'Scan TOTP QR code',
  'Наведите камеру на QR-код otpauth://':
      'Point the camera at an otpauth:// QR code',
  'Добавить контакт': 'Add contact',
  'Редактирование пароля': 'Edit password',
  'Ключ восстановления Recovery Key': 'Recovery Key',
  'Редактирование контакта': 'Edit contact',
};

Widget _app(Widget home, {Locale locale = const Locale('ru')}) {
  return MaterialApp(
    locale: locale,
    supportedLocales: const <Locale>[Locale('ru'), Locale('en')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    home: Scaffold(body: home),
  );
}

void main() {
  group('PasswordsContactsScreen: публичный API', () {
    test('остаётся публичным const StatefulWidget', () {
      const screen = PasswordsContactsScreen();
      expect(screen, isA<StatefulWidget>());
      expect(screen.key, isNull);
      final state = screen.createState();
      expect(state, isA<State<PasswordsContactsScreen>>());
    });
  });

  group('переводы статических строк экрана', () {
    final cyrillic = RegExp(r'[\u0400-\u04FF]');

    test('все ключевые строки имеют английский перевод без кириллицы', () {
      for (final entry in _screenStrings.entries) {
        final translated = translateRu(entry.key, languageCode: 'en');
        expect(
          translated,
          entry.value,
          reason: 'неожиданный перевод для "${entry.key}"',
        );
        expect(
          translated,
          isNot(entry.key),
          reason: 'строка "${entry.key}" должна переводиться',
        );
        expect(
          cyrillic.hasMatch(translated),
          isFalse,
          reason: 'кириллица в переводе для "${entry.key}"',
        );
      }
    });

    test('уже английские названия вкладок Passkeys и TOTP не искажаются', () {
      expect(translateRu('Passkeys', languageCode: 'en'), 'Passkeys');
      expect(translateRu('TOTP', languageCode: 'en'), 'TOTP');
    });

    test('русская локаль и неизвестные коды возвращают исходные строки', () {
      for (final key in _screenStrings.keys) {
        for (final code in <String>['ru', 'system', 'de']) {
          expect(
            translateRu(key, languageCode: code),
            key,
            reason: 'строка "$key" не должна меняться для языка "$code"',
          );
        }
      }
    });

    testWidgets('локализованный Text показывает английские строки', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          SingleChildScrollView(
            child: Column(
              children: <Widget>[
                for (final key in _screenStrings.keys) Text(key),
              ],
            ),
          ),
          locale: const Locale('en'),
        ),
      );
      for (final entry in _screenStrings.entries) {
        expect(
          find.text(entry.value),
          findsOneWidget,
          reason: 'нет английского текста "${entry.value}"',
        );
        expect(
          find.text(entry.key),
          findsNothing,
          reason: 'русская строка "${entry.key}" осталась на экране',
        );
      }
    });

    testWidgets('русская локаль оставляет исходные строки', (tester) async {
      await tester.pumpWidget(
        _app(
          SingleChildScrollView(
            child: Column(
              children: <Widget>[
                for (final key in _screenStrings.keys) Text(key),
              ],
            ),
          ),
        ),
      );
      for (final key in _screenStrings.keys) {
        expect(find.text(key), findsOneWidget);
      }
    });
  });
}
