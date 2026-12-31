import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/l10n/translations_de.dart';
import 'package:lan_sync/l10n/translations_en.dart';
import 'package:lan_sync/l10n/translations_es.dart';

String _read(String path) => File(path).readAsStringSync();

void main() {
  test('CI v3.9+: OSV/SCA, парольный SFTP IT, backpressure и гейт 80/90', () {
    final build = _read('.github/workflows/build.yml');
    expect(build, contains('sftp-integration:'));
    expect(build, contains('PasswordAuthentication yes'));
    expect(build, contains('LAN_SYNC_SFTP_IT_PASSWORD'));
    expect(build, contains('dart tool/osv_audit.dart'));
    expect(build, contains('dart tool/dependency_audit.dart'));
    expect(build, contains('generate_sbom.dart'));
    expect(
      build,
      contains(
        'coverage_gate.dart coverage/lcov.info --min 90 --min-overall 80',
      ),
    );
    expect(
      build,
      contains('flutter test --no-pub test/sftp_integration_test.dart'),
    );

    final integration = _read('test/sftp_integration_test.dart');
    expect(integration, contains('LAN_SYNC_SFTP_IT_PASSWORD'));
    expect(integration, contains('парольная авторизация'));
    expect(integration, contains('неверный пароль'));

    final protocol = _read('lib/network/transport/protocol.dart');
    expect(protocol, contains('flowControlVersion = 1'));
    final secure = _read('lib/network/transport/secure_connection.dart');
    expect(secure, contains('flowControlEnabled'));
    expect(secure, contains('maxInFlightChunkBytes'));
    expect(secure, contains('chunk_ack'));
    expect(secure, contains('acknowledgeChunkFrame'));
    expect(secure, contains('_waitForChunkWindow'));
    expect(secure, contains('flowControlPausedTotal'));
    expect(secure, contains('flowControlMetrics'));
    final transfer = _read('lib/network/transport/file_transfer.dart');
    expect(transfer, contains('acknowledgeChunkFrame'));

    final knownHosts = _read('lib/core/backup/sftp_known_hosts.dart');
    expect(knownHosts, contains('findKnownHostsKeys'));
    expect(knownHosts, contains('|1|'));
    expect(knownHosts, contains('HMAC'));
    final sftp = _read('lib/core/backup/targets/sftp_target.dart');
    expect(sftp, contains('.part'));
    expect(sftp, contains('sha256File'));
    expect(sftp, contains('tempFileSize'));
    expect(sftp, contains('Контрольная сумма загруженного файла'));

    final osv = _read('tool/osv_audit.dart');
    expect(osv, contains('api.osv.dev'));
    expect(osv, contains('querybatch'));
    expect(osv, contains('ecosystem'));
    expect(osv, contains('Pub'));

    for (final testFile in <String>[
      'test/backpressure_v2_test.dart',
      'test/sftp_known_hosts_test.dart',
      'test/v39_coverage_test.dart',
      'test/v39_services_test.dart',
      'test/v39_ui_interactions_test.dart',
    ]) {
      expect(File(testFile).existsSync(), isTrue, reason: testFile);
    }
  });

  test('v3.9.0: версия, защита обновлений, документация и переводы', () {
    final pubspec = _read('pubspec.yaml');
    final versionMatch = RegExp(r'version: (\d+\.\d+\.\d+)\+(\d+)')
        .firstMatch(pubspec);
    expect(versionMatch, isNotNull);
    final version = versionMatch!.group(1)!;
    final build = versionMatch.group(2)!;
    expect(pubspec, contains('hooks:'));
    expect(pubspec, contains('source: sqlcipher'));
    expect(pubspec, contains('dartssh2: ^4.5.1'));

    final update = _read('lib/core/updates/update_service.dart');
    expect(update, contains("defaultValue: '$version'"));
    expect(update, contains('defaultValue: $build'));
    expect(update, contains('manifestSigned'));
    expect(update, contains('без Ed25519-подписи'));
    expect(
      update,
      contains(
        'Неподписанный файл обновления без Ed25519-подписи манифеста отклонён',
      ),
    );
    final iss = _read('installer/lan_sync.iss');
    expect(iss, contains('#define MyAppVersion "$version"'));

    final plan = _read('docs/PLAN.md');
    expect(plan, contains('Доведение v3.9.0'));
    expect(plan, contains('Backpressure-окно v2'));
    expect(plan, contains('known_hosts'));
    expect(plan, contains('OSV'));
    expect(plan.contains('- [ ]'), isFalse);

    final readme = _read('README.md');
    expect(readme, contains('Что нового в v3.9.0'));
    expect(readme, contains('Backpressure-окно v2'));
    expect(readme, contains('known_hosts'));
    expect(readme, contains('OSV'));

    final threat = _read('docs/THREAT_MODEL.md');
    expect(threat, contains('v3.9.0'));
    expect(threat, contains('known_hosts'));
    expect(threat, contains('osv_audit'));
    expect(threat, contains('v3.8.0'));

    final backup = _read('docs/BACKUP.md');
    expect(backup, contains('known_hosts'));
    expect(backup, contains('LAN_SYNC_SFTP_IT_PASSWORD'));
    expect(backup, contains('.part'));
    expect(backup, contains('SHA-256'));
    expect(backup, contains('sftp-integration'));

    final updates = _read('docs/UPDATES.md');
    expect(updates, contains('manifestSigned'));
    expect(updates, contains('prepareRollback'));

    final devSetup = _read('docs/DEV_SETUP.md');
    expect(devSetup, contains('osv_audit.dart'));
    expect(devSetup, contains('--min 90 --min-overall 80'));
    expect(devSetup, contains('LAN_SYNC_SFTP_IT_PASSWORD'));

    final e2e = _read('docs/E2E_CHECKLIST.md');
    expect(e2e, contains('v3.9.0'));
    expect(e2e, contains('known_hosts'));
    expect(e2e, contains('v4.0.0'));

    const keys = <String>[
      'Внимание: манифест без Ed25519-подписи (legacy) — проверяются только HTTPS и SHA-256.',
      'Манифест обновления без Ed25519-подписи (legacy-релиз GitHub): проверяются только HTTPS и SHA-256 файла. Неподписанный файл Windows без подписи манифеста будет отклонён.',
      'Внимание: манифест обновления без Ed25519-подписи (legacy-релиз GitHub). Проверяются только HTTPS и SHA-256 файла.',
      'Импорт отпечатка из known_hosts',
      'Отпечаток ключа сервера изменился',
    ];
    for (final key in keys) {
      expect(translationsRuToEn[key], isNotNull, reason: 'en: $key');
      expect(translationsRuToDe[key], isNotNull, reason: 'de: $key');
      expect(translationsRuToEs[key], isNotNull, reason: 'es: $key');
    }
  });
}
