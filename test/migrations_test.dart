import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/database/app_database.dart';

const String _legacyAppSettingsV5 = '''
CREATE TABLE app_settings (
  id INTEGER NOT NULL DEFAULT 1,
  battery_threshold INTEGER NOT NULL DEFAULT 20,
  sync_video_only_while_charging INTEGER NOT NULL DEFAULT 0,
  disk_space_threshold_mb INTEGER NOT NULL DEFAULT 2048,
  bandwidth_limit_mb_per_sec INTEGER NOT NULL DEFAULT 0,
  trash_retention_days INTEGER NOT NULL DEFAULT 14,
  clipboard_auto_clear_seconds INTEGER NOT NULL DEFAULT 30,
  parallel_transfers INTEGER NOT NULL DEFAULT 2,
  PRIMARY KEY (id)
)''';

const String _legacySyncRules = '''
CREATE TABLE sync_rules (
  id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
  category TEXT NOT NULL,
  source_path TEXT NOT NULL DEFAULT '',
  target_subpath TEXT NOT NULL DEFAULT '',
  direction TEXT NOT NULL DEFAULT 'bidirectional',
  enabled INTEGER NOT NULL DEFAULT 1,
  sync_deletions INTEGER NOT NULL DEFAULT 0
)''';

const String _legacyIgnorePatterns = '''
CREATE TABLE ignore_patterns (
  id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
  pattern TEXT NOT NULL UNIQUE,
  is_default INTEGER NOT NULL DEFAULT 0,
  enabled INTEGER NOT NULL DEFAULT 1
)''';

const List<String> _baseLegacyTables = <String>[
  _legacyAppSettingsV5,
  _legacySyncRules,
  _legacyIgnorePatterns,
];

const String _legacyTransferHistoryV7 = '''
CREATE TABLE transfer_history (
  id TEXT NOT NULL PRIMARY KEY,
  peer_id TEXT NOT NULL DEFAULT '',
  peer_name TEXT NOT NULL DEFAULT '',
  file_name TEXT NOT NULL DEFAULT '',
  category TEXT NOT NULL DEFAULT 'documents',
  received_bytes INTEGER NOT NULL DEFAULT 0,
  total_bytes INTEGER NOT NULL DEFAULT 0,
  incoming INTEGER NOT NULL DEFAULT 0,
  status TEXT NOT NULL DEFAULT 'failed',
  error TEXT,
  sha256 TEXT NOT NULL DEFAULT '',
  local_path TEXT NOT NULL DEFAULT '',
  started_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
)''';

const String _legacyPairedDevices = '''
CREATE TABLE paired_devices (
  id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
  name TEXT NOT NULL,
  platform TEXT NOT NULL,
  public_key TEXT NOT NULL,
  last_ip TEXT NOT NULL DEFAULT '',
  port INTEGER NOT NULL DEFAULT 48720,
  paired_at INTEGER NOT NULL
)''';

AppDatabase _openLegacy(List<String> statements) {
  return AppDatabase(
    NativeDatabase.memory(
      setup: (raw) {
        for (final sql in statements) {
          raw.execute(sql);
        }
      },
    ),
  );
}

Future<Set<String>> _columns(AppDatabase db, String table) async {
  final rows = await db.customSelect('PRAGMA table_info("$table")').get();
  return rows.map((row) => '${row.data['name']}').toSet();
}

Future<int> _userVersion(AppDatabase db) async {
  final rows = await db.customSelect('PRAGMA user_version').get();
  return (rows.single.data.values.first as num).toInt();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'миграция v1 → v9: все таблицы, колонки и индексы создаются, сиды на месте',
    () async {
      final db = _openLegacy(<String>[
        '''
CREATE TABLE app_settings (
  id INTEGER NOT NULL DEFAULT 1,
  battery_threshold INTEGER NOT NULL DEFAULT 20,
  sync_video_only_while_charging INTEGER NOT NULL DEFAULT 0,
  disk_space_threshold_mb INTEGER NOT NULL DEFAULT 2048,
  bandwidth_limit_mb_per_sec INTEGER NOT NULL DEFAULT 0,
  trash_retention_days INTEGER NOT NULL DEFAULT 14,
  clipboard_auto_clear_seconds INTEGER NOT NULL DEFAULT 30,
  PRIMARY KEY (id)
)''',
        '''
CREATE TABLE password_entries (
  id TEXT NOT NULL PRIMARY KEY,
  title TEXT NOT NULL DEFAULT '',
  username TEXT NOT NULL DEFAULT '',
  encrypted_password TEXT NOT NULL DEFAULT '',
  url TEXT NOT NULL DEFAULT '',
  notes TEXT NOT NULL DEFAULT '',
  updated_at INTEGER NOT NULL,
  is_deleted INTEGER NOT NULL DEFAULT 0
)''',
        '''
CREATE TABLE contact_records (
  id TEXT NOT NULL PRIMARY KEY,
  display_name TEXT NOT NULL DEFAULT '',
  first_name TEXT,
  last_name TEXT,
  phones_json TEXT NOT NULL DEFAULT '[]',
  emails_json TEXT NOT NULL DEFAULT '[]',
  company TEXT,
  notes TEXT,
  updated_at INTEGER NOT NULL,
  is_deleted INTEGER NOT NULL DEFAULT 0
)''',
        _legacyPairedDevices,
        _legacySyncRules,
        _legacyIgnorePatterns,
        'PRAGMA user_version = 1;',
      ]);
      try {
        final settings = await db.getSettings();
        expect(settings.batteryThreshold, 20);
        expect(await _userVersion(db), 9);

        final tables =
            (await db
                    .customSelect(
                      "SELECT name FROM sqlite_master WHERE type='table'",
                    )
                    .get())
                .map((row) => '${row.data['name']}')
                .toSet();
        expect(
          tables,
          containsAll(<String>[
            'totp_entries',
            'password_histories',
            'passkey_entries',
            'vault_notes',
            'vault_note_attachments',
            'remote_queue_entries',
            'notification_entries',
            'transfer_history',
            'chat_messages',
          ]),
        );

        expect(
          await _columns(db, 'password_entries'),
          containsAll(<String>['category', 'tags', 'is_favorite']),
        );
        expect(
          await _columns(db, 'contact_records'),
          containsAll(<String>[
            'address',
            'birthday',
            'website',
            'groups_json',
            'photo_base64',
          ]),
        );
        expect(
          await _columns(db, 'app_settings'),
          contains('parallel_transfers'),
        );
        expect(await _columns(db, 'chat_messages'), contains('edited_at'));
        expect(await _columns(db, 'paired_devices'), contains('last_sync_at'));
        expect(
          await _columns(db, 'transfer_history'),
          containsAll(<String>[
            'id',
            'peer_id',
            'status',
            'updated_at',
            'remote_relative_path',
          ]),
        );

        // Сиды: 6 категорий правил и ignore-паттерны по умолчанию.
        final rules = await db.getRules();
        expect(rules.length, 6);
        expect(await db.getIgnorePatterns(), isNotEmpty);

        // Новые операции работают после миграции.
        await db.upsertPairedDevice(
          name: 'OldPhone',
          platform: 'android',
          publicKey: 'legacy-key',
          lastIp: '127.0.0.1',
          port: 48720,
        );
        final paired = (await db.getPairedDevices()).single;
        expect(paired.lastSyncAt, isNull);
        await db.renamePairedDevice(paired.id, 'NewPhone');
        final syncedAt = DateTime.utc(2026, 12, 23, 1, 2, 3);
        await db.setPairedDeviceLastSync(paired.id, syncedAt);
        final renamed = (await db.getPairedDevices()).single;
        expect(renamed.name, 'NewPhone');
        expect(renamed.lastSyncAt, isNotNull);

        await db.upsertTransferHistory(
          TransferHistoryCompanion.insert(
            id: 'legacy-transfer',
            peerName: const Value('OldPhone'),
            fileName: const Value('doc.pdf'),
            receivedBytes: const Value(10),
            totalBytes: const Value(20),
            status: const Value('completed'),
            startedAt: DateTime.utc(2026, 12, 23),
            updatedAt: DateTime.utc(2026, 12, 23),
          ),
        );
        final history = await db.getTransferHistory();
        expect(history.single.id, 'legacy-transfer');
      } finally {
        await db.close();
      }
    },
  );

  test(
    'миграция v5 → v9: edited_at, last_sync_at и transfer_history',
    () async {
      final db = _openLegacy(<String>[
        ..._baseLegacyTables,
        _legacyPairedDevices,
        '''
CREATE TABLE chat_messages (
  id TEXT NOT NULL PRIMARY KEY,
  peer_id TEXT NOT NULL DEFAULT '',
  sender_name TEXT NOT NULL DEFAULT '',
  body TEXT NOT NULL,
  outgoing INTEGER NOT NULL DEFAULT 0,
  status TEXT NOT NULL DEFAULT 'sent',
  attachment_name TEXT NOT NULL DEFAULT '',
  attachment_path TEXT NOT NULL DEFAULT '',
  attachment_size INTEGER NOT NULL DEFAULT 0,
  sent_at INTEGER NOT NULL,
  reply_to_id TEXT NOT NULL DEFAULT '',
  reply_preview TEXT NOT NULL DEFAULT '',
  reaction TEXT NOT NULL DEFAULT '',
  kind TEXT NOT NULL DEFAULT 'text',
  voice_duration_ms INTEGER NOT NULL DEFAULT 0,
  group_id TEXT NOT NULL DEFAULT ''
)''',
        "INSERT INTO chat_messages (id, body, sent_at) VALUES ('m1', 'hello', 1700000000)",
        'PRAGMA user_version = 5;',
      ]);
      try {
        expect(await _userVersion(db), 9);
        expect(await _columns(db, 'chat_messages'), contains('edited_at'));
        expect(await _columns(db, 'paired_devices'), contains('last_sync_at'));
        final tables =
            (await db
                    .customSelect(
                      "SELECT name FROM sqlite_master WHERE type='table'",
                    )
                    .get())
                .map((row) => '${row.data['name']}')
                .toSet();
        expect(tables, contains('transfer_history'));

        final message = await db.getChatMessage('m1');
        expect(message, isNotNull);
        expect(message!.body, 'hello');
        expect(message.editedAt, isNull);

        final editedAt = DateTime.utc(2026, 12, 23, 10, 30);
        await db.setChatMessageEdited('m1', 'edited', editedAt);
        final edited = await db.getChatMessage('m1');
        expect(edited?.body, 'edited');
        expect(edited?.editedAt, isNotNull);
      } finally {
        await db.close();
      }
    },
  );

  test(
    'миграция v6 → v9 сохраняет данные и добавляет историю передач',
    () async {
      final db = _openLegacy(<String>[
        ..._baseLegacyTables,
        _legacyPairedDevices,
        "INSERT INTO paired_devices (name, platform, public_key, last_ip, port, paired_at) VALUES ('Phone', 'android', 'pk', '192.168.1.5', 48720, 1700000000)",
        'PRAGMA user_version = 6;',
      ]);
      try {
        expect(await _userVersion(db), 9);
        expect(await _columns(db, 'paired_devices'), contains('last_sync_at'));
        final tables =
            (await db
                    .customSelect(
                      "SELECT name FROM sqlite_master WHERE type='table'",
                    )
                    .get())
                .map((row) => '${row.data['name']}')
                .toSet();
        expect(tables, contains('transfer_history'));

        final paired = (await db.getPairedDevices()).single;
        expect(paired.name, 'Phone');
        expect(paired.lastIp, '192.168.1.5');
        expect(paired.lastSyncAt, isNull);

        final lastSync = DateTime.utc(2026, 12, 23, 5, 6, 7);
        await db.setPairedDeviceLastSync(paired.id, lastSync);
        expect((await db.getPairedDevices()).single.lastSyncAt, isNotNull);

        // Новые операции истории передач доступны сразу после миграции.
        await db.upsertTransferHistory(
          TransferHistoryCompanion.insert(
            id: 't1',
            peerName: const Value('Phone'),
            fileName: const Value('a.txt'),
            status: const Value('failed'),
            startedAt: DateTime.utc(2026, 12, 23),
            updatedAt: DateTime.utc(2026, 12, 23),
          ),
        );
        expect((await db.getTransferHistory()).single.status, 'failed');
        expect(await db.clearFinishedTransferHistory(), 1);
        expect(await db.getTransferHistory(), isEmpty);
      } finally {
        await db.close();
      }
    },
  );

  test('миграция v7 → v9 добавляет remote_relative_path, индексы и сохраняет историю', () async {
    final db = _openLegacy(<String>[
      ..._baseLegacyTables,
      _legacyPairedDevices,
      _legacyTransferHistoryV7,
      "INSERT INTO transfer_history (id, peer_name, file_name, status, started_at, updated_at) VALUES ('legacy-v7', 'Phone', 'report.pdf', 'failed', 1700000000, 1700000000)",
      'PRAGMA user_version = 7;',
    ]);
    try {
      expect(await _userVersion(db), 9);
      expect(
        await _columns(db, 'transfer_history'),
        contains('remote_relative_path'),
      );
      final indexes =
          (await db
                  .customSelect(
                    "SELECT name FROM sqlite_master WHERE type='index'",
                  )
                  .get())
              .map((row) => '${row.data['name']}')
              .toSet();
      expect(
        indexes,
        containsAll(<String>[
          'idx_file_index_rel_cat',
          'idx_file_index_state',
          'idx_chat_messages_peer_sent',
          'idx_chat_messages_group_sent',
          'idx_sync_logs_timestamp',
          'idx_transfer_history_updated',
          'idx_transfer_history_status',
        ]),
      );

      final history = await db.getTransferHistory();
      expect(history.single.id, 'legacy-v7');
      expect(history.single.remoteRelativePath, '');

      // Точечный путь сохраняется и читается после миграции.
      await db.upsertTransferHistory(
        TransferHistoryCompanion.insert(
          id: 'retry-v8',
          peerName: const Value('Phone'),
          fileName: const Value('report.pdf'),
          status: const Value('failed'),
          remoteRelativePath: const Value('documents/report.pdf'),
          startedAt: DateTime.utc(2026, 12, 23),
          updatedAt: DateTime.utc(2026, 12, 23),
        ),
      );
      final saved = (await db.getTransferHistory()).firstWhere(
        (row) => row.id == 'retry-v8',
      );
      expect(saved.remoteRelativePath, 'documents/report.pdf');
    } finally {
      await db.close();
    }
  });
}
