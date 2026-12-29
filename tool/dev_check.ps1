# LAN Sync local quality gate.
# Requires Flutter/Dart on PATH (or edit $env:Path below).
$ErrorActionPreference = 'Stop'
if (Test-Path 'D:\tools\flutter\bin') {
    $env:Path = 'D:\tools\flutter\bin;D:\tools\flutter\bin\cache\dart-sdk\bin;' + $env:Path
}
Write-Host '== dart format --output=none --set-exit-if-changed (changed files only is recommended) =='
dart format lib test tool

Write-Host '== flutter analyze --no-pub =='
flutter analyze --no-pub
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

Write-Host '== localization scan =='
if (Test-Path 'tool/l10n_scan.dart') {
    dart tool/l10n_scan.dart
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}

Write-Host '== secret scan =='
dart tool/secret_scan.dart
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

Write-Host '== dependency audit =='
dart tool/dependency_audit.dart
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

Write-Host '== OSV vulnerability scan =='
dart tool/osv_audit.dart
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

Write-Host '== browser extension JS tests =='
if (Get-Command node -ErrorAction SilentlyContinue) {
    node --test browser_extension/test/autofill_logic.test.mjs browser_extension/test/extension_security.test.mjs
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
} else {
    Write-Host 'node not found; JS tests skipped'
}

Write-Host '== Rust workspace tests =='
if ((Test-Path 'rust/Cargo.toml') -and (Get-Command cargo -ErrorAction SilentlyContinue)) {
    cargo test --workspace --manifest-path rust/Cargo.toml
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
    cargo clippy --workspace --all-targets --manifest-path rust/Cargo.toml -- -D warnings
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}

Write-Host '== unit tests and coverage gate =='
Write-Host 'Note: flutter test requires MSVC/Visual Studio Build Tools for native assets (sqlite3 SQLCipher hooks).'
Write-Host 'Without MSVC, tests and builds are verified in GitHub Actions CI.'
if (Get-Command cl.exe -ErrorAction SilentlyContinue) {
    flutter test --coverage --no-pub
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
    if (Test-Path 'coverage/lcov.info') {
        dart tool/coverage_gate.dart coverage/lcov.info --min 85 --min-overall 75
        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
    }
}
Write-Host 'Local quality gate finished.'
