import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/models/enums.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  test(
    'AppDatabase CRUD: настройки, устройства, правила, индекс, журнал',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      try {
        final settings = await db.getSettings();
        expect(settings.batteryThreshold, 20);
        final updated = await db.updateSettings(
          const AppSettingsCompanion(
            batteryThreshold: Value(31),
            bandwidthLimitMbPerSec: Value(4),
            parallelTransfers: Value(3),
          ),
        );
        expect(updated.batteryThreshold, 31);
        expect(updated.bandwidthLimitMbPerSec, 4);
        expect((await db.watchSettings().first).parallelTransfers, 3);

        final device = await db.upsertPairedDevice(
          name: 'Pixel',
          platform: 'android',
          publicKey: 'public-key-1',
          lastIp: '192.168.1.10',
          port: 5000,
        );
        expect(device.name, 'Pixel');
        expect(
          (await db.getPairedDeviceByPublicKey('public-key-1'))?.id,
          device.id,
        );
        await db.updatePairedDeviceAddress(
          id: device.id,
          ip: '192.168.1.11',
          port: 5001,
        );
        await db.renamePairedDevice(device.id, 'Pixel 8');
        await db.renamePairedDevice(device.id, '   ');
        await db.setPairedDeviceLastSync(device.id, DateTime.utc(2026, 12, 26));
        final renamed = await db.getPairedDevices();
        expect(renamed.single.name, 'Pixel 8');
        expect(renamed.single.lastIp, '192.168.1.11');
        expect(await db.watchPairedDevices().first, hasLength(1));
        await db.deletePairedDevice(device.id);
        expect(await db.getPairedDevices(), isEmpty);

        await db.ensureCategoryRule(FileCategory.photos);
        final rule = await db.getRuleForCategory(FileCategory.photos);
        expect(rule, isNotNull);
        await db.setCategoryRule(
          FileCategory.photos,
          direction: SyncDirection.pcToPhone.name,
          enabled: false,
          syncDeletions: true,
          sourcePath: 'src',
          targetSubpath: 'dst',
        );
        final addedId = await db.addRule(
          category: FileCategory.documents,
          sourcePath: 'docs',
          targetSubpath: 'documents',
          direction: SyncDirection.bidirectional.name,
        );
        await db.updateRule(
          addedId,
          const SyncRulesCompanion(enabled: Value(false)),
        );
        expect(await db.getRules(), hasLength(7));
        expect((await db.watchRules().first), hasLength(7));
        await db.deleteRule(addedId);
        await db.clearRules();
        expect(await db.getRules(), isEmpty);

        final now = DateTime.utc(2026, 12, 26, 12);
        final entry = await db.upsertIndexEntry(
          relativePath: 'photos/a.jpg',
          absolutePath: '/root/photos/a.jpg',
          category: 'photos',
          size: 100,
          modifiedAt: now,
          sha256: 'sha-a',
          syncState: SyncFileState.pending.name,
        );
        expect(entry.relativePath, 'photos/a.jpg');
        await db.markIndexSynced(entry.id, syncedAt: now);
        expect(
          (await db.findIndexEntry('photos/a.jpg', 'photos'))?.syncState,
          'synced',
        );
        expect((await db.findActiveBySha('sha-a'))?.id, entry.id);
        expect(await db.findIndexEntriesBySha('sha-a'), hasLength(1));
        await db.renameIndexEntry(
          entry.id,
          relativePath: 'photos/b.jpg',
          absolutePath: '/root/photos/b.jpg',
        );
        await db.setIndexState(entry.id, SyncFileState.pending);
        await db.markIndexDeleted(entry.id);
        expect(await db.getIndexEntriesByCategory('photos'), hasLength(1));
        expect(await db.getAllIndexEntries(), hasLength(1));
        expect(await db.watchIndexEntries().first, hasLength(1));
        final entry2 = await db.upsertIndexEntry(
          relativePath: 'photos/a.jpg',
          absolutePath: '/root/photos/a.jpg',
          category: 'photos',
          size: 200,
          modifiedAt: now,
          sha256: 'sha-a2',
          syncState: SyncFileState.synced.name,
        );
        expect(entry2.size, 200);
        await db.deleteIndexEntry(entry.id);
        await db.clearIndex();
        expect(await db.getAllIndexEntries(), isEmpty);

        await db.addLog(
          category: 'system',
          fileName: 'a.txt',
          direction: 'local',
          status: 'success',
          message: 'ok',
        );
        expect(await db.getLogs(), hasLength(1));
        expect(await db.watchLogs().first, hasLength(1));
        await db.clearLogs();
        expect(await db.getLogs(), isEmpty);

        final network = await db.addTrustedNetwork(
          ssid: 'Home',
          bssid: 'AA:BB',
        );
        expect(await db.isTrustedNetwork(ssid: 'Home', bssid: 'aa:bb'), isTrue);
        expect(await db.isTrustedNetwork(ssid: 'Other', bssid: ''), isFalse);
        await db.watchTrustedNetworks().first;
        await db.removeTrustedNetwork(network.id);
        await db.addTrustedNetwork(ssid: 'Home');
        await db.clearTrustedNetworks();

        await db.addIgnorePattern('*.bak');
        await db.addIgnorePattern('*.bak');
        await db.addIgnorePattern('   ');
        await db.insertIgnorePattern(pattern: '*.bak');
        await db.insertIgnorePattern(pattern: '*.old', enabled: false);
        final patterns = await db.getIgnorePatterns();
        expect(patterns.any((p) => p.pattern == '*.bak'), isTrue);
        await db.setIgnorePatternEnabled(patterns.first.id, false);
        await db.deleteIgnorePattern(patterns.first.id);
        await db.watchIgnorePatterns().first;
        await db.clearIgnorePatterns();

        await db.setKv('k', 'v');
        expect(await db.getKv('k'), 'v');
        expect(await db.getKv('missing', defaultValue: 'd'), 'd');
        expect(await db.watchKv('k').first, 'v');
        await db.removeKv('k');
        expect(await db.getKv('k'), isNull);
      } finally {
        await db.close();
      }
    },
  );

  test(
    'AppDatabase CRUD: Vault-таблицы, контакты, чат и уведомления',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      final now = DateTime.utc(2026, 12, 26, 12);
      try {
        await db.upsertPasswordEntry(
          PasswordEntriesCompanion.insert(
            id: 'p1',
            title: const Value('GitHub'),
            encryptedPassword: const Value('enc'),
            updatedAt: now,
          ),
        );
        expect((await db.getPasswordEntry('p1'))?.title, 'GitHub');
        expect(await db.getPasswordEntries(), hasLength(1));
        await db.insertPasswordHistory(
          entryId: 'p1',
          encryptedPassword: 'old',
          changedAt: now,
        );
        await db.trimPasswordHistory('p1', keep: 0);
        await db.clearPasswordHistories();
        await db.deletePasswordEntryHard('p1');
        await db.upsertPasswordEntries(<PasswordEntriesCompanion>[
          PasswordEntriesCompanion.insert(
            id: 'p2',
            title: const Value('Mail'),
            updatedAt: now,
          ),
        ]);

        await db.upsertContactRecord(
          ContactRecordsCompanion.insert(
            id: 'c1',
            displayName: const Value('Алиса'),
            updatedAt: now,
          ),
        );
        await db.upsertContactRecords(<ContactRecordsCompanion>[
          ContactRecordsCompanion.insert(
            id: 'c2',
            displayName: const Value('Боб'),
            updatedAt: now,
          ),
        ]);
        expect(await db.getContactRecords(), hasLength(2));
        expect(await db.getContactRecords(includeDeleted: true), hasLength(2));
        await db.deleteContactRecordHard('c2');

        await db.upsertTotpEntry(
          TotpEntriesCompanion.insert(
            id: 't1',
            issuer: const Value('GitHub'),
            encryptedSecret: 'enc',
            createdAt: now,
            updatedAt: now,
          ),
        );
        expect(await db.getTotpEntries(), hasLength(1));
        await db.deleteTotpEntry('t1');
        await db.clearTotpEntries();

        await db.upsertPasskeyEntry(
          PasskeyEntriesCompanion.insert(
            id: 'pk1',
            rpId: 'example.com',
            credentialId: 'cred',
            publicKey: 'pub',
            encryptedPrivateKey: 'enc',
            createdAt: now,
            updatedAt: now,
          ),
        );
        expect((await db.getPasskeyEntry('pk1'))?.rpId, 'example.com');
        expect(await db.getPasskeyEntries(), hasLength(1));
        await db.deletePasskeyEntryHard('pk1');
        await db.clearPasskeyEntries();

        await db.upsertVaultNote(
          VaultNotesCompanion.insert(
            id: 'n1',
            title: const Value('Note'),
            encryptedContent: 'enc',
            createdAt: now,
            updatedAt: now,
          ),
        );
        await db.upsertVaultNoteAttachment(
          VaultNoteAttachmentsCompanion.insert(
            id: 'a1',
            noteId: 'n1',
            name: 'file.txt',
            encryptedData: 'enc',
            createdAt: now,
          ),
        );
        expect(await db.getVaultNote('n1'), isNotNull);
        expect(await db.getVaultNotes(), hasLength(1));
        expect(await db.getVaultNoteAttachments('n1'), hasLength(1));
        expect(await db.getAllVaultNoteAttachments(), hasLength(1));
        await db.deleteVaultNoteAttachment('a1');
        await db.deleteVaultNoteHard('n1');
        expect(await db.getVaultNotes(), isEmpty);
        await db.clearVaultNotes();

        await db.upsertChatMessage(
          ChatMessagesCompanion.insert(
            id: 'm1',
            peerId: const Value('peer'),
            senderName: const Value('Peer'),
            body: 'Привет',
            sentAt: now,
          ),
        );
        await db.upsertChatMessage(
          ChatMessagesCompanion.insert(
            id: 'm2',
            peerId: const Value('peer'),
            body: 'Ответ',
            outgoing: const Value(true),
            groupId: const Value('g1'),
            status: const Value('pending'),
            sentAt: now.add(const Duration(seconds: 1)),
          ),
        );
        expect(await db.getChatMessage('m1'), isNotNull);
        expect(await db.getChatMessages(peerId: 'peer'), hasLength(2));
        expect((await db.watchChatMessages().first), hasLength(2));
        await db.setChatMessageStatus('m2', 'read');
        await db.setChatAttachmentPath('m1', '/tmp/a');
        await db.setChatMessageEdited('m1', 'Изменено', now);
        await db.setChatReaction('m1', '👍');
        expect(await db.getChatMessagesForGroup('g1'), hasLength(1));
        await db.deleteGroupChatMessages('g1');
        await db.deleteChatMessage('m1');
        await db.clearChatMessages(peerId: 'peer');
        expect(await db.getChatMessages(), isEmpty);

        await db.upsertNotificationEntry(
          NotificationEntriesCompanion.insert(
            id: 'nt1',
            postedAt: now,
            title: const Value('Title'),
            body: const Value('Body'),
          ),
        );
        await db.upsertNotificationEntry(
          NotificationEntriesCompanion.insert(
            id: 'nt2',
            postedAt: now.add(const Duration(seconds: 1)),
          ),
        );
        expect(await db.getNotificationEntries(), hasLength(2));
        expect(await db.watchNotificationEntries().first, hasLength(2));
        expect(await db.pruneNotificationEntries(keep: 1), 1);
        await db.deleteNotificationEntry('nt2');
        await db.clearNotificationEntries();
      } finally {
        await db.close();
      }
    },
  );

  test('AppDatabase CRUD: история передач и офлайн-очередь', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final now = DateTime.utc(2026, 12, 26, 12);
    try {
      for (var i = 0; i < 4; i++) {
        await db.upsertTransferHistory(
          TransferHistoryCompanion.insert(
            id: 'tr$i',
            fileName: Value('f$i.bin'),
            status: Value(i.isEven ? 'completed' : 'failed'),
            startedAt: now,
            updatedAt: now.add(Duration(minutes: i)),
          ),
        );
      }
      expect(await db.getTransferHistory(), hasLength(4));
      await db.pruneTransferHistory(keep: 2);
      expect(await db.getTransferHistory(), hasLength(2));
      expect(await db.clearFinishedTransferHistory(), 2);
      expect(await db.getTransferHistory(), isEmpty);
      await db.upsertTransferHistory(
        TransferHistoryCompanion.insert(
          id: 'tr9',
          fileName: const Value('x.bin'),
          startedAt: now,
          updatedAt: now,
        ),
      );
      await db.clearTransferHistory();
      expect(await db.getTransferHistory(), isEmpty);

      final id1 = await db.insertRemoteQueueEntry(
        peerId: 'peer',
        type: 'upload',
        payloadJson: '{"localPath":"/tmp/a"}',
        createdAt: now,
      );
      final id2 = await db.insertRemoteQueueEntry(
        peerId: 'other',
        type: 'delete',
        payloadJson: '{}',
        createdAt: now,
      );
      expect(await db.getRemoteQueueEntries(), hasLength(2));
      expect(await db.getRemoteQueueEntries(peerId: 'peer'), hasLength(1));
      await db.updateRemoteQueueEntry(id1, status: 'failed', error: 'net');
      expect(await db.getRemoteQueueEntries(status: 'failed'), hasLength(1));
      expect(await db.resetFailedRemoteQueueEntries(peerId: 'peer'), 1);
      expect(
        (await db.getRemoteQueueEntries(peerId: 'peer')).single.status,
        'pending',
      );
      await db.deleteRemoteQueueEntry(id1);
      await db.clearRemoteQueueEntries(peerId: 'other');
      await db.clearRemoteQueueEntries();
      expect(await db.getRemoteQueueEntries(), isEmpty);
      expect(id2, greaterThan(0));
    } finally {
      await db.close();
    }
  });
}
