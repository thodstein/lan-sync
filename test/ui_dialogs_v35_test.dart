import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/models/enums.dart';
import 'package:lan_sync/core/models/file_models.dart';
import 'package:lan_sync/ui/chat/call_screen.dart';
import 'package:lan_sync/ui/dashboard/device_control_dialog.dart';
import 'package:lan_sync/ui/dashboard/photo_backup_dialog.dart';
import 'package:lan_sync/ui/dashboard/quick_share_dialog.dart';
import 'package:lan_sync/ui/dashboard/remote_browser_dialog.dart';
import 'package:lan_sync/ui/dashboard/share_links_dialog.dart';
import 'package:lan_sync/ui/dashboard/transfer_center_dialog.dart';
import 'package:lan_sync/ui/dashboard/transfer_details_dialog.dart';
import 'package:lan_sync/ui/devices/devices_hub_dialog.dart';
import 'package:lan_sync/ui/l10n_ui.dart';
import 'package:lan_sync/ui/settings/automation_rules_section.dart';
import 'package:lan_sync/ui/settings/backup_schedule_section.dart';
import 'package:lan_sync/ui/settings/reliability_sections.dart';
import 'package:lan_sync/ui/settings/trash_dialog.dart';
import 'package:lan_sync/ui/settings/update_section.dart';
import 'package:lan_sync/ui/vault_ui/vault_extras_tabs.dart';

import 'helpers/test_services.dart';

TransferRecord _record({
  String id = 't1',
  TransferRecordStatus status = TransferRecordStatus.active,
  bool paused = false,
  bool incoming = true,
  String localPath = '',
}) {
  final now = DateTime.utc(2026, 12, 26, 12);
  return TransferRecord(
    id: id,
    peerName: 'Pixel',
    peerId: 'peer-1',
    fileName: 'photo.jpg',
    category: FileCategory.photos,
    receivedBytes: 50,
    totalBytes: 100,
    speedBytesPerSecond: 1024 * 1024,
    incoming: incoming,
    startedAt: now,
    updatedAt: now,
    status: status,
    paused: paused,
    localPath: localPath,
    sha256: 'abc',
  );
}

Future<void> _pumpBody(
  WidgetTester tester,
  TestServices test,
  Widget child, {
  double width = 411,
  double height = 915,
  String language = 'ru',
  bool scroll = false,
}) async {
  tester.view.physicalSize = Size(width * 2.625, height * 2.625);
  tester.view.devicePixelRatio = 2.625;
  final content = scroll
      ? SingleChildScrollView(padding: const EdgeInsets.all(12), child: child)
      : child;
  await tester.pumpWidget(
    testApp(
      test,
      Scaffold(body: SafeArea(child: content)),
      languageCode: language,
    ),
  );
  await tester.pump(const Duration(milliseconds: 250));
  await tester.pump(const Duration(milliseconds: 250));
  expect(tester.takeException(), isNull, reason: child.runtimeType.toString());
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  testWidgets('диалоги и секции настроек рендерятся на узком экране', (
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
      final s = test.services;
      final widgets = <(Widget, bool)>[
        (
          TransferCenterDialog(
            records: <TransferRecord>[
              _record(),
              _record(id: 't2', status: TransferRecordStatus.completed),
              _record(id: 't3', status: TransferRecordStatus.failed),
              _record(id: 't4', status: TransferRecordStatus.cancelled),
            ],
          ),
          false,
        ),
        (
          TransferDetailsDialog(record: _record(localPath: '/tmp/photo.jpg')),
          false,
        ),
        (QuickShareDialog(service: s.quickShare), false),
        (PhotoBackupDialog(service: s.photoBackup), false),
        (const RemoteBrowserDialog(), false),
        (const DeviceControlDialog(), false),
        (const DevicesHubDialog(), false),
        (const ShareLinksDialog(), false),
        (const UpdateSection(), true),
        (const AutoUpdateIconButton(), false),
        (const AutoUpdateRailButton(extended: true), false),
        (const AutoUpdateRailButton(extended: false), false),
        (const UpdateBanner(), false),
        (const RelayAccessSection(), true),
        (const ReliabilitySection(), true),
        (const BackupScheduleSection(), true),
        (const AutomationRulesSection(), true),
        (const TrashDialog(), false),
        (const VaultBridgeDialog(), false),
        (const PasskeysTab(), false),
        (const VaultNotesTab(), false),
        (CallHistoryDialog(service: s.voiceCall), false),
      ];
      for (final (widget, scroll) in widgets) {
        await _pumpBody(tester, test, widget, scroll: scroll);
      }
    } finally {
      await disposeTestServices(tester, test);
    }
  });
}
