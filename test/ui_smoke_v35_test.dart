import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/ui/chat/chat_screen.dart';
import 'package:lan_sync/ui/dashboard/dashboard_screen.dart';
import 'package:lan_sync/ui/l10n_ui.dart';
import 'package:lan_sync/ui/logs/logs_screen.dart';
import 'package:lan_sync/ui/settings/categories_screen.dart';
import 'package:lan_sync/ui/settings/devices_security_screen.dart';
import 'package:lan_sync/ui/vault_ui/passwords_contacts_screen.dart';

import 'helpers/test_services.dart';

Future<void> _pumpScreen(
  WidgetTester tester,
  TestServices test,
  Widget screen, {
  bool wide = false,
  String language = 'ru',
}) async {
  tester.view.physicalSize = wide
      ? const Size(2560, 1600)
      : const Size(1080, 2400);
  tester.view.devicePixelRatio = wide ? 2.0 : 2.625;
  await tester.pumpWidget(
    testApp(
      test,
      Scaffold(body: SafeArea(child: screen)),
      languageCode: language,
    ),
  );
  await tester.pump(const Duration(milliseconds: 250));
  await tester.pump(const Duration(milliseconds: 250));
  expect(tester.takeException(), isNull, reason: screen.runtimeType.toString());
}

void main() {
  testWidgets('основные экраны рендерятся на узком экране (Android)', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    final test = await createTestServices(
      tester,
      isAndroid: true,
      seedVault: true,
    );
    try {
      final screens = <Widget>[
        const DashboardScreen(),
        const CategoriesScreen(),
        const PasswordsContactsScreen(),
        const ChatScreen(),
        const DevicesSecurityScreen(),
        const LogsScreen(),
      ];
      for (final screen in screens) {
        await _pumpScreen(tester, test, screen);
      }
    } finally {
      await disposeTestServices(tester, test);
    }
  });

  testWidgets('основные экраны рендерятся на широком экране (Windows)', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(2560, 1600);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    final test = await createTestServices(
      tester,
      isWindows: true,
      seedVault: true,
    );
    try {
      final screens = <Widget>[
        const DashboardScreen(),
        const CategoriesScreen(),
        const PasswordsContactsScreen(),
        const ChatScreen(),
        const DevicesSecurityScreen(),
        const LogsScreen(),
      ];
      for (final screen in screens) {
        await _pumpScreen(tester, test, screen, wide: true);
      }
    } finally {
      await disposeTestServices(tester, test);
    }
  });
}
