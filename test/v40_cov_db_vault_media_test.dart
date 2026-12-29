import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lan_sync/core/crypto/crypto_service.dart';
import 'package:lan_sync/core/crypto/secret_store.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/database/db_encryption.dart';
import 'package:lan_sync/core/utils/clipboard_port.dart';
import 'package:lan_sync/network/transport/secure_connection.dart';
import 'package:lan_sync/sync/media/media_gallery_service.dart';
import 'package:lan_sync/sync/media/media_preview_cache.dart';
import 'package:lan_sync/vault/passwords/password_vault_service.dart';
import 'package:path/path.dart' as p;
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

// ---------------------------------------------------------------------------
// Вспомогательные классы и функции
// ---------------------------------------------------------------------------

class _FakePathProvider extends PathProviderPlatform {
  _FakePathProvider({
    this.supportPath,
    this.cacheFails = false,
    this.tempFails = false,
  });

  final String? supportPath;
  final bool cacheFails;
  final bool tempFails;

  @override
  Future<String?> getApplicationSupportPath() async => supportPath;

  @override
  Future<String?> getApplicationCachePath() async {
    if (cacheFails) {
      throw StateError('нет каталога кэша');
    }
    return supportPath;
  }

  @override
  Future<String?> getTemporaryPath() async {
    if (tempFails) {
      throw StateError('нет временного каталога');
    }
    return supportPath;
  }
}

class _ThrowingSecretStore implements SecretStore {
  @override
  Future<String?> read(String key) async => throw StateError('storage down');

  @override
  Future<void> write(String key, String? value) async =>
      throw StateError('storage down');

  @override
  Future<void> delete(String key) async => throw StateError('storage down');
}

class _FakeVaultConnection implements SecureConnection {
  _FakeVaultConnection(this.handler);

  final Future<Map<String, dynamic>> Function(
    String method,
    Map<String, dynamic> params,
  )
  handler;

  final List<MapEntry<String, Map<String, dynamic>>> calls =
      <MapEntry<String, Map<String, dynamic>>>[];

  List<String> get methods => calls.map((entry) => entry.key).toList();

  @override
  Future<Map<String, dynamic>> request(
    String method, {
    Map<String, dynamic> params = const <String, dynamic>{},
    Duration? timeout,
  }) {
    calls.add(MapEntry<String, Map<String, dynamic>>(method, params));
    return handler(method, params);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _VaultEnv {
  _VaultEnv({
    DateTime? now,
    Future<Directory?> Function()? backupDirectoryProvider,
  }) : db = AppDatabase(NativeDatabase.memory()),
       store = InMemorySecretStore(),
       clipboard = InMemoryClipboardPort(),
       now = now ?? DateTime.utc(2026, 1, 1, 12) {
    crypto = CryptoService(secretStore: store);
    vault = PasswordVaultService(
      db: db,
      crypto: crypto,
      secretStore: store,
      clipboard: clipboard,
      clock: () => this.now,
      recoveryIterations: 1000,
      backupDirectoryProvider: backupDirectoryProvider,
    );
  }

  final AppDatabase db;
  final InMemorySecretStore store;
  final InMemoryClipboardPort clipboard;
  DateTime now;
  late final CryptoService crypto;
  late final PasswordVaultService vault;

  Future<void> dispose() async {
    vault.dispose();
    await db.close();
  }
}

const String _entryAadPrefix = 'lansync-password-v1|';
const String _totpAadPrefix = 'lansync-totp-v1|';

Future<String> _encPassword(
  CryptoService crypto,
  List<int> key,
  String id,
  String plain,
) async {
  final envelope = await crypto.encryptBytes(
    utf8.encode(plain),
    key,
    aad: utf8.encode('$_entryAadPrefix$id'),
  );
  return base64Encode(envelope);
}

Future<String> _encTotp(
  CryptoService crypto,
  List<int> key,
  String id,
  String plain,
) async {
  final envelope = await crypto.encryptBytes(
    utf8.encode(plain),
    key,
    aad: utf8.encode('$_totpAadPrefix$id'),
  );
  return base64Encode(envelope);
}

Future<List<int>> _masterKeyOf(PasswordVaultService vault) async {
  final snapshot = await vault.handleSnapshotRequest(const <String, dynamic>{});
  return base64Decode('${snapshot['masterKey']}');
}

Future<void> _insertRawEntry(
  _VaultEnv env,
  List<int> key, {
  required String id,
  required String title,
  required String password,
  required DateTime updatedAt,
  bool isDeleted = false,
  String username = 'user',
}) async {
  await env.db.upsertPasswordEntry(
    PasswordEntriesCompanion.insert(
      id: id,
      title: Value(title),
      username: Value(username),
      encryptedPassword: Value(
        await _encPassword(env.crypto, key, id, password),
      ),
      updatedAt: updatedAt,
      isDeleted: Value(isDeleted),
    ),
  );
}

Future<void> _insertRawTotp(
  _VaultEnv env,
  List<int> key, {
  required String id,
  required String secret,
  required DateTime updatedAt,
  bool isDeleted = false,
  String issuer = 'Issuer',
  String account = 'account',
}) async {
  await env.db.upsertTotpEntry(
    TotpEntriesCompanion.insert(
      id: id,
      issuer: Value(issuer),
      account: Value(account),
      encryptedSecret: await _encTotp(env.crypto, key, id, secret),
      createdAt: updatedAt,
      updatedAt: updatedAt,
      isDeleted: Value(isDeleted),
    ),
  );
}

Map<String, dynamic> _entryJson({
  required String id,
  required String title,
  required String encryptedPassword,
  required int updatedAtMs,
  String username = 'user',
  bool isDeleted = false,
}) {
  return <String, dynamic>{
    'id': id,
    'title': title,
    'username': username,
    'encryptedPassword': encryptedPassword,
    'url': '',
    'notes': '',
    'category': '',
    'tags': '',
    'isFavorite': false,
    'updatedAt': updatedAtMs,
    'isDeleted': isDeleted,
  };
}

Map<String, dynamic> _totpJson({
  required String id,
  required String encryptedSecret,
  required int createdAtMs,
  required int updatedAtMs,
  bool isDeleted = false,
}) {
  return <String, dynamic>{
    'id': id,
    'issuer': 'Issuer',
    'account': 'account',
    'encryptedSecret': encryptedSecret,
    'algorithm': 'SHA1',
    'digits': 6,
    'period': 30,
    'createdAt': createdAtMs,
    'updatedAt': updatedAtMs,
    'isDeleted': isDeleted,
  };
}

Future<void> _writeFile(String path, List<int> bytes) async {
  final file = File(path);
  await file.parent.create(recursive: true);
  await file.writeAsBytes(bytes, flush: true);
}

List<int> _u32be(int value) => <int>[
  (value >> 24) & 0xFF,
  (value >> 16) & 0xFF,
  (value >> 8) & 0xFF,
  value & 0xFF,
];

Uint8List _pngBytes(int width, int height) {
  return Uint8List.fromList(<int>[
    0x89,
    0x50,
    0x4E,
    0x47,
    0x0D,
    0x0A,
    0x1A,
    0x0A,
    0,
    0,
    0,
    13,
    0x49,
    0x48,
    0x44,
    0x52,
    ..._u32be(width),
    ..._u32be(height),
    8,
    6,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    0x49,
    0x45,
    0x4E,
    0x44,
    0,
    0,
    0,
    0,
  ]);
}

Uint8List _gifBytes(int width, int height) {
  return Uint8List.fromList(<int>[
    0x47,
    0x49,
    0x46,
    0x38,
    0x39,
    0x61,
    width & 0xFF,
    (width >> 8) & 0xFF,
    height & 0xFF,
    (height >> 8) & 0xFF,
  ]);
}

Uint8List _jpegSofBytes() {
  return Uint8List.fromList(<int>[
    0xFF,
    0xD8,
    0x00,
    0xFF,
    0xFF,
    0xC0,
    0x00,
    0x11,
    0x08,
    0x00,
    0x10,
    0x00,
    0x20,
    ...List<int>.filled(10, 0),
  ]);
}

Uint8List _jpegSosBytes() {
  return Uint8List.fromList(<int>[
    0xFF,
    0xD8,
    0xFF,
    0xD8,
    0xFF,
    0x01,
    0xFF,
    0xD0,
    0xFF,
    0xE0,
    0x00,
    0x04,
    0x00,
    0x00,
    0xFF,
    0xDA,
    0x00,
    0x08,
    ...List<int>.filled(6, 0),
  ]);
}

Uint8List _jpegEofBytes() =>
    Uint8List.fromList(<int>[0xFF, 0xD8, 0xFF, 0xFF, 0xFF, 0xFF]);

Uint8List _jpegShortBytes() =>
    Uint8List.fromList(<int>[0xFF, 0xD8, 0xFF, 0xFF, 0xFF, 0xE0]);

Uint8List _jpegBadLenBytes() =>
    Uint8List.fromList(<int>[0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x01, 0x00, 0x00]);

Uint8List _webpVp8xBytes(int width, int height) {
  final w = width - 1;
  final h = height - 1;
  return Uint8List.fromList(<int>[
    0x52,
    0x49,
    0x46,
    0x46,
    0x00,
    0x00,
    0x00,
    0x00,
    0x57,
    0x45,
    0x42,
    0x50,
    0x56,
    0x50,
    0x38,
    0x58,
    0x00,
    0x00,
    0x00,
    0x00,
    0x00,
    0x00,
    0x00,
    0x00,
    w & 0xFF,
    (w >> 8) & 0xFF,
    (w >> 16) & 0xFF,
    h & 0xFF,
    (h >> 8) & 0xFF,
    (h >> 16) & 0xFF,
  ]);
}

Uint8List _bmpBytes(int width, int height) {
  return Uint8List.fromList(<int>[
    0x42,
    0x4D,
    ...List<int>.filled(16, 0),
    width & 0xFF,
    (width >> 8) & 0xFF,
    (width >> 16) & 0xFF,
    (width >> 24) & 0xFF,
    height & 0xFF,
    (height >> 8) & 0xFF,
    (height >> 16) & 0xFF,
    (height >> 24) & 0xFF,
  ]);
}

// ---------------------------------------------------------------------------
// Тесты
// ---------------------------------------------------------------------------

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AppDatabase: схема и открытие', () {
    test('AppDatabaseOpenResult хранит базу и статус шифрования', () async {
      final db = AppDatabase(NativeDatabase.memory());
      try {
        final openResult = AppDatabaseOpenResult(
          db: db,
          encryption: const DbEncryptionStatus(encrypted: false),
        );
        expect(openResult.db, same(db));
        expect(openResult.encryption.encrypted, isFalse);
      } finally {
        await db.close();
      }
    });

    test(
      'openWithEncryption: обычный путь и ошибка хранилища ключей',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'lansync_db_open_',
        );
        final previousProvider = PathProviderPlatform.instance;
        try {
          PathProviderPlatform.instance = _FakePathProvider(
            supportPath: p.join(tempDir.path, 'support'),
          );
          final store = InMemorySecretStore();
          final result = await AppDatabase.openWithEncryption(
            secretStore: store,
          );
          try {
            expect(await result.db.getSettings(), isA<AppSetting>());
            if (result.encryption.encrypted) {
              expect(result.encryption.cipher, isNotNull);
            } else {
              expect(result.encryption.warning, isNotNull);
            }
          } finally {
            await result.db.close();
          }

          // Отдельная папка: при SQLCipher первая БД зашифрована, и fallback
          // без ключа не сможет открыть тот же файл.
          PathProviderPlatform.instance = _FakePathProvider(
            supportPath: p.join(tempDir.path, 'support_broken'),
          );
          final broken = await AppDatabase.openWithEncryption(
            secretStore: _ThrowingSecretStore(),
          );
          try {
            expect(broken.encryption.encrypted, isFalse);
            expect(
              broken.encryption.warning,
              contains('Ошибка подготовки шифрования БД'),
            );
            expect(await broken.db.getSettings(), isA<AppSetting>());
          } finally {
            await broken.db.close();
          }
        } finally {
          PathProviderPlatform.instance = previousProvider;
          try {
            if (await tempDir.exists()) {
              await tempDir.delete(recursive: true);
            }
          } catch (_) {}
        }
      },
    );
  });

  group('AppDatabase: миграция v2 → v11', () {
    test('обновление с v2 добавляет колонки TOTP, чата и контактов', () async {
      final db = AppDatabase(
        NativeDatabase.memory(
          setup: (raw) {
            const statements = <String>[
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
CREATE TABLE sync_rules (
  id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
  category TEXT NOT NULL,
  source_path TEXT NOT NULL DEFAULT '',
  target_subpath TEXT NOT NULL DEFAULT '',
  direction TEXT NOT NULL DEFAULT 'bidirectional',
  enabled INTEGER NOT NULL DEFAULT 1,
  sync_deletions INTEGER NOT NULL DEFAULT 0
)''',
              '''
CREATE TABLE ignore_patterns (
  id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
  pattern TEXT NOT NULL UNIQUE,
  is_default INTEGER NOT NULL DEFAULT 0,
  enabled INTEGER NOT NULL DEFAULT 1
)''',
              '''
CREATE TABLE password_entries (
  id TEXT NOT NULL PRIMARY KEY,
  title TEXT NOT NULL DEFAULT '',
  username TEXT NOT NULL DEFAULT '',
  encrypted_password TEXT NOT NULL DEFAULT '',
  url TEXT NOT NULL DEFAULT '',
  notes TEXT NOT NULL DEFAULT '',
  category TEXT NOT NULL DEFAULT '',
  tags TEXT NOT NULL DEFAULT '',
  is_favorite INTEGER NOT NULL DEFAULT 0,
  updated_at INTEGER NOT NULL,
  is_deleted INTEGER NOT NULL DEFAULT 0
)''',
              '''
CREATE TABLE password_histories (
  id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
  entry_id TEXT NOT NULL,
  encrypted_password TEXT NOT NULL,
  changed_at INTEGER NOT NULL
)''',
              '''
CREATE TABLE totp_entries (
  id TEXT NOT NULL PRIMARY KEY,
  issuer TEXT NOT NULL DEFAULT '',
  account TEXT NOT NULL DEFAULT '',
  encrypted_secret TEXT NOT NULL,
  created_at INTEGER NOT NULL,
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
              '''
CREATE TABLE paired_devices (
  id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
  name TEXT NOT NULL,
  platform TEXT NOT NULL,
  public_key TEXT NOT NULL,
  last_ip TEXT NOT NULL DEFAULT '',
  port INTEGER NOT NULL DEFAULT 48720,
  paired_at INTEGER NOT NULL
)''',
              '''
CREATE TABLE file_index (
  id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
  relative_path TEXT NOT NULL,
  absolute_path TEXT NOT NULL,
  category TEXT NOT NULL,
  size INTEGER NOT NULL DEFAULT 0,
  modified_at INTEGER NOT NULL,
  sha256 TEXT NOT NULL DEFAULT '',
  sync_state TEXT NOT NULL DEFAULT 'pending',
  last_synced_at INTEGER,
  original_relative_path TEXT
)''',
              '''
CREATE TABLE sync_logs (
  id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
  timestamp INTEGER NOT NULL,
  category TEXT NOT NULL,
  file_name TEXT NOT NULL,
  direction TEXT NOT NULL,
  status TEXT NOT NULL,
  message TEXT NOT NULL
)''',
              '''
CREATE TABLE chat_messages (
  id TEXT NOT NULL PRIMARY KEY,
  peer_id TEXT NOT NULL DEFAULT '',
  sender_name TEXT NOT NULL DEFAULT '',
  body TEXT NOT NULL,
  outgoing INTEGER NOT NULL DEFAULT 0,
  sent_at INTEGER NOT NULL
)''',
              "INSERT INTO chat_messages (id, body, sent_at) VALUES ('legacy-v2', 'hi', 1700000000)",
              "INSERT INTO totp_entries (id, encrypted_secret, created_at, updated_at) VALUES ('totp-v2', 'enc', 1700000000, 1700000000)",
              'PRAGMA user_version = 2;',
            ];
            for (final sql in statements) {
              raw.execute(sql);
            }
          },
        ),
      );
      try {
        final versionRows = await db.customSelect('PRAGMA user_version').get();
        expect((versionRows.single.data.values.first as num).toInt(), 12);

        Future<Set<String>> columns(String table) async {
          final rows = await db
              .customSelect('PRAGMA table_info("$table")')
              .get();
          return rows.map((row) => '${row.data['name']}').toSet();
        }

        expect(
          await columns('totp_entries'),
          containsAll(<String>['algorithm', 'digits', 'period']),
        );
        expect(
          await columns('chat_messages'),
          containsAll(<String>[
            'status',
            'attachment_name',
            'attachment_path',
            'attachment_size',
            'reply_to_id',
            'reply_preview',
            'reaction',
            'kind',
            'voice_duration_ms',
            'group_id',
            'edited_at',
            'is_pinned',
            'pinned_at',
            'thread_root_id',
            'deleted_at',
            'deleted_by',
            'waveform_json',
            'media_mime',
          ]),
        );
        expect(
          await columns('contact_records'),
          containsAll(<String>[
            'address',
            'birthday',
            'website',
            'groups_json',
            'photo_base64',
          ]),
        );
        expect(await columns('app_settings'), contains('parallel_transfers'));
        expect(
          await columns('paired_devices'),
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
          await columns('transfer_history'),
          containsAll(<String>['remote_relative_path', 'route']),
        );

        final chat = await db.getChatMessage('legacy-v2');
        expect(chat, isNotNull);
        expect(chat!.body, 'hi');
        expect(chat.kind, 'text');
        expect((await db.getTotpEntries()).single.id, 'totp-v2');
        expect(await db.getSettings(), isA<AppSetting>());
      } finally {
        await db.close();
      }
    });
  });

  group('AppDatabase: непокрытые ветки запросов', () {
    late AppDatabase db;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
    });

    tearDown(() async {
      await db.close();
    });

    test('устройства: существующая запись с пустым keyId', () async {
      final publicKey = base64Encode(List<int>.filled(32, 7));
      await db
          .into(db.pairedDevices)
          .insert(
            PairedDevicesCompanion.insert(
              name: 'Old',
              platform: 'android',
              publicKey: publicKey,
              pairedAt: DateTime.utc(2026, 1, 1),
              keyId: const Value(''),
            ),
          );
      final updated = await db.upsertPairedDevice(
        name: 'New',
        platform: 'android',
        publicKey: publicKey,
      );
      expect(
        updated.keyId,
        CryptoService.deviceIdFromPublicKey(base64Decode(publicKey)),
      );
      expect(updated.name, 'New');
    });

    test(
      'индекс: lastSyncedAt и originalRelativePath при обновлении',
      () async {
        final created = await db.upsertIndexEntry(
          relativePath: 'docs/a.txt',
          absolutePath: '/a.txt',
          category: 'documents',
          size: 1,
          modifiedAt: DateTime.utc(2026, 1, 1),
          sha256: 'h1',
          lastSyncedAt: DateTime.utc(2026, 1, 2),
          originalRelativePath: 'orig/a.txt',
        );
        expect(created.originalRelativePath, 'orig/a.txt');

        final updated = await db.upsertIndexEntry(
          relativePath: 'docs/a.txt',
          absolutePath: '/b.txt',
          category: 'documents',
          size: 2,
          modifiedAt: DateTime.utc(2026, 1, 3),
          sha256: 'h2',
          syncState: 'synced',
          originalRelativePath: 'orig/b.txt',
        );
        expect(updated.absolutePath, '/b.txt');
        expect(updated.lastSyncedAt?.toUtc(), DateTime.utc(2026, 1, 2));
        expect(updated.originalRelativePath, 'orig/b.txt');

        final cleared = await db.upsertIndexEntry(
          relativePath: 'docs/a.txt',
          absolutePath: '/c.txt',
          category: 'documents',
          size: 3,
          modifiedAt: DateTime.utc(2026, 1, 4),
          sha256: 'h3',
          lastSyncedAt: DateTime.utc(2026, 1, 5),
          clearLastSyncedAt: true,
        );
        expect(cleared.lastSyncedAt, isNull);
        expect(cleared.originalRelativePath, 'orig/b.txt');
      },
    );

    test('чат: лимиты, watch с peerId, виды, вложения и беседы', () async {
      final base = DateTime.utc(2026, 2, 1, 10);
      await db.upsertChatMessage(
        ChatMessagesCompanion.insert(
          id: 'm0',
          peerId: const Value('p1'),
          body: 'hello',
          sentAt: base,
          kind: const Value('text'),
        ),
      );
      await db.upsertChatMessage(
        ChatMessagesCompanion.insert(
          id: 'm1',
          peerId: const Value('p1'),
          body: 'second',
          sentAt: base.add(const Duration(minutes: 1)),
          kind: const Value('text'),
          attachmentName: const Value('file.txt'),
        ),
      );
      await db.upsertChatMessage(
        ChatMessagesCompanion.insert(
          id: 'm2',
          peerId: const Value('p2'),
          body: 'third',
          sentAt: base.add(const Duration(minutes: 2)),
          kind: const Value('system'),
          outgoing: const Value(true),
        ),
      );
      await db.upsertChatMessage(
        ChatMessagesCompanion.insert(
          id: 'm3',
          peerId: const Value('p1'),
          body: 'custom',
          sentAt: base.add(const Duration(minutes: 3)),
          kind: const Value('custom'),
          attachmentName: const Value('custom.bin'),
        ),
      );
      await db.upsertChatMessage(
        ChatMessagesCompanion.insert(
          id: 'm4',
          groupId: const Value('g1'),
          body: 'group',
          sentAt: base.add(const Duration(minutes: 4)),
          kind: const Value('text'),
        ),
      );

      final p1Tail = await db.getChatMessages(peerId: 'p1', limit: 2);
      expect(p1Tail.map((row) => row.id).toList(), <String>['m1', 'm3']);

      final watched = await db.watchChatMessages(peerId: 'p1', limit: 1).first;
      expect(watched.map((row) => row.id).toList(), <String>['m3']);

      expect(await db.countChatMessages(kind: 'system'), 1);
      expect(await db.countChatMessages(kind: 'custom'), 1);
      expect(await db.countChatMessages(withAttachmentsOnly: true), 2);

      final customAttachments = await db.getChatAttachments(kind: 'custom');
      expect(customAttachments.totalCount, 1);
      expect(customAttachments.messages.single.id, 'm3');

      final p1Messages = await db.getAllChatMessagesForConversation(
        peerId: 'p1',
      );
      expect(p1Messages.map((row) => row.id).toList(), <String>[
        'm0',
        'm1',
        'm3',
      ]);
      final groupMessages = await db.getAllChatMessagesForConversation(
        groupId: 'g1',
      );
      expect(groupMessages.map((row) => row.id).toList(), <String>['m4']);
      final personalMessages = await db.getAllChatMessagesForConversation();
      expect(personalMessages.any((row) => row.id == 'm4'), isFalse);
    });

    test('уведомления: лимит выборки', () async {
      await db.upsertNotificationEntry(
        NotificationEntriesCompanion.insert(
          id: 'n1',
          postedAt: DateTime.utc(2026, 3, 1, 9),
        ),
      );
      await db.upsertNotificationEntry(
        NotificationEntriesCompanion.insert(
          id: 'n2',
          postedAt: DateTime.utc(2026, 3, 1, 10),
        ),
      );
      final limited = await db.getNotificationEntries(limit: 1);
      expect(limited.single.id, 'n2');
    });
  });

  group('MediaGalleryService: справочники и конструктор', () {
    test('wireName, tryParse, периоды, copyWith и кэш по умолчанию', () async {
      expect(MediaKindX(MediaKind.image).wireName, 'image');
      expect(MediaKindX(MediaKind.video).wireName, 'video');
      expect(MediaKindX(MediaKind.voice).wireName, 'voice');
      expect(MediaKindX.tryParse('image'), MediaKind.image);
      expect(MediaKindX.tryParse(' photo '), MediaKind.image);
      expect(MediaKindX.tryParse('PHOTO_ASSET'), MediaKind.image);
      expect(MediaKindX.tryParse('video'), MediaKind.video);
      expect(MediaKindX.tryParse('Voice'), MediaKind.voice);
      expect(MediaKindX.tryParse('audio'), MediaKind.voice);
      expect(MediaKindX.tryParse('document'), isNull);

      expect(MediaGalleryPeriod.all.days, isNull);
      expect(MediaGalleryPeriod.last7Days.days, 7);
      expect(MediaGalleryPeriod.last30Days.days, 30);
      expect(MediaGalleryPeriod.last90Days.days, 90);

      expect(MediaItemSourceX(MediaItemSource.indexed).wireName, 'index');
      expect(MediaItemSourceX(MediaItemSource.chat).wireName, 'chat');

      const filter = MediaGalleryFilter();
      final copy = filter.copyWith(
        kind: MediaGalleryKindFilter.videos,
        period: MediaGalleryPeriod.last90Days,
        source: MediaGallerySourceFilter.chat,
        search: 'abc',
        limit: 15,
        offset: 30,
      );
      expect(copy.kind, MediaGalleryKindFilter.videos);
      expect(copy.period, MediaGalleryPeriod.last90Days);
      expect(copy.source, MediaGallerySourceFilter.chat);
      expect(copy.search, 'abc');
      expect(copy.limit, 15);
      expect(copy.offset, 30);

      final db = AppDatabase(NativeDatabase.memory());
      try {
        final service = MediaGalleryService(db: db);
        expect(service.cache, isA<MediaPreviewCache>());
      } finally {
        await db.close();
      }
    });
  });

  group('MediaGalleryService: индекс, изображения и MIME', () {
    late Directory tempDir;
    late AppDatabase db;
    late MediaPreviewCache cache;
    late String rootPath;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('lansync_cov_media_');
      rootPath = p.join(tempDir.path, 'root');
      await Directory(rootPath).create(recursive: true);
      db = AppDatabase(NativeDatabase.memory());
      cache = MediaPreviewCache(
        directory: Directory(p.join(tempDir.path, 'cache')),
      );
    });

    tearDown(() async {
      await db.close();
      try {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      } catch (_) {}
    });

    Future<String> addIndexFile({
      required String relativePath,
      required List<int> bytes,
      required DateTime modifiedAt,
      String absolutePath = '',
      String category = 'photos',
    }) async {
      final absolute = p.joinAll(<String>[
        rootPath,
        ...relativePath.split('/'),
      ]);
      if (bytes.isNotEmpty) {
        await _writeFile(absolute, bytes);
      }
      final entry = await db.upsertIndexEntry(
        relativePath: relativePath,
        absolutePath: absolutePath.isEmpty ? absolute : absolutePath,
        category: category,
        size: bytes.length,
        modifiedAt: modifiedAt,
        sha256: 'sha-$relativePath',
      );
      return entry.id.toString();
    }

    test('размеры изображений, MIME и небезопасные absolute-пути', () async {
      final base = DateTime.utc(2026, 5, 1, 10);
      final files = <String, (List<int>, int?, int?)>{
        'Photos/ok.png': (_pngBytes(2, 3), 2, 3),
        'Photos/anim.gif': (_gifBytes(32, 16), 32, 16),
        'Photos/photo.jpg': (_jpegSofBytes(), 32, 16),
        'Photos/sos.jpg': (_jpegSosBytes(), null, null),
        'Photos/eof.jpg': (_jpegEofBytes(), null, null),
        'Photos/short.jpg': (_jpegShortBytes(), null, null),
        'Photos/badlen.jpg': (_jpegBadLenBytes(), null, null),
        'Photos/pic.webp': (_webpVp8xBytes(16, 10), 16, 10),
        'Photos/img.bmp': (_bmpBytes(32, 16), 32, 16),
        'Photos/a.opus': (<int>[1, 2, 3, 4], null, null),
        'Photos/b.flac': (<int>[1, 2, 3, 4], null, null),
        'Photos/c.amr': (<int>[1, 2, 3, 4], null, null),
        'Photos/d.3ga': (<int>[1, 2, 3, 4], null, null),
      };
      var minute = 0;
      for (final entry in files.entries) {
        await addIndexFile(
          relativePath: entry.key,
          bytes: entry.value.$1,
          modifiedAt: base.add(Duration(minutes: minute++)),
        );
      }
      await addIndexFile(
        relativePath: 'Photos/outside.png',
        bytes: const <int>[],
        absolutePath: p.join(tempDir.path, 'outside.png'),
        modifiedAt: base.add(const Duration(minutes: 100)),
      );

      final service = MediaGalleryService(
        db: db,
        cache: cache,
        rootDirectory: rootPath,
        clock: () => DateTime.utc(2026, 6, 1, 12),
      );
      final page = await service.loadItems(
        const MediaGalleryFilter(source: MediaGallerySourceFilter.indexed),
      );
      expect(page.skippedUnsafe, 1);
      final byName = <String, MediaItem>{
        for (final item in page.items) item.name: item,
      };
      expect(byName.length, files.length);
      for (final entry in files.entries) {
        final name = p.posix.basename(entry.key);
        final item = byName[name]!;
        expect(item.width, entry.value.$2, reason: name);
        expect(item.height, entry.value.$3, reason: name);
      }
      expect(byName['a.opus']!.mime, 'audio/opus');
      expect(byName['b.flac']!.mime, 'audio/flac');
      expect(byName['c.amr']!.mime, 'audio/amr');
      expect(byName['d.3ga']!.mime, 'audio/3gpp');

      // Сервис без корневой папки: абсолютный путь разрешается, относительный — нет.
      final noRoot = MediaGalleryService(
        db: db,
        cache: cache,
        clock: () => DateTime.utc(2026, 6, 1, 12),
      );
      final extraPath = p.join(rootPath, 'Photos', 'noroot.png');
      await _writeFile(extraPath, _pngBytes(4, 5));
      await db.upsertIndexEntry(
        relativePath: 'Photos/noroot.png',
        absolutePath: extraPath,
        category: 'photos',
        size: 1,
        modifiedAt: base.add(const Duration(minutes: 120)),
        sha256: 'noroot',
      );
      await db.upsertIndexEntry(
        relativePath: 'Photos/relonly.png',
        absolutePath: 'Photos/relonly.png',
        category: 'photos',
        size: 1,
        modifiedAt: base.add(const Duration(minutes: 121)),
        sha256: 'relonly',
      );
      final noRootPage = await noRoot.loadItems(
        const MediaGalleryFilter(source: MediaGallerySourceFilter.indexed),
      );
      final noRootByName = <String, MediaItem>{
        for (final item in noRootPage.items) item.name: item,
      };
      expect(noRootByName['noroot.png']?.width, 4);
      expect(noRootByName['noroot.png']?.height, 5);
      expect(noRootByName.containsKey('relonly.png'), isFalse);
      expect(noRootPage.skippedUnsafe, greaterThanOrEqualTo(1));
    });

    test('кэш метаданных: строковые и дробные размеры', () async {
      final base = DateTime.utc(2026, 5, 2, 10);
      final bytes = _pngBytes(1, 1);
      final absolute = p.join(rootPath, 'Photos', 'meta.png');
      await _writeFile(absolute, bytes);
      final entry = await db.upsertIndexEntry(
        relativePath: 'Photos/meta.png',
        absolutePath: absolute,
        category: 'photos',
        size: bytes.length,
        modifiedAt: base,
        sha256: 'meta',
      );
      final cacheKey =
          'media-meta|index:${entry.id}|${bytes.length}|${entry.modifiedAt.toUtc().millisecondsSinceEpoch}|v1';
      expect(
        await cache.writeMetadata(cacheKey, <String, dynamic>{
          'width': '640',
          'height': 480.0,
          'mime': 'image/png',
        }),
        isTrue,
      );

      final service = MediaGalleryService(
        db: db,
        cache: cache,
        rootDirectory: rootPath,
        clock: () => DateTime.utc(2026, 6, 1, 12),
      );
      final page = await service.loadItems(
        const MediaGalleryFilter(source: MediaGallerySourceFilter.indexed),
      );
      final item = page.items.single;
      expect(item.width, 640);
      expect(item.height, 480);
      expect(item.mime, 'image/png');
    });
  });

  group('MediaGalleryService: чат, waveform и сортировка', () {
    late Directory tempDir;
    late AppDatabase db;
    late MediaPreviewCache cache;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('lansync_cov_chat_');
      db = AppDatabase(NativeDatabase.memory());
      cache = MediaPreviewCache(
        directory: Directory(p.join(tempDir.path, 'cache')),
      );
    });

    tearDown(() async {
      await db.close();
      try {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      } catch (_) {}
    });

    test(
      'MIME-классификация, fallback имени, waveform и пустые пути',
      () async {
        final base = DateTime.utc(2026, 5, 10, 10);
        final rec1 = p.join(tempDir.path, 'rec1.bin');
        final rec2 = p.join(tempDir.path, 'voice2.ogg');
        final rec3 = p.join(tempDir.path, 'voice3.ogg');
        final rec4 = p.join(tempDir.path, 'voice4.ogg');
        final imgFile = p.join(tempDir.path, 'pic.jpg');
        final vidFile = p.join(tempDir.path, 'clip.mp4');
        final audFile = p.join(tempDir.path, 'sound.ogg');
        final tieA = p.join(tempDir.path, 'tie-a.png');
        final tieB = p.join(tempDir.path, 'tie-b.png');
        for (final path in <String>[
          rec1,
          rec2,
          rec3,
          rec4,
          imgFile,
          vidFile,
          audFile,
          tieA,
          tieB,
        ]) {
          await _writeFile(path, <int>[1, 2, 3]);
        }

        Future<void> addMessage({
          required String id,
          required String kind,
          required String path,
          required DateTime sentAt,
          String attachmentName = '',
          String mediaMime = '',
          String waveformJson = '[]',
          int voiceDurationMs = 0,
        }) {
          return db.upsertChatMessage(
            ChatMessagesCompanion.insert(
              id: id,
              body: '',
              kind: Value(kind),
              attachmentName: Value(attachmentName),
              attachmentPath: Value(path),
              mediaMime: Value(mediaMime),
              waveformJson: Value(waveformJson),
              voiceDurationMs: Value(voiceDurationMs),
              sentAt: sentAt,
            ),
          );
        }

        await addMessage(
          id: 'voice-1',
          kind: 'voice',
          path: rec1,
          sentAt: base,
          waveformJson: '{"a":1}',
          voiceDurationMs: 500,
        );
        await addMessage(
          id: 'voice-2',
          kind: 'voice',
          path: rec2,
          sentAt: base.add(const Duration(minutes: 1)),
          attachmentName: 'voice2.ogg',
          waveformJson: jsonEncode(
            List<double>.generate(70, (i) => i.isEven ? 0.5 : 2.0),
          ),
        );
        await addMessage(
          id: 'voice-3',
          kind: 'voice',
          path: rec3,
          sentAt: base.add(const Duration(minutes: 2)),
          attachmentName: 'voice3.ogg',
          waveformJson: jsonEncode(<dynamic>['0.5', 'bad', 2.0, null]),
        );
        await addMessage(
          id: 'voice-4',
          kind: 'voice',
          path: rec4,
          sentAt: base.add(const Duration(minutes: 3)),
          attachmentName: 'voice4.ogg',
          waveformJson: '{broken',
        );
        await addMessage(
          id: 'text-img',
          kind: 'text',
          path: imgFile,
          sentAt: base.add(const Duration(minutes: 4)),
          mediaMime: 'image/jpeg',
        );
        await addMessage(
          id: 'file-vid',
          kind: 'file',
          path: vidFile,
          sentAt: base.add(const Duration(minutes: 5)),
          attachmentName: 'clip.mp4',
          mediaMime: 'video/mp4',
        );
        await addMessage(
          id: 'file-aud',
          kind: 'file',
          path: audFile,
          sentAt: base.add(const Duration(minutes: 6)),
          attachmentName: 'sound.ogg',
          mediaMime: 'audio/ogg',
        );
        await addMessage(
          id: 'empty-path',
          kind: 'image',
          path: '   ',
          sentAt: base.add(const Duration(minutes: 7)),
          attachmentName: 'empty.png',
        );
        await addMessage(
          id: 'missing-file',
          kind: 'image',
          path: p.join(tempDir.path, 'missing.png'),
          sentAt: base.add(const Duration(minutes: 8)),
          attachmentName: 'missing.png',
        );
        await addMessage(
          id: 'tie-a',
          kind: 'image',
          path: tieA,
          sentAt: base.add(const Duration(minutes: 9)),
          attachmentName: 'tie-a.png',
          mediaMime: 'image/png',
        );
        await addMessage(
          id: 'tie-b',
          kind: 'image',
          path: tieB,
          sentAt: base.add(const Duration(minutes: 9)),
          attachmentName: 'tie-b.png',
          mediaMime: 'image/png',
        );

        final service = MediaGalleryService(
          db: db,
          cache: cache,
          clock: () => DateTime.utc(2026, 6, 1, 12),
        );
        final page = await service.loadItems(
          const MediaGalleryFilter(source: MediaGallerySourceFilter.chat),
        );
        final byName = <String, MediaItem>{
          for (final item in page.items) item.name: item,
        };
        expect(page.skippedMissing, greaterThanOrEqualTo(2));
        expect(byName.containsKey('empty.png'), isFalse);
        expect(byName.containsKey('missing.png'), isFalse);
        expect(byName.keys, contains('rec1.bin'));
        expect(byName['rec1.bin']!.kind, MediaKind.voice);
        expect(byName['rec1.bin']!.durationMs, 500);
        expect(byName['rec1.bin']!.waveform, isEmpty);
        expect(byName['voice2.ogg']!.waveform.length, 64);
        expect(byName['voice2.ogg']!.waveform.first, 0.5);
        expect(byName['voice2.ogg']!.waveform.last, 1.0);
        expect(byName['voice3.ogg']!.waveform, <double>[0.5, 1.0]);
        expect(byName['voice4.ogg']!.waveform, isEmpty);
        expect(byName['pic.jpg']!.kind, MediaKind.image);
        expect(byName['pic.jpg']!.mime, 'image/jpeg');
        expect(byName['clip.mp4']!.kind, MediaKind.video);
        expect(byName['sound.ogg']!.kind, MediaKind.voice);
        expect(
          page.items.indexWhere((item) => item.name == 'tie-b.png'),
          lessThan(page.items.indexWhere((item) => item.name == 'tie-a.png')),
        );

        // Превышение лимита размера для вложений чата.
        final bigPath = p.join(tempDir.path, 'big.bin');
        await _writeFile(bigPath, <int>[1, 2, 3, 4, 5]);
        await addMessage(
          id: 'big-chat',
          kind: 'image',
          path: bigPath,
          sentAt: base.add(const Duration(minutes: 10)),
          attachmentName: 'big.png',
          mediaMime: 'image/png',
        );
        final limited = MediaGalleryService(
          db: db,
          cache: cache,
          maxFileSizeBytes: 4,
          clock: () => DateTime.utc(2026, 6, 1, 12),
        );
        final limitedPage = await limited.loadItems(
          const MediaGalleryFilter(source: MediaGallerySourceFilter.chat),
        );
        expect(limitedPage.skippedOversized, 1);
        expect(
          limitedPage.items.any((item) => item.id == 'chat:big-chat'),
          isFalse,
        );
      },
    );
  });

  group('MediaPreviewCache: ветки LRU/индекса/блобов', () {
    test('fromJson, usageFraction и базовые ветки кэша', () async {
      final parsed = MediaPreviewCacheEntry.fromJson('k', <String, dynamic>{
        'blobSize': '7',
        'lastAccess': '123',
        'metadata': 'not-a-map',
      });
      expect(parsed, isNotNull);
      expect(parsed!.blobSize, 7);
      expect(parsed.lastAccessMs, 123);
      expect(parsed.metadata, isEmpty);

      expect(
        const MediaPreviewCacheStats(
          entries: 1,
          blobs: 1,
          totalBytes: 50,
          maxBytes: 100,
          maxEntries: 5,
        ).usageFraction,
        0.5,
      );
      expect(
        const MediaPreviewCacheStats(
          entries: 0,
          blobs: 0,
          totalBytes: 0,
          maxBytes: 0,
          maxEntries: 0,
        ).usageFraction,
        0,
      );

      final tempDir = await Directory.systemTemp.createTemp('lansync_cov_pc_');
      try {
        // Защищённая запись сама превышает maxEntries = 0.
        final cache = MediaPreviewCache(directory: tempDir, maxEntries: 0);
        expect(cache.directory, isNull);
        expect(
          await cache.writeMetadata('only', <String, dynamic>{'a': 1}),
          isFalse,
        );
        expect(cache.directory, tempDir);
        expect((await cache.stats()).entries, 0);

        // Повреждённый индекс безопасно пересоздаётся.
        final corruptDir = Directory(p.join(tempDir.path, 'corrupt'));
        await corruptDir.create(recursive: true);
        await File(p.join(corruptDir.path, 'index.json'))
            .writeAsString('{not-json', flush: true);
        final corruptCache = MediaPreviewCache(directory: corruptDir);
        expect((await corruptCache.stats()).entries, 0);

        // Ошибка записи индекса: временный файл подчищается.
        final failDir = Directory(p.join(tempDir.path, 'persist_fail'));
        await failDir.create(recursive: true);
        await Directory(p.join(failDir.path, 'index.json')).create();
        final failCache = MediaPreviewCache(directory: failDir);
        expect(
          await failCache.writeMetadata('x', <String, dynamic>{'v': 1}),
          isTrue,
        );
        expect(
          await File(p.join(failDir.path, 'index.json.tmp')).exists(),
          isFalse,
        );

        // evict(): сортировка при равном lastAccess и повторный вызов.
        final evictDir = Directory(p.join(tempDir.path, 'evict'));
        await evictDir.create(recursive: true);
        await File(p.join(evictDir.path, 'index.json')).writeAsString(
          jsonEncode(<String, dynamic>{
            'version': 1,
            'entries': <String, dynamic>{
              'a': <String, dynamic>{
                'blobSize': 0,
                'metadata': <String, dynamic>{'v': 1},
                'lastAccess': 10,
              },
              'b': <String, dynamic>{
                'blobSize': 0,
                'metadata': <String, dynamic>{'v': 2},
                'lastAccess': 10,
              },
            },
          }),
          flush: true,
        );
        final evictCache = MediaPreviewCache(
          directory: evictDir,
          maxEntries: 1,
          maxBytes: 1024 * 1024,
        );
        expect(await evictCache.evict(), 1);
        expect(await evictCache.readMetadata('a'), isNull);
        expect(await evictCache.readMetadata('b'), isNotNull);
        expect(await evictCache.evict(), 0);
      } finally {
        try {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        } catch (_) {}
      }
    });

    test('блобы, метаданные, lookup, blobPath, remove и ошибки', () async {
      final tempDir = await Directory.systemTemp.createTemp('lansync_cov_pc2_');
      try {
        final cache = MediaPreviewCache(
          directory: Directory(p.join(tempDir.path, 'main')),
        );
        final bytes = Uint8List.fromList(<int>[1, 2, 3, 4]);
        expect(await cache.blobPath('missing'), isNull);
        expect(await cache.lookup('missing'), isNull);
        expect(await cache.remove('missing'), isFalse);
        expect(await cache.readBlob('missing'), isNull);

        // Метаданные → блоб → повторная запись блоба (удаление старого файла).
        expect(
          await cache.writeMetadata('meta', <String, dynamic>{'x': 1}),
          isTrue,
        );
        expect(await cache.blobPath('meta'), isNull);
        expect(await cache.writeBlob('blob', bytes), isTrue);
        expect(await cache.writeBlob('blob', bytes), isTrue);
        final blobPath = await cache.blobPath('blob');
        expect(blobPath, isNotNull);
        expect(await cache.readBlob('blob'), bytes);

        // writeMetadata для существующей записи с блобом сохраняет blobSize.
        expect(
          await cache.writeMetadata('blob', <String, dynamic>{'x': 2}),
          isTrue,
        );
        final entry = await cache.lookup('blob');
        expect(entry, isNotNull);
        expect(entry!.hasBlob, isTrue);
        expect(entry.metadata['x'], 2);

        // writeMetadata без блоба обновляет существующую запись.
        expect(
          await cache.writeMetadata('meta', <String, dynamic>{'x': 3}),
          isTrue,
        );
        expect(await cache.lookup('meta'), isNotNull);

        // Блоб пропал с диска: readBlob / readMetadata / lookup.
        expect(await cache.writeBlob('gone-read', bytes), isTrue);
        final goneReadPath = await cache.blobPath('gone-read');
        await File(goneReadPath!).delete();
        expect(await cache.readBlob('gone-read'), isNull);
        expect(await cache.blobPath('gone-read'), isNull);

        expect(await cache.writeBlob('gone-meta', bytes), isTrue);
        final goneMetaPath = await cache.blobPath('gone-meta');
        await File(goneMetaPath!).delete();
        expect(await cache.readMetadata('gone-meta'), isNull);

        expect(await cache.writeBlob('gone-lookup', bytes), isTrue);
        final goneLookupPath = await cache.blobPath('gone-lookup');
        await File(goneLookupPath!).delete();
        expect(await cache.lookup('gone-lookup'), isNull);

        // remove существующих записей.
        expect(await cache.remove('meta'), isTrue);
        expect(await cache.remove('blob'), isTrue);
        expect(await cache.readMetadata('meta'), isNull);

        // Превышение бюджета после добавления блоба к существующим метаданным.
        final small = MediaPreviewCache(
          directory: Directory(p.join(tempDir.path, 'small')),
          maxBytes: 60,
          maxEntryBytes: 100,
        );
        final padding = 'x' * 40;
        expect(
          await small.writeMetadata('comb', <String, dynamic>{'pad': padding}),
          isTrue,
        );
        expect(await small.writeBlob('comb', Uint8List(20)), isFalse);
        expect((await small.readMetadata('comb'))?['pad'], padding);
        expect(await small.blobPath('comb'), isNull);

        // directoryProvider и проброс ошибки через очередь.
        final providerDir = Directory(p.join(tempDir.path, 'provider'));
        final provided = MediaPreviewCache(
          directoryProvider: () async => providerDir,
        );
        expect(provided.directory, isNull);
        expect((await provided.stats()).entries, 0);
        expect(provided.directory, providerDir);

        final broken = MediaPreviewCache(
          directoryProvider: () async => throw StateError('provider fail'),
        );
        await expectLater(broken.stats(), throwsA(isA<StateError>()));

        // Fallback при недоступности path_provider.
        final previousProvider = PathProviderPlatform.instance;
        try {
          PathProviderPlatform.instance = _FakePathProvider(
            cacheFails: true,
            tempFails: true,
          );
          final fallback = MediaPreviewCache();
          expect((await fallback.stats()).entries, 0);
          expect(
            fallback.directory?.path,
            p.join(
              Directory.systemTemp.path,
              'lan_sync',
              'lan_sync_media_preview',
            ),
          );
        } finally {
          PathProviderPlatform.instance = previousProvider;
          final fallbackDir = Directory(
            p.join(
              Directory.systemTemp.path,
              'lan_sync',
              'lan_sync_media_preview',
            ),
          );
          try {
            if (await fallbackDir.exists()) {
              await fallbackDir.delete(recursive: true);
            }
            final parentDir = Directory(
              p.join(Directory.systemTemp.path, 'lan_sync'),
            );
            if (await parentDir.exists() && await parentDir.list().isEmpty) {
              await parentDir.delete();
            }
          } catch (_) {}
        }
      } finally {
        try {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        } catch (_) {}
      }
    });
  });

  group('PasswordVaultService: CSV, поиск, избранное, буфер и экспорт', () {
    test('parseCsv: BOM и последняя строка без перевода строки', () {
      final rows = parseCsv('\uFEFFname,url\r\nNote,"a,b"');
      expect(rows, <List<String>>[
        <String>['name', 'url'],
        <String>['Note', 'a,b'],
      ]);
      expect(parseCsv('only-field'), <List<String>>[
        <String>['only-field'],
      ]);
      expect(parseCsv('a,b\nc,d\n'), <List<String>>[
        <String>['a', 'b'],
        <String>['c', 'd'],
      ]);
      expect(const VaultException('boom').toString(), 'VaultException: boom');
    });

    test('поиск по всем полям, избранное, буфер и экспорт CSV', () async {
      final env = _VaultEnv();
      try {
        await env.vault.createVault();
        final eUser = await env.vault.saveEntry(
          title: 'First',
          username: 'user-token',
          password: 'p1',
        );
        final eUrl = await env.vault.saveEntry(
          title: 'Second',
          username: 'other',
          password: 'p2',
          url: 'https://url-token.example',
        );
        final eNotes = await env.vault.saveEntry(
          title: 'Third',
          username: 'other',
          password: 'p3',
          notes: 'notes-token',
        );
        final eCat = await env.vault.saveEntry(
          title: 'Fourth',
          username: 'other',
          password: 'p4',
          category: 'cat-token',
        );
        final eTags = await env.vault.saveEntry(
          title: 'Fifth',
          username: 'other',
          password: 'p5',
          tags: 'tags-token, Extra',
        );
        expect(
          (await env.vault.searchEntries(query: 'user-token')).single.id,
          eUser.id,
        );
        expect(
          (await env.vault.searchEntries(query: 'url-token')).single.id,
          eUrl.id,
        );
        expect(
          (await env.vault.searchEntries(query: 'notes-token')).single.id,
          eNotes.id,
        );
        expect(
          (await env.vault.searchEntries(query: 'cat-token')).single.id,
          eCat.id,
        );
        expect(
          (await env.vault.searchEntries(query: 'tags-token')).single.id,
          eTags.id,
        );

        await expectLater(
          env.vault.setFavorite('missing', true),
          throwsA(isA<VaultException>()),
        );
        final deleted = await env.vault.saveEntry(
          title: 'Deleted',
          password: 'x',
        );
        await env.vault.deleteEntry(deleted.id);
        await expectLater(
          env.vault.setFavorite(deleted.id, true),
          throwsA(isA<VaultException>()),
        );
        final favorite = await env.vault.setFavorite(eUser.id, true);
        expect(favorite.isFavorite, isTrue);
        final sameFavorite = await env.vault.setFavorite(eUser.id, true);
        expect(sameFavorite.isFavorite, isTrue);

        expect(await env.vault.copyPassword(eUser.id), 30);
        expect(await env.clipboard.read(), 'p1');
        env.vault.cancelClipboardTimer();

        final special = await env.vault.saveEntry(
          title: 'Comma, "Quoted"',
          username: 'u,"x"',
          password: 'pa"ss,1',
          url: 'https://example.test/?a=1,b=2',
          notes: 'line1\nline2',
        );
        final csv = await env.vault.exportCsv();
        expect(csv.split('\r\n').first, 'name,url,username,password,note');
        final parsed = parseCsv(csv);
        expect(parsed.length, 7);
        final specialRow = parsed.firstWhere(
          (row) => row.first == 'Comma, "Quoted"',
        );
        expect(specialRow[1], 'https://example.test/?a=1,b=2');
        expect(specialRow[2], 'u,"x"');
        expect(specialRow[3], 'pa"ss,1');
        expect(specialRow[4], 'line1\nline2');
        expect(specialRow.length, 5);
        expect(parsed.any((row) => row.first == special.title), isTrue);
      } finally {
        await env.dispose();
      }
    });
  });

  group('PasswordVaultService: Recovery Key и разблокировка', () {
    test('проверка, ошибки и успешная разблокировка по фразе', () async {
      final env = _VaultEnv();
      final other = _VaultEnv();
      try {
        expect(await env.vault.verifyRecoveryPhrase('some words'), isFalse);
        await expectLater(
          env.vault.unlockWithRecoveryKey('any phrase'),
          throwsA(isA<VaultException>()),
        );

        final init = await env.vault.createVault();
        final phrase = init.recoveryKey.phrase;
        expect(await env.vault.verifyRecoveryPhrase(phrase), isTrue);
        expect(
          await env.vault.verifyRecoveryPhrase('wrong words only'),
          isFalse,
        );
        await expectLater(
          env.vault.unlockWithRecoveryKey('not a valid recovery phrase'),
          throwsA(isA<VaultException>()),
        );

        final otherInit = await other.vault.createVault();
        await expectLater(
          env.vault.unlockWithRecoveryKey(otherInit.recoveryKey.phrase),
          throwsA(isA<VaultException>()),
        );

        await env.store.delete('vault.master.key.v1');
        final restarted = PasswordVaultService(
          db: env.db,
          crypto: env.crypto,
          secretStore: env.store,
          clipboard: env.clipboard,
          clock: () => env.now,
          recoveryIterations: 1000,
        );
        try {
          expect(await restarted.isInitialized(), isFalse);
          await restarted.unlockWithRecoveryKey(phrase);
          expect(await restarted.isInitialized(), isTrue);
          expect(await restarted.isRecoveryKeyConfirmed(), isTrue);
        } finally {
          restarted.dispose();
        }
      } finally {
        await env.dispose();
        await other.dispose();
      }
    });
  });

  group('PasswordVaultService: TOTP, HIBP, здоровье, passkeys и заметки', () {
    test('TOTP: обновление записи и повреждённый секрет', () async {
      final env = _VaultEnv();
      try {
        await env.vault.createVault();
        final first = await env.vault.saveTotpItem(
          id: 'totp-fixed',
          issuer: 'Bank',
          account: 'user',
          secret: 'JBSWY3DPEHPK3PXP',
        );
        env.now = env.now.add(const Duration(hours: 1));
        final updated = await env.vault.saveTotpItem(
          id: 'totp-fixed',
          issuer: 'Bank 2',
          account: 'user',
          secret: 'GEZDGNBVGY3TQOJQ',
        );
        expect(updated.createdAt.toUtc(), first.createdAt.toUtc());
        expect(
          updated.updatedAt.toUtc().isAfter(first.updatedAt.toUtc()),
          isTrue,
        );
        expect(updated.issuer, 'Bank 2');

        await env.db.upsertTotpEntry(
          TotpEntriesCompanion.insert(
            id: 'broken-totp',
            encryptedSecret: '!!!not-valid!!!',
            createdAt: env.now,
            updatedAt: env.now,
          ),
        );
        final items = await env.vault.listTotpItems();
        expect(items.map((item) => item.id), <String>['totp-fixed']);
        expect(items.single.secret, 'GEZDGNBVGY3TQOJQ');
      } finally {
        await env.dispose();
      }
    });

    test(
      'analyzeHealth: повреждённая запись, сортировка по id и catch',
      () async {
        final env = _VaultEnv();
        try {
          await env.vault.createVault();
          await env.db.upsertPasswordEntry(
            PasswordEntriesCompanion.insert(
              id: 'broken-b',
              title: const Value('Same'),
              encryptedPassword: const Value('!!!'),
              updatedAt: env.now,
            ),
          );
          await env.db.upsertPasswordEntry(
            PasswordEntriesCompanion.insert(
              id: 'broken-a',
              title: const Value('Same'),
              encryptedPassword: const Value('!!!'),
              updatedAt: env.now,
            ),
          );
          final report = await env.vault.analyzeHealth();
          expect(report.hasError, isFalse);
          expect(report.weakEntries, greaterThanOrEqualTo(2));
          final broken = report.issues
              .where((issue) => issue.entryId.startsWith('broken-'))
              .toList();
          expect(broken.map((issue) => issue.entryId).toList(), <String>[
            'broken-a',
            'broken-b',
          ]);
          expect(broken.every((issue) => issue.reason == 'weak'), isTrue);
        } finally {
          await env.dispose();
        }

        final db = AppDatabase(NativeDatabase.memory());
        final store = InMemorySecretStore();
        final vault = PasswordVaultService(
          db: db,
          crypto: CryptoService(secretStore: store),
          secretStore: store,
          clock: () => DateTime.utc(2026, 1, 1, 12),
          recoveryIterations: 1000,
        );
        try {
          await vault.createVault();
          await db.close();
          final report = await vault.analyzeHealth();
          expect(report.hasError, isTrue);
          expect(report.error, isNotNull);
          expect(report.totalEntries, 0);
        } finally {
          vault.dispose();
        }
      },
    );

    test('HIBP: кэш дублей, HTTP-ошибка, таймаут и фоновая ошибка', () async {
      final env = _VaultEnv();
      try {
        await env.vault.createVault();
        await env.vault.saveEntry(title: 'Dup1', password: 'dup-secret');
        await env.vault.saveEntry(title: 'Dup2', password: 'dup-secret');
        await env.vault.saveEntry(title: 'Other', password: 'other-secret');

        final dupHash = crypto.sha1
            .convert(utf8.encode('dup-secret'))
            .toString()
            .toUpperCase();
        final dupSuffix = dupHash.substring(5);
        var requests = 0;
        final mock = MockClient((request) async {
          requests++;
          if (request.url.path.endsWith(dupHash.substring(0, 5))) {
            return http.Response('${dupSuffix.toLowerCase()}:7\r\n', 200);
          }
          return http.Response('AAAA:1\r\n', 200);
        });
        final findings = await env.vault.checkBreachedPasswords(client: mock);
        expect(requests, 2);
        expect(findings.length, 2);
        expect(findings.every((item) => item.count == 7), isTrue);
        expect(findings.map((item) => item.entryId).toSet().length, 2);

        final failing = MockClient(
          (_) async => http.Response('server error', 503),
        );
        await expectLater(
          env.vault.checkBreachedPasswords(client: failing),
          throwsA(isA<VaultException>()),
        );

        final slow = MockClient((_) async {
          throw TimeoutException('slow');
        });
        await expectLater(
          env.vault.checkBreachedPasswords(client: slow),
          throwsA(
            isA<VaultException>().having(
              (error) => error.message,
              'message',
              contains('таймаут'),
            ),
          ),
        );

        await expectLater(
          env.vault.runBackgroundBreachCheck(client: failing),
          throwsA(isA<VaultException>()),
        );
        expect(await env.vault.lastBreachCheckAt(), env.now);
      } finally {
        await env.dispose();
      }
    });

    test('1PUX: ошибка в isolate преобразуется в VaultException', () async {
      final env = _VaultEnv();
      try {
        await env.vault.createVault();
        await expectLater(
          env.vault.import1Pux(Uint8List.fromList(<int>[1, 2, 3, 4])),
          throwsA(isA<VaultException>()),
        );
      } finally {
        await env.dispose();
      }
    });

    test('passkeys: пропуск повреждённых записей и дубли id', () async {
      final env = _VaultEnv();
      try {
        await env.vault.createVault();
        final created = await env.vault.createPasskey(
          rpId: 'example.com',
          rpName: 'Example',
          username: 'alice',
        );
        final master = await _masterKeyOf(env.vault);
        final clear = await env.crypto.decryptBytes(
          base64Decode(created.encryptedPrivateKey),
          master,
          aad: utf8.encode('lansync-passkey-v1|${created.id}'),
        );
        final payload = Map<String, dynamic>.from(
          jsonDecode(utf8.decode(clear)) as Map,
        );
        payload.remove('credentialId');

        final baseItem = <String, dynamic>{
          'id': 'fixed-id',
          'rpId': 'example.com',
          'rpName': 'Example',
          'username': 'alice',
          'userId': 'u1',
          'credentialId': 'cred-1',
          'publicKey': created.publicKey,
          'algorithm': 'ES256',
          'signCount': 1,
          'createdAtMs': 1700000000000,
          'updatedAtMs': 1700000001000,
          'privatePayload': jsonEncode(payload),
        };
        final items = <dynamic>[
          'not-a-map',
          <String, dynamic>{
            ...baseItem,
            'credentialId': 'cred-bad-payload',
            'privatePayload': 'not-json',
          },
          baseItem,
          <String, dynamic>{
            ...baseItem,
            'credentialId': 'cred-2',
            'publicKey': '',
            'privatePayload': payload,
          },
          <String, dynamic>{
            ...baseItem,
            'credentialId': 'cred-mismatch',
            'publicKey': base64UrlEncode(<int>[1, 2, 3, 4]),
          },
          <String, dynamic>{
            ...baseItem,
            'credentialId': 'cred-invalid-pub',
            'publicKey': '!!!not-base64!!!',
          },
        ];

        const passphrase = 'passphrase-12345';
        const iterations = 100000;
        final salt = List<int>.generate(16, (i) => i + 1);
        final key = await env.crypto.derivePassphraseKey(
          passphrase,
          salt: salt,
          iterations: iterations,
        );
        final envelope = await env.crypto.encryptBytes(
          utf8.encode(
            jsonEncode(<String, dynamic>{'version': 1, 'passkeys': items}),
          ),
          key,
          aad: utf8.encode('lansync-passkeys-v1'),
        );
        final nonce = envelope.sublist(0, 12);
        final mac = envelope.sublist(envelope.length - 16);
        final ciphertext = envelope.sublist(12, envelope.length - 16);
        final encoded = jsonEncode(<String, dynamic>{
          'format': 'lsync-passkeys',
          'version': 1,
          'aad': 'lansync-passkeys-v1',
          'kdf': <String, dynamic>{
            'algorithm': 'PBKDF2-HMAC-SHA256',
            'iterations': iterations,
            'salt': base64Encode(salt),
          },
          'cipher': <String, dynamic>{
            'algorithm': 'AES-256-GCM',
            'nonce': base64Encode(nonce),
            'ciphertext': base64Encode(ciphertext),
            'mac': base64Encode(mac),
          },
        });

        final result = await env.vault.importPasskeysEncrypted(
          encoded,
          passphrase: passphrase,
        );
        expect(result.total, 6);
        expect(result.imported, 2);
        expect(result.skipped, 4);
        final passkeys = await env.vault.listPasskeys();
        expect(passkeys.length, 3);
      } finally {
        await env.dispose();
      }
    });

    test('заметка: обновление сохраняет createdAt и избранное', () async {
      final env = _VaultEnv();
      try {
        await env.vault.createVault();
        final note = await env.vault.saveNote(
          title: 'Note',
          content: 'first',
          isFavorite: true,
        );
        env.now = env.now.add(const Duration(hours: 1));
        final updated = await env.vault.saveNote(
          id: note.id,
          title: 'Note 2',
          content: 'second',
        );
        expect(updated.createdAt.toUtc(), note.createdAt.toUtc());
        expect(updated.updatedAt.isAfter(note.updatedAt), isTrue);
        expect(updated.isFavorite, isTrue);
        expect(await env.vault.revealNoteContent(note.id), 'second');
      } finally {
        await env.dispose();
      }
    });
  });

  group('PasswordVaultService: автобэкап и RPC синхронизации', () {
    test('автобэкап: успешная запись, статус из KV и ошибки', () async {
      final tempDir = await Directory.systemTemp.createTemp('lansync_cov_bk_');
      final backupDir = Directory(p.join(tempDir.path, 'Vault'));
      final env = _VaultEnv(backupDirectoryProvider: () async => backupDir);
      try {
        await env.vault.createVault();
        await env.vault.confirmRecoveryKeySaved();
        await env.vault.saveEntry(title: 'Backup', password: 'secret');
        await env.vault.waitForAutoBackup();
        final path = env.vault.lastAutomaticBackupPath;
        expect(path, isNotNull);
        expect(await File(path!).exists(), isTrue);

        await File(path).delete();
        final kvTime = DateTime.utc(2026, 2, 3, 4, 5);
        await env.db.setKv(
          KvKeys.vaultBackupUpdatedAt,
          '${kvTime.millisecondsSinceEpoch}',
        );
        final status = await env.vault.getAutomaticBackupStatus();
        expect(status.exists, isFalse);
        expect(status.updatedAt, kvTime);
        expect(status.directoryPath, backupDir.path);

        await env.db.setKv(KvKeys.vaultBackupUpdatedAt, 'not-a-number');
        final noTime = await env.vault.getAutomaticBackupStatus();
        expect(noTime.updatedAt, isNull);

        final failing = _VaultEnv(
          backupDirectoryProvider: () async => throw StateError('disk fail'),
        );
        try {
          await failing.vault.createVault();
          await failing.vault.waitForAutoBackup();
          expect(await failing.vault.writeAutomaticBackup(), isNull);
          final logs = await failing.db.getLogs();
          expect(
            logs.any(
              (log) => log.message.contains(
                'Не удалось создать автоматическую резервную копию Vault',
              ),
            ),
            isTrue,
          );
          final failStatus = await failing.vault.getAutomaticBackupStatus();
          expect(failStatus.filePath, isNull);
          expect(failStatus.exists, isFalse);
        } finally {
          await failing.dispose();
        }
      } finally {
        await env.dispose();
        try {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        } catch (_) {}
      }
    });

    test('handleSnapshot/handleApply: ошибки валидации и merge', () async {
      final uninitialized = _VaultEnv();
      try {
        expect(
          (await uninitialized.vault.handleSnapshotRequest(
            const <String, dynamic>{},
          ))['initialized'],
          isFalse,
        );
      } finally {
        await uninitialized.dispose();
      }

      final env = _VaultEnv();
      try {
        await env.vault.createVault();
        final t0 = DateTime.utc(2026, 1, 1, 12);
        final t1 = t0.add(const Duration(hours: 1));
        final t2 = t0.add(const Duration(hours: 2));
        env.now = t2;
        final shared = await env.vault.saveEntry(
          title: 'Shared',
          username: 'u1',
          password: 'local-new',
        );
        final localOnly = await env.vault.saveEntry(
          title: 'LocalOnly',
          password: 'local-secret',
        );
        final keyA = await _masterKeyOf(env.vault);
        await env.db.insertPasswordHistory(
          entryId: shared.id,
          encryptedPassword: await _encPassword(
            env.crypto,
            keyA,
            shared.id,
            'old-shared',
          ),
          changedAt: t1,
        );
        final tTie = t0.add(const Duration(minutes: 30));
        await _insertRawTotp(
          env,
          keyA,
          id: 'local-totp',
          secret: 'JBSWY3DPEHPK3PXP',
          updatedAt: t2,
        );
        await _insertRawTotp(
          env,
          keyA,
          id: 'tie-totp',
          secret: 'GEZDGNBVGY3TQOJQ',
          updatedAt: tTie,
          isDeleted: true,
        );

        expect(
          (await env.vault.handleApplyRequest(<String, dynamic>{
            'initialized': false,
          }))['applied'],
          isFalse,
        );
        final missingKey = await env.vault.handleApplyRequest(<String, dynamic>{
          'initialized': true,
        });
        expect(missingKey['applied'], isFalse);
        expect('${missingKey['error']}', contains('мастер-ключ'));
        final badLength = await env.vault.handleApplyRequest(<String, dynamic>{
          'initialized': true,
          'masterKey': base64Encode(List<int>.filled(16, 1)),
        });
        expect(badLength['applied'], isFalse);
        expect('${badLength['error']}', contains('длина'));
        final badBase64 = await env.vault.handleApplyRequest(<String, dynamic>{
          'initialized': true,
          'masterKey': '!!!not-base64!!!',
        });
        expect(badBase64['applied'], isFalse);
        expect('${badBase64['error']}', contains('Некорректный'));

        final snapshotA = await env.vault.handleSnapshotRequest(
          const <String, dynamic>{},
        );
        final randomKey = Uint8List.fromList(
          List<int>.generate(32, (i) => (i * 11 + 5) & 0xFF),
        );
        final invalidSnapshot = await env.vault.handleApplyRequest(
          <String, dynamic>{
            'initialized': true,
            'masterKey': base64Encode(randomKey),
            'entries': snapshotA['entries'],
          },
        );
        expect(invalidSnapshot['applied'], isFalse);
        expect('${invalidSnapshot['error']}', contains('не расшифровываются'));

        final keyB = Uint8List.fromList(
          List<int>.generate(32, (i) => (i * 7 + 3) & 0xFF),
        );
        final incomingEntries = <Map<String, dynamic>>[
          _entryJson(
            id: shared.id,
            title: 'Shared',
            encryptedPassword: await _encPassword(
              env.crypto,
              keyB,
              shared.id,
              'remote-old',
            ),
            updatedAtMs: t1.millisecondsSinceEpoch,
          ),
          _entryJson(
            id: 'remote-only',
            title: 'RemoteOnly',
            encryptedPassword: await _encPassword(
              env.crypto,
              keyB,
              'remote-only',
              'remote-secret',
            ),
            updatedAtMs: t1.millisecondsSinceEpoch,
          ),
        ];
        final incomingTotp = <Map<String, dynamic>>[
          _totpJson(
            id: 'tie-totp',
            encryptedSecret: await _encTotp(
              env.crypto,
              keyB,
              'tie-totp',
              'JBSWY3DPEHPK3PXP',
            ),
            createdAtMs: tTie.millisecondsSinceEpoch,
            updatedAtMs: tTie.millisecondsSinceEpoch,
          ),
          _totpJson(
            id: 'remote-totp',
            encryptedSecret: await _encTotp(
              env.crypto,
              keyB,
              'remote-totp',
              'GEZDGNBVGY3TQOJQ',
            ),
            createdAtMs: t1.millisecondsSinceEpoch,
            updatedAtMs: t1.millisecondsSinceEpoch,
          ),
        ];
        final incomingHistory = <Map<String, dynamic>>[
          <String, dynamic>{
            'entryId': shared.id,
            'encryptedPassword': await _encPassword(
              env.crypto,
              keyB,
              shared.id,
              'remote-hist',
            ),
            'changedAt': t0.millisecondsSinceEpoch,
          },
        ];
        final applied = await env.vault.handleApplyRequest(<String, dynamic>{
          'initialized': true,
          'masterKey': base64Encode(keyB),
          'updatedAt': t2.millisecondsSinceEpoch,
          'entries': incomingEntries,
          'totpEntries': incomingTotp,
          'history': incomingHistory,
        });
        expect(applied['applied'], isTrue);
        expect(applied['count'], 3);
        expect(applied['totpCount'], 2);
        expect(applied['historyCount'], 2);

        expect(await env.vault.revealPassword(shared.id), 'local-new');
        expect(await env.vault.revealPassword(localOnly.id), 'local-secret');
        expect(await env.vault.revealPassword('remote-only'), 'remote-secret');
        final totpItems = await env.vault.listTotpItems();
        expect(totpItems.map((item) => item.id).toSet(), <String>{
          'local-totp',
          'remote-totp',
        });
        final localTotp = totpItems.firstWhere(
          (item) => item.id == 'local-totp',
        );
        expect(localTotp.secret, 'JBSWY3DPEHPK3PXP');
        final allTotp = await env.db.getTotpEntries();
        expect(
          allTotp.firstWhere((row) => row.id == 'tie-totp').isDeleted,
          isTrue,
        );
        final history = await env.vault.revealPasswordHistory(shared.id);
        expect(history.map((item) => item.password).toSet(), <String>{
          'old-shared',
          'remote-hist',
        });
      } finally {
        await env.dispose();
      }
    });

    test(
      'restoreVaultFile: строковые даты, merge и локальный приоритет',
      () async {
        final envA = _VaultEnv();
        final envB = _VaultEnv();
        try {
          final t0 = DateTime.utc(2026, 1, 1, 12);
          envA.now = t0;
          final initA = await envA.vault.createVault();
          final phraseA = initA.recoveryKey.phrase;
          final keyA = await _masterKeyOf(envA.vault);
          final tFile = t0.add(const Duration(minutes: 10));
          final tOld = t0.add(const Duration(minutes: 15));
          final tHist = t0.add(const Duration(minutes: 5));
          final tTie = t0.add(const Duration(hours: 2));
          final tCreated = t0.add(const Duration(minutes: 1));
          await _insertRawEntry(
            envA,
            keyA,
            id: 'file-entry',
            title: 'File Entry',
            password: 'file-secret',
            updatedAt: tFile,
          );
          await _insertRawEntry(
            envA,
            keyA,
            id: 'shared-restore',
            title: 'Shared Restore',
            password: 'from-file',
            updatedAt: tFile,
          );
          await _insertRawEntry(
            envA,
            keyA,
            id: 'tie-del',
            title: 'Tie',
            password: 'tie-file',
            updatedAt: tTie,
          );
          await _insertRawEntry(
            envA,
            keyA,
            id: 'string-date',
            title: 'StringDate',
            password: 'sd',
            updatedAt: tOld,
          );
          await envA.db.insertPasswordHistory(
            entryId: 'shared-restore',
            encryptedPassword: await _encPassword(
              envA.crypto,
              keyA,
              'shared-restore',
              'old-file-shared',
            ),
            changedAt: tHist,
          );
          await envA.db.upsertTotpEntry(
            TotpEntriesCompanion.insert(
              id: 'totp-restore',
              issuer: const Value('Restore'),
              account: const Value('u'),
              encryptedSecret: await _encTotp(
                envA.crypto,
                keyA,
                'totp-restore',
                'JBSWY3DPEHPK3PXP',
              ),
              createdAt: tCreated,
              updatedAt: tCreated,
            ),
          );

          final exported = await envA.vault.exportVaultFile(deviceName: 'A');
          await expectLater(
            envA.vault.restoreVaultFile(exported, 'not a recovery phrase'),
            throwsA(isA<VaultException>()),
          );

          final wrapper = Map<String, dynamic>.from(
            jsonDecode(exported) as Map,
          );
          final recovery = Map<String, dynamic>.from(
            wrapper['recovery'] as Map,
          );
          recovery['iterations'] = '1000';
          wrapper['recovery'] = recovery;
          final entries = (wrapper['entries'] as List)
              .map((item) => Map<String, dynamic>.from(item as Map))
              .toList();
          entries.firstWhere(
            (item) => item['id'] == 'string-date',
          )['updatedAt'] = tOld
              .toIso8601String();
          wrapper['entries'] = entries;
          final totpEntries = (wrapper['totpEntries'] as List)
              .map((item) => Map<String, dynamic>.from(item as Map))
              .toList();
          totpEntries.firstWhere(
            (item) => item['id'] == 'totp-restore',
          )['createdAt'] = tCreated
              .toIso8601String();
          wrapper['totpEntries'] = totpEntries;
          final historyList = (wrapper['history'] as List)
              .map((item) => Map<String, dynamic>.from(item as Map))
              .toList();
          historyList.firstWhere(
            (item) => item['entryId'] == 'shared-restore',
          )['changedAt'] = tHist
              .toIso8601String();
          wrapper['history'] = historyList;
          final mutated = jsonEncode(wrapper);

          envB.now = t0.add(const Duration(hours: 3));
          await envB.vault.createVault();
          final keyB = await _masterKeyOf(envB.vault);
          await _insertRawEntry(
            envB,
            keyB,
            id: 'shared-restore',
            title: 'Shared Restore',
            password: 'local-wins',
            updatedAt: envB.now,
          );
          await _insertRawEntry(
            envB,
            keyB,
            id: 'b-local-only',
            title: 'B Local',
            password: 'b-secret',
            updatedAt: envB.now,
          );
          await _insertRawEntry(
            envB,
            keyB,
            id: 'tie-del',
            title: 'Tie',
            password: 'tie-local',
            updatedAt: tTie,
            isDeleted: true,
          );

          final restored = await envB.vault.restoreVaultFile(
            mutated,
            phraseA,
            merge: true,
          );
          expect(restored.recoveryKeyVerified, isTrue);
          expect(restored.totpRestored, 1);
          expect(restored.restoredEntries, 4);
          expect(restored.totalEntries, 5);

          expect(
            await envB.vault.revealPassword('shared-restore'),
            'local-wins',
          );
          expect(await envB.vault.revealPassword('b-local-only'), 'b-secret');
          expect(await envB.vault.revealPassword('file-entry'), 'file-secret');
          final tie = await envB.db.getPasswordEntry('tie-del');
          expect(tie?.isDeleted, isTrue);
          final stringDate = await envB.db.getPasswordEntry('string-date');
          expect(stringDate?.updatedAt.toUtc(), tOld);
          final totpItems = await envB.vault.listTotpItems();
          final totp = totpItems.firstWhere(
            (item) => item.id == 'totp-restore',
          );
          expect(totp.secret, 'JBSWY3DPEHPK3PXP');
          expect(totp.createdAt.toUtc(), tCreated);
          final historyRows = await envB.db.getPasswordHistory(
            'shared-restore',
          );
          expect(
            historyRows.any((row) => row.changedAt.toUtc() == tHist),
            isTrue,
          );
        } finally {
          await envA.dispose();
          await envB.dispose();
        }
      },
    );

    test(
      'syncWithConnection: отправка, удалённый не инициализирован и local wins',
      () async {
        final envA = _VaultEnv();
        final envB = _VaultEnv();
        try {
          final t0 = DateTime.utc(2026, 1, 1, 12);
          envA.now = t0;
          await envA.vault.createVault();
          final entryA = await envA.vault.saveEntry(
            title: 'Local',
            password: 'local-pwd',
          );
          await envA.vault.saveTotpItem(
            issuer: 'Local',
            account: 'u',
            secret: 'JBSWY3DPEHPK3PXP',
          );

          final sendOnly = _FakeVaultConnection((method, params) async {
            return <String, dynamic>{'applied': true};
          });
          await envA.vault.syncWithConnection(
            sendOnly,
            canSend: true,
            canReceive: false,
          );
          expect(sendOnly.methods, <String>['vault_apply']);
          final sent = sendOnly.calls.single.value;
          expect('${sent['masterKey']}', isNotEmpty);
          expect(sent['entries'], isA<List<dynamic>>());
          expect(sent['totpEntries'], isA<List<dynamic>>());
          expect(sent['history'], isA<List<dynamic>>());

          final remoteEmpty = _FakeVaultConnection((method, params) async {
            if (method == 'vault_snapshot') {
              return <String, dynamic>{'initialized': false};
            }
            return <String, dynamic>{'applied': true};
          });
          await envA.vault.syncWithConnection(
            remoteEmpty,
            canSend: true,
            canReceive: true,
          );
          expect(remoteEmpty.methods, <String>[
            'vault_snapshot',
            'vault_apply',
          ]);

          envB.now = t0;
          await envB.vault.createVault();
          final entryB = await envB.vault.saveEntry(
            title: 'Remote',
            password: 'remote-pwd',
          );
          await envB.vault.saveEntry(
            id: entryB.id,
            title: 'Remote',
            password: 'remote-pwd-2',
          );
          await envB.vault.saveTotpItem(
            issuer: 'Remote',
            account: 'u',
            secret: 'GEZDGNBVGY3TQOJQ',
          );
          final snapshotB = await envB.vault.handleSnapshotRequest(
            const <String, dynamic>{},
          );
          await envA.db.setKv(
            KvKeys.vaultUpdatedAt,
            '${DateTime.utc(2030).millisecondsSinceEpoch}',
          );
          final keyA = await _masterKeyOf(envA.vault);
          final forward = _FakeVaultConnection((method, params) async {
            if (method == 'vault_snapshot') {
              return snapshotB;
            }
            return <String, dynamic>{'applied': true, 'method': method};
          });
          await envA.vault.syncWithConnection(
            forward,
            canSend: true,
            canReceive: true,
          );
          expect(forward.methods, <String>['vault_snapshot', 'vault_apply']);
          expect(
            '${forward.calls.last.value['masterKey']}',
            base64Encode(keyA),
          );
          expect(await envA.vault.revealPassword(entryA.id), 'local-pwd');
          expect(await envA.vault.revealPassword(entryB.id), 'remote-pwd-2');
          final totpItems = await envA.vault.listTotpItems();
          expect(
            totpItems.any(
              (item) =>
                  item.issuer == 'Remote' && item.secret == 'GEZDGNBVGY3TQOJQ',
            ),
            isTrue,
          );
          final history = await envA.vault.revealPasswordHistory(entryB.id);
          expect(history.map((item) => item.password), contains('remote-pwd'));
        } finally {
          await envA.dispose();
          await envB.dispose();
        }
      },
    );

    test(
      'syncWithConnection: одинаковое состояние и история под тем же ключом',
      () async {
        final envA = _VaultEnv();
        final envB = _VaultEnv();
        try {
          final t0 = DateTime.utc(2026, 1, 1, 12);
          envA.now = t0;
          await envA.vault.createVault();
          final entry = await envA.vault.saveEntry(
            title: 'Entry',
            password: 'p1',
          );
          await envA.vault.saveEntry(
            id: entry.id,
            title: 'Entry',
            password: 'p2',
          );
          await envA.vault.saveTotpItem(
            issuer: 'Same',
            account: 'u',
            secret: 'JBSWY3DPEHPK3PXP',
          );
          final snapshotA = await envA.vault.handleSnapshotRequest(
            const <String, dynamic>{},
          );

          envB.now = t0;
          await envB.vault.handleApplyRequest(snapshotA);
          final snapshotB = await envB.vault.handleSnapshotRequest(
            const <String, dynamic>{},
          );
          final conn = _FakeVaultConnection((method, params) async {
            if (method == 'vault_snapshot') {
              return snapshotB;
            }
            return <String, dynamic>{'applied': true};
          });
          await envA.vault.syncWithConnection(
            conn,
            canSend: true,
            canReceive: true,
          );
          expect(conn.methods, <String>['vault_snapshot', 'vault_apply']);
          final history = await envA.vault.revealPasswordHistory(entry.id);
          expect(history.map((item) => item.password), <String>['p1']);
          final totp = await envA.vault.listTotpItems();
          expect(totp.single.secret, 'JBSWY3DPEHPK3PXP');
        } finally {
          await envA.dispose();
          await envB.dispose();
        }
      },
    );

    test(
      'syncWithConnection: remote wins, ничьи deleted и одинаковые даты',
      () async {
        final envA = _VaultEnv();
        final envB = _VaultEnv();
        try {
          final t0 = DateTime.utc(2026, 1, 1, 12);
          envA.now = t0;
          await envA.vault.createVault();
          await envA.db.setKv(KvKeys.vaultUpdatedAt, '1000');
          final shared = await envA.vault.saveEntry(
            title: 'Shared',
            password: 'a-pwd',
          );
          await envA.vault.saveTotpItem(
            id: 'shared-totp',
            issuer: 'A',
            account: 'u',
            secret: 'JBSWY3DPEHPK3PXP',
          );
          await envA.vault.saveTotpItem(
            id: 'tie-totp',
            issuer: 'Tie',
            account: 'u',
            secret: 'JBSWY3DPEHPK3PXP',
          );

          envB.now = t0;
          await envB.vault.createVault();
          final keyB = await _masterKeyOf(envB.vault);
          await _insertRawEntry(
            envB,
            keyB,
            id: shared.id,
            title: 'Shared',
            password: 'b-pwd',
            updatedAt: t0,
            isDeleted: true,
          );
          await _insertRawTotp(
            envB,
            keyB,
            id: 'shared-totp',
            secret: 'GEZDGNBVGY3TQOJQ',
            updatedAt: t0.add(const Duration(hours: 2)),
          );
          await _insertRawTotp(
            envB,
            keyB,
            id: 'tie-totp',
            secret: 'GEZDGNBVGY3TQOJQ',
            updatedAt: t0,
            isDeleted: true,
          );
          await envB.db.setKv(
            KvKeys.vaultUpdatedAt,
            '${DateTime.utc(2035).millisecondsSinceEpoch}',
          );
          final snapshotB = await envB.vault.handleSnapshotRequest(
            const <String, dynamic>{},
          );
          final conn = _FakeVaultConnection((method, params) async {
            if (method == 'vault_snapshot') {
              return snapshotB;
            }
            return <String, dynamic>{'applied': true};
          });
          await envA.vault.syncWithConnection(
            conn,
            canSend: true,
            canReceive: true,
          );
          final row = await envA.db.getPasswordEntry(shared.id);
          expect(row?.isDeleted, isTrue);
          final totpRows = await envA.db.getTotpEntries();
          expect(
            totpRows.firstWhere((r) => r.id == 'tie-totp').isDeleted,
            isTrue,
          );
          expect(
            totpRows.firstWhere((r) => r.id == 'shared-totp').updatedAt.toUtc(),
            t0.add(const Duration(hours: 2)),
          );
          final items = await envA.vault.listTotpItems();
          expect(
            items.firstWhere((item) => item.id == 'shared-totp').secret,
            'GEZDGNBVGY3TQOJQ',
          );
        } finally {
          await envA.dispose();
          await envB.dispose();
        }
      },
    );

    test(
      'syncWithConnection: история с тем же количеством строк и ничья ключей',
      () async {
        final envA = _VaultEnv();
        final envB = _VaultEnv();
        try {
          final t0 = DateTime.utc(2026, 1, 1, 12);
          envA.now = t0;
          await envA.vault.createVault();
          final keyA = await _masterKeyOf(envA.vault);
          envB.now = t0;
          await envB.vault.createVault();
          final keyB = await _masterKeyOf(envB.vault);
          final histTime = t0.add(const Duration(minutes: 15));
          await envA.db.insertPasswordHistory(
            entryId: 'hist-entry',
            encryptedPassword: await _encPassword(
              envA.crypto,
              keyA,
              'hist-entry',
              'same-plain',
            ),
            changedAt: histTime,
          );
          await envB.db.insertPasswordHistory(
            entryId: 'hist-entry',
            encryptedPassword: await _encPassword(
              envB.crypto,
              keyB,
              'hist-entry',
              'same-plain',
            ),
            changedAt: histTime,
          );
          await envA.db.setKv(KvKeys.vaultUpdatedAt, '1000');
          await envB.db.setKv(
            KvKeys.vaultUpdatedAt,
            '${DateTime.utc(2035).millisecondsSinceEpoch}',
          );
          final snapshotB = await envB.vault.handleSnapshotRequest(
            const <String, dynamic>{},
          );
          final conn = _FakeVaultConnection((method, params) async {
            if (method == 'vault_snapshot') {
              return snapshotB;
            }
            return <String, dynamic>{'applied': true};
          });
          await envA.vault.syncWithConnection(
            conn,
            canSend: true,
            canReceive: true,
          );
          final history = await envA.vault.revealPasswordHistory('hist-entry');
          expect(history.map((item) => item.password), <String>['same-plain']);

          // Равные updatedAt: выбор победителя по fingerprint ключа.
          final envC = _VaultEnv();
          final envD = _VaultEnv();
          try {
            envC.now = t0;
            envD.now = t0;
            await envC.vault.createVault();
            await envD.vault.createVault();
            final entryC = await envC.vault.saveEntry(
              title: 'C',
              password: 'c-pwd',
            );
            final entryD = await envD.vault.saveEntry(
              title: 'D',
              password: 'd-pwd',
            );
            await envC.db.setKv(KvKeys.vaultUpdatedAt, '5000000');
            await envD.db.setKv(KvKeys.vaultUpdatedAt, '5000000');
            final snapD = await envD.vault.handleSnapshotRequest(
              const <String, dynamic>{},
            );
            final tieConn = _FakeVaultConnection((method, params) async {
              if (method == 'vault_snapshot') {
                return snapD;
              }
              return <String, dynamic>{'applied': true};
            });
            await envC.vault.syncWithConnection(
              tieConn,
              canSend: true,
              canReceive: true,
            );
            expect(await envC.vault.revealPassword(entryC.id), 'c-pwd');
            expect(await envC.vault.revealPassword(entryD.id), 'd-pwd');
          } finally {
            await envC.dispose();
            await envD.dispose();
          }
        } finally {
          await envA.dispose();
          await envB.dispose();
        }
      },
    );

    test(
      'adoptRemoteSnapshot: успешное подключение и ошибки ключа/снимка',
      () async {
        final remote = _VaultEnv();
        try {
          final t0 = DateTime.utc(2026, 1, 1, 12);
          remote.now = t0;
          await remote.vault.createVault();
          final remoteEntry = await remote.vault.saveEntry(
            title: 'Remote',
            password: 'remote-secret',
          );
          await remote.vault.saveEntry(
            id: remoteEntry.id,
            title: 'Remote',
            password: 'remote-secret-2',
          );
          await remote.vault.saveTotpItem(
            issuer: 'Remote',
            account: 'u',
            secret: 'JBSWY3DPEHPK3PXP',
          );
          final remoteSnapshot = await remote.vault.handleSnapshotRequest(
            const <String, dynamic>{},
          );

          final local = _VaultEnv();
          try {
            await local.db.upsertPasswordEntry(
              PasswordEntriesCompanion.insert(
                id: 'old-local',
                encryptedPassword: const Value('garbage'),
                updatedAt: t0,
              ),
            );
            final conn = _FakeVaultConnection((method, params) async {
              if (method == 'vault_snapshot') {
                return remoteSnapshot;
              }
              return <String, dynamic>{'applied': true};
            });
            await local.vault.syncWithConnection(
              conn,
              canSend: false,
              canReceive: true,
            );
            expect(await local.vault.isInitialized(), isTrue);
            expect(await local.db.getPasswordEntry('old-local'), isNull);
            expect(
              await local.vault.revealPassword(remoteEntry.id),
              'remote-secret-2',
            );
            final totp = await local.vault.listTotpItems();
            expect(totp.single.secret, 'JBSWY3DPEHPK3PXP');
            final history = await local.vault.revealPasswordHistory(
              remoteEntry.id,
            );
            expect(
              history.map((item) => item.password),
              contains('remote-secret'),
            );
            final logs = await local.db.getLogs();
            expect(
              logs.any(
                (log) => log.message.contains('подключено к общему Vault'),
              ),
              isTrue,
            );
          } finally {
            await local.dispose();
          }

          Future<void> expectAdoptError(
            Map<String, dynamic> snapshot,
            String expectedMessage,
          ) async {
            final env = _VaultEnv();
            try {
              final conn = _FakeVaultConnection((method, params) async {
                return snapshot;
              });
              await expectLater(
                env.vault.syncWithConnection(
                  conn,
                  canSend: false,
                  canReceive: true,
                ),
                throwsA(
                  isA<VaultException>().having(
                    (error) => error.message,
                    'message',
                    contains(expectedMessage),
                  ),
                ),
              );
              expect(await env.vault.isInitialized(), isFalse);
            } finally {
              await env.dispose();
            }
          }

          await expectAdoptError(<String, dynamic>{
            'initialized': true,
          }, 'не передал мастер-ключ');
          await expectAdoptError(<String, dynamic>{
            'initialized': true,
            'masterKey': '!!!not-base64!!!',
          }, 'Некорректный мастер-ключ');
          await expectAdoptError(<String, dynamic>{
            'initialized': true,
            'masterKey': base64Encode(List<int>.filled(16, 1)),
          }, 'неверную длину');
          await expectAdoptError(<String, dynamic>{
            'initialized': true,
            'masterKey': base64Encode(List<int>.filled(32, 9)),
            'entries': remoteSnapshot['entries'],
          }, 'не расшифровывается');
        } finally {
          await remote.dispose();
        }
      },
    );

    test('handleSnapshotRequest: updatedAt по записям без KV', () async {
      final env = _VaultEnv();
      try {
        final t0 = DateTime.utc(2026, 2, 2, 8);
        env.now = t0;
        await env.vault.createVault();
        await env.vault.saveEntry(title: 'Entry', password: 'p');
        await env.db.removeKv(KvKeys.vaultUpdatedAt);
        final snapshot = await env.vault.handleSnapshotRequest(
          const <String, dynamic>{},
        );
        expect(snapshot['updatedAt'], t0.millisecondsSinceEpoch);
      } finally {
        await env.dispose();
      }
    });

    test('importEntryShare: строковое число итераций PBKDF2', () async {
      final env = _VaultEnv();
      try {
        await env.vault.createVault();
        final entry = await env.vault.saveEntry(
          title: 'Shared',
          password: 'share-secret',
        );
        final share = await env.vault.exportEntryShare(
          entry.id,
          'share-phrase-123',
        );
        final wrapper = Map<String, dynamic>.from(
          jsonDecode(utf8.decode(base64Decode(share))) as Map,
        );
        wrapper['iterations'] = '100000';
        final mutated = base64Encode(utf8.encode(jsonEncode(wrapper)));
        final imported = await env.vault.importEntryShare(
          mutated,
          'share-phrase-123',
        );
        expect(await env.vault.revealPassword(imported.id), 'share-secret');
      } finally {
        await env.dispose();
      }
    });

    test('autofill: сопоставление host с www и поддоменами', () async {
      final env = _VaultEnv();
      try {
        await env.vault.createVault();
        await env.vault.setAutofillEnabled(true);
        await env.vault.saveEntry(
          title: 'Sub',
          username: 'alice',
          password: 'p1',
          url: 'https://sub.example.com/login',
        );
        await env.vault.saveEntry(
          title: 'Accounts',
          username: 'bob',
          password: 'p2',
          url: 'https://example.com/login',
        );
        await env.vault.saveEntry(
          title: 'Unrelated',
          username: 'carol',
          password: 'p3',
          url: 'https://unrelated.test',
        );
        await env.vault.saveTotpItem(
          issuer: 'www.Example.com',
          account: 'alice',
          secret: 'JBSWY3DPEHPK3PXP',
        );
        await env.vault.saveTotpItem(
          issuer: 'accounts.example.com',
          account: 'bob',
          secret: 'GEZDGNBVGY3TQOJQ',
        );
        await env.vault.saveTotpItem(
          issuer: 'other.test',
          account: 'carol',
          secret: 'JBSWY3DPEHPK3PXP',
        );
        final payload = await env.vault.buildAutofillPayload();
        final byTitle = <String, Map<String, String>>{
          for (final item in payload) item['title']!: item,
        };
        expect(payload.length, 3);
        expect(byTitle['Sub']!.containsKey('totp'), isTrue);
        expect(byTitle['Accounts']!.containsKey('totp'), isTrue);
        expect(byTitle['Unrelated']!.containsKey('totp'), isFalse);
      } finally {
        await env.dispose();
      }
    });
  });
}
