---
name: LAN Sync Testing & CI
description: Test LAN Sync locally (analyze, build_runner, widget/loopback tests) and via GitHub Actions; download failure logs and fix failures
---

# Тестирование LAN Sync и работа с CI

## Локально

```powershell
$env:Path = "D:\tools\flutter\bin;D:\tools\flutter\bin\cache\dart-sdk\bin;" + $env:Path
flutter analyze --no-pub
```

- `flutter analyze --no-pub` работает локально и обязателен перед каждым пушем (0 issues; info/warning тоже исправляй).
- `flutter test --no-pub` локально **не работает**: native-assets hook `sqlite3` (SQLCipher) требует MSVC, которого нет на машине («Building native assets failed… No compiler configured on host windows_x64»). Это не ошибка кода.
- `dart run build_runner build --delete-conflicting-outputs` работает локально (нужен после изменения Drift-схемы).
- `dart format <files>` работает локально.

## CI (GitHub Actions)

Workflow `.github/workflows/build.yml` запускается на push в `main`/PR:
1. `Analyze & tests (Windows)`: `flutter pub get`, `dart run build_runner build`, `flutter analyze`, `flutter test`.
2. `Android APK (release)`: `flutter build apk --release --split-per-abi` (долго, 10–20 мин).
3. `Windows x64 (release)`: `flutter build windows --release` + zip.

Команды наблюдения:

```powershell
gh run list --limit 5
gh run view <runId> --json status,conclusion,jobs
gh run view --job <jobId> --log-failed   # после завершения run
gh api repos/thodstein/lan-sync/actions/jobs/<jobId>/logs > job.log   # можно и во время run
```

- `gh` авторизован как `thodstein`. Сеть до GitHub нестабильна: при TLS timeout / EOF повтори запрос через 5–10 с.
- Лог из `gh api` пишется в UTF-8; консоль PowerShell может искажать кириллицу — читай файл через инструмент `read` или ищи по ASCII-маркерам (`Expected:`, `Actual:`, `failed)`, `tests passed`, `package:lan_sync`).

## Как писать тесты

- Основной набор v2 — `test/v2_features_test.dart`; старые тесты: `integration_test.dart`, `pure_logic_test.dart`, `crypto_service_test.dart`, `update_service_test.dart`, `widget_test.dart`.
- Базы: `final db = AppDatabase(NativeDatabase.memory());` + `InMemorySecretStore` для `CryptoService`.
- Loopback-соединение: хелпер `_openLoopback()` в `v2_features_test.dart` (TransportServer + TransportClient, пара устройств в БД, ожидание `server.connections.first`). Для чата регистрируй RPC-обработчики на обеих сторонах.
- Web-сервисы на loopback: в `flutter_test` стандартный `HttpClient` замокан (400). Сохрани `HttpOverrides.global = null` на время теста и восстанови в `finally`.
- SQLCipher-тест: проверяй `DbEncryptionManager.detectCipherVersion()`; если `null` — `markTestSkipped(...)`, иначе тестируй миграцию открытой БД через `sqlite3` и чтение с `PRAGMA key`.
- Drift предупреждения о нескольких `AppDatabase` в одном процессе — безвредны (in-memory базы независимы).
- Не используй фиксированные номера сборок в тестах обновлений — бери `AppVersion.build + 1` (иначе тест ломается при каждом релизе).
- Тесты должны быть детерминированными: временные папки через `Directory.systemTemp.createTemp(...)` с удалением в `finally`; сетевые тесты только loopback; фиксированные часы/`DateTime.utc(...)` где важно.
- Проверяй количество тестов: `(Select-String -Path test\*.dart -Pattern "^\s*(test|testWidgets)\(").Count`.

## Типовые причины падений в CI

| Симптом | Причина / решение |
| --- | --- |
| `Expected: true Actual: <false>` в правилах/чате | Проверь логику условий (например, сетевые правила срабатывают при нарушении требования) и тестовые данные |
| Провал теста обновлений после релиза | В тесте захардкожен build; используй `AppVersion.build + 1` |
| Ошибка native assets/CMake на Windows | Проверь `hooks.user_defines.sqlite3.source: sqlcipher` и синтаксис Kotlin/C++ |
| Android build failed | Смотри лог job Android (Kotlin/манифест/Gradle/плагин) |
| Тест не компилируется | Нет `flutter analyze` после изменений; запусти локально |
