---
name: LAN Sync Release
description: Prepare, push and publish a LAN Sync release (version bump, README, green CI, tag vX.Y.Z, verify GitHub Release assets)
---

# Выпуск релиза LAN Sync

Используй при просьбе «выпусти релиз», «новая версия», после крупной порции изменений в `main`.

## 0. Предусловия

- Все изменения закоммичены и запушены в `main` (или готовы к коммиту), `git status` чистый или содержит только релизные правки.
- CI на текущем коммите зелёный (кроме новых релизных правок, которые проверятся после пуша).
- Определи версию: патч (`2.0.1` → `2.0.2`), минор (`2.1.0`) или мажор — по масштабу изменений. Номер сборки (`+13`, `+14`, …) всегда увеличивается на 1.

## 1. Обнови версию и документацию

1. `pubspec.yaml`: `version: X.Y.Z+BUILD`.
2. `lib/core/updates/update_service.dart`: дефолты `AppVersion.version` и `AppVersion.build` (должны совпадать с pubspec — на случай локального запуска без `--dart-define`).
3. `installer/lan_sync.iss`: `#define MyAppVersion "X.Y.Z"`.
4. `README.md`: добавь короткий раздел с изменениями версии (и при необходимости обнови число тестов), не удаляй историю прошлых версий.
5. Проверь, что секреты/ключи не попали в git. Для подписи манифеста обновлений (зеркала) в секретах репозитория должен быть `UPDATE_MANIFEST_PRIVATE_KEY` (base64 Ed25519 seed); публичный ключ — в `lib/core/updates/update_manifest.dart`.

## 2. Локальная проверка и пуш

```powershell
$env:Path = "D:\tools\flutter\bin;D:\tools\flutter\bin\cache\dart-sdk\bin;" + $env:Path
dart format lib test tool
flutter analyze --no-pub
dart tool/l10n_scan.dart
flutter test --no-pub --coverage   # требует MSVC/SQLCipher; см. docs/DEV_SETUP.md
dart tool/coverage_summary.dart coverage/lcov.info
dart tool/coverage_gate.dart coverage/lcov.info --min 60
git add -A
git commit -m "release(vX.Y.Z): ..."
git push origin main
```

Ожидай `No issues found!`, `l10n_scan` без замечаний и прохождение гейта
покрытия ≥60% по исходному коду без сгенерированных `*.g.dart` и по
бизнес-логике (сырой lcov включая `app_database.g.dart` — справочно).
Локальный `flutter test` без MSVC/SQLCipher
не работает (обходной путь для проверки без нативной сборки описан в
`docs/DEV_SETUP.md`); в этом случае тесты идут в CI. Секреты
`WINDOWS_CERT_PFX_BASE64`/`WINDOWS_CERT_PASSWORD` опциональны: без них
Windows-артефакты собираются неподписанными, а verify-шаг фиксирует статус.

## 3. Дождись зелёного CI на коммите релиза

```powershell
gh run list --limit 3
gh run view <runId> --json status,conclusion,jobs
```

Жди `Analyze & tests = success`, `Android APK = success`, `Windows x64 = success`. При падении: получи job id, скачай лог `gh api repos/thodstein/lan-sync/actions/jobs/<jobId>/logs`, исправь, закоммить/запушь и повтори. Из-за нестабильной сети `gh` может давать TLS timeout — повторяй запрос.

После успешного `Build Android & Windows` на `main` автоматически запускается workflow **`Auto-release on green main`** (`.github/workflows/auto-release.yml`): он читает версию из `pubspec.yaml`, создаёт тег `vX.Y.Z` на проверенном коммите (если такого тега ещё нет) и запускает `Release (Android + Windows auto-update)` через `workflow_dispatch`. Так новая сборка появляется в GitHub Releases сама после завершения задания/команды — вручную тег ставить не обязательно.

## 4. Тег и публикация

Дождись запуска `Release (Android + Windows auto-update)` от `Auto-release on green main` (он появляется в течение ~1 минуты после зелёного CI на `main`). Если авто-релиз не сработал (например, коммит не в `main` или workflow отключён) — поставь тег вручную:

```powershell
git tag vX.Y.Z
git push origin vX.Y.Z
```

Workflow `Release (Android + Windows auto-update)` (запускается по тегу `v*` и по `workflow_dispatch` с `ref = vX.Y.Z`):

- job «Signed universal APK» (сборка universal + per-ABI APK, ~15–20 мин);
- job «Windows ZIP + installer» (portable ZIP, Inno Setup, MSIX, подпись при наличии секретов);
- job «Publish GitHub Release with update manifest» (создаёт релиз и `lan-sync-update.json` с размерами ассетов, подписью Ed25519 из секрета `UPDATE_MANIFEST_PRIVATE_KEY`).

Проверь завершение:

```powershell
gh run list --workflow "Release (Android + Windows auto-update)" --limit 2
gh run view <releaseRunId> --json status,conclusion,jobs
gh release view vX.Y.Z --json tagName,isDraft,isPrerelease,assets
```

Ожидается **8 ассетов**:
`lan-sync-android-universal.apk`, `lan-sync-android-arm64-v8a.apk`, `lan-sync-android-armeabi-v7a.apk`, `lan-sync-android-x86_64.apk`, `lan-sync-windows-x64.zip`, `lan-sync-setup-x64.exe`, `lan-sync-windows-x64.msix`, `lan-sync-update.json`.

## 5. Финал

- `git status --short` — пусто.
- `git ls-remote --tags origin vX.Y.Z` — тег есть.
- Сообщи пользователю ссылку `https://github.com/thodstein/lan-sync/releases/tag/vX.Y.Z`, ключевые изменения и результаты проверок.

## Частые ошибки

- Тег не совпадает с `version` в `pubspec.yaml` → release workflow падает на шаге проверки версии.
- Забыт `AppVersion.build` → тесты обновлений/отката могут упасть на сравнении сборок.
- Тег поставлен до зелёного CI → релиз может выйти из сломанного коммита (исправляется только новым патч-релизом).
- Релиз не появился после пуша в `main` → проверь workflow **`Auto-release on green main`**: он запускается только после успешного (не cancelled/failed) `Build Android & Windows` на `main`; тег `v<версия из pubspec.yaml>` уже существует (значит версия не поднята); у workflow есть права `contents: write` и `actions: write`.
- Android-сборка долгая: не паникуй после 5–10 минут, проверяй шаг job'а.
- После релиза не забудь запушить возможные финальные docs-правки и убедиться, что рабочее дерево чистое.
