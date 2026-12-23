import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/utils/deep_link.dart';
import 'package:lan_sync/core/utils/native_bridge.dart';
import 'package:lan_sync/core/utils/windows_integration.dart';
import 'package:lan_sync/ui/l10n_ui.dart';
import 'package:lan_sync/ui/theme.dart';
import 'package:lan_sync/ui/widgets/skeleton.dart';

String _read(String relativePath) => File(relativePath).readAsStringSync();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Deep links lansync:// (v3.0)', () {
    test('разбирает открытие вкладок, действия и отправку текста', () {
      final chat = parseDeepLink('lansync://open/chat');
      expect(chat.kind, DeepLinkKind.openTab);
      expect(chat.tab, 'chat');

      final vault = parseDeepLink('lansync://open?tab=passwords');
      expect(vault.kind, DeepLinkKind.openTab);
      expect(vault.tab, 'vault');

      final defaultTab = parseDeepLink('lansync://open');
      expect(defaultTab.kind, DeepLinkKind.openTab);
      expect(defaultTab.tab, 'dashboard');

      final shortForm = parseDeepLink('lansync:logs');
      expect(shortForm.kind, DeepLinkKind.openTab);
      expect(shortForm.tab, 'logs');

      expect(
        parseDeepLink('lansync://quick-share').kind,
        DeepLinkKind.quickShare,
      );
      expect(
        parseDeepLink('lansync://photo-backup').kind,
        DeepLinkKind.photoBackup,
      );
      expect(parseDeepLink('lansync://sync').kind, DeepLinkKind.syncNow);
      expect(parseDeepLink('lansync://pause').kind, DeepLinkKind.togglePause);
      expect(parseDeepLink('lansync://lock').kind, DeepLinkKind.lock);
      expect(parseDeepLink('lansync://clipboard').kind, DeepLinkKind.clipboard);
      expect(parseDeepLink('lansync://search').kind, DeepLinkKind.search);

      final send = parseDeepLink('lansync://send?text=Hello%20LAN');
      expect(send.kind, DeepLinkKind.sendText);
      expect(send.text, 'Hello LAN');

      final legacy = parseLaunchAction('quick_share');
      expect(legacy.kind, DeepLinkKind.quickShare);
      expect(parseLaunchAction('photo_backup').kind, DeepLinkKind.photoBackup);
      expect(parseLaunchAction('sync').kind, DeepLinkKind.syncNow);
      expect(parseLaunchAction('chat').kind, DeepLinkKind.openTab);
      expect(parseLaunchAction('unknown-action').kind, DeepLinkKind.unknown);
      expect(parseLaunchAction(null).kind, DeepLinkKind.unknown);
    });

    test('отклоняет опасные/некорректные ссылки', () {
      for (final raw in <String>[
        '',
        'http://example.com',
        'lansync://open/../../../etc',
        'lansync://open/unknown',
        'lansync://send?text=',
        'lansync://send?text=${'a' * (maxDeepLinkTextLength + 1)}',
        'lansync://send?text=bad%00text',
        'lansync://open/chat/extra',
        'lansync://clipboard?x=1',
        'lansync://user@open/chat',
        'lansync://open:8080/chat',
        'x' * (maxDeepLinkLength + 1),
      ]) {
        expect(parseDeepLink(raw).kind, DeepLinkKind.unknown, reason: raw);
      }
      // Управляющие символы в исходной ссылке запрещены.
      expect(
        parseDeepLink('lansync://open/chat\x01').kind,
        DeepLinkKind.unknown,
      );
    });

    test('строит канонические ссылки и корректно кодирует текст', () {
      expect(buildOpenTabLink('chat'), 'lansync://open/chat');
      expect(buildOpenTabLink('passwords'), 'lansync://open/vault');
      expect(buildOpenTabLink('nonsense'), 'lansync://open/dashboard');
      final link = buildSendTextLink('Привет, мир & test?');
      final parsed = parseDeepLink(link);
      expect(parsed.kind, DeepLinkKind.sendText);
      expect(parsed.text, 'Привет, мир & test?');
      expect(() => buildSendTextLink('   '), throwsA(isA<ArgumentError>()));
    });
  });

  group('Очередь внешних действий NativeBridge', () {
    tearDown(NativeBridge.resetLaunchActionsForTesting);

    test(
      'отложенное действие возвращается через consumeLaunchAction',
      () async {
        NativeBridge.resetLaunchActionsForTesting();
        NativeBridge.setInitialLaunchAction('lansync://open/chat');
        expect(await NativeBridge.consumeLaunchAction(), 'lansync://open/chat');
        expect(await NativeBridge.consumeLaunchAction(), isNull);
      },
    );

    test(
      'push без слушателя откладывается, со слушателем доставляется',
      () async {
        NativeBridge.resetLaunchActionsForTesting();
        NativeBridge.pushLaunchAction('lansync://sync');
        expect(await NativeBridge.consumeLaunchAction(), 'lansync://sync');

        final received = <String>[];
        final sub = NativeBridge.launchActions.listen(received.add);
        NativeBridge.pushLaunchAction('lansync://quick-share');
        await Future<void>.delayed(Duration.zero);
        await sub.cancel();
        expect(received, <String>['lansync://quick-share']);
      },
    );
  });

  group('Windows: протокол lansync://, Jump List и toast-действия', () {
    test('скрипт интеграции регистрирует протокол и Jump List', () {
      final script = WindowsIntegration.buildScript(
        exePath: r'C:\Program Files\LAN Sync\lan_sync.exe',
      );
      expect(script, contains(r'HKCU:\Software\Classes\lansync'));
      expect(script, contains('URL Protocol'));
      expect(script, contains('JumpList'));
      expect(script, contains('LANSync.App'));
      expect(script, contains('lansync://sync'));
      expect(script, contains('lansync://quick-share'));
      expect(script, contains('lansync://photo-backup'));
      expect(script, contains('lansync://chat'));
      expect(
        script,
        contains(
          base64Encode(utf8.encode(r'C:\Program Files\LAN Sync\lan_sync.exe')),
        ),
      );
      expect(script, contains(r'$dryRun = $false'));

      final dry = WindowsIntegration.buildScript(
        exePath: 'C:\\lan_sync.exe',
        dryRun: true,
      );
      expect(dry, contains(r'$dryRun = $true'));

      final encoded = WindowsIntegration.encodeCommand(script);
      final rawBytes = base64Decode(encoded);
      final codeUnits = <int>[
        for (var i = 0; i + 1 < rawBytes.length; i += 2)
          rawBytes[i] | (rawBytes[i + 1] << 8),
      ];
      final decoded = String.fromCharCodes(codeUnits);
      expect(decoded, contains('JumpList'));
    });

    test('платформенные файлы содержат интеграцию v3.0', () {
      final manifest = _read('android/app/src/main/AndroidManifest.xml');
      expect(manifest, contains('android.app.shortcuts'));
      expect(manifest, contains('android:scheme="lansync"'));
      expect(manifest, contains('LanQuickShareTileService'));
      expect(manifest, contains('LanPhotoBackupTileService'));
      expect(manifest, contains('LanSyncNowTileService'));

      final shortcuts = _read('android/app/src/main/res/xml/shortcuts.xml');
      expect(shortcuts, contains('quick_share'));
      expect(shortcuts, contains('photo_backup'));
      expect(shortcuts, contains('open_action'));

      final widgetLayout = _read(
        'android/app/src/main/res/layout/lan_sync_widget.xml',
      );
      expect(widgetLayout, contains('widget_sync'));
      expect(widgetLayout, contains('widget_quick_share'));

      final activity = _read(
        'android/app/src/main/kotlin/com/lansync/lan_sync/MainActivity.kt',
      );
      expect(activity, contains('verifyApkSignature'));
      expect(activity, contains('certificateDigests'));
      expect(activity, contains('EXTRA_OPEN_ACTION'));

      final tiles = _read(
        'android/app/src/main/kotlin/com/lansync/lan_sync/LanActionTileServices.kt',
      );
      expect(tiles, contains('LanQuickShareTileService'));
      expect(tiles, contains('LanPhotoBackupTileService'));
      expect(tiles, contains('LanSyncNowTileService'));

      final msix = _read('msix/AppxManifest.xml');
      expect(msix, contains('windows.protocol'));
      expect(msix, contains('Name="lansync"'));

      final iss = _read('installer/lan_sync.iss');
      expect(iss, contains('Software\\Classes\\lansync'));
      expect(iss, contains('URL Protocol'));

      final winMain = _read('windows/runner/main.cpp');
      expect(winMain, contains('pending_actions.txt'));
      expect(winMain, contains('lansync:'));

      final bgService = _read(
        'lib/sync/background/android_background_service.dart',
      );
      expect(bgService, contains('notificationButtons'));
      expect(bgService, contains('onNotificationButtonPressed'));

      final workflow = _read('.github/workflows/build.yml');
      expect(workflow, contains('dependency_audit.dart'));
      expect(workflow, contains('generate_sbom.dart'));
      expect(workflow, contains('flutter test --coverage'));
      expect(workflow, contains('apksigner'));
    });
  });

  group('UI v3.0: скелетоны, локализация de/es и golden-smoke', () {
    testWidgets('SkeletonList отображает карточки и семантику загрузки', (
      tester,
    ) async {
      final semanticsHandle = tester.ensureSemantics();
      addTearDown(semanticsHandle.dispose);
      await tester.pumpWidget(
        const MaterialApp(
          locale: Locale('ru'),
          supportedLocales: <Locale>[Locale('ru'), Locale('en')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: Scaffold(
            body: SizedBox(height: 600, child: SkeletonList(itemCount: 3)),
          ),
        ),
      );
      expect(find.byType(SkeletonBox), findsWidgets);
      expect(find.byType(SkeletonCard), findsWidgets);
      expect(find.bySemanticsLabel('Загрузка…'), findsOneWidget);
    });

    testWidgets('Text переводится на немецкий и испанский', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          locale: Locale('de'),
          supportedLocales: <Locale>[
            Locale('ru'),
            Locale('en'),
            Locale('de'),
            Locale('es'),
          ],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: Scaffold(
            body: Column(
              children: <Widget>[
                Text('Настройки'),
                Text('Отмена'),
                Text('Аудит безопасности'),
              ],
            ),
          ),
        ),
      );
      expect(find.text('Einstellungen'), findsOneWidget);
      expect(find.text('Abbrechen'), findsOneWidget);
      // Непереведённая на немецкий строка берётся из английского словаря.
      expect(find.text('Security audit'), findsOneWidget);
    });

    testWidgets('golden-smoke: рендер карточки темы в изображение', (
      tester,
    ) async {
      final key = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildLanSyncTheme(Brightness.light),
          home: Scaffold(
            body: Center(
              child: RepaintBoundary(
                key: key,
                child: Card(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: const <Widget>[
                        Text('LAN Sync', style: TextStyle(fontSize: 20)),
                        SizedBox(height: 8),
                        SkeletonBox(width: 120, height: 12),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final boundary =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await tester.runAsync(
        () => boundary.toImage(pixelRatio: 1.0),
      );
      expect(image, isNotNull);
      final capturedImage = image!;
      final bytes = await tester.runAsync(
        () => capturedImage.toByteData(format: ui.ImageByteFormat.rawRgba),
      );
      expect(capturedImage.width, greaterThan(0));
      expect(capturedImage.height, greaterThan(0));
      expect(bytes, isNotNull);
      final capturedBytes = bytes!;
      expect(
        capturedBytes.lengthInBytes,
        greaterThanOrEqualTo(capturedImage.width * capturedImage.height * 4),
      );
      // Изображение не пустое: есть непрозрачные и различающиеся пиксели.
      final pixels = capturedBytes.buffer.asUint8List(
        capturedBytes.offsetInBytes,
        capturedBytes.lengthInBytes,
      );
      var nonTransparent = 0;
      final colors = <int>{};
      for (var i = 0; i + 3 < pixels.length; i += 4) {
        if (pixels[i + 3] > 0) {
          nonTransparent++;
          if (colors.length < 64) {
            colors.add(
              (pixels[i] << 16) | (pixels[i + 1] << 8) | pixels[i + 2],
            );
          }
        }
      }
      expect(nonTransparent, greaterThan(0));
      expect(colors.length, greaterThan(1));
      capturedImage.dispose();
    });
  });
}
