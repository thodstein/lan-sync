import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/database/app_database.dart';
import 'package:lan_sync/core/models/enums.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('AppDatabase: полный CRUD по таблицам и новым методам v11', () async {
    final db = AppDatabase(NativeDatabase.memory());
    try {
      final base = DateTime.utc(2026, 12, 29, 12);

      // Настройки.
      final settings = await db.updateSettings(
        const AppSettingsCompanion(
          batteryThreshold: Value(35),
          trashRetentionDays: Value(20),
          clipboardAutoClearSeconds: Value(45),
          parallelTransfers: Value(4),
        ),
      );
      expect(settings.batteryThreshold, 35);
      expect((await db.getSettings()).parallelTransfers, 4);

      // Устройства.
      final dev = await db.upsertPairedDevice(
        name: 'Phone',
        platform: 'android',
        publicKey: 'legacy-key',
        lastIp: '10.0.0.5',
      );
      await db.updatePairedDevicePolicy(
        id: dev.id,
        role: 'owner',
        groupLabel: 'Семья',
        networkPolicy: 'wifiOnly',
        lastRoute: 'lan',
        lastSeenAt: base,
      );
      await db.updatePairedDeviceAddress(
        id: dev.id,
        ip: '10.0.0.6',
        port: 5000,
      );
      await db.setPairedDeviceRevoked(dev.id, base);
      await db.touchPairedDevicePresence(id: dev.id, route: 'cloud');
      await db.setPairedDeviceLastSync(dev.id, base);
      final updatedDev = (await db.getPairedDevices()).single;
      expect(updatedDev.role, 'owner');
      expect(updatedDev.groupLabel, 'Семья');
      expect(updatedDev.revokedAt, isNotNull);
      expect(updatedDev.lastRoute, 'cloud');
      expect(updatedDev.port, 5000);
      expect(await db.getPairedDeviceByPublicKey('legacy-key'), isNotNull);
      await db.setPairedDeviceRevoked(dev.id, null);
      await db.deletePairedDevice(dev.id);
      expect(await db.getPairedDevices(), isEmpty);

      // История передач.
      await db.upsertTransferHistory(
        TransferHistoryCompanion.insert(
          id: 't1',
          status: const Value('completed'),
          startedAt: base,
          updatedAt: base,
        ),
      );
      await db.upsertTransferHistory(
        TransferHistoryCompanion.insert(
          id: 't2',
          status: const Value('finished'),
          startedAt: base,
          updatedAt: base.add(const Duration(seconds: 1)),
        ),
      );
      expect(await db.getTransferHistory(), hasLength(2));
      expect(await db.clearFinishedTransferHistory(), 2);
      await db.upsertTransferHistory(
        TransferHistoryCompanion.insert(
          id: 't3',
          startedAt: base,
          updatedAt: base,
        ),
      );
      await db.pruneTransferHistory(keep: 0);
      expect(await db.getTransferHistory(), isEmpty);
      await db.upsertTransferHistory(
        TransferHistoryCompanion.insert(
          id: 't4',
          startedAt: base,
          updatedAt: base,
        ),
      );
      await db.clearTransferHistory();
      expect(await db.getTransferHistory(), isEmpty);

      // Правила.
      expect(await db.getRuleForCategory(FileCategory.photos), isNotNull);
      await db.ensureCategoryRule(FileCategory.videos);
      await db.setCategoryRule(
        FileCategory.videos,
        enabled: false,
        direction: 'pcToPhone',
        sourcePath: 'C:/videos',
        targetSubpath: 'Videos',
        syncDeletions: true,
      );
      final ruleAfter = await db.getRuleForCategory(FileCategory.videos);
      expect(ruleAfter?.enabled, isFalse);
      expect(ruleAfter?.direction, 'pcToPhone');
      final insertedId = await db.insertRule(
        SyncRulesCompanion.insert(category: 'custom'),
      );
      await db.updateRule(
        insertedId,
        const SyncRulesCompanion(enabled: Value(false)),
      );
      await db.addRule(
        category: FileCategory.documents,
        direction: 'phoneToPc',
        sourcePath: '',
        targetSubpath: '',
      );
      await db.deleteRule(insertedId);
      expect((await db.getRules()).any((r) => r.category == 'videos'), isTrue);
      await db.clearRules();
      expect(await db.getRules(), isEmpty);

      // Индекс файлов.
      final idx = await db.upsertIndexEntry(
        relativePath: 'photos/a.jpg',
        absolutePath: '/tmp/a.jpg',
        category: 'photos',
        size: 10,
        modifiedAt: base,
        sha256: 'sha-a',
        syncState: 'pending',
      );
      await db.markIndexSynced(idx.id, syncedAt: base);
      await db.setIndexState(idx.id, SyncFileState.pending);
      await db.renameIndexEntry(
        idx.id,
        relativePath: 'photos/b.jpg',
        absolutePath: '/tmp/b.jpg',
      );
      expect(await db.findIndexEntry('photos/b.jpg', 'photos'), isNotNull);
      expect(await db.findIndexEntriesBySha('sha-a'), hasLength(1));
      expect(await db.findActiveBySha('sha-a', category: 'photos'), isNotNull);
      expect(await db.getIndexEntriesByCategory('photos'), hasLength(1));
      await db.markIndexDeleted(idx.id);
      await db.deleteIndexEntry(idx.id);
      await db.clearIndex();
      expect(await db.getAllIndexEntries(), isEmpty);

      // Журнал.
      await db.addLog(
        category: 'system',
        fileName: 'f',
        direction: 'local',
        status: 'success',
        message: 'm',
      );
      expect(await db.getLogs(), hasLength(1));
      await db.clearLogs();
      expect(await db.getLogs(), isEmpty);

      // Пароли и история.
      await db.upsertPasswordEntry(
        PasswordEntriesCompanion.insert(id: 'p1', updatedAt: base),
      );
      await db.upsertPasswordEntries(<PasswordEntriesCompanion>[
        PasswordEntriesCompanion.insert(id: 'p2', updatedAt: base),
      ]);
      expect(await db.getPasswordEntries(), hasLength(2));
      expect(await db.getPasswordEntry('p1'), isNotNull);
      await db.insertPasswordHistory(
        entryId: 'p1',
        encryptedPassword: 'enc',
        changedAt: base,
      );
      await db.insertPasswordHistory(
        entryId: 'p1',
        encryptedPassword: 'enc2',
        changedAt: base.add(const Duration(seconds: 1)),
      );
      expect(await db.getPasswordHistory('p1'), hasLength(2));
      await db.trimPasswordHistory('p1', keep: 1);
      expect(await db.getAllPasswordHistories(), hasLength(1));
      await db.deletePasswordHistory('p1');
      await db.clearPasswordHistories();
      await db.deletePasswordEntryHard('p1');
      expect(await db.getPasswordEntry('p1'), isNull);

      // Чат.
      for (var i = 0; i < 4; i++) {
        await db.upsertChatMessage(
          ChatMessagesCompanion.insert(
            id: 'm$i',
            body: 'body $i',
            sentAt: base.add(Duration(minutes: i)),
            peerId: const Value('peer-1'),
            senderName: Value(i.isEven ? 'Alice' : 'Bob'),
            kind: Value(i == 1 ? 'voice' : 'text'),
            attachmentName: Value(i == 1 ? 'voice.wav' : ''),
            outgoing: Value(i == 0),
            groupId: Value(i == 3 ? 'g1' : ''),
          ),
        );
      }
      await db.setChatMessageStatus('m0', 'read');
      await db.setChatAttachmentPath('m0', '/tmp/a');
      await db.setChatMessageEdited('m0', 'edited', base);
      await db.setChatReaction('m0', '👍');
      await db.setChatMessagePinned('m0', true, pinnedAt: base);
      await db.setChatMessagePinned('m0', false);
      await db.setChatThreadPinned(
        ChatThreadKey.direct('peer-1'),
        true,
        pinnedAt: base,
      );
      expect(
        await db.isChatThreadPinned(ChatThreadKey.direct('peer-1')),
        isTrue,
      );
      await db.setChatThreadPinned(ChatThreadKey.direct('peer-1'), false);
      expect(await db.getChatThreadPins(), isEmpty);
      final page = await db.getChatMessagesPage(limit: 2);
      expect(page.messages, hasLength(2));
      expect(await db.countChatMessages(), 4);
      expect((await db.searchChatMessages(query: 'body')).messages, isNotEmpty);
      expect((await db.getChatAttachments()).messages, isNotEmpty);
      expect(
        await db.getChatMessageSenders(),
        containsAll(<String>['Alice', 'Bob']),
      );
      expect(await db.getPinnedChatMessages(), isEmpty);
      expect(await db.getChatMessagesForGroup('g1'), hasLength(1));
      expect(await db.getChatMessages(), hasLength(4));
      await db.softDeleteChatMessage('m2', deletedAt: base, deletedBy: 'Alice');
      expect((await db.getChatMessage('m2'))?.deletedBy, 'Alice');
      await db.addChatMessageHistory(
        ChatMessageHistoriesCompanion.insert(
          messageId: 'm0',
          action: 'edit',
          timestamp: base,
        ),
      );
      expect(await db.getChatMessageHistory('m0'), hasLength(1));
      await db.deleteChatMessage('m1');
      await db.deleteGroupChatMessages('g1');
      expect(await db.getChatMessagesForGroup('g1'), isEmpty);
      await db.clearChatMessages(peerId: 'peer-1');
      expect(await db.getChatMessages(), isEmpty);

      // Групповые ключи.
      await db.upsertChatGroupKeyEnvelope(
        ChatGroupKeyEnvelopesCompanion.insert(
          groupId: 'g1',
          epoch: 1,
          keyId: 'k1',
          memberDeviceId: 'me',
          ciphertext: 'c',
          createdAt: base,
        ),
      );
      await db.upsertChatGroupKeyEnvelope(
        ChatGroupKeyEnvelopesCompanion.insert(
          groupId: 'g1',
          epoch: 2,
          keyId: 'k2',
          memberDeviceId: 'me',
          ciphertext: 'c2',
          createdAt: base,
        ),
      );
      expect(await db.getChatGroupKeyEnvelopes('g1'), hasLength(2));
      expect(await db.getChatGroupKeyEnvelopes('g1', epoch: 2), hasLength(1));
      expect(await db.nextChatGroupKeyEpoch('g1'), 3);
      await db.deleteChatGroupKeyEnvelopes('g1');
      expect(await db.getChatGroupKeyEnvelopes('g1'), isEmpty);

      // Доверенные сети.
      final net = await db.addTrustedNetwork(ssid: 'Home', bssid: 'aa:bb');
      expect(await db.isTrustedNetwork(ssid: 'Home', bssid: 'aa:bb'), isTrue);
      expect(await db.getTrustedNetworks(), hasLength(1));
      await db.removeTrustedNetwork(net.id);
      await db.clearTrustedNetworks();

      // Ignore-паттерны.
      await db.addIgnorePattern('*.tmp2');
      final patterns = await db.getIgnorePatterns();
      final custom = patterns.firstWhere((p) => p.pattern == '*.tmp2');
      await db.setIgnorePatternEnabled(custom.id, false);
      await db.deleteIgnorePattern(custom.id);
      await db.insertIgnorePattern(pattern: '*.tmp3', enabled: true);
      await db.clearIgnorePatterns();
      expect(await db.getIgnorePatterns(), isEmpty);

      // Контакты.
      await db.upsertContactRecord(
        ContactRecordsCompanion.insert(id: 'c1', updatedAt: base),
      );
      await db.upsertContactRecords(<ContactRecordsCompanion>[
        ContactRecordsCompanion.insert(id: 'c2', updatedAt: base),
      ]);
      expect(await db.getContactRecords(), hasLength(2));
      await db.deleteContactRecordHard('c1');
      await db.upsertContactRecord(
        ContactRecordsCompanion.insert(
          id: 'c3',
          updatedAt: base,
          isDeleted: const Value(true),
        ),
      );
      expect(await db.getContactRecords(includeDeleted: true), hasLength(2));

      // TOTP.
      await db.upsertTotpEntry(
        TotpEntriesCompanion.insert(
          id: 't1',
          encryptedSecret: 'sec',
          createdAt: base,
          updatedAt: base,
        ),
      );
      expect(await db.getTotpEntries(), hasLength(1));
      await db.deleteTotpEntry('t1');
      await db.clearTotpEntries();
      expect(await db.getTotpEntries(), isEmpty);

      // KV.
      await db.setKv('k', 'v');
      expect(await db.getKv('k'), 'v');
      expect(await db.getKv('missing', defaultValue: 'fallback'), 'fallback');
      await db.removeKv('k');
      expect(await db.getKv('k'), isNull);

      // Passkeys.
      await db.upsertPasskeyEntry(
        PasskeyEntriesCompanion.insert(
          id: 'pk1',
          rpId: 'example.com',
          credentialId: 'cred',
          publicKey: 'pub',
          encryptedPrivateKey: 'enc',
          createdAt: base,
          updatedAt: base,
        ),
      );
      expect(await db.getPasskeyEntries(), hasLength(1));
      expect(await db.getPasskeyEntry('pk1'), isNotNull);
      await db.deletePasskeyEntryHard('pk1');
      await db.clearPasskeyEntries();
      expect(await db.getPasskeyEntries(), isEmpty);

      // Vault notes + attachments.
      await db.upsertVaultNote(
        VaultNotesCompanion.insert(
          id: 'n1',
          encryptedContent: 'enc',
          createdAt: base,
          updatedAt: base,
        ),
      );
      expect(await db.getVaultNotes(), hasLength(1));
      expect(await db.getVaultNote('n1'), isNotNull);
      await db.upsertVaultNoteAttachment(
        VaultNoteAttachmentsCompanion.insert(
          id: 'a1',
          noteId: 'n1',
          name: 'file.txt',
          encryptedData: 'enc',
          createdAt: base,
        ),
      );
      expect(await db.getVaultNoteAttachments('n1'), hasLength(1));
      expect(await db.getAllVaultNoteAttachments(), hasLength(1));
      await db.deleteVaultNoteAttachment('a1');
      await db.deleteVaultNoteHard('n1');
      await db.clearVaultNotes();
      expect(await db.getVaultNotes(), isEmpty);

      // Remote queue.
      final q1 = await db.insertRemoteQueueEntry(
        peerId: 'p1',
        type: 'delete',
        payloadJson: '{}',
        createdAt: base,
      );
      await db.insertRemoteQueueEntry(
        peerId: 'p2',
        type: 'delete',
        payloadJson: '{}',
        createdAt: base,
      );
      await db.updateRemoteQueueEntry(q1, status: 'failed', error: 'e');
      expect(await db.getRemoteQueueEntries(status: 'failed'), hasLength(1));
      expect(await db.resetFailedRemoteQueueEntries(peerId: 'p1'), 1);
      await db.deleteRemoteQueueEntry(q1);
      await db.clearRemoteQueueEntries(peerId: 'p2');
      expect(await db.getRemoteQueueEntries(), isEmpty);

      // Уведомления.
      await db.upsertNotificationEntry(
        NotificationEntriesCompanion.insert(id: 'not1', postedAt: base),
      );
      await db.upsertNotificationEntry(
        NotificationEntriesCompanion.insert(
          id: 'not2',
          postedAt: base.add(const Duration(seconds: 1)),
        ),
      );
      expect(await db.getNotificationEntries(), hasLength(2));
      expect(await db.pruneNotificationEntries(keep: 1), 1);
      await db.deleteNotificationEntry('not1');
      await db.clearNotificationEntries();
      expect(await db.getNotificationEntries(), isEmpty);

      // Потоки (watch) инициируют подписки и отдают начальные значения.
      final subs = <Object>[
        db.watchSettings(),
        db.watchPairedDevices(),
        db.watchRules(),
        db.watchIndexEntries(),
        db.watchLogs(),
        db.watchPasswordEntries(),
        db.watchChatMessages(),
        db.watchTrustedNetworks(),
        db.watchIgnorePatterns(),
        db.watchKv('x'),
        db.watchNotificationEntries(),
      ];
      expect(subs, hasLength(11));
    } finally {
      await db.close();
    }
  });
}
