import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _read(String path) => File(path).readAsStringSync();

void main() {
  test(
    'CI v3.8: job sftp-integration поднимает реальный OpenSSH и гоняет тест',
    () {
      final build = _read('.github/workflows/build.yml');
      expect(build, contains('sftp-integration:'));
      expect(build, contains('SFTP integration (OpenSSH loopback)'));
      expect(build, contains('openssh-server'));
      expect(build, contains('ssh-keygen -t ed25519'));
      expect(build, contains('Subsystem sftp internal-sftp'));
      expect(build, contains('ssh-keygen -lf'));
      expect(build, contains('LAN_SYNC_SFTP_IT_FINGERPRINT'));
      expect(build, contains('LAN_SYNC_SFTP_IT_KEY'));
      expect(build, contains('LAN_SYNC_SFTP_IT_PLAIN_KEY'));
      expect(
        build,
        contains('flutter test --no-pub test/sftp_integration_test.dart'),
      );
      expect(build, contains('Stop OpenSSH server'));

      final integration = _read('test/sftp_integration_test.dart');
      expect(integration, contains('LAN_SYNC_SFTP_IT'));
      expect(integration, contains('DefaultBackupTargetAdapterFactory'));
      expect(integration, contains('неверный отпечаток'));
      expect(integration, contains('полный цикл'));
    },
  );

  test('SFTP: зависимости, документация и версия v3.8.0', () {
    final pubspec = _read('pubspec.yaml');
    expect(pubspec, contains('dartssh2: ^4.5.1'));
    expect(RegExp(r'version: \d+\.\d+\.\d+\+\d+').hasMatch(pubspec), isTrue);

    final backup = _read('docs/BACKUP.md');
    expect(backup, contains('## SFTP (SSH)'));
    expect(backup, contains('SHA256:'));
    expect(backup, contains('known_hosts'));
    expect(backup, contains('sftp-integration'));
    expect(backup, contains('privateKeyPassphrase'));

    final threat = _read('docs/THREAT_MODEL.md');
    expect(threat, contains('v3.8.0'));
    expect(threat, contains('dartssh2'));
    expect(threat, contains('sftp-integration'));

    final plan = _read('docs/PLAN.md');
    expect(plan, contains('v3.8.0'));
    expect(plan, contains('SFTP'));
    expect(plan, contains('План дальнейшего развития'));
    expect(plan.contains('- [ ]'), isFalse);

    final readme = _read('README.md');
    expect(readme, contains('Что нового в v3.8.0'));
    expect(readme, contains('SFTP'));

    final e2e = _read('docs/E2E_CHECKLIST.md');
    expect(e2e, contains('v3.8.0'));
    expect(e2e, contains('SFTP'));
  });
}
