import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/models/enums.dart';
import 'package:lan_sync/core/models/file_models.dart';
import 'package:lan_sync/ui/dashboard/transfer_center_dialog.dart';
import 'package:lan_sync/ui/dashboard/transfer_details_dialog.dart';
import 'package:lan_sync/ui/l10n_ui.dart';
import 'package:lan_sync/ui/widgets/hotkeys_help_dialog.dart';

Widget _app(Widget home, {Locale locale = const Locale('ru')}) {
  return MaterialApp(
    locale: locale,
    supportedLocales: const <Locale>[Locale('ru'), Locale('en')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    home: Scaffold(body: home),
  );
}

TransferRecord _record({
  required TransferRecordStatus status,
  bool paused = false,
  String? error,
}) {
  final now = DateTime.utc(2026, 12, 23, 10);
  return TransferRecord(
    id: 'rec-1',
    peerName: 'Pixel',
    fileName: 'report.pdf',
    category: FileCategory.documents,
    receivedBytes: 50,
    totalBytes: 100,
    speedBytesPerSecond: 2048,
    incoming: true,
    startedAt: now,
    updatedAt: now,
    status: status,
    paused: paused,
    localPath: r'C:\sync\report.pdf',
    peerId: 'peer-1',
    sha256: 'a' * 64,
    error: error,
  );
}

void main() {
  testWidgets('HotkeysHelpDialog показывает горячие клавиши и разделы', (
    tester,
  ) async {
    await tester.pumpWidget(_app(const Center(child: HotkeysHelpDialog())));
    expect(find.text('Горячие клавиши и подсказки'), findsOneWidget);
    expect(find.text('Ctrl+K'), findsOneWidget);
    expect(find.text('Ctrl+/'), findsOneWidget);
    expect(find.text('F1'), findsOneWidget);
    expect(find.text('Мои устройства'), findsOneWidget);
    expect(find.text('Полезные действия'), findsOneWidget);
  });

  testWidgets('HotkeysHelpDialog переводится на английский', (tester) async {
    await tester.pumpWidget(
      _app(
        const Center(child: HotkeysHelpDialog()),
        locale: const Locale('en'),
      ),
    );
    expect(find.text('Hotkeys & tips'), findsOneWidget);
    expect(find.text('My devices'), findsOneWidget);
    expect(find.text('Useful actions'), findsOneWidget);
    expect(find.text('Горячие клавиши и подсказки'), findsNothing);
  });

  testWidgets(
    'TransferRecordTile на паузе показывает «Продолжить» и вызывает onResume',
    (tester) async {
      var resumed = 0;
      var cancelled = 0;
      await tester.pumpWidget(
        _app(
          Padding(
            padding: const EdgeInsets.all(16),
            child: TransferRecordTile(
              record: _record(
                status: TransferRecordStatus.active,
                paused: true,
              ),
              onResume: () => resumed++,
              onCancel: () => cancelled++,
            ),
          ),
        ),
      );
      expect(find.textContaining('Пауза'), findsWidgets);
      expect(find.byIcon(Icons.play_circle_outline_rounded), findsOneWidget);
      await tester.tap(find.byIcon(Icons.play_circle_outline_rounded));
      expect(resumed, 1);
      await tester.tap(find.byIcon(Icons.cancel_outlined));
      expect(cancelled, 1);
    },
  );

  testWidgets(
    'TransferRecordTile для ошибки показывает «Повторить» и вызывает onRetry',
    (tester) async {
      var retried = 0;
      await tester.pumpWidget(
        _app(
          Padding(
            padding: const EdgeInsets.all(16),
            child: TransferRecordTile(
              record: _record(
                status: TransferRecordStatus.failed,
                error: 'Таймаут соединения',
              ),
              onRetry: () => retried++,
            ),
          ),
        ),
      );
      expect(find.textContaining('Таймаут соединения'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.refresh_rounded));
      expect(retried, 1);
    },
  );

  testWidgets('TransferRecordTile без колбэков не показывает кнопок действий', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        Padding(
          padding: const EdgeInsets.all(16),
          child: TransferRecordTile(
            record: _record(status: TransferRecordStatus.completed),
          ),
        ),
      ),
    );
    expect(find.text('report.pdf'), findsOneWidget);
    expect(find.byIcon(Icons.info_outline_rounded), findsNothing);
    expect(find.byIcon(Icons.folder_open_rounded), findsNothing);
  });

  testWidgets('TransferDetailsDialog показывает детали, SHA-256 и путь', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        TransferDetailsDialog(
          record: _record(
            status: TransferRecordStatus.failed,
            error: 'Диск переполнен',
          ),
        ),
      ),
    );
    expect(find.text('report.pdf'), findsWidgets);
    expect(find.text('Входящая'), findsOneWidget);
    expect(find.textContaining('report.pdf'), findsWidgets);
    expect(find.textContaining('Диск переполнен'), findsOneWidget);
    expect(find.text('Копировать SHA-256'), findsOneWidget);
    expect(find.text('Локальный путь'), findsOneWidget);
  });
}
