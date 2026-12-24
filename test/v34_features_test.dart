import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/utils/clipboard_port.dart';
import 'package:lan_sync/sync/clipboard/lan_clipboard_service.dart';
import 'package:lan_sync/ui/chat/chat_screen.dart';
import 'package:lan_sync/ui/l10n_ui.dart';
import 'package:lan_sync/ui/theme.dart';
import 'package:lan_sync/ui/widgets/expressive.dart';
import 'package:lan_sync/vault/passwords/password_vault_service.dart';

String _read(String path) => File(path).readAsStringSync();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('LAN Clipboard: opt-in автоотправка (v3.4)', () {
    test('фильтр секретов отсекает пароли/токены/ключи', () {
      expect(
        LanClipboardService.isSensitiveAutoSendText('password: qwerty123'),
        isTrue,
      );
      expect(
        LanClipboardService.isSensitiveAutoSendText('Мой пароль от банка'),
        isTrue,
      );
      expect(
        LanClipboardService.isSensitiveAutoSendText('api_key=abcdef'),
        isTrue,
      );
      expect(LanClipboardService.isSensitiveAutoSendText('PIN: 1234'), isTrue);
      expect(
        LanClipboardService.isSensitiveAutoSendText(
          'https://example.com/статья про котиков',
        ),
        isFalse,
      );
      expect(
        LanClipboardService.isSensitiveAutoSendText('Обычный текст заметки'),
        isFalse,
      );
    });

    test(
      'настройки opt-in/паузы сохраняются, без соединения отправки нет',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        final clipboard = InMemoryClipboardPort();
        await clipboard.write('Обычный текст для проверки');
        final service = LanClipboardService(db: db, clipboard: clipboard);
        try {
          expect(await service.isAutoSendEnabled(), isFalse);
          expect(await service.tickAutoSend(), isFalse);
          await service.setAutoSendEnabled(true);
          expect(await service.isAutoSendEnabled(), isTrue);
          await service.setAutoSendPaused(true);
          expect(await service.isAutoSendPaused(), isTrue);
          await service.setAutoSendPaused(false);
          // Без активного E2EE-соединения отправка не выполняется.
          expect(await service.tickAutoSend(), isFalse);
          expect(service.history, isEmpty);
        } finally {
          await service.dispose();
          await db.close();
        }
      },
    );
  });

  group('Vault: импорт Bitwarden JSON (v3.4)', () {
    test('импортирует login-записи и шифрует пароли', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final store = InMemorySecretStore();
      final crypto = CryptoService(secretStore: store);
      final vault = PasswordVaultService(
        db: db,
        crypto: crypto,
        secretStore: store,
        recoveryIterations: 1000,
      );
      try {
        await vault.createVault();
        final payload = jsonEncode(<String, dynamic>{
          'encrypted': false,
          'items': <dynamic>[
            <String, dynamic>{
              'type': 1,
              'name': 'Example',
              'notes': 'заметка',
              'login': <String, dynamic>{
                'username': 'user@example.com',
                'password': 'SuperSecretPassword123!',
                'uris': <dynamic>[
                  <String, dynamic>{'uri': 'https://example.com'},
                ],
              },
            },
            <String, dynamic>{'type': 2, 'name': 'Заметка без логина'},
            <String, dynamic>{
              'type': 1,
              'name': '',
              'login': <String, dynamic>{},
            },
          ],
        });
        final count = await vault.importBitwardenJson(payload);
        expect(count, 1);
        final rows = await db.getPasswordEntries();
        expect(rows, hasLength(1));
        final entry = rows.single;
        expect(entry.title, 'Example');
        expect(entry.username, 'user@example.com');
        expect(entry.url, 'https://example.com');
        expect(entry.notes, 'заметка');
        expect(entry.encryptedPassword, isNotEmpty);
        expect(entry.encryptedPassword, isNot(contains('SuperSecret')));
        await expectLater(
          vault.importBitwardenJson('{bad json'),
          throwsA(isA<VaultException>()),
        );
        await expectLater(
          vault.importBitwardenJson('{"foo":1}'),
          throwsA(isA<VaultException>()),
        );
      } finally {
        vault.dispose();
        await db.close();
      }
    });
  });

  group('Конфигурация v3.4 (защита от регрессий)', () {
    test('auto-release проверяет актуальность main и активные запуски', () {
      final workflow = _read('.github/workflows/auto-release.yml');
      expect(workflow, contains('commits/main'));
      expect(workflow, contains('ACTIVE_NEWER'));
      expect(workflow, contains("steps.version.outputs.current == 'true'"));
      expect(workflow, contains('in_progress'));
      expect(workflow, contains('queued'));
    });

    test('release-workflow проверяет подпись Windows и манифеста', () {
      final workflow = _read('.github/workflows/release.yml');
      expect(workflow, contains('Verify Windows signatures'));
      expect(workflow, contains('Get-AuthenticodeSignature'));
      expect(workflow, contains('verify_update_manifest.dart'));
      expect(workflow, contains('actions/checkout@v7'));
      expect(workflow, contains('actions/upload-artifact@v7'));
      expect(workflow, contains('actions/download-artifact@v8'));
      expect(workflow, contains('UPDATE_MANIFEST_PRIVATE_KEY'));
    });

    test('установщик Windows закрывает приложение и пишет лог установки', () {
      final iss = _read('installer/lan_sync.iss');
      expect(iss, contains('[Code]'));
      expect(iss, contains('StopRunningApp'));
      expect(iss, contains('taskkill.exe'));
      expect(iss, contains('PrepareToInstall'));
      expect(iss, contains('SetupLogging=yes'));
      expect(iss, contains('RestartApplications=no'));
      expect(iss, contains('UsePreviousAppDir=yes'));
    });

    test('добавлены dependabot, документация и локальный скрипт проверки', () {
      expect(File('.github/dependabot.yml').existsSync(), isTrue);
      expect(File('docs/UPDATES.md').existsSync(), isTrue);
      expect(File('docs/RELAY.md').existsSync(), isTrue);
      expect(File('deploy/relay/Dockerfile').existsSync(), isTrue);
      expect(File('tool/dev_check.ps1').existsSync(), isTrue);
    });
  });

  group('Узкие экраны (Android APK, v3.4)', () {
    Widget wrapNarrow(Widget child) {
      return MaterialApp(
        locale: const Locale('ru'),
        supportedLocales: const <Locale>[
          Locale('ru'),
          Locale('en'),
          Locale('de'),
          Locale('es'),
        ],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        theme: buildLanSyncTheme(Brightness.light),
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(320, 640),
            textScaler: TextScaler.linear(1.5),
          ),
          child: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(12),
              child: SizedBox(width: 280, child: child),
            ),
          ),
        ),
      );
    }

    testWidgets('QuickActionTile на узком экране не переполняется', (
      tester,
    ) async {
      await tester.pumpWidget(
        wrapNarrow(
          QuickActionTile(
            icon: Icons.system_update_rounded,
            label: 'Автообновление',
            subtitle: 'Само найдёт и предложит установку',
            onTap: () {},
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('Автообновление'), findsOneWidget);
    });

    testWidgets('ExpressiveSectionTitle с действием не сжимает заголовок', (
      tester,
    ) async {
      await tester.pumpWidget(
        wrapNarrow(
          ExpressiveSectionTitle(
            icon: Icons.swap_vert_circle_outlined,
            title: 'Центр передач',
            subtitle: 'Активные и завершённые передачи',
            trailing: Chip(
              avatar: const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              label: const Text('Активных: 2'),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('Центр передач'), findsOneWidget);
    });
  });

  group('Чат на узком экране (v3.4.1)', () {
    testWidgets('детектор клавиатуры видит viewInsets сквозь Scaffold', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.625;
      addTearDown(tester.view.reset);
      late BuildContext bodyContext;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) {
                bodyContext = context;
                return Text(
                  isKeyboardVisibleInView(context) ? 'keyboard' : 'hidden',
                );
              },
            ),
          ),
        ),
      );
      expect(isKeyboardVisibleInView(bodyContext), isFalse);
      expect(MediaQuery.viewInsetsOf(bodyContext).bottom, 0);
      tester.view.viewInsets = const FakeViewPadding(bottom: 900);
      await tester.pump();
      // Scaffold вырезает viewInsets.bottom из MediaQuery тела, но хелпер
      // читает исходные insets окна и видит открытую клавиатуру.
      expect(MediaQuery.viewInsetsOf(bodyContext).bottom, 0);
      expect(isKeyboardVisibleInView(bodyContext), isTrue);
    });

    test('шапка и композер чата адаптированы под узкий экран', () {
      final source = _read('lib/ui/chat/chat_screen.dart');
      expect(source, contains('with WidgetsBindingObserver'));
      expect(source, contains('didChangeMetrics'));
      expect(source, contains('isKeyboardVisibleInView(context)'));
      expect(source, contains('if (!keyboardVisible)'));
      expect(source, contains('headerConstraints.maxWidth < 720'));
      expect(source, contains('composerConstraints.maxWidth < 560'));
      expect(source, isNot(contains('viewInsetsOf(context).bottom > 80')));
    });

    test('в ПК-версии кнопка автообновления видна в рельсе и на дашборде', () {
      final shell = _read('lib/ui/app_shell.dart');
      final updateUi = _read('lib/ui/settings/update_section.dart');
      final dashboard = _read('lib/ui/dashboard/dashboard_screen.dart');
      expect(shell, contains('AutoUpdateRailButton(extended: extended)'));
      expect(shell, isNot(contains('trailing: Expanded(')));
      expect(updateUi, contains('class AutoUpdateRailButton'));
      expect(updateUi, contains('AutoUpdateIconButton'));
      expect(dashboard, contains("label: 'Автообновление'"));
    });
  });
}
