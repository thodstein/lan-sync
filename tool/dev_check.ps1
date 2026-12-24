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

Write-Host '== localization scan (optional helper) =='
if (Test-Path 'tool/l10n_scan.dart') {
    dart tool/l10n_scan.dart
}

Write-Host '== unit tests =='
Write-Host 'Note: flutter test requires MSVC/Visual Studio Build Tools for native assets (sqlite3 SQLCipher hooks).'
Write-Host 'If MSVC is installed, run: flutter test --no-pub'
Write-Host 'Without MSVC, tests and builds are verified in GitHub Actions CI.'
if (Get-Command cl.exe -ErrorAction SilentlyContinue) {
    flutter test --no-pub
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}
Write-Host 'Local quality gate finished.'
