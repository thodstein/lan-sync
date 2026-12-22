---
name: LAN Sync Development
description: Implement features and bug fixes in LAN Sync (Flutter/Drift/E2EE) with architecture map, codegen rules, verification and CI workflow
---

# LAN Sync — разработка фич и исправлений

Используй этот навык для любой задачи по коду LAN Sync: новая функция, багфикс, рефакторинг, интеграция с Android/Windows.

## Порядок работы

1. **Пойми задачу и границы.** Прочитай `AGENTS.md` (уже в контексте) и при необходимости `README.md`. Найди затрагиваемые сервисы и UI по `references/feature-map.md` в этом навыке. Не трогай несвязанные файлы.
2. **Прочитай код до правок.** Особенно `lib/sync/engine/sync_engine.dart`, `lib/core/database/app_database.dart`, `lib/ui/providers.dart`, `lib/main.dart` — там сосредоточена связка сервисов. Проверь, есть ли уже похожая логика (не дублируй).
3. **Спроектируй изменение:**
   - модель/БД → миграция Drift + `KvKeys` + `SettingsBackupService`;
   - сервис → методы + события/логи + тесты;
   - UI → экран/секция/диалог в стиле существующих, локализация, состояния загрузки/пусто/ошибка;
   - RPC/протокол → регистрация обработчика в `SyncEngine._attachConnection`, валидация параметров и путей, совместимость со старыми клиентами.
4. **Внеси изменения** точечно, придерживаясь стиля (именование, комментарии по-русски, `Value(...)` для Drift, `context.tr(...)`).
5. **Кодогенерация:** после изменения таблиц/колонок Drift или аннотаций:
   ```powershell
   $env:Path = "D:\tools\flutter\bin;D:\tools\flutter\bin\cache\dart-sdk\bin;" + $env:Path
   dart run build_runner build --delete-conflicting-outputs
   ```
6. **Тесты:** добавь/обнови тесты в `test/v2_features_test.dart` или новом `test/*_test.dart` (см. навык `lan-sync-testing`).
7. **Проверка:**
   ```powershell
   flutter analyze --no-pub
   ```
   Должно быть `No issues found!`. Исправляй все ошибки и info/warning (проект требует 0 issues).
8. **Коммит и CI:** закоммить осмысленно (`feat(...)`, `fix(...)`, `docs(...)`) и запушь в `main`; дождись зелёного workflow `Build Android & Windows` (analyze+tests, Android APK, Windows x64). Только после зелёного CI — отчитывайся (или выпускай релиз по навыку `lan-sync-release`).
9. **Чистота:** `git status --short` должен быть пустым; все изменения — в `origin/main`.

## Ключевые правила

- **UI-импорты:** только `'../l10n_ui.dart'` (не `package:material_ui/material_ui.dart`), иначе автоперевод `Text` не работает. Для полей ввода/tooltip/подсказок — `context.tr('...')`, пары добавляй в `lib/l10n/translations_en.dart`.
- **Drift-миграции:** `schemaVersion` + `onUpgrade` по шагам `from < N`; помни, что при обновлении с v1 таблицы создаются уже с актуальной схемой, поэтому `addColumn` для них делай только при `from >= 2` (см. `from < 5` в `app_database.dart`).
- **Новые `KvKeys`:** если настройка переносится в JSON-бэкап настроек — добавь ключ в `SettingsBackupService.portableKvKeys`; секреты и токены туда не добавляй.
- **События/стримы:** новые сервисы складывай в `AppServices` (`lib/ui/providers.dart`) и создавай в `_bootstrapLanSync` (`lib/main.dart`), освобождай в `shutdown()`.
- **Фоновые задачи:** периодическое обслуживание добавляй в `runMaintenance()` в `main.dart` или `AutoSyncCoordinator`.
- **Нативный код:** Kotlin/Android и Windows C++ проверяются только CI-сборкой; локально компиляции нет. Пиши консервативно, используй доступные API minSdk 29 / compileSdk 35.
- **PowerShell-скрипты:** только UTF-8 с BOM (кириллица в PS 5.1).
- **Версии:** при релизе обновляй `pubspec.yaml`, `AppVersion` в `lib/core/updates/update_service.dart` и дефолт в `installer/lan_sync.iss`.

## Полезные точки входа

- Новый экран/вкладка: `lib/ui/app_shell.dart`, `lib/ui/dashboard/dashboard_screen.dart`, `lib/ui/chat/chat_screen.dart`, `lib/ui/settings/devices_security_screen.dart`, `lib/ui/vault_ui/passwords_contacts_screen.dart`.
- RPC-методы движка: `SyncEngine._attachConnection` (регистрация) + обработчики `_handle*`.
- Синхронизация: `_runSync` (параллельные воркеры, дельта/сжатие), `_handleFilePull`, `FileTransferSender/Receiver`.
- Vault: `PasswordVaultService` (пароли, TOTP, passkeys, заметки, шаринг, HIBP), `VaultBridgeService` + `browser_extension/`.
- Автоматизация: `RulesEngine` + `_prepareSyncCycle`/`_runSync` + `ui/settings/automation_rules_section.dart`.
- Надёжность: `DbEncryptionManager`, `BackupService`, `SelfHealingService`, `SecurityAuditService`, `CrashReportingService`, `UpdateService`.
