import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/models/enums.dart';
import 'package:lan_sync/core/models/file_models.dart';
import 'package:lan_sync/ui/dashboard/transfer_center_dialog.dart';
import 'package:lan_sync/ui/dashboard/transfer_details_dialog.dart';
import 'package:lan_sync/ui/l10n_ui.dart';

Widget _app(Widget home, {Locale locale = const Locale('ru')}) {
  return MaterialApp(
    locale: locale,
    supportedLocales: const <Locale>[Locale('ru'), Locale('en')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    home: Scaffold(body: home),
  );
}

TransferRecord _record({
  String id = 't1',
  String peerName = 'Pixel',
  String peerId = '',
  String fileName = 'photo.jpg',
  FileCategory category = FileCategory.photos,
  int receivedBytes = 50,
  int totalBytes = 100,
  double speedBytesPerSecond = 1024 * 1024,
  bool incoming = true,
  TransferRecordStatus status = TransferRecordStatus.active,
  bool paused = false,
  String localPath = '',
  String sha256 = '',
  String? error,
}) {
  final now = DateTime.utc(2026, 12, 21, 12);
  return TransferRecord(
    id: id,
    peerName: peerName,
    peerId: peerId,
    fileName: fileName,
    category: category,
    receivedBytes: receivedBytes,
    totalBytes: totalBytes,
    speedBytesPerSecond: speedBytesPerSecond,
    incoming: incoming,
    startedAt: now,
    updatedAt: now,
    status: status,
    error: error,
    paused: paused,
    localPath: localPath,
    sha256: sha256,
  );
}

void main() {
  testWidgets(
    'TransferRecordTile: активная передача показывает паузу и отмену',
    (tester) async {
      var pauses = 0;
      var cancels = 0;
      var opens = 0;
      await tester.pumpWidget(
        _app(
          Padding(
            padding: const EdgeInsets.all(16),
            child: TransferRecordTile(
              record: _record(localPath: r'C:\sync\photo.jpg', sha256: 'abc'),
              onPause: () => pauses++,
              onCancel: () => cancels++,
              onOpen: () => opens++,
              onDetails: () {},
            ),
          ),
        ),
      );
      expect(find.text('photo.jpg'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(find.byTooltip('Пауза'), findsOneWidget);
      expect(find.byTooltip('Отменить'), findsOneWidget);
      expect(find.byTooltip('Продолжить'), findsNothing);
      expect(find.byTooltip('Повторить'), findsNothing);
      expect(find.byTooltip('Подробнее'), findsOneWidget);
      expect(find.byTooltip('Открыть папку или файл'), findsOneWidget);
      await tester.tap(find.byTooltip('Пауза'));
      expect(pauses, 1);
      await tester.tap(find.byTooltip('Отменить'));
      expect(cancels, 1);
      await tester.tap(find.byTooltip('Открыть папку или файл'));
      expect(opens, 1);
    },
  );

  testWidgets('TransferRecordTile: пауза отображается статусом и иконкой', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        Padding(
          padding: const EdgeInsets.all(16),
          child: TransferRecordTile(
            record: _record(paused: true),
            onPause: () {},
            onResume: () {},
            onCancel: () {},
          ),
        ),
      ),
    );
    expect(find.textContaining('Пауза'), findsOneWidget);
    expect(find.byIcon(Icons.pause_circle_outline_rounded), findsOneWidget);
    expect(find.byTooltip('Продолжить'), findsOneWidget);
    expect(find.byTooltip('Пауза'), findsNothing);
    expect(find.byTooltip('Отменить'), findsOneWidget);
  });

  testWidgets(
    'TransferRecordTile: ошибка показывает повтор и вызывает колбэк',
    (tester) async {
      var retries = 0;
      await tester.pumpWidget(
        _app(
          Padding(
            padding: const EdgeInsets.all(16),
            child: TransferRecordTile(
              record: _record(
                status: TransferRecordStatus.failed,
                error: 'Обрыв связи',
              ),
              onRetry: () => retries++,
              onDetails: () {},
            ),
          ),
        ),
      );
      expect(find.textContaining('Обрыв связи'), findsOneWidget);
      expect(find.byTooltip('Повторить'), findsOneWidget);
      expect(find.byTooltip('Пауза'), findsNothing);
      expect(find.byTooltip('Открыть папку или файл'), findsNothing);
      await tester.tap(find.byTooltip('Повторить'));
      expect(retries, 1);
    },
  );

  testWidgets('TransferRecordTile: без колбэков только отображает запись', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        Padding(
          padding: const EdgeInsets.all(16),
          child: TransferRecordTile(
            record: _record(
              status: TransferRecordStatus.completed,
              localPath: r'C:\sync\photo.jpg',
              receivedBytes: 100,
              totalBytes: 100,
            ),
          ),
        ),
      ),
    );
    expect(find.text('photo.jpg'), findsOneWidget);
    expect(find.byType(IconButton), findsNothing);
  });

  testWidgets('TransferRecordTile: busy блокирует кнопки действий', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        Padding(
          padding: const EdgeInsets.all(16),
          child: TransferRecordTile(
            record: _record(),
            busy: true,
            onPause: () {},
            onCancel: () {},
          ),
        ),
      ),
    );
    final cancelButton = tester.widget<IconButton>(
      find.ancestor(
        of: find.byIcon(Icons.cancel_outlined),
        matching: find.byType(IconButton),
      ),
    );
    expect(cancelButton.onPressed, isNull);
  });

  testWidgets(
    'TransferDetailsDialog показывает подробности и кнопки копирования',
    (tester) async {
      final record = _record(
        paused: true,
        incoming: false,
        peerName: 'Pixel',
        peerId: 'peer-42',
        localPath: r'C:\sync\photo.jpg',
        sha256: 'a' * 64,
        error: 'Тестовая ошибка',
      );
      await tester.pumpWidget(
        _app(
          Padding(
            padding: const EdgeInsets.all(16),
            child: TransferDetailsDialog(record: record),
          ),
        ),
      );
      expect(find.text('photo.jpg'), findsOneWidget);
      expect(find.text('Исходящая'), findsOneWidget);
      expect(find.textContaining('Pixel (peer-42)'), findsOneWidget);
      expect(find.text('Пауза'), findsOneWidget);
      expect(find.text('Копировать SHA-256'), findsOneWidget);
      expect(find.text('Копировать путь'), findsOneWidget);
      expect(find.text('Закрыть'), findsOneWidget);
      expect(find.byType(SelectableText), findsNWidgets(2));
      expect(find.textContaining('Тестовая ошибка'), findsOneWidget);
    },
  );

  testWidgets('TransferDetailsDialog скрывает копирование без SHA-256 и пути', (
    tester,
  ) async {
    await tester.pumpWidget(_app(TransferDetailsDialog(record: _record())));
    expect(find.text('Входящая'), findsOneWidget);
    expect(find.text('Копировать SHA-256'), findsNothing);
    expect(find.text('Копировать путь'), findsNothing);
    expect(find.text('Закрыть'), findsOneWidget);
  });
}
