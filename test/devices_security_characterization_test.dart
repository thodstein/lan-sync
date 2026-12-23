import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/l10n/l10n.dart';
import 'package:lan_sync/ui/l10n_ui.dart';
import 'package:lan_sync/ui/settings/devices_security_screen.dart';

/// Characterization-тесты экрана «Устройства и безопасность».
///
/// Фиксируют публичный API и переводы статических строк до механического
/// разбиения `devices_security_screen.dart` на part-файлы. Тесты не поднимают
/// `AppServices`, базу данных и платформенные каналы.
const Map<String, String> _screenStrings = <String, String>{
  'Оформление': 'Appearance',
  'Сопряжение устройств': 'Device pairing',
  'Доверенные Wi-Fi сети': 'Trusted Wi-Fi networks',
  'Биометрия, PIN и автоблокировка': 'Biometrics, PIN & auto-lock',
  'Ключ восстановления Vault (Recovery Key)':
      'Vault recovery key (Recovery Key)',
  'Зеркалирование уведомлений': 'Notification mirroring',
  'Конфликты файлов': 'File conflicts',
  'Расписание и тихие часы': 'Schedule & quiet hours',
  'Диагностика, разрешения и автозапуск':
      'Diagnostics, permissions & autostart',
  'Веб-доступ и гостевой приём файлов': 'Web access & guest file receiving',
  'Резервная копия настроек': 'Settings backup',
  'Изменение PIN-кода': 'Change PIN',
  'Ввод ключа восстановления': 'Recovery key entry',
  'Сканирование QR-кода LAN Sync': 'LAN Sync QR code scanning',
  'Мастер разрешений Android': 'Android permissions wizard',
  'Гостевой приём файлов (5 минут)': 'Guest file receiving (5 minutes)',
  'Сопряжённые устройства': 'Paired devices',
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
  group('LanSyncPort и публичный виджет', () {
    test('LanSyncPort.defaultPort остаётся 48720', () {
      expect(LanSyncPort.defaultPort, 48720);
      expect(LanSyncPort.defaultPort, isA<int>());
    });

    test('DevicesSecurityScreen остаётся публичным const StatefulWidget', () {
      const screen = DevicesSecurityScreen();
      expect(screen, isA<StatefulWidget>());
      expect(screen.key, isNull);
      final state = screen.createState();
      expect(state, isA<State<DevicesSecurityScreen>>());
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
          cyrillic.hasMatch(translated),
          isFalse,
          reason: 'кириллица в переводе для "${entry.key}"',
        );
      }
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

    testWidgets('локализованный Text показывает английские заголовки', (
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

    testWidgets('русская локаль оставляет исходные заголовки', (tester) async {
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
