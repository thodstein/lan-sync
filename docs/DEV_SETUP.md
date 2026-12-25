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

`dart tool/coverage_summary.dart` печатает общий процент по `lcov.info` и
процент по бизнес-логике без UI и сгенерированного `app_database.g.dart`.
CI-гейт `tool/coverage_gate.dart` требует не менее 60% покрытия
бизнес-логики; общий процент отслеживается в сводке CI и повышается
виджет-тестами (`test/ui_*_v35_test.dart`, `test/helpers/test_services.dart`).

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
- `docs/E2E_CHECKLIST.md` — ручной E2E-чек-лист Windows+Android.
- `docs/THREAT_MODEL.md` — модель угроз.
