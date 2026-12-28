import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/models/enums.dart';
import 'package:lan_sync/core/models/file_models.dart';
import 'package:lan_sync/ui/dashboard/cleanup_candidates_dialog.dart';
import 'package:lan_sync/ui/dashboard/transfer_center_dialog.dart';
import 'package:lan_sync/ui/l10n_ui.dart';
import 'package:lan_sync/ui/vault_ui/password_widgets.dart';

Widget _app(Widget home, {Locale locale = const Locale('ru')}) {
  return MaterialApp(
    locale: locale,
    supportedLocales: const <Locale>[Locale('ru'), Locale('en')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    home: Scaffold(body: home),
  );
}

void main() {
  testWidgets('локализованный Text переводит статические строки на English', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        const Column(
          children: <Widget>[
            Text('Дашборд'),
            Text('Центр передач'),
            Text('TOTP-аутентификатор'),
          ],
        ),
        locale: const Locale('en'),
      ),
    );
    expect(find.text('Dashboard'), findsOneWidget);
    expect(find.text('Transfer center'), findsOneWidget);
    expect(find.text('TOTP authenticator'), findsOneWidget);
    expect(find.text('Дашборд'), findsNothing);
  });

  testWidgets('русская локаль оставляет исходные строки', (tester) async {
    await tester.pumpWidget(_app(const Text('Дашборд')));
    expect(find.text('Дашборд'), findsOneWidget);
  });

  testWidgets('PasswordStrengthView отображает оценку и энтропию', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(const PasswordStrengthView(password: 'Tr0ub4dor&3!xQ')),
    );
    expect(find.textContaining('бит'), findsOneWidget);
  });

  testWidgets('TransferRecordTile показывает файл, прогресс и статус', (
    tester,
  ) async {
    final now = DateTime.utc(2026, 12, 21, 12);
    final record = TransferRecord(
      id: 't1',
      peerName: 'Pixel',
      fileName: 'photo.jpg',
      category: FileCategory.photos,
      receivedBytes: 50,
      totalBytes: 100,
      speedBytesPerSecond: 1024 * 1024,
      incoming: true,
      startedAt: now,
      updatedAt: now,
      status: TransferRecordStatus.active,
    );
    await tester.pumpWidget(
      _app(
        Padding(
          padding: const EdgeInsets.all(16),
          child: TransferRecordTile(record: record),
        ),
      ),
    );
    expect(find.text('photo.jpg'), findsOneWidget);
    expect(find.textContaining('Pixel'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
  });

  testWidgets('CleanupCandidatesDialog показывает подтверждённые файлы', (
    tester,
  ) async {
    final plan = CleanupPlan(
      generatedAt: DateTime.utc(2026, 12, 21),
      olderThanDays: 60,
      candidates: <CleanupCandidate>[
        CleanupCandidate(
          indexId: 1,
          relativePath: 'photos/2024/01/old.jpg',
          absolutePath: '/storage/old.jpg',
          category: FileCategory.photos,
          size: 2048,
          modifiedAt: DateTime.utc(2024, 1, 1),
          sha256: 'abc',
          verifiedOnPc: true,
        ),
      ],
      skippedUnverified: 2,
      remoteChecked: true,
      note: 'ok',
    );
    await tester.pumpWidget(_app(CleanupCandidatesDialog(plan: plan)));
    expect(find.textContaining('Файлы к удалению'), findsOneWidget);
    expect(find.text('old.jpg'), findsOneWidget);
  });
}
