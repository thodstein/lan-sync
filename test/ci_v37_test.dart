import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _read(String path) => File(path).readAsStringSync();

void main() {
  test(
    'CI v3.7: Android emulator smoke и Windows installer smoke подключены',
    () {
      final build = _read('.github/workflows/build.yml');
      expect(build, contains('android-smoke:'));
      expect(build, contains('ReactiveCircus/android-emulator-runner@v2.38.0'));
      expect(build, contains('api-level: 36'));
      expect(build, contains('arch: x86_64'));
      expect(build, contains('profile: pixel_7'));
      expect(build, contains('lan-sync-android-apk'));
      expect(build, contains('bash scripts/android_smoke.sh'));
      final androidSmoke = _read('scripts/android_smoke.sh');
      expect(androidSmoke, contains('com.lansync.lan_sync'));
      expect(androidSmoke, contains('uiautomator dump'));
      expect(androidSmoke, contains('adb install -r'));
      expect(build, contains('99-kvm4all.rules'));
      expect(build, contains('test_windows_signing.ps1'));
      expect(build, contains('smoke_windows_installer.ps1'));
      expect(build, contains('choco install innosetup -y --no-progress'));
      expect(build, contains('flutter build apk --release --split-per-abi'));
      expect(build, contains('HTTP 429'));
      expect(build, contains('dart tool/l10n_scan.dart'));
      expect(
        build,
        contains(
          'dart tool/coverage_gate.dart coverage/lcov.info --min 75 --min-overall 63',
        ),
      );
    },
  );

  test('Release workflow автоматически проверяет опубликованный релиз', () {
    final release = _read('.github/workflows/release.yml');
    expect(
      release,
      contains(
        r'dart tool/verify_release.dart "$TAG" --dist dist --wait 120 --repo "$GITHUB_REPOSITORY"',
      ),
    );
    expect(release, contains('build_apk_with_retry'));
    expect(release, contains('Verify published release'));
    final verifier = _read('tool/verify_release.dart');
    expect(verifier, contains('verifyUpdateManifestSignature'));
    expect(verifier, contains('Range'));
    expect(verifier, contains('206'));
    expect(verifier, contains('defaultMirrorPrefixes'));
  });

  test('PowerShell-скрипты smoke-проверок сохранены в UTF-8 с BOM', () {
    for (final path in <String>[
      'scripts/test_windows_signing.ps1',
      'scripts/smoke_windows_installer.ps1',
    ]) {
      final bytes = File(path).readAsBytesSync();
      expect(bytes.length, greaterThan(3), reason: path);
      expect(
        bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF,
        isTrue,
        reason: '$path должен быть UTF-8 с BOM (PowerShell 5.1)',
      );
    }
  });
}
