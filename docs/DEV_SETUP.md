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
dart tool/osv_audit.dart                                  # OSV API (SCA в CI)
dart tool/secret_scan.dart                                # сканер утечек секретов (CI)
dart tool/generate_sbom.dart --output=build/lan-sync-sbom.cdx.json
```

CI-гейт покрытия v4.0.0: `dart tool/coverage_gate.dart coverage/lcov.info --min 85 --min-overall 75`
(бизнес-логика ≥85%, исходный код без `*.g.dart` ≥75%). Для видеозвонков
можно задать TURN через окружение: `LAN_SYNC_TURN_URL` (несколько URL через
запятую), `LAN_SYNC_TURN_USERNAME`, `LAN_SYNC_TURN_CREDENTIAL`; без них
используется публичный STUN и LAN/ICE host. `flutter_webrtc 1.8.0`
подключает нативные библиотеки WebRTC для Android/Windows (сборка — в CI).
Браузерное расширение Vault 2.0 проверяется JS-тестами:
`node --test browser_extension/test/*.test.mjs`.

Единый локальный quality gate: `powershell -ExecutionPolicy Bypass -File tool\dev_check.ps1`.

## Покрытие тестами

`dart tool/coverage_summary.dart` печатает три показателя по `lcov.info`:
покрытие исходного кода без сгенерированных `*.g.dart`, сырой lcov (включая
`app_database.g.dart`) и покрытие бизнес-логики без `lib/ui` и `*.g.dart`.
CI-гейт `tool/coverage_gate.dart` требует не менее 80% **бизнес-логики** и
не менее 70% **исходного кода без `*.g.dart`** (`--min 80 --min-overall 70`);
сырой процент включая сгенерированный Drift-код выводится справочно.
Фактические значения v3.9.0 (локальный полный прогон, SQLCipher-hooks временно
отключены): 70.5% исходный код (31448/44581), 80.5% бизнес-логика
(19827/24615), сырой lcov 65.4% (33703/51570), 755 passed / 5 skipped /
0 failed; v3.8.0 для истории: 67.4% исходный код (29773/44164), 78.1%
бизнес-логика (19037/24361), сырой lcov 62.6% (32027/51153), 712 passed /
4 skipped / 0 failed.
Покрытие повышается виджет-тестами (`test/ui_*_v35_test.dart`,
`test/ui_coverage_v36_test.dart`, `test/ui_sections_v36_test.dart`,
`test/ui_chat_v2_test.dart`, `test/ui_clipboard_v2_test.dart`,
`test/ui_share_links_v2_test.dart`, `test/helpers/test_services.dart`) и
сервисными/loopback-тестами (`test/vault_import_v2_test.dart`,
`test/backup_*_test.dart`, `test/remote_browser_v2_test.dart`,
`test/rule_webhook_test.dart`, `test/backup_sftp_test.dart`).

## SFTP-интеграционный тест с реальным OpenSSH

`test/sftp_integration_test.dart` по умолчанию пропускается. В CI его запускает
job `sftp-integration` (ubuntu-latest, локальный `sshd` на `127.0.0.1:2222` с
`internal-sftp`, `PubkeyAuthentication yes`, `PasswordAuthentication yes`,
отдельный пользователь `sftptest` с паролем `lan-sync-sftp-it-pass`, host key и
два client-ключа — с парольной фразой и без). Локально на машине с
OpenSSH-сервером задайте:

```bash
LAN_SYNC_SFTP_IT=1 \
LAN_SYNC_SFTP_IT_HOST=127.0.0.1 LAN_SYNC_SFTP_IT_PORT=2222 \
LAN_SYNC_SFTP_IT_USER=<пользователь SSH> \
LAN_SYNC_SFTP_IT_FINGERPRINT=SHA256:<отпечаток host key> \
LAN_SYNC_SFTP_IT_KEY=/path/client_key \
LAN_SYNC_SFTP_IT_PASSPHRASE=<фраза> \
LAN_SYNC_SFTP_IT_PASSWORD=<пароль SSH-пользователя> \
LAN_SYNC_SFTP_IT_PLAIN_KEY=/path/client_plain_key \
flutter test --no-pub test/sftp_integration_test.dart
```

Проверяются: отказ при неверном отпечатке (MITM), приём с верным отпечатком,
неверная парольная фраза/пароль, парольная авторизация (верный пароль —
полный цикл probe → upload → list → download → delete, неверный — ошибка
`auth`), полный цикл probe → upload(temp+rename) → list → download → delete
незашифрованным ключом. Без реального сервера та же логика покрыта
fake-session тестами `test/backup_sftp_test.dart` и `test/sftp_known_hosts_test.dart`.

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
- `docs/ADR-001-multidevice-cloud-call.md` — архитектурные решения v3.10–v4.0.
- `docs/PRIVACY_CLOUD.md` — приватность, метаданные relay и стоимость мобильного трафика.
- `docs/BACKUP.md` — 3-2-1, потоковый SFTP и инкрементальная цепочка.
- `docs/RELAY.md` — relay, токены Ed25519, TURN/облачный режим.
