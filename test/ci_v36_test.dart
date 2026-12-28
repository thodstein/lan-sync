import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _read(String path) => File(path).readAsStringSync();

void main() {
  test('CI: retry Gradle против HTTP 429, l10n-сканер и гейт покрытия', () {
    final build = _read('.github/workflows/build.yml');
    expect(build, contains('attempt in 1 2 3 4'));
    expect(build, contains('flutter build apk --release --split-per-abi'));
    expect(build, contains('HTTP 429'));
    expect(build, contains('sleep'));
    expect(build, contains('dart tool/l10n_scan.dart'));
    expect(build, contains('dart tool/coverage_gate.dart coverage/lcov.info'));

    final release = _read('.github/workflows/release.yml');
    expect(release, contains('build_apk_with_retry'));
    expect(release, contains('--split-per-abi'));
    expect(release, contains('HTTP 429'));
    expect(release, contains('Verify Windows signatures'));
    expect(release, contains('Get-AuthenticodeSignature'));
    expect(release, contains('signtool'));
    expect(release, contains('verify /pa /fd SHA256'));
  });

  test('Документация v3.6.0: подпись Windows, KDBX/1PUX, relay и план', () {
    final signing = _read('docs/WINDOWS_SIGNING.md');
    expect(signing, contains('WINDOWS_CERT_PFX_BASE64'));
    expect(signing, contains('WINDOWS_CERT_PASSWORD'));
    expect(signing, contains('SmartScreen'));
    expect(signing, contains('signtool'));
    expect(signing, contains('не заданы'));

    final threat = _read('docs/THREAT_MODEL.md');
    expect(threat, contains('v3.8.0'));
    expect(threat, contains('.kdbx'));
    expect(threat, contains('.1pux'));
    expect(threat, contains('Argon2id'));
    expect(threat, contains('onDone'));

    final relay = _read('docs/RELAY.md');
    expect(relay, contains('/health'));
    expect(relay, contains('/metrics'));
    expect(relay, contains('503'));
    expect(relay, contains('1009'));

    final plan = _read('docs/PLAN.md');
    expect(plan, contains('v3.6.0'));
    expect(plan.contains('- [ ]'), isFalse);

    final pubspec = _read('pubspec.yaml');
    final versionMatch = RegExp(r'version: (\d+\.\d+\.\d+)\+(\d+)')
        .firstMatch(pubspec);
    expect(versionMatch, isNotNull);
    final version = versionMatch!.group(1)!;
    final build = versionMatch.group(2)!;
    expect(pubspec, contains('hooks:'));
    expect(pubspec, contains('source: sqlcipher'));
    expect(pubspec, contains('archive:'));
    expect(pubspec, contains('xml:'));
    expect(pubspec, contains('dartssh2:'));
    final update = _read('lib/core/updates/update_service.dart');
    expect(update, contains("defaultValue: '$version'"));
    expect(update, contains('defaultValue: $build'));
    final iss = _read('installer/lan_sync.iss');
    expect(iss, contains('#define MyAppVersion "$version"'));
  });
}
