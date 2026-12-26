# Локальная разработка LAN Sync

## Требования

- Flutter 3.50.3 / Dart 3.14.3 (`D:\tools\flutter\bin` в PATH).
- Git, `gh` (для CI/релизов), JDK 17+ и Android SDK для локальной Android-сборки.
- **Visual Studio Build Tools 2022** с workload **Desktop development with C++**
  (MSVC v143, Windows 10/11 SDK) — обязательны для `flutter test` и
  Windows-сборки, потому что native-assets hook `sqlite3` собирает SQLCipher
  из исходников.

Установка Build Tools (PowerShell от администратора):

```powershell
winget install --id Microsoft.VisualStudio.2022.BuildTools -e `
  --override "--wait --quiet --add Microsoft.VisualStudio.Workload.VCTools --includeRecommended"
```

Проверка: в новом терминале `cl.exe` доступен, либо установлен
`Visual Studio Installer` с компонентом MSVC.

## Команды

```powershell
$env:Path = "D:\tools\flutter\bin;D:\tools\flutter\bin\cache\dart-sdk\bin;" + $env:Path

flutter pub get
dart run build_runner build --delete-conflicting-outputs   # после изменения Drift-схем
flutter analyze --no-pub                                   # обязательно 0 issues
flutter test --no-pub                                      # нужен MSVC (SQLCipher)
flutter test --no-pub --coverage                           # + coverage/lcov.info
dart tool/coverage_summary.dart coverage/lcov.info
dart tool/dependency_audit.dart
dart tool/generate_sbom.dart --output=build/lan-sync-sbom.cdx.json
```

Единый локальный quality gate: `powershell -ExecutionPolicy Bypass -File tool\dev_check.ps1`.

## Покрытие тестами

`dart tool/coverage_summary.dart` печатает три показателя по `lcov.info`:
покрытие исходного кода без сгенерированных `*.g.dart`, сырой lcov (включая
`app_database.g.dart`) и покрытие бизнес-логики без `lib/ui` и `*.g.dart`.
CI-гейт `tool/coverage_gate.dart` требует не менее 75% **бизнес-логики** и
не менее 63% **исходного кода без `*.g.dart`** (`--min 75 --min-overall 63`);
сырой процент включая сгенерированный Drift-код выводится справочно.
Фактические значения v3.7.0 (локальный полный прогон): 67.4% исходный код
(29423/43657), 78.4% бизнес-логика (18771/23940), сырой lcov 62.5%
(31677/50646), 686 passed / 1 skipped / 0 failed.
Покрытие повышается виджет-тестами (`test/ui_*_v35_test.dart`,
`test/ui_coverage_v36_test.dart`, `test/ui_sections_v36_test.dart`,
`test/ui_chat_v2_test.dart`, `test/ui_clipboard_v2_test.dart`,
`test/ui_share_links_v2_test.dart`, `test/helpers/test_services.dart`) и
сервисными/loopback-тестами (`test/vault_import_v2_test.dart`,
`test/backup_*_test.dart`, `test/remote_browser_v2_test.dart`,
`test/rule_webhook_test.dart`).

## Без MSVC

Если MSVC нет, `flutter analyze --no-pub`, `dart format` и `dart run
build_runner build` работают локально, а `flutter test`/сборки проверяются в
GitHub Actions (`Analyze & tests`, `Android APK`, `Windows x64`). Для
отладочного запуска тестов без MSVC можно временно использовать prebuilt
SQLite (убрать `hooks.user_defines.sqlite3.source: sqlcipher` из `pubspec.yaml`
и выполнить `flutter pub get`), но **не коммитьте это изменение**: релизные
сборки и SQLCipher-тесты требуют SQLCipher.

## Полезные документы

- `AGENTS.md` — правила проекта и качества.
- `docs/PLAN.md` — план развития и статус пунктов.
- `docs/UPDATES.md` — автообновление, зеркала, подпись и ротация ключа.
- `docs/RELAY.md` — relay-сервер, TLS, мониторинг.
- `docs/WINDOWS_SIGNING.md` — Authenticode/MSIX, сертификат и SmartScreen.
- `docs/E2E_CHECKLIST.md` — ручной E2E-чек-лист Windows+Android.
- `docs/THREAT_MODEL.md` — модель угроз.
