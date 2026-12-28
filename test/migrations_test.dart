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

  test('РјРёРіСЂР°С†РёСЏ v1 в†’ v10: РІСЃРµ С‚Р°Р±Р»РёС†С‹, РєРѕР»РѕРЅРєРё Рё РёРЅРґРµРєСЃС‹ СЃРѕР·РґР°СЋС‚СЃСЏ, СЃРёРґС‹ РЅР° РјРµСЃС‚Рµ', () async {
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
      expect(await _userVersion(db), 11);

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
      expect(
        await _columns(db, 'chat_messages'),
        containsAll(<String>[
          'thread_root_id',
          'deleted_at',
          'deleted_by',
          'waveform_json',
          'media_mime',
        ]),
      );
      expect(
        await _columns(db, 'paired_devices'),
        containsAll(<String>[
          'last_sync_at',
          'x25519_public_key',
          'role',
          'group_label',
          'key_id',
          'network_policy',
          'revoked_at',
          'last_seen_at',
          'last_route',
        ]),
      );
      expect(
        await _columns(db, 'transfer_history'),
        containsAll(<String>[
          'id',
          'peer_id',
          'status',
          'updated_at',
          'remote_relative_path',
          'route',
        ]),
      );
      expect(
        tables,
        containsAll(<String>[
          'chat_message_histories',
          'chat_group_key_envelopes',
        ]),
      );

      // РЎРёРґС‹: 6 РєР°С‚РµРіРѕСЂРёР№ РїСЂР°РІРёР» Рё ignore-РїР°С‚С‚РµСЂРЅС‹ РїРѕ СѓРјРѕР»С‡Р°РЅРёСЋ.
      final rules = await db.getRules();
      expect(rules.length, 6);
      expect(await db.getIgnorePatterns(), isNotEmpty);

      // РќРѕРІС‹Рµ РѕРїРµСЂР°С†РёРё СЂР°Р±РѕС‚Р°СЋС‚ РїРѕСЃР»Рµ РјРёРіСЂР°С†РёРё.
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
  });

  test(
    'РјРёРіСЂР°С†РёСЏ v5 в†’ v10: edited_at, last_sync_at Рё transfer_history',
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
        expect(await _userVersion(db), 11);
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

  test('РјРёРіСЂР°С†РёСЏ v6 в†’ v10 СЃРѕС…СЂР°РЅСЏРµС‚ РґР°РЅРЅС‹Рµ Рё РґРѕР±Р°РІР»СЏРµС‚ РёСЃС‚РѕСЂРёСЋ РїРµСЂРµРґР°С‡', () async {
    final db = _openLegacy(<String>[
      ..._baseLegacyTables,
      _legacyPairedDevices,
      "INSERT INTO paired_devices (name, platform, public_key, last_ip, port, paired_at) VALUES ('Phone', 'android', 'pk', '192.168.1.5', 48720, 1700000000)",
      'PRAGMA user_version = 6;',
    ]);
    try {
      expect(await _userVersion(db), 11);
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

      // РќРѕРІС‹Рµ РѕРїРµСЂР°С†РёРё РёСЃС‚РѕСЂРёРё РїРµСЂРµРґР°С‡ РґРѕСЃС‚СѓРїРЅС‹ СЃСЂР°Р·Сѓ РїРѕСЃР»Рµ РјРёРіСЂР°С†РёРё.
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
  });

  test('РјРёРіСЂР°С†РёСЏ v7 в†’ v10 РґРѕР±Р°РІР»СЏРµС‚ remote_relative_path, РёРЅРґРµРєСЃС‹ Рё СЃРѕС…СЂР°РЅСЏРµС‚ РёСЃС‚РѕСЂРёСЋ', () async {
    final db = _openLegacy(<String>[
      ..._baseLegacyTables,
      _legacyPairedDevices,
      _legacyTransferHistoryV7,
      "INSERT INTO transfer_history (id, peer_name, file_name, status, started_at, updated_at) VALUES ('legacy-v7', 'Phone', 'report.pdf', 'failed', 1700000000, 1700000000)",
      'PRAGMA user_version = 7;',
    ]);
    try {
      expect(await _userVersion(db), 11);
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

      // РўРѕС‡РµС‡РЅС‹Р№ РїСѓС‚СЊ СЃРѕС…СЂР°РЅСЏРµС‚СЃСЏ Рё С‡РёС‚Р°РµС‚СЃСЏ РїРѕСЃР»Рµ РјРёРіСЂР°С†РёРё.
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

  test(
    'миграция v10 → v11: мультиустройство, Chat 3.0 и групповые ключи',
    () async {
      const legacyPairedV10 = '''
CREATE TABLE paired_devices (
  id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
  name TEXT NOT NULL,
  platform TEXT NOT NULL,
  public_key TEXT NOT NULL,
  last_ip TEXT NOT NULL DEFAULT '',
  port INTEGER NOT NULL DEFAULT 48720,
  paired_at INTEGER NOT NULL,
  last_sync_at INTEGER
)''';
      const legacyChatV10 = '''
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
  group_id TEXT NOT NULL DEFAULT '',
  edited_at INTEGER,
  is_pinned INTEGER NOT NULL DEFAULT 0,
  pinned_at INTEGER
)''';
      const legacyTransferV10 = '''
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
  remote_relative_path TEXT NOT NULL DEFAULT '',
  started_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
)''';
      final db = _openLegacy(<String>[
        ..._baseLegacyTables,
        legacyPairedV10,
        legacyChatV10,
        legacyTransferV10,
        "INSERT INTO paired_devices (name, platform, public_key, last_ip, port, paired_at) VALUES ('Phone', 'android', 'cGtwa2twa2twa2twa2twa2twa2twa2twa2twa2twa2s=', '192.168.1.5', 48720, 1700000000)",
        "INSERT INTO chat_messages (id, body, sent_at) VALUES ('legacy-chat', 'hello v10', 1700000000)",
        "INSERT INTO transfer_history (id, peer_name, file_name, status, started_at, updated_at) VALUES ('legacy-tr', 'Phone', 'a.bin', 'completed', 1700000000, 1700000000)",
        'PRAGMA user_version = 10;',
      ]);
      try {
        expect(await _userVersion(db), 11);
        expect(
          await _columns(db, 'paired_devices'),
          containsAll(<String>[
            'x25519_public_key',
            'role',
            'group_label',
            'key_id',
            'network_policy',
            'revoked_at',
            'last_seen_at',
            'last_route',
          ]),
        );
        expect(
          await _columns(db, 'chat_messages'),
          containsAll(<String>[
            'thread_root_id',
            'deleted_at',
            'deleted_by',
            'waveform_json',
            'media_mime',
          ]),
        );
        expect(await _columns(db, 'transfer_history'), contains('route'));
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
            'chat_message_histories',
            'chat_group_key_envelopes',
          ]),
        );
        final paired = (await db.getPairedDevices()).single;
        expect(paired.name, 'Phone');
        expect(paired.role, 'trusted');
        expect(paired.networkPolicy, 'auto');
        expect((await db.getChatMessage('legacy-chat'))!.body, 'hello v10');
        expect((await db.getTransferHistory()).single.id, 'legacy-tr');

        await db.setPairedDeviceRevoked(paired.id, DateTime.utc(2026, 12, 29));
        expect((await db.getPairedDevices()).single.revokedAt, isNotNull);
        await db.addChatMessageHistory(
          ChatMessageHistoriesCompanion.insert(
            messageId: 'legacy-chat',
            action: 'edit',
            timestamp: DateTime.utc(2026, 12, 29),
          ),
        );
        expect(await db.getChatMessageHistory('legacy-chat'), hasLength(1));
        expect(await db.nextChatGroupKeyEpoch('g1'), 1);
      } finally {
        await db.close();
      }
    },
  );
}
