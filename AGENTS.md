# LAN Sync — инструкции для агента

## Проект и рамки

- **Рабочая папка:** `D:\NahemShare` (репозиторий `https://github.com/thodstein/lan-sync`, ветка `main`).
- **Продукт:** LAN Sync — Flutter-приложение (Windows 10/11 + Android 10–15) для локальной E2EE-синхронизации файлов, контактов, паролей (Vault), LAN-чата, буфера обмена, уведомлений, удалённого проводника, веб-доступа/relay и автоматизации (Rules Engine 2.0).
- **Общение с пользователем:** по-русски, структурно и практично. Все изменения — только в этом репозитории; чужие проекты и системные файлы не трогать без явной просьбы.
- **Стек:** Flutter 3.50.3 / Dart 3.14.3, Material 3 через пакет `material_ui`, Riverpod, Drift 2.36 + `sqlite3` 3.x (SQLCipher через build hooks `hooks.user_defines.sqlite3.source: sqlcipher`), E2EE (X25519 + Ed25519 + AES-256-GCM), `cryptography`, `pointycastle`, `flutter_secure_storage`, `shelf`, `desktop_drop`, `record`, `audioplayers`, `video_player`.

## Инструменты и быстрые команды

Flutter/Dart добавлены в пользовательский `PATH` (`D:\tools\flutter\bin`, `D:\tools\flutter\bin\cache\dart-sdk\bin`), а проектный OpenCode-плагин добавляет их в PATH shell-команд. Если в текущем shell команда не найдена:

```powershell
$env:Path = "D:\tools\flutter\bin;D:\tools\flutter\bin\cache\dart-sdk\bin;" + $env:Path
```

| Задача                                         | Команда                                                                                                                                                                                |
| ---------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Статический анализ                             | `flutter analyze --no-pub` (обязательно **0 issues**)                                                                                                                                  |
| Форматирование Dart                            | `dart format lib test tool` (точечно — по изменённым файлам)                                                                                                                           |
| Генерация Drift после изменения таблиц/колонок | `dart run build_runner build --delete-conflicting-outputs`                                                                                                                             |
| Зависимости                                    | `flutter pub get`                                                                                                                                                                      |
| Локальные тесты                                | `flutter test --no-pub` — **локально падает без MSVC** (native assets SQLCipher: «No compiler configured on host windows_x64»); это ожидаемо, тесты и сборки гоняются в GitHub Actions |
| Список запусков CI                             | `gh run list --limit 5`                                                                                                                                                                |
| Статус запуска                                 | `gh run view <runId> --json status,conclusion,jobs`                                                                                                                                    |
| Упавшие логи                                   | `gh api repos/thodstein/lan-sync/actions/jobs/<jobId>/logs` (или `gh run view <runId> --log-failed` после завершения run)                                                              |
| Локальные артефакты                            | Android/Windows/MSIX/Inno собираются только в CI; JDK/MSVC локально не установлены                                                                                                     |

Известные особенности окружения:

- `gh` авторизован как `thodstein`; сеть до `api.github.com` периодически даёт TLS timeout — просто повтори запрос через несколько секунд.
- `opencode` v2.3.2; конфиг проекта — `opencode.json`, инструкции — этот файл, навыки — `.opencode/skills/`, команды — `.opencode/commands/`, плагин — `.opencode/plugins/`.
- Контекстная документация библиотек: MCP `context7` (подключён). Веб-поиск: встроенный `websearch` (провайдер `tinyfish`, работает без ключа). Дизайн/UI: глобальные навыки `frontend-design`, `no-slop-ui`, `a11y-debugging`, `chrome-devtools`, `playwright-cli` и плагины `opencode-design-system`, `@frontendxlab/opencode-visual-inspector`, плюс проектный навык `lan-sync-ui`.
- Перед написанием кода с новыми библиотечными API — сверяйся с Context7; для фактов о Flutter/Dart/плагинах — используй Context7 или websearch.

## Архитектура (кратко)

- `lib/core/` — `crypto/` (E2EE, PIN, Recovery Key, AES-GCM), `database/` (`app_database.dart`, SQLCipher `db_encryption.dart`), `models/`, `rules/rules_engine.dart`, `backup/` (`backup_service.dart` 3-2-1, `settings_backup_service.dart`), `updates/update_service.dart` (stable/beta, откат), `security/security_audit_service.dart`, `health/self_healing_service.dart`, `diagnostics/crash_reporting_service.dart`, `auth/auth_service.dart`, `utils/` (`path_sanitizer.dart`, `native_bridge.dart`).
- `lib/network/` — `transport/` (`secure_connection.dart` E2EE WebSocket, `file_transfer.dart` чанки/дельта/сжатие, `transfer_tuning.dart`, `transport_server.dart`, `transport_client.dart`), `discovery/`, `pairing/`, `web/web_access_service.dart` (веб-кабинет + гостевой приём), `relay/relay_tunnel_service.dart` (NAT traversal через relay), `diagnostics/`.
- `lib/sync/` — `engine/sync_engine.dart` (манифесты, приём/отдача, параллельные потоки, корзина версий, RPC), `scanner/file_scanner.dart`, `chat/lan_chat_service.dart` (ответы, реакции, голосовые, группы, статусы), `notifications/notification_mirror_service.dart`, `clipboard/`, `background/`, `cleaner/`.
- `lib/vault/` — `passwords/password_vault_service.dart` (Vault, TOTP, passkeys ECDSA P-256, заметки/вложения, шаринг, HIBP), `vault_bridge_service.dart` (HTTP-мост 127.0.0.1:48731 для автозаполнения), `contacts/`.
- `lib/ui/` — `l10n_ui.dart` (локализующий `Text`) и `theme.dart` (Material 3, seed `#00695C`); экраны `dashboard/`, `chat/`, `settings/`, `vault_ui/`, `logs/`, `auth/`, `widgets/`; провайдеры в `providers.dart`, контейнер сервисов `AppServices`.
- `android/app/src/main/kotlin/com/lansync/lan_sync/` — `MainActivity.kt`, `LanNotificationListenerService.kt` (ответы через RemoteInput), `LanQuickTileService.kt`, `LanSyncWidgetProvider.kt`, `LanAutofillService.kt`, `WifiDirectManager.kt`.
- `tool/relay_server.dart` — автономный relay-сервер; `browser_extension/` — расширение автозаполнения Vault; `scripts/` — установка меню Проводника/SendTo, firewall, MSIX; `installer/lan_sync.iss`, `msix/AppxManifest.xml`.

## Правила разработки и качества

1. **Никаких заглушек и «потом доделаем»:** фича считается сделанной, только если она подключена к UI/сервисам, покрыта тестами (где возможно) и проходит CI. Не оставляй неиспользуемых полей/кнопок без обработчиков.
2. **Перед изменениями** прочитай затрагиваемые файлы целиком/по смыслу, следуй существующим паттернам и стилю; не переписывай несвязанный код.
3. **Dart-код:** импорт UI — только `../l10n_ui.dart` (реэкспорт `material_ui` с переводящим `Text`), а не `package:material_ui/material_ui.dart`. Новые русские строки в `Text(...)` переводятся автоматически, если добавить пару в `lib/l10n/translations_en.dart` (или использовать `context.tr(...)` для полей ввода/tooltip/подсказок).
4. **База данных:** при изменении таблиц/колонок поднимай `schemaVersion`, добавляй миграцию в `onUpgrade` (с учётом обновления с любой старой версии, не дублируй `addColumn` для только что созданных таблиц) и запускай `dart run build_runner build --delete-conflicting-outputs`; коммить `app_database.g.dart`. Ключи `KvKeys` и переносимые настройки добавляй в `SettingsBackupService.portableKvKeys` (без секретов).
5. **Тесты:** новые фичи сопровождай тестами в `test/v2_features_test.dart` (или новом файле), используя in-memory Drift (`NativeDatabase.memory()`), `InMemorySecretStore` и loopback-хелперы. После локального `flutter analyze` с 0 issues — коммит и пуш, затем дождись зелёного `Analyze & tests` (и сборок) в CI; при падении скачай лог job и исправь.
6. **CI:** workflow `.github/workflows/build.yml` (analyze+tests, Android split APK, Windows) и `release.yml` (тег `v*` / `workflow_dispatch`). Android-сборка идёт долго (10–20 мин). Не пушь тег, пока CI на коммите не зелёный. После зелёного `Build Android & Windows` на `main` workflow `auto-release.yml` сам создаёт тег версии из `pubspec.yaml` (если его нет) и запускает релиз — для новой сборки достаточно поднять версию и запушить в `main`; команда `/max` делает это автоматически.
7. **Релизы:** только через навык `lan-sync-release` (версия в `pubspec.yaml`, дефолты `AppVersion` в `update_service.dart`, `installer/lan_sync.iss`, README; затем коммит/пуш, зелёный CI, тег `vX.Y.Z`, контроль workflow релиза и 8 ассетов).
8. **Git:** осмысленные коммиты (`feat(vX.Y.Z): ...`, `fix(...)`, `docs(...)`, `test(...)`); не коммить секреты, `*.jks`, `android/key.properties`, `build/`, `.dart_tool/`, временные файлы; после работы `git status` должен быть чистым, изменения — в `origin/main`.
9. **PowerShell 5.1:** `.ps1`-скрипты с кириллицей сохраняй в UTF-8 **с BOM** (иначе ошибки парсинга). При правках используй `edit`/`write`, а не перекодирование.
10. **Сеть/API:** наружу — только необходимое (HIBP k-anonymity, GitHub Releases, relay, Context7). Не логируй пароли/токены/ключи; crash-отчёты и HIBP-мониторинг — только opt-in/по согласию.

## UI/оформление

- Тема: Material 3, `ColorScheme.fromSeed`; фирменный seed `#00695C`, акценты `teal/blue/indigo/violet/orange` (`lib/ui/theme.dart`). Карточки: `elevation: 0`, `surfaceContainerLow`, радиус 16, отступ снизу 12; диалоги — радиус 20; поля/кнопки — радиус 12.
- Адаптивность: `AppShell` переключает `NavigationRail` (ширина ≥ 760, расширенный ≥ 1080) и `NavigationBar`; контент ограничен `maxWidth: 1240`.
- Паттерны экранов: заголовок-иконка + описание, `Card` + `Padding(20)`, секции с `_SectionHeader`/`Divider`, состояния загрузки (`CircularProgressIndicator`), пустые состояния с иконкой и подсказкой, ошибки с кнопкой «Повторить», подтверждения для удаления/восстановления, `SnackBar` для результата.
- Доступность: `Semantics(container: true, label: ...)` + `ExcludeSemantics` для сложных плиток (центр передач, стойкость пароля), осмысленные tooltip, тач-таргеты ≥ 40–48 dp, контрастные цвета из `ColorScheme`.
- Для дизайн-задач загружай `lan-sync-ui` и (при необходимости) глобальные `frontend-design`/`no-slop-ui`; используй плагины design-system/visual-inspector, если доступны.

## Безопасность и надёжность (не регрессировать)

- E2EE-рукопожатие и шифрование кадров (`secure_connection.dart`) не ослаблять; relay видит только шифрованные кадры.
- Все пути от удалённых RPC (`remote_list/mkdir/rename/delete`, загрузки, чат-вложения) проходят через `PathSanitizer` и проверку корня; никаких `..` и абсолютных путей извне.
- SHA-256 проверяется на всех файловых передачах, обновлениях и бэкапах; `.part`-докачка и дельта-блоки не должны обходить финальную проверку.
- Секреты — только в `SecretStore` (flutter_secure_storage); токены веб-доступа/моста — случайные, не логируются; SQLCipher-ключ — в защищённом хранилище ОС; временные открытые копии БД затираются.
- Резервные копии 3-2-1 шифруются парольной фразой (PBKDF2-HMAC-SHA256 ≥ 100k + AES-256-GCM); восстановление требует пароль.
- Vault: приватные ключи passkey и содержимое заметок/вложений шифруются AES-256-GCM с AAD; шаринг записей — только шифрованным пакетом.

## Навыки и команды OpenCode

- Навыки проекта: `lan-sync-dev`, `lan-sync-release`, `lan-sync-testing`, `lan-sync-ui`, `lan-sync-security` (`.opencode/skills/`); глобальные: `opencode`, `frontend-design`, `no-slop-ui`, `a11y-debugging`, `chrome-devtools`, `playwright-cli`, `context7:context7-mcp`.
- Команды: `/check` (полный quality gate), `/release` (выпуск версии), `/ui-review` (UI/UX-аудит), `/security-review` (аудит безопасности), `/fix-ci` (разбор упавшего CI), `/max` (режим максимального выполнения: параллельные субагенты, полная доводка, проверки, пуш и зелёный CI).
- Плагин `.opencode/plugins/lan-sync-tools.ts` добавляет Flutter/Dart в PATH shell-команд и регистрирует резервный поисковый провайдер `lan-sync-search` (SearXNG) на случай недоступности TinyFish.
