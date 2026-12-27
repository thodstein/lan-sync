import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/backup/backup_target.dart';
import 'package:lan_sync/core/backup/targets/backup_target_adapter.dart';

/// Реальный интеграционный тест SFTP против OpenSSH-сервера.
///
/// Запускается только при заданных переменных окружения (в CI — job
/// `sftp-integration` с локальным sshd на 127.0.0.1:2222):
/// `LAN_SYNC_SFTP_IT=1`, `LAN_SYNC_SFTP_IT_HOST`, `LAN_SYNC_SFTP_IT_PORT`,
/// `LAN_SYNC_SFTP_IT_USER`, `LAN_SYNC_SFTP_IT_FINGERPRINT`,
/// `LAN_SYNC_SFTP_IT_KEY` (зашифрованный PEM), `LAN_SYNC_SFTP_IT_PASSPHRASE`,
/// `LAN_SYNC_SFTP_IT_PASSWORD` (пароль SSH-пользователя),
/// `LAN_SYNC_SFTP_IT_PLAIN_KEY` (незашифрованный PEM).
String? _env(String name) {
  final value = Platform.environment[name];
  return value == null || value.trim().isEmpty ? null : value.trim();
}

bool get _enabled => _env('LAN_SYNC_SFTP_IT') == '1';

const String _fileNameA = 'lan-sync-backup-20261227-090000.lsyncbackup';
const String _fileNameB = 'lan-sync-backup-20261227-090001.lsyncbackup';
const String _fileNameC = 'lan-sync-backup-20261227-090002.lsyncbackup';
const String _wrongFingerprint =
    'SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';

BackupTargetAdapterOptions _itOptions() {
  return BackupTargetAdapterOptions(
    requestTimeout: const Duration(seconds: 10),
    responseTimeout: const Duration(seconds: 20),
    maxAttempts: 1,
    baseRetryDelay: const Duration(milliseconds: 50),
    maxRetryDelay: const Duration(milliseconds: 200),
    sleep: (_) async {},
  );
}

BackupTargetConfig _config(
  String remotePath, {
  required String authType,
  String? username,
  String? fingerprint,
}) {
  return BackupTargetConfig(
    id: 'a1b2c3d4e5f60718',
    kind: BackupTargetKind.sftp,
    name: 'OpenSSH IT',
    endpoint:
        'sftp://${_env('LAN_SYNC_SFTP_IT_HOST')}:${_env('LAN_SYNC_SFTP_IT_PORT')}',
    remotePath: remotePath,
    username: username ?? _env('LAN_SYNC_SFTP_IT_USER')!,
    authType: authType == 'privateKey'
        ? BackupTargetAuthType.privateKey
        : BackupTargetAuthType.basic,
    hostKeyFingerprint: fingerprint ?? _env('LAN_SYNC_SFTP_IT_FINGERPRINT')!,
  );
}

void main() {
  final skipReason = _enabled
      ? null
      : 'LAN_SYNC_SFTP_IT не задан (реальный OpenSSH SFTP-сервер)';
  final stamp = DateTime.now().microsecondsSinceEpoch;
  final remotePath = 'lansync-sftp-it-$stamp';

  group('SFTP интеграция с реальным OpenSSH', () {
    test('host key: неверный отпечаток отклоняется, верный принимается (ключ с парольной фразой)', () async {
      final encryptedPem = await File(_env('LAN_SYNC_SFTP_IT_KEY')!)
          .readAsString();
      final secrets = BackupTargetSecrets(
        privateKey: encryptedPem,
        privateKeyPassphrase: _env('LAN_SYNC_SFTP_IT_PASSPHRASE'),
      );
      final factory = DefaultBackupTargetAdapterFactory(options: _itOptions());

      final wrong = factory.create(
        _config(
          remotePath,
          authType: 'privateKey',
          fingerprint: _wrongFingerprint,
        ),
        secrets,
      );
      final rejected = await wrong.probe();
      await wrong.dispose();
      expect(rejected.ok, isFalse);
      expect(rejected.kind, BackupTargetErrorKind.auth);
      expect(rejected.message, contains('не совпадает'));
      expect(rejected.message, contains('MITM'));

      final right = factory.create(
        _config(remotePath, authType: 'privateKey'),
        secrets,
      );
      final accepted = await right.probe();
      await right.dispose();
      expect(accepted.ok, isTrue, reason: accepted.message);
      expect(accepted.folderExists, isFalse);
      expect(accepted.message, contains('будет создана'));
    }, skip: skipReason);

    test(
      'неверная парольная фраза и неверный пароль SSH дают понятные ошибки',
      () async {
        final encryptedPem = await File(_env('LAN_SYNC_SFTP_IT_KEY')!)
            .readAsString();
        final factory = DefaultBackupTargetAdapterFactory(
          options: _itOptions(),
        );
        final wrongPassphrase = factory.create(
          _config(remotePath, authType: 'privateKey'),
          BackupTargetSecrets(
            privateKey: encryptedPem,
            privateKeyPassphrase: 'definitely-wrong-passphrase',
          ),
        );
        final badKey = await wrongPassphrase.probe();
        await wrongPassphrase.dispose();
        expect(badKey.ok, isFalse);
        expect(badKey.kind, BackupTargetErrorKind.auth);
        expect(badKey.message, contains('расшифровать'));

        final wrongPassword = factory.create(
          _config(remotePath, authType: 'basic'),
          const BackupTargetSecrets(password: 'definitely-wrong-password'),
        );
        final badAuth = await wrongPassword.probe();
        await wrongPassword.dispose();
        expect(badAuth.ok, isFalse);
        expect(
          badAuth.kind,
          BackupTargetErrorKind.auth,
          reason: badAuth.message,
        );
        expect(badAuth.message, contains('авторизоваться'));
      },
      skip: skipReason,
    );

    test('парольная авторизация: верный пароль проходит полный цикл, неверный отклоняется', () async {
      final factory = DefaultBackupTargetAdapterFactory(options: _itOptions());
      final password = _env('LAN_SYNC_SFTP_IT_PASSWORD');
      expect(password, isNotNull, reason: 'LAN_SYNC_SFTP_IT_PASSWORD не задан');
      final passwordPath = '$remotePath-pw';
      final adapter = factory.create(
        _config(passwordPath, authType: 'basic'),
        BackupTargetSecrets(password: password),
      );
      try {
        final probe = await adapter.probe();
        expect(probe.ok, isTrue, reason: probe.message);
        expect(probe.folderExists, isFalse);
        final bytes = Uint8List.fromList(
          List<int>.generate(4096, (i) => (i * 13) % 251),
        );
        await adapter.upload(fileName: _fileNameA, bytes: bytes);
        final listed = await adapter.list();
        expect(listed.map((f) => f.name), contains(_fileNameA));
        expect(await adapter.download(_fileNameA), bytes);
        await adapter.delete(_fileNameA);
        expect(await adapter.list(), isEmpty);
      } finally {
        await adapter.dispose();
      }
      final wrongAdapter = factory.create(
        _config(passwordPath, authType: 'basic'),
        const BackupTargetSecrets(password: 'definitely-wrong-password'),
      );
      final rejected = await wrongAdapter.probe();
      await wrongAdapter.dispose();
      expect(rejected.ok, isFalse);
      expect(rejected.kind, BackupTargetErrorKind.auth);
      expect(rejected.message, contains('авторизоваться'));
    }, skip: skipReason);

    test('полный цикл: probe, mkdir, upload temp+rename, list, download, delete и ошибки', () async {
      final plainPem = await File(_env('LAN_SYNC_SFTP_IT_PLAIN_KEY')!)
          .readAsString();
      final factory = DefaultBackupTargetAdapterFactory(options: _itOptions());
      final config = _config(remotePath, authType: 'privateKey');
      final adapter = factory.create(
        config,
        BackupTargetSecrets(privateKey: plainPem),
      );
      try {
        final probe = await adapter.probe();
        expect(probe.ok, isTrue, reason: probe.message);
        expect(probe.folderExists, isFalse);

        final bytesA = Uint8List.fromList(
          List<int>.generate(20000, (i) => i % 251),
        );
        final bytesB = Uint8List.fromList(
          List<int>.generate(7000, (i) => (i * 7) % 253),
        );
        final uploadedA = await adapter.upload(
          fileName: _fileNameA,
          bytes: bytesA,
        );
        expect(uploadedA.name, _fileNameA);
        expect(uploadedA.size, bytesA.length);
        final uploadedB = await adapter.upload(
          fileName: _fileNameB,
          bytes: bytesB,
        );
        expect(uploadedB.size, bytesB.length);

        final folderProbe = await adapter.probe();
        expect(folderProbe.ok, isTrue);
        expect(folderProbe.folderExists, isTrue);

        final listed = await adapter.list();
        expect(
          listed.map((file) => file.name).toSet(),
          containsAll(<String>[_fileNameA, _fileNameB]),
        );
        final listedA = listed.firstWhere((file) => file.name == _fileNameA);
        expect(listedA.size, bytesA.length);
        expect(listedA.modifiedAt, isNotNull);
        expect(listedA.modifiedAt!.isUtc, isTrue);

        final downloaded = await adapter.download(_fileNameA);
        expect(downloaded, bytesA);
        expect(downloaded.length, bytesA.length);

        await adapter.upload(fileName: _fileNameC, bytes: bytesB);
        await adapter.delete(_fileNameB);
        await adapter.delete(_fileNameB);
        final afterDelete = await adapter.list();
        expect(
          afterDelete.map((file) => file.name).toSet(),
          isNot(contains(_fileNameB)),
        );
        expect(
          afterDelete.map((file) => file.name).toSet(),
          containsAll(<String>[_fileNameA, _fileNameC]),
        );

        await expectLater(
          adapter.download('lan-sync-backup-20261227-095959.lsyncbackup'),
          throwsA(
            isA<BackupTargetException>()
                .having((e) => e.kind, 'kind', BackupTargetErrorKind.notFound)
                .having(
                  (e) => e.message,
                  'message',
                  contains('не найдена на SFTP-сервере'),
                ),
          ),
        );
        await adapter.delete(_fileNameA);
        await adapter.delete(_fileNameC);
        expect(await adapter.list(), isEmpty);
      } finally {
        await adapter.dispose();
      }
    }, skip: skipReason);
  });
}
